//! Swarm testing (`uim.sim.Swarm`): a machine where one action undoes what another builds up, as
//! a stack's `pop` undoes its `push`, and a view behind a stack `depth` deep. A session that
//! sends both as often reaches it seldom; one that leaves `pop` out reaches it in a few dozen
//! messages. Random sessions reach it within a budget where each session keeps features of its
//! own, and not where every session keeps every feature; an exploration whose rounds leave
//! features out reaches it too. A session that draws its features again as it goes
//! (`Swarm.messages`) starts a push and a pop more often, takes the same course twice, and its history
//! replays to the points it reached.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const sim = uim.sim;
const expect = std.testing.expect;
const gpa = std.testing.allocator;
const io = std.testing.io;

/// How many more pushes than pops open the vault.
const depth = 24;

pub const State = struct { deep: bool = false };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .deep, .reads = &.{.state(.deep)} }},
    .holds = conditions,
    .errors = &.{.{ .name = .any, .do = .stay }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .push, .do = .to(.@"Op.Push") },
            .{ .name = .pop, .do = .to(.@"Op.Pop") },
            .{ .name = .open, .do = .to(.Vault), .when = .deep },
        } },
        .{ .name = .Vault, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .home }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Push", .then = .stay, .effects = &.{.Tick} },
        .{ .name = .@"Op.Pop", .then = .stay, .effects = &.{.Tick} },
    },
    .effects = &.{.{ .name = .Tick }},
};

pub const conditions = struct {
    pub fn deep(value: bool) bool {
        return value;
    }
};

const M = uim.Compiled(machine);
const S = sim.Simulation(M);
const Rt = S.Rt;

/// The app core and the world: a push whose effect ends with a result makes the stack a level
/// deeper, a pop a level shallower. `opened` counts the sessions that showed the vault, and
/// `both` those that started a push and a pop.
const Stack = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    levels: u32 = 0,
    opened: *usize,
    seen: bool = false,
    both: ?*usize = null,
    started: std.EnumSet(M.Operation) = .empty,

    pub fn destroy(s: *Stack) void {
        if (s.both) |both| if (s.started.count() == 2) {
            both.* += 1;
        };
        s.runtime.destroy();
        s.gpa.destroy(s);
    }

    pub fn state(s: *const Stack, _: Allocator, _: []const Rt.Running) State {
        return .{ .deep = s.levels >= depth };
    }

    pub fn step(s: *Stack, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse {
            s.started.insert(op);
            return .{ .Tick = {} };
        };
        switch (l.Tick) {
            .result => {
                s.levels = if (op == .@"Op.Push") s.levels + 1 else s.levels -| 1;
                return .done;
            },
            .failure => |err| return .{ .fail = err },
        }
    }

    pub fn check(s: *Stack, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        if (top.view == .Vault and !s.seen) {
            s.seen = true;
            s.opened.* += 1;
        }
    }

    const Make = struct {
        opened: *usize,
        both: ?*usize = null,

        pub fn make(mk: *const Make, a: Allocator) !*Stack {
            const s = try a.create(Stack);
            s.* = .{ .gpa = a, .runtime = undefined, .world = .of(s), .opened = mk.opened, .both = mk.both };
            s.runtime = Rt.create(a, .of(s));
            return s;
        }
    };
};

/// How many of `sessions` random sessions of `messages` messages show the vault.
fn sessionsOpened(swarm: sim.Swarm, sessions: usize, messages: usize) !usize {
    var opened: usize = 0;
    const mk: Stack.Make = .{ .opened = &opened };
    for (0..sessions) |seed| {
        const course = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = swarm });
        if (course.violation()) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
    }
    return opened;
}

test "random sessions that leave out features of their own reach a view behind a deep stack" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const sessions = 200;
    const messages = 60;
    const without = try sessionsOpened(.off, sessions, messages);
    const with = try sessionsOpened(.{}, sessions, messages);
    if (without != 0 or with == 0) std.debug.print("opened: {d} without, {d} with\n", .{ without, with });
    // Through a host a session spends messages while the executors run its pushes: 1 of the 200
    // reaches the vault.
    try expect(without == 0);
    try expect(with >= 1);
}

test "an exploration whose rounds leave out features of their own reaches a view behind a deep stack" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const vault: S.Point = .{ .view = .Vault };
    var opened: usize = 0;
    const mk: Stack.Make = .{ .opened = &opened };
    // A round goes on from the place of a session that left more pushes than pops, so an
    // exploration reaches the vault in 25 rounds whether its rounds leave features out or not.
    const with = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 200, .messages = 60 });
    defer with.deinit();
    try expect(with.violation == null);
    try expect(with.coverage.has(vault));
    try expect(with.coverage.has(.{ .action = .{ .view = .Home, .action = .open } }));
    try expect(with.coverage.has(.{ .action = .{ .view = .Vault, .action = .close } }));
}

/// How many of `sessions` random sessions of `messages` messages start both a push and a pop.
fn sessionsWithBoth(swarm: sim.Swarm, sessions: usize, messages: usize) !usize {
    var opened: usize = 0;
    var both: usize = 0;
    const mk: Stack.Make = .{ .opened = &opened, .both = &both };
    for (0..sessions) |seed| {
        const course = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = swarm });
        if (course.violation()) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
    }
    return both;
}

test "a session that draws its features again as it goes tries more of them" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const sessions = 100;
    const messages = 200;
    // A session that keeps one set and leaves out push or pop starts it only where a misuse sent
    // while it was not available is taken; one that draws a set every 20 messages keeps each in
    // some set. 95 and 100 of the 100 start both.
    const one_set = try sessionsWithBoth(.{}, sessions, messages);
    const drawn_again = try sessionsWithBoth(.{ .messages = 20 }, sessions, messages);
    if (drawn_again <= one_set) std.debug.print("both: {d} with one set, {d} drawn again\n", .{ one_set, drawn_again });
    try expect(drawn_again > one_set);
}

test "a session that draws its features again takes the same course twice, which its history replays" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var opened: usize = 0;
    const mk: Stack.Make = .{ .opened = &opened };
    const messages = 120;
    var differs = false;
    for (0..8) |seed| {
        // A session draws no set once its budget is sent: the course is that of one set.
        const one = try S.courseScheduledWith(gpa, &mk, seed, messages, .{});
        defer one.deinit();
        const late = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = .{ .messages = messages } });
        defer late.deinit();
        try expect(one.eql(&late));

        const again: sim.Swarm = .{ .messages = 10 };
        const first = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = again });
        defer first.deinit();
        const second = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = again });
        defer second.deinit();
        try expect(first.problem == null);
        try expect(first.eql(&second));
        if (!first.eql(&one)) differs = true;
        var replayed: S.PointSet = .{};
        if (try S.replayHostedCounting(gpa, &mk, first.history, &replayed)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        try expect(replayed.eql(&first.reached));
    }
    // The sets drawn after the first change what the sessions send.
    try expect(differs);
}
