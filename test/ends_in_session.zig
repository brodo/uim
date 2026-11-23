//! A program that ends in a session of the simulator, for the build to run (build.zig): its app
//! core asserts what the third put breaks, so a session that puts three times ends the process
//! at the assertion, on the thread that handles the result. The build expects it to end by the
//! signal of an abort, with Zig's panic line and with the session named on its standard error
//! (`uim.sim.sessions`,architecture.md section 5.1): its kind, its seed, the call that runs it
//! again and its messages or its history so far.
//!
//!     ends_in_session simulate|explore|explored|scheduled|threads|replay <seed> <budget>
//!
//! `explored` runs an exploration of sessions through a host on a scheduler (`exploreScheduled`).
//!
//! `replay` runs the history of the seed's session on a scheduler with the assertion off,
//! turns it on, and replays the history. Run by hand with the arguments a session printed, it
//! is that session again. `ends_in_session_panic.zig` is the same program with the simulator's
//! panic handler in its root.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

pub const State = struct {};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Shows,
            .actions = &.{
                .{ .name = .put, .do = .to(.@"Op.Put") },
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
    .operations = &.{.{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} }},
    .effects = &.{.{ .name = .Put, .result = N }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The most puts the app core takes for possible: the fault.
const most_puts = 2;

/// The app core, and the world.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// Whether the app core asserts.
    asserts: *const bool,
    /// The app core: how many puts it has seen.
    seen: i64 = 0,
    /// The world: how many puts it made.
    made: i64 = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Put = {} };
        switch (l.Put) {
            .failure => |err| return .{ .fail = err },
            .result => |result| {
                // What the third put breaks.
                if (c.asserts.*) std.debug.assert(result.n <= most_puts);
                c.seen = @max(c.seen, result.n);
                return .done;
            },
        }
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

    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        c.made += 1;
        return .{ .n = c.made };
    }

    pub fn check(_: *Core, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {}

    const Make = struct {
        asserts: *const bool,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .asserts = mk.asserts };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

const Kind = enum { simulate, explore, explored, scheduled, threads, replay };

const usage = "usage: ends_in_session simulate|explore|explored|scheduled|threads|replay <seed> <budget>\n";

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) {
        std.debug.print(usage, .{});
        return 2;
    }
    const kind = std.meta.stringToEnum(Kind, args[1]) orelse {
        std.debug.print(usage, .{});
        return 2;
    };
    const seed = try std.fmt.parseInt(u64, args[2], 10);
    const budget = try std.fmt.parseInt(usize, args[3], 10);
    if (!uim.sim.Scheduled.supported and (kind == .scheduled or kind == .replay or kind == .explored)) {
        std.debug.print("this target has no scheduler\n", .{});
        return 3;
    }

    var asserts = true;
    const maker: Core.Make = .{ .asserts = &asserts };
    switch (kind) {
        .simulate => if (try S.simulate(gpa, &maker, seed, budget)) |v| v.deinit(),
        .explore => {
            const found = try S.explore(gpa, init.io, &maker, &.{seed}, .{ .rounds = 50, .messages = budget });
            found.deinit();
        },
        .explored => if (comptime uim.sim.Scheduled.supported) {
            const found = try S.exploreScheduled(gpa, init.io, &maker, &.{seed}, .{ .rounds = 50, .messages = budget });
            found.deinit();
        },
        .scheduled => if (comptime uim.sim.Scheduled.supported) {
            if (try S.simulateScheduled(gpa, &maker, seed, budget)) |v| v.deinit();
        },
        .threads => if (try S.simulateHosted(gpa, init.io, &maker, seed, budget)) |v| v.deinit(),
        .replay => if (comptime uim.sim.Scheduled.supported) {
            asserts = false;
            const course = try S.courseScheduled(gpa, &maker, seed, budget);
            defer course.deinit();
            asserts = true;
            if (try S.replayHosted(gpa, &maker, course.history)) |v| v.deinit();
        },
    }
    std.debug.print("the session ended, and no assertion failed\n", .{});
    return 0;
}
