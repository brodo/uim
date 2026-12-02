//! A machine larger than any other test's, in large_machine.zig: the library
//! compiles it, makes its runtime and routes every effect with the
//! compiler's default limit of branches, which the test leaves as it is, and
//! a call runs through it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const types = @import("large_machine.zig");
const g = types.M;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
const Job = Host.Job;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// Asks for the first effect an operation lists, then is done.
const Core = struct {
    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) types.State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: g.Operation, _: Rt.StepCall(op), last: ?g.Last(op)) g.Next(op) {
        const effect = comptime uim.compile.tagNames(g.EffectOf(op))[0];
        if (last == null) return @unionInit(g.Next(op), effect, {});
        return .done;
    }
};

/// Runs every effect, and counts the runs of each.
const Counter = struct {
    runs: [effect_count]usize = @splat(0),

    pub fn run(c: *Counter, comptime effect: g.Effect, _: *Job, _: g.RequestOf(effect)) !g.ResultOf(effect) {
        c.runs[@backingInt(effect)] += 1;
    }
};

const effect_count = @typeInfo(g.Effect).@"enum".field_names.len;

test "a machine of 200 effects compiles, and routes each to its executor" {
    try expectEqual(200, effect_count);
    try expectEqual(64, @typeInfo(g.Operation).@"enum".field_names.len);
    try expectEqual(60, @typeInfo(g.View).@"enum".field_names.len);

    var counter: Counter = .{};
    const routes = Host.routesOf(std.enums.values(g.Effect), &counter);
    try expectEqual(effect_count, routes.len);
    for (routes, 0..) |route, i| try expectEqual(i, @backingInt(route.effect));

    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const job = Host.TestJob(.e199).create(arena_state.allocator(), std.testing.io, {}, null);
    try job.run(routes[199].executor);
    try expectEqual(1, counter.runs[199]);
}

test "a call of an operation that lists 200 effects runs through the runtime" {
    var core: Core = .{};
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    const shown = rt.start().shown.windows[0];
    try expectEqual(.Home, shown.top().?.view);
    _ = rt.send(shown.id, .r0, {}, shown.revision);
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    try expectEqual(.e0, started[0].waitsFor().?);
    const id = started[0].call.id;
    try expectEqual(1, started[0].step);
    const after = rt.resolve(id, 1, .{ .result = .{ .e0 = {} } }).shown;
    try expectEqual(0, after.running.len);
    try expect(rt.top(shown.id).?.view == .Home);
}

test "the log of a session of the large machine is written, read back and replayed" {
    const gpa = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: uim.MessageLog(g) = .init(&out.writer, {}, null);
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    rt.recorder = log.recorder();
    const shown = rt.start().shown.windows[0];
    _ = rt.send(shown.id, .r63, {}, shown.revision);
    const id = rt.takeStarted()[0].call.id;
    _ = rt.resolve(id, 1, .{ .result = .{ .e63 = {} } });

    var read = try uim.MessageLog(g).Reader.init(gpa, out.written());
    defer read.deinit();
    var again: Core = .{};
    const fresh = Rt.create(gpa, .of(&again));
    defer fresh.destroy();
    var replay = try read.replaying(fresh);
    var count: usize = 0;
    while (try replay.next()) |replayed| : (count += 1) {
        try expect(replayed.event == .shown);
        try expectEqual(null, replayed.differs);
    }
    try expectEqual(3, count);
    try expectEqual(rt.depth(shown.id), fresh.depth(shown.id));
    try expectEqual(rt.top(shown.id).?.view, fresh.top(shown.id).?.view);
}

test "the large machine has a digest" {
    try expect(comptime g.digest != 0);
}

test "the header of the large machine is written, and its simulation has a point for each effect" {
    var discarding: std.Io.Writer.Discarding = .init(&.{});
    try uim.header.write(g, "big", &discarding.writer);
    try expect(discarding.count > 0);
    const S = uim.sim.Simulation(g);
    var asked: usize = 0;
    for (S.points) |point| {
        if (point == .asked) asked += 1;
    }
    try expectEqual(effect_count, asked);
}
