//! What an app core states is sometimes so (`uim.Sometimes`): the runtime installs its record on
//! the thread while it handles a message and tells its probe each name stated in it, once; a
//! session of the simulator, an exploration and a counter count each as a point; and what no
//! session reached is named as a point missed. The machine is sometimes_machine.zig.

const std = @import("std");
const uim = @import("uim");
const sm = @import("sometimes_machine.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

const M = sm.M;
const S = sm.S;
const Rt = S.Rt;
const Core = sm.Core;
const One = @import("one_window.zig").OneWindow(M);

test "each name the machine declares is a point, whether a line states it or none" {
    var names: usize = 0;
    for (S.points) |p| names += @intFromBool(p == .sometimes);
    try expectEqual(3, names);
    const text = try std.fmt.allocPrint(gpa, "{f}", .{@as(S.Point, .{ .sometimes = .many_pages })});
    defer gpa.free(text);
    try expectEqualStrings(".{ .sometimes = .many_pages }", text);
}

test "an exploration counts what a function three calls down from a hook states, and names what none reached" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 8, .messages = 60 });
    defer found.deinit();
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .sometimes = .many_pages }));
    try expect(found.coverage.has(.{ .sometimes = .opened_again }));
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try found.coverage.writeMissed(&out.writer);
    try expectEqualStrings("    .changed,\n    .{ .sometimes = .thousand_pages },\n", out.written());
}

test "sessions through a host on real threads count what the app core stated on the host's core thread" {
    const mk: Core.Make = .{};
    var reached: S.PointSet = .{};
    for (0..8) |seed| if (try S.simulateHostedCounting(gpa, io, &mk, seed, 60, &reached)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    try expect(sm.reachedAsExpected(&reached));
}

/// A probe that counts the names it is told.
const Told = struct {
    many_pages: usize = 0,
    opened_again: usize = 0,

    fn probe(t: *Told) Rt.Probe {
        return .{ .ptr = t, .took = took };
    }

    fn took(ptr: *anyopaque, way: Rt.Way) void {
        const t: *Told = @ptrCast(@alignCast(ptr));
        switch (way) {
            .sometimes => |name| switch (name) {
                .many_pages => t.many_pages += 1,
                .opened_again => t.opened_again += 1,
                .thousand_pages => unreachable,
            },
            else => {},
        }
    }
};

test "the probe is told each name once per message that stated it, and nothing a query states" {
    var core: Core = .{};
    const one: One = .create(gpa, .of(&core));
    defer one.destroy();
    var told: Told = .{};
    one.inner.probe = told.probe();
    _ = one.start();
    _ = one.send(.look, {}, null);
    _ = one.send(.done, {}, null);
    try expectEqual(Told{}, told);
    // Six rows: two pages, which the view model of Home under the detail states, once in the
    // message, and again in each message after.
    _ = one.send(.look, {}, null);
    try expectEqual(Told{ .many_pages = 1, .opened_again = 1 }, told);
    _ = one.send(.done, {}, null);
    _ = one.refresh();
    try expectEqual(Told{ .many_pages = 3, .opened_again = 1 }, told);
    // A view model built between two messages states into no record.
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = one.inner.picture(arena.allocator());
    try expectEqual(Told{ .many_pages = 3, .opened_again = 1 }, told);
}

// Two runtimes on one thread, as a test that drives two cores has them: each counts what its own
// hooks stated, whichever ran last.
test "two runtimes on one thread each count only what their own hooks stated" {
    var first_core: Core = .{};
    var second_core: Core = .{};
    const first: One = .create(gpa, .of(&first_core));
    defer first.destroy();
    const second: One = .create(gpa, .of(&second_core));
    defer second.destroy();
    var first_counter: S.Counter = .init(gpa);
    defer first_counter.deinit();
    var second_counter: S.Counter = .init(gpa);
    defer second_counter.deinit();
    first_counter.listen(first.inner);
    second_counter.listen(second.inner);

    _ = first.start();
    _ = second.start();
    _ = first.send(.look, {}, null);
    _ = second.send(.look, {}, null);
    _ = first.send(.done, {}, null);
    _ = second.send(.done, {}, null);
    _ = first.send(.look, {}, null);
    _ = first.send(.done, {}, null);
    try expect(first_counter.reached.has(.{ .sometimes = .opened_again }));
    try expect(first_counter.reached.has(.{ .sometimes = .many_pages }));
    try expect(!second_counter.reached.has(.{ .sometimes = .opened_again }));
    try expect(!second_counter.reached.has(.{ .sometimes = .many_pages }));
}
