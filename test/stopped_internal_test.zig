//! A call that stops and ends in `Internal`: its `step` asks a question, or asks for an effect
//! after one that ends its call, once the app quits or its window closes while its effect is in
//! flight. The call
//! follows no route, so no event shows the error; the runtime tells its probe the error the
//! stopped call ended with, and a simulation reports it as any call that ends in `Internal`
//! (architecture.md, section 5.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// The params of the dialog: the question.
pub const Question = struct { text: []const u8 };
pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .open(.Main),
    .state = State,
    .windows = &.{.{ .name = .Main, .start = .to(.Home) }},
    .app = &.{.{ .name = .quit, .do = .quit }},
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .load, .do = .to(.@"Op.Load") }} },
        .{ .name = .Ask, .kind = .dialog, .params = Question, .actions = &.{
            .{ .name = .answer, .do = .answer },
            .{ .name = .refuse, .do = .cancel },
        } },
    },
    .operations = &.{.{
        .name = .@"Op.Load",
        .then = .stay,
        .cancellable = true,
        .effects = &.{ .Load, .End },
        .asks = &.{.Ask},
    }},
    .effects = &.{ .{ .name = .Load }, .{ .name = .End, .ends_call = true } },
    // Every failure goes by a route that shows nothing of it.
    .errors = &.{.{ .name = .any, .do = .stay, .quiet = true }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// Where the app core goes wrong once its call stops.
const Misstep = enum {
    none,
    /// It asks a question after `Load`.
    ask,
    /// Its first effect is `End`, and it asks for `Load` after it.
    after_end,
};

/// The app core, and the world of the simulator, which ends every effect with its result.
const Core = struct {
    misstep: Misstep,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return if (c.misstep == .after_end) .{ .End = {} } else .{ .Load = {} };
        return switch (l) {
            .asked => |how| switch (how) {
                .result => .done,
                .failure => |e| .{ .fail = e },
            },
            .Load => |ended| switch (ended) {
                .failure => |e| .{ .fail = e },
                .result => if (call.stopping and c.misstep == .ask)
                    .{ .ask = .{ .Ask = .{ .text = "Passphrase?" } } }
                else
                    .done,
            },
            .End => |ended| switch (ended) {
                .failure => |e| .{ .fail = e },
                .result => if (call.stopping and c.misstep == .after_end) .{ .Load = {} } else .done,
            },
        };
    }

    pub fn execute(_: *Core, _: Allocator, comptime _: M.Effect, _: *S.Job) !void {}

    const Make = struct {
        misstep: Misstep,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .misstep = mk.misstep });
        }
    };
};

/// What the probe heard of a stopped call's error.
const Heard = struct {
    name: ?M.Error = null,
    cause: [96]u8 = undefined,
    len: usize = 0,

    fn took(ptr: *anyopaque, way: Rt.Way) void {
        const h: *Heard = @ptrCast(@alignCast(ptr));
        if (way != .unrouted_error) return;
        const err = way.unrouted_error.@"error";
        h.name = err.name;
        h.len = @min(err.cause.len, h.cause.len);
        @memcpy(h.cause[0..h.len], err.cause[0..h.len]);
    }
};

test "the probe is told the error a call that stops ended with, which follows no route" {
    for ([_]Misstep{ .ask, .after_end }, [_][]const u8{
        "Op.Load asked with Ask: a call that stops asks nothing",
        "Op.Load asked for Load after End, which ends its call",
    }) |misstep, expected| {
        const c = try Made(M, Core).create(gpa, .{ .misstep = misstep });
        defer c.destroy();
        var heard: Heard = .{};
        c.runtime.probe = .{ .ptr = &heard, .took = Heard.took };
        try expect(c.runtime.start() == .shown);
        const w = c.runtime.windows(c.runtime.scratch.allocator())[0].id;
        _ = c.runtime.send(w, .load, {}, null);
        const started = c.runtime.takeStarted();
        try expectEqual(1, started.len);
        const id = started[0].call.id;
        const step = started[0].step;
        // The quit waits for the call, which stops.
        try expect(c.runtime.send(null, .quit, {}, null) == .shown);
        try expect(c.runtime.isStopping(id));
        const result: M.Result = if (misstep == .after_end) .{ .End = {} } else .{ .Load = {} };
        try expect(c.runtime.resolve(id, step, .{ .result = result }) == .finished);
        try expectEqual(.Internal, heard.name.?);
        try expectEqualStrings(expected, heard.cause[0..heard.len]);
    }
}

/// Loads, holds the effect, and quits: the call stops, and its step is handed the effect's
/// result once the session answers it after the script. With `ending` `close`, the window closes
/// in place of the quit, and the session goes on.
fn stopping(comptime held: M.Effect, comptime ending: M.Action) S.Script {
    return .{ .name = "stops a load that runs", .steps = &.{
        .{ .send = .{ .action = .load } },
        .{ .hold = held },
        .{ .send = .{ .action = ending } },
    } };
}

test "a session reports a call that stops and ends in Internal, at a quit and at a close" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    inline for (.{ .quit, .close }) |ending| for ([_]Misstep{ .ask, .after_end }, [_][]const u8{
        "an operation ended in Internal: Op.Load asked with Ask: a call that stops asks nothing",
        "an operation ended in Internal: Op.Load asked for Load after End, which ends its call",
    }) |misstep, expected| {
        const script = if (misstep == .after_end) stopping(.End, ending) else stopping(.Load, ending);
        const broken: Core.Make = .{ .misstep = misstep };
        const course = try S.courseScript(gpa, &broken, &script, 0, .{});
        defer course.deinit();
        const problem = course.problem orelse return error.TestExpectedViolation;
        try expectEqualStrings(expected, problem);
        // An app core that ends its stopped call so keeps every invariant.
        const fine: Core.Make = .{ .misstep = .none };
        const plain = stopping(.Load, ending);
        const kept = try S.courseScript(gpa, &fine, &plain, 0, .{});
        defer kept.deinit();
        if (kept.problem) |p| std.debug.print("{s}\n", .{p});
        try expect(kept.problem == null);
        try expect(kept.reached.has(if (ending == .quit) .quitting else .{ .closing = .Main }));
    };
}
