//! Each family of the generic invariants of the simulator catches a fault planted in an app core
//! or a world (architecture.md, section 5.1), where the same history with the fault left out
//! keeps every invariant:
//!
//! - a window's: a dialog the app core's state never lets the person leave;
//! - the offer's: an app core whose state changes with no message, as one that reads the world
//!   where it should be told of it, offers what it showed withheld;
//! - the model's dialogs: such a core holds the condition a dialog opens on, and it is not open;
//! - the ground's: such a core takes what a view under a dialog rests on, and the view stays;
//! - a quit's: a world that writes into the event it was handed, while a quit waits;
//! - a decision to quit: the same, while the app decides;
//! - the turns: a world that writes into the calls it was handed.
//!
//! A history is replayed on one thread (`replayHosted`), and the turns' fault is found by
//! sessions, where the world is handed the calls the invariants are then checked on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const main = uim.runtime.main_window;

pub const State = struct { ok: bool = false, due: bool = false, leave: bool = true, kept: bool = true };

/// `go` needs `ok`; `Dialog` is left by `back` where `leave` holds; `Alert` opens where `due`
/// does; `Home` rests on `kept`, and gives way to `Gone`; `work` runs a call that asks for
/// `Work`, which a quit waits for.
pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .ok, .reads = &.{.state(.ok)} },
        .{ .name = .due, .reads = &.{.state(.due)} },
        .{ .name = .leave, .reads = &.{.state(.leave)} },
        .{ .name = .kept, .reads = &.{.state(.kept)} },
    },
    .holds = struct {
        pub fn ok(is: bool) bool {
            return is;
        }
        pub fn due(is: bool) bool {
            return is;
        }
        pub fn leave(is: bool) bool {
            return is;
        }
        pub fn kept(is: bool) bool {
            return is;
        }
    },
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .requires = .{ .holds = .kept, .otherwise = .to(.Gone) },
            .actions = &.{
                .{ .name = .open, .do = .to(.Dialog) },
                .{ .name = .go, .do = .to(.@"Op.Work"), .when = .ok },
                .{ .name = .work, .do = .to(.@"Op.Work") },
            },
        },
        .{ .name = .Gone, .kind = .main, .global = true },
        .{ .name = .Dialog, .kind = .dialog, .actions = &.{.{ .name = .back, .do = .back, .when = .leave }} },
        .{ .name = .Alert, .kind = .dialog, .opens = .{ .when = .due }, .actions = &.{
            .{ .name = .settle, .do = .to(.@"Op.Settle") },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Work", .mode = .concurrent, .then = .stay, .effects = &.{.Work} },
        .{ .name = .@"Op.Settle", .mode = .concurrent, .then = .stay },
    },
    .effects = &.{.{ .name = .Work }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The fault an app core or a world of a test plants, where one does.
const Fault = enum {
    none,
    /// The app core's state never lets `Dialog` be left.
    stuck,
    /// The app core's `ok` changes with the world, which changes from outside and tells the core
    /// nothing.
    offers_unseen,
    /// The same of `due`.
    opens_unseen,
    /// The same of `kept`.
    ground_unseen,
    /// The world writes into the event it was handed: a change from outside bumps the revision
    /// of the window it showed.
    writes_revision,
    /// The same, and it puts the app's actions in the event.
    writes_app_actions,
    /// The world writes into the calls it is handed: each waits for its subject.
    writes_calls,
};

/// The app core, and the world of the simulator, whose effects end as they are asked for.
fn CoreOf(comptime N: type) type {
    return struct {
        const Self = @This();
        const R = uim.Runtime(N);
        const T = uim.sim.Simulation(N);

        fault: Fault,
        ok: bool = false,
        due: bool = false,
        lost: bool = false,
        /// The event the world's check was last handed, which a world that writes into it keeps.
        last: ?*const R.Shown = null,

        pub fn state(c: *const Self, _: Allocator, _: []const R.Running) N.State {
            if (comptime N.State == State)
                return .{ .ok = c.ok, .due = c.due, .leave = c.fault != .stuck, .kept = !c.lost };
            return .{};
        }

        pub fn step(
            _: *Self,
            _: Allocator,
            comptime op: N.Operation,
            _: R.StepCall(op),
            last: ?N.Last(op),
        ) N.Next(op) {
            return stepOf(N, op, last);
        }

        pub fn check(c: *Self, _: *const T.Simulator, shown: *const R.Shown, _: *uim.sim.Problems) !void {
            c.last = shown;
        }

        pub fn disturb(c: *Self, _: Allocator, _: std.Random) !T.Disturbed {
            switch (c.fault) {
                .offers_unseen => c.ok = true,
                .opens_unseen => c.due = true,
                .ground_unseen => c.lost = true,
                .writes_revision => {
                    const shown: *R.Shown = @constCast(c.last.?);
                    @constCast(&shown.windows[0]).revision +%= 1;
                },
                .writes_app_actions => {
                    const shown: *R.Shown = @constCast(c.last.?);
                    shown.app_actions = &.{N.quit_action.?};
                },
                .none, .stuck, .writes_calls => return .unchanged,
            }
            return .changed;
        }

        pub fn calls(c: *Self, held: []const R.InTurn) !void {
            if (c.fault != .writes_calls) return;
            for (@constCast(held)) |*h| h.turn = .waiting;
        }

        const Make = struct {
            fault: Fault,

            pub fn make(mk: *const Make, a: Allocator) !*Made(N, Self) {
                return .create(a, .{ .fault = mk.fault });
            }
        };
    };
}

/// Each call asks for the one effect of its operation, if it has one, and ends with it.
fn stepOf(comptime N: type, comptime op: N.Operation, last: ?N.Last(op)) N.Next(op) {
    const Next = N.Next(op);
    const effect: ?[]const u8 = comptime if (@hasField(Next, "Work"))
        "Work"
    else if (@hasField(Next, "Write")) "Write" else null;
    if (comptime effect == null) return .done;
    const l = last orelse return @unionInit(Next, effect.?, {});
    return switch (l) {
        inline else => |ended| switch (ended) {
            .result => .done,
            .failure => |e| .{ .fail = e },
        },
    };
}

const Core = CoreOf(M);

fn send(action: M.Action) S.HistoryEntry {
    return .{ .message = .{ .input = .{ .send = .{
        .window = main,
        .action = action,
        .payload = .none,
        .revision = null,
    } } } };
}

const start: []const S.HistoryEntry = &.{
    .{ .start = .{ .seed = 0, .world = 0 } },
    .{ .message = .{ .input = .start } },
    .{ .check = .{ .settled = true } },
};
const check: S.HistoryEntry = .{ .check = .{ .settled = true } };
const change: S.HistoryEntry = .{ .change = .{ .seed = 0 } };

/// Replays `history` with the fault planted, which ends at `problem`, and without it, which
/// keeps every invariant.
fn caught(
    comptime N: type,
    fault: Fault,
    history: []const uim.sim.Simulation(N).HistoryEntry,
    problem: []const u8,
) !void {
    const C = CoreOf(N);
    const T = uim.sim.Simulation(N);
    const planted: C.Make = .{ .fault = fault };
    const found = try T.replayHosted(gpa, &planted, history) orelse return error.TestExpectedViolation;
    defer found.deinit();
    try expectEqualStrings(problem, found.problem);
    const sound: C.Make = .{ .fault = .none };
    if (try T.replayHosted(gpa, &sound, history)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
}

test "a window's: a dialog the app core never lets the person leave" {
    const history = start ++ [_]S.HistoryEntry{ send(.open), check };
    try caught(M, .stuck, history, "Dialog cannot be left: no available action goes back, home or to a main view");
}

test "the offer's: an app core whose state changes with no message offers what it showed withheld" {
    const history = start ++ [_]S.HistoryEntry{ change, check };
    try caught(M, .offers_unseen, history, "go is not offered by Home, and no call of its window keeps it out");
}

test "the model's dialogs: such a core holds the condition a dialog opens on, and it is not open" {
    const history = start ++ [_]S.HistoryEntry{ change, check };
    try caught(M, .opens_unseen, history, "Alert is not open, and the condition it opens on holds over Home");
}

test "the ground's: such a core takes what a view under a dialog rests on, and the view stays" {
    const history = start ++ [_]S.HistoryEntry{ send(.open), check, change, check };
    try caught(M, .ground_unseen, history, "Home is open, and its `requires` doesn't hold");
}

test "a quit's: the views of what a quit waits for change in the event a world wrote into" {
    const history = start ++ [_]S.HistoryEntry{ send(.work), check, send(.quit), check, change, check };
    try caught(M, .writes_revision, history, "the views changed while a quit waited");
}

test "the turns: a call the world wrote into waits for a subject it has none of" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const planted: Core.Make = .{ .fault = .writes_calls };
    var found = false;
    for (0..8) |seed| {
        const course = try S.courseScheduled(gpa, &planted, seed, 30);
        defer course.deinit();
        const problem = course.problem orelse continue;
        if (std.mem.indexOf(u8, problem, " waits, but has no subject") == null) {
            std.debug.print("{s}\n", .{problem});
            return error.TestUnexpectedViolation;
        }
        found = true;
    }
    try expect(found);
    const sound: Core.Make = .{ .fault = .none };
    for (0..8) |seed| {
        const course = try S.courseScheduled(gpa, &sound, seed, 30);
        defer course.deinit();
        if (course.problem) |p| {
            std.debug.print("{s}\n", .{p});
            return error.TestUnexpectedViolation;
        }
    }
}

// ---- a decision to quit ----

/// A quit runs `Op.Save` first, which writes and then asks with `Sure`.
pub const deciding: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .app = &.{.{ .name = .quit, .do = .quit }},
    .at_quit = .@"Op.Save",
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .detail, .do = .to(.Detail) }} },
        .{ .name = .Detail, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Sure, .kind = .dialog, .actions = &.{
            .{ .name = .yes, .do = .answer },
            .{ .name = .no, .do = .cancel },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Save", .then = .quit, .cancellable = true, .asks = &.{.Sure}, .effects = &.{.Write} },
    },
    .effects = &.{.{ .name = .Write }},
};

const D = uim.Compiled(deciding);
const DS = uim.sim.Simulation(D);

test "a decision to quit: the app offers actions in the event a world wrote into" {
    const quit: DS.Rt.Input = .{ .send = .{ .window = main, .action = .quit, .payload = .none, .revision = null } };
    const history: []const DS.HistoryEntry = &.{
        .{ .start = .{ .seed = 0, .world = 0 } },
        .{ .message = .{ .input = .start } },
        .{ .check = .{ .settled = true } },
        .{ .message = .{ .input = quit } },
        .{ .check = .{ .settled = true } },
        .{ .change = .{ .seed = 0 } },
        .{ .check = .{ .settled = true } },
    };
    try caught(D, .writes_app_actions, history, "the app offers actions while the app decides to quit");
}
