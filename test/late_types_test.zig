//! A machine's conditions and what its calls keep, made of the compiled machine
//! (ui-machine-format.md, sections 1 and 6): `holds_of` and `keeps_of` are called with the
//! machine `Compiled` builds, so their files name its types and import no machine
//! (late_types_machine.zig). The functions are called and the kept type is kept as those of
//! `holds` and `keeps` are.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const lt = @import("late_types_machine.zig");
const conditions = @import("late_types_conditions.zig");
const kept = @import("late_types_kept.zig");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

const M = lt.M;
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const queries = @import("queries.zig");
const shown = queries.shown;
const started = queries.Of(M).started;
const ok = queries.Of(M).ok;

/// The app core: a call writes twice, keeps the error the first write failed with, and fails
/// with it after the second.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,

    fn create(a: Allocator) *Core {
        const c = must(a.create(Core));
        c.* = .{ .gpa = a, .runtime = undefined };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

    fn one(c: *Core) One {
        return .of(c.runtime);
    }

    fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) lt.State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            .Write => |how| if (how == .failure and call.kept.failure == null) {
                call.kept.failure = how.failure;
            },
        };
        if (call.kept.writes == 2) return if (call.kept.failure) |f| .{ .fail = f } else .done;
        call.kept.writes += 1;
        return .Write;
    }
};

test "the namespace holds_of gives and the type keeps_of gives are those of the compiled machine" {
    try expectEqual(null, M.problem);
    try expect(M.KeptOf(.@"Op.Try") == kept.Of(M));
    try expect(@FieldType(M.KeptOf(.@"Op.Try"), "failure") == ?M.OpError);
    const canTry = @typeInfo(@TypeOf(conditions.Of(M).canTry)).@"fn";
    try expect(canTry.param_types[0].? == M.View);
}

test "a route and a view's actions call the functions holds_of gives, and a call keeps an M.OpError" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = try shown(c.one().start());
    // `canTry` reads the view: the action is offered on Home.
    try expect(c.one().isAvailable(.@"try"));
    // `wantsAgain` reads the payload: the route goes on only for a try that is meant.
    _ = try shown(c.one().send(.@"try", .{ .again = false }, null));
    try expectEqual(0, c.runtime.takeStarted().len);
    _ = try shown(c.one().send(.@"try", .{ .again = true }, null));
    const first = try started(c.one());
    _ = try shown(c.one().resolve(first.call.id, first.step, .{ .failure = .of(.@"Disk.Full", "") }));
    // The second write ends well, and the call fails with the error it kept.
    const second = try started(c.one());
    _ = c.one().resolve(second.call.id, second.step, ok(.Write));
    const top = c.one().top().?;
    try expectEqual(M.View.Failed, top.view);
    try expectEqual(M.Error.@"Disk.Full", top.errorInfo().?.name);
    // `failedOnDisk` reads the error the view holds.
    try expect(c.one().isAvailable(.dismiss));
}
