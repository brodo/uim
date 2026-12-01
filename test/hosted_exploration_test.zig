//! The exploration of sessions through a host on a scheduler (`Simulation(M).exploreScheduled`,
//! architecture.md section 5.1): a round is a session of turns (`uim.sim.Turn`, `courseTurns`),
//! each a seed from a place on, and goes on from the place where an earlier session reached
//! something new (`uim.sim.Prefix`).
//!
//! The machine is that of hosted_points_test.zig, which has a point of every kind but those of
//! the windows, of a form and of a source of many runs, and its fault: the world's check holds
//! the puts the core has seen to those the world made after every message.
//!
//! `show` prints the numbers the comments of the tests give.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectError = std.testing.expectError;
const expectEqualStrings = std.testing.expectEqualStrings;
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

/// The machine of hosted_points_test.zig.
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
        .{
            .name = .@"Op.Put",
            .then = .stay,
            .errors = &.{.{ .name = .Sometimes, .do = .stay }},
            .effects = &.{.Put},
        },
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
const Turn = S.Turn;
const Kind = std.meta.Tag(S.Point);
const kinds = std.enums.values(Kind);

/// The app core, and the world: a put counts, and the core shows how many it has seen; a
/// notification that something changed changes the light.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The world's check holds the puts the core has seen to those the world made after every
    /// message, not only once nothing is in flight: wrong while a put the world made waits for
    /// its result to be handled.
    planted: bool,
    /// The world changes from outside by `drifted`, which every world of the process shares,
    /// and not by the generator it is handed: it draws from elsewhere than its seed.
    drifts: bool = false,
    light: Light = .green,
    seen: i64 = 0,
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

    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect != .Put) return {};
        c.made += 1;
        return .{ .n = c.made };
    }

    pub fn disturb(c: *Core, _: Allocator, random: std.Random) !S.Disturbed {
        if (c.drifts) {
            drifted += 1;
            return if (drifted % 3 == 0) .{ .notified = .{ .changed = .{} } } else .unchanged;
        }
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
        drifts: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .planted = mk.planted, .drifts = mk.drifts };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };

    /// A maker that names the dialog of an error as a view no round can reach, which a session
    /// reaches by an error of any effect.
    const NeverErr = struct {
        pub const never = [_]S.Point{.{ .view = .Err }};

        pub fn make(_: *const NeverErr, a: Allocator) !*Core {
            const plain: Make = .{};
            return plain.make(a);
        }
    };
};

/// How often a world that drifts changed from outside, in every world of the process.
var drifted: u64 = 0;

const fault = "the core has seen ";

fn isFault(problem: ?[]const u8) bool {
    return if (problem) |p| std.mem.startsWith(u8, p, fault) else false;
}

fn unexpected(v: S.HostedViolation) error{TestUnexpectedViolation} {
    std.debug.print("{f}\n", .{v});
    return error.TestUnexpectedViolation;
}

const fine: Core.Make = .{};
const planted: Core.Make = .{ .planted = true };

/// The budget of the explorations of the tests.
const budget: S.Budget = .{ .rounds = 400, .messages = 20 };

/// The points of `coverage`.
fn pointsOf(coverage: anytype) S.PointSet {
    var out: S.PointSet = .{};
    for (coverage.reached) |r| out.put(r.point);
    return out;
}

/// How many points of each kind `reached` holds.
fn countKinds(reached: *const S.PointSet) [kinds.len]usize {
    var out: [kinds.len]usize = @splat(0);
    for (S.points, reached.at) |p, yes| out[@backingInt(std.meta.activeTag(p))] += @intFromBool(yes);
    return out;
}

// ---- what a caller passes wrong ----

test "turns no session can take are refused before a session starts" {
    if (!Scheduled.supported) return error.SkipZigTest;
    try expectError(error.NoTurns, S.courseTurns(gpa, &fine, &.{}, 10, .{}));
    try expectError(error.FirstTurnNotAtZero, S.courseTurns(gpa, &fine, &.{.{ .at = 1, .seed = 1 }}, 10, .{}));
    // The second turn may be at 0 too; a third no later than the second is out of order.
    const second_at_zero = [_]Turn{ .{ .at = 0, .seed = 1 }, .{ .at = 0, .seed = 2 } };
    const course = try S.courseTurns(gpa, &fine, &second_at_zero, 10, .{});
    course.deinit();
    const unordered = [_]Turn{ .{ .at = 0, .seed = 1 }, .{ .at = 5, .seed = 2 }, .{ .at = 5, .seed = 3 } };
    try expectError(error.TurnsOutOfOrder, S.courseTurns(gpa, &fine, &unordered, 10, .{}));
}

test "a script whose seed is not its first turn's is refused" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const script: S.Script = .{ .name = "of seed 7", .seed = 7, .steps = &.{} };
    const turns = [_]Turn{.{ .at = 0, .seed = 8 }};
    try expectError(error.ScriptSeedDiffers, S.courseScriptTurns(gpa, &fine, &script, &turns, 10, .{}));
}

test "a swarm that draws its features again after no message is refused" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const options: uim.sim.Options = .{ .swarm = .{ .messages = 0 } };
    try expectError(error.SwarmMessagesZero, S.courseScheduledWith(gpa, &fine, 1, 10, options));
    const every_zero: S.Budget = .{ .rounds = 1, .messages = 1, .swarm = .{ .messages = 0 } };
    try expectError(error.SwarmMessagesZero, S.exploreScheduled(gpa, io, &fine, &.{1}, every_zero));
}

test "an exploration of no seed, or that replays every 0th round, is refused" {
    if (!Scheduled.supported) return error.SkipZigTest;
    try expectError(error.NoSeeds, S.exploreScheduled(gpa, io, &fine, &.{}, budget));
    const replay_zero: S.Budget = .{ .rounds = 1, .messages = 1, .replay_every = 0 };
    try expectError(error.ReplayEveryZero, S.exploreScheduled(gpa, io, &fine, &.{1}, replay_zero));
}

// ---- turns ----

test "a session of turns takes the same course twice, and two seeds to go on with take two courses" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const messages = 150;
    var asked: usize = 0;
    var others: usize = 0;
    var went_on: usize = 0;
    for (0..40) |seed| {
        const plain = try S.courseScheduled(gpa, &fine, seed, messages);
        defer plain.deinit();
        try expect(plain.problem == null);
        // The session of its first turn alone is the session of its seed.
        const one = try S.courseTurns(gpa, &fine, &.{.{ .at = 0, .seed = seed }}, messages, .{});
        defer one.deinit();
        try expect(one.eql(&plain));
        for ([_]usize{ 3, 20, 60 }) |n| {
            asked += 1;
            var continued: [2]S.Course = undefined;
            var made: usize = 0;
            defer for (continued[0..made]) |c| c.deinit();
            for ([_]u64{ 1001 + seed, 2002 + seed }) |then| {
                const turns = [_]Turn{ .{ .at = 0, .seed = seed }, .{ .at = n, .seed = then } };
                const first = try S.courseTurns(gpa, &fine, &turns, messages, .{});
                continued[made] = first;
                made += 1;
                // The same turns: the same course, history by history and task by task.
                const again = try S.courseTurns(gpa, &fine, &turns, messages, .{});
                defer again.deinit();
                try expect(first.eql(&again));
                try expect(first.problem == null);
                // Up to the place it is the session of the first turn: with the place as its
                // budget, the turn is at its end, and names nothing.
                const short = try S.courseTurns(gpa, &fine, &turns, n, .{});
                defer short.deinit();
                const plain_short = try S.courseScheduled(gpa, &fine, seed, n);
                defer plain_short.deinit();
                try expect(short.eql(&plain_short));
                went_on += @intFromBool(!first.eql(&plain));
            }
            others += @intFromBool(!continued[0].eql(&continued[1]));
        }
    }
    say("turns: went on otherwise than the plain session {d} of {d}; two seeds, two courses {d} of {d}\n", .{
        went_on, 2 * asked, others, asked,
    });
    // 208 of 240 sessions of 40 seeds go on otherwise than the plain one, and 105 of 120 pairs
    // take two courses: a session that quit before it came to the place takes the plain course
    // whatever its turn, and one near its end has little left to choose.
    try expect(went_on * 10 >= 2 * asked * 7);
    try expect(others * 10 >= asked * 7);
}

test "a prefix of a prefix: turns on turns take the course of the turns before, up to their place" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const messages = 120;
    var differ: usize = 0;
    for (0..16) |seed| {
        const one = [_]Turn{ .{ .at = 0, .seed = seed }, .{ .at = 10, .seed = 500 + seed } };
        const two = one ++ [_]Turn{.{ .at = 30, .seed = 900 + seed }};
        // Up to the place of its last turn, the session of two turns is that of one.
        const first = try S.courseTurns(gpa, &fine, &two, 30, .{});
        defer first.deinit();
        const before = try S.courseTurns(gpa, &fine, &one, 30, .{});
        defer before.deinit();
        try expect(first.eql(&before));
        // And from there, its own, the same each time.
        const whole = try S.courseTurns(gpa, &fine, &two, messages, .{});
        defer whole.deinit();
        const again = try S.courseTurns(gpa, &fine, &two, messages, .{});
        defer again.deinit();
        try expect(whole.eql(&again));
        if (whole.problem) |problem| {
            std.debug.print("turns of seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
        const of_one = try S.courseTurns(gpa, &fine, &one, messages, .{});
        defer of_one.deinit();
        differ += @intFromBool(!whole.eql(&of_one));
    }
    try expect(differ >= 12);
}

// ---- the exploration ----

test "each point's prefix, a place of a session of turns, runs again to the point" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const explored = try S.exploreScheduled(gpa, io, &fine, &.{1}, budget);
    defer explored.deinit();
    if (explored.violation) |v| return unexpected(v);
    var deepest: usize = 0;
    for (explored.coverage.reached) |r| {
        deepest = @max(deepest, r.prefix.turns.len);
        // The session of the turns with the place as its budget reaches the point before it ends.
        const course = try S.courseTurns(gpa, &fine, r.prefix.turns, r.prefix.at, .{});
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("{f}, its prefix: {s}\n", .{ r.point, problem });
            return error.TestUnexpectedViolation;
        }
        if (!course.reached.has(r.point)) {
            std.debug.print("{f} is not reached by its prefix, at {d}\n", .{ r.point, r.prefix.at });
            for (course.history) |e| std.debug.print("    {f}\n", .{e});
            return error.TestExpectedPoint;
        }
    }
    say("prefixes: {d} points, the deepest of {d} turns\n", .{ explored.coverage.reached.len, deepest });
    // Rounds go on from prefixes that went on from prefixes.
    try expect(deepest >= 3);
}

test "the exploration reaches every point of the machine a call can reach" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const seeds = [_]u64{ 1, 2 };
    const scheduled = try S.exploreScheduled(gpa, io, &fine, &seeds, budget);
    defer scheduled.deinit();
    if (scheduled.violation) |v| return unexpected(v);

    const through_host = pointsOf(scheduled.coverage);
    say("points by kind: of the machine / reached ({d} rounds)\n", .{scheduled.coverage.rounds});
    var all: S.PointSet = .{};
    for (S.points) |p| all.put(p);
    for (kinds, countKinds(&all), countKinds(&through_host)) |kind, has, hosted| {
        if (has != 0) say("  {t}: {d} / {d}\n", .{ kind, has, hosted });
    }
    for (scheduled.coverage.missed) |p| say("  missed: {f}\n", .{p});
    for (scheduled.coverage.explorations) |e| say("  seed {d}: {d} rounds\n", .{ e.seed, e.rounds });
    // It reaches 42 points of the 44 of the machine, of each of its 21 kinds, in 400 rounds of
    // each seed. It reports late for no put and no read: the app core ends every call at them,
    // which the machine's tables don't say, so no call leaves their step for another.
    try expectEqual(2, scheduled.coverage.missed.len);
    for (scheduled.coverage.missed) |p| try expect(p == .stale);
}

test "a planted fault is found, named by its round, and its turns and its history run again to it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const explored = try S.exploreScheduled(gpa, io, &planted, &.{3}, budget);
    defer explored.deinit();
    const found = explored.violation orelse return error.TestExpectedViolation;
    try expect(isFault(found.problem));
    const round = found.round orelse return error.TestExpectedRound;
    try expectEqual(3, round.seed);
    try expect(round.number >= 1 and round.number <= explored.coverage.rounds);
    try expectEqual(found.seed, round.turns[0].seed);
    say("the fault: round {d}, {d} turns, {d} messages, {d} entries\n", .{
        round.number, round.turns.len, round.messages, found.history.len,
    });
    // Its session, of its turns, takes the same course to it, every time.
    const again = try S.courseTurns(gpa, &planted, round.turns, round.messages, round.options);
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem.?);
    try expect(uim.typed.eql(found.history, again.history));
    // And its history replays to it on one thread.
    const replayed = try S.replayHosted(gpa, &planted, found.history) orelse return error.TestExpectedViolation;
    defer replayed.deinit();
    try expectEqualStrings(found.problem, replayed.problem);
    // It says which call runs it again.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try out.writer.print("{f}", .{found});
    try expect(std.mem.indexOf(u8, out.written(), "courseTurns(gpa, &maker, violation.round.?.turns, ") != null);
}

test "the same seeds and budget reach the same points, with the same prefixes, and end at the same violation" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const a = try S.exploreScheduled(gpa, io, &fine, &.{ 4, 5 }, budget);
    defer a.deinit();
    const b = try S.exploreScheduled(gpa, io, &fine, &.{ 4, 5 }, budget);
    defer b.deinit();
    try expect(a.violation == null and b.violation == null);
    try expectEqual(a.coverage.rounds, b.coverage.rounds);
    try expect(uim.typed.eql(a.coverage.reached, b.coverage.reached));
    try expect(uim.typed.eql(a.coverage.explorations, b.coverage.explorations));

    const c = try S.exploreScheduled(gpa, io, &planted, &.{ 6, 7 }, budget);
    defer c.deinit();
    const d = try S.exploreScheduled(gpa, io, &planted, &.{ 6, 7 }, budget);
    defer d.deinit();
    const vc = c.violation orelse return error.TestExpectedViolation;
    const vd = d.violation orelse return error.TestExpectedViolation;
    try expectEqualStrings(vc.problem, vd.problem);
    try expect(uim.typed.eql(vc.round, vd.round));
    try expect(uim.typed.eql(vc.history, vd.history));
    try expect(uim.typed.eql(c.coverage.reached, d.coverage.reached));
}

test "seeds on threads of their own reach what each reaches alone" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const seeds = [_]u64{ 8, 9, 10 };
    const together = try S.exploreScheduled(gpa, io, &fine, &seeds, budget);
    defer together.deinit();
    try expect(together.violation == null);
    for (seeds, together.coverage.explorations) |seed, e| {
        const alone = try S.exploreScheduled(gpa, io, &fine, &.{seed}, budget);
        defer alone.deinit();
        try expectEqual(seed, e.seed);
        try expectEqual(alone.coverage.rounds, e.rounds);
        try expectEqual(alone.coverage.reached.len, e.reached);
    }
}

test "a round that comes to a place of its prefix by another course is a violation that names the prefix" {
    if (!Scheduled.supported) return error.SkipZigTest;
    // The world changes from outside by a count every world shares: a round that goes on from a
    // prefix replays its messages, and the world answers them otherwise than it did.
    const drifting: Core.Make = .{ .drifts = true };
    const explored = try S.exploreScheduled(gpa, io, &drifting, &.{1}, budget);
    defer explored.deinit();
    const found = explored.violation orelse return error.TestExpectedViolation;
    say("drifting: {s}\n", .{found.problem});
    try expect(std.mem.indexOf(u8, found.problem, "by another course than that session did") != null);
    const round = found.round orelse return error.TestExpectedRound;
    // It went on from a prefix: its turns are the prefix's and one of its own.
    try expect(round.turns.len >= 2);
    try expect(std.mem.indexOf(u8, found.problem, "goes on from the place of") != null);
}

test "a point the maker names as one no round can reach is a violation where a session reaches it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const maker: Core.NeverErr = .{};
    const explored = try S.exploreScheduled(gpa, io, &maker, &.{1}, budget);
    defer explored.deinit();
    const found = explored.violation orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, found.problem, "which the maker names as a point no round can reach") != null);
    // A named point is not missed.
    for (explored.coverage.missed) |p| try expect(!std.meta.eql(p, S.Point{ .view = .Err }));
}
