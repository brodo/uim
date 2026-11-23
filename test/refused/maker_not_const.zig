//! Refused by the simulator: an exploration handed a maker it may change, which several seeds
//! would make their cores of at once.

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

/// It counts the cores it made.
const Make = struct {
    made: usize = 0,

    pub fn make(mk: *Make, _: std.mem.Allocator) !*Core {
        mk.made += 1;
        return error.Unused;
    }
};

test {
    var mk: Make = .{};
    _ = try S.exploreScheduled(std.testing.allocator, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 1, .messages = 1 });
}
