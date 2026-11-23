//! Refused by the simulator: a maker that names a point twice as one no round can reach.

const std = @import("std");
const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main }},
};

const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);

const Core = struct {
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(_: *Core) void {}
};

const Make = struct {
    pub const never = [_]S.Point{ .changed, .changed };

    pub fn make(_: *const Make, _: std.mem.Allocator) !*Core {
        return error.Unused;
    }
};

test {
    const mk: Make = .{};
    _ = try S.exploreScheduled(std.testing.allocator, std.testing.io, &mk, &.{1}, .{ .rounds = 1, .messages = 1 });
}
