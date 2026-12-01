//! A message the runtime refuses changes nothing shown, and a session through a host holds it so
//! (architecture.md, section 5.1, and simulation.md, section 1).
//!
//! - The runtime's `picture` is the picture as it holds it: what the last shown event showed, read
//!   again, also right after a refusal, but that a refused edit counts in its form's `edits`.
//! - A session holds the picture the runtime holds at every refusal to the last one shown, where
//!   the runtime tells its recorder what the message led to: an app core whose reading hook
//!   changes its model, as the runtime reads it to refuse an action not offered, is named at that
//!   message, and its history replays to it.
//! - Read there, the picture asks the app core's hooks on the core thread, as every other hook,
//!   on the host's threads too.
//! - A report late for a step of the shell's reaches the runtime while an executor runs the step
//!   after it, as the host lets it through, and is refused as stale.
//!
//! A paste copies, an effect of the shell's in the scripts, and then saves, an executor's there.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { armed: bool = false };
pub const Title = struct { title: ?[]const u8 = null };
/// How often the app core's `state` was read, where it counts its reads (`Core.counts`).
pub const Shows = struct { reads: u32 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .armed, .reads = &.{.state(.armed)} }},
    .holds = struct {
        pub fn armed(on: bool) bool {
            return on;
        }
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
    .forms = &.{.{ .name = .Title, .type = Title }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .global = true,
        .form = .Title,
        .view_model = Shows,
        .actions = &.{
            .{ .name = .paste, .do = .to(.@"Op.Paste") },
            // Never offered: the session sends it as a correct shell would not.
            .{ .name = .hidden, .do = .to(.@"Op.Paste"), .when = .armed },
        },
    }},
    .operations = &.{.{ .name = .@"Op.Paste", .then = .stay, .mode = .concurrent, .effects = &.{ .Copy, .Save } }},
    .effects = &.{ .{ .name = .Copy }, .{ .name = .Save } },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;
const main = uim.runtime.main_window;

/// The app core, and the world of the simulator, which runs every effect as done.
const Core = struct {
    /// Does `state` count its reads into what the view shows? A reading hook that changes the
    /// model is a fault: the runtime reads the state as it refuses an action not offered, so the
    /// refusal changes what is shown.
    counts: bool = false,
    reads: u32 = 0,
    /// The thread the first hook ran on.
    thread: ?std.Thread.Id = null,
    /// Counts the hooks that ran on another thread than the first, where it is set.
    elsewhere: ?*std.atomic.Value(u32) = null,

    /// Notes the thread a hook runs on.
    fn on(c: *const Core) void {
        const id = std.Thread.getCurrentId();
        const first = c.thread orelse {
            @constCast(c).thread = id;
            return;
        };
        if (first != id) if (c.elsewhere) |count| {
            _ = count.fetchAdd(1, .monotonic);
        };
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        c.on();
        // The fault, where `counts` says.
        if (c.counts) @constCast(c).reads += 1;
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        c.on();
        const l = last orelse return .Copy;
        return switch (l) {
            .Copy => |ended| switch (ended) {
                .result => .Save,
                .failure => |err| .{ .fail = err },
            },
            .Save => |ended| switch (ended) {
                .result => .done,
                .failure => |err| .{ .fail = err },
            },
        };
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        c.on();
        return .{ .reads = c.reads };
    }

    pub fn edit(c: *Core, comptime _: M.Form, _: M.WindowRef, _: Title) void {
        c.on();
    }

    pub fn validate(c: *const Core, _: Allocator, comptime _: M.Form, _: M.WindowRef) Rt.Checked(.Title) {
        c.on();
        return .{ .fields = .{} };
    }

    const Make = struct {
        counts: bool,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .counts = mk.counts });
        }
    };
};

const sound: Core.Make = .{ .counts = false };
const counting: Core.Make = .{ .counts = true };

fn unexpected(problem: []const u8) error{TestUnexpectedViolation} {
    std.debug.print("{s}\n", .{problem});
    return error.TestUnexpectedViolation;
}

fn expectRefused(reason: uim.runtime.RejectedReason, ev: Rt.Event) !void {
    if (ev != .rejected) return error.TestExpectedRefusal;
    try expectEqual(reason, ev.rejected.reason);
}

test "the runtime's picture is what it shows, after a refusal too, but a refused edit's count" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const started = rt.start();
    try expect(started == .shown);
    const first = uim.typed.clone(a, started.shown.*);
    try expect(uim.typed.eql(first, rt.picture(a).*));
    // Read again, it is the same: reading changes nothing.
    try expect(uim.typed.eql(first, rt.picture(a).*));
    const revision = first.windows[0].revision;
    // An action not offered and a stale revision change nothing.
    try expectRefused(.not_available, rt.send(main, .hidden, {}, revision));
    try expect(uim.typed.eql(first, rt.picture(a).*));
    try expectRefused(.stale, rt.send(main, .paste, {}, revision + 1));
    try expect(uim.typed.eql(first, rt.picture(a).*));
    // A refused edit counts in its form, and changes nothing else.
    try expectRefused(.stale, rt.edit(main, .{ .Title = .{ .title = "a" } }, revision + 1));
    const counted = rt.picture(a);
    try expectEqual(first.windows[0].top().?.form.?.edits + 1, counted.windows[0].top().?.form.?.edits);
    var uncounted = uim.typed.clone(a, counted.*);
    const windows = try a.dupe(Rt.OpenWindow, uncounted.windows);
    const stack = try a.dupe(Rt.OpenView, windows[0].stack);
    stack[stack.len - 1].form.?.edits -= 1;
    windows[0].stack = stack;
    uncounted.windows = windows;
    try expect(uim.typed.eql(first, uncounted));
    // The next shown event shows what the picture showed.
    const refreshed = rt.refresh();
    try expect(refreshed == .shown and uim.typed.eql(counted.*, refreshed.shown.*));
}

test "an app core that changes its model on a message the runtime refuses is named at that message" {
    // The start shows the view, whose model the app core built before the runtime read its
    // state; the action not offered makes the runtime read it again, which changes the model.
    const hidden: Rt.Input = .{ .send = .{ .window = main, .action = .hidden, .payload = .none, .revision = null } };
    const paste: Rt.Input = .{ .send = .{ .window = main, .action = .paste, .payload = .none, .revision = null } };
    const history: []const S.HistoryEntry = &.{
        .{ .start = .{ .seed = 0, .world = 0 } },
        .{ .message = .{ .input = .start } },
        .{ .check = .{ .settled = true } },
        .{ .message = .{ .input = hidden } },
        .{ .message = .{ .input = paste } },
    };
    const found = (try S.replayHosted(gpa, &counting, history)) orelse return error.TestExpectedViolation;
    defer found.deinit();
    try expectEqualStrings("a message the runtime refused changed what is shown: send, refused as " ++
        "not_available (not available in the current state), differs first at " ++
        ".windows[0].stack[0].view_model.Home.reads", found.problem);
    // The violation's history ends at the refused message.
    try expectEqual(4, found.history.len);
    // An app core whose reading hooks change nothing keeps every invariant there.
    if (try S.replayHosted(gpa, &sound, history)) |v| {
        defer v.deinit();
        return unexpected(v.problem);
    }
}

test "refused edits, and an edit the core could not read, count in their form and break no refusal after" {
    const stale: Rt.Input = .{ .edit = .{ .window = main, .fields = .{ .Title = .{ .title = "a" } }, .revision = 99 } };
    const unread: Rt.Input = .{ .refuse = .{ .window = main, .message = .{ .edit = .Title }, .reason = .unreadable } };
    const hidden: Rt.Input = .{ .send = .{ .window = main, .action = .hidden, .payload = .none, .revision = null } };
    const history: []const S.HistoryEntry = &.{
        .{ .start = .{ .seed = 0, .world = 0 } },
        .{ .message = .{ .input = .start } },
        .{ .message = .{ .input = stale } },
        .{ .message = .{ .input = unread } },
        .{ .message = .{ .input = stale } },
        .{ .message = .{ .input = hidden } },
        .{ .message = .{ .input = .refresh } },
        .{ .message = .{ .input = hidden } },
    };
    if (try S.replayHosted(gpa, &sound, history)) |v| {
        defer v.deinit();
        return unexpected(v.problem);
    }
}

test "random sessions find an app core that changes its model on a refusal, and the sound one keeps all" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const said = "a message the runtime refused changed what is shown: ";
    var found: usize = 0;
    for (0..16) |seed| {
        const course = try S.courseScheduledWith(gpa, &counting, seed, 40, .{ .swarm = .off });
        defer course.deinit();
        const problem = course.problem orelse continue;
        // A session with no refusal finds the fault where its message log is replayed, on a core
        // whose state was read otherwise; any other problem is one the fault does not explain.
        if (std.mem.startsWith(u8, problem, "replayed through its message log")) continue;
        if (!std.mem.startsWith(u8, problem, said)) return unexpected(problem);
        found += 1;
        // Its history replays to it, on one thread.
        const replayed = (try S.replayHosted(gpa, &counting, course.history)) orelse
            return error.TestExpectedViolation;
        defer replayed.deinit();
        try expectEqualStrings(problem, replayed.problem);
    }
    try expect(found != 0);
    for (0..16) |seed| {
        const course = try S.courseScheduledWith(gpa, &sound, seed, 40, .{ .swarm = .off });
        defer course.deinit();
        if (course.problem) |p| return unexpected(p);
    }
}

test "on the host's threads, the picture read at a refusal asks the app core on the core thread" {
    var maker: Threads = .{};
    for (0..8) |seed| if (try S.simulateHosted(gpa, io, &maker, seed, 60)) |v| {
        defer v.deinit();
        return unexpected(v.problem);
    };
    // The runtime refused messages, and told the session so, which read the picture there.
    try expect(maker.refusals.load(.monotonic) != 0);
    try expectEqual(0, maker.elsewhere.load(.monotonic));
}

/// A maker whose cores count, together, the hooks that ran on another thread than each core's
/// first, and whose runtimes count the messages they refused, as a recorder the session tells on.
const Threads = struct {
    elsewhere: std.atomic.Value(u32) = .init(0),
    refusals: std.atomic.Value(u32) = .init(0),

    pub fn make(t: *Threads, a: Allocator) !*Made(M, Core) {
        const made = try Made(M, Core).create(a, .{ .elsewhere = &t.elsewhere });
        made.runtime.recorder = .{ .ptr = t, .heard = heard, .led = led };
        return made;
    }

    fn heard(_: *anyopaque, _: Rt.Input) void {}

    fn led(ptr: *anyopaque, what: Rt.Led) void {
        const t: *Threads = @ptrCast(@alignCast(ptr));
        if (what.event == .rejected) _ = t.refusals.fetchAdd(1, .monotonic);
    }
};

test "a report late for a step of the shell's reaches the runtime while an executor runs the next" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    // The copy is the shell's, by the script; the save is an executor's in every session.
    var reached = false;
    for (0..32) |seed| {
        const script: S.Script = .{ .name = "a paste copied", .seed = seed, .steps = &.{
            .{ .send = .{ .action = .paste } },
            .{ .effect = .{ .effect = .Copy } },
        } };
        const course = try S.courseScript(gpa, &sound, &script, 6, .{ .shell_chance = 0, .swarm = .off });
        defer course.deinit();
        if (course.problem) |p| return unexpected(p);
        if (course.reached.has(.{ .stale = .Copy })) reached = true;
    }
    try expect(reached);
}
