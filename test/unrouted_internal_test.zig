//! A call that follows no route and ends in `Internal`, beside one that stops
//! (`stopped_internal_test.zig`): a concurrent call, a call of a task, a call that ends while the
//! app decides to quit and the call a quit runs first. Each `step` asks for an effect after one
//! that ends its call. No event shows the error; the runtime tells its probe the error the call
//! ended with, and a simulation reports it as any call that ends in `Internal`
//! (architecture.md, section 5.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .open(.Main),
    .state = State,
    .windows = &.{.{ .name = .Main, .start = .to(.Home) }},
    .app = &.{.{ .name = .quit, .do = .quit }},
    .at_quit = .@"Op.Save",
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{
        .{ .name = .load, .do = .to(.@"Op.Load") },
        .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
    } }},
    .operations = &.{
        .{ .name = .@"Op.Load", .mode = .concurrent, .then = .stay, .effects = &.{ .End, .Load } },
        .{ .name = .@"Op.Fetch", .then = .stay, .effects = &.{ .End, .Load } },
        .{ .name = .@"Op.Save", .then = .quit, .effects = &.{ .End, .Load } },
    },
    .effects = &.{ .{ .name = .Load }, .{ .name = .End, .ends_call = true } },
    .tasks = &.{.{ .name = .Peek, .op = .@"Op.Load" }},
    // Every failure goes by a route that shows nothing of it.
    .errors = &.{.{ .name = .any, .do = .stay, .quiet = true }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator, which ends every effect with its result. Each
/// call asks for `End` first; the operation `misstep` names, if any, asks for `Load` after it.
const Core = struct {
    misstep: ?M.Operation,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .End = {} };
        return switch (l) {
            .Load => |ended| switch (ended) {
                .failure => |e| .{ .fail = e },
                .result => .done,
            },
            .End => |ended| switch (ended) {
                .failure => |e| .{ .fail = e },
                .result => if (c.misstep == op) .{ .Load = {} } else .done,
            },
        };
    }

    pub fn execute(_: *Core, _: Allocator, comptime _: M.Effect, _: *S.Job) !void {}

    const Make = struct {
        misstep: ?M.Operation,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .misstep = mk.misstep });
        }
    };
};

/// The first error the probe heard of a call that follows no route.
const Heard = struct {
    name: ?M.Error = null,
    cause: [96]u8 = undefined,
    len: usize = 0,

    fn took(ptr: *anyopaque, way: Rt.Way) void {
        const h: *Heard = @ptrCast(@alignCast(ptr));
        if (way != .unrouted_error or h.name != null) return;
        const err = way.unrouted_error.@"error";
        h.name = err.name;
        h.len = @min(err.cause.len, h.cause.len);
        @memcpy(h.cause[0..h.len], err.cause[0..h.len]);
    }

    fn expectInternal(h: *const Heard, op: M.Operation) !void {
        try expectEqual(.Internal, h.name orelse return error.TestNothingHeard);
        var buf: [96]u8 = undefined;
        const cause = try std.fmt.bufPrint(&buf, "{t} asked for Load after End, which ends its call", .{op});
        try expectEqualStrings(cause, h.cause[0..h.len]);
    }
};

/// How the call that goes wrong is made.
const Way = enum { concurrent, task, deciding, at_quit };

/// The operation whose call goes wrong where it is made `way`.
fn wrongOf(way: Way) M.Operation {
    return switch (way) {
        .concurrent, .task => .@"Op.Load",
        .deciding => .@"Op.Fetch",
        .at_quit => .@"Op.Save",
    };
}

/// The call of the `End` the runtime handed out last.
fn ending(rt: *Rt) *const Rt.Request {
    const started = rt.takeStarted();
    return started[started.len - 1];
}

test "the probe is told the error of a call that follows no route" {
    for (std.enums.values(Way)) |way| {
        const op = wrongOf(way);
        const c = try Made(M, Core).create(gpa, .{ .misstep = op });
        defer c.destroy();
        var heard: Heard = .{};
        c.runtime.probe = .{ .ptr = &heard, .took = Heard.took };
        try expect(c.runtime.start() == .shown);
        const w = c.runtime.windows(c.runtime.scratch.allocator())[0].id;
        const call = switch (way) {
            .concurrent => call: {
                _ = c.runtime.send(w, .load, {}, null);
                break :call ending(c.runtime);
            },
            // The task runs in no window.
            .task => call: {
                _ = c.runtime.startTask(null, .Peek);
                break :call ending(c.runtime);
            },
            // The fetch holds the window as the quit comes, and ends while the app decides.
            .deciding => call: {
                _ = c.runtime.send(w, .fetch, {}, null);
                const fetch = ending(c.runtime);
                _ = c.runtime.send(null, .quit, {}, null);
                _ = c.runtime.takeStarted();
                break :call fetch;
            },
            .at_quit => call: {
                _ = c.runtime.send(null, .quit, {}, null);
                break :call ending(c.runtime);
            },
        };
        try expectEqual(op, call.call.op);
        _ = c.runtime.resolve(call.call.id, call.step, .{ .result = .{ .End = {} } });
        try heard.expectInternal(op);
    }
}

/// Makes the call `way` says, and ends its `End` as the shell.
fn scriptOf(comptime way: Way) S.Script {
    const end: S.Step = .{ .effect = .{ .effect = .End } };
    return .{
        .name = "ends a call that follows no route",
        .steps = switch (way) {
            .concurrent => &.{ .{ .send = .{ .action = .load } }, end },
            .deciding => &.{
                .{ .send = .{ .action = .fetch } },
                .{ .hold = .End },
                .{ .send = .{ .action = .quit } },
                end,
            },
            .at_quit => &.{ .{ .send = .{ .action = .quit } }, end },
            // A script starts no task.
            .task => unreachable,
        },
    };
}

test "a session reports a call that follows no route and ends in Internal" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    inline for (.{ Way.concurrent, Way.deciding, Way.at_quit }) |way| {
        const script = comptime scriptOf(way);
        const broken: Core.Make = .{ .misstep = wrongOf(way) };
        const course = try S.courseScript(gpa, &broken, &script, 0, .{});
        defer course.deinit();
        const problem = course.problem orelse return error.TestExpectedViolation;
        var buf: [128]u8 = undefined;
        const expected = try std.fmt.bufPrint(
            &buf,
            "an operation ended in Internal: {t} asked for Load after End, which ends its call",
            .{wrongOf(way)},
        );
        try expectEqualStrings(expected, problem);
        // An app core whose calls end after `End` keeps every invariant.
        const fine: Core.Make = .{ .misstep = null };
        const kept = try S.courseScript(gpa, &fine, &script, 0, .{});
        defer kept.deinit();
        if (kept.problem) |p| std.debug.print("{s}\n", .{p});
        try expect(kept.problem == null);
    }
}
