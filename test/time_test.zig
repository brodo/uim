//! The time a message arrives at: the runtime's, which a driver sets and the
//! hooks read as `now`; the host's clock; the log, which records it and
//! replays it; and the simulator, which draws it from its seed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What Home shows: the time of the message, and the times the app core kept.
pub const Model = struct {
    now: i64,
    touched: i64,
    ended: i64,
    ticked: i64,
    /// The `now` of the call of Op.Touch in flight, as `Running.call` reads it; -1 for none.
    in_flight: i64,
};

pub const Nothing = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .errors = &.{.{ .name = .any, .do = .stay }},
    .notifications = &.{.{ .name = .tick, .type = Nothing }},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .view_model = Model,
        .actions = &.{
            .{ .name = .touch, .do = .to(.@"Op.Touch") },
            .{ .name = .quit, .do = .quit },
        },
    }},
    .operations = &.{.{ .name = .@"Op.Touch", .then = .stay, .effects = &.{.Touch} }},
    .effects = &.{.{ .name = .Touch }},
};

const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Log = uim.MessageLog(M);
const Host = uim.Host(M);

/// An app core that keeps the time of each hook that changes it, and shows it.
const Clocked = struct {
    runtime: *Rt,
    world: S.World,
    /// The `now` of the first step of the last call of Op.Touch.
    touched: i64 = 0,
    /// The `now` of the step its effect ended in.
    ended: i64 = 0,
    /// The `now` of the last notification.
    ticked: i64 = 0,
    /// Whether the world checks its invariant.
    checks: bool = true,

    fn create() *Clocked {
        const c = uim.must(gpa.create(Clocked));
        c.* = .{ .runtime = undefined, .world = .of(c) };
        c.runtime = Rt.create(gpa, .of(c));
        return c;
    }

    pub fn destroy(c: *Clocked) void {
        c.runtime.destroy();
        gpa.destroy(c);
    }

    // A hook without a call may leave the time out, as `state` does.
    pub fn state(_: *const Clocked, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn step(
        c: *Clocked,
        _: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        const l = last orelse {
            c.touched = call.now;
            return .{ .Touch = {} };
        };
        c.ended = call.read().now;
        return switch (l.Touch) {
            .result => .done,
            .failure => |err| .{ .fail = err },
        };
    }

    pub fn viewModel(
        c: *const Clocked,
        _: Allocator,
        comptime view: M.View,
        _: M.ViewParamsOf(view),
        running: []const Rt.Running,
        now: i64,
    ) M.ViewModelOf(view) {
        var in_flight: i64 = -1;
        for (running) |*r| if (r.call(.@"Op.Touch")) |call| {
            in_flight = call.now;
        };
        return .{ .now = now, .touched = c.touched, .ended = c.ended, .ticked = c.ticked, .in_flight = in_flight };
    }

    pub fn onExternal(c: *Clocked, comptime kind: M.NotificationKind, _: M.NotificationOf(kind), now: i64) void {
        c.ticked = now;
    }

    // ---- the world ----

    pub fn disturb(_: *Clocked, _: Allocator, _: std.Random) !?M.Notification {
        return .{ .tick = .{} };
    }

    /// The time never goes back before the last touch: false, since it may.
    pub fn check(c: *Clocked, s: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if (c.checks and s.now() < c.touched)
            try problems.add("the time {d} is before the touch at {d}", .{ s.now(), c.touched });
    }

    const Make = struct {
        pub fn make(_: *const Make) !*Clocked {
            return create();
        }
    };
};

/// The view model of the `shown` event `ev`.
fn modelOf(ev: Rt.Event) !Model {
    if (ev != .shown) return error.NotShown;
    return ev.shown.view_model.Home;
}

test "a runtime's time starts at 0, and the hooks read the time the driver set as now" {
    const c = Clocked.create();
    defer c.destroy();
    const rt = c.runtime;
    try expectEqual(0, rt.time);
    try expectEqual(0, (try modelOf(rt.start())).now);

    rt.setTime(1_000);
    const sent = try modelOf(rt.send(.touch, {}, null));
    try expectEqual(1_000, sent.now);
    try expectEqual(1_000, c.touched);
    // A call in flight reads the time of the message too.
    try expectEqual(1_000, sent.in_flight);
    const touch = rt.takeStarted()[0];

    // A query reads the time set last.
    rt.setTime(5_000);
    try expectEqual(5_000, (try modelOf(rt.refresh())).now);

    // The time may go back.
    rt.setTime(-3_000);
    const ended = try modelOf(rt.resolve(touch.call.id, .{ .result = .{ .Touch = {} } }));
    try expectEqual(-3_000, c.ended);
    try expectEqual(.{ -3_000, 1_000, -1 }, .{ ended.now, ended.touched, ended.in_flight });

    rt.setTime(7_000);
    try expectEqual(7_000, (try modelOf(rt.notify(.{ .tick = .{} }))).ticked);
}

/// What a host's callback and its clock saw, on its core thread.
const Watch = struct {
    /// The time the next call of the clock returns; each call moves it on by a second.
    next: i64 = 1_000,
    clocked: usize = 0,
    nows: std.ArrayList(i64) = .empty,
    ticked: std.ArrayList(i64) = .empty,

    fn clock(ctx: ?*anyopaque, _: Io) i64 {
        const w: *Watch = @ptrCast(@alignCast(ctx.?));
        defer w.next += 1_000;
        w.clocked += 1;
        return w.next;
    }

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event) void {
        const w: *Watch = @ptrCast(@alignCast(ctx.?));
        const model = modelOf(event) catch return;
        uim.must(w.nows.append(gpa, model.now));
        uim.must(w.ticked.append(gpa, model.ticked));
    }

    fn deinit(w: *Watch) void {
        w.nows.deinit(gpa);
        w.ticked.deinit(gpa);
    }
};

test "a host sets the runtime's time from its clock before each message it hands over" {
    const c = Clocked.create();
    defer c.destroy();
    var log: Log = .init(gpa);
    defer log.deinit();
    c.runtime.recorder = log.recorder();
    var watch: Watch = .{};
    defer watch.deinit();
    const host = try Host.create(gpa, std.testing.io, c.runtime, .{
        .ctx = &watch,
        .onEvent = Watch.onEvent,
        .clock = Watch.clock,
    });
    host.start();
    host.notify(.{ .tick = .{} });
    host.notify(.{ .tick = .{} });
    host.destroy();

    try expectEqual(3, watch.clocked);
    try std.testing.expectEqualSlices(i64, &.{ 1_000, 2_000, 3_000 }, watch.nows.items);
    try std.testing.expectEqualSlices(i64, &.{ 0, 2_000, 3_000 }, watch.ticked.items);
    try std.testing.expectEqualSlices(i64, &.{ 1_000, 2_000, 3_000 }, log.times.items);
}

test "a host without a clock leaves the time as it is" {
    const c = Clocked.create();
    defer c.destroy();
    var watch: Watch = .{};
    defer watch.deinit();
    const host = try Host.create(gpa, std.testing.io, c.runtime, .{ .ctx = &watch, .onEvent = Watch.onEvent });
    host.start();
    host.notify(.{ .tick = .{} });
    host.destroy();
    try std.testing.expectEqualSlices(i64, &.{ 0, 0 }, watch.nows.items);
}

/// A project of the C ABI whose clock moves on by a minute each time it is read.
const Project = struct {
    core: *Clocked,
    next: i64 = 1_767_225_600_000,

    pub const machine = M;

    pub fn allocator() Allocator {
        return gpa;
    }

    pub fn create(a: Allocator, _: Io, _: void) !*Project {
        const p = try a.create(Project);
        p.* = .{ .core = Clocked.create() };
        return p;
    }

    pub fn destroy(p: *Project) void {
        p.core.destroy();
        gpa.destroy(p);
    }

    pub fn app(p: *Project) Rt.App {
        return .of(p.core);
    }

    pub fn clock(p: *Project, _: Io) i64 {
        defer p.next += 60_000;
        return p.next;
    }
};

const C = uim.abi.Abi(Project);

/// How many events a shell was handed.
var c_events: std.atomic.Value(usize) = .init(0);

fn cEvent(_: ?*anyopaque, event: *const uim.abi.Event) callconv(.c) void {
    C.release_event(event);
    _ = c_events.fetchAdd(1, .acq_rel);
}

test "the C ABI carries no time: the project's clock gives the host the time of each message" {
    const core = C.create(null).?;
    defer C.destroy(core);
    C.record(core);
    C.start(core, cEvent, null, null, null);
    C.notify(core, @backingInt(M.NotificationKind.tick), null);
    var waited: usize = 0;
    while (c_events.load(.acquire) < 2) : (waited += 1) {
        if (waited == 10_000) return error.Timeout;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    const log = C.recorded(core).?;
    defer C.release_log(log);
    const text = log.text[0..log.text_len];
    try expect(std.mem.indexOf(u8, text, "{\"at\":1767225600000,\"start\":{}}") != null);
    try expect(std.mem.indexOf(u8, text, "{\"at\":1767225660000,\"notify\":{\"tick\":{}}}") != null);
    try expectEqual(1_767_225_660_000, core.project.core.ticked);
}

test "the system's clock reads a time after 2001" {
    try expect(uim.host.wallClock(null, std.testing.io) > 978_307_200_000);
}

/// A session at times the driver sets, recorded in `log`.
fn session(c: *Clocked, log: *Log) !void {
    const rt = c.runtime;
    rt.recorder = log.recorder();
    _ = rt.start();
    rt.setTime(1_767_225_600_000);
    _ = rt.send(.touch, {}, null);
    const touch = rt.takeStarted()[0];
    rt.setTime(1_767_225_600_000 - 60_000);
    _ = rt.notify(.{ .tick = .{} });
    rt.setTime(1_767_312_000_000);
    _ = rt.resolve(touch.call.id, .{ .result = .{ .Touch = {} } });
}

test "a log records the time of each message, writes it, reads it back and replays each message at it" {
    const c = Clocked.create();
    defer c.destroy();
    var log: Log = .init(gpa);
    defer log.deinit();
    try session(c, &log);
    const times = [_]i64{ 0, 1_767_225_600_000, 1_767_225_540_000, 1_767_312_000_000 };
    try std.testing.expectEqualSlices(i64, &times, log.times.items);

    const text = try std.fmt.allocPrint(gpa, "{f}", .{log});
    defer gpa.free(text);
    // A message at 0 carries no time.
    try expect(std.mem.startsWith(u8, text, "{\"inputs\":[\n{\"start\":{}},\n{\"at\":1767225600000,\"send\":{"));
    try expect(std.mem.indexOf(u8, text, "{\"at\":1767225540000,\"notify\":{\"tick\":{}}}") != null);

    var read = try Log.read(gpa, text);
    defer read.deinit();
    try std.testing.expectEqualSlices(i64, &times, read.times.items);
    const fresh = Clocked.create();
    defer fresh.destroy();
    var replay = read.replaying(fresh.runtime);
    var at: [times.len]i64 = undefined;
    while (replay.next()) |replayed| at[replayed.index] = replayed.at;
    try std.testing.expectEqualSlices(i64, &times, &at);
    try expectEqual(.{ c.touched, c.ended, c.ticked }, .{ fresh.touched, fresh.ended, fresh.ticked });
    try expectEqual(.{ 1_767_225_600_000, 1_767_312_000_000, 1_767_225_540_000 }, .{ c.touched, c.ended, c.ticked });
    try expectEqual(1_767_312_000_000, fresh.runtime.time);
}

test "a log without times replays every message at 0" {
    const text =
        \\{"inputs":[
        \\{"start":{}},
        \\{"send":{"action":"touch","payload":{"none":{}},"revision":null}},
        \\{"notify":{"tick":{}}}
        \\]}
        \\
    ;
    var read = try Log.read(gpa, text);
    defer read.deinit();
    try std.testing.expectEqualSlices(i64, &.{ 0, 0, 0 }, read.times.items);
    const c = Clocked.create();
    defer c.destroy();
    c.runtime.setTime(99);
    const last = read.replay(c.runtime).?;
    try expectEqual(.{ 0, 0, 0 }, .{ (try modelOf(last)).now, c.touched, c.ticked });
    // Written again, it is the same text.
    const again = try std.fmt.allocPrint(gpa, "{f}", .{read});
    defer gpa.free(again);
    try expectEqualStrings(text, again);
}

test "a log refuses a time that is no number" {
    const text = "{\"inputs\":[\n{\"at\":\"soon\",\"start\":{}}\n]}\n";
    try std.testing.expectError(error.UnexpectedToken, Log.read(gpa, text));
}

/// The times of the steps `sim` ran.
fn timesOf(s: *const S.Simulator) ![]i64 {
    const out = try gpa.alloc(i64, s.steps.items.len);
    for (out, s.steps.items) |*at, recorded| at.* = recorded.at;
    return out;
}

test "the simulator draws the times from its seed: the same for a seed, forward and now and then back" {
    var times: [2][]i64 = undefined;
    for (&times) |*at| {
        const core = Clocked.create();
        defer core.destroy();
        // The invariant of the world fails once the time goes back before a touch: not here.
        core.checks = false;
        var s: S.Simulator = .init(gpa, core.runtime, core.world, 5, .{});
        defer s.deinit();
        // A rejected message leaves the view as it is at the time of its step: the simulator
        // compares the view with itself at that time.
        try expect(try s.run(300) == null);
        at.* = try timesOf(&s);
        // The runtime's time is that of the last step.
        try expectEqual(at.*[at.len - 1], s.now());
    }
    defer for (times) |at| gpa.free(at);
    try std.testing.expectEqualSlices(i64, times[0], times[1]);
    const at = times[0];
    try expect(at.len > 100);
    try expect(at[0] >= 978_307_200_000 and at[0] <= 2_208_988_800_000);
    var back: usize = 0;
    var forward: usize = 0;
    for (at[0 .. at.len - 1], at[1..]) |before, after| {
        if (after < before) back += 1;
        if (after > before) forward += 1;
    }
    try expect(back > 0 and forward > back * 4);
}

test "the times leave the other choices of a seed as they are" {
    const first = Clocked.create();
    defer first.destroy();
    first.checks = false;
    var a: S.Simulator = .init(gpa, first.runtime, first.world, 11, .{});
    defer a.deinit();
    try expect(try a.run(200) == null);

    const second = Clocked.create();
    defer second.destroy();
    second.checks = false;
    var b: S.Simulator = .init(gpa, second.runtime, second.world, 11, .{});
    defer b.deinit();
    // Other times, drawn from another generator.
    b.clock = .init(12345);
    try expect(try b.run(200) == null);

    try expectEqual(a.trace.items.len, b.trace.items.len);
    for (a.trace.items, b.trace.items) |x, y| try expectEqualStrings(x, y);
    try expect(a.steps.items[1].at != b.steps.items[1].at);
}

test "a replay runs each step at its recorded time, whatever its seed" {
    const first = Clocked.create();
    defer first.destroy();
    first.checks = false;
    var a: S.Simulator = .init(gpa, first.runtime, first.world, 3, .{});
    defer a.deinit();
    try expect(try a.run(80) == null);
    const recorded = try timesOf(&a);
    defer gpa.free(recorded);

    const second = Clocked.create();
    defer second.destroy();
    second.checks = false;
    var b: S.Simulator = .init(gpa, second.runtime, second.world, 0, .{});
    defer b.deinit();
    try expect(try b.replay(a.steps.items) == null);
    const replayed = try timesOf(&b);
    defer gpa.free(replayed);
    try std.testing.expectEqualSlices(i64, recorded, replayed[0..recorded.len]);
    try expectEqual(.{ first.touched, first.ended, first.ticked }, .{ second.touched, second.ended, second.ticked });
}

test "an invariant reads the time, and a shrunk violation replays at the times it kept" {
    const mk: Clocked.Make = .{};
    const found = (try S.simulate(gpa, &mk, 3, 300)).?;
    try expect(std.mem.startsWith(u8, found.problem, "the time "));
    const steps = found.steps.len;

    const short = try S.shrink(gpa, &mk, found, 400);
    defer short.deinit();
    try expect(short.steps.len < steps);
    try expect(std.mem.startsWith(u8, short.problem, "the time "));
    // Replayed with another seed, the short steps fail at the same times.
    const again = (try S.replay(gpa, &mk, short.steps, 99)).?;
    defer again.deinit();
    try expectEqualStrings(short.problem, again.problem);
}
