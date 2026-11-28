//! The points of a session through a host (`Simulation(M).PointSet`, architecture.md section
//! 5.1): a session counts the points of the machine it reaches, of every kind an exploration
//! counts, and the replay of its history counts the same. It plays the shell for the
//! effects a coin of its seed leaves without an executor, and reports late for a step its call
//! has left, which needs those effects: a host refuses a shell's report for a call whose effect
//! an executor runs.
//!
//! A counter that listens to a runtime (`Simulation(M).Counter`) counts the points of the
//! messages it is handed as the session that sent them did, but a change from outside that told
//! the core nothing, which no message shows. An effect asked for and how it ended it counts from
//! the messages too, where the session counts them as its world runs the effect: the two agree
//! where each effect a call asked for was run and its outcome reported to the runtime, as in a
//! session that ends at its quit.
//!
//! The machine has a point of every kind but those of the windows, of a form and of a source of
//! many runs, which windows_sim_test.zig holds for a session through a host.
//!
//! `show` prints the numbers the comments of the tests give.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;
const io = std.testing.io;
const Scheduled = uim.sim.Scheduled;

/// Prints the numbers of each test.
const show = false;

fn say(comptime fmt: []const u8, args: anytype) void {
    if (show) std.debug.print(fmt, args);
}

pub const Light = enum { green, red };

pub const State = struct { light: Light };

/// Why the drive is withheld.
pub const Stopped = enum { red };

pub const conditions = struct {
    pub fn go(light: Light) uim.Holds(Stopped) {
        return if (light == .green) .yes else .{ .no = .red };
    }

    pub fn green(light: Light) bool {
        return light == .green;
    }
};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// What a call that writes acts on.
pub const Folder = struct { path: []const u8 };

/// Something changed outside: the light changes.
pub const Changed = struct {};

/// The interval is due.
pub const Pulse = struct {};

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .conditions = &.{
        .{ .name = .go, .reads = &.{.state(.light)}, .why = Stopped },
        .{ .name = .green, .reads = &.{.state(.light)} },
    },
    .holds = conditions,
    .turns = &.{.Disk},
    .other_errors = &.{.Sometimes},
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .notifications = &.{
        .{ .name = .changed, .type = Changed },
        .{ .name = .pulse, .type = Pulse },
    },
    .sources = &.{.{ .name = .Pulse, .posts = &.{.pulse}, .request = uim.Every }},
    .routes = &.{.{ .name = .Gate, .cases = &.{.{ .when = .green, .do = .to(.Dialog) }}, .otherwise = .stay }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Shows,
            .actions = &.{
                .{ .name = .put, .do = .to(.@"Op.Put") },
                .{ .name = .save, .do = .to(.@"Op.Save") },
                .{ .name = .load, .do = .to(.@"Op.Load") },
                .{ .name = .open, .do = .to(.Gate) },
                .{ .name = .drive, .do = .to(.Dialog), .when = .go },
            },
        },
        .{
            .name = .Dialog,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .put, .do = .to(.@"Op.Put") },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .actions = &.{.{ .name = .close, .do = .back }},
        },
    },
    .operations = &.{
        // A put the world counts, while the machine waits. It takes the turn of the disk.
        .{
            .name = .@"Op.Put",
            .then = .stay,
            .errors = &.{.{ .name = .Sometimes, .do = .stay }},
            .effects = &.{.Put},
        },
        // Two steps, a write and then a read, while the machine waits: a report can be late
        // for the write once its call waits for the read.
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
    },
    .effects = &.{
        .{ .name = .Put, .result = N, .turn = .Disk },
        .{ .name = .Write },
        .{ .name = .Read, .turn = .Disk },
    },
    .tasks = &.{.{ .name = .Look, .op = .@"Op.Load", .while_running = .once_more }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Kind = std.meta.Tag(S.Point);
const kinds = std.enums.values(Kind);

/// The app core, and the world of the simulator: a put counts, and the core shows how many it has
/// seen; a notification that something changed changes the light.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The world's check holds the puts the core has seen to those the world made after every
    /// message, not only once nothing is in flight: wrong while a put the world made waits for
    /// its result to be handled.
    planted: bool,
    light: Light = .green,
    /// The app core: how many puts it has seen, the most a result said.
    seen: i64 = 0,
    /// The world: how many puts it made.
    made: i64 = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .light = c.light };
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .path = "/work" };
    }

    pub fn sources(
        _: *const Core,
        _: Allocator,
        comptime source: M.Source,
        _: ?M.WindowRef,
    ) M.SourceRequestsOf(source) {
        return .{ .milliseconds = 1000 };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Put" => .{ .Put = {} },
            .@"Op.Save" => .{ .Write = {} },
            .@"Op.Load" => .{ .Read = {} },
        };
        switch (l) {
            inline else => |ended, effect| switch (ended) {
                .failure => |err| return .{ .fail = err },
                .result => |result| {
                    if (comptime is(effect, "Put")) c.seen = @max(c.seen, result.n);
                    if (comptime is(effect, "Write") and op == .@"Op.Save") return .{ .Read = {} };
                    return .done;
                },
            },
        }
    }

    fn is(comptime effect: anytype, comptime name: []const u8) bool {
        return std.mem.eql(u8, @tagName(effect), name);
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime M.ViewModelOf(view) == void) return {};
        return .{ .seen = c.seen };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {
        if (kind == .changed) c.light = if (c.light == .green) .red else .green;
    }

    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        _: M.ReasonOf(condition),
        _: M.Action,
    ) []const u8 {
        return "the light is red";
    }

    /// A put counts; the others do nothing. It reads nothing of the call.
    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect != .Put) return {};
        c.made += 1;
        return .{ .n = c.made };
    }

    /// A change the core is told of, one it is not, or none.
    pub fn disturb(_: *Core, _: Allocator, random: std.Random) !S.Disturbed {
        return switch (random.uintLessThan(u8, 3)) {
            0 => .{ .notified = .{ .changed = .{} } },
            1 => .changed,
            else => .unchanged,
        };
    }

    pub fn check(c: *Core, sim: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if ((c.planted or sim.quiet()) and c.seen != c.made)
            try problems.add("the core has seen {d} puts, and the world made {d}", .{ c.seen, c.made });
    }

    const Make = struct {
        planted: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .planted = mk.planted };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

/// How many points of each kind `reached` holds.
fn countKinds(reached: *const S.PointSet) [kinds.len]usize {
    var out: [kinds.len]usize = @splat(0);
    for (S.points, reached.at) |p, yes| out[@backingInt(std.meta.activeTag(p))] += @intFromBool(yes);
    return out;
}

/// How many reports of progress `history` holds: the shell's, as the world's executors report
/// none.
fn reports(history: []const S.HistoryEntry) usize {
    var n: usize = 0;
    for (history) |entry| switch (entry) {
        .message => |message| n += @intFromBool(message.input == .progress),
        else => {},
    };
    return n;
}

fn unexpected(v: S.HostedViolation) error{TestUnexpectedViolation} {
    defer v.deinit();
    std.debug.print("{f}\n", .{v});
    return error.TestUnexpectedViolation;
}

const sessions = 64;
const budget = 150;

test "on a scheduler, sessions reach points of every kind, each history replays to the same points" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const fine: Core.Make = .{};
    var by_sessions: S.PointSet = .{};
    var by_replays: S.PointSet = .{};
    var fewest: usize = S.points.len;
    for (0..sessions) |seed| {
        const course = try S.courseScheduled(gpa, &fine, seed, budget);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}, on a scheduler: {s}\n", .{ seed, problem });
            for (course.history) |entry| std.debug.print("  {f}\n", .{entry});
            return error.TestUnexpectedViolation;
        }
        // The same seed, the same points.
        const again = try S.courseScheduled(gpa, &fine, seed, budget);
        defer again.deinit();
        try expect(course.reached.eql(&again.reached));
        try expect(course.eql(&again));
        // The replay of its history counts what the session counted, point by point.
        var replayed: S.PointSet = .{};
        if (try S.replayHostedCounting(gpa, &fine, course.history, &replayed)) |v| return unexpected(v);
        if (!replayed.eql(&course.reached)) {
            for (S.points, course.reached.at, replayed.at) |p, in_session, in_replay| {
                if (in_session != in_replay) std.debug.print("seed {d}: {f} is reached in the {s} alone\n", .{
                    seed, p, if (in_session) "session" else "replay",
                });
            }
            return error.TestExpectedEqual;
        }
        fewest = @min(fewest, course.reached.count());
        by_sessions.add(&course.reached);
        by_replays.add(&replayed);
    }
    try expect(by_sessions.eql(&by_replays));
    // A session that quits at once reaches the start and its quit.
    try expect(fewest >= 2);

    // An exploration with as many messages.
    const rounds = sessions * budget / 20;
    const explored = try S.exploreScheduled(gpa, io, &fine, &.{1}, .{ .rounds = rounds, .messages = 20 });
    defer explored.deinit();
    try expect(explored.violation == null);
    var by_exploration: S.PointSet = .{};
    for (explored.coverage.reached) |r| by_exploration.put(r.point);

    var all: S.PointSet = .{};
    for (S.points) |p| all.put(p);
    const of_machine = countKinds(&all);
    const explored_kinds = countKinds(&by_exploration);
    const session_kinds = countKinds(&by_sessions);
    say("points by kind: machine / exploration ({d} rounds) / {d} sessions through a host\n", .{
        explored.coverage.rounds, sessions,
    });
    for (kinds, of_machine, explored_kinds, session_kinds) |kind, has, by_rounds, hosted| {
        if (has != 0) say("  {t}: {d} / {d} / {d}\n", .{ kind, has, by_rounds, hosted });
    }
    say("  all: {d} / {d} / {d}\n", .{ S.points.len, by_exploration.count(), by_sessions.count() });
    for (S.points, by_exploration.at, by_sessions.at) |p, by_rounds, hosted| {
        if (by_rounds != hosted) say("  {f}: the {s} alone\n", .{ p, if (hosted) "sessions" else "exploration" });
    }

    // The machine has points of 21 kinds, and the sessions reach points of each: what the
    // events show (a view, a reason), what the probe tells (a case of a route and its otherwise,
    // a call ended, an error route of an operation and of the machine, a source on and off, a
    // task started while it ran and run once more, a quit and a turn that waited), what a
    // message led to (an action, a task, a notification, a report that was late), what an
    // executor or the session as the shell ran (an effect asked for, its result, its failure),
    // and a change the core was told nothing of.
    var kinds_of_machine: usize = 0;
    for (kinds, of_machine, session_kinds) |kind, has, hosted| {
        if (has == 0) continue;
        kinds_of_machine += 1;
        if (hosted == 0) {
            std.debug.print("no session reached a point of the kind {t}\n", .{kind});
            return error.TestExpectedPoint;
        }
    }
    try expectEqual(21, kinds_of_machine);
    // Point by point, the sessions reach what the exploration reaches, 41 of its 42, but a quit
    // in the dialog of an error: a session quits once in a few hundred messages.
    for (S.points, by_exploration.at, by_sessions.at) |p, by_rounds, hosted| if (by_rounds and !hosted) {
        if (p == .action and p.action.action == .quit) continue;
        std.debug.print("the exploration reached {f}, and no session through a host\n", .{p});
        return error.TestExpectedPoint;
    };
    try expect(by_sessions.count() + 1 >= by_exploration.count());
}

test "a session plays the shell for an effect, and reports late for a step its call has left" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const fine: Core.Make = .{};
    const late: S.Point = .{ .stale = .Write };
    // The shell's for every effect, for none, and for each by a coin of the seed.
    const Chance = struct { chance: f64, tasks: usize = 0, reports: usize = 0, late: usize = 0, ran: usize = 0 };
    var chances = [_]Chance{ .{ .chance = 1 }, .{ .chance = 0 }, .{ .chance = 0.5 } };
    for (&chances) |*c| for (0..sessions) |seed| {
        const course = try S.courseScheduledWith(gpa, &fine, seed, budget, .{ .shell_chance = c.chance });
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}, the shell's with {d}: {s}\n", .{ seed, c.chance, problem });
            for (course.history) |entry| std.debug.print("  {f}\n", .{entry});
            return error.TestUnexpectedViolation;
        }
        c.tasks += course.tasks;
        c.reports += reports(course.history);
        c.late += @intFromBool(course.reached.has(late));
        for (course.history) |entry| c.ran += @intFromBool(entry == .execute);
        // Whoever runs an effect, it is counted as asked for where it is run.
        if (course.reached.has(.{ .result = .Write })) try expect(course.reached.has(.{ .asked = .Write }));
        // The replay counts the late report where the runtime refused it.
        var replayed: S.PointSet = .{};
        if (try S.replayHostedCounting(gpa, &fine, course.history, &replayed)) |v| return unexpected(v);
        try expect(replayed.eql(&course.reached));
    };
    for (chances) |c| say("the shell's with {d}: {d} tasks, {d} effects run, {d} reports, late in {d} sessions\n", .{
        c.chance, c.tasks, c.ran, c.reports, c.late,
    });
    const all = chances[0];
    const none = chances[1];
    const some = chances[2];
    // The shell's every effect: the scheduler starts the session and the core thread and no
    // executor, the world runs each effect on the core thread, 1376 of them, the runtime hears
    // 132 reports of progress, and a report for the write of a save is late in 10 sessions.
    try expectEqual(2 * sessions, all.tasks);
    try expect(all.ran > sessions and all.reports != 0);
    try expect(all.late != 0);
    // An executor's every effect: 1721 tasks for 1513 effects, the runtime hears no progress,
    // and no report is late.
    try expect(none.tasks > 2 * sessions and none.ran > sessions);
    try expectEqual(0, none.reports);
    try expectEqual(0, none.late);
    // By a coin, both: executors run effects, the shell reports progress, and a report is late
    // where the write and the read of a save are both the shell's, in 1 session.
    try expect(some.tasks > 2 * sessions and some.reports != 0);
    try expect(some.late != 0 and some.late < all.late);
}

test "on real threads, a session counts its points, and its history replays to the same" {
    // A session that keeps the invariants returns no history: its points are held to the kinds.
    const fine: Core.Make = .{};
    var reached: S.PointSet = .{};
    for (0..16) |seed| {
        if (try S.simulateHostedCounting(gpa, io, &fine, seed, budget, &reached)) |v| return unexpected(v);
    }
    const by_kind = countKinds(&reached);
    for ([_]Kind{ .view, .action, .asked, .result, .ended, .task, .notification, .changed, .otherwise }) |kind| {
        try expect(by_kind[@backingInt(kind)] != 0);
    }
    // One that ends at a violation counts nothing after it: the replay of its history counts the same.
    const planted: Core.Make = .{ .planted = true };
    var found: usize = 0;
    for (0..32) |seed| {
        var in_session: S.PointSet = .{};
        const violation = try S.simulateHostedCounting(gpa, io, &planted, seed, 60, &in_session) orelse continue;
        defer violation.deinit();
        found += 1;
        var replayed: S.PointSet = .{};
        const again = try S.replayHostedCounting(gpa, &planted, violation.history, &replayed) orelse
            return error.TestExpectedViolation;
        defer again.deinit();
        try expect(replayed.eql(&in_session));
        try expect(in_session.count() != 0);
    }
    try expect(found != 0);
}

/// Hands `input` to `rt` through the function that received it.
fn apply(rt: *Rt, input: Rt.Input) Rt.Event {
    return switch (input) {
        .start => rt.start(),
        .send => |s| rt.sendAny(s.window, s.action, s.payload, s.revision),
        .edit => |e| rt.edit(e.window, e.fields, e.revision),
        .resolve => |o| rt.resolve(o.id, o.step, o.outcome),
        .progress => |p| rt.progress(p.id, p.step, p.data),
        .cancel => |id| rt.cancel(id),
        .notify => |n| rt.notify(n),
        .start_task => |t| rt.startTask(t.window, t.task),
        .post => |p| rt.post(p.run, p.notification),
        .post_task => |p| rt.postTask(p.run, p.task),
        .end_run => |e| rt.endRun(e.run, e.@"error"),
        .refresh => rt.refresh(),
        .refuse => |o| o.to(rt),
    };
}

test "a counter counts the points of the messages a session sent, as the session did, but a change" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const fine: Core.Make = .{};
    var by_counters: S.PointSet = .{};
    var changed: usize = 0;
    for (0..sessions) |seed| {
        const course = try S.courseScheduled(gpa, &fine, seed, budget);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
        // The messages of the session, handed to a fresh core with no world and no host, as a
        // test that drives the runtime hands them.
        var counter: S.Counter = .init(gpa);
        defer counter.deinit();
        const core = try fine.make(gpa);
        defer core.destroy();
        counter.listen(core.runtime);
        for (course.history) |entry| switch (entry) {
            .message => |message| {
                _ = apply(core.runtime, message.input);
                _ = core.runtime.takeStarted();
                _ = core.runtime.takeSources();
            },
            else => {},
        };
        try expect(!counter.out_of_memory);
        for (S.points, course.reached.at, counter.reached.at) |p, in_session, counted| {
            if (!S.Counter.countable(p)) {
                try expect(!counted);
                changed += @intFromBool(in_session);
            } else if (in_session != counted) {
                std.debug.print("seed {d}: {f} is reached by the {s} alone\n", .{
                    seed, p, if (in_session) "session" else "counter",
                });
                return error.TestExpectedEqual;
            }
        }
        by_counters.add(&counter.reached);
    }
    // The counters count a point of every kind of the machine but a change the core was told
    // nothing of, which the sessions reach.
    var all: S.PointSet = .{};
    for (S.points) |p| all.put(p);
    for (kinds, countKinds(&all), countKinds(&by_counters)) |kind, has, counted| {
        if (has == 0 or kind == .changed) continue;
        if (counted == 0) {
            std.debug.print("no counter counted a point of the kind {t}\n", .{kind});
            return error.TestExpectedPoint;
        }
    }
    try expect(changed != 0);
}

/// A recorder that counts what it is told.
const Told = struct {
    heard: usize = 0,
    led: usize = 0,

    fn recorder(t: *Told) Rt.Recorder {
        return .{ .ptr = t, .heard = hears, .led = leads };
    }

    fn hears(ptr: *anyopaque, _: Rt.Input) void {
        const t: *Told = @ptrCast(@alignCast(ptr));
        t.heard += 1;
    }

    fn leads(ptr: *anyopaque, _: Rt.Led) void {
        const t: *Told = @ptrCast(@alignCast(ptr));
        t.led += 1;
    }
};

test "a counter counts what a test that is the shell and the executors reaches, and tells the recorder on" {
    var counter: S.Counter = .init(gpa);
    defer counter.deinit();
    const core = try (Core.Make{}).make(gpa);
    defer core.destroy();
    const rt = core.runtime;
    var told: Told = .{};
    rt.recorder = told.recorder();
    counter.listen(rt);

    const window = (try shownOf(rt.start())).windows[0].id;
    _ = try shownOf(rt.send(window, .put, {}, null));
    const put = rt.takeStarted()[0];
    _ = try shownOf(rt.resolve(put.call.id, put.step, .{ .result = .{ .Put = .{ .n = 1 } } }));
    // A save writes, then reads: a report for its write that comes once it reads is stale.
    _ = try shownOf(rt.send(window, .save, {}, null));
    const write = rt.takeStarted()[0];
    const id = write.call.id;
    const step = write.step;
    _ = try shownOf(rt.resolve(id, step, .{ .result = .{ .Write = {} } }));
    _ = rt.takeStarted();
    const late = rt.resolve(id, step, .{ .result = .{ .Write = {} } });
    try expectEqual(.stale, late.rejected.reason);

    for ([_]S.Point{
        .{ .view = .Home },
        .{ .action = .{ .view = .Home, .action = .put } },
        .{ .asked = .Put },
        .{ .result = .Put },
        .{ .ended = .@"Op.Put" },
        .{ .action = .{ .view = .Home, .action = .save } },
        .{ .asked = .Write },
        .{ .result = .Write },
        .{ .asked = .Read },
        .{ .stale = .Write },
    }) |p| {
        if (!counter.reached.has(p)) std.debug.print("not counted: {f}\n", .{p});
        try expect(counter.reached.has(p));
    }
    try expect(!counter.reached.has(.{ .result = .Read }));
    try expect(!counter.reached.has(.{ .ended = .@"Op.Save" }));
    // The recorder the runtime had is told each message, as before.
    try expectEqual(6, told.heard);
    try expectEqual(6, told.led);
    counter.stop();
    try expect(rt.recorder.?.ptr == @as(*anyopaque, &told));
    try expect(rt.probe == null);
}

fn shownOf(ev: Rt.Event) !*const Rt.Shown {
    return switch (ev) {
        .shown => |s| s,
        else => error.TestExpectedShown,
    };
}
