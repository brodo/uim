//! The bound on a session's end (`Options.ending`): a session that sent its budget finishes
//! within so many messages more. An app core whose call asks for one effect after another without
//! end, which the quit waits for, fails a session as a violation that names the call, its
//! operation, its step and what it waits for, where the session would otherwise never end; the
//! same app core whose call ends passes, in the course it takes with no bound.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{
        .{ .name = .watch, .do = .to(.@"Op.Watch") },
        .{ .name = .quit, .do = .quit },
    } }},
    .operations = &.{
        .{ .name = .@"Op.Watch", .then = .stay, .mode = .concurrent, .effects = &.{.Tick} },
    },
    .effects = &.{.{ .name = .Tick }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core, and the world: a watch asks for a tick after each tick, until every third tick
/// the core heard, or without end.
const Core = struct {
    endless: bool,
    ticks: u64 = 0,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Tick = {} };
        c.ticks += 1;
        return switch (l.Tick) {
            .failure => |err| .{ .fail = err },
            .result => if (c.endless or c.ticks % 3 != 0) .{ .Tick = {} } else .done,
        };
    }

    const Make = struct {
        endless: bool,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .endless = mk.endless });
        }
    };
};

test "a call that asks for one effect after another without end is a violation that names it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .endless = true };
    // A session that leaves out the action watch (`Swarm`) starts no call.
    const v = for (0..8) |seed| {
        if (try S.simulateScheduled(gpa, &mk, seed, 30)) |found| break found;
    } else return error.TestExpectedViolation;
    defer v.deinit();
    const named = std.fmt.comptimePrint("the session did not finish within {d} messages after its budget: it holds ", .{
        (uim.sim.Options{}).ending,
    });
    try std.testing.expectStringStartsWith(v.problem, named);
    try expect(std.mem.indexOf(u8, v.problem, "Op.Watch #") != null);
    try expect(std.mem.indexOf(u8, v.problem, ", waiting for Tick") != null);
}

test "the call that runs a session again names a bound other than the default" {
    var line: std.Io.Writer.Allocating = .init(gpa);
    defer line.deinit();
    try line.writer.print("{f}", .{uim.sim.Options{ .ending = 20 }});
    try std.testing.expectEqualStrings(
        ".{ .hold_chance = 0.4, .swarm = .{ .full = 3 }, .shell_chance = 0.5, .ending = 20 }",
        line.written(),
    );
    line.clearRetainingCapacity();
    try line.writer.print("{f}", .{uim.sim.Options{}});
    try std.testing.expect(std.mem.indexOf(u8, line.written(), ".ending") == null);
}

test "a bound of a few messages names the call too, and one that ends keeps it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const endless: Core.Make = .{ .endless = true };
    const v = for (0..8) |seed| {
        const course = try S.courseScheduledWith(gpa, &endless, seed, 30, .{ .ending = 20 });
        if (course.violation()) |found| break found;
    } else return error.TestExpectedViolation;
    defer v.deinit();
    try std.testing.expectStringStartsWith(v.problem, "the session did not finish within 20 messages after its budget");
    // A call that ends: the bound changes nothing of the course.
    const ends: Core.Make = .{ .endless = false };
    for (0..8) |seed| {
        const bounded = try S.courseScheduledWith(gpa, &ends, seed, 30, .{ .ending = 20 });
        defer bounded.deinit();
        const free = try S.courseScheduled(gpa, &ends, seed, 30);
        defer free.deinit();
        try expect(free.problem == null);
        try expect(bounded.eql(&free));
    }
}
