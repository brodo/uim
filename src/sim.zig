//! Simulation testing for a UI machine.
//!
//! A session through a host (`Session`) runs the machine as an app does: a `Host` runs a
//! `Runtime(M)` on its core thread and the project's `World` as the executor of an effect, and
//! the session chooses its messages in the event callback, with a `Simulator`: user actions with
//! generated payloads, form edits, failures of effects, progress, cancelling, tasks, changes from
//! outside, with a notification or none, what the runs of the sources that are on post, and the
//! end of such a run by itself, with an error a runner could end it with or none. It
//! plays the shell for the effects a coin of its seed leaves without an executor
//! (`Options.shell_chance`): the host hands it each, and it runs the world's `execute` for it, at
//! once or when it chooses, and reports its outcome, its progress and, for a step its call has
//! left, what is late, which the runtime must refuse as stale. An effect it fails or gives up for
//! a cancel leaves in the world what the world says it did; the world says what a run posts, also
//! what an interval posts whose kind carries a time (`uim.Instant`), so the time is the world's.
//! An interval whose kind carries nothing, or that starts a task, posts by itself when the session
//! says it is due. It also sends what a correct shell would not, which the runtime must refuse.
//! After every event it checks invariants:
//!
//! - generic ones that hold for every machine in any order (`Simulator.generic`),
//! - and the project's own, in `World.check`, which may read the live state and compare the core
//!   with the fake world: the view model of every open view, a view under another too.
//!
//! It sends to any window: it chooses a window among those of the last event, or the app, and an
//! action offered there, the action that closes a window among them, and edits and stale
//! revisions per window. The values it sends are made from the machine's types: a payload is a
//! value of the type of its action, the fields of an edit one of the type of its form. A tagged
//! union is a case it chooses, with a value of the case.
//!
//! Each session leaves out features of its own, as swarm testing does (`Swarm`): kinds of message,
//! holding effects in flight, and actions of the machine, each by a fair coin drawn from its seed;
//! one in `Swarm.full` keeps every feature. With `Swarm.messages` it draws another set as it goes.
//!
//! A session counts the points of the machine it reaches (`Point`, `points`, `PointSet`): a view
//! shown, an action a view accepts sent there, where its condition can hold
//! (`M.conditions.canHold`), a case of a route or its `otherwise` taken, where some place takes it
//! (`M.conditions.ways_taken`), an effect asked for, ended either way and, but one that ends its
//! call, reported for after its call left its step, a call of an operation ended, an error route
//! taken, a task started, a notification sent, a change from outside that notified nothing, a
//! form valid, a run of a source turned on and off, a source of many runs on twice, a run that
//! ended by itself, a task that
//! runs once more started while it ran and run once more, an action of a view withheld for a
//! reason its condition can give there, a step that waited for the turn of its effect, per turn,
//! and per kind of window one opened, closed and reopened, a close that waited for calls, and the
//! call of the operation a quit runs first made and a quit withdrawn, and each name of the
//! machine's `sometimes` the app core stated (`uim.Sometimes`). The
//! runtime's `probe` tells it the routes, the error routes with the error each call ended with,
//! the calls that ended, the tasks run once more, the windows and the names stated in each
//! message; what the runtime's recorder is
//! told of each message, and what it led to, tells the rest (`Tally`), but an effect asked for and
//! how it ended, which the session counts as its world runs the effect, and a change from outside
//! that told the core nothing, which only the world makes. A `Counter` listens to a runtime any
//! driver drives, a test that is the shell and the executors as well as a host, and counts the
//! same points with no world, from the messages alone: every point but `changed`.
//!
//! `simulateHosted` runs a session on an `Io` of real threads, in the orders the threads take,
//! where the same seed may take another course. `simulateScheduled` runs it on a `Scheduled` it
//! makes of the seed (scheduled.zig), an `Io` whose tasks all run on the caller's thread in an
//! order the seed gives and whose time is its own: the session gives the scheduler a turn at every
//! event it is handed and around every hook of the world, the same seed takes the same course, and
//! a session in which every task waits ends as a violation that says who waits for what. Either
//! way the session keeps a history, which `replayHosted` replays on one thread to the same
//! violation. A session on a scheduler takes turns (`Turn`, `courseTurns`): from where it comes to
//! choose its next message with a number chosen, its generators are another seed's. It may take
//! the steps of a script first (`Script`, `courseScript`), named by what they are: an action sent,
//! an edit, an effect ended as aimed or with an error, an effect held in flight past the script, a
//! change from outside, a wait until the calls have ended; one it can't take ends it as a
//! violation that names the step.
//!
//! `exploreScheduled` explores with such sessions: a round goes on from the place of a session
//! where it reached something new (`Prefix`), or from the end of a script the maker declares,
//! with a turn of its own, and prefers what no round
//! reached as the round of its turn began (`Turn.known`): an action never sent in its view, or one
//! that leads to a way of a route that no round took, an edit where an action never sent waits for
//! a valid form, an error an effect never ended with, an end of the world's `Aim` no effect of a
//! call of its operation ended as, the answer and the cancel of a question no call of its
//! operation got there, and a report late for a step whose effect none was late for. A point the
//! maker names in its `never` counts as reached, is not missed, and
//! a round that reaches it is a violation. It runs each seed it is given on a thread of its own,
//! and returns the violation of the first seed in the list that found one, named by its round, and
//! a `Coverage` of all of them: the points a seed reached, each with the shortest prefix, how many
//! seeds reached it and the seed of its prefix, and those every seed missed, which
//! `Coverage.writeMissed` writes with why a stale point no call could reach is missed. A violation is not
//! made shorter: its turns run its session again to it, and its history replays to it.
//!
//! A session through a host records the messages of its runtime as a message log holds them
//! (message_log.zig), and once it ended keeping every invariant, it is replayed through that log
//! on a fresh core of its maker (`Options.replay_log`): the first message whose check differs is
//! a violation, which names it and holds its line. So an app core that decides by more of a value
//! than a log keeps of it, as by a secret's letters, is found. An exploration replays each round
//! whose number `Budget.replay_every` divides, every round by default.
//!
//!     const S = uim.sim.Simulation(M); // M = uim.Compiled(machine)
//!     const budget: S.Budget = .{ .rounds = 2000, .messages = 20 };
//!     const found = try S.exploreScheduled(gpa, io, &maker, &.{ 1, 2 }, budget);
//!     defer found.deinit();
//!     var missed: std.Io.Writer.Allocating = .init(gpa);
//!     defer missed.deinit();
//!     try found.coverage.writeMissed(&missed.writer);
//!     std.debug.print("{s}", .{missed.written()});
//!
//!     if (try S.simulateScheduled(gpa, &maker, 7, 400)) |found| {
//!         defer found.deinit();
//!         std.debug.print("{f}\n", .{found});
//!     }

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const m = @import("machine.zig");
const typed = @import("typed.zig");
const rt_mod = @import("runtime.zig");
const compile = @import("compile.zig");
const checks = @import("check.zig");
const host_mod = @import("host.zig");
const Instant = @import("def.zig").Instant;
const Secret = @import("def.zig").Secret;
const message_log = @import("message_log.zig");
const kept_file = @import("kept.zig");
const Always = @import("assertions.zig").Always;

/// The `Io` a session through a host runs on where its seed gives its course
/// (`Simulation(M).simulateScheduled`): see scheduled.zig.
pub const Scheduled = @import("scheduled.zig").Scheduled;

/// The sessions that run now, which a process that ends in one names on the standard error:
/// see sessions.zig.
pub const sessions = @import("sessions.zig");

/// The panic handler for the root file of a program that runs sessions:
/// `pub const panic = uim.sim.panic;` (sessions.zig). A test needs none.
pub const panic = sessions.panic;

/// Errors of the simulator's public functions: it ran out of memory for its
/// own record. A violation is not an error; it is returned. What a caller passed wrong is an
/// `InputError`.
pub const Error = Allocator.Error;

/// What a caller passed that the simulator's public functions refuse, before a session or an
/// exploration starts: each names what is wrong with the input.
pub const InputError = error{
    /// A session was given no turn: its first turn holds its seed (`Turn`, `courseTurns`).
    NoTurns,
    /// The first turn is at a place other than 0.
    FirstTurnNotAtZero,
    /// A turn after the second is at a place no later than the one before it.
    TurnsOutOfOrder,
    /// The script's seed is not that of the first turn (`courseScriptTurns`).
    ScriptSeedDiffers,
    /// `Swarm.messages` is 0: a session draws its features again after at least 1 message.
    SwarmMessagesZero,
    /// `Budget.replay_every` is 0: it divides the number of a round.
    ReplayEveryZero,
    /// An exploration was given no seed (`exploreScheduled`).
    NoSeeds,
};

const Err = Error || error{Violation};
const GenError = Err || error{NoValue};

/// A message a correct shell would not send.
pub const Misuse = enum {
    /// An action of the view that is not available now.
    unavailable,
    /// An available action, sent for an older revision.
    stale,
    /// An available action with a payload of another type than its own.
    payload,
};

/// What the simulator reports for a step a call has left, as a shell that
/// resolves twice, or whose progress comes late, does.
pub const Late = enum {
    /// The outcome the effect ended with, again: its result or its failure.
    outcome,
    /// A failure, with the error `Internal`.
    failure,
    /// A progress report, of the effect's progress type.
    progress,
};

/// The problems a check found.
pub const Problems = struct {
    arena: Allocator,
    list: std.ArrayList([]const u8) = .empty,

    pub fn add(p: *Problems, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try p.list.append(p.arena, try p.arena.print(fmt, args));
    }
};

/// The values a user could pick for a field, of the field's type.
pub const Candidates = union(enum) {
    bytes: []const []const u8,
    int: []const i64,
};

pub const Options = struct {
    /// How likely an effect of the shell's, in a session that holds effects in flight
    /// (`Swarm`), stays in flight instead of being answered at once. In an exploration, as likely
    /// as one is answered at once, the session chooses nothing at an event where a call waits for
    /// an executor.
    hold_chance: f64 = 0.4,
    /// The features each session leaves out (`Swarm`).
    swarm: Swarm = .{},
    /// How likely a session through a host plays the shell for an effect: its host then has no
    /// executor of the effect and hands it to the session, which answers it as a shell does.
    shell_chance: f64 = 0.5,
    /// Is a session that kept every invariant replayed through its message log? The session
    /// records each message its runtime receives as a log holds it (`MessageLog`), and, once it
    /// ended, a fresh core of its maker is handed the lines of the log, with no world, no executor
    /// and no source: where the check of a message differs, the session ends as a violation that
    /// names the message and holds its line. So an app core that decides by more of a value
    /// than its `logged` keeps, as by a secret's letters, is found.
    replay_log: bool = true,
    /// How many messages more the runtime may receive once a session sent its budget, until it
    /// finishes: past them, the session ends as a violation that names each call the runtime
    /// holds, its operation, its step and what it waits for, as a call that asks for one effect
    /// after another without end never lets the quit finish. It changes only a session that would
    /// not have ended. The longest end of the library's sessions and an app's is about 400
    /// messages, mostly effects held in flight that are answered once the budget is sent.
    ending: usize = 10_000,

    /// The options as Zig writes them, as the call that runs a session again names them: each
    /// chance and the features, and a replay and the bound on the end where they are not the
    /// defaults.
    pub fn format(options: Options, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print(".{{ .hold_chance = {d}, .swarm = {f}", .{ options.hold_chance, options.swarm });
        try w.print(", .shell_chance = {d}", .{options.shell_chance});
        if (!options.replay_log) try w.writeAll(", .replay_log = false");
        const defaults: Options = .{};
        if (options.ending != defaults.ending) try w.print(", .ending = {d}", .{options.ending});
        try w.writeAll(" }");
    }
};

/// A number a world reads of its app after each check, such as the bytes its app core holds or
/// the work the events since the last check took, held against what the app shows, such as the
/// rows its lists show or the rows that changed (`World.of`, `measures`). `T` is the world's own
/// type. Each function is handed the world and the work of the events since the last check.
pub fn Measure(comptime T: type) type {
    return struct {
        /// What it measures, as a violation names it: "the bytes the app core holds".
        name: []const u8,
        read: fn (world: *T, work: *const Work) u64,
        /// What it is held against, as a violation names it: "the rows the lists show".
        against: []const u8,
        shown: fn (world: *T, work: *const Work) u64,
        /// Where set, the measure is held at each check to what it is held against (`Bound`),
        /// and not to the world's `growth`.
        bound: ?Bound = null,
    };
}

/// How much a measure may be at each check, against what it is held against: at most `percent`
/// percent of it and `by` besides. A session fails as a violation at the check where a measure
/// is more: as the rows an event built, held against the rows that changed, fail where one row
/// changed and every row was built again, and pass where ten rows came and ten were built.
pub const Bound = struct {
    percent: u32 = 100,
    /// What the measure may be besides, in its own units: the work no change needs.
    by: u64 = 0,
};

/// What the events since the last check made the app core build, per view of the machine by
/// its place among the views (`of`): the view models of each open view of each window, which
/// the runtime builds for each event it shows, and of them those that differ from what the
/// same entry of the same window showed in the event before, or that the entry did not show.
/// A row is an item of a list of a view model, any slice but a text, and each row an item holds
/// in turn; a row that changed is one at a place of its list where the event before showed
/// another, or none.
pub const Work = struct {
    views: []const Built,

    pub const Built = struct {
        /// The view models built.
        models: u64 = 0,
        /// Their rows.
        rows: u64 = 0,
        /// The view models built that changed.
        changed_models: u64 = 0,
        /// The rows that changed in them.
        changed_rows: u64 = 0,

        fn add(b: *Built, other: Built) void {
            b.models += other.models;
            b.rows += other.rows;
            b.changed_models += other.changed_models;
            b.changed_rows += other.changed_rows;
        }
    };

    /// What was built for the view `view`, a value of the machine's `View`.
    pub fn of(work: *const Work, view: anytype) Built {
        return work.views[@backingInt(view)];
    }

    /// What was built for every view.
    pub fn all(work: *const Work) Built {
        var out: Built = .{};
        for (work.views) |b| out.add(b);
        return out;
    }
};

/// The rows of `x`, a value of a view model: the items of each list it holds, any slice but a
/// text, and the rows of each item (`Work`).
fn rowsOf(x: anytype) u64 {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .optional => return if (x) |value| rowsOf(value) else 0,
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8 or comptime typed.impossible(p.child)) return 0;
                var n: u64 = x.len;
                for (x) |item| n += rowsOf(item);
                return n;
            },
            .one => return rowsOf(x.*),
            else => @compileError("no rows of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            var n: u64 = 0;
            inline for (s.field_names) |name| n += rowsOf(@field(x, name));
            return n;
        },
        .array => {
            var n: u64 = 0;
            for (x) |item| n += rowsOf(item);
            return n;
        },
        .@"union" => switch (x) {
            inline else => |case| return rowsOf(case),
        },
        else => return 0,
    }
}

/// The rows of `x` that differ from those of `y`, which it took the place of (`Work`): an item
/// of a list at a place where `y` holds another or none is a row that changed, with its rows
/// where `y` held none and those of its own that changed otherwise.
fn changedRows(x: anytype, y: @TypeOf(x)) u64 {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .optional => {
            const now = x orelse return 0;
            const was = y orelse return rowsOf(now);
            return changedRows(now, was);
        },
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8 or comptime typed.impossible(p.child)) return 0;
                var n: u64 = 0;
                for (x, 0..) |item, i| {
                    if (i >= y.len) {
                        n += 1 + rowsOf(item);
                    } else if (!typed.eql(item, y[i])) {
                        n += 1 + changedRows(item, y[i]);
                    }
                }
                return n;
            },
            .one => return changedRows(x.*, y.*),
            else => @compileError("no rows of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            var n: u64 = 0;
            inline for (s.field_names) |name| n += changedRows(@field(x, name), @field(y, name));
            return n;
        },
        .array => {
            var n: u64 = 0;
            for (x, y) |a, b| n += changedRows(a, b);
            return n;
        },
        .@"union" => {
            if (std.meta.activeTag(x) != std.meta.activeTag(y)) return rowsOf(x);
            switch (x) {
                inline else => |case, tag| return changedRows(case, @field(y, @tagName(tag))),
            }
        },
        else => return 0,
    }
}

/// How much a world's measure may grow over a session (`World.of`, `growth`). A session fails
/// as a violation where, over the last `window` checks, the least value of a measure among the
/// newest eighth of them is more than `percent` percent and `by` above the least among the
/// oldest eighth, while what it is held against at the check of the one least is no more than
/// at the check of the other: the cost grew while what is shown stayed as large. The leasts of
/// each end let a measure rise and fall within an end, as the work of one event does, and each
/// is held against what was shown at its own check, so a value from before a list was read is
/// not held against the list.
pub const Growth = struct {
    /// The checks of the window, one after each message's event: at least 8.
    window: u32,
    /// How much a measure may grow over the window, in percent of its value at its start.
    percent: u32,
    /// How much it may grow besides, in its own units: growth from a small value is none.
    by: u64 = 0,
    /// The checks of a session before its first window, whose measures are not read: those of
    /// an app's start, which fills what it holds before it shows it.
    after: u32 = 0,
};

/// Swarm testing (Groce, Zhang, Eide, Chen and Regehr, "Swarm Testing", ISSTA 2012): each random
/// session, and each round of an exploration after its prefix, keeps a set of features of its own
/// and leaves the others out, each by a fair coin, drawn from the session's seed. The features
/// are the kinds of message but sending an action (an edit, a misuse, an outcome of an effect, a
/// failure, progress, a cancel, a task, a change from outside, a post, a late report and an end of
/// a run), holding an effect in flight, and each action of the machine. The action that quits is
/// drawn apart from them. A feature left out suppresses nothing another builds up: with no action
/// that goes back, a session goes deep; with no outcome sent, the effects of the shell's it holds
/// pile up until its budget is sent; and a few kinds of message share a session's length that
/// every kind would share. One session in `full` keeps every feature, so
/// what needs many features at once is still reached. A session where no kind of message it keeps
/// has one to send now sends one of any kind, as one that keeps every feature does, so it never
/// stands still. A session may draw its features again as it goes (`messages`), so that a long
/// one tries several sets. A replay of a history sends what the history holds, whatever the
/// features.
pub const Swarm = struct {
    /// One session in this many keeps every feature; 1 keeps every feature in every session.
    full: u32 = 3,
    /// How many messages a session chooses with one set of features: after each this many, while
    /// its budget is not sent, it draws the next set, from its seed and how many sets it drew,
    /// as it drew the first, one in `full` keeping every feature. In a session of turns the
    /// count starts again at each turn, whose seed the sets are drawn from. At least 1: 0 is
    /// refused (`InputError.SwarmMessagesZero`); null keeps one set for the whole session.
    messages: ?usize = null,

    /// Every session keeps every feature.
    pub const off: Swarm = .{ .full = 1 };

    /// The swarm as Zig writes it, as the call that runs a session again names it.
    pub fn format(swarm: Swarm, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print(".{{ .full = {d}", .{swarm.full});
        if (swarm.messages) |every| try w.print(", .messages = {d}", .{every});
        try w.writeAll(" }");
    }
};

/// How many edits of a round may leave the form of a view invalid before an
/// edit no longer comes first there, for the rest of the round.
const edit_tries = 4;

/// A form value longer than a field usually takes.
const long_text = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx";

const Choice = enum { send, edit, misuse, finish, fail, progress, cancel, task, change, post, late, end };

/// `x` as JSON text without what is absent, for the trace of a session: each value as a message
/// log holds it (`message_log.writeValue`), so a secret is in no trace.
fn show(a: Allocator, x: anytype) Allocator.Error![]const u8 {
    if (@TypeOf(x) == void) return "{}";
    var out: std.Io.Writer.Allocating = .init(a);
    var jw: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .emit_null_optional_fields = false } };
    message_log.writeValue(&jw, x) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// Is `x` other than `y`, as `typed.eql` compares them? Where it is, the place of the first part
/// that differs is written to `w`, such as `.windows[0].stack[1].view_model.Home.count`.
fn whereDiffers(w: *std.Io.Writer, x: anytype, y: @TypeOf(x)) std.Io.Writer.Error!bool {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .void => return false,
        .bool, .int, .float, .@"enum" => return x != y,
        .optional => {
            if (x == null or y == null) return (x == null) != (y == null);
            return whereDiffers(w, x.?, y.?);
        },
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8) return !std.mem.eql(u8, x, y);
                if (x.len != y.len) {
                    try w.writeAll(".len");
                    return true;
                }
                if (comptime typed.impossible(p.child)) return false;
                for (x, y, 0..) |a, b, i| if (!typed.eql(a, b)) {
                    try w.print("[{d}]", .{i});
                    return whereDiffers(w, a, b);
                };
                return false;
            },
            .one => return whereDiffers(w, x.*, y.*),
            else => @compileError("no comparison of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            inline for (s.field_names) |name| if (!typed.eql(@field(x, name), @field(y, name))) {
                try w.print(".{s}", .{name});
                return whereDiffers(w, @field(x, name), @field(y, name));
            };
            return false;
        },
        .array => {
            for (x, y, 0..) |a, b, i| if (!typed.eql(a, b)) {
                try w.print("[{d}]", .{i});
                return whereDiffers(w, a, b);
            };
            return false;
        },
        .@"union" => {
            if (std.meta.activeTag(x) != std.meta.activeTag(y)) return true;
            switch (x) {
                inline else => |case, tag| {
                    const other = @field(y, @tagName(tag));
                    if (typed.eql(case, other)) return false;
                    try w.print(".{s}", .{@tagName(tag)});
                    return whereDiffers(w, case, other);
                },
            }
        },
        else => @compileError("no comparison of a " ++ @typeName(T)),
    }
}

/// Does a case of the type `Case` hold no union or struct, so a value of it
/// can't hold its union again?
fn leafCase(comptime Case: type) bool {
    return switch (@typeInfo(Case)) {
        .@"struct", .@"union", .pointer => Case == []const u8,
        else => true,
    };
}

/// `T`, or `void` for a part of a step that a machine without such things can't have.
fn Maybe(comptime T: type, comptime present: bool) type {
    return if (present) T else void;
}

/// The simulator of the compiled machine `M`, with the
/// types and the functions around it.
pub fn Simulation(comptime M: type) type {
    return struct {
        pub const Rt = rt_mod.Runtime(M);
        const Request = Rt.Request;
        const Outcome = Rt.Outcome;
        const OpError = Rt.OpError;
        /// The event with every open window, which the simulator chooses among and checks.
        const Shown = Rt.Shown;
        const Event = Rt.Event;
        const OpenWindow = Rt.OpenWindow;
        const OpenView = Rt.OpenView;
        const tables: m.Tables = M.machine;
        const kind_count = @typeInfo(M.WindowKind).@"enum".field_names.len;

        // A machine without operations, tasks, forms or notifications has no
        // value of their types, so no step holds one.
        const has_operations = tables.operations.len != 0;
        const has_effects = @typeInfo(M.Effect).@"enum".field_names.len != 0;
        const has_tasks = free_tasks.len != 0;
        const has_any_tasks = tables.tasks.len != 0;
        const has_forms = @typeInfo(M.Form).@"enum".field_names.len != 0;
        const has_sources = tables.sources.len != 0;
        /// Can a quit wait for calls: an action quits, and calls of operations run? Such a
        /// machine has the point `quitting`. The action that quits is an app or a global action
        /// (`M.quit_action`), which the tables name, so no view's actions are searched.
        const can_wait_to_quit = has_effects and M.quit_action != null;
        /// Does a quit make the call of an operation it runs first? Such a machine has the point
        /// `quit_called`, and `quit_withdrawn` where that operation asks.
        const can_decide = M.at_quit != null and M.quit_action != null;
        const can_withdraw = can_decide and tables.operations[tables.at_quit.?].asks.len != 0;

        /// The tasks no source and no action or operation starts: those a `start_task` starts.
        const free_tasks: []const M.Task = blk: {
            var out: []const M.Task = &.{};
            for (tables.tasks, 0..) |_, i| {
                const task: M.Task = @fromBackingInt(i);
                if (M.sourceOfTask(task) == null and !M.wayStarts(task)) out = out ++ .{task};
            }
            break :blk out;
        };

        /// What a run of a source posts: a notification, or a task to start.
        pub const Posted = union(enum) {
            notification: M.Notification,
            task: M.Task,
        };

        /// What a change from outside did, as the world's `disturb` hands it back.
        pub const Disturbed = union(enum) {
            /// Nothing changed. The history holds nothing of it.
            unchanged,
            /// The world changed, and the core is told nothing of it.
            changed,
            /// The world changed, and the core is told with the notification.
            notified: M.Notification,
        };

        /// What a run of `source` posts each time an interval is due, if
        /// `uim.host.every` runs it: the one kind it posts, without data, or
        /// the one task it starts. Null for a source whose runs the world
        /// says what they post, which an interval whose kind carries a time
        /// is: the time is the world's.
        fn intervalOf(comptime source: M.Source) ?Posted {
            if (comptime checks.everySource(M.definition, @tagName(source)) != null) return null;
            const s = M.definition.sources[@backingInt(source)];
            if (s.posts.len == 1) {
                const kind = @field(M.NotificationKind, @tagName(s.posts[0]));
                if (comptime M.NotificationOf(kind) == Instant) return null;
                const nothing = typed.blank(M.NotificationOf(kind));
                return .{ .notification = @unionInit(M.Notification, @tagName(kind), nothing) };
            }
            return .{ .task = @field(M.Task, @tagName(s.starts[0])) };
        }

        /// An open window by its kind, and its place among the open windows of that kind,
        /// oldest first.
        pub const WindowAt = struct {
            kind: M.WindowKind,
            k: usize,
        };

        // ---- points ----

        /// One thing of the machine's tables that happened in a session.
        pub const Point = union(enum) {
            /// The view was shown.
            view: M.View,
            /// An action the view accepts was sent there while available.
            /// There is none for an action whose condition can't hold in the
            /// view (`M.conditions.canHold`): one that reads a param the view
            /// doesn't hold, or holds there for no values of what it reads.
            action: struct { view: M.View, action: M.Action },
            /// A case of a route was taken, by its place among the route's cases.
            /// There is none for a case no place takes (`M.conditions.ways_taken`).
            case: struct { route: M.Route, case: m.Index },
            /// The `otherwise` of a route was taken. There is none for one no place takes.
            otherwise: M.Route,
            /// The effect was asked for.
            asked: M.Effect,
            /// The effect ended with a result.
            result: M.Effect,
            /// The effect ended with an error.
            failed: M.Effect,
            /// A result, a failure or progress was reported for a step that
            /// asked for the effect, after its call had left it for a later
            /// step, and the runtime refused it as stale. An effect that ends its call has no
            /// such point: no call leaves its step for a later one.
            stale: M.Effect,
            /// A call of the operation ended without an error.
            ended: M.Operation,
            /// The operation took its own error route of the error, null for its route of any error.
            op_error: struct { op: M.Operation, @"error": ?M.Error },
            /// A call made in a window of the kind took the kind's error route of the error, null
            /// for its route of any error. The checks hold that some operation reached in a window
            /// of the kind leaves an error to each.
            kind_error: struct { kind: M.WindowKind, @"error": ?M.Error },
            /// An operation took the machine's error route of the error, null for its route of any
            /// error. The checks hold that some operation leaves an error to each, where it runs.
            machine_error: ?M.Error,
            /// The task was started.
            task: M.Task,
            /// A notification of the kind was sent.
            notification: M.NotificationKind,
            /// The world changed from outside, and the core was told nothing of it.
            changed,
            /// The form was valid while its view was the top one.
            valid: M.Form,
            /// A run of the source was turned on.
            source_on: M.Source,
            /// A run of the source was turned off.
            source_off: M.Source,
            /// Two runs of the source were on at once. Only a source of many
            /// runs has such a point: any other is on at most once.
            source_twice: M.Source,
            /// A run of the source ended by itself, with an error or none. A source that
            /// `uim.host.every` can run has no such point: the simulator ends none of its runs.
            source_ended: M.Source,
            /// The task, which runs once more, was started while a call of it ran. A task whose
            /// start is refused while it runs has no such point, nor the next.
            while_running: M.Task,
            /// A call of the task that was started while it ran ended, and the task ran once more.
            once_more: M.Task,
            /// An action of the view was withheld for the reason while the
            /// view was the top one. A view has one for each reason the
            /// `when` of an action it accepts can give there
            /// (`M.conditions.reasonsIn`).
            reason: struct { view: M.View, reason: M.Reason },
            /// A quit was reached while calls ran, and waited for them. A machine where no
            /// action quits, or that asks for no effect, has no such point.
            quitting,
            /// A quit made the call of the operation it runs first (`at_quit`). A machine
            /// without one, or where no action quits, has no such point.
            quit_called,
            /// The call of the operation a quit runs first ended `Cancelled`, and the quit was
            /// withdrawn. A machine whose operation a quit runs first asks nothing has no such
            /// point.
            quit_withdrawn,
            /// A step asked for an effect of the turn while an effect of it asked for before was
            /// in flight, and waited for its turn.
            turn_waited: M.Turn,
            /// A window of the kind opened. A kind no target opens has none, and a machine that
            /// names no windows none of the points of the windows.
            window_opened: M.WindowKind,
            /// A window of the kind closed. A machine where no target closes a window has none.
            window_closed: M.WindowKind,
            /// A window took the params of the kind, keeping its id. A kind no `.reopen` and no
            /// `.reopenWith` names has none.
            window_reopened: M.WindowKind,
            /// A close of a window of the kind was reached while calls of it ran, and waited for
            /// them. A machine where no target closes a window, or that asks for no effect, has none.
            closing: M.WindowKind,
            /// A call of the operation asked the person with the view. There is one for each view
            /// each operation names in its `asks`, and so for the next two.
            question: Asking,
            /// A question of a call of the operation was answered in the view.
            answered: Asking,
            /// A question of a call of the operation was cancelled, by the view's `.cancel`, the
            /// driver's `cancel`, the close of its window or a quit.
            question_cancelled: Asking,
            /// The app core stated that what the name names is so (`uim.Sometimes`). There is one
            /// for each name of the machine's `sometimes`, whether a line states it or none.
            sometimes: M.Sometimes,

            pub const Asking = Rt.Way.Asking;

            /// The point as a Zig literal, the way a test lists it.
            pub fn format(p: Point, w: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (p) {
                    .action => |x| try w.print(".{{ .action = .{{ .view = .{f}, .action = .{f} }} }}", .{
                        id(x.view),
                        id(x.action),
                    }),
                    .case => |x| try w.print(".{{ .case = .{{ .route = .{f}, .case = {d} }} }}", .{
                        id(x.route),
                        x.case,
                    }),
                    .op_error => |x| if (x.@"error") |e|
                        try w.print(".{{ .op_error = .{{ .op = .{f}, .@\"error\" = .{f} }} }}", .{ id(x.op), id(e) })
                    else
                        try w.print(".{{ .op_error = .{{ .op = .{f}, .@\"error\" = null }} }}", .{id(x.op)}),
                    .kind_error => |x| if (x.@"error") |e| try w.print(
                        ".{{ .kind_error = .{{ .kind = .{f}, .@\"error\" = .{f} }} }}",
                        .{ id(x.kind), id(e) },
                    ) else try w.print(".{{ .kind_error = .{{ .kind = .{f}, .@\"error\" = null }} }}", .{id(x.kind)}),
                    .machine_error => |x| if (x) |e|
                        try w.print(".{{ .machine_error = .{f} }}", .{id(e)})
                    else
                        try w.writeAll(".{ .machine_error = null }"),
                    .reason => |x| switch (x.reason) {
                        inline else => |why, condition| try w.print(
                            ".{{ .reason = .{{ .view = .{f}, .reason = .{{ .{f} = .{f} }} }} }}",
                            .{ id(x.view), id(condition), id(why) },
                        ),
                    },
                    inline .question, .answered, .question_cancelled => |x, tag| try w.print(
                        ".{{ .{t} = .{{ .op = .{f}, .view = .{f} }} }}",
                        .{ tag, id(x.op), id(x.view) },
                    ),
                    // A point of nothing but its sort, or of one value of an enum of the machine.
                    inline else => |x, tag| if (@TypeOf(x) == void)
                        try w.print(".{t}", .{tag})
                    else
                        try w.print(".{{ .{t} = .{f} }}", .{ tag, id(x) }),
                }
            }

            fn id(tag: anytype) std.zig.FormatId {
                return std.zig.fmtIdP(@tagName(tag));
            }
        };

        /// Where each kind of point begins in `points`, and how many there are.
        const Layout = struct {
            action: [tables.views.len]usize,
            case: [tables.routes.len]usize,
            otherwise: usize,
            asked: usize,
            result: usize,
            failed: usize,
            stale: usize,
            ended: usize,
            op_error: [tables.operations.len]usize,
            kind_error: [kind_count]usize,
            machine_error: usize,
            task: usize,
            notification: usize,
            changed: usize,
            valid: usize,
            source_on: usize,
            source_off: usize,
            source_twice: usize,
            source_ended: usize,
            while_running: usize,
            once_more: usize,
            reason: [tables.views.len]usize,
            quitting: usize,
            quit_called: usize,
            quit_withdrawn: usize,
            turn_waited: usize,
            window_opened: usize,
            window_closed: usize,
            window_reopened: usize,
            closing: usize,
            question: usize,
            answered: usize,
            question_cancelled: usize,
            sometimes: usize,
            len: usize,
        };

        /// Each view each operation asks with (`asks`), in the order of the operations and of
        /// their `asks`: a question, an answer and a cancel each have a point per pair.
        const questions: []const Point.Asking = blk: {
            var out: []const Point.Asking = &.{};
            for (tables.operations, 0..) |op, i| for (op.asks) |v| {
                out = out ++ .{Point.Asking{ .op = @fromBackingInt(i), .view = @fromBackingInt(v) }};
            };
            break :blk out;
        };

        /// The place of a question of `op` with `view` among `questions`, null for a view `op`
        /// doesn't ask with.
        fn questionPlace(x: Point.Asking) ?usize {
            for (questions, 0..) |q, i| if (q.op == x.op and q.view == x.view) return i;
            return null;
        }

        const turn_count = @typeInfo(M.Turn).@"enum".field_names.len;
        const sometimes_count = @typeInfo(M.Sometimes).@"enum".field_names.len;

        /// Every target of the machine, those a `.replace`, an `.openAt` and an `.openWith` go on to
        /// among them.
        const all_targets: []const m.Target = blk: {
            @setEvalBranchQuota(10_000_000);
            if (!M.names_windows) break :blk &.{};
            var out: []const m.Target = &.{};
            for (m.withHeld(m.targetsOf(&tables))) |x| out = out ++ .{x.target};
            break :blk out;
        };

        /// What the targets do to the windows of each kind: whether a target opens one, whether
        /// one reopens a window as one, and whether one closes a window.
        const window_targets = blk: {
            @setEvalBranchQuota(10_000_000);
            var opens: [kind_count]bool = @splat(false);
            var reopens: [kind_count]bool = @splat(false);
            var any_close = false;
            for (all_targets) |t| switch (t) {
                .open, .open_each => |k| opens[k] = true,
                .open_at, .open_with => |x| opens[x.kind] = true,
                .reopen, .reopen_with => |k| reopens[k] = true,
                .close => any_close = true,
                else => {},
            };
            var is_window: [kind_count]bool = undefined;
            for (&is_window, opens, reopens) |*w, o, r| w.* = o or r;
            const none: [kind_count]bool = @splat(false);
            // A machine that names no windows has one, which the start opens and nothing closes:
            // it has none of these points.
            if (!M.names_windows) break :blk .{
                .opened = placesOf(kind_count, none),
                .closed = placesOf(kind_count, none),
                .reopened = placesOf(kind_count, none),
                .closing = placesOf(kind_count, none),
            };
            break :blk .{
                .opened = placesOf(kind_count, opens),
                .closed = placesOf(kind_count, if (any_close) is_window else none),
                .reopened = placesOf(kind_count, reopens),
                .closing = placesOf(kind_count, if (any_close and has_effects) is_window else none),
            };
        };

        /// Those of `n` kinds, sources, effects or tasks that have a point of one sort: the place of
        /// each among them, null for one without, and how many have one.
        fn Places(comptime n: usize) type {
            return struct { at: [n]?usize, count: usize };
        }

        /// The places of those of `n` that `has` marks.
        fn placesOf(comptime n: usize, comptime has: [n]bool) Places(n) {
            comptime {
                var out: Places(n) = .{ .at = @splat(null), .count = 0 };
                for (has, &out.at) |h, *place| if (h) {
                    place.* = out.count;
                    out.count += 1;
                };
                return out;
            }
        }

        /// The sources that can be on twice at once, those of many runs: null for one of one run
        /// or without a type of request.
        const twice_sources = blk: {
            var has: [source_count]bool = undefined;
            for (tables.sources, &has) |s, *h| h.* = s.requested and s.runs == .many;
            break :blk placesOf(source_count, has);
        };

        /// Does a run of `source` end by itself now and then? Not one `uim.host.every` can run,
        /// which the simulator takes for an interval (`intervalOf`): `every` ends a run only for
        /// an interval of 0.
        fn ends(comptime source: M.Source) bool {
            return comptime checks.everySource(M.definition, @tagName(source)) != null;
        }

        /// The sources whose runs end by themselves (`ends`): null for one that `uim.host.every`
        /// can run.
        const ended_sources = blk: {
            var has: [source_count]bool = undefined;
            for (&has, 0..) |*h, i| h.* = ends(@fromBackingInt(i));
            break :blk placesOf(source_count, has);
        };

        /// Does `source` end by itself now and then (`ends`)?
        fn endsSource(source: M.Source) bool {
            return ended_sources.at[@backingInt(source)] != null;
        }

        /// The effects a report can be late for while their call is at a later step, those
        /// that don't end their call: null for one that does.
        const stale_effects = blk: {
            var has: [effect_count]bool = undefined;
            for (tables.effects, &has) |e, *h| h.* = !e.ends_call;
            break :blk placesOf(effect_count, has);
        };

        /// The tasks that run once more, a start while they run taken: null for one whose start
        /// is refused while it runs.
        const once_more_tasks = blk: {
            var has: [tables.tasks.len]bool = undefined;
            for (tables.tasks, &has) |t, *h| h.* = t.while_running == .once_more;
            break :blk placesOf(tables.tasks.len, has);
        };

        fn runsOnceMore(task: M.Task) bool {
            return tables.tasks[@backingInt(task)].while_running == .once_more;
        }

        const form_count = m.count(M.Form);
        const source_count = tables.sources.len;

        /// The place of a source and the error a run of it ended with, or none, in a record of
        /// the ends (`Known.ended`).
        fn endIndex(source: M.Source, err: ?M.Error) usize {
            const e: usize = if (err) |name| @backingInt(name) else error_count;
            return @as(usize, @backingInt(source)) * (error_count + 1) + e;
        }
        const effect_count = m.count(M.Effect);
        const error_count = m.count(M.Error);
        const notification_count = m.count(M.NotificationKind);

        /// The errors `routes` routes, each once, in their order: an index of
        /// `M.Error`, or null for any error. A route of an error named before
        /// is never taken.
        fn routedErrors(comptime routes: []const m.ErrorRoute) []const ?m.Index {
            comptime {
                var out: []const ?m.Index = &.{};
                for (routes) |r| {
                    const seen = for (out) |e| {
                        if (e == r.@"error") break true;
                    } else false;
                    if (!seen) out = out ++ [_]?m.Index{r.@"error"};
                }
                return out;
            }
        }

        /// The errors each operation routes itself.
        const op_routed: [tables.operations.len][]const ?m.Index = blk: {
            var out: [tables.operations.len][]const ?m.Index = undefined;
            for (tables.operations, 0..) |op, i| out[i] = routedErrors(op.errors);
            break :blk out;
        };
        /// The errors each kind of window routes.
        const kind_routed: [kind_count][]const ?m.Index = blk: {
            var out: [kind_count][]const ?m.Index = undefined;
            for (tables.windows, 0..) |k, i| out[i] = routedErrors(k.errors);
            break :blk out;
        };
        const machine_routed = routedErrors(tables.errors);

        /// For each view, the places among the actions it accepts of those
        /// it offers: those whose condition can hold there
        /// (`M.conditions.canHold`). An action whose condition reads a param
        /// the view doesn't hold, or holds there for no values of what it
        /// reads, is never available there, so it has no point; nor has an action an edit
        /// sends, which is never offered.
        const offered: [tables.views.len][]const usize = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [tables.views.len][]const usize = undefined;
            for (tables.views, &out, 0..) |v, *list, i| {
                var places: []const usize = &.{};
                for (v.accepts, 0..) |*info, k| {
                    // An action an edit sends is never offered: the edits of its field send it.
                    if (info.def.on_edit != null) continue;
                    if (M.conditions.canHold(@fromBackingInt(i), .of(info), info.place)) places = places ++ .{k};
                }
                list.* = places;
            }
            break :blk out;
        };

        const layout: Layout = blk: {
            @setEvalBranchQuota(100_000);
            var l: Layout = undefined;
            var at: usize = tables.views.len;
            for (offered, 0..) |places, i| {
                l.action[i] = at;
                at += places.len;
            }
            for (case_places, 0..) |places, i| {
                l.case[i] = at;
                for (places) |place| at += @intFromBool(place != null);
            }
            l.otherwise = at;
            for (otherwise_places) |place| at += @intFromBool(place != null);
            l.asked = at;
            at += effect_count;
            l.result = at;
            at += effect_count;
            l.failed = at;
            at += effect_count;
            l.stale = at;
            at += stale_effects.count;
            l.ended = at;
            at += tables.operations.len;
            for (op_routed, 0..) |routed, i| {
                l.op_error[i] = at;
                at += routed.len;
            }
            for (kind_routed, 0..) |routed, i| {
                l.kind_error[i] = at;
                at += routed.len;
            }
            l.machine_error = at;
            at += machine_routed.len;
            l.task = at;
            at += tables.tasks.len;
            l.notification = at;
            at += notification_count;
            l.changed = at;
            at += 1;
            l.valid = at;
            at += form_count;
            l.source_on = at;
            at += tables.sources.len;
            l.source_off = at;
            at += tables.sources.len;
            l.source_twice = at;
            at += twice_sources.count;
            l.source_ended = at;
            at += ended_sources.count;
            l.while_running = at;
            at += once_more_tasks.count;
            l.once_more = at;
            at += once_more_tasks.count;
            for (view_reasons, 0..) |given, i| {
                l.reason[i] = at;
                at += given.len;
            }
            l.quitting = at;
            at += @intFromBool(can_wait_to_quit);
            l.quit_called = at;
            at += @intFromBool(can_decide);
            l.quit_withdrawn = at;
            at += @intFromBool(can_withdraw);
            l.turn_waited = at;
            at += turn_count;
            l.window_opened = at;
            at += window_targets.opened.count;
            l.window_closed = at;
            at += window_targets.closed.count;
            l.window_reopened = at;
            at += window_targets.reopened.count;
            l.closing = at;
            at += window_targets.closing.count;
            l.question = at;
            at += questions.len;
            l.answered = at;
            at += questions.len;
            l.question_cancelled = at;
            at += questions.len;
            l.sometimes = at;
            at += sometimes_count;
            l.len = at;
            break :blk l;
        };

        /// Every point of the machine, built at compile time from its tables:
        /// the views, the actions each accepts whose condition can hold there
        /// (`offered`), the cases and the `otherwise` of each route some place
        /// takes (`case_places`, `otherwise_places`), each
        /// effect asked for and ended either way, each that doesn't end its
        /// call reported for after its call left its step, each operation ended and
        /// each error route of its own it can take, each route of each kind of
        /// window and each of the machine's, once each, which the checks hold
        /// some operation leaves an error to,
        /// the tasks, the kinds of notification, a change from outside that
        /// notified nothing, each form valid, each source turned on and off,
        /// each of many runs on twice, each whose run ends by itself ended (`ends`), each task that runs once
        /// more started while it ran and run once more, a step that waited for each turn, per
        /// kind a window opened, closed and reopened, and a close that waited, where a target
        /// does it (`window_targets`), each view an operation asks with asked, answered and
        /// cancelled (`questions`), and each name of the machine's `sometimes` stated.
        pub const points: [layout.len]Point = blk: {
            @setEvalBranchQuota(1_000_000);
            var out: [layout.len]Point = undefined;
            for (tables.views, offered, 0..) |v, places, i| {
                const view: M.View = @fromBackingInt(i);
                out[i] = .{ .view = view };
                for (places, 0..) |k, n| {
                    const action: M.Action = @fromBackingInt(v.accepts[k].def.action);
                    out[layout.action[i] + n] = .{ .action = .{ .view = view, .action = action } };
                }
            }
            for (case_places, otherwise_places, 0..) |places, otherwise, i| {
                const route: M.Route = @fromBackingInt(i);
                for (places, 0..) |place, k| if (place) |n| {
                    out[layout.case[i] + n] = .{ .case = .{ .route = route, .case = k } };
                };
                if (otherwise) |n| out[layout.otherwise + n] = .{ .otherwise = route };
            }
            for (0..effect_count) |i| {
                const effect: M.Effect = @fromBackingInt(i);
                out[layout.asked + i] = .{ .asked = effect };
                out[layout.result + i] = .{ .result = effect };
                out[layout.failed + i] = .{ .failed = effect };
                if (stale_effects.at[i]) |k| out[layout.stale + k] = .{ .stale = effect };
            }
            for (op_routed, 0..) |routed, i| {
                const op: M.Operation = @fromBackingInt(i);
                out[layout.ended + i] = .{ .ended = op };
                for (routed, 0..) |e, k|
                    out[layout.op_error[i] + k] = .{ .op_error = .{ .op = op, .@"error" = errorOf(e) } };
            }
            for (kind_routed, 0..) |routed, i| for (routed, 0..) |e, k| {
                const kind: M.WindowKind = @fromBackingInt(i);
                out[layout.kind_error[i] + k] = .{ .kind_error = .{ .kind = kind, .@"error" = errorOf(e) } };
            };
            for (machine_routed, 0..) |e, k| out[layout.machine_error + k] = .{ .machine_error = errorOf(e) };
            for (0..tables.tasks.len) |i| out[layout.task + i] = .{ .task = @fromBackingInt(i) };
            for (0..notification_count) |i| out[layout.notification + i] = .{ .notification = @fromBackingInt(i) };
            out[layout.changed] = .changed;
            for (0..form_count) |i| out[layout.valid + i] = .{ .valid = @fromBackingInt(i) };
            for (0..tables.sources.len) |i| {
                out[layout.source_on + i] = .{ .source_on = @fromBackingInt(i) };
                out[layout.source_off + i] = .{ .source_off = @fromBackingInt(i) };
                if (twice_sources.at[i]) |k| out[layout.source_twice + k] = .{ .source_twice = @fromBackingInt(i) };
                if (ended_sources.at[i]) |k| out[layout.source_ended + k] = .{ .source_ended = @fromBackingInt(i) };
            }
            for (once_more_tasks.at, 0..) |place, i| if (place) |k| {
                out[layout.while_running + k] = .{ .while_running = @fromBackingInt(i) };
                out[layout.once_more + k] = .{ .once_more = @fromBackingInt(i) };
            };
            for (view_reasons, 0..) |given, i| for (given, 0..) |id, k| {
                out[layout.reason[i] + k] = .{ .reason = .{ .view = @fromBackingInt(i), .reason = M.reasons[id] } };
            };
            if (can_wait_to_quit) out[layout.quitting] = .quitting;
            if (can_decide) out[layout.quit_called] = .quit_called;
            if (can_withdraw) out[layout.quit_withdrawn] = .quit_withdrawn;
            for (0..turn_count) |i| out[layout.turn_waited + i] = .{ .turn_waited = @fromBackingInt(i) };
            for (0..kind_count) |i| {
                const kind: M.WindowKind = @fromBackingInt(i);
                const wt = window_targets;
                if (wt.opened.at[i]) |k| out[layout.window_opened + k] = .{ .window_opened = kind };
                if (wt.closed.at[i]) |k| out[layout.window_closed + k] = .{ .window_closed = kind };
                if (wt.reopened.at[i]) |k| out[layout.window_reopened + k] = .{ .window_reopened = kind };
                if (wt.closing.at[i]) |k| out[layout.closing + k] = .{ .closing = kind };
            }
            for (questions, 0..) |q, k| {
                out[layout.question + k] = .{ .question = q };
                out[layout.answered + k] = .{ .answered = q };
                out[layout.question_cancelled + k] = .{ .question_cancelled = q };
            }
            for (0..sometimes_count) |i| out[layout.sometimes + i] = .{ .sometimes = @fromBackingInt(i) };
            break :blk out;
        };

        /// For each view, the flat ids (`M.reasonId`) of the reasons the
        /// `when` of an action it accepts can give there
        /// (`M.conditions.reasonsIn`), each once, in their order.
        const view_reasons: [tables.views.len][]const u32 = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [tables.views.len][]const u32 = @splat(&.{});
            if (!M.has_reasons) break :blk out;
            for (tables.views, &out, 0..) |v, *list, i| {
                var given: [M.reasons.len]bool = @splat(false);
                for (v.accepts) |*info| {
                    const reasons = M.conditions.reasonsIn(@fromBackingInt(i), .of(info), info.place);
                    for (reasons) |reason| given[M.reasonId(reason)] = true;
                }
                var ids: []const u32 = &.{};
                for (given, 0..) |g, id| if (g) {
                    ids = ids ++ .{@as(u32, id)};
                };
                list.* = ids;
            }
            break :blk out;
        };

        /// For each view, the place of each reason by its flat id among the reasons of the view
        /// (`view_reasons`), `no_point` for one the `when` of no action of the view can give there.
        const reason_places: [tables.views.len][M.reasons.len]u32 = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [tables.views.len][M.reasons.len]u32 = @splat(@splat(no_point));
            for (view_reasons, &out) |given, *places| for (given, 0..) |id, k| {
                places[id] = k;
            };
            break :blk out;
        };

        /// The place of the reason `reason` among the reasons of `view`, or null if the `when` of
        /// no action of the view can give it there.
        fn reasonPlace(view: M.View, reason: M.Reason) ?usize {
            const k = reason_places[@backingInt(view)][M.reasonId(reason)];
            return if (k == no_point) null else k;
        }

        fn errorOf(e: ?m.Index) ?M.Error {
            if (comptime error_count == 0) unreachable;
            return if (e) |i| @fromBackingInt(@intCast(i)) else null;
        }

        const action_count = @typeInfo(M.Action).@"enum".field_names.len;
        const no_point = std.math.maxInt(u32);

        /// The features a session keeps (`Swarm`): the kinds of message, holding an effect in
        /// flight, and the actions. Sending an action is no feature: every session keeps it.
        const Features = struct {
            kinds: [choice_count]bool = @splat(true),
            hold: bool = true,
            actions: [action_count]bool = @splat(true),
            /// Every feature is kept.
            full: bool = true,

            const choice_count = @typeInfo(Choice).@"enum".field_names.len;

            /// The features of the session of `seed`, its set `set` of them (`Swarm.messages`),
            /// from a generator of their own, so the session's other choices are those of a
            /// session that keeps every feature.
            fn draw(seed: u64, set: u64, swarm: Swarm) Features {
                if (swarm.full <= 1) return .{};
                const of_set = set *% 0x9e37_79b9_7f4a_7c15;
                var prng: std.Random.DefaultPrng = .init((seed ^ 0x5357_4152_4d00_0000) +% of_set);
                const r = prng.random();
                if (r.uintLessThan(u32, swarm.full) == 0) return .{};
                var out: Features = .{ .full = false };
                for (&out.kinds, 0..) |*kept, i| {
                    const choice: Choice = @fromBackingInt(@intCast(i));
                    // A machine whose runs never end draws nothing for an end, and takes the
                    // course it takes without it.
                    if (choice == .end and ended_sources.count == 0) continue;
                    if (choice != .send) kept.* = r.boolean();
                }
                out.hold = r.boolean();
                for (&out.actions) |*kept| kept.* = r.boolean();
                return out;
            }

            /// What the session leaves out, for a violation: the kinds of message, holding, and
            /// how many actions.
            pub fn format(f: Features, w: *std.Io.Writer) std.Io.Writer.Error!void {
                if (f.full) return w.writeAll("every feature");
                try w.writeAll("left out:");
                for (f.kinds, 0..) |kept, i| {
                    if (!kept) try w.print(" {t}", .{@as(Choice, @fromBackingInt(@intCast(i)))});
                }
                if (!f.hold) try w.writeAll(" hold");
                const left_out = std.mem.count(bool, &f.actions, &.{false});
                try w.print(", {d} of {d} actions", .{ left_out, action_count });
            }
        };

        /// For each view and action, the place of its point in `points`, `no_point` if the view
        /// doesn't accept the action or doesn't offer it.
        const action_points: [tables.views.len][action_count]u32 = blk: {
            @setEvalBranchQuota(1_000_000);
            var out: [tables.views.len][action_count]u32 = @splat(@splat(no_point));
            for (tables.views, offered, 0..) |v, places, i| for (places, 0..) |k, n| {
                out[i][v.accepts[k].def.action] = layout.action[i] + n;
            };
            break :blk out;
        };

        /// For each route, the place of each case among the cases of the route that have a
        /// point: those some place takes (`M.conditions.ways_taken`); null for one no place takes.
        const case_places: [tables.routes.len][]const ?usize = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [tables.routes.len][]const ?usize = undefined;
            for (&out, M.conditions.ways_taken) |*list, taken| {
                var places: [taken.len - 1]?usize = @splat(null);
                var n: usize = 0;
                for (&places, taken[0 .. taken.len - 1]) |*place, t| if (t) {
                    place.* = n;
                    n += 1;
                };
                const done = places;
                list.* = &done;
            }
            break :blk out;
        };

        /// For each route, the place of its `otherwise` among those that have a point: those
        /// some place takes; null for one no place takes.
        const otherwise_places: [tables.routes.len]?usize = blk: {
            var out: [tables.routes.len]?usize = @splat(null);
            var n: usize = 0;
            for (&out, M.conditions.ways_taken) |*place, taken| if (taken[taken.len - 1]) {
                place.* = n;
                n += 1;
            };
            break :blk out;
        };

        /// For each point, the places in `points` of the cases and the
        /// `otherwise` of the routes its action leads to before a view is
        /// shown or an operation is run, those it takes from its view
        /// (`routePoints`): none for a point that is no action, or whose
        /// action goes to no route.
        const leads_to: [layout.len][]const u32 = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [layout.len][]const u32 = @splat(&.{});
            for (offered, 0..) |places, i| for (places, 0..) |k, n| {
                out[layout.action[i] + n] = routePoints(@fromBackingInt(i), k);
            };
            break :blk out;
        };

        /// The places in `points` of the ways of the routes that the action
        /// at `k` among those `view` accepts goes through, each once: those
        /// it takes from `view` (`M.conditions.waysFrom`).
        fn routePoints(comptime view: M.View, comptime k: usize) []const u32 {
            comptime {
                const do = tables.views[@backingInt(view)].accepts[k].def.do;
                var out: []const u32 = &.{};
                for (M.conditions.waysFrom(do, M.conditions.actionArrival(view, k))) |w| {
                    const p: Point = if (w.case) |c|
                        .{ .case = .{ .route = w.route, .case = c } }
                    else
                        .{ .otherwise = w.route };
                    out = out ++ .{@as(u32, pointIndex(p).?)};
                }
                return out;
            }
        }

        // ---- the graph a directed round follows ----

        const view_count = tables.views.len;
        const ViewSet = std.bit_set.Static(view_count);

        /// Where a target may lead, as a directed round reads it (`Simulator.toward`): the views it
        /// may show, through each way of its routes and each end of its operations, and whether it
        /// goes back or home in its window, which only the window's stack says.
        const Reach = struct {
            views: ViewSet = .empty,
            back: bool = false,
            home: bool = false,

            fn add(r: *Reach, other: Reach) void {
                r.views.setUnion(other.views);
                r.back = r.back or other.back;
                r.home = r.home or other.home;
            }
        };

        /// A target's views and moves of its own, and the routes and operations it goes through,
        /// each a node: the routes first, then the operations.
        const Parts = struct { reach: Reach = .{}, nodes: []const usize = &.{} };

        /// The parts of `target`: a window it opens leads to its start.
        fn partsOf(comptime target: m.Target) Parts {
            comptime {
                var out: Parts = .{};
                switch (target) {
                    .view => |v| out.reach.views.set(v),
                    .route => |r| out.nodes = &.{r},
                    .operation => |o| out.nodes = &.{tables.routes.len + o},
                    .back => out.reach.back = true,
                    .home => out.reach.home = true,
                    .stay, .quit, .close => {},
                    .replace => |inner| out = partsOf(inner.*),
                    .cancel_of => |x| out = partsOf(x.target.*),
                    .open, .open_each, .reopen, .reopen_with => |k| out = partsOf(tables.windows[k].start),
                    .open_at, .open_with => |x| {
                        out = partsOf(tables.windows[x.kind].start);
                        const inner = partsOf(x.target.*);
                        out.reach.add(inner.reach);
                        out.nodes = out.nodes ++ inner.nodes;
                    },
                    .over => |x| {
                        out.reach.views.set(x.view);
                        const inner = partsOf(x.target.*);
                        out.reach.add(inner.reach);
                        out.nodes = out.nodes ++ inner.nodes;
                    },
                }
                return out;
            }
        }

        /// Where each route and operation may lead (`Reach`): a route through each of its ways, an
        /// operation through its `then`, its error routes, those of every kind and the machine's,
        /// and the views it asks with.
        const node_reach: []const Reach = blk: {
            @setEvalBranchQuota(100_000_000);
            const n = tables.routes.len + tables.operations.len;
            var direct: [n]Parts = @splat(.{});
            var fallbacks: Parts = .{};
            for (tables.errors) |e| fallbacks = joined(fallbacks, partsOf(e.target));
            for (tables.windows) |k| for (k.errors) |e| {
                fallbacks = joined(fallbacks, partsOf(e.target));
            };
            for (tables.routes, 0..) |r, i| {
                for (r.cases) |c| direct[i] = joined(direct[i], partsOf(c));
                direct[i] = joined(direct[i], partsOf(r.otherwise));
            }
            for (tables.operations, 0..) |op, i| {
                const at = tables.routes.len + i;
                direct[at] = joined(partsOf(op.then), fallbacks);
                for (op.errors) |e| direct[at] = joined(direct[at], partsOf(e.target));
                for (op.asks) |v| direct[at].reach.views.set(v);
            }
            var out: [n]Reach = undefined;
            for (&out, direct) |*r, d| r.* = d.reach;
            var changed = true;
            while (changed) {
                changed = false;
                for (&out, direct) |*r, d| for (d.nodes) |next| {
                    const before = r.*;
                    r.add(out[next]);
                    if (!before.views.eql(r.views) or before.back != r.back or before.home != r.home) changed = true;
                };
            }
            const done = out;
            break :blk &done;
        };

        /// The parts of `a` and of `b`, each node once.
        fn joined(comptime a: Parts, comptime b: Parts) Parts {
            comptime {
                var out = a;
                out.reach.add(b.reach);
                for (b.nodes) |x| if (std.mem.indexOfScalar(usize, out.nodes, x) == null) {
                    out.nodes = out.nodes ++ .{x};
                };
                return out;
            }
        }

        /// Where `target` may lead, through its own parts and the routes and operations it goes
        /// through (`node_reach`).
        fn reachOf(comptime target: m.Target) Reach {
            comptime {
                const parts = partsOf(target);
                var out = parts.reach;
                for (parts.nodes) |x| out.add(node_reach[x]);
                return out;
            }
        }

        /// For each view, where each action it accepts may lead, by its place among the actions
        /// the view accepts: through its `do` and its `then`.
        const action_reach: [view_count][]const Reach = blk: {
            @setEvalBranchQuota(100_000_000);
            var out: [view_count][]const Reach = undefined;
            for (tables.views, &out) |v, *list| {
                var each: [v.accepts.len]Reach = undefined;
                for (v.accepts, &each) |info, *r| {
                    r.* = reachOf(info.def.do);
                    if (info.def.then) |then| r.add(reachOf(then));
                }
                const done = each;
                list.* = &done;
            }
            break :blk out;
        };

        /// For each operation, where a call of it may lead once its effects ended without an error:
        /// through its `then`, and the views it asks with on the way.
        const then_reach: [tables.operations.len]Reach = blk: {
            @setEvalBranchQuota(100_000_000);
            var out: [tables.operations.len]Reach = undefined;
            for (tables.operations, &out) |op, *r| {
                r.* = reachOf(op.then);
                for (op.asks) |v| r.views.set(v);
            }
            break :blk out;
        };

        /// Where each error route may lead, by its place among the routes of its list: those of
        /// each operation, of each kind of window, and the machine's (`m.RouteOf`).
        const route_reach = struct {
            const operation: [tables.operations.len][]const Reach = blk: {
                @setEvalBranchQuota(100_000_000);
                var out: [tables.operations.len][]const Reach = undefined;
                for (tables.operations, &out) |op, *list| list.* = reachesOf(op.errors);
                break :blk out;
            };
            const kind: [tables.windows.len][]const Reach = blk: {
                @setEvalBranchQuota(100_000_000);
                var out: [tables.windows.len][]const Reach = undefined;
                for (tables.windows, &out) |k, *list| list.* = reachesOf(k.errors);
                break :blk out;
            };
            const machine: []const Reach = reachesOf(tables.errors);

            fn reachesOf(comptime routes: []const m.ErrorRoute) []const Reach {
                comptime {
                    @setEvalBranchQuota(100_000_000);
                    var out: [routes.len]Reach = undefined;
                    for (routes, &out) |e, *r| r.* = reachOf(e.target);
                    const done = out;
                    return &done;
                }
            }

            /// Where the route a call of `op`, made in a window of `kind` or in none for null,
            /// takes for the error `name` may lead; null where no route takes it.
            fn of(op: M.Operation, in: ?M.WindowKind, name: M.Error) ?Reach {
                const k: ?usize = if (in) |x| @backingInt(x) else null;
                const taken = m.routeTaken(&tables, @backingInt(op), k, @backingInt(name)) orelse return null;
                return switch (taken.of) {
                    .operation => operation[@backingInt(op)][taken.place],
                    // A machine without kinds of window, or without routes of its own, takes none.
                    .kind => if (kind.len == 0) unreachable else kind[k.?][taken.place],
                    .machine => if (machine.len == 0) unreachable else machine[taken.place],
                };
            }
        };

        /// The distance of a view from which no view where something is not reached yet can be
        /// reached (`Simulator.distancesNow`).
        const far: u16 = std.math.maxInt(u16);

        /// How many actions the nearest view `r` may lead to is from one where something is not
        /// reached yet, by the distances `d`: a `back` leads to `under`, the view under the top one
        /// of its window, and a `home` to `first`, the first of its window. `far` for none.
        fn nearestOf(d: *const [view_count]u16, r: Reach, under: ?usize, first: ?usize) u32 {
            var to: u32 = far;
            var it = r.views.iterator(.{});
            while (it.next()) |x| to = @min(to, d[x]);
            if (r.back) if (under) |v| {
                to = @min(to, d[v]);
            };
            if (r.home) if (first) |v| {
                to = @min(to, d[v]);
            };
            return to;
        }

        // ---- the values the conditions read ----

        /// Does the explorer read `v` at the end of a message? The view, a
        /// value of the state with few values (`compile.valueCount`), and a
        /// projection, whose answer has few.
        fn readable(comptime v: M.Variable) bool {
            return switch (M.conditions.kindOf(v)) {
                .view => true,
                .state, .projection => compile.valueCount(M.ValueOf(v)) != null,
                else => false,
            };
        }

        /// The inputs of a condition: the variables it reads that the
        /// explorer reads (`readable`), how many combinations of values they
        /// have, and where those begin in the explorer's tables.
        const Input = struct { vars: []const M.Variable, count: usize, at: usize };

        /// The inputs of the conditions, each once. A condition that reads
        /// no readable variable has none, nor does one whose readable
        /// variables have more than `compile.tried_values` combinations.
        const inputs: []const Input = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: []const Input = &.{};
            var at: usize = 0;
            for (std.enums.values(M.Condition)) |c| {
                var vars: []const M.Variable = &.{};
                var count: usize = 1;
                for (M.conditions.reads(c)) |v| if (readable(v)) {
                    vars = vars ++ .{v};
                    count *= compile.valueCount(M.ValueOf(v)).?;
                };
                if (vars.len == 0 or count > compile.tried_values) continue;
                const seen = for (out) |in| {
                    if (std.mem.eql(M.Variable, in.vars, vars)) break true;
                } else false;
                if (seen) continue;
                out = out ++ .{Input{ .vars = vars, .count = count, .at = at }};
                at += count;
            }
            break :blk out;
        };

        /// How many combinations of values the inputs have, all together.
        const input_values: usize = blk: {
            var n: usize = 0;
            for (inputs) |in| n += in.count;
            break :blk n;
        };

        /// The combination of values of each input in the live state of
        /// `rt`, with `top` the top view of the open window `window`, as its
        /// place in the explorer's tables. A projection's value is the answer
        /// in the window for the argument the top view holds, null where it
        /// holds none.
        fn valuesOf(rt: *Rt, window: u64, top: Rt.Frame, out: *[inputs.len]u32) void {
            @setEvalBranchQuota(1_000_000);
            const state = rt.state();
            inline for (inputs, 0..) |in, k| {
                var combination: usize = 0;
                inline for (in.vars) |v| {
                    const T = M.ValueOf(v);
                    const value: T = switch (comptime M.conditions.kindOf(v)) {
                        .view => top.view,
                        .projection => answer: {
                            const p = comptime M.conditions.projectionRead(v);
                            const argument = M.conditions.argumentOf(p, top.params) orelse
                                givenArgument(rt, window, top.view, p) orelse break :answer null;
                            break :answer rt.answer(window, p, argument);
                        },
                        else => M.conditions.valueOf(v, state),
                    };
                    const count = comptime compile.valueCount(T).?;
                    combination = combination * count + compile.valueIndex(T, value);
                }
                out[k] = @intCast(in.at + combination);
            }
        }

        /// The argument of the projection `p` that an action of `view`, the top view of the
        /// open window `window`, is given where the view holds none: the param of the first
        /// place there whose type has it, null where none has it or it is given as null.
        fn givenArgument(rt: *Rt, window: u64, view: M.View, comptime p: M.Projection) ?M.ArgumentOf(p) {
            if (comptime !M.has_given) return null;
            const param = comptime @tagName(M.definition.projections[@backingInt(p)].of.name.?);
            inline for (M.given_places) |place| if (comptime place.view != null and @hasField(place.type, param)) {
                if (view == place.view.?) return @field(rt.givenOf(window, place.view, place.action), param);
            };
            return null;
        }

        /// The place of `p` in `points`, or null if the machine has no such point.
        fn pointIndex(p: Point) ?usize {
            switch (p) {
                .view => |v| return @backingInt(v),
                .action => |x| {
                    const i = action_points[@backingInt(x.view)][@backingInt(x.action)];
                    return if (i == no_point) null else i;
                },
                .case => |x| {
                    if (comptime tables.routes.len == 0) unreachable;
                    const r = @backingInt(x.route);
                    if (x.case >= tables.routes[r].cases.len) return null;
                    return layout.case[r] + (case_places[r][x.case] orelse return null);
                },
                .otherwise => |r| {
                    if (comptime tables.routes.len == 0) unreachable;
                    return layout.otherwise + (otherwise_places[@backingInt(r)] orelse return null);
                },
                .asked => |e| return layout.asked + @backingInt(e),
                .result => |e| return layout.result + @backingInt(e),
                .failed => |e| return layout.failed + @backingInt(e),
                .stale => |e| {
                    if (comptime !has_effects) unreachable;
                    return layout.stale + (stale_effects.at[@backingInt(e)] orelse return null);
                },
                .ended => |o| return layout.ended + @backingInt(o),
                .op_error => |x| {
                    if (comptime !has_operations) unreachable;
                    const o = @backingInt(x.op);
                    for (op_routed[o], 0..) |e, k| if (errorOf(e) == x.@"error") return layout.op_error[o] + k;
                    return null;
                },
                .kind_error => |x| {
                    const i = @backingInt(x.kind);
                    for (kind_routed[i], 0..) |e, k| if (errorOf(e) == x.@"error") return layout.kind_error[i] + k;
                    return null;
                },
                .machine_error => |x| {
                    for (machine_routed, 0..) |e, k| if (errorOf(e) == x) return layout.machine_error + k;
                    return null;
                },
                .task => |t| return layout.task + @backingInt(t),
                .notification => |k| return layout.notification + @backingInt(k),
                .changed => return layout.changed,
                .valid => |f| return layout.valid + @backingInt(f),
                .source_on => |s| return layout.source_on + @backingInt(s),
                .source_off => |s| return layout.source_off + @backingInt(s),
                .source_twice => |s| {
                    if (comptime !has_sources) unreachable;
                    return layout.source_twice + (twice_sources.at[@backingInt(s)] orelse return null);
                },
                .source_ended => |s| {
                    if (comptime !has_sources) unreachable;
                    return layout.source_ended + (ended_sources.at[@backingInt(s)] orelse return null);
                },
                .while_running => |t| {
                    if (comptime tables.tasks.len == 0) unreachable;
                    return layout.while_running + (once_more_tasks.at[@backingInt(t)] orelse return null);
                },
                .once_more => |t| {
                    if (comptime tables.tasks.len == 0) unreachable;
                    return layout.once_more + (once_more_tasks.at[@backingInt(t)] orelse return null);
                },
                .reason => |x| {
                    if (comptime !M.has_reasons) unreachable;
                    return layout.reason[@backingInt(x.view)] + (reasonPlace(x.view, x.reason) orelse return null);
                },
                .quitting => return if (can_wait_to_quit) layout.quitting else null,
                .quit_called => return if (can_decide) layout.quit_called else null,
                .quit_withdrawn => return if (can_withdraw) layout.quit_withdrawn else null,
                .turn_waited => |t| return layout.turn_waited + @backingInt(t),
                .window_opened => |k| return layout.window_opened +
                    (window_targets.opened.at[@backingInt(k)] orelse return null),
                .window_closed => |k| return layout.window_closed +
                    (window_targets.closed.at[@backingInt(k)] orelse return null),
                .window_reopened => |k| return layout.window_reopened +
                    (window_targets.reopened.at[@backingInt(k)] orelse return null),
                .closing => |k| return layout.closing + (window_targets.closing.at[@backingInt(k)] orelse return null),
                .question => |x| return layout.question + (questionPlace(x) orelse return null),
                .answered => |x| return layout.answered + (questionPlace(x) orelse return null),
                .question_cancelled => |x| return layout.question_cancelled + (questionPlace(x) orelse return null),
                .sometimes => |s| return layout.sometimes + @backingInt(s),
            }
        }

        /// The answers of the projections in an open window, or in none for null, which a
        /// condition the simulator tries reads.
        const Answers = struct {
            rt: *Rt,
            window: ?u64,

            pub fn answer(x: Answers, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
                return x.rt.answer(x.window, p, argument);
            }
        };

        /// What the app core gives the actions of an open view of an open window, the top one
        /// where `at` is null, which a condition the simulator tries reads.
        const Given = struct {
            rt: *Rt,
            window: u64,
            at: ?usize = null,

            pub fn of(x: Given, comptime view: ?M.View, comptime action: M.Action) M.GivenOf(view, action) {
                if (view) |v| if (x.at) |i| return x.rt.givenAt(x.window, i, v, action);
                return x.rt.givenOf(x.window, view, action);
            }
        };

        /// The live state of an open window, which a condition the simulator tries reads with
        /// `.window`.
        const WindowCx = struct {
            rt: *Rt,
            window: u64,

            pub fn state(x: WindowCx) *const M.WindowState {
                return x.rt.stateOfWindow(x.window);
            }
        };

        /// The point the runtime's probe was told of.
        fn pointOf(way: Rt.Way) ?Point {
            return switch (way) {
                .window_opened => |k| .{ .window_opened = k },
                .window_closed => |k| .{ .window_closed = k },
                .window_reopened => |k| .{ .window_reopened = k },
                .closing => |k| .{ .closing = k },
                .case => |x| .{ .case = .{ .route = x.route, .case = x.case } },
                .otherwise => |r| .{ .otherwise = r },
                .op_error => |x| .{ .op_error = .{ .op = x.op, .@"error" = ownError(x.op, x.route) } },
                .kind_error => |x| .{ .kind_error = .{ .kind = x.kind, .@"error" = kindError(x.kind, x.route) } },
                .machine_error => |x| .{ .machine_error = machineError(x.route) },
                .ended => |o| .{ .ended = o },
                .source_on => |s| .{ .source_on = s },
                .source_off => |s| .{ .source_off = s },
                .source_twice => |s| .{ .source_twice = s },
                .while_running => |t| .{ .while_running = t },
                .once_more => |t| .{ .once_more = t },
                .quitting => .quitting,
                .quit_called => .quit_called,
                .quit_withdrawn => .quit_withdrawn,
                .turn_waited => |t| .{ .turn_waited = t },
                .question => |x| .{ .question = x },
                .answered => |x| .{ .answered = x },
                .question_cancelled => |x| .{ .question_cancelled = x },
                .sometimes => |s| .{ .sometimes = s },
                .made, .stepping, .released, .unrouted_error, .marked, .stopped => null,
            };
        }

        /// For each point of `points`, whether it was reached: what a session through a host
        /// reached (`Course.reached`), or the replay of its history, or many of them together.
        pub const PointSet = struct {
            at: [layout.len]bool = @splat(false),

            /// Was `p` reached? False for a point the machine has not.
            pub fn has(set: *const PointSet, p: Point) bool {
                return set.at[pointIndex(p) orelse return false];
            }

            /// How many points were reached.
            pub fn count(set: *const PointSet) usize {
                return std.mem.count(bool, &set.at, &.{true});
            }

            /// Adds the points of `other`.
            pub fn add(set: *PointSet, other: *const PointSet) void {
                for (&set.at, other.at) |*to, from| to.* = to.* or from;
            }

            pub fn eql(set: *const PointSet, other: *const PointSet) bool {
                return std.mem.eql(bool, &set.at, &other.at);
            }

            /// Adds `p`, where the machine has such a point.
            pub fn put(set: *PointSet, p: Point) void {
                if (pointIndex(p)) |i| set.at[i] = true;
            }
        };

        /// A turn of a session through a host on a scheduler: where the session comes to choose
        /// its next message with `at` messages chosen, its generator, its features and the
        /// scheduler's generator become those of `seed`, and from there it prefers what `known`
        /// does not hold, where it holds something. The first turn of a session is at 0, and its
        /// seed is the one the session starts with, of which the world's seed and the effects it
        /// answers as the shell are drawn too; the session answers those `known.shells` of each
        /// turn names as the shell as well, from its start. A list of turns, each after the first
        /// at a place later than the one before, or the second at 0 too, gives a session its
        /// course (`courseTurns`); a turn at a place the session never comes to, as at its end,
        /// names nothing else.
        pub const Turn = struct {
            at: usize,
            seed: u64,
            /// What an exploration had reached as the round began that made the turn: the
            /// session prefers what neither it nor the session reached, from the turn to the
            /// next. Null for a session that prefers nothing.
            known: ?*const Known = null,

            /// Each turn's place and seed, and whether it prefers what was not reached.
            pub fn writeList(turns: []const Turn, w: *std.Io.Writer) std.Io.Writer.Error!void {
                try w.writeAll("&.{");
                for (turns, 0..) |t, i| {
                    try w.print("{s} .{{ .at = {d}, .seed = {d}{s} }}", .{
                        if (i == 0) "" else ",",
                        t.at,
                        t.seed,
                        if (t.known == null) "" else ", .known = (what its round knew)",
                    });
                }
                try w.writeAll(" }");
            }
        };

        /// A prefix of an exploration of sessions through a host (`exploreScheduled`): the
        /// session of `turns` up to where it comes to choose its next message with `at`
        /// messages chosen, after the steps of the maker's script `script` where it names one
        /// (`Script`), whose seed is then that of the first turn. The session of `turns` with a
        /// budget of `at` messages reaches what the prefix reached; a round that goes on from it
        /// is the session of `turns` and one more turn at `at`, of a seed of the round's and what
        /// the exploration knew as it began.
        pub const Prefix = struct {
            /// The place of the script in the maker's `scripts`, null for none.
            script: ?u32 = null,
            turns: []const Turn,
            at: usize,
            /// How many messages a round from it replays before its place: those its script
            /// sends and `at`. Of two prefixes, the one that replays fewer is the shorter.
            replays: usize,
        };

        /// A script: the steps of a session named by what they are, not by seeds, which a
        /// session takes in order from its start before it chooses anything (`courseScript`).
        /// The world answers them as it answers any session, through a host on a scheduler, with
        /// every invariant checked after every event. A step is taken once the session's last
        /// message was answered; one that can't be taken then waits while an executor's outcome
        /// is still to come, and fails the session otherwise, naming the step and what was shown
        /// instead. Its session is that of the seed `seed`, of which the world's seed, the
        /// effects it answers as the shell, the order of the scheduler and the values the
        /// simulator makes for a step are drawn: the same script takes the same course. It plays
        /// the shell for each effect a step names, from its start, and an effect a step holds
        /// stays in flight past the script (`Step.hold`). After its last step, once
        /// that is answered, the session chooses as a session of the seed does; an exploration
        /// goes on from there (`exploreScheduled`, the maker's `scripts`).
        pub const Script = struct {
            /// What it brings a session to, as a failure and a violation name it.
            name: []const u8,
            seed: u64 = 0,
            steps: []const Step,

            /// How many messages its steps send at most: each but `settle`, `hold` and `check`.
            pub fn messages(script: *const Script) usize {
                var n: usize = 0;
                for (script.steps) |step| n += @intFromBool(step != .settle and step != .hold and step != .check);
                return n;
            }
        };

        /// A step of a script (`Script`).
        pub const Step = union(enum) {
            /// Sends an action offered in the top view of a window, the newest of `window`'s
            /// kind, or of any, that offers it, or by the app.
            send: Send,
            /// Edits the form of an open view of a window, the newest of `window`'s kind, or of
            /// any, that has it open, with the fields given.
            edit: Maybe(Edit, has_forms),
            /// Edits every field of the form, each with a value of the simulator's maker: what
            /// the world says a user could pick, or one made from the field's type.
            fill: Maybe(Fill, has_forms),
            /// The effect, which a call asked for, ends as `end` says: the session holds it as
            /// the shell until this step.
            effect: Maybe(Ending, has_effects),
            /// The effect, which a call asked for, stays in flight: the session holds it as the
            /// shell past this step, and past the script, until it chooses to end it, as it
            /// chooses for any effect of the shell's it holds. A script that ends a step of a
            /// call (`effect`) and then holds the next leaves the call parked where a report late
            /// for the step it left reaches the runtime, to be refused as stale.
            hold: Maybe(M.Effect, has_effects),
            /// The world changes from outside: as its `disturb` changes it with a generator of a
            /// seed, or as the case of its `Change` the step names, which its `disturbAs` makes
            /// (`Change`). One that leaves the world as it was can't be taken.
            change: Change,
            /// Goes on until nothing comes by itself: no executor's outcome is to come, and every
            /// message of the session's was answered. A call that waits for the person waits on.
            settle,
            /// What must hold here: a check the script supplies, of the world, the runtime and
            /// what the last event showed. One that fails, once no executor's outcome is to
            /// come, fails the session as a step that can't be taken does. It sends nothing.
            check: Check,

            pub fn format(step: Step, w: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (step) {
                    .send => |x| {
                        try w.print("send {t}", .{x.action});
                        if (x.payload != null) try w.writeAll(" with its payload");
                    },
                    .edit => |x| if (comptime has_forms)
                        try w.print("edit {t}", .{std.meta.activeTag(x.fields)})
                    else
                        unreachable,
                    .fill => |x| if (comptime has_forms) try w.print("fill {t}", .{x.form}) else unreachable,
                    .effect => |x| if (comptime has_effects) {
                        try w.print("end {t} ", .{x.effect});
                        switch (x.end) {
                            .result => try w.writeAll("with its result"),
                            .aim => |aim| try w.print("as case {d} of the world's Aim", .{aim}),
                            .fail => |err| try w.print("with {t}", .{err}),
                        }
                    } else unreachable,
                    .hold => |effect| if (comptime has_effects) try w.print("hold {t}", .{effect}) else unreachable,
                    .change => |change| try w.print("change from outside, {f}", .{change}),
                    .settle => try w.writeAll("settle"),
                    .check => |x| try w.print("check that {s}", .{x.what}),
                }
            }
        };

        /// A change from outside, as a step of a script and an entry of a history name it: the
        /// world's `disturb` with a generator of a seed, or a case of the world's `Change` by its
        /// number, which the world's `disturbAs` makes (`Change.as`, `World.of`).
        pub const Change = union(enum) {
            seed: u64,
            named: u16,

            /// The case `change` of the world's `Change`.
            pub fn as(change: anytype) Change {
                return .{ .named = @backingInt(change) };
            }

            pub fn format(change: Change, w: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (change) {
                    .seed => |seed| try w.print("seed {d}", .{seed}),
                    .named => |n| try w.print("case {d} of the world's Change", .{n}),
                }
            }
        };

        /// What must hold where a script takes the step (`Step.check`).
        pub const Check = struct {
            /// What must hold, as a failure names it: "the window is open".
            what: []const u8,
            /// Null where it holds; else what is otherwise, in words allocated in the arena it is
            /// handed. `world` is what the world wraps (`World.ptr`): the maker's own type.
            problem: *const fn (
                arena: Allocator,
                world: *anyopaque,
                rt: *Rt,
                shown: *const Shown,
            ) Allocator.Error!?[]const u8,
        };

        /// An action a script sends, and the payload it sends, or null for one of the
        /// simulator's maker of values.
        pub const Send = struct {
            action: M.Action,
            window: ?M.WindowKind = null,
            payload: ?M.Payload = null,
        };

        /// An edit a script sends.
        pub const Edit = struct {
            fields: M.Fields,
            window: ?M.WindowKind = null,
        };

        /// A form a script fills with values of the simulator's maker.
        pub const Fill = struct {
            form: M.Form,
            window: ?M.WindowKind = null,
        };

        /// How a script ends an effect a call asked for.
        pub const Ending = struct {
            effect: M.Effect,
            end: Finish = .result,
        };

        /// How a script ends an effect: with what the world's `execute` gives, aimed at a case of
        /// the world's `Aim` by its number (`Finish.as`), where the world must give it, or failed
        /// with an error an executor fails with, whose data the world's `fail` makes.
        pub const Finish = union(enum) {
            result,
            aim: u16,
            fail: M.Error,

            /// Aimed at `aim`, a case of the world's `Aim`.
            pub fn as(aim: anytype) Finish {
                return .{ .aim = @backingInt(aim) };
            }
        };

        /// What an exploration had reached as a round began (`Turn.known`): the points, but
        /// those the maker names, for each effect and error whether the effect ended with the
        /// error, and for each operation the ends of the world's `Aim` its calls' effects ended as.
        pub const Known = struct {
            points: std.bit_set.Static(layout.len) = .empty,
            tried: std.bit_set.Static(effect_count * error_count) = .empty,
            /// For each source and error, and none, whether a run of the source ended by itself
            /// with it (`endIndex`).
            ended: std.bit_set.Static(source_count * (error_count + 1)) = .empty,
            /// Where the round aims at one, an effect no report was late for yet, drawn as the
            /// round began among those a call was seen to go on from, but those a call of the
            /// prefix's session asked for before the turn's place (`Explorer.knownNow`): what the
            /// turn aims a late report at. A session plays the shell for those of each of its turns
            /// from its start (`Session.shells`), as a report is late only for a step the shell
            /// ran.
            shells: std.bit_set.Static(effect_count) = .empty,
            /// For each operation, of a task's call or another, and case of the world's `Aim`,
            /// whether an effect of such a call ended as it (`aimIndex`).
            aimed: std.bit_set.Static(aim_slots) = .empty,
            /// The turn is directed (`Budget.directed`): where no action in view is one the session
            /// prefers, it sends one that leads nearer, in the machine's graph of views, to a view
            /// where something is not reached yet (`Simulator.toward`), and it fails an effect
            /// with an error whose route leads nearer than the call's end (`Simulator.errorsToward`).
            directed: bool = false,
        };

        /// The operation of a call, and whether it is a task's: a task's call goes otherwise
        /// than one of the person's, as it never asks, so an end of its effect counts apart.
        pub const Caller = struct { op: M.Operation, task: bool };

        /// Room for whether a call of each operation, of a task or not, ended an effect as each
        /// case of an `Aim`.
        const aim_slots = tables.operations.len * 2 * max_aims;

        fn aimIndex(caller: Caller, aim: u16) usize {
            if (comptime !has_operations) unreachable;
            return (@as(usize, @backingInt(caller.op)) * 2 + @intFromBool(caller.task)) * max_aims + aim;
        }

        fn ownError(op: M.Operation, route: m.Index) ?M.Error {
            if (comptime !has_operations) unreachable;
            return errorOf(tables.operations[@backingInt(op)].errors[route].@"error");
        }

        fn kindError(kind: M.WindowKind, route: m.Index) ?M.Error {
            return errorOf(tables.windows[@backingInt(kind)].errors[route].@"error");
        }

        fn machineError(route: m.Index) ?M.Error {
            if (comptime tables.errors.len == 0) unreachable;
            return errorOf(tables.errors[route].@"error");
        }

        /// Where a value the simulator makes goes, beside the name of its
        /// field: the payload of an action, a field of a form, or the data
        /// of a progress report of an effect. A field of a struct inside one
        /// is named by its own name, in the same place, and the value of a
        /// case of a union by the name of the case.
        pub const Place = union(enum) {
            payload: M.Action,
            form: M.Form,
            progress: M.Effect,
        };

        /// An effect as `execute` runs it: the call that asks for it, whose
        /// `effect` it is, and the error it ends with, which `fail` sets, as
        /// `Job.fail` of a host does.
        pub const Job = struct {
            request: *const Request,
            failure: ?OpError = null,
            /// The executor was told to stop by the time the effect began, as a host tells a
            /// job: its call stops, its window closing or the app quitting, which a marked
            /// request says (`Request.stopping`), or it is cancelling, or a newer call
            /// replaced it. What stopping means is the world's, as it is an executor's: it ends
            /// the effect with `Cancelled` (`job.fail(.Cancelled, cause)`), or runs it to its end.
            told_to_stop: bool = false,
            /// The end a session aims the effect at, and the end the world says it gave: each a
            /// case of the world's `Aim`, by its number (`aimedAt`, `endAs`).
            aiming: Aiming = .{},

            /// The case of the world's `Aim` the session aims the effect at, null for none: the
            /// world gives that end where it can, as by its own coin.
            pub fn aimedAt(job: *const Job, comptime Aim: type) ?Aim {
                const n = job.aiming.aim orelse return null;
                return @fromBackingInt(@intCast(n));
            }

            /// The effect ends as `aim`, a case of the world's `Aim`: whether a session aimed it
            /// there or the world's own coin chose it.
            pub fn endAs(job: *Job, aim: anytype) void {
                job.aiming.ended_as = @backingInt(aim);
            }

            /// Ends the effect with an error: `return job.fail(err, cause)`
            /// from `execute`, with the failure `OpError.of(err, cause)`. The
            /// cause and what the data points to are built in the arena
            /// `execute` is given.
            pub fn fail(job: *Job, err: anytype, cause: []const u8) error{OpFailed} {
                job.failure = .of(err, cause);
                return error.OpFailed;
            }
        };

        /// What a session aims an effect's end at, and what the world says it gave: each a case of
        /// the world's `Aim` by its number, null for none (`World.of`, `Job.aimedAt`, `Job.endAs`).
        pub const Aiming = struct { aim: ?u16 = null, ended_as: ?u16 = null };

        /// The most cases a world's `Aim` has.
        pub const max_aims = 16;

        /// The errors of `error_data` an executor fails with, whose data the world's `fail`
        /// makes: those that are not among the `core_errors`, which only the app core raises.
        pub const executor_data_errors: []const M.DataError = blk: {
            var out: []const M.DataError = &.{};
            for (std.enums.values(M.DataError)) |err| {
                if (isExecutorDataError(err)) out = out ++ .{err};
            }
            break :blk out;
        };

        fn isExecutorDataError(err: M.DataError) bool {
            return M.reportable(@field(M.Error, @tagName(err)));
        }

        /// The error of `executor_data_errors` that `name` is, null for none.
        fn executorDataError(name: M.Error) ?M.DataError {
            return if (M.reportable(name)) M.dataError(name) else null;
        }

        /// What the simulator needs to know about a project: its executor,
        /// the values a user could pick, the seed of what it does at random,
        /// how the world changes from outside, what a run of a source posts, and the project's own
        /// invariants. Build one with `World.of(&impl)`.
        /// These hooks may fail, unlike those of the app core: an error other
        /// than `OutOfMemory` is a violation, except in `execute`, where it
        /// is the error `Internal` of the request.
        pub const World = struct {
            ptr: *anyopaque,
            vtable: *const VTable,
            /// It has the hook `left`.
            leaves: bool = false,
            /// It has the hook `calls`.
            takes_calls: bool = false,
            /// It has the hook `ended`: a run may end with an error that carries data.
            ends_with_data: bool = false,
            /// For each effect, the cases of its `Aim` a session may aim it at, a bit each by
            /// number: none where it declares no `Aim`.
            aims: *const [effect_count]u16 = &no_aims,
            /// The cases of its `Change`, which a script names: none where it declares no
            /// `Change`.
            changes: usize = 0,
            /// What each of its `measures` measures and is held against, in their order: none
            /// where it declares none.
            measures: []const MeasureName = &.{},
            /// How much its measures without a bound may grow, where it declares one.
            growth: ?Growth = null,

            const no_aims: [effect_count]u16 = @splat(0);

            pub const MeasureName = struct { name: []const u8, against: []const u8, bound: ?Bound = null };
            /// A measure's value and the value of what it is held against, read after a check.
            pub const Sample = struct { value: u64, shown: u64 };

            /// Whether the world names `change`: a seed for its `disturb`, or a case of its
            /// `Change`.
            pub fn names(world: *const World, change: Change) bool {
                return switch (change) {
                    .seed => true,
                    .named => |n| n < world.changes,
                };
            }

            /// Changes the world from outside, as `change` says: its `disturb` with a generator
            /// of the seed, or its `disturbAs` with the case of its `Change`, which it names.
            fn disturbBy(world: *const World, a: Allocator, change: Change) anyerror!Disturbed {
                switch (change) {
                    .seed => |seed| {
                        var prng: std.Random.DefaultPrng = .init(seed);
                        return world.vtable.disturb(a, world.ptr, prng.random());
                    },
                    .named => |n| return world.vtable.disturb_as(a, world.ptr, n),
                }
            }

            pub const VTable = struct {
                execute: *const fn (Allocator, *anyopaque, *const Request, bool, *Aiming) anyerror!Outcome,
                candidates: *const fn (
                    Allocator,
                    *anyopaque,
                    Place,
                    []const u8,
                    ?*const OpenWindow,
                ) anyerror!?Candidates,
                begin: *const fn (*anyopaque, u64) anyerror!void,
                disturb: *const fn (Allocator, *anyopaque, std.Random) anyerror!Disturbed,
                disturb_as: *const fn (Allocator, *anyopaque, u16) anyerror!Disturbed,
                fail: *const fn (Allocator, *anyopaque, *const Request, M.Error) anyerror!?OpError,
                check: *const fn (*anyopaque, *const Simulator, *const Shown, *Problems) anyerror!void,
                check_step: *const fn (
                    *anyopaque,
                    *const Simulator,
                    *const Shown,
                    *const Shown,
                    *Problems,
                ) anyerror!void,
                post: *const fn (Allocator, *anyopaque, Rt.Run, std.Random) anyerror!?Posted,
                left: *const fn (Allocator, *anyopaque, *const Request, OpError, std.Random) anyerror!void,
                calls: *const fn (*anyopaque, []const Rt.InTurn) anyerror!void,
                ended: *const fn (Allocator, *anyopaque, Rt.Run, M.Error) anyerror!?OpError,
                measure: *const fn (*anyopaque, usize, *const Work) Sample,
            };

            /// Wraps a pointer to an implementation. Each hook about an
            /// effect or an error takes it as a `comptime` parameter and
            /// gets and returns its types, as the hooks of an app core do.
            /// It declares, where the machine needs them:
            /// - `execute(arena, comptime effect, job: *Job) !M.ResultOf(effect)`: the executor
            ///   of one effect, which `job.request.effect` holds with its request. It runs when
            ///   the effect finishes, which may be many messages after it was asked for, and
            ///   fails it with `job.fail`. Required if an effect has a result type; without it,
            ///   an effect without one ends with no result. It reads the effect's request
            ///   (`job.request.effect`), the call's subject (`job.request.subject`), whether it was
            ///   told to stop (`job.told_to_stop`) and the world,
            ///   and nothing else, as a host's executor does: not the rest of the call, not the
            ///   runtime and not the app core. In a hosted session (`simulateHosted`) it runs on
            ///   a thread of the host's, while the core thread runs the runtime and the app core,
            ///   or on the core thread where the session runs the effect as the shell, before the
            ///   event of the message that asked for it or after, and the rest of the call is
            ///   blank but for its id and its `step`; what it needs to know of the calls, the
            ///   world keeps from `calls`.
            /// - `fail(arena, comptime err: M.DataError, request) !?M.DataOf(err)`: the data of
            ///   the error `err` an executor would report for the effect `request` waits for, or
            ///   null if it couldn't fail with it now (the effect is then not failed). Asked only
            ///   for an error an executor fails with (`executor_data_errors`), not for one of the
            ///   `core_errors`. Required if an error of `error_data` is one an executor fails
            ///   with. An error without data needs nothing: the simulator fails with its name
            ///   and the cause "simulated".
            /// And any of:
            /// - `candidates(arena, place: Place, field, window: ?*const Rt.OpenWindow) !?Candidates`:
            ///   the values a user could pick for the field `field` at `place`, e.g. the changed
            ///   paths for the `path` of a payload. `window` is the window of the place, as the
            ///   last event shows it: the one the action is sent to, null for one sent to the
            ///   app; the one of the form; the one the call was made in, null for one made in no
            ///   window. Empty if there are none right now (the action or the edit is then
            ///   skipped, and an edit of a whole form leaves the field out); null if the field
            ///   means nothing special there (the simulator then makes a value up from the
            ///   type). A number the field's type can't hold is a violation. Default: null.
            /// - `begin(seed) !void`: the session starts, before the runtime does. `seed` is the
            ///   world's own: a world that behaves randomly seeds its generator with it and
            ///   draws from that for the state it starts in and in `execute`, and from nothing
            ///   else, so the steps of a session replay to the same course. `candidates`, and a
            ///   `fail` that returns null, run while a message is chosen and not when its step
            ///   is replayed: what they do at random they work out from the seed, without
            ///   moving a generator on. Default: nothing.
            /// - `disturb(arena, random) !Disturbed`: changes the world outside the app, and says
            ///   whether it did and what the core is told of it: `.unchanged`, `.changed` for a
            ///   change the core is told nothing of, or `.notified` with the notification. A
            ///   change, with a notification or none, is a step, which a replay makes again, and
            ///   the invariants are checked after it. `random` is the step's own, not the
            ///   world's. Default: `.unchanged`.
            /// - `Change`, an enum, and `disturbAs(arena, change: Change) !Disturbed`: the changes
            ///   from outside the world names, which a script's step names by what they are
            ///   (`Step.change`, `Change.as`), where a seed of `disturb` would only stand for one.
            ///   `disturbAs` makes the change it is handed, from the world's state and nothing at
            ///   random, and says as `disturb` does what it did: `.unchanged` where it can't be
            ///   made now, which the step can't take. A replay hands it the same case. Default:
            ///   none, and a script names no change but by a seed.
            /// - `check(sim, shown: *const Rt.Shown, problems) !void`: the project's invariants.
            ///   `shown` is the last event, with every open window, none at all among its states,
            ///   and a window with no view while its own blocking call runs; the `stack` of a
            ///   window has an entry with the view model of each open view, so an invariant holds
            ///   a view under another to the world as it holds the top one. `sim.quiet()` is true when
            ///   no request is in flight and every message sent was handled; `sim.settled()` when
            ///   every message sent was handled, which in a hosted session holds once the core got
            ///   what the world's `disturb` and `post` gave. It runs on the core thread, and holds
            ///   in any order of the host's threads.
            /// - `checkStep(sim, before: *const Rt.Shown, after: *const Rt.Shown, problems) !void`:
            ///   the project's properties of a step, which hold of two pictures: `before` is the one
            ///   the check before saw, `after` the one this check sees, each as `check` gets it.
            ///   It runs after `check`, wherever a check sees a picture newer than the one
            ///   before: after an event that shows one, at the session's end and in a replay of a
            ///   history, where the history's checks are. Not at the first check, which has
            ///   nothing before it. Several messages may come between two checks: a property says
            ///   what may change over any number of them. Its problems are a violation as a
            ///   check's are. Default: nothing.
            /// - `post(arena, comptime source, request: M.SourceRequestOf(source), random)
            ///   !?Posted`: what a run of the source that is on posts now, a notification of a
            ///   kind its source names or one of its tasks, or null for nothing. `random` is the
            ///   step's own. It may declare `run: u64` before `random`, the id of the run it posts
            ///   for, which a world that keeps what reached the core goes by. A source
            ///   `uim.host.every` runs posts its one kind or task without asking, but for a kind
            ///   that carries a time, a `uim.Instant`: the world says what that run posts, and so
            ///   gives the time, which it keeps for its fakes to stamp with. Default: null.
            /// - `left(arena, comptime effect, job: *Job, failure: OpError, random) !void`: what
            ///   the effect `job.request.effect` holds left of its work, where the simulator fails
            ///   it with `failure` or its call is cancelled, called before the call is handed the
            ///   failure: an executor that fails or is stopped may have done some of it. `random`
            ///   is the step's own. Not called for a failure `execute` reports, which leaves what
            ///   `execute` did. Default: the world is left as it was.
            /// - `calls(held: []const Rt.InTurn) !void`: the calls the runtime holds, each with
            ///   where it is in the turn of its subject and in that of its effect, which `execute`,
            ///   `disturb`, `post` and `left` may go by: the world copies what it keeps of them,
            ///   which are the runtime's and valid only during the hook. The simulator hands them before each of those
            ///   hooks, and a hosted session as each message ends, with what the core thread saw
            ///   last. Default: nothing.
            /// - `ended(arena, comptime source, request: M.SourceRequestOf(source), comptime err:
            ///   M.DataError) !?M.DataOf(err)`: the data of the error `err` a runner of the run of
            ///   `source` for `request`, which is on, would end it with, or null if it couldn't end
            ///   with it now (the run is then not ended). It reads the world and changes nothing,
            ///   and answers the same when the end is replayed, as `fail` does. Asked only for an
            ///   error an executor fails with (`executor_data_errors`). Default: none, and the
            ///   simulator ends no run with an error that carries data. An error without data needs
            ///   nothing: the simulator ends a run with its name and the cause "simulated".
            /// - `Aim`, an enum of at most `max_aims` cases, and `aims(comptime effect) []const
            ///   Aim`: the ends of an effect, among those of its result, that a session of an
            ///   exploration may aim it at, as it aims at an error the effect never ended with,
            ///   such as a result that leads the app core to ask the person. `execute` reads the
            ///   aim (`job.aimedAt(Aim)`) and gives that end where it can, and says by
            ///   `job.endAs(aim)` that it gave one, aimed or by its own coin: a session aims a
            ///   call of an operation at an end no call of that operation was seen to give. The
            ///   aim is the session's, and a replay hands `execute` the same. Default: none, and
            ///   no effect is aimed.
            /// - `measures`, a list of `uim.sim.Measure(T)`, and `growth`, a `uim.sim.Growth`:
            ///   numbers it reads of its app and of the work of the events since the last check
            ///   (`Work`) after each check, each held against one of what the app shows, and how
            ///   much a measure may grow over a window of checks while what it is held against
            ///   stays as large (`Growth`), or, for one with a `Bound`, how much it may be against
            ///   it at each check. `growth` is declared where a measure has no bound. A measure
            ///   reads the world and what it holds, on the core thread, and changes nothing; it
            ///   reads what the messages of the session made, so a replay of its history reads
            ///   the same. Default: none, and nothing is measured.
            pub fn of(impl: anytype) World {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime {
                    const results = @typeInfo(M.Result).@"union";
                    if (!@hasDecl(T, "execute")) for (results.field_names, results.field_types) |name, R| {
                        if (R != void) @compileError(@typeName(T) ++ " has no `execute` hook for " ++ name ++
                            ", which has a result type");
                    };
                    if (!@hasDecl(T, "fail") and executor_data_errors.len != 0)
                        @compileError(@typeName(T) ++ " has no `fail` hook, which makes the data of " ++
                            @tagName(executor_data_errors[0]) ++ ", an error of error_data an executor fails with");
                    if (@hasDecl(T, "Change") != @hasDecl(T, "disturbAs"))
                        @compileError(@typeName(T) ++ " declares one of `Change` and `disturbAs` without the other");
                    if (@hasDecl(T, "growth") and !@hasDecl(T, "measures"))
                        @compileError(@typeName(T) ++ " declares `growth` without `measures`");
                    if (@hasDecl(T, "measures") and !@hasDecl(T, "growth")) for (T.measures) |measured| {
                        if (measured.bound == null) @compileError(@typeName(T) ++ " declares the measure \"" ++
                            measured.name ++ "\" without a bound, and no `growth`");
                    };
                    if (@hasDecl(T, "growth") and T.growth.window < 8)
                        @compileError(@typeName(T) ++ ".growth.window is less than 8 checks");
                }
                const Wrap = struct {
                    fn self(p: *anyopaque) *T {
                        return @ptrCast(@alignCast(p));
                    }
                    fn execute(
                        a: Allocator,
                        p: *anyopaque,
                        request: *const Request,
                        told: bool,
                        aiming: *Aiming,
                    ) anyerror!Outcome {
                        if (comptime !has_effects) unreachable;
                        switch (request.waitsFor().?) {
                            inline else => |effect| {
                                const name = @tagName(effect);
                                if (comptime !@hasDecl(T, "execute"))
                                    return .{ .result = @unionInit(M.Result, name, {}) };
                                var job: Job = .{ .request = request, .told_to_stop = told, .aiming = aiming.* };
                                defer aiming.ended_as = job.aiming.ended_as;
                                const result: M.ResultOf(effect) = self(p).execute(a, effect, &job) catch |e| {
                                    const reported: anyerror = e;
                                    if (reported == error.OpFailed) if (job.failure) |f| return .{ .failure = f };
                                    return e;
                                };
                                return .{ .result = @unionInit(M.Result, name, result) };
                            },
                        }
                    }
                    fn candidates(
                        a: Allocator,
                        p: *anyopaque,
                        place: Place,
                        field: []const u8,
                        window: ?*const OpenWindow,
                    ) anyerror!?Candidates {
                        return if (@hasDecl(T, "candidates")) self(p).candidates(a, place, field, window) else null;
                    }
                    fn begin(p: *anyopaque, seed: u64) anyerror!void {
                        if (@hasDecl(T, "begin")) return self(p).begin(seed);
                    }
                    fn disturb(a: Allocator, p: *anyopaque, random: std.Random) anyerror!Disturbed {
                        return if (@hasDecl(T, "disturb")) self(p).disturb(a, random) else .unchanged;
                    }
                    fn disturbAs(a: Allocator, p: *anyopaque, n: u16) anyerror!Disturbed {
                        if (comptime !@hasDecl(T, "Change")) unreachable;
                        const change = std.enums.fromInt(T.Change, n) orelse unreachable;
                        return self(p).disturbAs(a, change);
                    }
                    fn fail(
                        a: Allocator,
                        p: *anyopaque,
                        request: *const Request,
                        error_name: M.Error,
                    ) anyerror!?OpError {
                        // The simulator fails an effect only with an error an executor fails with.
                        const plain: OpError = .{ .name = error_name, .cause = "simulated" };
                        if (comptime executor_data_errors.len == 0) return plain;
                        switch (executorDataError(error_name) orelse return plain) {
                            inline else => |err| {
                                if (comptime !isExecutorDataError(err)) unreachable;
                                const made: ?M.DataOf(err) = try self(p).fail(a, err, request);
                                const data = @unionInit(M.Failure, @tagName(err), made orelse return null);
                                return .{ .name = error_name, .cause = "simulated", .data = data };
                            },
                        }
                    }
                    fn check(
                        p: *anyopaque,
                        sim: *const Simulator,
                        shown: *const Shown,
                        problems: *Problems,
                    ) anyerror!void {
                        if (@hasDecl(T, "check")) return self(p).check(sim, shown, problems);
                    }
                    fn checkStep(
                        p: *anyopaque,
                        sim: *const Simulator,
                        before: *const Shown,
                        after: *const Shown,
                        problems: *Problems,
                    ) anyerror!void {
                        if (@hasDecl(T, "checkStep")) return self(p).checkStep(sim, before, after, problems);
                    }
                    fn post(a: Allocator, p: *anyopaque, run: Rt.Run, random: std.Random) anyerror!?Posted {
                        if (comptime !has_sources or !@hasDecl(T, "post")) return null;
                        switch (run.request) {
                            inline else => |request, source| return if (comptime postTakesRun(T))
                                self(p).post(a, source, request, run.id, random)
                            else
                                self(p).post(a, source, request, random),
                        }
                    }
                    fn left(
                        a: Allocator,
                        p: *anyopaque,
                        request: *const Request,
                        failure: OpError,
                        random: std.Random,
                    ) anyerror!void {
                        if (comptime !has_effects or !@hasDecl(T, "left")) return;
                        switch (request.waitsFor().?) {
                            inline else => |effect| {
                                var job: Job = .{ .request = request };
                                return self(p).left(a, effect, &job, failure, random);
                            },
                        }
                    }
                    fn calls(p: *anyopaque, held: []const Rt.InTurn) anyerror!void {
                        if (@hasDecl(T, "calls")) return self(p).calls(held);
                    }
                    fn ended(a: Allocator, p: *anyopaque, run: Rt.Run, error_name: M.Error) anyerror!?OpError {
                        if (comptime !has_sources) unreachable;
                        // The simulator ends a run only with an error an executor fails with.
                        const plain: OpError = .{ .name = error_name, .cause = "simulated" };
                        if (comptime executor_data_errors.len == 0) return plain;
                        switch (executorDataError(error_name) orelse return plain) {
                            inline else => |err| {
                                if (comptime !isExecutorDataError(err)) unreachable;
                                if (comptime !@hasDecl(T, "ended")) return null;
                                const made: ?M.DataOf(err) = switch (run.request) {
                                    inline else => |request, source| try self(p).ended(a, source, request, err),
                                };
                                const data = @unionInit(M.Failure, @tagName(err), made orelse return null);
                                return .{ .name = error_name, .cause = "simulated", .data = data };
                            },
                        }
                    }
                    fn measure(p: *anyopaque, k: usize, work: *const Work) Sample {
                        if (comptime !@hasDecl(T, "measures")) unreachable;
                        inline for (T.measures, 0..) |measured, i| if (i == k) {
                            return .{ .value = measured.read(self(p), work), .shown = measured.shown(self(p), work) };
                        };
                        unreachable;
                    }
                    const names: []const MeasureName = if (@hasDecl(T, "measures")) names: {
                        var out: [T.measures.len]MeasureName = undefined;
                        for (T.measures, &out) |measured, *n| {
                            n.* = .{ .name = measured.name, .against = measured.against, .bound = measured.bound };
                        }
                        const done = out;
                        break :names &done;
                    } else &.{};
                    const vtable: VTable = .{
                        .measure = measure,
                        .execute = execute,
                        .candidates = candidates,
                        .begin = begin,
                        .disturb = disturb,
                        .disturb_as = disturbAs,
                        .fail = fail,
                        .check = check,
                        .check_step = checkStep,
                        .post = post,
                        .left = left,
                        .calls = calls,
                        .ended = ended,
                    };
                };
                return .{
                    .ptr = impl,
                    .vtable = &Wrap.vtable,
                    .leaves = @hasDecl(T, "left"),
                    .takes_calls = @hasDecl(T, "calls"),
                    .ends_with_data = @hasDecl(T, "ended"),
                    .aims = if (@hasDecl(T, "Aim")) &AimsOf(T).table else &no_aims,
                    .changes = if (@hasDecl(T, "Change")) comptime changesOf(T.Change) else 0,
                    .measures = Wrap.names,
                    .growth = if (@hasDecl(T, "growth")) T.growth else null,
                };
            }

            /// Does the `post` of `T` take the id of the run it posts for, before `random`? It takes
            /// the world, the arena, the source, the request and `random`, and the id where it
            /// declares one more.
            fn postTakesRun(comptime T: type) bool {
                const params = @typeInfo(@TypeOf(T.post)).@"fn".param_types.len;
                return switch (params) {
                    5 => false,
                    6 => true,
                    else => @compileError(@typeName(T) ++ ".post takes (arena, comptime source, request, " ++
                        "random) or (arena, comptime source, request, run: u64, random)"),
                };
            }

            /// How many cases of `Change` a script may name: each numbered from 0 up, as its
            /// cases are numbered where it gives them no values.
            fn changesOf(comptime Change_: type) usize {
                const cases = @typeInfo(Change_).@"enum".field_names.len;
                for (0..cases) |n| if (std.enums.fromInt(Change_, n) == null)
                    @compileError(@typeName(Change_) ++ " does not number its cases from 0 up");
                return cases;
            }

            /// The aims `T` declares for each effect, a bit each (`of`).
            fn AimsOf(comptime T: type) type {
                return struct {
                    const table: [effect_count]u16 = blk: {
                        const cases = @typeInfo(T.Aim).@"enum".field_names.len;
                        if (cases > max_aims) @compileError(@typeName(T) ++ ".Aim has more than " ++
                            std.fmt.comptimePrint("{d}", .{max_aims}) ++ " cases");
                        if (!@hasDecl(T, "aims")) @compileError(@typeName(T) ++ " declares `Aim` and no `aims`");
                        var out: [effect_count]u16 = @splat(0);
                        for (&out, 0..) |*bits, e| {
                            const effect: M.Effect = @fromBackingInt(e);
                            for (T.aims(effect)) |aim| bits.* |= @as(u16, 1) << @backingInt(aim);
                        }
                        break :blk out;
                    };
                };
            }
        };

        /// An effect the simulator finishes, fails or cancels later, also
        /// after a newer call replaced its call. `arena` holds its copy of the
        /// runtime's call, with the effect, and the outcome its executor builds.
        const Held = struct {
            arena: ArenaAllocator,
            request: *const Request,
            /// In a session through a host: the session plays the shell for the effect, and
            /// answers it. Any other is an executor's of the host, which the session may fail
            /// or give up in place of the run, and never answers itself.
            shell: bool = false,
        };

        /// A step of a call that the simulator ended, kept while the runtime
        /// holds the call, which is then at a later step: the simulator may
        /// report for it again, as a `late` step. `arena` holds the outcome
        /// it ended with.
        const Passed = struct {
            arena: ArenaAllocator,
            op: M.Operation,
            id: u64,
            /// The window the call was made in, null for none.
            window: ?u64,
            step: u32,
            effect: M.Effect,
            outcome: Outcome,
        };

        /// A call of a task, which a start of the task taken while it ran marked, and the window it
        /// runs in, null for a task of the app. `cancelled` says whether the last message that
        /// could end it ended it cancelled: a report of its effect with `Cancelled`, or a cancel,
        /// which ends a step that waits for the turn of its effect. `again` says a start marked
        /// it while it was cancelling, which holds however it ends.
        const Marked = Maybe(struct {
            task: M.Task,
            id: u64,
            window: ?u64,
            cancelled: bool = false,
            again: bool = false,
        }, has_any_tasks);

        /// An open window and the revision of its views.
        const Revised = struct { id: u64, revision: u64 };

        /// A window by its id, with the views of its stack, the bottom one first.
        const Stacked = struct { id: u64, views: []const M.View };

        /// A message the runtime received, as far as its points and a task that runs once more
        /// need it, as its recorder hears it (`Tally.heard`).
        pub const Heard = union(enum) {
            /// A result or failure of the effect at `step` of the call `id`: the error it failed
            /// with, null for a result.
            resolve: struct { id: u64, step: u32, failed: ?M.Error },
            /// Progress of the effect at the step of the call.
            progress: Key,
            /// A cancel of the call.
            cancel: u64,
            /// A start of the task, by `start_task` in the window, or by a run's `post_task`.
            start: struct { task: M.Task, window: ?u64 = null, run: ?u64 = null },
            /// An action sent to a window: the point of it where the top view of the window
            /// offered it as the message came, null where it did not.
            send: ?Point,
            /// A notification of the kind, sent or posted by a run.
            notify: M.NotificationKind,
            /// A run ended by itself, with the error or none: of the source, where the run
            /// was on as the message came, null where it was off.
            end: struct { source: ?M.Source = null, @"error": ?M.Error },
            other,

            /// `input`, which the runtime receives while it shows `last`.
            fn of(input: Rt.Input, last: ?*const Shown) Heard {
                return switch (input) {
                    .resolve => |r| .{ .resolve = .{
                        .id = r.id,
                        .step = r.step,
                        .failed = if (r.outcome == .failure) r.outcome.failure.name else null,
                    } },
                    .progress => |p| .{ .progress = .{ .id = p.id, .step = p.step } },
                    .send => |s| .{ .send = sentIn(last, s.window, s.action) },
                    .notify => |n| if (comptime notification_count != 0)
                        .{ .notify = std.meta.activeTag(n) }
                    else
                        unreachable,
                    .post => |p| if (comptime notification_count != 0)
                        .{ .notify = std.meta.activeTag(p.notification) }
                    else
                        unreachable,
                    .cancel => |id| .{ .cancel = id },
                    .start_task => |t| if (comptime has_any_tasks)
                        .{ .start = .{ .task = t.task, .window = t.window } }
                    else
                        unreachable,
                    .post_task => |p| if (comptime has_any_tasks)
                        .{ .start = .{ .task = p.task, .run = p.run } }
                    else
                        unreachable,
                    .end_run => |e| .{ .end = .{ .@"error" = if (e.@"error") |err| err.name else null } },
                    else => .other,
                };
            }

            /// Does the report end its step cancelled?
            fn cancelled(h: Heard) bool {
                return h == .resolve and h.resolve.failed == .Cancelled;
            }

            /// The point of `action` sent to the window `window` while `last` is shown: the view
            /// of the window that takes it (`takerIn`) offers it. Null for one sent to the app, to
            /// a window that is not open or shows no view, and for one the window does not offer.
            fn sentIn(last: ?*const Shown, window: ?u64, action: M.Action) ?Point {
                const w = (last orelse return null).window(window orelse return null) orelse return null;
                if (!contains(w.actions, action)) return null;
                const taker = takerIn(w, action) orelse return null;
                return .{ .action = .{ .view = taker.view, .action = action } };
            }
        };

        /// The one place that tells the points a runtime reached from what it tells: the ways
        /// its probe is told (`pointOf`), and each message its recorder hears with what the
        /// message led to. A `Simulator` counts the points of its session with one, and a
        /// `Counter` those of a runtime any driver drives. It tells every point but `changed`,
        /// a change from outside that told the core nothing, which no message shows: only a
        /// session's world makes one.
        ///
        /// From what a message led to it tells: a view shown, a form valid while its view is the
        /// top one and a reason an action of the top view is withheld for, of each window of a
        /// shown event; an action taken in a view that offered it as the message came; a
        /// notification taken; a task started; an effect asked for, as a call asks for it; an
        /// effect that ended with a result or an error, as the runtime takes the report of it; a
        /// report for a step its call had left, refused as stale; and a run of a source that
        /// was on and ended by itself. A session counts an effect asked for and how it ended
        /// where its world runs the effect or it fails one, before the report reaches the
        /// runtime, and takes the rest from its tally (`Simulator.effectEnded`): the two agree
        /// where each effect a call asked for was run and its outcome reported.
        pub const Tally = struct {
            /// The message the runtime handles last.
            message: Heard = .other,
            /// The effect each step of a call asked for, which names the effect a report is for,
            /// and the call's operation, of a task or not, which an exploration aims an effect
            /// for (`Simulator.aimFor`).
            asked: Maybe(std.AutoHashMapUnmanaged(Key, AskedFor), has_effects) = if (has_effects) .empty else {},
            /// The calls the runtime let go of in the message it handles last, each by its id and
            /// the step it was at, whose entries go once the message led to its event (`forget`):
            /// no message about them reaches the runtime after, as a host drops it.
            released: std.ArrayList(Key) = .empty,

            pub fn deinit(t: *Tally, gpa: Allocator) void {
                if (has_effects) t.asked.deinit(gpa);
                t.released.deinit(gpa);
                t.* = undefined;
            }

            /// The runtime lets go of the call `r` (`Rt.Way.released`). Without memory, its
            /// entries stay.
            pub fn release(t: *Tally, gpa: Allocator, r: *const Request) void {
                t.released.append(gpa, .{ .id = r.call.id, .step = r.step }) catch {};
            }

            /// Drops the entries of each step of the calls let go of in the message that led to
            /// its event, and forgets them.
            pub fn forget(t: *Tally) void {
                defer t.released.clearRetainingCapacity();
                if (comptime !has_effects) return;
                for (t.released.items) |r| for (0..r.step + 1) |step| {
                    _ = t.asked.remove(.{ .id = r.id, .step = @intCast(step) });
                };
            }

            /// The runtime `rt` received `input` while `last` was the last event it showed, which
            /// the runtime keeps until it makes the next. A run is read from `rt`: the runtime
            /// hears a message before it handles it, so a run the message ends is still on.
            pub fn heard(t: *Tally, rt: *const Rt, input: Rt.Input, last: ?*const Shown) void {
                t.message = .of(input, last);
                if (t.message == .end) if (rt.runOf(input.end_run.run)) |on| {
                    t.message.end.source = on.source;
                };
            }

            /// The message heard last led to `ev`, and `started` are the calls that asked for an
            /// effect in it: each point it reached is handed to `sink.reach`.
            pub fn led(
                t: *Tally,
                gpa: Allocator,
                ev: Event,
                started: []const *const Request,
                sink: anytype,
            ) Allocator.Error!void {
                if (comptime has_effects) for (started) |asks| {
                    const effect = asks.waitsFor().?;
                    const caller: Caller = .{ .op = asks.call.op, .task = asks.call.task != null };
                    const key: Key = .{ .id = asks.call.id, .step = asks.step };
                    try t.asked.put(gpa, key, .{ .effect = effect, .caller = caller });
                    sink.reach(.{ .asked = effect });
                };
                if (ev == .shown) shownIn(ev.shown, sink);
                const taken = ev != .rejected;
                const stale = ev == .rejected and ev.rejected.reason == .stale;
                switch (t.message) {
                    .send => |sent| if (taken) if (sent) |point| sink.reach(point),
                    .notify => |kind| if (taken) sink.reach(.{ .notification = kind }),
                    .start => |s| if (taken) sink.reach(.{ .task = s.task }),
                    .resolve => |r| {
                        if (comptime !has_effects) unreachable;
                        const effect = (t.asked.get(.{ .id = r.id, .step = r.step }) orelse return).effect;
                        if (stale) {
                            sink.reach(.{ .stale = effect });
                        } else if (taken) {
                            sink.reach(if (r.failed == null) .{ .result = effect } else .{ .failed = effect });
                        }
                    },
                    .progress => |key| if (stale) {
                        if (comptime !has_effects) unreachable;
                        if (t.asked.get(key)) |asked| sink.reach(.{ .stale = asked.effect });
                    },
                    .end => |e| if (taken) if (e.source) |source| sink.reach(.{ .source_ended = source }),
                    .cancel, .other => {},
                }
            }

            /// What each window of `shown` shows: its views, the form of each valid and the
            /// reasons each withholds actions for.
            fn shownIn(shown: *const Shown, sink: anytype) void {
                for (shown.windows) |*w| for (w.stack) |*open| {
                    sink.reach(.{ .view = open.view });
                    if (has_forms) if (open.form) |form| if (form.valid) sink.reach(.{ .valid = form.form() });
                    if (M.has_reasons) for (open.withheld) |held| {
                        sink.reach(.{ .reason = .{ .view = open.view, .reason = held.reason } });
                    };
                };
            }
        };

        /// Counts the points a runtime reaches (`points`), with no world: it listens to the
        /// runtime as its probe and its recorder, and tells each point with the tally a
        /// session's simulator has (`Tally`), whoever drives the runtime: a test that is the
        /// shell and the executors, a host. It counts every point but `changed` (`countable`).
        /// A probe and a recorder the runtime had are told on.
        ///
        ///     var counter: S.Counter = .init(gpa);
        ///     defer counter.deinit();
        ///     counter.listen(rt);
        ///     _ = rt.start();
        ///     // ... counter.reached holds the points
        pub const Counter = struct {
            gpa: Allocator,
            rt: ?*Rt = null,
            /// The points reached.
            reached: PointSet = .{},
            tally: Tally = .{},
            /// The last event the runtime showed, which it keeps until it makes the next.
            last: ?*const Shown = null,
            /// The probe and the recorder the runtime had as the counter began to listen.
            probe: ?Rt.Probe = null,
            recorder: ?Rt.Recorder = null,
            /// The counter ran out of memory for what it keeps: since, a report of an effect
            /// may count nothing, so `reached` may hold fewer points than were reached.
            out_of_memory: bool = false,

            pub fn init(gpa: Allocator) Counter {
                return .{ .gpa = gpa };
            }

            /// Frees what the counter keeps. The runtime tells it nothing more by then: it was
            /// destroyed, or `stop` gave it its probe and recorder back.
            pub fn deinit(c: *Counter) void {
                c.tally.deinit(c.gpa);
                c.* = undefined;
            }

            /// Makes the counter the probe and the recorder of `rt`, telling on to those it had.
            /// The counter stays where it is while it listens.
            pub fn listen(c: *Counter, rt: *Rt) void {
                c.rt = rt;
                c.probe = rt.probe;
                c.recorder = rt.recorder;
                rt.probe = .{ .ptr = c, .took = took };
                rt.recorder = .{ .ptr = c, .heard = heard, .led = led };
            }

            /// Gives the runtime back the probe and the recorder it had.
            pub fn stop(c: *Counter) void {
                const rt = c.rt orelse return;
                rt.probe = c.probe;
                rt.recorder = c.recorder;
                c.rt = null;
            }

            /// Can a counter count `p`? Every point but `changed`, which only a session's world
            /// makes, with no message.
            pub fn countable(p: Point) bool {
                return p != .changed;
            }

            fn reach(c: *Counter, p: Point) void {
                c.reached.put(p);
            }

            fn took(ptr: *anyopaque, way: Rt.Way) void {
                const c: *Counter = @ptrCast(@alignCast(ptr));
                if (c.probe) |p| p.took(p.ptr, way);
                if (way == .released) c.tally.release(c.gpa, way.released);
                if (pointOf(way)) |p| c.reach(p);
            }

            fn heard(ptr: *anyopaque, input: Rt.Input) void {
                const c: *Counter = @ptrCast(@alignCast(ptr));
                if (c.recorder) |r| r.heard(r.ptr, input);
                c.tally.heard(c.rt.?, input, c.last);
            }

            fn led(ptr: *anyopaque, what: Rt.Led) void {
                const c: *Counter = @ptrCast(@alignCast(ptr));
                if (c.recorder) |r| r.led(r.ptr, what);
                c.tally.led(c.gpa, what.event, what.started, c) catch {
                    c.out_of_memory = true;
                };
                c.tally.forget();
                if (what.event == .shown) c.last = what.event.shown;
            }
        };

        /// The tasks the runtime's probe told of that it ran once more, in the messages since the
        /// marks were last held against the runtime (`endedMarked`).
        const Told = struct {
            once_more: [tables.tasks.len]bool = @splat(false),

            fn note(t: *Told, way: Rt.Way) void {
                if (comptime !has_any_tasks) return;
                switch (way) {
                    .once_more => |task| t.once_more[@backingInt(task)] = true,
                    else => {},
                }
            }
        };

        pub const Simulator = struct {
            gpa: Allocator,
            rt: *Rt,
            world: World,
            seed: u64,
            options: Options,
            prng: std.Random.DefaultPrng,
            /// Holds the log and the problem.
            record: ArenaAllocator,
            /// Holds the values of the message being chosen and run.
            scratch: ArenaAllocator,
            /// The effects in flight, oldest first.
            held: std.ArrayList(*Held) = .empty,
            /// The steps the simulator ended, oldest first, of calls the
            /// runtime may still hold.
            passed: std.ArrayList(*Passed) = .empty,
            /// The messages sent so far.
            log: std.ArrayList([]const u8) = .empty,
            /// The revision of each window while a quit waits, as it was first shown, in the
            /// record's arena.
            quit_revisions: ?[]const Revised = null,
            /// The views of each window while the app decides to quit, as they were first shown
            /// then, in the record's arena; null at any other time.
            deciding_stacks: ?[]Stacked = null,
            /// How many quits the runtime withdrew, as its probe told.
            withdrawals: u32 = 0,
            problem: []const u8 = "",
            /// The exploration whose round this simulator chooses for, which it tells the points
            /// it reaches and the places of the session.
            explorer: ?*Explorer = null,
            /// For each point, whether the maker names it as one no round can reach; empty where
            /// it names none. Reaching one is a violation.
            never: []const bool = &.{},
            /// The first point `never` names that the session reached, until it is reported.
            reached_named: ?Point = null,
            /// In a round, how many edits after the prefix left the form of each
            /// view invalid while the view was the top one.
            invalid_edits: [tables.views.len]u8 = @splat(0),
            /// The calls of the tasks that run once more that were running when a start of their
            /// task was taken there, until each ends.
            marked: std.ArrayList(Marked) = .empty,
            /// The calls the probe told a start marked in the message heard last, until they are
            /// held against the runtime (`shownHosted`).
            marks_told: std.ArrayList(Marked) = .empty,
            /// How the message heard last may end marked calls, until it led to an event
            /// (`mayEnd`); `ending_lost` where there was no memory to keep one.
            ending: std.ArrayList(struct { id: u64, cancelled: bool }) = .empty,
            ending_lost: bool = false,
            /// A task whose marked call ended in the message that runs, where its condition held
            /// after, and no call of it began: the generic invariants report it.
            not_run: ?M.Task = null,
            /// The first call the runtime's probe told of that ended in `Internal`, by whatever
            /// route, since the generic invariants were last checked: they report it. Its cause
            /// is in `internal_arena`.
            internal: ?OpError = null,
            internal_arena: ArenaAllocator,
            /// A copy of the request of each call the runtime holds, by the call's id, made as the
            /// call was made, of an operation whose request is not `void` (`heldRequest`).
            requests: std.AutoHashMapUnmanaged(u64, *Copied) = .empty,
            /// The first call whose request differed from its copy since the generic invariants
            /// were last checked: they report it.
            request_changed: ?struct { op: M.Operation, id: u64 } = null,
            /// In a session, or its replay: the message the runtime handles last, the effect each
            /// step of a call asked for, which tell the points a message reached (`Tally`).
            tally: Tally = .{},
            /// In a session, or its replay: the tasks the probe told of.
            told: Told = .{},
            /// The session this simulator chooses the messages of: it sends them through its
            /// host, and holds the effects in flight that no executor has run yet. Null in a
            /// replay, which chooses nothing.
            session: ?*Session = null,
            /// In the replay of a session, a message of the session's waited to be handled where
            /// the invariants are checked now (`settled`).
            waits: bool = false,
            /// The features the random messages of the session keep (`Swarm`), drawn from its
            /// seed.
            features: Features,
            /// A random message is chosen with every feature kept: none the session keeps had
            /// one to send (`pickOne`).
            relaxed: bool = false,
            /// In a session, or its replay: the points reached. A session counts them under its
            /// lock, on the core thread and on the threads of its executors.
            reached: PointSet = .{},
            /// In a session, or its replay: the steps the runtime took an outcome of.
            resolved: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// In a session, or its replay: holds the picture the runtime holds at a refusal,
            /// read to hold it to the last one shown (`heldToLast`).
            picture_arena: ArenaAllocator,
            /// In a session, or its replay: the edits the runtime refused since the last shown
            /// event, which count in their forms' `edits` (`heldToLast`).
            refused_edits: u64 = 0,
            /// In a session of an exploration: what the exploration had reached as the round of
            /// the turn the session is in began (`Turn.known`). The session prefers what neither
            /// it nor the exploration reached, and reads nothing else of the exploration, so the
            /// same turns take the same course in any round.
            known: ?*const Known = null,
            /// In such a session: for each effect and error, whether the effect ended with the
            /// error in the session.
            tried_here: std.bit_set.Static(effect_count * error_count) = .empty,
            /// In such a session: for each source and error, and none, whether a run of the source
            /// ended by itself with it in the session (`endIndex`).
            ended_here: std.bit_set.Static(source_count * (error_count + 1)) = .empty,
            /// In such a session: for each operation, of a task's call or another, and case of
            /// the world's `Aim`, whether an effect of such a call ended as it in the session
            /// (`aimIndex`).
            aimed_here: std.bit_set.Static(aim_slots) = .empty,
            /// In a directed turn (`Known.directed`): how many actions each view is from one where
            /// something is not reached yet, `far` for none, worked out again where the session
            /// reached a point new to it or took a turn since (`distancesNow`).
            distances: [view_count]u16 = @splat(far),
            /// How many points the session reached that it had not, and that number and the turn's
            /// `known` where `distances` were worked out.
            news: u64 = 0,
            distances_at: ?struct { news: u64, known: *const Known } = null,
            /// Where the world declares measures: what each read after each of the last
            /// `growth.window` checks, a ring of the checks, each with a sample of every measure
            /// in their order; empty before the first.
            samples: []World.Sample = &.{},
            /// How many checks read the measures, and how many before them didn't
            /// (`Growth.after`).
            measured: u64 = 0,
            unmeasured: u64 = 0,
            /// Where the world declares measures: what the events since the last check built, per
            /// view (`Work`), and the checks that read the measures.
            work: [tables.views.len]Work.Built = @splat(.{}),
            checks: u64 = 0,

            /// A simulator for a runtime that has not been started. `rt` and
            /// what `world` points to must outlive it. While it runs, it is the
            /// runtime's probe.
            pub fn init(gpa: Allocator, rt: *Rt, world: World, seed: u64, options: Options) Simulator {
                return .{
                    .gpa = gpa,
                    .rt = rt,
                    .world = world,
                    .seed = seed,
                    .options = options,
                    .features = .draw(seed, 0, options.swarm),
                    .prng = .init(seed),
                    .record = .init(gpa),
                    .scratch = .init(gpa),
                    .internal_arena = .init(gpa),
                    .picture_arena = .init(gpa),
                };
            }

            pub fn deinit(sim: *Simulator) void {
                if (has_operations) for (sim.held.items) |h| sim.freeHeld(h);
                sim.held.deinit(sim.gpa);
                if (has_effects) for (sim.passed.items) |p| sim.freePassed(p);
                sim.passed.deinit(sim.gpa);
                sim.marked.deinit(sim.gpa);
                sim.marks_told.deinit(sim.gpa);
                sim.ending.deinit(sim.gpa);
                sim.tally.deinit(sim.gpa);
                sim.resolved.deinit(sim.gpa);
                sim.record.deinit();
                sim.scratch.deinit();
                sim.internal_arena.deinit();
                sim.picture_arena.deinit();
                if (has_operations) {
                    var copies = sim.requests.valueIterator();
                    while (copies.next()) |copy| sim.freeCopied(copy.*);
                }
                sim.requests.deinit(sim.gpa);
                sim.gpa.free(sim.samples);
                sim.* = undefined;
            }

            /// The copy of a call's request, in an arena of its own.
            const Copied = struct {
                arena: ArenaAllocator,
                request: M.OpRequest,
            };

            fn freeCopied(sim: *Simulator, copy: *Copied) void {
                if (comptime !has_operations) unreachable;
                copy.arena.deinit();
                sim.gpa.destroy(copy);
            }

            /// What the runtime tells of a call's request (`Rt.Way`). As the call is made, the
            /// simulator takes a copy of its request; before each step of the call, and as the
            /// runtime lets go of it, it compares the request with the copy. A request that differs points at
            /// what changed while its call ran, which the generic invariants report.
            fn heldRequest(sim: *Simulator, way: Rt.Way) void {
                if (comptime !has_operations) return;
                switch (way) {
                    .made => |r| sim.copyRequest(r),
                    .stepping => |r| sim.compareRequest(r),
                    .released => |r| {
                        sim.compareRequest(r);
                        if (sim.requests.fetchRemove(r.call.id)) |kept| sim.freeCopied(kept.value);
                        sim.tally.release(sim.gpa, r);
                    },
                    else => {},
                }
            }

            /// Takes a copy of the request of the call `r`, which was just made. Without memory, it
            /// takes none, and the request is not held to one.
            fn copyRequest(sim: *Simulator, r: *const Request) void {
                switch (r.call.op) {
                    inline else => |op| {
                        const T = M.OpRequestOf(op);
                        if (comptime T == void) return;
                        const name = @tagName(op);
                        const copy = sim.gpa.create(Copied) catch return;
                        copy.* = .{ .arena = .init(sim.gpa), .request = undefined };
                        const own = typed.clone(copy.arena.allocator(), @field(r.request, name));
                        copy.request = @unionInit(M.OpRequest, name, own);
                        sim.requests.put(sim.gpa, r.call.id, copy) catch sim.freeCopied(copy);
                    },
                }
            }

            /// Is the request of the call `r` what it was as the call was made? Where it is not,
            /// the first such call is kept for the generic invariants.
            fn compareRequest(sim: *Simulator, r: *const Request) void {
                const copy = sim.requests.get(r.call.id) orelse return;
                switch (r.call.op) {
                    inline else => |op| {
                        const T = M.OpRequestOf(op);
                        if (comptime T == void) unreachable;
                        const name = @tagName(op);
                        if (typed.eql(@field(r.request, name), @field(copy.request, name))) return;
                        if (sim.request_changed == null) sim.request_changed = .{ .op = op, .id = r.call.id };
                    },
                }
            }

            /// Makes the simulator the runtime's probe, where it is in place now.
            fn listen(sim: *Simulator) void {
                sim.rt.probe = .{ .ptr = sim, .took = took };
            }

            // ---- running ----

            /// True when no call is in flight, no effect is held and every message sent was
            /// handled (`settled`), while the app runs: not once it finished, where the event a
            /// check is handed is the last before the end, which shows nothing of the calls that
            /// ended in the quit.
            pub fn quiet(sim: *const Simulator) bool {
                const rt = sim.rt;
                if (rt.status == .finished) return false;
                return sim.held.items.len == 0 and !rt.hasCalls() and rt.draining.count() == 0 and sim.settled();
            }

            /// True when every message sent was handled: in a session, none of the session's
            /// waits in the host's mailbox, such as a notification of a change from outside or
            /// the time a run posts, which the world gave before the core gets it; in its replay,
            /// none waited where the invariants are checked now.
            pub fn settled(sim: *const Simulator) bool {
                if (sim.session) |s| return s.own.items.len == 0;
                return !sim.waits;
            }

            /// Does the session prefer what was never done: a session whose turn holds what its
            /// round knew?
            fn exploring(sim: *const Simulator) bool {
                return sim.known != null;
            }

            /// In an exploration, was the point at `i` of `points` reached: by the session or as
            /// its turn's round began (`known`). A point the maker names counts as reached.
            fn reachedAt(sim: *const Simulator, i: usize) bool {
                const known = sim.known.?;
                return known.points.isSet(i) or sim.reached.at[i] or (sim.never.len != 0 and sim.never[i]);
            }

            /// In an exploration, was `p` reached (`reachedAt`)?
            fn wasReached(sim: *const Simulator, p: Point) bool {
                return sim.reachedAt(pointIndex(p) orelse return true);
            }

            /// In an exploration, did `effect` end with the error `name`, as `reachedAt` counts?
            fn tried(sim: *const Simulator, effect: M.Effect, name: M.Error) bool {
                const i = Explorer.tryIndex(effect, name);
                const known = sim.known.?;
                return known.tried.isSet(i) or sim.tried_here.isSet(i);
            }

            /// In an exploration, the end to aim the effect `effect` of a call of `caller` at,
            /// the call `id` at `step`: a case of the world's `Aim` that the world names for the
            /// effect and that no effect of such a call ended as, as `reachedAt` counts. One of
            /// them by the call and the step, so that the session's generator is not moved.
            fn aimFor(sim: *const Simulator, caller: Caller, effect: M.Effect, id: u64, step: u32) ?u16 {
                if (comptime !has_operations) return null;
                const bits = sim.world.aims[@backingInt(effect)];
                if (bits == 0) return null;
                const known = sim.known orelse return null;
                var open: [max_aims]u16 = undefined;
                var n: usize = 0;
                for (0..max_aims) |k| {
                    if (bits & (@as(u16, 1) << @intCast(k)) == 0) continue;
                    const i = aimIndex(caller, @intCast(k));
                    if (known.aimed.isSet(i) or sim.aimed_here.isSet(i)) continue;
                    open[n] = @intCast(k);
                    n += 1;
                }
                if (n == 0) return null;
                return open[@intCast((id *% 31 +% step) % n)];
            }

            /// An effect of a call of `caller` ended as the world says in `aiming`.
            fn endedAs(sim: *Simulator, caller: Caller, aiming: Aiming) void {
                if (comptime !has_operations) return;
                const aim = aiming.ended_as orelse return;
                if (aim >= max_aims) return;
                const i = aimIndex(caller, aim);
                sim.aimed_here.set(i);
                if (sim.explorer) |ex| ex.aimed.set(i);
            }

            /// In an exploration, is `action` in `view` one to send: never sent there, or it
            /// leads to a case of a route that was never taken, or, where a call of `asking`
            /// asks with `view`, it answers or cancels the question and no call of `asking` was
            /// answered or cancelled so there?
            fn wants(sim: *const Simulator, view: M.View, action: M.Action, asking: ?M.Operation) bool {
                const i = pointIndex(.{ .action = .{ .view = view, .action = action } }) orelse return false;
                if (!sim.reachedAt(i)) return true;
                for (leads_to[i]) |p| if (!sim.reachedAt(p)) return true;
                return sim.endsQuestion(view, action, asking);
            }

            /// In an exploration, does `action` answer or cancel the question a call of `asking`
            /// asks with `view`, where no call of `asking` was answered or cancelled so there?
            fn endsQuestion(sim: *const Simulator, view: M.View, action: M.Action, asking: ?M.Operation) bool {
                if (comptime !has_operations) return false;
                const op = asking orelse return false;
                const info = findAccepted(view, action) orelse return false;
                const asked: Point.Asking = .{ .op = op, .view = view };
                const p: Point = switch (info.def.question orelse return false) {
                    .answer => .{ .answered = asked },
                    .cancel => .{ .question_cancelled = asked },
                };
                return !sim.wasReached(p);
            }

            /// The operation of the call that asks with the top view of the window `w` of
            /// `shown`, if one does.
            fn askingIn(shown: *const Shown, w: *const OpenWindow) ?M.Operation {
                if (comptime !has_operations) return null;
                const view = (w.top() orelse return null).view;
                for (shown.running) |r| if (r.window == w.id) if (r.asking) |asked| if (asked == view) return r.op;
                return null;
            }

            /// Does the call a quit runs first ask with the top view of the window `w` of `shown`?
            /// While the app decides to quit, that view takes its actions and its edits, and no
            /// other view does.
            fn quitAsksIn(shown: *const Shown, w: *const OpenWindow) bool {
                const op = M.at_quit orelse return false;
                const view = (w.top() orelse return false).view;
                for (shown.running) |r| if (r.op == op and r.window == w.id and r.asking == view) return true;
                return false;
            }

            /// In an exploration, is the effect `request` waits for one to
            /// fail: it never ended with an error, or never with one that an
            /// error route its call takes where it was made names (`routeLists`),
            /// or never with one that a route of any error takes?
            fn unfailed(sim: *const Simulator, request: *const Request) bool {
                if (comptime !has_operations) return false;
                if (!sim.exploring()) return false;
                const effect = request.waitsFor().?;
                if (!sim.wasReached(.{ .failed = effect })) return true;
                const lists = routeLists(&request.call);
                var any = false;
                for (lists) |routes| for (routes) |route| {
                    const index = route.@"error" orelse {
                        any = true;
                        continue;
                    };
                    const name: M.Error = @fromBackingInt(@intCast(index));
                    if (failsWith(name) and !sim.tried(effect, name)) return true;
                };
                if (!any) return false;
                var others = false;
                for (std.enums.values(M.Error)) |name| {
                    if (!failsWith(name) or name == .Internal) continue;
                    if (named(lists[0], name) or named(lists[1], name) or named(lists[2], name)) continue;
                    if (sim.tried(effect, name)) return false;
                    others = true;
                }
                return others;
            }

            /// The error routes a call takes where it was made, in their order (`m.routeLists`).
            fn routeLists(call: *const Rt.OpCall) [3][]const m.ErrorRoute {
                const kind: ?usize = if (call.window) |w| @backingInt(w.kind()) else null;
                return m.routeLists(&tables, @backingInt(call.op), kind);
            }

            fn named(routes: []const m.ErrorRoute, name: M.Error) bool {
                for (routes) |route| if (route.@"error" == @backingInt(name)) return true;
                return false;
            }

            /// In an exploration, the place in `held` of an effect to fail, if one is held.
            fn heldUnfailed(sim: *const Simulator) ?usize {
                if (!sim.exploring()) return null;
                for (sim.held.items, 0..) |h, i| if (sim.unfailed(h.request)) return i;
                return null;
            }

            /// In an exploration, does a window have an available action never sent to the view
            /// that takes it, or one that ends a question no call of its operation ended so
            /// (`endsQuestion`), which the round keeps?
            fn unsentAvailable(sim: *Simulator) Err!bool {
                if (!sim.exploring()) return false;
                const last = sim.shownNow();
                for (sim.rt.windows(sim.scratch.allocator())) |ref| {
                    const top = (sim.rt.top(ref.id) orelse continue).view;
                    const w = if (last) |s| s.window(ref.id) else null;
                    for (sim.rt.availableActions(ref.id)) |action| {
                        if (!sim.keepsAction(action)) continue;
                        const view = if (w) |open| if (takerIn(open, action)) |taker| taker.view else top else top;
                        if (!sim.wasReached(.{ .action = .{ .view = view, .action = action } })) return true;
                    }
                }
                const shown = last orelse return false;
                for (shown.windows) |*w| if (askingIn(shown, w)) |op| for (w.actions) |action| {
                    if (sim.keepsAction(action) and sim.endsQuestion(w.top().?.view, action, op)) return true;
                };
                return false;
            }

            /// Is the turn the session is in directed (`Known.directed`)?
            fn directing(sim: *const Simulator) bool {
                const known = sim.known orelse return false;
                return known.directed;
            }

            /// Is something not reached yet where the view at `v` is on top: the view, an action
            /// it offers that a round wants sent (`wants`), or its form valid?
            fn frontier(sim: *const Simulator, v: usize) bool {
                if (!sim.reachedAt(v)) return true;
                for (offered[v], 0..) |_, n| {
                    const i = layout.action[v] + n;
                    if (!sim.reachedAt(i)) return true;
                    for (leads_to[i]) |p| if (!sim.reachedAt(p)) return true;
                }
                if (comptime !has_forms) return false;
                const f = tables.views[v].form orelse return false;
                return !sim.wasReached(.{ .valid = @fromBackingInt(@intCast(f)) });
            }

            /// How many actions each view is from one where something is not reached yet
            /// (`frontier`), through the actions it offers and where each may lead (`action_reach`),
            /// worked out again where the session reached a point new to it or took a turn since.
            fn distancesNow(sim: *Simulator) *const [view_count]u16 {
                const known = sim.known.?;
                if (sim.distances_at) |at| if (at.news == sim.news and at.known == known) return &sim.distances;
                sim.distances_at = .{ .news = sim.news, .known = known };
                const d = &sim.distances;
                for (d, 0..) |*x, v| x.* = if (sim.frontier(v)) 0 else far;
                var changed = true;
                while (changed) {
                    changed = false;
                    for (d, 0..) |*x, v| for (offered[v]) |k| {
                        var it = action_reach[v][k].views.iterator(.{});
                        while (it.next()) |w| if (d[w] != far and d[w] + 1 < x.*) {
                            x.* = d[w] + 1;
                            changed = true;
                        };
                    };
                }
                return d;
            }

            /// In a directed turn, an action offered now that leads nearer to a view where something
            /// is not reached yet than the top view of its window is, of those nearest, by the
            /// session's generator; null for none. A `back` or `home` leads to the view under the
            /// top one or to the first of its window.
            fn toward(sim: *Simulator, shown: *const Shown) Allocator.Error!?Aimed {
                if (!sim.directing()) return null;
                const d = sim.distancesNow();
                const a = sim.scratch.allocator();
                var best: u32 = far;
                var nearest: std.ArrayList(Aimed) = .empty;
                for (shown.windows) |*w| {
                    if (w.closing) continue;
                    const stack = w.stack;
                    if (stack.len == 0) continue;
                    const here: u32 = d[@backingInt(stack[stack.len - 1].view)];
                    for (w.actions) |action| {
                        if (!sim.keepsAction(action) or defOf(w, action).?.do == .quit) continue;
                        const taker = takerIn(w, action) orelse continue;
                        const v = @backingInt(taker.view);
                        const k = for (tables.views[v].accepts, 0..) |info, i| {
                            if (info.def.action == @backingInt(action)) break i;
                        } else continue;
                        const under: ?usize = if (stack.len > 1) @backingInt(stack[stack.len - 2].view) else null;
                        const to = nearestOf(d, action_reach[v][k], under, @backingInt(stack[0].view));
                        if (to == far or to >= here or to > best) continue;
                        if (to < best) {
                            best = to;
                            nearest.clearRetainingCapacity();
                        }
                        try nearest.append(a, .{ .window = w, .action = action });
                    }
                }
                if (nearest.items.len == 0) return null;
                return sim.pickFrom(Aimed, nearest.items);
            }

            /// In a directed turn, the errors to fail the held effect at `index` with, which
            /// `out` is cleared for and holds: those whose route, where the call was made, leads
            /// nearer to a view where something is not reached yet than the call's `then` does
            /// (`then_reach`), of those nearest. The errors the simulator fails an effect with
            /// (`pickFail`), and none where the turn is not directed. A `back` or `home` leads to
            /// the view under the one the call was made in or to the first of its window, as the
            /// call's stack held them.
            fn errorsToward(sim: *Simulator, index: usize, out: *std.ArrayList(M.Error)) Allocator.Error!void {
                out.clearRetainingCapacity();
                if (comptime !has_operations) return;
                if (!sim.directing()) return;
                const d = sim.distancesNow();
                const call = &sim.held.items[index].request.call;
                const stack = call.stack;
                const under: ?usize = if (stack.len > 1) @backingInt(stack[stack.len - 2]) else null;
                const first: ?usize = if (stack.len != 0) @backingInt(stack[0]) else null;
                const kind: ?M.WindowKind = if (call.window) |w| w.kind() else null;
                var best: u32 = nearestOf(d, then_reach[@backingInt(call.op)], under, first);
                const lists = routeLists(call);
                for (std.enums.values(M.Error)) |name| {
                    if (!failsWith(name)) continue;
                    // `Internal` where a route names it, as `pickFail` fails with it.
                    const own_route = named(lists[0], name) or named(lists[1], name) or named(lists[2], name);
                    if (name == .Internal and !own_route) continue;
                    const r = route_reach.of(call.op, kind, name) orelse continue;
                    const to = nearestOf(d, r, under, first);
                    if (to == far or to > best) continue;
                    if (to < best) {
                        best = to;
                        out.clearRetainingCapacity();
                    } else if (out.items.len == 0) continue;
                    try out.append(sim.scratch.allocator(), name);
                }
            }

            /// In a directed turn, the first held effect an error leads nearer from
            /// (`errorsToward`), by its place in `held`; null for none.
            fn heldToward(sim: *Simulator) Allocator.Error!?usize {
                if (!sim.directing()) return null;
                var errors: std.ArrayList(M.Error) = .empty;
                for (0..sim.held.items.len) |i| {
                    try sim.errorsToward(i, &errors);
                    if (errors.items.len != 0) return i;
                }
                return null;
            }

            /// In an exploration, the form of the top view of the window `w` of `shown` if an
            /// edit is what is missing there: the form is not valid, the view accepts an action
            /// that needs a valid form and was never sent there, or that answers a question no
            /// call of its operation was answered so, and fewer than `edit_tries` edits of this
            /// round left the form invalid there. None for a window whose close waits.
            fn formToFill(sim: *const Simulator, shown: *const Shown, w: *const OpenWindow) ?M.Form {
                if (comptime !has_forms) return null;
                if (!sim.exploring()) return null;
                const top = w.top() orelse return null;
                const form = top.form orelse return null;
                const view = top.view;
                if (w.closing or form.valid or !sim.unsentNeedsForm(view, askingIn(shown, w))) return null;
                if (sim.invalid_edits[@backingInt(view)] >= edit_tries) return null;
                return form.form();
            }

            /// Does `view` accept an action that needs a valid form, that the round keeps, and
            /// that was never sent there, or ends a question of a call of `asking` no call of it
            /// ended so (`endsQuestion`)?
            fn unsentNeedsForm(sim: *const Simulator, view: M.View, asking: ?M.Operation) bool {
                for (viewOf(view).accepts) |info| {
                    if (!info.def.valid_form) continue;
                    const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                    if (!sim.keepsAction(action)) continue;
                    if (!sim.wasReached(.{ .action = .{ .view = view, .action = action } })) return true;
                    if (sim.endsQuestion(view, action, asking)) return true;
                }
                return false;
            }

            /// In an exploration, is an edit what is missing in the top view of a window
            /// (`formToFill`)?
            fn editMissing(sim: *Simulator) Err!bool {
                if (comptime !has_forms) return false;
                if (!sim.exploring()) return false;
                const shown = sim.shownNow() orelse return false;
                const missing = for (shown.windows) |*w| {
                    const view = (w.top() orelse continue).view;
                    if (sim.unsentNeedsForm(view, askingIn(shown, w))) break true;
                } else false;
                if (!missing) return false;
                for (shown.windows) |*w| if (sim.formToFill(shown, w) != null) return true;
                return false;
            }

            /// Counts `p` as reached by the message that runs, in an exploration, and notes it
            /// where the maker names it as one no round can reach.
            fn reach(sim: *Simulator, p: Point) void {
                if (pointIndex(p)) |i| sim.news += @intFromBool(!sim.reached.at[i]);
                sim.reached.put(p);
                if (sim.never.len != 0 and sim.reached_named == null) if (pointIndex(p)) |i| if (sim.never[i]) {
                    sim.reached_named = p;
                };
                if (sim.explorer) |ex| ex.reach(p);
            }

            /// The runtime's probe: the way it took is a point, a call that ended in `Internal`
            /// is kept for the generic invariants, a task taken while it ran or run once more
            /// is told (`Told.note`), and a call's request is held to its copy (`heldRequest`).
            fn took(ptr: *anyopaque, way: Rt.Way) void {
                const sim: *Simulator = @ptrCast(@alignCast(ptr));
                // A hosted session counts under its lock, as its executors do, and nothing
                // once it ended: its points are those of its history.
                const locks = if (sim.session) |s| !s.holding else false;
                if (locks) sim.session.?.lock();
                defer if (locks) sim.session.?.unlock();
                // A quit withdrawn counts, which `Shown.withdrawn` is held to.
                if (way == .quit_withdrawn) sim.withdrawals += 1;
                sim.heldRequest(way);
                if (sim.session) |s| if (s.over) return;
                switch (way) {
                    .op_error => |x| sim.endedWith(x.@"error"),
                    .kind_error => |x| sim.endedWith(x.@"error"),
                    .machine_error => |x| sim.endedWith(x.@"error"),
                    // A call that follows no route: the probe tells its error apart.
                    .unrouted_error => |x| sim.endedWith(x.@"error"),
                    // A call a way stopped may end as one the driver cancels (`mayEnd`).
                    .stopped => |id| sim.mayEnd(id, true),
                    .marked => |x| if (comptime has_any_tasks) {
                        const mark: Marked = .{ .task = x.task, .id = x.id, .window = x.window, .again = x.again };
                        sim.marks_told.append(sim.gpa, mark) catch {
                            sim.ending_lost = true;
                        };
                    },
                    else => {},
                }
                sim.told.note(way);
                if (pointOf(way)) |p| sim.reach(p);
            }

            /// A call ended with `err`: where it is `Internal`, and none is kept, it is, with a
            /// copy of its cause.
            fn endedWith(sim: *Simulator, err: OpError) void {
                if (err.name != .Internal or sim.internal != null) return;
                const cause = sim.internal_arena.allocator().dupe(u8, err.cause) catch
                    "(not kept: the simulator ran out of memory)";
                sim.internal = .{ .name = .Internal, .cause = cause };
            }

            /// A point the maker names as one no round can reach was reached: a violation.
            fn reachedNamed(sim: *Simulator) Err!void {
                const p = sim.reached_named orelse return;
                return sim.violate("{f} was reached, which the maker names as a point no round can reach", .{p});
            }

            /// An effect ended with `outcome`, where the world ran it or the session failed it in
            /// place of its run: it was asked for, ended so, and the error it ended with was tried
            /// (`Known.tried`). The session counts these points here, where they happen first:
            /// the report of the outcome reaches the runtime later, which an exploration's
            /// prefixes and its preferences would follow (`Tally`, `FromMessages`).
            fn effectEnded(sim: *Simulator, effect: M.Effect, outcome: Outcome) void {
                sim.reach(.{ .asked = effect });
                switch (outcome) {
                    .result => sim.reach(.{ .result = effect }),
                    .failure => |e| {
                        sim.reach(.{ .failed = effect });
                        if (sim.explorer) |ex| ex.tried.set(Explorer.tryIndex(effect, e.name));
                        sim.tried_here.set(Explorer.tryIndex(effect, e.name));
                    },
                }
            }

            /// Does the session keep the kind of message `choice` (`Swarm`)?
            fn keepsKind(sim: *const Simulator, choice: Choice) bool {
                return sim.relaxed or sim.features.kinds[@backingInt(choice)];
            }

            /// Does the session keep the action `action` (`Swarm`)?
            fn keepsAction(sim: *const Simulator, action: M.Action) bool {
                return sim.relaxed or sim.features.actions[@backingInt(action)];
            }

            /// Chooses a kind of message by weight, and a message of that kind, and sends it, or
            /// tries another kind where there is none to send now. Where no kind the session
            /// keeps has one, it chooses as a session that keeps every feature does. False if no
            /// kind has one.
            fn pickOne(sim: *Simulator) Err!bool {
                if (try sim.pickKept()) return true;
                if (sim.features.full) return false;
                sim.relaxed = true;
                defer sim.relaxed = false;
                return sim.pickKept();
            }

            fn pickKept(sim: *Simulator) Err!bool {
                var left = try sim.weights();
                while (true) {
                    var total: u32 = 0;
                    for (left) |w| total += w;
                    if (total == 0) return false;
                    var point = sim.random().uintLessThan(u32, total);
                    const index = for (left, 0..) |w, i| {
                        if (point < w) break i;
                        point -= w;
                    } else unreachable;
                    if (try sim.pick(@fromBackingInt(@intCast(index)))) return true;
                    left[index] = 0; // nothing to do of that kind right now
                }
            }

            fn random(sim: *Simulator) std.Random {
                return sim.prng.random();
            }

            /// One of `items`, by the session's generator.
            fn pickFrom(sim: *Simulator, comptime T: type, items: []const T) T {
                return items[sim.random().uintLessThan(usize, items.len)];
            }

            fn weights(sim: *Simulator) Err![@typeInfo(Choice).@"enum".field_names.len]u32 {
                const held: u32 = @intFromBool(sim.held.items.len != 0);
                const in_flight: u32 = @intFromBool((try sim.flying()).len != 0 or
                    (try sim.waitingCancellable()).len != 0);
                // The executors finish their effects, and a host takes no progress of an
                // executor's effect from the shell, nor its outcome: the session answers those it
                // plays the shell for.
                const answered: u32 = @intFromBool(sim.answersAny());
                const reports: u32 = @intFromBool((try sim.flyingAnswered()).len != 0);
                // In an exploration, what was never done comes first: an edit where an action
                // never sent waits for a valid form, before an action that is available.
                const to_fill: u32 = @intFromBool(sim.keepsKind(.edit) and try sim.editMissing());
                const unsent: u32 = @intFromBool(to_fill == 0 and (try sim.unsentAvailable() or
                    (if (sim.shownNow()) |shown| try sim.toward(shown) != null else false)));
                const to_fail: u32 = @intFromBool(sim.keepsKind(.fail) and sim.heldUnfailed() != null);
                // In a directed turn, an error of a held effect leads nearer than its end does.
                const fail_toward: u32 = @intFromBool(sim.keepsKind(.fail) and try sim.heldToward() != null);
                const runs_on: u32 = @intFromBool(has_sources and sim.rt.runs.items.len != 0);
                // A run that ends by itself is on, and, in an exploration, one of a source no run
                // of which ended yet.
                var ends_on: u32 = 0;
                var unended: u32 = 0;
                if (comptime ended_sources.count != 0) for (sim.rt.runs.items) |box| if (endsSource(box.run.source)) {
                    ends_on = 1;
                    if (sim.exploring() and !sim.wasReached(.{ .source_ended = box.run.source })) unended = 1;
                };
                sim.prunePassed();
                // Through a host a report can be late only while the call waits at an effect the
                // session holds as the shell: as likely as that the session finishes that one.
                const passed: u32 = if (sim.lateNow() != null) 6 else 0;
                const unreported: u32 = @intFromBool(sim.passedUnreported() != null);
                var out: [@typeInfo(Choice).@"enum".field_names.len]u32 = undefined;
                for (&out, 0..) |*w, i| {
                    const choice: Choice = @fromBackingInt(@intCast(i));
                    w.* = if (!sim.keepsKind(choice)) 0 else switch (choice) {
                        .send => 10 + 30 * unsent,
                        .edit => 4 + 120 * to_fill,
                        .misuse => 1,
                        .finish => 6 * answered,
                        .fail => 2 * held + 20 * to_fail + 40 * fail_toward,
                        .progress => reports,
                        .cancel => in_flight,
                        .task => @intFromBool(has_tasks),
                        .change => 2,
                        .post => runs_on,
                        .late => passed + late_weight * unreported,
                        .end => ends_on + end_weight * unended,
                    };
                }
                return out;
            }

            /// How much more likely a report for a step a call has left is, in an exploration,
            /// where it would be the first for the effect of that step.
            const late_weight = 20;

            /// How much more likely an end of a run is, in an exploration, while a run is on of a
            /// source no run of which ended yet.
            const end_weight = 20;

            /// A session through a host sends an action that quits once in this many sends of an
            /// action of its view, where the view offers one: a session of a few hundred messages
            /// quits about once, at a time of its choosing, and runs long enough to reach the
            /// states a long session does.
            const quit_weight = 128;

            /// Chooses a message of one kind and sends it. False if there is none to send now.
            fn pick(sim: *Simulator, choice: Choice) Err!bool {
                const r = sim.random();
                switch (choice) {
                    .send => return sim.pickSend(),
                    .edit => return sim.pickEdit(),
                    .misuse => return sim.pickMisuse(),
                    .finish => {
                        var shells: std.ArrayList(usize) = .empty;
                        for (sim.held.items, 0..) |h, i| if (h.shell) try shells.append(sim.scratch.allocator(), i);
                        if (shells.items.len == 0) return false;
                        return sim.answerAsShell(sim.pickFrom(usize, shells.items));
                    },
                    .fail => {
                        const index = try sim.heldToward() orelse sim.heldUnfailed() orelse
                            r.uintLessThan(usize, sim.held.items.len);
                        return sim.pickFail(index);
                    },
                    .progress => {
                        const index = sim.pickFrom(usize, try sim.flyingAnswered());
                        return sim.progress(index, r.int(u32));
                    },
                    .cancel => {
                        var cancellable: std.ArrayList(usize) = .empty;
                        for (try sim.flying()) |i| {
                            const request = sim.held.items[i].request;
                            if (request.cancellable) try cancellable.append(sim.scratch.allocator(), i);
                        }
                        const waiting = try sim.waitingCancellable();
                        const n = cancellable.items.len + waiting.len;
                        if (n == 0) return false;
                        const k = r.uintLessThan(usize, n);
                        if (k < cancellable.items.len) return sim.cancel(cancellable.items[k], sim.leftSeed());
                        return sim.cancelWaiting(waiting[k - cancellable.items.len]);
                    },
                    .task => {
                        if (comptime !has_tasks) return false;
                        return sim.pickTask(free_tasks[r.uintLessThan(usize, free_tasks.len)]);
                    },
                    .change => return sim.change(.{ .seed = r.int(u32) }),
                    .post => {
                        if (comptime !has_sources) return false;
                        const runs = sim.rt.runsOn(sim.scratch.allocator());
                        if (runs.len == 0) return false;
                        const at = r.uintLessThan(usize, runs.len);
                        var k: usize = 0;
                        for (runs[0..at]) |before| k += @intFromBool(before.source == runs[at].source);
                        return sim.post(runs[at].source, k, r.int(u64));
                    },
                    .late => {
                        if (comptime !has_effects) return false;
                        sim.prunePassed();
                        if (sim.passed.items.len == 0) return false;
                        const index = sim.passedUnreported() orelse at: {
                            var now: std.ArrayList(usize) = .empty;
                            for (sim.passed.items, 0..) |p, i| {
                                if (sim.lateFits(p)) try now.append(sim.scratch.allocator(), i);
                            }
                            if (now.items.len == 0) return false;
                            break :at sim.pickFrom(usize, now.items);
                        };
                        const late = sim.pickFrom(Late, std.enums.values(Late));
                        return sim.lateReport(index, late, r.int(u64));
                    },
                    .end => return sim.pickEnd(),
                }
            }

            /// Ends a run that is on of a source whose runs end by themselves, with an error a
            /// runner could end it with, or none, each as likely: the errors an effect can end
            /// with, but `Cancelled`, and `Internal`, which the host makes of any error a runner
            /// returns. An error that carries data only where the world says what its data is
            /// (`World.ended`). In an exploration, an error, or none, that no run of the source
            /// ended with comes first.
            fn pickEnd(sim: *Simulator) Err!bool {
                if (comptime ended_sources.count == 0) return false;
                const a = sim.scratch.allocator();
                var endable: std.ArrayList(Rt.Run) = .empty;
                for (sim.rt.runsOn(a)) |on| if (endsSource(on.source)) try endable.append(a, on);
                if (endable.items.len == 0) return false;
                const on = sim.pickFrom(Rt.Run, endable.items);
                var errors: std.ArrayList(?M.Error) = .empty;
                try errors.append(a, null);
                for (std.enums.values(M.Error)) |name| {
                    if (!failsWith(name) and name != .Internal) continue;
                    if (!sim.world.ends_with_data and executorDataError(name) != null) continue;
                    try errors.append(a, name);
                }
                if (sim.exploring()) {
                    var untried: std.ArrayList(?M.Error) = .empty;
                    for (errors.items) |err| {
                        if (!sim.runEndedWith(on.source, err)) try untried.append(a, err);
                    }
                    if (untried.items.len != 0) return sim.end(on, sim.pickFrom(?M.Error, untried.items));
                }
                return sim.end(on, sim.pickFrom(?M.Error, errors.items));
            }

            /// In an exploration, did a run of `source` end by itself with `err`, or none?
            fn runEndedWith(sim: *const Simulator, source: M.Source, err: ?M.Error) bool {
                const i = endIndex(source, err);
                return sim.known.?.ended.isSet(i) or sim.ended_here.isSet(i);
            }

            /// Lets go of the steps whose call the runtime no longer holds: it
            /// ended, and what is late for it is late for the call.
            fn prunePassed(sim: *Simulator) void {
                if (comptime !has_effects) return;
                var kept: usize = 0;
                for (sim.passed.items) |p| {
                    if (!sim.rt.holds(p.id)) {
                        sim.freePassed(p);
                        continue;
                    }
                    sim.passed.items[kept] = p;
                    kept += 1;
                }
                sim.passed.shrinkRetainingCapacity(kept);
            }

            /// Does a report for the passed step `p` reach the runtime now as one for a step its
            /// call has left? Always where the simulator hands it over itself. Through a host,
            /// where the call's outcome of that step was handled and the call waits at a later
            /// one, whoever runs it: an executor, the shell, or nobody yet, as the call waits for
            /// its turn; or where the call asks the person, at that step or a later one, as the
            /// effect of its step ended with a question. The host refuses a shell's report only
            /// of the step an executor runs, and drops one for a call that ended.
            fn lateFits(sim: *Simulator, p: *const Passed) bool {
                if (comptime !has_effects) return false;
                if (sim.session == null) return true;
                const now = sim.rt.request(p.id) orelse return false;
                if (now.step < p.step) return false;
                if (sim.asksNow(p.id)) return true;
                return now.step > p.step and now.waitsFor() != null;
            }

            /// Does the call `id` ask the person now?
            fn asksNow(sim: *Simulator, id: u64) bool {
                if (comptime !has_operations) return false;
                for (sim.rt.running(sim.scratch.allocator())) |r| if (r.id == id) return r.asking != null;
                return false;
            }

            /// The place in `passed` of the first step a report can be late for now (`lateFits`).
            fn lateNow(sim: *Simulator) ?usize {
                if (comptime !has_effects) return null;
                for (sim.passed.items, 0..) |p, i| if (sim.lateFits(p)) return i;
                return null;
            }

            /// Does the session answer a held effect itself, as the shell, with its result, its
            /// progress and what is late for it?
            fn answersAny(sim: *const Simulator) bool {
                for (sim.held.items) |h| if (h.shell) return true;
                return false;
            }

            /// The places in `held` of the effects the simulator answers itself whose calls are
            /// in flight (`flying`).
            fn flyingAnswered(sim: *Simulator) Allocator.Error![]const usize {
                const flies = try sim.flying();
                var out: std.ArrayList(usize) = .empty;
                for (flies) |i| if (sim.held.items[i].shell) try out.append(sim.scratch.allocator(), i);
                return out.items;
            }

            /// In an exploration, the place in `passed` of a step whose effect no report for a
            /// step its call had left reached yet, and that a report can be late for now
            /// (`lateFits`).
            fn passedUnreported(sim: *Simulator) ?usize {
                if (comptime !has_effects) return null;
                if (!sim.exploring()) return null;
                for (sim.passed.items, 0..) |p, i| {
                    if (!sim.wasReached(.{ .stale = p.effect }) and sim.lateFits(p)) return i;
                }
                return null;
            }

            /// In an exploration, has the call `id` passed a step whose effect no report for a step
            /// its call had left reached yet?
            fn lateFor(sim: *const Simulator, id: u64) bool {
                if (comptime !has_effects) return false;
                if (!sim.exploring()) return false;
                for (sim.passed.items) |p| if (p.id == id and !sim.wasReached(.{ .stale = p.effect })) return true;
                return false;
            }

            /// Keeps the step `request` waited for, which ended with `outcome`, if the runtime
            /// still holds its call, which is then at a later step.
            fn keepPassed(sim: *Simulator, request: *const Request, outcome: Outcome) Allocator.Error!void {
                if (comptime !has_effects) unreachable;
                if (!sim.rt.holds(request.call.id)) return;
                const p = try sim.gpa.create(Passed);
                p.* = .{
                    .arena = .init(sim.gpa),
                    .op = request.call.op,
                    .id = request.call.id,
                    .window = if (request.call.window) |w| w.id else null,
                    .step = request.step,
                    .effect = request.waitsFor().?,
                    .outcome = undefined,
                };
                p.outcome = typed.clone(p.arena.allocator(), outcome);
                sim.passed.append(sim.gpa, p) catch |e| {
                    sim.freePassed(p);
                    return e;
                };
            }

            fn freePassed(sim: *Simulator, p: *Passed) void {
                if (comptime !has_effects) unreachable;
                p.arena.deinit();
                sim.gpa.destroy(p);
            }

            /// The places in `held` of the effects whose calls are still in
            /// flight. The effect of a concurrent call that a newer one
            /// replaced is held, but its call is not in flight.
            fn flying(sim: *Simulator) Allocator.Error![]const usize {
                var out: std.ArrayList(usize) = .empty;
                for (sim.held.items, 0..) |h, i| {
                    if (sim.inFlight(h.request.call.id)) try out.append(sim.scratch.allocator(), i);
                }
                return out.items;
            }

            fn inFlight(sim: *const Simulator, id: u64) bool {
                if (sim.rt.background.contains(id)) return true;
                return sim.rt.request(id) != null;
            }

            // ---- the host ----

            /// A message that may end the call `id` was sent: a report of its effect, which ends
            /// it `cancelled` or not, or a cancel, which ends it cancelled where its step waits
            /// for the turn of its effect. The later of them that the runtime takes decides how a
            /// marked call ended: it is kept until the message led to an event (`tookEnding`).
            fn mayEnd(sim: *Simulator, id: u64, cancelled: bool) void {
                if (comptime !has_any_tasks) return;
                for (sim.marked.items) |mark| if (mark.id == id) {
                    sim.ending.append(sim.gpa, .{ .id = id, .cancelled = cancelled }) catch {
                        sim.ending_lost = true;
                    };
                };
            }

            /// The message heard last led to `ev`: where the runtime took it, what it may end
            /// decides how each marked call it names ended (`mayEnd`); a refused one decides
            /// nothing.
            fn tookEnding(sim: *Simulator, ev: Event) Allocator.Error!void {
                if (comptime !has_any_tasks) return;
                defer sim.ending.clearRetainingCapacity();
                if (sim.ending_lost) {
                    sim.ending_lost = false;
                    return error.OutOfMemory;
                }
                if (ev == .rejected) return;
                for (sim.ending.items) |e| for (sim.marked.items) |*mark| if (mark.id == e.id) {
                    mark.cancelled = e.cancelled;
                };
            }

            /// In a hosted session, or its replay: the runtime received `input` while it shows
            /// `last`, what the last shown event showed. The tasks run once more are kept until
            /// the marks are held against the runtime.
            fn hear(sim: *Simulator, input: Rt.Input, last: ?*const Shown) void {
                sim.marks_told.clearRetainingCapacity();
                sim.ending.clearRetainingCapacity();
                sim.tally.heard(sim.rt, input, last);
                switch (sim.tally.message) {
                    .resolve => |r| sim.mayEnd(r.id, sim.tally.message.cancelled()),
                    .cancel => |id| sim.mayEnd(id, true),
                    else => {},
                }
                switch (input) {
                    .send => |s| sim.cancelledBy(s.window, s.action, last),
                    else => {},
                }
            }

            /// The action `action`, sent to the window `window` or to the app for null while it
            /// shows `last`, cancels the calls of an operation (`.cancelOf`) where it is offered:
            /// each call it cancels may end as the driver's cancel ends one (`mayEnd`).
            fn cancelledBy(sim: *Simulator, window: ?u64, action: M.Action, last: ?*const Shown) void {
                if (comptime !has_any_tasks) return;
                const shown = last orelse return;
                var op: ?m.Index = null;
                var of_window: ?u64 = null;
                if (window) |w| {
                    const open = shown.window(w) orelse return;
                    if (!contains(open.actions, action)) return;
                    const info = findAccepted((open.top() orelse return).view, action) orelse return;
                    op = info.def.do.cancels();
                    if (!info.app) of_window = w;
                } else if (contains(shown.app_actions, action)) op = appAction(action).?.do.cancels();
                const cancels = op orelse return;
                for (sim.rt.running(sim.scratch.allocator())) |r| {
                    if (@backingInt(r.op) == cancels and r.window == of_window and r.cancellable and !r.cancelling)
                        sim.mayEnd(r.id, true);
                }
            }

            /// After a message that ended a call, whatever ended it: a resolve of its effect, a
            /// newer call, its first step, a close or a quit that stopped it, a cancel or a way's
            /// stop. A marked call that ended starts its task again, unless it ended cancelled and
            /// no start marked it while it was cancelling. Where the
            /// task's condition holds after the message, in its window with a view open and no
            /// close waiting, or in no window for a task of the app, a call of it began: it runs,
            /// or it ended at its first step, and the runtime told of it (`begun`). A call that a
            /// close or a quit stopped is of a window that closes or of a session that ends.
            fn endedMarked(sim: *Simulator, ev: Event, begun: []const bool) void {
                if (comptime !has_any_tasks) return;
                var kept: usize = 0;
                for (sim.marked.items) |mark| {
                    if (sim.inFlight(mark.id)) {
                        sim.marked.items[kept] = mark;
                        kept += 1;
                        continue;
                    }
                    if (mark.cancelled and !mark.again) continue;
                    // No task starts again while a quit is on its way.
                    if (ev == .finished or ev == .failed or sim.rt.quitPhase() != .none) continue;
                    const top: ?Rt.Frame = if (mark.window) |w| sim.rt.top(w) orelse continue else null;
                    if (mark.window) |w| if (ev == .shown) if (ev.shown.window(w)) |open| if (open.closing) continue;
                    if (begun[@backingInt(mark.task)] or sim.callOfTask(mark.task, mark.window) != null) continue;
                    const cx = .{
                        .state = sim.rt.state(),
                        .view = if (top) |f| @as(?M.View, f.view) else null,
                        .window = if (mark.window) |w| @as(?WindowCx, .{ .rt = sim.rt, .window = w }) else null,
                    };
                    if (M.conditions.taskWhen(mark.task, cx)) sim.not_run = mark.task;
                }
                sim.marked.shrinkRetainingCapacity(kept);
            }

            /// The id of the call of `which` in flight in the window `window`, or in none for null,
            /// if one is.
            fn callOfTask(sim: *const Simulator, which: M.Task, window: ?u64) ?u64 {
                for (sim.rt.background.values()) |b| {
                    if (b.request.call.task == which and b.window == window) return b.request.call.id;
                }
                return null;
            }

            /// Copies `r`, which the runtime frees when the request ends.
            fn hold(sim: *Simulator, r: *const Request) Allocator.Error!*Held {
                if (comptime !has_operations) unreachable;
                const h = try sim.gpa.create(Held);
                h.* = .{ .arena = .init(sim.gpa), .request = undefined };
                errdefer sim.freeHeld(h);
                const copy = try h.arena.allocator().create(Request);
                copy.* = typed.clone(h.arena.allocator(), r.*);
                h.request = copy;
                return h;
            }

            fn freeHeld(sim: *Simulator, h: *Held) void {
                if (comptime !has_operations) unreachable;
                h.arena.deinit();
                sim.gpa.destroy(h);
            }

            // ---- choosing messages ----

            /// An action offered in an open window, or by the app for null.
            const Aimed = struct { window: ?*const OpenWindow, action: M.Action };

            /// The actions offered in an open window, or by the app for null.
            const Offered = struct { window: ?*const OpenWindow, actions: []M.Action };

            /// Chooses a window among those of the last event, or the app, and an action offered
            /// there, and sends it.
            fn pickSend(sim: *Simulator) Err!bool {
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                // In an exploration, the actions never sent in their view come first, `quit` among
                // them, and those that lead to a case of a route no round took, wherever they are
                // offered. A session sends a `quit` once in `quit_weight` sends, and ends there.
                // Then a window or the app is chosen, and actions offered there.
                var fresh: std.ArrayList(Aimed) = .empty;
                var quits: std.ArrayList(Aimed) = .empty;
                var places: std.ArrayList(Offered) = .empty;
                for (shown.windows) |*w| try sim.sortOffered(a, shown, w, w.actions, &fresh, &quits, &places);
                try sim.sortOffered(a, shown, null, shown.app_actions, &fresh, &quits, &places);
                sim.shuffle(Aimed, fresh.items);
                for (fresh.items) |x| if (try sim.trySend(shown, x.window, x.action)) |sent| return sent;
                if (try sim.toward(shown)) |x| if (try sim.trySend(shown, x.window, x.action)) |sent| return sent;
                if (quits.items.len != 0 and sim.random().uintLessThan(u32, quit_weight) == 0) {
                    sim.shuffle(Aimed, quits.items);
                    for (quits.items) |x| if (try sim.trySend(shown, x.window, x.action)) |sent| return sent;
                }
                if (places.items.len == 0) return false;
                const place = if (places.items.len == 1) places.items[0] else sim.pickFrom(Offered, places.items);
                sim.shuffle(M.Action, place.actions);
                for (place.actions[0..@min(5, place.actions.len)]) |action| {
                    if (try sim.trySend(shown, place.window, action)) |sent| return sent;
                }
                return false;
            }

            /// Sorts the actions `actions` offered in the window `w` of `shown`, or by the app for
            /// null, but those the session leaves out (`Swarm`): those an exploration wants first
            /// into `fresh`, those that quit, which a session sends whatever it leaves
            /// out, into `quits`, and the others as a place of `places`, where there are some.
            fn sortOffered(
                sim: *Simulator,
                a: Allocator,
                shown: *const Shown,
                w: ?*const OpenWindow,
                actions: []const M.Action,
                fresh: *std.ArrayList(Aimed),
                quits: *std.ArrayList(Aimed),
                places: *std.ArrayList(Offered),
            ) Allocator.Error!void {
                const asking: ?M.Operation = if (w) |open| askingIn(shown, open) else null;
                var others: std.ArrayList(M.Action) = .empty;
                for (actions) |action| {
                    // A session draws its quit apart from the features.
                    const quit = defOf(w, action).?.do == .quit;
                    if (!quit and !sim.keepsAction(action)) continue;
                    // The view that takes it: the top one, or one only transient views cover.
                    const taker: ?*const OpenView = if (w) |open| takerIn(open, action) else null;
                    const view: ?M.View = if (taker) |t| t.view else null;
                    if (sim.exploring()) if (view) |v| if (sim.wants(v, action, asking)) {
                        try fresh.append(a, .{ .window = w, .action = action });
                        continue;
                    };
                    if (!quit) {
                        try others.append(a, action);
                    } else try quits.append(a, .{ .window = w, .action = action });
                }
                if (others.items.len != 0) try places.append(a, .{ .window = w, .actions = others.items });
            }

            /// Sends `action` to the window `w` of `shown`, or to the app for null, with a payload
            /// made for it; null if there is no value for it now.
            fn trySend(sim: *Simulator, shown: *const Shown, w: ?*const OpenWindow, action: M.Action) Err!?bool {
                const payload = sim.payloadOf(action, defOf(w, action).?, w) catch |e| switch (e) {
                    error.NoValue => return null,
                    else => |other| return other,
                };
                return try sim.send(if (w) |open| atOf(shown, open) else null, action, payload);
            }

            fn pickEdit(sim: *Simulator) Err!bool {
                if (comptime !has_forms) return false;
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                // The forms of the open views of every window whose close doesn't wait.
                const Open = struct { window: *const OpenWindow, form: M.Form };
                var forms: std.ArrayList(Open) = .empty;
                for (shown.windows) |*w| if (!w.closing) for (w.stack) |*open| {
                    if (M.formOf(open.view)) |f| try forms.append(a, .{ .window = w, .form = f });
                };
                if (forms.items.len == 0) return false;
                // In an exploration, the form an action never sent waits for comes first, and
                // an edit fills the whole form now and then, there more often than not.
                const missing: ?Open = for (shown.windows) |*w| {
                    if (sim.formToFill(shown, w)) |f| break .{ .window = w, .form = f };
                } else null;
                const whole = sim.exploring() and
                    sim.random().uintLessThan(u8, 4) < @as(u8, if (missing == null) 1 else 3);
                const chosen = missing orelse sim.pickFrom(Open, forms.items);
                switch (chosen.form) {
                    inline else => |form| {
                        const F = @FieldType(M.Fields, @tagName(form));
                        if (F == void) return false;
                        const info = @typeInfo(F).@"struct";
                        if (info.field_names.len == 0) return false;
                        // One field changes, or every one.
                        const only = if (whole) null else sim.random().uintLessThan(usize, info.field_names.len);
                        const fields = switch (try sim.formFields(form, chosen.window, only)) {
                            .fields => |fields| fields,
                            .missing => return false,
                        };
                        return sim.edit(atOf(shown, chosen.window), @unionInit(M.Fields, @tagName(form), fields));
                    },
                }
            }

            /// The fields of an edit of `form`, or the name of a field the world has no value for
            /// now (`formFields`).
            fn Filled(comptime form: M.Form) type {
                return union(enum) { fields: @FieldType(M.Fields, @tagName(form)), missing: []const u8 };
            }

            /// The fields of an edit of `form` in the window `w`, each a value of the maker
            /// (`typedText`): every one where `only` is null, else the field at `only` and every
            /// one that must be there, the others left out. A field that may be left out is, in a
            /// whole form, where the world has no value for it now; any other such field is
            /// `.missing`.
            fn formFields(
                sim: *Simulator,
                comptime form: M.Form,
                w: *const OpenWindow,
                only: ?usize,
            ) Err!Filled(form) {
                const F = @FieldType(M.Fields, @tagName(form));
                const info = @typeInfo(F).@"struct";
                var fields: F = undefined;
                inline for (info.field_names, info.field_types, 0..) |name, Field, i| {
                    const optional = @typeInfo(Field) == .optional;
                    const Child = if (optional) @typeInfo(Field).optional.child else Field;
                    @field(fields, name) = if (optional and only != null and i != only.?)
                        null
                    else
                        sim.typedText(Child, .{ .form = form }, name, w) catch |e| switch (e) {
                            error.NoValue => if (optional and only == null) null else return .{ .missing = name },
                            else => |other| return other,
                        };
                }
                return .{ .fields = fields };
            }

            /// A value for a form field: text a validator may refuse for a
            /// string and for the text of a `uim.Secret`, otherwise a value of the field's type.
            fn typedText(
                sim: *Simulator,
                comptime T: type,
                place: Place,
                name: []const u8,
                window: ?*const OpenWindow,
            ) GenError!T {
                if (T != []const u8) return sim.value(T, place, name, window, 0);
                if (try sim.picked(T, place, name, window)) |text| return text;
                // One character too, so that a rule that asks for two by mistake is met.
                return sim.pickFrom([]const u8, &.{ "", "x", "topic", "two words", long_text });
            }

            /// Messages a correct shell would not send, to a window with a view open. They must be
            /// rejected and change nothing, but for a submit whose form is not valid, which the form
            /// refuses. An action of the app's is checked against no revision, so none is sent stale.
            fn pickMisuse(sim: *Simulator) Err!bool {
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                var viewed: std.ArrayList(*const OpenWindow) = .empty;
                for (shown.windows) |*w| if (w.top() != null) try viewed.append(a, w);
                if (viewed.items.len == 0) return false;
                const w = if (viewed.items.len == 1) viewed.items[0] else sim.pickFrom(*const OpenWindow, viewed.items);
                const at = atOf(shown, w);
                const view = w.top().?.view;
                var unavailable: std.ArrayList(M.Action) = .empty;
                for (try actionsOf(a, view)) |action| {
                    if (!contains(w.actions, action)) try unavailable.append(a, action);
                }
                var own: std.ArrayList(M.Action) = .empty;
                for (w.actions) |action| {
                    const taker = takerIn(w, action) orelse continue;
                    if (!findAccepted(taker.view, action).?.app) try own.append(a, action);
                }
                var kinds: std.ArrayList(Misuse) = .empty;
                if (unavailable.items.len != 0) try kinds.append(a, .unavailable);
                if (own.items.len != 0) try kinds.append(a, .stale);
                if (w.actions.len != 0) try kinds.append(a, .payload);
                if (kinds.items.len == 0) return false;
                switch (sim.pickFrom(Misuse, kinds.items)) {
                    .unavailable => {
                        const action = sim.pickFrom(M.Action, unavailable.items);
                        return sim.misuse(at, .unavailable, action, .none);
                    },
                    .stale => return sim.misuse(at, .stale, sim.pickFrom(M.Action, own.items), .none),
                    .payload => {
                        // No payload for an action that takes one, and another action's for one that takes none.
                        const action = sim.pickFrom(M.Action, w.actions);
                        if (defOf(w, action).?.payload != 0) return sim.misuse(at, .payload, action, .none);
                        inline for (@typeInfo(M.Payload).@"union".field_names) |name| {
                            const T = @FieldType(M.Payload, name);
                            if (T != void)
                                return sim.misuse(at, .payload, action, @unionInit(M.Payload, name, typed.blank(T)));
                        }
                        return false;
                    },
                }
            }

            /// Does the simulator fail an effect, or end a run, with the error?
            /// Not with one no effect ends with (`M.reportable`), and not with
            /// `Cancelled`, which an effect ends with when the simulator
            /// cancels its call.
            fn failsWith(name: M.Error) bool {
                return name != .Cancelled and M.reportable(name);
            }

            fn pickFail(sim: *Simulator, index: usize) Err!bool {
                const a = sim.scratch.allocator();
                // In a directed turn, an error whose route leads nearer than the call's end does.
                var toward_errors: std.ArrayList(M.Error) = .empty;
                try sim.errorsToward(index, &toward_errors);
                if (toward_errors.items.len != 0)
                    return sim.fail(index, sim.pickFrom(M.Error, toward_errors.items), sim.leftSeed());
                // The errors with a route of their own where the call was made, then one of the others.
                var names: std.ArrayList(M.Error) = .empty;
                for (routeLists(&sim.held.items[index].request.call)) |routes| {
                    for (routes) |route| {
                        const name: M.Error = @fromBackingInt(@intCast(route.@"error" orelse continue));
                        if (!failsWith(name)) continue;
                        if (std.mem.indexOfScalar(M.Error, names.items, name) != null) continue;
                        try names.append(a, name);
                    }
                }
                var others: std.ArrayList(M.Error) = .empty;
                for (std.enums.values(M.Error)) |name| {
                    if (!failsWith(name) or name == .Internal) continue;
                    if (std.mem.indexOfScalar(M.Error, names.items, name) != null) continue;
                    try others.append(a, name);
                }
                if (sim.exploring()) {
                    // In an exploration, an error the effect never ended with comes first: one
                    // with a route of its own, then any other.
                    const effect = sim.held.items[index].request.waitsFor().?;
                    for ([_][]const M.Error{ names.items, others.items }) |list| {
                        var untried: std.ArrayList(M.Error) = .empty;
                        for (list) |name| {
                            if (!sim.tried(effect, name)) try untried.append(a, name);
                        }
                        if (untried.items.len != 0)
                            return sim.fail(index, sim.pickFrom(M.Error, untried.items), sim.leftSeed());
                    }
                }
                if (others.items.len != 0) try names.append(a, sim.pickFrom(M.Error, others.items));
                if (names.items.len == 0) return false;
                return sim.fail(index, sim.pickFrom(M.Error, names.items), sim.leftSeed());
            }

            // ---- sending messages (each returns false if it doesn't apply now) ----

            /// Sends `action` with `payload` to the window `at`, or to the app for null, where it
            /// is offered there.
            fn send(sim: *Simulator, at: ?WindowAt, action: M.Action, payload: M.Payload) Err!bool {
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (at) |x| windowAt(shown, x) orelse return false else null;
                if (!contains(if (w) |open| open.actions else shown.app_actions, action)) return false;
                const text = switch (payload) {
                    inline else => |case| try show(a, case),
                };
                const what = try a.print("send {t} {s}{s}", .{ action, text, try whereTo(a, w) });
                return sim.session.?.queueSend(w, action, payload, what);
            }

            /// Edits the form of an open view of the window `at`, whose close doesn't wait.
            fn edit(sim: *Simulator, at: WindowAt, fields: M.Fields) Err!bool {
                if (comptime !has_forms) unreachable;
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                const w = windowAt(shown, at) orelse return false;
                const form = std.meta.activeTag(fields);
                const open = for (w.stack) |*v| {
                    if (M.formOf(v.view) == form) break true;
                } else false;
                if (!open or w.closing) return false;
                // While the app decides to quit, it takes the edits of the form of the view the call
                // a quit runs first asks with alone.
                const quitting = switch (sim.rt.quitPhase()) {
                    .none => false,
                    .deciding => !(quitAsksIn(shown, w) and M.formOf(w.top().?.view) == form),
                    .waiting => true,
                };
                const text = switch (fields) {
                    inline else => |x| try show(a, x),
                };
                const what = try a.print("edit {t} {s}{s}", .{ form, text, try whereTo(a, w) });
                const input: Rt.Input = .{ .edit = .{ .window = w.id, .fields = fields, .revision = w.revision } };
                return sim.session.?.queue(input, .{
                    .expect = if (quitting) .busy else .taken,
                    .says = try a.print("an edit of the open form {t} was rejected", .{form}),
                    .what = what,
                });
            }

            fn misuse(sim: *Simulator, at: WindowAt, kind: Misuse, action: M.Action, payload: M.Payload) Err!bool {
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                const w = windowAt(shown, at) orelse return false;
                const view = (w.top() orelse return false).view;
                const info = findAccepted(view, action) orelse return false;
                if (contains(w.actions, action) == (kind == .unavailable)) return false;
                if (kind == .stale and info.app) return false;
                const revision = w.revision - @intFromBool(kind == .stale);
                return sim.session.?.queue(.{ .send = .{
                    .window = w.id,
                    .action = action,
                    .payload = payload,
                    .revision = revision,
                } }, .{
                    .expect = switch (kind) {
                        .unavailable => .unavailable,
                        .stale => .stale,
                        .payload => .payload,
                    },
                    .what = try a.print("misuse ({t})", .{kind}),
                    .submits = info.def.valid_form,
                });
            }

            /// The shell runs the held effect at `index` in `held` and reports its outcome.
            fn answerAsShell(sim: *Simulator, index: usize) Err!bool {
                if (comptime !has_operations) return false;
                if (!sim.held.items[index].shell) return false;
                const h = sim.held.orderedRemove(index);
                defer sim.freeHeld(h);
                const s = sim.session.?;
                const key: Key = .{ .id = h.request.call.id, .step = h.request.step };
                try s.runAsShell(h.request, s.stopped.contains(key));
                return true;
            }

            /// The held effect at `index` in `held` fails with `error_name`, where the world's
            /// `fail` makes the failure.
            fn fail(sim: *Simulator, index: usize, error_name: M.Error, seed: u64) Err!bool {
                if (comptime !has_operations) return false;
                const a = sim.scratch.allocator();
                const held = sim.held.items[index];
                const world = sim.world;
                const failed = world.vtable.fail(held.arena.allocator(), world.ptr, held.request, error_name) catch |e|
                    return sim.hookFailed("fail", e);
                const err = failed orelse return false;
                const h = sim.held.orderedRemove(index);
                defer sim.freeHeld(h);
                try sim.askLeft(h.arena.allocator(), h.request, err, seed);
                const call = &h.request.call;
                const effect = h.request.waitsFor().?;
                sim.effectEnded(effect, .{ .failure = err });
                const what = try a.print("fail {t} {t} #{d} with {t}", .{ call.op, effect, call.id, err.name });
                // Its executor returns the failure in place of running it, or the session reports
                // it as the shell.
                const s = sim.session.?;
                const decided: HistoryEntry = .{ .fail = .{
                    .id = call.id,
                    .step = h.request.step,
                    .@"error" = error_name,
                    .seed = seed,
                } };
                if (h.shell) {
                    try s.record(decided);
                    try s.report(h.request, .{ .failure = err }, what);
                    return true;
                }
                try s.decide(h.request, err, decided);
                try s.logLine(what);
                return true;
            }

            /// The shell reports progress of the held effect at `index` in `held`.
            fn progress(sim: *Simulator, index: usize, seed: u64) Err!bool {
                if (comptime !has_effects) return false;
                const a = sim.scratch.allocator();
                const held = sim.held.items[index].request;
                const call = &held.call;
                if (!sim.inFlight(call.id)) return false;
                const shown = sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (call.window) |made_in| shown.window(made_in.id) else null;
                // The data comes from the step's own seed, so a replay sends the same.
                const outer = sim.prng;
                sim.prng = .init(seed);
                defer sim.prng = outer;
                const data = try sim.progressData(held.waitsFor().?, w) orelse return false;
                const what = try a.print("progress #{d}", .{call.id});
                // The shell reports the progress of its effect.
                const input: Rt.Input = .{ .progress = .{ .id = call.id, .step = held.step, .data = data } };
                return sim.session.?.queue(input, .{ .expect = .any, .what = what });
            }

            /// The data of a report of progress of `effect`, made from the generator for the
            /// window `w`, the call's: null where the project has no value for it.
            fn progressData(sim: *Simulator, effect: M.Effect, w: ?*const OpenWindow) Err!?M.Progress {
                switch (effect) {
                    inline else => |e| {
                        const made = sim.value(M.ProgressOf(e), .{ .progress = e }, "", w, 0) catch |err| switch (err) {
                            error.NoValue => return null,
                            else => |other| return other,
                        };
                        return @unionInit(M.Progress, @tagName(e), made);
                    },
                }
            }

            /// Reports for a step its call has left, the passed step at `index` in `passed`, which
            /// the caller pruned (`prunePassed`), as `late` says: the runtime must refuse it as
            /// stale, and nothing it shows changes.
            fn lateReport(sim: *Simulator, index: usize, late: Late, seed: u64) Err!bool {
                if (comptime !has_effects) return false;
                const a = sim.scratch.allocator();
                const p = sim.passed.items[index];
                const shown = sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (p.window) |id| shown.window(id) else null;
                // The data comes from the step's own seed, so a replay sends the same.
                const outer = sim.prng;
                sim.prng = .init(seed);
                defer sim.prng = outer;
                const data: ?M.Progress = if (late != .progress)
                    null
                else
                    try sim.progressData(p.effect, w) orelse return false;
                const failure: Outcome = .{ .failure = .{ .name = .Internal, .cause = "simulated late" } };
                const what = try a.print("late {t} of {t} {t} #{d} step {d}", .{ late, p.op, p.effect, p.id, p.step });
                // The shell reports it, and the host hands the shell no event of a report refused
                // as stale: the session holds it, and counts its point, where the runtime tells
                // its recorder what the message led to (`ledHosted`).
                const input: Rt.Input = switch (late) {
                    .outcome => .{ .resolve = .{ .id = p.id, .step = p.step, .outcome = p.outcome } },
                    .failure => .{ .resolve = .{ .id = p.id, .step = p.step, .outcome = failure } },
                    .progress => .{ .progress = .{ .id = p.id, .step = p.step, .data = data.? } },
                };
                return sim.session.?.queue(input, .{ .expect = .any, .what = what });
            }

            /// The executor gives the held effect at `index` in `held` up at once: it ends with
            /// `Cancelled`, which the call's `step` is handed.
            fn cancel(sim: *Simulator, index: usize, seed: u64) Err!bool {
                if (comptime !has_operations) return false;
                const a = sim.scratch.allocator();
                const id = sim.held.items[index].request.call.id;
                if (!sim.inFlight(id) or !sim.held.items[index].request.cancellable) return false;
                // While a quit waits, or a close of the call's window, the executors of the calls
                // it waits for were told to stop, and the runtime takes no cancel of one: the
                // executor of a call that can be cancelled gives up at once. While the app decides
                // to quit, the runtime takes a cancel of the call a quit runs first alone.
                const quitting = switch (sim.rt.quitPhase()) {
                    .none => false,
                    .deciding => id != sim.rt.quit_call,
                    .waiting => true,
                } or sim.rt.isClosing(id);
                // The executor gives up in place of running the effect, and the cancel goes to
                // the host.
                const s = sim.session.?;
                const h = sim.held.orderedRemove(index);
                defer sim.freeHeld(h);
                const cause = try a.print("{t} was cancelled", .{h.request.call.op});
                const failure: OpError = .{ .name = .Cancelled, .cause = cause };
                try sim.askLeft(h.arena.allocator(), h.request, failure, seed);
                sim.effectEnded(h.request.waitsFor().?, .{ .failure = failure });
                const step = h.request.step;
                const gave_up: HistoryEntry = .{ .cancel = .{ .id = id, .step = step, .seed = seed } };
                const what = try a.print("cancel #{d}", .{id});
                const asks: Sent = .{
                    .expect = .taken,
                    .says = "cancelling a cancellable request in flight was rejected",
                    .what = what,
                };
                // The shell is asked to cancel, and reports that its effect gave up.
                if (h.shell) {
                    try s.record(gave_up);
                    if (!quitting) _ = try s.queue(.{ .cancel = id }, asks);
                    try s.report(h.request, .{ .failure = failure }, try a.print("give up #{d}", .{id}));
                    return true;
                }
                try s.decide(h.request, failure, gave_up);
                if (quitting) {
                    try s.logLine(what);
                    return true;
                }
                return s.queue(.{ .cancel = id }, asks);
            }

            /// The ids of the calls the runtime shows running that can be cancelled and are not
            /// cancelling, and have no effect in flight: a call that asks the person, one whose
            /// step waits for the turn of its effect, and one that waits for a call of its subject.
            fn waitingCancellable(sim: *Simulator) Allocator.Error![]const u64 {
                const a = sim.scratch.allocator();
                var out: std.ArrayList(u64) = .empty;
                if (comptime !has_operations) return out.items;
                for (sim.rt.running(a)) |r| {
                    if (r.cancellable and !r.cancelling and r.effect == null) try out.append(a, r.id);
                }
                return out.items;
            }

            /// The driver cancels the call `id`, which has no effect in flight (`waitingCancellable`):
            /// its question or its step that waits for a turn ends with `Cancelled`, or it is marked
            /// as cancelling while it waits for its subject.
            fn cancelWaiting(sim: *Simulator, id: u64) Err!bool {
                const what = try sim.scratch.allocator().print("cancel #{d}, which waits", .{id});
                return sim.session.?.queue(.{ .cancel = id }, .{
                    .expect = .taken,
                    .says = "cancelling a cancellable call that waits was rejected",
                    .what = what,
                });
            }

            /// The seed of a step that fails or cancels an effect, which drives the world's `left`:
            /// drawn only for a world that has the hook, so one without it takes the course it
            /// takes without the hook.
            fn leftSeed(sim: *Simulator) u64 {
                return if (sim.world.leaves) sim.random().int(u64) else 0;
            }

            /// The world is told what the effect `request` waits for left, which ends with
            /// `failure`, before the call is handed it: from a generator of the step's own `seed`,
            /// with `a` for what it allocates. A session asks so of an effect it holds, and its
            /// replay where the history says so.
            fn askLeft(sim: *Simulator, a: Allocator, request: *const Request, failure: OpError, seed: u64) Err!void {
                var prng: std.Random.DefaultPrng = .init(seed);
                const world = sim.world;
                world.vtable.left(a, world.ptr, request, failure, prng.random()) catch |e|
                    return sim.hookFailed("left", e);
            }

            /// Starts `which` in a window of its kind with a view open, or in none for a task of
            /// the app. False where there is no such window.
            fn pickTask(sim: *Simulator, which: M.Task) Err!bool {
                if (comptime !has_tasks) unreachable;
                const a = sim.scratch.allocator();
                const shown = sim.shownNow() orelse return false;
                const kind = M.kindOfTask(which) orelse return sim.task(null, which);
                var of_kind: std.ArrayList(*const OpenWindow) = .empty;
                for (shown.windows) |*w| if (w.kind == kind and w.top() != null) try of_kind.append(a, w);
                if (of_kind.items.len == 0) return false;
                const w = if (of_kind.items.len == 1)
                    of_kind.items[0]
                else
                    sim.pickFrom(*const OpenWindow, of_kind.items);
                return sim.task(atOf(shown, w), which);
            }

            /// Starts `which` in the window `at` with a view open, or in none for null. A task of
            /// the app starts once the session shows something (`waitsUnseen`).
            fn task(sim: *Simulator, at: ?WindowAt, which: M.Task) Err!bool {
                if (comptime !has_tasks) unreachable;
                const shown = sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (at) |x| windowAt(shown, x) orelse return false else null;
                if (w) |open| {
                    if (open.top() == null) return false;
                } else if (waitsUnseen(shown)) return false;
                const id: ?u64 = if (w) |open| open.id else null;
                const what = try sim.scratch.allocator().print("task {t}{s}", .{
                    which,
                    try whereTo(sim.scratch.allocator(), w),
                });
                const input: Rt.Input = .{ .start_task = .{ .window = id, .task = which } };
                return sim.session.?.queue(input, .{ .expect = .any, .what = what });
            }

            /// A start marked the call of `mark`: a mark while it was cancelling holds however
            /// the call ends, whatever marked it before.
            fn markCall(sim: *Simulator, mark: Marked) Allocator.Error!void {
                if (comptime !has_any_tasks) unreachable;
                for (sim.marked.items) |*x| if (x.id == mark.id) {
                    x.again = x.again or mark.again;
                    return;
                };
                try sim.marked.append(sim.gpa, mark);
            }

            /// In a session, or its replay: the message the tally heard last led to `ev`, and
            /// `started` are the calls that asked for an effect in it; `last` is what the last
            /// shown event showed. What the message reached is counted by the tally
            /// (`Tally.led`). A host hands the shell no event of a report refused as stale, nor of
            /// a task that can't start now, so what holds for them is held here: a start of a task
            /// that runs once more is never refused as `already_running`, and the runtime takes
            /// one outcome of a step and no second. Every refusal is held to what is shown
            /// (`heldToLast`), the one reading of the runtime here.
            fn ledHosted(sim: *Simulator, ev: Event, started: []const *const Request, last: ?*const Shown) Err!void {
                defer sim.forgetReleased();
                if (comptime has_effects) if (sim.explorer) |ex| for (started) |asks| {
                    const effect = asks.waitsFor().?;
                    ex.asks(effect);
                    if (tables.operations[@backingInt(asks.call.op)].asks.len != 0)
                        ex.asked_by_asking.set(@backingInt(effect));
                    const before: Key = .{ .id = asks.call.id, .step = asks.step -| 1 };
                    if (asks.step != 0) if (sim.tally.asked.get(before)) |first| {
                        ex.follows.set(@as(usize, @backingInt(first.effect)) * effect_count + @backingInt(effect));
                    };
                };
                try sim.tally.led(sim.gpa, ev, started, FromMessages{ .sim = sim });
                try sim.tookEnding(ev);
                switch (ev) {
                    .rejected => |refused| try sim.heldToLast(refused, last),
                    .shown => |now| {
                        sim.refused_edits = 0;
                        if (sim.world.measures.len != 0) sim.built(now, last);
                    },
                    .finished, .failed => {},
                }
                const taken = ev != .rejected;
                switch (sim.tally.message) {
                    .start => |t| {
                        if (comptime !has_any_tasks) unreachable;
                        if (runsOnceMore(t.task) and !taken and ev.rejected.reason == .already_running)
                            return sim.violate("{t} runs once more, but a start of it was refused as running", .{
                                t.task,
                            });
                    },
                    .resolve => |r| {
                        if (comptime !has_effects) unreachable;
                        if (!taken) return;
                        const key: Key = .{ .id = r.id, .step = r.step };
                        if ((try sim.resolved.getOrPut(sim.gpa, key)).found_existing) return sim.violate(
                            "the runtime took a second outcome of step {d} of #{d}, which its call had left",
                            .{ r.step, r.id },
                        );
                    },
                    .end => |e| if (taken) if (e.source) |source| sim.endedRun(source, e.@"error"),
                    else => {},
                }
            }

            /// Drops what is kept of each step of the calls the runtime let go of in the message
            /// that led to its event: the tally's, the outcomes taken, and in a session what its
            /// executors ran, what it was handed, told to stop of and decided. No message about
            /// such a call reaches the runtime after, as a host drops it (`Runtime.isLate`).
            fn forgetReleased(sim: *Simulator) void {
                for (sim.tally.released.items) |r| for (0..r.step + 1) |step| {
                    const key: Key = .{ .id = r.id, .step = @intCast(step) };
                    _ = sim.resolved.remove(key);
                    const s = sim.session orelse continue;
                    _ = s.ran.remove(key);
                    _ = s.handed.remove(key);
                    _ = s.stopped.remove(key);
                    _ = s.decided.remove(key);
                };
                sim.tally.forget();
            }

            /// Counts the work of the shown event `now` (`Work`): every view model of it was built
            /// for it, and those changed that differ from what the same entry of the same window
            /// showed in `before`, the shown event before it, or that it did not show.
            fn built(sim: *Simulator, now: *const Shown, before: ?*const Shown) void {
                for (now.windows) |*w| {
                    const was: ?*const OpenWindow = was: {
                        const b = before orelse break :was null;
                        for (b.windows) |*other| if (other.id == w.id) break :was other;
                        break :was null;
                    };
                    for (w.stack, 0..) |*open, i| {
                        const counted = &sim.work[@backingInt(open.view)];
                        counted.models += 1;
                        counted.rows += rowsOf(open.view_model);
                        const old: ?*const Rt.OpenView = if (was) |o|
                            (if (i < o.stack.len and o.stack[i].view == open.view) &o.stack[i] else null)
                        else
                            null;
                        if (old) |o| {
                            if (typed.eql(open.view_model, o.view_model)) continue;
                            counted.changed_models += 1;
                            counted.changed_rows += changedRows(open.view_model, o.view_model);
                        } else {
                            counted.changed_models += 1;
                            counted.changed_rows += rowsOf(open.view_model);
                        }
                    }
                }
            }

            /// A message the runtime refused, as `refused` says, changed nothing shown: the
            /// picture the runtime holds now is `last`, what the last shown event showed, value for
            /// value, as a refusal makes no picture. A refused edit is the one exception, a message
            /// the core could not read among them: each counts once in the `edits` of its form, so
            /// the forms shown count up to as many more edits as were refused since `last`. Held
            /// while a session runs, from its first shown event to its end.
            fn heldToLast(sim: *Simulator, refused: Rt.Rejected, last: ?*const Shown) Err!void {
                if (refused.message == .edit) sim.refused_edits += 1;
                const before = last orelse return;
                switch (sim.rt.status) {
                    .running, .deciding, .quitting => {},
                    .new, .finished, .failed => return,
                }
                _ = sim.picture_arena.reset(.retain_capacity);
                const a = sim.picture_arena.allocator();
                var now = sim.rt.picture(a).*;
                if (sim.refused_edits != 0 and now.windows.len == before.windows.len) {
                    var left = sim.refused_edits;
                    const windows = try a.dupe(OpenWindow, now.windows);
                    for (windows, before.windows) |*w, b| {
                        if (w.stack.len != b.stack.len) continue;
                        const stack = try a.dupe(Rt.OpenView, w.stack);
                        for (stack, b.stack) |*open, was_open| {
                            const counted = if (open.form) |*f| f else continue;
                            const was = was_open.form orelse continue;
                            if (counted.form() != was.form() or counted.edits < was.edits) continue;
                            if (counted.edits - was.edits > left) continue;
                            left -= counted.edits - was.edits;
                            counted.edits = was.edits;
                        }
                        w.stack = stack;
                    }
                    now.windows = windows;
                }
                var where: std.Io.Writer.Allocating = .init(a);
                const differs = whereDiffers(&where.writer, now, before.*) catch return error.OutOfMemory;
                if (!differs) return;
                return sim.violate("a message the runtime refused changed what is shown: {t}, refused as {t} ({s}), " ++
                    "differs first at {s}", .{
                    std.meta.activeTag(refused.message),
                    refused.reason,
                    refused.detail,
                    if (where.written().len == 0) "the whole" else where.written(),
                });
            }

            /// What the tally tells the session: every point but an effect asked for and how it
            /// ended, which the session counts where its world runs the effect or it fails one
            /// (`effectEnded`).
            const FromMessages = struct {
                sim: *Simulator,

                fn reach(f: FromMessages, p: Point) void {
                    switch (p) {
                        .asked, .result, .failed => {},
                        else => f.sim.reach(p),
                    }
                }
            };

            /// A run of `source` that was on ended by itself with `err`, or none: the exploration
            /// knows it ended so (`Known.ended`).
            fn endedRun(sim: *Simulator, source: M.Source, err: ?M.Error) void {
                if (comptime !has_sources) unreachable;
                if (sim.explorer) |ex| ex.ended.set(endIndex(source, err));
                sim.ended_here.set(endIndex(source, err));
            }

            /// In a hosted session, or its replay: the message heard last showed `ev`, the last of
            /// those the runtime handled since the last event. Each call the probe told a start
            /// marked in it, by `start_task`, a run or a way that starts its task, is marked here
            /// too while it runs; the marks are then held against the runtime as where the
            /// simulator sends a message (`endedMarked`), with the tasks the probe told were run
            /// once more since the last event.
            fn shownHosted(sim: *Simulator, ev: Event) Allocator.Error!void {
                if (comptime !has_any_tasks) return;
                defer sim.told.once_more = @splat(false);
                defer sim.marks_told.clearRetainingCapacity();
                if (ev != .shown) return;
                for (sim.marks_told.items) |mark| if (sim.inFlight(mark.id)) try sim.markCall(mark);
                sim.endedMarked(ev, &sim.told.once_more);
            }

            /// The world changes from outside, as its `disturb` says with the seed, or its
            /// `disturbAs` with the case of its `Change` (`World.disturbBy`): a step if it
            /// changed, which notifies the core if the hook says with what. Nothing if it didn't
            /// change, or while the session shows nothing yet (`waitsUnseen`).
            fn change(sim: *Simulator, by: Change) Err!bool {
                const a = sim.scratch.allocator();
                if (waitsUnseen(sim.shownNow() orelse return false)) return false;
                const s = sim.session.?;
                const disturbed = sim.world.disturbBy(a, by) catch |e| return switch (by) {
                    .seed => sim.hookFailed("disturb", e),
                    .named => sim.hookFailed("disturbAs", e),
                };
                if (disturbed != .unchanged) try s.record(.{ .change = by });
                switch (disturbed) {
                    .unchanged => return false,
                    .changed => {
                        // The core is sent nothing: what it shows is checked against the world
                        // that changed behind it.
                        sim.reach(.changed);
                        try s.logLine("change");
                        try s.checkNow(sim.rt.calls(a));
                        return true;
                    },
                    .notified => |notification| {
                        const kind = std.meta.activeTag(notification);
                        return s.queue(.{ .notify = notification }, .{
                            .expect = if (sim.rt.quitPhase() != .none) .busy else .taken,
                            .says = try a.print("the notification {t} was rejected", .{kind}),
                            .what = try a.print("change, notify {t}", .{kind}),
                        });
                    },
                }
            }

            /// The run at `k` among the runs of `source` that are on posts
            /// what the world says, or what its interval posts. Nothing for
            /// a run that is off.
            fn post(sim: *Simulator, source: M.Source, k: usize, seed: u64) Err!bool {
                if (comptime !has_sources) unreachable;
                const a = sim.scratch.allocator();
                var at: usize = 0;
                const on = for (sim.rt.runsOn(a)) |of| {
                    if (of.source != source) continue;
                    if (at == k) break of;
                    at += 1;
                } else return false;
                const posted: Posted = switch (source) {
                    inline else => |s| intervalOf(s),
                } orelse blk: {
                    var prng: std.Random.DefaultPrng = .init(seed);
                    const said = sim.world.vtable.post(a, sim.world.ptr, on, prng.random()) catch |e|
                        return sim.hookFailed("post", e);
                    try sim.session.?.record(.{ .post = .{ .run = on.id, .seed = seed } });
                    break :blk said orelse return false;
                };
                const s = sim.session.?;
                switch (posted) {
                    .notification => |notification| {
                        const kind = std.meta.activeTag(notification);
                        return s.queue(.{ .post = .{ .run = on.id, .notification = notification } }, .{
                            .expect = .taken,
                            .says = try a.print("{t} posted {t} for a run that is on, but it was rejected", .{
                                source,
                                kind,
                            }),
                            .what = try a.print("post {t} #{d} {t}", .{ source, on.id, kind }),
                        });
                    },
                    .task => |started| return s.queue(.{ .post_task = .{ .run = on.id, .task = started } }, .{
                        .expect = .started,
                        .says = try a.print("{t} started {t} for a run that is on, but it was rejected", .{
                            source,
                            started,
                        }),
                        .what = try a.print("post {t} #{d} task {t}", .{ source, on.id, started }),
                    }),
                }
            }

            /// The run `on` ends by itself with `err`, or none, as the shell's runner of it tells
            /// the host: of an error that carries data, the world's `ended` makes it, and the run
            /// does not end where it makes none. Its answer is shown whether the run is still on
            /// as the core handles it or a message before turned it off, which the runtime takes
            /// for a race: it is never refused. The history holds the message, with the error and
            /// its data, and nothing else of it: `ended` changes nothing.
            fn end(sim: *Simulator, on: Rt.Run, err: ?M.Error) Err!bool {
                if (comptime !has_sources) unreachable;
                const a = sim.scratch.allocator();
                const failure: ?OpError = if (err) |name| blk: {
                    const world = sim.world;
                    const made = world.vtable.ended(a, world.ptr, on, name) catch |e| return sim.hookFailed("ended", e);
                    break :blk made orelse return false;
                } else null;
                const with: []const u8 = if (err) |name| try a.print(" with {t}", .{name}) else "";
                return sim.session.?.queue(.{ .end_run = .{ .run = on.id, .@"error" = failure } }, .{
                    .expect = .taken,
                    .says = try a.print("a run of {t} ended by itself, but its end was rejected", .{on.source}),
                    .what = try a.print("end {t} #{d}{s}", .{ on.source, on.id, with }),
                });
            }

            // ---- values from types ----

            /// What the world says a user could pick for the field `name` at
            /// `place`, if it is of the type `T`, in the window of the place,
            /// `window`: null if the field means nothing special there,
            /// `error.NoValue` if there is nothing to pick right now.
            fn picked(
                sim: *Simulator,
                comptime T: type,
                place: Place,
                name: []const u8,
                window: ?*const OpenWindow,
            ) GenError!?T {
                const case = if (T == []const u8) "bytes" else if (@typeInfo(T) == .int) "int" else return null;
                const world = sim.world;
                const found = world.vtable.candidates(sim.scratch.allocator(), world.ptr, place, name, window) catch |e|
                    return sim.hookFailed("candidates", e);
                const candidates = found orelse return null;
                if (std.meta.activeTag(candidates) != @field(std.meta.Tag(Candidates), case))
                    return sim.violate("the candidates for {s} are not of its type, {s}", .{ name, case });
                const picks = @field(candidates, case);
                if (picks.len == 0) return error.NoValue;
                if (T == []const u8) return sim.pickFrom(T, picks);
                const chosen = sim.pickFrom(i64, picks);
                return std.math.cast(T, chosen) orelse
                    sim.violate("the candidate {d} for {s} is not a {s}", .{ chosen, name, @typeName(T) });
            }

            /// The payload of an action sent to the window `window`, or to the
            /// app for null: a value of its type, with the fields that may be
            /// left out only now and then.
            fn payloadOf(
                sim: *Simulator,
                action: M.Action,
                def: *const m.Action,
                window: ?*const OpenWindow,
            ) GenError!M.Payload {
                inline for (@typeInfo(M.Payload).@"union".field_names, 0..) |name, case| {
                    if (case == def.payload) {
                        const made = try sim.value(@FieldType(M.Payload, name), .{ .payload = action }, "", window, 0);
                        return @unionInit(M.Payload, name, made);
                    }
                }
                unreachable; // an action's payload is a case of `M.Payload`
            }

            /// A value of the type `T` for the field `name` at `place`.
            /// `error.NoValue` if a value is needed that the user could not
            /// pick right now.
            fn value(
                sim: *Simulator,
                comptime T: type,
                place: Place,
                name: []const u8,
                window: ?*const OpenWindow,
                depth: u8,
            ) GenError!T {
                const a = sim.scratch.allocator();
                const r = sim.random();
                if (T == void) return;
                if (try sim.picked(T, place, name, window)) |pick_| return pick_;
                if (T == []const u8) return "sample";
                // A secret is typed as a text is, by the name of its field.
                if (T == Secret) return .{ .text = try sim.typedText([]const u8, place, name, window) };
                switch (@typeInfo(T)) {
                    .bool => return r.boolean(),
                    .int => return r.intRangeAtMost(T, 0, @min(5, std.math.maxInt(T))),
                    .float => return @floatFromInt(r.intRangeAtMost(u8, 0, 5)),
                    .@"enum" => |e| return std.enums.values(T)[r.uintLessThan(usize, e.field_names.len)],
                    .optional => |o| {
                        // A struct that holds itself ends after a few levels.
                        const boxed = @typeInfo(o.child) == .pointer and @typeInfo(o.child).pointer.size == .one;
                        if (boxed and depth >= 2) return null;
                        if (r.boolean()) return null;
                        if (!boxed) return try sim.value(o.child, place, name, window, depth);
                        const Child = @typeInfo(o.child).pointer.child;
                        const box = try a.create(Child);
                        box.* = try sim.value(Child, place, name, window, depth + 1);
                        return box;
                    },
                    .pointer => |p| {
                        if (p.size == .one) {
                            // A case of a union through which it holds itself.
                            const item = try a.create(p.child);
                            item.* = try sim.value(p.child, place, name, window, depth + 1);
                            return item;
                        }
                        const items = try a.alloc(p.child, r.intRangeAtMost(usize, 1, 3));
                        for (items) |*item| item.* = try sim.value(p.child, place, name, window, depth);
                        return items;
                    },
                    .@"struct" => |s| {
                        var out: T = undefined;
                        inline for (s.field_names, s.field_types) |field, Field|
                            @field(out, field) = try sim.value(Field, place, field, window, depth);
                        return out;
                    },
                    .@"union" => |u| {
                        // A case, and a value of it, named as a field by the name of the case.
                        // A union that holds itself ends after a few levels, with a case
                        // that holds no union or struct, where it has one.
                        var cases: [u.field_names.len]usize = undefined;
                        var count: usize = 0;
                        inline for (u.field_types, 0..) |Case, i| {
                            if (depth < 2 or comptime leafCase(Case)) {
                                cases[count] = i;
                                count += 1;
                            }
                        }
                        const pick_ = if (count == 0)
                            r.uintLessThan(usize, u.field_names.len)
                        else
                            cases[r.uintLessThan(usize, count)];
                        inline for (u.field_names, u.field_types, 0..) |case, Case, i| if (i == pick_)
                            return @unionInit(T, case, try sim.value(Case, place, case, window, depth + 1));
                        unreachable;
                    },
                    else => @compileError("no random value of a " ++ @typeName(T)),
                }
            }

            fn shuffle(sim: *Simulator, comptime T: type, items: []T) void {
                var i = items.len;
                while (i > 1) : (i -= 1) {
                    std.mem.swap(T, &items[i - 1], &items[sim.random().uintLessThan(usize, i)]);
                }
            }

            // ---- windows ----

            /// The open window of `shown` a step names, if it is open.
            fn windowAt(shown: *const Shown, at: WindowAt) ?*const OpenWindow {
                var k: usize = 0;
                for (shown.windows) |*w| {
                    if (w.kind != at.kind) continue;
                    if (k == at.k) return w;
                    k += 1;
                }
                return null;
            }

            /// How a step names `w`, an open window of `shown`.
            fn atOf(shown: *const Shown, w: *const OpenWindow) WindowAt {
                var k: usize = 0;
                for (shown.windows) |*other| {
                    if (other.id == w.id) break;
                    k += @intFromBool(other.kind == w.kind);
                }
                return .{ .kind = w.kind, .k = k };
            }

            /// Does the session show nothing yet: no window shows a view, and a blocking call
            /// runs, as while a start waits? Then the simulator answers calls and sends what the
            /// windows and the app offer, but no change from outside and no task of the app.
            fn waitsUnseen(shown: *const Shown) bool {
                for (shown.windows) |*w| if (w.top() != null) return false;
                for (shown.running) |r| if (r.mode == .blocking) return true;
                return false;
            }

            /// Where a message goes, as the log says it: nothing for a machine that names no
            /// windows, " to Kind #id" for a window, " to the app" for none.
            fn whereTo(a: Allocator, w: ?*const OpenWindow) Allocator.Error![]const u8 {
                if (comptime !M.names_windows) return "";
                const open = w orelse return " to the app";
                return a.print(" to {t} #{d}", .{ open.kind, open.id });
            }

            /// Where an action was offered, as a violation says it: the top view, of its window
            /// where the machine names windows, the window with no view, or the app.
            fn placeOf(a: Allocator, w: ?*const OpenWindow) Allocator.Error![]const u8 {
                const open = w orelse return "the app";
                const top = open.top() orelse return a.print("{t} #{d}, with no view", .{ open.kind, open.id });
                if (comptime !M.names_windows) return @tagName(top.view);
                return a.print("{t} of {t} #{d}", .{ top.view, open.kind, open.id });
            }

            // ---- invariants ----

            /// What the last shown event showed, which is what the runtime shows while the core
            /// thread hands it an event, every open window: the session's own copy, which stays
            /// until its next event; null before the first.
            fn shownNow(sim: *Simulator) ?*const Shown {
                return sim.session.?.last;
            }

            /// Checks the invariants on `shown`, with `calls`, the calls the runtime holds now
            /// (`Runtime.calls`), and the world's properties of a step from `before`, the picture
            /// the check before saw, where `shown` is newer (`Pictures.checking`).
            fn check(sim: *Simulator, before: ?*const Shown, shown: ?*const Shown, calls: []const Rt.InTurn) Err!void {
                const s = shown orelse return sim.reachedNamed();
                var problems: Problems = .{ .arena = sim.scratch.allocator() };
                // Once the runtime finished, `shown` is the last event before it: what the last
                // message left is held, and the world's check, and nothing of what is shown.
                if (sim.rt.status == .finished) try sim.leftHolds(&problems) else try sim.generic(s, calls, &problems);
                sim.world.vtable.check(sim.world.ptr, sim, s, &problems) catch |e| return sim.hookFailed("check", e);
                if (before) |b| sim.world.vtable.check_step(sim.world.ptr, sim, b, s, &problems) catch |e|
                    return sim.hookFailed("checkStep", e);
                if (problems.list.items.len != 0) return sim.violate("{s}", .{problems.list.items[0]});
                try sim.measure();
                try sim.reachedNamed();
            }

            /// Reads the world's measures after a check, with the work of the events since the
            /// check before, and fails where one with a bound is past it, or one grew past the
            /// world's `growth` over its window while what it is held against stayed as large.
            fn measure(sim: *Simulator) Err!void {
                if (sim.world.measures.len == 0) return;
                defer sim.work = @splat(.{});
                sim.checks += 1;
                const work: Work = .{ .views = &sim.work };
                for (sim.world.measures, 0..) |declared, k| {
                    const bound = declared.bound orelse continue;
                    const now = sim.world.vtable.measure(sim.world.ptr, k, &work);
                    const most = now.shown / 100 * bound.percent +| now.shown % 100 * bound.percent / 100 +| bound.by;
                    if (now.value <= most) continue;
                    return sim.violate("{s} was {d} at the check {d}, more than {d} percent of {s}, {d}, and {d}", .{
                        declared.name, now.value, sim.checks, bound.percent, declared.against, now.shown, bound.by,
                    });
                }
                const growth = sim.world.growth orelse return;
                if (sim.unmeasured < growth.after) {
                    sim.unmeasured += 1;
                    return;
                }
                const n = sim.world.measures.len;
                const window: u64 = growth.window;
                if (sim.samples.len == 0) sim.samples = try sim.gpa.alloc(World.Sample, growth.window * n);
                const at: usize = @intCast(sim.measured % window);
                for (sim.samples[at * n ..][0..n], sim.world.measures, 0..) |*sample, declared, k| {
                    if (declared.bound == null) sample.* = sim.world.vtable.measure(sim.world.ptr, k, &work);
                }
                sim.measured += 1;
                if (sim.measured < window) return;
                // The window's checks are those from `first` on, counted from 1; each end is an eighth.
                const first = sim.measured - window + 1;
                const eighth: u64 = window / 8;
                for (sim.world.measures, 0..) |declared, k| {
                    if (declared.bound != null) continue;
                    const early = sim.endOf(first, eighth, k);
                    const late = sim.endOf(sim.measured - eighth + 1, eighth, k);
                    if (late.shown > early.shown) continue;
                    const limit = early.value +| early.value / 100 * growth.percent +|
                        early.value % 100 * growth.percent / 100 +| growth.by;
                    if (late.value <= limit) continue;
                    return sim.violate(
                        "{s} grew from {d} to {d}, more than {d} percent and {d}, over the checks {d} to {d}, " ++
                            "while {s} went from {d} to {d}",
                        .{
                            declared.name, early.value,            late.value,                    growth.percent,
                            growth.by,     first + sim.unmeasured, sim.measured + sim.unmeasured, declared.against,
                            early.shown,   late.shown,
                        },
                    );
                }
            }

            /// The sample of the measure `k` with the least value over the `count` checks from the
            /// check `from` on, counted from 1: the value and what it was held against at that
            /// one check, the most where several checks have the least value. A value of one check
            /// is not held against what another showed.
            fn endOf(sim: *const Simulator, from: u64, count: u64, k: usize) World.Sample {
                const window: u64 = sim.world.growth.?.window;
                const n = sim.world.measures.len;
                var out: World.Sample = .{ .value = std.math.maxInt(u64), .shown = 0 };
                for (from..from + count) |number| {
                    const sample = sim.samples[@as(usize, @intCast((number - 1) % window)) * n + k];
                    if (sample.value > out.value) continue;
                    if (sample.value == out.value and sample.shown <= out.shown) continue;
                    out = sample;
                }
                return out;
            }

            /// The invariants that hold for every machine. Beside them, a start of a task that
            /// runs once more is never refused as `already_running`, and after a message that
            /// ended a call of one that a start marked, but cancelled, a call of the task began in
            /// it where a view is open and its condition holds (`endedMarked`). A call that ended
            /// in `Internal` is reported once, by what the probe was told, whether its route shows
            /// the error or not, and so is a call whose request changed while it ran
            /// (`heldRequest`). Those of a window hold per window, and a problem of one names its
            /// window where the machine names windows: its views, the actions it offers, which
            /// are its top view's, its global ones and the app's, a blocking call that keeps out
            /// the actions of its window only, and a closing window, which takes none but the one
            /// that quits and closes when its calls end. No two windows of a kind have equal params, and no call
            /// outlives its window, and none asks while it is being cancelled.
            fn generic(sim: *Simulator, shown: *const Shown, calls: []const Rt.InTurn, problems: *Problems) Err!void {
                const a = problems.arena;
                try sim.leftHolds(problems);
                if (sim.not_run) |unrun| try problems.add(
                    "{t} was started while it ran, and didn't run once more after its call ended, its condition held",
                    .{unrun},
                );
                const phase = sim.rt.quitPhase();
                if (shown.quit != phase)
                    try problems.add("Shown.quit is {t}, but the runtime's quit is {t}", .{ shown.quit, phase });
                // Each quit withdrawn counts once, and the count never goes back.
                if (shown.withdrawn != sim.withdrawals)
                    try problems.add("Shown.withdrawn is {d}, but {d} quits were withdrawn", .{
                        shown.withdrawn,
                        sim.withdrawals,
                    });

                const open = sim.rt.windows(a);
                var listed = open.len == shown.windows.len;
                if (listed) for (open, shown.windows) |ref, *w| {
                    listed = listed and ref.id == w.id and ref.kind() == w.kind and typed.eql(ref.window, w.params);
                };
                if (!listed) try problems.add("Shown.windows is not the open windows, in the order they opened", .{});
                for (shown.windows, 0..) |*w, i| {
                    for (shown.windows[0..i]) |*other| if (other.kind == w.kind and typed.eql(other.params, w.params))
                        try problems.add("the windows #{d} and #{d} of {t} have equal params", .{
                            other.id,
                            w.id,
                            w.kind,
                        });
                    var own: Problems = .{ .arena = a };
                    try sim.windowHolds(shown, w, calls, &own);
                    for (own.list.items) |problem| {
                        if (comptime M.names_windows)
                            try problems.add("in the window {t} #{d}: {s}", .{ w.kind, w.id, problem })
                        else
                            try problems.list.append(a, problem);
                    }
                }

                // The app's error is of an operation whose error can stay the app's, and its model
                // is built whenever the event carries it, and only then.
                if (sim.rt.appError()) |e| if (M.failedInTheApp(e.op) == null)
                    try problems.add("the app holds the error of {t}, whose error can't stay the app's", .{e.op});
                if (comptime M.AppErrorModel != void) {
                    if (shown.@"error" != null and shown.app_error_model == null)
                        try problems.add("Shown.error is set, and Shown.app_error_model is null", .{});
                    if (shown.@"error" == null and shown.app_error_model != null)
                        try problems.add("Shown.app_error_model is set, and Shown.error is null", .{});
                } else if (shown.app_error_model != null)
                    try problems.add("Shown.app_error_model is set, and the machine names no app_error_model", .{});
                if (shown.blocking(null)) |request| for (shown.app_actions) |action| {
                    if (appAction(action).?.do != .quit)
                        try problems.add("{t} is offered while the app waits for {t}", .{ action, request.op });
                };
                switch (sim.rt.quitPhase()) {
                    .none => sim.deciding_stacks = null,
                    .deciding => try sim.decidingHolds(shown, calls, problems),
                    .waiting => {
                        sim.deciding_stacks = null;
                        try sim.quittingHolds(shown, problems);
                    },
                }

                // No call outlives its window: a call in flight, or one a newer one replaced, is of
                // a window that is open, or of none.
                for (calls) |c| if (c.request.call.window) |ref| if (shown.window(ref.id) == null)
                    try problems.add("{t} #{d} is of the window #{d}, which is not open", .{
                        c.request.call.op,
                        c.request.call.id,
                        ref.id,
                    });
                for (shown.running) |r| if (r.window) |id| if (shown.window(id) == null)
                    try problems.add("{t} #{d} runs in the window #{d}, which is not open", .{ r.op, r.id, id });
                // A question asked while its call is being cancelled is cancelled at once.
                for (shown.running) |r| if (r.asking) |view| if (r.cancelling)
                    try problems.add("{t} #{d} asks with {t} while it is being cancelled", .{ r.op, r.id, view });
                if (has_operations) try turns(calls, problems);
                if (has_operations) try latestWins(calls, problems);
            }

            /// What the probe was told since the last check, which no event shows: a call that
            /// ended in `Internal`, by whatever route, and the first call whose request changed
            /// while it ran (`heldRequest`). Each is reported once.
            fn leftHolds(sim: *Simulator, problems: *Problems) Err!void {
                if (sim.internal) |e| {
                    try problems.add("an operation ended in Internal: {s}", .{e.cause});
                    sim.internal = null;
                    _ = sim.internal_arena.reset(.retain_capacity);
                }
                if (sim.request_changed) |c| {
                    try problems.add("the request of {t} #{d} changed while its call ran: what a request points " ++
                        "at lives, unchanged, until its call ends", .{ c.op, c.id });
                    sim.request_changed = null;
                }
            }

            /// The invariants of the open window `w` of `shown`: its stack is one main view with
            /// others on top, each with its params and the error it holds (`errorHolds`), and no
            /// deeper than the machine's `max_depth`, which the runtime fails the machine at; it
            /// offers what the runtime offers there, its top view's actions, global ones and the
            /// app's, or with no view the action that closes and the app's; `withheld` is right
            /// (`offerHolds`); a blocking call of its own keeps out every action but the one that
            /// quits, the one that closes and the app's; a view other than a main view can be
            /// left, but a dialog the model opens, which is open where its condition holds
            /// (`modelOpensHold`); the `requires` of every open view holds (`groundHolds`); the
            /// form is the top view's; and a close that waits takes no
            /// action but the one that quits, and has calls of its window to wait for but while a
            /// quit waits, which leaves the windows as they are.
            fn windowHolds(
                sim: *Simulator,
                shown: *const Shown,
                w: *const OpenWindow,
                calls: []const Rt.InTurn,
                problems: *Problems,
            ) Err!void {
                const depth = sim.rt.depth(w.id);
                var entries = w.stack.len == depth;
                if (entries) for (w.stack, 0..) |*open, i| {
                    const frame = sim.rt.frameAt(w.id, i);
                    entries = entries and open.view == frame.view and open.kind == viewOf(frame.view).kind and
                        std.meta.activeTag(open.view_model) == frame.view and typed.eql(open.params, frame.params);
                };
                if (!entries) try problems.add("Shown.stack is not the open views, each with its params", .{});
                // A view holds the error of an operation whose error routes open it, and one only
                // they open holds one whenever it is shown.
                if (entries) for (0..depth) |i| try errorHolds(sim.rt.frameAt(w.id, i), problems);
                // The bound the machine declares, which the stacks listed for it are within (stacks.zig).
                if (w.stack.len > M.max_depth) {
                    var views: []const u8 = "";
                    for (w.stack) |*open| views = try std.fmt.allocPrint(problems.arena, "{s}{s}{t}", .{
                        views,
                        if (views.len == 0) "" else ", ",
                        open.view,
                    });
                    try problems.add("the stack holds {d} views, more than the machine's max_depth of {d}: {s}", .{
                        w.stack.len,
                        M.max_depth,
                        views,
                    });
                }

                if (w.closing) {
                    // It takes the action that quits alone.
                    for (w.actions) |action| if (action != M.quit_action)
                        try problems.add("{t} is offered while a close waits", .{action});
                    for (w.stack, 0..) |*open, i| {
                        if (open.withheld.len != 0) try problems.add("actions are withheld while a close waits", .{});
                        for (open.actions) |action| if (action != M.quit_action or i + 1 != w.stack.len)
                            try problems.add("{t} is offered by {t} while a close waits", .{ action, open.view });
                    }
                    // While a quit waits, the windows stay as the quit left them: one whose close
                    // waited stays, closing, once its last call ended, until the session finishes.
                    if (sim.rt.quitPhase() != .waiting and !windowHasCalls(calls, w.id))
                        try problems.add("a close waits, and no call of the window runs", .{});
                }

                const top = w.top() orelse {
                    // With no view open, it offers the action that closes and the app's.
                    for (w.actions) |action| if (!closes(action) and appAction(action) == null)
                        try problems.add("{t} is offered with no view open", .{action});
                    if (!w.closing and sim.rt.quitPhase() == .none) for (shown.app_actions) |action| {
                        if (!contains(w.actions, action))
                            try problems.add("{t}, the app's, is not offered with no view open", .{action});
                    };
                    return;
                };
                const view = top.view;
                var one_main = viewOf(w.stack[0].view).kind == .main;
                for (w.stack[1..]) |*open| one_main = one_main and viewOf(open.view).kind != .main;
                if (!one_main)
                    try problems.add("the stack must be one main view with others on top, but has {d} views", .{depth});

                var leaves = false;
                var acts = false;
                for (w.actions) |action| {
                    // The view that takes it there, the top one or one only transient views cover.
                    const taker = takerIn(w, action) orelse {
                        try problems.add("{t} is available, and no view that takes the input offers it", .{action});
                        continue;
                    };
                    if (pointIndex(.{ .action = .{ .view = taker.view, .action = action } }) == null) {
                        const cannot = "{t} is available in {t}, where its condition can't hold";
                        try problems.add(cannot, .{ action, taker.view });
                    }
                    const info = findAccepted(taker.view, action) orelse continue;
                    const do = info.def.do;
                    acts = acts or (do != .quit and do != .close and !info.app);
                    if (taker != top) continue;
                    const to_main = do == .view and tables.views[do.view].kind == .main;
                    // The view a call asks with is left by an answer or a cancel.
                    leaves = leaves or do == .back or do == .home or to_main or info.def.question != null;
                }
                // A call that asks shows the view it asks with on top and waits for no effect; a
                // view an operation asks with is open only while a call of its window asks with it.
                // While the app decides to quit, the question of another call waits to open, and
                // the call a quit runs first asks over whatever is shown, a question among it.
                const deciding = sim.rt.quitPhase() == .deciding;
                var asked_with = false;
                for (shown.running) |r| if (r.window == w.id) if (r.asking) |asked| {
                    asked_with = asked_with or asked == view;
                    const waits = deciding and r.op != M.at_quit;
                    if (asked != view and !waits)
                        try problems.add("{t} asks with {t}, but {t} is on top", .{ r.op, asked, view });
                    if (r.effect) |e| try problems.add("{t} asks with {t} and waits for {t}", .{ r.op, asked, e });
                };
                if (askedWith(view) and !asked_with) try problems.add("{t} is open, and no call asks with it", .{view});
                if (!(deciding and quitAsksIn(shown, w))) for (w.stack[0 .. w.stack.len - 1]) |*under| {
                    if (askedWith(under.view))
                        try problems.add("{t} is open under {t}: nothing opens over a question", .{ under.view, view });
                };
                try sim.modelOpensHold(shown, w, problems);
                try sim.groundHolds(shown, w, problems);
                if (sim.rt.quitPhase() == .none) try sim.offerHolds(shown, w, problems);
                if (sim.rt.quitPhase() == .none and !w.closing) {
                    // A blocking call that asks lets the actions of the view it asks with through.
                    // A dialog the model opens is left when its condition stops holding.
                    if (shown.blocking(w.id)) |request| {
                        const waits = "actions are available while the machine waits for {t}";
                        if (acts) try problems.add(waits, .{request.op});
                    } else if (top.kind != .main and !leaves and m.openedOf(&tables, @backingInt(view)) == null) {
                        const stuck = "{t} cannot be left: no available action goes back, home or to a main view";
                        try problems.add(stuck, .{view});
                    }
                }

                if (has_forms) for (w.stack) |*open| {
                    const has_form = viewOf(open.view).form != null;
                    if (has_form != (open.form != null))
                        try problems.add("the entry of {t} carries a form that is not the view's", .{open.view});
                    if (open.form) |form| if (!form.valid) for (viewOf(open.view).accepts) |info| {
                        const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                        const invalid = "{t} is offered by {t} though its form {t} is not valid";
                        if (info.def.valid_form and contains(open.actions, action))
                            try problems.add(invalid, .{ action, open.view, form.form() });
                    };
                };
            }

            /// The error the open view of `frame` holds is one its hooks are handed
            /// (`M.ErrorHeld`): of an operation whose error routes open it, and there in a view
            /// only error routes open.
            fn errorHolds(frame: Rt.Frame, problems: *Problems) Err!void {
                switch (frame.view) {
                    inline else => |view| {
                        const H = M.ErrorHeld(view);
                        if (frame.@"error") |e| {
                            if (H == void or M.failedInto(view, e.op) == null)
                                try problems.add("{t} holds the error of {t}, whose error routes don't open it", .{
                                    view,
                                    e.op,
                                });
                        } else if (H != void and @typeInfo(H) != .optional) {
                            try problems.add("{t} holds no error, and only error routes open it", .{view});
                        }
                    },
                }
            }

            /// Does a call of the window `id` among `calls` run, or wait for an effect a newer call
            /// replaced?
            fn windowHasCalls(calls: []const Rt.InTurn, id: u64) bool {
                for (calls) |c| {
                    if (c.request.call.window) |ref| if (ref.id == id) return true;
                }
                return false;
            }

            /// What the top view of the open window `w` offers and withholds, beside a call that
            /// keeps an action out: an action of its view, global or of the app's that no call
            /// of its window keeps out, or of the app's slot for one of the app's, whose condition
            /// holds and whose form is valid where it needs one, is offered, wherever another
            /// window's calls are. `withheld` is exactly the actions whose condition gives `.no`
            /// with a reason, each with that reason, but those a call keeps out; none of them is
            /// offered, and each reason is one the condition can give in the view
            /// (`M.conditions.reasonsIn`). An action of the app acts in no window: its condition
            /// reads the answers of no window, as the runtime's does.
            fn offerHolds(sim: *Simulator, shown: *const Shown, w: *const OpenWindow, problems: *Problems) Err!void {
                for (w.stack, 0..) |*open, i| try sim.entryOfferHolds(shown, w, open, i, problems);
                // A send to the window takes what its top view offers, and what a view under it
                // that only transient views cover offers where the top view doesn't take it.
                const top = w.top().?;
                for (w.actions) |action| {
                    const taker = takerIn(w, action) orelse continue;
                    if (!contains(taker.actions, action)) {
                        const not_offered = "{t} is offered in the window, and {t} doesn't offer it";
                        try problems.add(not_offered, .{ action, taker.view });
                    }
                }
                for (top.actions) |action| if (!contains(w.actions, action))
                    try problems.add("{t} is offered by {t} on top, and not in the window", .{ action, top.view });
                for (w.stack[0 .. w.stack.len - 1]) |*open| {
                    if (open.covered != .transient) continue;
                    for (open.actions) |action| {
                        if (findAccepted(top.view, action) != null or contains(w.actions, action)) continue;
                        const left_out = "{t} is offered by {t} under transient views, and not in the window";
                        try problems.add(left_out, .{ action, open.view });
                    }
                }
            }

            /// What the open view `open`, at `index` of the stack of `w`, offers and withholds is
            /// what its view offers by its own rules, read with its own params, error and what
            /// the app core gives an action of it: what it offers once the views over it close
            /// (`offerHolds`). What covers it is what is over it.
            fn entryOfferHolds(
                sim: *Simulator,
                shown: *const Shown,
                w: *const OpenWindow,
                open: *const OpenView,
                index: usize,
                problems: *Problems,
            ) Err!void {
                const frame = sim.rt.frameAt(w.id, index);
                const on_top = index + 1 == w.stack.len;
                var covered: rt_mod.Covered = if (on_top) .none else .transient;
                for (w.stack[index + 1 ..]) |*over| if (over.kind == .dialog) {
                    covered = .dialog;
                };
                if (open.covered != covered) {
                    const wrong = "{t} is covered by {t}, but its entry says {t}";
                    try problems.add(wrong, .{ frame.view, covered, open.covered });
                }
                const cx = .{
                    .state = sim.rt.state(),
                    .view = @as(?M.View, frame.view),
                    .params = frame.params,
                    .@"error" = frame.errorInfo(),
                    .answers = Answers{ .rt = sim.rt, .window = w.id },
                    .window = @as(?WindowCx, .{ .rt = sim.rt, .window = w.id }),
                    .given = Given{ .rt = sim.rt, .window = w.id, .at = index },
                };
                const app_cx = .{
                    .state = sim.rt.state(),
                    .answers = Answers{ .rt = sim.rt, .window = null },
                    .given = Given{ .rt = sim.rt, .window = w.id },
                };
                if (M.conditions.brokenRelation(frame.view, cx)) |relation|
                    try problems.add("the relation {t} doesn't hold in {t}", .{ relation, frame.view });
                var matched: usize = 0;
                for (viewOf(frame.view).accepts) |*info| {
                    const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                    // An action an edit sends is neither offered nor withheld.
                    if (info.def.on_edit != null) {
                        if (contains(open.actions, action))
                            try problems.add("{t} is offered, and an edit sends it", .{action});
                        for (open.withheld) |held| if (held.action == action)
                            try problems.add("{t} is withheld, and an edit sends it", .{action});
                        continue;
                    }
                    // A window whose close waits takes the action that quits alone, of its top
                    // view, as its condition says, and withholds nothing.
                    const closed_out = w.closing and (action != M.quit_action or !on_top);
                    const kept_out = keptOut(shown, w.id, info) or closed_out;
                    const verdict = if (info.app)
                        M.conditions.appVerdict(info.place, app_cx)
                    else
                        M.conditions.verdict(.of(info), info.place, cx);
                    const invalid = info.def.valid_form and !(open.form orelse continue).valid;
                    if (!kept_out and verdict == .yes and !invalid and !contains(open.actions, action))
                        try problems.add("{t} is not offered by {t}, and no call of its window keeps it out", .{
                            action,
                            frame.view,
                        });
                    if (nothingToCancel(shown, w.id, info) and contains(open.actions, action))
                        try problems.add("{t} is offered, and no call is there for it to cancel", .{action});
                    if (comptime !M.has_reasons) continue;
                    const want: ?M.Reason = switch (verdict) {
                        .yes => null,
                        .no => |why| if (kept_out or w.closing) null else why,
                    };
                    const entry = for (open.withheld) |*held| {
                        if (held.action == action) break held;
                    } else null;
                    if (entry) |e| {
                        matched += 1;
                        if (contains(open.actions, action)) try problems.add("{t} is offered and withheld", .{action});
                        if (pointIndex(.{ .reason = .{ .view = frame.view, .reason = e.reason } }) == null)
                            try problems.add("{t} is withheld for {s} in {t}, where its condition can't give it", .{
                                action,
                                reasonName(e.reason),
                                frame.view,
                            });
                    }
                    if (want) |r| {
                        const said = if (entry) |e| reasonName(e.reason) else "nothing";
                        if (entry == null or !typed.eql(entry.?.reason, r))
                            try problems.add("{t} is withheld for {s}, but the entry's withheld says {s}", .{
                                action,
                                reasonName(r),
                                said,
                            });
                    } else if (entry) |e| try problems.add(
                        "{t} is in the entry's withheld for {s}, but its condition gives no reason, " ++
                            "or a call keeps it out",
                        .{ action, reasonName(e.reason) },
                    );
                }
                if (matched != open.withheld.len) {
                    const twice = "the entry's withheld holds an action twice, or one {t} doesn't accept";
                    try problems.add(twice, .{frame.view});
                }
            }

            /// While a quit waits, the runtime takes nothing but the reports of its calls: no
            /// window or app offers or withholds an action, no call can be cancelled, a call is in
            /// flight or a replaced one waits for its effect, and the views of every window are
            /// those the quit left.
            fn quittingHolds(sim: *Simulator, shown: *const Shown, problems: *Problems) Err!void {
                var offers = shown.app_actions.len != 0;
                for (shown.windows) |*w| {
                    offers = offers or w.actions.len != 0;
                    for (w.stack) |*open| offers = offers or open.actions.len != 0 or open.withheld.len != 0;
                }
                if (offers) try problems.add("actions are offered or withheld while a quit waits", .{});
                if (!sim.rt.hasCalls()) try problems.add("a quit waits, and no call runs", .{});
                for (shown.running) |r| if (r.cancellable)
                    try problems.add("{t} can be cancelled while a quit waits", .{r.op});
                const now = try problems.arena.alloc(Revised, shown.windows.len);
                for (now, shown.windows) |*r, *w| r.* = .{ .id = w.id, .revision = w.revision };
                const at = sim.quit_revisions orelse {
                    sim.quit_revisions = try sim.record.allocator().dupe(Revised, now);
                    return;
                };
                if (!std.mem.eql(u8, std.mem.sliceAsBytes(at), std.mem.sliceAsBytes(now)))
                    try problems.add("the views changed while a quit waited", .{});
            }

            /// While the app decides to quit, a call of the operation a quit runs first runs, and
            /// the runtime takes the actions of the view it asks with alone: the app offers none,
            /// a window offers none but where that call asks, where it offers its view's own
            /// actions but the one that quits and the one that closes, and nothing is withheld.
            /// No other call can be cancelled, and none is told to stop but one of a window whose
            /// close waits. No call that ends follows a target: no window opens, and the views of
            /// each are those the first event of the decision showed, but the question of that
            /// call over them, which may have closed transient views as a dialog does.
            fn decidingHolds(
                sim: *Simulator,
                shown: *const Shown,
                held: []const Rt.InTurn,
                problems: *Problems,
            ) Err!void {
                const a = problems.arena;
                const op = M.at_quit orelse return problems.add("the app decides to quit, and no " ++
                    "operation runs first at a quit", .{});
                const decides = "while the app decides to quit";
                if (shown.app_actions.len != 0) try problems.add("the app offers actions " ++ decides, .{});
                var calls: usize = 0;
                for (shown.running) |r| {
                    if (r.op == op) {
                        calls += 1;
                    } else if (r.cancellable) try problems.add("{t} can be cancelled " ++ decides, .{r.op});
                }
                if (calls != 1) try problems.add("the app decides to quit, and {d} calls of {t} run", .{ calls, op });
                for (held) |c| if (c.request.stopping and !sim.rt.isClosing(c.request.call.id))
                    try problems.add("{t} #{d} is told to stop " ++ decides, .{
                        c.request.call.op,
                        c.request.call.id,
                    });
                for (shown.windows) |*w| {
                    for (w.stack, 0..) |*open, i| {
                        if (open.withheld.len != 0)
                            try problems.add("actions are withheld in #{d} " ++ decides, .{w.id});
                        if (i + 1 != w.stack.len and open.actions.len != 0)
                            try problems.add("{t}, under the top view, offers actions " ++ decides, .{open.view});
                    }
                    const asks = quitAsksIn(shown, w);
                    for (w.actions) |action| {
                        const info = findAccepted(w.top().?.view, action);
                        const own = if (info) |i| !i.app and i.def.do != .quit and i.def.do != .close else false;
                        if (!asks or !own) try problems.add("{t} is offered in #{d} " ++ decides, .{
                            action,
                            w.id,
                        });
                    }
                }
                const now = try a.alloc(Stacked, shown.windows.len);
                for (now, shown.windows) |*s, *w| {
                    const views = try a.alloc(M.View, w.stack.len);
                    for (views, w.stack) |*v, *open| v.* = open.view;
                    s.* = .{ .id = w.id, .views = views };
                }
                const at = sim.deciding_stacks orelse {
                    const ra = sim.record.allocator();
                    const kept = try ra.alloc(Stacked, now.len);
                    for (kept, now) |*k, s| k.* = .{ .id = s.id, .views = try ra.dupe(M.View, s.views) };
                    sim.deciding_stacks = kept;
                    return;
                };
                for (now, shown.windows) |s, *w| {
                    const before = for (at) |*b| {
                        if (b.id == s.id) break b;
                    } else {
                        try problems.add("the window #{d} opened " ++ decides, .{s.id});
                        continue;
                    };
                    if (!quitAsksIn(shown, w)) {
                        if (!std.mem.eql(M.View, s.views, before.views))
                            try problems.add("the views of #{d} changed " ++ decides, .{s.id});
                        continue;
                    }
                    // The question opened over what is shown, closing transient views: what is under
                    // it is what the window shows once it ends.
                    const under = s.views[0 .. s.views.len - 1];
                    if (!std.mem.startsWith(M.View, before.views, under))
                        try problems.add("the views of #{d} changed " ++ decides, .{s.id});
                    before.views = try sim.record.allocator().dupe(M.View, under);
                }
            }

            /// Does a call in flight keep the action `info` of the top view of the window `window`
            /// out? A call of the window keeps out the window's own and global actions, and one
            /// of the app's slot the app's: a blocking one all but the action that quits and the
            /// one that closes, a detached one, and a blocking one that asks, an action that could
            /// start another of either or reopen the window. An action that cancels the calls of an
            /// operation is kept out where it has nothing to cancel (`nothingToCancel`).
            fn keptOut(shown: *const Shown, window: u64, info: *const m.Accepted) bool {
                const of: ?u64 = if (info.app) null else window;
                if (nothingToCancel(shown, window, info)) return true;
                for (shown.running) |r| {
                    if (r.window != of) continue;
                    // A blocking call that asks keeps out what a detached one does.
                    if (r.mode == .blocking and r.asking != null) {
                        if (info.exclusive) return true;
                        continue;
                    }
                    switch (r.mode) {
                        .blocking => return info.def.do != .quit and info.def.do != .close,
                        .detached => if (info.exclusive) return true,
                        .concurrent => {},
                    }
                }
                return false;
            }

            /// Is `info`, of the top view of the window `window`, an action that cancels the calls
            /// of an operation (`.cancelOf`) with none to cancel? It cancels those made in its
            /// window, or in none for one of the app's, that can be cancelled and are not
            /// cancelling yet.
            fn nothingToCancel(shown: *const Shown, window: u64, info: *const m.Accepted) bool {
                const op = info.def.do.cancels() orelse return false;
                const of: ?u64 = if (info.app) null else window;
                for (shown.running) |r| {
                    if (@backingInt(r.op) == op and r.window == of and r.cancellable and !r.cancelling) return false;
                }
                return true;
            }

            fn reasonName(reason: M.Reason) []const u8 {
                return M.reason_names[M.reasonId(reason)];
            }

            /// A dialog the model opens (`opens`) is open in the open window `w` where its
            /// condition holds and nothing keeps it out, and in no other: one at a time, in a
            /// window of a kind it opens in; on top, its condition holds; and with none open, the
            /// condition of none of its kind holds over the view on top. What keeps one out: a
            /// quit on its way, a close that waits, a blocking call that asks nothing, and a
            /// question on top.
            fn modelOpensHold(
                sim: *Simulator,
                shown: *const Shown,
                w: *const OpenWindow,
                problems: *Problems,
            ) Err!void {
                if (comptime tables.opened.len == 0) return;
                const top = w.top() orelse return;
                var open: ?M.View = null;
                for (w.stack) |*v| if (m.openedOf(&tables, @backingInt(v.view))) |o| {
                    if (open) |first| try problems.add("{t} and {t} are open at once: the model opens one at a time", .{
                        first,
                        v.view,
                    });
                    open = v.view;
                    if (std.mem.indexOfScalar(m.Index, o.kinds, @backingInt(w.kind)) == null)
                        try problems.add("{t} is open in a window of a kind it doesn't open in", .{v.view});
                };
                const kept_out = sim.rt.quitPhase() != .none or w.closing or shown.blocking(w.id) != null or
                    askedWith(top.view);
                if (kept_out) return;
                const cx = .{
                    .state = sim.rt.state(),
                    .view = @as(?M.View, top.view),
                    .window = @as(?WindowCx, .{ .rt = sim.rt, .window = w.id }),
                };
                if (open) |view| {
                    if (view == top.view and !M.conditions.opens(view, cx))
                        try problems.add("{t} is on top, and the condition it opens on doesn't hold", .{view});
                    return;
                }
                for (tables.opened) |o| {
                    if (std.mem.indexOfScalar(m.Index, o.kinds, @backingInt(w.kind)) == null) continue;
                    const view: M.View = @fromBackingInt(@intCast(o.view));
                    if (M.conditions.opens(view, cx))
                        try problems.add("{t} is not open, and the condition it opens on holds over {t}", .{
                            view,
                            top.view,
                        });
                }
            }

            /// The `requires` of every open view of the open window `w` holds, read with its own
            /// params and error, wherever it is in the stack, where nothing keeps the check out: a
            /// quit on its way, a close that waits and a blocking call of the window that asks
            /// nothing (`Shown.blocking`).
            fn groundHolds(sim: *Simulator, shown: *const Shown, w: *const OpenWindow, problems: *Problems) Err!void {
                if (sim.rt.quitPhase() != .none or w.closing or shown.blocking(w.id) != null) return;
                for (0..sim.rt.depth(w.id)) |i| {
                    const frame = sim.rt.frameAt(w.id, i);
                    const cx = .{
                        .state = sim.rt.state(),
                        .params = frame.params,
                        .@"error" = frame.errorInfo(),
                        .answers = Answers{ .rt = sim.rt, .window = w.id },
                        .window = @as(?WindowCx, .{ .rt = sim.rt, .window = w.id }),
                    };
                    if (!M.conditions.requires(frame.view, cx))
                        try problems.add("{t} is open, and its `requires` doesn't hold", .{frame.view});
                }
            }

            /// Does an operation ask with `view` (`asks`)?
            fn askedWith(view: M.View) bool {
                for (tables.operations) |op| for (op.asks) |v| if (v == @backingInt(view)) return true;
                return false;
            }

            /// The writers of one subject run one at a time, in the order
            /// they were made: of those that hold the turn, which have begun
            /// or were replaced with an effect in flight, no two have one
            /// subject, and a writer waits only behind one of its subject
            /// that holds the turn or was made before it. A call that only
            /// reads its subject never waits, and is no call another waits for.
            fn turns(calls: []const Rt.InTurn, problems: *Problems) Err!void {
                for (calls, 0..) |c, i| {
                    const call = &c.request.call;
                    if (reads(call.op)) {
                        const reader = "{t} #{d} waits, but only reads its subject";
                        if (c.turn == .waiting) try problems.add(reader, .{ call.op, call.id });
                        continue;
                    }
                    const subject = c.request.subject orelse {
                        const alone = "{t} #{d} waits, but has no subject";
                        if (c.turn == .waiting) try problems.add(alone, .{ call.op, call.id });
                        continue;
                    };
                    var behind = false;
                    for (calls, 0..) |other, j| {
                        if (i == j or reads(other.request.call.op)) continue;
                        if (!typed.eql(subject, other.request.subject orelse continue)) continue;
                        const holds = c.turn != .waiting and other.turn != .waiting;
                        if (holds and i < j) try problems.add(
                            "{t} #{d} and {t} #{d} hold the turn of one subject at once",
                            .{ c.request.call.op, c.request.call.id, other.request.call.op, other.request.call.id },
                        );
                        behind = behind or other.turn != .waiting or j < i;
                    }
                    if (c.turn == .waiting and !behind) try problems.add(
                        "{t} #{d} waits, but no call of its subject is before it",
                        .{ c.request.call.op, c.request.call.id },
                    );
                }
                try effectTurns(calls, problems);
            }

            /// The effects of one turn run one at a time: no two steps hold one turn, and a step
            /// that waits for it waits behind a step that holds it and asked before it, so every
            /// one is handed out once the turn is its.
            fn effectTurns(calls: []const Rt.InTurn, problems: *Problems) Err!void {
                for (calls, 0..) |c, i| {
                    const t = c.effect_turn orelse continue;
                    const call = &c.request.call;
                    var holder: ?Rt.InTurn = null;
                    for (calls, 0..) |other, j| {
                        if (i == j) continue;
                        const o = other.effect_turn orelse continue;
                        if (o.turn != t.turn or !o.holds) continue;
                        holder = other;
                        if (t.holds and i < j) try problems.add(
                            "{t} #{d} and {t} #{d} hold the turn {t} at once",
                            .{ call.op, call.id, other.request.call.op, other.request.call.id, t.turn },
                        );
                    }
                    if (t.holds) continue;
                    const h = holder orelse {
                        try problems.add("{t} #{d} waits for the turn {t}, which no step holds", .{
                            call.op,
                            call.id,
                            t.turn,
                        });
                        continue;
                    };
                    if (h.effect_turn.?.asked > t.asked) try problems.add(
                        "{t} #{d} waits for the turn {t} behind {t} #{d}, which asked after it",
                        .{ call.op, call.id, t.turn, h.request.call.op, h.request.call.id },
                    );
                }
            }

            fn reads(op: M.Operation) bool {
                return tables.operations[@backingInt(op)].reads;
            }

            /// The latest call of a concurrent operation wins over the calls of its subject: of
            /// the calls in flight that no task made, no two of one such operation have one
            /// subject, or are both of none. Those of other subjects run side by side.
            fn latestWins(calls: []const Rt.InTurn, problems: *Problems) Err!void {
                for (calls, 0..) |c, i| {
                    if (!replaceable(c)) continue;
                    for (calls[i + 1 ..]) |other| {
                        if (!replaceable(other) or other.request.call.op != c.request.call.op) continue;
                        const one = if (c.request.subject) |s|
                            typed.eql(s, other.request.subject orelse continue)
                        else
                            other.request.subject == null;
                        if (one) try problems.add("{t} #{d} and #{d} are in flight, of one subject", .{
                            c.request.call.op,
                            c.request.call.id,
                            other.request.call.id,
                        });
                    }
                }
            }

            /// Is the call in flight, of a concurrent operation, and made by no task?
            fn replaceable(c: Rt.InTurn) bool {
                const call = &c.request.call;
                const concurrent = tables.operations[@backingInt(call.op)].mode == .concurrent;
                return c.turn != .draining and call.task == null and concurrent;
            }

            fn violate(sim: *Simulator, comptime fmt: []const u8, args: anytype) Err {
                sim.problem = sim.record.allocator().print(fmt, args) catch return error.OutOfMemory;
                return error.Violation;
            }

            fn hookFailed(sim: *Simulator, comptime hook: []const u8, e: anyerror) Err {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return sim.violate("the simulation's " ++ hook ++ " failed: {t}", .{e});
            }
        };

        // ---- a session named as the process ends ----

        /// What names a session while it runs, for a process that ends in it, as one does
        /// where an assertion fails (sessions.zig): its kind, its seed, the call that runs it
        /// again, and its messages or its history so far. It stays in place from `enter` to
        /// `leave`.
        const Named = struct {
            seed: u64,
            kind: Kind,
            /// The simulator that runs now, while one does.
            sim: ?*const Simulator = null,
            /// The session through a host.
            hosted: ?*Session = null,
            /// The file the session writes its history to as it goes, where it keeps one.
            kept: ?[]const u8 = null,
            entered: sessions.Session = undefined,
            place: sessions.Place = null,

            const Kind = union(enum) {
                /// `simulateHosted`.
                threads: struct { budget: usize },
                /// A session on a scheduler, of its turns; in a round of `exploreScheduled`,
                /// `round` names it.
                scheduled: struct {
                    budget: usize,
                    options: Options,
                    turns: []const Turn = &.{},
                    round: ?Round = null,
                    /// The script it takes first, and its place in the maker's `scripts`.
                    script: ?*const Script = null,
                    script_index: ?u32 = null,
                },
                /// `replayHosted`, which runs the entry `at` of `entries`, counted from 1.
                replay_hosted: struct { entries: []const HistoryEntry, at: usize = 0 },
            };

            /// A round of `exploreScheduled`: the exploration's seed and budget, and the round's
            /// number.
            const Round = struct { seed: u64, budget: Budget, number: usize };

            /// Enters the session, once all that lasts of it is set: its kind, its seed, the effects
            /// it answers as the shell and the file it keeps its history in.
            fn enter(n: *Named) void {
                n.entered = .{ .context = n, .name = name, .lasting = lasting };
                n.place = sessions.enter(&n.entered);
            }

            fn leave(n: *Named) void {
                sessions.leave(n.place);
            }

            /// What names the session for the thread that entered it. A session on real threads
            /// is changed by the host's threads as its own waits, and is named by what lasts of
            /// it alone.
            fn name(context: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const n: *const Named = @ptrCast(@alignCast(context));
                try n.head(w, true);
                switch (n.kind) {
                    .threads => {},
                    .scheduled => try n.history(w),
                    .replay_hosted => |k| {
                        try w.writeAll("  the entries up to it:\n");
                        for (k.entries[0..@min(k.at, k.entries.len)]) |entry| try w.print("    {f}\n", .{entry});
                    },
                }
            }

            /// What names the session and stays as it runs, for a thread that did not enter it.
            fn lasting(context: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const n: *const Named = @ptrCast(@alignCast(context));
                try n.head(w, false);
            }

            /// The kind, the seed, the call that runs the session again, the effects it answers
            /// as the shell and the file it keeps its history in: what stays as it runs, and for
            /// the thread that entered it (`own`), the entry a replay runs.
            fn head(n: *const Named, w: *std.Io.Writer, own: bool) std.Io.Writer.Error!void {
                switch (n.kind) {
                    .threads => |k| {
                        try w.print("  a session through a host on real threads, seed {d}\n", .{n.seed});
                        try w.print("  on threads the seed may take another course; on a scheduler it runs by: " ++
                            "simulateScheduled(gpa, &maker, {d}, {d}), a course of its own\n", .{ n.seed, k.budget });
                        try n.shells(w);
                        if (n.kept == null) try w.writeAll("  its history is read by no other thread as it " ++
                            "runs: simulateHostedKeeping writes it to a file as it goes, which a later process " ++
                            "replays\n");
                    },
                    .scheduled => |k| {
                        if (k.round) |r| {
                            try w.print("  round {d} of an exploration through a host, seed {d}, of at most {d}\n", .{
                                r.number,
                                r.seed,
                                r.budget.rounds,
                            });
                            try w.print("  it runs again in its round {d} by: exploreScheduled(gpa, io, &maker, " ++
                                "&.{{{d}}}, ", .{ r.number, r.seed });
                            try writeBudget(w, r.budget);
                            try w.writeAll(")\n");
                        }
                        try w.print("  a session through a host on a scheduler, seed {d}\n", .{n.seed});
                        if (k.script) |script| {
                            try w.print("  it takes the script \"{s}\" first", .{script.name});
                            if (k.script_index) |i| try w.print(", the maker's scripts[{d}]", .{i});
                            try w.writeAll("; with its turns, it runs again by: courseScriptTurns(gpa, &maker, " ++
                                "&script, ");
                            try Turn.writeList(k.turns, w);
                            try w.print(", {d}, ", .{k.budget});
                        } else if (k.round != null) {
                            // Its turns hold what its round knew, which is not written out.
                            try w.writeAll("  its turns: ");
                            try Turn.writeList(k.turns, w);
                            try w.print("\n  with them, it runs again by: courseTurns(gpa, &maker, turns, {d}, ", .{
                                k.budget,
                            });
                        } else if (k.turns.len > 1) {
                            try w.writeAll("  it runs again by: courseTurns(gpa, &maker, ");
                            try Turn.writeList(k.turns, w);
                            try w.print(", {d}, ", .{k.budget});
                        } else try w.print("  it runs again by: courseScheduledWith(gpa, &maker, {d}, {d}, ", .{
                            n.seed,
                            k.budget,
                        });
                        try w.print("{f})\n", .{k.options});
                        try n.shells(w);
                    },
                    .replay_hosted => |k| {
                        try w.print("  a replay of a history of {d} entries on one thread", .{k.entries.len});
                        if (own) try w.print(", at entry {d}", .{k.at});
                        try w.writeAll("\n  it runs again by: replayHosted(gpa, &maker, history), with its history\n");
                    },
                }
                if (n.kept) |file| try w.print("  its history is written to the file {s} as it goes: readKept " ++
                    "reads it back, and replayHosted replays it\n", .{file});
            }

            /// The effects the session through a host answers as the shell, drawn as it began.
            fn shells(n: *const Named, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const s = n.hosted orelse return;
                try w.writeAll("  the effects it answers as the shell:");
                var none = true;
                for (s.shells, 0..) |shell, i| if (shell) {
                    none = false;
                    try w.print(" {t}", .{@as(M.Effect, @fromBackingInt(@intCast(i)))});
                };
                try w.writeAll(if (none) " none\n" else "\n");
            }

            fn writeBudget(w: *std.Io.Writer, budget: Budget) std.Io.Writer.Error!void {
                try w.print(".{{ .rounds = {d}, .messages = {d}, ", .{ budget.rounds, budget.messages });
                if (budget.total_messages) |total| try w.print(".total_messages = {d}, ", .{total});
                try w.print(".starts = {d}, ", .{budget.starts});
                if (budget.directed != 0) try w.print(".directed = {d}, ", .{budget.directed});
                try w.print(".swarm = {f}", .{budget.swarm});
                // The default, every round, is not written.
                if (budget.replay_every) |every| {
                    if (every != 1) try w.print(", .replay_every = {d}", .{every});
                } else try w.writeAll(", .replay_every = null");
                try w.writeAll(" }");
            }

            /// The features and the history of a session on a scheduler, whose tasks all run on
            /// the thread that reads them.
            fn history(n: *const Named, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const s = n.hosted orelse return w.writeAll("  it has not begun\n");
                if (n.sim) |sim| try w.print("  its features{s}: {f}\n", .{
                    if (sim.options.swarm.messages == null) "" else " now",
                    sim.features,
                });
                const entries = s.history.items;
                try w.print("  its history, {d} entries, the last the newest:\n", .{entries.len});
                for (entries) |entry| try w.print("    {f}\n", .{entry});
            }
        };

        /// How long an exploration runs.
        pub const Budget = struct {
            /// The most rounds it runs; it ends before when every point is reached but those
            /// the maker names in its `never`.
            rounds: usize,
            /// How many random messages a round's session chooses after its last turn.
            messages: usize,
            /// The most messages the sessions of its rounds choose in all, those a round replays
            /// up to its last turn too: a round begins while fewer were chosen. A message costs
            /// about as much in a prefix as after it, so this bounds the time an exploration
            /// takes, where `rounds` bounds the rounds whatever their prefixes replay; null for
            /// no bound but `rounds`.
            total_messages: ?usize = null,
            /// One round in this many starts from nothing, as the first does,
            /// with a seed for the world of its own; 0 for the first alone.
            starts: usize = 16,
            /// One round in this many is directed from its last turn on (`Known.directed`): it heads
            /// for what is not reached yet by the machine's graph of views; 0 for none.
            directed: usize = 0,
            /// The features each round leaves out after its last turn (`Swarm`).
            swarm: Swarm = .{},
            /// Each round whose number this divides is replayed through its message log
            /// (`Options.replay_log`): 1 replays every round, n the n-th, the 2n-th and so on;
            /// null none, and 0 is refused (`InputError.ReplayEveryZero`). A replay costs the
            /// round's messages again, on the app core alone.
            replay_every: ?usize = 1,
            /// Where each round writes its history as it goes, null for nowhere: the file
            /// `history-round-of-<seed>.jsonl` of each seed, which each round writes anew, with
            /// its turns and what each knew. It stays where a round ended at a violation, or where
            /// an assertion ended the process in one, and is deleted otherwise.
            keep: ?Keep = null,
        };

        /// The points the explorations of all the seeds reached together, each with its
        /// prefix, a place of a session through a host (`Prefix`), and those every seed
        /// missed: of `exploreScheduled`.
        pub const Coverage = struct {
            /// Holds the prefixes and the lists.
            arena: ArenaAllocator,
            /// The points a seed reached, in the order of `points`.
            reached: []const Reached,
            /// The points no round of any seed reached, in the order of `points`, but those
            /// the maker names in its `never`.
            missed: []const Point,
            /// How many rounds ran, of all the seeds.
            rounds: usize,
            /// The exploration of each seed, in the order of the seeds.
            explorations: []const Exploration,
            /// What the calls of all the seeds did around the effects they asked for, which tells
            /// a stale point no call could reach (`writeMissed`).
            steps: Steps = .{},

            /// For each two effects, at `first * effect_count + next`, whether a call asked for
            /// `next` at the step right after one that asked for `first`; and for each effect,
            /// whether a call of an operation that names views in its `asks` asked for it, which
            /// may ask the person after it.
            pub const Steps = struct {
                follows: std.bit_set.Static(effect_count * effect_count) = .empty,
                asked_by_asking: std.bit_set.Static(effect_count) = .empty,
            };

            /// Where an effect stands in every call that asked for it, of a stale point that no
            /// call could reach: no call went on after it, nor could ask the person after it.
            pub const Ends = enum {
                /// No call asked for another effect before it either.
                only_step,
                /// A call asked for another effect before it.
                last_step,
            };

            /// A point and its prefix: the place of a session where it was reached first, or
            /// the shortest that reached it since; of the seeds that reached it, the shortest,
            /// of the first seed in the list where two are as short.
            pub const Reached = struct {
                point: Point,
                prefix: Prefix,
                /// The seed whose exploration kept the prefix.
                seed: u64,
                /// How many seeds reached the point.
                seeds: usize,
            };

            /// What the exploration of one seed did.
            pub const Exploration = struct {
                seed: u64,
                /// How many rounds it ran.
                rounds: usize,
                /// How many points it reached.
                reached: usize,
                /// How many messages its rounds' sessions chose, those up to each round's last
                /// turn too, which a round replays.
                messages: usize = 0,
                /// How many of `messages` the rounds replayed up to their last turn.
                replayed: usize = 0,
            };

            pub fn deinit(c: Coverage) void {
                c.arena.deinit();
            }

            /// Was `p` reached?
            pub fn has(c: *const Coverage, p: Point) bool {
                return c.find(p) != null;
            }

            /// `p` as it was reached, or null if every seed missed it.
            pub fn find(c: *const Coverage, p: Point) ?*const Reached {
                const i = pointIndex(p) orelse return null;
                for (c.reached) |*r| if (pointIndex(r.point) == i) return r;
                return null;
            }

            /// Writes how thin the coverage is: each point fewer than `fewer_than` seeds
            /// reached, a line each, as Zig a list of points takes it, with how many seeds
            /// reached it and the seed of its prefix.
            pub fn writeThin(c: *const Coverage, w: *std.Io.Writer, fewer_than: usize) std.Io.Writer.Error!void {
                for (c.reached) |r| if (r.seeds < fewer_than) {
                    try w.print("    {f}, // {d} of {d} seeds; the prefix of seed {d}, {d} messages", .{
                        r.point,
                        r.seeds,
                        c.explorations.len,
                        r.seed,
                        r.prefix.replays,
                    });
                    if (r.prefix.script) |i| try w.print(" after the maker's scripts[{d}]", .{i});
                    try w.writeAll("\n");
                };
            }

            /// Writes the points every seed missed, a line each, as Zig a list of points takes
            /// it. A stale point of an effect that ended every call that asked for it says so:
            /// the effect is the only step, or the last, of each, and `ends_call` on it is what
            /// says that an exploration has no such point.
            pub fn writeMissed(c: *const Coverage, w: *std.Io.Writer) std.Io.Writer.Error!void {
                for (c.missed) |p| {
                    try w.print("    {f},", .{p});
                    // A machine without effects has no stale point.
                    if (comptime has_effects) if (c.endsCalls(p)) |stands| try w.print(
                        " // {t} is the {s} step of every call that asked for it: `.ends_call = true` on the" ++
                            " effect says so, and an exploration has no stale point of it",
                        .{ p.stale, if (stands == .only_step) "only" else "last" },
                    );
                    try w.writeAll("\n");
                }
            }

            /// Where the effect of `p` stands in every call that asked for it, for a stale point
            /// no call could reach: a call asked for it, and none asked for an effect after it,
            /// nor was of an operation that may ask the person after it. Null for any other point.
            pub fn endsCalls(c: *const Coverage, p: Point) ?Ends {
                if (comptime effect_count == 0) return null;
                if (p != .stale) return null;
                const e: usize = @backingInt(p.stale);
                if (!c.has(.{ .asked = p.stale }) or c.steps.asked_by_asking.isSet(e)) return null;
                var after_another = false;
                for (0..effect_count) |x| {
                    if (c.steps.follows.isSet(e * effect_count + x)) return null;
                    if (c.steps.follows.isSet(x * effect_count + e)) after_another = true;
                }
                return if (after_another) .last_step else .only_step;
            }
        };

        /// An exploration: the prefixes it keeps, at most one per point and
        /// reason, how often each action was available where, and what the
        /// round that runs reached. The simulator and the runtime's probe tell
        /// it the points.
        const Explorer = struct {
            gpa: Allocator,
            /// Holds the prefixes.
            corpus: ArenaAllocator,
            /// Holds the tables below.
            own: ArenaAllocator,
            /// The prefixes kept, each once, also one no point has any more.
            entries: std.ArrayList(Entry) = .empty,
            /// For each reason and point, the place in `entries` of the prefix
            /// kept for it, null for none. Those `.reached` are the corpus:
            /// a point no round reached has none.
            kept: [why_count][]?u32,
            /// For each reason and point, the number of the message of this
            /// round after which it first held, counted from 1; 0 for none.
            /// Those `.anywhere` are filled from `anywhere` when the round is kept.
            first: [why_count][]u32,
            /// For each action, the number of the message of this round after
            /// which it was first available in the top view; 0 for none.
            anywhere: []u32,
            /// For each action, how many views accept it where no round sent it.
            unsent: []u32,
            /// For each action point, how often a message ended with the
            /// action available in the top view, that view.
            seen: []u32,
            /// For each point, how many rounds reached it, and for each combination of values,
            /// how many met it: in the turns of their prefix too.
            hits: [2][]u32,
            /// Where each message of this round ended; the simulator's record holds the actions.
            ends: std.ArrayList(End) = .empty,
            /// For each effect and error, whether the effect ended with the error.
            tried: std.bit_set.Static(effect_count * error_count) = .empty,
            /// For each source and error, and none, whether a run of the source ended by itself
            /// with it (`endIndex`).
            ended: std.bit_set.Static(source_count * (error_count + 1)) = .empty,
            /// For each operation, of a task's call or another, and case of the world's `Aim`,
            /// whether an effect of such a call ended as it (`aimIndex`).
            aimed: std.bit_set.Static(aim_slots) = .empty,
            /// The number of the message that runs, counted from 1; 0 between messages.
            now: u32 = 0,
            /// For each point, whether the maker names it as one no round can reach (`namedBy`):
            /// it counts as reached wherever the explorer chooses by what was reached.
            never: *const [layout.len]bool,
            /// How many points the maker names.
            named: usize,
            /// How many messages a round chooses after its last turn (`Budget.messages`).
            messages: usize,
            /// Holds what `ends` holds of a round of sessions through a host, until it is kept.
            round_arena: ArenaAllocator,
            /// For each two effects, at `first * effect_count + next`, whether a call asked for
            /// `next` at the step right after one that asked for `first` (`Known.shells`).
            follows: std.bit_set.Static(effect_count * effect_count) = .empty,
            /// For each effect, whether a call of an operation that names views in its `asks`
            /// asked for it (`Coverage.Steps`).
            asked_by_asking: Effects = .empty,
            /// Draws the effect a round's last turn aims a late report at (`Known.shells`).
            aim: std.Random.DefaultPrng,
            /// For each effect, the number of the message of this round after which a call first
            /// asked for it, counted as `first` counts; 0 for none.
            requested: [effect_count]u32 = @splat(0),
            /// How many messages the sessions of the rounds chose, and how many of them up to
            /// each round's last turn.
            ran: usize = 0,
            replayed: usize = 0,
            /// The maker's scripts, and the one the round that runs takes first, by its place.
            scripts: []const Script = &.{},
            round_script: ?u32 = null,
            /// The number of the round that runs, and the prefix it goes on from, by its place in
            /// `entries`, null for none.
            round: usize = 0,
            following: ?usize = null,
            /// The courses of this round's places, in the corpus, once an entry of it needs them.
            round_courses: ?[]const u64 = null,

            /// Why a prefix is kept: its last message reached a point, or,
            /// for an action point no round reached, left the action
            /// available in its view, or in any view; or it ended with a
            /// combination of values of an input (`inputs`) that no message
            /// ended with before.
            const Why = enum { reached, available, anywhere, value };
            const why_count = @typeInfo(Why).@"enum".field_names.len;

            /// What a prefix is kept for and why: a point, or for `.value` a
            /// combination of values, by its place in its table.
            const Mark = struct { why: Why, point: usize };

            /// Where a session is after a message: whether a window shows a
            /// view or the app offers an action, which none does where the
            /// session finished, and the action points available in the top
            /// view of each window.
            const End = struct {
                shows: bool = false,
                available: []const u32 = &.{},
                /// The course the session came there by (`Session.course`).
                course: u64 = 0,
            };

            /// Where a round parted from the course of the session of its prefix: the prefix, and
            /// the first place it came to by another course (`cameTo`).
            const Parted = struct { prefix: *const Entry, at: usize };

            /// A prefix: the turns of a session and the place it names, the action points
            /// available there, whether it ended where no window shows a view and the app
            /// offers no action, as where the session finished or the start waits, what its
            /// last message did first, how many points or combinations of values it is kept
            /// for, and how often a round went on from it and reached nothing new.
            const Entry = struct {
                /// Its turns, those before `at`.
                turns: []const Turn = &.{},
                /// How many messages its session chose at the place.
                at: usize = 0,
                available: []u32,
                /// No window shows a view at its end, and the app offers no action.
                finished: bool,
                mark: Mark,
                kept: u32 = 0,
                fruitless: u32 = 0,
                /// The effects a call of its session asked for before the place, and those one
                /// asked for first after it in the round that kept it; at the end of a script,
                /// whose own round sends nothing after it, in the rounds that went on from it
                /// (`learnAfter`).
                asked_before: Effects = .empty,
                asked_after: Effects = .empty,
                /// The script its session takes first, by its place in the maker's `scripts`.
                script: ?u32 = null,
                /// How many messages its round replays before its place: those of the script and
                /// `at`.
                replays: usize = 0,
                /// It is the end of its script, which the exploration goes on from whatever it is
                /// kept for, as rare as the rarest of the points its session reached, `reach`.
                pinned: bool = false,
                reach: []const u32 = &.{},
                /// The course its session came to each place by, up to its own (`End.course`): a
                /// round that goes on from it comes to each by the same.
                courses: []const u64 = &.{},
                /// The number of the round that kept it.
                round: usize = 0,
            };

            const Effects = std.bit_set.Static(effect_count);

            /// How much more an action counts in the view it is available in
            /// than in each other view that accepts it.
            const elsewhere_share = 32;

            fn init(
                gpa: Allocator,
                never: *const [layout.len]bool,
                seed: u64,
                messages: usize,
            ) Allocator.Error!Explorer {
                var own: ArenaAllocator = .init(gpa);
                errdefer own.deinit();
                const a = own.allocator();
                var kept: [why_count][]?u32 = undefined;
                var first: [why_count][]u32 = undefined;
                for (&kept, &first, 0..) |*k, *f, why| {
                    const len = if (why == @backingInt(Why.value)) input_values else points.len;
                    k.* = try a.alloc(?u32, len);
                    @memset(k.*, null);
                    f.* = try a.alloc(u32, len);
                    @memset(f.*, 0);
                }
                const anywhere = try a.alloc(u32, action_count);
                @memset(anywhere, 0);
                const unsent = try a.alloc(u32, action_count);
                @memset(unsent, 0);
                for (points, never, 0..) |p, named, i| if (p == .action and !named) {
                    unsent[action_of[i]] += 1;
                };
                const seen = try a.alloc(u32, points.len);
                @memset(seen, 0);
                var hits: [2][]u32 = undefined;
                for (&hits, [_]usize{ points.len, input_values }) |*h, len| {
                    h.* = try a.alloc(u32, len);
                    @memset(h.*, 0);
                }
                return .{
                    .hits = hits,
                    .gpa = gpa,
                    .corpus = .init(gpa),
                    .own = own,
                    .kept = kept,
                    .first = first,
                    .anywhere = anywhere,
                    .unsent = unsent,
                    .seen = seen,
                    .never = never,
                    .named = std.mem.count(bool, never, &.{true}),
                    .messages = messages,
                    .round_arena = .init(gpa),
                    .aim = .init(seed ^ 0x4c41_5445_0000_0000),
                };
            }

            fn deinit(ex: *Explorer) void {
                ex.ends.deinit(ex.gpa);
                ex.entries.deinit(ex.gpa);
                ex.corpus.deinit();
                ex.own.deinit();
                ex.round_arena.deinit();
            }

            /// What the exploration reached and tried before the round that begins now, kept
            /// for good: what a session of the round prefers what is not in (`Turn.known`), and
            /// the effect its last turn aims a late report at (`Known.shells`): one no report
            /// was late for yet, of those a call was seen to go on from, but those a call of the
            /// session of `from`, the prefix the round goes on from, asked for before its place,
            /// whose course another route would change. Where a call asked for such an effect after the place, in the
            /// round that kept the prefix or, at the end of a script, in a round that went on from
            /// it (`learnAfter`), the round will likely come to it: it aims at one of those three
            /// times in four. Otherwise one round in two aims at one of all.
            fn knownNow(ex: *Explorer, from: ?*const Entry) Allocator.Error!*Known {
                const known = try ex.corpus.allocator().create(Known);
                known.* = .{};
                for (0..points.len) |i| if (ex.reachedAt(i)) known.points.set(i);
                known.tried = ex.tried;
                known.ended = ex.ended;
                known.aimed = ex.aimed;
                const r = ex.aim.random();
                const before: Effects = if (from) |e| e.asked_before else .empty;
                var aims: Effects = .empty;
                for (0..effect_count) |e| {
                    if (before.isSet(e) or ex.reached(.{ .stale = @fromBackingInt(@intCast(e)) })) continue;
                    for (0..effect_count) |next| if (ex.follows.isSet(e * effect_count + next)) aims.set(e);
                }
                const ahead = if (from) |e| aims.intersectWith(e.asked_after) else Effects.empty;
                if (ahead.count() != 0 and r.uintLessThan(u8, 4) != 0) {
                    aims = ahead;
                } else if (!r.boolean()) return known;
                if (aims.count() == 0) return known;
                var nth = r.uintLessThan(usize, aims.count());
                var it = aims.iterator(.{});
                const aim = while (it.next()) |e| {
                    if (nth == 0) break e;
                    nth -= 1;
                } else unreachable;
                known.shells.set(aim);
                return known;
            }

            /// A round begins: nothing of it held yet.
            fn begin(ex: *Explorer) void {
                for (&ex.first) |f| @memset(f, 0);
                ex.requested = @splat(0);
                @memset(ex.anywhere, 0);
                ex.ends.clearRetainingCapacity();
                ex.round_courses = null;
                _ = ex.round_arena.reset(.retain_capacity);
            }

            /// A session through a host comes to choose its next message (`Session.arrive`), at
            /// the place `now` names, with the runtime `rt` as it stands: what a round that goes
            /// on from there chooses among, the actions available in each window and the values
            /// of the inputs of the conditions, is kept for that place, with the course the session
            /// came there by. Where the round goes on from a prefix and came to a place of it by
            /// another course than the session that kept the prefix, where they parted.
            fn cameTo(ex: *Explorer, rt: *Rt, course: u64) Allocator.Error!?Parted {
                if (ex.now == 0) return null;
                const place = ex.now - 1;
                if (ex.following) |f| {
                    const prefix = &ex.entries.items[f];
                    if (place < prefix.courses.len and prefix.courses[place] != course)
                        return .{ .prefix = prefix, .at = place };
                }
                const a = ex.round_arena.allocator();
                var end: End = .{ .shows = rt.availableActions(null).len != 0, .course = course };
                var available: std.ArrayList(u32) = .empty;
                for (rt.windows(a)) |ref| {
                    const top = rt.top(ref.id) orelse continue;
                    end.shows = true;
                    const here = try a.dupe(M.Action, rt.availableActions(ref.id));
                    // Each in the view that takes it there.
                    const views = try a.alloc(M.View, here.len);
                    for (views, here) |*view, action| view.* = takerNow(rt, ref.id, action);
                    ex.saw(views, here);
                    var values: [inputs.len]u32 = undefined;
                    valuesOf(rt, ref.id, top, &values);
                    ex.sawValues(&values);
                    for (here, views) |action, view| {
                        const i = pointIndex(.{ .action = .{ .view = view, .action = action } }) orelse continue;
                        try available.append(a, @intCast(i));
                    }
                }
                end.available = available.items;
                while (ex.ends.items.len < ex.now) try ex.ends.append(ex.gpa, .{});
                ex.ends.items[place] = end;
                return null;
            }

            /// The courses of this round's places, copied into the corpus once.
            fn roundCourses(ex: *Explorer) Allocator.Error![]const u64 {
                if (ex.round_courses) |made| return made;
                const out = try ex.corpus.allocator().alloc(u64, ex.ends.items.len);
                for (out, ex.ends.items) |*c, end| c.* = end.course;
                ex.round_courses = out;
                return out;
            }

            /// The prefix of each point a round reached.
            fn prefixes(ex: *const Explorer) []const ?u32 {
                return ex.kept[@backingInt(Why.reached)];
            }

            /// A message ended with `available` available in a window, each taken by the view of
            /// `views` at its place.
            fn saw(ex: *Explorer, views: []const M.View, available: []const M.Action) void {
                if (ex.now == 0) return;
                const here = ex.first[@backingInt(Why.available)];
                for (available, views) |action, view| {
                    const i = pointIndex(.{ .action = .{ .view = view, .action = action } }) orelse continue;
                    ex.seen[i] +|= 1;
                    if (here[i] == 0) here[i] = ex.now;
                    const any = &ex.anywhere[@backingInt(action)];
                    if (any.* == 0) any.* = ex.now;
                }
            }

            /// A message ended with the combinations of values `values`, one per input.
            fn sawValues(ex: *Explorer, values: []const u32) void {
                if (ex.now == 0) return;
                const here = ex.first[@backingInt(Why.value)];
                for (values) |i| if (here[i] == 0) {
                    here[i] = ex.now;
                };
            }

            /// The action of each action point, as its place in `M.Action`; 0 for another point.
            const action_of: [layout.len]usize = blk: {
                @setEvalBranchQuota(1_000_000);
                var out: [layout.len]usize = @splat(0);
                for (points, 0..) |p, i| if (p == .action) {
                    out[i] = @backingInt(p.action.action);
                };
                break :blk out;
            };

            fn tryIndex(effect: M.Effect, name: M.Error) usize {
                return @as(usize, @backingInt(effect)) * error_count + @backingInt(name);
            }

            /// The message that runs reached `p`.
            fn reach(ex: *Explorer, p: Point) void {
                if (ex.now == 0) return;
                const i = pointIndex(p) orelse return;
                const first = ex.first[@backingInt(Why.reached)];
                if (first[i] == 0) first[i] = ex.now;
            }

            /// A call of the message that runs asked for `effect`: the host routed it, to its
            /// executor or to the shell.
            fn asks(ex: *Explorer, effect: M.Effect) void {
                if (ex.now == 0) return;
                const first = &ex.requested[@backingInt(effect)];
                if (first.* == 0) first.* = ex.now;
            }

            /// Did this round or an earlier one reach `p`?
            fn reached(ex: *const Explorer, p: Point) bool {
                return ex.reachedAt(pointIndex(p) orelse return true);
            }

            /// Did this round or an earlier one reach the point at `i` of `points`? A point the
            /// maker names as one no round can reach counts as reached.
            fn reachedAt(ex: *const Explorer, i: usize) bool {
                return ex.never[i] or ex.first[@backingInt(Why.reached)][i] != 0 or ex.prefixes()[i] != null;
            }

            /// Is the point at `i` settled: a round reached it, or the maker names it?
            fn settled(ex: *const Explorer, i: usize) bool {
                return ex.never[i] or ex.prefixes()[i] != null;
            }

            fn count(ex: *const Explorer) usize {
                var n: usize = 0;
                for (ex.prefixes()) |p| n += @intFromBool(p != null);
                return n;
            }

            /// The prefix the next round replays, by weight (`weight`). Null
            /// to start from nothing, if no prefix can go on.
            fn choosePrefix(ex: *Explorer, r: std.Random) Allocator.Error!?usize {
                const gpa = ex.gpa;
                const worth = try gpa.alloc(u64, points.len);
                defer gpa.free(worth);
                ex.worths(worth);
                const ws = try gpa.alloc(u64, ex.entries.items.len);
                defer gpa.free(ws);
                const rare = try gpa.alloc(u32, ex.entries.items.len);
                defer gpa.free(rare);
                ex.rarest(rare);
                const uniform = r.uintLessThan(u32, uniform_share) == 0;
                var total: u64 = 0;
                for (ex.entries.items, ws, rare) |*e, *w, h| {
                    w.* = ex.weight(e, worth, h);
                    if (uniform) w.* = @intFromBool(w.* != 0);
                    total +|= w.*;
                }
                if (total == 0) return null;
                var at = r.uintLessThan(u64, total);
                for (ws, 0..) |w, i| {
                    if (at < w) return i;
                    at -= w;
                }
                unreachable;
            }

            /// One round in this many of those that go on from a prefix chooses it among every
            /// prefix that can go on, each as likely: no prefix starves.
            const uniform_share = 8;

            /// For each prefix, how many rounds reached the point, or met the combination of
            /// values, it is kept for that the fewest rounds did: 0 for one kept for an action
            /// point no round reached.
            fn rarest(ex: *const Explorer, rare: []u32) void {
                @memset(rare, std.math.maxInt(u32));
                for (std.enums.values(Why)) |why| {
                    const hits: ?[]const u32 = switch (why) {
                        .reached => ex.hits[0],
                        .value => ex.hits[1],
                        .available, .anywhere => null,
                    };
                    for (ex.kept[@backingInt(why)], 0..) |k, i| if (k) |e| {
                        rare[e] = @min(rare[e], if (hits) |h| h[i] else 0);
                    };
                }
                for (ex.entries.items, rare) |e, *r| for (e.reach) |i| {
                    r.* = @min(r.*, ex.hits[0][i]);
                };
            }

            /// How many times more a prefix kept for what no round reached weighs than one
            /// kept for what every round reaches, as a round costs as much from either.
            const rare_scale = 4096;

            /// How much more a prefix at the place `at` weighs for the rarest of what it is kept
            /// for, which `rare` rounds reached, as a power schedule of a fuzzer weighs an input:
            /// the fewer rounds reached it the more, and less with each round that goes on from
            /// the prefix, as each reaches it too; and the less the more messages a round from it
            /// replays before its own `messages`, so the rounds of a budget go to rare places by
            /// what they cost.
            fn power(rare: u32, at: usize, messages: usize) u64 {
                const own: u64 = messages + 1;
                return @max(1, rare_scale * own / ((1 + @as(u64, rare)) * (own + at)));
            }

            /// What each action point adds to the weight of a prefix at whose
            /// end it is available. It counts by how seldom a message ended
            /// with the action available in that view: fully if the action was
            /// never sent there, or leads to a case of a route that no round
            /// took (`leadsOn`), and a share of that for each other view that
            /// accepts the action and where it was never sent. An action the
            /// maker names in a view counts as sent there.
            fn worths(ex: *const Explorer, worth: []u64) void {
                for (points, worth, 0..) |p, *w, i| {
                    w.* = 0;
                    if (p != .action) continue;
                    const unsent = !ex.settled(i);
                    const here: u64 = @intFromBool(unsent or ex.leadsOn(i));
                    const elsewhere: u64 = ex.unsent[action_of[i]] - @intFromBool(unsent);
                    const rare: u64 = (1 << 24) / (1 + @as(u64, ex.seen[i]));
                    w.* = rare * (elsewhere_share * here + elsewhere) / elsewhere_share;
                }
            }

            /// Does the action point at `i` lead to a case or an `otherwise`
            /// of a route that no round took (`leads_to`)?
            fn leadsOn(ex: *const Explorer, i: usize) bool {
                for (leads_to[i]) |p| if (!ex.reachedAt(p)) return true;
                return false;
            }

            /// The weight of a prefix: its power (`power`), for the rarest of what it is kept
            /// for, which `rare` rounds reached, and the worth of the actions available at its
            /// end, which counts as much against the power of a prefix of what no round reached
            /// as against one of what every round reaches; less each time it was chosen and its
            /// round reached nothing new. A prefix kept for nothing any more, or one after which
            /// no window shows a view and the app offers no action, weighs nothing. An action
            /// sent in every view that accepts it, whose routes took every case, is worth nothing
            /// for good, so the prefix forgets it.
            fn weight(ex: *const Explorer, e: *Entry, worth: []const u64, rare: u32) u64 {
                if ((e.kept == 0 and !e.pinned) or e.finished) return 0;
                var w: u64 = 1024 * power(rare, e.replays, ex.messages);
                var left: usize = 0;
                for (e.available) |i| if (ex.unsent[action_of[i]] != 0 or ex.leadsOn(i)) {
                    e.available[left] = i;
                    left += 1;
                    w +|= rare_scale * worth[i];
                };
                e.available = e.available[0..left];
                return @max(1, w / (1 + @as(u64, e.fruitless)));
            }

            /// Keeps the place of the round's session, of its turns `turns`, where each point
            /// first held this round, as its prefix for that reason, where it has none or a
            /// longer one. A point reached gives up its prefixes for the other reasons. The same
            /// holds for each combination of values of an input. The prefix the round went on
            /// from, `chosen`, counts as fruitless if no point was reached, and no combination
            /// met, that no round reached or met before.
            fn keep(ex: *Explorer, turns: []const Turn, chosen: ?usize) Allocator.Error!void {
                var len: usize = ex.ends.items.len;
                for (ex.first) |f| for (f) |k| {
                    len = @max(len, k);
                };
                for (ex.anywhere) |k| len = @max(len, k);
                const made = try ex.gpa.alloc(?u32, len);
                defer ex.gpa.free(made);
                @memset(made, null);
                for (points, ex.first[@backingInt(Why.anywhere)], 0..) |p, *k, i| {
                    k.* = if (p == .action) ex.anywhere[action_of[i]] else 0;
                }
                for (ex.hits, [_]Why{ .reached, .value }) |hits, why| {
                    for (hits, ex.first[@backingInt(why)]) |*h, k| h.* +|= @intFromBool(k != 0);
                }
                var new = false;
                // What a round from this one's place `k - 1` replays, beside its script's messages.
                const script = ex.scriptMessages(ex.round_script);
                for (std.enums.values(Why)) |why| {
                    const kept = ex.kept[@backingInt(why)];
                    for (ex.first[@backingInt(why)], 0..) |k, i| {
                        if (k == 0) continue;
                        if (why != .reached and why != .value and ex.settled(i)) continue;
                        if (kept[i]) |old| if (ex.entries.items[old].replays <= k - 1 + script) continue;
                        if (kept[i] == null and (why == .reached or why == .value)) new = true;
                        if (why == .reached and kept[i] == null and points[i] == .action)
                            ex.unsent[action_of[i]] -= 1;
                        const entry = try ex.entryAt(turns, made, k, .{ .why = why, .point = i });
                        ex.release(why, i);
                        kept[i] = entry;
                        ex.entries.items[entry].kept += 1;
                        if (why == .reached) for ([_]Why{ .available, .anywhere }) |other| ex.release(other, i);
                    }
                }
                if (!new) if (chosen) |c| {
                    ex.entries.items[c].fruitless += 1;
                };
            }

            /// The point at `i` no longer has its prefix for `why`.
            fn release(ex: *Explorer, why: Why, i: usize) void {
                const kept = ex.kept[@backingInt(why)];
                if (kept[i]) |old| ex.entries.items[old].kept -= 1;
                kept[i] = null;
            }

            /// The entry of this round's session, of its turns `turns`, up to the place with
            /// `k - 1` messages chosen, made once, for `mark`. An entry marked for another reason
            /// than a point reached takes the mark of one.
            fn entryAt(ex: *Explorer, turns: []const Turn, made: []?u32, k: u32, mark: Mark) Allocator.Error!u32 {
                if (made[k - 1]) |index| {
                    const e = &ex.entries.items[index];
                    if (e.mark.why != .reached) e.mark = mark;
                    return index;
                }
                const a = ex.corpus.allocator();
                const end: End = if (k - 1 < ex.ends.items.len) ex.ends.items[k - 1] else .{};
                var entry: Entry = .{
                    .available = try a.dupe(u32, end.available),
                    .finished = !end.shows,
                    .mark = mark,
                };
                for (ex.requested, 0..) |first, e| {
                    if (first == 0) continue;
                    if (first <= k) entry.asked_before.set(e) else entry.asked_after.set(e);
                }
                // The first turn, and those before the place.
                var n: usize = 1;
                while (n < turns.len and turns[n].at < k - 1) n += 1;
                entry.turns = try a.dupe(Turn, turns[0..n]);
                entry.at = k - 1;
                const courses = try ex.roundCourses();
                entry.courses = courses[0..@min(courses.len, k)];
                entry.round = ex.round;
                entry.script = ex.round_script;
                entry.replays = entry.at + ex.scriptMessages(ex.round_script);
                try ex.entries.append(ex.gpa, entry);
                const index: u32 = @intCast(ex.entries.items.len - 1);
                made[k - 1] = index;
                return index;
            }

            /// The round that ran went on from the prefix at `chosen`: where that is the end of a
            /// script, whose own round sends nothing after it, the effects a call of this round
            /// first asked for after the place are asked after it, as those of the round that
            /// keeps a prefix are, so that a later round from there aims at them (`knownNow`).
            fn learnAfter(ex: *Explorer, chosen: usize) void {
                const e = &ex.entries.items[chosen];
                if (!e.pinned) return;
                for (ex.requested, 0..) |first, k| {
                    if (first > e.at + 1 and !e.asked_before.isSet(k)) e.asked_after.set(k);
                }
            }

            /// How many messages the script at `script` of the maker's sends at most, 0 for none.
            fn scriptMessages(ex: *const Explorer, script: ?u32) usize {
                return ex.scripts[script orelse return 0].messages();
            }

            /// The round that ran took the script at `script` and no message after it: the place of
            /// its end is a prefix, which a round goes on from by weight whatever it is kept for,
            /// as rare as the rarest of the points `seen` that its session reached.
            fn pin(ex: *Explorer, turns: []const Turn, script: u32, seen: *const PointSet) Allocator.Error!void {
                const index = for (ex.entries.items, 0..) |e, i| {
                    if (e.script == script and e.at == 0) break i;
                } else made: {
                    var made: [1]?u32 = .{null};
                    break :made try ex.entryAt(turns, &made, 1, .{ .why = .reached, .point = 0 });
                };
                var its: std.ArrayList(u32) = .empty;
                for (seen.at, 0..) |yes, i| if (yes) try its.append(ex.corpus.allocator(), @intCast(i));
                const e = &ex.entries.items[index];
                e.pinned = true;
                e.reach = its.items;
            }

            /// The coverage so far, of the exploration of `seed`. It takes the corpus with it.
            fn coverage(ex: *Explorer, seed: u64, rounds: usize) Allocator.Error!Coverage {
                const C = Coverage;
                const a = ex.corpus.allocator();
                var reached_: std.ArrayList(C.Reached) = .empty;
                var missed: std.ArrayList(Point) = .empty;
                for (points, ex.prefixes(), ex.never) |p, prefix, named| {
                    const e = &ex.entries.items[
                        prefix orelse {
                            if (!named) try missed.append(a, p);
                            continue;
                        }
                    ];
                    try reached_.append(a, .{
                        .point = p,
                        .prefix = .{ .script = e.script, .turns = e.turns, .at = e.at, .replays = e.replays },
                        .seed = seed,
                        .seeds = 1,
                    });
                }
                const explorations = try a.alloc(C.Exploration, 1);
                explorations[0] = .{
                    .seed = seed,
                    .rounds = rounds,
                    .reached = reached_.items.len,
                    .messages = ex.ran,
                    .replayed = ex.replayed,
                };
                const c: C = .{
                    .arena = ex.corpus,
                    .reached = reached_.items,
                    .missed = missed.items,
                    .rounds = rounds,
                    .explorations = explorations,
                    .steps = .{ .follows = ex.follows, .asked_by_asking = ex.asked_by_asking },
                };
                ex.corpus = .init(ex.gpa);
                return c;
            }
        };

        /// Why `point`, a reason of a condition in a view, is no point though the condition could
        /// give it by what it reads alone: the facts of the view that rule it out, the view's
        /// `requires` and the machine's relations (`M.conditions.ruledOut`). Null for another.
        pub fn whyNoPoint(comptime point: Point) ?[]const u8 {
            comptime {
                const r = switch (point) {
                    .reason => |reason| reason,
                    else => return null,
                };
                for (M.machine.views[@backingInt(r.view)].accepts) |*info| {
                    if (info.app) continue;
                    if (M.conditions.ruledOut(r.view, .of(info), info.place, r.reason)) |why| return why;
                }
                return null;
            }
        }

        /// For each point, whether the maker of the type `Maker` names it in its `never`, a list
        /// of points no round can reach by what the app core does: `pub const never =
        /// [_]Point{ … }`. A maker without `never` names none. A value that is not a point of the
        /// machine, or a point named twice, doesn't compile; the message of one that is a reason
        /// the facts of its view rule out names them (`whyNoPoint`).
        fn namedBy(comptime Maker: type) *const [layout.len]bool {
            comptime {
                @setEvalBranchQuota(10_000_000);
                var out: [layout.len]bool = @splat(false);
                if (@hasDecl(Maker, "never")) for (Maker.never) |p| {
                    const point: Point = p;
                    const i = pointIndex(point) orelse {
                        const why = if (whyNoPoint(point)) |by| ": " ++ by ++ " rules it out" else "";
                        @compileError(std.fmt.comptimePrint(
                            "{s}.never: {f} is not a point of the machine{s}",
                            .{ @typeName(Maker), point, why },
                        ));
                    };
                    if (out[i]) @compileError(std.fmt.comptimePrint(
                        "{s}.never: {f} is named twice",
                        .{ @typeName(Maker), point },
                    ));
                    out[i] = true;
                };
                const done = out;
                return &done;
            }
        }

        /// The coverage of the explorations of several seeds, in the order of
        /// the seeds: a point is reached where a seed reached it, with the
        /// shortest prefix among them. A point `never` names is not missed.
        fn merge(
            gpa: Allocator,
            explored: []const ExploredScheduled,
            never: *const [layout.len]bool,
        ) Allocator.Error!Coverage {
            const C = Coverage;
            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const a = arena.allocator();
            const explorations = try a.alloc(C.Exploration, explored.len);
            const at = try gpa.alloc(usize, explored.len);
            defer gpa.free(at);
            @memset(at, 0);
            var rounds: usize = 0;
            var steps: C.Steps = .{};
            for (explored, explorations) |each, *e| {
                e.* = each.coverage.explorations[0];
                rounds += each.coverage.rounds;
                steps.follows.setUnion(each.coverage.steps.follows);
                steps.asked_by_asking.setUnion(each.coverage.steps.asked_by_asking);
            }
            var reached_: std.ArrayList(C.Reached) = .empty;
            var missed: std.ArrayList(Point) = .empty;
            for (points, 0..) |p, i| {
                var best: ?C.Reached = null;
                var seeds: usize = 0;
                for (explored, at) |e, *k| {
                    const each = e.coverage.reached;
                    if (k.* == each.len or pointIndex(each[k.*].point) != i) continue;
                    const r = each[k.*];
                    k.* += 1;
                    seeds += 1;
                    if (best == null or r.prefix.replays < best.?.prefix.replays) best = r;
                }
                if (best) |r| try reached_.append(a, .{
                    .point = p,
                    .prefix = typed.clone(a, r.prefix),
                    .seed = r.seed,
                    .seeds = seeds,
                }) else if (!never[i]) try missed.append(a, p);
            }
            return .{
                .arena = arena,
                .reached = reached_.items,
                .missed = missed.items,
                .rounds = rounds,
                .explorations = explorations,
                .steps = steps,
            };
        }

        // ---- a session through a host ----

        /// The host of a session through a host.
        const Host = host_mod.Host(M);

        /// What the answer to a message of a hosted session must be, where no other event came
        /// between the one the session chose it on and its own: then nothing else was handled
        /// between, and the event is held to what the message must lead to (`judge`).
        pub const Expect = enum {
            /// It is taken: an action available in the view, an edit of an open form, a
            /// notification, what a run that is on posts, a cancel of a call in flight.
            taken,
            /// A task a run that is on starts: taken, or not started as a task that can't
            /// start now isn't.
            started,
            /// It is refused as `busy`: an edit or a notification while a quit waits.
            busy,
            /// It is refused as `stale`.
            stale,
            /// It is refused as `wrong_payload`.
            payload,
            /// It is refused, or the form refuses the submit that is not valid.
            unavailable,
            /// Whatever it leads to: a start of a task.
            any,
        };

        /// A message of a hosted session, as it chose it.
        pub const Sent = struct {
            expect: Expect,
            /// What a violation says where the answer is not what `expect` says, before why.
            says: []const u8 = "",
            /// The message, as the session's log says it.
            what: []const u8,
            /// The action submits a form, which refuses it while the form is not valid.
            submits: bool = false,
        };

        /// A message of the session's own in its history, and whether another event came
        /// between the one it was chosen on and its own answer: then nothing is held of it.
        pub const Own = struct {
            sent: Sent,
            between: bool,
        };

        /// A step of a call: its id and the step of its effect.
        const Key = struct { id: u64, step: u32 };

        /// The effect a step of a call asked for, and the call's operation, of a task or not
        /// (`Tally.asked`).
        pub const AskedFor = struct { effect: M.Effect, caller: Caller };

        /// One thing that happened in a hosted session, in the order it took the session's lock:
        /// a message the runtime received, on the core thread, and a hook of the world. A message
        /// changes the runtime and the app core, and a hook the world, so the history is the
        /// session in an order one thread can run again (`replayHosted`).
        pub const HistoryEntry = union(enum) {
            /// The session starts with its seed, and the world's `begin` gets the world's.
            start: struct { seed: u64, world: u64 },
            /// The runtime received a message, as a log has it: an outcome holds what its
            /// executor returned. `own` is set for a message the session sent and that led to
            /// an event, and `check` once the runtime handled it: a hash of each part of what
            /// it led to, as a message log holds it, which a replay holds what it leads to to.
            message: struct { input: Rt.Input, own: ?Own = null, check: ?Log.Check = null },
            /// The world is handed the calls the runtime holds (`World.calls`).
            calls,
            /// An executor ran the effect at `step` of the call `id`, with the effect's request
            /// and the call's subject, told to stop by then or not, aimed at an end of the world's
            /// `Aim` or none, and it ended with `outcome`.
            execute: Maybe(struct {
                id: u64,
                step: u32,
                effect: M.Request,
                subject: ?M.Subject,
                told_to_stop: bool,
                aim: ?u16 = null,
                outcome: Outcome,
            }, has_effects),
            /// The session failed the effect at `step` of the call `id` with the error, which
            /// the world's `fail` made, and asked the world's `left` with the seed; its
            /// executor returns the failure in place of running it.
            fail: struct { id: u64, step: u32, @"error": M.Error, seed: u64 },
            /// The session cancelled the call `id`, and its executor gives the effect at
            /// `step` up: the world's `left` is asked with the seed.
            cancel: struct { id: u64, step: u32, seed: u64 },
            /// The world's `disturb` with a seed, or its `disturbAs` with a case of its `Change`,
            /// changed the world.
            change: Change,
            /// The world's `post` was asked what the run `run` posts, with the seed.
            post: struct { run: u64, seed: u64 },
            /// The invariants were checked, on what the last shown event showed, with every
            /// message of the session's handled or not (`Simulator.settled`).
            check: struct { settled: bool },

            pub fn format(e: HistoryEntry, w: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (e) {
                    .start => |s| try w.print("start, seed {d}, the world's {d}", .{ s.seed, s.world }),
                    .message => |message| {
                        try writeInput(w, message.input);
                        if (message.own) |own| {
                            try w.print(" <- {s}", .{own.sent.what});
                            if (own.between) try w.writeAll(", after another event");
                        }
                    },
                    .calls => try w.writeAll("  the world is handed the calls"),
                    .execute => |x| if (comptime has_effects) {
                        const effect = std.meta.activeTag(x.effect);
                        try w.print("  execute {t} #{d} at step {d}", .{ effect, x.id, x.step });
                        if (x.aim) |aim| try w.print(", aimed at case {d} of the world's Aim", .{aim});
                        switch (x.outcome) {
                            .result => {},
                            .failure => |f| try w.print(": {t}", .{f.name}),
                        }
                    } else unreachable,
                    .fail => |x| try w.print("  fail #{d} at step {d} with {t}", .{ x.id, x.step, x.@"error" }),
                    .cancel => |x| try w.print("  give up #{d} at step {d}", .{ x.id, x.step }),
                    .change => |change| try w.print("  change from outside, {f}", .{change}),
                    .post => |p| try w.print("  ask what run #{d} posts, seed {d}", .{ p.run, p.seed }),
                    .check => |c| try w.writeAll(if (c.settled) "  check" else "  check, while a message waits"),
                }
            }
        };

        /// A message as a line of a history says it.
        fn writeInput(w: *std.Io.Writer, input: Rt.Input) std.Io.Writer.Error!void {
            switch (input) {
                .start => try w.writeAll("start"),
                .send => |x| try w.print("send {t}, revision {?d}", .{ x.action, x.revision }),
                .edit => |x| if (comptime has_forms)
                    try w.print("edit {t}", .{std.meta.activeTag(x.fields)})
                else
                    unreachable,
                .resolve => |x| switch (x.outcome) {
                    .result => try w.print("result of #{d} at step {d}", .{ x.id, x.step }),
                    .failure => |f| try w.print("failure of #{d} at step {d}: {t}", .{ x.id, x.step, f.name }),
                },
                .progress => |x| try w.print("progress of #{d} at step {d}", .{ x.id, x.step }),
                .cancel => |id| try w.print("cancel #{d}", .{id}),
                .notify => |n| if (comptime notification_count != 0)
                    try w.print("notify {t}", .{std.meta.activeTag(n)})
                else
                    unreachable,
                .start_task => |t| if (comptime has_any_tasks) try w.print("start {t}", .{t.task}) else unreachable,
                .post => |p| if (comptime notification_count != 0)
                    try w.print("post for run #{d}: {t}", .{ p.run, std.meta.activeTag(p.notification) })
                else
                    unreachable,
                .post_task => |p| if (comptime has_any_tasks)
                    try w.print("post for run #{d}: start {t}", .{ p.run, p.task })
                else
                    unreachable,
                .end_run => |x| try w.print("end run #{d}", .{x.run}),
                .refresh => try w.writeAll("refresh"),
                .refuse => |r| try w.print("refused: {t}", .{r.reason}),
            }
        }

        /// An invariant did not hold in a hosted session, or in its replay. `history` is the
        /// session's up to the violation, which `replayHosted` takes.
        pub const HostedViolation = struct {
            arena: ArenaAllocator,
            /// The seed of the session: of its first turn.
            seed: u64,
            problem: []const u8,
            history: []const HistoryEntry,
            /// Where an exploration found it (`exploreScheduled`); null for a session of a seed
            /// alone.
            round: ?InRound = null,
            /// The name of the file in the directory of a `Keep` its session wrote its history to
            /// as it went, which `readKept` reads back; null where it kept none.
            kept: ?[]const u8 = null,

            /// The round of an exploration a violation was found in: the session of its turns,
            /// with as many messages and the options, takes the same course to it
            /// (`courseTurns`), and its history replays to it (`replayHosted`).
            pub const InRound = struct {
                /// The seed of the exploration.
                seed: u64,
                /// Its number, from 1.
                number: usize,
                /// The turns of its session: those of its prefix and its own.
                turns: []const Turn,
                /// How many messages its session chose before a quit of its own.
                messages: usize,
                options: Options,
                /// The script its session took first, by its place in the maker's `scripts`, null
                /// for none: `courseScriptTurns` with it runs the session again.
                script: ?u32 = null,
            };

            pub fn deinit(v: HostedViolation) void {
                v.arena.deinit();
            }

            /// A copy of the violation, with an arena of its own of `gpa`.
            fn copy(v: HostedViolation, gpa: Allocator) Allocator.Error!HostedViolation {
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const a = arena.allocator();
                const problem = try a.dupe(u8, v.problem);
                const history = typed.clone(a, v.history);
                const round = typed.clone(a, v.round);
                const kept = typed.clone(a, v.kept);
                return .{
                    .arena = arena,
                    .seed = v.seed,
                    .problem = problem,
                    .history = history,
                    .round = round,
                    .kept = kept,
                };
            }

            fn of(
                gpa: Allocator,
                seed: u64,
                problem: []const u8,
                history: []const HistoryEntry,
            ) Allocator.Error!HostedViolation {
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const a = arena.allocator();
                const copy_problem = try a.dupe(u8, problem);
                const copy_history = typed.clone(a, history);
                return .{ .arena = arena, .seed = seed, .problem = copy_problem, .history = copy_history };
            }

            /// The problem and the whole history, a line each; of a round, the call that runs
            /// its session again.
            pub fn format(v: HostedViolation, w: *std.Io.Writer) std.Io.Writer.Error!void {
                try w.print("seed {d}, through a host: {s}\n", .{ v.seed, v.problem });
                if (v.round) |r| {
                    try w.print("  round {d} of the exploration of seed {d}; its session runs again by: ", .{
                        r.number,
                        r.seed,
                    });
                    if (r.script) |i| {
                        try w.print("courseScriptTurns(gpa, &maker, &Maker.scripts[{d}], " ++
                            "violation.round.?.turns, {d}, ", .{ i, r.messages });
                    } else try w.print("courseTurns(gpa, &maker, violation.round.?.turns, {d}, ", .{r.messages});
                    try w.print("{f})\n  with the turns the violation holds: ", .{r.options});
                    try Turn.writeList(r.turns, w);
                    try w.writeAll("\n");
                }
                if (v.kept) |name| try w.print("  its history is kept in the file {s}, which readKept reads back, " ++
                    "its turns with what each knew, and replayHosted replays\n", .{name});
                try w.print("  the history, {d} entries:", .{v.history.len});
                for (v.history) |entry| try w.print("\n  {f}", .{entry});
            }
        };

        /// A random session through a host (`simulateHosted`): the host runs the runtime on its
        /// core thread, and the world's `execute` as the executor of an effect, on its
        /// threads, but for the effects the session plays the shell for (`shells`): those the
        /// host hands the session, which runs the world's `execute` for each on the core thread
        /// and reports its outcome, its progress, and now and then a report for a step its call
        /// has left, as a shell does. The session chooses its messages on the core thread, in
        /// the event callback, with the simulator, and queues them; it keeps the history, holds
        /// its lock around every hook of the world, and counts the points it reaches (`PointSet`).
        /// On a scheduler (`simulateScheduled`) it gives the scheduler a
        /// turn at every event it is handed, and its world one around every hook (`Turned`): the
        /// core thread takes its locks free and signals where no task waits, which never reaches
        /// the `Io`, so without the turns it handles message after message while the executors
        /// it started wait.
        /// Where a session or a replay keeps the pictures it holds: the last one shown, and the
        /// one its check saw before, which a world's `checkStep` is handed beside the one it sees
        /// now.
        /// The two take turns with two arenas: a picture shown goes into the arena of the last
        /// one, unless that is the one checked, whose arena it keeps until the check after.
        const Pictures = struct {
            arenas: [2]ArenaAllocator,
            /// The arena of the last picture.
            in: u1 = 0,
            /// The picture the last check saw; null before the first.
            checked: ?*const Shown = null,

            fn init(gpa: Allocator) Pictures {
                return .{ .arenas = .{ .init(gpa), .init(gpa) } };
            }

            fn deinit(p: *Pictures) void {
                for (&p.arenas) |*arena| arena.deinit();
            }

            /// A copy of `shown`, the picture after `last`, which it may let go of but where it is
            /// the one checked.
            fn keep(p: *Pictures, last: ?*const Shown, shown: *const Shown) Allocator.Error!*const Shown {
                if (last != null and last == p.checked) p.in ^= 1;
                const arena = &p.arenas[p.in];
                _ = arena.reset(.retain_capacity);
                const a = arena.allocator();
                const copy = try a.create(Shown);
                copy.* = typed.clone(a, shown.*);
                return copy;
            }

            /// A check sees `last`: the picture the check before saw, where `last` is newer; null
            /// at the first check, and where no picture came since.
            fn checking(p: *Pictures, last: ?*const Shown) ?*const Shown {
                const before = p.checked;
                p.checked = last;
                return if (before == last) null else before;
            }
        };

        pub const Session = struct {
            sim: *Simulator,
            io: std.Io,
            /// The scheduler `io` is of, where it is one.
            scheduled: ?*Scheduled = null,
            host: *Host = undefined,
            /// How many messages it chooses before it sends a quit of its own.
            budget: usize,
            /// Held around every hook of the world, and what the history and the executors share.
            mutex: std.Io.Mutex = .init,
            /// The core thread holds `mutex`, in the event callback. Only the core thread reads it.
            holding: bool = false,
            /// Holds the history and what the session keeps of its messages and decisions.
            arena: ArenaAllocator,
            history: std.ArrayList(HistoryEntry) = .empty,
            /// Holds `last`, and the picture the check before saw.
            pictures: Pictures,
            /// What the last shown event showed: what the session chooses among.
            last: ?*const Shown = null,
            /// The session's messages whose answer did not come, oldest first.
            own: std.ArrayList(Pending) = .empty,
            /// One of `own` leads to an event for sure; the session chooses again at it.
            awaiting: bool = false,
            /// How many events the session was handed.
            seen: u64 = 0,
            /// How many messages it chose.
            sent: usize = 0,
            /// How many messages the runtime received once the session chose its budget
            /// (`Options.ending`).
            after_budget: usize = 0,
            /// A quit of its own is on its way: sent, and not handled yet.
            quit_sent: bool = false,
            /// The failures it decided for effects no executor ran yet.
            decided: std.AutoHashMapUnmanaged(Key, OpError) = .empty,
            /// The effects whose executor returned, and those the session answered as the shell.
            ran: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// For each effect, whether the session plays the shell for it: the host has no
            /// executor of it, hands it to the session (`onEffect`), and the session answers it
            /// with the world's `execute`, at once or when it chooses. Drawn from the seed.
            shells: [effect_count]bool = @splat(false),
            /// The effects the host handed the session as the shell. Only the core thread
            /// reads it, and `stopped`.
            handed: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// The effects of the shell's the host told the session to stop.
            stopped: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// The session ended: at `finished`, at a violation, or where nothing comes.
            over: bool = false,
            problem: ?[]const u8 = null,
            /// Set as it ends.
            ended: std.Io.Event = .unset,
            /// The turns of the session after its first (`Turn`), on a scheduler.
            turns: []const Turn = &.{},
            /// How many of `turns` the session took.
            turned: usize = 0,
            /// The seed its features are drawn from: its own, or that of its last turn.
            features_seed: u64 = 0,
            /// How many messages it had chosen as it took that seed.
            features_from: usize = 0,
            /// The places the session came to: it came to choose its next message with each
            /// number of messages chosen below this one.
            arrived: usize = 0,
            /// In an exploration, a hash of the history so far (`course`).
            trace: u64 = 0,
            /// The entry of the message the runtime handles now, whose check `led` sets.
            heard_at: ?usize = null,
            /// The file the session writes its history to as it goes, where it keeps one.
            keeper: ?*Keeper = null,
            /// It keeps its history, which it returns as it ends: where it runs on a scheduler or
            /// ends at a violation, unless an exploration runs it and keeps no history.
            keeps_history: bool = true,
            /// The recorder the core's runtime had as the session began, as a project's log:
            /// what the runtime tells the session, the session tells it too.
            outer: ?Rt.Recorder = null,
            /// The script the session takes first, if one (`Script`), and the place in the
            /// maker's `scripts` it names it by, if it has one.
            script: ?*const Script = null,
            script_index: ?u32 = null,
            /// The step of the script it takes next.
            step: usize = 0,
            /// What the maker's world wraps (`World.ptr`), which a check of the script reads: on
            /// a scheduler the simulator's world is a wrapper of it.
            world: *anyopaque,
            /// It took every step of its script, and its last was answered.
            scripted: bool = false,

            const Pending = struct {
                number: u64,
                /// `seen` as it was chosen.
                chosen_at: u64,
                /// It leads to an event for sure: an action, an edit or a notification.
                awaited: bool,
                sent: Sent,
                /// It is the session's own quit.
                quits: bool = false,
                /// It is an edit of a form of this window.
                edits: ?u64 = null,
            };

            /// `sim.options.swarm` is one `refuseSwarm` lets through.
            /// `world` is what the maker's world wraps.
            fn init(sim: *Simulator, io: std.Io, budget: usize, world: *anyopaque) Session {
                return .{
                    .sim = sim,
                    .io = io,
                    .budget = budget,
                    .world = world,
                    .features_seed = sim.seed,
                    .arena = .init(sim.gpa),
                    .pictures = .init(sim.gpa),
                };
            }

            fn deinit(s: *Session) void {
                const gpa = s.sim.gpa;
                s.own.deinit(gpa);
                s.decided.deinit(gpa);
                s.ran.deinit(gpa);
                s.handed.deinit(gpa);
                s.stopped.deinit(gpa);
                s.pictures.deinit();
                s.arena.deinit();
            }

            fn lock(s: *Session) void {
                s.mutex.lockUncancelable(s.io);
            }

            fn unlock(s: *Session) void {
                s.mutex.unlock(s.io);
            }

            fn record(s: *Session, entry: HistoryEntry) Allocator.Error!void {
                const a = s.arena.allocator();
                try s.history.append(a, typed.clone(a, entry));
                if (s.keeper) |k| k.write(.entry, entry);
                // In an exploration, the course so far, which a round compares with its prefix's.
                if (s.sim.explorer != null) {
                    var h: std.hash.Wyhash = .init(s.trace);
                    typed.hash(&h, entry);
                    s.trace = h.final();
                }
            }

            /// The course of the session so far, in an exploration: a hash of its history and of
            /// the order of the scheduler's tasks. Two sessions that come to a place with the same
            /// one came there by the same course.
            fn course(s: *const Session) u64 {
                const order = if (s.scheduled) |on| on.course else 0;
                return std.hash.Wyhash.hash(s.trace, std.mem.asBytes(&order));
            }

            /// Adds `what` to the log of what the session did.
            fn logLine(s: *Session, what: []const u8) Allocator.Error!void {
                const a = s.sim.record.allocator();
                try s.sim.log.append(a, try a.dupe(u8, what));
            }

            /// The points the session reached. Read once no task of the session runs.
            fn points(s: *const Session) PointSet {
                return s.sim.reached;
            }

            /// The session ends; with `problem`, at a violation.
            fn finish(s: *Session) void {
                s.over = true;
                s.ended.set(s.io);
            }

            fn stop(s: *Session, problem: []const u8) void {
                s.problem = s.arena.allocator().dupe(u8, problem) catch "the simulator ran out of memory";
                s.finish();
            }

            /// Queues `input` with the host, as a shell sends it, and keeps what its answer must
            /// be. True: the session chose a message.
            fn queue(s: *Session, input: Rt.Input, sent: Sent) Err!bool {
                const host = s.host;
                const number = switch (input) {
                    .send => |x| host.sendAny(x.window, x.action, x.payload, x.revision),
                    .edit => |x| host.edit(x.window, x.fields, x.revision),
                    .cancel => |id| host.cancel(id),
                    .notify => |n| host.notify(n),
                    .start_task => |t| host.startTask(t.window, t.task),
                    .post => |p| host.post(p.run, p.notification),
                    .post_task => |p| host.postTask(p.run, p.task),
                    .end_run => |e| host.endRun(e.run, e.@"error"),
                    .resolve => |o| if (comptime has_effects) host.resolve(o.id, o.step, o.outcome) else unreachable,
                    .progress => |p| if (comptime has_effects) host.progress(p.id, p.step, p.data) else unreachable,
                    else => unreachable,
                };
                try s.logLine(sent.what);
                // A message the host dropped as it was sent has no number: the session chooses again.
                if (number == 0) return true;
                const awaited = switch (input) {
                    .send, .edit, .notify => true,
                    else => false,
                };
                const a = s.arena.allocator();
                try s.own.append(s.sim.gpa, .{
                    .number = number,
                    .chosen_at = s.seen,
                    .awaited = awaited,
                    .edits = if (input == .edit) input.edit.window else null,
                    .sent = .{
                        .expect = sent.expect,
                        .says = try a.dupe(u8, sent.says),
                        .what = try a.dupe(u8, sent.what),
                        .submits = sent.submits,
                    },
                });
                if (awaited) s.awaiting = true;
                return true;
            }

            /// The executor of the effect `request` waits for returns `failure` in place of
            /// running it, and `entry` says so in the history.
            fn decide(
                s: *Session,
                request: *const Request,
                failure: OpError,
                entry: HistoryEntry,
            ) Allocator.Error!void {
                const key: Key = .{ .id = request.call.id, .step = request.step };
                try s.decided.put(s.sim.gpa, key, typed.clone(s.arena.allocator(), failure));
                try s.record(entry);
            }

            // ---- the shell's effects, on the core thread ----

            /// The host hands the session an effect of the shell's, before the event of the
            /// message that asked for it. The session answers it at once, or keeps it in flight
            /// (`Options.hold_chance`) and answers it when it chooses to.
            fn onEffect(ctx: ?*anyopaque, request: *const Request) void {
                const s: *Session = @ptrCast(@alignCast(ctx.?));
                s.lock();
                s.holding = true;
                defer {
                    s.holding = false;
                    s.unlock();
                }
                if (s.over) return;
                s.handedEffect(request) catch |e| switch (e) {
                    error.Violation => s.stop(s.sim.problem),
                    error.OutOfMemory => s.stop("the simulator ran out of memory"),
                };
            }

            fn handedEffect(s: *Session, request: *const Request) Err!void {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                const key: Key = .{ .id = request.call.id, .step = request.step };
                // A step of a call is handed out once.
                Always.at(.step_handed_out_once, !s.handed.contains(key) and !s.ran.contains(key));
                try s.handed.put(sim.gpa, key, {});
                // While a script runs, the effect its step ends stays for the step, and any other is
                // answered at once.
                if (s.scripting()) {
                    if (s.stepEnds(request.waitsFor().?)) return;
                    return s.runAsShell(request, request.stopping or sim.rt.isCancelling(request.call.id));
                }
                // In an exploration, an effect to fail stays, and one asked for after a step no
                // report was late for yet, so that one can be; in a session that holds effects,
                // one as likely as `Options.hold_chance`.
                if ((sim.keepsKind(.fail) and sim.unfailed(request)) or
                    (sim.keepsKind(.late) and sim.lateFor(request.call.id)) or
                    (sim.features.hold and sim.random().float(f64) < sim.options.hold_chance)) return;
                // Told to stop as it is handed out, as the host tells it right after.
                try s.runAsShell(request, request.stopping or sim.rt.isCancelling(request.call.id));
            }

            /// The host tells the session to stop an effect of the shell's: the session lets
            /// it run to its end, and hands the world's `execute` that it was told. It writes
            /// under the lock, as every hook of the host's does.
            fn onEffectStop(ctx: ?*anyopaque, id: u64, step: u32) void {
                const s: *Session = @ptrCast(@alignCast(ctx.?));
                s.lock();
                defer s.unlock();
                s.stopped.put(s.sim.gpa, .{ .id = id, .step = step }, {}) catch
                    s.stop("the simulator ran out of memory");
            }

            /// The session runs the effect `request` waits for as the shell: the world's
            /// `execute`, as an executor of the host's runs it, and its outcome reported to
            /// the host. The core thread holds the lock.
            fn runAsShell(s: *Session, request: *const Request, told: bool) Err!void {
                if (comptime !has_effects) unreachable;
                const caller: Caller = .{ .op = request.call.op, .task = request.call.task != null };
                const aim = s.sim.aimFor(caller, request.waitsFor().?, request.call.id, request.step);
                _ = try s.runAsShellAimed(request, told, aim);
            }

            /// `runAsShell`, aimed at the case `aim` of the world's `Aim`, or at none: what the
            /// world says it gave.
            fn runAsShellAimed(s: *Session, request: *const Request, told: bool, aim: ?u16) Err!Aiming {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const id = request.call.id;
                const effect = request.waitsFor().?;
                const caller: Caller = .{ .op = request.call.op, .task = request.call.task != null };
                var aiming: Aiming = .{ .aim = aim };
                const outcome = executeHosted(sim.world, a, .{
                    .id = id,
                    .step = request.step,
                    .effect = request.effect.?,
                    .subject = request.subject,
                    .told = told,
                }, &aiming);
                try s.record(.{ .execute = .{
                    .id = id,
                    .step = request.step,
                    .effect = request.effect.?,
                    .subject = request.subject,
                    .told_to_stop = told,
                    .aim = aiming.aim,
                    .outcome = outcome,
                } });
                sim.effectEnded(effect, outcome);
                sim.endedAs(caller, aiming);
                const what = switch (outcome) {
                    .result => try a.print("finish {t} {t} #{d}, as the shell", .{ request.call.op, effect, id }),
                    .failure => |e| try a.print("finish {t} {t} #{d} with {t}, as the shell", .{
                        request.call.op,
                        effect,
                        id,
                        e.name,
                    }),
                };
                try s.report(request, outcome, what);
                return aiming;
            }

            /// The session reports `outcome` of the effect `request` waits for to the host, as
            /// the shell: the effect is answered, and its step is one a report can be late for
            /// once its call has left it.
            fn report(s: *Session, request: *const Request, outcome: Outcome, what: []const u8) Err!void {
                if (comptime !has_effects) unreachable;
                const key: Key = .{ .id = request.call.id, .step = request.step };
                try s.ran.put(s.sim.gpa, key, {});
                try s.sim.keepPassed(request, outcome);
                _ = try s.queue(.{ .resolve = .{ .id = key.id, .step = key.step, .outcome = outcome } }, .{
                    .expect = .any,
                    .what = what,
                });
            }

            /// Answers every effect of the shell's the session keeps in flight, as the session
            /// ends: nothing else ends their calls. True if it answered one.
            fn answerHeld(s: *Session) Err!bool {
                if (comptime !has_effects) return false;
                const sim = s.sim;
                var any = false;
                var index: usize = 0;
                while (index < sim.held.items.len) {
                    if (!sim.held.items[index].shell) {
                        index += 1;
                        continue;
                    }
                    any = true;
                    _ = try sim.answerAsShell(index);
                }
                return any;
            }

            // ---- on the core thread ----

            fn onEvent(ctx: ?*anyopaque, event: Host.Event, answers: Host.Answers) void {
                const s: *Session = @ptrCast(@alignCast(ctx.?));
                if (comptime Scheduled.supported) if (s.scheduled) |scheduled| scheduled.turn();
                s.lock();
                s.holding = true;
                defer {
                    s.holding = false;
                    s.unlock();
                }
                if (s.over) return;
                s.react(event, answers.number) catch |e| switch (e) {
                    error.Violation => s.stop(s.sim.problem),
                    error.OutOfMemory => s.stop("the simulator ran out of memory"),
                };
            }

            /// The runs of the sources are the shell's: the session reads them from the runtime.
            fn onRun(_: ?*anyopaque, _: Rt.Switched) void {}

            /// An event, which answers the message `number`: the session holds the answer of its
            /// own, hands the world the calls, checks the invariants and chooses what to send.
            fn react(s: *Session, event: Event, number: u64) Err!void {
                const sim = s.sim;
                s.seen += 1;
                _ = sim.scratch.reset(.retain_capacity);
                if (event == .shown) s.last = try s.pictures.keep(s.last, event.shown);
                try s.answer(event, number);
                if (event == .failed)
                    return sim.violate("the machine failed: {t} — {s}", .{ event.failed.reason, event.failed.cause });
                if (event == .finished and sim.rt.hasCalls()) {
                    const left = sim.rt.calls(sim.scratch.allocator()).len;
                    return sim.violate("the session finished, and the runtime holds {d} calls", .{left});
                }
                // The event is that of the last message the runtime handled, unless the host
                // refused one of the shell's, which the runtime never saw and which shows nothing.
                try sim.shownHosted(event);
                // The runtime handles no message while the session reacts on the core thread, so
                // one list of the calls it holds serves the whole reaction.
                const calls = sim.rt.calls(sim.scratch.allocator());
                try s.handCalls(calls);
                try s.holdPending(calls);
                // At the `finished`, what the last message left is checked once more: a call
                // that ended in `Internal` or whose request changed, and the world's check.
                try s.checkNow(calls);
                if (event == .finished) return s.finish();
                try s.endsInTime(calls);
                try s.chooseMessages(calls);
            }

            /// A session that sent its budget finishes within `Options.ending` messages more: past
            /// them, it ends as a violation that names each call of `calls`, those the runtime
            /// holds, its operation, its step and what it waits for.
            fn endsInTime(s: *Session, calls: []const Rt.InTurn) Err!void {
                const sim = s.sim;
                if (s.sent < s.budget or s.after_budget <= sim.options.ending) return;
                var held: std.Io.Writer.Allocating = .init(sim.scratch.allocator());
                const w = &held.writer;
                if (calls.len == 0) w.writeAll("no call") catch return error.OutOfMemory;
                for (calls, 0..) |c, i| {
                    const r = c.request;
                    const id = r.call.id;
                    if (i != 0) w.writeAll("; ") catch return error.OutOfMemory;
                    w.print("{t} #{d} at step {d}, waiting for ", .{ r.call.op, id, r.step }) catch
                        return error.OutOfMemory;
                    writeWaits(w, sim.rt, c) catch return error.OutOfMemory;
                }
                return sim.violate("the session did not finish within {d} messages after its budget: it holds {s}", .{
                    sim.options.ending,
                    held.written(),
                });
            }

            /// What the call `c` of `rt` waits for, in words: the person, a call of its subject, the
            /// turn of its effect or the effect.
            fn writeWaits(w: *std.Io.Writer, rt: *const Rt, c: Rt.InTurn) std.Io.Writer.Error!void {
                const r = c.request;
                if (rt.askingWith(r.call.id)) |view| return w.print("the person, in {t}", .{view});
                switch (c.turn) {
                    .waiting => return w.writeAll("a call of its subject"),
                    .draining => return w.print("{?t}, replaced by a newer call", .{r.waitsFor()}),
                    .begun => {},
                }
                if (c.effect_turn) |turn| if (!turn.holds)
                    return w.print("the turn {t} of {?t}", .{ turn.turn, r.waitsFor() });
                return w.print("{?t}", .{r.waitsFor()});
            }

            /// Holds the answer to the session's own message `number`: those before it were
            /// handled with no event.
            fn answer(s: *Session, event: Event, number: u64) Err!void {
                while (s.own.items.len != 0 and s.own.items[0].number < number) s.answered(s.own.orderedRemove(0));
                if (s.own.items.len == 0 or s.own.items[0].number != number) return;
                const mine = s.own.orderedRemove(0);
                s.answered(mine);
                s.leftInvalid(mine, event);
                const own: Own = .{ .sent = mine.sent, .between = s.seen != mine.chosen_at + 1 };
                // The message is the last one the runtime received.
                var i = s.history.items.len;
                while (i > 0) {
                    i -= 1;
                    if (s.history.items[i] == .message) {
                        s.history.items[i].message.own = own;
                        if (s.keeper) |k| k.annotate(.own, .{ .entry = i, .own = own });
                        break;
                    }
                }
                if (!own.between) try judge(s.sim, own.sent, event);
            }

            /// The message `mine` of the session's was handled. Its own quit, handled and not
            /// taken, as one sent on a view another event changed is not, is sent again.
            fn answered(s: *Session, mine: Pending) void {
                if (mine.awaited) s.awaiting = false;
                if (mine.quits) s.quit_sent = false;
            }

            /// In an exploration, an edit of the session's, `mine`, that `event` answers and
            /// that left the form of its window's top view invalid counts for that view: after
            /// `edit_tries`, an edit comes first there no more (`formToFill`).
            fn leftInvalid(s: *Session, mine: Pending, event: Event) void {
                if (comptime !has_forms) return;
                const window = mine.edits orelse return;
                if (!s.sim.exploring() or event != .shown) return;
                const after = event.shown.window(window) orelse return;
                const top = after.top() orelse return;
                const form = top.form orelse return;
                if (!form.valid) s.sim.invalid_edits[@backingInt(top.view)] +|= 1;
            }

            /// Hands the world `calls`, those the runtime holds, where it takes them.
            fn handCalls(s: *Session, calls: []const Rt.InTurn) Err!void {
                const sim = s.sim;
                if (!sim.world.takes_calls) return;
                try s.record(.calls);
                sim.world.vtable.calls(sim.world.ptr, calls) catch |e| return sim.hookFailed("calls", e);
            }

            /// Holds a copy of each effect in flight that no executor ran and the session
            /// decided nothing for: those it may fail, or give up for a cancel. Those it plays
            /// the shell for, and has not answered, are among them (`Held.shell`). They are held
            /// in the order the runtime holds their calls, `calls`; one held already, by its call
            /// and its step, keeps its copy, and one no longer awaited is let go.
            fn holdPending(s: *Session, calls: []const Rt.InTurn) Err!void {
                if (comptime !has_operations) return;
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const before = try a.alloc(?*Held, sim.held.items.len);
                for (before, sim.held.items) |*b, h| b.* = h;
                sim.held.clearRetainingCapacity();
                defer for (before) |left| if (left) |h| sim.freeHeld(h);
                for (calls) |c| {
                    const r = c.request;
                    if (r.effect == null or !sim.rt.awaits(r.call.id)) continue;
                    const key: Key = .{ .id = r.call.id, .step = r.step };
                    if (s.ran.contains(key) or s.decided.contains(key)) continue;
                    // The shell answers what it was handed, and nothing before.
                    const shell = s.shells[@backingInt(r.waitsFor().?)];
                    if (shell and !s.handed.contains(key)) continue;
                    const kept = for (before) |*b| {
                        const h = b.* orelse continue;
                        if (h.request.call.id != key.id or h.request.step != key.step) continue;
                        b.* = null;
                        break h;
                    } else null;
                    const h = kept orelse try sim.hold(r);
                    h.shell = shell;
                    sim.held.append(sim.gpa, h) catch |e| {
                        sim.freeHeld(h);
                        return e;
                    };
                }
            }

            /// Checks the invariants, with `calls`, those the runtime holds now.
            fn checkNow(s: *Session, calls: []const Rt.InTurn) Err!void {
                defer s.sim.not_run = null;
                try s.record(.{ .check = .{ .settled = s.sim.settled() } });
                try s.sim.check(s.pictures.checking(s.last), s.last, calls);
            }

            /// Chooses messages (`Simulator.pickOne`) until one leads to an event for sure, the
            /// budget is sent or there is nothing to send now. `calls` are those the runtime
            /// holds, which no message the session sends changes before it reacts again.
            fn chooseMessages(s: *Session, calls: []const Rt.InTurn) Err!void {
                const sim = s.sim;
                // A script's steps come first, each once the last was answered.
                if (s.scripting()) {
                    try s.takeSteps(calls);
                    if (s.scripting() or s.over) return;
                }
                // In an exploration, the outcome an executor brings of an effect in flight comes
                // first now and then, as likely as an effect does not stay in flight, as an
                // effect the session holds as the shell does: the session chooses at its event.
                if (!s.awaiting and sim.exploring() and s.executorAnswers(calls) and
                    sim.random().float(f64) >= sim.options.hold_chance) return;
                while (!s.awaiting and !s.over) {
                    try s.arrive();
                    if (s.sent >= s.budget) return s.budgetSent();
                    if (!try sim.pickOne()) return s.idle();
                    s.sent += 1;
                    s.counted();
                }
            }

            // ---- a script ----

            /// Does the session take the steps of its script still: it has one, and not every
            /// step was taken and answered?
            fn scripting(s: *const Session) bool {
                return s.script != null and !s.scripted;
            }

            /// Does the step the script takes next end or hold an effect of `effect`?
            fn stepEnds(s: *const Session, effect: M.Effect) bool {
                if (comptime !has_effects) return false;
                const script = s.script orelse return false;
                if (s.step >= script.steps.len) return false;
                return switch (script.steps[s.step]) {
                    .effect => |x| x.effect == effect,
                    .hold => |held| held == effect,
                    else => false,
                };
            }

            /// Takes the steps of the script, each once every message of the session's was
            /// answered. A step that can't be taken waits while an executor's outcome is to come,
            /// and fails the session otherwise. Once the last is answered, the script is done.
            fn takeSteps(s: *Session, calls: []const Rt.InTurn) Err!void {
                const script = s.script.?;
                while (!s.over) {
                    if (s.own.items.len != 0) return;
                    if (s.step == script.steps.len) {
                        s.scripted = true;
                        return;
                    }
                    const coming = s.executorAnswers(calls);
                    const step = script.steps[s.step];
                    const missing: ?[]const u8 = switch (step) {
                        .settle => if (coming) return else null,
                        .send => |x| try s.scriptSend(x),
                        .edit => |x| if (comptime has_forms) try s.scriptEdit(x) else unreachable,
                        .fill => |x| if (comptime has_forms) try s.scriptFill(x) else unreachable,
                        .effect => |x| if (comptime has_effects) try s.scriptEffect(x) else unreachable,
                        .hold => |effect| if (comptime has_effects) try s.scriptHold(effect) else unreachable,
                        .change => |change| if (!s.sim.world.names(change))
                            "the world names no such case of its Change"
                        else if (try s.sim.change(change))
                            null
                        else
                            "the world did not change",
                        .check => |x| try s.scriptCheck(x),
                    };
                    if (s.over) return;
                    if (missing) |why| {
                        if (coming) return;
                        return s.stepFailed(why);
                    }
                    s.step += 1;
                }
            }

            /// What is otherwise where the script's check `x` does not hold, null where it does:
            /// it reads the world, the runtime and what the last event showed.
            fn scriptCheck(s: *Session, x: Check) Allocator.Error!?[]const u8 {
                const sim = s.sim;
                const shown = s.last orelse return "nothing was shown yet";
                return x.problem(sim.scratch.allocator(), s.world, sim.rt, shown);
            }

            /// The step the script takes next can't be taken, for `why`: a violation that names
            /// the script, the step and what the last event showed.
            fn stepFailed(s: *Session, why: []const u8) Err {
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const script = s.script.?;
                const which = if (s.script_index) |i|
                    a.print(" (the maker's scripts[{d}])", .{i}) catch return error.OutOfMemory
                else
                    "";
                const shown = describe(a, s.last) catch return error.OutOfMemory;
                return sim.violate("the script \"{s}\"{s} can't take its step {d} of {d}, {f}: {s}; shown: {s}", .{
                    script.name,
                    which,
                    s.step + 1,
                    script.steps.len,
                    script.steps[s.step],
                    why,
                    shown,
                });
            }

            /// What `shown` shows, as a failed step of a script says it: each window with its top
            /// view, the actions it offers and those it withholds, and the app's.
            fn describe(a: Allocator, shown: ?*const Shown) Allocator.Error![]const u8 {
                const last = shown orelse return "nothing yet";
                var out: std.Io.Writer.Allocating = .init(a);
                const w = &out.writer;
                for (last.windows, 0..) |*open, i| {
                    if (i != 0) w.writeAll("; ") catch return error.OutOfMemory;
                    describeWindow(w, open) catch return error.OutOfMemory;
                }
                if (last.app_actions.len != 0) {
                    w.writeAll("; the app offers") catch return error.OutOfMemory;
                    for (last.app_actions) |action| w.print(" {t}", .{action}) catch return error.OutOfMemory;
                }
                if (last.running.len != 0) {
                    w.writeAll("; calls run:") catch return error.OutOfMemory;
                    for (last.running) |r| w.print(" {t}", .{r.op}) catch return error.OutOfMemory;
                }
                return out.toOwnedSlice();
            }

            fn describeWindow(w: *std.Io.Writer, open: *const OpenWindow) std.Io.Writer.Error!void {
                if (comptime M.names_windows) try w.print("{t} #{d}: ", .{ open.kind, open.id });
                const top = open.top() orelse return w.writeAll("no view");
                try w.print("{t} offers", .{top.view});
                if (open.actions.len == 0) try w.writeAll(" nothing");
                for (open.actions) |action| try w.print(" {t}", .{action});
                if (top.withheld.len != 0) try w.writeAll(", withholds");
                for (top.withheld) |x| try w.print(" {t} ({t})", .{ x.action, x.reason });
            }

            /// The window `kind` names, or any for null, the newest first, that `has` holds of.
            fn newest(shown: *const Shown, kind: ?M.WindowKind, cx: anytype, comptime has: anytype) ?*const OpenWindow {
                var i = shown.windows.len;
                while (i > 0) {
                    i -= 1;
                    const w = &shown.windows[i];
                    if (kind) |k| if (w.kind != k) continue;
                    if (has(w, cx)) return w;
                }
                return null;
            }

            fn offers(w: *const OpenWindow, action: M.Action) bool {
                return contains(w.actions, action);
            }

            fn opens(w: *const OpenWindow, form: M.Form) bool {
                if (w.closing) return false;
                for (w.stack) |*v| if (M.formOf(v.view) == form) return true;
                return false;
            }

            /// Sends the action of a step where it is offered; else why not.
            fn scriptSend(s: *Session, x: Send) Err!?[]const u8 {
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const shown = s.last orelse return "nothing is shown yet";
                const w: ?*const OpenWindow = newest(shown, x.window, x.action, offers) orelse
                    if (x.window == null and contains(shown.app_actions, x.action))
                        null
                    else
                        return try a.print("{t} is not offered", .{x.action});
                const payload = x.payload orelse sim.payloadOf(x.action, defOf(w, x.action).?, w) catch |e| switch (e) {
                    error.NoValue => return "the world has no value for its payload now",
                    else => |other| return other,
                };
                if (!try sim.send(if (w) |open| Simulator.atOf(shown, open) else null, x.action, payload))
                    return try a.print("{t} is not offered", .{x.action});
                return null;
            }

            /// Edits the form of a step where a window has it open; else why not.
            fn scriptEdit(s: *Session, x: Edit) Err!?[]const u8 {
                if (comptime !has_forms) unreachable;
                const a = s.sim.scratch.allocator();
                const form = std.meta.activeTag(x.fields);
                const shown = s.last orelse return "nothing is shown yet";
                const w = newest(shown, x.window, form, opens) orelse
                    return try a.print("no view has {t} open", .{form});
                if (!try s.sim.edit(Simulator.atOf(shown, w), x.fields))
                    return try a.print("{t} takes no edit", .{form});
                return null;
            }

            /// Fills the form of a step with values of the simulator's maker, where a window has it
            /// open; else why not.
            fn scriptFill(s: *Session, x: Fill) Err!?[]const u8 {
                if (comptime !has_forms) unreachable;
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const shown = s.last orelse return "nothing is shown yet";
                const w = newest(shown, x.window, x.form, opens) orelse
                    return try a.print("no view has {t} open", .{x.form});
                switch (x.form) {
                    inline else => |form| {
                        if (@FieldType(M.Fields, @tagName(form)) == void) return "the form has no fields";
                        const fields = switch (try sim.formFields(form, w, null)) {
                            .fields => |fields| fields,
                            .missing => |name| return try a.print("the world has no value for {s} now", .{name}),
                        };
                        const all = @unionInit(M.Fields, @tagName(form), fields);
                        if (!try sim.edit(Simulator.atOf(shown, w), all))
                            return try a.print("{t} takes no edit", .{form});
                        return null;
                    },
                }
            }

            /// Ends the effect of a step that a call asked for, which the session holds as the
            /// shell, as the step says; else why not.
            fn scriptEffect(s: *Session, x: Ending) Err!?[]const u8 {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const index = for (sim.held.items, 0..) |h, i| {
                    if (h.shell and h.request.waitsFor().? == x.effect and sim.inFlight(h.request.call.id)) break i;
                } else return try a.print("no call asked for {t}", .{x.effect});
                switch (x.end) {
                    .result, .aim => {
                        const aim: ?u16 = if (x.end == .aim) x.end.aim else null;
                        if (aim) |n| if (n >= max_aims or sim.world.aims[@backingInt(x.effect)] &
                            (@as(u16, 1) << @intCast(n)) == 0)
                            return try a.print("the world names no case {d} of its Aim for {t}", .{ n, x.effect });
                        const h = sim.held.orderedRemove(index);
                        defer sim.freeHeld(h);
                        const key: Key = .{ .id = h.request.call.id, .step = h.request.step };
                        const gave = try s.runAsShellAimed(h.request, s.stopped.contains(key), aim);
                        if (aim) |n| if (gave.ended_as != n) return s.stepFailed(
                            try a.print("the world ended it as {s}", .{
                                if (gave.ended_as) |as| try a.print("case {d}", .{as}) else "no case of its Aim",
                            }),
                        );
                        return null;
                    },
                    .fail => |err| {
                        if (!Simulator.failsWith(err))
                            return try a.print("no executor ends an effect with {t}", .{err});
                        if (!try sim.fail(index, err, sim.leftSeed()))
                            return try a.print("the world can't fail it with {t} now", .{err});
                        return null;
                    },
                }
            }

            /// Finds the effect of a step that holds it, which a call asked for and the session
            /// holds as the shell: it stays held, past the script; else why not.
            fn scriptHold(s: *Session, effect: M.Effect) Err!?[]const u8 {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                for (sim.held.items) |h| {
                    if (h.shell and h.request.waitsFor().? == effect and sim.inFlight(h.request.call.id)) return null;
                }
                return try sim.scratch.allocator().print("no call asked for {t}", .{effect});
            }

            /// Does a call wait for an effect an executor of the host's runs, or ran, or returns
            /// the failure the session decided for: its outcome leads to an event for sure.
            fn executorAnswers(s: *Session, calls: []const Rt.InTurn) bool {
                if (comptime !has_effects) return false;
                const sim = s.sim;
                for (calls) |c| {
                    const r = c.request;
                    const effect = r.waitsFor() orelse continue;
                    if (sim.rt.awaits(r.call.id) and !s.shells[@backingInt(effect)]) return true;
                }
                return false;
            }

            /// The session comes to choose its next message with `sent` chosen. The first time it
            /// comes to this place, an exploration is told where the session is (`Explorer.cameTo`),
            /// and where a turn names the place and the budget is not sent, the session's
            /// generator, its features and the scheduler's generator become the turn's seed's;
            /// elsewhere it draws its next set of features where it chose as many messages with
            /// the last as `Swarm.messages` says.
            fn arrive(s: *Session) Err!void {
                if (s.arrived > s.sent) return;
                // The session comes to each place once, in order, and takes each turn at its
                // place, before its budget is sent.
                Always.at(.each_place_once_in_order, s.arrived == s.sent);
                Always.at(
                    .each_turn_at_its_place,
                    s.turned == s.turns.len or s.turns[s.turned].at >= s.sent or s.sent >= s.budget,
                );
                const sim = s.sim;
                if (sim.explorer) |ex| {
                    // A round comes to each place of its prefix by the course of the session
                    // that kept the prefix, or the app core or the world draws from elsewhere.
                    if (try ex.cameTo(sim.rt, s.course())) |parted| {
                        const a = sim.scratch.allocator();
                        const after = if (parted.at == 0)
                            "before its first message"
                        else
                            try a.print("after the same course up to the place of {d}", .{parted.at - 1});
                        return sim.violate(
                            "round {d} goes on from the place of {d} messages chosen of a session of round " ++
                                "{d}{s}, and comes to the place of {d} messages chosen by another course than " ++
                                "that session did, {s}: an app core or a world that draws from elsewhere than " ++
                                "its seed, or answers the same messages otherwise",
                            .{
                                ex.round,
                                parted.prefix.at,
                                parted.prefix.round,
                                if (parted.prefix.script != null) ", after its script" else "",
                                parted.at,
                                after,
                            },
                        );
                    }
                }
                s.arrived = s.sent + 1;
                s.counted();
                if (s.turned == s.turns.len or s.turns[s.turned].at != s.sent or s.sent >= s.budget) {
                    return s.drawAgain();
                }
                const seed = s.turns[s.turned].seed;
                sim.known = s.turns[s.turned].known;
                s.turned += 1;
                sim.prng = .init(seed);
                sim.features = .draw(seed, 0, sim.options.swarm);
                s.features_seed = seed;
                s.features_from = s.sent;
                if (comptime Scheduled.supported) if (s.scheduled) |on| {
                    var seeds: std.Random.SplitMix64 = .init(seed);
                    on.prng = .init(seeds.next());
                };
            }

            /// Where the session chose as many messages with its set of features as
            /// `Swarm.messages` says, and its budget is not sent, it draws the next set.
            fn drawAgain(s: *Session) void {
                const sim = s.sim;
                const every = sim.options.swarm.messages orelse return;
                const since = s.sent - s.features_from;
                if (since == 0 or since % every != 0 or s.sent >= s.budget) return;
                sim.features = .draw(s.features_seed, since / every, sim.options.swarm);
            }

            /// Tells an exploration the place of what the session reaches from now on: where it
            /// comes to choose with as many messages chosen as now, or, once it came there, with
            /// one more. The session of its turns with that many messages as its budget reaches
            /// it before it ends.
            fn counted(s: *Session) void {
                const ex = s.sim.explorer orelse return;
                const place = if (s.arrived > s.sent) s.sent + 1 else s.sent;
                ex.now = @intCast(place + 1);
            }

            /// The budget is sent: the session sends a quit of its own, and ends at `finished`.
            /// Where no action quits, it ends once the runtime holds no call: a question still open
            /// is dismissed first, as a person who is done dismisses it (`endQuestion`). Its own
            /// quit is `M.quit_action`: a machine whose only quit is a view's own action ends so
            /// too.
            fn budgetSent(s: *Session) Err!void {
                const sim = s.sim;
                _ = try s.answerHeld();
                if (s.quit_sent) return;
                switch (sim.rt.quitPhase()) {
                    .none => {},
                    // The question of the call a quit runs first is answered, as a person who is
                    // done answers it; withdrawn, the quit is sent again.
                    .deciding => {
                        _ = try s.endQuestion(.answer_quit);
                        return;
                    },
                    .waiting => return,
                }
                if (s.quitAction()) |action| return s.sendQuit(action);
                if (try s.endQuestion(.cancel)) return;
                if (!sim.rt.hasCalls()) s.finish();
            }

            /// There is nothing to send now. While a call runs, its end leads to the next event;
            /// with none, nothing comes, and the session quits, or ends where no action quits. A
            /// call that asks ends only with its question, which nothing else ends: the session
            /// dismisses it, though the features it chooses by leave out the action.
            fn idle(s: *Session) Err!void {
                const sim = s.sim;
                if (try s.answerHeld()) return;
                if (sim.rt.quitPhase() != .waiting) if (try s.endQuestion(.cancel)) return;
                if (sim.rt.quitPhase() != .none or sim.rt.hasCalls()) return;
                if (!s.quit_sent) if (s.quitAction()) |action| return s.sendQuit(action);
                s.finish();
            }

            /// How a session that is done ends a question still open (`endQuestion`).
            const Done = enum {
                /// By the action that cancels it.
                cancel,
                /// The question of the call a quit runs first: by the action that answers it,
                /// else by the one that cancels it, which withdraws the quit.
                answer_quit,
            };

            /// Ends a question still open as a person who is done does, by an action the last
            /// shown event offers in the view a call asks with: the view's own action, not the
            /// driver's `cancel(id)`, so the session goes where the person goes, the call's quiet
            /// route among it. The candidates come in the event's order of windows; one whose
            /// payload the world has no value for now is passed over for the next. The session
            /// ends the questions of several windows one at a time, an event apart. A window that
            /// closes, and a quit, offer no action: they end the question themselves, handing its
            /// call `Cancelled`. False where no candidate could be sent.
            fn endQuestion(s: *Session, how: Done) Err!bool {
                const last = s.last orelse return false;
                if (how == .answer_quit) for (last.windows) |*w| if (Simulator.quitAsksIn(last, w)) {
                    if (try s.sendEnding(w, .answer)) return true;
                };
                for (last.windows) |*w| if (try s.sendEnding(w, .cancel)) return true;
                return false;
            }

            /// Sends the first action of the window `w` that ends its question as `end` says,
            /// with a payload the world has a value for. False where there is none.
            fn sendEnding(s: *Session, w: *const OpenWindow, end: m.QuestionEnd) Err!bool {
                const a = s.sim.scratch.allocator();
                for (w.actions) |action| {
                    const def = defOf(w, action) orelse continue;
                    if (def.question != end) continue;
                    const payload = s.sim.payloadOf(action, def, w) catch |e| switch (e) {
                        error.NoValue => continue,
                        else => |other| return other,
                    };
                    const what = try a.print("send {t}, ending the question", .{action});
                    return s.queueSend(w, action, payload, what);
                }
                return false;
            }

            /// The action that quits (`M.quit_action`), where the last shown event offers it: in a
            /// window, or by the app.
            fn quitAction(s: *const Session) ?Simulator.Aimed {
                const quit = M.quit_action orelse return null;
                const last = s.last orelse return null;
                for (last.windows) |*w| if (contains(w.actions, quit)) return .{ .window = w, .action = quit };
                if (contains(last.app_actions, quit)) return .{ .window = null, .action = quit };
                return null;
            }

            fn sendQuit(s: *Session, quit: Simulator.Aimed) Err!void {
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const w = quit.window;
                const action = quit.action;
                const payload = sim.payloadOf(action, defOf(w, action).?, w) catch |e| switch (e) {
                    error.NoValue => return s.finish(),
                    else => |other| return other,
                };
                s.quit_sent = true;
                const at = s.own.items.len;
                _ = try s.queueSend(w, action, payload, try a.print("send {t}, the session's last", .{action}));
                if (s.own.items.len > at) s.own.items[at].quits = true;
            }

            /// Queues `action` with `payload` for the window `w`, at its revision, or for the app
            /// for null, which the runtime must take where it is offered: `what` says what was sent.
            fn queueSend(
                s: *Session,
                w: ?*const OpenWindow,
                action: M.Action,
                payload: M.Payload,
                what: []const u8,
            ) Err!bool {
                const a = s.sim.scratch.allocator();
                // An action of the app's is checked against no revision.
                return s.queue(.{ .send = .{
                    .window = if (w) |open| open.id else null,
                    .action = action,
                    .payload = payload,
                    .revision = if (w) |open| open.revision else null,
                } }, .{
                    .expect = .taken,
                    .says = try a.print("{t} was available in {s} but rejected", .{
                        action,
                        try Simulator.placeOf(a, w),
                    }),
                    .what = what,
                });
            }

            /// The runtime's recorder: each message it receives goes into the history, under the
            /// lock, which the core thread holds already in the event callback.
            fn heard(ptr: *anyopaque, input: Rt.Input) void {
                const s: *Session = @ptrCast(@alignCast(ptr));
                if (s.outer) |outer| outer.heard(outer.ptr, input);
                const holding = s.holding;
                if (!holding) s.lock();
                defer if (!holding) s.unlock();
                if (s.over) return;
                if (s.sent >= s.budget) s.after_budget += 1;
                s.sim.hear(input, s.last);
                s.record(.{ .message = .{ .input = input } }) catch s.stop("the simulator ran out of memory");
                s.heard_at = s.history.items.len - 1;
            }

            /// The runtime's recorder: what the message led to, a refusal the host drops among
            /// it. The session counts what the message reached, and holds a refusal to what it was
            /// last shown (`Simulator.ledHosted`).
            fn led(ptr: *anyopaque, what: Rt.Led) void {
                const s: *Session = @ptrCast(@alignCast(ptr));
                if (s.outer) |outer| outer.led(outer.ptr, what);
                const holding = s.holding;
                if (!holding) s.lock();
                defer if (!holding) s.unlock();
                if (s.over) return;
                // The message the runtime handled is the one it was heard last.
                if (s.heard_at) |i| {
                    const check: Log.Check = .of(what);
                    s.history.items[i].message.check = check;
                    if (s.keeper) |k| k.annotate(.check, .{ .entry = i, .check = check });
                    s.heard_at = null;
                }
                s.sim.ledHosted(what.event, what.started, s.last) catch |e| switch (e) {
                    error.Violation => s.stop(s.sim.problem),
                    error.OutOfMemory => s.stop("the simulator ran out of memory"),
                };
            }

            // ---- on the threads of the executors ----

            /// The executor of every effect: the world's `execute`, under the lock, or the
            /// failure the session decided for the effect.
            fn runJob(p: *anyopaque, job: *Host.Job) Outcome {
                const s: *Session = @ptrCast(@alignCast(p));
                s.lock();
                defer s.unlock();
                return s.runLocked(job) catch {
                    s.stop("the simulator ran out of memory");
                    return .{ .failure = .{ .name = .Internal, .cause = "the simulator ran out of memory" } };
                };
            }

            fn runLocked(s: *Session, job: *Host.Job) Allocator.Error!Outcome {
                if (comptime !has_effects) unreachable;
                if (s.over) return .{ .failure = .{ .name = .Internal, .cause = "the session ended" } };
                const gpa = s.sim.gpa;
                const key: Key = .{ .id = job.id, .step = job.step };
                try s.ran.put(gpa, key, {});
                if (s.decided.fetchRemove(key)) |decided| return .{ .failure = typed.clone(job.arena, decided.value) };
                // Told to stop as it began, or since: a replay hands the world the same.
                const told = job.isCancelled();
                const sim = s.sim;
                // The runtime told the session of the call as the message that asked for the
                // effect ended, before the host handed it to its executor (`ledHosted`).
                const caller: ?Caller = if (sim.tally.asked.get(key)) |asked| asked.caller else null;
                var aiming: Aiming = .{ .aim = if (caller) |c| sim.aimFor(c, job.effect, job.id, job.step) else null };
                const outcome = executeHosted(sim.world, job.arena, .{
                    .id = job.id,
                    .step = job.step,
                    .effect = job.payload,
                    .subject = job.subject,
                    .told = told,
                }, &aiming);
                try s.record(.{ .execute = .{
                    .id = job.id,
                    .step = job.step,
                    .effect = job.payload,
                    .subject = job.subject,
                    .told_to_stop = told,
                    .aim = aiming.aim,
                    .outcome = outcome,
                } });
                sim.effectEnded(job.effect, outcome);
                if (caller) |c| sim.endedAs(c, aiming);
                return outcome;
            }

            /// An executor of the host's is told to stop: it goes on to the end.
            fn cancelJob(_: *anyopaque, _: *Host.Job) void {}

            const executor_vtable: Host.Executor.VTable = .{ .run = runJob, .cancel = cancelJob };
        };

        /// The world's `execute` of the effect `effect` at `step` of the call `id`, as an
        /// executor runs it: with the effect's request, the call's subject and whether it was
        /// told to stop, and the rest of the call blank, aimed as `aiming` says, where the world
        /// says how it ended. An error is the error `Internal`.
        fn executeHosted(world: World, arena: Allocator, x: Executed, aiming: *Aiming) Outcome {
            if (comptime !has_effects) unreachable;
            var call = typed.blank(Rt.OpCall);
            call.id = x.id;
            const request: Request = .{
                .call = call,
                .request = typed.blank(M.OpRequest),
                .cancellable = false,
                .subject = x.subject,
                .effect = x.effect,
                .step = x.step,
            };
            return world.vtable.execute(arena, world.ptr, &request, x.told, aiming) catch |e|
                .{ .failure = .{ .name = .Internal, .cause = @errorName(e) } };
        }

        /// The effect `effect` at `step` of the call `id`, with the call's subject, told to stop
        /// or not, as `executeHosted` runs it.
        const Executed = struct { id: u64, step: u32, effect: M.Request, subject: ?M.Subject, told: bool };

        /// What a hosted session holds of the answer to a message of its own, `ev`, where no
        /// other event came between: the answer `sent.expect` says.
        fn judge(sim: *Simulator, sent: Sent, ev: Event) Err!void {
            const reason = try whyRejected(sim.scratch.allocator(), ev);
            const refused = ev == .rejected;
            switch (sent.expect) {
                .taken => if (reason) |why| return sim.violate("{s}: {s}", .{ sent.says, why }),
                .started => if (refused) switch (ev.rejected.reason) {
                    // A task that can't start now doesn't.
                    .busy, .not_available, .already_running => {},
                    else => return sim.violate("{s}: {s}", .{ sent.says, reason.? }),
                },
                .busy => if (!refused or ev.rejected.reason != .busy)
                    return sim.violate("{s} was taken while a quit waited", .{sent.what}),
                .stale, .payload, .unavailable => {
                    const as_one = switch (sent.expect) {
                        .stale => refused and ev.rejected.reason == .stale,
                        .payload => refused and ev.rejected.reason == .wrong_payload,
                        else => refused or (ev == .shown and sent.submits),
                    };
                    if (!as_one) return sim.violate("a {t} message was not rejected as one", .{sent.expect});
                },
                .any => {},
            }
        }

        /// A random session through a host: a fresh core of `maker`, whose `make(a)` returns a
        /// core with its `runtime`, not started, its `world`, and `destroy()`, and a
        /// `Host` on `io` whose executor of an effect is the world's `execute`, on the host's
        /// threads; the runs of the sources are the shell's, and so is each effect by a coin of
        /// the seed (`Options.shell_chance`): the host has no executor of it and hands it to the
        /// session, which runs the world's `execute` for it on the core thread, at once or when
        /// it chooses, and reports its outcome, its progress and, for a step its call has left
        /// for another of the shell's, what is late. It chooses `budget` messages
        /// (`Simulator.pickOne`), among the actions of the last shown event, and `quit` once in
        /// `quit_weight` sends of an action where the view offers it, on the core thread in the
        /// event callback, where it reads the runtime and the app core, and queues each with the
        /// host. Now and then it fails an effect no executor ran yet in place of running it, and
        /// the executor of a call it cancels gives up. It ends at the
        /// `finished` that follows a quit, its own once the budget is sent, and needs no clock: one
        /// that does not finish within `Options.ending` messages after its budget ends as a
        /// violation that names the calls it holds. After each event it checks the generic invariants
        /// that hold in any order, those of a task that runs once more, which it reads from what
        /// the runtime tells its recorder and its probe, and the world's `check`, and the answer
        /// to a message of its own where no other event came between. Each hook of the world runs
        /// under one lock, one at a time. Returns the violation, with the history that
        /// `replayHosted` replays to it. On an `Io` of real threads the same seed may take another
        /// course; `simulateScheduled` runs the session on one where it takes the same.
        pub fn simulateHosted(gpa: Allocator, io: std.Io, maker: anytype, seed: u64, budget: usize) !?HostedViolation {
            return simulateHostedWith(gpa, io, maker, seed, budget, .{});
        }

        /// `simulateHosted`, with the simulator's options, as `courseScheduledWith` takes them. A
        /// `Swarm.messages` of 0 is refused with `error.SwarmMessagesZero`.
        pub fn simulateHostedWith(
            gpa: Allocator,
            io: std.Io,
            maker: anytype,
            seed: u64,
            budget: usize,
            options: Options,
        ) !?HostedViolation {
            var reached: PointSet = .{};
            return hostedOn(gpa, io, maker, seed, budget, options, &reached, null);
        }

        /// `simulateHostedWith`, and the session writes its history to a file in the directory
        /// of `keep` as it goes, `history-<seed>.jsonl`, a line as each entry is recorded: what
        /// an assertion that ends the process leaves, which `readKept` reads back in a later
        /// process and `replayHosted` replays. A session that keeps every invariant deletes it
        /// as it ends; the violation of one that does not names it (`HostedViolation.kept`). A
        /// file that can't be written is left out, and the session runs on. The points it reached
        /// are added to `reached`, as `simulateHostedCounting` adds them.
        pub fn simulateHostedKeeping(
            gpa: Allocator,
            io: std.Io,
            maker: anytype,
            seed: u64,
            budget: usize,
            options: Options,
            keep: Keep,
            reached: *PointSet,
        ) !?HostedViolation {
            return hostedOn(gpa, io, maker, seed, budget, options, reached, keep);
        }

        /// `simulateHosted`, and the points the session reached are added to `reached`: a view
        /// shown, a form valid and a reason an action is withheld for, as each event shows
        /// them; what the runtime's probe tells; an action, a task started, a notification and
        /// a report refused as late, where the runtime tells its recorder what the message led
        /// to; an effect asked for and how it ended, where its executor or the session as the
        /// shell runs it, or where the session decides its failure; and a change from outside
        /// that notified nothing, where the world made it. `replayHostedCounting` counts the
        /// same of the session's history.
        pub fn simulateHostedCounting(
            gpa: Allocator,
            io: std.Io,
            maker: anytype,
            seed: u64,
            budget: usize,
            reached: *PointSet,
        ) !?HostedViolation {
            return hostedOn(gpa, io, maker, seed, budget, .{}, reached, null);
        }

        /// A session through a host on the threads of `io`, with `options`, whose points are
        /// added to `reached`.
        fn hostedOn(
            gpa: Allocator,
            io: std.Io,
            maker: anytype,
            seed: u64,
            budget: usize,
            options: Options,
            reached: *PointSet,
            keep: ?Keep,
        ) !?HostedViolation {
            try refuseSwarm(options.swarm);
            var locked: Locked = .{ .parent = gpa, .io = io };
            const turns: []const Turn = &.{.{ .at = 0, .seed = seed }};
            var name: [64]u8 = undefined;
            const kept = std.fmt.bufPrint(&name, "history-{d}.jsonl", .{seed}) catch unreachable;
            const asked: Asked = .{ .turns = turns, .budget = budget, .options = options, .keep = keep, .kept = kept };
            const went = try sessionOn(gpa, locked.allocator(), io, null, null, maker, asked);
            reached.add(&went.reached);
            return went.violation(seed);
        }

        /// A session through a host as `simulateHosted` runs it, on a `Scheduled` it makes of
        /// the seed: every task of the host runs on the caller's thread, one at a time, in an
        /// order the seed gives, and the time is the scheduler's. The session gives the
        /// scheduler a turn at every event it is handed and around every hook of the world. The
        /// same seed takes the same course, so a violation is reproduced by its seed as well as
        /// by its history. A session in which no task can go on ends as the violation "every
        /// task waits", with each task and what it waits for. It finds no data race, as two tasks
        /// never run at once. Where `Scheduled.supported` is false it does not compile.
        pub fn simulateScheduled(gpa: Allocator, maker: anytype, seed: u64, budget: usize) !?HostedViolation {
            const course = try courseScheduled(gpa, maker, seed, budget);
            return course.violation();
        }

        /// A session on a scheduler, as it went (`courseScheduled`).
        pub const Course = struct {
            arena: ArenaAllocator,
            /// The seed of the session.
            seed: u64,
            /// The invariant that did not hold, or null.
            problem: ?[]const u8,
            /// The whole history of the session, also of one that kept every invariant.
            history: []const HistoryEntry,
            /// The points the session reached (`simulateHostedCounting`).
            reached: PointSet,
            /// How many tasks the scheduler started: the session's own, the host's core thread and
            /// one for each effect an executor was started for.
            tasks: u32,
            /// How many times the scheduler changed from one task to another.
            switches: u64,
            /// A hash of the tasks the scheduler changed to, in order.
            order: u64,
            /// The file its history is kept in, where it ended at a violation and kept one.
            kept: ?[]const u8 = null,

            pub fn deinit(c: Course) void {
                c.arena.deinit();
            }

            /// The violation of the course, if it has one. It takes the course's memory: either
            /// the violation is freed, or nothing is left to free.
            pub fn violation(c: Course) ?HostedViolation {
                const problem = c.problem orelse {
                    c.arena.deinit();
                    return null;
                };
                return .{ .arena = c.arena, .seed = c.seed, .problem = problem, .history = c.history, .kept = c.kept };
            }

            /// Did the two sessions take the same course? The same history, entry by entry, with
            /// the same end, the same points, and the same tasks in the same order.
            pub fn eql(a: *const Course, b: *const Course) bool {
                const same_end = if (a.problem) |problem|
                    b.problem != null and std.mem.eql(u8, problem, b.problem.?)
                else
                    b.problem == null;
                return same_end and a.tasks == b.tasks and a.switches == b.switches and a.order == b.order and
                    a.reached.eql(&b.reached) and typed.eql(a.history, b.history);
            }
        };

        /// `simulateScheduled`, with the whole course of the session in place of its violation:
        /// what two runs of one seed are compared by.
        pub fn courseScheduled(gpa: Allocator, maker: anytype, seed: u64, budget: usize) !Course {
            return courseScheduledWith(gpa, maker, seed, budget, .{});
        }

        /// `courseScheduled`, with the simulator's options: how likely an effect stays in
        /// flight, and the features the session leaves out. A `Swarm.messages` of 0 is refused
        /// with `error.SwarmMessagesZero`.
        pub fn courseScheduledWith(gpa: Allocator, maker: anytype, seed: u64, budget: usize, options: Options) !Course {
            const turns: []const Turn = &.{.{ .at = 0, .seed = seed }};
            return courseOn(gpa, maker, .{ .turns = turns, .budget = budget, .options = options });
        }

        /// A session on a scheduler, as `courseScheduledWith` runs one, whose generators turn at
        /// each of `turns` (`Turn`): `turns[0]` is at 0 and holds the seed the session starts
        /// with, and each other is at a place later than the one before. Up to where it comes to
        /// choose with as many messages chosen as a turn names, the session takes the course of
        /// the session of the turns before it, and the same turns take the same course. A round
        /// of `exploreScheduled` is such a session, and its violation names the call that runs it
        /// again. Turns that break these rules, and a `Swarm.messages` of 0, are refused with an
        /// `InputError` before the session starts.
        pub fn courseTurns(
            gpa: Allocator,
            maker: anytype,
            turns: []const Turn,
            budget: usize,
            options: Options,
        ) !Course {
            return courseOn(gpa, maker, .{ .turns = turns, .budget = budget, .options = options });
        }

        /// A session on a scheduler that takes the steps of `script` first, on its seed, and then
        /// chooses `budget` messages as a session of that seed does, and a quit of its own
        /// (`Script`). A step that can't be taken ends it as a violation that names the step and
        /// what was shown. The same script takes the same course.
        pub fn courseScript(
            gpa: Allocator,
            maker: anytype,
            script: *const Script,
            budget: usize,
            options: Options,
        ) !Course {
            const turns: []const Turn = &.{.{ .at = 0, .seed = script.seed }};
            return courseScriptTurns(gpa, maker, script, turns, budget, options);
        }

        /// `courseScript` of the session of `turns` (`courseTurns`) after the script, whose first
        /// turn holds the script's seed: the places of the turns are counted from the script's end,
        /// as a round of an exploration that goes on from it counts them, and its violation names
        /// the call that runs it again. A first turn of another seed than the script's is refused
        /// with `error.ScriptSeedDiffers`, and the turns as `courseTurns` refuses them.
        pub fn courseScriptTurns(
            gpa: Allocator,
            maker: anytype,
            script: *const Script,
            turns: []const Turn,
            budget: usize,
            options: Options,
        ) !Course {
            return courseOn(gpa, maker, .{
                .turns = turns,
                .budget = budget,
                .options = options,
                .script = script,
                .script_index = scriptIndex(@TypeOf(maker.*), script),
            });
        }

        /// The scripts the maker of the type `Maker` declares: `pub const scripts = [_]Script{ …
        /// }`, none where it declares none.
        fn scriptsOf(comptime Maker: type) []const Script {
            if (comptime !@hasDecl(Maker, "scripts")) return &.{};
            return &Maker.scripts;
        }

        /// The place of `script` in the maker's `scripts`, null where it is none of them.
        fn scriptIndex(comptime Maker: type, script: *const Script) ?u32 {
            for (scriptsOf(Maker), 0..) |*each, i| if (each == script) return @intCast(i);
            return null;
        }

        /// What a session through a host is asked: its turns, the first of which holds its seed,
        /// how many messages it chooses before a quit of its own, the simulator's options, and,
        /// in a round of an exploration, the explorer it tells what it reaches and the round,
        /// which names it where it ends the process.
        const Asked = struct {
            turns: []const Turn,
            budget: usize,
            options: Options,
            explorer: ?*Explorer = null,
            round: ?Named.Round = null,
            /// The script the session takes first, whose seed is that of the first turn, and its
            /// place in the maker's `scripts`, where it has one.
            script: ?*const Script = null,
            script_index: ?u32 = null,
            /// Where the session writes its history as it goes, and the name of its file.
            keep: ?Keep = null,
            kept: []const u8 = "",

            fn seed(asked: *const Asked) u64 {
                return asked.turns[0].seed;
            }
        };

        /// Refuses what no session can be asked: the first turn holds the seed the session
        /// starts with and is at 0; the second may be at 0 too, where the session comes to choose
        /// its first message, and each other is later than the one before; a script's seed is
        /// that of the first turn; and the swarm is one `refuseSwarm` lets through.
        fn refuseAsked(asked: *const Asked) InputError!void {
            if (asked.turns.len == 0) return error.NoTurns;
            if (asked.turns[0].at != 0) return error.FirstTurnNotAtZero;
            for (asked.turns[1..], asked.turns[0 .. asked.turns.len - 1], 1..) |t, before, i| {
                if (t.at <= before.at and i != 1) return error.TurnsOutOfOrder;
            }
            if (asked.script) |script| if (script.seed != asked.seed()) return error.ScriptSeedDiffers;
            try refuseSwarm(asked.options.swarm);
        }

        /// Refuses a swarm whose features are drawn again after no message.
        fn refuseSwarm(swarm: Swarm) InputError!void {
            if (swarm.messages == 0) return error.SwarmMessagesZero;
        }

        /// The session `asked` names on a scheduler made of its seed, once `refuseAsked` let it
        /// through.
        fn courseOn(gpa: Allocator, maker: anytype, asked: Asked) !Course {
            try refuseAsked(&asked);
            const seed = asked.seed();
            // The scheduler draws from a generator of its own, seeded apart from the simulator's.
            var seeds: std.Random.SplitMix64 = .init(seed);
            const scheduled = try Scheduled.create(gpa, seeds.next(), .{});
            defer scheduled.destroy();
            var owned: Owned = .{ .parent = gpa };
            defer owned.deinit();
            const io = scheduled.io();
            // The session is a task of its own, so that the caller's is the one that hears where
            // every task waits, wherever the session's waits then.
            var reached: Underway = .{};
            const a = owned.allocator();
            const Maker = @TypeOf(maker);
            const Result = @TypeOf(sessionOn(gpa, a, io, scheduled, &reached, maker, asked));
            const Root = struct {
                gpa: Allocator,
                a: Allocator,
                io: std.Io,
                scheduled: *Scheduled,
                reached: *Underway,
                maker: Maker,
                asked: Asked,
                went: Result = undefined,

                fn run(r: *@This()) void {
                    r.went = sessionOn(r.gpa, r.a, r.io, r.scheduled, r.reached, r.maker, r.asked);
                }
            };
            var root: Root = .{
                .gpa = gpa,
                .a = a,
                .io = io,
                .scheduled = scheduled,
                .reached = &reached,
                .maker = maker,
                .asked = asked,
            };
            var task = io.concurrent(Root.run, .{&root}) catch return error.OutOfMemory;
            scheduled.drain() catch {
                // No task runs on: what they hold is freed at once, their stacks with the scheduler.
                // The session, on its task's stack, leaves its place first.
                defer owned.freeAll();
                defer sessions.leave(reached.place);
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const history: []const HistoryEntry = if (reached.session) |session| session.history.items else &.{};
                const problem = try std.fmt.allocPrint(arena.allocator(), "{f}", .{scheduled.waits()});
                const kept = typed.clone(arena.allocator(), history);
                // The file of its history ends here, and stays.
                var file: ?[]const u8 = null;
                if (reached.session) |session| if (session.keeper) |k| {
                    if (k.opened()) file = try arena.allocator().dupe(u8, k.name());
                    k.close(problem);
                };
                return .{
                    .arena = arena,
                    .seed = seed,
                    .problem = problem,
                    .history = kept,
                    .reached = if (reached.session) |session| session.points() else .{},
                    .tasks = scheduled.started,
                    .switches = scheduled.switches,
                    .order = scheduled.course,
                    .kept = file,
                };
            };
            task.await(io);
            const went = try root.went;
            return .{
                .arena = went.arena,
                .seed = seed,
                .problem = went.problem,
                .history = went.history,
                .reached = went.reached,
                .tasks = scheduled.started,
                .switches = scheduled.switches,
                .order = scheduled.course,
                .kept = went.kept,
            };
        }

        /// What an exploration of sessions through a host found (`exploreScheduled`): the
        /// violation, if an invariant did not hold, named by its round, and the coverage up to
        /// it. Of several seeds, the violation is that of the first seed in the list that found
        /// one, and the coverage that of every seed, each up to where it ended.
        pub const ExploredScheduled = struct {
            violation: ?HostedViolation,
            coverage: Coverage,

            pub fn deinit(e: ExploredScheduled) void {
                if (e.violation) |v| v.deinit();
                e.coverage.deinit();
            }
        };

        /// Explores the machine with sessions through a host on a scheduler, from the places of
        /// sessions that reached something new. Each round is
        /// a session on a scheduler (`courseTurns`) with a fresh core, world and host: from
        /// nothing, of a seed of its own, or from a prefix chosen by weight (`Explorer.choosePrefix`):
        /// by the actions never sent at its end, and by how few rounds reached what it is kept
        /// for and how many messages it replays (`Explorer.power`), or, one round in eight, at
        /// random,
        /// a place of a session of earlier turns (`Prefix`), from which it turns to a seed
        /// of its own. It chooses `budget.messages` messages after its last turn, and a quit of
        /// its own. A point a session reached first is kept with the place where the session
        /// came to choose its next message with as many messages chosen as when it reached it,
        /// or with one more once it came there; so is the place where an action never sent in
        /// a view was first available there or in any view, and where a combination of values
        /// of an input of the conditions first held (`inputs`). From its last turn on a session
        /// prefers what no round did: an action never sent in its view, or one that leads to a
        /// case of a route no round took, an edit where an action never sent waits for a valid
        /// form, until a few edits left it invalid, an error an effect never ended with, which it
        /// fails an effect no executor ran yet with, or one of the shell's it holds, and a
        /// report late for a step whose effect none was late for, as the shell, for which it
        /// holds the effect its call asks for next where it is the shell's; the last turn of a
        /// round may aim at an effect none was late for, which its session plays the shell for
        /// (`Known.shells`). At an event where a call
        /// waits for an effect an executor runs, it
        /// chooses nothing as likely as an effect of the shell's is answered at once, and chooses
        /// at the event of its outcome. It keeps the round's features
        /// (`budget.swarm`) from its last turn on, drawn from its seed, and again where
        /// `Swarm.messages` says. Each script of the maker's `scripts` runs first, as a round that
        /// sends nothing after it, and the place of its end is a prefix whatever it is kept for,
        /// as rare as the rarest point its session reached (`Explorer.pin`). The first round
        /// after them starts from nothing, and so does one in `budget.starts`. `budget.rounds` bounds the rounds,
        /// and `budget.total_messages` the messages they choose, those they replay too: a round
        /// begins while fewer were chosen. The exploration ends before when every point is
        /// reached but those the maker
        /// names in its `never`, each of which is a violation where a session reaches it. A seed
        /// drives every choice of its exploration and of its sessions, so the same seeds and
        /// budget give the same rounds and the same result.
        ///
        /// A violation names its round and the turns of its session, which `courseTurns` runs
        /// again to the same violation, and holds the session's history, which `replayHosted`
        /// replays to it and `shrinkHosted` makes shorter. A seed of `seeds` runs on a thread of
        /// `io` of its own, each with its own schedulers, cores and worlds, and a list of one on
        /// the caller's thread. Where `Scheduled.supported` is false
        /// it does not compile. An empty `seeds`, a `budget.swarm.messages` of 0 and a
        /// `budget.replay_every` of 0 are refused with an `InputError` before any round runs.
        pub fn exploreScheduled(
            gpa: Allocator,
            io: std.Io,
            maker: anytype,
            seeds: []const u64,
            budget: Budget,
        ) !ExploredScheduled {
            comptime {
                const info = @typeInfo(@TypeOf(maker));
                if (info != .pointer or !info.pointer.attrs.@"const") @compileError("exploreScheduled takes its " ++
                    "maker as a *const, which each seed's thread makes its cores of, not a " ++
                    @typeName(@TypeOf(maker)));
            }
            if (seeds.len == 0) return error.NoSeeds;
            try refuseSwarm(budget.swarm);
            if (budget.replay_every == 0) return error.ReplayEveryZero;
            if (seeds.len == 1) return exploreScheduledSeed(gpa, maker, seeds[0], budget);

            var locked: Locked = .{ .parent = gpa, .io = io };
            const shared = locked.allocator();
            const Ended = @TypeOf(exploreScheduledSeed(shared, maker, 0, budget));
            const futures = try gpa.alloc(std.Io.Future(Ended), seeds.len);
            defer gpa.free(futures);
            const ended = try gpa.alloc(Ended, seeds.len);
            defer gpa.free(ended);
            const Seed = struct {
                fn run(a: Allocator, mk: @TypeOf(maker), seed: u64, b: Budget) Ended {
                    return exploreScheduledSeed(a, mk, seed, b);
                }
            };
            var started: usize = 0;
            const spawned = for (seeds, futures) |seed, *future| {
                future.* = io.concurrent(Seed.run, .{ shared, maker, seed, budget }) catch |e| break e;
                started += 1;
            } else {};
            for (futures[0..started], ended[0..started]) |*future, *e| e.* = future.await(io);
            defer for (ended[0..started]) |e| if (e) |each| each.deinit() else |_| {};
            try spawned;
            const explored = try gpa.alloc(ExploredScheduled, seeds.len);
            defer gpa.free(explored);
            for (ended, explored) |e, *each| each.* = try e;

            var found: ?HostedViolation = null;
            errdefer if (found) |v| v.deinit();
            for (explored) |each| if (each.violation) |v| {
                found = try v.copy(gpa);
                break;
            };
            const never = comptime namedBy(@TypeOf(maker.*));
            return .{ .violation = found, .coverage = try merge(gpa, explored, never) };
        }

        /// The exploration of one seed through a host, on the thread that calls it.
        fn exploreScheduledSeed(gpa: Allocator, maker: anytype, seed: u64, budget: Budget) !ExploredScheduled {
            const never = comptime namedBy(@TypeOf(maker.*));
            var ex: Explorer = try .init(gpa, never, seed, budget.messages);
            defer ex.deinit();
            var prng: std.Random.DefaultPrng = .init(seed);
            const r = prng.random();
            var turns: std.ArrayList(Turn) = .empty;
            defer turns.deinit(gpa);
            var rounds: usize = 0;
            var violation: ?HostedViolation = null;
            errdefer if (violation) |v| v.deinit();
            const total = budget.total_messages orelse std.math.maxInt(usize);
            const scripts = comptime scriptsOf(@TypeOf(maker.*));
            ex.scripts = scripts;
            const kept = try std.fmt.allocPrint(gpa, "history-round-of-{d}.jsonl", .{seed});
            defer gpa.free(kept);
            // Each script runs first, as a round of its own that sends nothing after it: its end
            // is a place the rounds go on from (`Explorer.pin`).
            var scripted: usize = 0;
            while (scripted < scripts.len or
                (rounds < budget.rounds and ex.ran < total and ex.count() + ex.named < points.len))
            {
                rounds += 1;
                const options: Options = .{
                    .swarm = budget.swarm,
                    .replay_log = if (budget.replay_every) |every| rounds % every == 0 else false,
                };
                const script: ?u32 = if (scripted < scripts.len) @intCast(scripted) else null;
                const after = rounds - scripted;
                const from_nothing = budget.starts != 0 and (after - 1) % budget.starts == 0;
                const chosen = if (script != null or after == 1 or from_nothing) null else try ex.choosePrefix(r);
                ex.begin();
                ex.round = rounds;
                ex.following = chosen;
                turns.clearRetainingCapacity();
                if (script) |i| {
                    try turns.append(gpa, .{ .at = 0, .seed = scripts[i].seed });
                } else if (chosen) |i| {
                    const known = try ex.knownNow(&ex.entries.items[i]);
                    known.directed = budget.directed != 0 and after % budget.directed == 0;
                    const entry = &ex.entries.items[i];
                    try turns.appendSlice(gpa, entry.turns);
                    try turns.append(gpa, .{ .at = entry.at, .seed = r.int(u64), .known = known });
                } else {
                    const known = try ex.knownNow(null);
                    known.directed = budget.directed != 0 and after % budget.directed == 0;
                    try turns.append(gpa, .{ .at = 0, .seed = r.int(u64), .known = known });
                }
                const takes: ?u32 = script orelse if (chosen) |i| ex.entries.items[i].script else null;
                ex.round_script = takes;
                const messages = if (script != null) 0 else turns.getLast().at + budget.messages;
                const course = try courseOn(gpa, maker, .{
                    .turns = turns.items,
                    .budget = messages,
                    .options = options,
                    .explorer = &ex,
                    .round = .{ .seed = seed, .budget = budget, .number = rounds },
                    .script = if (scripts.len == 0) null else if (takes) |i| &scripts[i] else null,
                    .script_index = takes,
                    .keep = budget.keep,
                    .kept = kept,
                });
                if (course.problem != null) {
                    var found = course.violation().?;
                    errdefer found.deinit();
                    found.round = .{
                        .seed = seed,
                        .number = rounds,
                        .turns = typed.clone(found.arena.allocator(), turns.items),
                        .messages = messages,
                        .options = options,
                        .script = takes,
                    };
                    violation = found;
                    break;
                }
                defer course.deinit();
                // The session came to the place of each number of messages chosen, up to all, after
                // the messages of its script.
                const ran = ex.ends.items.len -| 1;
                const before = ex.scriptMessages(takes);
                ex.ran += ran + before;
                ex.replayed += @min(ran, turns.getLast().at) + if (script == null) before else 0;
                if (chosen) |i| ex.learnAfter(i);
                try ex.keep(turns.items, chosen);
                if (script) |i| {
                    try ex.pin(turns.items, i, &course.reached);
                    scripted += 1;
                }
            }
            return .{ .violation = violation, .coverage = try ex.coverage(seed, rounds) };
        }

        /// What a session through a host left, in `arena`: the invariant that did not hold, if
        /// one, its history, which is empty where it kept them all on real threads, and the
        /// points it reached.
        const Went = struct {
            arena: ArenaAllocator,
            problem: ?[]const u8,
            history: []const HistoryEntry,
            reached: PointSet,
            /// The file the history is kept in, where the session ended at a violation.
            kept: ?[]const u8 = null,

            fn of(gpa: Allocator, session: *const Session) Allocator.Error!Went {
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const a = arena.allocator();
                const problem = if (session.problem) |problem| try a.dupe(u8, problem) else null;
                const whole = problem != null or (session.scheduled != null and session.keeps_history);
                const history: []const HistoryEntry = if (whole) typed.clone(a, session.history.items) else &.{};
                const kept = if (problem == null) null else if (session.keeper) |k|
                    (if (k.opened()) try a.dupe(u8, k.name()) else null)
                else
                    null;
                return .{
                    .arena = arena,
                    .problem = problem,
                    .history = history,
                    .reached = session.points(),
                    .kept = kept,
                };
            }

            fn violation(w: Went, seed: u64) ?HostedViolation {
                const problem = w.problem orelse {
                    w.arena.deinit();
                    return null;
                };
                return .{ .arena = w.arena, .seed = seed, .problem = problem, .history = w.history, .kept = w.kept };
            }
        };

        /// The session of a scheduler, for the task that waits for it: what it reads the history
        /// from where every task waits, and the place the session is named from as the process
        /// ends, which it leaves then: the session's own task never ends to leave it.
        const Underway = struct {
            session: ?*const Session = null,
            place: sessions.Place = null,
        };

        /// A session through a host on `io`, with `a` for all it allocates and `gpa` for what it
        /// returns. `scheduled` is the scheduler `io` is of, where it is one.
        fn sessionOn(
            gpa: Allocator,
            a: Allocator,
            io: std.Io,
            scheduled: ?*Scheduled,
            reached: ?*Underway,
            maker: anytype,
            asked: Asked,
        ) !Went {
            const seed = asked.seed();
            const budget = asked.budget;
            const options = asked.options;
            const core = try maker.make(a);
            defer core.destroy();
            var turned: Turned = undefined;
            var world = core.world;
            if (comptime Scheduled.supported) if (scheduled) |on| {
                turned = .{ .inner = core.world, .scheduled = on };
                world = turned.world();
            };
            var sim: Simulator = .init(a, core.runtime, world, seed, options);
            defer sim.deinit();
            // A point the maker names as one no round can reach is a violation where it is reached.
            sim.never = comptime namedBy(@TypeOf(maker.*));
            var session: Session = .init(&sim, io, budget, core.world.ptr);
            defer session.deinit();
            // Which effects are the shell's is drawn from a generator of its own, so the
            // session's other choices are those of a session whose executors run every effect.
            var whose: std.Random.DefaultPrng = .init(seed ^ 0x5348_454c_4c00_0000);
            for (&session.shells) |*shell| shell.* = whose.random().float(f64) < options.shell_chance;
            // In an exploration, a turn may aim at a report late for an effect none was late for
            // yet: the session plays the shell for that effect from its start, as a host's routes
            // are made once. A call of the session asks for none of them before the turn's place
            // (`Explorer.knownNow`), so up to there the session takes the course of the turns
            // before.
            for (asked.turns) |turn| if (turn.known) |known| {
                for (&session.shells, 0..) |*shell, e| shell.* = shell.* or known.shells.isSet(e);
            };
            // A script's session plays the shell for each effect a step of it ends or holds.
            if (asked.script) |script| {
                session.script = script;
                session.script_index = asked.script_index;
                if (comptime has_effects) for (script.steps) |step| switch (step) {
                    .effect => |x| session.shells[@backingInt(x.effect)] = true,
                    .hold => |effect| session.shells[@backingInt(effect)] = true,
                    else => {},
                };
            }
            session.turns = asked.turns[1..];
            sim.known = asked.turns[0].known;
            session.scheduled = scheduled;
            if (asked.explorer) |ex| {
                sim.explorer = ex;
                session.keeps_history = false;
                session.counted();
            }
            if (reached) |r| r.session = &session;
            defer if (reached) |r| {
                r.session = null;
                r.place = null;
            };
            sim.session = &session;
            sim.listen();
            // The session's log, which it is replayed through once it ended, and the recorder the
            // core had: the runtime tells both what the session tells it.
            var logged: Logged = .init(a, core.runtime.recorder);
            defer logged.deinit();
            if (options.replay_log) core.runtime.recorder = logged.recorder();
            // What the runtime tells the session, the session tells the recorder the core had.
            session.outer = core.runtime.recorder;
            core.runtime.recorder = .{ .ptr = &session, .heard = Session.heard, .led = Session.led };
            var named: Named = .{
                .seed = seed,
                .kind = if (scheduled == null) .{ .threads = .{ .budget = budget } } else .{ .scheduled = .{
                    .budget = budget,
                    .options = options,
                    .turns = asked.turns,
                    .round = asked.round,
                    .script = asked.script,
                    .script_index = asked.script_index,
                } },
                .sim = &sim,
                .hosted = &session,
            };
            // The file of its history, written as it goes: what an assertion leaves.
            if (asked.keep) |keep| {
                session.keeper = try Keeper.create(a, keep, asked.kept, .{
                    .machine = M.digest,
                    .build = keep.build,
                    .seed = seed,
                    .budget = budget,
                    .options = options,
                    .turns = asked.turns,
                    .threads = scheduled == null,
                    .script = asked.script_index,
                    .round = if (asked.round) |r| .{ .seed = r.seed, .number = r.number } else null,
                });
                if (session.keeper.?.opened()) named.kept = asked.kept;
            }
            // Ends the file where the session ends: it stays where the session ended at a violation.
            defer if (session.keeper) |k| {
                k.close(session.problem);
                a.destroy(k);
            };
            named.enter();
            defer named.leave();
            if (reached) |r| r.place = named.place;

            const world_seed = sim.random().int(u64);
            try session.record(.{ .start = .{ .seed = seed, .world = world_seed } });
            sim.world.vtable.begin(sim.world.ptr, world_seed) catch |e| {
                switch (sim.hookFailed("begin", e)) {
                    error.Violation => session.stop(sim.problem),
                    error.OutOfMemory => return error.OutOfMemory,
                }
                return Went.of(gpa, &session);
            };

            // An effect the session plays the shell for has no executor: the host hands it over.
            var routes: [effect_count]Host.Route = undefined;
            var routed: usize = 0;
            for (session.shells, 0..) |shell, i| {
                if (shell) continue;
                routes[routed] = .{
                    .effect = @fromBackingInt(@intCast(i)),
                    .executor = .{ .ptr = &session, .vtable = &Session.executor_vtable },
                };
                routed += 1;
            }
            const host = try Host.create(a, io, core.runtime, .{
                .routes = routes[0..routed],
                .ctx = &session,
                .onEvent = Session.onEvent,
                .onEffect = Session.onEffect,
                .onEffectStop = Session.onEffectStop,
                .onRun = Session.onRun,
            });
            session.host = host;
            _ = host.start();
            session.ended.waitUncancelable(io);
            host.destroy();
            if (options.replay_log and session.problem == null) {
                if (try logged.replay(a, session.arena.allocator(), maker)) |problem| session.problem = problem;
            }
            return Went.of(gpa, &session);
        }

        const Log = message_log.MessageLog(M);

        /// The message log of a session, in memory: what a session that kept every invariant is
        /// replayed through (`Options.replay_log`). Its recorder writes each message the runtime
        /// receives, and tells the recorder the core had.
        const Logged = struct {
            out: std.Io.Writer.Allocating,
            log: Log,
            outer: ?Rt.Recorder,

            fn init(a: Allocator, outer: ?Rt.Recorder) Logged {
                return .{ .out = .init(a), .log = undefined, .outer = outer };
            }

            fn deinit(l: *Logged) void {
                l.out.deinit();
            }

            /// The recorder of the runtime. `l` stays where it is while the runtime records.
            fn recorder(l: *Logged) Rt.Recorder {
                l.log = .messagesOnly(&l.out.writer);
                return .{ .ptr = l, .heard = heard, .led = led };
            }

            fn heard(ptr: *anyopaque, input: Rt.Input) void {
                const l: *Logged = @ptrCast(@alignCast(ptr));
                if (l.outer) |outer| outer.heard(outer.ptr, input);
                const log = l.log.recorder();
                log.heard(log.ptr, input);
            }

            fn led(ptr: *anyopaque, to: Rt.Led) void {
                const l: *Logged = @ptrCast(@alignCast(ptr));
                if (l.outer) |outer| outer.led(outer.ptr, to);
                const log = l.log.recorder();
                log.led(log.ptr, to);
            }

            /// Replays the log on a fresh core of `maker`, made with `a`, which runs no effect
            /// and no source: the log holds how each effect ended and what each run posted. Null
            /// where every check agrees; else the problem, in `out`: the first message whose
            /// check differs, with its place and its line, or a line that reads as no message.
            fn replay(l: *Logged, a: Allocator, out: Allocator, maker: anytype) Error!?[]const u8 {
                if (l.log.failed) return error.OutOfMemory;
                const text = l.out.written();
                const core = try maker.make(a);
                defer core.destroy();
                core.runtime.recorder = null;
                var reader: Log.Reader = .initMessages(a, text);
                defer reader.deinit();
                var again = reader.replaying(core.runtime) catch unreachable;
                while (true) {
                    const from = reader.at;
                    const replayed = again.next() catch |e| {
                        const end = std.mem.indexOfScalarPos(u8, text, from, '\n') orelse text.len;
                        return try std.fmt.allocPrint(out, "replayed through its message log, message {d} reads " ++
                            "as none ({t}): {s}", .{ reader.index + 1, e, text[from..end] });
                    } orelse return null;
                    const part = replayed.differs orelse continue;
                    return try std.fmt.allocPrint(out, "replayed through its message log on a fresh core, " ++
                        "message {d} of the session led otherwise, in its {t}: {s}", .{
                        replayed.index + 1,
                        part,
                        replayed.text,
                    });
                }
            }
        };

        /// The world of a session on a scheduler: each hook of `inner`, with a turn of the
        /// scheduler's before it and after.
        const Turned = struct {
            inner: World,
            scheduled: *Scheduled,

            fn world(t: *Turned) World {
                return .{
                    .ptr = t,
                    .vtable = &vtable,
                    .leaves = t.inner.leaves,
                    .takes_calls = t.inner.takes_calls,
                    .ends_with_data = t.inner.ends_with_data,
                    .aims = t.inner.aims,
                    .changes = t.inner.changes,
                    .measures = t.inner.measures,
                    .growth = t.inner.growth,
                };
            }

            /// Every hook of `World.VTable`, each forwarded to `inner` (`Forward`).
            const vtable: World.VTable = blk: {
                const info = @typeInfo(World.VTable).@"struct";
                var out: World.VTable = undefined;
                for (info.field_names) |name| @field(out, name) = Forward(name).hook;
                const done = out;
                break :blk done;
            };

            /// The hook `name` of `World.VTable`, which gives the scheduler a turn, runs the hook of
            /// `inner` with its world in place of the `*anyopaque` it is handed, and gives the
            /// scheduler a turn again. `checkStep` takes no turn: it reads and chooses nothing, so
            /// a world that declares it takes the course of one that does not.
            fn Forward(comptime name: []const u8) type {
                const turns = comptime !std.mem.eql(u8, name, "check_step");
                const Hook = @typeInfo(@FieldType(World.VTable, name)).pointer.child;
                const info = @typeInfo(Hook).@"fn";
                const Out = info.return_type.?;
                const self = for (info.param_types, 0..) |T, i| {
                    if (T.? == *anyopaque) break i;
                } else @compileError("the hook " ++ name ++ " takes no world");
                const P = struct {
                    fn of(comptime i: usize) type {
                        return info.param_types[i].?;
                    }
                };
                return struct {
                    fn forward(args: std.meta.ArgsTuple(Hook)) Out {
                        const t: *const Turned = @ptrCast(@alignCast(args[self]));
                        if (turns) t.scheduled.turn();
                        defer if (turns) t.scheduled.turn();
                        var inner = args;
                        inner[self] = t.inner.ptr;
                        return @call(.auto, @field(t.inner.vtable, name), inner);
                    }

                    const hook = switch (info.param_types.len) {
                        2 => struct {
                            fn f(a0: P.of(0), a1: P.of(1)) Out {
                                return forward(.{ a0, a1 });
                            }
                        }.f,
                        3 => struct {
                            fn f(a0: P.of(0), a1: P.of(1), a2: P.of(2)) Out {
                                return forward(.{ a0, a1, a2 });
                            }
                        }.f,
                        4 => struct {
                            fn f(a0: P.of(0), a1: P.of(1), a2: P.of(2), a3: P.of(3)) Out {
                                return forward(.{ a0, a1, a2, a3 });
                            }
                        }.f,
                        5 => struct {
                            fn f(a0: P.of(0), a1: P.of(1), a2: P.of(2), a3: P.of(3), a4: P.of(4)) Out {
                                return forward(.{ a0, a1, a2, a3, a4 });
                            }
                        }.f,
                        else => @compileError("no hook of the world takes " ++
                            std.fmt.comptimePrint("{d}", .{info.param_types.len}) ++ " parameters"),
                    };
                };
            }
        };

        // ---- a history kept in a file ----

        /// Where a session keeps its history as a file it writes as it goes: a directory, and the
        /// `Io` that writes to it, of real files, whatever `Io` the session runs on
        /// (`simulateHostedKeeping`, `Budget.keep`).
        pub const Keep = kept_file.Keep;

        /// The first line of a kept history: what ran.
        pub const Head = struct {
            /// The digest of the machine (`M.digest`): a history of another is refused.
            machine: u64,
            /// The build the session ran on, as its `Keep` named it; null where it named none. A
            /// history of another build replays as one of the same does.
            build: ?[]const u8 = null,
            /// The seed of the session: of its first turn.
            seed: u64,
            /// How many messages it chose before a quit of its own.
            budget: usize,
            options: Options,
            /// Its turns, each with what it knew where it prefers what was not reached: a round
            /// of an exploration runs again by them (`courseTurns`), without its exploration. A
            /// session of a seed alone has one.
            turns: []const Turn,
            /// It ran on real threads (`simulateHostedKeeping`); else on a scheduler.
            threads: bool = false,
            /// The script it took first, by its place in the maker's `scripts`, null for none.
            script: ?u32 = null,
            /// The round of an exploration it was: the exploration's seed and its number.
            round: ?struct { seed: u64, number: usize } = null,
        };

        /// How a kept session ended: at the invariant that did not hold, or at none.
        pub const KeptEnd = struct { problem: ?[]const u8 };

        /// What each line of a kept history holds, by the one member of its object: the head
        /// first, then an entry of the history as it is recorded, the answer the session's own
        /// message must lead to and the check of what a message led to, each of an entry by its
        /// place, and the end, where the session came to one.
        const Line = enum { head, entry, own, check, end };

        const OwnOf = struct { entry: usize, own: Own };
        const CheckOf = struct { entry: usize, check: Log.Check };

        /// The file a session writes its history to, a line of JSON as each entry is recorded
        /// and flushed with it, so that a process an assertion ends leaves every entry up to it.
        /// A write that fails leaves the rest out.
        const Keeper = struct {
            file: kept_file.File,

            fn create(a: Allocator, keep: Keep, file: []const u8, head: Head) Allocator.Error!*Keeper {
                const k = try a.create(Keeper);
                k.file.open(keep, file);
                k.write(.head, head);
                return k;
            }

            fn opened(k: *const Keeper) bool {
                return k.file.opened;
            }

            fn name(k: *const Keeper) []const u8 {
                return k.file.name;
            }

            fn write(k: *Keeper, comptime line: Line, value: anytype) void {
                const w = k.file.writer() orelse return;
                writeLine(w, line, value) catch k.file.failedWrite();
            }

            fn annotate(k: *Keeper, comptime line: Line, value: anytype) void {
                k.write(line, value);
            }

            /// Writes the end and closes the file; it stays where the session ended at
            /// `problem`, and is deleted where it ended at none.
            fn close(k: *Keeper, problem: ?[]const u8) void {
                if (k.file.closed) return;
                k.write(.end, KeptEnd{ .problem = problem });
                k.file.close(problem != null);
            }
        };

        /// `{"<line>":<value>}` and the newline, flushed.
        fn writeLine(w: *std.Io.Writer, comptime line: Line, value: anytype) std.Io.Writer.Error!void {
            try w.print("{{\"{t}\":", .{line});
            var jw: std.json.Stringify = .{ .writer = w };
            try message_log.writeValue(&jw, value);
            try w.writeAll("}\n");
            try w.flush();
        }

        /// Writes the history of `v` as a kept history is written, with the head `head` and the
        /// end at its problem: what `readKept` reads back, as of a session that wrote it.
        pub fn writeKept(w: *std.Io.Writer, head: Head, v: *const HostedViolation) std.Io.Writer.Error!void {
            try writeLine(w, .head, head);
            for (v.history) |entry| try writeLine(w, .entry, entry);
            try writeLine(w, .end, KeptEnd{ .problem = v.problem });
        }

        /// A history read back from its file (`readKept`).
        pub const Kept = struct {
            arena: ArenaAllocator,
            head: Head,
            /// Its entries, each with its session's answer and its check where the file holds
            /// them: `replayHosted` replays them.
            history: []const HistoryEntry,
            /// How it ended; null where the file ends before, as where an assertion ended the
            /// process: its last entry is then the one it ended in.
            ended: ?KeptEnd,
            /// The first entry, counted from 1, that holds a value of a type that declares
            /// `logged`, such as a `uim.Secret`, of which the file holds what a log holds: a
            /// message or the request of an effect. Null where none does.
            hides: ?usize = null,

            pub fn deinit(k: Kept) void {
                k.arena.deinit();
            }

            /// Replays the history as `replayHosted` does, on `build`, the build that replays, as
            /// a `Keep` names it. Where the replay takes another course than the history holds,
            /// its violation names the build the history was recorded on and the one that
            /// replays, so that a person knows whether a change between them or a fault led it
            /// otherwise. At or after the entry that `hides` names, it says too that an app core
            /// or a world that answered by more of the value than the file holds answered
            /// otherwise in the session, and that no replay from the file comes to the same
            /// answer, as the file never holds a secret.
            pub fn replay(k: *const Kept, gpa: Allocator, maker: anytype, build: ?[]const u8) !?HostedViolation {
                var reached: PointSet = .{};
                return replayOn(gpa, maker, k.history, &reached, .{
                    .hides = k.hides,
                    .builds = .{ .recorded = k.head.build, .replays = build },
                });
            }
        };

        /// Does `x` hold a value of a type that declares `logged` (`typed.logged`), of which a log,
        /// and a history kept in a file, hold what `logged` keeps?
        fn holdsLogged(x: anytype) bool {
            const T = @TypeOf(x);
            switch (@typeInfo(T)) {
                .@"struct" => |s| {
                    if (comptime std.meta.hasFn(T, "logged")) return true;
                    inline for (s.field_names) |name| if (holdsLogged(@field(x, name))) return true;
                    return false;
                },
                .@"union" => |u| {
                    if (comptime std.meta.hasFn(T, "logged")) return true;
                    if (u.tag_type == null) return false;
                    switch (x) {
                        inline else => |case| return holdsLogged(case),
                    }
                },
                .@"enum" => return comptime std.meta.hasFn(T, "logged"),
                .optional => return if (x) |value| holdsLogged(value) else false,
                .pointer => |p| switch (p.size) {
                    .slice => {
                        if (p.child == u8 or comptime typed.impossible(p.child)) return false;
                        for (x) |item| if (holdsLogged(item)) return true;
                        return false;
                    },
                    .one => return holdsLogged(x.*),
                    else => return false,
                },
                .array => {
                    for (x) |item| if (holdsLogged(item)) return true;
                    return false;
                },
                else => return false,
            }
        }

        pub const ReadKeptError = message_log.ReadError || error{ OtherMachine, EntryOutOfRange };

        /// Reads the text of a file a session kept its history in (`Keep`), up to its last whole
        /// line: a line cut off, as an assertion may leave, is not read. The head first: a
        /// history of another machine is refused with `error.OtherMachine`, a text with no head
        /// with `error.NoFirstLine`.
        pub fn readKept(gpa: Allocator, text: []const u8) ReadKeptError!Kept {
            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const a = arena.allocator();
            var history: std.ArrayList(HistoryEntry) = .empty;
            var head: ?Head = null;
            var ended: ?KeptEnd = null;
            var lines = std.mem.splitScalar(u8, text, '\n');
            while (lines.next()) |line| {
                // The part after the last newline is a line cut off, or nothing.
                if (lines.index == null) break;
                const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
                const json = try std.json.parseFromSliceLeaky(std.json.Value, a, line, options);
                const object = switch (json) {
                    .object => |object| object,
                    else => return error.UnexpectedToken,
                };
                if (object.count() != 1) return error.UnexpectedToken;
                const kind = std.meta.stringToEnum(Line, object.keys()[0]) orelse return error.UnknownField;
                const value = object.values()[0];
                if (head == null and kind != .head) return error.NoFirstLine;
                switch (kind) {
                    .head => {
                        if (head != null) return error.UnexpectedToken;
                        const h = try message_log.valueOf(Head, a, value);
                        if (h.machine != M.digest) return error.OtherMachine;
                        head = h;
                    },
                    .entry => try history.append(a, try message_log.valueOf(HistoryEntry, a, value)),
                    .own => {
                        const x = try message_log.valueOf(OwnOf, a, value);
                        if (x.entry >= history.items.len or history.items[x.entry] != .message)
                            return error.EntryOutOfRange;
                        history.items[x.entry].message.own = x.own;
                    },
                    .check => {
                        const x = try message_log.valueOf(CheckOf, a, value);
                        if (x.entry >= history.items.len or history.items[x.entry] != .message)
                            return error.EntryOutOfRange;
                        history.items[x.entry].message.check = x.check;
                    },
                    .end => ended = try message_log.valueOf(KeptEnd, a, value),
                }
            }
            const hides: ?usize = for (history.items, 1..) |entry, n| {
                const holds = switch (entry) {
                    .message => |message| holdsLogged(message.input),
                    .execute => |x| if (comptime has_effects) holdsLogged(x.effect) else unreachable,
                    else => false,
                };
                if (holds) break n;
            } else null;
            return .{
                .arena = arena,
                .head = head orelse return error.NoFirstLine,
                .history = history.items,
                .ended = ended,
                .hides = hides,
            };
        }

        /// Replays the history of a hosted session on a fresh core of `maker` (`simulateHosted`),
        /// on the caller's thread: each message to the runtime and each hook of the world where
        /// the session ran it, an `execute` with its effect's request and subject, and the
        /// invariants checked where it checked them. The violation, if one holds, with the
        /// history up to it: a violation's history replays to the same violation.
        pub fn replayHosted(gpa: Allocator, maker: anytype, history: []const HistoryEntry) !?HostedViolation {
            var reached: PointSet = .{};
            return replayHostedCounting(gpa, maker, history, &reached);
        }

        /// `replayHosted`, and the points the replay reached are added to `reached`: those the
        /// session of the history counted (`simulateHostedCounting`), each where its entry is
        /// replayed.
        pub fn replayHostedCounting(
            gpa: Allocator,
            maker: anytype,
            history: []const HistoryEntry,
            reached: *PointSet,
        ) !?HostedViolation {
            return replayOn(gpa, maker, history, reached, .{});
        }

        /// How a replay goes about a history.
        const How = struct {
            checks: Checks = .held,
            /// Where set, the ids of the calls, the runs and the windows the history names are
            /// those the replay hands out (`Renumber`).
            renumber: ?*Renumber = null,
            /// The first entry of a history read from a file that holds a value the file holds
            /// what a log holds of (`Kept.hides`).
            hides: ?usize = null,
            /// The builds of a history read from a file and of its replay (`Kept.replay`).
            builds: ?Builds = null,
        };

        /// The build a history read from a file was recorded on, and the one that replays it,
        /// each null where it names none.
        const Builds = struct {
            recorded: ?[]const u8,
            replays: ?[]const u8,

            /// What a replay that takes another course than its history says of them.
            fn parted(b: Builds, a: Allocator) Allocator.Error![]const u8 {
                const recorded = b.recorded orelse
                    return "; the history names no build it was recorded on: a change of the code since, or a fault";
                const replays = b.replays orelse "one that names none";
                if (b.replays != null and std.mem.eql(u8, recorded, replays)) return std.fmt.allocPrint(
                    a,
                    "; recorded and replayed on build {s}: the app core or the world decided by something the " ++
                        "history does not hold, which is a fault",
                    .{recorded},
                );
                return std.fmt.allocPrint(a, "; recorded on build {s}, replayed on {s}: a change between them may " ++
                    "lead the replay otherwise; replay it on {s}", .{ recorded, replays, recorded });
            }
        };

        /// How a replay holds the checks of a history's messages.
        const Checks = union(enum) {
            /// What each message leads to is held to the check of its entry.
            held,
            /// The checks are not read: a history some entries were left out of leads its
            /// messages otherwise (`shrinkHosted`).
            ignored,
            /// Each message's check is written to the entry of the same place of the slice.
            written: []HistoryEntry,
        };

        /// `replayHostedCounting`, as `how` says.
        fn replayOn(
            gpa: Allocator,
            maker: anytype,
            history: []const HistoryEntry,
            reached: *PointSet,
            how: How,
        ) !?HostedViolation {
            const renumber = how.renumber;
            const core = try maker.make(gpa);
            defer core.destroy();
            var sim: Simulator = .init(gpa, core.runtime, core.world, 0, .{});
            defer sim.deinit();
            defer reached.add(&sim.reached);
            sim.never = comptime namedBy(@TypeOf(maker.*));
            sim.listen();
            var again: Replay = .{
                .sim = &sim,
                .pictures = .init(gpa),
                .checks = how.checks,
                .renumber = renumber,
                .hides = how.hides,
                .builds = how.builds,
            };
            // The violation holds the entries as the replay sent them, with the ids it handed out.
            const recorded = if (renumber) |n| n.out else history;
            defer again.pictures.deinit();
            // The messages of the history are recorded as a log, which the replay is replayed
            // through once it kept every invariant, as the session was (`Options.replay_log`).
            var logged: Logged = .init(gpa, core.runtime.recorder);
            defer logged.deinit();
            core.runtime.recorder = logged.recorder();
            var named: Named = .{ .seed = 0, .kind = .{ .replay_hosted = .{ .entries = history } } };
            named.enter();
            defer named.leave();
            for (history, 1..) |entry, n| {
                named.kind.replay_hosted.at = n;
                again.at = n;
                again.run(entry) catch |e| switch (e) {
                    error.Violation => return try HostedViolation.of(gpa, again.seed, sim.problem, recorded[0..n]),
                    else => |other| return other,
                };
            }
            core.runtime.recorder = logged.outer;
            var arena: ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const problem = try logged.replay(gpa, arena.allocator(), maker) orelse return null;
            return try HostedViolation.of(gpa, again.seed, problem, recorded);
        }

        // ---- a violation made shorter ----

        /// How `shrinkHosted` goes about it.
        pub const Shrinking = struct {
            /// How many times it replays the whole history first, to measure how often its
            /// violation comes again.
            measure: usize = 8,
            /// The most replays and sessions it runs in all; it returns the shortest it found by
            /// then.
            most: usize = 4000,
        };

        /// A violation made shorter (`shrinkHosted`).
        pub const Shrunk = struct {
            /// The violation, with the shortest history found that replays to the same invariant,
            /// each message with the check of what it leads to there.
            violation: HostedViolation,
            /// How many of the replays of the whole history that measured it came to the same
            /// invariant, of how many.
            came_again: usize,
            measured: usize,
            /// How many times each shorter history was tried: once where every replay of the
            /// whole came to it, more where some did not.
            tries: usize,
            /// How many replays and sessions it ran in all.
            replays: usize,

            pub fn deinit(s: Shrunk) void {
                s.violation.deinit();
            }

            /// How many messages its history holds.
            pub fn messages(s: *const Shrunk) usize {
                return messagesOf(s.violation.history);
            }
        };

        /// How many messages `history` holds.
        pub fn messagesOf(history: []const HistoryEntry) usize {
            var n: usize = 0;
            for (history) |entry| n += @intFromBool(entry == .message);
            return n;
        }

        /// Do `a` and `b` say that the same invariant did not hold: the same words, whatever
        /// numbers they name, as an id of a call or a count, which a shorter history changes?
        pub fn sameInvariant(a: []const u8, b: []const u8) bool {
            var i: usize = 0;
            var j: usize = 0;
            while (true) {
                while (i < a.len and std.ascii.isDigit(a[i])) i += 1;
                while (j < b.len and std.ascii.isDigit(b[j])) j += 1;
                if (i == a.len or j == b.len) return i == a.len and j == b.len;
                if (a[i] != b[j]) return false;
                i += 1;
                j += 1;
            }
        }

        /// Makes the history of `violation` shorter by replays (`replayHosted`), as long as the
        /// same invariant still fails (`sameInvariant`). It replays the whole history first,
        /// `shrinking.measure` times, and returns null where none of them came to the same
        /// invariant; where only some did, as a session that depends on an order of threads may,
        /// it tries each shorter history as often as makes it likely to come to it where it can.
        /// A violation of a round of an exploration first leaves out the round's turns after its
        /// first, one at a time, where the session of the rest comes to the same invariant
        /// (`courseTurns`, or `courseScriptTurns` after the script the round took first). Then
        /// it leaves out messages, each with the hooks of the world that follow it, in runs that
        /// halve until a single message, where the replay without them still comes to the
        /// invariant, and the history ends where it does; a single message also alone, its hooks
        /// kept, and where one went, the runs from the longest again. A replay without them
        /// hands out the ids of the calls, the runs and the windows anew, and an entry that
        /// names one names the one the same message made (`Renumber`). What it returns has the
        /// check of what each of its messages leads to there, and replays to the same invariant
        /// with the checks held. `violation` stays the caller's.
        pub fn shrinkHosted(
            gpa: Allocator,
            maker: anytype,
            violation: *const HostedViolation,
            shrinking: Shrinking,
        ) !?Shrunk {
            const problem = violation.problem;
            var replays: usize = 0;
            var best: HostedViolation = try violation.copy(gpa);
            defer best.deinit();
            best.round = null;
            best.kept = null;

            // The turns of a round, one at a time, from the last.
            if (comptime Scheduled.supported) if (violation.round) |round| {
                // A round that took a script first runs it again, and its turns count from its end.
                const script: ?*const Script = if (round.script) |s| &scriptsOf(@TypeOf(maker.*))[s] else null;
                var turns: std.ArrayList(Turn) = .empty;
                defer turns.deinit(gpa);
                try turns.appendSlice(gpa, round.turns);
                var i = turns.items.len;
                while (i > 1 and replays < shrinking.most) {
                    i -= 1;
                    const left = turns.orderedRemove(i);
                    replays += 1;
                    const course = if (script) |s|
                        try courseScriptTurns(gpa, maker, s, turns.items, round.messages, round.options)
                    else
                        try courseTurns(gpa, maker, turns.items, round.messages, round.options);
                    if (course.problem != null and sameInvariant(problem, course.problem.?) and
                        course.history.len <= best.history.len)
                    {
                        best.deinit();
                        best = course.violation().?;
                    } else {
                        course.deinit();
                        try turns.insert(gpa, i, left);
                    }
                }
            };

            // How often the whole comes to it again.
            var came_again: usize = 0;
            var shortest: ?Renumbered = null;
            defer if (shortest) |s| s.deinit(gpa);
            for (0..shrinking.measure) |_| {
                replays += 1;
                const again = try replayIgnoring(gpa, maker, best.history, null) orelse continue;
                if (sameInvariant(problem, again.violation.problem)) {
                    came_again += 1;
                    if (shortest == null) {
                        shortest = again;
                        continue;
                    }
                }
                again.deinit(gpa);
            }
            if (came_again == 0) return null;
            // Tries enough that one comes to it at least 19 times in 20 where it can.
            const rate = @as(f64, @floatFromInt(came_again)) / @as(f64, @floatFromInt(shrinking.measure));
            const tries: usize = if (came_again == shrinking.measure) 1 else @intFromFloat(@min(
                16,
                @ceil(@log(0.05) / @log(1 - rate)),
            ));

            var cur = shortest.?;
            shortest = null;
            defer cur.deinit(gpa);
            var scratch: ArenaAllocator = .init(gpa);
            defer scratch.deinit();
            var chunk: usize = std.math.maxInt(usize);
            search: while (true) {
                _ = scratch.reset(.retain_capacity);
                var units = try unitsOf(scratch.allocator(), cur.violation.history);
                if (units.len == 0) break;
                chunk = @max(1, @min(chunk, units.len / 2));
                var removed = false;
                var i: usize = 0;
                while (i < units.len) {
                    const a = scratch.allocator();
                    const end = @min(i + chunk, units.len);
                    // The run of units, then, of a single unit, its message alone: the hooks that
                    // follow a message may be of a call another message made, as an executor's
                    // that ran on as the session sent something else.
                    const spans: [2]Unit = .{
                        .{ .begin = units[i].begin, .end = units[end - 1].end },
                        .{ .begin = units[i].begin, .end = units[i].begin + 1 },
                    };
                    const tried = if (chunk == 1 and units[i].end - units[i].begin > 1) spans[0..2] else spans[0..1];
                    const found = for (tried) |span| {
                        if (replays >= shrinking.most) break :search;
                        const whole = cur.violation.history;
                        const candidate = try a.alloc(HistoryEntry, whole.len - (span.end - span.begin));
                        @memcpy(candidate[0..span.begin], whole[0..span.begin]);
                        @memcpy(candidate[span.begin..], whole[span.end..]);
                        // What each message left made where `cur` was replayed, by which its ids
                        // are handed out anew.
                        const before = try a.alloc(?Made, candidate.len);
                        @memcpy(before[0..span.begin], cur.made[0..span.begin]);
                        @memcpy(before[span.begin..], cur.made[span.end..whole.len]);
                        const shorter = for (0..tries) |_| {
                            replays += 1;
                            const again = try replayIgnoring(gpa, maker, candidate, before) orelse continue;
                            if (sameInvariant(problem, again.violation.problem)) break again;
                            again.deinit(gpa);
                        } else null;
                        if (shorter) |s| break s;
                    } else null;
                    if (found) |shorter| {
                        cur.deinit(gpa);
                        cur = shorter;
                        removed = true;
                        units = try unitsOf(a, cur.violation.history);
                    } else i += chunk;
                }
                if (!removed) {
                    if (chunk == 1) break;
                    chunk /= 2;
                } else if (chunk == 1) {
                    // What a single message left out lets go may be a run of messages that only
                    // go together, as a view opened and closed again before a message sent stale
                    // to the revision between: the runs are tried again from the longest.
                    chunk = std.math.maxInt(usize);
                }
            }

            // The checks of what its messages lead to now, and its replay with them held.
            var arena: ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const written = try arena.allocator().dupe(
                HistoryEntry,
                typed.clone(arena.allocator(), cur.violation.history),
            );
            var reached: PointSet = .{};
            replays += 1;
            const refreshed = try replayOn(gpa, maker, written, &reached, .{ .checks = .{ .written = written } }) orelse
                return null;
            errdefer refreshed.deinit();
            if (!sameInvariant(problem, refreshed.problem)) {
                refreshed.deinit();
                return null;
            }
            return .{
                .violation = refreshed,
                .came_again = came_again,
                .measured = shrinking.measure,
                .tries = tries,
                .replays = replays,
            };
        }

        /// A violation a replay came to, and what each message of its history made in the replay.
        const Renumbered = struct {
            violation: HostedViolation,
            /// By entry of the violation's history, null for a hook; as long as the history
            /// replayed, which may be longer.
            made: []?Made,

            fn deinit(r: Renumbered, gpa: Allocator) void {
                r.violation.deinit();
                gpa.free(r.made);
            }
        };

        /// A replay that reads no check of the history's messages and hands out the ids of the
        /// calls, the runs and the windows anew (`Renumber`): `before` is what each message made
        /// where the history was replayed before, null for a whole history.
        fn replayIgnoring(
            gpa: Allocator,
            maker: anytype,
            history: []const HistoryEntry,
            before: ?[]const ?Made,
        ) !?Renumbered {
            const now = try gpa.alloc(?Made, history.len);
            errdefer gpa.free(now);
            @memset(now, null);
            const out = try gpa.alloc(HistoryEntry, history.len);
            defer gpa.free(out);
            var renumber: Renumber = .{ .before = before, .now = now, .out = out };
            var reached: PointSet = .{};
            const how: How = .{ .checks = .ignored, .renumber = &renumber };
            const found = try replayOn(gpa, maker, history, &reached, how) orelse {
                gpa.free(now);
                return null;
            };
            return .{ .violation = found, .made = now };
        }

        /// The entries of a message and of the hooks of the world that follow it, up to the next.
        const Unit = struct { begin: usize, end: usize };

        /// The messages of `history`, each with the hooks that follow it, but the first
        /// message, the start, which every replay needs.
        fn unitsOf(a: Allocator, history: []const HistoryEntry) Allocator.Error![]Unit {
            var out: std.ArrayList(Unit) = .empty;
            var first = true;
            for (history, 0..) |entry, i| {
                if (entry != .message) continue;
                if (out.items.len != 0) out.items[out.items.len - 1].end = i;
                if (first) {
                    first = false;
                    continue;
                }
                try out.append(a, .{ .begin = i, .end = history.len });
            }
            return out.items;
        }

        /// The ids the runtime hands out next, of calls, of runs of sources and of windows, each
        /// one more than the last it handed out.
        const Ids = struct {
            calls: u64,
            runs: u64,
            windows: u64,

            fn of(rt: *const Rt) Ids {
                return .{ .calls = rt.next_id, .runs = rt.next_run, .windows = rt.next_window };
            }
        };

        /// What a message made: the ids from `from` up to `to`, as the runtime handed them out
        /// while it handled the message.
        const Made = struct { from: Ids, to: Ids };

        /// A replay that hands out the ids of the calls, the runs and the windows anew: a history
        /// some entries were left out of names those its messages made by the ids the session
        /// handed out, and a message left out shifts every id made after it. Each id the history
        /// names is that of the one the same message made at the same place among those it made,
        /// as the replay hands it out; 0, which names none, where no message of the history made
        /// it, or the message makes fewer now.
        const Renumber = struct {
            /// What each message of the history made where it was recorded, by its entry, null
            /// for a hook: null where the history is whole, and names the ids the replay hands out.
            before: ?[]const ?Made,
            /// What each message makes in the replay.
            now: []?Made,
            /// The entries, each with the ids the replay hands out, as it replays them.
            out: []HistoryEntry,

            fn id(n: *const Renumber, comptime field: []const u8, x: u64) u64 {
                const before = n.before orelse return x;
                for (before, n.now) |was, is| {
                    const w = was orelse continue;
                    const from = @field(w.from, field);
                    if (x < from or x >= @field(w.to, field)) continue;
                    const made = is orelse return 0;
                    const at = @field(made.from, field) + (x - from);
                    return if (at < @field(made.to, field)) at else 0;
                }
                return 0;
            }

            fn window(n: *const Renumber, x: ?u64) ?u64 {
                return if (x) |w| n.id("windows", w) else null;
            }

            /// `given` with the ids the replay hands out.
            fn entry(n: *const Renumber, given: HistoryEntry) HistoryEntry {
                var e = given;
                switch (e) {
                    .message => |*message| switch (message.input) {
                        .send => |*x| x.window = n.window(x.window),
                        .edit => |*x| x.window = n.id("windows", x.window),
                        .resolve => |*x| x.id = n.id("calls", x.id),
                        .progress => |*x| x.id = n.id("calls", x.id),
                        .cancel => |*x| x.* = n.id("calls", x.*),
                        .start_task => |*x| x.window = n.window(x.window),
                        .post => |*x| x.run = n.id("runs", x.run),
                        .post_task => |*x| x.run = n.id("runs", x.run),
                        .end_run => |*x| x.run = n.id("runs", x.run),
                        .refuse => |*x| x.window = n.window(x.window),
                        .start, .notify, .refresh => {},
                    },
                    .execute => |*x| if (comptime has_effects) {
                        x.id = n.id("calls", x.id);
                    } else unreachable,
                    .fail => |*x| x.id = n.id("calls", x.id),
                    .cancel => |*x| x.id = n.id("calls", x.id),
                    .post => |*x| x.run = n.id("runs", x.run),
                    .start, .calls, .change, .check => {},
                }
                return e;
            }
        };

        /// The replay of the history of a hosted session.
        const Replay = struct {
            sim: *Simulator,
            /// Holds `last`, and the picture the check before saw.
            pictures: Pictures,
            /// What the last shown event showed.
            last: ?*const Shown = null,
            /// The seed of the session.
            seed: u64 = 0,
            /// The entry it runs, counted from 1.
            at: usize = 0,
            /// What it does with the check each message's entry holds.
            checks: Checks = .held,
            /// Where set, the ids of the calls, the runs and the windows the history names are
            /// those the replay hands out (`Renumber`).
            renumber: ?*Renumber = null,
            /// `How.hides`.
            hides: ?usize = null,
            /// `How.builds`.
            builds: ?Builds = null,

            /// What a replay that takes another course than its history holds says besides, where
            /// the history was read from a file: where an entry up to here holds a value the file
            /// holds less of (`Kept.hides`), so, and the builds it was recorded and replayed on.
            fn besides(r: *const Replay, a: Allocator) Allocator.Error![]const u8 {
                const builds = if (r.builds) |b| try b.parted(a) else "";
                const from = r.hides orelse return builds;
                if (r.at < from) return builds;
                return std.fmt.allocPrint(a, "; the history was read from a file, which holds of a value such " ++
                    "as a secret what a log holds, from its entry {d} on: an app core or a world that answered " ++
                    "by more of it answers otherwise in a replay from the file{s}", .{ from, builds });
            }

            fn run(r: *Replay, given: HistoryEntry) Err!void {
                const sim = r.sim;
                const rt = sim.rt;
                const world = sim.world;
                _ = sim.scratch.reset(.retain_capacity);
                const a = sim.scratch.allocator();
                const entry = if (r.renumber) |n| n.entry(given) else given;
                if (r.renumber) |n| n.out[r.at - 1] = entry;
                const made_from: Ids = .of(rt);
                defer if (r.renumber) |n| if (entry == .message) {
                    n.now[r.at - 1] = .{ .from = made_from, .to = .of(rt) };
                };
                switch (entry) {
                    .start => |s| {
                        r.seed = s.seed;
                        world.vtable.begin(world.ptr, s.world) catch |e| return sim.hookFailed("begin", e);
                    },
                    .message => |message| {
                        const input = r.rebased(message);
                        if (r.checks == .written) r.checks.written[r.at - 1].message.input = input;
                        if (r.renumber) |n| n.out[r.at - 1].message.input = input;
                        sim.hear(input, r.last);
                        const ev = input.to(rt);
                        const started = rt.takeStarted();
                        const switched = rt.takeSources();
                        // What it led to is what it led to in the session: else the two part here.
                        const led: Rt.Led = .{ .event = ev, .started = started, .switched = switched };
                        switch (r.checks) {
                            .held => if (message.check) |check| {
                                if (Log.Check.differs(check, .of(led))) |part| return sim.violate(
                                    "replayed, the message of entry {d} led otherwise than in its history, in " ++
                                        "its {t}: the replay takes another course from there{s}",
                                    .{ r.at, part, try r.besides(a) },
                                );
                            },
                            .ignored => {},
                            .written => |out| out[r.at - 1].message.check = .of(led),
                        }
                        try sim.ledHosted(ev, started, r.last);
                        if (ev == .shown) r.last = try r.pictures.keep(r.last, ev.shown);
                        if (message.own) |own| if (!own.between) try judge(sim, own.sent, ev);
                        if (ev == .failed) {
                            const failed = ev.failed;
                            return sim.violate("the machine failed: {t} — {s}", .{ failed.reason, failed.cause });
                        }
                        if (ev == .finished and rt.hasCalls()) {
                            const left = rt.calls(a).len;
                            return sim.violate("the session finished, and the runtime holds {d} calls", .{left});
                        }
                        try sim.shownHosted(ev);
                    },
                    .calls => world.vtable.calls(world.ptr, rt.calls(a)) catch |e| return sim.hookFailed("calls", e),
                    .execute => |x| {
                        if (comptime !has_effects) unreachable;
                        var arena: ArenaAllocator = .init(sim.gpa);
                        defer arena.deinit();
                        const ran_in = arena.allocator();
                        var aiming: Aiming = .{ .aim = x.aim };
                        const outcome = executeHosted(world, ran_in, .{
                            .id = x.id,
                            .step = x.step,
                            .effect = x.effect,
                            .subject = x.subject,
                            .told = x.told_to_stop,
                        }, &aiming);
                        const otherwise = "replayed, the effect at step {d} of #{d} ended otherwise{s}";
                        if (!typed.eql(outcome, x.outcome))
                            return sim.violate(otherwise, .{ x.step, x.id, try r.besides(a) });
                        sim.effectEnded(std.meta.activeTag(x.effect), outcome);
                    },
                    .fail => |x| {
                        const none = "replayed, no effect waits at step {d} of #{d} to fail";
                        const request = waiting(sim, x.id, x.step) orelse return sim.violate(none, .{ x.step, x.id });
                        const failed = world.vtable.fail(a, world.ptr, request, x.@"error") catch |e|
                            return sim.hookFailed("fail", e);
                        const failure = failed orelse
                            return sim.violate("replayed, the world can't fail the effect at step {d} of #{d}", .{
                                x.step,
                                x.id,
                            });
                        try sim.askLeft(a, request, failure, x.seed);
                        sim.effectEnded(request.waitsFor().?, .{ .failure = failure });
                    },
                    .cancel => |x| {
                        const request = waiting(sim, x.id, x.step) orelse
                            return sim.violate("replayed, no effect waits at step {d} of #{d} to give up", .{
                                x.step,
                                x.id,
                            });
                        const cause = try a.print("{t} was cancelled", .{request.call.op});
                        const failure: OpError = .{ .name = .Cancelled, .cause = cause };
                        try sim.askLeft(a, request, failure, x.seed);
                        sim.effectEnded(request.waitsFor().?, .{ .failure = failure });
                    },
                    .change => |change| {
                        const disturbed = world.disturbBy(a, change) catch |e| return switch (change) {
                            .seed => sim.hookFailed("disturb", e),
                            .named => sim.hookFailed("disturbAs", e),
                        };
                        if (disturbed == .changed) sim.reach(.changed);
                    },
                    .post => |p| {
                        const on = rt.runOf(p.run) orelse return sim.violate("replayed, the run #{d} is off", .{p.run});
                        var prng: std.Random.DefaultPrng = .init(p.seed);
                        _ = world.vtable.post(a, world.ptr, on, prng.random()) catch |e|
                            return sim.hookFailed("post", e);
                    },
                    .check => |c| {
                        defer sim.not_run = null;
                        sim.waits = !c.settled;
                        try sim.check(r.pictures.checking(r.last), r.last, rt.calls(a));
                    },
                }
            }

            /// The message of `message` as the replay sends it. Replaying a history some entries
            /// were left out of (`Checks.ignored`, `.written`), an action or an edit the session
            /// sent at the revision its window showed goes at the revision the window shows now,
            /// which the messages left out changed: as the session would send it on the view
            /// before it. One the session sent stale on purpose stays as it was.
            fn rebased(r: *const Replay, message: anytype) Rt.Input {
                var input = message.input;
                if (r.checks == .held) return input;
                if (message.own) |own| if (own.sent.expect == .stale) return input;
                switch (input) {
                    .send => |*x| if (x.revision != null) if (x.window) |w| {
                        x.revision = r.sim.rt.revisionOf(w) orelse x.revision;
                    },
                    .edit => |*x| if (x.revision != null) {
                        x.revision = r.sim.rt.revisionOf(x.window) orelse x.revision;
                    },
                    else => {},
                }
                return input;
            }

            /// The request of the call `id` while it waits for its effect at `step`.
            fn waiting(sim: *Simulator, id: u64, step: u32) ?*const Request {
                for (sim.rt.calls(sim.scratch.allocator())) |c| {
                    const r = c.request;
                    if (r.call.id == id and r.step == step and r.effect != null) return r;
                }
                return null;
            }
        };

        /// Why `ev` is a rejection, copied into `a`: the reason and the
        /// detail. Null if it is none.
        fn whyRejected(a: Allocator, ev: Event) Allocator.Error!?[]const u8 {
            if (ev != .rejected) return null;
            return try a.print("{t} ({s})", .{ ev.rejected.reason, ev.rejected.detail });
        }

        // ---- the machine's tables ----

        fn viewOf(view: M.View) *const m.View {
            return &tables.views[@backingInt(view)];
        }

        /// The action `action` a view accepts: its own, a global one it takes, or the app's.
        fn findAction(view: M.View, action: M.Action) ?*const m.Action {
            return (findAccepted(view, action) orelse return null).def;
        }

        /// The action `action` as a view accepts it.
        fn findAccepted(view: M.View, action: M.Action) ?*const m.Accepted {
            for (viewOf(view).accepts) |*info| if (info.def.action == @backingInt(action)) return info;
            return null;
        }

        /// The entry of the open window `w` whose view takes `action` sent to it: the top view
        /// where it takes an action of the name, else the view nearest the top under it that
        /// only transient views cover and that offers it; null where none does, and with no
        /// view open.
        fn takerIn(w: *const OpenWindow, action: M.Action) ?*const OpenView {
            const top = w.top() orelse return null;
            if (findAccepted(top.view, action) != null) return top;
            var i = w.stack.len - 1;
            while (i > 0) {
                i -= 1;
                const open = &w.stack[i];
                if (open.covered != .transient) return null;
                if (contains(open.actions, action)) return open;
            }
            return null;
        }

        /// The view of the open window `id` of `rt` that takes `action`, available there: its top
        /// view where it takes an action of the name, else the view nearest the top under it that
        /// only transient views cover and that offers it, as `takerIn` reads an event.
        fn takerNow(rt: *Rt, id: u64, action: M.Action) M.View {
            const depth = rt.depth(id);
            const top = rt.frameAt(id, depth - 1).view;
            if (findAccepted(top, action) != null) return top;
            var i = depth - 1;
            while (i > 0 and viewOf(rt.frameAt(id, i).view).kind.rank() != 0) {
                i -= 1;
                if (contains(rt.offeredAt(id, i), action)) return rt.frameAt(id, i).view;
            }
            return top;
        }

        /// The action `action` as the window `w` takes it: of the view that takes it there
        /// (`takerIn`), else of its top view, or with no view the one that closes or the app's;
        /// with no window, the app's.
        fn defOf(w: ?*const OpenWindow, action: M.Action) ?*const m.Action {
            if (w) |open| if (open.top()) |top| {
                const taker = takerIn(open, action) orelse top;
                return findAction(taker.view, action);
            };
            if (appAction(action)) |def| return def;
            if (w != null) for (tables.global) |*g| if (g.action == @backingInt(action) and g.do == .close) return g;
            return null;
        }

        /// Is `action` the one that closes a window?
        fn closes(action: M.Action) bool {
            for (tables.global) |g| if (g.action == @backingInt(action) and g.do == .close) return true;
            return false;
        }

        /// The app's action `action`, if it is one.
        fn appAction(action: M.Action) ?*const m.Action {
            for (tables.app) |info| if (info.def.action == @backingInt(action)) return info.def;
            return null;
        }

        /// Every action a view accepts, available or not.
        fn actionsOf(a: Allocator, view: M.View) Allocator.Error![]const M.Action {
            var out: std.ArrayList(M.Action) = .empty;
            for (viewOf(view).accepts) |info| try out.append(a, @fromBackingInt(@intCast(info.def.action)));
            return out.items;
        }

        fn contains(list: []const M.Action, item: M.Action) bool {
            return std.mem.indexOfScalar(M.Action, list, item) != null;
        }
    };
}

/// An allocator behind a lock, which the threads of the seeds of an exploration share.
const Locked = struct {
    parent: Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,

    fn allocator(l: *Locked) Allocator {
        return .{ .ptr = l, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn lock(p: *anyopaque) *Locked {
        const l: *Locked = @ptrCast(@alignCast(p));
        l.mutex.lockUncancelable(l.io);
        return l;
    }

    fn unlock(l: *Locked) void {
        l.mutex.unlock(l.io);
    }

    fn alloc(p: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const l = lock(p);
        defer l.unlock();
        return l.parent.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const l = lock(p);
        defer l.unlock();
        return l.parent.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const l = lock(p);
        defer l.unlock();
        return l.parent.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const l = lock(p);
        defer l.unlock();
        l.parent.rawFree(memory, alignment, ret_addr);
    }
};

/// An allocator that knows what it handed out and did not get back, so that all of it is freed
/// at once (`freeAll`): what the tasks of a session hold in which every task waits, and none
/// runs on to free it. For one thread. Each block it hands out is a block of `parent`'s that begins
/// with a `Block`, which links the blocks that are out.
const Owned = struct {
    parent: Allocator,
    /// The newest block that is out.
    last: ?*Block = null,

    const Block = struct {
        before: ?*Block,
        after: ?*Block = null,
        /// The length and the alignment of the memory handed out, after the block's head
        /// (`head`).
        len: usize,
        alignment: std.mem.Alignment,
    };

    fn allocator(o: *Owned) Allocator {
        return .{ .ptr = o, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn deinit(o: *Owned) void {
        o.* = undefined;
    }

    /// The alignment of the parent's block of memory of `alignment`.
    fn outer(alignment: std.mem.Alignment) std.mem.Alignment {
        return alignment.max(.of(Block));
    }

    /// How long the head of a block of memory of `alignment` is: the memory follows it.
    fn head(alignment: std.mem.Alignment) usize {
        return outer(alignment).forward(@sizeOf(Block));
    }

    /// The block of `memory`, of `alignment`.
    fn blockOf(memory: [*]u8, alignment: std.mem.Alignment) *Block {
        return @ptrCast(@alignCast(memory - head(alignment)));
    }

    /// The parent's memory of `block`, which hands out `len` bytes of `alignment`.
    fn whole(block: *Block, alignment: std.mem.Alignment, len: usize) []u8 {
        const start: [*]u8 = @ptrCast(block);
        return start[0 .. head(alignment) + len];
    }

    /// `block` is where its neighbours are to find it, as it came out or moved.
    fn link(o: *Owned, block: *Block) void {
        if (block.before) |b| b.after = block;
        if (block.after) |a| a.before = block else o.last = block;
    }

    /// Frees every block that is out.
    fn freeAll(o: *Owned) void {
        while (o.last) |block| {
            o.last = block.before;
            o.parent.rawFree(whole(block, block.alignment, block.len), outer(block.alignment), @returnAddress());
        }
    }

    fn alloc(p: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const o: *Owned = @ptrCast(@alignCast(p));
        const start = o.parent.rawAlloc(head(alignment) + len, outer(alignment), ret_addr) orelse return null;
        const block: *Block = @ptrCast(@alignCast(start));
        block.* = .{ .before = o.last, .len = len, .alignment = alignment };
        o.link(block);
        return start + head(alignment);
    }

    fn resize(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const o: *Owned = @ptrCast(@alignCast(p));
        const block = blockOf(memory.ptr, alignment);
        const n = head(alignment) + new_len;
        if (!o.parent.rawResize(whole(block, alignment, memory.len), outer(alignment), n, ret_addr)) return false;
        block.len = new_len;
        return true;
    }

    fn remap(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const o: *Owned = @ptrCast(@alignCast(p));
        const old = whole(blockOf(memory.ptr, alignment), alignment, memory.len);
        const n = head(alignment) + new_len;
        const start = o.parent.rawRemap(old, outer(alignment), n, ret_addr) orelse return null;
        const block: *Block = @ptrCast(@alignCast(start));
        block.len = new_len;
        o.link(block);
        return start + head(alignment);
    }

    fn free(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const o: *Owned = @ptrCast(@alignCast(p));
        const block = blockOf(memory.ptr, alignment);
        if (block.after) |a| a.before = block.before else o.last = block.before;
        if (block.before) |b| b.after = block.after;
        o.parent.rawFree(whole(block, alignment, memory.len), outer(alignment), ret_addr);
    }
};
