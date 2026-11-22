//! Random sessions through a host (`Simulation(M).simulateHosted`, architecture.md section 5.1):
//! the world's `execute` runs on the host's threads, and the session chooses on the core thread.
//! A world with a fault planted to show only in some orders, which the simulator never takes,
//! is found through the host, and the history of the session replays to the same violation;
//! a world without it keeps every invariant, and is handed the calls the runtime holds. A session
//! quits now and then: most run long, and some quit before their budget.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct {};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// What a call that writes acts on.
pub const Folder = struct { path: []const u8 };

/// Something changed outside.
pub const Changed = struct {};

/// The interval is due.
pub const Pulse = struct {};

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .other_errors = &.{.Sometimes},
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .notifications = &.{
        .{ .name = .changed, .type = Changed },
        .{ .name = .pulse, .type = Pulse },
    },
    .sources = &.{.{ .name = .Pulse, .posts = &.{.pulse}, .request = uim.Every }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Shows,
            .actions = &.{
                .{ .name = .put, .do = .to(.@"Op.Put") },
                .{ .name = .save, .do = .to(.@"Op.Save") },
                .{ .name = .load, .do = .to(.@"Op.Load") },
                .{ .name = .open, .do = .to(.Dialog) },
            },
        },
        .{
            .name = .Dialog,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .put, .do = .to(.@"Op.Put") },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .actions = &.{.{ .name = .close, .do = .back }},
        },
    },
    .operations = &.{
        // A put the world counts, while the machine waits.
        .{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} },
        // Two steps, a write and then a read, while the machine waits.
        .{ .name = .@"Op.Save", .then = .stay, .subject = true, .effects = &.{ .Write, .Read } },
        .{
            .name = .@"Op.Load",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .reads = true,
            .effects = &.{.Read},
        },
    },
    .effects = &.{ .{ .name = .Put, .result = N }, .{ .name = .Write }, .{ .name = .Read } },
    .tasks = &.{.{ .name = .Look, .op = .@"Op.Load" }},
};

pub const M = uim.Compiled(machine);
pub const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The app core, and the world.
pub const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The world's check holds the puts the core has seen to those the world made after every
    /// message, not only once nothing is in flight: wrong while a put the world made waits for
    /// its result to be handled.
    planted: bool,
    /// The world's check holds the calls it was handed last to those the runtime holds.
    checks_calls: bool,
    /// Where the world's check writes how many messages the session had sent.
    sent: ?*usize,
    /// What the world's check calls first, on the core thread at every event: a scheduler's turn.
    between: ?Between,
    /// The app core: how many puts it has seen, the most a result said.
    seen: i64 = 0,
    /// The world: how many puts it made.
    made: i64 = 0,
    /// The world: how many calls it was handed last.
    handed: usize = 0,

    pub const Between = struct { ptr: *anyopaque, call: *const fn (*anyopaque) void };

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    // ---- the app core ----

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .path = "/work" };
    }

    pub fn sources(
        _: *const Core,
        _: Allocator,
        comptime source: M.Source,
        _: ?M.WindowRef,
    ) M.SourceRequestsOf(source) {
        return .{ .milliseconds = 1000 };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Put" => .{ .Put = {} },
            .@"Op.Save" => .{ .Write = {} },
            .@"Op.Load" => .{ .Read = {} },
        };
        switch (l) {
            inline else => |ended, effect| switch (ended) {
                .failure => |err| return .{ .fail = err },
                .result => |result| {
                    if (comptime is(effect, "Put")) c.seen = @max(c.seen, result.n);
                    if (comptime is(effect, "Write") and op == .@"Op.Save") return .{ .Read = {} };
                    return .done;
                },
            },
        }
    }

    /// Is the effect of a step's enum the one called `name`?
    fn is(comptime effect: anytype, comptime name: []const u8) bool {
        return std.mem.eql(u8, @tagName(effect), name);
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime M.ViewModelOf(view) == void) return {};
        return .{ .seen = c.seen };
    }

    pub fn onExternal(_: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {}

    // ---- the world ----

    /// A put counts; the others do nothing. It reads nothing of the call.
    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect != .Put) return {};
        c.made += 1;
        return .{ .n = c.made };
    }

    pub fn disturb(_: *Core, _: Allocator, random: std.Random) !S.Disturbed {
        return if (random.boolean()) .{ .notified = .{ .changed = .{} } } else .unchanged;
    }

    pub fn calls(c: *Core, held: []const Rt.InTurn) !void {
        c.handed = held.len;
    }

    pub fn check(c: *Core, sim: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if (c.between) |b| b.call(b.ptr);
        if (c.sent) |sent| sent.* = sim.log.items.len;
        if ((c.planted or sim.quiet()) and c.seen != c.made)
            try problems.add("the core has seen {d} puts, and the world made {d}", .{ c.seen, c.made });
        if (!c.checks_calls) return;
        const held = c.runtime.calls(problems.arena).len;
        if (c.handed != held) try problems.add("the world was handed {d} calls, and the runtime holds {d}", .{
            c.handed,
            held,
        });
    }

    pub const Make = struct {
        planted: bool = false,
        checks_calls: bool = false,
        sent: ?*usize = null,
        between: ?Between = null,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{
                .gpa = a,
                .runtime = undefined,
                .world = .of(c),
                .planted = mk.planted,
                .checks_calls = mk.checks_calls,
                .sent = mk.sent,
                .between = mk.between,
            };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

test "a fault that shows only in some orders is found through a host, and its history replays to it" {
    const planted: Core.Make = .{ .planted = true };
    // The simulator hands a result to the core as it executes the effect: it never finds it.
    for (0..20) |seed| if (try S.simulate(gpa, &planted, seed, 100)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    // Through a host, a check comes between a put an executor made and its result now and then.
    const found = for (0..64) |seed| {
        if (try S.simulateHosted(gpa, io, &planted, seed, 60)) |v| break v;
    } else return error.TestExpectedViolation;
    defer found.deinit();
    try expect(std.mem.startsWith(u8, found.problem, "the core has seen "));
    try expect(found.history.len != 0 and found.history[found.history.len - 1] == .check);
    // The history replays to the same violation, every time.
    for (0..3) |_| {
        const again = try S.replayHosted(gpa, &planted, found.history) orelse return error.TestExpectedViolation;
        defer again.deinit();
        try expectEqualStrings(found.problem, again.problem);
        try expectEqual(found.history.len, again.history.len);
    }
    // It prints the problem and the history.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.print("{f}", .{found});
    try expect(std.mem.indexOf(u8, out.written(), found.problem) != null);
    try expect(std.mem.indexOf(u8, out.written(), "execute Put") != null);
}

test "a session through a host quits now and then: most run long, and some quit before their budget" {
    // Home offers `quit` among five actions: chosen like any of them, a session would quit within
    // a dozen messages or so. The world's check writes how many messages were sent.
    const seeds = 24;
    const budget = 600;
    var long: usize = 0;
    var quit_early: usize = 0;
    for (0..seeds) |seed| {
        var sent: usize = 0;
        const counting: Core.Make = .{ .sent = &sent };
        if (try S.simulateHosted(gpa, io, &counting, seed, budget)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        long += @intFromBool(sent >= 50);
        // A session sends a quit of its own only once its budget is sent.
        quit_early += @intFromBool(sent < budget / 2);
    }
    try expect(long * 2 > seeds);
    try expect(quit_early != 0);
}

test "sessions through a host keep the invariants, and the world is handed the calls at each event" {
    const fine: Core.Make = .{ .checks_calls = true };
    for (0..40) |seed| if (try S.simulateHosted(gpa, io, &fine, seed, 150)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}
