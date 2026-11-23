//! A task that runs once more (`while_running = .once_more`): a start while a
//! call of it runs is taken and marks the call, once; when the call ends, but
//! cancelled, a call of the task begins in the message that ended it, where
//! its condition holds then (ui-machine-format.md, section 5.1). A log of such
//! a session replays, and an exploration reaches both points of the task.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { open: bool };

pub const conditions = struct {
    pub fn isOpen(open: bool) bool {
        return open;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .isOpen, .reads = &.{.state(.open)} }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .quit, .do = .quit }} }},
    .operations = &.{
        .{ .name = .@"Op.Read", .then = .stay, .mode = .concurrent, .cancellable = true, .effects = &.{.Read} },
    },
    .effects = &.{.{ .name = .Read }},
    .tasks = &.{
        // Started by a run of `Watch`, and run once more.
        .{ .name = .Look, .op = .@"Op.Read", .when = .isOpen, .while_running = .once_more },
        // Started with `start_task`, and run once more.
        .{ .name = .Scan, .op = .@"Op.Read", .when = .isOpen, .while_running = .once_more },
        // Started with `start_task`, and refused while it runs.
        .{ .name = .Sweep, .op = .@"Op.Read", .when = .isOpen },
        // Started with `start_task`, and run once more: every other call of it ends at its first
        // step, with no effect, the one run once more among them.
        .{ .name = .Blink, .op = .@"Op.Read", .when = .isOpen, .while_running = .once_more },
    },
    .sources = &.{.{ .name = .Watch, .starts = &.{.Look}, .when = .isOpen }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);
const Log = uim.MessageLog(M);

/// The app core, and the world of the simulator: each call reads once, but every second call of
/// `Blink`, which ends at its first step. `heard` says which task each call that ended ran.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    open: bool = true,
    heard: std.ArrayList(u8) = .empty,
    blinks: usize = 0,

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
        c.heard.deinit(c.gpa);
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .open = c.open };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last == null and call.task.? == .Blink) c.blinks += 1;
        if (last == null and (call.task.? != .Blink or c.blinks % 2 == 1)) return .{ .Read = {} };
        must(c.heard.print(c.gpa, "{t};", .{call.task.?}));
        return .done;
    }

    /// A run of `Watch` starts `Look`.
    pub fn post(
        _: *Core,
        _: Allocator,
        comptime source: M.Source,
        _: M.SourceRequestOf(source),
        _: std.Random,
    ) !?S.Posted {
        return .{ .task = .Look };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            return create(a);
        }
    };

    /// The call of the one effect the last message asked for.
    fn started(c: *Core) !*const Rt.Request {
        const list = c.runtime.takeStarted();
        if (list.len != 1) return error.TestExpectedOneEffect;
        return list[0];
    }

    fn read(c: *Core, r: *const Rt.Request) One.Event {
        return c.one().resolve(r.call.id, r.step, .{ .result = .Read });
    }
};

/// The id of the run of `Watch` that is on.
fn watchRun(c: *Core) u64 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return c.runtime.runsOn(arena.allocator())[0].id;
}

fn rejected(ev: One.Event) !uim.runtime.RejectedReason {
    if (ev != .rejected) return error.TestExpectedRejected;
    return ev.rejected.reason;
}

test "a task says what a start while it runs does, and its digest holds it" {
    try expectEqual(.once_more, M.machine.tasks[@backingInt(M.Task.Look)].while_running);
    try expectEqual(.refused, M.machine.tasks[@backingInt(M.Task.Sweep)].while_running);
    comptime var refusing = machine;
    refusing.tasks = comptime &.{
        .{ .name = .Look, .op = .@"Op.Read", .when = .isOpen },
        .{ .name = .Scan, .op = .@"Op.Read", .when = .isOpen },
        .{ .name = .Sweep, .op = .@"Op.Read", .when = .isOpen },
        .{ .name = .Blink, .op = .@"Op.Read", .when = .isOpen },
    };
    try expect(uim.Compiled(refusing).digest != M.digest);
}

test "a start while a task runs marks its call once, and the task begins anew in the message that ends it" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    try expect(c.one().startTask(.Scan) == .shown);
    const first = try c.started();
    // Taken while it runs: a fresh view, and no effect; a third start changes nothing.
    try expect(c.one().startTask(.Scan) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    try expect(c.one().startTask(.Scan) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    // A task that doesn't run once more is refused while it runs.
    try expect(c.one().startTask(.Sweep) == .shown);
    const sweep = try c.started();
    try expectEqual(.already_running, try rejected(c.one().startTask(.Sweep)));
    _ = c.read(sweep);
    // The call ends: a call of the task begins in that message, once.
    const first_id = first.call.id;
    try expect(c.read(first) == .shown);
    const again = try c.started();
    try expectEqual(.Scan, again.call.task.?);
    try expect(again.call.id > first_id);
    try expect(c.read(again) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    try expectEqualStrings("Sweep;Scan;Scan;", c.heard.items);
}

test "a start of a run while its task runs is taken, and the task runs once more" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    const run = watchRun(c);
    try expect(c.one().postTask(run, .Look) == .shown);
    const first = try c.started();
    try expect(c.one().postTask(run, .Look) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    _ = c.read(first);
    const again = try c.started();
    try expectEqual(.Look, again.call.task.?);
    _ = c.read(again);
    try expectEqualStrings("Look;Look;", c.heard.items);
}

test "a marked call whose task's condition no longer holds as it ends begins none, and its mark goes" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = c.one().startTask(.Scan);
    const first = try c.started();
    _ = c.one().startTask(.Scan);
    c.open = false;
    try expect(c.read(first) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    // Open again, nothing was kept: a start begins a call, which ends with nothing after it.
    c.open = true;
    try expect(c.one().startTask(.Scan) == .shown);
    const next = try c.started();
    _ = c.read(next);
    try expectEqual(0, c.runtime.takeStarted().len);
}

test "a marked call that ends cancelled drops its mark" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    _ = c.one().startTask(.Scan);
    const first = try c.started();
    _ = c.one().startTask(.Scan);
    try expect(c.one().cancel(first.call.id) == .shown);
    const cancelled: Rt.Outcome = .{ .failure = .{ .name = .Cancelled, .cause = "cancelled" } };
    try expect(c.one().resolve(first.call.id, first.step, cancelled) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    try expectEqual(0, c.runtime.background.count());
}

test "the probe hears of a start taken while the task runs, and of the task run once more" {
    const Ways = struct {
        while_running: usize = 0,
        once_more: usize = 0,
        fn took(ptr: *anyopaque, way: Rt.Way) void {
            const w: *@This() = @ptrCast(@alignCast(ptr));
            switch (way) {
                .while_running => w.while_running += 1,
                .once_more => w.once_more += 1,
                else => {},
            }
        }
    };
    const c = Core.create(gpa);
    defer c.destroy();
    var ways: Ways = .{};
    c.runtime.probe = .{ .ptr = &ways, .took = Ways.took };
    _ = c.one().start();
    _ = c.one().startTask(.Scan);
    const first = try c.started();
    _ = c.one().startTask(.Scan);
    _ = c.one().startTask(.Scan);
    _ = c.read(first);
    _ = c.read(try c.started());
    try expectEqual(.{ 2, 1 }, .{ ways.while_running, ways.once_more });
}

test "a log of a session with a task run once more replays with every check holding" {
    const c = Core.create(gpa);
    defer c.destroy();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {});
    c.runtime.recorder = log.recorder();
    _ = c.one().start();
    const run = watchRun(c);
    _ = c.one().postTask(run, .Look);
    const look = try c.started();
    _ = c.one().postTask(run, .Look);
    _ = c.one().startTask(.Scan);
    const scan = try c.started();
    _ = c.one().startTask(.Scan);
    _ = c.read(look);
    const again = try c.started();
    _ = c.one().postTask(run, .Look);
    _ = c.read(scan);
    _ = c.read(try c.started());
    _ = c.read(again);
    _ = c.read(try c.started());
    c.runtime.recorder = null;
    try expectEqualStrings("Look;Scan;Scan;Look;Look;", c.heard.items);

    var reader = try Log.Reader.init(gpa, out.written());
    defer reader.deinit();
    const copy = Core.create(gpa);
    defer copy.destroy();
    var again_out: std.Io.Writer.Allocating = .init(gpa);
    defer again_out.deinit();
    var again_log: Log = .init(&again_out.writer, {});
    copy.runtime.recorder = again_log.recorder();
    var replay = try reader.replaying(copy.runtime);
    var messages: usize = 0;
    while (try replay.next()) |r| {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        messages += 1;
    }
    copy.runtime.recorder = null;
    try expectEqual(11, messages);
    try expectEqualStrings(out.written(), again_out.written());
    try expectEqualStrings(c.heard.items, copy.heard.items);
}

test "a simulation has the points of a task run once more for each such task, and an exploration reaches them" {
    var while_running: usize = 0;
    var once_more: usize = 0;
    for (S.points) |p| switch (p) {
        .while_running => |t| {
            try expect(t != .Sweep);
            while_running += 1;
        },
        .once_more => |t| {
            try expect(t != .Sweep);
            once_more += 1;
        },
        else => {},
    };
    try expectEqual(.{ 3, 3 }, .{ while_running, once_more });
    const points = .{ S.Point{ .while_running = .Look }, S.Point{ .once_more = .Scan } };
    const text = try std.fmt.allocPrint(gpa, "{f} {f}", points);
    defer gpa.free(text);
    try expectEqualStrings(".{ .while_running = .Look } .{ .once_more = .Scan }", text);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    for ([_]M.Task{ .Look, .Scan, .Blink }) |t| {
        try expect(found.coverage.has(.{ .while_running = t }));
        try expect(found.coverage.has(.{ .once_more = t }));
    }
}

test "a task run once more whose call ends at its first step runs once more, and a simulation holds it" {
    const c = Core.create(gpa);
    defer c.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = c.one().start();
    _ = c.one().startTask(.Blink);
    const first = try c.started();
    _ = c.one().startTask(.Blink);
    // The call run once more begins and ends in the message that ends the marked one.
    try expect(c.read(first) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    try expectEqual(0, c.runtime.calls(arena.allocator()).len);
    try expectEqualStrings("Blink;Blink;", c.heard.items);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{2}, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .once_more = .Blink }));
}
