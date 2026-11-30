//! A session of the simulator ends with a question open. The machine has no action
//! that quits, so a session whose budget is sent ends once the runtime holds no call; a call that
//! asks holds on until its question ends. Every `Work` ends with a question, in two windows, so
//! most sessions send their budget while one is open, or two are. The session dismisses each
//! with the action of its view that cancels it, as a person who is done does, and ends.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const gpa = std.testing.allocator;

/// What `Work` ends with: the question asked of the person.
pub const Done = struct { question: ?[]const u8 = null };
/// The params of the dialog: the question.
pub const Question = struct { text: []const u8 };
pub const State = struct {};
/// The payload of `withdraw`: why the question is withdrawn.
pub const Reason = struct { why: []const u8 };

pub const machine: uim.Machine = .{
    .start = .open(.Main),
    .state = State,
    .windows = &.{
        .{ .name = .Main, .start = .to(.Home) },
        .{ .name = .Side, .start = .to(.Away) },
    },
    // No action quits: the session ends once no call is left.
    .app = &.{.{ .name = .side, .do = .open(.Side) }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .fetch, .do = .to(.@"Op.Fetch") }} },
        .{ .name = .Away, .kind = .main, .actions = &.{.{ .name = .fetch, .do = .to(.@"Op.Fetch") }} },
        .{
            .name = .Ask,
            .kind = .dialog,
            .params = Question,
            .actions = &.{
                .{ .name = .submit, .do = .answer },
                // A cancel with a reason, which a world may have no value for, before one without.
                .{ .name = .withdraw, .do = .cancel, .payload = Reason },
                .{ .name = .refuse, .do = .cancel },
            },
        },
    },
    .operations = &.{.{
        .name = .@"Op.Fetch",
        .mode = .detached,
        .then = .stay,
        .cancellable = true,
        .effects = &.{ .Work, .Drop },
        .asks = &.{.Ask},
    }},
    .effects = &.{
        .{ .name = .Work, .result = Done },
        .{ .name = .Drop },
    },
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const S = uim.sim.Simulation(M);

/// How the questions ended, across the sessions of a test.
const Seen = struct {
    questions: std.atomic.Value(usize) = .init(0),
    cancels: std.atomic.Value(usize) = .init(0),
};

const Core = struct {
    seen: *Seen,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    /// `Work` asks; an answer ends the call, and a cancel gives up what `Work` left with `Drop`.
    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Work = {} };
        switch (l) {
            .asked => |how| switch (how) {
                .result => return .done,
                .failure => {
                    _ = c.seen.cancels.fetchAdd(1, .monotonic);
                    return .{ .Drop = {} };
                },
            },
            .Work => |how| switch (how) {
                .failure => |e| return .{ .fail = e },
                .result => |done| {
                    const text = done.question orelse return .done;
                    if (call.task != null or call.window == null or call.stopping)
                        return .{ .fail = .{ .name = .Internal, .cause = "no question can be asked here" } };
                    _ = c.seen.questions.fetchAdd(1, .monotonic);
                    return .{ .ask = .{ .Ask = .{ .text = text } } };
                },
            },
            .Drop => |how| switch (how) {
                .failure => |e| return .{ .fail = e },
                .result => return .{ .fail = .{ .name = .Cancelled, .cause = "given up" } },
            },
        }
    }
};

/// The world: `Work` always asks.
const Simulated = struct {
    gpa: Allocator,
    core: Core,
    runtime: *S.Rt,
    world: S.World,
    reasonless: bool,

    pub fn destroy(s: *Simulated) void {
        s.runtime.destroy();
        s.gpa.destroy(s);
    }

    pub fn begin(_: *Simulated, _: u64) !void {}

    pub fn execute(_: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect == .Drop) return {};
        return .{ .question = "Passphrase: " };
    }

    /// Where `reasonless` says, there is no reason to withdraw a question with now.
    pub fn candidates(
        s: *Simulated,
        _: Allocator,
        place: S.Place,
        _: []const u8,
        _: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        if (s.reasonless and place == .payload and place.payload == .withdraw) return .{ .bytes = &.{} };
        return null;
    }

    const Make = struct {
        seen: *Seen,
        reasonless: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Simulated {
            const s = try a.create(Simulated);
            s.* = .{
                .gpa = a,
                .core = .{ .seen = mk.seen },
                .runtime = undefined,
                .world = .of(s),
                .reasonless = mk.reasonless,
            };
            s.runtime = S.Rt.create(a, .of(&s.core));
            return s;
        }
    };
};

test "a session whose budget is sent while questions are open dismisses them, and ends" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var seen: Seen = .{};
    const mk: Simulated.Make = .{ .seen = &seen };
    for (0..64) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 12);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
    }
    try expect(seen.questions.load(.monotonic) > 0);
    try expect(seen.cancels.load(.monotonic) > 0);

    // An exploration and sessions through a host on threads end so too.
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{1}, .{ .rounds = 100, .messages = 12 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for (0..8) |seed| if (try S.simulateHosted(gpa, std.testing.io, &mk, seed, 12)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}

test "a cancel the world has no payload for is passed over for the next, and the session ends" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var seen: Seen = .{};
    const mk: Simulated.Make = .{ .seen = &seen, .reasonless = true };
    for (0..64) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 12);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
    }
    try expect(seen.cancels.load(.monotonic) > 0);
}
