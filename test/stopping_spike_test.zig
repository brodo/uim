//! The spike of the calls that stop (ADR 0237): a machine of two document windows, where a call
//! that writes and one that reads run in the window that closes, and a third waits for the turn
//! of an effect behind a call of the other window. Each `step` hears its outcome with
//! `stopping`; the effect a stopping call asks for after comes marked, to be told to stop as it
//! is handed out; a step that waited for its turn is handed `Cancelled`; the window closes when
//! the last of its calls ended, and no target, `then` or error route of a stopping call is
//! followed. A quit does the same for every window, hands `applyError` a call that waited for its
//! subject, and waits for a replaced call's effect. A host tells the effect a stopping call asks
//! for to stop as it hands it out: an executor's job starts cancelled, and a shell's own effect is
//! told to stop at once. An exploration reaches each of those points.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const sim = uim.sim;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct {};
pub const Doc = enum { a, b };
/// Which document a window shows.
pub const DocRef = struct { doc: Doc };
/// What a call writes: its document.
pub const Page = struct { doc: Doc };

pub const machine: uim.Machine = .{
    .start = .openEach(.Doc),
    .state = State,
    .subject = Page,
    .turns = &.{.Library},
    .windows = &.{.{ .name = .Doc, .params = DocRef, .start = .to(.DocView) }},
    .app = &.{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .write, .do = .to(.@"Op.Write") },
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .store, .do = .to(.@"Op.Store") },
            .{ .name = .read, .do = .to(.@"Op.Read") },
            .{ .name = .note, .do = .to(.@"Op.Note") },
        } },
        .{ .name = .Failed, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
    .operations = &.{
        // Writes its document, records what it wrote, then reads the document back.
        .{
            .name = .@"Op.Write",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{ .Write, .Record, .Read },
            .errors = &.{.{ .name = .any, .do = .to(.Failed) }},
        },
        // As a write, under another name: a write of one window replaces a write of another.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{ .Write, .Record, .Read },
        },
        // Another writer of the document, which waits for a write of it.
        .{
            .name = .@"Op.Store",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{.Write},
        },
        .{
            .name = .@"Op.Read",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .params = DocRef,
            .subject = true,
            .reads = true,
            .effects = &.{.Read},
        },
        // Records a note in the library, whose turn it waits for behind any record.
        .{ .name = .@"Op.Note", .then = .stay, .mode = .concurrent, .params = DocRef, .effects = &.{.Record} },
    },
    .effects = &.{ .{ .name = .Write }, .{ .name = .Read }, .{ .name = .Record, .turn = .Library } },
    .other_errors = &.{.@"Disk.Full"},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = sim.Simulation(M);
const Rt = S.Rt;

/// What the steps of the calls saw, across the sessions of an exploration, whose seeds count
/// at once, each on a thread of its own.
const Seen = struct {
    /// A step heard its outcome with `stopping`.
    heard_stopping: Count = .init(0),
    /// A stopping call asked for an effect, which came marked.
    asked_stopping: Count = .init(0),
    /// A step that waited for its turn was handed `Cancelled` at a close or a quit.
    turn_stopped: Count = .init(0),
    /// `applyError` heard `Cancelled` for a call that waited for its subject.
    waited_stopped: Count = .init(0),
    /// A step heard its outcome with `stopping` while a quit waited.
    quit_stopping: Count = .init(0),

    const Count = std.atomic.Value(usize);

    fn count(n: *Count) void {
        _ = n.fetchAdd(1, .monotonic);
    }
};

/// The app core and the world. `heard` says each step a call was handed: "Op.Write Write
/// stopping;". With `fails`, a stopping write fails after its record.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    seen: *Seen,
    fails: bool = false,
    heard: std.ArrayList(u8) = .empty,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.heard.deinit(c.gpa);
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn opens(_: *const Core, a: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind) {
        return must(a.dupe(DocRef, &.{ .{ .doc = .a }, .{ .doc = .b } }));
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.Subject {
        return .{ .doc = call.params.doc };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Write", .@"Op.Save", .@"Op.Store" => .{ .Write = {} },
            .@"Op.Read" => .{ .Read = {} },
            .@"Op.Note" => .{ .Record = {} },
        };
        switch (l) {
            inline else => |how, effect| {
                must(c.heard.print(c.gpa, "{t} {t}{s}{s};", .{
                    op,
                    effect,
                    if (how == .failure) " failed" else "",
                    if (call.stopping) " stopping" else "",
                }));
                if (call.stopping) Seen.count(&c.seen.heard_stopping);
                if (call.stopping and c.runtime.quitPhase() == .waiting) Seen.count(&c.seen.quit_stopping);
                if (how == .failure) {
                    const record = comptime std.mem.eql(u8, @tagName(effect), "Record");
                    const stopped_turn = call.stopping and how.failure.name == .Cancelled and record;
                    if (stopped_turn) Seen.count(&c.seen.turn_stopped);
                    return .{ .fail = how.failure };
                }
                const next: M.Next(op) = switch (op) {
                    // A stopping write records what it wrote, and reads nothing.
                    .@"Op.Write", .@"Op.Save" => switch (effect) {
                        .Write => .{ .Record = {} },
                        .Record => if (call.stopping)
                            (if (c.fails) .{ .fail = .{ .name = .@"Disk.Full", .cause = "full" } } else .done)
                        else
                            .{ .Read = {} },
                        else => .done,
                    },
                    else => .done,
                };
                if (call.stopping and next != .done and next != .fail) Seen.count(&c.seen.asked_stopping);
                return next;
            },
        }
    }

    pub fn applyError(c: *Core, comptime op: M.Operation, _: Rt.Call(op), err: Rt.OpError) void {
        must(c.heard.print(c.gpa, "{t} {t};", .{ op, err.name }));
        if (err.name == .Cancelled) Seen.count(&c.seen.waited_stopped);
    }

    const Make = struct {
        seen: *Seen,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .seen = mk.seen };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

/// The runtime of a core, its two windows open.
const Driven = struct {
    seen: Seen = .{},
    c: *Core,
    rt: *Rt,
    a: u64,
    b: u64,

    fn init(d: *Driven) !void {
        d.seen = .{};
        const mk: Core.Make = .{ .seen = &d.seen };
        d.c = try mk.make(gpa);
        d.rt = d.c.runtime;
        try expect(d.rt.start() == .shown);
        const open = d.rt.windows(gpa);
        defer gpa.free(open);
        try expectEqual(2, open.len);
        d.a = open[0].id;
        d.b = open[1].id;
    }

    fn deinit(d: *Driven) void {
        d.c.destroy();
    }

    /// Sends `action` to the window `w`, and returns the one effect it asked for.
    fn ask(d: *Driven, w: u64, comptime action: M.Action) !Held {
        try expect(d.rt.send(w, action, {}, null) == .shown);
        const started = d.rt.takeStarted();
        if (started.len != 1) return error.TestExpectedOneEffect;
        return .of(started[0]);
    }

    fn done(d: *Driven, h: Held) Rt.Event {
        return d.rt.resolve(h.id, h.step, .{ .result = switch (h.effect) {
            inline else => |effect| @unionInit(M.Result, @tagName(effect), {}),
        } });
    }
};

/// An effect handed out, with whether it came marked.
const Held = struct {
    id: u64,
    step: u32,
    effect: M.Effect,
    stopping: bool,

    fn of(r: *const Rt.Request) Held {
        return .{ .id = r.call.id, .step = r.step, .effect = r.waitsFor().?, .stopping = r.stopping };
    }
};

test "a closing window's calls hear their outcomes stopping, ask for marked effects, and close it after the last" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    // The other window's write holds the library's turn while its record runs.
    const write_b = try d.ask(d.b, .save);
    try expect(d.done(write_b) == .shown);
    const record_b = Held.of(d.rt.takeStarted()[0]);
    try expectEqual(.Record, record_b.effect);
    // In the window that closes: a write at its write, a read, and a note behind the record.
    const write_a = try d.ask(d.a, .write);
    const read_a = try d.ask(d.a, .read);
    try expect(d.rt.send(d.a, .note, {}, null) == .shown);
    try expectEqual(0, d.rt.takeStarted().len);

    const closing = d.rt.send(d.a, .close, {}, null);
    try expect(closing == .shown);
    const w = closing.shown.window(d.a).?;
    try expect(w.closing);
    // The note's step that waited is handed `Cancelled`, and the note ends.
    try expectEqualStrings("Op.Save Write;Op.Note Record failed stopping;", d.c.heard.items);
    try expectEqual(1, d.seen.turn_stopped.load(.monotonic));
    try expectEqual(3, closing.shown.running.len);
    try expect(d.rt.isStopping(write_a.id) and d.rt.isStopping(read_a.id) and !d.rt.isStopping(write_b.id));
    for (closing.shown.running) |r| if (r.window.? == d.a) try expect(!r.cancellable);

    // The write hears its write stopping, and asks for its record, which waits for its turn.
    try expect(d.done(write_a) == .shown);
    try expectEqual(0, d.rt.takeStarted().len);
    // The other window's record ends: that write goes on to its read, unmarked, and the closing
    // window's record is handed out, marked.
    try expect(d.done(record_b) == .shown);
    const after_b = d.rt.takeStarted();
    try expectEqual(2, after_b.len);
    const first_is_b = after_b[0].call.id == write_b.id;
    const read_b = Held.of(after_b[if (first_is_b) 0 else 1]);
    const record_a = Held.of(after_b[if (first_is_b) 1 else 0]);
    try expect(read_b.id == write_b.id and read_b.effect == .Read and !read_b.stopping);
    try expect(record_a.id == write_a.id and record_a.effect == .Record and record_a.stopping);
    // The read ends; the window waits for the record.
    const after_read = d.done(read_a);
    try expect(after_read.shown.window(d.a).?.closing);
    // The record ends the write, which reads nothing, and the window closes.
    const closed = d.done(record_a);
    try expect(closed == .shown and closed.shown.window(d.a) == null);
    try expectEqual(0, d.rt.takeStarted().len);
    try expectEqualStrings(
        "Op.Save Write;Op.Note Record failed stopping;Op.Write Write stopping;Op.Save Record;" ++
            "Op.Read Read stopping;Op.Write Record stopping;",
        d.c.heard.items,
    );
    try expect(d.done(read_b) == .shown);
}

test "a quit stops every call: one that waited for its subject hears `Cancelled`, a replaced one is waited for" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    d.c.fails = true;
    const write_a = try d.ask(d.a, .write);
    // A store of the same document waits for the write before its first step.
    try expect(d.rt.send(d.a, .store, {}, null) == .shown);
    try expectEqual(0, d.rt.takeStarted().len);
    // A read the next one replaced, whose effect is in flight.
    const first_read = try d.ask(d.b, .read);
    const read_b = try d.ask(d.b, .read);
    try expect(!d.rt.isInFlight(first_read.id) and d.rt.awaits(first_read.id));

    const quitting = d.rt.send(null, .quit, {}, null);
    try expect(quitting == .shown and quitting.shown.quit == .waiting);
    try expectEqualStrings("Op.Read Superseded;Op.Store Cancelled;", d.c.heard.items);
    try expectEqual(1, d.seen.waited_stopped.load(.monotonic));
    try expect(d.rt.isStopping(first_read.id));

    // The write asks for its record, marked, and its failure follows no route: no window changes.
    try expect(d.done(write_a).shown.quit == .waiting);
    const record_a = Held.of(d.rt.takeStarted()[0]);
    try expect(record_a.stopping);
    try expect(d.done(read_b).shown.quit == .waiting);
    const failed = d.done(record_a);
    try expect(failed == .shown and failed.shown.quit == .waiting);
    for (failed.shown.windows) |*w| {
        try expect(w.@"error" == null and w.stack.len == 1 and w.stack[0].view == .DocView);
    }
    // The replaced read's effect ends last, and with it the session.
    try expect(d.done(first_read) == .finished);
    try expectEqualStrings(
        "Op.Read Superseded;Op.Store Cancelled;Op.Write Write stopping;Op.Read Read stopping;" ++
            "Op.Write Record stopping;",
        d.c.heard.items,
    );
}

/// What a test of a host saw: the ids of the two windows, the shell's effects handed out ('e') and
/// told to stop ('s'), and whether the session finished. A stop is answered with `Cancelled`.
const ShellSeen = struct {
    const Host = uim.Host(M);
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    host: ?*Host = null,
    windows: [2]u64 = .{ 0, 0 },
    seen: [8]u8 = undefined,
    count: usize = 0,
    finished: bool = false,

    fn of(ctx: ?*anyopaque) *ShellSeen {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn lock(s: *ShellSeen) void {
        s.mutex.lockUncancelable(std.testing.io);
    }

    /// Unlocks what was seen, and wakes a `wait`.
    fn unlock(s: *ShellSeen) void {
        s.mutex.unlock(std.testing.io);
        s.changed.broadcast(std.testing.io);
    }

    fn note(s: *ShellSeen, b: u8) void {
        if (s.count < s.seen.len) s.seen[s.count] = b;
        s.count += 1;
    }

    fn onEvent(ctx: ?*anyopaque, event: Host.Event, _: Host.Answers) void {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        switch (event) {
            .shown => |shown| if (s.windows[0] == 0 and shown.windows.len == 2) {
                s.windows = .{ shown.windows[0].id, shown.windows[1].id };
            },
            .finished => s.finished = true,
            else => {},
        }
    }

    fn onEffect(ctx: ?*anyopaque, _: *const Host.Request) void {
        const s = of(ctx);
        s.lock();
        defer s.unlock();
        s.note('e');
    }

    fn onEffectStop(ctx: ?*anyopaque, id: u64, step: u32) void {
        const s = of(ctx);
        s.lock();
        s.note('s');
        s.unlock();
        _ = s.host.?.resolve(id, step, .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } });
    }

    /// Waits until `done` holds of what was seen, for at most 20 s.
    fn wait(s: *ShellSeen, comptime done: fn (*const ShellSeen) bool) !void {
        const timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };
        const deadline = timeout.toDeadline(std.testing.io);
        s.mutex.lockUncancelable(std.testing.io);
        defer s.mutex.unlock(std.testing.io);
        while (!done(s)) try s.changed.waitTimeout(std.testing.io, &s.mutex, deadline);
    }

    fn opened(s: *const ShellSeen) bool {
        return s.windows[0] != 0;
    }

    fn ended(s: *const ShellSeen) bool {
        return s.finished;
    }
};

test "a host tells the effect a stopping call asks for to stop as it hands it out, a job and a shell's own" {
    const Host = ShellSeen.Host;
    const Executor = struct {
        /// Lets a write end.
        go: std.atomic.Value(bool) = .init(false),
        /// The record's job ran: 1 not told to stop as it started, 2 told.
        record: std.atomic.Value(u8) = .init(0),

        pub fn run(x: *@This(), comptime effect: M.Effect, job: *Host.Job, _: M.RequestOf(effect)) !void {
            // A record is a write, which runs to its end; so does a write, once it may.
            if (effect == .Record) return x.record.store(if (job.isCancelled()) 2 else 1, .release);
            while (!x.go.load(.acquire)) try job.io.sleep(.fromMilliseconds(1), .awake);
        }

        pub fn cancel(_: *@This(), _: *Host.Job) void {}
    };
    for ([_]bool{ true, false }) |record_by_executor| {
        var seen: ShellSeen = .{};
        var counts: Seen = .{};
        const mk: Core.Make = .{ .seen = &counts };
        const c = try mk.make(gpa);
        defer c.destroy();
        var x: Executor = .{};
        const all = Host.routesOf(&.{ .Write, .Read, .Record }, &x);
        const writes = Host.routesOf(&.{ .Write, .Read }, &x);
        const host = try Host.create(gpa, std.testing.io, c.runtime, .{
            .routes = if (record_by_executor) &all else &writes,
            .ctx = &seen,
            .onEvent = ShellSeen.onEvent,
            .onEffect = ShellSeen.onEffect,
            .onEffectStop = ShellSeen.onEffectStop,
        });
        defer host.destroy();
        seen.host = host;
        _ = host.start();
        try seen.wait(ShellSeen.opened);
        _ = host.send(seen.windows[0], .write, {}, null);
        _ = host.send(null, .quit, {}, null);
        // The write ends; its step, stopping, asks for the record, which is told to stop at once.
        x.go.store(true, .release);
        try seen.wait(ShellSeen.ended);
        if (record_by_executor) {
            try expectEqual(2, x.record.load(.acquire));
        } else {
            try expectEqualStrings("es", seen.seen[0..seen.count]);
        }
    }
}

test "an exploration reaches a close and a quit that stop calls, and every point of them" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var seen: Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 300, .messages = 40 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{ .{ .closing = .Doc }, .{ .turn_waited = .Library } }) |p| {
        if (!found.coverage.has(p)) std.debug.print("missed: {f}\n", .{p});
        try expect(found.coverage.has(p));
    }
    try expect(seen.heard_stopping.load(.monotonic) > 10);
    try expect(seen.asked_stopping.load(.monotonic) > 0);
    try expect(seen.turn_stopped.load(.monotonic) > 0);
    try expect(seen.waited_stopped.load(.monotonic) > 0);

    // An exploration sends the quit where it never did, at the start; a session through a host
    // quits while calls run, and the calls stop there.
    var hosted: Seen = .{};
    const through_host: Core.Make = .{ .seen = &hosted };
    for (0..16) |seed| if (try S.simulateHosted(gpa, std.testing.io, &through_host, seed, 300)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    try expect(hosted.quit_stopping.load(.monotonic) > 0);
}
