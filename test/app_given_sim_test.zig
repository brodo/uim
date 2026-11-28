//! The simulator answers the condition of an app action as the runtime does
//! (docs/adr/0267-an-action-takes-what-the-app-core-gives-it.md): an app action acts in no window,
//! so the projections of what it is given are answered in no window, whichever window its view is
//! shown in. The app core here answers per window: the note is pinned for the app, and not in a
//! window, so the app's Look, offered only while its note is not pinned, is never offered.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

/// The note an action is given: the one selected.
pub const Selected = struct { id: []const u8 };

pub const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{.{ .name = .look, .do = .stay, .when = .unpinned, .given = Selected }},
    .global = &.{.{ .name = .close, .do = .close }},
    .projections = &.{.{ .name = .pinned, .of = .param(.id), .type = bool }},
    .conditions = &.{.{ .name = .unpinned, .reads = &.{ .param(.id), .projection(.pinned) } }},
    .holds = conditions,
    // A payload declares the projection's param.
    .views = &.{.{ .name = .DocView, .kind = .main, .actions = &.{
        .{ .name = .select, .do = .stay, .payload = Selected },
    } }},
};

pub const conditions = struct {
    /// It reads the note it is given, as the checks let an app action's condition read it.
    pub fn unpinned(id: []const u8, pinned: bool) bool {
        return id.len != 0 and !pinned;
    }
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The app core and its world: the note selected is pinned where no window is asked about.
const Core = struct {
    gpa: Allocator = undefined,
    runtime: *Rt = undefined,
    world: S.World = undefined,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a };
            c.world = .of(c);
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn given(
        _: *const Core,
        _: Allocator,
        comptime view: ?M.View,
        comptime action: M.Action,
        _: ?M.WindowRef,
        _: M.GivenParamsOf(view),
        _: []const Rt.Running,
    ) M.GivenOf(view, action) {
        return switch (action) {
            .look => .{ .id = "n1" },
            else => comptime unreachable,
        };
    }

    pub fn project(
        _: *const Core,
        _: Allocator,
        comptime p: M.Projection,
        window: ?M.WindowRef,
        _: M.ArgumentOf(p),
        _: []const Rt.Running,
    ) M.AnswerOf(p) {
        return switch (p) {
            .pinned => window == null,
        };
    }
};

test "the app's action is answered in no window, by the runtime and by the simulator" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const sh = rt.start().shown;
    try expectEqual(0, sh.app_actions.len);
    try expect(std.mem.indexOfScalar(M.Action, sh.windows[0].actions, .look) == null);
    if (!uim.sim.Scheduled.supported) return;
    const mk: Core.Make = .{};
    for (0..4) |seed| if (try S.simulateScheduled(gpa, &mk, seed, 40)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}
