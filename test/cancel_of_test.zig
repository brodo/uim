//! An action that cancels the calls of an operation (`.cancelOf`, ui-machine-format.md, sections
//! 2 and 3.1). `Op.Sync` is detached, `Op.Fetch` blocking, `Op.Load` concurrent and run by the
//! task `Reload` too, and `Op.Watch` concurrent and the app's; all can be cancelled. `Op.Sync` and
//! `Op.Load` write through the turn `Disk`. `Home` opens `StopSync`, "Stop syncing?", whose `stop`
//! cancels the sync and goes back; its `load.stop` cancels the loads of the window and stays; the
//! app's `watch.stop` cancels the watch made in no window.
//!
//! - The action is offered only while a call of its operation is in flight where it is sent, and
//!   not cancelling: absent otherwise, with no reason, and refused as not available.
//! - Sent, it marks each such call as the driver's `cancel` does, then goes on at its target; the
//!   call ends later, by its quiet route for `Cancelled`. A step that waits for the turn of its
//!   effect ends at once.
//! - It reaches every call of the operation in its window at once, a task's among them.
//! - Under a blocking call it is `busy`, as every action.
//! - The checks refuse it where it can't work, and a simulation reaches it and keeps every
//!   invariant, through a host that tells the executors of the calls it cancels.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .turns = &.{.Disk},
    .app = &.{
        .{ .name = .watch, .do = .to(.@"Op.Watch") },
        .{ .name = .@"watch.stop", .do = .cancelOf(.@"Op.Watch", .stay) },
    },
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .load, .do = .to(.@"Op.Load") },
            .{ .name = .@"load.stop", .do = .cancelOf(.@"Op.Load", .stay) },
            .{ .name = .@"stop.ask", .do = .to(.StopSync) },
        } },
        .{ .name = .StopSync, .kind = .dialog, .actions = &.{
            .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .back) },
            .{ .name = .keep, .do = .back },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Sync", .mode = .detached, .then = .stay, .cancellable = true, .effects = &.{.Write} },
        .{ .name = .@"Op.Fetch", .then = .stay, .cancellable = true, .effects = &.{.Work} },
        .{ .name = .@"Op.Load", .mode = .concurrent, .then = .stay, .cancellable = true, .effects = &.{.Write} },
        .{ .name = .@"Op.Watch", .mode = .concurrent, .then = .stay, .cancellable = true, .effects = &.{.Work} },
    },
    .effects = &.{ .{ .name = .Work }, .{ .name = .Write, .turn = .Disk } },
    .tasks = &.{.{ .name = .Reload, .op = .@"Op.Load" }},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator: each call asks for its effect once, and an
/// effect told to stop ends `Cancelled`.
const Core = struct {
    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Sync", .@"Op.Load" => .{ .Write = {} },
            .@"Op.Fetch", .@"Op.Watch" => .{ .Work = {} },
        };
        return switch (l) {
            inline else => |ended| switch (ended) {
                .result => .done,
                .failure => |e| .{ .fail = e },
            },
        };
    }

    pub fn execute(_: *Core, _: Allocator, comptime _: M.Effect, job: *S.Job) !void {
        if (job.told_to_stop) return job.fail(.Cancelled, "told to stop");
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{});
        }
    };
};

const Held = struct { id: u64, step: u32 };

/// The one call the last message made, handed out.
fn handed(rt: One) !Held {
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    return .{ .id = started[0].call.id, .step = started[0].step };
}

const cancelled: Rt.Outcome = .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } };

fn offers(ev: One.Event, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, ev.shown.actions, action) != null;
}

test "the action is offered while a call of its operation runs in the window, and not cancelling" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    // No sync runs: the dialog's Stop is absent, with no reason, and refused.
    var ev = rt.send(.@"stop.ask", {}, null);
    try expectEqual(.StopSync, rt.top().?.view);
    try expect(!offers(ev, .stop) and offers(ev, .keep));
    try expectEqual(0, ev.shown.withheld.len);
    const refused = rt.send(.stop, {}, null);
    try expectEqual(.not_available, refused.rejected.reason);
    _ = rt.send(.keep, {}, null);

    _ = rt.send(.sync, {}, null);
    const sync = try handed(rt);
    ev = rt.send(.@"stop.ask", {}, null);
    try expect(offers(ev, .stop));
    // Stop marks the call, as the driver's cancel does, and goes back at once.
    ev = rt.send(.stop, {}, null);
    try expectEqual(.Home, rt.top().?.view);
    try expect(rt.inner.isCancelling(sync.id));
    try expect(ev.shown.running[0].cancelling);
    // While it is cancelling, there is nothing more to stop.
    ev = rt.send(.@"stop.ask", {}, null);
    try expect(!offers(ev, .stop));
    _ = rt.send(.keep, {}, null);
    // The call ends by its quiet route.
    ev = rt.resolve(sync.id, sync.step, cancelled);
    try expectEqual(null, ev.shown.@"error");
    try expectEqual(0, ev.shown.running.len);
}

test "a call that ended leaves the action nothing to cancel" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.sync, {}, null);
    const sync = try handed(rt);
    _ = rt.send(.@"stop.ask", {}, null);
    const ev = rt.resolve(sync.id, sync.step, .{ .result = .Write });
    try expectEqual(.StopSync, rt.top().?.view);
    try expect(!offers(ev, .stop));
    try expectEqual(.not_available, rt.send(.stop, {}, null).rejected.reason);
}

test "one action cancels every call of the operation in the window, a task's among them" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    var ev = rt.start();
    try expect(!offers(ev, .@"load.stop"));
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    _ = rt.startTask(.Reload);
    // The task's load waits for the turn of `Write`, which the first load holds.
    try expectEqual(0, rt.takeStarted().len);
    // A second load replaces the first, which still holds the turn: it waits too.
    _ = rt.send(.load, {}, null);
    try expectEqual(0, rt.takeStarted().len);
    const running = rt.running(rt.inner.scratch.allocator());
    try expectEqual(2, running.len);
    const ids = [2]u64{ running[0].id, running[1].id };
    ev = rt.send(.@"load.stop", {}, null);
    try expectEqual(.Home, rt.top().?.view);
    // Neither had its effect handed out, so each step ended at once, `Cancelled`, by its quiet route.
    try expectEqual(0, ev.shown.running.len);
    try expectEqual(null, ev.shown.@"error");
    for (ids) |id| try expect(!rt.inner.isInFlight(id));
    // The first load's effect ends, and nothing waits for it.
    _ = rt.resolve(load.id, load.step, .{ .result = .Write });
    try expectEqual(0, rt.takeStarted().len);
}

test "the action marks a concurrent call and a task's call together" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    _ = rt.send(.sync, {}, null);
    // The sync waits for the turn of `Write`; the action leaves it alone.
    try expectEqual(0, rt.takeStarted().len);
    var ev = rt.send(.@"load.stop", {}, null);
    try expect(rt.inner.isCancelling(load.id));
    try expect(!offers(ev, .@"load.stop"));
    try expectEqual(2, ev.shown.running.len);
    // Its step ends `Cancelled`; then the sync takes the turn.
    ev = rt.resolve(load.id, load.step, cancelled);
    const sync = try handed(rt);
    try expectEqual(1, ev.shown.running.len);
    try expect(!ev.shown.running[0].cancelling);
    _ = rt.startTask(.Reload);
    // The task's load waits for the sync's turn, and is cancelled at once.
    ev = rt.send(.@"load.stop", {}, null);
    try expectEqual(1, ev.shown.running.len);
    try expectEqual(.@"Op.Sync", ev.shown.running[0].op);
    _ = rt.resolve(sync.id, sync.step, .{ .result = .Write });
}

test "a step that waits for the turn of its effect ends Cancelled at once" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    _ = rt.send(.sync, {}, null);
    try expectEqual(0, rt.takeStarted().len);
    _ = rt.send(.@"stop.ask", {}, null);
    const ev = rt.send(.stop, {}, null);
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(1, ev.shown.running.len);
    try expectEqual(.@"Op.Load", ev.shown.running[0].op);
    try expectEqual(null, ev.shown.@"error");
    _ = rt.resolve(load.id, load.step, .{ .result = .Write });
    try expectEqual(0, rt.takeStarted().len);
}

test "under a blocking call the action is busy" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    _ = rt.send(.fetch, {}, null);
    const fetch = try handed(rt);
    try expectEqual(.busy, rt.send(.@"load.stop", {}, null).rejected.reason);
    try expect(!rt.inner.isCancelling(load.id));
    // The progress's Cancel stops the fetch, as before.
    try expect(rt.cancel(fetch.id) == .shown);
    _ = rt.resolve(fetch.id, fetch.step, cancelled);
    _ = rt.resolve(load.id, load.step, .{ .result = .Write });
}

test "an app action cancels the calls made in no window" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    const r = rt.inner;
    _ = rt.start();
    try expect(!r.isAvailable(null, .@"watch.stop"));
    _ = r.send(null, .watch, {}, null);
    const watch = try handed(rt);
    // The window's own load is not the app's to cancel.
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    try expect(r.isAvailable(null, .@"watch.stop"));
    const ev = r.send(null, .@"watch.stop", {}, null);
    try expect(ev == .shown);
    try expect(r.isCancelling(watch.id) and !r.isCancelling(load.id));
    try expect(!r.isAvailable(null, .@"watch.stop"));
    _ = rt.resolve(watch.id, watch.step, cancelled);
    _ = rt.resolve(load.id, load.step, .{ .result = .Write });
}

/// What the shell of a host is told: each effect of its own told to stop, by its call's id.
const Stops = struct {
    ids: [8]std.atomic.Value(u64) = @splat(.init(0)),
    count: std.atomic.Value(usize) = .init(0),

    fn onEffect(_: ?*anyopaque, _: *const Rt.Request) void {}

    fn onEffectStop(ctx: ?*anyopaque, request_id: u64, _: u32) void {
        const s: *Stops = @ptrCast(@alignCast(ctx.?));
        s.ids[s.count.fetchAdd(1, .acq_rel)].store(request_id, .release);
    }

    fn told(s: *const Stops, id: u64) bool {
        for (s.ids[0..s.count.load(.acquire)]) |*x| if (x.load(.acquire) == id) return true;
        return false;
    }
};

test "a host tells the shell to stop the effect of each call the action cancels, before its event" {
    const Host = uim.host.Host(M);
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    var stops: Stops = .{};
    // No executor: the shell runs every effect.
    const host = try Host.create(gpa, io, rt, .{
        .ctx = &stops,
        .onEffect = Stops.onEffect,
        .onEffectStop = Stops.onEffectStop,
    });
    defer host.destroy();
    const driver = host.driver(.{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    defer driver.destroy();
    const main = (try driver.start()).?.shown.windows[0].id;
    const load = (try driver.send(main, .load, {}, null)).?.shown.running[0].id;
    // The calls that hold a slot come first.
    const sync = (try driver.send(main, .sync, {}, null)).?.shown.running[0].id;
    try expect(stops.count.load(.acquire) == 0);
    // The load's effect is the shell's, told to stop by the time the action's event comes; the
    // sync's waits for the load's turn, and its step ended `Cancelled` at once.
    _ = try driver.send(main, .@"stop.ask", {}, null);
    const ev = (try driver.send(main, .stop, {}, null)).?;
    try expectEqual(1, ev.shown.running.len);
    try expectEqual(load, ev.shown.running[0].id);
    try expect(!stops.told(sync) and !stops.told(load));
    const marked = (try driver.send(main, .@"load.stop", {}, null)).?;
    try expect(marked.shown.running[0].cancelling);
    try expect(stops.told(load));
    _ = try driver.resolve(load, 1, cancelled);
}

test "an exploration through a host reaches the actions that cancel and keeps every invariant" {
    // A session sends the action where a call runs; its host tells the executors of the calls it
    // cancels, and the world's effects told to stop end `Cancelled`.
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{
        .{ .action = .{ .view = .StopSync, .action = .stop } },
        .{ .action = .{ .view = .Home, .action = .@"load.stop" } },
    }) |p| for (found.coverage.reached) |r| {
        if (uim.typed.eql(r.point, p)) break;
    } else {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try found.coverage.writeMissed(&out.writer);
        std.debug.print("{s}", .{out.written()});
        return error.TestExpectedReached;
    };
}
