//! A task that runs once more, through a host (`Simulation(M).simulateHosted`, architecture.md
//! section 5.1): a session holds, among its generic invariants, that a start of it is never refused as
//! running, and that after a message that ended a call a start marked, not cancelled, a call of
//! the task began where its condition holds. A machine that keeps it passes; an app core whose
//! state says, once, that the condition doesn't hold as the marked call ends, so that the runtime
//! begins no call, is reported, and its history replays to the same violation.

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
    .tasks = &.{.{ .name = .Scan, .op = .@"Op.Read", .when = .isOpen, .while_running = .once_more }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The app core, and the world of the simulator: each call of `Scan` reads once. With `lies`, the
/// state read first after a call's read ended says the condition doesn't hold: that is where the
/// runtime reads it to begin the call a start marked, and it begins none.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    lies: bool,
    /// The next state read says the condition doesn't hold. The state hook reads a `*const Core`.
    lie: *bool,

    fn create(a: Allocator, lies: bool) !*Core {
        const c = try a.create(Core);
        errdefer a.destroy(c);
        const lie = try a.create(bool);
        lie.* = false;
        c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .lies = lies, .lie = lie };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c.lie);
        c.gpa.destroy(c);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        if (!c.lie.*) return .{ .open = true };
        c.lie.* = false;
        return .{ .open = false };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Read = {} };
        return switch (l) {
            .Read => |ended| switch (ended) {
                .result => {
                    if (c.lies) c.lie.* = true;
                    return .done;
                },
                .failure => |err| .{ .fail = err },
            },
        };
    }

    const Make = struct {
        lies: bool,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            return create(a, mk.lies);
        }
    };
};

const not_run = "Scan was started while it ran, and didn't run once more after its call ended, its condition held";

test "an exploration reports a marked call after which the task didn't run once more" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const lying: Core.Make = .{ .lies = true };
    const found = try S.exploreScheduled(gpa, io, &lying, &.{1}, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expectEqualStrings(not_run, v.problem);
}

test "a session through a host holds that a task runs once more" {
    const fine: Core.Make = .{ .lies = false };
    for (0..16) |seed| if (try S.simulateHosted(gpa, io, &fine, seed, 100)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}

test "a session through a host reports a marked call after which the task didn't run once more" {
    const lying: Core.Make = .{ .lies = true };
    const found = for (0..64) |seed| {
        if (try S.simulateHosted(gpa, io, &lying, seed, 100)) |v| break v;
    } else return error.TestExpectedViolation;
    defer found.deinit();
    try expectEqualStrings(not_run, found.problem);
    // The history replays to the same violation.
    const again = try S.replayHosted(gpa, &lying, found.history) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(found.problem, again.problem);
    try expectEqual(found.history.len, again.history.len);
}
