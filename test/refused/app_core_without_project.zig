//! Refused by `App.of`: an app core without the `project` hook for the projections its machine declares.

const std = @import("std");
const uim = @import("uim");

const Item = struct { id: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .projections = &.{.{ .name = .movable, .of = .param(.id), .type = bool }},
    .conditions = &.{.{ .name = .movable, .reads = &.{.projection(.movable)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Menu), .payload = Item }} },
        .{ .name = .Menu, .kind = .menu, .params = Item, .actions = &.{
            .{ .name = .move, .do = .back, .when = .movable },
        } },
    },
};

const conditions = struct {
    pub fn movable(value: bool) bool {
        return value;
    }
};

const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

const Core = struct {
    pub fn state(_: *const Core, _: std.mem.Allocator, _: []const Rt.Running) M.State {
        return .{};
    }
};

test {
    var core: Core = .{};
    _ = Rt.App.of(&core);
}
