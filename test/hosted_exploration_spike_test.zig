//! The spike of ADR 0243 (the simulation runs through the host alone): what an exploration of
//! sessions through the host on the scheduler relies on, tried on the machine and the world of
//! hosted_test.zig before anything of the exploration is moved.
//!
//! 1. A prefix is a seed and a number of messages. The place it names is where the session comes
//!    to choose its next message with that many chosen (`Spike.at`): from there the session's
//!    generator, its features and the scheduler's generator are another seed's (`Spike.then`).
//! 2. The points of a session through the host: what the runtime's probe tells in a session and
//!    in the replay of its history, and which kinds of point a batch of sessions reaches beside
//!    an exploration on one thread.
//! 3. A violation shortened: by dropping entries of its history and replaying it, and by leaving
//!    choices of its session out and running it again on the scheduler.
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

pub const State = struct {};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// What a call that writes acts on.
pub const Folder = struct { path: []const u8 };

/// Something changed outside.
pub const Changed = struct {};

/// The interval is due.
pub const Pulse = struct {};

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

/// The machine of hosted_test.zig.
pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .other_errors = &.{.Sometimes},
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .notifications = &.{
        .{ .name = .changed, .type = Changed },
        .{ .name = .pulse, .type = Pulse },
    },
    .sources = &.{.{ .name = .Pulse, .posts = &.{.pulse}, .request = uim.Every }},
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
                .{ .name = .open, .do = .to(.Dialog) },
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
        // A put the world counts, while the machine waits.
        .{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} },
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
    },
    .effects = &.{ .{ .name = .Put, .result = N }, .{ .name = .Write }, .{ .name = .Read } },
    .tasks = &.{.{ .name = .Look, .op = .@"Op.Load" }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Kind = std.meta.Tag(S.Point);
const kinds = std.enums.values(Kind);

/// The app core and the world of hosted_test.zig.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The world's check holds the puts the core has seen to those the world made after every
    /// message, not only once nothing is in flight: wrong while a put the world made waits for
    /// its result to be handled.
    planted: bool,
    /// The app core: how many puts it has seen, the most a result said.
    seen: i64 = 0,
    /// The world: how many puts it made.
    made: i64 = 0,
    /// The world: how many calls it was handed last.
    handed: usize = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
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
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime M.ViewModelOf(view) == void) return {};
        return .{ .seen = c.seen };
    }

    pub fn onExternal(_: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {}

    /// A put counts; the others do nothing. It reads nothing of the call.
    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect != .Put) return {};
        c.made += 1;
        return .{ .n = c.made };
    }

    pub fn disturb(_: *Core, _: Allocator, random: std.Random) !S.Disturbed {
        return if (random.boolean()) .{ .notified = .{ .changed = .{} } } else .unchanged;
    }

    pub fn calls(c: *Core, held: []const Rt.InTurn) !void {
        c.handed = held.len;
    }

    pub fn check(c: *Core, sim: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if ((c.planted or sim.quiet()) and c.seen != c.made)
            try problems.add("the core has seen {d} puts, and the world made {d}", .{ c.seen, c.made });
        // A session through the host is handed the calls at each event.
        if (!sim.hosted) return;
        const held = c.runtime.calls(problems.arena).len;
        if (c.handed != held) try problems.add("the world was handed {d} calls, and the runtime holds {d}", .{
            c.handed,
            held,
        });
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

const fault = "the core has seen ";

fn isFault(problem: ?[]const u8) bool {
    return if (problem) |p| std.mem.startsWith(u8, p, fault) else false;
}

// ---- 1. a prefix is a seed and a number of messages ----

test "a session of a seed, continued at a number of messages with another seed, takes the same course twice" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const fine: Core.Make = .{};
    const budget = 150;
    var asked: usize = 0;
    var places: usize = 0;
    var went_on: usize = 0;
    var others: usize = 0;
    for (0..40) |seed| {
        const plain = try S.courseScheduled(gpa, &fine, seed, budget);
        defer plain.deinit();
        try expect(plain.problem == null);
        for ([_]usize{ 3, 20, 60 }) |n| {
            asked += 1;
            // Told the place, a session takes the course it takes untold.
            var place: S.SpikePlace = .{};
            const marked = try S.spikeCourse(gpa, &fine, seed, budget, .{}, .{ .at = n, .place = &place });
            defer marked.deinit();
            try expect(marked.eql(&plain));
            // A session that quit before it chose so many has no such place.
            if (!place.reached) continue;
            places += 1;
            try expect(place.history <= plain.history.len);

            var continued: [2]S.Course = undefined;
            var made: usize = 0;
            defer for (continued[0..made]) |c| c.deinit();
            for ([_]u64{ 1001 + seed, 2002 + seed }) |then| {
                var first_place: S.SpikePlace = .{};
                const spike: S.Spike = .{ .at = n, .then = then, .place = &first_place };
                const first = try S.spikeCourse(gpa, &fine, seed, budget, .{}, spike);
                continued[made] = first;
                made += 1;
                var again_place: S.SpikePlace = .{};
                var again_spike = spike;
                again_spike.place = &again_place;
                const again = try S.spikeCourse(gpa, &fine, seed, budget, .{}, again_spike);
                defer again.deinit();
                // The same seed, number and seed to go on with: the same course, history by
                // history and task by task, and it keeps the invariants.
                try expect(first.eql(&again));
                try expect(first.problem == null);
                // Up to the place it is the plain session of the seed: its history, and what the
                // scheduler had done, to the task, the change of task and the time.
                try expect(std.meta.eql(place, first_place));
                try expect(std.meta.eql(place, again_place));
                try expect(first.history.len >= place.history);
                try expect(uim.typed.eql(first.history[0..place.history], plain.history[0..place.history]));
                went_on += @intFromBool(!first.eql(&plain));
            }
            // Two seeds to go on with: two courses after the place.
            others += @intFromBool(!continued[0].eql(&continued[1]));
        }
    }
    say("1. places {d} of {d}; went on otherwise than the plain session {d} of {d}; ", .{
        places, asked, went_on, 2 * places,
    });
    say("two seeds, two courses {d} of {d}\n", .{ others, places });
    // 105 of the 120 places are reached, as 15 sessions quit before; 204 of the 210 sessions
    // continued go on otherwise than the plain one, and 103 of the 105 pairs differ: a session
    // near its end has little left to choose.
    try expect(places * 2 > asked);
    try expect(went_on * 10 >= 2 * places * 9);
    try expect(others * 10 >= places * 9);
}

// ---- 2. the points of a session through the host ----

/// How many points of each kind `reached` holds.
fn countKinds(reached: *const [S.points.len]bool) [kinds.len]usize {
    var out: [kinds.len]usize = @splat(0);
    for (S.points, reached) |p, yes| out[@backingInt(std.meta.activeTag(p))] += @intFromBool(yes);
    return out;
}

test "the probe tells the points of a session through the host, and of its history replayed, the same" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const fine: Core.Make = .{};
    const sessions = 64;
    const budget = 100;
    var batch: S.SpikePoints = .{};
    var batch_replayed: S.SpikePoints = .{};
    var probe_points: usize = 0;
    var same_probe: usize = 0;
    var same_told: usize = 0;
    for (0..sessions) |seed| {
        var heard: S.SpikePoints = .{};
        const course = try S.spikeCourse(gpa, &fine, seed, budget, .{}, .{ .points = &heard });
        defer course.deinit();
        try expect(course.problem == null);
        var replayed: S.SpikePoints = .{};
        if (try S.spikeReplay(gpa, &fine, course.history, &replayed, false)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        // The history of a session is one a session could have taken (test 3).
        if (try S.spikeReplay(gpa, &fine, course.history, null, true)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        same_probe += @intFromBool(std.mem.eql(bool, &heard.probe, &replayed.probe));
        same_told += @intFromBool(std.mem.eql(bool, &heard.told, &replayed.told));
        probe_points += std.mem.count(bool, &heard.probe, &.{true});
        for (&batch.probe, &batch.told, heard.probe, heard.told) |*p, *t, hp, ht| {
            p.* = p.* or hp;
            t.* = t.* or ht;
        }
        for (&batch_replayed.probe, &batch_replayed.told, replayed.probe, replayed.told) |*p, *t, hp, ht| {
            p.* = p.* or hp;
            t.* = t.* or ht;
        }
    }
    // What the probe tells in a session, it tells in the replay of its history, session by
    // session; and a session's probe tells points. What the simulator counts beside it differs
    // in 28 of the 64: a session counts the failure it decides for an effect, a replay does not.
    try expectEqual(sessions, same_probe);
    try expect(probe_points > sessions);
    try expect(same_told < sessions);

    // An exploration on one thread with as many messages: 320 rounds of 20.
    const explored = try S.explore(gpa, io, &fine, &.{1}, .{ .rounds = sessions * budget / 20, .messages = 20 });
    defer explored.deinit();
    try expect(explored.violation == null);
    var on_one_thread: [S.points.len]bool = @splat(false);
    for (explored.coverage.reached) |r| {
        for (S.points, 0..) |p, i| if (uim.typed.eql(p, r.point)) {
            on_one_thread[i] = true;
        };
    }
    var all: [S.points.len]bool = @splat(true);
    const of_machine = countKinds(&all);
    const by_exploration = countKinds(&on_one_thread);
    const by_probe = countKinds(&batch.probe);
    const by_session = countKinds(&batch.told);
    const by_replay = countKinds(&batch_replayed.told);
    say("2. the probe told the same in {d} of {d} replays, the simulator counted the same in {d}\n", .{
        same_probe, sessions, same_told,
    });
    say("   {d} rounds explored; points by kind: machine / exploration / sessions (probe) / replays\n", .{
        explored.coverage.rounds,
    });
    for (kinds, 0..) |kind, k| if (of_machine[k] != 0) say("   {t}: {d} / {d} / {d} ({d}) / {d}\n", .{
        kind, of_machine[k], by_exploration[k], by_session[k], by_probe[k], by_replay[k],
    });

    // The kinds of point the exploration reaches and no session through the host does: none of
    // them is the probe's to tell, each is one the simulator counts where it hands the message
    // to the runtime or plays the executor itself. Of the machine's 36 points the exploration
    // reaches 33, the sessions 13: the 3 views and the 3 failures the simulator counts, and the
    // 7 the probe tells (3 calls ended, the machine's error route, the source on and off, a quit
    // that waited). They miss the 10 actions, the 3 effects asked for, their 3 results, the
    // late report (1 of 3 reached on one thread), the task and the 2 notifications.
    const Reach = enum { both, exploration_only, neither };
    var reach: [kinds.len]Reach = @splat(.neither);
    for (&reach, 0..) |*r, k| {
        // A session reaches no point the exploration misses.
        try expect(by_session[k] <= by_exploration[k]);
        if (by_exploration[k] == 0) continue;
        r.* = if (by_session[k] == 0) .exploration_only else .both;
        // What a session reaches of a kind, it reaches all the exploration does, but the
        // failures: it fails an effect only where it decides to, in place of its executor.
        if (r.* == .both and kinds[k] != .failed) try expectEqual(by_exploration[k], by_session[k]);
    }
    const missed = [_]Kind{ .action, .asked, .result, .stale, .task, .notification };
    for (kinds, reach) |kind, r| {
        const expected: Reach = for (missed) |miss| {
            if (miss == kind) break .exploration_only;
        } else r;
        try expectEqual(expected, r);
    }
    for (missed) |kind| try expect(reach[@backingInt(kind)] == .exploration_only);
}

// ---- 3. a violation shortened ----

/// `history` without the entry at `at`.
fn without(history: []const S.HistoryEntry, at: usize) ![]S.HistoryEntry {
    return std.mem.concat(gpa, S.HistoryEntry, &.{ history[0..at], history[at + 1 ..] });
}

const Replayed = enum { same, other, none };

/// What `history` replays to: the fault, another violation, or none. With `fits`, a history no
/// session could have taken is a violation.
fn replays(planted: *const Core.Make, history: []const S.HistoryEntry, fits: bool) !Replayed {
    const found = try S.spikeReplay(gpa, planted, history, null, fits) orelse return .none;
    defer found.deinit();
    return if (isFault(found.problem)) .same else .other;
}

/// `history` with entries dropped one at a time, from the last to the first, while it replays to
/// the fault, until a pass drops none. The caller frees it.
fn shortened(planted: *const Core.Make, history: []const S.HistoryEntry, fits: bool) ![]S.HistoryEntry {
    var best = try gpa.dupe(S.HistoryEntry, history);
    errdefer gpa.free(best);
    var changed = true;
    while (changed) {
        changed = false;
        var at = best.len;
        while (at > 0) {
            at -= 1;
            const candidate = try without(best, at);
            if (try replays(planted, candidate, fits) == .same) {
                gpa.free(best);
                best = candidate;
                changed = true;
            } else gpa.free(candidate);
        }
    }
    return best;
}

test "a history with an entry dropped replays to the fault, to another violation or to none, and never hangs" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const planted: Core.Make = .{ .planted = true };
    const entry_kinds = std.enums.values(std.meta.Tag(S.HistoryEntry));
    var dropped: [entry_kinds.len][3]usize = @splat(@splat(0));
    var other_kinds: std.StringArrayHashMapUnmanaged(usize) = .empty;
    defer {
        for (other_kinds.keys()) |key| gpa.free(key);
        other_kinds.deinit(gpa);
    }
    var found: usize = 0;
    var long: usize = 0;
    var short: usize = 0;
    var short_fitting: usize = 0;
    var fitting: [3]usize = @splat(0);
    for (0..24) |seed| {
        const violation = try S.simulateScheduled(gpa, &planted, seed, 60) orelse continue;
        defer violation.deinit();
        try expect(isFault(violation.problem));
        found += 1;
        const history = violation.history;
        long += history.len;
        // Whole, it is a history a session could have taken.
        try expectEqual(Replayed.same, try replays(&planted, history, true));

        // Each entry dropped by itself.
        for (history, 0..) |entry, at| {
            const candidate = try without(history, at);
            defer gpa.free(candidate);
            const kind = @backingInt(std.meta.activeTag(entry));
            const replayed = try S.replayHosted(gpa, &planted, candidate);
            defer if (replayed) |v| v.deinit();
            const what: Replayed = if (replayed) |v| (if (isFault(v.problem)) .same else .other) else .none;
            dropped[kind][@backingInt(what)] += 1;
            if (what == .other) {
                // The kind of the other violation: its words up to the first digit.
                const problem = replayed.?.problem;
                const end = std.mem.indexOfAny(u8, problem, "0123456789#") orelse problem.len;
                const got = try other_kinds.getOrPut(gpa, problem[0..end]);
                if (!got.found_existing) {
                    got.key_ptr.* = try gpa.dupe(u8, problem[0..end]);
                    got.value_ptr.* = 0;
                }
                got.value_ptr.* += 1;
            }
            // Held to what a session could have taken.
            fitting[@backingInt(try replays(&planted, candidate, true))] += 1;
        }

        // Shortened as it replays, and held to what a session could have taken.
        const best = try shortened(&planted, history, false);
        defer gpa.free(best);
        short += best.len;
        const best_fitting = try shortened(&planted, history, true);
        defer gpa.free(best_fitting);
        short_fitting += best_fitting.len;
        try expectEqual(Replayed.same, try replays(&planted, best, false));
        try expectEqual(Replayed.same, try replays(&planted, best_fitting, true));
        // What replays to the fault with entries dropped is not a history of a session: an
        // executor runs an effect no call asked for.
        try expectEqual(Replayed.other, try replays(&planted, best, true));
        if (found == 1) {
            say("3a. seed {d}, {d} entries, shortened as it replays:\n", .{ seed, history.len });
            for (best) |entry| say("     {f}\n", .{entry});
            say("   held to what a session could have taken:\n", .{});
            for (best_fitting) |entry| say("     {f}\n", .{entry});
        }
    }
    try expect(found >= 8);
    say("3a. {d} violations; entries dropped one by one, by kind: the fault / another violation / none\n", .{found});
    var same: usize = 0;
    var other: usize = 0;
    var none: usize = 0;
    for (entry_kinds, dropped) |kind, d| {
        say("   {t}: {d} / {d} / {d}\n", .{ kind, d[0], d[1], d[2] });
        same += d[0];
        other += d[1];
        none += d[2];
    }
    var it = other_kinds.iterator();
    while (it.next()) |e| say("   another violation, {d} times: {s}\n", .{ e.value_ptr.*, e.key_ptr.* });
    say("   held to what a session could have taken: {d} / {d} / {d}\n", .{ fitting[0], fitting[1], fitting[2] });
    say("   histories of {d} entries in all shortened to {d}, held to a session's to {d}\n", .{
        long, short, short_fitting,
    });
    // The 17 violations of 24 seeds have 729 entries. 525 can be dropped by themselves, 169
    // drops end in another violation, which says that the history no longer fits, and 35 in
    // none: the `execute` of the put and the last check of each, and one message. No replay
    // hangs or ends the test: a replay is a loop over the entries, and the runtime refuses what
    // does not fit it.
    try expect(same * 2 > long);
    try expect(other != 0);
    try expect(none != 0);
    // Held to what a session could have taken, 430 drops replay to the fault and 265 are refused.
    try expect(fitting[0] < same);
    // As it replays, a history is shortened to 3 entries, the start, the `execute` of a put no
    // call asked for and a check: 51 for 17 violations. Held to what a session could have
    // taken it is shortened to 202, 12 a violation, of 43: an entry names a call by its id and a
    // message its revision, so a message before the fault that made a call or changed a view
    // stays.
    try expectEqual(3 * found, short);
    try expect(short < short_fitting);
    try expect(short_fitting * 2 < long);
}

test "a session with a choice left out is run again on the scheduler, and finds the fault or not" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const planted: Core.Make = .{ .planted = true };
    const budget = 60;
    const Apart = @FieldType(S.Spike, "apart");
    for ([_]Apart{ .choices, .choices_and_scheduler }) |apart| {
        var found: usize = 0;
        var choices: usize = 0;
        var same: usize = 0;
        var kept: usize = 0;
        var long: usize = 0;
        var short: usize = 0;
        var runs: usize = 0;
        for (0..24) |seed| {
            var chosen: usize = 0;
            const whole: S.Spike = .{ .apart = apart, .chosen = &chosen };
            const first = try S.spikeCourse(gpa, &planted, seed, budget, .{}, whole);
            defer first.deinit();
            if (!isFault(first.problem)) continue;
            // The choices drawn apart, the seed still gives the course.
            const again = try S.spikeCourse(gpa, &planted, seed, budget, .{}, whole);
            defer again.deinit();
            try expect(first.eql(&again));
            found += 1;
            choices += chosen;
            long += first.history.len;

            // The session ends at the fault: with as many choices as it made for its budget, it
            // finds it again.
            const capped = try S.spikeCourse(gpa, &planted, seed, chosen, .{}, .{ .apart = apart });
            defer capped.deinit();
            try expect(first.eql(&capped));

            // Each choice left out by itself.
            var left_out: [budget]bool = @splat(false);
            for (0..chosen) |k| {
                left_out[k] = true;
                defer left_out[k] = false;
                const course = try S.spikeCourse(gpa, &planted, seed, chosen, .{}, .{
                    .apart = apart,
                    .left_out = &left_out,
                });
                defer course.deinit();
                same += @intFromBool(isFault(course.problem));
            }

            // Choices left out one at a time, from the last to the first, while the session
            // finds the fault, until a pass leaves none out.
            var last = first.history.len;
            var changed = true;
            while (changed) {
                changed = false;
                var k = chosen;
                while (k > 0) {
                    k -= 1;
                    if (left_out[k]) continue;
                    left_out[k] = true;
                    runs += 1;
                    const course = try S.spikeCourse(gpa, &planted, seed, chosen, .{}, .{
                        .apart = apart,
                        .left_out = &left_out,
                    });
                    defer course.deinit();
                    if (isFault(course.problem)) {
                        last = course.history.len;
                        changed = true;
                    } else left_out[k] = false;
                }
            }
            kept += chosen - std.mem.count(bool, left_out[0..chosen], &.{true});
            short += last;
        }
        say("3b. {t}: {d} violations of {d} choices; one left out still finds the fault {d} times;\n", .{
            apart, found, choices, same,
        });
        say("   shortened to {d} choices in {d} runs, histories of {d} entries in all to {d}\n", .{
            kept, runs, long, short,
        });
        try expect(found >= 8);
        // A choice left out changes the order of the tasks after it, and the fault shows only in
        // some orders: the session still finds it for 116 of the 155 choices of 14 violations of
        // 24 seeds, and for 102 of 132 of 14 where the scheduler's generator is set anew at each
        // choice too.
        try expect(same * 2 > choices and same < choices);
        // The choices are shortened to 32 of 155, in 223 runs, and to 28 of 132, in 187: two a
        // violation, whose sessions have histories of 13 entries, of 43 to 49.
        try expect(kept * 2 < choices);
        try expect(short * 2 < long);
    }
}
