//! A call that ends in `Internal` by a quiet route: the event shows no error, and the runtime's
//! probe is told the error the call ended with, its name and its cause. A simulator holds that no
//! call ends in `Internal` by that, so an exploration and a session through a host report it
//! all the same (architecture.md, section 5.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{ .name = .Home, .kind = .main, .global = true, .actions = &.{
        .{ .name = .load, .do = .to(.@"Op.Load") },
    } }},
    .operations = &.{.{ .name = .@"Op.Load", .then = .stay, .effects = &.{.Load} }},
    .effects = &.{.{ .name = .Load }},
    // Every failure goes by a route that shows nothing of it.
    .errors = &.{.{ .name = .any, .do = .stay, .quiet = true }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator. With `breaks`, the world's load fails with an
/// error of its own, which the simulator makes `Internal`. With `ends`, the world's check finds a
/// problem once the app finished, as an invariant of the state a quit leaves does.
const Core = struct {
    breaks: bool,
    ends: bool = false,

    pub fn check(c: *Core, sim: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if (c.ends and sim.rt.status == .finished) try problems.add("the app finished", .{});
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Load = {} };
        return switch (l) {
            .Load => |ended| switch (ended) {
                .result => .done,
                .failure => |err| .{ .fail = err },
            },
        };
    }

    pub fn execute(c: *Core, _: Allocator, comptime _: M.Effect, _: *S.Job) !void {
        if (c.breaks) return error.Broken;
    }

    const Make = struct {
        breaks: bool,
        ends: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .breaks = mk.breaks, .ends = mk.ends });
        }
    };
};

test "the world's check runs once more at the finished, and the history replays to what it finds" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const ends: Core.Make = .{ .breaks = false, .ends = true };
    const course = try S.courseScheduled(gpa, &ends, 1, 10);
    defer course.deinit();
    try expectEqualStrings("the app finished", course.problem orelse return error.TestExpectedViolation);
    const again = try S.replayHosted(gpa, &ends, course.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings("the app finished", again.problem);
    // Without the problem, the session ends there and keeps every invariant.
    const fine: Core.Make = .{ .breaks = false };
    for (0..4) |seed| {
        const kept = try S.courseScheduled(gpa, &fine, seed, 10);
        defer kept.deinit();
        if (kept.problem) |p| {
            std.debug.print("{s}\n", .{p});
            return error.TestUnexpectedViolation;
        }
    }
}

test "the probe is told the error a call ended with, which a quiet route doesn't show" {
    const Heard = struct {
        name: ?M.Error = null,
        cause: [32]u8 = undefined,
        len: usize = 0,

        fn took(ptr: *anyopaque, way: Rt.Way) void {
            const h: *@This() = @ptrCast(@alignCast(ptr));
            if (way != .machine_error) return;
            const err = way.machine_error.@"error";
            h.name = err.name;
            h.len = err.cause.len;
            @memcpy(h.cause[0..h.len], err.cause);
        }
    };
    const c = try Made(M, Core).create(gpa, .{ .breaks = false });
    defer c.destroy();
    var heard: Heard = .{};
    c.runtime.probe = .{ .ptr = &heard, .took = Heard.took };
    _ = c.one().start();
    _ = c.one().send(.load, {}, null);
    const started = c.runtime.takeStarted();
    try expectEqual(1, started.len);
    const ev = c.one().resolve(started[0].call.id, started[0].step, .{
        .failure = .{ .name = .Internal, .cause = "the executor crashed" },
    });
    try expect(ev == .shown);
    try expectEqual(null, ev.shown.@"error");
    try expectEqual(.Internal, heard.name.?);
    try expectEqualStrings("the executor crashed", heard.cause[0..heard.len]);
}

test "an exploration reports a call that ends in Internal by a quiet route" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const broken: Core.Make = .{ .breaks = true };
    const found = try S.exploreScheduled(gpa, io, &broken, &.{1}, .{ .rounds = 20, .messages = 20 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expectEqualStrings("an operation ended in Internal: Broken", v.problem);
    // A world that doesn't break keeps every invariant.
    const fine: Core.Make = .{ .breaks = false };
    const kept = try S.exploreScheduled(gpa, io, &fine, &.{1}, .{ .rounds = 20, .messages = 20 });
    defer kept.deinit();
    if (kept.violation) |w| std.debug.print("{s}\n", .{w.problem});
    try expect(kept.violation == null);
}

test "a session through a host reports a call that ends in Internal by a quiet route" {
    const broken: Core.Make = .{ .breaks = true };
    const found = try S.simulateHosted(gpa, io, &broken, 1, 40) orelse return error.TestExpectedViolation;
    defer found.deinit();
    try expectEqualStrings("an operation ended in Internal: Broken", found.problem);
    // Its history replays to the same violation.
    const again = try S.replayHosted(gpa, &broken, found.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem);
    // A world that doesn't break keeps every invariant.
    const fine: Core.Make = .{ .breaks = false };
    for (0..8) |seed| if (try S.simulateHosted(gpa, io, &fine, seed, 40)) |w| {
        defer w.deinit();
        std.debug.print("{f}\n", .{w});
        return error.TestUnexpectedViolation;
    };
}

test "a session on the host's threads takes the simulator's options" {
    const broken: Core.Make = .{ .breaks = true };
    try std.testing.expectError(
        error.SwarmMessagesZero,
        S.simulateHostedWith(gpa, io, &broken, 1, 40, .{ .swarm = .{ .messages = 0 } }),
    );
    // Where the shell runs every effect, the session finds the fault as the shell.
    const found = try S.simulateHostedWith(gpa, io, &broken, 1, 40, .{ .shell_chance = 1, .swarm = .off }) orelse
        return error.TestExpectedViolation;
    defer found.deinit();
    try expectEqualStrings("an operation ended in Internal: Broken", found.problem);
}
