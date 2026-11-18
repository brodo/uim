//! Refused by `App.of`: an app core without words for the reasons its machine's conditions name.

const std = @import("std");
const uim = @import("uim");

const State = struct { on: bool = false };
const Off = enum { off };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .on, .reads = &.{.state(.on)}, .why = Off }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .stay, .when = .on }} }},
};

const conditions = struct {
    pub fn on(value: bool) uim.Holds(Off) {
        return if (value) .yes else .{ .no = .off };
    }
};

const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

const Core = struct {
    pub fn state(_: *const Core, _: std.mem.Allocator, _: []const Rt.Running) State {
        return .{};
    }
};

test {
    var core: Core = .{};
    _ = Rt.App.of(&core);
}
