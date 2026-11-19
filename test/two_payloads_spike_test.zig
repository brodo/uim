//! The spike of one route reached by two actions whose payloads differ: `open` with a `Doc`, a
//! name, and `openShared` with a `SharedDoc`, a name and its owner. Both go to `Open.Route`, which
//! leads to `Op.Open` at once, or, with edits, to `SaveFirstDialog`, whose actions lead to
//! `Op.Open` and `Op.SaveAndOpen`. The dialog and the operations declare `Target`, a name and an
//! optional owner, and take what each payload fills: the owner where `openShared` sent one, null
//! where `open` did, also after a dialog that held one was closed (ui-machine-format.md,
//! sections 3.2 and 4).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct { edited: bool = false };

/// A document of the user's own, by its name.
pub const Doc = struct { name: []const u8 };
/// A document someone shares, by its owner.
pub const SharedDoc = struct { owner: []const u8, name: []const u8 };
/// The document to open: its owner where it is shared.
pub const Target = struct { name: []const u8, owner: ?[]const u8 = null };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .hasEdits, .reads = &.{.state(.edited)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .open, .do = .to(.@"Open.Route"), .payload = Doc },
            .{ .name = .openShared, .do = .to(.@"Open.Route"), .payload = SharedDoc },
            .{ .name = .quit, .do = .quit },
        } },
        .{ .name = .SaveFirstDialog, .kind = .dialog, .params = Target, .actions = &.{
            .{ .name = .discard, .do = .to(.@"Op.Open") },
            .{ .name = .save, .do = .to(.@"Op.SaveAndOpen") },
            .{ .name = .cancel, .do = .back },
        } },
    },
    .routes = &.{.{
        .name = .@"Open.Route",
        .cases = &.{.{ .when = .hasEdits, .do = .to(.SaveFirstDialog) }},
        .otherwise = .to(.@"Op.Open"),
    }},
    .operations = &.{
        .{ .name = .@"Op.Open", .then = .to(.Home), .params = Target, .effects = &.{.Load} },
        .{ .name = .@"Op.SaveAndOpen", .then = .to(.Home), .params = Target, .effects = &.{ .Save, .Load } },
    },
    .effects = &.{ .{ .name = .Save }, .{ .name = .Load } },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const conditions = struct {
    pub fn hasEdits(edited: bool) bool {
        return edited;
    }
};

pub const M = uim.Compiled(machine);
const Rt = uim.runtime.Runtime(M);
/// The runtime driven as the host drives the one window of a machine that names none.
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    edited: bool = false,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .edited = c.edited };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        return switch (op) {
            .@"Op.Open" => if (last == null) .{ .Load = {} } else .done,
            .@"Op.SaveAndOpen" => if (last) |l| switch (l) {
                .Save => .{ .Load = {} },
                .Load => .done,
            } else .{ .Save = {} },
        };
    }
};

/// The last message started one call, of `op`, which holds `target`; its effects are answered
/// until it ends, back on `Home`.
fn expectCall(rt: One, op: M.Operation, target: Target) !void {
    const list = rt.takeStarted();
    if (list.len != 1) return error.TestExpectedOneCall;
    const call = list[0].call;
    try expectEqual(op, call.op);
    const held: Target = switch (call.params) {
        .@"Op.Open" => |p| p,
        .@"Op.SaveAndOpen" => |p| p,
    };
    try expectTarget(target, held);
    var request = list[0];
    while (true) {
        const result: M.Result = switch (request.waitsFor().?) {
            .Save => .Save,
            .Load => .Load,
        };
        _ = rt.resolve(request.call.id, request.step, .{ .result = result });
        const next = rt.takeStarted();
        if (next.len == 0) break;
        request = next[0];
    }
    try expectEqual(.Home, rt.top().?.view);
}

fn expectTarget(expected: Target, held: Target) !void {
    try expectEqualStrings(expected.name, held.name);
    if (expected.owner) |owner| try expectEqualStrings(owner, held.owner orelse return error.TestExpectedOwner);
    if (expected.owner == null) try expectEqual(null, held.owner);
}

/// `SaveFirstDialog` is the top view and holds `target`, and no call started.
fn expectDialog(rt: One, target: Target) !void {
    const top = rt.top() orelse return error.TestExpectedView;
    try expectEqual(.SaveFirstDialog, top.view);
    try expectTarget(target, top.params.SaveFirstDialog);
    try expectEqual(0, rt.takeStarted().len);
}

test "an operation a route leads to takes the params of whichever payload reached it" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();

    _ = rt.send(.openShared, .{ .owner = "ann", .name = "plan" }, null);
    try expectCall(rt, .@"Op.Open", .{ .name = "plan", .owner = "ann" });
    _ = rt.send(.open, .{ .name = "notes" }, null);
    try expectCall(rt, .@"Op.Open", .{ .name = "notes" });
}

test "a dialog a route leads to holds the params of whichever payload reached it, and hands them on" {
    var core: Core = .{ .edited = true };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();

    // A shared document: the dialog holds its owner, and each of its ways hands it on.
    _ = rt.send(.openShared, .{ .owner = "ann", .name = "plan" }, null);
    try expectDialog(rt, .{ .name = "plan", .owner = "ann" });
    _ = rt.send(.save, {}, null);
    try expectCall(rt, .@"Op.SaveAndOpen", .{ .name = "plan", .owner = "ann" });
    _ = rt.send(.openShared, .{ .owner = "ann", .name = "plan" }, null);
    _ = rt.send(.discard, {}, null);
    try expectCall(rt, .@"Op.Open", .{ .name = "plan", .owner = "ann" });

    // Closed without a call; the user's own document opens it again, with no owner left over,
    // and so do its ways.
    _ = rt.send(.openShared, .{ .owner = "bo", .name = "list" }, null);
    try expectDialog(rt, .{ .name = "list", .owner = "bo" });
    _ = rt.send(.cancel, {}, null);
    try expectEqual(.Home, rt.top().?.view);
    _ = rt.send(.open, .{ .name = "notes" }, null);
    try expectDialog(rt, .{ .name = "notes" });
    _ = rt.send(.save, {}, null);
    try expectCall(rt, .@"Op.SaveAndOpen", .{ .name = "notes" });
    _ = rt.send(.open, .{ .name = "notes" }, null);
    _ = rt.send(.discard, {}, null);
    try expectCall(rt, .@"Op.Open", .{ .name = "notes" });
}

test "the route is reached by both payloads, and the machine's context holds the owner as optional" {
    try expectEqual(?[]const u8, @FieldType(M.Context, "owner"));
    try expect(@hasField(M.Payload, "Doc") and @hasField(M.Payload, "SharedDoc"));
}
