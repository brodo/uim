//! A quit runs the machine's quit operation first, whatever blocks
//! (docs/adr/0265-a-quit-runs-the-machines-quit-operation-whatever-blocks.md). The machine `Saves`
//! names `Op.Save` its `at_quit`, which writes and then, where the app core says so, asks with
//! `SaveDialog`; its action that quits is the app's `quit`, whose `do` is `.quit`. Its start is a
//! blocking call in no window; `Op.Work` a blocking call of a window, which goes on to a dialog;
//! `Op.Ask` a blocking call that asks with `AskDialog`; `Draft` a dialog that requires the draft,
//! which `Op.Discard`, a blocking call that goes back, discards.
//!
//! - The quit is taken while the start runs, and while a blocking call of the window runs: the
//!   call of `Op.Save` is made beside it, holding no slot, in the window the quit was sent to, or
//!   in none for one sent to the app or to a window that is closing, which takes the quit and no
//!   other action. While it runs the app decides: every action is busy, a
//!   second quit and a close among them, and so are a cancel of another call and a start of a
//!   task; a call that ends follows no target, and no job is told to stop.
//! - Its question opens over a window whose blocking call runs, and takes its answer; the quit
//!   then waits for the calls that run. Its cancel withdraws the quit: actions are taken again,
//!   and `withdrawn` counts it. A question another call asks meanwhile opens once the quit is
//!   withdrawn, and ends with the quit where it goes on. A question of the call of no window
//!   fails it with `Internal`, and the quit goes on.
//! - A view whose `requires` a call that ends while the app decides took away stays, as every view
//!   does; once the quit is withdrawn it is left as its `requires` says.
//! - A log of a session that decided and withdrew replays; a simulated session reaches the points
//!   of the quit's call and of a quit withdrawn, and answers the question to end.
//! - The simulator reads the action that quits from the app and global actions: it compiles for a
//!   machine whose 41 views accept 1240 actions and none quits, within the default limit of
//!   branches (`Bulk`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const must = uim.must;
const assert = std.debug.assert;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const gpa = std.testing.allocator;
const io = std.testing.io;

/// `drafted` until the draft is discarded.
pub const State = struct { drafted: bool = true };
/// The params of the dialogs: what they ask.
pub const Question = struct { text: []const u8 };

pub const holds = struct {
    pub fn drafted(d: bool) bool {
        return d;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = State,
    .conditions = &.{.{ .name = .drafted, .reads = &.{.state(.drafted)} }},
    .holds = holds,
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{.{ .name = .quit, .do = .quit }},
    .global = &.{.{ .name = .close, .do = .close }},
    .at_quit = .@"Op.Save",
    .views = &.{
        .{ .name = .DocView, .kind = .main, .actions = &.{
            .{ .name = .work, .do = .to(.@"Op.Work") },
            .{ .name = .ask, .do = .to(.@"Op.Ask") },
            .{ .name = .draft, .do = .to(.Draft) },
        } },
        .{ .name = .Worked, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
        .{
            .name = .Draft,
            .kind = .dialog,
            .requires = .{ .holds = .drafted, .otherwise = .back },
            .actions = &.{
                .{ .name = .discard, .do = .to(.@"Op.Discard") },
                .{ .name = .keep, .do = .back },
            },
        },
        .{ .name = .SaveDialog, .kind = .dialog, .params = Question, .actions = &.{
            .{ .name = .@"save.yes", .do = .answer },
            .{ .name = .@"save.cancel", .do = .cancel },
        } },
        .{ .name = .AskDialog, .kind = .dialog, .params = Question, .actions = &.{
            .{ .name = .@"ask.yes", .do = .answer },
            .{ .name = .@"ask.no", .do = .cancel },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Load", .then = .open(.Doc), .effects = &.{.Read} },
        .{ .name = .@"Op.Save", .then = .quit, .cancellable = true, .asks = &.{.SaveDialog}, .effects = &.{.Write} },
        .{ .name = .@"Op.Work", .then = .to(.Worked), .effects = &.{.Write} },
        .{ .name = .@"Op.Discard", .then = .back, .effects = &.{.Write} },
        .{ .name = .@"Op.Ask", .then = .stay, .cancellable = true, .asks = &.{.AskDialog}, .effects = &.{.Read} },
        .{ .name = .@"Op.Peek", .mode = .concurrent, .then = .stay, .effects = &.{.Read} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Write } },
    .tasks = &.{.{ .name = .Peek, .op = .@"Op.Peek" }},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const S = uim.sim.Simulation(M);
const Host = uim.Host(M);
const Log = uim.MessageLog(M);

/// The app core: each call asks for the one effect of its operation; after its write the save
/// asks where `asks` says so, and `Op.Ask` always asks after its read. `steps` records how each
/// call of `Op.Save` and `Op.Ask` ended, and whether it stopped. `Op.Discard`'s write discards the
/// draft.
const Core = struct {
    asks: bool = false,
    drafted: bool = true,
    steps: std.ArrayList(u8) = .empty,

    fn deinit(c: *Core) void {
        c.steps.deinit(gpa);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .drafted = c.drafted };
    }

    fn note(c: *Core, comptime op: M.Operation, comptime what: []const u8, stopping: bool) void {
        must(c.steps.print(gpa, "{t} {s}{s};", .{ op, what, if (stopping) " stopping" else "" }));
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Load", .@"Op.Ask", .@"Op.Peek" => .{ .Read = {} },
            .@"Op.Save", .@"Op.Work", .@"Op.Discard" => .{ .Write = {} },
        };
        switch (op) {
            .@"Op.Discard" => switch (l) {
                inline else => |how| {
                    if (how == .failure) return .{ .fail = how.failure };
                    c.drafted = false;
                    return .done;
                },
            },
            .@"Op.Save" => switch (l) {
                .Write => |how| {
                    if (how == .failure) return .{ .fail = how.failure };
                    if (!c.asks) {
                        c.note(op, "saved", call.stopping);
                        return .done;
                    }
                    return .{ .ask = .{ .SaveDialog = .{ .text = "Save the documents?" } } };
                },
                .asked => |how| switch (how) {
                    .result => {
                        c.note(op, "answered", call.stopping);
                        return .done;
                    },
                    .failure => |e| {
                        c.note(op, "cancelled", call.stopping);
                        return .{ .fail = e };
                    },
                },
            },
            .@"Op.Ask" => switch (l) {
                .Read => |how| {
                    if (how == .failure) return .{ .fail = how.failure };
                    if (call.stopping) return .done;
                    return .{ .ask = .{ .AskDialog = .{ .text = "Go on?" } } };
                },
                .asked => |how| switch (how) {
                    .result => {
                        c.note(op, "answered", call.stopping);
                        return .done;
                    },
                    .failure => |e| {
                        c.note(op, "cancelled", call.stopping);
                        return .{ .fail = e };
                    },
                },
            },
            else => switch (l) {
                inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
            },
        }
    }
};

fn shown(ev: Rt.Event) !*const Rt.Shown {
    if (ev != .shown) return error.TestExpectedShown;
    return ev.shown;
}

fn rejected(ev: Rt.Event) !uim.runtime.RejectedReason {
    if (ev != .rejected) return error.TestExpectedRejected;
    return ev.rejected.reason;
}

/// The one effect the last message asked for, of a call of `op`.
fn started(rt: *Rt, op: M.Operation) !*const Rt.Request {
    const list = rt.takeStarted();
    if (list.len != 1) return error.TestExpectedOneEffect;
    try expectEqual(op, list[0].call.op);
    return list[0];
}

fn done(rt: *Rt, r: *const Rt.Request) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = switch (r.waitsFor().?) {
        inline else => |effect| @unionInit(M.Result, @tagName(effect), {}),
    } });
}

/// A runtime of a core, started, its one window open, with nothing in flight.
const Driven = struct {
    core: Core = .{},
    rt: *Rt,
    doc: u64,

    fn init(d: *Driven, asks: bool) !void {
        d.core = .{ .asks = asks };
        d.rt = Rt.create(gpa, .of(&d.core));
        _ = try shown(d.rt.start());
        const opened = try shown(done(d.rt, try started(d.rt, .@"Op.Load")));
        d.doc = opened.windows[0].id;
    }

    fn deinit(d: *Driven) void {
        d.rt.destroy();
        d.core.deinit();
    }

    fn send(d: *Driven, comptime action: M.Action) Rt.Event {
        return d.rt.send(d.doc, action, {}, null);
    }

    fn top(d: *Driven) M.View {
        return d.rt.top(d.doc).?.view;
    }
};

test "the quit is taken while the start runs: the save runs beside it, in no window" {
    var core: Core = .{};
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const waits = try shown(rt.start());
    try expectEqual(0, waits.windows.len);
    try expect(waits.blocking(null) != null);
    const load = try started(rt, .@"Op.Load");

    try expect(rt.isAvailable(null, .quit));
    const deciding = try shown(rt.send(null, .quit, {}, null));
    try expectEqual(.deciding, deciding.quit);
    try expectEqual(2, deciding.running.len);
    const save = try started(rt, .@"Op.Save");
    // It holds no slot, runs in no window, and the app offers nothing while it decides.
    try expectEqual(.concurrent, save.call.mode);
    try expect(save.call.window == null);
    try expectEqual(load.call.id, deciding.blocking(null).?.id);
    try expectEqual(0, deciding.app_actions.len);
    try expectEqual(.busy, try rejected(rt.send(null, .quit, {}, null)));
    try expectEqual(.busy, try rejected(rt.startTask(null, .Peek)));

    // The save done, the quit waits for the start, which stops and opens no window.
    const waiting = try shown(done(rt, save));
    try expectEqual(.waiting, waiting.quit);
    try expect(done(rt, load) == .finished);
    try expectEqualSlices(u8, "Op.Save saved;", core.steps.items);
}

test "while the save runs, every action is busy, and a call that ends follows no target" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(false);
    defer d.deinit();
    _ = try shown(d.send(.work));
    const work = try started(d.rt, .@"Op.Work");

    // The app's quit sent to a window is made there, though a blocking call of it runs.
    const deciding = try shown(d.send(.quit));
    try expectEqual(.deciding, deciding.quit);
    const save = try started(d.rt, .@"Op.Save");
    try expectEqual(d.doc, save.call.window.?.id);
    try expectEqual(0, deciding.window(d.doc).?.actions.len);
    for (deciding.running) |r| try expectEqual(r.op == .@"Op.Save", r.cancellable);
    try expectEqual(.busy, try rejected(d.send(.quit)));
    try expectEqual(.busy, try rejected(d.rt.send(null, .quit, {}, null)));
    try expectEqual(.busy, try rejected(d.send(.close)));
    try expectEqual(.busy, try rejected(d.rt.cancel(work.call.id)));
    try expectEqual(.busy, try rejected(d.rt.startTask(null, .Peek)));
    // No job is told to stop while the app decides.
    try expect(!d.rt.isStopping(work.call.id) and !work.stopping);

    // The work ends, and its `then` is not followed: the window shows what it showed.
    const ended = try shown(done(d.rt, work));
    try expectEqual(.deciding, ended.quit);
    try expectEqual(.DocView, d.top());
    try expect(done(d.rt, save) == .finished);
}

test "the save's question opens over a window whose blocking call runs, and its answer goes on to the quit" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(true);
    defer d.deinit();
    _ = try shown(d.send(.work));
    const work = try started(d.rt, .@"Op.Work");
    _ = try shown(d.send(.quit));
    const save = try started(d.rt, .@"Op.Save");

    const asking = try shown(done(d.rt, save));
    try expectEqual(.deciding, asking.quit);
    try expectEqual(.SaveDialog, d.top());
    // The window's blocking call keeps its actions out, and the question takes its own.
    try expectEqualSlices(M.Action, &.{ .@"save.yes", .@"save.cancel" }, asking.window(d.doc).?.actions);
    try expectEqual(.busy, try rejected(d.send(.ok)));
    const waiting = try shown(d.send(.@"save.yes"));
    try expectEqual(.waiting, waiting.quit);
    try expectEqual(.DocView, d.top());
    // The work stops: its executor is told to, and the session finishes after it.
    try expect(d.rt.isStopping(work.call.id));
    try expect(done(d.rt, work) == .finished);
    try expectEqualSlices(u8, "Op.Save answered;", d.core.steps.items);
}

test "a cancelled question withdraws the quit, and the app takes actions again" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(true);
    defer d.deinit();
    _ = try shown(d.send(.work));
    const work = try started(d.rt, .@"Op.Work");
    _ = try shown(d.send(.quit));
    _ = try shown(done(d.rt, try started(d.rt, .@"Op.Save")));
    // The work that ends meanwhile opens nothing over the question.
    _ = try shown(done(d.rt, work));
    try expectEqual(.SaveDialog, d.top());

    const withdrawn = try shown(d.send(.@"save.cancel"));
    try expectEqual(.none, withdrawn.quit);
    try expectEqual(1, withdrawn.withdrawn);
    try expectEqual(.DocView, d.top());
    try expect(d.rt.isAvailable(d.doc, .work) and d.rt.isAvailable(null, .quit));
    try expectEqualSlices(u8, "Op.Save cancelled;", d.core.steps.items);

    // A second quit decides again, and the count stays.
    const again = try shown(d.send(.quit));
    try expectEqual(.deciding, again.quit);
    try expectEqual(1, again.withdrawn);
    _ = try shown(done(d.rt, try started(d.rt, .@"Op.Save")));
    try expect(d.send(.@"save.yes") == .finished);
}

test "a view a call took the ground of while the app decided stays, and is left once the quit is withdrawn" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(true);
    defer d.deinit();
    _ = try shown(d.send(.draft));
    _ = try shown(d.send(.discard));
    const discard = try started(d.rt, .@"Op.Discard");
    _ = try shown(d.send(.quit));
    _ = try shown(done(d.rt, try started(d.rt, .@"Op.Save")));

    // The discard ends: its `then` is not followed, and the draft stays under the question,
    // though what it requires is gone.
    const ended = try shown(done(d.rt, discard));
    try expect(!d.core.drafted);
    const stack = ended.window(d.doc).?.stack;
    try expectEqual(3, stack.len);
    try expectEqual(.Draft, stack[1].view);
    try expectEqual(.SaveDialog, d.top());
    // Withdrawn, the window is shown as the model says: the draft's `requires` leads back.
    const withdrawn = try shown(d.send(.@"save.cancel"));
    try expectEqual(.none, withdrawn.quit);
    try expectEqual(.DocView, d.top());

    // Where the quit goes on, the views stay as they are to its end.
    var on: Driven = .{ .rt = undefined, .doc = 0 };
    try on.init(false);
    defer on.deinit();
    _ = try shown(on.send(.draft));
    _ = try shown(on.send(.discard));
    const second = try started(on.rt, .@"Op.Discard");
    _ = try shown(on.send(.quit));
    const save = try started(on.rt, .@"Op.Save");
    try expectEqual(.deciding, (try shown(done(on.rt, second))).quit);
    try expectEqual(.Draft, on.top());
    try expect(done(on.rt, save) == .finished);
}

test "a question another call asks while the app decides opens once the quit is withdrawn" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(true);
    defer d.deinit();
    _ = try shown(d.send(.ask));
    const read = try started(d.rt, .@"Op.Ask");
    _ = try shown(d.send(.quit));
    _ = try shown(done(d.rt, try started(d.rt, .@"Op.Save")));
    try expectEqual(.SaveDialog, d.top());

    // The read ends with a question, which waits: the save's stays on top.
    const held = try shown(done(d.rt, read));
    try expectEqual(.SaveDialog, d.top());
    for (held.running) |r| if (r.op == .@"Op.Ask") try expectEqual(.AskDialog, r.asking.?);
    const withdrawn = try shown(d.send(.@"save.cancel"));
    try expectEqual(.none, withdrawn.quit);
    try expectEqual(.AskDialog, d.top());
    const offered: []const M.Action = &.{ .close, .quit, .@"ask.yes", .@"ask.no" };
    try expectEqualSlices(M.Action, offered, withdrawn.window(d.doc).?.actions);
    _ = try shown(d.send(.@"ask.yes"));
    try expectEqual(.DocView, d.top());

    // Where the quit goes on, a question that waits ends with it, stopping.
    _ = try shown(d.send(.ask));
    const second = try started(d.rt, .@"Op.Ask");
    _ = try shown(d.send(.quit));
    _ = try shown(done(d.rt, try started(d.rt, .@"Op.Save")));
    _ = try shown(done(d.rt, second));
    try expect(d.send(.@"save.yes") == .finished);
    try expectEqualSlices(
        u8,
        "Op.Save cancelled;Op.Ask answered;Op.Save answered;Op.Ask cancelled stopping;",
        d.core.steps.items,
    );
}

test "a question of the save of no window fails it with Internal, and the quit goes on" {
    var core: Core = .{ .asks = true };
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shown(rt.start());
    const load = try started(rt, .@"Op.Load");
    _ = try shown(rt.send(null, .quit, {}, null));
    const waiting = try shown(done(rt, try started(rt, .@"Op.Save")));
    try expectEqual(.waiting, waiting.quit);
    try expect(done(rt, load) == .finished);
}

test "a closing window takes the quit alone, and the save runs in no window" {
    var d: Driven = .{ .rt = undefined, .doc = 0 };
    try d.init(false);
    defer d.deinit();
    _ = try shown(d.send(.work));
    const work = try started(d.rt, .@"Op.Work");
    // The close waits for the work, and the window offers the quit alone meanwhile.
    const closing = (try shown(d.send(.close))).window(d.doc).?;
    try expect(closing.closing);
    try expectEqualSlices(M.Action, &.{.quit}, closing.actions);
    try expectEqual(.busy, try rejected(d.send(.work)));

    const deciding = try shown(d.send(.quit));
    try expectEqual(.deciding, deciding.quit);
    const save = try started(d.rt, .@"Op.Save");
    try expect(save.call.window == null);
    try expectEqual(0, deciding.window(d.doc).?.actions.len);
    try expectEqual(.busy, try rejected(d.send(.quit)));
    try expectEqual(.waiting, (try shown(done(d.rt, save))).quit);
    try expect(done(d.rt, work) == .finished);
    try expectEqualSlices(u8, "Op.Save saved;", d.core.steps.items);
}

test "a log of a session that decided, withdrew and quit replays with every check holding" {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {});
    var core: Core = .{ .asks = true };
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    rt.recorder = log.recorder();
    _ = rt.start();
    const doc = (try shown(done(rt, try started(rt, .@"Op.Load")))).windows[0].id;
    _ = rt.send(doc, .work, {}, null);
    const work = try started(rt, .@"Op.Work");
    _ = rt.send(doc, .quit, {}, null);
    _ = done(rt, try started(rt, .@"Op.Save"));
    _ = done(rt, work);
    _ = rt.send(doc, .@"save.cancel", {}, null);
    _ = rt.send(doc, .quit, {}, null);
    _ = done(rt, try started(rt, .@"Op.Save"));
    try expect(rt.send(doc, .@"save.yes", {}, null) == .finished);
    rt.recorder = null;

    var reader = try Log.Reader.init(gpa, out.written());
    defer reader.deinit();
    var copy: Core = .{ .asks = true };
    defer copy.deinit();
    const again = Rt.create(gpa, .of(&copy));
    defer again.destroy();
    var replay = try reader.replaying(again);
    var last: ?Rt.Event = null;
    while (try replay.next()) |r| {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        last = r.event;
    }
    try expect(last.? == .finished);
    try expectEqualSlices(u8, core.steps.items, copy.steps.items);
}

test "a host tells no job to stop while the app decides, and every job once the quit waits" {
    const Events = struct {
        mutex: Io.Mutex = .init,
        changed: Io.Condition = .init,
        /// Of each event: 'n' for one shown before the window opens, 'd' while the app decides,
        /// 'w' while the quit waits, 's' for any other shown, 'f' for `finished`; and 't' where a
        /// job was told to stop.
        seen: [32]u8 = undefined,
        count: usize = 0,
        /// Where `next` looks on from.
        cursor: usize = 0,
        /// The ids of the calls of the work and of the save, once an event listed them.
        work: u64 = 0,
        save: u64 = 0,

        fn onEvent(ctx: ?*anyopaque, event: Host.Event, _: Host.Answers) void {
            const e: *@This() = @ptrCast(@alignCast(ctx.?));
            if (event == .shown) {
                e.mutex.lockUncancelable(io);
                for (event.shown.running) |r| switch (r.op) {
                    .@"Op.Work" => e.work = r.id,
                    .@"Op.Save" => e.save = r.id,
                    else => {},
                };
                e.mutex.unlock(io);
            }
            e.note(switch (event) {
                .shown => |s| switch (s.quit) {
                    .none => if (s.windows.len == 0) 'n' else 's',
                    .deciding => 'd',
                    .waiting => 'w',
                },
                .finished => 'f',
                else => '?',
            });
        }

        fn note(e: *@This(), one: u8) void {
            e.mutex.lockUncancelable(io);
            if (e.count < e.seen.len) {
                e.seen[e.count] = one;
                e.count += 1;
            }
            e.mutex.unlock(io);
            e.changed.broadcast(io);
        }

        /// The id of the call of `op`, the work or the save, as an event listed it.
        fn idOf(e: *@This(), op: M.Operation) u64 {
            e.mutex.lockUncancelable(io);
            defer e.mutex.unlock(io);
            return if (op == .@"Op.Work") e.work else e.save;
        }

        /// What was seen so far.
        fn all(e: *@This()) []const u8 {
            e.mutex.lockUncancelable(io);
            defer e.mutex.unlock(io);
            return e.seen[0..e.count];
        }

        /// Waits for the next of `one`, past what was seen before it, and returns what was seen
        /// up to it.
        fn next(e: *@This(), one: u8) ![]const u8 {
            const deadline = timeout.toDeadline(io);
            e.mutex.lockUncancelable(io);
            defer e.mutex.unlock(io);
            while (true) {
                if (std.mem.indexOfScalarPos(u8, e.seen[0..e.count], e.cursor, one)) |at| {
                    e.cursor = at + 1;
                    return e.seen[0..e.cursor];
                }
                e.changed.waitTimeout(io, &e.mutex, deadline) catch |err| {
                    std.debug.print("no event '{c}' after {s}\n", .{ one, e.seen[0..e.count] });
                    return err;
                };
            }
        }
    };
    const Executor = struct {
        events: *Events,
        /// The calls whose write may end, a bit for each by its id: the test lets each go.
        free: std.atomic.Value(u64) = .init(0),

        /// A write is told by the id of its call, whichever starts first, and goes on to its end
        /// once the test lets its call go.
        pub fn run(x: *@This(), comptime effect: M.Effect, job: *Host.Job, _: M.RequestOf(effect)) !void {
            if (effect != .Write) return;
            while (x.free.load(.acquire) & bit(job.id) == 0) try job.io.sleep(.fromMilliseconds(1), .awake);
        }

        fn letGo(x: *@This(), id: u64) void {
            _ = x.free.fetchOr(bit(id), .release);
        }

        fn bit(id: u64) u64 {
            assert(id != 0 and id < 64);
            return @as(u64, 1) << @intCast(id);
        }

        pub fn cancel(x: *@This(), _: *Host.Job) void {
            x.events.note('t');
        }
    };
    var core: Core = .{};
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    var events: Events = .{};
    var x: Executor = .{ .events = &events };
    const routes = Host.routesOf(&.{ .Read, .Write }, &x);
    const host = try Host.create(gpa, io, rt, .{ .routes = &routes, .ctx = &events, .onEvent = Events.onEvent });
    defer {
        host.destroy();
        rt.destroy();
    }
    _ = host.start();
    // The window opens once the start's read ends, on the executor's thread: what is sent to it
    // waits for that.
    _ = try events.next('s');
    const doc = 1;
    _ = host.send(doc, .work, {}, null);
    _ = host.send(doc, .quit, {}, null);
    _ = try events.next('d');
    // Settled, with both writes held: a job told to stop would have been told by now.
    try host.waitUntil(.settled, timeout);
    try std.testing.expectEqualStrings("nssd", events.all());
    // The save done, the quit waits, and then the work is told to stop and goes on to its end.
    x.letGo(events.idOf(.@"Op.Save"));
    try std.testing.expectEqualStrings("nssdwt", try events.next('t'));
    x.letGo(events.idOf(.@"Op.Work"));
    try std.testing.expectEqualStrings("nssdwtf", try events.next('f'));
}

/// How long a test of a host waits for what its threads do before it fails.
const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

/// The world of the simulator: every effect ends at once, and the save asks.
const Simulated = struct {
    gpa: Allocator,
    core: Core,
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(s: *Simulated) void {
        s.runtime.destroy();
        s.core.deinit();
        s.gpa.destroy(s);
    }

    pub fn begin(_: *Simulated, _: u64) !void {}

    pub fn execute(_: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        return {};
    }

    pub fn candidates(
        _: *Simulated,
        _: Allocator,
        _: S.Place,
        _: []const u8,
        _: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        return null;
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Simulated {
            const s = try a.create(Simulated);
            s.* = .{ .gpa = a, .core = .{ .asks = true }, .runtime = undefined, .world = .of(s) };
            s.runtime = S.Rt.create(a, .of(&s.core));
            return s;
        }
    };
};

test "an exploration decides, withdraws and quits, keeping every invariant" {
    var called: usize = 0;
    var withdrawn: usize = 0;
    for (S.points) |p| {
        called += @intFromBool(p == .quit_called);
        withdrawn += @intFromBool(p == .quit_withdrawn);
    }
    try expectEqual(1, called);
    try expectEqual(1, withdrawn);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Simulated.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 200, .messages = 20 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{
        .quit_called,
        .quit_withdrawn,
        .quitting,
        .{ .question = .{ .op = .@"Op.Save", .view = .SaveDialog } },
        .{ .answered = .{ .op = .@"Op.Save", .view = .SaveDialog } },
        .{ .question_cancelled = .{ .op = .@"Op.Save", .view = .SaveDialog } },
    }) |p| if (!found.coverage.has(p)) {
        std.debug.print("missed {f}\n", .{p});
        return error.TestExpectedPoint;
    };
    for (0..4) |seed| if (try S.simulateHosted(gpa, io, &mk, seed, 20)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}

test "the action that quits is read from the app and global actions, within the default limit of branches" {
    try expectEqual(M.Action.quit, M.quit_action.?);
    try expectEqual(M.Operation.@"Op.Save", M.at_quit.?);
    try expect(Bulk.quit_action == null);
    // The simulator of a machine whose views accept 1240 actions, none of which quits, compiles.
    try expect(uim.sim.Simulation(Bulk).points.len != 0);
    const accepted = comptime blk: {
        @setEvalBranchQuota(10_000);
        var n: usize = 0;
        for (Bulk.machine.views) |v| n += v.accepts.len;
        break :blk n;
    };
    try expectEqual(1240, accepted);
}

/// A machine of 41 views whose views accept 1240 actions, none of which quits, and an effect.
const Bulk = uim.Compiled(.{
    .start = .to(.Home),
    .state = State,
    .views = &[_]uim.def.View{.{ .name = .Home, .kind = .main, .actions = opens }} ++ bulk_views,
    .operations = &.{.{ .name = .@"Op.Read", .then = .stay, .effects = &.{.Read} }},
    .effects = &.{.{ .name = .Read }},
});

const Action = uim.def.Action;

fn view(name: uim.def.Name) uim.def.View {
    return .{ .name = name, .kind = .main, .actions = stays };
}

fn to(name: uim.def.Name, target: uim.def.Name) Action {
    return .{ .name = name, .do = .to(target) };
}

fn stay(name: uim.def.Name) Action {
    return .{ .name = name, .do = .stay };
}

/// The main view opens each of the others.
const opens: []const Action = &.{
    to(.o0, .V0),   to(.o1, .V1),   to(.o2, .V2),   to(.o3, .V3),   to(.o4, .V4),   to(.o5, .V5),
    to(.o6, .V6),   to(.o7, .V7),   to(.o8, .V8),   to(.o9, .V9),   to(.o10, .V10), to(.o11, .V11),
    to(.o12, .V12), to(.o13, .V13), to(.o14, .V14), to(.o15, .V15), to(.o16, .V16), to(.o17, .V17),
    to(.o18, .V18), to(.o19, .V19), to(.o20, .V20), to(.o21, .V21), to(.o22, .V22), to(.o23, .V23),
    to(.o24, .V24), to(.o25, .V25), to(.o26, .V26), to(.o27, .V27), to(.o28, .V28), to(.o29, .V29),
    to(.o30, .V30), to(.o31, .V31), to(.o32, .V32), to(.o33, .V33), to(.o34, .V34), to(.o35, .V35),
    to(.o36, .V36), to(.o37, .V37), to(.o38, .V38), to(.o39, .V39),
};

/// The 30 actions each of the other views takes, the first of which reads.
const stays: []const Action = &.{
    to(.read, .@"Op.Read"), stay(.s1),  stay(.s2),  stay(.s3),  stay(.s4),  stay(.s5),
    stay(.s6),              stay(.s7),  stay(.s8),  stay(.s9),  stay(.s10), stay(.s11),
    stay(.s12),             stay(.s13), stay(.s14), stay(.s15), stay(.s16), stay(.s17),
    stay(.s18),             stay(.s19), stay(.s20), stay(.s21), stay(.s22), stay(.s23),
    stay(.s24),             stay(.s25), stay(.s26), stay(.s27), stay(.s28), stay(.s29),
};

const bulk_views = [_]uim.def.View{
    view(.V0),  view(.V1),  view(.V2),  view(.V3),  view(.V4),  view(.V5),  view(.V6),  view(.V7),
    view(.V8),  view(.V9),  view(.V10), view(.V11), view(.V12), view(.V13), view(.V14), view(.V15),
    view(.V16), view(.V17), view(.V18), view(.V19), view(.V20), view(.V21), view(.V22), view(.V23),
    view(.V24), view(.V25), view(.V26), view(.V27), view(.V28), view(.V29), view(.V30), view(.V31),
    view(.V32), view(.V33), view(.V34), view(.V35), view(.V36), view(.V37), view(.V38), view(.V39),
};
