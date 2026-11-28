//! The spike of the turns of effects (ADR 0216): calls of two subjects each ask for effects of
//! one turn at several steps, explored at random with quits, cancels and replaced calls among
//! them. After every message no two effects of the turn are in flight, a step waits only while
//! one is and only behind steps that asked before it, and no call is left waiting: once every
//! effect handed out has ended, no call is held, and a quit finishes. The log of each session
//! replays on a fresh runtime, which hands out the effects in the same order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const Doc = enum { a, b };
/// What a call writes: one document.
pub const Folder = struct { doc: Doc };
/// The document an action is about.
pub const Pick = struct { doc: Doc };
/// Which step of its plan a call is at.
pub const Count = struct { n: u8 = 0 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .turns = &.{.Library},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .global = true,
        .actions = &.{
            .{ .name = .store, .do = .to(.@"Op.Store"), .payload = Pick },
            .{ .name = .keep, .do = .to(.@"Op.Keep"), .payload = Pick },
            .{ .name = .block, .do = .to(.@"Op.Block"), .payload = Pick },
        },
    }},
    .operations = &.{
        .{
            .name = .@"Op.Store",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{ .Write, .Save },
        },
        .{
            .name = .@"Op.Keep",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{ .Write, .Save },
        },
        .{
            .name = .@"Op.Block",
            .then = .stay,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{.Save},
        },
        .{ .name = .@"Op.Tidy", .then = .stay, .keeps = Count, .effects = &.{.Save} },
    },
    .effects = &.{ .{ .name = .Write }, .{ .name = .Save, .turn = .Library } },
    .tasks = &.{.{ .name = .Tidy, .op = .@"Op.Tidy" }},
    .other_errors = &.{.@"Disk.Full"},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.runtime.Runtime(M);
const Log = uim.MessageLog(M);

/// The effects each operation asks for, in their order.
fn planOf(op: M.Operation) []const M.Effect {
    return switch (op) {
        .@"Op.Store" => &.{ .Save, .Write, .Save },
        .@"Op.Keep" => &.{ .Write, .Save, .Write, .Save },
        .@"Op.Block" => &.{ .Save, .Save },
        .@"Op.Tidy" => &.{.Save},
    };
}

const Core = struct {
    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.Subject {
        if (comptime M.OpParamsOf(op) == void) unreachable;
        return .{ .doc = call.params.doc };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| if (how == .failure) return .{ .fail = how.failure },
        };
        const plan = planOf(op);
        if (call.kept.n == plan.len) return .done;
        const effect = plan[call.kept.n];
        call.kept.n += 1;
        return switch (effect) {
            inline .Write, .Save => |e| if (comptime @hasField(M.Next(op), @tagName(e)))
                @unionInit(M.Next(op), @tagName(e), {})
            else
                unreachable,
        };
    }
};

/// An effect handed out, which the explorer holds until it answers it.
const Held = struct { id: u64, step: u32, effect: M.Effect };

/// A session driven at random from `seed`, its invariants checked after every message.
const Explorer = struct {
    core: Core = .{},
    rt: *Rt,
    held: std.ArrayList(Held) = .empty,
    prng: std.Random.DefaultPrng,
    /// What happened, for a failure's report.
    log: std.ArrayList(u8) = .empty,
    /// How many steps waited for their turn, how many such were cancelled, and how many a
    /// quit ended.
    waited: usize = 0,
    cancelled_waiting: usize = 0,
    quit_waiting: usize = 0,
    /// The session's messages, as a log records them.
    written: std.Io.Writer.Allocating,
    recorded: Log,

    fn init(e: *Explorer, seed: u64) void {
        e.* = .{ .rt = undefined, .prng = .init(seed), .written = .init(gpa), .recorded = undefined };
        e.recorded = .init(&e.written.writer, {});
        e.rt = Rt.create(gpa, .of(&e.core));
        e.rt.probe = .{ .ptr = e, .took = took };
        e.rt.recorder = e.recorded.recorder();
    }

    fn took(ptr: *anyopaque, way: Rt.Way) void {
        const e: *Explorer = @ptrCast(@alignCast(ptr));
        if (way == .turn_waited) e.waited += 1;
    }

    fn deinit(e: *Explorer) void {
        e.rt.destroy();
        e.held.deinit(gpa);
        e.log.deinit(gpa);
        e.written.deinit();
    }

    /// Replays the session's log on a fresh runtime: every step hands out its effects in the
    /// same order, and every check holds.
    fn replay(e: *Explorer) !void {
        var reader = try Log.Reader.init(gpa, e.written.written());
        defer reader.deinit();
        var core: Core = .{};
        const copy = Rt.create(gpa, .of(&core));
        defer copy.destroy();
        var replaying = try reader.replaying(copy);
        while (try replaying.next()) |r| if (r.differs) |part| {
            e.note("replayed message {d} differs in its {t}: {s}", .{ r.index, part, r.text });
            return e.fail("the replay took another course");
        };
    }

    fn note(e: *Explorer, comptime fmt: []const u8, args: anytype) void {
        must(e.log.print(gpa, fmt ++ "\n", args));
    }

    /// Takes the effects the message handed out, lets go of those the runtime no longer
    /// waits for, and checks the turns.
    fn after(e: *Explorer) !void {
        for (e.rt.takeStarted()) |r| {
            must(e.held.append(gpa, .{ .id = r.call.id, .step = r.step, .effect = r.waitsFor().? }));
        }
        var kept: usize = 0;
        for (e.held.items) |h| {
            if (!e.rt.awaits(h.id) or e.rt.stepAt(h.id) != h.step) continue;
            e.held.items[kept] = h;
            kept += 1;
        }
        e.held.shrinkRetainingCapacity(kept);
        try e.check();
    }

    fn check(e: *Explorer) !void {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const calls = e.rt.calls(arena.allocator());
        var holder: ?Rt.InTurn = null;
        var flying: usize = 0;
        for (e.held.items) |h| flying += @intFromBool(h.effect == .Save);
        for (calls) |c| {
            const t = c.effect_turn orelse continue;
            if (t.holds) {
                if (holder != null) return e.fail("two effects of the turn are in flight");
                holder = c;
            }
        }
        if (flying != @intFromBool(holder != null)) {
            return e.fail("the effects of the turn in flight are not its holder's");
        }
        // A call that waits for its subject waits behind one of its subject that holds it or
        // was made before it.
        for (calls, 0..) |c, i| {
            if (c.turn != .waiting) continue;
            const behind = for (calls, 0..) |other, j| {
                if (i == j or !std.meta.eql(c.request.subject, other.request.subject)) continue;
                if (other.turn != .waiting or j < i) break true;
            } else false;
            if (!behind) return e.fail("a call waits for its subject, and no call of it is before it");
        }
        for (calls) |c| {
            const t = c.effect_turn orelse continue;
            if (t.holds) continue;
            const h = holder orelse return e.fail("a step waits for its turn, and no effect of it is in flight");
            if (h.effect_turn.?.asked > t.asked) return e.fail("a step holds the turn before one that asked before it");
            if (e.rt.awaits(c.request.call.id)) return e.fail("the runtime waits for an effect it did not hand out");
        }
    }

    fn fail(e: *Explorer, problem: []const u8) error{TestTurnViolated} {
        std.debug.print("{s}\n{s}", .{ problem, e.log.items });
        return error.TestTurnViolated;
    }

    fn waits(c: Rt.InTurn) bool {
        const t = c.effect_turn orelse return false;
        return !t.holds;
    }

    fn random(e: *Explorer) std.Random {
        return e.prng.random();
    }

    /// One message at random, or none where the one chosen can't be sent now.
    fn message(e: *Explorer) !void {
        const r = e.random();
        const doc: Doc = if (r.boolean()) .a else .b;
        switch (r.uintLessThan(u8, 12)) {
            0, 1 => if (e.rt.isAvailable(uim.runtime.main_window, .store)) {
                e.note("store {t}", .{doc});
                _ = e.rt.send(uim.runtime.main_window, .store, .{ .doc = doc }, null);
            },
            2 => if (e.rt.isAvailable(uim.runtime.main_window, .keep)) {
                e.note("keep {t}", .{doc});
                _ = e.rt.send(uim.runtime.main_window, .keep, .{ .doc = doc }, null);
            },
            3 => if (e.rt.isAvailable(uim.runtime.main_window, .block)) {
                e.note("block {t}", .{doc});
                _ = e.rt.send(uim.runtime.main_window, .block, .{ .doc = doc }, null);
            },
            4 => {
                e.note("tidy", .{});
                _ = e.rt.startTask(uim.runtime.main_window, .Tidy);
            },
            5, 6 => {
                var arena: std.heap.ArenaAllocator = .init(gpa);
                defer arena.deinit();
                const calls = e.rt.calls(arena.allocator());
                if (calls.len == 0) return;
                const chosen = calls[r.uintLessThan(usize, calls.len)];
                const id = chosen.request.call.id;
                e.note("cancel #{d}", .{id});
                e.cancelled_waiting += @intFromBool(waits(chosen));
                _ = e.rt.cancel(id);
            },
            7 => if (r.uintLessThan(u8, 4) == 0) {
                e.note("quit", .{});
                var arena: std.heap.ArenaAllocator = .init(gpa);
                defer arena.deinit();
                for (e.rt.calls(arena.allocator())) |c| e.quit_waiting += @intFromBool(waits(c));
                _ = e.rt.send(uim.runtime.main_window, .quit, {}, null);
            },
            else => try e.answer(r.uintLessThan(u8, 4) == 0),
        }
        try e.after();
    }

    /// Answers an effect held, with a result or a failure.
    fn answer(e: *Explorer, failure: bool) !void {
        if (e.held.items.len == 0) return;
        const h = e.held.orderedRemove(e.random().uintLessThan(usize, e.held.items.len));
        e.note("{s} #{d} step {d} {t}", .{ if (failure) "fail" else "end", h.id, h.step, h.effect });
        const outcome: Rt.Outcome = if (failure)
            .{ .failure = .{ .name = .@"Disk.Full", .cause = "full" } }
        else switch (h.effect) {
            inline else => |effect| .{ .result = @unionInit(M.Result, @tagName(effect), {}) },
        };
        _ = e.rt.resolve(h.id, h.step, outcome);
    }

    /// Answers every effect handed out, and those handed out after them, until none is left.
    fn settle(e: *Explorer) !void {
        while (e.held.items.len != 0) {
            try e.answer(false);
            try e.after();
        }
    }
};

test "steps of one turn in calls of two subjects never wait on each other, and no call is left waiting" {
    var waited: usize = 0;
    var cancelled_waiting: usize = 0;
    var quit_waiting: usize = 0;
    for (0..300) |seed| {
        var e: Explorer = undefined;
        e.init(seed);
        defer e.deinit();
        _ = e.rt.start();
        try e.after();
        for (0..60) |_| {
            if (e.rt.status != .running) break;
            try e.message();
        }
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        if (e.rt.status == .running) {
            // Every effect answered, nothing is left: no call waits for a turn nobody holds.
            try e.settle();
            if (e.rt.calls(arena.allocator()).len != 0) return e.fail("a call is left waiting");
            _ = e.rt.send(uim.runtime.main_window, .quit, {}, null);
        }
        try e.settle();
        if (e.rt.status != .finished) return e.fail("the quit did not finish");
        waited += e.waited;
        cancelled_waiting += e.cancelled_waiting;
        quit_waiting += e.quit_waiting;
        try e.replay();
    }
    // The exploration made steps wait for their turn, cancelled some, and quit beside some.
    try expect(waited > 100);
    try expect(cancelled_waiting > 10);
    try expect(quit_waiting > 10);
}
