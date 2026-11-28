//! A maker that names every reason of a condition of 120 reasons in its `never`, on the machine
//! in many_reasons_machine.zig: the list compiles with the compiler's default limit of branches,
//! which the test leaves as it is, and an exploration misses none of the points it names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const types = @import("many_reasons_machine.zig");
const M = types.M;
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// The app core and the world, whose condition always holds.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) types.State {
        return .{};
    }

    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        _: M.ReasonOf(condition),
        _: M.Action,
    ) []const u8 {
        return "withheld";
    }

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    /// A maker that names each of the 120 reasons in the main view as a point no round can reach.
    const Make = struct {
        pub const never = blk: {
            var out: [120]S.Point = undefined;
            for (&out, 0..) |*p, i| {
                p.* = .{ .reason = .{ .view = .Home, .reason = .{ .open = @fromBackingInt(@intCast(i)) } } };
            }
            break :blk out;
        };

        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

test "a never of the 120 reasons of a condition compiles, and an exploration misses none of them" {
    var reasons: usize = 0;
    for (S.points) |p| reasons += @intFromBool(p == .reason);
    try expectEqual(120, reasons);
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(std.testing.allocator, std.testing.io, &mk, &.{1}, .{
        .rounds = 20,
        .messages = 10,
    });
    defer found.deinit();
    try expect(found.violation == null);
    for (found.coverage.missed) |p| try expect(p != .reason);
}
