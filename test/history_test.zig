//! The history of a session through a host, kept in a file as it goes (`Simulation(M).Keep`,
//! architecture.md section 5.1): a session on real threads and a round of an exploration write
//! it a line as each entry is recorded, a later reading (`readKept`) gets back its entries, its
//! turns and what each knew, and `replayHosted` replays them, holding what each message leads to
//! to the check its entry holds.
//!
//! The machine puts, and the world's check holds, where a fault is planted, that the core has
//! seen fewer than three puts: a session that puts three times ends at a violation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;
const Scheduled = uim.sim.Scheduled;

pub const State = struct {};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Shows,
            .actions = &.{
                .{ .name = .put, .do = .to(.@"Op.Put") },
                .{ .name = .open, .do = .to(.Dialog) },
            },
        },
        .{
            .name = .Dialog,
            .kind = .dialog,
            .view_model = Shows,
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
    .operations = &.{.{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} }},
    .effects = &.{.{ .name = .Put, .result = N }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The app core, and the world.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// The world's check holds that the core has seen fewer than `most` puts.
    most: ?i64,
    /// The core shows one more put than it has seen: another app core than a session's.
    skews: bool,
    seen: i64 = 0,
    made: i64 = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Put = {} };
        switch (l.Put) {
            .failure => |err| return .{ .fail = err },
            .result => |result| {
                c.seen = @max(c.seen, result.n);
                return .done;
            },
        }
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
        return .{ .seen = c.seen + @intFromBool(c.skews) };
    }

    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        c.made += 1;
        return .{ .n = c.made };
    }

    pub fn check(c: *Core, _: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if (c.most) |most| if (c.seen >= most) try problems.add("the core has seen {d} puts", .{c.seen});
    }

    const Make = struct {
        most: ?i64 = null,
        skews: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .most = mk.most, .skews = mk.skews };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

const fine: Core.Make = .{};
const planted: Core.Make = .{ .most = 3 };
const skewed: Core.Make = .{ .most = 3, .skews = true };

const fault = "the core has seen ";

/// Prints the numbers the comments of the tests give.
const show = false;

/// A session of `seed` on real threads that keeps its history in `keep`.
fn keeping(maker: *const Core.Make, seed: u64, budget: usize, keep: S.Keep) !?S.HostedViolation {
    var reached: S.PointSet = .{};
    return S.simulateHostedKeeping(gpa, io, maker, seed, budget, .{}, keep, &reached);
}

/// The text of the file `name` of `dir`.
fn readFile(dir: std.Io.Dir, name: []const u8) ![]u8 {
    return dir.readFileAlloc(io, name, gpa, .unlimited);
}

test "a session on real threads keeps its history in a file, which a later reading replays to its violation" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep: S.Keep = .{ .io = io, .dir = tmp.dir };
    const found = try keeping(&planted, 1, 200, keep) orelse
        return error.TestExpectedViolation;
    defer found.deinit();
    try expect(std.mem.startsWith(u8, found.problem, fault));
    try expectEqualStrings("history-1.jsonl", found.kept.?);

    const text = try readFile(tmp.dir, found.kept.?);
    defer gpa.free(text);
    const kept = try S.readKept(gpa, text);
    defer kept.deinit();
    try expect(kept.head.threads);
    try expectEqual(1, kept.head.seed);
    try expectEqualStrings(found.problem, kept.ended.?.problem.?);
    // The file holds the history the violation holds, each message with its answer and check.
    try expect(uim.typed.eql(found.history, kept.history));
    var checked: usize = 0;
    for (kept.history) |entry| if (entry == .message) {
        checked += @intFromBool(entry.message.check != null);
    };
    try expect(checked > 0);
    // And it replays to the same violation.
    const again = try S.replayHosted(gpa, &planted, kept.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem);
}

test "a session that keeps every invariant leaves no file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep: S.Keep = .{ .io = io, .dir = tmp.dir };
    if (try keeping(&fine, 2, 100, keep)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "history-2.jsonl", .{}));
}

test "a round of an exploration keeps its history with what each turn knew, and runs again without it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const budget: S.Budget = .{ .rounds = 200, .messages = 6, .keep = .{ .io = io, .dir = tmp.dir } };
    const explored = try S.exploreScheduled(gpa, io, &planted, &.{4}, budget);
    defer explored.deinit();
    const found = explored.violation orelse return error.TestExpectedViolation;
    const round = found.round.?;
    try expectEqualStrings("history-round-of-4.jsonl", found.kept.?);

    const text = try readFile(tmp.dir, found.kept.?);
    defer gpa.free(text);
    const kept = try S.readKept(gpa, text);
    defer kept.deinit();
    try expect(!kept.head.threads);
    try expectEqual(round.number, kept.head.round.?.number);
    // Its turns, with what each knew, are the round's.
    try expect(uim.typed.eql(round.turns, kept.head.turns));
    try expect(uim.typed.eql(found.history, kept.history));
    // They run the round again, to the same violation, with no exploration.
    const course = try S.courseTurns(gpa, &planted, kept.head.turns, kept.head.budget, kept.head.options);
    defer course.deinit();
    try expectEqualStrings(found.problem, course.problem.?);
    try expect(uim.typed.eql(kept.history, course.history));
    // And its history replays to it.
    const again = try S.replayHosted(gpa, &planted, kept.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem);
}

test "a replay that takes another course than its history holds says at which entry the two part" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep: S.Keep = .{ .io = io, .dir = tmp.dir };
    const found = try keeping(&planted, 3, 200, keep) orelse
        return error.TestExpectedViolation;
    defer found.deinit();
    const text = try readFile(tmp.dir, found.kept.?);
    defer gpa.free(text);
    const kept = try S.readKept(gpa, text);
    defer kept.deinit();
    // An app core that shows otherwise leads its first message otherwise.
    const otherwise = try S.replayHosted(gpa, &skewed, kept.history) orelse return error.TestExpectedViolation;
    defer otherwise.deinit();
    try expect(std.mem.indexOf(u8, otherwise.problem, "replayed, the message of entry 2 led otherwise") != null);
    try expect(std.mem.indexOf(u8, otherwise.problem, "in its event") != null);
}

test "a long session's violation is made shorter by replays, to the messages that make it, and stays one of a file" {
    // The longest of the sessions of 32 seeds on real threads that end at the fault.
    var longest: ?S.HostedViolation = null;
    defer if (longest) |v| v.deinit();
    for (1..33) |seed| {
        const found = try S.simulateHosted(gpa, io, &planted, seed, 400) orelse continue;
        if (longest == null or S.messagesOf(found.history) > S.messagesOf(longest.?.history)) {
            if (longest) |v| v.deinit();
            longest = found;
        } else found.deinit();
    }
    const long = longest orelse return error.TestExpectedViolation;
    const before = S.messagesOf(long.history);
    const shrunk = try S.shrinkHosted(gpa, &planted, &long, .{}) orelse return error.TestExpectedShorter;
    defer shrunk.deinit();
    const after = shrunk.messages();
    if (show) std.debug.print("shrunk: {d} messages to {d}, {d} entries, in {d} replays; came again {d} of {d}\n", .{
        before, after, shrunk.violation.history.len, shrunk.replays, shrunk.came_again, shrunk.measured,
    });
    if (show) std.debug.print("{f}\n", .{shrunk.violation});
    try expect(std.mem.startsWith(u8, shrunk.violation.problem, fault));
    // A replay on one thread comes to it every time.
    try expectEqual(shrunk.measured, shrunk.came_again);
    // The start, three puts and their results: what the fault needs, and few more.
    try expect(before >= 12);
    try expect(after <= 8);
    try expect(S.sameInvariant(long.problem, shrunk.violation.problem));

    // It replays to the same invariant with the checks of its messages held, and written as a
    // kept history and read back, it does so again.
    const again = try S.replayHosted(gpa, &planted, shrunk.violation.history) orelse
        return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(shrunk.violation.problem, again.problem);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const head: S.Head = .{
        .machine = M.digest,
        .seed = shrunk.violation.seed,
        .budget = 400,
        .options = .{},
        .turns = &.{.{ .at = 0, .seed = shrunk.violation.seed }},
        .threads = true,
    };
    try S.writeKept(&out.writer, head, &shrunk.violation);
    const kept = try S.readKept(gpa, out.written());
    defer kept.deinit();
    const from_file = try S.replayHosted(gpa, &planted, kept.history) orelse return error.TestExpectedViolation;
    defer from_file.deinit();
    try expectEqualStrings(shrunk.violation.problem, from_file.problem);
}

test "a round's violation is made shorter: its turns, then its messages" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const budget: S.Budget = .{ .rounds = 200, .messages = 30 };
    const explored = try S.exploreScheduled(gpa, io, &planted, &.{9}, budget);
    defer explored.deinit();
    const found = explored.violation orelse return error.TestExpectedViolation;
    const shrunk = try S.shrinkHosted(gpa, &planted, &found, .{}) orelse return error.TestExpectedShorter;
    defer shrunk.deinit();
    if (show) std.debug.print("a round: {d} messages to {d}, {d} turns\n", .{
        S.messagesOf(found.history), shrunk.messages(), found.round.?.turns.len,
    });
    try expect(shrunk.messages() <= 8);
    try expect(shrunk.messages() <= S.messagesOf(found.history));
    const again = try S.replayHosted(gpa, &planted, shrunk.violation.history) orelse
        return error.TestExpectedViolation;
    defer again.deinit();
    try expect(S.sameInvariant(found.problem, again.problem));
}

test "a violation no replay comes to again is not made shorter" {
    // A history whose fault the replay's app core doesn't have: the whole replays to none.
    const found = try S.simulateHosted(gpa, io, &planted, 1, 400) orelse return error.TestExpectedViolation;
    defer found.deinit();
    try expect(try S.shrinkHosted(gpa, &fine, &found, .{ .measure = 2 }) == null);
}

test "two problems are of the same invariant where their words are, whatever numbers they name" {
    try expect(S.sameInvariant("the core has seen 3 puts", "the core has seen 12 puts"));
    try expect(!S.sameInvariant("the core has seen 3 puts", "the core has seen 3 gets"));
    try expect(!S.sameInvariant("#3 ended", "#3 ended twice"));
}

test "a text cut off in a line reads up to the last whole one, and one of another machine is refused" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const keep: S.Keep = .{ .io = io, .dir = tmp.dir };
    const found = try keeping(&planted, 5, 200, keep) orelse
        return error.TestExpectedViolation;
    defer found.deinit();
    const text = try readFile(tmp.dir, found.kept.?);
    defer gpa.free(text);
    // Cut in the middle of its last line, the end: read as a file an assertion left.
    const cut = text[0 .. text.len - 5];
    const kept = try S.readKept(gpa, cut);
    defer kept.deinit();
    try expect(kept.ended == null);
    try expect(uim.typed.eql(found.history, kept.history));
    try std.testing.expectError(error.NoFirstLine, S.readKept(gpa, ""));
    const other = "{\"head\":{\"machine\":1,\"seed\":1,\"budget\":1,\"options\":{\"hold_chance\":0.4," ++
        "\"swarm\":{\"full\":3,\"messages\":null},\"shell_chance\":0.5,\"replay_log\":true},\"turns\":[]}}\n";
    try std.testing.expectError(error.OtherMachine, S.readKept(gpa, other));
}
