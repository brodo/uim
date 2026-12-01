//! A core as the simulator's maker makes it (`uim.sim.Simulation(M)`, `simulateHosted`): the
//! test's app core and world, its runtime, not started, and its world, which `destroy` frees,
//! with what the app core's `deinit` frees where it has one. A
//! test whose app core is also its world, and holds neither its runtime nor its world, keeps
//! only its hooks and its maker, whose `make` returns `Made(M, Core).create(a, .{ … })`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

pub fn Made(comptime M: type, comptime Core: type) type {
    return struct {
        const Self = @This();
        const S = uim.sim.Simulation(M);

        gpa: Allocator,
        /// The app core and the world.
        core: Core,
        runtime: *S.Rt,
        world: S.World,

        /// `core`, on `a`, with a runtime of its own.
        pub fn create(a: Allocator, core: Core) !*Self {
            const m = try a.create(Self);
            m.* = .{ .gpa = a, .core = core, .runtime = undefined, .world = .of(&m.core) };
            m.runtime = S.Rt.create(a, .of(&m.core));
            return m;
        }

        pub fn destroy(m: *Self) void {
            m.runtime.destroy();
            if (comptime @hasDecl(Core, "deinit")) m.core.deinit();
            m.gpa.destroy(m);
        }

        /// The runtime, driven as the host drives the one window of a machine that names none.
        pub fn one(m: *Self) @import("one_window.zig").OneWindow(M) {
            return .of(m.runtime);
        }
    };
}
