//! Refused by Zig's compiler: an app core whose `whyNot` has no words for a reason of a condition.

const std = @import("std");
const uim = @import("uim");

const State = struct { door: Door = .open };
const Door = enum { open, shut, locked };
const Closed = enum { shut, locked };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .canEnter, .reads = &.{.state(.door)}, .why = Closed }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .enter, .do = .stay, .when = .canEnter }} }},
};

const conditions = struct {
    pub fn canEnter(door: Door) uim.Holds(Closed) {
        return switch (door) {
            .open => .yes,
            .shut => .{ .no = .shut },
            .locked => .{ .no = .locked },
        };
    }
};

const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

const Core = struct {
    pub fn state(_: *const Core, _: std.mem.Allocator, _: []const Rt.Running) State {
        return .{ .door = .shut };
    }

    pub fn whyNot(
        _: *const Core,
        _: std.mem.Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        reason: M.ReasonOf(condition),
        _: M.Action,
    ) []const u8 {
        return switch (reason) {
            .shut => "The door is shut",
        };
    }
};

test {
    var core: Core = .{};
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    _ = rt.start();
}
