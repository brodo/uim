//! A view under another, and what holds for it.
//!
//! What it rests on: every open view's `requires` is checked after each message, from the top
//! down, and a view whose condition no longer holds is left where it is, the views over it
//! staying (ui-machine-format.md, section 3.3). `Home` rests on the item and gives way to
//! `Empty`; `Detail` goes back when its part goes, `Second` home when its own goes; `Swap` gives
//! way to `Replacement`, a dialog, and `Lost` to `Empty`, a main view; `Menu` rests on the item
//! as `Home` does, and goes back. `Op.Work`, detached, asks with `Ask` once its effect ends, as
//! `Op.Submit` does, a blocking call `Confirm` runs, which goes back once it ends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const gpa = std.testing.allocator;

/// What each view rests on.
pub const State = struct {
    item: bool = true,
    part: bool = true,
    second: bool = true,
    swap: bool = true,
    lost: bool = true,
};
pub const Which = enum { item, part, second, swap, lost };
pub const Gone = struct { which: Which };
pub const Question = struct { text: []const u8 };
pub const Done = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .hasItem, .reads = &.{.state(.item)} },
        .{ .name = .hasPart, .reads = &.{.state(.part)} },
        .{ .name = .hasSecond, .reads = &.{.state(.second)} },
        .{ .name = .hasSwap, .reads = &.{.state(.swap)} },
        .{ .name = .hasLost, .reads = &.{.state(.lost)} },
    },
    .holds = struct {
        pub fn hasItem(has: bool) bool {
            return has;
        }
        pub fn hasPart(has: bool) bool {
            return has;
        }
        pub fn hasSecond(has: bool) bool {
            return has;
        }
        pub fn hasSwap(has: bool) bool {
            return has;
        }
        pub fn hasLost(has: bool) bool {
            return has;
        }
    },
    .notifications = &.{.{ .name = .gone, .type = Gone }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .requires = .{ .holds = .hasItem, .otherwise = .to(.Empty) },
            .actions = &.{
                .{ .name = .detail, .do = .to(.Detail) },
                .{ .name = .first, .do = .to(.First) },
                .{ .name = .swap, .do = .to(.Swap) },
                .{ .name = .lost, .do = .to(.Lost) },
                .{ .name = .menu, .do = .to(.Menu) },
                .{ .name = .work, .do = .to(.@"Op.Work") },
                .{ .name = .confirm, .do = .to(.Confirm) },
            },
        },
        .{ .name = .Empty, .kind = .main },
        .{
            .name = .Confirm,
            .kind = .dialog,
            .actions = &.{ .{ .name = .submit, .do = .to(.@"Op.Submit") }, .{ .name = .done, .do = .back } },
        },
        .{
            .name = .Detail,
            .kind = .dialog,
            .requires = .{ .holds = .hasPart, .otherwise = .back },
            .actions = &.{ .{ .name = .more, .do = .to(.More) }, .{ .name = .done, .do = .back } },
        },
        .{ .name = .More, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{
            .name = .First,
            .kind = .dialog,
            .actions = &.{ .{ .name = .second, .do = .to(.Second) }, .{ .name = .done, .do = .back } },
        },
        .{
            .name = .Second,
            .kind = .dialog,
            .requires = .{ .holds = .hasSecond, .otherwise = .home },
            .actions = &.{ .{ .name = .more, .do = .to(.More) }, .{ .name = .done, .do = .back } },
        },
        .{
            .name = .Swap,
            .kind = .dialog,
            .requires = .{ .holds = .hasSwap, .otherwise = .to(.Replacement) },
            .actions = &.{ .{ .name = .more, .do = .to(.More) }, .{ .name = .done, .do = .back } },
        },
        .{ .name = .Replacement, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{
            .name = .Lost,
            .kind = .dialog,
            .requires = .{ .holds = .hasLost, .otherwise = .to(.Empty) },
            .actions = &.{
                .{ .name = .tip, .do = .to(.Tip) },
                .{ .name = .work, .do = .to(.@"Op.Work") },
                .{ .name = .done, .do = .back },
            },
        },
        .{ .name = .Tip, .kind = .popover, .actions = &.{.{ .name = .dismiss, .do = .back }} },
        .{
            .name = .Menu,
            .kind = .menu,
            .requires = .{ .holds = .hasItem, .otherwise = .back },
            .actions = &.{.{ .name = .dismiss, .do = .back }},
        },
        .{
            .name = .Ask,
            .kind = .dialog,
            .params = Question,
            .actions = &.{ .{ .name = .yes, .do = .answer }, .{ .name = .no, .do = .cancel } },
        },
    },
    .operations = &.{
        .{
            .name = .@"Op.Work",
            .mode = .detached,
            .then = .stay,
            .cancellable = true,
            .effects = &.{.Work},
            .asks = &.{.Ask},
        },
        .{
            .name = .@"Op.Submit",
            .mode = .blocking,
            .then = .back,
            .cancellable = true,
            .effects = &.{.Work},
            .asks = &.{.Ask},
        },
    },
    .effects = &.{.{ .name = .Work, .result = Done }},
    .errors = &.{
        .{ .name = .Cancelled, .do = .stay, .quiet = true },
        .{ .name = .Failed, .do = .stay },
        .{ .name = .any, .do = .stay },
    },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

/// A view opened or closed, as the app core hears it.
const Heard = struct { open: bool, view: M.View };

const Core = struct {
    state_now: State = .{},
    heard: [32]Heard = undefined,
    count: usize = 0,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return c.state_now;
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (data.which) {
            inline else => |which| @field(c.state_now, @tagName(which)) = false,
        }
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        c.heard[c.count] = .{ .open = true, .view = view };
        c.count += 1;
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        c.heard[c.count] = .{ .open = false, .view = view };
        c.count += 1;
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Work = {} };
        return switch (l) {
            .asked => .done,
            .Work => |ended| switch (ended) {
                .result => .{ .ask = .{ .Ask = .{ .text = "Go on?" } } },
                .failure => |e| .{ .fail = e },
            },
        };
    }

    /// What the app core heard since `from`.
    fn since(c: *const Core, from: usize) []const Heard {
        return c.heard[from..c.count];
    }
};

fn started(core: *Core) !One {
    const rt = One.create(gpa, .of(core));
    try expect(rt.start() == .shown);
    return rt;
}

/// The views of the stack, the bottom one first.
fn stackOf(rt: One, buffer: []M.View) []const M.View {
    for (0..rt.depth()) |i| buffer[i] = rt.frameAt(i).view;
    return buffer[0..rt.depth()];
}

fn expectStack(rt: One, expected: []const M.View) !void {
    var buffer: [M.max_depth]M.View = undefined;
    try expectEqualSlices(M.View, expected, stackOf(rt, &buffer));
}

fn gone(rt: One, which: Which) One.Event {
    return rt.notify(.{ .gone = .{ .which = which } });
}

test "a dialog under another that goes back is taken out, and the one over it stays over the main view" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, {}, null);
    _ = rt.send(.more, {}, null);
    try expectStack(rt, &.{ .Home, .Detail, .More });
    const revision = rt.revisionOf().?;
    const from = core.count;
    try expect(gone(rt, .part) == .shown);
    try expectStack(rt, &.{ .Home, .More });
    try expectEqualSlices(Heard, &.{.{ .open = false, .view = .Detail }}, core.since(from));
    try expect(rt.revisionOf().? != revision);
    // What the shell sent for the stack that was is stale.
    const refused = rt.send(.done, {}, revision);
    try expect(refused == .rejected);
    try expectEqual(.stale, refused.rejected.reason);
}

test "a dialog under another that goes home is taken out with the views between it and the main view" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.first, {}, null);
    _ = rt.send(.second, {}, null);
    _ = rt.send(.more, {}, null);
    try expectStack(rt, &.{ .Home, .First, .Second, .More });
    const from = core.count;
    _ = gone(rt, .second);
    try expectStack(rt, &.{ .Home, .More });
    const heard: []const Heard = &.{ .{ .open = false, .view = .Second }, .{ .open = false, .view = .First } };
    try expectEqualSlices(Heard, heard, core.since(from));
}

test "a main view under a dialog gives way to the main view it names, under the dialog" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, {}, null);
    const from = core.count;
    _ = gone(rt, .item);
    try expectStack(rt, &.{ .Empty, .Detail });
    const heard: []const Heard = &.{ .{ .open = false, .view = .Home }, .{ .open = true, .view = .Empty } };
    try expectEqualSlices(Heard, heard, core.since(from));
    // The dialog goes back to the main view that took the place.
    _ = rt.send(.done, {}, null);
    try expectStack(rt, &.{.Empty});
}

test "a dialog under another gives way to the dialog it names, in its place" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.swap, {}, null);
    _ = rt.send(.more, {}, null);
    _ = gone(rt, .swap);
    try expectStack(rt, &.{ .Home, .Replacement, .More });
    _ = rt.send(.done, {}, null);
    try expectStack(rt, &.{ .Home, .Replacement });
}

test "a dialog under a popover whose otherwise names a main view gives way to it, with the whole stack" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.lost, {}, null);
    _ = rt.send(.tip, {}, null);
    try expectStack(rt, &.{ .Home, .Lost, .Tip });
    _ = gone(rt, .lost);
    try expectStack(rt, &.{.Empty});
}

test "a question of a call stays on top of a view under it that is left" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    // Under the question, the main view gives way to the one it names.
    _ = rt.send(.work, {}, null);
    const work = rt.takeStarted()[0];
    _ = rt.resolve(work.call.id, work.step, .{ .result = .{ .Work = .{} } });
    try expectStack(rt, &.{ .Home, .Ask });
    _ = gone(rt, .item);
    try expectStack(rt, &.{ .Empty, .Ask });
    _ = rt.send(.yes, {}, null);
    try expectStack(rt, &.{.Empty});
}

test "a question of a call stays on top where a dialog under it gives way to a main view" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.lost, {}, null);
    _ = rt.send(.work, {}, null);
    const work = rt.takeStarted()[0];
    _ = rt.resolve(work.call.id, work.step, .{ .result = .{ .Work = .{} } });
    try expectStack(rt, &.{ .Home, .Lost, .Ask });
    _ = gone(rt, .lost);
    try expectStack(rt, &.{ .Empty, .Ask });
}

test "a view under a blocking call stays while it waits, and is left once the call asks" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.confirm, {}, null);
    _ = rt.send(.submit, {}, null);
    const submit = rt.takeStarted()[0];
    // While the window waits for the call, nothing moves.
    _ = gone(rt, .item);
    try expectStack(rt, &.{ .Home, .Confirm });
    // The call asks: the window waits for the person, and the view whose ground went is left
    // under the dialog and the question.
    _ = rt.resolve(submit.call.id, submit.step, .{ .result = .{ .Work = .{} } });
    try expectStack(rt, &.{ .Empty, .Confirm, .Ask });
    // The answer ends the call, which goes back from the dialog to the main view in its place.
    _ = rt.send(.yes, {}, null);
    try expectStack(rt, &.{.Empty});
}

test "a view under a blocking call is left once the call ends" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.confirm, {}, null);
    _ = rt.send(.submit, {}, null);
    const submit = rt.takeStarted()[0];
    _ = gone(rt, .item);
    try expectStack(rt, &.{ .Home, .Confirm });
    // The call fails, and its error leaves the dialog where it is, over the main view in the
    // place of the one whose ground went.
    _ = rt.resolve(submit.call.id, submit.step, .{ .failure = .{ .name = .Failed, .cause = "failed" } });
    try expectStack(rt, &.{ .Empty, .Confirm });
}

test "a view over another that rests on the same ground leaves first, by its own requires" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.menu, {}, null);
    const from = core.count;
    _ = gone(rt, .item);
    try expectStack(rt, &.{.Empty});
    try expectEqualSlices(Heard, &.{
        .{ .open = false, .view = .Menu },
        .{ .open = false, .view = .Home },
        .{ .open = true, .view = .Empty },
    }, core.since(from));
}

test "the stacks a window can hold count those a view left under others makes" {
    try expectEqual(null, uim.stacks.problem(M));
    const listing = uim.stacks.listing(M, .{});
    for ([_][]const M.View{
        &.{ .Home, .More },
        &.{ .Empty, .Detail },
        &.{ .Home, .Replacement, .More },
        &.{ .Empty, .Ask },
    }) |stack| {
        var views: [M.max_depth]u16 = undefined;
        for (views[0..stack.len], stack) |*i, v| i.* = @backingInt(v);
        try expect(listing.holds(0, views[0..stack.len]));
    }
}
