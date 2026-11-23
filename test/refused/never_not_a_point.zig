//! Refused by the simulator: a maker that names, as a point no round can reach, a case of a route
//! that no place takes, which has no point.

const std = @import("std");
const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .conditions = &.{.{ .name = .never }},
    .holds = struct {
        pub fn never() bool {
            return false;
        }
    },
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .to(.Go) }} }},
    .routes = &.{.{ .name = .Go, .cases = &.{.{ .when = .never, .do = .home }}, .otherwise = .stay }},
};

const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);

const Core = struct {
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(_: *Core) void {}
};

const Make = struct {
    pub const never = [_]S.Point{.{ .case = .{ .route = .Go, .case = 0 } }};

    pub fn make(_: *const Make, _: std.mem.Allocator) !*Core {
        return error.Unused;
    }
};

test {
    const mk: Make = .{};
    _ = try S.exploreScheduled(std.testing.allocator, std.testing.io, &mk, &.{1}, .{ .rounds = 1, .messages = 1 });
}
