//! Refused by the simulator: a maker that names, as a point no round can reach, a reason a relation
//! rules out with the view's `requires`, which has no point; the message names what rules it out.

const std = @import("std");
const uim = @import("uim");

const Withheld = enum { off, locked };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct { on: bool = false, locked: bool = false },
    .conditions = &.{
        .{ .name = .canGo, .reads = &.{ .state(.on), .state(.locked) }, .why = Withheld },
        .{ .name = .isOn, .reads = &.{.state(.on)} },
        .{ .name = .onUnlocked, .reads = &.{ .state(.on), .state(.locked) } },
    },
    .holds = struct {
        pub fn canGo(on: bool, locked: bool) uim.Holds(Withheld) {
            if (locked) return .{ .no = .locked };
            return if (on) .yes else .{ .no = .off };
        }
        pub fn isOn(on: bool) bool {
            return on;
        }
        pub fn onUnlocked(on: bool, locked: bool) bool {
            return !on or !locked;
        }
    },
    .relations = &.{.{ .always = .onUnlocked }},
    .global = &.{.{ .name = .go, .do = .stay, .when = .canGo }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .global = true, .actions = &.{.{ .name = .on, .do = .to(.On) }} },
        .{
            .name = .On,
            .kind = .main,
            .global = true,
            .requires = .{ .holds = .isOn, .otherwise = .to(.Home) },
            .actions = &.{.{ .name = .home, .do = .to(.Home) }},
        },
    },
};

const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);

const Core = struct {
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(_: *Core) void {}
};

const Make = struct {
    pub const never = [_]S.Point{.{ .reason = .{ .view = .On, .reason = .{ .canGo = .locked } } }};

    pub fn make(_: *const Make, _: std.mem.Allocator) !*Core {
        return error.Unused;
    }
};

test {
    const mk: Make = .{};
    _ = try S.exploreScheduled(std.testing.allocator, std.testing.io, &mk, &.{1}, .{ .rounds = 1, .messages = 1 });
}
