//! A quit that waits for the calls that run (ui-machine-format.md, section 10): the action that
//! quits is taken on every view, a dialog that takes no global action among them; with no call
//! in flight the session finishes at the quit, and with some the runtime is quitting. It refuses
//! every action, and every call stops (ADR 0237): one that waits for its turn ends at once, one a
//! newer one replaced is waited for until its effect ends, and `step` hears each report with
//! `stopping`, where a core that stops asks for no read; each end shows the views again,
//! `quit` `waiting`, and `finished` follows the last. A host tells every job to stop at the quit, and an
//! executor ends at once or goes on. A log of such a session replays, and an exploration reaches
//! the point of a quit that waited.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct {};

/// What a call that writes acts on.
pub const Folder = struct { path: []const u8 };

/// Something changed outside.
pub const Changed = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .global = &.{
        .{ .name = .quit, .do = .quit },
        .{ .name = .open, .do = .to(.Dialog) },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .actions = &.{
                .{ .name = .load, .do = .to(.@"Op.Load") },
                .{ .name = .write, .do = .to(.@"Op.Write") },
                .{ .name = .save, .do = .to(.@"Op.Save") },
            },
        },
        // A dialog takes no global action, and takes the one that quits all the same.
        .{
            .name = .Dialog,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .save, .do = .to(.@"Op.Save") },
            },
        },
    },
    .operations = &.{
        // Two steps, a write and then a read, while the machine waits.
        .{ .name = .@"Op.Save", .then = .stay, .subject = true, .effects = &.{ .Write, .Read } },
        .{
            .name = .@"Op.Load",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .reads = true,
            .effects = &.{.Read},
        },
        .{ .name = .@"Op.Write", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.Write} },
    },
    .effects = &.{ .{ .name = .Write }, .{ .name = .Read } },
    .notifications = &.{.{ .name = .changed, .type = Changed }},
    .tasks = &.{.{ .name = .Look, .op = .@"Op.Load", .while_running = .once_more }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);
const Host = uim.Host(M);
const Log = uim.MessageLog(M);

/// The app core, and the world of the simulator. `steps` says each step a call was handed:
/// "Op.Save first", "Op.Save Write", "Op.Save Write stopping". A save that stops reads nothing
/// after its write.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    steps: std.ArrayList(u8) = .empty,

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
        c.one().destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .path = "/work" };
    }

    pub fn doing(_: *const Core, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) []const u8 {
        return must(a.print("{t}: {s}", .{ op, if (call.effect) |e| @tagName(e) else "waiting" }));
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const ended = if (last) |l| switch (l) {
            inline else => |_, effect| @tagName(effect),
        } else "first";
        must(c.steps.print(c.gpa, "{t} {s}{s};", .{ op, ended, if (call.stopping) " stopping" else "" }));
        const l = last orelse return switch (op) {
            .@"Op.Save", .@"Op.Write" => .{ .Write = {} },
            .@"Op.Load" => .{ .Read = {} },
        };
        if (op == .@"Op.Save" and l == .Write and !call.stopping) return .{ .Read = {} };
        return .done;
    }

    pub fn onExternal(_: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {}

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            return create(a);
        }
    };

    /// The calls that asked for an effect in the last message, by their operation.
    fn started(c: *Core, comptime n: usize) ![n]*const Rt.Request {
        const list = c.one().takeStarted();
        if (list.len != n) return error.TestExpectedOtherEffects;
        return list[0..n].*;
    }

    fn done(c: *Core, r: *const Rt.Request) One.Event {
        return c.one().resolve(r.call.id, r.step, .{ .result = switch (r.waitsFor().?) {
            inline else => |effect| @unionInit(M.Result, @tagName(effect), {}),
        } });
    }
};

fn shown(ev: One.Event) !*const One.Shown {
    if (ev != .shown) return error.TestExpectedShown;
    return ev.shown;
}

fn rejected(ev: One.Event) !uim.runtime.RejectedReason {
    if (ev != .rejected) return error.TestExpectedRejected;
    return ev.rejected.reason;
}

test "the action that quits is taken on every view, one that takes no global action too" {
    const dialog = M.machine.views[@backingInt(M.View.Dialog)];
    try expect(!dialog.global);
    var quits = false;
    for (dialog.accepts) |info| quits = quits or info.def.do == .quit;
    try expect(quits);
    // The other global actions stay the views' that take them.
    for (dialog.accepts) |info| try expect(info.def.action != @backingInt(M.Action.open));

    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = try shown(c.one().send(.open, {}, null));
    try expect(c.one().isAvailable(.quit));
    // A dialog whose call blocks takes it too, and with nothing else in flight the session ends.
    _ = try shown(c.one().send(.save, {}, null));
    try expectEqual(1, c.one().takeStarted().len);
    try std.testing.expectEqualSlices(M.Action, &.{.quit}, c.one().availableActions());
    const quitting = try shown(c.one().send(.quit, {}, null));
    try expect(quitting.quit == .waiting);
    try expectEqual(.Dialog, quitting.top().view);
}

test "a quit with no call in flight finishes the session at once" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = try shown(c.one().send(.open, {}, null));
    try expect(c.one().send(.quit, {}, null) == .finished);
    try expectEqual(.not_running, try rejected(c.one().send(.close, {}, null)));
}

test "a quit waits for the calls that run, takes nothing but their reports, and finishes after the last" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = try shown(c.one().send(.load, {}, null));
    const load = (try c.started(1))[0];
    _ = try shown(c.one().send(.save, {}, null));
    const save = (try c.started(1))[0];
    const quitting = try shown(c.one().send(.quit, {}, null));
    try expect(quitting.quit == .waiting);
    try expectEqual(2, quitting.running.len);
    try expectEqual(0, quitting.actions.len);
    try expectEqual(0, quitting.withheld.len);
    for (quitting.running) |r| try expect(!r.cancellable);
    try expectEqualStrings("Op.Save: Write", quitting.blocking().?.doing);
    const revision = quitting.revision;

    // Every action is refused, a second quit too, and so is what is not a report.
    try expectEqual(.busy, try rejected(c.one().send(.quit, {}, null)));
    try expectEqual(.busy, try rejected(c.one().send(.close, {}, null)));
    try expectEqual(.busy, try rejected(c.one().notify(.{ .changed = .{} })));
    try expectEqual(.busy, try rejected(c.one().cancel(load.call.id)));
    try expectEqual(.busy, try rejected(c.one().startTask(.Look)));
    try expect((try shown(c.one().refresh())).quit == .waiting);

    // The save hears its write, stopping, and asks for no read.
    const after_save = try shown(c.done(save));
    try expect(after_save.quit == .waiting);
    try expectEqual(revision, after_save.revision);
    try expectEqual(1, after_save.running.len);
    try expectEqual(.@"Op.Load", after_save.running[0].op);
    try expectEqual(0, c.one().takeStarted().len);
    // The last call ends with a failure as with a result.
    const cancelled: Rt.Outcome = .{ .failure = .{ .name = .Cancelled, .cause = "told to stop" } };
    try expect(c.one().resolve(load.call.id, load.step, cancelled) == .finished);
    try expectEqualStrings("Op.Load first;Op.Save first;Op.Save Write stopping;Op.Load Read stopping;", c.steps.items);
    try expectEqual(.not_running, try rejected(c.one().send(.load, {}, null)));
}

test "a quit ends a call that waits for its turn, waits for one a newer one replaced, and starts no marked task" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = try shown(c.one().send(.write, {}, null));
    const write = (try c.started(1))[0];
    const write_id = write.call.id;
    // A save of the same folder waits for the write; a load replaced by another, and a task marked.
    _ = try shown(c.one().send(.save, {}, null));
    try expectEqual(0, c.one().takeStarted().len);
    _ = try shown(c.one().send(.quit, {}, null));
    try expectEqual(1, c.runtime.background.count());
    try expect(c.one().waiting() == null);
    try expect(c.one().resolve(write_id, 1, .{ .result = .{ .Write = {} } }) == .finished);

    const d = Core.create(gpa);
    defer d.destroy();
    _ = d.one().start();
    _ = try shown(d.one().send(.load, {}, null));
    const first = (try d.started(1))[0];
    const first_id = first.call.id;
    _ = try shown(d.one().send(.load, {}, null));
    const second = (try d.started(1))[0];
    _ = try shown(d.one().startTask(.Look));
    const look = (try d.started(1))[0];
    _ = try shown(d.one().startTask(.Look));
    const quitting = try shown(d.one().send(.quit, {}, null));
    try expectEqual(2, quitting.running.len);
    // The replaced load's effect is waited for: its outcome goes to nobody.
    try expect(d.one().awaits(first_id));
    _ = try shown(d.done(look));
    try expectEqual(0, d.one().takeStarted().len);
    const after_second = try shown(d.done(second));
    try expect(after_second.quit == .waiting and after_second.running.len == 0);
    try expect(d.one().resolve(first_id, 1, .{ .result = .{ .Read = {} } }) == .finished);
    try expectEqualStrings(
        "Op.Load first;Op.Load first;Op.Load first;Op.Load Read stopping;Op.Load Read stopping;",
        d.steps.items,
    );
}

test "a host tells every job to stop at a quit, shows each end, and finishes after the last report" {
    const Executor = struct {
        /// Lets the write end.
        go: std.atomic.Value(bool) = .init(false),
        told: std.atomic.Value(usize) = .init(0),

        pub fn run(x: *@This(), comptime effect: M.Effect, job: *Host.Job, _: M.RequestOf(effect)) !void {
            // A read ends as it is told to stop; a write goes on to its end.
            while (true) {
                if (effect == .Read and job.isCancelled()) return error.Canceled;
                if (effect == .Write and x.go.load(.acquire)) return;
                try job.io.sleep(.fromMilliseconds(1), .awake);
            }
        }

        pub fn cancel(x: *@This(), _: *Host.Job) void {
            _ = x.told.fetchAdd(1, .monotonic);
        }
    };
    const Events = struct {
        mutex: Io.Mutex = .init,
        changed: Io.Condition = .init,
        /// Of each event: 'q' and the number of calls for one shown while quitting, 's' for any
        /// other shown, 'f' for `finished`.
        seen: [32]u8 = undefined,
        count: usize = 0,
        /// Where `next` looks on from.
        cursor: usize = 0,

        fn onEvent(ctx: ?*anyopaque, event: Host.Event, _: Host.Answers) void {
            const e: *@This() = @ptrCast(@alignCast(ctx.?));
            const one: []const u8 = switch (event) {
                .shown => |s| if (s.quit == .waiting) &.{ 'q', '0' + @as(u8, @intCast(s.running.len)) } else "s",
                .finished => "f",
                else => "?",
            };
            e.mutex.lockUncancelable(io);
            for (one) |b| if (e.count < e.seen.len) {
                e.seen[e.count] = b;
                e.count += 1;
            };
            e.mutex.unlock(io);
            e.changed.broadcast(io);
        }

        /// Waits for the next `part`, past what was seen before it, and returns what was seen up
        /// to its end.
        fn next(e: *@This(), part: []const u8) ![]const u8 {
            const deadline = timeout.toDeadline(io);
            e.mutex.lockUncancelable(io);
            defer e.mutex.unlock(io);
            while (true) {
                if (std.mem.indexOfPos(u8, e.seen[0..e.count], e.cursor, part)) |at| {
                    e.cursor = at + part.len;
                    return e.seen[0..e.cursor];
                }
                e.changed.waitTimeout(io, &e.mutex, deadline) catch |err| {
                    std.debug.print("no {s} after {s}\n", .{ part, e.seen[0..e.count] });
                    return err;
                };
            }
        }
    };
    const c = Core.create(gpa);
    defer c.destroy();
    var x: Executor = .{};
    var events: Events = .{};
    const routes = Host.routesOf(&.{ .Read, .Write }, &x);
    const host = try Host.create(gpa, io, c.runtime, .{ .routes = &routes, .ctx = &events, .onEvent = Events.onEvent });
    defer host.destroy();
    _ = host.start();
    const main = uim.runtime.main_window;
    _ = host.send(main, .write, {}, null);
    _ = host.send(main, .load, {}, null);
    _ = host.send(main, .quit, {}, null);
    // The read is told to stop and ends; the write is told and goes on.
    const quitting = try events.next("q2q1");
    try expectEqualStrings("sssq2q1", quitting);
    try expectEqual(2, x.told.load(.monotonic));
    x.go.store(true, .release);
    try expectEqualStrings("sssq2q1f", try events.next("f"));
}

/// How long a test of a host waits for what its threads do before it fails.
const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

test "a log of a session with a quit that waited replays with every check holding" {
    const c = Core.create(gpa);
    defer c.destroy();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {});
    c.runtime.recorder = log.recorder();
    _ = c.one().start();
    _ = c.one().send(.load, {}, null);
    const load = (try c.started(1))[0];
    _ = c.one().send(.save, {}, null);
    const save = (try c.started(1))[0];
    _ = c.one().send(.quit, {}, null);
    _ = c.one().send(.close, {}, null);
    _ = c.done(save);
    _ = c.done(load);
    c.runtime.recorder = null;

    var reader = try Log.Reader.init(gpa, out.written());
    defer reader.deinit();
    const copy = Core.create(gpa);
    defer copy.destroy();
    var replay = try reader.replaying(copy.runtime);
    var messages: usize = 0;
    var last: ?Rt.Event = null;
    while (try replay.next()) |r| {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        messages += 1;
        last = r.event;
    }
    try expectEqual(7, messages);
    try expect(last.? == .finished);
    try expectEqualStrings(c.steps.items, copy.steps.items);
}

test "an exploration reaches the point of a quit that waited, and every call ends after it" {
    var quitting: usize = 0;
    for (S.points) |p| quitting += @intFromBool(p == .quitting);
    try expectEqual(1, quitting);
    const text = try std.fmt.allocPrint(gpa, "{f}", .{@as(S.Point, .quitting)});
    defer gpa.free(text);
    try expectEqualStrings(".quitting", text);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    try expect(found.coverage.has(.quitting));
    try expect(found.coverage.has(.{ .action = .{ .view = .Dialog, .action = .quit } }));
}
