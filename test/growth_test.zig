//! A world's measures (`uim.sim.Measure`, `uim.sim.Growth`): an app core that keeps more each time
//! a view opens, while it shows as much, fails a session as a violation that names the measure
//! and both ends of the window; the same app core that keeps nothing passes, and so does one
//! that keeps more as it shows more.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const gpa = std.testing.allocator;

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .look, .do = .to(.Detail) }} },
        .{ .name = .Detail, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// What the app core does each time the detail opens.
const Keeps = enum {
    /// It keeps nothing.
    nothing,
    /// It keeps 64 bytes more, which it never lets go of: a planted leak.
    more,
    /// It keeps 64 bytes more, and shows a row more.
    more_and_shows,
};

/// The app core and its world, which measures the bytes the app core keeps against the rows it
/// shows.
const Core = struct {
    gpa: Allocator,
    keeps: Keeps,
    kept: std.ArrayList(u8) = .empty,
    rows: u64 = 1,

    const Make = struct {
        keeps: Keeps,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .gpa = a, .keeps = mk.keeps });
        }
    };

    pub fn deinit(c: *Core) void {
        c.kept.deinit(c.gpa);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        if (view != .Detail or c.keeps == .nothing) return;
        c.kept.appendNTimes(c.gpa, 0, 64) catch @panic("out of memory");
        if (c.keeps == .more_and_shows) c.rows += 1;
    }

    fn bytes(c: *Core, _: *const uim.sim.Work) u64 {
        return c.kept.items.len;
    }

    fn shown(c: *Core, _: *const uim.sim.Work) u64 {
        return c.rows;
    }

    pub const measures = [_]uim.sim.Measure(Core){.{
        .name = "the bytes the app core keeps",
        .read = bytes,
        .against = "the rows it shows",
        .shown = shown,
    }};
    pub const growth: uim.sim.Growth = .{ .window = 40, .percent = 50, .by = 64 };
};

test "a measure that grows over the window while what is shown stays as large is a violation" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .keeps = .more };
    const v = (try S.simulateScheduled(gpa, &mk, 1, 200)) orelse return error.TestExpectedViolation;
    defer v.deinit();
    const named = "the bytes the app core keeps grew from ";
    try std.testing.expectStringStartsWith(v.problem, named);
    try std.testing.expect(std.mem.indexOf(u8, v.problem, ", more than 50 percent and 64, over the checks ") != null);
    try std.testing.expectStringEndsWith(v.problem, ", while the rows it shows went from 1 to 1");
    // The history replays to the same violation.
    const again = (try S.replayHosted(gpa, &mk, v.history)) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try std.testing.expectEqualStrings(v.problem, again.problem);
}

test "a measure that stays, or grows as what is shown grows, is none" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    for ([_]Keeps{ .nothing, .more_and_shows }) |keeps| {
        const mk: Core.Make = .{ .keeps = keeps };
        for (0..3) |seed| {
            const found = try S.simulateScheduled(gpa, &mk, seed, 200);
            if (found) |v| {
                defer v.deinit();
                std.debug.print("{s}\n", .{v.problem});
                return error.TestUnexpectedViolation;
            }
        }
    }
}
