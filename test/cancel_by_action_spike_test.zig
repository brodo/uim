//! What an action that cancels the calls of an operation would do, done today with the messages
//! there are (spike for docs/adr/proposed/an-action-cancels-the-calls-of-an-operation.md). `Op.Sync`
//! is detached and `Op.Fetch` blocking, `Op.Load` concurrent and run by the task `Reload` too, all
//! cancellable. `Home` offers `stop.ask` while a call of `Op.Sync` can be cancelled, a condition
//! the app core works out from the calls in flight; it opens `StopSync`, "Stop syncing?", whose
//! `stop` can only go back.
//!
//! - The cancel a dialog is about takes two messages: the driver's `cancel(id)`, with the id the
//!   shell read from the call's entry, and the dialog's action. The condition that offers the
//!   question follows the mark, from what `state` is handed.
//! - Between the two the call may end: the late cancel is ignored, and the action goes back.
//! - The calls of one operation in a window are a concurrent call and a task's call at most; each
//!   is cancelled by its id, as a call in the slot is.
//! - Under a blocking call no action of a view is taken, and the driver's cancel is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct { sync_cancellable: bool = false };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .syncCancellable, .reads = &.{.state(.sync_cancellable)} }},
    .holds = struct {
        pub fn syncCancellable(yes: bool) bool {
            return yes;
        }
    },
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .load, .do = .to(.@"Op.Load") },
            .{ .name = .@"stop.ask", .do = .to(.StopSync), .when = .syncCancellable },
        } },
        .{
            .name = .StopSync,
            .kind = .dialog,
            .actions = &.{
                // What it would be: `.cancelOf(.@"Op.Sync", .back)`.
                .{ .name = .stop, .do = .back },
                .{ .name = .keep, .do = .back },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Sync", .mode = .detached, .then = .stay, .cancellable = true, .effects = &.{.Work} },
        .{ .name = .@"Op.Fetch", .then = .stay, .cancellable = true, .effects = &.{.Work} },
        .{ .name = .@"Op.Load", .mode = .concurrent, .then = .stay, .cancellable = true, .effects = &.{.Work} },
    },
    .effects = &.{.{ .name = .Work }},
    .tasks = &.{.{ .name = .Reload, .op = .@"Op.Load" }},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    ended: usize = 0,

    /// A call of `Op.Sync` that can be cancelled: the runtime's rule for a cancel, written again.
    pub fn state(_: *const Core, _: Allocator, running: []const Rt.Running) State {
        for (running) |r| if (r.op == .@"Op.Sync" and r.cancellable and !r.cancelling) {
            return .{ .sync_cancellable = true };
        };
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Work = {} };
        c.ended += 1;
        return switch (l.Work) {
            .result => .done,
            .failure => |e| .{ .fail = e },
        };
    }
};

const Held = struct { id: u64, step: u32 };

fn handed(rt: One) !Held {
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    return .{ .id = started[0].call.id, .step = started[0].step };
}

const cancelled: Rt.Outcome = .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } };

test "a dialog about a detached call cancels it in two messages: the driver's cancel and its action" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    try expect(!rt.isAvailable(.@"stop.ask"));
    _ = rt.send(.sync, {}, null);
    const sync = try handed(rt);
    try expect(rt.isAvailable(.@"stop.ask"));
    _ = rt.send(.@"stop.ask", {}, null);
    try expectEqual(.StopSync, rt.top().?.view);

    // Stop: the shell cancels the call it read from the entry, then sends the dialog's action.
    _ = rt.cancel(sync.id);
    _ = rt.send(.stop, {}, null);
    try expectEqual(.Home, rt.top().?.view);
    // The condition follows the mark, as the availability of the action would.
    try expect(!rt.isAvailable(.@"stop.ask"));
    const ended = rt.resolve(sync.id, sync.step, cancelled);
    try expectEqual(null, ended.shown.@"error");
    try expectEqual(0, ended.shown.running.len);
}

test "between the two messages the call may end: the late cancel is ignored" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.sync, {}, null);
    const sync = try handed(rt);
    _ = rt.send(.@"stop.ask", {}, null);
    _ = rt.resolve(sync.id, sync.step, .{ .result = .Work });
    // The dialog stays over a call that ended; its action and the late cancel change nothing else.
    try expectEqual(.StopSync, rt.top().?.view);
    try expect(rt.cancel(sync.id) == .shown);
    _ = rt.send(.stop, {}, null);
    try expectEqual(.Home, rt.top().?.view);
}

test "the calls of one operation in a window: a concurrent call and a task's, each cancelled by its id" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.load, {}, null);
    const load = try handed(rt);
    _ = rt.startTask(.Reload);
    const reload = try handed(rt);
    // A second load replaces the first, which a task's call never is.
    _ = rt.send(.load, {}, null);
    const newer = try handed(rt);
    const running = rt.running(rt.inner.scratch.allocator());
    try expectEqual(2, running.len);
    for (running) |r| try expectEqual(.@"Op.Load", r.op);
    for ([_]Held{ newer, reload }) |h| {
        try expect(rt.cancel(h.id) == .shown);
        try expect(rt.isCancelling(h.id));
    }
    _ = rt.resolve(load.id, load.step, .{ .result = .Work });
    _ = rt.resolve(newer.id, newer.step, cancelled);
    const ended = rt.resolve(reload.id, reload.step, cancelled);
    try expectEqual(0, ended.shown.running.len);
}

test "under a blocking call no action of a view is taken, and the driver's cancel is" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.fetch, {}, null);
    const fetch = try handed(rt);
    const refused = rt.send(.load, {}, null);
    try expectEqual(.busy, refused.rejected.reason);
    try expect(rt.cancel(fetch.id) == .shown);
    try expect(rt.isCancelling(fetch.id));
    _ = rt.resolve(fetch.id, fetch.step, cancelled);
    try expectEqual(.Home, rt.top().?.view);
}
