//! Directed rounds of an exploration (`Budget.directed`, `Known.directed`): where no action in view
//! is one the session prefers, a directed turn sends the action that leads nearer, in the machine's
//! graph of views, to a view where something is not reached yet, and fails an effect with the error
//! whose route leads there.
//!
//! The machine: `fire` in the view `Target` needs `armed`, which opening `Armed` sets and opening
//! `Reset` clears. `Target` is four main views from `Home`, and each view on the way offers five
//! actions that open `Reset`, one that goes on and one that goes home. The last step on is a call
//! whose effect `Gate` ends in `Reset` where it succeeds and in `Target` where it fails with
//! `Gate.Busy`. A round from the place where `armed` first held comes to `Target` still armed by
//! chance once in many thousand tries; a directed one goes there straight. Seeds 1 to 8 reach
//! every point in 1342829 messages at random, and in 65894 with one round in two directed; in
//! 20000 messages each, 2 of them fire at random and all 8 with directed rounds.
//!
//! `show` prints what each exploration reached.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const gpa = std.testing.allocator;
const io = std.testing.io;
const Scheduled = uim.sim.Scheduled;

/// Prints what each exploration reached.
const show = false;

pub const State = struct { armed: bool };

pub const conditions = struct {
    pub fn armed(x: bool) bool {
        return x;
    }
};

const Action = uim.def.Action;

const distractions = [_]Action{
    .{ .name = .r1, .do = .to(.Reset) },
    .{ .name = .r2, .do = .to(.Reset) },
    .{ .name = .r3, .do = .to(.Reset) },
    .{ .name = .r4, .do = .to(.Reset) },
    .{ .name = .r5, .do = .to(.Reset) },
    .{ .name = .home, .do = .to(.Home) },
};

/// A main view on the way to `Target`, whose `next` goes on as `next` says.
fn onTheWay(comptime name: uim.def.Name, comptime next: uim.def.Target) uim.def.View {
    const go: Action = .{ .name = .next, .do = next };
    return .{ .name = name, .kind = .main, .actions = &(distractions ++ .{go}) };
}

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .armed, .reads = &.{.state(.armed)} }},
    .holds = conditions,
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .actions = &(distractions[0..5].* ++ [_]Action{
                .{ .name = .arm, .do = .to(.Armed) },
                .{ .name = .next, .do = .to(.A1) },
            }),
        },
        .{ .name = .Armed, .kind = .main, .actions = &.{.{ .name = .home, .do = .to(.Home) }} },
        onTheWay(.A1, .to(.A2)),
        onTheWay(.A2, .to(.A3)),
        onTheWay(.A3, .to(.@"Op.Pass")),
        .{
            .name = .Target,
            .kind = .main,
            .actions = &(distractions ++ [_]Action{.{ .name = .fire, .do = .to(.Fired), .when = .armed }}),
        },
        .{ .name = .Fired, .kind = .main, .actions = &.{.{ .name = .home, .do = .to(.Home) }} },
        .{ .name = .Reset, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    .operations = &.{.{
        .name = .@"Op.Pass",
        .then = .to(.Reset),
        .errors = &.{.{ .name = .@"Gate.Busy", .do = .to(.Target) }},
        .effects = &.{.Gate},
    }},
    .effects = &.{.{ .name = .Gate }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    armed: bool = false,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .armed = c.armed };
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        switch (view) {
            .Armed => c.armed = true,
            .Reset => c.armed = false,
            else => {},
        }
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Gate = {} };
        return switch (l.Gate) {
            .result => .done,
            .failure => |e| .{ .fail = e },
        };
    }

    const Make = struct {
        /// The world never changes from outside, no call goes on after `Gate`, and no error
        /// falls back to the machine's route: an exploration ends once it reached the rest.
        pub const never = [_]S.Point{ .changed, .{ .stale = .Gate }, .{ .machine_error = null } };

        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

const fired: S.Point = .{ .action = .{ .view = .Target, .action = .fire } };

/// Explores with `seed` until it reached every point, or chose `messages` messages, one round in
/// `directed` directed, or none for 0: the messages it chose, null where it missed `fire`.
fn fires(seed: u64, directed: usize, messages: usize) !?usize {
    const maker: Core.Make = .{};
    const budget: S.Budget = .{
        .rounds = 100_000,
        .messages = 30,
        .total_messages = messages,
        .directed = directed,
    };
    const explored = try S.exploreScheduled(gpa, io, &maker, &.{seed}, budget);
    defer explored.deinit();
    if (explored.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    var reached: S.PointSet = .{};
    for (explored.coverage.reached) |r| reached.put(r.point);
    const e = explored.coverage.explorations[0];
    say("seed {d}, one round in {d} directed: {d} points in {d} rounds, {d} messages\n", .{
        seed,
        directed,
        reached.count(),
        e.rounds,
        e.messages,
    });
    return if (reached.has(fired)) e.messages else null;
}

fn say(comptime fmt: []const u8, args: anytype) void {
    if (show) std.debug.print(fmt, args);
}

test "directed rounds reach every point in a budget in which random rounds miss `fire`" {
    if (!Scheduled.supported) return error.SkipZigTest;
    var random: usize = 0;
    var directed: usize = 0;
    for (1..9) |seed| {
        random += @intFromBool(try fires(seed, 0, 20_000) != null);
        directed += @intFromBool(try fires(seed, 2, 20_000) != null);
    }
    say("fire, in 8 seeds of 20000 messages: {d} at random, {d} with one round in two directed\n", .{
        random,
        directed,
    });
    try expect(directed == 8);
    try expect(random < directed);
}
