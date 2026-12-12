//! An action and an operation start and stop tasks beside their target (`Action.starts`,
//! `Action.stops`, `Operation.starts`, `Operation.stops`, ui-machine-format.md, sections 3.1, 5
//! and 5.1), on a small eBook reader. Opening a book (`Op.OpenBook`) reads its pages for the view
//! and stops and starts `IndexBook`, which builds the book's index beside them while the book is
//! shown and not indexed; closing the book stops it; `book.reindex` starts it while it runs, and
//! `index.stop` is a Stop offered only while it runs (`.cancelOf`). The index writes through the
//! turn `Disk`, which a save holds too. `Peek` and `Glance` are started with `start_task`, `Scan`
//! and `Sweep` by the runs of the source `Shelf`: of each pair, one is refused while it runs and
//! one runs once more.
//!
//! - The task starts after the target, in the same message, its `when` read with the view on
//!   top; a start while it runs marks it once more; no start where `prepare` failed.
//! - A stop marks the call as cancelling, ends one that waits for its turn at once, does nothing
//!   where no call runs, and leaves the offer of its action as it is.
//! - A book opened while its index runs: the old call is cancelling, and the new one begins in the
//!   message that ends the old, by `Cancelled` or by a late result, where `when` holds then.
//! - A start while a call of the task is cancelling marks it, whatever its `while_running`, by
//!   `start_task` and by a source's run, and the mark holds past the cancel; one made before the
//!   cancel goes with it.
//! - A `.cancelOf` of the task's operation cancels its call, offered only while it runs.
//! - `start_task` of a task a way starts is refused; the checks refuse lists that can't work.
//! - A simulation keeps every invariant, and a log replays to the same events.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { unindexed: bool };
/// The book a person picks.
pub const Pick = struct { book: u32 };

pub const conditions = struct {
    pub fn Of(comptime Compiled: type) type {
        return struct {
            /// The index is wanted while a book is shown that is not indexed.
            pub fn indexWanted(view: Compiled.View, unindexed: bool) bool {
                return view == .BookView and unindexed;
            }
        };
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.Library),
    .state = State,
    .turns = &.{.Disk},
    .conditions = &.{.{ .name = .indexWanted, .reads = &.{ .view, .state(.unindexed) } }},
    .holds_of = conditions.Of,
    .views = &.{
        .{ .name = .Library, .kind = .main, .actions = &.{
            .{ .name = .@"book.open", .do = .to(.@"Op.OpenBook"), .payload = Pick },
            .{ .name = .save, .do = .to(.@"Op.Save") },
        } },
        .{ .name = .BookView, .kind = .dialog, .actions = &.{
            .{ .name = .@"book.next", .do = .to(.@"Op.OpenBook"), .then = .stay, .payload = Pick },
            .{ .name = .@"book.reindex", .do = .stay, .starts = &.{.IndexBook} },
            .{ .name = .@"book.close", .do = .back, .stops = &.{.IndexBook} },
            .{ .name = .@"index.stop", .do = .cancelOf(.@"Op.IndexBook", .stay) },
            .{ .name = .save, .do = .to(.@"Op.Save") },
        } },
    },
    .operations = &.{
        .{
            .name = .@"Op.OpenBook",
            .then = .to(.BookView),
            .mode = .concurrent,
            .params = Pick,
            .request = Pick,
            .effects = &.{.@"Book.Read"},
            .stops = &.{.IndexBook},
            .starts = &.{.IndexBook},
        },
        .{
            .name = .@"Op.IndexBook",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .effects = &.{.@"Book.Index"},
        },
        .{ .name = .@"Op.Save", .then = .stay, .mode = .concurrent, .effects = &.{.@"Disk.Write"} },
        .{
            .name = .@"Op.Look",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .effects = &.{.@"Shelf.Look"},
        },
    },
    .effects = &.{
        .{ .name = .@"Book.Read" },
        .{ .name = .@"Book.Index", .turn = .Disk },
        .{ .name = .@"Disk.Write", .turn = .Disk },
        .{ .name = .@"Shelf.Look" },
    },
    .tasks = &.{
        .{ .name = .IndexBook, .op = .@"Op.IndexBook", .when = .indexWanted, .while_running = .once_more },
        .{ .name = .Peek, .op = .@"Op.Look" },
        .{ .name = .Glance, .op = .@"Op.Look", .while_running = .once_more },
        .{ .name = .Scan, .op = .@"Op.Look" },
        .{ .name = .Sweep, .op = .@"Op.Look", .while_running = .once_more },
    },
    .sources = &.{.{ .name = .Shelf, .starts = &.{ .Scan, .Sweep } }},
    .core_errors = &.{.@"Book.Missing"},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);
const Made = @import("made.zig").Made;
const Log = uim.MessageLog(M);
const queries = @import("queries.zig");
const q = queries.Of(M);
const rejected = queries.rejected;
const shown = queries.shown;

/// The app core, and the world of the simulator: each call asks for the one effect of its
/// operation and ends as it ended; the book 0 is missing, which `prepare` fails. An effect told
/// to stop ends `Cancelled`. A run of `Shelf` starts `Scan` or `Sweep`.
const Core = struct {
    unindexed: bool = true,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .unindexed = c.unindexed };
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        if (comptime op != .@"Op.OpenBook") return .{ .request = {} };
        if (call.params.book == 0) return .{ .fail = .{ .name = .@"Book.Missing", .cause = "no such book" } };
        return .{ .request = call.params };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
        };
        return switch (op) {
            .@"Op.OpenBook" => .{ .@"Book.Read" = {} },
            .@"Op.IndexBook" => .{ .@"Book.Index" = {} },
            .@"Op.Save" => .{ .@"Disk.Write" = {} },
            .@"Op.Look" => .{ .@"Shelf.Look" = {} },
        };
    }

    pub fn execute(_: *Core, _: Allocator, comptime _: M.Effect, job: *S.Job) !void {
        if (job.told_to_stop) return job.fail(.Cancelled, "told to stop");
    }

    pub fn post(_: *Core, _: Allocator, comptime _: M.Source, _: void, random: std.Random) !?S.Posted {
        return .{ .task = if (random.boolean()) .Scan else .Sweep };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{});
        }
    };
};

const cancelled: Rt.Outcome = .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } };

fn offers(ev: One.Event, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, ev.shown.actions, action) != null;
}

/// The call of `task` that runs, if one does.
fn callOf(rt: One, task: M.Task) ?Rt.Running {
    for (rt.inner.running(rt.inner.scratch.allocator())) |r| if (r.task == task) return r;
    return null;
}

/// The requests the last message started, by the task of their call, null for one of no task.
fn startedBy(rt: One, task: ?M.Task) ?*const Rt.Request {
    for (rt.inner.takeStarted()) |r| if (r.call.task == task) return r;
    return null;
}

/// The id of the run of `Shelf` that is on.
fn shelfRun(rt: One) u64 {
    return rt.inner.runsOn(rt.inner.scratch.allocator())[0].id;
}

test "the task starts after the target, in the message of the action, its when read with the view on top" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    // The index wants the book shown: it starts once the call's `then` showed it.
    const ev = rt.send(.@"book.open", .{ .book = 1 }, null);
    try expectEqual(.BookView, rt.top().?.view);
    const started = rt.inner.takeStarted();
    try expectEqual(2, started.len);
    try expectEqual(.@"Op.OpenBook", started[0].call.op);
    try expectEqual(.IndexBook, started[1].call.task.?);
    try expectEqual(.@"Book.Index", started[1].waitsFor().?);
    try expectEqual(2, ev.shown.running.len);
    try expectEqual(.IndexBook, ev.shown.running[1].task.?);
    // A newer call of the operation that started it replaces the read, and leaves the index to
    // its stop.
    const read = started[0].call.id;
    const index = started[1].call.id;
    _ = rt.send(.@"book.next", .{ .book = 2 }, null);
    try expect(!rt.inner.isInFlight(read));
    try expect(rt.inner.isInFlight(index) and rt.inner.isCancelling(index));
}

test "a book that is indexed starts no index, and a book prepare fails starts none" {
    var core: Core = .{ .unindexed = false };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.@"book.open", .{ .book = 1 }, null);
    const read = try q.startedOf(rt.inner, .@"Op.OpenBook");
    try expectEqual(null, callOf(rt, .IndexBook));
    _ = q.done(rt.inner, read);
    _ = rt.send(.@"book.close", {}, null);

    core.unindexed = true;
    // The book 0 is missing: `prepare` fails the call, which starts nothing.
    const ev = rt.send(.@"book.open", .{ .book = 0 }, null);
    try expectEqual(.Library, rt.top().?.view);
    try expectEqual(0, ev.shown.running.len);
    try expectEqual(0, rt.inner.takeStarted().len);
}

test "a start while the call runs marks it once more, and the task begins again when it ends" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.@"book.open", .{ .book = 1 }, null);
    const index = startedBy(rt, .IndexBook).?;
    const id = index.call.id;
    const step = index.step;
    _ = rt.send(.@"book.reindex", {}, null);
    try expectEqual(0, rt.inner.takeStarted().len);
    try expect(!rt.inner.isCancelling(id));
    // It ends with its result: a call of the task begins in that message.
    _ = rt.resolve(id, step, .{ .result = .@"Book.Index" });
    const again = startedBy(rt, .IndexBook).?;
    try expect(again.call.id != id);
}

test "a stop marks the call as cancelling, and the action is offered whether a call runs or not" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    var ev = rt.send(.@"book.open", .{ .book = 1 }, null);
    try expect(offers(ev, .@"book.close"));
    const index = startedBy(rt, .IndexBook).?;
    const id = index.call.id;
    const step = index.step;
    ev = rt.send(.@"book.close", {}, null);
    try expectEqual(.Library, rt.top().?.view);
    try expect(rt.inner.isCancelling(id));
    // It ends `Cancelled`, which goes to `step` alone, and nothing starts it again.
    ev = rt.resolve(id, step, cancelled);
    try expectEqual(null, ev.shown.@"error");
    try expectEqual(null, callOf(rt, .IndexBook));

    // With no call of the task to stop, the action is offered, and its stop does nothing.
    core.unindexed = false;
    ev = rt.send(.@"book.open", .{ .book = 2 }, null);
    try expectEqual(null, callOf(rt, .IndexBook));
    try expect(offers(ev, .@"book.close"));
    ev = rt.send(.@"book.close", {}, null);
    try expectEqual(.Library, rt.top().?.view);
    for (ev.shown.running) |r| try expect(!r.cancelling);
}

test "a stop ends a call that waits for the turn of its effect at once" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.save, {}, null);
    const save = try q.startedOf(rt.inner, .@"Op.Save");
    _ = rt.send(.@"book.open", .{ .book = 1 }, null);
    // The index's step waits for the turn of `Disk`, which the save holds: only the read is out.
    _ = try q.startedOf(rt.inner, .@"Op.OpenBook");
    const index = callOf(rt, .IndexBook).?;
    const ev = rt.send(.@"book.close", {}, null);
    try expect(!rt.inner.isInFlight(index.id));
    try expectEqual(null, ev.shown.@"error");
    // The save's turn ends, and nothing waits for it.
    _ = q.done(rt.inner, save);
    try expectEqual(0, rt.inner.takeStarted().len);
}

/// Opens the book 1 and then the book 2 while the index of the first runs: the old call is
/// cancelling, and no call of the task runs beside it. Returns the old call.
fn secondBook(rt: One) !*const Rt.Request {
    _ = rt.start();
    _ = rt.send(.@"book.open", .{ .book = 1 }, null);
    const old = startedBy(rt, .IndexBook).?;
    _ = rt.send(.@"book.next", .{ .book = 2 }, null);
    try expectEqual(null, startedBy(rt, .IndexBook));
    try expect(rt.inner.isCancelling(old.call.id));
    var tasks: usize = 0;
    for (rt.inner.running(rt.inner.scratch.allocator())) |r| tasks += @intFromBool(r.task == .IndexBook);
    try expectEqual(1, tasks);
    return old;
}

test "a book opened while its index runs: the new index begins in the message that ends the old" {
    // By `Cancelled`.
    {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        const old = try secondBook(rt);
        const id = old.call.id;
        _ = rt.resolve(id, old.step, cancelled);
        const new = startedBy(rt, .IndexBook).?;
        try expect(new.call.id != id and !rt.inner.isCancelling(new.call.id));
    }
    // By a result that came too late for the stop.
    {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        const old = try secondBook(rt);
        const id = old.call.id;
        _ = rt.resolve(id, old.step, .{ .result = .@"Book.Index" });
        try expect(startedBy(rt, .IndexBook).?.call.id != id);
    }
    // Not where `when` no longer holds as the old one ends.
    {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        const old = try secondBook(rt);
        core.unindexed = false;
        _ = rt.resolve(old.call.id, old.step, cancelled);
        try expectEqual(null, startedBy(rt, .IndexBook));
        try expectEqual(null, callOf(rt, .IndexBook));
    }
}

test "a start_task while a call of the task is cancelling marks it, whatever the task's while_running" {
    for ([_]M.Task{ .Peek, .Glance }) |task| {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        _ = rt.startTask(task);
        const first = startedBy(rt, task).?;
        const id = first.call.id;
        _ = rt.cancel(id);
        _ = try shown(rt.startTask(task));
        // The mark holds past the cancel: the call ends `Cancelled`, and the task begins again.
        _ = rt.resolve(id, first.step, cancelled);
        try expect(startedBy(rt, task).?.call.id != id);
    }
    // A task refused while it runs is refused while its call is not cancelling.
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.startTask(.Peek);
    try expectEqual(.already_running, try rejected(rt.startTask(.Peek)));
}

test "a mark made before the cancel goes with the cancelled call" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.startTask(.Glance);
    const first = startedBy(rt, .Glance).?;
    const id = first.call.id;
    _ = try shown(rt.startTask(.Glance));
    _ = rt.cancel(id);
    _ = rt.resolve(id, first.step, cancelled);
    try expectEqual(null, startedBy(rt, .Glance));
    try expectEqual(null, callOf(rt, .Glance));
}

test "a source's start while a call of its task is cancelling marks it, whatever the task's while_running" {
    for ([_]M.Task{ .Scan, .Sweep }) |task| {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        const run = shelfRun(rt);
        _ = rt.inner.postTask(run, task);
        const first = startedBy(rt, task).?;
        const id = first.call.id;
        _ = rt.cancel(id);
        try expect(rt.inner.postTask(run, task) == .shown);
        _ = rt.resolve(id, first.step, cancelled);
        try expect(startedBy(rt, task).?.call.id != id);
    }
}

test "a .cancelOf of the task's operation cancels its call, and is offered only while it runs" {
    var core: Core = .{ .unindexed = false };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    var ev = rt.send(.@"book.open", .{ .book = 1 }, null);
    try expect(!offers(ev, .@"index.stop"));
    core.unindexed = true;
    ev = rt.send(.@"book.reindex", {}, null);
    const index = startedBy(rt, .IndexBook).?;
    try expect(offers(ev, .@"index.stop"));
    ev = rt.send(.@"index.stop", {}, null);
    try expect(rt.inner.isCancelling(index.call.id));
    try expect(!offers(ev, .@"index.stop"));
    _ = rt.resolve(index.call.id, index.step, cancelled);
    try expectEqual(null, callOf(rt, .IndexBook));
}

test "start_task of a task an action or an operation starts is refused" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    try expectEqual(.wrong_source, try rejected(rt.startTask(.IndexBook)));
    try expect(M.wayStarts(.IndexBook) and !M.wayStarts(.Peek));
}

test "a machine that names a way's tasks has a digest of its own" {
    const without = comptime blk: {
        var ops = machine.operations[0..4].*;
        ops[0].stops = &.{};
        ops[0].starts = &.{};
        break :blk withOperations(machine, ops);
    };
    try expect(uim.Compiled(without).digest != M.digest);
}

/// The problem `uim.Compiled` fails the compilation of `d` with.
fn expectProblem(comptime d: uim.Machine, expected: []const u8) !void {
    try expectEqualStrings(expected, comptime uim.Compiled(d).problem orelse "no problem");
}

/// The reader with the action `book.close` of `BookView` in place of its own.
fn withClose(comptime close: uim.def.Action) uim.Machine {
    var d = machine;
    var actions = machine.views[1].actions[0..5].*;
    actions[2] = close;
    const done_actions = actions;
    var views = machine.views[0..2].*;
    views[1].actions = &done_actions;
    const done = views;
    d.views = &done;
    return d;
}

/// `d` with the operations `ops`.
fn withOperations(comptime d: uim.Machine, comptime ops: [4]uim.def.Operation) uim.Machine {
    var out = d;
    const done = ops;
    out.operations = &done;
    return out;
}

test "the checks refuse a name that is no task, and one listed twice" {
    try expectProblem(
        withClose(.{ .name = .@"book.close", .do = .back, .stops = &.{.Indexing} }),
        "views.BookView.actions.book.close.stops.Indexing: the machine has no such task",
    );
    try expectProblem(
        withClose(.{ .name = .@"book.close", .do = .back, .starts = &.{ .Peek, .Peek } }),
        "views.BookView.actions.book.close.starts.Peek: the task is already listed",
    );
}

test "the checks refuse a stop of a task whose operation can't be cancelled" {
    const d = comptime blk: {
        var ops = machine.operations[0..4].*;
        ops[3].cancellable = false;
        break :blk withOperations(withClose(.{ .name = .@"book.close", .do = .back, .stops = &.{.Peek} }), ops);
    };
    try expectProblem(d, "views.BookView.actions.book.close.stops.Peek: a call of Op.Look can't be cancelled, so " ++
        "nothing stops it");
}

test "the checks refuse either list on the operation of a task and on the one a quit runs first" {
    const d = comptime blk: {
        var ops = machine.operations[0..4].*;
        ops[3].starts = &.{.IndexBook};
        break :blk withOperations(machine, ops);
    };
    try expectProblem(
        d,
        "operations.Op.Look.starts: the task Peek runs it, and a task's call starts and stops no task",
    );

    const quitting: uim.Machine = .{
        .start = .to(.Home),
        .state = struct {},
        .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .quit, .do = .quit }} }},
        .at_quit = .@"Op.SaveAll",
        .operations = &.{
            .{ .name = .@"Op.SaveAll", .then = .quit, .effects = &.{.Write}, .stops = &.{.Tick} },
            .{ .name = .@"Op.Tick", .then = .stay, .cancellable = true, .effects = &.{.Write} },
        },
        .effects = &.{.{ .name = .Write }},
        .tasks = &.{.{ .name = .Tick, .op = .@"Op.Tick" }},
    };
    try expectProblem(
        quitting,
        "operations.Op.SaveAll.stops: a quit runs it first, and stops every call: it starts and stops no task",
    );
}

/// A reader of two kinds of windows: `Reader` shows a book, `Shelf` the shelf, each with a task
/// of its own; `Op.Fetch` runs in both. The app's `shelf` opens the shelf.
fn windowed(
    comptime read_action: uim.def.Action,
    comptime app_action: uim.def.Action,
    comptime fetch_starts: []const uim.def.Name,
) uim.Machine {
    return .{
        .start = .open(.Reader),
        .state = struct {},
        .windows = &.{
            .{ .name = .Reader, .start = .to(.ReadView) },
            .{ .name = .Shelf, .start = .to(.ShelfView) },
        },
        .app = &.{ .{ .name = .shelf, .do = .open(.Shelf) }, app_action },
        .views = &.{
            .{ .name = .ReadView, .kind = .main, .actions = &.{
                read_action,
                .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            } },
            .{ .name = .ShelfView, .kind = .main, .actions = &.{.{ .name = .fetch, .do = .to(.@"Op.Fetch") }} },
        },
        .operations = &.{
            .{ .name = .@"Op.Fetch", .then = .stay, .mode = .concurrent, .starts = fetch_starts },
            .{ .name = .@"Op.Index", .then = .stay, .cancellable = true },
            .{ .name = .@"Op.Count", .then = .stay, .cancellable = true },
            .{ .name = .@"Op.Ping", .then = .stay, .cancellable = true },
        },
        .tasks = &.{
            .{ .name = .Index, .op = .@"Op.Index", .window = .Reader },
            .{ .name = .Count, .op = .@"Op.Count", .window = .Shelf },
            .{ .name = .Ping, .op = .@"Op.Ping" },
        },
    };
}

test "the checks refuse a task of another kind than where the way is taken or made" {
    const ping: uim.def.Action = .{ .name = .ping, .do = .stay, .starts = &.{.Ping} };
    // A task of its window's kind and one of the app's, from an action of the view and of the app.
    const read: uim.def.Action = .{ .name = .read, .do = .stay, .starts = &.{ .Index, .Ping }, .stops = &.{.Index} };
    try expectProblem(windowed(read, ping, &.{.Ping}), "no problem");
    try expectProblem(
        windowed(.{ .name = .read, .do = .stay, .stops = &.{.Count} }, ping, &.{}),
        "views.ReadView.actions.read.stops.Count: Count is a task of Shelf, and the action is taken in a window " ++
            "of Reader: an action starts and stops the tasks of the kind of window it is taken in, and the app's",
    );
    try expectProblem(
        windowed(.{ .name = .read, .do = .stay }, .{ .name = .ping, .do = .stay, .starts = &.{.Index} }, &.{}),
        "app.actions.ping.starts.Index: Index is a task of Reader, and the action is taken in no window: an " ++
            "action starts and stops the tasks of the kind of window it is taken in, and the app's",
    );
    try expectProblem(
        windowed(.{ .name = .read, .do = .stay }, ping, &.{.Index}),
        "operations.Op.Fetch.starts.Index: Index is a task of Reader, and a call of the operation is made in a " ++
            "window of Shelf: an operation starts and stops the tasks of the kind every call of it is made in, " ++
            "and the app's",
    );
}

test "a simulation of the reader keeps every invariant, and reaches the ways that start and stop" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 80, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{
        .{ .action = .{ .view = .BookView, .action = .@"book.close" } },
        .{ .action = .{ .view = .BookView, .action = .@"book.next" } },
        .{ .action = .{ .view = .BookView, .action = .@"book.reindex" } },
        .{ .while_running = .IndexBook },
        .{ .once_more = .IndexBook },
    }) |p| if (!found.coverage.has(p)) {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try found.coverage.writeMissed(&out.writer);
        std.debug.print("{s}", .{out.written()});
        return error.TestExpectedReached;
    };
}

test "a log of a session that stops and starts the index replays to the same events" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const one: One = .of(rt);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {}, null);
    rt.recorder = log.recorder();
    _ = one.start();
    _ = one.send(.@"book.open", .{ .book = 1 }, null);
    const old = startedBy(one, .IndexBook).?;
    const old_id = old.call.id;
    const old_step = old.step;
    _ = one.send(.@"book.next", .{ .book = 2 }, null);
    _ = one.resolve(old_id, old_step, cancelled);
    const new = startedBy(one, .IndexBook).?;
    const new_id = new.call.id;
    const new_step = new.step;
    _ = one.send(.@"book.close", {}, null);
    _ = one.resolve(new_id, new_step, .{ .result = .@"Book.Index" });
    rt.recorder = null;

    var reader = try Log.Reader.init(gpa, out.written());
    defer reader.deinit();
    var copy: Core = .{};
    const again = Rt.create(gpa, .of(&copy));
    defer again.destroy();
    var replay = try reader.replaying(again);
    var messages: usize = 0;
    while (try replay.next()) |r| {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        messages += 1;
    }
    try expectEqual(6, messages);
}
