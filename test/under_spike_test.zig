//! The spike of what holds for a view under another: what it offers, and what it rests on. `Home`
//! is a main view that rests on an item and offers Save while there are changes, and Rename where
//! the item selected is not locked, which the app core gives it. `Options` is a popover whose
//! Toggle makes changes; `Detail` is a dialog of an item that offers Rename where that item is not
//! locked, and opens `Options` over itself.
//!
//! - The `when` of an action of a view under another reads from that view's own entry, with the
//!   machine's compiled conditions, the runtime's answers and the app core's `given` hook: what
//!   it gives is what the view offers once what is over it closes, and it follows a change made
//!   in the popover, where the last event that had the view on top does not.
//! - An action of the view under a popover is refused today; the popover closed first, it is
//!   taken. That is the sequence one message would make.
//! - A `requires` of a view under a dialog reads from its own entry, and stops holding while the
//!   dialog is on top; the runtime leaves the view only once it is on top again.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const assert = std.debug.assert;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct { item: bool = true, dirty: bool = false };
pub const Item = struct { id: u32 };
pub const Selected = struct { id: ?u32 = null };
pub const Nothing = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .projections = &.{.{ .name = .locked, .of = .param(.id), .type = bool }},
    .conditions = &.{
        .{ .name = .hasItem, .reads = &.{.state(.item)} },
        .{ .name = .dirty, .reads = &.{.state(.dirty)} },
        .{ .name = .canRename, .reads = &.{ .param(.id), .projection(.locked) } },
    },
    .holds = struct {
        pub fn hasItem(has: bool) bool {
            return has;
        }
        pub fn dirty(is: bool) bool {
            return is;
        }
        pub fn canRename(id: ?u32, locked: ?bool) bool {
            return id != null and locked != true;
        }
    },
    .notifications = &.{
        .{ .name = .removed, .type = Nothing },
        .{ .name = .select, .type = Selected },
        .{ .name = .lock, .type = Item },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .requires = .{ .holds = .hasItem, .otherwise = .to(.Empty) },
            .actions = &.{
                .{ .name = .save, .do = .stay, .when = .dirty },
                .{ .name = .options, .do = .to(.Options) },
                .{ .name = .detail, .do = .to(.Detail), .payload = Item },
                .{ .name = .rename, .do = .stay, .when = .canRename, .given = Selected },
            },
        },
        .{
            .name = .Options,
            .kind = .popover,
            .actions = &.{
                .{ .name = .toggle, .do = .to(.@"Op.Toggle") },
                .{ .name = .dismiss, .do = .back },
            },
        },
        .{
            .name = .Detail,
            .kind = .dialog,
            .params = Item,
            .actions = &.{
                .{ .name = .rename, .do = .stay, .when = .canRename },
                .{ .name = .options, .do = .to(.Options) },
                .{ .name = .done, .do = .back },
            },
        },
        .{ .name = .Empty, .kind = .main, .actions = &.{} },
    },
    .operations = &.{.{ .name = .@"Op.Toggle", .then = .stay }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    item: bool = true,
    dirty: bool = false,
    selected: ?u32 = null,
    locked: ?u32 = null,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .item = c.item, .dirty = c.dirty };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (kind) {
            .removed => c.item = false,
            .select => c.selected = data.id,
            .lock => c.locked = data.id,
        }
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), _: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Toggle" => {
                c.dirty = !c.dirty;
                return .done;
            },
        }
    }

    pub fn given(
        c: *const Core,
        _: Allocator,
        comptime view: ?M.View,
        comptime action: M.Action,
        _: ?M.WindowRef,
        _: M.GivenParamsOf(view),
        _: []const Rt.Running,
    ) M.GivenOf(view, action) {
        return switch (action) {
            .rename => .{ .id = c.selected },
            else => comptime unreachable,
        };
    }

    pub fn project(
        c: *const Core,
        _: Allocator,
        comptime p: M.Projection,
        _: ?M.WindowRef,
        id: M.ArgumentOf(p),
        _: []const Rt.Running,
    ) M.AnswerOf(p) {
        return switch (p) {
            .locked => c.locked == id,
        };
    }
};

fn started(core: *Core) One {
    const rt = One.create(gpa, .of(core));
    _ = rt.start();
    return rt;
}

/// What a condition of the view at `index` of the stack reads: its own view, params and error,
/// the live state, the runtime's answers of the projections, and what the app core's `given`
/// hook gives an action of it, asked with its params.
const Below = struct {
    state: *const State,
    view: ?M.View,
    params: M.ViewParams,
    @"error": ?Rt.ErrorInfo,
    answers: Answers,
    window: ?Unread,
    given: Given,

    const Answers = struct {
        rt: One,
        pub fn answer(x: Answers, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
            return x.rt.answer(p, argument);
        }
    };

    /// No condition of the machine reads the window's state.
    const Unread = struct {};

    const Given = struct {
        core: *const Core,
        params: M.ViewParams,
        pub fn of(x: Given, comptime view: ?M.View, comptime action: M.Action) M.GivenOf(view, action) {
            const params = @field(x.params, @tagName(view.?));
            return x.core.given(undefined, view, action, null, params, &.{});
        }
    };

    fn at(rt: One, core: *const Core, index: usize) Below {
        const frame = rt.frameAt(index);
        return .{
            .state = rt.state(),
            .view = frame.view,
            .params = frame.params,
            .@"error" = frame.errorInfo(),
            .answers = .{ .rt = rt },
            .window = null,
            .given = .{ .core = core, .params = frame.params },
        };
    }
};

/// The place of `action` among the actions of `view`, as the machine lists them.
fn placeOf(comptime view: M.View, comptime action: M.Action) usize {
    inline for (machine.views) |v| if (comptime std.mem.eql(u8, @tagName(v.name), @tagName(view))) {
        inline for (v.actions, 0..) |a, i| {
            if (comptime std.mem.eql(u8, @tagName(a.name), @tagName(action))) return i;
        }
    };
    comptime unreachable;
}

/// Does the view at `index` of the stack, `view`, offer `action` by its own condition?
fn offers(rt: One, core: *const Core, index: usize, comptime view: M.View, comptime action: M.Action) bool {
    assert(rt.frameAt(index).view == view);
    const cx = Below.at(rt, core, index);
    return M.conditions.verdict(.{ .view = view }, placeOf(view, action), cx) == .yes;
}

test "the offer of a view under a popover, read from its own entry, follows a change made in the popover" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.options, {}, null);
    try expectEqual(.Options, rt.top().?.view);
    // As the last event with Home on top said: no Save.
    try expect(!offers(rt, &core, 0, .Home, .save));
    _ = rt.send(.toggle, {}, null);
    try expectEqual(.Options, rt.top().?.view);
    // Home's own entry offers Save now, which that event did not; the window's actions are the
    // popover's.
    try expect(offers(rt, &core, 0, .Home, .save));
    try expect(!rt.isAvailable(.save));
    _ = rt.send(.dismiss, {}, null);
    try expect(rt.isAvailable(.save));
}

test "what the app core gives an action of a view under a popover is asked with that view's params" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.options, {}, null);
    try expect(!offers(rt, &core, 0, .Home, .rename));
    _ = rt.notify(.{ .select = .{ .id = 4 } });
    try expect(offers(rt, &core, 0, .Home, .rename));
    _ = rt.notify(.{ .lock = .{ .id = 4 } });
    try expect(!offers(rt, &core, 0, .Home, .rename));
    _ = rt.send(.dismiss, {}, null);
    try expect(!rt.isAvailable(.rename));
    _ = rt.notify(.{ .lock = .{ .id = 5 } });
    try expect(rt.isAvailable(.rename));
}

test "a dialog under a popover offers what its own params say" {
    var core: Core = .{ .locked = 3 };
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, .{ .id = 2 }, null);
    _ = rt.send(.options, {}, null);
    try expectEqual(3, rt.depth());
    try expect(offers(rt, &core, 1, .Detail, .rename));
    _ = rt.send(.dismiss, {}, null);
    _ = rt.send(.done, {}, null);
    _ = rt.send(.detail, .{ .id = 3 }, null);
    _ = rt.send(.options, {}, null);
    try expect(!offers(rt, &core, 1, .Detail, .rename));
}

test "an action of the view under a popover is refused; with the popover closed first it is taken" {
    var core: Core = .{ .dirty = true };
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.options, {}, null);
    const refused = rt.send(.save, {}, null);
    // The top view takes no such action.
    try expect(refused == .rejected);
    try expectEqual(.no_such_action, refused.rejected.reason);
    try expectEqual(.Options, rt.top().?.view);
    _ = rt.send(.dismiss, {}, null);
    const taken = rt.send(.save, {}, null);
    try expect(taken == .shown);
    try expectEqual(.Home, rt.top().?.view);
}

test "a requires of a view under a dialog stops holding, and is left only once the view is on top" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, .{ .id = 1 }, null);
    try expect(M.conditions.requires(.Home, Below.at(rt, &core, 0)));
    _ = rt.notify(.{ .removed = .{} });
    // Read from its own entry, Home's ground is gone; it stays under the dialog.
    try expect(!M.conditions.requires(.Home, Below.at(rt, &core, 0)));
    try expectEqual(.Detail, rt.top().?.view);
    try expectEqual(.Home, rt.frameAt(0).view);
    _ = rt.send(.done, {}, null);
    try expectEqual(.Empty, rt.top().?.view);
    try expectEqual(1, rt.depth());
}
