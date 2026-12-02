//! The history of a session through a host, kept in a file as it goes (`Simulation(M).Keep`,
//! architecture.md section 5.1): a session on real threads and a round of an exploration write
//! it a line as each entry is recorded, a later reading (`readKept`) gets back its entries, its
//! turns and what each knew, and `replayHosted` replays them, holding what each message leads to
//! to the check its entry holds.
//!
//! The machine puts, and the world's check holds, where a fault is planted, that the core has
//! seen fewer than three puts: a session that puts three times ends at a violation. It also
//! peeks, a call the fault doesn't need.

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
                .{ .name = .peek, .do = .to(.@"Op.Peek") },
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
    .operations = &.{
        .{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} },
        .{ .name = .@"Op.Peek", .then = .stay, .effects = &.{.Peek} },
    },
    .effects = &.{ .{ .name = .Put, .result = N }, .{ .name = .Peek } },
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
        if (op == .@"Op.Peek") {
            const l = last orelse return .{ .Peek = {} };
            return switch (l.Peek) {
                .failure => |err| .{ .fail = err },
                .result => .done,
            };
        }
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
        if (effect == .Peek) return;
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
    const keep: S.Keep = .{ .io = io, .dir = tmp.dir, .build = "69a82c9d" };
    const found = try keeping(&planted, 3, 200, keep) orelse
        return error.TestExpectedViolation;
    defer found.deinit();
    const text = try readFile(tmp.dir, found.kept.?);
    defer gpa.free(text);
    const kept = try S.readKept(gpa, text);
    defer kept.deinit();
    // The head names the build the session ran on.
    try expectEqualStrings("69a82c9d", kept.head.build.?);
    // An app core that shows otherwise leads its first message otherwise.
    const otherwise = try S.replayHosted(gpa, &skewed, kept.history) orelse return error.TestExpectedViolation;
    defer otherwise.deinit();
    try expect(std.mem.indexOf(u8, otherwise.problem, "replayed, the message of entry 2 led otherwise") != null);
    try expect(std.mem.indexOf(u8, otherwise.problem, "in its event") != null);
    // Replayed from the file on another build, the two part there, and the violation names both builds.
    const later = try kept.replay(gpa, &skewed, "b97f7503") orelse return error.TestExpectedViolation;
    defer later.deinit();
    try expect(std.mem.indexOf(u8, later.problem, "replayed, the message of entry 2 led otherwise") != null);
    try expect(std.mem.endsWith(u8, later.problem, "; recorded on build 69a82c9d, replayed on b97f7503: " ++
        "a change between them may lead the replay otherwise; replay it on 69a82c9d"));
    // On the same build, a replay that parts is a fault.
    const same = try kept.replay(gpa, &skewed, "69a82c9d") orelse return error.TestExpectedViolation;
    defer same.deinit();
    try expect(std.mem.endsWith(u8, same.problem, "; recorded and replayed on build 69a82c9d: the app core or " ++
        "the world decided by something the history does not hold, which is a fault"));
    // And on the core it was recorded on, the history replays to its violation.
    const again = try kept.replay(gpa, &planted, "69a82c9d") orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem);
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

/// The ids of the calls the results of `history` name, in their order.
fn resultIds(a: Allocator, history: []const S.HistoryEntry) ![]u64 {
    var out: std.ArrayList(u64) = .empty;
    for (history) |entry| if (entry == .message) switch (entry.message.input) {
        .resolve => |r| try out.append(a, r.id),
        else => {},
    };
    return out.toOwnedSlice(a);
}

/// The highest id of a call the results of `history` name.
fn callsOf(history: []const S.HistoryEntry) !u64 {
    const ids = try resultIds(gpa, history);
    defer gpa.free(ids);
    return if (ids.len == 0) 0 else std.mem.max(u64, ids);
}

test "a shorter history names each call by the id its replay hands out" {
    if (!Scheduled.supported) return error.SkipZigTest;
    // Every effect is the shell's, so each result is a message that names its call by id: a peek
    // left out before the puts that matter shifts the ids of theirs.
    const options: uim.sim.Options = .{ .shell_chance = 1 };
    var long: ?S.HostedViolation = null;
    defer if (long) |v| v.deinit();
    for (1..33) |seed| {
        const course = try S.courseScheduledWith(gpa, &planted, seed, 400, options);
        const found = course.violation() orelse continue;
        if (long == null or try callsOf(found.history) > try callsOf(long.?.history)) {
            if (long) |v| v.deinit();
            long = found;
        } else found.deinit();
    }
    const found = long orelse return error.TestExpectedViolation;
    // The session made more calls than the three puts the fault needs.
    try expect(try callsOf(found.history) > 3);
    const shrunk = try S.shrinkHosted(gpa, &planted, &found, .{}) orelse return error.TestExpectedShorter;
    defer shrunk.deinit();
    if (show) std.debug.print("ids: {d} messages, calls to #{d}, to {d} messages: {f}\n", .{
        S.messagesOf(found.history),
        try callsOf(found.history),
        shrunk.messages(),
        shrunk.violation,
    });
    // At most the start, three puts and their results, the calls #1 to #3: the peeks went, and
    // the results name the puts by the ids the replay handed out.
    try expect(shrunk.messages() <= 7);
    try expect(try callsOf(shrunk.violation.history) <= 3);
    const again = try S.replayHosted(gpa, &planted, shrunk.violation.history) orelse
        return error.TestExpectedViolation;
    defer again.deinit();
    try expect(S.sameInvariant(found.problem, again.problem));
}

/// The planted fault, and a script that puts once, which an exploration runs first.
const PutFirst = struct {
    pub const scripts = [_]S.Script{.{
        .name = "a put",
        .seed = 5,
        .steps = &.{ .{ .send = .{ .action = .put } }, .settle },
    }};

    pub fn make(_: *const PutFirst, a: Allocator) !*Core {
        return planted.make(a);
    }
};

test "a round that took a script first is made shorter by its turns too" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const put_first: PutFirst = .{};
    // The first violation of a round that goes on from the script's end, with turns of its own.
    for (1..17) |seed| {
        const explored = try S.exploreScheduled(gpa, io, &put_first, &.{seed}, .{ .rounds = 200, .messages = 30 });
        defer explored.deinit();
        const v = explored.violation orelse continue;
        const round = v.round.?;
        if (round.script == null or round.turns.len < 2) continue;
        const shrunk = try S.shrinkHosted(gpa, &put_first, &v, .{}) orelse return error.TestExpectedShorter;
        defer shrunk.deinit();
        if (show) std.debug.print("a script's round: {d} turns, {d} messages to {d}, {d} replays\n", .{
            round.turns.len, S.messagesOf(v.history), shrunk.messages(), shrunk.replays,
        });
        try expect(shrunk.messages() <= 8);
        const again = try S.replayHosted(gpa, &put_first, shrunk.violation.history) orelse
            return error.TestExpectedViolation;
        defer again.deinit();
        try expect(S.sameInvariant(v.problem, again.problem));
        return;
    }
    return error.TestExpectedViolation;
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

// ---- a world that answers by a secret's letters ----

/// What an unlock asks for: a key, which is a secret.
pub const Key = struct { key: uim.Secret = .{ .text = "" } };

/// Whether the door opened.
pub const Opened = struct { open: bool };

pub const lock_machine: uim.Machine = .{
    .start = .to(.Door),
    .state = State,
    .errors = &.{.{ .name = .any, .do = .stay }},
    .views = &.{.{ .name = .Door, .kind = .main, .actions = &.{
        .{ .name = .unlock, .do = .to(.@"Op.Unlock"), .payload = Key },
    } }},
    .operations = &.{.{ .name = .@"Op.Unlock", .then = .stay, .request = Key, .effects = &.{.Unlock} }},
    .effects = &.{.{ .name = .Unlock, .request = Key, .result = Opened }},
};

const LockM = uim.Compiled(lock_machine);
const L = uim.sim.Simulation(LockM);

/// The key that opens the door.
const secret_key = "Qx!9vZ%kW#yP";

/// The app core, and the world, which opens the door where the key's letters are the right ones,
/// and whose check holds that it opened fewer than two times.
const Lock = struct {
    gpa: Allocator,
    runtime: *L.Rt,
    world: L.World,
    opened: u32 = 0,

    pub fn destroy(c: *Lock) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Lock, _: Allocator, _: []const L.Rt.Running) State {
        return .{};
    }

    pub fn prepare(_: *const Lock, _: Allocator, comptime op: LockM.Operation, call: L.Rt.Call(op)) L.Rt.Prepared(op) {
        var key: Key = .{};
        uim.typed.merge(&key, call.action);
        return .{ .request = key };
    }

    pub fn step(
        _: *Lock,
        _: Allocator,
        comptime op: LockM.Operation,
        call: L.Rt.StepCall(op),
        last: ?LockM.Last(op),
    ) LockM.Next(op) {
        const l = last orelse return .{ .Unlock = call.request };
        return switch (l.Unlock) {
            .failure => |err| .{ .fail = err },
            .result => .done,
        };
    }

    pub fn execute(c: *Lock, _: Allocator, comptime effect: LockM.Effect, job: *L.Job) !LockM.ResultOf(effect) {
        const open = std.mem.eql(u8, job.request.effect.?.Unlock.key.text, secret_key);
        c.opened += @intFromBool(open);
        return .{ .open = open };
    }

    pub fn candidates(
        _: *Lock,
        _: Allocator,
        _: L.Place,
        field: []const u8,
        _: ?*const L.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        if (!std.mem.eql(u8, field, "key")) return null;
        return .{ .bytes = &.{secret_key} };
    }

    pub fn check(c: *Lock, _: *const L.Simulator, _: *const L.Rt.Shown, problems: *uim.sim.Problems) !void {
        if (c.opened >= 2) try problems.add("the door opened {d} times", .{c.opened});
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Lock {
            const c = try a.create(Lock);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
            c.runtime = L.Rt.create(a, .of(c));
            return c;
        }
    };
};

test "a replay from a file, which holds no secret, says so where the world answered by one" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const mk: Lock.Make = .{};
    const course = try L.courseScheduled(gpa, &mk, 1, 40);
    const v = course.violation() orelse return error.TestExpectedViolation;
    defer v.deinit();
    try expectEqualStrings("the door opened 2 times", v.problem);
    // From memory, the world is handed the key and opens again.
    const again = try L.replayHosted(gpa, &mk, v.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(v.problem, again.problem);
    // The file holds "•" for the key, and the world does not open: the replay says why.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const head: L.Head = .{
        .machine = LockM.digest,
        .seed = v.seed,
        .budget = 40,
        .options = .{},
        .turns = &.{.{ .at = 0, .seed = v.seed }},
    };
    try L.writeKept(&out.writer, head, &v);
    try expect(std.mem.indexOf(u8, out.written(), secret_key) == null);
    // A head without the member `build`, as one written before a head named its build, names none.
    const without_build = try std.mem.replaceOwned(u8, gpa, out.written(), "\"build\":null,", "");
    defer gpa.free(without_build);
    try expect(without_build.len < out.written().len);
    const kept = try L.readKept(gpa, without_build);
    defer kept.deinit();
    try expectEqual(null, kept.head.build);
    try expect(kept.hides != null);
    const from_file = try kept.replay(gpa, &mk, "b97f7503") orelse return error.TestExpectedViolation;
    defer from_file.deinit();
    try expect(std.mem.indexOf(u8, from_file.problem, "ended otherwise; the history was read from a file") != null);
    try expect(std.mem.endsWith(u8, from_file.problem, "; the history names no build it was recorded on: " ++
        "a change of the code since, or a fault"));
}
