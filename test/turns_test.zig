//! The turns of effects (ui-machine-format.md, section 5): a step that asks for an effect of a
//! turn waits until no effect of the turn asked for before it is in flight, across the calls of
//! every subject, and holds the turn while its effect runs. Meanwhile its call is at its step with
//! no effect handed out, holds its subject, and is worded by the step it waits to take; a quit and
//! a newer call end it, and a cancel ends its step with `Cancelled`. Through a host, the effects
//! of executors and of the shell take the turn alike; a log replays the order, the digest takes
//! in the turns, and an exploration reaches the point of a step that waited.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const recording = @import("recorder.zig");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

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
            .{ .name = .save, .do = .to(.@"Op.Save"), .payload = Pick },
            .{ .name = .note, .do = .to(.@"Op.Note"), .payload = Pick },
            .{ .name = .ask, .do = .to(.@"Op.Ask"), .payload = Pick },
        },
    }},
    .operations = &.{
        // A write of its document, then a store into the library.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{ .Write, .Store },
        },
        // A store, a write, and a store again.
        .{
            .name = .@"Op.Note",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{ .Write, .Store },
        },
        // A question the shell asks of the library, while the machine waits.
        .{
            .name = .@"Op.Ask",
            .then = .stay,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .keeps = Count,
            .effects = &.{.Confirm},
        },
    },
    .effects = &.{
        .{ .name = .Write },
        .{ .name = .Store, .turn = .Library },
        .{ .name = .Confirm, .turn = .Library },
    },
    .other_errors = &.{.@"Disk.Full"},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);
const Host = uim.Host(M);
const Log = uim.MessageLog(M);

/// The effects each operation asks for, in their order.
fn planOf(op: M.Operation) []const M.Effect {
    return switch (op) {
        .@"Op.Save" => &.{ .Write, .Store },
        .@"Op.Note" => &.{ .Store, .Write, .Store },
        .@"Op.Ask" => &.{.Confirm},
    };
}

/// The app core, and the world of the simulator. `steps` says what each step a call was
/// handed ended with: "#2 Store Cancelled;".
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    steps: std.ArrayList(u8) = .empty,
    /// Where it counts the cancels of a call that waits, where it counts them (`Cancels`).
    counts: ?*u32 = null,

    fn create(a: Allocator) *Core {
        const c = must(a.create(Core));
        c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

    /// The runtime, driven as the host drives its one window.
    fn one(c: *Core) One {
        return .of(c.runtime);
    }

    pub fn destroy(c: *Core) void {
        c.steps.deinit(c.gpa);
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.Subject {
        return .{ .doc = call.params.doc };
    }

    pub fn doing(_: *const Core, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) []const u8 {
        return must(a.print("{t}: {s}", .{ op, if (call.effect) |e| @tagName(e) else "waiting" }));
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how, effect| {
                const ended = if (how == .failure) @tagName(how.failure.name) else "done";
                must(c.steps.print(c.gpa, "#{d} {t} {s};", .{ call.id, effect, ended }));
                if (how == .failure) return .{ .fail = how.failure };
            },
        };
        const plan = planOf(op);
        if (call.kept.n == plan.len) return .done;
        const effect = plan[call.kept.n];
        call.kept.n += 1;
        return switch (effect) {
            inline else => |e| if (comptime @hasField(M.Next(op), @tagName(e)))
                @unionInit(M.Next(op), @tagName(e), {})
            else
                unreachable,
        };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            return create(a);
        }
    };

    /// The calls that asked for an effect in the last message, in the order they were handed.
    fn started(c: *Core, comptime n: usize) ![n]Held {
        const list = c.runtime.takeStarted();
        if (list.len != n) return error.TestExpectedOtherEffects;
        var out: [n]Held = undefined;
        for (&out, list) |*h, r| h.* = .{ .id = r.call.id, .step = r.step, .effect = r.waitsFor().? };
        return out;
    }

    fn done(c: *Core, h: Held) One.Event {
        return c.one().resolve(h.id, h.step, ok(h.effect));
    }
};

/// An effect handed out.
const Held = struct { id: u64, step: u32, effect: M.Effect };

const queries = @import("queries.zig");
const ok = queries.Of(M).ok;
const shown = queries.shown;
const rejected = queries.rejected;

fn entryOf(s: *const One.Shown, id: u64) !Rt.Entry {
    for (s.running) |r| if (r.id == id) return r;
    return error.TestExpectedEntry;
}

fn inTurnOf(c: *Core, a: Allocator, id: u64) !Rt.InTurn {
    for (c.runtime.calls(a)) |held| if (held.request.call.id == id) return held;
    return error.TestExpectedCall;
}

/// A save of `a` written, waiting to store while a note of `b` stores: the save's id, the note's
/// store.
fn saveWaits(c: *Core) !struct { save: u64, store: Held } {
    _ = try shown(c.one().send(.note, .{ .doc = .b }, null));
    const store = (try c.started(1))[0];
    try expectEqual(.Store, store.effect);
    _ = try shown(c.one().send(.save, .{ .doc = .a }, null));
    const write = (try c.started(1))[0];
    try expectEqual(.Write, write.effect);
    _ = try shown(c.done(write));
    try expectEqual(0, c.runtime.takeStarted().len);
    return .{ .save = write.id, .store = store };
}

test "steps of one turn wait in the order they asked, across calls of two subjects" {
    const c = Core.create(gpa);
    defer c.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    _ = c.one().start();
    const w = try saveWaits(c);

    // The save is at its second step with no effect handed out, worded by the step it waits to take.
    const waiting = try shown(c.one().refresh());
    const entry = try entryOf(waiting, w.save);
    try expectEqual(null, entry.effect);
    try expectEqualStrings("Op.Save: Store", entry.doing);
    try expectEqual(2, c.runtime.stepAt(w.save).?);
    try expect(!c.runtime.awaits(w.save));
    try expect(c.runtime.isInFlight(w.save));
    try expectEqual(.unknown_request, try rejected(c.one().resolve(w.save, 2, ok(.Store))));
    const save_turn = (try inTurnOf(c, a, w.save)).effect_turn.?;
    const note_turn = (try inTurnOf(c, a, w.store.id)).effect_turn.?;
    try expectEqual(M.Turn.Library, save_turn.turn);
    try expect(!save_turn.holds and note_turn.holds);
    try expect(note_turn.asked < save_turn.asked);

    // A third step of the turn, an ask of `b`, waits for its subject: the note writes it.
    _ = try shown(c.one().send(.ask, .{ .doc = .b }, null));
    try expectEqual(0, c.runtime.takeStarted().len);

    // The note's store ends: the save, which asked first, is handed its store before the note's
    // write; the note's second store then waits behind it.
    _ = try shown(c.done(w.store));
    const after_note = try c.started(2);
    try expectEqual(Held{ .id = w.save, .step = 2, .effect = .Store }, after_note[0]);
    try expectEqual(Held{ .id = w.store.id, .step = 2, .effect = .Write }, after_note[1]);
    _ = try shown(c.done(after_note[1]));
    try expectEqual(0, c.runtime.takeStarted().len);
    try expect(!(try inTurnOf(c, a, w.store.id)).effect_turn.?.holds);
    _ = try shown(c.done(after_note[0]));
    const note_again = (try c.started(1))[0];
    try expectEqual(Held{ .id = w.store.id, .step = 3, .effect = .Store }, note_again);
    // The note ends, and the ask of its document begins with its own step of the turn.
    _ = try shown(c.done(note_again));
    const confirm = (try c.started(1))[0];
    try expectEqual(.Confirm, confirm.effect);
    _ = try shown(c.done(confirm));
    try expectEqual(0, c.runtime.calls(a).len);
}

test "a call holds its subject while its step waits for a turn another call's step holds" {
    const c = Core.create(gpa);
    defer c.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = c.one().start();
    const w = try saveWaits(c);
    // An ask of `a` waits for the save, which holds `a` though its step waits for the library.
    const asking = try shown(c.one().send(.ask, .{ .doc = .a }, null));
    try expectEqual(0, c.runtime.takeStarted().len);
    const ask = c.runtime.calls(arena.allocator())[2];
    try expectEqual(Rt.Turn.waiting, ask.turn);
    try expectEqual(null, ask.effect_turn);
    try expectEqual(Rt.Turn.begun, (try inTurnOf(c, arena.allocator(), w.save)).turn);
    try expectEqualStrings("Op.Ask: waiting", asking.blocking().?.doing);
    // The note's store ends: the save stores, ends, and the ask begins with its own step of the turn.
    _ = try shown(c.done(w.store));
    const handed = try c.started(2);
    try expectEqual(w.save, handed[0].id);
    _ = try shown(c.done(handed[0]));
    const confirm = (try c.started(1))[0];
    try expectEqual(.Confirm, confirm.effect);
}

test "a quit hands a step that waits for a turn `Cancelled` at once, and the others go on stopping" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    const w = try saveWaits(c);
    const quitting = try shown(c.one().send(.quit, {}, null));
    try expect(quitting.quit == .waiting);
    try expectEqual(1, quitting.running.len);
    // The save's step that waited is handed `Cancelled`, and the save fails with it.
    try expect(!c.runtime.isInFlight(w.save));
    try expect(std.mem.endsWith(u8, c.steps.items, "Store Cancelled;"));
    // The note's store ends, and each effect it asks for after comes marked, to be told to stop.
    _ = try shown(c.done(w.store));
    const write = try marked(c, .Write);
    _ = try shown(c.done(write));
    const store = try marked(c, .Store);
    try expect(c.done(store) == .finished);
}

/// The one effect the last message handed out, of `effect` and marked as asked for by a call that
/// stops.
fn marked(c: *Core, effect: M.Effect) !Held {
    const list = c.runtime.takeStarted();
    if (list.len != 1) return error.TestExpectedOtherEffects;
    try expect(list[0].stopping);
    try expectEqual(effect, list[0].waitsFor().?);
    return .{ .id = list[0].call.id, .step = list[0].step, .effect = effect };
}

test "a newer call ends a replaced one whose step waits for its turn" {
    const c = Core.create(gpa);
    defer c.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = c.one().start();
    const w = try saveWaits(c);
    // A note of `a` waits for the save, which holds `a`; the note of `b`, of another subject, is
    // not replaced by it, and holds its store.
    _ = try shown(c.one().send(.note, .{ .doc = .a }, null));
    try expectEqual(0, c.runtime.takeStarted().len);
    _ = try shown(c.one().send(.save, .{ .doc = .a }, null));
    // The newer save replaces the one of `a`, which had no effect in flight, so nothing is left of
    // it, and the note of `a` begins: its store waits for the turn, which the note of `b` holds.
    try expectEqual(null, c.runtime.turnOf(w.save));
    try expect(!c.runtime.awaits(w.save));
    try expectEqual(0, c.runtime.takeStarted().len);
    const calls = c.runtime.calls(arena.allocator());
    try expectEqual(3, calls.len);
    try expectEqual(Rt.Turn.begun, calls[0].turn);
    try expect(calls[0].effect_turn.?.holds);
    try expect(!calls[1].effect_turn.?.holds);
    // The newer save writes `a`, which the note of `a` holds.
    try expectEqual(Rt.Turn.waiting, calls[2].turn);
}

test "a cancel ends a step that waits for its turn with Cancelled, its effect never handed out" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    const w = try saveWaits(c);
    const after = try shown(c.one().cancel(w.save));
    try expectEqual(0, c.runtime.takeStarted().len);
    try expect(!c.runtime.isInFlight(w.save));
    try expect(!c.runtime.isCancelling(w.save));
    try expectEqual(1, after.running.len);
    // Its `step` is handed the store, cancelled, as from an executor.
    var buffer: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&buffer, "#{d} Write done;#{d} Store Cancelled;", .{ w.save, w.save });
    try expectEqualStrings(want, c.steps.items);
}

test "a log of a session whose steps waited for their turn replays with every check holding" {
    const c = Core.create(gpa);
    defer c.destroy();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {}, null);
    c.runtime.recorder = log.recorder();
    _ = c.one().start();
    const w = try saveWaits(c);
    _ = c.one().send(.ask, .{ .doc = .a }, null);
    _ = c.done(w.store);
    const handed = try c.started(2);
    _ = c.one().cancel(handed[1].id);
    _ = c.done(handed[0]);
    for (c.runtime.takeStarted()) |r| _ = c.one().resolve(r.call.id, r.step, ok(r.waitsFor().?));
    _ = c.one().send(.quit, {}, null);
    for (c.runtime.takeStarted()) |r| _ = c.one().resolve(r.call.id, r.step, ok(r.waitsFor().?));
    c.runtime.recorder = null;

    var reader = try Log.Reader.init(gpa, out.written());
    defer reader.deinit();
    const copy = Core.create(gpa);
    defer copy.destroy();
    var replay = try reader.replaying(copy.runtime);
    var last: ?Rt.Event = null;
    while (try replay.next()) |r| {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        last = r.event;
    }
    try expectEqualStrings(c.steps.items, copy.steps.items);
    try expect(last != null);
}

test "the digest takes in the turns" {
    comptime var without = machine;
    without.turns = &.{};
    without.effects = &.{ .{ .name = .Write }, .{ .name = .Store }, .{ .name = .Confirm } };
    try expect(M.digest != uim.Compiled(without).digest);
    comptime var renamed = machine;
    renamed.turns = &.{.Shelf};
    renamed.effects = &.{
        .{ .name = .Write },
        .{ .name = .Store, .turn = .Shelf },
        .{ .name = .Confirm, .turn = .Shelf },
    };
    try expect(M.digest != uim.Compiled(renamed).digest);
}

test "through a host, the effects of an executor and of the shell take the turn alike" {
    const Executor = struct {
        /// Lets the store end.
        go: std.atomic.Value(bool) = .init(false),

        pub fn run(x: *@This(), comptime effect: M.Effect, job: *Host.Job, _: M.RequestOf(effect)) !void {
            if (effect == .Store) while (!x.go.load(.acquire)) try job.io.sleep(.fromMilliseconds(1), .awake);
        }
    };
    const Shell = struct {
        seen: recording.Recorder(Seen) = .{ .io = io, .seen = .{} },

        const Seen = struct {
            /// The shell's effects, handed out.
            handed: std.ArrayList(Held) = .empty,
            finished: bool = false,

            fn first(s: *Seen, _: void) ?Held {
                return if (s.handed.items.len == 0) null else s.handed.items[0];
            }

            fn ended(s: *Seen, _: void) ?void {
                return if (s.finished) {} else null;
            }
        };

        fn onEvent(ctx: ?*anyopaque, event: Host.Event, _: Host.Answers) void {
            const s: *@This() = @ptrCast(@alignCast(ctx.?));
            const seen = s.seen.lock();
            if (event == .finished) seen.finished = true;
            s.seen.unlock();
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
            const s: *@This() = @ptrCast(@alignCast(ctx.?));
            const h: Held = .{ .id = request.call.id, .step = request.step, .effect = request.waitsFor().? };
            must(s.seen.lock().handed.append(gpa, h));
            s.seen.unlock();
        }

        fn count(s: *@This()) usize {
            defer s.seen.unlock();
            return s.seen.lock().handed.items.len;
        }

        /// The first effect handed out, once it was.
        fn first(s: *@This()) !Held {
            return s.seen.wait({}, Seen.first);
        }

        fn waitFinished(s: *@This()) !void {
            return s.seen.wait({}, Seen.ended);
        }
    };
    const c = Core.create(gpa);
    defer c.destroy();
    var x: Executor = .{};
    var shell: Shell = .{};
    defer shell.seen.seen.handed.deinit(gpa);
    const routes = Host.routesOf(&.{ .Write, .Store }, &x);
    const host = try Host.create(gpa, io, c.runtime, .{
        .routes = &routes,
        .ctx = &shell,
        .onEvent = Shell.onEvent,
        .onEffect = Shell.onEffect,
    });
    defer host.destroy();
    _ = host.start();
    // The note's store holds the library on an executor; the ask's confirm waits for it.
    const main = uim.runtime.main_window;
    _ = host.send(main, .note, .{ .doc = .b }, null);
    _ = host.send(main, .ask, .{ .doc = .a }, null);
    // Settled, with the store held: the ask was handled, and its confirm waits for the turn.
    try host.waitUntil(.settled, recording.timeout);
    try expectEqual(0, shell.count());
    // Once the store ends, the shell is handed the confirm, and the note's next store waits for it.
    x.go.store(true, .release);
    const confirm = try shell.first();
    try expectEqual(.Confirm, confirm.effect);
    _ = host.resolve(confirm.id, confirm.step, ok(.Confirm));
    _ = host.send(main, .quit, {}, null);
    try shell.waitFinished();
    // The note's store ended before the shell was handed the confirm.
    try expect(std.mem.startsWith(u8, c.steps.items, "#1 Store done;"));
    try expect(std.mem.indexOf(u8, c.steps.items, "#2 Confirm done;") != null);
}

test "an exploration reaches a step that waited for its turn, every turn holding" {
    var waited: usize = 0;
    for (S.points) |p| waited += @intFromBool(p == .turn_waited);
    try expectEqual(1, waited);
    const text = try std.fmt.allocPrint(gpa, "{f}", .{@as(S.Point, .{ .turn_waited = .Library })});
    defer gpa.free(text);
    try expectEqualStrings(".{ .turn_waited = .Library }", text);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .turn_waited = .Library }));
}

/// Makes cores whose runtimes count, together, the cancels they receive of a call that waits:
/// for a call of its subject, or for the turn of its effect. A session on a scheduler runs every
/// task on one thread, so the count needs no lock.
const Cancels = struct {
    waiting: *u32,

    pub fn make(mk: *const Cancels, a: Allocator) !*Core {
        const c = Core.create(a);
        c.counts = mk.waiting;
        c.runtime.recorder = .{ .ptr = c, .heard = heard, .led = led };
        return c;
    }

    fn heard(ptr: *anyopaque, input: Rt.Input) void {
        const c: *Core = @ptrCast(@alignCast(ptr));
        const id = switch (input) {
            .cancel => |id| id,
            else => return,
        };
        var buffer: [4096]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
        for (c.runtime.calls(fixed.allocator())) |held| if (held.request.call.id == id) {
            const turn_waits = if (held.effect_turn) |t| !t.holds else false;
            if (held.turn == .waiting or turn_waits) c.counts.?.* += 1;
        };
    }

    fn led(_: *anyopaque, _: Rt.Led) void {}
};

test "a session cancels a call that waits for its subject or for the turn of its effect" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var waiting: u32 = 0;
    const mk: Cancels = .{ .waiting = &waiting };
    for (0..16) |seed| {
        const course = try S.courseScheduledWith(gpa, &mk, seed, 40, .{ .swarm = .off });
        defer course.deinit();
        if (course.problem) |p| {
            std.debug.print("{s}\n", .{p});
            return error.TestUnexpectedViolation;
        }
    }
    try expect(waiting != 0);
}
