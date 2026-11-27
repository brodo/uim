//! A dialog the model opens, over whatever the window shows, with the `requires` there are (spike
//! for docs/adr/proposed/a-dialog-opens-over-the-window-when-the-model-says-so.md). A notification
//! says that something is due, such as a document changed on disk; `Alert` asks what to do about it.
//! `Home` requires that nothing is due, and leaves to `Alert` otherwise; `Alert` requires that it is,
//! and goes back otherwise. `Menu` has no `requires`, and `Detail` has one of its own.
//!
//! - Over the main view the dialog opens from the notification, in the message that brought it.
//! - Over a menu without the `requires` it waits until the menu closes; over a view whose one
//!   `requires` rests on something else it waits too.
//! - Left by going back while the model still says so, it opens again at once; an action that
//!   changes the model leaves it.
//! - Under a blocking call nothing moves: it opens when the call ends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct { due: bool = false, item: bool = true };
pub const Nothing = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .nothingDue, .reads = &.{.state(.due)} },
        .{ .name = .due, .reads = &.{.state(.due)} },
        .{ .name = .hasItem, .reads = &.{.state(.item)} },
    },
    .holds = struct {
        pub fn nothingDue(is: bool) bool {
            return !is;
        }
        pub fn due(is: bool) bool {
            return is;
        }
        pub fn hasItem(has: bool) bool {
            return has;
        }
    },
    .notifications = &.{
        .{ .name = .changed, .type = Nothing },
        .{ .name = .removed, .type = Nothing },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .requires = .{ .holds = .nothingDue, .otherwise = .to(.Alert) },
            .actions = &.{
                .{ .name = .menu, .do = .to(.Menu) },
                .{ .name = .detail, .do = .to(.Detail) },
                .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            },
        },
        .{ .name = .Menu, .kind = .menu, .actions = &.{.{ .name = .dismiss, .do = .back }} },
        .{
            .name = .Detail,
            .kind = .dialog,
            .requires = .{ .holds = .hasItem, .otherwise = .back },
            .actions = &.{.{ .name = .done, .do = .back }},
        },
        .{
            .name = .Alert,
            .kind = .dialog,
            .requires = .{ .holds = .due, .otherwise = .back },
            .actions = &.{
                .{ .name = .reload, .do = .to(.@"Op.Settle") },
                .{ .name = .later, .do = .back },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Fetch", .then = .stay, .effects = &.{.Work} },
        .{ .name = .@"Op.Settle", .mode = .concurrent, .then = .stay },
    },
    .effects = &.{.{ .name = .Work }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    due: bool = false,
    item: bool = true,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .due = c.due, .item = c.item };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {
        switch (kind) {
            .changed => c.due = true,
            .removed => c.item = false,
        }
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Settle" => {
                c.due = false;
                return .done;
            },
            .@"Op.Fetch" => return if (last == null) .{ .Work = {} } else .done,
        }
    }
};

fn started(core: *Core) One {
    const rt = One.create(gpa, .of(core));
    _ = rt.start();
    return rt;
}

test "over the main view the dialog opens in the message that says so" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.notify(.{ .changed = .{} });
    try expectEqual(.Alert, rt.top().?.view);
    try expectEqual(2, rt.depth());
}

test "over a menu without the requires it waits until the menu closes" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.menu, {}, null);
    _ = rt.notify(.{ .changed = .{} });
    try expectEqual(.Menu, rt.top().?.view);
    _ = rt.send(.dismiss, {}, null);
    try expectEqual(.Alert, rt.top().?.view);
}

test "over a view whose one requires rests on something else it waits" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, {}, null);
    _ = rt.notify(.{ .changed = .{} });
    try expectEqual(.Detail, rt.top().?.view);
    // Its own requires closes it, and the dialog opens from the view under it.
    _ = rt.notify(.{ .removed = .{} });
    try expectEqual(.Alert, rt.top().?.view);
}

test "left by going back while the model says so, it opens again; a change of the model leaves it" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.notify(.{ .changed = .{} });
    _ = rt.send(.later, {}, null);
    try expectEqual(.Alert, rt.top().?.view);
    _ = rt.send(.reload, {}, null);
    try expectEqual(.Home, rt.top().?.view);
    try expect(!core.due);
}

test "under a blocking call nothing moves: it opens when the call ends" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.fetch, {}, null);
    const work = rt.takeStarted()[0];
    const id = work.call.id;
    const step = work.step;
    _ = rt.notify(.{ .changed = .{} });
    try expectEqual(.Home, rt.top().?.view);
    _ = rt.resolve(id, step, .{ .result = .Work });
    try expectEqual(.Alert, rt.top().?.view);
}
