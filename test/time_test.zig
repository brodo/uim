//! Where an app core gets the time: an interval run by `uim.host.every`
//! posts it, a `uim.Instant` read from the clock of the host's `Io`, at once
//! when its request says so, and on a scheduler (`uim.sim.Scheduled`) at the
//! scheduler's time, with no real wait; the log holds it as what was posted, so a
//! replay words what the session worded; and in an exploration the world
//! gives it, as it says what any source posts.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What Home shows: the time the app core has, and how often the beat and the task came.
pub const Model = struct {
    now: i64,
    beats: u32,
    counted: u32,
    /// The time as Home words it.
    worded: []const u8,
};

pub const Nothing = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .errors = &.{.{ .name = .any, .do = .stay }},
    .notifications = &.{
        .{ .name = .tick, .type = uim.Instant },
        .{ .name = .beat, .type = Nothing },
    },
    // The action that quits is a global one, which a session ends with.
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{ .name = .Home, .kind = .main, .view_model = Model }},
    .operations = &.{.{ .name = .@"Op.Count", .then = .stay, .mode = .concurrent }},
    .tasks = &.{.{ .name = .Count, .op = .@"Op.Count" }},
    .sources = &.{
        // The time.
        .{ .name = .Clock, .posts = &.{.tick}, .request = uim.Every },
        // An interval whose kind carries nothing.
        .{ .name = .Beat, .posts = &.{.beat}, .request = uim.Every },
        // An interval that starts a task.
        .{ .name = .Pulse, .starts = &.{.Count}, .request = uim.Every },
    },
};

const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Log = uim.MessageLog(M);
const Host = uim.Host(M);

/// An app core that keeps the time a tick posts, and words it.
const Timed = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The intervals of the sources, by source.
    clock: uim.Every = .minutes(1),
    beat: uim.Every = .minutes(1),
    pulse: uim.Every = .minutes(1),
    /// The time, set by `tick` and by nothing else.
    now: i64 = 0,
    beats: u32 = 0,
    counted: u32 = 0,

    // The world: its time, which it gives when asked what a run of Clock posts.
    world_now: i64 = 0,
    /// How often it was asked.
    asked: u32 = 0,
    /// Where it writes what it counted as it is destroyed, where it is set.
    tally: ?*Tally = null,

    /// What a core and its world counted.
    const Tally = struct { now: i64 = 0, beats: u32 = 0, counted: u32 = 0, world_now: i64 = 0, asked: u32 = 0 };

    fn create() *Timed {
        return createWith(gpa);
    }

    fn createWith(a: Allocator) *Timed {
        const t = uim.must(a.create(Timed));
        t.* = .{ .gpa = a, .runtime = undefined, .world = .of(t) };
        t.runtime = Rt.create(a, .of(t));
        return t;
    }

    pub fn destroy(t: *Timed) void {
        if (t.tally) |out| out.* = .{
            .now = t.now,
            .beats = t.beats,
            .counted = t.counted,
            .world_now = t.world_now,
            .asked = t.asked,
        };
        t.runtime.destroy();
        t.gpa.destroy(t);
    }

    pub fn state(_: *const Timed, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn sources(t: *const Timed, _: Allocator, comptime source: M.Source, _: ?M.WindowRef) ?uim.Every {
        return switch (source) {
            .Clock => t.clock,
            .Beat => t.beat,
            .Pulse => t.pulse,
        };
    }

    pub fn step(t: *Timed, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), _: ?M.Last(op)) M.Next(op) {
        t.counted += 1;
        return .done;
    }

    pub fn onExternal(
        t: *Timed,
        comptime kind: M.NotificationKind,
        _: ?M.WindowRef,
        data: M.NotificationOf(kind),
    ) void {
        switch (kind) {
            .tick => t.now = data.milliseconds,
            .beat => t.beats += 1,
        }
    }

    pub fn viewModel(
        t: *const Timed,
        a: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        const worded = if (t.now == 0) "no time yet" else uim.must(std.fmt.allocPrint(a, "minute {d}", .{
            @divFloor(t.now, 60_000),
        }));
        return .{ .now = t.now, .beats = t.beats, .counted = t.counted, .worded = worded };
    }

    // ---- the world ----

    pub fn begin(t: *Timed, seed: u64) !void {
        t.world_now = 1_767_225_600_000 + @as(i64, @intCast(seed % 1_000)) * 60_000;
    }

    /// What a run of Clock posts: the world's time, moved on by a drawn amount, and now and then back.
    pub fn post(
        t: *Timed,
        _: Allocator,
        comptime source: M.Source,
        _: M.SourceRequestOf(source),
        random: std.Random,
    ) !?S.Posted {
        if (source != .Clock) return error.AskedForAnInterval;
        t.asked += 1;
        const by = random.intRangeAtMost(i64, 0, 3_600_000);
        t.world_now = if (random.uintLessThan(u8, 8) == 0) t.world_now - by else t.world_now + by;
        return .{ .notification = .{ .tick = .{ .milliseconds = t.world_now } } };
    }

    /// The app core has the world's time once the world gave one and the core got every message
    /// the session sent: through a host the time a run posts reaches the core after the world
    /// gave it.
    pub fn check(t: *Timed, sim: *const S.Simulator, shown: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        if (sim.settled() and t.asked != 0 and t.now != t.world_now)
            try problems.add("the time {d} is not the world's, {d}", .{ t.now, t.world_now });
        if (top.view_model.Home.now != t.now) try problems.add("Home shows another time", .{});
    }

    const Make = struct {
        tally: ?*Tally = null,

        pub fn make(mk: *const Make, a: Allocator) !*Timed {
            const t = createWith(a);
            t.tally = mk.tally;
            return t;
        }
    };
};

/// The view model of the top view of the one window of the `shown` event `ev`.
fn modelOf(ev: Rt.Event) !Model {
    if (ev != .shown) return error.NotShown;
    const one = ev.shown.window(uim.runtime.main_window) orelse return error.NotShown;
    return (one.top() orelse return error.NotShown).view_model.Home;
}

/// What a host's callback saw, on its core thread.
const Watch = struct {
    io: Io,
    mutex: Io.Mutex = .init,
    now: i64 = 0,
    beats: u32 = 0,
    counted: u32 = 0,
    /// Set once the time, a beat and a task came.
    all: Io.Event = .unset,

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event, _: Host.Answers) void {
        const w: *Watch = @ptrCast(@alignCast(ctx.?));
        const model = modelOf(event) catch return;
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        w.now = model.now;
        w.beats = model.beats;
        w.counted = model.counted;
        if (model.now != 0 and model.beats != 0 and model.counted != 0) w.all.set(w.io);
    }

    fn seen(w: *Watch) struct { i64, u32, u32 } {
        w.mutex.lockUncancelable(w.io);
        defer w.mutex.unlock(w.io);
        return .{ w.now, w.beats, w.counted };
    }
};

/// The routes of every source to `uim.host.every`.
const every_route = [_]Host.SourceRoute{
    Host.sourceRoute(.Clock, uim.host.every),
    Host.sourceRoute(.Beat, uim.host.every),
    Host.sourceRoute(.Pulse, uim.host.every),
};

test "an interval posts the time it reads from the clock of the host's Io as it posts" {
    const t = Timed.create();
    defer t.destroy();
    t.clock = .{ .milliseconds = 5 };
    t.beat = .{ .milliseconds = 5 };
    t.pulse = .{ .milliseconds = 5 };
    const io = std.testing.io;
    var watch: Watch = .{ .io = io };
    const before = Io.Clock.real.now(io).toMilliseconds();
    const host = try Host.create(gpa, io, t.runtime, .{
        .sources = &every_route,
        .ctx = &watch,
        .onEvent = Watch.onEvent,
    });
    _ = host.start();
    try watch.all.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    host.destroy();
    const after = Io.Clock.real.now(io).toMilliseconds();
    const now, const beats, const counted = watch.seen();
    try expect(now >= before and now <= after);
    try expect(beats >= 1 and counted >= 1);
}

test "an interval at once posts as its run is turned on, for a kind and a task; without it, only once it passed" {
    const io = std.testing.io;
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };
    {
        const t = Timed.create();
        defer t.destroy();
        t.clock = uim.Every.minutes(60).atOnce();
        t.beat = uim.Every.minutes(60).atOnce();
        t.pulse = .{ .milliseconds = 3_600_000, .at_once = true };
        var watch: Watch = .{ .io = io };
        const host = try Host.create(gpa, io, t.runtime, .{
            .sources = &every_route,
            .ctx = &watch,
            .onEvent = Watch.onEvent,
        });
        _ = host.start();
        // An hour has not passed: each came at once.
        try watch.all.waitTimeout(io, timeout);
        host.destroy();
        const now, const beats, const counted = watch.seen();
        try expect(now != 0);
        try expectEqual(.{ 1, 1 }, .{ beats, counted });
    }
    {
        const t = Timed.create();
        defer t.destroy();
        t.clock = .minutes(60);
        t.beat = .minutes(60);
        t.pulse = .minutes(60);
        var watch: Watch = .{ .io = io };
        const host = try Host.create(gpa, io, t.runtime, .{
            .sources = &every_route,
            .ctx = &watch,
            .onEvent = Watch.onEvent,
        });
        _ = host.start();
        // A pause, not a wait for the host: the runs are on, which leaves it idle, and their
        // threads are given the time to begin, and to post nothing before the hour.
        try io.sleep(.fromMilliseconds(50), .awake);
        // Destroying the host turns every run off: none waits the hour.
        host.destroy();
        try expectEqual(.{ 0, 0, 0 }, watch.seen());
    }
}

/// The times a host's callback saw, in order, on a scheduler: each tick once.
const Ticks = struct {
    io: Io,
    times: [3]i64 = undefined,
    len: usize = 0,
    /// Set once it holds three.
    three: Io.Event = .unset,

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event, _: Host.Answers) void {
        const t: *Ticks = @ptrCast(@alignCast(ctx.?));
        const model = modelOf(event) catch return;
        if (model.now == 0 or t.len == t.times.len) return;
        if (t.len != 0 and t.times[t.len - 1] == model.now) return;
        t.times[t.len] = model.now;
        t.len += 1;
        if (t.len == t.times.len) t.three.set(t.io);
    }
};

test "on a scheduler, an interval posts at the scheduler's time, with no real wait" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const real = std.testing.io;
    const began = Io.Timestamp.now(real, .awake);
    const start_ms: i64 = @intCast(@divExact(uim.sim.Scheduled.start, std.time.ns_per_ms));
    for (0..8) |seed| {
        const scheduled = try uim.sim.Scheduled.create(gpa, seed, .{});
        defer scheduled.destroy();
        const io = scheduled.io();
        const t = Timed.create();
        defer t.destroy();
        t.clock = .minutes(1);
        t.beat = .minutes(7);
        t.pulse = .minutes(60);
        var ticks: Ticks = .{ .io = io };
        const host = try Host.create(gpa, io, t.runtime, .{
            .sources = &every_route,
            .ctx = &ticks,
            .onEvent = Ticks.onEvent,
        });
        _ = host.start();
        ticks.three.waitUncancelable(io);
        // Destroying the host turns every run off: none waits its interval.
        host.destroy();
        // Each a minute of the scheduler's after the one before, to the millisecond.
        try expectEqual([3]i64{ start_ms + 60_000, start_ms + 120_000, start_ms + 180_000 }, ticks.times);
        try expectEqual(uim.sim.Scheduled.start + 180 * std.time.ns_per_s, scheduled.now);
        // The beat and the pulse were not due in three minutes.
        try expectEqual(.{ 0, 0 }, .{ t.beats, t.counted });
        // The core thread, and a run of each of the three sources.
        try expectEqual(4, scheduled.started);
    }
    // Twenty-four minutes of intervals took no time to speak of.
    const took = began.durationTo(Io.Timestamp.now(real, .awake));
    try expect(took.nanoseconds < 5 * std.time.ns_per_s);
}

/// A runner of the Clock's runs that posts a time of its own: what a host test does that needs one.
const FixedClock = struct {
    at: i64,

    pub fn run(c: *FixedClock, run_of: *Host.Run, _: uim.Every) !void {
        _ = run_of.post(.tick, .{ .milliseconds = c.at });
        while (true) run_of.sleep(.fromSeconds(3600)) catch return;
    }
};

test "a host test that needs a time of its own routes the source to a runner of its own" {
    const t = Timed.create();
    defer t.destroy();
    t.beat = uim.Every.minutes(60).atOnce();
    t.pulse = uim.Every.minutes(60).atOnce();
    const io = std.testing.io;
    var watch: Watch = .{ .io = io };
    var fixed: FixedClock = .{ .at = 1_767_225_600_000 };
    const host = try Host.create(gpa, io, t.runtime, .{
        .sources = &.{
            Host.sourceRoute(.Clock, &fixed),
            Host.sourceRoute(.Beat, uim.host.every),
            Host.sourceRoute(.Pulse, uim.host.every),
        },
        .ctx = &watch,
        .onEvent = Watch.onEvent,
    });
    _ = host.start();
    try watch.all.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    host.destroy();
    try expectEqual(1_767_225_600_000, watch.seen()[0]);
}

/// The run of `source` that is on, of those `rt` turned on since it was last asked.
fn runOf(switched: []const Rt.Switched, source: M.Source) !u64 {
    for (switched) |sw| switch (sw) {
        .on => |r| if (r.source == source) return r.id,
        .off => {},
    };
    return error.NotOn;
}

test "the log holds the time as what was posted, so a replay words what the session worded" {
    const t = Timed.create();
    defer t.destroy();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {});
    const rt = t.runtime;
    rt.recorder = log.recorder();
    try expectEqualStrings("no time yet", (try modelOf(rt.start())).worded);
    const clock = try runOf(rt.takeSources(), .Clock);
    _ = rt.post(clock, .{ .tick = .{ .milliseconds = 1_767_225_600_000 } });
    // A wall clock may go back.
    const worded = try modelOf(rt.post(clock, .{ .tick = .{ .milliseconds = 1_767_225_540_000 } }));
    try expectEqualStrings("minute 29453759", worded.worded);

    const text = out.written();
    try expect(std.mem.indexOf(u8, text, "{\"message\":{\"post\":{\"run\":1,\"notification\":{\"tick\":" ++
        "{\"milliseconds\":1767225540000}}}},\"check\":") != null);
    var read = try Log.Reader.init(gpa, text);
    defer read.deinit();
    const fresh = Timed.create();
    defer fresh.destroy();
    const replayed = (try read.replay(fresh.runtime)).?;
    try expectEqual(null, replayed.differs);
    const last = try modelOf(replayed.event);
    try expectEqualStrings(worded.worded, last.worded);
    try expectEqual(worded.now, last.now);
}

test "a log refuses a line with a time beside its message, as it refuses any member it doesn't know" {
    const first = std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"settings\":{{}}}}\n", .{M.digest});
    const check = "\"check\":{\"event\":\"0000000000000000\",\"effects\":\"0000000000000000\"," ++
        "\"sources\":\"0000000000000000\"}";
    inline for ([_]struct { []const u8, anyerror }{
        .{ "{\"message\":{\"start\":{}}," ++ check ++ ",\"at\":1767225600000}\n", error.UnknownField },
        .{ "{\"message\":{\"start\":{},\"by\":\"me\"}," ++ check ++ "}\n", error.UnexpectedToken },
    }) |case| {
        var read = try Log.Reader.init(gpa, first ++ case[0]);
        defer read.deinit();
        try std.testing.expectError(case[1], read.next());
    }
}

test "a session's world gives the time a run of the clock posts; an interval of nothing posts by itself" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var tally: Timed.Tally = .{};
    const mk: Timed.Make = .{ .tally = &tally };
    // The world's invariant holds the app core's time against the world's.
    const course = try S.courseScheduled(gpa, &mk, 5, 300);
    defer course.deinit();
    if (course.problem) |problem| {
        std.debug.print("{s}\n", .{problem});
        return error.TestUnexpectedViolation;
    }
    try expect(tally.asked > 3);
    // Beat and Pulse were never asked of the world, which refuses them: they posted by themselves.
    try expect(tally.beats > 0 and tally.counted > 0);
    try expectEqual(tally.world_now, tally.now);
}

test "a seed runs again to the same times, and its history replays to them" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var first: Timed.Tally = .{};
    const one: Timed.Make = .{ .tally = &first };
    const course = try S.courseScheduled(gpa, &one, 3, 120);
    defer course.deinit();
    try expect(course.problem == null);

    var second: Timed.Tally = .{};
    const two: Timed.Make = .{ .tally = &second };
    const again = try S.courseScheduled(gpa, &two, 3, 120);
    defer again.deinit();
    try expect(again.eql(&course));
    try expectEqual(first, second);

    var replayed: Timed.Tally = .{};
    const mk: Timed.Make = .{ .tally = &replayed };
    try expect(try S.replayHosted(gpa, &mk, course.history) == null);
    try expectEqual(.{ first.now, first.beats, first.counted }, .{ replayed.now, replayed.beats, replayed.counted });
}
