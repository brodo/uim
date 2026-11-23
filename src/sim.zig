//! Simulation testing for a UI machine.
//!
//! A `Simulator` drives a `Runtime(M)` with random messages: user actions
//! with generated payloads, form edits, results and failures of effects in
//! any order, progress, cancelling, tasks, changes from outside, with a
//! notification or none, and what the runs of the sources that are on post,
//! and now and then a result, a
//! failure or progress for a step a call has left, which the runtime must
//! refuse as stale and which changes nothing. It acts as the host: it runs each
//! effect a call asks for through the project's `World`, which answers
//! effects, and keeps some of them in flight, so any step of a call can fail,
//! be held, or have the world change before the next; an effect it fails or
//! cancels leaves in the world what the world says it did; the world says what a
//! run posts, also what an interval posts whose kind carries a time
//! (`uim.Instant`), so the time is the world's: the simulator has none of its
//! own. An interval whose kind carries nothing, or that starts a task, posts
//! by itself when the simulator says it is due. After every message it
//! checks invariants:
//!
//! - generic ones that hold for every machine (`Simulator.generic`),
//! - and the project's own, in `World.check`, which may read the live state
//!   and compare the core with the fake world: the view model of every open
//!   view, a view under another too.
//!
//! It sends to any window: it chooses a window among those of the last
//! event, or the app, and an action offered there, the action that closes a
//! window among them, and edits and stale revisions per window. A step names
//! a window by its kind and its place among the open windows of that kind.
//!
//! The values it sends are made from the machine's types: a payload is a
//! value of the type of its action, the fields of an edit one of the type of
//! its form. A tagged union is a case it chooses, with a value of the case.
//!
//! Everything is driven by one seed, and the core is deterministic. A
//! `Violation` therefore names the seed and the messages that led to it, and
//! running that seed again reproduces it. Each message is also kept as a step
//! that can be replayed without the seed, so `shrink` can drop the steps that
//! don't matter and report a short sequence that still violates. A world that
//! behaves randomly gets a seed of its own with the `start` step (`begin`),
//! which the step keeps, so a replay gives it the same one.
//!
//! Each random session, and each round of an exploration after its prefix,
//! leaves out features of its own, as swarm testing does (`Swarm`): kinds of
//! message, holding effects in flight, and actions of the machine, each by a
//! fair coin drawn from its seed; one in `Swarm.full` keeps every feature. A
//! violation names the features its session left out. Replayed steps send what
//! was recorded, whatever the features.
//!
//!     const S = uim.sim.Simulation(machine);
//!     if (try S.simulate(gpa, &maker, 7, 300)) |found| {
//!         const short = try S.shrink(gpa, &maker, found, 400);
//!         defer short.deinit();
//!         std.debug.print("{f}\n", .{short});
//!     }
//!
//! A random session (`simulate`) starts at the first view. An exploration
//! (`explore`) counts the machine's points (`Point`, `points`): a view
//! shown, an action a view accepts sent there, where its condition can hold
//! (`M.conditions.canHold`), a case of a route or its
//! `otherwise` taken, where some place takes it (`M.conditions.ways_taken`),
//! an effect asked for, ended either way and, but one that
//! ends its call, reported for after its call left its step, a call of an
//! operation ended, an error route taken, a task started, a notification
//! sent, a change from outside that notified nothing, a form valid, a run of a
//! source turned on and off, a source of many runs on twice, a task
//! that runs once more started while it ran and run once more, an
//! action of a view withheld for a reason its condition can give there, a
//! step that waited for the turn of its effect, per turn, and per kind of
//! window one opened, closed and reopened, and a close that waited for calls.
//! A view, an action and a reason are points of a view, whichever window
//! shows it. The runtime's `probe` tells it the routes, the error routes with
//! the error each call ended with, the calls that ended, the tasks run once
//! more and the windows. The steps up to the message that first
//! reached a point are its prefix; so are those up to the message after which
//! an action never sent in a view was first available, there or in any view,
//! and those up to the first message that ended with a combination of values
//! of what a condition reads of the view and of the state, where those have
//! few values.
//! Each round replays a prefix on a fresh core, chosen by weight: more with
//! each such action at its end, the more the more seldom a message ended with
//! it available, and with each action that leads to a way of a route that no
//! round took, of those it takes from its view, as if it was never sent. A
//! point the maker names in its `never` counts as reached, is not missed, and
//! a round that reaches it is a violation; the exploration ends once every
//! other point is reached. Now and then a round starts from
//! nothing with a new seed for the world. It goes on with random messages, of
//! the features it keeps, that prefer what was never done: an action never sent in its view, or one that
//! leads to such a case, an edit where an action never sent waits for a
//! valid form, which may fill the whole form, until a few edits left it
//! invalid, and an error an effect never ended with. A prefix that replays
//! differently is a violation. `explore` runs an exploration for each of the
//! seeds it is given, each on a thread of its own, and returns the violation of
//! the first seed in the list that found one, if any, and a `Coverage` of all
//! of them: the points a seed reached, each with the shortest prefix, how many
//! seeds reached it and the seed of its prefix, and those every seed missed.
//!
//!     const found = try S.explore(gpa, io, &maker, &.{ 1, 2 }, .{ .rounds = 2000, .messages = 20 });
//!     defer found.deinit();
//!     for (found.coverage.missed) |p| std.debug.print("{f}\n", .{p});
//!
//! A session through a host (`Session`) runs the machine as an app does: a
//! `Host` runs the runtime on its core thread and the world's `execute` as the
//! executor of an effect, and the session chooses its messages in the
//! event callback. It plays the shell for the effects a coin of its seed
//! leaves without an executor (`Options.shell_chance`): the host hands it
//! each, and it runs the world's `execute` for it and reports its outcome,
//! its progress and, for a step its call has left, what is late. It counts
//! the points it reaches (`PointSet`), of every kind an exploration counts,
//! and the replay of its history counts the same.
//! `simulateHosted` runs it on an `Io` of real threads, in the
//! orders the threads take, where the same seed may take another course.
//! `simulateScheduled` runs it on a `Scheduled` it makes of the seed
//! (scheduled.zig), an `Io` whose tasks all run on the caller's thread in an
//! order the seed gives and whose time is its own: the session gives the
//! scheduler a turn at every event it is handed and around every hook of the
//! world, the same seed takes the same course, and a session in which every
//! task waits ends as a violation that says who waits for what. Either way
//! the session keeps a history, which `replayHosted` replays on one thread.
//! A session on a scheduler takes turns (`Turn`, `courseTurns`): from where it
//! comes to choose its next message with a number chosen, its generators are
//! another seed's. `exploreScheduled` explores with such sessions as `explore`
//! does on one thread: a round goes on from the place of a session where it
//! reached something new (`Prefix`), with a turn of its own, and prefers what
//! no round reached as the round of its turn began (`Turn.known`).
//! What is named `Spike` or `spike…` is the spike of shortening a violation of
//! such sessions (test/hosted_exploration_spike_test.zig): choices left out,
//! and a replay held to what a session could have taken.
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
const RejectedReason = rt_mod.RejectedReason;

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
/// own record. A violation is not an error; it is returned.
pub const Error = Allocator.Error;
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
    /// How likely an effect stays in flight instead of finishing at once.
    keepsInFlightchance: f64 = 0.4,
    /// The features each session leaves out (`Swarm`).
    swarm: Swarm = .{},
    /// How likely a session through a host plays the shell for an effect: its host then has no
    /// executor of the effect and hands it to the session, which answers it as a shell does.
    /// A session on one thread plays the executor of every effect, whatever this says.
    shell_chance: f64 = 0.5,
};

/// Swarm testing (Groce, Zhang, Eide, Chen and Regehr, "Swarm Testing", ISSTA 2012): each random
/// session, and each round of an exploration after its prefix, keeps a set of features of its own
/// and leaves the others out, each by a fair coin, drawn from the session's seed. The features
/// are the kinds of message but sending an action (an edit, a misuse, an outcome of an effect, a
/// failure, progress, a cancel, a task, a change from outside, a post and a late report), holding
/// an effect in flight, and each action of the machine. A feature left out suppresses nothing
/// another builds up: with no action that goes back, a session goes deep; with no outcome sent,
/// the effects in flight pile up until the session settles; and a few kinds of message share a
/// session's length that every kind would share. One session in `full` keeps every feature, so
/// what needs many features at once is still reached. A session where no kind of message it keeps
/// has one to send now sends one of any kind, as one that keeps every feature does, so it never
/// stands still. Replaying recorded steps sends what was recorded, whatever the features.
pub const Swarm = struct {
    /// One session in this many keeps every feature; 1 keeps every feature in every session.
    full: u32 = 3,

    /// Every session keeps every feature.
    pub const off: Swarm = .{ .full = 1 };
};

/// How many edits of a round may leave the form of a view invalid before an
/// edit no longer comes first there, for the rest of the round.
const edit_tries = 4;

/// A form value longer than a field usually takes.
const long_text = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx";

const Choice = enum { send, edit, misuse, finish, fail, progress, cancel, task, change, post, late };

/// `x` as JSON text without what is absent, for the log.
fn show(a: Allocator, x: anytype) Allocator.Error![]const u8 {
    if (@TypeOf(x) == void) return "{}";
    return std.json.Stringify.valueAlloc(a, x, .{ .emit_null_optional_fields = false });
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
        /// machine has the point `quitting`.
        const can_wait_to_quit = has_effects and blk: {
            for (tables.views) |v| for (v.accepts) |info| if (info.def.do == .quit) break :blk true;
            break :blk false;
        };

        /// The tasks no source starts: those a `start_task` starts.
        const free_tasks: []const M.Task = blk: {
            var out: []const M.Task = &.{};
            for (tables.tasks, 0..) |_, i| {
                const task: M.Task = @fromBackingInt(i);
                if (M.sourceOfTask(task) == null) out = out ++ .{task};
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
            /// Nothing changed. No step is recorded.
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

        /// A held effect, named by the operation of its call and its place
        /// among the effects held for calls of that operation, oldest first.
        /// Unlike an id, it still means something after earlier steps are
        /// dropped.
        pub const Ref = Maybe(struct {
            op: M.Operation,
            k: usize,
        }, has_operations);

        /// An open window as a step names it: its kind, and its place among the open windows of
        /// that kind, oldest first. Unlike an id, it still means something after earlier steps
        /// are dropped.
        pub const WindowAt = struct {
            kind: M.WindowKind,
            k: usize,
        };

        /// One message in a form that can be replayed.
        pub const Step = union(enum) {
            /// The session starts. The seed is the world's: its `begin` gets
            /// it, and a replayed start hands over the recorded one.
            start: u64,
            /// An action sent to the window, or to the app for null.
            send: struct { window: ?WindowAt, action: M.Action, payload: M.Payload },
            edit: Maybe(struct { window: WindowAt, fields: M.Fields }, has_forms),
            misuse: struct { window: WindowAt, kind: Misuse, action: M.Action, payload: M.Payload },
            finish: Ref,
            /// The seed drives the world's `left`.
            fail: Maybe(struct { ref: Ref, error_name: M.Error, seed: u64 }, has_operations),
            /// The seed drives the data of the report.
            progress: Maybe(struct { ref: Ref, seed: u64 }, has_operations),
            /// The seed drives the world's `left`.
            cancel: Maybe(struct { ref: Ref, seed: u64 }, has_operations),
            /// A task started in the window, or in none for a task of the app.
            task: Maybe(struct { window: ?WindowAt, task: M.Task }, has_tasks),
            /// A change from outside, with a notification or none. The seed
            /// drives the world's `disturb`, which a replay asks again, so a
            /// replayed change may differ from the recorded one when the world
            /// does.
            change: u64,
            /// A run of a source that is on posts: the run at `k` among those
            /// of `source` that are on, oldest first. The seed drives the
            /// world's `post`; an interval posts what it posts.
            post: Maybe(struct { source: M.Source, k: usize, seed: u64 }, has_sources),
            /// A report for a step its call has left, as `late` says: the
            /// step at `ref` among those the simulator ended whose call the
            /// runtime still holds (`Passed`). The seed drives the data of a
            /// progress report.
            late: Maybe(struct { ref: Ref, late: Late, seed: u64 }, has_operations),
        };

        /// A step with the decisions made while it ran: for each effect the
        /// runtime handed out, whether it stayed in flight.
        pub const Recorded = struct {
            step: Step,
            defers: []const bool = &.{},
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
            /// An operation took the machine's error route of the error, null for its route of any error.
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

            /// The point as a Zig literal, the way a test lists it.
            pub fn format(p: Point, w: *std.Io.Writer) std.Io.Writer.Error!void {
                switch (p) {
                    .view => |v| try w.print(".{{ .view = .{f} }}", .{id(v)}),
                    .action => |x| try w.print(".{{ .action = .{{ .view = .{f}, .action = .{f} }} }}", .{
                        id(x.view),
                        id(x.action),
                    }),
                    .case => |x| try w.print(".{{ .case = .{{ .route = .{f}, .case = {d} }} }}", .{
                        id(x.route),
                        x.case,
                    }),
                    .otherwise => |r| try w.print(".{{ .otherwise = .{f} }}", .{id(r)}),
                    .asked => |e| try w.print(".{{ .asked = .{f} }}", .{id(e)}),
                    .result => |e| try w.print(".{{ .result = .{f} }}", .{id(e)}),
                    .failed => |e| try w.print(".{{ .failed = .{f} }}", .{id(e)}),
                    .stale => |e| try w.print(".{{ .stale = .{f} }}", .{id(e)}),
                    .ended => |o| try w.print(".{{ .ended = .{f} }}", .{id(o)}),
                    .op_error => |x| if (x.@"error") |e|
                        try w.print(".{{ .op_error = .{{ .op = .{f}, .@\"error\" = .{f} }} }}", .{ id(x.op), id(e) })
                    else
                        try w.print(".{{ .op_error = .{{ .op = .{f}, .@\"error\" = null }} }}", .{id(x.op)}),
                    .machine_error => |x| if (x) |e|
                        try w.print(".{{ .machine_error = .{f} }}", .{id(e)})
                    else
                        try w.writeAll(".{ .machine_error = null }"),
                    .task => |t| try w.print(".{{ .task = .{f} }}", .{id(t)}),
                    .notification => |k| try w.print(".{{ .notification = .{f} }}", .{id(k)}),
                    .changed => try w.writeAll(".changed"),
                    .valid => |f| try w.print(".{{ .valid = .{f} }}", .{id(f)}),
                    .source_on => |s| try w.print(".{{ .source_on = .{f} }}", .{id(s)}),
                    .source_off => |s| try w.print(".{{ .source_off = .{f} }}", .{id(s)}),
                    .source_twice => |s| try w.print(".{{ .source_twice = .{f} }}", .{id(s)}),
                    .while_running => |t| try w.print(".{{ .while_running = .{f} }}", .{id(t)}),
                    .once_more => |t| try w.print(".{{ .once_more = .{f} }}", .{id(t)}),
                    .reason => |x| switch (x.reason) {
                        inline else => |why, condition| try w.print(
                            ".{{ .reason = .{{ .view = .{f}, .reason = .{{ .{f} = .{f} }} }} }}",
                            .{ id(x.view), id(condition), id(why) },
                        ),
                    },
                    .quitting => try w.writeAll(".quitting"),
                    .turn_waited => |t| try w.print(".{{ .turn_waited = .{f} }}", .{id(t)}),
                    .window_opened => |k| try w.print(".{{ .window_opened = .{f} }}", .{id(k)}),
                    .window_closed => |k| try w.print(".{{ .window_closed = .{f} }}", .{id(k)}),
                    .window_reopened => |k| try w.print(".{{ .window_reopened = .{f} }}", .{id(k)}),
                    .closing => |k| try w.print(".{{ .closing = .{f} }}", .{id(k)}),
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
            machine_error: usize,
            task: usize,
            notification: usize,
            changed: usize,
            valid: usize,
            source_on: usize,
            source_off: usize,
            source_twice: usize,
            while_running: usize,
            once_more: usize,
            reason: [tables.views.len]usize,
            quitting: usize,
            turn_waited: usize,
            window_opened: usize,
            window_closed: usize,
            window_reopened: usize,
            closing: usize,
            len: usize,
        };

        const turn_count = @typeInfo(M.Turn).@"enum".field_names.len;

        /// Every target of the machine, those a `.replace` and an `.openAt` go on to among them.
        const all_targets: []const m.Target = blk: {
            @setEvalBranchQuota(10_000_000);
            if (!M.names_windows) break :blk &.{};
            var out: []const m.Target = flatten(tables.start);
            for (tables.windows) |k| out = out ++ flatten(k.start);
            for (tables.errors) |e| out = out ++ flatten(e.target);
            for (tables.views) |v| {
                if (v.requires) |r| out = out ++ flatten(r);
                for (v.actions) |action| out = out ++ actionTargets(action);
            }
            for (tables.global) |action| out = out ++ actionTargets(action);
            for (tables.app) |info| out = out ++ actionTargets(info.def.*);
            for (tables.routes) |r| {
                for (r.cases) |c| out = out ++ flatten(c);
                out = out ++ flatten(r.otherwise);
            }
            for (tables.operations) |op| {
                out = out ++ flatten(op.then);
                for (op.errors) |e| out = out ++ flatten(e.target);
            }
            break :blk out;
        };

        fn actionTargets(comptime action: m.Action) []const m.Target {
            comptime {
                var out = flatten(action.do);
                if (action.then) |then| out = out ++ flatten(then);
                return out;
            }
        }

        /// `t`, and the targets it goes on to.
        fn flatten(comptime t: m.Target) []const m.Target {
            comptime {
                const one: []const m.Target = &.{t};
                return switch (t) {
                    .replace => |inner| one ++ flatten(inner.*),
                    .open_at => |x| one ++ flatten(x.target.*),
                    else => one,
                };
            }
        }

        /// What the targets do to the windows of each kind: whether a target opens one, whether
        /// one reopens a window as one, and whether one closes a window.
        const window_targets = blk: {
            @setEvalBranchQuota(10_000_000);
            var opens: [kind_count]bool = @splat(false);
            var reopens: [kind_count]bool = @splat(false);
            var any_close = false;
            for (all_targets) |t| switch (t) {
                .open, .open_each => |k| opens[k] = true,
                .open_at => |x| opens[x.kind] = true,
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
                .opened = placesOf(none),
                .closed = placesOf(none),
                .reopened = placesOf(none),
                .closing = placesOf(none),
            };
            break :blk .{
                .opened = placesOf(opens),
                .closed = placesOf(if (any_close) is_window else none),
                .reopened = placesOf(reopens),
                .closing = placesOf(if (any_close and has_effects) is_window else none),
            };
        };

        /// The kinds that have a point of one sort, `has`: the place of each among them, null for
        /// one without, and how many have one.
        const KindPlaces = struct { at: [kind_count]?usize, count: usize };

        fn placesOf(comptime has: [kind_count]bool) KindPlaces {
            comptime {
                var out: KindPlaces = .{ .at = @splat(null), .count = 0 };
                for (has, &out.at) |h, *place| if (h) {
                    place.* = out.count;
                    out.count += 1;
                };
                return out;
            }
        }

        /// The sources that can be on twice at once, those of many runs: the
        /// place of each among them, null for one of one run or without a
        /// type of request.
        const twice_places: [tables.sources.len]?usize = blk: {
            var out: [tables.sources.len]?usize = @splat(null);
            var n: usize = 0;
            for (tables.sources, &out) |s, *place| if (canBeTwice(s)) {
                place.* = n;
                n += 1;
            };
            break :blk out;
        };
        const twice_count = blk: {
            var n: usize = 0;
            for (tables.sources) |s| n += @intFromBool(canBeTwice(s));
            break :blk n;
        };

        fn canBeTwice(comptime s: m.Source) bool {
            return s.requested and s.runs == .many;
        }

        /// The effects a report can be late for while their call is at a later step, those
        /// that don't end their call: the place of each among them, null for one that does.
        const stale_places: [tables.effects.len]?usize = blk: {
            var out: [tables.effects.len]?usize = @splat(null);
            var n: usize = 0;
            for (tables.effects, &out) |e, *place| if (!e.ends_call) {
                place.* = n;
                n += 1;
            };
            break :blk out;
        };
        const stale_count = blk: {
            var n: usize = 0;
            for (tables.effects) |e| n += @intFromBool(!e.ends_call);
            break :blk n;
        };

        /// The tasks that run once more, a start while they run taken: the place of each among
        /// them, null for one whose start is refused while it runs.
        const once_more_places: [tables.tasks.len]?usize = blk: {
            var out: [tables.tasks.len]?usize = @splat(null);
            var n: usize = 0;
            for (tables.tasks, &out) |t, *place| if (t.while_running == .once_more) {
                place.* = n;
                n += 1;
            };
            break :blk out;
        };
        const once_more_count = blk: {
            var n: usize = 0;
            for (tables.tasks) |t| n += @intFromBool(t.while_running == .once_more);
            break :blk n;
        };

        fn runsOnceMore(task: M.Task) bool {
            return tables.tasks[@backingInt(task)].while_running == .once_more;
        }

        const form_count = @typeInfo(M.Form).@"enum".field_names.len;
        const effect_count = @typeInfo(M.Effect).@"enum".field_names.len;
        const error_count = @typeInfo(M.Error).@"enum".field_names.len;
        const notification_count = @typeInfo(M.NotificationKind).@"enum".field_names.len;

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
        const machine_routed = routedErrors(tables.errors);

        /// For each view, the places among the actions it accepts of those
        /// it offers: those whose condition can hold there
        /// (`M.conditions.canHold`). An action whose condition reads a param
        /// the view doesn't hold, or holds there for no values of what it
        /// reads, is never available there, so it has no point.
        const offered: [tables.views.len][]const usize = blk: {
            @setEvalBranchQuota(10_000_000);
            var out: [tables.views.len][]const usize = undefined;
            for (tables.views, &out, 0..) |v, *list, i| {
                var places: []const usize = &.{};
                for (v.accepts, 0..) |*info, k| {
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
            at += stale_count;
            l.ended = at;
            at += tables.operations.len;
            for (op_routed, 0..) |routed, i| {
                l.op_error[i] = at;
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
            at += twice_count;
            l.while_running = at;
            at += once_more_count;
            l.once_more = at;
            at += once_more_count;
            for (view_reasons, 0..) |given, i| {
                l.reason[i] = at;
                at += given.len;
            }
            l.quitting = at;
            at += @intFromBool(can_wait_to_quit);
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
            l.len = at;
            break :blk l;
        };

        /// Every point of the machine, built at compile time from its tables:
        /// the views, the actions each accepts whose condition can hold there
        /// (`offered`), the cases and the `otherwise` of each route some place
        /// takes (`case_places`, `otherwise_places`), each
        /// effect asked for and ended either way, each that doesn't end its
        /// call reported for after its call left its step, each operation ended and
        /// each error route it can take, each of the machine's error routes,
        /// the tasks, the kinds of notification, a change from outside that
        /// notified nothing, each form valid, each source turned on and off,
        /// each of many runs on twice, each task that runs once
        /// more started while it ran and run once more, a step that waited for each turn, and per
        /// kind a window opened, closed and reopened, and a close that waited, where a target
        /// does it (`window_targets`).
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
                if (stale_places[i]) |k| out[layout.stale + k] = .{ .stale = effect };
            }
            for (op_routed, 0..) |routed, i| {
                const op: M.Operation = @fromBackingInt(i);
                out[layout.ended + i] = .{ .ended = op };
                for (routed, 0..) |e, k|
                    out[layout.op_error[i] + k] = .{ .op_error = .{ .op = op, .@"error" = errorOf(e) } };
            }
            for (machine_routed, 0..) |e, k| out[layout.machine_error + k] = .{ .machine_error = errorOf(e) };
            for (0..tables.tasks.len) |i| out[layout.task + i] = .{ .task = @fromBackingInt(i) };
            for (0..notification_count) |i| out[layout.notification + i] = .{ .notification = @fromBackingInt(i) };
            out[layout.changed] = .changed;
            for (0..form_count) |i| out[layout.valid + i] = .{ .valid = @fromBackingInt(i) };
            for (0..tables.sources.len) |i| {
                out[layout.source_on + i] = .{ .source_on = @fromBackingInt(i) };
                out[layout.source_off + i] = .{ .source_off = @fromBackingInt(i) };
                if (twice_places[i]) |k| out[layout.source_twice + k] = .{ .source_twice = @fromBackingInt(i) };
            }
            for (once_more_places, 0..) |place, i| if (place) |k| {
                out[layout.while_running + k] = .{ .while_running = @fromBackingInt(i) };
                out[layout.once_more + k] = .{ .once_more = @fromBackingInt(i) };
            };
            for (view_reasons, 0..) |given, i| for (given, 0..) |id, k| {
                out[layout.reason[i] + k] = .{ .reason = .{ .view = @fromBackingInt(i), .reason = M.reasons[id] } };
            };
            if (can_wait_to_quit) out[layout.quitting] = .quitting;
            for (0..turn_count) |i| out[layout.turn_waited + i] = .{ .turn_waited = @fromBackingInt(i) };
            for (0..kind_count) |i| {
                const kind: M.WindowKind = @fromBackingInt(i);
                const wt = window_targets;
                if (wt.opened.at[i]) |k| out[layout.window_opened + k] = .{ .window_opened = kind };
                if (wt.closed.at[i]) |k| out[layout.window_closed + k] = .{ .window_closed = kind };
                if (wt.reopened.at[i]) |k| out[layout.window_reopened + k] = .{ .window_reopened = kind };
                if (wt.closing.at[i]) |k| out[layout.closing + k] = .{ .closing = kind };
            }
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

        /// The place of the reason `reason` among the reasons of `view`, or null if the `when` of
        /// no action of the view can give it there.
        fn reasonPlace(view: M.View, reason: M.Reason) ?usize {
            const id = M.reasonId(reason);
            for (view_reasons[@backingInt(view)], 0..) |given, k| if (given == id) return k;
            return null;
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

            /// The features of the session of `seed`, from a generator of their own, so the
            /// session's other choices are those of a session that keeps every feature.
            fn draw(seed: u64, swarm: Swarm) Features {
                if (swarm.full <= 1) return .{};
                var prng: std.Random.DefaultPrng = .init(seed ^ 0x5357_4152_4d00_0000);
                const r = prng.random();
                if (r.uintLessThan(u32, swarm.full) == 0) return .{};
                var out: Features = .{ .full = false };
                for (&out.kinds, 0..) |*kept, i| {
                    if (@as(Choice, @fromBackingInt(@intCast(i))) != .send) kept.* = r.boolean();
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

        /// The variables of each input, by their names.
        const input_names: [inputs.len][]const u8 = blk: {
            var out: [inputs.len][]const u8 = undefined;
            for (inputs, &out) |in, *name| {
                name.* = "";
                for (in.vars, 0..) |v, i| name.* = name.* ++ (if (i == 0) "" else ", ") ++ @tagName(v);
            }
            break :blk out;
        };

        /// The variables of the input whose combination of values is at `at`
        /// in the explorer's tables, by their names.
        fn inputName(at: usize) []const u8 {
            for (inputs, input_names) |in, name| if (at < in.at + in.count) return name;
            unreachable;
        }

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
                            const argument = M.conditions.argumentOf(p, top.params) orelse break :answer null;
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
                    return layout.stale + (stale_places[@backingInt(e)] orelse return null);
                },
                .ended => |o| return layout.ended + @backingInt(o),
                .op_error => |x| {
                    if (comptime !has_operations) unreachable;
                    const o = @backingInt(x.op);
                    for (op_routed[o], 0..) |e, k| if (errorOf(e) == x.@"error") return layout.op_error[o] + k;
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
                    return layout.source_twice + (twice_places[@backingInt(s)] orelse return null);
                },
                .while_running => |t| {
                    if (comptime tables.tasks.len == 0) unreachable;
                    return layout.while_running + (once_more_places[@backingInt(t)] orelse return null);
                },
                .once_more => |t| {
                    if (comptime tables.tasks.len == 0) unreachable;
                    return layout.once_more + (once_more_places[@backingInt(t)] orelse return null);
                },
                .reason => |x| {
                    if (comptime !M.has_reasons) unreachable;
                    return layout.reason[@backingInt(x.view)] + (reasonPlace(x.view, x.reason) orelse return null);
                },
                .quitting => return if (can_wait_to_quit) layout.quitting else null,
                .turn_waited => |t| return layout.turn_waited + @backingInt(t),
                .window_opened => |k| return layout.window_opened +
                    (window_targets.opened.at[@backingInt(k)] orelse return null),
                .window_closed => |k| return layout.window_closed +
                    (window_targets.closed.at[@backingInt(k)] orelse return null),
                .window_reopened => |k| return layout.window_reopened +
                    (window_targets.reopened.at[@backingInt(k)] orelse return null),
                .closing => |k| return layout.closing + (window_targets.closing.at[@backingInt(k)] orelse return null),
            }
        }

        /// The answers of the projections in an open window, which a condition the simulator
        /// tries reads.
        const Answers = struct {
            rt: *Rt,
            window: u64,

            pub fn answer(x: Answers, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
                return x.rt.answer(x.window, p, argument);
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
                .machine_error => |x| .{ .machine_error = machineError(x.route) },
                .ended => |o| .{ .ended = o },
                .source_on => |s| .{ .source_on = s },
                .source_off => |s| .{ .source_off = s },
                .source_twice => |s| .{ .source_twice = s },
                .while_running => |t| .{ .while_running = t },
                .once_more => |t| .{ .once_more = t },
                .quitting => .quitting,
                .turn_waited => |t| .{ .turn_waited = t },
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
        /// answers as the shell are drawn too. A list of turns, each after the first at a place
        /// later than the one before, or the second at 0 too, gives a session its course
        /// (`courseTurns`); a turn at a place the session never comes to, as at its end, names
        /// nothing.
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
        /// messages chosen. The session of `turns` with a budget of `at` messages reaches what
        /// the prefix reached; a round that goes on from it is the session of `turns` and one
        /// more turn at `at`, of a seed of the round's and what the exploration knew as it
        /// began.
        pub const Prefix = struct {
            turns: []const Turn,
            at: usize,
        };

        /// What an exploration had reached as a round began (`Turn.known`): the points, but
        /// those the maker names, and for each effect and error whether the effect ended with
        /// the error.
        pub const Known = struct {
            points: std.bit_set.Static(layout.len) = .empty,
            tried: std.bit_set.Static(effect_count * error_count) = .empty,
        };

        fn ownError(op: M.Operation, route: m.Index) ?M.Error {
            if (comptime !has_operations) unreachable;
            return errorOf(tables.operations[@backingInt(op)].errors[route].@"error");
        }

        fn machineError(route: m.Index) ?M.Error {
            if (comptime tables.errors.len == 0) unreachable;
            return errorOf(tables.errors[route].@"error");
        }

        /// An invariant did not hold. `log` lists the messages sent so far,
        /// the last one last; `steps` holds them as replayable steps.
        pub const Violation = struct {
            arena: ArenaAllocator,
            seed: u64,
            problem: []const u8,
            log: []const []const u8,
            steps: []const Recorded,
            /// The features the session that found it left out (`Swarm`), where it sent random
            /// messages; empty for one a replay found.
            features: []const u8 = "",

            pub fn deinit(v: Violation) void {
                v.arena.deinit();
            }

            /// The violation in an arena of `gpa`'s.
            fn copy(v: Violation, gpa: Allocator) Allocator.Error!Violation {
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const a = arena.allocator();
                const log = try a.alloc([]const u8, v.log.len);
                for (log, v.log) |*to, from| to.* = try a.dupe(u8, from);
                const problem = try a.dupe(u8, v.problem);
                const steps = typed.clone(a, v.steps);
                const features = try a.dupe(u8, v.features);
                // The arena is copied last, once it holds every block it took.
                return .{
                    .arena = arena,
                    .seed = v.seed,
                    .problem = problem,
                    .log = log,
                    .steps = steps,
                    .features = features,
                };
            }

            pub fn format(v: Violation, w: *std.Io.Writer) std.Io.Writer.Error!void {
                try w.print("seed {d}, message {d}: {s}\n  last messages:", .{ v.seed, v.log.len, v.problem });
                for (v.log[v.log.len -| 12..]) |line| try w.print("\n  {s}", .{line});
                if (v.features.len != 0) try w.print("\n  the session's features: {s}", .{v.features});
            }
        };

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

            /// Ends the effect with an error: `return job.fail(err, cause)`
            /// from `execute`, with the failure `OpError.of(err, cause)`. The
            /// cause and what the data points to are built in the arena
            /// `execute` is given.
            pub fn fail(job: *Job, err: anytype, cause: []const u8) error{OpFailed} {
                job.failure = .of(err, cause);
                return error.OpFailed;
            }
        };

        /// The errors of `error_data` an executor fails with, whose data the world's `fail`
        /// makes: those that are not among the `core_errors`, which only the app core raises.
        pub const executor_data_errors: []const M.DataError = blk: {
            var out: []const M.DataError = &.{};
            for (std.enums.values(M.DataError)) |err| {
                if (M.reportable(@field(M.Error, @tagName(err)))) out = out ++ .{err};
            }
            break :blk out;
        };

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

            pub const VTable = struct {
                execute: *const fn (Allocator, *anyopaque, *const Request, bool) anyerror!Outcome,
                candidates: *const fn (Allocator, *anyopaque, Place, []const u8, ?*const OpenWindow) anyerror!?Candidates,
                begin: *const fn (*anyopaque, u64) anyerror!void,
                disturb: *const fn (Allocator, *anyopaque, std.Random) anyerror!Disturbed,
                fail: *const fn (Allocator, *anyopaque, *const Request, M.Error) anyerror!?OpError,
                check: *const fn (*anyopaque, *const Simulator, *const Shown, *Problems) anyerror!void,
                post: *const fn (Allocator, *anyopaque, Rt.Run, std.Random) anyerror!?Posted,
                left: *const fn (Allocator, *anyopaque, *const Request, OpError, std.Random) anyerror!void,
                calls: *const fn (*anyopaque, []const Rt.InTurn) anyerror!void,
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
            ///   type). Default: null.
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
            /// - `check(sim, shown: *const Rt.Shown, problems) !void`: the project's invariants.
            ///   `shown` is the last event, with every open window, none at all among its states,
            ///   and a window with no view while its own blocking call runs; the `stack` of a
            ///   window has an entry with the view model of each open view, so an invariant holds
            ///   a view under another to the world as it holds the top one. `sim.quiet()` is true when
            ///   no request is in flight and every message sent was handled; `sim.settled()` when
            ///   every message sent was handled, which in a hosted session holds once the core got
            ///   what the world's `disturb` and `post` gave. It runs on the core thread, and holds
            ///   in any order of the host's threads.
            /// - `post(arena, comptime source, request: M.SourceRequestOf(source), random)
            ///   !?Posted`: what a run of the source that is on posts now, a notification of a
            ///   kind its source names or one of its tasks, or null for nothing. `random` is the
            ///   step's own. A source `uim.host.every` runs posts its one kind or task without
            ///   asking, but for a kind that carries a time, a `uim.Instant`: the world says
            ///   what that run posts, and so gives the time, which it keeps for its fakes to
            ///   stamp with. Default: null.
            /// - `left(arena, comptime effect, job: *Job, failure: OpError, random) !void`: what
            ///   the effect `job.request.effect` holds left of its work, where the simulator fails
            ///   it with `failure` or its call is cancelled, called before the call is handed the
            ///   failure: an executor that fails or is stopped may have done some of it. `random`
            ///   is the step's own. Not called for a failure `execute` reports, which leaves what
            ///   `execute` did. Default: the world is left as it was.
            /// - `calls(held: []const Rt.InTurn) !void`: the calls the runtime holds, each with
            ///   where it is in the turn of its subject and in that of its effect, which `execute`, `disturb`, `post` and
            ///   `left` may go by: the world copies what it keeps of them, which are the runtime's
            ///   and valid only during the hook. The simulator hands them before each of those
            ///   hooks, and a hosted session as each message ends, with what the core thread saw
            ///   last. Default: nothing.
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
                }
                const Wrap = struct {
                    fn self(p: *anyopaque) *T {
                        return @ptrCast(@alignCast(p));
                    }
                    fn execute(a: Allocator, p: *anyopaque, request: *const Request, told: bool) anyerror!Outcome {
                        if (comptime !has_effects) unreachable;
                        switch (request.waitsFor().?) {
                            inline else => |effect| {
                                const name = @tagName(effect);
                                if (comptime !@hasDecl(T, "execute"))
                                    return .{ .result = @unionInit(M.Result, name, {}) };
                                var job: Job = .{ .request = request, .told_to_stop = told };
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
                    fn fail(
                        a: Allocator,
                        p: *anyopaque,
                        request: *const Request,
                        error_name: M.Error,
                    ) anyerror!?OpError {
                        // The simulator fails an effect only with an error an executor fails with.
                        inline for (executor_data_errors) |err| {
                            if (std.mem.eql(u8, @tagName(err), @tagName(error_name))) {
                                const made: ?M.DataOf(err) = try self(p).fail(a, err, request);
                                const data = @unionInit(M.Failure, @tagName(err), made orelse return null);
                                return .{ .name = error_name, .cause = "simulated", .data = data };
                            }
                        }
                        return .{ .name = error_name, .cause = "simulated" };
                    }
                    fn check(
                        p: *anyopaque,
                        sim: *const Simulator,
                        shown: *const Shown,
                        problems: *Problems,
                    ) anyerror!void {
                        if (@hasDecl(T, "check")) return self(p).check(sim, shown, problems);
                    }
                    fn post(a: Allocator, p: *anyopaque, run: Rt.Run, random: std.Random) anyerror!?Posted {
                        if (comptime !has_sources or !@hasDecl(T, "post")) return null;
                        switch (run.request) {
                            inline else => |request, source| return self(p).post(a, source, request, random),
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
                    const vtable: VTable = .{
                        .execute = execute,
                        .candidates = candidates,
                        .begin = begin,
                        .disturb = disturb,
                        .fail = fail,
                        .check = check,
                        .post = post,
                        .left = left,
                        .calls = calls,
                    };
                };
                return .{
                    .ptr = impl,
                    .vtable = &Wrap.vtable,
                    .leaves = @hasDecl(T, "left"),
                    .takes_calls = @hasDecl(T, "calls"),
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

        /// A call of a task that runs once more, which a start of the task taken while it ran
        /// marked, and the window it runs in, null for a task of the app. `cancelled` says
        /// whether the last message that could end it ended it cancelled: a report of its effect
        /// with `Cancelled`, or a cancel, which ends a step that waits for the turn of its effect.
        const Marked = Maybe(struct {
            task: M.Task,
            id: u64,
            window: ?u64,
            cancelled: bool = false,
        }, has_any_tasks);

        /// An open window and the revision of its views.
        const Revised = struct { id: u64, revision: u64 };

        /// A message of a hosted session as far as its points and a task that runs once more
        /// need it, as the runtime's recorder hears it, and the tasks the runtime's probe told
        /// of: a start of which it took while a call ran, in that message, and which it ran once
        /// more, in the messages since the marks were last held against the runtime
        /// (`endedMarked`).
        const Told = struct {
            message: union(enum) {
                /// A result or failure of the effect at `step` of the call `id`.
                resolve: struct { id: u64, step: u32, cancelled: bool },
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
                other,
            } = .other,
            while_running: [tables.tasks.len]bool = @splat(false),
            once_more: [tables.tasks.len]bool = @splat(false),

            /// `input`, which the runtime receives while it shows `last`.
            fn of(input: Rt.Input, last: ?*const Shown) Told {
                return .{ .message = switch (input) {
                    .resolve => |r| .{ .resolve = .{
                        .id = r.id,
                        .step = r.step,
                        .cancelled = r.outcome == .failure and r.outcome.failure.name == .Cancelled,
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
                    else => .other,
                } };
            }

            /// The point of `action` sent to the window `window` while `last` is shown: the top
            /// view of the window offers it. Null for one sent to the app, to a window that is
            /// not open or shows no view, and for one the window does not offer.
            fn sentIn(last: ?*const Shown, window: ?u64, action: M.Action) ?Point {
                const w = (last orelse return null).window(window orelse return null) orelse return null;
                const top = w.top() orelse return null;
                if (!contains(w.actions, action)) return null;
                return .{ .action = .{ .view = top.view, .action = action } };
            }

            fn note(t: *Told, way: Rt.Way) void {
                if (comptime !has_any_tasks) return;
                switch (way) {
                    .while_running => |task| t.while_running[@backingInt(task)] = true,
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
            /// Holds the log, the steps and the trace. A violation takes it over.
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
            /// The same messages as replayable steps.
            steps: std.ArrayList(Recorded) = .empty,
            /// What each message led to; two runs of one seed must agree on it.
            trace: std.ArrayList([]const u8) = .empty,
            /// The stacks of the windows of the last `Shown`, as text, for the trace of a rejection.
            last_views: std.ArrayList(u8) = .empty,
            /// The session ended with `quit`.
            finished: bool = false,
            /// The revision of each window while a quit waits, as it was first shown, in the
            /// record's arena.
            quit_revisions: ?[]const Revised = null,
            /// The deferral decisions of the step that runs.
            defers: std.ArrayList(bool) = .empty,
            /// The recorded decisions, while replaying a step.
            replaying: ?[]const bool = null,
            problem: []const u8 = "",
            /// The exploration this simulator runs a round of, which it tells
            /// the points it reaches and asks what is left to reach.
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
            /// A task whose marked call ended in the message that runs, where its condition held
            /// after, and no call of it began: the generic invariants report it.
            not_run: ?M.Task = null,
            /// The first call the runtime's probe told of that ended in `Internal`, by whatever
            /// route, since the generic invariants were last checked: they report it. Its cause
            /// is in `internal_arena`.
            internal: ?OpError = null,
            internal_arena: ArenaAllocator,
            /// In a hosted session, or its replay: the message the runtime handles last, and
            /// what the probe told of it.
            told: Told = .{},
            /// The hosted session this simulator chooses the messages of: it sends them through
            /// its host, and holds the effects in flight that no executor has run yet.
            session: ?*Session = null,
            /// It chooses for a hosted session, or replays one: a host's executors run the
            /// effects, and the world is handed the calls as each message ends.
            hosted: bool = false,
            /// In the replay of a hosted session, a message of the session's waited to be
            /// handled where the invariants are checked now (`settled`).
            waits: bool = false,
            /// The features the random messages of the session keep (`Swarm`), drawn from its
            /// seed. A replayed step sends what was recorded, whatever they are.
            features: Features,
            /// A random message is chosen with every feature kept: none the session keeps had
            /// one to send (`pickOne`).
            relaxed: bool = false,
            /// The session chose a random message: a violation names its features.
            chose: bool = false,
            /// In a hosted session, or its replay: the points reached. A session counts them
            /// under its lock, on the core thread and on the threads of its executors.
            reached: PointSet = .{},
            /// In a hosted session, or its replay: the effect each step of a call asked for, as
            /// the runtime told of it, which names the effect a late report is for.
            asked: Maybe(std.AutoHashMapUnmanaged(Key, M.Effect), has_effects) = if (has_effects) .empty else {},
            /// In a hosted session, or its replay: the steps the runtime took an outcome of.
            resolved: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// In a session through a host of an exploration: what the exploration had reached as
            /// the round of the turn the session is in began (`Turn.known`). The session prefers
            /// what neither it nor the session reached, as a round on one thread prefers what no
            /// round reached, and reads nothing else of the exploration, so the same turns take
            /// the same course in any round.
            known: ?*const Known = null,
            /// In such a session: for each effect and error, whether the effect ended with the
            /// error in the session.
            tried_here: std.bit_set.Static(effect_count * error_count) = .empty,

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
                    .features = .draw(seed, options.swarm),
                    .prng = .init(seed),
                    .record = .init(gpa),
                    .scratch = .init(gpa),
                    .internal_arena = .init(gpa),
                };
            }

            pub fn deinit(sim: *Simulator) void {
                if (has_operations) for (sim.held.items) |h| sim.freeHeld(h);
                sim.held.deinit(sim.gpa);
                if (has_effects) for (sim.passed.items) |p| sim.freePassed(p);
                sim.passed.deinit(sim.gpa);
                sim.marked.deinit(sim.gpa);
                if (has_effects) sim.asked.deinit(sim.gpa);
                sim.resolved.deinit(sim.gpa);
                sim.last_views.deinit(sim.gpa);
                sim.record.deinit();
                sim.scratch.deinit();
                sim.internal_arena.deinit();
                sim.* = undefined;
            }

            /// Makes the simulator the runtime's probe, where it is in place now.
            fn listen(sim: *Simulator) void {
                sim.rt.probe = .{ .ptr = sim, .took = took };
            }

            // ---- running ----

            /// Starts the session, sends up to `steps` random messages and
            /// lets every request finish. Returns the violation, if an
            /// invariant did not hold; the simulator can then only be destroyed.
            pub fn run(sim: *Simulator, steps: usize) Error!?Violation {
                sim.listen();
                sim.runInner(steps) catch |e| switch (e) {
                    error.Violation => return sim.takeViolation(),
                    else => |other| return other,
                };
                return null;
            }

            /// Runs recorded steps, skipping those that no longer apply (e.g.
            /// the action is not available or the request is not held), then
            /// lets every request finish.
            pub fn replay(sim: *Simulator, steps: []const Recorded) Error!?Violation {
                sim.listen();
                sim.replayInner(steps) catch |e| switch (e) {
                    error.Violation => return sim.takeViolation(),
                    else => |other| return other,
                };
                return null;
            }

            /// True when no call is in flight, no effect is held and every message sent was
            /// handled (`settled`).
            pub fn quiet(sim: *const Simulator) bool {
                const rt = sim.rt;
                return sim.held.items.len == 0 and !rt.hasCalls() and rt.draining.count() == 0 and sim.settled();
            }

            /// True when every message sent was handled: always in a simulator, which hands each
            /// to the runtime as it sends it. In a hosted session, none of the session's waits in
            /// the host's mailbox, such as a notification of a change from outside or the time a
            /// run posts, which the world gave before the core gets it.
            pub fn settled(sim: *const Simulator) bool {
                if (sim.session) |s| return s.own.items.len == 0;
                return !sim.waits;
            }

            fn runInner(sim: *Simulator, steps: usize) Err!void {
                _ = try sim.runStep(sim.firstStep());
                try sim.randomMessages(steps);
                try sim.settle();
            }

            /// A round of an exploration: replays `prefix`, or starts the
            /// session if there is none, sends up to `messages` random
            /// messages and lets every request finish. Every step of the
            /// prefix applies, and its last message does again what `mark`
            /// says it did first.
            fn round(
                sim: *Simulator,
                prefix: ?[]const Recorded,
                mark: ?Explorer.Mark,
                messages: usize,
            ) Error!?Violation {
                sim.listen();
                sim.roundInner(prefix, mark, messages) catch |e| switch (e) {
                    error.Violation => return sim.takeViolation(),
                    else => |other| return other,
                };
                return null;
            }

            fn roundInner(sim: *Simulator, prefix: ?[]const Recorded, mark: ?Explorer.Mark, messages: usize) Err!void {
                const differ = "two runs of the same seed differ at message {d}: ";
                const steps = prefix orelse {
                    _ = try sim.runStep(sim.firstStep());
                    return sim.continueRound(messages);
                };
                for (steps, 1..) |recorded, n| {
                    sim.between();
                    if (sim.finished) return sim.violate(differ ++ "the session finished before it", .{n});
                    _ = sim.scratch.reset(.retain_capacity);
                    sim.replaying = recorded.defers;
                    if (!try sim.runStep(recorded.step))
                        return sim.violate(differ ++ "its step did not apply when replayed", .{n});
                }
                sim.replaying = null;
                if (mark) |k| if (sim.explorer.?.firstOf(k) != steps.len) {
                    return switch (k.why) {
                        .reached => sim.violate(
                            differ ++ "replayed, it did not reach {f}",
                            .{ steps.len, points[k.point] },
                        ),
                        .available => sim.violate(
                            differ ++ "replayed, it did not make {f} available",
                            .{ steps.len, points[k.point] },
                        ),
                        .anywhere => sim.violate(
                            differ ++ "replayed, it did not make the action of {f} available",
                            .{ steps.len, points[k.point] },
                        ),
                        .value => sim.violate(
                            differ ++ "replayed, it did not end with the values of {s} it first ended with",
                            .{ steps.len, inputName(k.point) },
                        ),
                    };
                };
                return sim.continueRound(messages);
            }

            fn continueRound(sim: *Simulator, messages: usize) Err!void {
                try sim.randomMessages(messages);
                try sim.settle();
            }

            /// The start of a session that replays none, with a seed for the world.
            fn firstStep(sim: *Simulator) Step {
                return .{ .start = sim.random().int(u64) };
            }

            /// No message runs: what happens now is not counted as a point.
            fn between(sim: *Simulator) void {
                if (sim.explorer) |ex| ex.now = 0;
            }

            /// Does the session prefer what was never done: a round of an exploration on one
            /// thread, or a session through a host whose turn holds what its round knew?
            fn exploring(sim: *const Simulator) bool {
                return sim.known != null or (sim.explorer != null and !sim.hosted);
            }

            /// In an exploration, was the point at `i` of `points` reached: on one thread by this
            /// round or an earlier one, through a host by the session or as its turn's round
            /// began (`known`). A point the maker names counts as reached.
            fn reachedAt(sim: *const Simulator, i: usize) bool {
                const known = sim.known orelse return sim.explorer.?.reachedAt(i);
                return known.points.isSet(i) or sim.reached.at[i] or (sim.never.len != 0 and sim.never[i]);
            }

            /// In an exploration, was `p` reached (`reachedAt`)?
            fn wasReached(sim: *const Simulator, p: Point) bool {
                return sim.reachedAt(pointIndex(p) orelse return true);
            }

            /// In an exploration, did `effect` end with the error `name`, as `reachedAt` counts?
            fn tried(sim: *const Simulator, effect: M.Effect, name: M.Error) bool {
                const i = Explorer.tryIndex(effect, name);
                const known = sim.known orelse return sim.explorer.?.tried[i];
                return known.tried.isSet(i) or sim.tried_here.isSet(i);
            }

            /// In an exploration, is `action` in `view` one to send: never sent there, or it
            /// leads to a case of a route that was never taken?
            fn wants(sim: *const Simulator, view: M.View, action: M.Action) bool {
                const i = pointIndex(.{ .action = .{ .view = view, .action = action } }) orelse return false;
                if (!sim.reachedAt(i)) return true;
                for (leads_to[i]) |p| if (!sim.reachedAt(p)) return true;
                return false;
            }

            /// In an exploration, is the effect `request` waits for one to
            /// fail: it never ended with an error, or never with one that an
            /// error route of its operation or of the machine names, or never
            /// with one that a route of any error takes?
            fn unfailed(sim: *const Simulator, request: *const Request) bool {
                if (comptime !has_operations) return false;
                if (!sim.exploring()) return false;
                const effect = request.waitsFor().?;
                if (!sim.wasReached(.{ .failed = effect })) return true;
                const own = tables.operations[@backingInt(request.call.op)].errors;
                var any = false;
                for ([_][]const m.ErrorRoute{ own, tables.errors }) |routes| for (routes) |route| {
                    const index = route.@"error" orelse {
                        any = true;
                        continue;
                    };
                    const name: M.Error = @fromBackingInt(@intCast(index));
                    if (reportable(name) and !sim.tried(effect, name)) return true;
                };
                if (!any) return false;
                var others = false;
                for (std.enums.values(M.Error)) |name| {
                    if (!reportable(name) or name == .Internal) continue;
                    if (named(own, name) or named(tables.errors, name)) continue;
                    if (sim.tried(effect, name)) return false;
                    others = true;
                }
                return others;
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

            /// In an exploration, does the top view of a window have an available action never
            /// sent there, which the round keeps?
            fn unsentAvailable(sim: *Simulator) Err!bool {
                if (!sim.exploring()) return false;
                for (sim.rt.windows(sim.scratch.allocator())) |ref| {
                    const view = (sim.rt.top(ref.id) orelse continue).view;
                    for (sim.rt.availableActions(ref.id)) |action| {
                        if (!sim.keepsAction(action)) continue;
                        if (!sim.wasReached(.{ .action = .{ .view = view, .action = action } })) return true;
                    }
                }
                return false;
            }

            /// In an exploration, the form of the top view of the window `w` if an edit is what
            /// is missing there: the form is not valid, the view accepts an action that needs a
            /// valid form and was never sent there, and fewer than `edit_tries` edits of this
            /// round left the form invalid there. None for a window whose close waits.
            fn formToFill(sim: *const Simulator, w: *const OpenWindow) ?M.Form {
                if (comptime !has_forms) return null;
                if (!sim.exploring()) return null;
                const form = w.form orelse return null;
                const view = (w.top() orelse return null).view;
                if (w.closing or form.valid or !sim.unsentNeedsForm(view)) return null;
                if (sim.invalid_edits[@backingInt(view)] >= edit_tries) return null;
                return form.form();
            }

            /// Does `view` accept an action that needs a valid form, was never sent there, and
            /// that the round keeps?
            fn unsentNeedsForm(sim: *const Simulator, view: M.View) bool {
                for (viewOf(view).accepts) |info| {
                    if (!info.def.valid_form) continue;
                    const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                    if (!sim.keepsAction(action)) continue;
                    if (!sim.wasReached(.{ .action = .{ .view = view, .action = action } })) return true;
                }
                return false;
            }

            /// In an exploration, is an edit what is missing in the top view of a window
            /// (`formToFill`)?
            fn editMissing(sim: *Simulator) Err!bool {
                if (comptime !has_forms) return false;
                if (!sim.exploring()) return false;
                const missing = for (sim.rt.windows(sim.scratch.allocator())) |ref| {
                    const view = (sim.rt.top(ref.id) orelse continue).view;
                    if (sim.unsentNeedsForm(view)) break true;
                } else false;
                if (!missing) return false;
                const shown = try sim.shownNow() orelse return false;
                for (shown.windows) |*w| if (sim.formToFill(w) != null) return true;
                return false;
            }

            /// Counts `p` as reached by the message that runs, in an exploration, and notes it
            /// where the maker names it as one no round can reach.
            fn reach(sim: *Simulator, p: Point) void {
                if (sim.hosted) sim.reached.put(p);
                if (sim.never.len != 0 and sim.reached_named == null) if (pointIndex(p)) |i| if (sim.never[i]) {
                    sim.reached_named = p;
                };
                if (sim.explorer) |ex| ex.reach(p);
            }

            /// The runtime's probe: the way it took is a point, a call that ended in `Internal`
            /// is kept for the generic invariants, and a task taken while it ran or run once more
            /// is told (`Told.note`).
            fn took(ptr: *anyopaque, way: Rt.Way) void {
                const sim: *Simulator = @ptrCast(@alignCast(ptr));
                // A hosted session counts under its lock, as its executors do, and nothing
                // once it ended: its points are those of its history.
                const locks = if (sim.session) |s| !s.holding else false;
                if (locks) sim.session.?.lock();
                defer if (locks) sim.session.?.unlock();
                if (sim.session) |s| if (s.over) return;
                switch (way) {
                    .op_error => |x| sim.endedWith(x.@"error"),
                    .machine_error => |x| sim.endedWith(x.@"error"),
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

            /// An effect ended with `outcome`.
            fn effectEnded(sim: *Simulator, effect: M.Effect, outcome: Outcome) void {
                switch (outcome) {
                    .result => sim.reach(.{ .result = effect }),
                    .failure => |e| {
                        sim.reach(.{ .failed = effect });
                        if (sim.explorer) |ex| ex.tried[Explorer.tryIndex(effect, e.name)] = true;
                        if (sim.hosted) sim.tried_here.set(Explorer.tryIndex(effect, e.name));
                    },
                }
            }

            /// Sends up to `steps` random messages.
            fn randomMessages(sim: *Simulator, steps: usize) Err!void {
                for (0..steps) |_| {
                    sim.between();
                    if (sim.finished) break;
                    _ = sim.scratch.reset(.retain_capacity);
                    _ = try sim.pickOne();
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
                sim.chose = true;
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

            fn replayInner(sim: *Simulator, steps: []const Recorded) Err!void {
                for (steps) |recorded| {
                    if (sim.finished) break;
                    _ = sim.scratch.reset(.retain_capacity);
                    sim.replaying = recorded.defers;
                    _ = try sim.runStep(recorded.step);
                }
                sim.replaying = &.{}; // settling defers nothing
                try sim.settle();
            }

            /// Lets every effect in flight finish, and with them every call, within a bound of
            /// effects. Afterwards nothing may be running: a quit has finished, and a closing
            /// window closed, its calls having stopped.
            fn settle(sim: *Simulator) Err!void {
                for (0..1000) |_| {
                    sim.between();
                    if (sim.held.items.len == 0 or sim.finished) break;
                    _ = sim.scratch.reset(.retain_capacity);
                    _ = try sim.finish(sim.refOf(0));
                }
                sim.between();
                if (sim.finished) return;
                if (sim.rt.quitting()) return sim.violate("a quit still waits after every executor answered", .{});
                const shown = try sim.shownNow();
                if (shown == null or shown.?.running.len != 0) {
                    const count = if (shown) |s| s.running.len else 0;
                    return sim.violate("calls still in flight after every executor answered: {d}", .{count});
                }
                // A close waits for the calls of its window, which stop: they end, and it closes.
                for (shown.?.windows) |*w| if (w.closing)
                    return sim.violate("a close still waits after every executor answered", .{});
            }

            fn random(sim: *Simulator) std.Random {
                return sim.prng.random();
            }

            fn choose(sim: *Simulator, comptime T: type, items: []const T) T {
                return items[sim.random().uintLessThan(usize, items.len)];
            }

            fn weights(sim: *Simulator) Err![@typeInfo(Choice).@"enum".field_names.len]u32 {
                const held: u32 = @intFromBool(sim.held.items.len != 0);
                const in_flight: u32 = @intFromBool((try sim.flying()).len != 0);
                // In a hosted session the executors finish their effects, and a host takes no
                // progress of an executor's effect from the shell, nor its outcome: the session
                // answers those it plays the shell for.
                const answered: u32 = @intFromBool(sim.answersAny());
                const reports: u32 = @intFromBool((try sim.flyingAnswered()).len != 0);
                // In an exploration, what was never done comes first: an edit where an action
                // never sent waits for a valid form, before an action that is available.
                const to_fill: u32 = @intFromBool(sim.keepsKind(.edit) and try sim.editMissing());
                const unsent: u32 = @intFromBool(to_fill == 0 and try sim.unsentAvailable());
                const to_fail: u32 = @intFromBool(sim.keepsKind(.fail) and sim.heldUnfailed() != null);
                const runs_on: u32 = @intFromBool(has_sources and sim.rt.runs.items.len != 0);
                sim.prunePassed();
                // Through a host a report can be late only while the call waits at an effect the
                // session holds as the shell: as likely as that the session finishes that one.
                const late_now: u32 = if (sim.hosted) 6 else 1;
                const passed: u32 = if (sim.lateNow() != null) late_now else 0;
                const unreported: u32 = @intFromBool(sim.passedUnreported() != null);
                var out: [@typeInfo(Choice).@"enum".field_names.len]u32 = undefined;
                for (&out, 0..) |*w, i| {
                    const choice: Choice = @fromBackingInt(@intCast(i));
                    w.* = if (!sim.keepsKind(choice)) 0 else switch (choice) {
                        .send => 10 + 30 * unsent,
                        .edit => 4 + 120 * to_fill,
                        .misuse => 1,
                        .finish => 6 * answered,
                        .fail => 2 * held + 20 * to_fail,
                        .progress => reports,
                        .cancel => in_flight,
                        .task => @intFromBool(has_tasks),
                        .change => 2,
                        .post => runs_on,
                        .late => passed + late_weight * unreported,
                    };
                }
                return out;
            }

            /// How much more likely a report for a step a call has left is, in an exploration,
            /// where it would be the first for the effect of that step.
            const late_weight = 20;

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
                        if (!sim.hosted) return sim.finish(sim.refOf(r.uintLessThan(usize, sim.held.items.len)));
                        var shells: std.ArrayList(usize) = .empty;
                        for (sim.held.items, 0..) |h, i| if (h.shell) try shells.append(sim.scratch.allocator(), i);
                        if (shells.items.len == 0) return false;
                        return sim.finish(sim.refOf(sim.choose(usize, shells.items)));
                    },
                    .fail => return sim.pickFail(sim.heldUnfailed() orelse r.uintLessThan(usize, sim.held.items.len)),
                    .progress => {
                        const index = sim.choose(usize, try sim.flyingAnswered());
                        return sim.progress(sim.refOf(index), r.int(u32));
                    },
                    .cancel => {
                        var cancellable: std.ArrayList(usize) = .empty;
                        for (try sim.flying()) |i| {
                            const request = sim.held.items[i].request;
                            if (request.cancellable) try cancellable.append(sim.scratch.allocator(), i);
                        }
                        if (cancellable.items.len == 0) return false;
                        return sim.cancel(sim.refOf(sim.choose(usize, cancellable.items)), sim.leftSeed());
                    },
                    .task => {
                        if (comptime !has_tasks) return false;
                        return sim.pickTask(free_tasks[r.uintLessThan(usize, free_tasks.len)]);
                    },
                    .change => return sim.change(r.int(u32)),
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
                        const index = if (sim.hosted) sim.passedUnreported() orelse at: {
                            var now: std.ArrayList(usize) = .empty;
                            for (sim.passed.items, 0..) |p, i| {
                                if (sim.lateFits(p)) try now.append(sim.scratch.allocator(), i);
                            }
                            if (now.items.len == 0) return false;
                            break :at sim.choose(usize, now.items);
                        } else sim.passedUnreported() orelse r.uintLessThan(usize, sim.passed.items.len);
                        const late = sim.choose(Late, std.enums.values(Late));
                        return sim.lateReport(sim.passedRef(index), late, r.int(u64));
                    },
                }
            }

            /// Lets go of the steps whose call the runtime no longer holds: it
            /// ended, and what is late for it is late for the call.
            fn prunePassed(sim: *Simulator) void {
                if (comptime !has_effects) return;
                var kept: usize = 0;
                for (sim.passed.items) |p| {
                    if (sim.rt.turnOf(p.id) == null) {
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
            /// one that no executor runs, an effect of the shell's or one that waits for its
            /// turn: the host refuses a shell's report for a call whose effect an executor runs,
            /// and drops one for a call that ended.
            fn lateFits(sim: *const Simulator, p: *const Passed) bool {
                if (comptime !has_effects) return false;
                const s = sim.session orelse return true;
                const now = sim.rt.request(p.id) orelse return false;
                if (now.step <= p.step) return false;
                const effect = now.waitsFor() orelse return false;
                return !sim.rt.awaits(p.id) or s.shells[@backingInt(effect)];
            }

            /// The place in `passed` of the first step a report can be late for now (`lateFits`).
            fn lateNow(sim: *const Simulator) ?usize {
                if (comptime !has_effects) return null;
                for (sim.passed.items, 0..) |p, i| if (sim.lateFits(p)) return i;
                return null;
            }

            /// Does the simulator answer the held effect `h` itself, with its result, its
            /// progress and what is late for it? It plays the executor of every effect on one
            /// thread, and the shell for those of a session through a host that are the shell's.
            fn answers(sim: *const Simulator, h: *const Held) bool {
                return !sim.hosted or h.shell;
            }

            fn answersAny(sim: *const Simulator) bool {
                for (sim.held.items) |h| if (sim.answers(h)) return true;
                return false;
            }

            /// The places in `held` of the effects the simulator answers itself whose calls are
            /// in flight (`flying`).
            fn flyingAnswered(sim: *Simulator) Allocator.Error![]const usize {
                const flies = try sim.flying();
                if (!sim.hosted) return flies;
                var out: std.ArrayList(usize) = .empty;
                for (flies) |i| if (sim.held.items[i].shell) try out.append(sim.scratch.allocator(), i);
                return out.items;
            }

            /// In an exploration, the place in `passed` of a step whose effect no report for a
            /// step its call had left reached yet, and that a report can be late for now
            /// (`lateFits`).
            fn passedUnreported(sim: *const Simulator) ?usize {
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

            /// How a step names the passed step at `index` in `passed`.
            fn passedRef(sim: *const Simulator, index: usize) Ref {
                if (comptime !has_effects) unreachable;
                const op = sim.passed.items[index].op;
                var k: usize = 0;
                for (sim.passed.items[0..index]) |p| k += @intFromBool(p.op == op);
                return .{ .op = op, .k = k };
            }

            /// The place in `passed` of the step a step names, if it is kept.
            fn passedIndex(sim: *const Simulator, ref: Ref) ?usize {
                if (comptime !has_effects) return null;
                var k: usize = 0;
                for (sim.passed.items, 0..) |p, i| {
                    if (p.op != ref.op) continue;
                    if (k == ref.k) return i;
                    k += 1;
                }
                return null;
            }

            /// Keeps the step `request` waited for, which ended with `outcome`, if the runtime
            /// still holds its call, which is then at a later step.
            fn pass(sim: *Simulator, request: *const Request, outcome: Outcome) Allocator.Error!void {
                if (comptime !has_effects) unreachable;
                if (sim.rt.turnOf(request.call.id) == null) return;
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

            /// Keeps the step `step` of the call `id`, which asked for `effect` and ended with
            /// `outcome`, as `pass` keeps one, where the runtime holds the call after it: of a
            /// session's executor, whose outcome the runtime took.
            fn passStep(sim: *Simulator, id: u64, step: u32, effect: M.Effect, outcome: Outcome) Allocator.Error!void {
                if (comptime !has_effects) unreachable;
                const now = sim.rt.request(id) orelse return;
                const p = try sim.gpa.create(Passed);
                p.* = .{
                    .arena = .init(sim.gpa),
                    .op = now.call.op,
                    .id = id,
                    .window = if (now.call.window) |w| w.id else null,
                    .step = step,
                    .effect = effect,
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

            fn isHeld(sim: *const Simulator, id: u64) bool {
                for (sim.held.items) |h| if (h.request.call.id == id) return true;
                return false;
            }

            /// How a step names the request at `index` in `held`.
            fn refOf(sim: *const Simulator, index: usize) Ref {
                if (comptime !has_operations) unreachable;
                const op = sim.held.items[index].request.call.op;
                var k: usize = 0;
                for (sim.held.items[0..index]) |h| k += @intFromBool(h.request.call.op == op);
                return .{ .op = op, .k = k };
            }

            /// The place in `held` of the request a step names, if it is held.
            fn heldIndex(sim: *const Simulator, ref: Ref) ?usize {
                if (comptime !has_operations) return null;
                var k: usize = 0;
                for (sim.held.items, 0..) |h, i| {
                    if (h.request.call.op != ref.op) continue;
                    if (k == ref.k) return i;
                    k += 1;
                }
                return null;
            }

            /// A step is about to run: keep it, and collect its deferral decisions.
            fn begin(sim: *Simulator, step: Step) Allocator.Error!void {
                const a = sim.record.allocator();
                sim.defers = .empty;
                try sim.steps.append(a, .{ .step = typed.clone(a, step) });
                // A session through a host counts its places itself (`Session.counted`).
                if (sim.explorer) |ex| if (!sim.hosted) {
                    ex.now = @intCast(sim.steps.items.len);
                };
            }

            /// Whether the effect that was just handed out stays in flight.
            /// In an exploration, an effect to fail stays, so it can be failed, and so does one
            /// asked for after a step no report was late for yet, so that one can be.
            fn keepsInFlight(sim: *Simulator, request: *const Request) Allocator.Error!bool {
                const held = if (sim.replaying) |recorded| blk: {
                    if (recorded.len == 0) break :blk false;
                    sim.replaying = recorded[1..];
                    break :blk recorded[0];
                } else if ((sim.keepsKind(.fail) and sim.unfailed(request)) or
                    (sim.keepsKind(.late) and sim.lateFor(request.call.id)))
                    true
                else
                    sim.features.hold and sim.random().float(f64) < sim.options.keepsInFlightchance;
                try sim.defers.append(sim.record.allocator(), held);
                sim.steps.items[sim.steps.items.len - 1].defers = sim.defers.items;
                return held;
            }

            // ---- the host ----

            /// Runs the effects the calls ask for until they ask for no
            /// more: each stays in flight or is answered at once, and an
            /// answered one may lead to the next step. Returns the
            /// runtime's last event.
            fn drive(sim: *Simulator, first: Event) Err!Event {
                if (comptime !has_operations) return first;
                var ev = first;
                while (true) {
                    // Resolving a request invalidates the list, so the requests are held first.
                    var started: std.ArrayList(*Held) = .empty;
                    errdefer for (started.items) |h| sim.freeHeld(h);
                    for (sim.rt.takeStarted()) |r| {
                        sim.reach(.{ .asked = r.waitsFor().? });
                        const h = try sim.hold(r);
                        started.append(sim.scratch.allocator(), h) catch |e| {
                            sim.freeHeld(h);
                            return e;
                        };
                    }
                    if (started.items.len == 0) return ev;
                    while (started.items.len != 0) {
                        if (try sim.runRequest(started.orderedRemove(0))) |out| ev = out;
                    }
                }
            }

            /// Runs one effect: it stays in flight, or the executor answers
            /// at once. Returns the runtime's event, or null if the effect
            /// is held. Takes `h`.
            fn runRequest(sim: *Simulator, h: *Held) Err!?Event {
                const held = sim.keepsInFlight(h.request) catch |e| {
                    sim.freeHeld(h);
                    return e;
                };
                if (held) {
                    sim.held.append(sim.gpa, h) catch |e| {
                        sim.freeHeld(h);
                        return e;
                    };
                    return null;
                }
                defer sim.freeHeld(h);
                const outcome = try sim.execute(h);
                sim.effectEnded(h.request.waitsFor().?, outcome);
                return try sim.resolve(h, outcome);
            }

            /// Resolves the step the held effect `h` is with `outcome`, and keeps it as
            /// passed if the call goes on.
            fn resolve(sim: *Simulator, h: *const Held, outcome: Outcome) Allocator.Error!Event {
                var heard: Heard = .{ .outer = sim.rt.probe };
                sim.rt.probe = .{ .ptr = &heard, .took = Heard.took };
                const ev = sim.rt.resolve(h.request.call.id, h.request.step, outcome);
                sim.rt.probe = heard.outer;
                if (ev != .rejected) try sim.pass(h.request, outcome);
                const cancelled = outcome == .failure and outcome.failure.name == .Cancelled;
                sim.mayEnd(h.request.call.id, cancelled);
                sim.endedMarked(ev, &heard.once_more);
                return ev;
            }

            /// What the runtime's probe is told while the simulator resolves a call: the tasks a
            /// call of which began in place of a marked one. It tells the probe set before it too.
            const Heard = struct {
                outer: ?Rt.Probe,
                once_more: [tables.tasks.len]bool = @splat(false),

                fn took(ptr: *anyopaque, way: Rt.Way) void {
                    const heard: *Heard = @ptrCast(@alignCast(ptr));
                    if (comptime has_any_tasks) if (way == .once_more) {
                        heard.once_more[@backingInt(way.once_more)] = true;
                    };
                    if (heard.outer) |p| p.took(p.ptr, way);
                }
            };

            /// A message that may end the call `id` was sent: a report of its effect, which ends
            /// it `cancelled` or not, or a cancel, which ends it cancelled where its step waits
            /// for the turn of its effect. The later of them decides how a marked call ended.
            fn mayEnd(sim: *Simulator, id: u64, cancelled: bool) void {
                if (comptime !has_any_tasks) return;
                for (sim.marked.items) |*mark| if (mark.id == id) {
                    mark.cancelled = cancelled;
                };
            }

            /// In a hosted session, or its replay: the runtime received `input` while it shows
            /// `last`, what the last shown event showed. The tasks run once more are kept until
            /// the marks are held against the runtime.
            fn hear(sim: *Simulator, input: Rt.Input, last: ?*const Shown) void {
                const ran = sim.told.once_more;
                sim.told = .of(input, last);
                sim.told.once_more = ran;
                switch (sim.told.message) {
                    .resolve => |r| sim.mayEnd(r.id, r.cancelled),
                    .cancel => |id| sim.mayEnd(id, true),
                    else => {},
                }
            }

            /// After a message that ended a call, whatever ended it: a resolve of its effect, a
            /// newer call, its first step, a close or a quit that stopped it, or a cancel. A
            /// marked call that ended starts its task again, unless it ended cancelled. Where the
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
                    if (mark.cancelled) continue;
                    if (ev == .finished or ev == .failed or sim.rt.quitting()) continue;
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

            fn execute(sim: *Simulator, h: *Held) Err!Outcome {
                try sim.handCalls();
                const a = h.arena.allocator();
                const told = sim.toldToStop(h.request);
                return sim.world.vtable.execute(a, sim.world.ptr, h.request, told) catch |e| {
                    if (e == error.OutOfMemory) return error.OutOfMemory;
                    return .{ .failure = .{ .name = .Internal, .cause = try a.print("{t}", .{e}) } };
                };
            }

            /// Was the executor of the effect `request` waits for told to stop by now, as a host
            /// tells a job: it came marked, its call stops or is cancelling, or a newer call
            /// replaced it.
            fn toldToStop(sim: *const Simulator, request: *const Request) bool {
                const id = request.call.id;
                return request.stopping or sim.rt.isStopping(id) or sim.rt.isCancelling(id) or !sim.inFlight(id);
            }

            /// Hands the world the calls the runtime holds now, before a hook that may change
            /// it: `execute`, `disturb`, `post` and `left`. A hosted session hands them as each
            /// message ends instead.
            fn handCalls(sim: *Simulator) Err!void {
                if (sim.hosted or !sim.world.takes_calls) return;
                const world = sim.world;
                world.vtable.calls(world.ptr, sim.rt.calls(sim.scratch.allocator())) catch |e|
                    return sim.hookFailed("calls", e);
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
                const shown = try sim.shownNow() orelse return false;
                // In an exploration, the actions never sent in their view come first, `quit` among
                // them, and those that lead to a case of a route no round took, wherever they are
                // offered. A random session sends no `quit`, but one through a host does, once in
                // `quit_weight` sends, and ends there. Then a window or the app is chosen, and
                // actions offered there.
                var fresh: std.ArrayList(Aimed) = .empty;
                var quits: std.ArrayList(Aimed) = .empty;
                var places: std.ArrayList(Offered) = .empty;
                for (shown.windows) |*w| try sim.sortOffered(a, w, w.actions, &fresh, &quits, &places);
                try sim.sortOffered(a, null, shown.app_actions, &fresh, &quits, &places);
                sim.shuffle(Aimed, fresh.items);
                for (fresh.items) |x| if (try sim.trySend(shown, x.window, x.action)) |sent| return sent;
                if (quits.items.len != 0 and sim.random().uintLessThan(u32, quit_weight) == 0) {
                    sim.shuffle(Aimed, quits.items);
                    for (quits.items) |x| if (try sim.trySend(shown, x.window, x.action)) |sent| return sent;
                }
                if (places.items.len == 0) return false;
                const place = if (places.items.len == 1) places.items[0] else sim.choose(Offered, places.items);
                sim.shuffle(M.Action, place.actions);
                for (place.actions[0..@min(5, place.actions.len)]) |action| {
                    if (try sim.trySend(shown, place.window, action)) |sent| return sent;
                }
                return false;
            }

            /// Sorts the actions `actions` offered in the window `w`, or by the app for null, but
            /// those the session leaves out (`Swarm`): those an exploration wants first into
            /// `fresh`, those that quit, which a session through a host sends whatever it leaves
            /// out, into `quits`, and the others as a place of `places`, where there are some.
            fn sortOffered(
                sim: *Simulator,
                a: Allocator,
                w: ?*const OpenWindow,
                actions: []const M.Action,
                fresh: *std.ArrayList(Aimed),
                quits: *std.ArrayList(Aimed),
                places: *std.ArrayList(Offered),
            ) Allocator.Error!void {
                const view: ?M.View = if (w) |open| if (open.top()) |top| top.view else null else null;
                var others: std.ArrayList(M.Action) = .empty;
                for (actions) |action| {
                    // A session through a host draws its quit apart from the features.
                    const quits_hosted = sim.hosted and defOf(w, action).?.do == .quit;
                    if (!quits_hosted and !sim.keepsAction(action)) continue;
                    if (sim.exploring()) if (view) |v| if (sim.wants(v, action)) {
                        try fresh.append(a, .{ .window = w, .action = action });
                        continue;
                    };
                    if (defOf(w, action).?.do != .quit) {
                        try others.append(a, action);
                    } else if (sim.hosted) try quits.append(a, .{ .window = w, .action = action });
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
                const shown = try sim.shownNow() orelse return false;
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
                    if (sim.formToFill(w)) |f| break .{ .window = w, .form = f };
                } else null;
                const whole = sim.exploring() and
                    sim.random().uintLessThan(u8, 4) < @as(u8, if (missing == null) 1 else 3);
                const chosen = missing orelse sim.choose(Open, forms.items);
                switch (chosen.form) {
                    inline else => |form| {
                        const F = @FieldType(M.Fields, @tagName(form));
                        if (F == void) return false;
                        const info = @typeInfo(F).@"struct";
                        if (info.field_names.len == 0) return false;
                        // One field changes, or every one; a field that must be there is sent
                        // with it. Of a whole form, a field with nothing to pick is left out.
                        const at = if (whole) 0 else sim.random().uintLessThan(usize, info.field_names.len);
                        var fields: F = undefined;
                        inline for (info.field_names, info.field_types, 0..) |name, Field, i| {
                            const optional = @typeInfo(Field) == .optional;
                            const Child = if (optional) @typeInfo(Field).optional.child else Field;
                            @field(fields, name) = if (optional and !whole and i != at)
                                null
                            else
                                sim.typedText(Child, .{ .form = form }, name, chosen.window) catch |e| switch (e) {
                                    error.NoValue => if (optional and whole) null else return false,
                                    else => |other| return other,
                                };
                        }
                        return sim.edit(atOf(shown, chosen.window), @unionInit(M.Fields, @tagName(form), fields));
                    },
                }
            }

            /// A value for a form field: text a validator may refuse for a
            /// string, otherwise a value of the field's type.
            fn typedText(
                sim: *Simulator,
                comptime T: type,
                place: Place,
                name: []const u8,
                window: ?*const OpenWindow,
            ) GenError!T {
                if (T != []const u8) return sim.value(T, place, name, window, 0);
                if (try sim.picked(T, place, name, window)) |text| return text;
                return sim.choose([]const u8, &.{ "", "topic", "two words", long_text });
            }

            /// Messages a correct shell would not send, to a window with a view open. They must be
            /// rejected and change nothing, but for a submit whose form is not valid, which the form
            /// refuses. An action of the app's is checked against no revision, so none is sent stale.
            fn pickMisuse(sim: *Simulator) Err!bool {
                const a = sim.scratch.allocator();
                const shown = try sim.shownNow() orelse return false;
                var viewed: std.ArrayList(*const OpenWindow) = .empty;
                for (shown.windows) |*w| if (w.top() != null) try viewed.append(a, w);
                if (viewed.items.len == 0) return false;
                const w = if (viewed.items.len == 1) viewed.items[0] else sim.choose(*const OpenWindow, viewed.items);
                const at = atOf(shown, w);
                const view = w.top().?.view;
                var unavailable: std.ArrayList(M.Action) = .empty;
                for (try actionsOf(a, view)) |action| {
                    if (!contains(w.actions, action)) try unavailable.append(a, action);
                }
                var own: std.ArrayList(M.Action) = .empty;
                for (w.actions) |action| if (!findAccepted(view, action).?.app) try own.append(a, action);
                var kinds: std.ArrayList(Misuse) = .empty;
                if (unavailable.items.len != 0) try kinds.append(a, .unavailable);
                if (own.items.len != 0) try kinds.append(a, .stale);
                if (w.actions.len != 0) try kinds.append(a, .payload);
                if (kinds.items.len == 0) return false;
                switch (sim.choose(Misuse, kinds.items)) {
                    .unavailable => return sim.misuse(at, .unavailable, sim.choose(M.Action, unavailable.items), .none),
                    .stale => return sim.misuse(at, .stale, sim.choose(M.Action, own.items), .none),
                    .payload => {
                        // No payload for an action that takes one, and another action's for one that takes none.
                        const action = sim.choose(M.Action, w.actions);
                        if (findAction(view, action).?.payload != 0) return sim.misuse(at, .payload, action, .none);
                        inline for (@typeInfo(M.Payload).@"union".field_names) |name| {
                            const T = @FieldType(M.Payload, name);
                            if (T != void)
                                return sim.misuse(at, .payload, action, @unionInit(M.Payload, name, typed.blank(T)));
                        }
                        return false;
                    },
                }
            }

            /// Does the simulator fail an effect with the error? Not with one
            /// no effect ends with (`M.reportable`), and not with `Cancelled`,
            /// which an effect ends with when the simulator cancels its call.
            fn reportable(name: M.Error) bool {
                return name != .Cancelled and M.reportable(name);
            }

            fn pickFail(sim: *Simulator, index: usize) Err!bool {
                const a = sim.scratch.allocator();
                const op = sim.held.items[index].request.call.op;
                // The errors with a route of their own here, then one of the others.
                var names: std.ArrayList(M.Error) = .empty;
                for ([_][]const m.ErrorRoute{ tables.operations[@backingInt(op)].errors, tables.errors }) |routes| {
                    for (routes) |route| {
                        const name: M.Error = @fromBackingInt(@intCast(route.@"error" orelse continue));
                        if (!reportable(name)) continue;
                        if (std.mem.indexOfScalar(M.Error, names.items, name) != null) continue;
                        try names.append(a, name);
                    }
                }
                var others: std.ArrayList(M.Error) = .empty;
                for (std.enums.values(M.Error)) |name| {
                    if (!reportable(name) or name == .Internal) continue;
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
                            return sim.fail(sim.refOf(index), sim.choose(M.Error, untried.items), sim.leftSeed());
                    }
                }
                if (others.items.len != 0) try names.append(a, sim.choose(M.Error, others.items));
                if (names.items.len == 0) return false;
                return sim.fail(sim.refOf(index), sim.choose(M.Error, names.items), sim.leftSeed());
            }

            // ---- running steps (each returns false if it doesn't apply now) ----

            fn runStep(sim: *Simulator, step: Step) Err!bool {
                return switch (step) {
                    .start => |seed| sim.start(seed),
                    .send => |s| sim.send(s.window, s.action, s.payload),
                    .edit => |e| if (has_forms) sim.edit(e.window, e.fields) else false,
                    .misuse => |s| sim.misuse(s.window, s.kind, s.action, s.payload),
                    .finish => |ref| sim.finish(ref),
                    .fail => |s| if (has_operations) sim.fail(s.ref, s.error_name, s.seed) else false,
                    .progress => |s| if (has_operations) sim.progress(s.ref, s.seed) else false,
                    .cancel => |s| if (has_operations) sim.cancel(s.ref, s.seed) else false,
                    .task => |t| if (has_tasks) sim.task(t.window, t.task) else false,
                    .change => |seed| sim.change(seed),
                    .post => |p| if (has_sources) sim.post(p.source, p.k, p.seed) else false,
                    .late => |s| if (has_operations) sim.lateReport(s.ref, s.late, s.seed) else false,
                };
            }

            fn start(sim: *Simulator, seed: u64) Err!bool {
                sim.world.vtable.begin(sim.world.ptr, seed) catch |e| return sim.hookFailed("begin", e);
                try sim.begin(.{ .start = seed });
                try sim.did("start", try sim.drive(sim.rt.start()), true);
                return true;
            }

            /// Sends `action` with `payload` to the window `at`, or to the app for null, where it
            /// is offered there.
            fn send(sim: *Simulator, at: ?WindowAt, action: M.Action, payload: M.Payload) Err!bool {
                const a = sim.scratch.allocator();
                const shown = try sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (at) |x| windowAt(shown, x) orelse return false else null;
                if (!contains(if (w) |open| open.actions else shown.app_actions, action)) return false;
                try sim.begin(.{ .send = .{ .window = at, .action = action, .payload = payload } });
                const text = switch (payload) {
                    inline else => |case| try show(a, case),
                };
                const what = try a.print("send {t} {s}{s}", .{ action, text, try whereTo(a, w) });
                const where = try placeOf(a, w);
                // An action of the app's is checked against no revision.
                const id: ?u64 = if (w) |open| open.id else null;
                const revision: ?u64 = if (w) |open| open.revision else null;
                if (sim.session) |s| {
                    const input: Rt.Input = .{ .send = .{
                        .window = id,
                        .action = action,
                        .payload = payload,
                        .revision = revision,
                    } };
                    return s.queue(input, .{
                        .expect = .taken,
                        .says = try a.print("{t} was available in {s} but rejected", .{ action, where }),
                        .what = what,
                    });
                }
                const ev = try sim.drive(sim.rt.sendAny(id, action, payload, revision));
                const reason = try whyRejected(a, ev);
                if (reason == null) if (w) |open| if (open.top()) |top| {
                    sim.reach(.{ .action = .{ .view = top.view, .action = action } });
                };
                try sim.did(what, ev, true);
                if (reason) |why|
                    return sim.violate("{t} was available in {s} but rejected: {s}", .{ action, where, why });
                return true;
            }

            /// Edits the form of an open view of the window `at`, whose close doesn't wait.
            fn edit(sim: *Simulator, at: WindowAt, fields: M.Fields) Err!bool {
                if (comptime !has_forms) unreachable;
                const a = sim.scratch.allocator();
                const shown = try sim.shownNow() orelse return false;
                const w = windowAt(shown, at) orelse return false;
                const form = std.meta.activeTag(fields);
                const open = for (w.stack) |*v| {
                    if (M.formOf(v.view) == form) break true;
                } else false;
                if (!open or w.closing) return false;
                const quitting = sim.rt.quitting();
                try sim.begin(.{ .edit = .{ .window = at, .fields = fields } });
                const text = switch (fields) {
                    inline else => |x| try show(a, x),
                };
                const what = try a.print("edit {t} {s}{s}", .{ form, text, try whereTo(a, w) });
                if (sim.session) |s| {
                    return s.queue(.{ .edit = .{ .window = w.id, .fields = fields, .revision = w.revision } }, .{
                        .expect = if (quitting) .busy else .taken,
                        .says = try a.print("an edit of the open form {t} was rejected", .{form}),
                        .what = what,
                    });
                }
                const ev = sim.rt.edit(w.id, fields, w.revision);
                const reason = try whyRejected(a, ev);
                if (quitting) return sim.refusedWhileQuitting(what, ev, shown);
                if (sim.explorer != null and sim.replaying == null and ev == .shown) if (ev.shown.window(w.id)) |after| {
                    if (after.form) |f| if (after.top()) |top| {
                        const count = &sim.invalid_edits[@backingInt(top.view)];
                        if (f.form() == form and !f.valid) count.* +|= 1;
                    };
                };
                try sim.did(what, ev, true);
                if (reason) |why| return sim.violate("an edit of the open form {t} was rejected: {s}", .{ form, why });
                return true;
            }

            fn misuse(sim: *Simulator, at: WindowAt, kind: Misuse, action: M.Action, payload: M.Payload) Err!bool {
                const a = sim.scratch.allocator();
                const shown = try sim.shownNow() orelse return false;
                const w = windowAt(shown, at) orelse return false;
                const view = (w.top() orelse return false).view;
                const info = findAccepted(view, action) orelse return false;
                if (contains(w.actions, action) == (kind == .unavailable)) return false;
                if (kind == .stale and info.app) return false;
                try sim.begin(.{ .misuse = .{ .window = at, .kind = kind, .action = action, .payload = payload } });
                const revision = w.revision - @intFromBool(kind == .stale);
                if (sim.session) |s| return s.queue(.{ .send = .{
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
                const ev = try sim.drive(sim.rt.sendAny(w.id, action, payload, revision));
                if (kind == .unavailable and ev == .shown) {
                    // A submit whose form is not valid, which nothing else keeps out, is the form's to
                    // refuse: the top view is shown again, its form counts the submit, and nothing runs.
                    // What the event says is read before `did` shows the view again.
                    const now = ev.shown.window(w.id);
                    const same_view = if (now) |open| open.revision == w.revision else false;
                    const after = if (now) |open| open.form else null;
                    try sim.did("misuse (unavailable): refused by its form", ev, true);
                    const before = w.form orelse
                        return sim.violate("{t} has no form to refuse a submit", .{action});
                    if (!info.def.valid_form or before.valid)
                        return sim.violate("{t}, not available, was not rejected", .{action});
                    const counted = if (after) |f|
                        f.form() == before.form() and f.refused == before.refused + 1
                    else
                        false;
                    if (!same_view or !counted or sim.rt.waiting(w.id) != null)
                        return sim.violate("a submit the form refused did more than count it: {t}", .{action});
                    return true;
                }
                const was_rejected = ev == .rejected and ev.rejected.reason == switch (kind) {
                    .stale => RejectedReason.stale,
                    .payload => .wrong_payload,
                    .unavailable => ev.rejected.reason, // busy or not available
                };
                try sim.did(try a.print("misuse ({t})", .{kind}), ev, false);
                if (!was_rejected) return sim.violate("a {t} message was not rejected as one", .{kind});
                const after = try sim.shownNow();
                if (after == null or !typed.eql(after.?.*, shown.*))
                    return sim.violate("a rejected {t} message changed what is shown", .{kind});
                try sim.check(after);
                return true;
            }

            fn finish(sim: *Simulator, ref: Ref) Err!bool {
                if (comptime !has_operations) return false;
                const a = sim.scratch.allocator();
                const index = sim.heldIndex(ref) orelse return false;
                if (!sim.answers(sim.held.items[index])) return false;
                try sim.begin(.{ .finish = ref });
                const h = sim.held.orderedRemove(index);
                defer sim.freeHeld(h);
                // In a hosted session it is the shell that runs the effect and reports its outcome.
                if (sim.session) |s| {
                    const key: Key = .{ .id = h.request.call.id, .step = h.request.step };
                    try s.runAsShell(h.request, s.stopped.contains(key));
                    return true;
                }
                const outcome = try sim.execute(h);
                const call = &h.request.call;
                const effect = h.request.waitsFor().?;
                sim.effectEnded(effect, outcome);
                const what = switch (outcome) {
                    .result => try a.print("finish {t} {t} #{d}", .{ call.op, effect, call.id }),
                    .failure => |e| try a.print("finish {t} {t} #{d} with {t}", .{ call.op, effect, call.id, e.name }),
                };
                try sim.did(what, try sim.drive(try sim.resolve(h, outcome)), true);
                return true;
            }

            fn fail(sim: *Simulator, ref: Ref, error_name: M.Error, seed: u64) Err!bool {
                if (comptime !has_operations) return false;
                const a = sim.scratch.allocator();
                const index = sim.heldIndex(ref) orelse return false;
                const held = sim.held.items[index];
                const world = sim.world;
                const failed = world.vtable.fail(held.arena.allocator(), world.ptr, held.request, error_name) catch |e|
                    return sim.hookFailed("fail", e);
                const err = failed orelse return false;
                try sim.begin(.{ .fail = .{ .ref = ref, .error_name = error_name, .seed = seed } });
                const h = sim.held.orderedRemove(index);
                defer sim.freeHeld(h);
                try sim.askLeft(h, err, seed);
                const call = &h.request.call;
                const effect = h.request.waitsFor().?;
                if (sim.hosted) sim.reach(.{ .asked = effect });
                sim.effectEnded(effect, .{ .failure = err });
                const what = try a.print("fail {t} {t} #{d} with {t}", .{ call.op, effect, call.id, err.name });
                // In a hosted session its executor returns the failure in place of running it,
                // or the session reports it as the shell.
                if (sim.session) |s| {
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
                try sim.did(what, try sim.drive(try sim.resolve(h, .{ .failure = err })), true);
                return true;
            }

            fn progress(sim: *Simulator, ref: Ref, seed: u64) Err!bool {
                if (comptime !has_effects) return false;
                const a = sim.scratch.allocator();
                const index = sim.heldIndex(ref) orelse return false;
                const held = sim.held.items[index].request;
                const call = &held.call;
                if (!sim.inFlight(call.id)) return false;
                const shown = try sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (call.window) |made_in| shown.window(made_in.id) else null;
                // The data comes from the step's own seed, so a replay sends the same.
                const outer = sim.prng;
                sim.prng = .init(seed);
                defer sim.prng = outer;
                const data: M.Progress = switch (held.waitsFor().?) {
                    inline else => |effect| blk: {
                        const T = M.ProgressOf(effect);
                        const made = sim.value(T, .{ .progress = effect }, "", w, 0) catch |e| switch (e) {
                            error.NoValue => return false,
                            else => |other| return other,
                        };
                        break :blk @unionInit(M.Progress, @tagName(effect), made);
                    },
                };
                try sim.begin(.{ .progress = .{ .ref = ref, .seed = seed } });
                const what = try a.print("progress #{d}", .{call.id});
                // In a hosted session the shell reports the progress of its effect.
                if (sim.session) |s| {
                    const input: Rt.Input = .{ .progress = .{ .id = call.id, .step = held.step, .data = data } };
                    return s.queue(input, .{ .expect = .any, .what = what });
                }
                try sim.did(what, sim.rt.progress(call.id, held.step, data), true);
                return true;
            }

            /// Reports for a step its call has left, the passed step `ref`, as `late` says:
            /// the runtime must refuse it as stale, and nothing it shows changes.
            fn lateReport(sim: *Simulator, ref: Ref, late: Late, seed: u64) Err!bool {
                if (comptime !has_effects) return false;
                const a = sim.scratch.allocator();
                sim.prunePassed();
                const p = sim.passed.items[sim.passedIndex(ref) orelse return false];
                const shown = try sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (p.window) |id| shown.window(id) else null;
                // The data comes from the step's own seed, so a replay sends the same.
                const outer = sim.prng;
                sim.prng = .init(seed);
                defer sim.prng = outer;
                const data: ?M.Progress = if (late != .progress) null else switch (p.effect) {
                    inline else => |effect| blk: {
                        const T = M.ProgressOf(effect);
                        const made = sim.value(T, .{ .progress = effect }, "", w, 0) catch |e| switch (e) {
                            error.NoValue => return false,
                            else => |other| return other,
                        };
                        break :blk @unionInit(M.Progress, @tagName(effect), made);
                    },
                };
                try sim.begin(.{ .late = .{ .ref = ref, .late = late, .seed = seed } });
                const failure: Outcome = .{ .failure = .{ .name = .Internal, .cause = "simulated late" } };
                const what = try a.print("late {t} of {t} {t} #{d} step {d}", .{ late, p.op, p.effect, p.id, p.step });
                // In a hosted session the shell reports it, and the host hands the shell no event
                // of a report refused as stale: the session holds it, and counts its point, where
                // the runtime tells its recorder what the message led to (`ledHosted`).
                if (sim.session) |s| {
                    const input: Rt.Input = switch (late) {
                        .outcome => .{ .resolve = .{ .id = p.id, .step = p.step, .outcome = p.outcome } },
                        .failure => .{ .resolve = .{ .id = p.id, .step = p.step, .outcome = failure } },
                        .progress => .{ .progress = .{ .id = p.id, .step = p.step, .data = data.? } },
                    };
                    return s.queue(input, .{ .expect = .any, .what = what });
                }
                const ev = try sim.drive(switch (late) {
                    .outcome => sim.rt.resolve(p.id, p.step, p.outcome),
                    .failure => sim.rt.resolve(p.id, p.step, failure),
                    .progress => sim.rt.progress(p.id, p.step, data.?),
                });
                const refused = ev == .rejected and ev.rejected.reason == .stale;
                try sim.did(what, ev, false);
                if (!refused) return sim.violate("a report for a step its call had left was not refused as stale", .{});
                const after = try sim.shownNow();
                if (after == null or !typed.eql(after.?.*, shown.*))
                    return sim.violate("a report for a step its call had left changed what is shown", .{});
                sim.reach(.{ .stale = p.effect });
                try sim.check(after);
                return true;
            }

            /// The executor gives a held effect up at once: it ends with
            /// `Cancelled`, which the call's `step` is handed.
            fn cancel(sim: *Simulator, ref: Ref, seed: u64) Err!bool {
                if (comptime !has_operations) return false;
                const a = sim.scratch.allocator();
                const index = sim.heldIndex(ref) orelse return false;
                const id = sim.held.items[index].request.call.id;
                if (!sim.inFlight(id) or !sim.held.items[index].request.cancellable) return false;
                try sim.begin(.{ .cancel = .{ .ref = ref, .seed = seed } });
                // While a quit waits, or a close of the call's window, the executors of the calls
                // it waits for were told to stop, and the runtime takes no cancel of one: the
                // executor of a call that can be cancelled gives up at once.
                const quitting = sim.rt.quitting() or sim.rt.isClosing(id);
                // In a hosted session the executor gives up in place of running the effect, and
                // the cancel goes to the host.
                if (sim.session) |s| {
                    const h = sim.held.orderedRemove(index);
                    defer sim.freeHeld(h);
                    const cause = try a.print("{t} was cancelled", .{h.request.call.op});
                    const failure: OpError = .{ .name = .Cancelled, .cause = cause };
                    try sim.askLeft(h, failure, seed);
                    sim.reach(.{ .asked = h.request.waitsFor().? });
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
                const marked = if (quitting) sim.rt.refresh() else sim.rt.cancel(id);
                const reason = try whyRejected(a, marked);
                const ev = if (marked != .shown) marked else blk: {
                    const h = sim.held.orderedRemove(index);
                    defer sim.freeHeld(h);
                    const cause = try a.print("{t} was cancelled", .{h.request.call.op});
                    const failure: OpError = .{ .name = .Cancelled, .cause = cause };
                    try sim.askLeft(h, failure, seed);
                    const cancelled: Outcome = .{ .failure = failure };
                    sim.effectEnded(h.request.waitsFor().?, cancelled);
                    break :blk try sim.drive(try sim.resolve(h, cancelled));
                };
                try sim.did(try a.print("cancel #{d}", .{id}), ev, true);
                if (reason) |why|
                    return sim.violate("cancelling a cancellable request in flight was rejected: {s}", .{why});
                return true;
            }

            /// The world is told what the held effect `h` left, which ends with `failure`, before
            /// the call is handed it: from a generator of the step's own `seed`.
            /// The seed of a step that fails or cancels an effect, which drives the world's `left`:
            /// drawn only for a world that has the hook, so one without it takes the course it
            /// takes without the hook.
            fn leftSeed(sim: *Simulator) u64 {
                return if (sim.world.leaves) sim.random().int(u64) else 0;
            }

            fn askLeft(sim: *Simulator, h: *Held, failure: OpError, seed: u64) Err!void {
                try sim.handCalls();
                var prng: std.Random.DefaultPrng = .init(seed);
                const world = sim.world;
                world.vtable.left(h.arena.allocator(), world.ptr, h.request, failure, prng.random()) catch |e|
                    return sim.hookFailed("left", e);
            }

            /// Starts `which` in a window of its kind with a view open, or in none for a task of
            /// the app. False where there is no such window.
            fn pickTask(sim: *Simulator, which: M.Task) Err!bool {
                if (comptime !has_tasks) unreachable;
                const a = sim.scratch.allocator();
                const shown = try sim.shownNow() orelse return false;
                const kind = M.kindOfTask(which) orelse return sim.task(null, which);
                var of_kind: std.ArrayList(*const OpenWindow) = .empty;
                for (shown.windows) |*w| if (w.kind == kind and w.top() != null) try of_kind.append(a, w);
                if (of_kind.items.len == 0) return false;
                const w = if (of_kind.items.len == 1) of_kind.items[0] else sim.choose(*const OpenWindow, of_kind.items);
                return sim.task(atOf(shown, w), which);
            }

            /// Starts `which` in the window `at` with a view open, or in none for null. A task of
            /// the app starts once the session shows something (`waitsUnseen`).
            fn task(sim: *Simulator, at: ?WindowAt, which: M.Task) Err!bool {
                if (comptime !has_tasks) unreachable;
                const shown = try sim.shownNow() orelse return false;
                const w: ?*const OpenWindow = if (at) |x| windowAt(shown, x) orelse return false else null;
                if (w) |open| {
                    if (open.top() == null) return false;
                } else if (waitsUnseen(shown)) return false;
                const id: ?u64 = if (w) |open| open.id else null;
                const what = try sim.scratch.allocator().print("task {t}{s}", .{
                    which,
                    try whereTo(sim.scratch.allocator(), w),
                });
                if (sim.session) |s| {
                    try sim.begin(.{ .task = .{ .window = at, .task = which } });
                    const input: Rt.Input = .{ .start_task = .{ .window = id, .task = which } };
                    return s.queue(input, .{ .expect = .any, .what = what });
                }
                const before = if (sim.rt.quitting()) shown else null;
                try sim.begin(.{ .task = .{ .window = at, .task = which } });
                const running = sim.callOfTask(which, id);
                const ev = try sim.drive(sim.rt.startTask(id, which));
                if (before) |earlier| return sim.refusedWhileQuitting(what, ev, earlier);
                if (ev != .rejected) sim.reach(.{ .task = which });
                try sim.did(what, ev, true);
                return sim.startedWhileRunning(which, id, running, ev);
            }

            /// A start of `task` in the window `window`, or in none for null, led to `ev`, while
            /// the call `running` of it ran there, if one did: a task that runs once more is never
            /// refused as `already_running`, and a start of it taken marks that call.
            fn startedWhileRunning(sim: *Simulator, which: M.Task, window: ?u64, running: ?u64, ev: Event) Err!bool {
                if (!runsOnceMore(which)) return true;
                if (ev == .rejected and ev.rejected.reason == .already_running)
                    return sim.violate("{t} runs once more, but a start of it was refused as running", .{which});
                if (running) |id| if (ev != .rejected and sim.inFlight(id)) try sim.markCall(which, id, window);
                return true;
            }

            /// The call `id` of `which`, in the window `window` or in none, was marked.
            fn markCall(sim: *Simulator, which: M.Task, id: u64, window: ?u64) Allocator.Error!void {
                if (comptime !has_any_tasks) unreachable;
                for (sim.marked.items) |x| if (x.id == id) return;
                try sim.marked.append(sim.gpa, .{ .task = which, .id = id, .window = window });
            }

            /// In a hosted session, or its replay: the message `told` names led to `ev`, and
            /// `started` are the calls that asked for an effect in it. It reads no runtime. What
            /// the message reached is counted here, as where the simulator sends it: an action
            /// taken in a view that offered it, a task started, a notification taken, and a
            /// report for a step its call had left, refused as stale. A host hands the shell no
            /// event of such a report, nor of a task that can't start now, so what holds for them
            /// is held here: a start of a task that runs once more is never refused as
            /// `already_running` (`startedWhileRunning`), and the runtime takes one outcome of a
            /// step and no second.
            fn ledHosted(sim: *Simulator, ev: Event, started: []const *const Request) Err!void {
                if (comptime has_effects) for (started) |asks| {
                    try sim.asked.put(sim.gpa, .{ .id = asks.call.id, .step = asks.step }, asks.waitsFor().?);
                };
                const taken = ev != .rejected;
                const stale = ev == .rejected and ev.rejected.reason == .stale;
                switch (sim.told.message) {
                    .send => |sent| if (taken) if (sent) |point| sim.reach(point),
                    .notify => |kind| if (taken) sim.reach(.{ .notification = kind }),
                    .start => |t| {
                        if (comptime !has_any_tasks) unreachable;
                        if (taken) sim.reach(.{ .task = t.task });
                        if (runsOnceMore(t.task) and !taken and ev.rejected.reason == .already_running)
                            return sim.violate("{t} runs once more, but a start of it was refused as running", .{
                                t.task,
                            });
                    },
                    .resolve => |r| {
                        if (comptime !has_effects) unreachable;
                        const key: Key = .{ .id = r.id, .step = r.step };
                        if (stale) return sim.reachedLate(key);
                        if (!taken) return;
                        if ((try sim.resolved.getOrPut(sim.gpa, key)).found_existing) return sim.violate(
                            "the runtime took a second outcome of step {d} of #{d}, which its call had left",
                            .{ r.step, r.id },
                        );
                    },
                    .progress => |key| if (stale) sim.reachedLate(key),
                    .cancel, .other => {},
                }
            }

            /// A report for the step `key`, which its call had left, was refused as stale.
            fn reachedLate(sim: *Simulator, key: Key) void {
                if (comptime !has_effects) unreachable;
                if (sim.asked.get(key)) |effect| sim.reach(.{ .stale = effect });
            }

            /// In a hosted session, or its replay: the message `told` names showed `ev`, the last
            /// of those the runtime handled since the last event. A start the probe told was taken
            /// while a call of its task ran marks that call; the marks are then held against the
            /// runtime as where the simulator sends a message (`endedMarked`), with the tasks the
            /// probe told were run once more since the last event.
            fn shownHosted(sim: *Simulator, ev: Event) Allocator.Error!void {
                if (comptime !has_any_tasks) return;
                defer sim.told.once_more = @splat(false);
                if (ev != .shown) return;
                switch (sim.told.message) {
                    .start => |s| if (sim.told.while_running[@backingInt(s.task)]) mark: {
                        // A task of a kind starts in the window the message names, or in that of
                        // the run that posted it.
                        const window: ?u64 = if (M.kindOfTask(s.task) == null)
                            null
                        else if (s.run) |of_run| (sim.rt.runOf(of_run) orelse break :mark).window else s.window;
                        if (sim.callOfTask(s.task, window)) |id| try sim.markCall(s.task, id, window);
                    },
                    else => {},
                }
                sim.endedMarked(ev, &sim.told.once_more);
            }

            /// While a quit waited, a message other than a report of a call was sent: the runtime
            /// must refuse it as `busy`, and nothing it shows may change.
            fn refusedWhileQuitting(sim: *Simulator, what: []const u8, ev: Event, before: *const Shown) Err!bool {
                try sim.did(what, ev, false);
                if (ev != .rejected or ev.rejected.reason != .busy)
                    return sim.violate("{s} was taken while a quit waited", .{what});
                const after = try sim.shownNow();
                if (after == null or !typed.eql(after.?.*, before.*))
                    return sim.violate("{s}, refused while a quit waited, changed what is shown", .{what});
                try sim.check(after);
                return true;
            }

            /// The world changes from outside, as its `disturb` says: a step if it changed, which
            /// notifies the core if `disturb` says with what. Nothing if it didn't change, or while
            /// the session shows nothing yet (`waitsUnseen`).
            fn change(sim: *Simulator, seed: u64) Err!bool {
                const a = sim.scratch.allocator();
                if (waitsUnseen(try sim.shownNow() orelse return false)) return false;
                try sim.handCalls();
                var prng: std.Random.DefaultPrng = .init(seed);
                const disturbed = sim.world.vtable.disturb(a, sim.world.ptr, prng.random()) catch |e|
                    return sim.hookFailed("disturb", e);
                if (disturbed != .unchanged) if (sim.session) |s| try s.record(.{ .change = seed });
                switch (disturbed) {
                    .unchanged => return false,
                    .changed => {
                        // The core is sent nothing: what it shows is read again, and checked
                        // against the world that changed behind it.
                        try sim.begin(.{ .change = seed });
                        sim.reach(.changed);
                        if (sim.session) |s| {
                            try s.logLine("change");
                            try s.checkNow();
                            return true;
                        }
                        try sim.did("change", sim.rt.refresh(), true);
                    },
                    .notified => |notification| {
                        const kind = std.meta.activeTag(notification);
                        if (sim.session) |s| {
                            try sim.begin(.{ .change = seed });
                            return s.queue(.{ .notify = notification }, .{
                                .expect = if (sim.rt.quitting()) .busy else .taken,
                                .says = try a.print("the notification {t} was rejected", .{kind}),
                                .what = try a.print("change, notify {t}", .{kind}),
                            });
                        }
                        const before = if (sim.rt.quitting()) try sim.shownNow() else null;
                        try sim.begin(.{ .change = seed });
                        const ev = try sim.drive(sim.rt.notify(notification));
                        if (before) |shown|
                            return sim.refusedWhileQuitting(try a.print("change, notify {t}", .{kind}), ev, shown);
                        const reason = try whyRejected(a, ev);
                        if (reason == null) sim.reach(.{ .notification = kind });
                        try sim.did(try a.print("change, notify {t}", .{kind}), ev, true);
                        if (reason) |why| return sim.violate("the notification {t} was rejected: {s}", .{ kind, why });
                    },
                }
                return true;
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
                    try sim.handCalls();
                    var prng: std.Random.DefaultPrng = .init(seed);
                    const said = sim.world.vtable.post(a, sim.world.ptr, on, prng.random()) catch |e|
                        return sim.hookFailed("post", e);
                    if (sim.session) |s| try s.record(.{ .post = .{ .run = on.id, .seed = seed } });
                    break :blk said orelse return false;
                };
                try sim.begin(.{ .post = .{ .source = source, .k = k, .seed = seed } });
                if (sim.session) |s| switch (posted) {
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
                };
                switch (posted) {
                    .notification => |notification| {
                        const kind = std.meta.activeTag(notification);
                        const ev = try sim.drive(sim.rt.post(on.id, notification));
                        const reason = try whyRejected(a, ev);
                        if (reason == null) sim.reach(.{ .notification = kind });
                        try sim.did(try a.print("post {t} #{d} {t}", .{ source, on.id, kind }), ev, true);
                        if (reason) |why|
                            return sim.violate("{t} posted {t} for a run that is on, but it was rejected: {s}", .{
                                source,
                                kind,
                                why,
                            });
                    },
                    .task => |started| {
                        // A task of a kind starts in the window of the run, one of the app in none.
                        const in: ?u64 = if (M.kindOfTask(started) == null) null else on.window;
                        const running = sim.callOfTask(started, in);
                        const ev = try sim.drive(sim.rt.postTask(on.id, started));
                        const refused = ev == .rejected and switch (ev.rejected.reason) {
                            // A task that can't start now doesn't.
                            .busy, .not_available, .already_running => false,
                            else => true,
                        };
                        const reason = try whyRejected(a, ev);
                        if (ev != .rejected) sim.reach(.{ .task = started });
                        try sim.did(try a.print("post {t} #{d} task {t}", .{ source, on.id, started }), ev, true);
                        const refusal = "{t} started {t} for a run that is on, but it was rejected: {s}";
                        if (refused) return sim.violate(refusal, .{ source, started, reason.? });
                        return sim.startedWhileRunning(started, in, running, ev);
                    },
                }
                return true;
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
                if (T == []const u8) return sim.choose(T, picks);
                return @intCast(sim.choose(i64, picks));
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
                switch (@typeInfo(T)) {
                    .bool => return r.boolean(),
                    .int => return r.intRangeAtMost(T, 0, 5),
                    .float => return @floatFromInt(r.intRangeAtMost(u8, 0, 5)),
                    .@"enum" => |e| return @fromBackingInt(@intCast(r.uintLessThan(usize, e.field_names.len))),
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

            /// A message was sent and `ev` is what the runtime made of it.
            fn did(sim: *Simulator, what: []const u8, ev: Event, check_after: bool) Err!void {
                // The simulator reads the runs that are on from the runtime: what it turned on and off
                // is taken, as a host takes it, and reaches points through the probe.
                _ = sim.rt.takeSources();
                const a = sim.record.allocator();
                try sim.log.append(a, try a.dupe(u8, what));
                sim.finished = ev == .finished;
                var line: std.ArrayList(u8) = .empty;
                try line.print(a, "{s} -> {t}", .{ what, ev });
                if (ev == .shown) try sim.remember(ev.shown);
                if (ev == .shown or ev == .rejected) try line.appendSlice(a, sim.last_views.items);
                if (ev == .rejected) try line.print(a, ": {t} ({s})", .{ ev.rejected.reason, ev.rejected.detail });
                try sim.trace.append(a, line.items);
                if (sim.explorer) |ex| {
                    // Each window with a view open ends the message with the actions its top view
                    // offers there.
                    var end: Explorer.End = .{ .shows = !sim.finished and sim.rt.availableActions(null).len != 0 };
                    var available: std.ArrayList(u32) = .empty;
                    if (!sim.finished) for (sim.rt.windows(sim.scratch.allocator())) |ref| {
                        const top = sim.rt.top(ref.id) orelse continue;
                        end.shows = true;
                        const here = try a.dupe(M.Action, sim.rt.availableActions(ref.id));
                        ex.saw(top.view, here);
                        var values: [inputs.len]u32 = undefined;
                        valuesOf(sim.rt, ref.id, top, &values);
                        ex.sawValues(&values);
                        for (here) |action| {
                            const i = pointIndex(.{ .action = .{ .view = top.view, .action = action } }) orelse continue;
                            try available.append(a, @intCast(i));
                        }
                    };
                    end.available = available.items;
                    while (ex.ends.items.len < sim.steps.items.len) try ex.ends.append(ex.gpa, .{});
                    ex.ends.items[sim.steps.items.len - 1] = end;
                }
                if (ev == .failed)
                    return sim.violate("the machine failed: {t} — {s}", .{ ev.failed.reason, ev.failed.cause });
                // A marked call may have ended without a report of its effect: a message refused
                // ends none.
                if (!sim.hosted) {
                    if (ev != .rejected) sim.endedMarked(ev, &sim.told.once_more);
                    sim.told.once_more = @splat(false);
                }
                defer sim.not_run = null;
                if (check_after and ev != .finished) try sim.check(try sim.shownNow());
                try sim.reachedNamed();
            }

            /// What is shown now, every open window, copied; null after the session finished.
            fn shownNow(sim: *Simulator) Err!?*const Shown {
                // A hosted session reads what the last shown event showed, which is what the
                // runtime shows while the core thread hands it an event.
                if (sim.session) |s| {
                    const last = s.last orelse return null;
                    const copy = try sim.scratch.allocator().create(Shown);
                    copy.* = typed.clone(sim.scratch.allocator(), last.*);
                    return copy;
                }
                switch (sim.rt.refresh()) {
                    .shown => |s| {
                        try sim.remember(s);
                        const copy = try sim.scratch.allocator().create(Shown);
                        copy.* = typed.clone(sim.scratch.allocator(), s.*);
                        return copy;
                    },
                    .failed => |f| return sim.violate("the machine failed: {t} — {s}", .{ f.reason, f.cause }),
                    else => return null,
                }
            }

            /// Keeps the stacks of the windows of `shown`, which the trace of a later rejection
            /// names, and reaches what each window shows: its views, the form of its top view
            /// valid and the reasons its top view withholds actions for.
            fn remember(sim: *Simulator, shown: *const Shown) Allocator.Error!void {
                sim.last_views.clearRetainingCapacity();
                for (shown.windows) |*w| {
                    if (M.names_windows) try sim.last_views.print(sim.gpa, " {t}#{d}:", .{ w.kind, w.id });
                    for (w.stack) |*open| {
                        try sim.last_views.print(sim.gpa, " {t}", .{open.view});
                        sim.reach(.{ .view = open.view });
                    }
                    if (has_forms) if (w.form) |form| if (form.valid) sim.reach(.{ .valid = form.form() });
                    if (M.has_reasons) if (w.top()) |top| for (w.withheld) |held| {
                        sim.reach(.{ .reason = .{ .view = top.view, .reason = held.reason } });
                    };
                }
            }

            fn liveState(sim: *Simulator) Rt.State {
                return sim.rt.state().*;
            }

            fn check(sim: *Simulator, shown: ?*const Shown) Err!void {
                const s = shown orelse return sim.reachedNamed();
                var problems: Problems = .{ .arena = sim.scratch.allocator() };
                try sim.generic(s, &problems);
                sim.world.vtable.check(sim.world.ptr, sim, s, &problems) catch |e| return sim.hookFailed("check", e);
                if (problems.list.items.len != 0) return sim.violate("{s}", .{problems.list.items[0]});
                try sim.reachedNamed();
            }

            /// The invariants that hold for every machine. Beside them, a start of a task that
            /// runs once more is never refused as `already_running`, and after a message that
            /// ended a call of one that a start marked, but cancelled, a call of the task began in
            /// it where a view is open and its condition holds (`endedMarked`). A call that ended
            /// in `Internal` is reported once, by what the probe was told, whether its route shows
            /// the error or not. Those of a window hold per window, and a problem of one names its
            /// window where the machine names windows: its views, the actions it offers, which
            /// are its top view's, its global ones and the app's, a blocking call that keeps out
            /// the actions of its window only, and a closing window, which takes none and closes
            /// when its calls end. No two windows of a kind have equal params, and no call
            /// outlives its window.
            fn generic(sim: *Simulator, shown: *const Shown, problems: *Problems) Err!void {
                const a = problems.arena;
                if (sim.internal) |e| {
                    try problems.add("an operation ended in Internal: {s}", .{e.cause});
                    sim.internal = null;
                    _ = sim.internal_arena.reset(.retain_capacity);
                }
                if (sim.not_run) |unrun| try problems.add(
                    "{t} was started while it ran, and didn't run once more after its call ended, its condition held",
                    .{unrun},
                );
                if (shown.quitting != sim.rt.quitting())
                    try problems.add("Shown.quitting is {}, but the runtime is {s}quitting", .{
                        shown.quitting,
                        if (sim.rt.quitting()) "" else "not ",
                    });

                const open = sim.rt.windows(a);
                var listed = open.len == shown.windows.len;
                if (listed) for (open, shown.windows) |ref, *w| {
                    listed = listed and ref.id == w.id and ref.kind() == w.kind and typed.eql(ref.window, w.params);
                };
                if (!listed) try problems.add("Shown.windows is not the open windows, in the order they opened", .{});
                for (shown.windows, 0..) |*w, i| {
                    for (shown.windows[0..i]) |*other| if (other.kind == w.kind and typed.eql(other.params, w.params))
                        try problems.add("the windows #{d} and #{d} of {t} have equal params", .{ other.id, w.id, w.kind });
                    var own: Problems = .{ .arena = a };
                    try sim.windowHolds(shown, w, &own);
                    for (own.list.items) |problem| {
                        if (comptime M.names_windows)
                            try problems.add("in the window {t} #{d}: {s}", .{ w.kind, w.id, problem })
                        else
                            try problems.list.append(a, problem);
                    }
                }

                const app_offered = sim.rt.availableActions(null);
                if (!std.mem.eql(M.Action, app_offered, shown.app_actions))
                    try problems.add("Shown.app_actions differs from availableActions(null)", .{});
                if (shown.blocking(null)) |request| for (shown.app_actions) |action| {
                    if (appAction(action).?.do != .quit)
                        try problems.add("{t} is offered while the app waits for {t}", .{ action, request.op });
                };
                if (sim.rt.quitting()) try sim.quittingHolds(shown, problems);

                // No call outlives its window: a call in flight, or one a newer one replaced, is of
                // a window that is open, or of none.
                for (sim.rt.calls(a)) |c| if (c.request.call.window) |ref| if (shown.window(ref.id) == null)
                    try problems.add("{t} #{d} is of the window #{d}, which is not open", .{
                        c.request.call.op,
                        c.request.call.id,
                        ref.id,
                    });
                for (shown.running) |r| if (r.window) |id| if (shown.window(id) == null)
                    try problems.add("{t} #{d} runs in the window #{d}, which is not open", .{ r.op, r.id, id });

                // Through a host, every effect goes to an executor of the host's.
                if (!sim.hosted) for (shown.running) |running| {
                    if (running.effect != null and !sim.isHeld(running.id))
                        try problems.add("an effect is in flight that no executor holds: {t}", .{running.op});
                };
                if (has_operations) try sim.turns(problems);
            }

            /// The invariants of the open window `w` of `shown`: its stack is one main view with
            /// others on top, each with its params, and no deeper than the machine's `max_depth`,
            /// which the runtime fails the machine at; it offers what the runtime offers there, its
            /// top view's actions, global ones and the app's, or with no view the action that
            /// closes and the app's; `withheld` is right (`offerHolds`); a blocking call of its
            /// own keeps out every action but the one that quits, the one that closes and the
            /// app's; a view other than a main view can be left; the form is the top view's; and a
            /// close that waits takes no action, and has calls of its window to wait for but while
            /// a quit waits, which leaves the windows as they are.
            fn windowHolds(sim: *Simulator, shown: *const Shown, w: *const OpenWindow, problems: *Problems) Err!void {
                const depth = sim.rt.depth(w.id);
                var entries = w.stack.len == depth;
                if (entries) for (w.stack, 0..) |*open, i| {
                    const frame = sim.rt.frameAt(w.id, i);
                    entries = entries and open.view == frame.view and open.kind == viewOf(frame.view).kind and
                        std.meta.activeTag(open.view_model) == frame.view and typed.eql(open.params, frame.params);
                };
                if (!entries) try problems.add("Shown.stack is not the open views, each with its params", .{});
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

                const available = sim.rt.availableActions(w.id);
                if (!std.mem.eql(M.Action, available, w.actions))
                    try problems.add("Shown.actions differs from availableActions()", .{});

                if (w.closing) {
                    if (w.actions.len != 0 or w.withheld.len != 0)
                        try problems.add("actions are offered or withheld while a close waits", .{});
                    // While a quit waits, the windows stay as the quit left them: one whose close
                    // waited stays, closing, once its last call ended, until the session finishes.
                    if (!sim.rt.quitting() and !sim.windowHasCalls(w.id))
                        try problems.add("a close waits, and no call of the window runs", .{});
                }

                const top = w.top() orelse {
                    // With no view open, it offers the action that closes and the app's.
                    for (w.actions) |action| if (!closes(action) and appAction(action) == null)
                        try problems.add("{t} is offered with no view open", .{action});
                    if (!w.closing and !sim.rt.quitting()) for (shown.app_actions) |action| {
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
                    if (pointIndex(.{ .action = .{ .view = view, .action = action } }) == null)
                        try problems.add("{t} is available in {t}, where its condition can't hold", .{ action, view });
                    const info = findAccepted(view, action) orelse continue;
                    const do = info.def.do;
                    acts = acts or (do != .quit and do != .close and !info.app);
                    const to_main = do == .view and tables.views[do.view].kind == .main;
                    leaves = leaves or do == .back or do == .home or to_main;
                }
                if (!sim.rt.quitting() and !w.closing) {
                    try sim.offerHolds(shown, w, problems);
                    if (shown.blocking(w.id)) |request| {
                        const waits = "actions are available while the machine waits for {t}";
                        if (acts) try problems.add(waits, .{request.op});
                    } else if (top.kind != .main and !leaves) {
                        const stuck = "{t} cannot be left: no available action goes back, home or to a main view";
                        try problems.add(stuck, .{view});
                    }
                }

                if (has_forms) {
                    const has_form = viewOf(view).form != null;
                    if (has_form != (w.form != null))
                        try problems.add("the event of {t} carries a form that is not the view's", .{view});
                    if (w.form) |form| if (!form.valid) for (viewOf(view).accepts) |info| {
                        const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                        const invalid = "{t} is available though its form {t} is not valid";
                        if (info.def.valid_form and contains(w.actions, action))
                            try problems.add(invalid, .{ action, form.form() });
                    };
                }
            }

            /// Does a call of the window `id` run, or wait for an effect a newer call replaced?
            fn windowHasCalls(sim: *Simulator, id: u64) bool {
                for (sim.rt.calls(sim.scratch.allocator())) |c| {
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
            /// (`M.conditions.reasonsIn`).
            fn offerHolds(sim: *Simulator, shown: *const Shown, w: *const OpenWindow, problems: *Problems) Err!void {
                const frame = sim.rt.top(w.id).?;
                const cx = .{
                    .state = sim.rt.state(),
                    .view = @as(?M.View, frame.view),
                    .params = frame.params,
                    .answers = Answers{ .rt = sim.rt, .window = w.id },
                    .window = @as(?WindowCx, .{ .rt = sim.rt, .window = w.id }),
                };
                var matched: usize = 0;
                for (viewOf(frame.view).accepts) |*info| {
                    const action: M.Action = @fromBackingInt(@intCast(info.def.action));
                    const kept_out = keptOut(shown, w.id, info);
                    const verdict = M.conditions.verdict(.of(info), info.place, cx);
                    const invalid = info.def.valid_form and !(w.form orelse continue).valid;
                    if (!kept_out and verdict == .yes and !invalid and !contains(w.actions, action))
                        try problems.add("{t} is not offered, and no call of its window keeps it out", .{action});
                    if (comptime !M.has_reasons) continue;
                    const want: ?M.Reason = switch (verdict) {
                        .yes => null,
                        .no => |why| if (kept_out) null else why,
                    };
                    const entry = for (w.withheld) |*held| {
                        if (held.action == action) break held;
                    } else null;
                    if (entry) |e| {
                        matched += 1;
                        if (contains(w.actions, action)) try problems.add("{t} is offered and withheld", .{action});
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
                            try problems.add("{t} is withheld for {s}, but Shown.withheld says {s}", .{
                                action,
                                reasonName(r),
                                said,
                            });
                    } else if (entry) |e| try problems.add(
                        "{t} is in Shown.withheld for {s}, but its condition gives no reason, or a call keeps it out",
                        .{ action, reasonName(e.reason) },
                    );
                }
                if (matched != w.withheld.len)
                    try problems.add("Shown.withheld holds an action twice, or one {t} doesn't accept", .{frame.view});
            }

            /// While a quit waits, the runtime takes nothing but the reports of its calls: no
            /// window or app offers or withholds an action, no call can be cancelled, a call is in
            /// flight or a replaced one waits for its effect, and the views of every window are
            /// those the quit left.
            fn quittingHolds(sim: *Simulator, shown: *const Shown, problems: *Problems) Err!void {
                var offers = shown.app_actions.len != 0;
                for (shown.windows) |*w| offers = offers or w.actions.len != 0 or w.withheld.len != 0;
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

            /// Does a call in flight keep the action `info` of the top view of the window `window`
            /// out? A call of the window keeps out the window's own and global actions, and one
            /// of the app's slot the app's: a blocking one all but the action that quits and the
            /// one that closes, a detached one an action that could start another of either or
            /// reopen the window.
            fn keptOut(shown: *const Shown, window: u64, info: *const m.Accepted) bool {
                const of: ?u64 = if (info.app) null else window;
                for (shown.running) |r| {
                    if (r.window != of) continue;
                    switch (r.mode) {
                        .blocking => return info.def.do != .quit and info.def.do != .close,
                        .detached => if (info.exclusive) return true,
                        .concurrent => {},
                    }
                }
                return false;
            }

            fn reasonName(reason: M.Reason) []const u8 {
                return M.reason_names[M.reasonId(reason)];
            }

            /// The writers of one subject run one at a time, in the order
            /// they were made: of those that hold the turn, which have begun
            /// or were replaced with an effect in flight, no two have one
            /// subject, and a writer waits only behind one of its subject
            /// that holds the turn or was made before it. A call that only
            /// reads its subject never waits, and is no call another waits for.
            fn turns(sim: *Simulator, problems: *Problems) Err!void {
                const calls = sim.rt.calls(sim.scratch.allocator());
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

            fn violate(sim: *Simulator, comptime fmt: []const u8, args: anytype) Err {
                sim.problem = sim.record.allocator().print(fmt, args) catch return error.OutOfMemory;
                return error.Violation;
            }

            fn hookFailed(sim: *Simulator, comptime hook: []const u8, e: anyerror) Err {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return sim.violate("the simulation's " ++ hook ++ " failed: {t}", .{e});
            }

            /// The violation that ended the run. It takes the record with it.
            fn takeViolation(sim: *Simulator) Violation {
                const features = if (!sim.chose) "" else sim.record.allocator().print("{f}", .{sim.features}) catch
                    "(not kept: the simulator ran out of memory)";
                const v: Violation = .{
                    .arena = sim.record,
                    .seed = sim.seed,
                    .problem = sim.problem,
                    .log = sim.log.items,
                    .steps = sim.steps.items,
                    .features = features,
                };
                sim.record = .init(sim.gpa);
                sim.log = .empty;
                sim.steps = .empty;
                sim.trace = .empty;
                sim.defers = .empty;
                sim.problem = "";
                return v;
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
            entered: sessions.Session = undefined,
            place: sessions.Place = null,

            const Kind = union(enum) {
                /// `simulate` and `simulateWith`: `run` is 1 in the first run of the seed.
                simulate: struct { steps: usize, options: Options, run: u8 = 1 },
                /// A seed of `explore`, in its round `round`, whose first `prefix` steps are
                /// its prefix.
                round: struct { budget: Budget, round: usize = 0, prefix: usize = 0 },
                /// `replay`, of this many steps.
                replay: usize,
                /// `simulateHosted`.
                threads: struct { budget: usize },
                /// A session on a scheduler, of its turns; `spiked` with what `spikeCourse` asks
                /// beside; in a round of `exploreScheduled`, `round` names it.
                scheduled: struct {
                    budget: usize,
                    options: Options,
                    spiked: bool,
                    turns: []const Turn = &.{},
                    round: ?Round = null,
                },
                /// `replayHosted`, which runs the entry `at` of `entries`, counted from 1.
                replay_hosted: struct { entries: []const HistoryEntry, at: usize = 0 },
            };

            /// A round of `exploreScheduled`: the exploration's seed and budget, and the round's
            /// number.
            const Round = struct { seed: u64, budget: Budget, number: usize };

            fn enter(n: *Named) void {
                n.entered = .{ .context = n, .name = name };
                n.place = sessions.enter(&n.entered);
            }

            fn leave(n: *Named) void {
                sessions.leave(n.place);
            }

            fn name(context: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const n: *const Named = @ptrCast(@alignCast(context));
                switch (n.kind) {
                    .simulate => |k| {
                        try w.print("  a session on one thread, seed {d}, in the {s} of its two runs\n", .{
                            n.seed,
                            if (k.run == 1) "first" else "second",
                        });
                        try w.print("  it runs again by: simulateWith(gpa, &maker, {d}, {d}, ", .{ n.seed, k.steps });
                        try writeOptions(w, k.options);
                        try w.writeAll(")\n");
                        try n.messages(w);
                    },
                    .round => |k| {
                        try w.print("  a round of an exploration, seed {d}, round {d} of at most {d}", .{
                            n.seed,
                            k.round,
                            k.budget.rounds,
                        });
                        try w.print(", the first {d} steps its prefix\n", .{k.prefix});
                        try w.print("  it runs again by: explore(gpa, io, &maker, &.{{{d}}}, ", .{n.seed});
                        try writeBudget(w, k.budget);
                        try w.print("), in its round {d}\n", .{k.round});
                        try n.messages(w);
                    },
                    .replay => |steps| {
                        try w.print("  a replay of {d} steps on one thread, seed {d}\n", .{ steps, n.seed });
                        try w.print("  it runs again by: replay(gpa, &maker, steps, {d}), with its steps\n", .{n.seed});
                        try n.messages(w);
                    },
                    .threads => |k| {
                        try w.print("  a session through a host on real threads, seed {d}\n", .{n.seed});
                        try w.print("  on threads the seed may take another course; on a scheduler it runs by: " ++
                            "simulateScheduled(gpa, &maker, {d}, {d}), a course of its own\n", .{ n.seed, k.budget });
                        try n.history(w);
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
                        if (k.round != null) {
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
                        try writeOptions(w, k.options);
                        try w.writeAll(")\n");
                        if (k.spiked) try w.writeAll("  and by what its spike asks beside (spikeCourse)\n");
                        try n.history(w);
                    },
                    .replay_hosted => |k| {
                        try w.print("  a replay of a history of {d} entries on one thread, at entry {d}\n", .{
                            k.entries.len,
                            k.at,
                        });
                        try w.writeAll("  it runs again by: replayHosted(gpa, &maker, history), with its history\n");
                        try w.writeAll("  the entries up to it:\n");
                        for (k.entries[0..@min(k.at, k.entries.len)]) |entry| try w.print("    {f}\n", .{entry});
                    },
                }
            }

            fn writeBudget(w: *std.Io.Writer, budget: Budget) std.Io.Writer.Error!void {
                try w.print(".{{ .rounds = {d}, .messages = {d}, .starts = {d}, ", .{
                    budget.rounds,
                    budget.messages,
                    budget.starts,
                });
                try w.print(".swarm = .{{ .full = {d} }} }}", .{budget.swarm.full});
            }

            fn writeOptions(w: *std.Io.Writer, options: Options) std.Io.Writer.Error!void {
                try w.print(".{{ .keepsInFlightchance = {d}, .swarm = .{{ .full = {d} }}, .shell_chance = {d} }}", .{
                    options.keepsInFlightchance,
                    options.swarm.full,
                    options.shell_chance,
                });
            }

            /// The messages of the simulator that runs: those the runtime handled, and the
            /// step that ran last, which is kept before it is handed to the runtime.
            fn messages(n: *const Named, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const sim = n.sim orelse return w.writeAll("  no simulator of it runs\n");
                if (sim.chose) try w.print("  its features: {f}\n", .{sim.features});
                try w.print("  the messages the runtime handled, {d}:\n", .{sim.log.items.len});
                for (sim.log.items) |line| try w.print("    {s}\n", .{line});
                if (sim.steps.items.len == 0) return;
                try w.print("  its step {d}, the last that began: ", .{sim.steps.items.len});
                try writeStep(w, sim.steps.items[sim.steps.items.len - 1].step);
                try w.writeAll("\n");
            }

            /// The history of the session through a host. On real threads it is read under
            /// the session's lock, which is kept, where it comes free within a short time: the
            /// thread that ends the process may hold it.
            fn history(n: *const Named, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const s = n.hosted orelse return w.writeAll("  it has not begun\n");
                if (n.sim) |sim| try w.print("  its features: {f}\n", .{sim.features});
                try w.writeAll("  the effects it answers as the shell:");
                var none = true;
                for (s.shells, 0..) |shell, i| if (shell) {
                    none = false;
                    try w.print(" {t}", .{@as(M.Effect, @fromBackingInt(@intCast(i)))});
                };
                try w.writeAll(if (none) " none\n" else "\n");
                const locked = s.scheduled != null or for (0..2000) |_| {
                    if (s.mutex.tryLock()) break true;
                    std.Thread.yield() catch {};
                } else false;
                const entries = s.history.items;
                try w.print("  its history, {d} entries{s}, the last the newest:\n", .{
                    entries.len,
                    if (locked) "" else ", read while its lock was held",
                });
                for (entries) |entry| try w.print("    {f}\n", .{entry});
            }

            fn writeStep(w: *std.Io.Writer, step: Step) std.Io.Writer.Error!void {
                switch (step) {
                    .start => |seed| try w.print("start, the world's seed {d}", .{seed}),
                    .send => |s| try w.print("send {t}", .{s.action}),
                    .edit => |e| if (comptime has_forms)
                        try w.print("edit {t}", .{std.meta.activeTag(e.fields)})
                    else
                        unreachable,
                    .misuse => |s| try w.print("send {t}, as a {t} message", .{ s.action, s.kind }),
                    .finish => |ref| if (comptime has_operations)
                        try w.print("the result of an effect of {t}", .{ref.op})
                    else
                        unreachable,
                    .fail => |s| if (comptime has_operations)
                        try w.print("the failure of an effect of {t}: {t}", .{ s.ref.op, s.error_name })
                    else
                        unreachable,
                    .progress => |s| if (comptime has_operations)
                        try w.print("progress of an effect of {t}", .{s.ref.op})
                    else
                        unreachable,
                    .cancel => |s| if (comptime has_operations)
                        try w.print("cancel a call of {t}", .{s.ref.op})
                    else
                        unreachable,
                    .task => |t| if (comptime has_tasks) try w.print("start {t}", .{t.task}) else unreachable,
                    .change => |seed| try w.print("a change from outside, seed {d}", .{seed}),
                    .post => |p| if (comptime has_sources)
                        try w.print("a post of a run of {t}, seed {d}", .{ p.source, p.seed })
                    else
                        unreachable,
                    .late => |s| if (comptime has_operations)
                        try w.print("a late report for a step of {t}: {t}", .{ s.ref.op, s.late })
                    else
                        unreachable,
                }
            }
        };

        /// Runs one seed twice and checks that both runs took the same
        /// course: the core is deterministic. `maker.make(gpa)` returns a fresh
        /// core made with the allocator it is handed: a pointer to a value with
        /// the fields `runtime: *Rt` (not started) and `world: World`, and with
        /// `destroy()`.
        pub fn simulate(gpa: Allocator, maker: anytype, seed: u64, steps: usize) !?Violation {
            return simulateWith(gpa, maker, seed, steps, .{});
        }

        /// `simulate`, with the simulator's `options`.
        pub fn simulateWith(gpa: Allocator, maker: anytype, seed: u64, steps: usize, options: Options) !?Violation {
            var named: Named = .{ .seed = seed, .kind = .{ .simulate = .{ .steps = steps, .options = options } } };
            named.enter();
            defer named.leave();

            const first_core = try maker.make(gpa);
            defer first_core.destroy();
            var first: Simulator = .init(gpa, first_core.runtime, first_core.world, seed, options);
            defer first.deinit();
            named.sim = &first;
            defer named.sim = null;
            if (try first.run(steps)) |v| return v;

            const second_core = try maker.make(gpa);
            defer second_core.destroy();
            var second: Simulator = .init(gpa, second_core.runtime, second_core.world, seed, options);
            defer second.deinit();
            named.kind.simulate.run = 2;
            named.sim = &second;
            if (try second.run(steps)) |v| return v;
            named.sim = null;

            const a = first.trace.items;
            const b = second.trace.items;
            const at = for (0..@min(a.len, b.len)) |i| {
                if (!eql(a[i], b[i])) break i;
            } else if (a.len == b.len) return null else @min(a.len, b.len);

            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const log = try arena.allocator().alloc([]const u8, @min(at + 1, first.log.items.len));
            for (log, first.log.items[0..log.len]) |*to, from| to.* = try arena.allocator().dupe(u8, from);
            const differ = "two runs of the same seed differ at message {d}: {s} != {s}";
            const problem = try arena.allocator().print(differ, .{
                at + 1,
                if (at < a.len) a[at] else "nothing",
                if (at < b.len) b[at] else "nothing",
            });
            return .{ .arena = arena, .seed = seed, .problem = problem, .log = log, .steps = &.{} };
        }

        /// How long an exploration runs.
        pub const Budget = struct {
            /// The most rounds it runs; it ends before when every point is reached but those
            /// the maker names in its `never`.
            rounds: usize,
            /// How many random messages a round sends after its prefix.
            messages: usize,
            /// One round in this many starts from nothing, as the first does,
            /// with a seed for the world of its own; 0 for the first alone.
            starts: usize = 16,
            /// The features each round leaves out after its prefix (`Swarm`).
            swarm: Swarm = .{},
        };

        /// The points the explorations of all the seeds reached together, each with its
        /// prefix, and those every seed missed: of `explore`.
        pub const Coverage = CoverageOf([]const Recorded);

        /// The coverage of `exploreScheduled`: each point's prefix is a place of a session
        /// through a host (`Prefix`).
        pub const ScheduledCoverage = CoverageOf(Prefix);

        /// How long the prefix `p` is: its steps, or the messages its session chose.
        fn prefixLen(p: anytype) usize {
            return if (@TypeOf(p) == Prefix) p.at else p.len;
        }

        fn CoverageOf(comptime PrefixOf: type) type {
            return struct {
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

                const Self = @This();

                /// A point and its prefix: the steps that first reached it, its last
                /// message the one that did, or the shortest that reached it since,
                /// or the place of a session through a host where it was reached first;
                /// of the seeds that reached it, the shortest, of the first seed in
                /// the list where two are as short.
                pub const Reached = struct {
                    point: Point,
                    prefix: PrefixOf,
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
                };

                pub fn deinit(c: Self) void {
                    c.arena.deinit();
                }

                /// Was `p` reached?
                pub fn has(c: *const Self, p: Point) bool {
                    return c.find(p) != null;
                }

                /// `p` as it was reached, or null if every seed missed it.
                pub fn find(c: *const Self, p: Point) ?*const Reached {
                    const i = pointIndex(p) orelse return null;
                    for (c.reached) |*r| if (pointIndex(r.point) == i) return r;
                    return null;
                }

                /// Writes how thin the coverage is: each point fewer than `fewer_than`
                /// seeds reached, a line each, as Zig a list of points takes it, with
                /// how many seeds reached it and the seed of its prefix.
                pub fn writeThin(c: *const Self, w: *std.Io.Writer, fewer_than: usize) std.Io.Writer.Error!void {
                    const unit = if (PrefixOf == Prefix) "messages" else "steps";
                    for (c.reached) |r| if (r.seeds < fewer_than) try w.print(
                        "    {f}, // {d} of {d} seeds; the prefix of seed {d}, {d} " ++ unit ++ "\n",
                        .{ r.point, r.seeds, c.explorations.len, r.seed, prefixLen(r.prefix) },
                    );
                }
            };
        }

        /// What an exploration found: the violation, if an invariant did not
        /// hold, and the coverage up to it. Of several seeds, the violation is
        /// that of the first seed in the list that found one, named by its
        /// `seed`, and the coverage that of every seed, each up to where it ended.
        pub const Explored = struct {
            violation: ?Violation,
            coverage: Coverage,

            pub fn deinit(e: Explored) void {
                if (e.violation) |v| v.deinit();
                e.coverage.deinit();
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
            /// Where each message of this round ended; the simulator's record holds the actions.
            ends: std.ArrayList(End) = .empty,
            /// For each effect and error, whether the effect ended with the error.
            tried: []bool,
            /// The number of the message that runs, counted from 1; 0 between messages.
            now: u32 = 0,
            /// For each point, whether the maker names it as one no round can reach (`namedBy`):
            /// it counts as reached wherever the explorer chooses by what was reached.
            never: *const [layout.len]bool,
            /// How many points the maker names.
            named: usize,
            /// Holds what `ends` holds of a round of sessions through a host, until it is kept.
            round_arena: ArenaAllocator,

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
            };

            /// A prefix: its steps, or the turns of a session through a host and the place it
            /// names, the action points available at its end,
            /// whether it ended where no window shows a view and the app
            /// offers no action, as where the session finished or the start
            /// waits, what its last message did first, how many points or
            /// combinations of values it is kept for, and how often a round
            /// replayed it and reached nothing new.
            const Entry = struct {
                steps: []const Recorded = &.{},
                /// Of a session through a host: its turns, those before `at`.
                turns: []const Turn = &.{},
                /// Of a session through a host: how many messages it chose at the place.
                at: usize = 0,
                /// How long it is, to keep the shorter of two: its steps, or one more than
                /// `at`, as `first` counts.
                len: usize,
                available: []u32,
                /// No window shows a view at its end, and the app offers no action.
                finished: bool,
                mark: Mark,
                kept: u32 = 0,
                fruitless: u32 = 0,
            };

            /// How much more an action counts in the view it is available in
            /// than in each other view that accepts it.
            const elsewhere_share = 32;

            fn init(gpa: Allocator, never: *const [layout.len]bool) Allocator.Error!Explorer {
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
                const tried = try a.alloc(bool, effect_count * error_count);
                @memset(tried, false);
                return .{
                    .gpa = gpa,
                    .corpus = .init(gpa),
                    .own = own,
                    .kept = kept,
                    .first = first,
                    .anywhere = anywhere,
                    .unsent = unsent,
                    .seen = seen,
                    .tried = tried,
                    .never = never,
                    .named = std.mem.count(bool, never, &.{true}),
                    .round_arena = .init(gpa),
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
            /// for good: what a session of the round prefers what is not in (`Turn.known`).
            fn knownNow(ex: *Explorer) Allocator.Error!*const Known {
                const known = try ex.corpus.allocator().create(Known);
                known.* = .{};
                for (0..points.len) |i| if (ex.reachedAt(i)) known.points.set(i);
                for (ex.tried, 0..) |t, i| if (t) known.tried.set(i);
                return known;
            }

            /// A round begins: nothing of it held yet.
            fn begin(ex: *Explorer) void {
                for (&ex.first) |f| @memset(f, 0);
                @memset(ex.anywhere, 0);
                ex.ends.clearRetainingCapacity();
                _ = ex.round_arena.reset(.retain_capacity);
            }

            /// A session through a host comes to choose its next message (`Session.arrive`), at
            /// the place `now` names, with the runtime `rt` as it stands: what a round that goes
            /// on from there chooses among, kept as `did` keeps it after a message on one thread.
            fn cameTo(ex: *Explorer, rt: *Rt) Allocator.Error!void {
                if (ex.now == 0) return;
                const a = ex.round_arena.allocator();
                var end: End = .{ .shows = rt.availableActions(null).len != 0 };
                var available: std.ArrayList(u32) = .empty;
                for (rt.windows(a)) |ref| {
                    const top = rt.top(ref.id) orelse continue;
                    end.shows = true;
                    const here = try a.dupe(M.Action, rt.availableActions(ref.id));
                    ex.saw(top.view, here);
                    var values: [inputs.len]u32 = undefined;
                    valuesOf(rt, ref.id, top, &values);
                    ex.sawValues(&values);
                    for (here) |action| {
                        const i = pointIndex(.{ .action = .{ .view = top.view, .action = action } }) orelse continue;
                        try available.append(a, @intCast(i));
                    }
                }
                end.available = available.items;
                while (ex.ends.items.len < ex.now) try ex.ends.append(ex.gpa, .{});
                ex.ends.items[ex.now - 1] = end;
            }

            /// The prefix of each point a round reached.
            fn prefixes(ex: *const Explorer) []const ?u32 {
                return ex.kept[@backingInt(Why.reached)];
            }

            /// A message ended with `view` the top one and `available` available there.
            fn saw(ex: *Explorer, view: M.View, available: []const M.Action) void {
                if (ex.now == 0) return;
                const here = ex.first[@backingInt(Why.available)];
                for (available) |action| {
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

            /// The number of the message of this round after which `mark` first held.
            fn firstOf(ex: *const Explorer, mark: Mark) u32 {
                return switch (mark.why) {
                    .anywhere => ex.anywhere[action_of[mark.point]],
                    else => ex.first[@backingInt(mark.why)][mark.point],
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

            /// Is `action` in `view` one to send: no round sent it there, or
            /// it leads to a case of a route that no round took (`leadsOn`)?
            fn wants(ex: *const Explorer, view: M.View, action: M.Action) bool {
                const i = pointIndex(.{ .action = .{ .view = view, .action = action } }) orelse return false;
                return !ex.reachedAt(i) or ex.leadsOn(i);
            }

            fn count(ex: *const Explorer) usize {
                var n: usize = 0;
                for (ex.prefixes()) |p| n += @intFromBool(p != null);
                return n;
            }

            /// The prefix the next round replays, by weight (`weight`). Null
            /// to start from nothing, if no prefix can go on.
            fn choose(ex: *Explorer, r: std.Random) Allocator.Error!?usize {
                const gpa = ex.gpa;
                const worth = try gpa.alloc(u64, points.len);
                defer gpa.free(worth);
                ex.worths(worth);
                const ws = try gpa.alloc(u64, ex.entries.items.len);
                defer gpa.free(ws);
                var total: u64 = 0;
                for (ex.entries.items, ws) |*e, *w| {
                    w.* = ex.weight(e, worth);
                    total += w.*;
                }
                if (total == 0) return null;
                var at = r.uintLessThan(u64, total);
                for (ws, 0..) |w, i| {
                    if (at < w) return i;
                    at -= w;
                }
                unreachable;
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

            /// The weight of a prefix: the worth of the actions available at
            /// its end, less each time it was chosen and its round reached
            /// nothing new. A prefix kept for nothing any more, or one after
            /// which no window shows a view and the app offers no action,
            /// weighs nothing. An action sent in
            /// every view that accepts it, whose routes took every case, is
            /// worth nothing for good, so the prefix forgets it.
            fn weight(ex: *const Explorer, e: *Entry, worth: []const u64) u64 {
                if (e.kept == 0 or e.finished) return 0;
                var w: u64 = 1024;
                var left: usize = 0;
                for (e.available) |i| if (ex.unsent[action_of[i]] != 0 or ex.leadsOn(i)) {
                    e.available[left] = i;
                    left += 1;
                    w += worth[i];
                };
                e.available = e.available[0..left];
                return @max(1, w / (1 + @as(u64, e.fruitless)));
            }

            /// Keeps the steps up to the message after which each point first
            /// held this round, as its prefix for that reason, where it has
            /// none or a longer one. A point reached gives up its prefixes
            /// for the other reasons. The same holds for each combination of
            /// values of an input. The prefix replayed, `chosen`, counts as
            /// fruitless if no point was reached, and no combination met,
            /// that no round reached or met before.
            fn keep(ex: *Explorer, round: Round, chosen: ?usize) Allocator.Error!void {
                var len: usize = switch (round) {
                    .steps => |steps| steps.len,
                    .turns => ex.ends.items.len,
                };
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
                var new = false;
                for (std.enums.values(Why)) |why| {
                    const kept = ex.kept[@backingInt(why)];
                    for (ex.first[@backingInt(why)], 0..) |k, i| {
                        if (k == 0) continue;
                        if (why != .reached and why != .value and ex.settled(i)) continue;
                        if (kept[i]) |old| if (ex.entries.items[old].len <= k) continue;
                        if (kept[i] == null and (why == .reached or why == .value)) new = true;
                        if (why == .reached and kept[i] == null and points[i] == .action)
                            ex.unsent[action_of[i]] -= 1;
                        const entry = try ex.entryAt(round, made, k, .{ .why = why, .point = i });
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

            /// What a round ran: the steps of a round on one thread, or the turns of the session
            /// through a host of a round of `exploreScheduled`.
            const Round = union(enum) { steps: []const Recorded, turns: []const Turn };

            /// The entry of the first `k` steps of this round, or of its session up to the place
            /// with `k - 1` messages chosen, made once, for `mark`. An entry marked for another
            /// reason than a point reached takes the mark of one.
            fn entryAt(ex: *Explorer, round: Round, made: []?u32, k: u32, mark: Mark) Allocator.Error!u32 {
                if (made[k - 1]) |index| {
                    const e = &ex.entries.items[index];
                    if (e.mark.why != .reached) e.mark = mark;
                    return index;
                }
                const a = ex.corpus.allocator();
                const end: End = if (k - 1 < ex.ends.items.len) ex.ends.items[k - 1] else .{};
                var entry: Entry = .{
                    .len = k,
                    .available = try a.dupe(u32, end.available),
                    .finished = !end.shows,
                    .mark = mark,
                };
                switch (round) {
                    .steps => |steps| entry.steps = typed.clone(a, steps[0..k]),
                    .turns => |turns| {
                        // The first turn, and those before the place.
                        var n: usize = 1;
                        while (n < turns.len and turns[n].at < k - 1) n += 1;
                        entry.turns = try a.dupe(Turn, turns[0..n]);
                        entry.at = k - 1;
                    },
                }
                try ex.entries.append(ex.gpa, entry);
                const index: u32 = @intCast(ex.entries.items.len - 1);
                made[k - 1] = index;
                return index;
            }

            /// The coverage so far, of the exploration of `seed`: a `Coverage`, or a
            /// `ScheduledCoverage`. It takes the corpus with it.
            fn coverage(ex: *Explorer, comptime C: type, seed: u64, rounds: usize) Allocator.Error!C {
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
                        .prefix = if (C == ScheduledCoverage) .{ .turns = e.turns, .at = e.at } else e.steps,
                        .seed = seed,
                        .seeds = 1,
                    });
                }
                const explorations = try a.alloc(C.Exploration, 1);
                explorations[0] = .{ .seed = seed, .rounds = rounds, .reached = reached_.items.len };
                const c: C = .{
                    .arena = ex.corpus,
                    .reached = reached_.items,
                    .missed = missed.items,
                    .rounds = rounds,
                    .explorations = explorations,
                };
                ex.corpus = .init(ex.gpa);
                return c;
            }
        };

        /// Explores the machine from the prefixes that reached something new.
        /// Each round makes a fresh core of `maker` (see `simulate`), replays
        /// a prefix chosen by weight, sends `budget.messages` random messages
        /// after it, preferring the actions never sent in their view and those
        /// that lead to a case of a route no round took, an edit where an
        /// action never sent waits for a valid form, which fills the whole
        /// form more often than not, until a few edits left it invalid, and
        /// the errors an effect never ended with, and lets every request
        /// finish, with the invariants checked after every message. A message
        /// that reaches a point first, or in fewer steps than its prefix,
        /// makes the steps up to it the point's prefix. A message after which
        /// an action is first available, in a view where it was never sent or
        /// in any view while one that accepts it never sent it, makes the
        /// steps up to it a prefix too, until the action is sent there, and
        /// so does one that first ends with a combination of values of an
        /// input of the conditions (`inputs`). A prefix weighs more with each
        /// such action at its end, and with each that leads to a case of a
        /// route no round took, the more the more seldom it was available.
        /// The messages after a prefix keep the round's features (`budget.swarm`):
        /// an action the round leaves out is not sent, nor counts as one never
        /// sent, in that round. The first round starts from nothing,
        /// and so does one in `budget.starts`, each with a seed for the world
        /// of its own, which its prefixes carry. A seed drives every choice of
        /// its exploration, so the same seeds and budget give the same rounds
        /// and the same result.
        ///
        /// Each seed of `seeds` runs an exploration of its own, with `budget`,
        /// on a thread of its own, which `io` runs; a list of one runs on the
        /// caller's thread. The seeds share nothing: each makes its cores of
        /// `maker`, a `*const`, on its thread, and their worlds and runtimes
        /// are its own. Each allocates from `gpa`, the simulator and the cores
        /// it makes (`maker.make(allocator)`), which `explore` hands to the
        /// threads behind a lock of its own, so `gpa` needn't serve threads.
        /// The coverage is that of all seeds together (`Coverage`), and the
        /// violation that of the first seed in the list that found one, which
        /// it names (`Violation.seed`), whichever ended first.
        ///
        /// The maker's `never`, a list of the points no round can reach by what
        /// the app core does, is read at compile time (`namedBy`): each counts as
        /// reached wherever the explorer chooses by what was reached, none is
        /// missed, a seed's exploration ends once it reached every other point,
        /// and a round that reaches one is a violation.
        pub fn explore(gpa: Allocator, io: std.Io, maker: anytype, seeds: []const u64, budget: Budget) !Explored {
            comptime {
                const info = @typeInfo(@TypeOf(maker));
                if (info != .pointer or !info.pointer.attrs.@"const") @compileError("explore takes its maker as a " ++
                    "*const, which each seed's thread makes its cores of, not a " ++ @typeName(@TypeOf(maker)));
            }
            std.debug.assert(seeds.len != 0);
            if (seeds.len == 1) return exploreSeed(gpa, maker, seeds[0], budget);

            var locked: Locked = .{ .parent = gpa, .io = io };
            const shared = locked.allocator();
            const Ended = @TypeOf(exploreSeed(shared, maker, 0, budget));
            const futures = try gpa.alloc(std.Io.Future(Ended), seeds.len);
            defer gpa.free(futures);
            const ended = try gpa.alloc(Ended, seeds.len);
            defer gpa.free(ended);
            const Seed = struct {
                fn run(a: Allocator, mk: @TypeOf(maker), seed: u64, b: Budget) Ended {
                    return exploreSeed(a, mk, seed, b);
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
            const explored = try gpa.alloc(Explored, seeds.len);
            defer gpa.free(explored);
            for (ended, explored) |e, *each| each.* = try e;

            var found: ?Violation = null;
            errdefer if (found) |v| v.deinit();
            for (explored) |each| if (each.violation) |v| {
                found = try v.copy(gpa);
                break;
            };
            const never = comptime namedBy(@TypeOf(maker.*));
            return .{ .violation = found, .coverage = try merge(Explored, gpa, explored, never) };
        }

        /// For each point, whether the maker of the type `Maker` names it in its `never`, a list
        /// of points no round can reach by what the app core does: `pub const never =
        /// [_]Point{ … }`. A maker without `never` names none. A value that is not a point of the
        /// machine, or a point named twice, doesn't compile.
        fn namedBy(comptime Maker: type) *const [layout.len]bool {
            comptime {
                var out: [layout.len]bool = @splat(false);
                if (@hasDecl(Maker, "never")) for (Maker.never) |p| {
                    const point: Point = p;
                    const i = pointIndex(point) orelse @compileError(std.fmt.comptimePrint(
                        "{s}.never: {f} is not a point of the machine",
                        .{ @typeName(Maker), point },
                    ));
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
            comptime E: type,
            gpa: Allocator,
            explored: []const E,
            never: *const [layout.len]bool,
        ) Allocator.Error!@FieldType(E, "coverage") {
            const C = @FieldType(E, "coverage");
            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const a = arena.allocator();
            const explorations = try a.alloc(C.Exploration, explored.len);
            const at = try gpa.alloc(usize, explored.len);
            defer gpa.free(at);
            @memset(at, 0);
            var rounds: usize = 0;
            for (explored, explorations) |each, *e| {
                e.* = each.coverage.explorations[0];
                rounds += each.coverage.rounds;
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
                    if (best == null or prefixLen(r.prefix) < prefixLen(best.?.prefix)) best = r;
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
            };
        }

        /// The exploration of one seed, on the thread that calls it.
        fn exploreSeed(gpa: Allocator, maker: anytype, seed: u64, budget: Budget) !Explored {
            const never = comptime namedBy(@TypeOf(maker.*));
            var ex: Explorer = try .init(gpa, never);
            defer ex.deinit();
            var prng: std.Random.DefaultPrng = .init(seed);
            const r = prng.random();
            var rounds: usize = 0;
            var violation: ?Violation = null;
            errdefer if (violation) |v| v.deinit();
            var named: Named = .{ .seed = seed, .kind = .{ .round = .{ .budget = budget } } };
            named.enter();
            defer named.leave();
            while (rounds < budget.rounds and ex.count() + ex.named < points.len) {
                rounds += 1;
                const from_nothing = budget.starts != 0 and (rounds - 1) % budget.starts == 0;
                const chosen = if (rounds == 1 or from_nothing) null else try ex.choose(r);
                const core = try maker.make(gpa);
                defer core.destroy();
                var sim: Simulator = .init(gpa, core.runtime, core.world, r.int(u64), .{ .swarm = budget.swarm });
                defer sim.deinit();
                sim.explorer = &ex;
                sim.never = never;
                ex.begin();
                const entry = if (chosen) |i| &ex.entries.items[i] else null;
                const prefix = if (entry) |e| e.steps else null;
                const mark = if (entry) |e| e.mark else null;
                named.kind.round.round = rounds;
                named.kind.round.prefix = if (prefix) |steps| steps.len else 0;
                named.sim = &sim;
                defer named.sim = null;
                if (try sim.round(prefix, mark, budget.messages)) |found| {
                    violation = found;
                    violation.?.seed = seed;
                    break;
                }
                try ex.keep(.{ .steps = sim.steps.items }, chosen);
            }
            return .{ .violation = violation, .coverage = try ex.coverage(Coverage, seed, rounds) };
        }

        /// Runs recorded steps against a fresh core of `maker` (see `simulate`). A point the
        /// maker names as one no round can reach (`never`) is a violation where it is reached.
        pub fn replay(gpa: Allocator, maker: anytype, steps: []const Recorded, seed: u64) !?Violation {
            const core = try maker.make(gpa);
            defer core.destroy();
            var sim: Simulator = .init(gpa, core.runtime, core.world, seed, .{});
            defer sim.deinit();
            sim.never = comptime namedBy(@TypeOf(maker.*));
            var named: Named = .{ .seed = seed, .kind = .{ .replay = steps.len }, .sim = &sim };
            named.enter();
            defer named.leave();
            return sim.replay(steps);
        }

        /// The same kind of violation from fewer messages: drops chunks of steps, then
        /// single steps, as long as a replay still violates (delta debugging). Replays
        /// at most `budget` times. Takes `violation` and returns it or a shorter one.
        pub fn shrink(gpa: Allocator, maker: anytype, violation: Violation, budget: usize) !Violation {
            var best = violation;
            errdefer best.deinit();
            if (best.steps.len == 0) return best;
            if (std.mem.startsWith(u8, best.problem, "two runs of the same seed differ")) return best;
            const wanted = try kindOf(gpa, best.problem);
            defer gpa.free(wanted);

            var left = budget;
            var n: usize = 2;
            while (left > 0) {
                const rest = best.steps[1..]; // the start step stays
                if (rest.len == 0) break;
                const size = @max(1, rest.len / n);
                var stopped = false;
                var i: usize = 0;
                while (i < rest.len) : (i += size) {
                    left -= 1;
                    const after = rest[@min(i + size, rest.len)..];
                    const candidate = try std.mem.concat(gpa, Recorded, &.{ best.steps[0..1], rest[0..i], after });
                    defer gpa.free(candidate);
                    if (try replay(gpa, maker, candidate, best.seed)) |found| {
                        const kind = kindOf(gpa, found.problem) catch |e| {
                            found.deinit();
                            return e;
                        };
                        defer gpa.free(kind);
                        if (eql(kind, wanted) and found.steps.len < best.steps.len) {
                            best.deinit();
                            best = found;
                            n = @max(n - 1, 2);
                            stopped = true;
                            break;
                        }
                        found.deinit();
                    }
                    if (left == 0) {
                        stopped = true;
                        break;
                    }
                }
                if (!stopped) {
                    if (size == 1) break;
                    n = @min(n * 2, rest.len);
                }
            }
            return best;
        }

        // ---- a session through a host ----

        /// The host of a session through a host.
        const Host = host_mod.Host(M);

        /// What the answer to a message of a hosted session must be, where no other event came
        /// between the one the session chose it on and its own: then nothing else was handled
        /// between, and it is held as `simulate` holds each message.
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

        /// One thing that happened in a hosted session, in the order it took the session's lock:
        /// a message the runtime received, on the core thread, and a hook of the world. A message
        /// changes the runtime and the app core, and a hook the world, so the history is the
        /// session in an order one thread can run again (`replayHosted`).
        pub const HistoryEntry = union(enum) {
            /// The session starts with its seed, and the world's `begin` gets the world's.
            start: struct { seed: u64, world: u64 },
            /// The runtime received a message, as a log has it: an outcome holds what its
            /// executor returned. `own` is set for a message the session sent and that led to
            /// an event.
            message: struct { input: Rt.Input, own: ?Own = null },
            /// The world is handed the calls the runtime holds (`World.calls`).
            calls,
            /// An executor ran the effect at `step` of the call `id`, with the effect's request
            /// and the call's subject, told to stop by then or not, and it ended with `outcome`.
            execute: Maybe(struct {
                id: u64,
                step: u32,
                effect: M.Request,
                subject: ?M.Subject,
                told_to_stop: bool,
                outcome: Outcome,
            }, has_effects),
            /// The session failed the effect at `step` of the call `id` with the error, which
            /// the world's `fail` made, and asked the world's `left` with the seed; its
            /// executor returns the failure in place of running it.
            fail: struct { id: u64, step: u32, @"error": M.Error, seed: u64 },
            /// The session cancelled the call `id`, and its executor gives the effect at
            /// `step` up: the world's `left` is asked with the seed.
            cancel: struct { id: u64, step: u32, seed: u64 },
            /// The world's `disturb`, with the seed, changed the world.
            change: u64,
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
                        switch (x.outcome) {
                            .result => try w.print("  execute {t} #{d} at step {d}", .{ effect, x.id, x.step }),
                            .failure => |f| try w.print("  execute {t} #{d} at step {d}: {t}", .{
                                effect,
                                x.id,
                                x.step,
                                f.name,
                            }),
                        }
                    } else unreachable,
                    .fail => |x| try w.print("  fail #{d} at step {d} with {t}", .{ x.id, x.step, x.@"error" }),
                    .cancel => |x| try w.print("  give up #{d} at step {d}", .{ x.id, x.step }),
                    .change => |seed| try w.print("  change from outside, seed {d}", .{seed}),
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

            /// The round of an exploration a violation was found in. It is not made shorter: the
            /// session of its turns, with as many messages and the options, takes the same course
            /// to it (`courseTurns`), and its history replays to it (`replayHosted`).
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
                return .{ .arena = arena, .seed = v.seed, .problem = problem, .history = history, .round = round };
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
                    try w.print("courseTurns(gpa, &maker, violation.round.?.turns, {d}, ", .{r.messages});
                    try Named.writeOptions(w, r.options);
                    try w.writeAll(")\n  with the turns the violation holds: ");
                    try Turn.writeList(r.turns, w);
                    try w.writeAll("\n");
                }
                try w.print("  the history, {d} entries:", .{v.history.len});
                for (v.history) |entry| try w.print("\n  {f}", .{entry});
            }
        };

        // ---- the spike of ADR 0243 (test/hosted_exploration_spike_test.zig) ----

        /// The spike's: what a session on a scheduler is asked beside its turns and its budget.
        pub const Spike = struct {
            /// What draws from a generator of the seed and the number of the choice, anew at
            /// each choice, so that a choice left out leaves the others their generators.
            apart: enum { nothing, choices, choices_and_scheduler } = .nothing,
            /// For each choice, by its number from 0, whether the session leaves it out: it
            /// counts as chosen, and nothing is chosen. One past the end is not left out.
            left_out: []const bool = &.{},
            /// Is told how many messages the session chose, as it ends.
            chosen: ?*usize = null,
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
            /// Holds `last`.
            last_arena: ArenaAllocator,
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
            /// For each effect, whether the session, in an exploration, plays the executor of it:
            /// the host hands it over as the shell's, and the session runs the world's `execute`
            /// for it on a task of its own (`emulate`), or returns the failure it decided, and
            /// reports the outcome as an executor's comes, once that task runs. Of these, as of
            /// the shell's, a step its call has left is one a report can be late for.
            emulates: [effect_count]bool = @splat(false),
            /// The tasks of the executors the session plays, which end before its host does.
            tasks: std.ArrayList(std.Io.Future(void)) = .empty,
            /// The outcomes of the steps the session's executors reported, until the runtime
            /// takes each: then the step is one a report can be late for (`led`).
            emulated: std.AutoHashMapUnmanaged(Key, Outcome) = .empty,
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
            /// The places the session came to: it came to choose its next message with each
            /// number of messages chosen below this one.
            arrived: usize = 0,
            /// It keeps its history, which it returns as it ends: where it runs on a scheduler or
            /// ends at a violation, unless an exploration runs it and keeps no history.
            keeps_history: bool = true,
            /// The spike of ADR 0243.
            spike: Spike = .{},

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

            fn init(sim: *Simulator, io: std.Io, budget: usize) Session {
                return .{
                    .sim = sim,
                    .io = io,
                    .budget = budget,
                    .arena = .init(sim.gpa),
                    .last_arena = .init(sim.gpa),
                };
            }

            fn deinit(s: *Session) void {
                const gpa = s.sim.gpa;
                s.own.deinit(gpa);
                s.decided.deinit(gpa);
                s.ran.deinit(gpa);
                s.handed.deinit(gpa);
                s.stopped.deinit(gpa);
                s.tasks.deinit(gpa);
                s.emulated.deinit(gpa);
                s.last_arena.deinit();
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
            /// as the simulator keeps one on one thread, and answers it when it chooses to.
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
                std.debug.assert(!s.handed.contains(key) and !s.ran.contains(key));
                try s.handed.put(sim.gpa, key, {});
                // An effect the session plays the executor of runs on a task of its own.
                if (s.emulates[@backingInt(request.waitsFor().?)]) {
                    try s.tasks.ensureUnusedCapacity(sim.gpa, 1);
                    const h = try sim.hold(request);
                    const told = request.stopping or sim.rt.isCancelling(request.call.id);
                    const task = s.io.concurrent(emulate, .{ s, h, told }) catch {
                        sim.freeHeld(h);
                        return error.OutOfMemory;
                    };
                    s.tasks.appendAssumeCapacity(task);
                    return;
                }
                // In an exploration, an effect to fail stays, and one asked for after a step no
                // report was late for yet, so that one can be: as on one thread (`keepsInFlight`).
                if ((sim.keepsKind(.fail) and sim.unfailed(request)) or
                    (sim.keepsKind(.late) and sim.lateFor(request.call.id)) or
                    (sim.features.hold and sim.random().float(f64) < sim.options.keepsInFlightchance)) return;
                // Told to stop as it is handed out, as the host tells it right after.
                try s.runAsShell(request, request.stopping or sim.rt.isCancelling(request.call.id));
            }

            /// The host tells the session to stop an effect of the shell's: the session lets
            /// it run to its end, and hands the world's `execute` that it was told.
            fn onEffectStop(ctx: ?*anyopaque, id: u64, step: u32) void {
                const s: *Session = @ptrCast(@alignCast(ctx.?));
                s.stopped.put(s.sim.gpa, .{ .id = id, .step = step }, {}) catch {
                    s.lock();
                    defer s.unlock();
                    s.stop("the simulator ran out of memory");
                };
            }

            /// The session runs the effect `request` waits for as the shell: the world's
            /// `execute`, as an executor of the host's runs it, and its outcome reported to
            /// the host. The core thread holds the lock.
            fn runAsShell(s: *Session, request: *const Request, told: bool) Err!void {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                const a = sim.scratch.allocator();
                const id = request.call.id;
                const effect = request.waitsFor().?;
                const outcome = executeHosted(sim.world, a, id, request.step, request.effect.?, request.subject, told);
                try s.record(.{ .execute = .{
                    .id = id,
                    .step = request.step,
                    .effect = request.effect.?,
                    .subject = request.subject,
                    .told_to_stop = told,
                    .outcome = outcome,
                } });
                sim.reach(.{ .asked = effect });
                sim.effectEnded(effect, outcome);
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
            }

            /// The session reports `outcome` of the effect `request` waits for to the host, as
            /// the shell: the effect is answered, and its step is one a report can be late for
            /// once its call has left it.
            fn report(s: *Session, request: *const Request, outcome: Outcome, what: []const u8) Err!void {
                if (comptime !has_effects) unreachable;
                const key: Key = .{ .id = request.call.id, .step = request.step };
                try s.ran.put(s.sim.gpa, key, {});
                try s.sim.pass(request, outcome);
                _ = try s.queue(.{ .resolve = .{ .id = key.id, .step = key.step, .outcome = outcome } }, .{
                    .expect = .any,
                    .what = what,
                });
            }

            /// Answers every effect of the shell's the session keeps in flight, as the simulator
            /// lets every effect finish as a session on one thread ends: nothing else ends
            /// their calls. True if it answered one.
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
                    _ = try sim.finish(sim.refOf(index));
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
                if (event == .shown) {
                    _ = s.last_arena.reset(.retain_capacity);
                    const a = s.last_arena.allocator();
                    const copy = try a.create(Shown);
                    copy.* = typed.clone(a, event.shown.*);
                    s.last = copy;
                    try sim.remember(copy);
                }
                try s.answer(event, number);
                if (event == .failed)
                    return sim.violate("the machine failed: {t} — {s}", .{ event.failed.reason, event.failed.cause });
                if (event == .finished) {
                    const left = sim.rt.calls(sim.scratch.allocator()).len;
                    if (left != 0) return sim.violate("the session finished, and the runtime holds {d} calls", .{left});
                    // What the quit reached that the maker names, after the last check.
                    try sim.reachedNamed();
                    return s.finish();
                }
                // The event is that of the last message the runtime handled, unless the host
                // refused one of the shell's, which the runtime never saw and which shows nothing.
                try sim.shownHosted(event);
                try s.handCalls();
                try s.holdPending();
                try s.checkNow();
                try s.choose();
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
            /// that left the form of its window's top view invalid counts for that view, as on
            /// one thread: after a few, an edit no longer comes first there (`formToFill`).
            fn leftInvalid(s: *Session, mine: Pending, event: Event) void {
                if (comptime !has_forms) return;
                const window = mine.edits orelse return;
                if (!s.sim.exploring() or event != .shown) return;
                const after = event.shown.window(window) orelse return;
                const form = after.form orelse return;
                const top = after.top() orelse return;
                if (!form.valid) s.sim.invalid_edits[@backingInt(top.view)] +|= 1;
            }

            fn handCalls(s: *Session) Err!void {
                const sim = s.sim;
                if (!sim.world.takes_calls) return;
                try s.record(.calls);
                sim.world.vtable.calls(sim.world.ptr, sim.rt.calls(sim.scratch.allocator())) catch |e|
                    return sim.hookFailed("calls", e);
            }

            /// Holds a copy of each effect in flight that no executor ran and the session
            /// decided nothing for: those it may fail, or give up for a cancel. Those it plays
            /// the shell for, and has not answered, are among them (`Held.shell`).
            fn holdPending(s: *Session) Err!void {
                if (comptime !has_operations) return;
                const sim = s.sim;
                for (sim.held.items) |h| sim.freeHeld(h);
                sim.held.clearRetainingCapacity();
                for (sim.rt.calls(sim.scratch.allocator())) |c| {
                    const r = c.request;
                    if (r.effect == null or !sim.rt.awaits(r.call.id)) continue;
                    const key: Key = .{ .id = r.call.id, .step = r.step };
                    if (s.ran.contains(key) or s.decided.contains(key)) continue;
                    // The shell answers what it was handed, and nothing before.
                    const shell = s.shells[@backingInt(r.waitsFor().?)];
                    if (shell and !s.handed.contains(key)) continue;
                    const h = try sim.hold(r);
                    // One the session plays the executor of is held as an executor's is: to fail.
                    h.shell = shell and !s.emulates[@backingInt(r.waitsFor().?)];
                    sim.held.append(sim.gpa, h) catch |e| {
                        sim.freeHeld(h);
                        return e;
                    };
                }
            }

            fn checkNow(s: *Session) Err!void {
                defer s.sim.not_run = null;
                try s.record(.{ .check = .{ .settled = s.sim.settled() } });
                try s.sim.check(s.last);
            }

            /// Chooses messages, as `simulate` does, until one leads to an event for sure, the
            /// budget is sent or there is nothing to send now.
            fn choose(s: *Session) Err!void {
                const sim = s.sim;
                // In an exploration, the outcome an executor brings of an effect in flight comes
                // first now and then, as likely as an effect does not stay in flight, as an
                // effect the session holds as the shell does: the session chooses at its event.
                if (!s.awaiting and sim.exploring() and s.executorAnswers() and
                    sim.random().float(f64) >= sim.options.keepsInFlightchance) return;
                while (!s.awaiting and !s.over) {
                    try s.arrive();
                    if (s.sent >= s.budget) return s.budgetSent();
                    if (s.spikeLeavesOut()) {
                        s.sent += 1;
                        s.counted();
                        continue;
                    }
                    if (!try sim.pickOne()) return s.idle();
                    s.sent += 1;
                    s.counted();
                }
            }

            /// Does a call wait for an effect an executor of the host's runs, or ran, or returns
            /// the failure the session decided for: its outcome leads to an event for sure.
            fn executorAnswers(s: *Session) bool {
                if (comptime !has_effects) return false;
                const sim = s.sim;
                for (sim.rt.calls(sim.scratch.allocator())) |c| {
                    const r = c.request;
                    const effect = r.waitsFor() orelse continue;
                    const executor = !s.shells[@backingInt(effect)] or s.emulates[@backingInt(effect)];
                    if (sim.rt.awaits(r.call.id) and executor) return true;
                }
                return false;
            }

            /// The session comes to choose its next message with `sent` chosen. The first time it
            /// comes to this place, an exploration is told where the session is (`Explorer.cameTo`),
            /// and where a turn names the place and the budget is not sent, the session's
            /// generator, its features and the scheduler's generator become the turn's seed's.
            fn arrive(s: *Session) Allocator.Error!void {
                if (s.arrived > s.sent) return;
                // The session comes to each place once, in order, and takes each turn at its
                // place, before its budget is sent.
                std.debug.assert(s.arrived == s.sent);
                std.debug.assert(s.turned == s.turns.len or s.turns[s.turned].at >= s.sent or s.sent >= s.budget);
                const sim = s.sim;
                if (sim.explorer) |ex| try ex.cameTo(sim.rt);
                s.arrived = s.sent + 1;
                s.counted();
                if (s.turned == s.turns.len or s.turns[s.turned].at != s.sent or s.sent >= s.budget) return;
                const seed = s.turns[s.turned].seed;
                sim.known = s.turns[s.turned].known;
                s.turned += 1;
                sim.prng = .init(seed);
                sim.features = .draw(seed, sim.options.swarm);
                if (comptime Scheduled.supported) if (s.scheduled) |on| {
                    var seeds: std.Random.SplitMix64 = .init(seed);
                    on.prng = .init(seeds.next());
                };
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

            /// The spike's: the session comes to choose a message. Where the choices draw apart,
            /// the generator of this one is set. True where the choice is left out.
            fn spikeLeavesOut(s: *Session) bool {
                const sim = s.sim;
                const spike = &s.spike;
                const scheduler: ?*Scheduled = if (comptime Scheduled.supported) s.scheduled else null;
                if (spike.apart != .nothing) {
                    var seeds: std.Random.SplitMix64 = .init(sim.seed ^ (0x9e37_79b9_7f4a_7c15 *% (s.sent + 1)));
                    sim.prng = .init(seeds.next());
                    if (spike.apart == .choices_and_scheduler) if (scheduler) |on| {
                        on.prng = .init(seeds.next());
                    };
                }
                return s.sent < spike.left_out.len and spike.left_out[s.sent];
            }

            /// The budget is sent: the session sends a quit of its own, and ends at `finished`.
            /// Where no action quits, it ends once the runtime holds no call.
            fn budgetSent(s: *Session) Err!void {
                const sim = s.sim;
                _ = try s.answerHeld();
                if (s.quit_sent or sim.rt.quitting()) return;
                if (s.quitAction()) |action| return s.sendQuit(action);
                if (sim.rt.calls(sim.scratch.allocator()).len == 0) s.finish();
            }

            /// There is nothing to send now. While a call runs, its end leads to the next event;
            /// with none, nothing comes, and the session quits, or ends where no action quits.
            fn idle(s: *Session) Err!void {
                const sim = s.sim;
                if (try s.answerHeld()) return;
                if (sim.rt.quitting() or sim.rt.calls(sim.scratch.allocator()).len != 0) return;
                if (!s.quit_sent) if (s.quitAction()) |action| return s.sendQuit(action);
                s.finish();
            }

            /// The action that quits, where the last shown event offers it: in a window, or by
            /// the app.
            fn quitAction(s: *const Session) ?Simulator.Aimed {
                const last = s.last orelse return null;
                for (last.windows) |*w| for (w.actions) |action| {
                    if (defOf(w, action).?.do == .quit) return .{ .window = w, .action = action };
                };
                for (last.app_actions) |action| {
                    if (defOf(null, action).?.do == .quit) return .{ .window = null, .action = action };
                }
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
                _ = try s.queue(.{ .send = .{
                    .window = if (w) |open| open.id else null,
                    .action = action,
                    .payload = payload,
                    .revision = if (w) |open| open.revision else null,
                } }, .{
                    .expect = .taken,
                    .says = try a.print("{t} was available in {s} but rejected", .{ action, try Simulator.placeOf(a, w) }),
                    .what = try a.print("send {t}, the session's last", .{action}),
                });
                if (s.own.items.len > at) s.own.items[at].quits = true;
            }

            /// The runtime's recorder: each message it receives goes into the history, under the
            /// lock, which the core thread holds already in the event callback.
            fn heard(ptr: *anyopaque, input: Rt.Input) void {
                const s: *Session = @ptrCast(@alignCast(ptr));
                const holding = s.holding;
                if (!holding) s.lock();
                defer if (!holding) s.unlock();
                if (s.over) return;
                s.sim.hear(input, s.last);
                s.record(.{ .message = .{ .input = input } }) catch s.stop("the simulator ran out of memory");
            }

            /// The runtime's recorder: what the message led to, a refusal the host drops among
            /// it. The session counts what the message reached (`Simulator.ledHosted`).
            fn led(ptr: *anyopaque, what: Rt.Led) void {
                const s: *Session = @ptrCast(@alignCast(ptr));
                const holding = s.holding;
                if (!holding) s.lock();
                defer if (!holding) s.unlock();
                if (s.over) return;
                s.sim.ledHosted(what.event, what.started) catch |e| switch (e) {
                    error.Violation => s.stop(s.sim.problem),
                    error.OutOfMemory => s.stop("the simulator ran out of memory"),
                };
                s.passEmulated(what.event) catch s.stop("the simulator ran out of memory");
            }

            /// The runtime took, or refused, the outcome one of the session's executors reported:
            /// a step it took, of a call that goes on, is one a report can be late for.
            fn passEmulated(s: *Session, ev: Event) Allocator.Error!void {
                if (comptime !has_effects) return;
                const r = switch (s.sim.told.message) {
                    .resolve => |r| r,
                    else => return,
                };
                const key: Key = .{ .id = r.id, .step = r.step };
                const outcome = (s.emulated.fetchRemove(key) orelse return).value;
                if (ev == .rejected) return;
                const effect = s.sim.asked.get(key) orelse return;
                try s.sim.passStep(key.id, key.step, effect, outcome);
            }

            // ---- on the threads of the executors ----

            /// The executor the session plays of the effect of `h`, on a task of its own, as an
            /// executor of the host's runs it: the world's `execute`, under the lock, with whether
            /// it was told to stop by then, or the failure the session decided; the outcome goes
            /// to the host as the shell's. Takes `h`.
            fn emulate(s: *Session, h: *Held, told_as_handed: bool) void {
                if (comptime !has_effects) unreachable;
                s.lock();
                defer s.unlock();
                defer s.sim.freeHeld(h);
                if (s.over) return;
                s.emulatedRun(h, told_as_handed) catch |e| switch (e) {
                    error.Violation => s.stop(s.sim.problem),
                    error.OutOfMemory => s.stop("the simulator ran out of memory"),
                };
            }

            fn emulatedRun(s: *Session, h: *Held, told_as_handed: bool) Err!void {
                if (comptime !has_effects) unreachable;
                const sim = s.sim;
                const request = h.request;
                const a = h.arena.allocator();
                const key: Key = .{ .id = request.call.id, .step = request.step };
                const effect = request.waitsFor().?;
                try s.ran.put(sim.gpa, key, {});
                const outcome: Outcome = if (s.decided.fetchRemove(key)) |decided|
                    .{ .failure = typed.clone(a, decided.value) }
                else outcome: {
                    const told = told_as_handed or s.stopped.contains(key);
                    const ran = executeHosted(sim.world, a, key.id, key.step, request.effect.?, request.subject, told);
                    try s.record(.{ .execute = .{
                        .id = key.id,
                        .step = key.step,
                        .effect = request.effect.?,
                        .subject = request.subject,
                        .told_to_stop = told,
                        .outcome = ran,
                    } });
                    sim.reach(.{ .asked = effect });
                    sim.effectEnded(effect, ran);
                    break :outcome ran;
                };
                try s.emulated.put(sim.gpa, key, typed.clone(s.arena.allocator(), outcome));
                const what = try a.print("{t} {t} #{d} ends, as an executor", .{ request.call.op, effect, key.id });
                _ = try s.queue(.{ .resolve = .{ .id = key.id, .step = key.step, .outcome = outcome } }, .{
                    .expect = .any,
                    .what = what,
                });
            }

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
                const outcome = executeHosted(s.sim.world, job.arena, job.id, job.step, job.payload, job.subject, told);
                try s.record(.{ .execute = .{
                    .id = job.id,
                    .step = job.step,
                    .effect = job.payload,
                    .subject = job.subject,
                    .told_to_stop = told,
                    .outcome = outcome,
                } });
                // An effect asked for, and how it ended, are counted where its executor ran it.
                s.sim.reach(.{ .asked = job.effect });
                s.sim.effectEnded(job.effect, outcome);
                return outcome;
            }

            /// An executor of the host's is told to stop: it goes on to the end.
            fn cancelJob(_: *anyopaque, _: *Host.Job) void {}

            const executor_vtable: Host.Executor.VTable = .{ .run = runJob, .cancel = cancelJob };
        };

        /// The world's `execute` of the effect `effect` at `step` of the call `id`, as an
        /// executor runs it: with the effect's request, the call's subject and whether it was
        /// told to stop, and the rest of the call blank. An error is the error `Internal`.
        fn executeHosted(
            world: World,
            arena: Allocator,
            id: u64,
            step: u32,
            effect: M.Request,
            subject: ?M.Subject,
            told: bool,
        ) Outcome {
            if (comptime !has_effects) unreachable;
            var call = typed.blank(Rt.OpCall);
            call.id = id;
            const request: Request = .{
                .call = call,
                .request = typed.blank(M.OpRequest),
                .cancellable = false,
                .subject = subject,
                .effect = effect,
                .step = step,
            };
            return world.vtable.execute(arena, world.ptr, &request, told) catch |e|
                .{ .failure = .{ .name = .Internal, .cause = @errorName(e) } };
        }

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

        /// A random session through a host: a fresh core of `maker` (see `simulate`), and a
        /// `Host` on `io` whose executor of an effect is the world's `execute`, on the host's
        /// threads; the runs of the sources are the shell's, and so is each effect by a coin of
        /// the seed (`Options.shell_chance`): the host has no executor of it and hands it to the
        /// session, which runs the world's `execute` for it on the core thread, at once or when
        /// it chooses, and reports its outcome, its progress and, for a step its call has left
        /// for another of the shell's, what is late, as the simulator does on one thread. It
        /// chooses `budget` messages as
        /// `simulate` does, among the actions of the last shown event, and `quit` once in
        /// `quit_weight` sends of an action where the view offers it, on the core thread in the
        /// event callback, where it reads the runtime and the app core, and queues each with the
        /// host. Now and then it fails an effect no executor ran yet in place of running it, and
        /// the executor of a call it cancels gives up. It ends at the
        /// `finished` that follows a quit, its own once the budget is sent, and needs no clock: a
        /// call that never ends hangs it. After each event it checks the generic invariants
        /// that hold in any order, those of a task that runs once more, which it reads from what
        /// the runtime tells its recorder and its probe, and the world's `check`, and the answer
        /// to a message of its own where no other event came between. Each hook of the world runs
        /// under one lock, one at a time. Returns the violation, with the history that
        /// `replayHosted` replays to it. On an `Io` of real threads the same seed may take another
        /// course; `simulateScheduled` runs the session on one where it takes the same.
        pub fn simulateHosted(gpa: Allocator, io: std.Io, maker: anytype, seed: u64, budget: usize) !?HostedViolation {
            var reached: PointSet = .{};
            return simulateHostedCounting(gpa, io, maker, seed, budget, &reached);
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
            var locked: Locked = .{ .parent = gpa, .io = io };
            const turns: []const Turn = &.{.{ .at = 0, .seed = seed }};
            const asked: Asked = .{ .turns = turns, .budget = budget, .options = .{} };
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
                return .{ .arena = c.arena, .seed = c.seed, .problem = problem, .history = c.history };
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
        /// flight, and the features the session leaves out.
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
        /// again.
        pub fn courseTurns(
            gpa: Allocator,
            maker: anytype,
            turns: []const Turn,
            budget: usize,
            options: Options,
        ) !Course {
            return courseOn(gpa, maker, .{ .turns = turns, .budget = budget, .options = options });
        }

        /// The spike of ADR 0243: `courseScheduledWith`, and what `spike` asks of the session.
        pub fn spikeCourse(
            gpa: Allocator,
            maker: anytype,
            seed: u64,
            budget: usize,
            options: Options,
            spike: Spike,
        ) !Course {
            return courseOn(gpa, maker, .{
                .turns = &.{.{ .at = 0, .seed = seed }},
                .budget = budget,
                .options = options,
                .spike = spike,
            });
        }

        /// What a session through a host is asked: its turns, the first of which holds its seed,
        /// how many messages it chooses before a quit of its own, the simulator's options, what
        /// the spike asks, and, in a round of an exploration, the explorer it tells what it
        /// reaches and the round, which names it where it ends the process.
        const Asked = struct {
            turns: []const Turn,
            budget: usize,
            options: Options,
            spike: Spike = .{},
            explorer: ?*Explorer = null,
            round: ?Named.Round = null,

            fn seed(asked: *const Asked) u64 {
                return asked.turns[0].seed;
            }
        };

        /// The session `asked` names on a scheduler made of its seed.
        fn courseOn(gpa: Allocator, maker: anytype, asked: Asked) !Course {
            // The first turn holds the seed the session starts with; the second may be at 0, where
            // the session comes to choose its first message, and each other is later than the one
            // before.
            std.debug.assert(asked.turns.len != 0 and asked.turns[0].at == 0);
            for (asked.turns[1..], asked.turns[0 .. asked.turns.len - 1], 1..) |t, before, i| {
                std.debug.assert(t.at > before.at or i == 1);
            }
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
                defer owned.freeAll();
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const history: []const HistoryEntry = if (reached.session) |session| session.history.items else &.{};
                const problem = try std.fmt.allocPrint(arena.allocator(), "{f}", .{scheduled.waits()});
                const kept = typed.clone(arena.allocator(), history);
                return .{
                    .arena = arena,
                    .seed = seed,
                    .problem = problem,
                    .history = kept,
                    .reached = if (reached.session) |session| session.points() else .{},
                    .tasks = scheduled.started,
                    .switches = scheduled.switches,
                    .order = scheduled.course,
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
            };
        }

        /// What an exploration of sessions through a host found (`exploreScheduled`): the
        /// violation, if an invariant did not hold, named by its round, and the coverage up to
        /// it. Of several seeds, the violation is that of the first seed in the list that found
        /// one, and the coverage that of every seed, each up to where it ended.
        pub const ExploredScheduled = struct {
            violation: ?HostedViolation,
            coverage: ScheduledCoverage,

            pub fn deinit(e: ExploredScheduled) void {
                if (e.violation) |v| v.deinit();
                e.coverage.deinit();
            }
        };

        /// Explores the machine with sessions through a host on a scheduler, as `explore` does
        /// on one thread, from the places of sessions that reached something new. Each round is
        /// a session on a scheduler (`courseTurns`) with a fresh core, world and host: from
        /// nothing, of a seed of its own, or from a prefix chosen by weight as `explore` chooses
        /// one, a place of a session of earlier turns (`Prefix`), from which it turns to a seed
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
        /// holds the effect its call asks for next. Its host hands it every effect, and it plays
        /// the executor of those the coin of its first seed leaves to an executor, each on a task
        /// of its own (`Session.emulates`): a report can be late for any step whose call goes on.
        /// At an event where a call waits for an effect an executor runs, it chooses nothing as
        /// likely as an effect of the shell's is answered at once, and chooses at the event of
        /// its outcome. It keeps the round's features
        /// (`budget.swarm`) from its last turn on, drawn from its seed. The first round starts
        /// from nothing, and so does one in `budget.starts`. `budget.rounds` bounds the rounds,
        /// and the exploration ends before when every point is reached but those the maker
        /// names in its `never`, each of which is a violation where a session reaches it. A seed
        /// drives every choice of its exploration and of its sessions, so the same seeds and
        /// budget give the same rounds and the same result.
        ///
        /// A violation is not made shorter: it names its round and the turns of its session,
        /// which `courseTurns` runs again to the same violation, and holds the session's
        /// history, which `replayHosted` replays to it. A seed of `seeds` runs on a thread of
        /// `io` of its own, each with its own schedulers, cores and worlds, as `explore` runs
        /// it, and a list of one on the caller's thread. Where `Scheduled.supported` is false
        /// it does not compile.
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
            std.debug.assert(seeds.len != 0);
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
            return .{ .violation = found, .coverage = try merge(ExploredScheduled, gpa, explored, never) };
        }

        /// The exploration of one seed through a host, on the thread that calls it.
        fn exploreScheduledSeed(gpa: Allocator, maker: anytype, seed: u64, budget: Budget) !ExploredScheduled {
            const never = comptime namedBy(@TypeOf(maker.*));
            var ex: Explorer = try .init(gpa, never);
            defer ex.deinit();
            var prng: std.Random.DefaultPrng = .init(seed);
            const r = prng.random();
            var turns: std.ArrayList(Turn) = .empty;
            defer turns.deinit(gpa);
            var rounds: usize = 0;
            var violation: ?HostedViolation = null;
            errdefer if (violation) |v| v.deinit();
            const options: Options = .{ .swarm = budget.swarm };
            while (rounds < budget.rounds and ex.count() + ex.named < points.len) {
                rounds += 1;
                const from_nothing = budget.starts != 0 and (rounds - 1) % budget.starts == 0;
                const chosen = if (rounds == 1 or from_nothing) null else try ex.choose(r);
                ex.begin();
                const known = try ex.knownNow();
                turns.clearRetainingCapacity();
                if (chosen) |i| {
                    const entry = &ex.entries.items[i];
                    try turns.appendSlice(gpa, entry.turns);
                    try turns.append(gpa, .{ .at = entry.at, .seed = r.int(u64), .known = known });
                } else try turns.append(gpa, .{ .at = 0, .seed = r.int(u64), .known = known });
                const messages = turns.getLast().at + budget.messages;
                const course = try courseOn(gpa, maker, .{
                    .turns = turns.items,
                    .budget = messages,
                    .options = options,
                    .explorer = &ex,
                    .round = .{ .seed = seed, .budget = budget, .number = rounds },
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
                    };
                    violation = found;
                    break;
                }
                course.deinit();
                try ex.keep(.{ .turns = turns.items }, chosen);
            }
            return .{ .violation = violation, .coverage = try ex.coverage(ScheduledCoverage, seed, rounds) };
        }

        /// What a session through a host left, in `arena`: the invariant that did not hold, if
        /// one, its history, which is empty where it kept them all on real threads, and the
        /// points it reached.
        const Went = struct {
            arena: ArenaAllocator,
            problem: ?[]const u8,
            history: []const HistoryEntry,
            reached: PointSet,

            fn of(gpa: Allocator, session: *const Session) Allocator.Error!Went {
                var arena: ArenaAllocator = .init(gpa);
                errdefer arena.deinit();
                const a = arena.allocator();
                const problem = if (session.problem) |problem| try a.dupe(u8, problem) else null;
                const whole = problem != null or (session.scheduled != null and session.keeps_history);
                const history: []const HistoryEntry = if (whole) typed.clone(a, session.history.items) else &.{};
                return .{ .arena = arena, .problem = problem, .history = history, .reached = session.points() };
            }

            fn violation(w: Went, seed: u64) ?HostedViolation {
                const problem = w.problem orelse {
                    w.arena.deinit();
                    return null;
                };
                return .{ .arena = w.arena, .seed = seed, .problem = problem, .history = w.history };
            }
        };

        /// The session of a scheduler, for the task that waits for it: what it reads the history
        /// from where every task waits.
        const Underway = struct { session: ?*const Session = null };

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
            const spike = asked.spike;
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
            var session: Session = .init(&sim, io, budget);
            defer session.deinit();
            // Which effects are the shell's is drawn from a generator of its own, so the
            // session's other choices are those of a session whose executors run every effect.
            var whose: std.Random.DefaultPrng = .init(seed ^ 0x5348_454c_4c00_0000);
            for (&session.shells) |*shell| shell.* = whose.random().float(f64) < options.shell_chance;
            // In an exploration the host hands every effect to the session, which plays the
            // executor of those the coin leaves to an executor, on a task of its own: a report
            // can then be late for any step whose call goes on (`Session.emulates`).
            // The turns of a round hold what it knew, and run so wherever they run again.
            if (asked.turns[0].known != null) for (&session.shells, &session.emulates) |*shell, *emulated| {
                emulated.* = !shell.*;
                shell.* = true;
            };
            session.spike = spike;
            defer if (spike.chosen) |chosen| {
                chosen.* = session.sent;
            };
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
            };
            sim.session = &session;
            sim.hosted = true;
            sim.listen();
            core.runtime.recorder = .{ .ptr = &session, .heard = Session.heard, .led = Session.led };
            const spiked = spike.apart != .nothing or spike.left_out.len != 0;
            var named: Named = .{
                .seed = seed,
                .kind = if (scheduled == null) .{ .threads = .{ .budget = budget } } else .{ .scheduled = .{
                    .budget = budget,
                    .options = options,
                    .spiked = spiked,
                    .turns = asked.turns,
                    .round = asked.round,
                } },
                .sim = &sim,
                .hosted = &session,
            };
            named.enter();
            defer named.leave();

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
            // The executors the session played end before the host: once it ended they report
            // nothing.
            for (session.tasks.items) |*task| task.await(io);
            host.destroy();
            return Went.of(gpa, &session);
        }

        /// The world of a session on a scheduler: each hook of `inner`, with a turn of the
        /// scheduler's before it and after.
        const Turned = struct {
            inner: World,
            scheduled: *Scheduled,

            fn world(t: *Turned) World {
                return .{ .ptr = t, .vtable = &vtable, .leaves = t.inner.leaves, .takes_calls = t.inner.takes_calls };
            }

            /// Gives the scheduler a turn, and returns the world of the hook.
            fn turn(p: *anyopaque) *const Turned {
                const t: *const Turned = @ptrCast(@alignCast(p));
                t.scheduled.turn();
                return t;
            }

            fn execute(a: Allocator, p: *anyopaque, request: *const Request, told: bool) anyerror!Outcome {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.execute(a, t.inner.ptr, request, told);
            }

            fn candidates(
                a: Allocator,
                p: *anyopaque,
                place: Place,
                name: []const u8,
                window: ?*const OpenWindow,
            ) anyerror!?Candidates {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.candidates(a, t.inner.ptr, place, name, window);
            }

            fn begin(p: *anyopaque, seed: u64) anyerror!void {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.begin(t.inner.ptr, seed);
            }

            fn disturb(a: Allocator, p: *anyopaque, random: std.Random) anyerror!Disturbed {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.disturb(a, t.inner.ptr, random);
            }

            fn fail(a: Allocator, p: *anyopaque, request: *const Request, name: M.Error) anyerror!?OpError {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.fail(a, t.inner.ptr, request, name);
            }

            fn check(p: *anyopaque, sim: *const Simulator, shown: *const Shown, problems: *Problems) anyerror!void {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.check(t.inner.ptr, sim, shown, problems);
            }

            fn post(a: Allocator, p: *anyopaque, run: Rt.Run, random: std.Random) anyerror!?Posted {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.post(a, t.inner.ptr, run, random);
            }

            fn left(
                a: Allocator,
                p: *anyopaque,
                request: *const Request,
                failure: OpError,
                random: std.Random,
            ) anyerror!void {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.left(a, t.inner.ptr, request, failure, random);
            }

            fn calls(p: *anyopaque, held: []const Rt.InTurn) anyerror!void {
                const t = turn(p);
                defer t.scheduled.turn();
                return t.inner.vtable.calls(t.inner.ptr, held);
            }

            const vtable: World.VTable = .{
                .execute = execute,
                .candidates = candidates,
                .begin = begin,
                .disturb = disturb,
                .fail = fail,
                .check = check,
                .post = post,
                .left = left,
                .calls = calls,
            };
        };

        /// Replays the history of a hosted session on a fresh core of `maker` (see `simulate`),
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
            return replayOf(gpa, maker, history, reached, false);
        }

        /// The spike of ADR 0243: `replayHosted` where a history no session could have taken is
        /// a violation where it shows: an `execute`, a failure or a give-up of an effect no call
        /// asked for, and an outcome no executor made.
        pub fn spikeReplay(gpa: Allocator, maker: anytype, history: []const HistoryEntry) !?HostedViolation {
            var reached: PointSet = .{};
            return replayOf(gpa, maker, history, &reached, true);
        }

        fn replayOf(
            gpa: Allocator,
            maker: anytype,
            history: []const HistoryEntry,
            reached: *PointSet,
            fits: bool,
        ) !?HostedViolation {
            const core = try maker.make(gpa);
            defer core.destroy();
            var sim: Simulator = .init(gpa, core.runtime, core.world, 0, .{});
            defer sim.deinit();
            defer reached.add(&sim.reached);
            sim.never = comptime namedBy(@TypeOf(maker.*));
            sim.hosted = true;
            sim.listen();
            var again: Replay = .{ .sim = &sim, .last_arena = .init(gpa), .spike_fits = fits };
            defer again.last_arena.deinit();
            defer again.spike_asked.deinit(gpa);
            defer again.spike_made.deinit(gpa);
            var named: Named = .{ .seed = 0, .kind = .{ .replay_hosted = .{ .entries = history } } };
            named.enter();
            defer named.leave();
            for (history, 1..) |entry, n| {
                named.kind.replay_hosted.at = n;
                again.run(entry) catch |e| switch (e) {
                    error.Violation => return try HostedViolation.of(gpa, again.seed, sim.problem, history[0..n]),
                    else => |other| return other,
                };
            }
            return null;
        }

        /// The replay of the history of a hosted session.
        const Replay = struct {
            sim: *Simulator,
            last_arena: ArenaAllocator,
            /// What the last shown event showed.
            last: ?*const Shown = null,
            /// The seed of the session.
            seed: u64 = 0,
            /// The spike of ADR 0243: the history is held to what a session could have taken.
            spike_fits: bool = false,
            /// The spike's: the effects the calls asked for that no entry ran, failed or gave up.
            spike_asked: std.AutoHashMapUnmanaged(Key, void) = .empty,
            /// The spike's: the effects an entry ran, failed or gave up, whose outcome no
            /// message reported.
            spike_made: std.AutoHashMapUnmanaged(Key, void) = .empty,

            /// The spike's: an entry runs, fails or gives up the effect at `step` of the call
            /// `id`, which a call asked for and no entry ended before.
            fn spikeEnds(r: *Replay, id: u64, step: u32) Err!void {
                if (!r.spike_fits) return;
                const key: Key = .{ .id = id, .step = step };
                if (!r.spike_asked.remove(key))
                    return r.sim.violate("replayed, no call asked for the effect at step {d} of #{d}", .{ step, id });
                try r.spike_made.put(r.sim.gpa, key, {});
            }

            fn run(r: *Replay, entry: HistoryEntry) Err!void {
                const sim = r.sim;
                const rt = sim.rt;
                const world = sim.world;
                _ = sim.scratch.reset(.retain_capacity);
                const a = sim.scratch.allocator();
                switch (entry) {
                    .start => |s| {
                        r.seed = s.seed;
                        world.vtable.begin(world.ptr, s.world) catch |e| return sim.hookFailed("begin", e);
                    },
                    .message => |message| {
                        if (r.spike_fits and message.input == .resolve) {
                            const o = message.input.resolve;
                            if (!r.spike_made.remove(.{ .id = o.id, .step = o.step }))
                                return sim.violate("replayed, no executor made the outcome of step {d} of #{d}", .{
                                    o.step,
                                    o.id,
                                });
                        }
                        sim.hear(message.input, r.last);
                        const ev = apply(rt, message.input);
                        const started = rt.takeStarted();
                        try sim.ledHosted(ev, started);
                        for (started) |asks| {
                            const key: Key = .{ .id = asks.call.id, .step = asks.step };
                            if (r.spike_fits) try r.spike_asked.put(sim.gpa, key, {});
                        }
                        _ = rt.takeSources();
                        if (ev == .shown) {
                            _ = r.last_arena.reset(.retain_capacity);
                            const copy = try r.last_arena.allocator().create(Shown);
                            copy.* = typed.clone(r.last_arena.allocator(), ev.shown.*);
                            r.last = copy;
                            try sim.remember(copy);
                        }
                        if (message.own) |own| if (!own.between) try judge(sim, own.sent, ev);
                        if (ev == .failed) {
                            const failed = ev.failed;
                            return sim.violate("the machine failed: {t} — {s}", .{ failed.reason, failed.cause });
                        }
                        if (ev == .finished) {
                            const left = rt.calls(a).len;
                            if (left != 0)
                                return sim.violate("the session finished, and the runtime holds {d} calls", .{left});
                            try sim.reachedNamed();
                        }
                        try sim.shownHosted(ev);
                    },
                    .calls => world.vtable.calls(world.ptr, rt.calls(a)) catch |e| return sim.hookFailed("calls", e),
                    .execute => |x| {
                        if (comptime !has_effects) unreachable;
                        try r.spikeEnds(x.id, x.step);
                        var arena: ArenaAllocator = .init(sim.gpa);
                        defer arena.deinit();
                        const ran_in = arena.allocator();
                        const outcome = executeHosted(world, ran_in, x.id, x.step, x.effect, x.subject, x.told_to_stop);
                        const otherwise = "replayed, the effect at step {d} of #{d} ended otherwise";
                        if (!typed.eql(outcome, x.outcome)) return sim.violate(otherwise, .{ x.step, x.id });
                        const effect = std.meta.activeTag(x.effect);
                        sim.reach(.{ .asked = effect });
                        sim.effectEnded(effect, outcome);
                    },
                    .fail => |x| {
                        const none = "replayed, no effect waits at step {d} of #{d} to fail";
                        const request = waiting(sim, x.id, x.step) orelse return sim.violate(none, .{ x.step, x.id });
                        try r.spikeEnds(x.id, x.step);
                        const failed = world.vtable.fail(a, world.ptr, request, x.@"error") catch |e|
                            return sim.hookFailed("fail", e);
                        const failure = failed orelse
                            return sim.violate("replayed, the world can't fail the effect at step {d} of #{d}", .{
                                x.step,
                                x.id,
                            });
                        try leftOf(sim, request, failure, x.seed);
                        sim.reach(.{ .asked = request.waitsFor().? });
                        sim.effectEnded(request.waitsFor().?, .{ .failure = failure });
                    },
                    .cancel => |x| {
                        const request = waiting(sim, x.id, x.step) orelse
                            return sim.violate("replayed, no effect waits at step {d} of #{d} to give up", .{
                                x.step,
                                x.id,
                            });
                        try r.spikeEnds(x.id, x.step);
                        const cause = try a.print("{t} was cancelled", .{request.call.op});
                        const failure: OpError = .{ .name = .Cancelled, .cause = cause };
                        try leftOf(sim, request, failure, x.seed);
                        sim.reach(.{ .asked = request.waitsFor().? });
                        sim.effectEnded(request.waitsFor().?, .{ .failure = failure });
                    },
                    .change => |seed| {
                        var prng: std.Random.DefaultPrng = .init(seed);
                        const disturbed = world.vtable.disturb(a, world.ptr, prng.random()) catch |e|
                            return sim.hookFailed("disturb", e);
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
                        try sim.check(r.last);
                    },
                }
            }

            /// Hands `input` to the runtime, through the function that received it.
            fn apply(rt: *Rt, input: Rt.Input) Event {
                return switch (input) {
                    .start => rt.start(),
                    .send => |s| rt.sendAny(s.window, s.action, s.payload, s.revision),
                    .edit => |e| rt.edit(e.window, e.fields, e.revision),
                    .resolve => |o| rt.resolve(o.id, o.step, o.outcome),
                    .progress => |p| rt.progress(p.id, p.step, p.data),
                    .cancel => |id| rt.cancel(id),
                    .notify => |n| rt.notify(n),
                    .start_task => |t| rt.startTask(t.window, t.task),
                    .post => |p| rt.post(p.run, p.notification),
                    .post_task => |p| rt.postTask(p.run, p.task),
                    .end_run => |e| rt.endRun(e.run, e.@"error"),
                    .refresh => rt.refresh(),
                    .refuse => |o| o.to(rt),
                };
            }

            /// The request of the call `id` while it waits for its effect at `step`.
            fn waiting(sim: *Simulator, id: u64, step: u32) ?*const Request {
                for (sim.rt.calls(sim.scratch.allocator())) |c| {
                    const r = c.request;
                    if (r.call.id == id and r.step == step and r.effect != null) return r;
                }
                return null;
            }

            fn leftOf(sim: *Simulator, request: *const Request, failure: OpError, seed: u64) Err!void {
                var prng: std.Random.DefaultPrng = .init(seed);
                const world = sim.world;
                world.vtable.left(sim.scratch.allocator(), world.ptr, request, failure, prng.random()) catch |e|
                    return sim.hookFailed("left", e);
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

        /// The action `action` as the window `w` takes it: of its top view, or with no view the
        /// one that closes or the app's; with no window, the app's.
        fn defOf(w: ?*const OpenWindow, action: M.Action) ?*const m.Action {
            if (w) |open| if (open.top()) |top| return findAction(top.view, action);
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
/// runs on to free it. For one thread.
const Owned = struct {
    parent: Allocator,
    /// The length and the alignment of each block that is out, by its address.
    out: std.AutoHashMapUnmanaged(usize, Block) = .empty,

    const Block = struct { len: usize, alignment: std.mem.Alignment };

    fn allocator(o: *Owned) Allocator {
        return .{ .ptr = o, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn deinit(o: *Owned) void {
        o.out.deinit(o.parent);
    }

    /// Frees every block that is out.
    fn freeAll(o: *Owned) void {
        var blocks = o.out.iterator();
        while (blocks.next()) |entry| {
            const memory: [*]u8 = @ptrFromInt(entry.key_ptr.*);
            o.parent.rawFree(memory[0..entry.value_ptr.len], entry.value_ptr.alignment, @returnAddress());
        }
        o.out.clearRetainingCapacity();
    }

    fn alloc(p: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const o: *Owned = @ptrCast(@alignCast(p));
        o.out.ensureUnusedCapacity(o.parent, 1) catch return null;
        const memory = o.parent.rawAlloc(len, alignment, ret_addr) orelse return null;
        o.out.putAssumeCapacity(@intFromPtr(memory), .{ .len = len, .alignment = alignment });
        return memory;
    }

    fn resize(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const o: *Owned = @ptrCast(@alignCast(p));
        if (!o.parent.rawResize(memory, alignment, new_len, ret_addr)) return false;
        o.out.getPtr(@intFromPtr(memory.ptr)).?.len = new_len;
        return true;
    }

    fn remap(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const o: *Owned = @ptrCast(@alignCast(p));
        o.out.ensureUnusedCapacity(o.parent, 1) catch return null;
        const moved = o.parent.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        _ = o.out.remove(@intFromPtr(memory.ptr));
        o.out.putAssumeCapacity(@intFromPtr(moved), .{ .len = new_len, .alignment = alignment });
        return moved;
    }

    fn free(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const o: *Owned = @ptrCast(@alignCast(p));
        _ = o.out.remove(@intFromPtr(memory.ptr));
        o.parent.rawFree(memory, alignment, ret_addr);
    }
};

/// What a problem is about, without the details that change when steps are
/// dropped: its text up to the first `:` or `(`, with every number as `N`.
fn kindOf(gpa: Allocator, problem: []const u8) Allocator.Error![]u8 {
    const end = std.mem.indexOfAny(u8, problem, ":(") orelse problem.len;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var in_number = false;
    for (std.mem.trim(u8, problem[0..end], " ")) |c| {
        const digit = std.ascii.isDigit(c);
        if (!digit or !in_number) try out.append(gpa, if (digit) 'N' else c);
        in_number = digit;
    }
    return out.toOwnedSlice(gpa);
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn containsName(list: []const []const u8, item: []const u8) bool {
    for (list) |x| if (eql(x, item)) return true;
    return false;
}

test "the kind of a problem leaves out what changes" {
    const gpa = std.testing.allocator;
    const a = try kindOf(gpa, "Dlg2 cannot be left: no available action");
    defer gpa.free(a);
    try std.testing.expectEqualStrings("DlgN cannot be left", a);
    const b = try kindOf(gpa, "request 12 (Op.Run) lost");
    defer gpa.free(b);
    try std.testing.expectEqualStrings("request N", b);
}
