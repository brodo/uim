//! The runtime: `Runtime(M)` runs the compiled machine `M` (compile.zig)
//! against a project's `App`, on the Zig types of that machine
//! (ui-machine-format.md, section 10). It is pure: it never does IO, and is
//! driven with `start`, `send` (or `sendAny`), `edit`, `resolve`, `progress`,
//! `cancel`, `notify`, `refresh`, `startTask`, `post`, `postTask` and
//! `endRun` of a run of a source, and `refuse` of a message its driver could
//! not read. Each returns the event a shell sees,
//! `rejected` for a message it refuses; the effects it asked for come out of
//! `takeStarted`, and the runs of the sources it turned on and off out of
//! `takeSources`, which the driver calls after every message. A driver that
//! counts where the machine goes, as the simulator does, sets `probe`, which
//! is told each way the machine goes that no event shows (`Way`): each case
//! of a route and each error route taken, each call made, ended and let go
//! of, each run turned on and off, each window opened and closed, each
//! question asked, each name the app core stated is sometimes so in a
//! message (`uim.Sometimes`, whose record the runtime installs on the thread
//! while it handles the message), and more. A driver that
//! records a session sets `recorder`, which is told each message the runtime
//! receives, with its data, and what it led to (`message_log.zig` writes them
//! and replays them).
//!
//! A machine has windows, each of a kind it names, with a stack of views,
//! an error, a form and a slot of blocking and detached calls of its own;
//! the app has a slot too, for the calls made in no window. Messages name
//! the window they are for by its id, null for the app, and one `shown`
//! event holds every open window. A machine that names no windows has one,
//! of the kind `main`, which the start opens and nothing closes: `One` is
//! its event as a driver of that window reads it.
//!
//! After each message the runtime turns the runs of the sources on and off:
//! a source of the app, and one of a kind in each window of it with a view
//! open, whose condition holds is on once per request the app core's
//! `sources` gives, once without a type of request, each request a run with
//! an id of its own. A message of a source names its run, and one of a run
//! that is off, or of a kind or a task its source doesn't name, is refused.
//!
//! The runtime has no time, and a message carries none: what an app core
//! knows of the time is in its model, posted by a source as any fact from
//! outside (`uim.Instant`, `uim.host.every`).
//!
//! An operation runs as a call. `prepare` makes the call's request from the
//! model once, and the app core's `step` orders the steps: it asks for one
//! effect at a time, is handed how that ended, and answers with the next
//! effect, `done` or an error. The call keeps its request, the effect it
//! waits for and what `step` keeps between its steps, so waiting is data.
//! Each effect it asks for is a step of it, numbered from 1: a result, a
//! failure and a progress report name the call's id and that step, and one
//! of a step the call has left is refused as `stale`. The
//! calls of one subject that write it run one at a time: such a call whose
//! subject equals that of another writer that has begun waits for it to end
//! before its first step is asked for. A call of an operation that `reads`
//! its subject takes no turn: it begins at once, beside the others. Of the
//! effects that take one turn of the machine's (`def.Effect.turn`), one is in
//! flight at a time: a step that asks for one waits, with no effect handed
//! out, until no effect of the turn asked for before it is in flight, and
//! holds the turn while its effect runs. It never waits for a subject.
//!
//! Memory: an `Event` and everything it points to stay valid until the next
//! call that changes the runtime (every call except `takeStarted` and the
//! queries). Values the runtime hands to `App` hooks are valid only during
//! the hook; the hooks copy what they keep. The request a call carries lives
//! while it is in flight, through the hook that ends it, and the request of
//! the effect it waits for until the step after it is asked for. Values a
//! hook returns are allocated with the allocator it is given; the runtime
//! copies an effect's request `step` answers with. When memory runs out, the
//! runtime aborts, as the host does: no message and no hook returns
//! `OutOfMemory`.
//!
//! Types: the runtime stores the values of a machine in its unions, one case
//! per view, operation, effect, form or list. A hook of the app core never
//! sees one: it is called for a view, an operation, a form or a list that is
//! known at compile time, with the types of that case. A driver hands a
//! union in, with `resolve`, `progress`, `edit` and `notify`, and the runtime
//! checks its case.
//!
//! Who owns a value: a call in flight owns one copy of the context and the
//! payload of the action behind it, which its call, its `then` and its
//! error routes read, and what the call keeps between its steps
//! (`M.KeptOf(op)`), with what `step` allocated for it with `keep`: both go
//! when the runtime lets go of the call. An open view owns its params, and a view that closes
//! while a message is handled lives until the next message begins, so the
//! context of an action points into the top view's params. A call lives
//! while it is in flight; a driver that needs it longer copies it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const m = @import("machine.zig");
const indexOf = m.indexOf;
const toEnum = m.toEnum;
const typed = @import("typed.zig");
const check = @import("check.zig");
const must = @import("must.zig").must;
const assertions = @import("assertions.zig");
const Always = assertions.Always;

/// A message that takes more steps than this through routes, operations and
/// error routes without showing a view fails the machine.
pub const max_steps = 1000;

/// The machine is broken: a bug, not a user error. Every later message returns it again.
pub const Failed = struct {
    reason: Reason,
    cause: []const u8,

    pub const Reason = enum(u32) {
        /// The app core and the machine disagree: a view that may not be
        /// shown has no view below it, or a param is missing; or a view would
        /// be one more than the machine's `max_depth` in a window's stack.
        internal = 0,
        /// A target that needs an open view was reached with none open.
        no_view = 1,
        /// More than `max_steps` steps without showing a view.
        loop = 2,
        /// An operation failed with an error that has no error route.
        no_error_route = 3,
    };
};

/// The id of the first window opened: in a machine that names no windows,
/// that of its one window of the kind `main`, which the start opens.
pub const main_window: u64 = 1;

/// `Failed` by a name that `Runtime(M).Failed` doesn't hide.
const MachineFailed = Failed;

/// Which part of a quit the app is in.
pub const Quit = enum(u32) {
    /// No quit is on its way.
    none = 0,
    /// The call of the operation a quit runs first (`at_quit`) runs: the app takes no action
    /// but those of the view that call asks with, and the quit is withdrawn where the call
    /// ends `Cancelled`.
    deciding = 1,
    /// The quit waits for the calls that run to end, each told to stop: `finished` follows
    /// the last.
    waiting = 2,
};

/// What covers an open view of a window's stack.
pub const Covered = enum(u32) {
    /// Nothing: it is the top view, which takes the input.
    none = 0,
    /// Foldouts, popovers and menus alone: an action it offers is taken, the runtime closing
    /// them first in the same message.
    transient = 1,
    /// A dialog: it takes nothing until the dialog closes.
    dialog = 2,
};

/// Why a message was refused.
pub const RejectedReason = enum(u32) {
    /// The message arrived before `start`, or it is an action or a task and
    /// the session has finished.
    not_running = 0,
    /// `start` was called twice.
    already_started = 1,
    /// The message was sent for an older view stack, or it reports for a
    /// step its call has left: a result, a failure or progress of an
    /// effect the call asked for before the one it waits for.
    stale = 2,
    /// The machine waits for a call that keeps the action out, or the app
    /// is quitting and takes nothing but the reports of its calls.
    busy = 3,
    /// The top view has no such action.
    no_such_action = 4,
    /// The `when` of the action or the task doesn't hold, or the request is
    /// not the sender's to resolve.
    not_available = 5,
    /// The payload is not the case of the action, or the progress data not
    /// that of the effect its call waits for.
    wrong_payload = 6,
    /// No open view has the form of the edit.
    no_form = 7,
    /// A request id the runtime never handed out, or a step its call has
    /// not reached.
    unknown_request = 8,
    /// The operation of the request can't be cancelled, or a close of its
    /// window waits for it.
    not_cancellable = 9,
    /// The task is running already.
    already_running = 10,
    /// A value of the message could not be read, as it can across the C ABI.
    unreadable = 11,
    /// The run of a source the message names is off: the runtime turned it
    /// off, or it ended.
    run_off = 12,
    /// The kind or the task is not the message's to name: a run's of one its
    /// source doesn't name, or a `notify` or a `start_task` of one a source
    /// names, which comes with a run of it.
    wrong_source = 13,
};

/// What `validate` says of a field of a form. Only a valid field lets its
/// form be valid.
pub const FieldState = enum {
    /// Nothing is wrong with it.
    valid,
    /// It is not valid, and says nothing yet: it has no error to show.
    quiet,
    /// It is not valid, and shows its error.
    @"error",
};

/// Why an action of the top view can't run now, of the reasons of `M`: a
/// call keeps it out; its `when` doesn't hold, with the reason of a condition
/// that names its reasons, null for one that names none or can't hold in
/// the view; or its form is not valid. A submit whose form is not valid is
/// the form's to refuse: it is not rejected.
fn Refusal(comptime Reason: type) type {
    return union(enum) { busy, not_available: ?Reason, form };
}

/// The app core and the machine disagree where no operation can take the blame.
const Broken = error{Broken};

/// The text of `format` with `args`, allocated in `a`.
fn print(a: Allocator, comptime format: []const u8, args: anytype) []const u8 {
    return must(std.fmt.allocPrint(a, format, args));
}

/// The runtime of the compiled machine `M`: `uim.Compiled(machine)`.
pub fn Runtime(comptime M: type) type {
    return struct {
        const Self = @This();
        /// The tables, known at compile time.
        const tables: m.Tables = M.machine;

        /// A machine without operations has no value of `M.Operation`, and so
        /// none of a call, a request or the box of one.
        const has_operations = M.machine.operations.len != 0;
        /// A machine without sources has no value of `M.Source`, and so no run.
        const has_sources = M.machine.sources.len != 0;
        /// What the app core states is sometimes so.
        const Stating = assertions.Sometimes(M);

        /// The live state the conditions read.
        pub const State = M.State;

        /// The error that led to a view.
        pub const ErrorInfo = M.ErrorInfo;

        /// A failed operation or effect (`M.OpError`). `name` selects the
        /// error route, e.g. `Sync.Conflict`.
        pub const OpError = M.OpError;

        /// An open view, the params it holds, and the error it holds: that of the call whose
        /// error route opened it, or showed it again on top, null for a view another way opened.
        pub const Frame = struct {
            view: M.View,
            params: M.ViewParams,
            @"error": ?M.ViewError = null,

            /// The error it holds as a condition reads it.
            pub fn errorInfo(f: Frame) ?ErrorInfo {
                const e = f.@"error" orelse return null;
                return .{ .name = e.name, .cause = e.cause };
            }
        };

        /// The context of an operation: which one, the user action behind it,
        /// and where it happened. For a background task `action` is null and
        /// `task` names the task. `form` is the form the action submitted:
        /// that of the view it was sent in, for an action that needs a valid
        /// form; only the first operation the action runs has it. `id` is
        /// the id of the call, which each of its effects is resolved under.
        /// `window` is the window it was made in, as it was then, null for a
        /// call made in no window: of the start, an app action or an app task.
        pub const OpCall = struct {
            op: M.Operation,
            action: ?M.Action,
            payload: M.Payload,
            params: M.OpParams,
            form: ?M.Form = null,
            view: ?M.View,
            stack: []const M.View,
            task: ?M.Task = null,
            mode: m.Mode,
            id: u64,
            window: ?M.WindowRef = null,
        };

        /// The call of the operation `op` as a hook of the app core gets it:
        /// what an `OpCall` holds, with the params of `op`. `action` is one of
        /// the actions that can reach `op` with its payload, null for a call
        /// without one if `op` can run without one (`M.CallAction(op)`).
        /// `request` is the request `prepare` made, and `subject` what the
        /// call acts on: both null in `prepare`, and `subject` for an
        /// operation without a subject. `step` is the effect the call waits
        /// for with its request, and in `step` the one that just ended; null
        /// before the first, and while the call waits for one of its subject.
        /// `effect` is the effect of `step`, null where `step` is. `kept` is
        /// what the call keeps between its steps (`M.KeptOf(op)`), which only
        /// `step` writes, through `StepCall(op)`: null in `prepare` and
        /// `subject`, and in `applyError` for a call that was not prepared.
        /// `asking` is the view the call asks the person with while it asks
        /// (`asks`), which `doing` reads; then `step` and `effect` are null.
        /// `cancelling` is true while the call is marked as cancelling, as
        /// `Running.cancelling` is: from `cancel` until a step ends with
        /// `Cancelled` or a question ends. A function that `step` and another
        /// hook of a call both use takes a `Call(op)`, and `step` hands it
        /// `call.read()`.
        pub fn Call(comptime op: M.Operation) type {
            return struct {
                action: M.CallAction(op),
                params: M.OpParamsOf(op),
                form: ?M.Form,
                view: ?M.View,
                stack: []const M.View,
                task: ?M.Task,
                mode: m.Mode,
                id: u64,
                window: ?M.WindowRef,
                request: ?M.OpRequestOf(op),
                subject: ?M.Subject,
                step: ?M.StepOf(op),
                effect: ?M.Effect,
                kept: ?*const M.KeptOf(op),
                asking: ?M.View = null,
                cancelling: bool = false,
            };
        }

        /// The call of the operation `op` as `step` gets it: what `Call(op)`
        /// holds, with what the call keeps between its steps, which `step`
        /// reads and writes. `kept` starts as `.{}` and lives from the first
        /// step to the end of the call. `keep` allocates what `step` puts in
        /// `kept`: its memory lives as long as the call, and the runtime
        /// frees it when the call ends, with `done`, with an error, or as a
        /// call a newer one replaced, so what `step` answers with may point
        /// into it. `request` is the request `prepare` made, which a call has
        /// before its first step: for an operation without a request type,
        /// the empty request every such call has. `stopping` is true from the
        /// step that hears its window close, or the app quit, on: every
        /// effect it asks for is told to stop as it is handed out, and where
        /// it ends, no target, `then` or error route of it is followed. What
        /// is left to do then, such as recording what a command that wrote
        /// did, is the app core's. `cancelling` is the mark of `Call(op)`: a
        /// step handed a result that came too late for a cancel sees it held.
        pub fn StepCall(comptime op: M.Operation) type {
            return struct {
                action: M.CallAction(op),
                params: M.OpParamsOf(op),
                form: ?M.Form,
                view: ?M.View,
                stack: []const M.View,
                task: ?M.Task,
                mode: m.Mode,
                id: u64,
                window: ?M.WindowRef,
                request: M.OpRequestOf(op),
                subject: ?M.Subject,
                step: ?M.StepOf(op),
                effect: ?M.Effect,
                kept: *M.KeptOf(op),
                keep: Allocator,
                stopping: bool = false,
                /// Null: a call is handed a step only once its question ended.
                asking: ?M.View = null,
                cancelling: bool = false,

                /// The call as the other hooks of a call get it: the same
                /// values, with `kept` as a `*const` to the same value and
                /// without `keep`. It takes the call by value, as `step` is
                /// handed it, and what it returns points into nothing of it.
                pub fn read(call: @This()) Call(op) {
                    var out: Call(op) = undefined;
                    inline for (@typeInfo(Call(op)).@"struct".field_names) |name| {
                        @field(out, name) = @field(call, name);
                    }
                    return out;
                }
            };
        }

        /// A call in flight. `call` says which operation it is of, under
        /// which id and in which mode. `request` is what `prepare` made of
        /// it, the case of its operation, and `subject` what it acts on, as
        /// the app core named it, for an operation with a subject. `effect`
        /// is the effect it waits for, with its request: what an executor
        /// runs. It is null while the call waits for a call of its subject.
        /// `step` is the number of that effect among those the call asked
        /// for, 1 for the first, 0 before it: its result, its failure and
        /// its progress name it with the id of the call.
        pub const Request = struct {
            call: OpCall,
            request: M.OpRequest,
            cancellable: bool,
            subject: ?M.Subject,
            effect: ?M.Request = null,
            step: u32 = 0,
            /// The call asked for its effect while it stops, its window closing or the app
            /// quitting (`StepCall(op).stopping`): the driver tells the effect to stop as it
            /// hands it out, an executor's job and a shell's own effect alike.
            stopping: bool = false,

            /// The outcome never navigates: a concurrent operation, or a task.
            pub fn background(r: *const Request) bool {
                return r.call.mode == .concurrent;
            }

            /// The effect the call waits for, if it has begun.
            pub fn waitsFor(r: *const Request) ?M.Effect {
                return if (r.effect) |e| std.meta.activeTag(e) else null;
            }
        };

        /// What the `prepare` hook makes of the operation `op`.
        pub fn Prepared(comptime op: M.Operation) type {
            return union(enum) {
                /// The request of the call, which every step reads.
                request: M.OpRequestOf(op),
                /// Fail before any step, e.g. `Form.Invalid`.
                fail: OpError,
            };
        }

        /// What a `prepare` hook made, with the request as the runtime stores it.
        const Made = union(enum) {
            request: M.OpRequest,
            fail: OpError,
        };

        /// How an effect ended. A result is the case of the effect.
        pub const Outcome = union(enum) {
            result: M.Result,
            failure: OpError,
        };

        /// The effect of a call that ended, and how.
        pub const Ending = struct {
            effect: M.Effect,
            outcome: Outcome,
        };

        /// What the `step` hook answered, on the runtime's unions: an effect, `done`, an
        /// error, or a question, one of the views the operation asks with and its params.
        pub const Asked = union(enum) {
            effect: M.Request,
            done,
            fail: OpError,
            ask: M.ViewParams,
        };

        /// What `step` is handed after its first step: how the effect it waited for ended,
        /// or how the question it asked ended.
        pub const Handed = union(enum) {
            ended: Ending,
            asked: Reply,
        };

        /// How a question ended, on the runtime's unions: `M.Asked(op)` of the call's
        /// operation.
        pub const Reply = union(enum) {
            /// An action of the view that answers (`.answer`), with its payload.
            answered: struct { view: M.View, action: M.Action, payload: M.Payload },
            /// `Cancelled`: by the view's `.cancel`, the driver's `cancel`, the close of the
            /// window or a quit.
            cancelled: OpError,
        };

        /// A call in flight, as the reading hooks `state`, `viewModel` and
        /// `project` get it: data, without words. `call(op)` reads what the
        /// call was made with, for a call of `op`. Only the runtime makes
        /// one, with its record of the call: a driver has the list from
        /// `Runtime.running`.
        pub const Running = struct {
            id: u64,
            op: M.Operation,
            mode: m.Mode,
            /// The id of the window it was made in, null for no window.
            window: ?u64,
            /// The background task it belongs to, if any.
            task: ?M.Task,
            cancellable: bool,
            cancelling: bool,
            /// What the call acts on, for an operation with a subject.
            subject: ?M.Subject,
            /// The effect it waits for; null while it waits for a call of
            /// its subject to end.
            effect: ?M.Effect,
            /// The data of the latest progress report of that effect: its case.
            /// Null for a call whose effect reported nothing.
            progress: ?M.Progress,
            /// The view the call asks the person with, open over its window; null while it
            /// asks nothing. A call that asks waits for no effect, and one that blocks lets
            /// the actions of that view through.
            asking: ?M.View = null,
            /// The runtime's record of the call, which `call` reads.
            made: *const Box,

            /// The call as the other hooks of a call of `op` get it, if it
            /// is one, while the hook it was handed to runs: its action with
            /// the payload, its params, the request `prepare` made, its
            /// subject, the step it waits for and what it kept, all of
            /// them the call's, read-only. Null for a call of another
            /// operation.
            pub fn call(in_flight: *const Running, comptime op: M.Operation) ?Call(op) {
                if (in_flight.op != op) return null;
                return callFrom(op, &in_flight.made.request.call, in_flight.made);
            }
        };

        /// A run of a source: one request of it, on from when the runtime
        /// turns it on until the runtime turns it off or it ends. Its id is
        /// what its messages name: `post`, `postTask` and `endRun`.
        pub const Run = struct {
            id: u64,
            source: M.Source,
            /// The case of `source`: `void` for a source without a type of request.
            request: M.SourceRequest,
            /// The id of the window it is on in, null for a source of the app.
            window: ?u64 = null,
        };

        /// A run the runtime turned on or off, as `takeSources` hands it out.
        pub const Switched = union(enum) {
            on: Run,
            off: Run,
        };

        /// A call in flight, as the `shown` event lists it: the fields of
        /// its `Running` but the runtime's record of the call, which the
        /// event outlives, and what it is doing, in the app's words. An
        /// event is data: a driver copies it whole. An entry is what a shell
        /// and a driver read of a call, and is not handed to a hook: a
        /// driver that wants what a hook says of the calls in flight asks
        /// the runtime.
        pub const Entry = struct {
            id: u64,
            op: M.Operation,
            mode: m.Mode,
            window: ?u64,
            task: ?M.Task,
            cancellable: bool,
            cancelling: bool,
            subject: ?M.Subject,
            effect: ?M.Effect,
            progress: ?M.Progress,
            asking: ?M.View = null,
            /// What the app core's `doing` hook says of the call, asked once
            /// when the event is built, and empty for an app core without one.
            doing: []const u8 = "",

            /// The fields of a `Running` an entry holds: all but `made`.
            const shared = blk: {
                const all = @typeInfo(Running).@"struct".field_names;
                var out: [all.len - 1][]const u8 = undefined;
                var i = 0;
                for (all) |name| if (!std.mem.eql(u8, name, "made")) {
                    out[i] = name;
                    i += 1;
                };
                const done = out;
                break :blk done;
            };

            /// The entry of the call `in_flight` is, with the words `doing`.
            pub fn of(in_flight: Running, doing: []const u8) Entry {
                var out: Entry = undefined;
                inline for (shared) |name| @field(out, name) = @field(in_flight, name);
                out.doing = doing;
                return out;
            }

            comptime {
                const fields = @typeInfo(Entry).@"struct".field_names;
                if (fields.len != shared.len + 1)
                    @compileError("an Entry is a Running but its `made`, and its `doing`");
                for (shared) |name| {
                    if (@FieldType(Entry, name) != @FieldType(Running, name))
                        @compileError("an Entry has the field " ++ name ++ " of a Running");
                }
            }
        };

        /// What the app core's `validate` hook says of the form `form`: its
        /// fields as the app core holds them, and per field an error and a
        /// hint, null for none, and whether it is quiet. A field with an
        /// error is not valid and shows it; one that is quiet and has no
        /// error is not valid and shows nothing yet; any other is valid
        /// (`state`). The form is valid when every field is.
        pub fn Checked(comptime form: M.Form) type {
            return struct {
                const names = @typeInfo(M.FieldsOf(form)).@"struct".field_names;

                fields: M.FieldsOf(form),
                errors: M.NotesOf(form) = .{},
                hints: M.NotesOf(form) = .{},
                quiet: M.FlagsOf(form) = .{},

                pub fn valid(c: Checked(form)) bool {
                    inline for (names) |name| {
                        if (@field(c.errors, name) != null or @field(c.quiet, name)) return false;
                    }
                    return true;
                }

                /// What the form says of `field`.
                pub fn state(c: Checked(form), field: M.FieldOf(form)) FieldState {
                    inline for (names) |name| if (field == @field(M.FieldOf(form), name)) {
                        if (@field(c.errors, name) != null) return .@"error";
                        return if (@field(c.quiet, name)) .quiet else .valid;
                    };
                    unreachable;
                }

                /// `field` says nothing of its error yet: a field with an
                /// error loses it and is quiet, so it stays not valid. A
                /// field without one stays as it is.
                pub fn quieten(c: *Checked(form), field: M.FieldOf(form)) void {
                    inline for (names) |name| if (field == @field(M.FieldOf(form), name)) {
                        if (@field(c.errors, name) == null) return;
                        @field(c.errors, name) = null;
                        @field(c.quiet, name) = true;
                    };
                }
            };
        }

        /// What `validate` said of a form: the case of the form.
        pub const CheckedForm = @Union(.auto, M.Form, form_names, &checked_types, &@splat(.{}));
        const form_names = @typeInfo(M.Form).@"enum".field_names;
        const checked_types: [form_names.len]type = blk: {
            var out: [form_names.len]type = undefined;
            for (&out, form_names) |*T, name| T.* = Checked(@field(M.Form, name));
            break :blk out;
        };

        /// The form of the top view, as a shell renders it: what the app
        /// core's `validate` said of it, whether it is valid, how many
        /// edits of it the runtime has received in the session, those it
        /// refused too, and how many submits of it the form refused because
        /// it was not valid. A shell that counts the edits it sends for the
        /// form knows by `edits` whether the event includes every one of
        /// them, and one that keeps `refused` knows a submit was refused.
        pub const Form = struct {
            valid: bool,
            edits: u64,
            refused: u64,
            checked: CheckedForm,

            /// Which form it is.
            pub fn form(f: *const Form) M.Form {
                return std.meta.activeTag(f.checked);
            }

            /// What the form says of `field`, if it is the form `of`.
            pub fn state(f: *const Form, comptime of: M.Form, field: M.FieldOf(of)) ?FieldState {
                if (f.form() != of) return null;
                return @field(f.checked, @tagName(of)).state(field);
            }
        };

        /// An open view as a `Shown` event has it: which view, its kind, its
        /// params and its view model, which the app core built for this
        /// event, and what it offers now by its own rules. `params` are the
        /// runtime's, not a copy. `actions` are the actions its view offers
        /// now, its own, the global ones it takes and the app's, each by its
        /// `when` read with the view's params, the error it holds and what the
        /// app core gives an action of it; a call in flight keeps an action
        /// out of every entry alike. `withheld` are its actions not offered
        /// for a reason of their condition, each with its words; no action is
        /// in both. `form` is its view's form, as `validate` says it now, if
        /// it has one. `covered` says what is over it: a shell draws each
        /// view's controls from its entry whatever covers it, and an action of
        /// an entry `transient` covers is taken, the runtime closing the views
        /// over it first.
        pub const OpenView = struct {
            view: M.View,
            kind: m.Kind,
            params: M.ViewParams,
            view_model: M.ViewModel,
            actions: []const M.Action = &.{},
            withheld: []const Withheld = &.{},
            form: ?Form = null,
            covered: Covered = .none,

            /// The view model, if the view is `of`.
            pub fn modelOf(open: *const OpenView, comptime of: M.View) ?M.ViewModelOf(of) {
                if (open.view != of) return null;
                return @field(open.view_model, @tagName(of));
            }

            /// The params, if the view is `of`.
            pub fn paramsOf(open: *const OpenView, comptime of: M.View) ?M.ViewParamsOf(of) {
                if (open.view != of) return null;
                return @field(open.params, @tagName(of));
            }
        };

        /// An action of the top view, its own or a global one it accepts,
        /// that is not offered because its `when` names a condition with
        /// reasons, which gives `.no`: the reason, and `why`, the reason in
        /// the app's words, which the app core's `whyNot` hook says for the
        /// action, asked once when the event is built.
        pub const Withheld = struct {
            action: M.Action,
            reason: M.Reason,
            why: []const u8,
        };

        /// An open window as a `Shown` event has it: its id, its kind and
        /// its params, and what it shows. `stack` is its open views, the
        /// bottom one first and the top one last, empty while a blocking call
        /// of its own runs before its first view: render each from its entry,
        /// its controls by what the entry offers and withholds. `actions` are
        /// what a send to the window takes now: those the top view offers, and
        /// those a view under it offers that only transient views cover and
        /// the top view doesn't take; with no view open, the action that
        /// closes and the app's. An action whose condition names no reasons
        /// or can't hold in the view, one a call keeps out and a submit whose
        /// form is not valid are offered and withheld by no entry. `revision`
        /// changes whenever its view stack changes; the shell passes it back
        /// with `send`, `edit` and `slice`. `error` is the runtime's, not a
        /// copy. `closing` says that a close waits for its calls to end: it
        /// offers no action but the one that quits. `front` counts the
        /// windows the app opened or brought to the front up to its last
        /// time: a shell brings forward, in the order of their numbers, the
        /// windows whose number grew since it drew them.
        pub const OpenWindow = struct {
            id: u64,
            kind: M.WindowKind,
            params: M.Window,
            stack: []const OpenView,
            @"error": ?ErrorInfo,
            actions: []const M.Action,
            revision: u64,
            closing: bool,
            front: u64,

            /// The window as a hook is handed it: its id and its params.
            pub fn ref(open: *const OpenWindow) M.WindowRef {
                return .{ .id = open.id, .window = open.params };
            }

            /// The top view: the last entry of `stack`, which takes the
            /// input, null while no view is open.
            pub fn top(open: *const OpenWindow) ?*const OpenView {
                if (open.stack.len == 0) return null;
                return &open.stack[open.stack.len - 1];
            }

            /// The entry of `view`, wherever it is in the stack: the one
            /// nearest the top if it is open more than once.
            pub fn find(open: *const OpenWindow, view: M.View) ?*const OpenView {
                return findIn(open.stack, view);
            }

            /// The view model of `view`, wherever it is in the stack, as
            /// `find` finds its entry.
            pub fn modelOf(open: *const OpenWindow, comptime view: M.View) ?M.ViewModelOf(view) {
                return (open.find(view) orelse return null).modelOf(view);
            }

            /// The params of `view`, wherever it is in the stack, as `find`
            /// finds its entry.
            pub fn paramsOf(open: *const OpenWindow, comptime view: M.View) ?M.ViewParamsOf(view) {
                return (open.find(view) orelse return null).paramsOf(view);
            }
        };

        /// The windows are as a message left them: one opened, closed or was
        /// brought to the front, a view opened or closed, was shown again, or
        /// the data of an open view changed. `windows` is every open window,
        /// in the order they opened, none at all a normal state.
        /// `app_actions` are the app's actions offered with no window, and
        /// `error` the app's error that no window shows: that of a call made
        /// in no window whose error route went on to no window, until an
        /// accepted action of the app clears it, and `app_error_model` its
        /// model, which the app core's `appErrorModel` built for this event:
        /// null where there is no app's error, and where the machine names no
        /// `app_error_model`. `running` lists the calls in flight, each with its window, its
        /// progress and what it is doing; `blocking` finds the one a window
        /// waits for. `quit` says which part of a quit the app is in:
        /// `deciding` while the call of the operation a quit runs first runs,
        /// when no action is offered but those of the view it asks with, and
        /// `waiting` while the quit waits for the calls of `running` to end,
        /// when no action is offered and none of them can be cancelled.
        /// `withdrawn` counts the quits withdrawn in the session, a number that
        /// grows. A shell draws every window from it, makes those it doesn't
        /// have and closes those it has that it doesn't list.
        pub const Shown = struct {
            windows: []const OpenWindow,
            app_actions: []const M.Action,
            @"error": ?ErrorInfo,
            app_error_model: ?M.AppErrorModel = null,
            running: []const Entry,
            quit: Quit,
            withdrawn: u32,

            /// The open window `id`, if it is open.
            pub fn window(shown: *const Shown, id: u64) ?*const OpenWindow {
                for (shown.windows) |*w| if (w.id == id) return w;
                return null;
            }

            /// The blocking call the window `id` waits for, or the app for
            /// null, if any: the entry of `running` of that window whose mode
            /// is blocking and that asks nothing. While it asks, the window
            /// waits for the person.
            pub fn blocking(shown: *const Shown, id: ?u64) ?*const Entry {
                for (shown.running) |*r| if (r.mode == .blocking and r.asking == null and r.window == id) return r;
                return null;
            }
        };

        /// The entry of `view` in `stack`: the one nearest the top if it is
        /// open more than once.
        fn findIn(stack: []const OpenView, view: M.View) ?*const OpenView {
            var i = stack.len;
            while (i > 0) {
                i -= 1;
                if (stack[i].view == view) return &stack[i];
            }
            return null;
        }

        /// The event of a machine of one kind, which names no windows, as a
        /// driver of its one window reads it, such as a test that sends one
        /// message after another: its window's stack, error, actions and
        /// revision as the shown event, the form and what is withheld of its
        /// top view as its entry says, and `waiting` where the window
        /// has no view while a blocking call runs, as at a start that waits.
        /// `window` is the id of the one window: the start opens it, and it
        /// never closes.
        pub const One = struct {
            pub const window: u64 = main_window;

            /// The one window as a shown event of one window has it. `stack`
            /// is never empty, and `running` is every call in flight, each
            /// with its window, the same for every view; `blocking` finds the
            /// one the machine waits for.
            pub const Shown = struct {
                stack: []const OpenView,
                @"error": ?ErrorInfo,
                form: ?Form,
                actions: []const M.Action,
                withheld: []const Withheld,
                running: []const Entry,
                revision: u64,
                quit: Quit,
                withdrawn: u32,

                /// The top view: the last entry of `stack`, which takes the input.
                pub fn top(shown: *const One.Shown) *const OpenView {
                    return &shown.stack[shown.stack.len - 1];
                }

                /// The entry of `view`, wherever it is in the stack: the one
                /// nearest the top if it is open more than once.
                pub fn find(shown: *const One.Shown, view: M.View) ?*const OpenView {
                    return findIn(shown.stack, view);
                }

                /// The view model of `view`, wherever it is in the stack, as
                /// `find` finds its entry.
                pub fn modelOf(shown: *const One.Shown, comptime view: M.View) ?M.ViewModelOf(view) {
                    return (shown.find(view) orelse return null).modelOf(view);
                }

                /// The params of `view`, wherever it is in the stack, as `find`
                /// finds its entry.
                pub fn paramsOf(shown: *const One.Shown, comptime view: M.View) ?M.ViewParamsOf(view) {
                    return (shown.find(view) orelse return null).paramsOf(view);
                }

                /// The blocking call the machine waits for, if any: the entry
                /// of `running` whose mode is blocking and that asks nothing.
                pub fn blocking(shown: *const One.Shown) ?*const Entry {
                    for (shown.running) |*r| if (r.mode == .blocking and r.asking == null) return r;
                    return null;
                }
            };

            pub const Event = union(enum) {
                shown: *const One.Shown,
                /// The machine waits for a blocking call and no view is open
                /// yet, as it can at `start`. There is nothing to show.
                waiting,
                rejected: Rejected,
                finished,
                failed: MachineFailed,
            };
        };

        /// `ev` as a driver of the one window of a machine of one kind reads
        /// it (`One`), valid as long as `ev`.
        pub fn oneEvent(rt: *Self, ev: Event) One.Event {
            if (comptime M.names_windows) @compileError("a machine that names its windows has no one window");
            return switch (ev) {
                .rejected => |r| .{ .rejected = r },
                .finished => .finished,
                .failed => |f| .{ .failed = f },
                .shown => |s| {
                    const w = s.window(main_window).?;
                    if (w.stack.len == 0) return .waiting;
                    const out = must(rt.shown_arena.allocator().create(One.Shown));
                    const on_top = &w.stack[w.stack.len - 1];
                    out.* = .{
                        .stack = w.stack,
                        .@"error" = w.@"error",
                        .form = on_top.form,
                        .actions = w.actions,
                        .withheld = on_top.withheld,
                        .running = s.running,
                        .revision = w.revision,
                        .quit = s.quit,
                        .withdrawn = s.withdrawn,
                    };
                    return .{ .shown = out };
                },
            };
        }

        /// A message was refused and nothing ran. `detail` says more about
        /// the reason, for logs; it is not for comparing.
        pub const Rejected = struct {
            message: Message,
            reason: RejectedReason,
            detail: []const u8 = "",

            /// As a log holds it (`typed.logged`): without `detail`, so the check of a message
            /// holds that it was refused, and why, by the reason, and a change of the words alone
            /// changes no check.
            pub fn logged(r: Rejected) Rejected {
                return .{ .message = r.message, .reason = r.reason };
            }
        };

        /// The message a `Rejected` is about. `progress`, `resolve` and
        /// `cancel` hold the id of the request, `post`, `post_task` and
        /// `end_run` that of the run of a source. A `send`, an `edit` or a
        /// `notify` is null if the message named an id the machine doesn't
        /// have, as it can across the C ABI.
        pub const Message = union(enum) {
            start,
            send: ?M.Action,
            edit: ?M.Form,
            notify: ?M.NotificationKind,
            progress: u64,
            resolve: u64,
            cancel: u64,
            start_task: M.Task,
            /// The id of the run.
            post: u64,
            post_task: u64,
            end_run: u64,
        };

        pub const Event = union(enum) {
            shown: *const Shown,
            rejected: Rejected,
            finished,
            failed: Self.Failed,
        };

        /// The machine is broken: what a `failed` event says.
        pub const Failed = MachineFailed;

        /// The project-specific, side-effect-free part of the core. Build one
        /// with `App.of(&impl)`. A hook can't fail: it allocates with `must`,
        /// and `prepare` and `step` fail their operation by returning `fail`.
        pub const App = struct {
            ptr: *anyopaque,
            vtable: *const VTable,

            /// The hooks on the runtime's unions. `of` builds them from the
            /// typed hooks of an implementation. The reading hooks take the
            /// implementation as `*const anyopaque`.
            pub const VTable = struct {
                state: *const fn (Allocator, *const anyopaque, []const Running) State,
                windowState: *const fn (Allocator, *const anyopaque, M.WindowRef, []const Running) M.WindowState,
                opens: *const fn (Allocator, *const anyopaque, M.WindowKind) []const M.Window,
                reopens: *const fn (Allocator, *const anyopaque, *const Box) M.Window,
                prepare: *const fn (Allocator, *const anyopaque, *const OpCall) Made,
                subject: *const fn (Allocator, *const anyopaque, *const OpCall, M.OpRequest) M.Subject,
                step: *const fn (Allocator, *anyopaque, *Box, ?Handed) Asked,
                applyError: *const fn (*anyopaque, *const OpCall, ?*const Box, OpError) void,
                onProgress: *const fn (*anyopaque, *const Box, M.Progress) void,
                viewModel: *const fn (Allocator, *const anyopaque, M.WindowRef, Frame, []const Running) M.ViewModel,
                appErrorModel: *const fn (Allocator, *const anyopaque, M.AppError) M.AppErrorModel,
                doing: *const fn (Allocator, *const anyopaque, *const Box) []const u8,
                whyNot: *const fn (Allocator, *const anyopaque, M.WindowRef, M.Reason, M.Action) []const u8,
                slice: *const fn (
                    Allocator,
                    *const anyopaque,
                    M.WindowRef,
                    Frame,
                    M.List,
                    usize,
                    usize,
                ) ?[]const M.Item,
                edit: *const fn (*anyopaque, M.WindowRef, M.Fields) void,
                onRefused: *const fn (*anyopaque, M.WindowRef, M.Form) void,
                validate: *const fn (Allocator, *const anyopaque, M.WindowRef, M.Form) CheckedForm,
                onOpen: *const fn (*anyopaque, M.WindowRef, Frame) void,
                onClose: *const fn (*anyopaque, M.WindowRef, Frame) void,
                onOpenWindow: *const fn (*anyopaque, M.WindowRef) void,
                onCloseWindow: *const fn (*anyopaque, M.WindowRef) void,
                onExternal: *const fn (*anyopaque, ?M.WindowRef, M.Notification) void,
                sources: *const fn (Allocator, *const anyopaque, ?M.WindowRef, M.Source) []const M.SourceRequest,
                onSourceEnded: *const fn (*anyopaque, ?M.WindowRef, M.SourceRequest, ?OpError) void,
                project: *const fn (Allocator, *const anyopaque, ?M.WindowRef, M.Argument, []const Running) M.Answer,
                given: *const fn (
                    Allocator,
                    *const anyopaque,
                    ?M.WindowRef,
                    ?M.View,
                    M.Action,
                    ?M.ViewParams,
                    []const Running,
                ) M.Context,
            };

            /// Wraps a pointer to an implementation. Each hook that is about
            /// an operation, a view, a list, a form or a notification kind
            /// takes it as a `comptime` parameter and is called with the
            /// types of that one: `M.OpParamsOf(op)` and `M.KeptOf(op)` in
            /// `Call(op)` and `StepCall(op)`,
            /// `M.OpRequestOf(op)` in `Prepared(op)`, `M.Last(op)` and
            /// `M.Next(op)`, built from the effects `op` lists,
            /// `M.StepProgress(op)`, `M.ViewParamsOf(view)`, `M.ErrorHeld(view)`, `M.ViewModelOf(view)`,
            /// `M.ItemOf(list)`, `M.FieldsOf(form)` and `M.NotificationOf(kind)`,
            /// each `void` for one without a type. `running` are the calls
            /// in flight, as data with the latest progress of each; what each is doing is the
            /// event's. A hook is handed the window it is about, `window: M.WindowRef`, its id
            /// and its params, or none: a call has `call.window`, null for one made in no
            /// window. The app core keeps what is a window's by its id. The reading hooks,
            /// `state`, `windowState`, `opens`, `reopens`, `prepare`, `viewModel`, `appErrorModel`,
            /// `validate`, `doing`,
            /// `whyNot`, `slice`, `subject`, `sources`, `project` and `given`, are called on a `*const`
            /// implementation and take `*const T` or `T`: `of` refuses one that takes a pointer it
            /// can write through. What one allocates comes from its arena. The other hooks take
            /// `*T` and change the model.
            /// The implementation declares:
            /// - `state(arena, running) State`: the live state of the app, which the conditions read.
            /// - `windowState(arena, comptime kind, window, running) M.WindowStateOf(kind)`: the
            ///   live state of a window of a kind with a `state`, which a condition reads with
            ///   `.window`, built once per message for each window a condition reads it in. It
            ///   may be left out if no kind has a state.
            /// - `opens(arena, comptime kind) []const M.WindowParamsOf(kind)`: the params of the
            ///   windows `.openEach(kind)` opens, in their order. It may be left out if no target
            ///   is an `.openEach`.
            /// - `reopens(arena, comptime op, call: Call(op)) M.ReopensOf(op)`: the params the
            ///   window of a call of `op` takes once the call is done, where its `then` is a
            ///   `.reopenWith`, or that of the window a `.openWith` opens or brings to the front,
            ///   read from what the call found: `call.request` and `call.kept`. They are of the
            ///   kind the target names, `M.reopenKindOf(op)`. It may be left out if no `then` is
            ///   a `.reopenWith` or a `.openWith`.
            /// - `prepare(arena, comptime op, call: Call(op)) Prepared(op)`: the request of a
            ///   call, made once from the model, or the error that fails it at once. It changes
            ///   nothing: what a call changes when it starts, its first `step` changes. It may be
            ///   left out if no operation has a request type; every call then has an empty one.
            /// - `step(arena, comptime op, call: StepCall(op), last: ?M.Last(op)) M.Next(op)`: the
            ///   reducer, which orders the steps of a call. `last` is null for the first step;
            ///   after that it is the effect that ended, with its result or its error, which
            ///   includes `Cancelled`. It folds that into the model and answers with the request
            ///   of the next effect, with `done`, or with the error that fails the operation.
            ///   An operation that names `asks` may answer, after an effect, with `ask`: one of
            ///   those views with its params, which the runtime opens over the call's window;
            ///   the call then waits with no effect handed out, and `last` of its next step is
            ///   `asked` (`M.Asked(op)`): the answer, by view and action with the action's
            ///   payload, or `Cancelled`. A question fails the call with `Internal` where it is
            ///   of a call of a task or of no window, of a call that stops, at the first step,
            ///   after an effect that ends its call, right after a question that was cancelled,
            ///   or in a window that shows no view. One asked while the call is marked as
            ///   cancelling is cancelled at once: no view opens, and `step` is handed `Cancelled`.
            ///   It reads `call.request`, which `prepare` made. What it found on the way it keeps
            ///   in `call.kept`, allocated with `call.keep`, for the steps after; `call.read()` is
            ///   the call as the other hooks get it, for a function they share. It may be left out
            ///   if the machine has no effects: every call is then done at its first step.
            /// - `subject(arena, comptime op, call: Call(op)) M.Subject`: what the call acts on,
            ///   asked for an operation with a subject once `call.request` is made. It may be
            ///   left out if there is none.
            /// - `viewModel(arena, comptime view, window, params, err: M.ErrorHeld(view), running)
            ///   M.ViewModelOf(view)`: what the shell renders of an open view, asked for each open
            ///   view of each window, with its own params and the error it holds, whenever a
            ///   `Shown` event is built. `err` is `void` for a view no error route opens, the error
            ///   (`M.ErrorOf(view)`) for one only error routes open, and `?` of it for one another
            ///   way opens too: the operation that failed, of those whose error routes open the
            ///   view (`M.FailedInto(view)`), with the error's name, its cause and its data. It may
            ///   be left out if no view has a view model type.
            /// - `appErrorModel(arena, err: M.AppError) M.AppErrorModel`: what the shell shows of
            ///   the app's error, which no window shows, asked once whenever a `Shown` event that
            ///   carries it is built: the operation that failed, of those whose error can stay the
            ///   app's (`M.FailedInTheApp`), with the error's name, its cause and its data. It
            ///   switches over the operations, so one whose error newly can stay the app's doesn't
            ///   compile until it is worded. It may be left out if the machine names no
            ///   `app_error_model`.
            /// - `validate(arena, comptime form, window) Checked(form)`: the fields of the form of
            ///   the window as the app core holds them, with an error and a hint per field and the
            ///   fields that are quiet, not valid with nothing to show yet. It may be left out if
            ///   the machine has no forms.
            /// - `sources(arena, comptime source, window: ?M.WindowRef) M.SourceRequestsOf(source)`:
            ///   the requests of a source whose condition holds, asked after each message for a
            ///   source with a type of request, per window for a source of a kind and with none
            ///   for one of the app: each is a run of it. A source of one run answers `?R`, a
            ///   request or none, and one of many `[]const R`, where a request given twice is one
            ///   run. It may be left out if no source has a type of request.
            /// - `whyNot(arena, comptime condition, window, reason: M.ReasonOf(condition), action:
            ///   M.Action) []const u8`: the reason an action of the top view of the window is
            ///   withheld for, in the app's words for that action, asked once for each entry of
            ///   `withheld` when a `shown` event is built. It switches over the reasons of the
            ///   condition, so a reason with no words doesn't compile. It may be left out if no
            ///   condition names its reasons.
            /// - `project(arena, comptime projection, window, argument: M.ArgumentOf(projection),
            ///   running) M.AnswerOf(projection)`: the answer of a projection of the model for an
            ///   argument, in a window, or in none (`window` null) for a route reached in no
            ///   window, asked when a condition there first reads it while the live state stands,
            ///   and kept, per window and once for the app, as long as the live state is. It
            ///   switches over the projections, so one without an answer doesn't compile. It may
            ///   be left out if the machine declares none.
            /// - `given(arena, comptime view: ?M.View, comptime action, window: ?M.WindowRef,
            ///   params: M.GivenParamsOf(view), running) M.GivenOf(view, action)`: what the app
            ///   core gives `action` where `view`, the top view of the window, takes it, with the
            ///   view's params, or gives the app's `action`, with a null view, window and nothing
            ///   for params: a value of the model, such as the item selected. It is asked where
            ///   the action's `when` first reads it while the live state stands, or the action is
            ///   sent, and kept as long as the live state is; the context of a send takes the
            ///   answer its `when` read. It switches over the actions, so a place given nothing
            ///   is `comptime unreachable`. It may be left out if no action is given anything.
            /// And any of:
            /// - `applyError(comptime op, call: Call(op), err) void`: an error of a call that no
            ///   `step` saw: `Busy`, when the slot is taken and the call is not prepared, the
            ///   error `prepare` failed the call with, which a hook that only reads could not
            ///   keep, `Superseded`, when a newer call of its subject replaced it, and `Cancelled`, for a call
            ///   that waited for its subject before its first step when its window closed or
            ///   the app quit. `call.kept` is what a replaced call kept, which the runtime frees.
            /// - `onProgress(comptime op, call: Call(op), data: M.StepProgress(op)) void`.
            /// - `doing(arena, comptime op, call: Call(op)) []const u8`: what a call in flight
            ///   is doing, in the app's words, asked once per call when a `shown` event is
            ///   built; `call.step` is its step, `call.effect` its effect and `call.kept` what it
            ///   kept. It is the `doing` of the call's entry in the event, which is empty without
            ///   the hook.
            /// - `edit(comptime form, window, fields: M.FieldsOf(form)) void`.
            /// - `onRefused(comptime form, window) void`: the form of the top view of the window
            ///   refused a submit, an action with `valid_form`, because it was not valid. The top
            ///   view is shown again after it, so an app core that shows more of a form after a
            ///   submit, such as the errors of its quiet fields, does so here.
            /// - `onExternal(comptime kind, window: ?M.WindowRef, data: M.NotificationOf(kind))
            ///   void`: a notification, with `notify` or from a run of the source that posts the
            ///   kind; `window` is the run's, null for a source of the app or a `notify`.
            /// - `onSourceEnded(comptime source, window: ?M.WindowRef, request:
            ///   M.SourceRequestOf(source), err: ?OpError) void`: a run of the source ended by
            ///   itself, with the error it ended with or none.
            /// - `slice(arena, comptime view, comptime list, window, params, err: M.ErrorHeld(view),
            ///   offset, limit) ?[]const M.ItemOf(list)`: a range of a long list of the view, or
            ///   null if the app core has none. Default: null.
            /// - `onOpen(comptime view, window, params, err: M.ErrorHeld(view)) void`,
            ///   `onClose(comptime view, window, params) void`: set up and discard per-view state;
            ///   a view opens with the error it holds.
            /// - `onOpenWindow(window) void`, before the first view of a window opens, and
            ///   `onCloseWindow(window) void`, after its last view closed: set up and discard
            ///   what is a window's. A `.reopen` is a close and an open of the same id.
            pub fn of(impl: anytype) App {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                if (comptime check.appCore(T, M)) |problem| @compileError(problem);
                const Wrap = struct {
                    fn self(p: *anyopaque) *T {
                        return @ptrCast(@alignCast(p));
                    }
                    /// The implementation as the reading hooks see it.
                    fn reader(p: *const anyopaque) *const T {
                        return @ptrCast(@alignCast(p));
                    }
                    fn callOf(comptime op: M.Operation, call: *const OpCall, made: ?*const Box) Call(op) {
                        return callFrom(op, call, made);
                    }
                    fn stepCallOf(comptime op: M.Operation, box: *Box) StepCall(op) {
                        const call = callOf(op, &box.request.call, box);
                        var out: StepCall(op) = undefined;
                        inline for (@typeInfo(Call(op)).@"struct".field_names) |name| {
                            const own = comptime std.mem.eql(u8, name, "kept") or std.mem.eql(u8, name, "request");
                            if (comptime !own) @field(out, name) = @field(call, name);
                        }
                        // `step` is asked for once `prepare` made the request.
                        out.request = @field(box.request.request, @tagName(op));
                        out.kept = keptOf(op, box);
                        out.keep = box.arena.allocator();
                        out.stopping = box.stopping;
                        return out;
                    }
                    fn stateHook(a: Allocator, p: *const anyopaque, in_flight: []const Running) State {
                        return reader(p).state(a, in_flight);
                    }
                    fn windowState(
                        a: Allocator,
                        p: *const anyopaque,
                        window: M.WindowRef,
                        in_flight: []const Running,
                    ) M.WindowState {
                        switch (window.kind()) {
                            inline else => |kind| {
                                const name = @tagName(kind);
                                if (comptime M.WindowStateOf(kind) == void) return @unionInit(M.WindowState, name, {});
                                const given: M.WindowStateOf(kind) = reader(p).windowState(a, kind, window, in_flight);
                                return @unionInit(M.WindowState, name, given);
                            },
                        }
                    }
                    fn opens(a: Allocator, p: *const anyopaque, kind: M.WindowKind) []const M.Window {
                        switch (kind) {
                            inline else => |k| {
                                if (comptime !@hasDecl(T, "opens")) return &.{};
                                const given: []const M.WindowParamsOf(k) = reader(p).opens(a, k);
                                const out = must(a.alloc(M.Window, given.len));
                                for (out, given) |*o, params| o.* = @unionInit(M.Window, @tagName(k), params);
                                return out;
                            },
                        }
                    }
                    fn reopens(a: Allocator, p: *const anyopaque, made: *const Box) M.Window {
                        if (comptime !has_operations) unreachable;
                        switch (made.request.call.op) {
                            inline else => |op| {
                                if (comptime M.reopenKindOf(op) == null or !@hasDecl(T, "reopens")) unreachable;
                                const kind = comptime M.reopenKindOf(op).?;
                                const call = callOf(op, &made.request.call, made);
                                const given: M.ReopensOf(op) = reader(p).reopens(a, op, call);
                                return @unionInit(M.Window, @tagName(kind), given);
                            },
                        }
                    }
                    fn onOpenWindow(p: *anyopaque, window: M.WindowRef) void {
                        if (comptime @hasDecl(T, "onOpenWindow")) self(p).onOpenWindow(window);
                    }
                    fn onCloseWindow(p: *anyopaque, window: M.WindowRef) void {
                        if (comptime @hasDecl(T, "onCloseWindow")) self(p).onCloseWindow(window);
                    }
                    fn prepare(a: Allocator, p: *const anyopaque, call: *const OpCall) Made {
                        if (comptime !has_operations) unreachable;
                        switch (call.op) {
                            inline else => |op| {
                                const name = @tagName(op);
                                if (comptime !@hasDecl(T, "prepare"))
                                    return .{ .request = @unionInit(M.OpRequest, name, {}) };
                                const prepared: Prepared(op) = reader(p).prepare(a, op, callOf(op, call, null));
                                return switch (prepared) {
                                    .request => |value| .{ .request = @unionInit(M.OpRequest, name, value) },
                                    .fail => |err| .{ .fail = err },
                                };
                            },
                        }
                    }
                    fn subject(
                        a: Allocator,
                        p: *const anyopaque,
                        call: *const OpCall,
                        request_of: M.OpRequest,
                    ) M.Subject {
                        if (comptime !has_operations or !@hasDecl(T, "subject")) unreachable;
                        switch (call.op) {
                            inline else => |op| {
                                if (comptime !tables.operations[@backingInt(op)].subject) unreachable;
                                var of_op = callOf(op, call, null);
                                of_op.request = @field(request_of, @tagName(op));
                                return reader(p).subject(a, op, of_op);
                            },
                        }
                    }
                    fn step(a: Allocator, p: *anyopaque, made: *Box, last: ?Handed) Asked {
                        if (comptime !has_operations) unreachable;
                        if (comptime !@hasDecl(T, "step")) return .done;
                        // The step types of every operation are built in this one function.
                        @setEvalBranchQuota(1_000_000);
                        switch (made.request.call.op) {
                            inline else => |op| {
                                const of_op: ?M.Last(op) = if (last) |l| lastOf(op, l) else null;
                                const call = stepCallOf(op, made);
                                // The first step is handed no step and no effect, a step after an
                                // effect the one that ended, and one after a question none.
                                const after_effect = last != null and last.? == .ended;
                                Always.at(.step_handed_after_an_effect, (call.step != null) == after_effect);
                                Always.at(.effect_handed_after_an_effect, (call.effect != null) == after_effect);
                                Always.at(.step_call_stops_as_made, call.stopping == made.stopping);
                                const next: M.Next(op) = self(p).step(a, op, call, of_op);
                                return askedOf(op, next);
                            },
                        }
                    }
                    fn applyError(p: *anyopaque, call: *const OpCall, made: ?*const Box, err: OpError) void {
                        if (comptime !has_operations or !@hasDecl(T, "applyError")) return;
                        switch (call.op) {
                            inline else => |op| self(p).applyError(op, callOf(op, call, made), err),
                        }
                    }
                    fn onProgress(p: *anyopaque, made: *const Box, data: M.Progress) void {
                        if (comptime !has_operations or !@hasDecl(T, "onProgress")) return;
                        switch (made.request.call.op) {
                            inline else => |op| {
                                const of_op = progressOf(op, data);
                                self(p).onProgress(op, callOf(op, &made.request.call, made), of_op);
                            },
                        }
                    }
                    fn viewModel(
                        a: Allocator,
                        p: *const anyopaque,
                        window: M.WindowRef,
                        frame: Frame,
                        in_flight: []const Running,
                    ) M.ViewModel {
                        switch (frame.params) {
                            inline else => |params, view| {
                                const name = @tagName(view);
                                if (comptime !@hasDecl(T, "viewModel")) return @unionInit(M.ViewModel, name, {});
                                const held = M.errorHeld(view, frame.@"error");
                                const model: M.ViewModelOf(view) =
                                    reader(p).viewModel(a, view, window, params, held, in_flight);
                                return @unionInit(M.ViewModel, name, model);
                            },
                        }
                    }
                    fn appErrorModel(a: Allocator, p: *const anyopaque, err: M.AppError) M.AppErrorModel {
                        if (comptime M.AppErrorModel == void) unreachable;
                        return reader(p).appErrorModel(a, err);
                    }
                    fn doing(a: Allocator, p: *const anyopaque, made: *const Box) []const u8 {
                        if (comptime !has_operations or !@hasDecl(T, "doing")) return "";
                        switch (made.request.call.op) {
                            inline else => |op| return reader(p).doing(a, op, callOf(op, &made.request.call, made)),
                        }
                    }
                    fn whyNot(
                        a: Allocator,
                        p: *const anyopaque,
                        window: M.WindowRef,
                        reason: M.Reason,
                        action: M.Action,
                    ) []const u8 {
                        if (comptime !M.has_reasons) unreachable;
                        switch (reason) {
                            inline else => |why, tag| {
                                const condition = comptime @field(M.Condition, @tagName(tag));
                                return reader(p).whyNot(a, condition, window, why, action);
                            },
                        }
                    }
                    fn sliceHook(
                        a: Allocator,
                        p: *const anyopaque,
                        window: M.WindowRef,
                        frame: Frame,
                        list: M.List,
                        offset: usize,
                        limit: usize,
                    ) ?[]const M.Item {
                        if (comptime !@hasDecl(T, "slice")) return null;
                        switch (frame.params) {
                            inline else => |params, view| {
                                // Only a list the view declares is asked for.
                                inline for (comptime tables.views[@backingInt(view)].lists) |index| {
                                    const of_view = comptime toEnum(M.List, index);
                                    if (list == of_view) {
                                        const held = M.errorHeld(view, frame.@"error");
                                        const items: []const M.ItemOf(of_view) = reader(p).slice(
                                            a,
                                            view,
                                            of_view,
                                            window,
                                            params,
                                            held,
                                            offset,
                                            limit,
                                        ) orelse return null;
                                        const out = must(a.alloc(M.Item, items.len));
                                        for (out, items) |*item, from|
                                            item.* = @unionInit(M.Item, @tagName(of_view), from);
                                        return out;
                                    }
                                }
                                return null;
                            },
                        }
                    }
                    fn editHook(p: *anyopaque, window: M.WindowRef, fields: M.Fields) void {
                        if (comptime noCase(M.Fields) or !@hasDecl(T, "edit")) return;
                        switch (fields) {
                            inline else => |of_form, form| self(p).edit(form, window, of_form),
                        }
                    }
                    fn onRefused(p: *anyopaque, window: M.WindowRef, form: M.Form) void {
                        if (comptime noCase(M.Fields) or !@hasDecl(T, "onRefused")) return;
                        switch (form) {
                            inline else => |f| self(p).onRefused(f, window),
                        }
                    }
                    fn validate(a: Allocator, p: *const anyopaque, window: M.WindowRef, form: M.Form) CheckedForm {
                        if (comptime noCase(M.Fields)) unreachable;
                        switch (form) {
                            inline else => |f| {
                                const checked: Checked(f) = reader(p).validate(a, f, window);
                                return @unionInit(CheckedForm, @tagName(f), checked);
                            },
                        }
                    }
                    fn onOpen(p: *anyopaque, window: M.WindowRef, frame: Frame) void {
                        if (comptime !@hasDecl(T, "onOpen")) return;
                        switch (frame.params) {
                            inline else => |params, view| {
                                self(p).onOpen(view, window, params, M.errorHeld(view, frame.@"error"));
                            },
                        }
                    }
                    fn onClose(p: *anyopaque, window: M.WindowRef, frame: Frame) void {
                        if (comptime !@hasDecl(T, "onClose")) return;
                        switch (frame.params) {
                            inline else => |params, view| self(p).onClose(view, window, params),
                        }
                    }
                    fn onExternal(p: *anyopaque, window: ?M.WindowRef, notification: M.Notification) void {
                        if (comptime noCase(M.Notification) or !@hasDecl(T, "onExternal")) return;
                        switch (notification) {
                            inline else => |data, kind| self(p).onExternal(kind, window, data),
                        }
                    }
                    fn sourcesHook(
                        a: Allocator,
                        p: *const anyopaque,
                        window: ?M.WindowRef,
                        source: M.Source,
                    ) []const M.SourceRequest {
                        if (comptime noCase(M.SourceRequest)) unreachable;
                        switch (source) {
                            inline else => |s| {
                                const name = @tagName(s);
                                if (comptime M.SourceRequestOf(s) == void or !@hasDecl(T, "sources"))
                                    return &.{@unionInit(M.SourceRequest, name, {})};
                                // A source of one run answers a request or none, one of many a list.
                                const R = M.SourceRequestOf(s);
                                const answered: M.SourceRequestsOf(s) = reader(p).sources(a, s, window);
                                const given: []const R = switch (comptime runsOf(s)) {
                                    .one => if (answered) |one| must(a.dupe(R, &.{one})) else &.{},
                                    .many => answered,
                                };
                                const out = must(a.alloc(M.SourceRequest, given.len));
                                for (out, given) |*item, from| item.* = @unionInit(M.SourceRequest, name, from);
                                return out;
                            },
                        }
                    }
                    fn onSourceEnded(p: *anyopaque, window: ?M.WindowRef, of_run: M.SourceRequest, err: ?OpError) void {
                        if (comptime noCase(M.SourceRequest) or !@hasDecl(T, "onSourceEnded")) return;
                        switch (of_run) {
                            inline else => |of_source, source| self(p).onSourceEnded(source, window, of_source, err),
                        }
                    }
                    fn project(
                        a: Allocator,
                        p: *const anyopaque,
                        window: ?M.WindowRef,
                        argument: M.Argument,
                        in_flight: []const Running,
                    ) M.Answer {
                        if (comptime noCase(M.Argument)) unreachable;
                        switch (argument) {
                            inline else => |of_projection, projection| {
                                const given: M.AnswerOf(projection) =
                                    reader(p).project(a, projection, window, of_projection, in_flight);
                                return @unionInit(M.Answer, @tagName(projection), given);
                            },
                        }
                    }
                    /// The hook typed by the place, found among the places alone.
                    fn givenHook(
                        a: Allocator,
                        p: *const anyopaque,
                        window: ?M.WindowRef,
                        view: ?M.View,
                        action: M.Action,
                        params: ?M.ViewParams,
                        in_flight: []const Running,
                    ) M.Context {
                        @setEvalBranchQuota(1_000_000);
                        inline for (M.given_places) |at| if (sameView(view, at.view) and action == at.action) {
                            const of_view: M.GivenParamsOf(at.view) =
                                if (at.view) |v| @field(params.?, @tagName(v)) else {};
                            const value: M.GivenOf(at.view, at.action) =
                                reader(p).given(a, at.view, at.action, window, of_view, in_flight);
                            var out: M.Context = .{};
                            inline for (@typeInfo(at.type).@"struct".field_names) |name| {
                                @field(out, name) = @field(value, name);
                            }
                            return out;
                        };
                        unreachable; // only a place an action is given something asks
                    }
                    const vtable: VTable = .{
                        .state = stateHook,
                        .windowState = windowState,
                        .opens = opens,
                        .reopens = reopens,
                        .onOpenWindow = onOpenWindow,
                        .onCloseWindow = onCloseWindow,
                        .prepare = prepare,
                        .subject = subject,
                        .step = step,
                        .applyError = applyError,
                        .onProgress = onProgress,
                        .viewModel = viewModel,
                        .appErrorModel = appErrorModel,
                        .doing = doing,
                        .whyNot = whyNot,
                        .slice = sliceHook,
                        .edit = editHook,
                        .onRefused = onRefused,
                        .validate = validate,
                        .onOpen = onOpen,
                        .onClose = onClose,
                        .onExternal = onExternal,
                        .sources = sourcesHook,
                        .onSourceEnded = onSourceEnded,
                        .project = project,
                        .given = givenHook,
                    };
                };
                return .{ .ptr = impl, .vtable = &Wrap.vtable };
            }
        };

        // ---- between the runtime's unions and the types of one operation ----

        /// `call`, a call of `op`, as a hook of the app core gets it, with
        /// what `made`, its box once `prepare` made its request, holds.
        fn callFrom(comptime op: M.Operation, call: *const OpCall, made: ?*const Box) Call(op) {
            const made_request: ?*const Request = if (made) |b| &b.request else null;
            return .{
                .action = M.callAction(op, call.action, call.payload),
                .params = @field(call.params, @tagName(op)),
                .form = call.form,
                .view = call.view,
                .stack = call.stack,
                .task = call.task,
                .mode = call.mode,
                .id = call.id,
                .window = call.window,
                .request = if (made_request) |r| @field(r.request, @tagName(op)) else null,
                .subject = if (made_request) |r| r.subject else null,
                .step = if (made_request) |r| if (r.effect) |e| stepOf(op, e) else null else null,
                .effect = if (made_request) |r| r.waitsFor() else null,
                .kept = if (made) |b| keptOf(op, b) else null,
                .asking = if (made) |b| b.asking else null,
                .cancelling = if (made) |b| b.cancelling else false,
            };
        }

        /// What the call of `box`, a call of `op`, keeps between its steps.
        fn keptOf(comptime op: M.Operation, box: *const Box) *M.KeptOf(op) {
            if (comptime M.KeptOf(op) == void) return @constCast(&{});
            return @ptrCast(@alignCast(box.kept.?));
        }

        /// Makes what a call of `box` keeps, `.{}`, in the call's arena; an
        /// operation without `keeps` has none.
        fn makeKept(box: *Box) void {
            // Made once, before the first step: what `step` reads there is `.{}`.
            Always.at(.kept_made_once, box.kept == null);
            Always.at(.kept_made_before_the_first_step, box.request.step == 0 and box.request.effect == null);
            switch (box.request.call.op) {
                inline else => |op| {
                    const K = M.KeptOf(op);
                    if (comptime K == void) return;
                    const kept = must(box.arena.allocator().create(K));
                    kept.* = .{};
                    box.kept = kept;
                },
            }
        }

        /// `request`, the request of an effect `op` lists, as the step of `op` it is.
        fn stepOf(comptime op: M.Operation, asked: M.Request) M.StepOf(op) {
            const names = comptime @typeInfo(M.StepOf(op)).@"union".field_names;
            inline for (names) |name| {
                if (std.meta.activeTag(asked) == @field(M.Effect, name))
                    return @unionInit(M.StepOf(op), name, @field(asked, name));
            }
            std.debug.panic("{t} waits for {t}, which it doesn't list", .{ op, std.meta.activeTag(asked) });
        }

        /// `ending` as the case of `M.Last(op)` it is. The runtime hands `op`
        /// only an effect it asked for, which is one `op` lists.
        fn lastOf(comptime op: M.Operation, handed: Handed) M.Last(op) {
            const ending = switch (handed) {
                .ended => |e| e,
                .asked => |how| {
                    if (comptime !M.asks(op)) std.debug.panic("{t} was handed a question it can't ask", .{op});
                    const asked: M.Asked(op) = switch (how) {
                        .answered => |x| .{ .result = M.answeredOf(op, x.view, x.action, x.payload) },
                        .cancelled => |e| .{ .failure = e },
                    };
                    return @unionInit(M.Last(op), "asked", asked);
                },
            };
            const names = comptime @typeInfo(M.Last(op)).@"union".field_names;
            inline for (names) |name| {
                if (comptime std.mem.eql(u8, name, "asked")) continue;
                const effect = @field(M.Effect, name);
                if (ending.effect == effect) {
                    const how: M.Ended(effect) = switch (ending.outcome) {
                        .result => |r| .{ .result = @field(r, name) },
                        .failure => |f| .{ .failure = f },
                    };
                    return @unionInit(M.Last(op), name, how);
                }
            }
            std.debug.panic("{t} was handed {t}, which it doesn't list", .{ op, ending.effect });
        }

        /// `data`, the progress of an effect `op` lists, as the case of `M.StepProgress(op)` it is.
        fn progressOf(comptime op: M.Operation, data: M.Progress) M.StepProgress(op) {
            const names = comptime @typeInfo(M.StepProgress(op)).@"union".field_names;
            inline for (names) |name| {
                if (std.meta.activeTag(data) == @field(M.Effect, name))
                    return @unionInit(M.StepProgress(op), name, @field(data, name));
            }
            std.debug.panic("{t} got the progress of {t}, which it doesn't list", .{ op, std.meta.activeTag(data) });
        }

        /// What `step` answered for `op`, on the runtime's unions.
        fn askedOf(comptime op: M.Operation, next: M.Next(op)) Asked {
            switch (next) {
                inline else => |value, tag| {
                    const name = @tagName(tag);
                    if (comptime std.mem.eql(u8, name, "done")) return .done;
                    if (comptime std.mem.eql(u8, name, "fail")) return .{ .fail = value };
                    if (comptime std.mem.eql(u8, name, "ask")) switch (value) {
                        inline else => |params, view| {
                            return .{ .ask = @unionInit(M.ViewParams, @tagName(view), params) };
                        },
                    };
                    return .{ .effect = @unionInit(M.Request, name, value) };
                },
            }
        }

        /// Where a call is in its subject's turn. A call that only reads its
        /// subject never waits, and holds no turn while begun or draining.
        pub const Turn = enum {
            /// It waits for a call of its subject to end; no step was asked for.
            waiting,
            /// It waits for an effect.
            begun,
            /// A newer call replaced it, and it takes no further step. A writer
            /// holds the turn of its subject until the effect in flight ends.
            draining,
        };

        /// Where the step a call is at is in the turn its effect takes, for
        /// an effect that names one (`def.Effect.turn`).
        const InEffectTurn = enum {
            /// Its effect takes no turn, or the call is at no step.
            none,
            /// It asked for its effect, which waits until no effect of the
            /// turn asked for before it is in flight: none was handed out.
            waits,
            /// Its effect was handed out, and holds the turn while in flight.
            holds,
        };

        /// A call in flight, with what the machine needs when it ends.
        /// `arena` holds everything it points to but its effect, which
        /// `step_arena` holds, and its progress. It holds what the call
        /// keeps between its steps too, `kept`, and what `step` allocated
        /// for it: the `keep` of `StepCall(op)`.
        const Box = struct {
            arena: ArenaAllocator,
            request: Request,
            /// What the call keeps between its steps, an `M.KeptOf(op)` in
            /// `arena`: null before the call is made, and for an operation without `keeps`.
            kept: ?*anyopaque = null,
            turn: Turn = .waiting,
            /// Where its step is in the turn of its effect, and when the step
            /// asked for it, counted across every call (`next_asked`).
            in_effect_turn: InEffectTurn = .none,
            asked: u64 = 0,
            then_override: ?m.Target = null,
            /// The context of the action behind it. The params of the call
            /// point into it; its `then` and its error routes read it.
            context: M.Context = .{},
            /// Holds the request of the effect the call waits for.
            step_arena: ArenaAllocator,
            /// The data of the latest progress report of that effect, in `progress_arena`.
            progress: ?M.Progress = null,
            progress_arena: ArenaAllocator,
            /// A call of a task that runs once more (`m.WhileRunning`): it was started while
            /// this call ran, and starts again when the call ends, but cancelled.
            once_more: bool = false,
            /// A call of a task that a start marked while it was cancelling, whatever the task's
            /// `while_running`: the task starts again when the call ends, however it ends.
            again: bool = false,
            /// The id of the window it was made in, null for no window.
            window: ?u64 = null,
            /// Its window closes, or the app quits: `StepCall(op).stopping`.
            stopping: bool = false,
            /// It is marked as cancelling (`cancel`), until a step of its ends with `Cancelled`,
            /// a question of its ends, or it ends: `Running.cancelling` and `Call(op).cancelling`.
            cancelling: bool = false,
            /// The view it asks with, open over its window, while it asks.
            asking: ?M.View = null,
            /// The question `step` answered with, in `step_arena`, until its view is shown.
            ask_params: ?M.ViewParams = null,
            /// `prepare` made its request, and the call was made (`fillRequest`): the probe was
            /// told `made`, and is told `released` as the box is freed.
            prepared: bool = false,
        };

        const FrameBox = struct {
            arena: ArenaAllocator,
            frame: Frame,
        };

        /// What a `when` and a `requires` read. The projections are answered
        /// by the runtime in the window, `answers.answer(p, argument)`, what an
        /// action is given by `given.of(view, action)`, and the window's state
        /// is built when a condition reads it. `error` is the one the top
        /// view holds.
        const ViewCx = struct {
            state: *const State,
            view: ?M.View,
            params: M.ViewParams,
            @"error": ?ErrorInfo,
            answers: Answers,
            window: ?WindowCx,
            given: GivenCx,
        };

        /// What a route's case reads.
        const RouteCx = struct {
            state: *const State,
            view: ?M.View,
            context: M.Context,
            payload: M.Payload,
            @"error": ?ErrorInfo,
            answers: Answers,
            window: ?WindowCx,
        };

        /// What the `when` of a task or a source reads.
        const StateCx = struct {
            state: *const State,
            view: ?M.View,
            window: ?WindowCx,
        };

        /// The answers of the projections in a window, or in none, which a condition reads.
        const Answers = struct {
            rt: *Self,
            /// Null where no window is: the answers are the app's.
            w: ?*Window,

            pub fn answer(x: Answers, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
                return x.rt.answerIn(x.w, p, argument);
            }
        };

        /// What the app core gives the actions of an open view of a window, the one at `at` of
        /// its stack, or the app's actions in none, which a `when` reads.
        const GivenCx = struct {
            rt: *Self,
            /// Null where no window is: what the app's actions are given.
            w: ?*Window,
            at: usize = 0,

            pub fn of(x: GivenCx, comptime view: ?M.View, comptime action: M.Action) M.GivenOf(view, action) {
                return x.rt.givenIn(x.w, x.at, view, action);
            }
        };

        /// The live state of a window, which a condition reads with `.window`.
        const WindowCx = struct {
            rt: *Self,
            w: *Window,

            pub fn state(x: WindowCx) *const M.WindowState {
                return x.rt.windowStateOf(x.w);
            }
        };

        /// A way the machine went that is not seen from outside it: what a
        /// `Probe` is told.
        pub const Way = union(enum) {
            /// A case of a route, by its place among the route's cases.
            case: struct { route: M.Route, case: m.Index },
            /// The `otherwise` of a route.
            otherwise: M.Route,
            /// An error route of the operation's own, by its place among them, and the error the
            /// call ended with, whose cause is valid while the probe is told.
            op_error: struct { op: M.Operation, route: m.Index, @"error": OpError },
            /// An error route of the kind of the window the call was made in, by its place among
            /// the kind's, for the error a call of `op` ended with, whose cause is valid while the
            /// probe is told.
            kind_error: struct { op: M.Operation, kind: M.WindowKind, route: m.Index, @"error": OpError },
            /// An error route of the machine's, by its place among them, for the error a call of
            /// `op` ended with, whose cause is valid while the probe is told.
            machine_error: struct { op: M.Operation, route: m.Index, @"error": OpError },
            /// A call of the operation that follows no route ended with the error: one that
            /// stops, its window closing or the app quitting, one of the background, concurrent
            /// or of a task, one that ends while the app decides to quit, and the call a quit
            /// runs first. The error, whose cause is valid while the probe is told.
            unrouted_error: struct { op: M.Operation, @"error": OpError },
            /// A call of the operation ended without an error.
            ended: M.Operation,
            /// A run of the source was turned on.
            source_on: M.Source,
            /// A run of the source was turned off.
            source_off: M.Source,
            /// The source had two runs on at once, or more.
            source_twice: M.Source,
            /// A start of the task that runs once more was taken while a call of it ran: the
            /// call is marked.
            while_running: M.Task,
            /// A start of the task marked its call `id`, in the window `window` or in none: as a
            /// task that runs once more, or, `again`, while the call was cancelling, which holds
            /// however the call ends.
            marked: struct { task: M.Task, id: u64, window: ?u64, again: bool },
            /// An action or a call that names the task of the call `id` in its `stops` cancelled
            /// that call, as the driver's `cancel` does.
            stopped: u64,
            /// A marked call of the task ended, and a call of it began in its place.
            once_more: M.Task,
            /// A quit was reached while calls ran: the runtime waits for them.
            quitting,
            /// A quit was reached in a machine with an operation a quit runs first: its call
            /// was made, and the app decides.
            quit_called,
            /// The call of the operation a quit runs first ended `Cancelled`: the quit was
            /// withdrawn.
            quit_withdrawn,
            /// A step asked for an effect of the turn while one asked for before it was in
            /// flight: it waits for its turn.
            turn_waited: M.Turn,
            /// A window of the kind opened.
            window_opened: M.WindowKind,
            /// A window of the kind closed.
            window_closed: M.WindowKind,
            /// A window took params of the kind, keeping its id.
            window_reopened: M.WindowKind,
            /// A close of a window of the kind was reached while calls of it ran: it waits for them.
            closing: M.WindowKind,
            /// A call of the operation asked the person with the view (`asks`).
            question: Asking,
            /// A question of a call of the operation was answered in the view.
            answered: Asking,
            /// A question of a call of the operation was cancelled: by its view, the driver,
            /// the close of its window or a quit.
            question_cancelled: Asking,
            /// A call was made: `prepare` made its request, and its subject was named. The call
            /// is valid while the probe is told, as it is for `stepping` and `released`.
            made: *const Request,
            /// A step of the call is to be handed the call's request.
            stepping: *const Request,
            /// The runtime lets go of the call, which ended: it frees what it held of it. A
            /// runtime that is destroyed tells nothing of the calls it still holds.
            released: *const Request,
            /// The app core stated, in the message at hand, that what the name names is so
            /// (`uim.Sometimes`): told once per message, after the message, of each name stated.
            sometimes: M.Sometimes,

            pub const Asking = struct { op: M.Operation, view: M.View };
        };

        /// What the runtime tells of the ways it goes: a simulator counts
        /// them. `took` must not call the runtime.
        pub const Probe = struct {
            ptr: *anyopaque,
            took: *const fn (*anyopaque, Way) void,
        };

        /// A message the runtime received, with its data, as its driver
        /// passed it: one case per message function. What a `Recorder` is
        /// told, and what replaying a log hands back to those functions.
        pub const Input = union(enum) {
            start,
            /// `window` is null for an action sent to the app.
            send: struct { window: ?u64, action: M.Action, payload: M.Payload, revision: ?u64 },
            edit: struct { window: u64, fields: M.Fields, revision: ?u64 },
            resolve: struct { id: u64, step: u32, outcome: Outcome },
            progress: struct { id: u64, step: u32, data: M.Progress },
            cancel: u64,
            notify: M.Notification,
            /// `window` is null for a task of the app.
            start_task: struct { window: ?u64, task: M.Task },
            post: struct { run: u64, notification: M.Notification },
            post_task: struct { run: u64, task: M.Task },
            end_run: struct { run: u64, @"error": ?OpError },
            refresh,
            refuse: Unread,

            /// Hands the message to `rt`, through the function that received it, as the driver
            /// did: what a replay does with each message of a log or a history.
            pub fn to(input: Input, rt: *Self) Event {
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
                    .refuse => |r| r.to(rt),
                };
            }
        };

        /// A message a driver could not read, as `refuse` received it: the
        /// window it was sent to, null for none, beside what its `Rejected`
        /// says. A line of a log without the window reads as null.
        pub const Unread = struct {
            window: ?u64 = null,
            message: Message,
            reason: RejectedReason,
            detail: []const u8 = "",

            pub fn of(window: ?u64, why: Rejected) Unread {
                return .{ .window = window, .message = why.message, .reason = why.reason, .detail = why.detail };
            }

            pub fn rejected(r: Unread) Rejected {
                return .{ .message = r.message, .reason = r.reason, .detail = r.detail };
            }

            /// Hands the refusal to `rt`, as the driver did.
            pub fn to(r: Unread, rt: *Self) Event {
                return rt.refuse(r.window, r.rejected());
            }
        };

        /// What the runtime tells of each message it receives, refused ones
        /// too: `heard` before it handles it, and `led` with what it led to
        /// once it is handled; a log records them (`message_log.zig`). The
        /// data of `input` is the driver's and valid until `led` returns,
        /// and what `led` is handed until it returns. Neither copies what it
        /// keeps or calls the runtime, but that `led` may read the picture
        /// the runtime holds (`picture`).
        pub const Recorder = struct {
            ptr: *anyopaque,
            heard: *const fn (ptr: *anyopaque, input: Input) void,
            led: *const fn (ptr: *anyopaque, led: Led) void,
        };

        /// What a message led to, as a recorder is told: the event the
        /// message function returns, the calls that asked for an effect in
        /// it, as `takeStarted` hands them out after it, and the runs of the
        /// sources it turned on and off, as `takeSources` does, and the
        /// params each `.reopenWith` or `.openWith` it met gave its window, in their order.
        pub const Led = struct {
            event: Event,
            started: []const *const Request,
            switched: []const Switched,
            reopened: []const M.Window = &.{},
        };

        gpa: Allocator,
        app: App,
        /// Holds the cause of the failure, for the runtime's lifetime.
        arena: ArenaAllocator,
        /// The open windows, in the order they opened.
        opened: std.ArrayList(*Window) = .empty,
        /// The app's slot of the blocking and detached calls made in no
        /// window, and the error of the last of them that failed.
        app_slot: Slot,
        /// The id the next window opened gets: it grows, and is never given again.
        next_window: u64 = main_window,
        /// Counts the windows opened or brought to the front.
        fronts: u64 = 0,
        /// The views the current message closed. Freed when the next one begins.
        closed: std.ArrayList(*FrameBox) = .empty,
        /// The windows the current message closed. Freed when the next one begins.
        closed_windows: std.ArrayList(*Window) = .empty,
        /// The params of the windows the current message reopened. Freed when the next one begins.
        retired: std.ArrayList(ArenaAllocator) = .empty,
        /// `deciding` while the call a quit runs first runs (`quit_call`):
        /// the session takes the reports of the calls and the end of that
        /// call's question. `quitting` while a quit waits for the calls that
        /// run: the session takes their reports, and finishes when the last
        /// has ended.
        status: enum { new, running, deciding, quitting, finished, failed } = .new,
        /// The id of the call of the operation a quit runs first while the app decides, 0 at
        /// any other time.
        quit_call: u64 = 0,
        /// How many quits were withdrawn in the session.
        withdrawn: u32 = 0,
        failed: Self.Failed = .{ .reason = .internal, .cause = "" },
        /// The concurrent calls and those of tasks, in the order they were made.
        background: std.AutoArrayHashMapUnmanaged(u64, *Box) = .empty,
        /// The calls a newer one replaced while an effect of theirs was in flight.
        draining: std.AutoArrayHashMapUnmanaged(u64, *Box) = .empty,
        /// Every call the runtime holds, in a slot, in the background or draining, in the order
        /// of their ids: the order `calls` lists them in. It holds what those own.
        held: std.ArrayList(*Box) = .empty,
        started: std.ArrayList(u64) = .empty,
        next_id: u64 = 1,
        /// Counts the steps that asked for an effect, in the order they did:
        /// the order of the steps of one turn of effects.
        next_asked: u64 = 1,
        /// Holds the `Shown` of the current message; reset when the next one is made.
        shown_arena: ArenaAllocator,
        /// Holds what the current message needs; reset when the next one starts.
        scratch: ArenaAllocator,
        /// Holds query results; reset with each query.
        query: ArenaAllocator,
        /// The live state as the app core published it last, in `live_arena`.
        /// Null once a hook may have changed the model, or the requests in
        /// flight changed: it is built again when something reads it.
        live: ?State = null,
        live_arena: ArenaAllocator,
        /// The answers of the projections read in no window while the live
        /// state stands, each with a copy of its argument, in
        /// `app_answered_arena`. Forgotten with the live state.
        app_answered: std.ArrayList(Answered) = .empty,
        app_answered_arena: ArenaAllocator,
        /// What the app core gave the app's actions while the live state stands, in
        /// `app_answered_arena`. Forgotten with the live state.
        app_given: std.ArrayList(Given) = .empty,
        broken_cause: []const u8 = "",
        /// Steps the current message has taken in `resolveTarget`.
        steps: usize = 0,
        /// The tasks the actions taken and the calls made in the current message stop and start,
        /// in the order they were taken and made, in `scratch`: stopped and started once the
        /// message has resolved its target (`besideTarget`).
        beside: std.ArrayList(Beside) = .empty,
        /// The tasks the current message started so, each with its window, in `scratch`: a way
        /// starts a task once per message.
        beside_started: std.ArrayList(Beside.Started) = .empty,
        /// Did the current message begin (`begin`)? One refused before changed nothing, and the
        /// runs of the sources stay as they are after it.
        begun: bool = false,
        /// How many error routes the current message is following, one inside another.
        routing: u32 = 0,
        /// The error whose route the current message follows, which a view it shows before it
        /// reaches an operation holds; null where none is followed, and past an operation.
        routed: ?M.ViewError = null,
        /// Told each way the machine goes that no event shows (`Way`). A host
        /// and the C ABI set none.
        probe: ?Probe = null,
        /// What the app core stated is sometimes so in the message at hand: installed on the
        /// thread while the runtime handles it, and told to the probe after it.
        stated: Stating.Record = Stating.empty,
        /// What was installed on the thread before the message at hand, put back after it.
        stated_before: Stating.Installed = Stating.none,
        /// Told each message the runtime receives, with its data, and what
        /// it led to. A host sets none; a driver that records a session
        /// does, and so does the C ABI when the shell asks it to.
        recorder: ?Recorder = null,
        /// Where `started` and `switched` stood when the recorder heard the
        /// message at hand, which it is told what it led to after; null
        /// between two messages and without a recorder.
        heard_at: ?struct { started: usize, switched: usize } = null,
        /// The params each `.reopenWith` or `.openWith` of the message the recorder heard gave
        /// its window, in `reopened_arena`, which the recorder is told with what the message led
        /// to.
        reopened: std.ArrayList(M.Window) = .empty,
        reopened_arena: ArenaAllocator,
        /// For a replay of a log: the params each `.reopenWith` or `.openWith` the next message
        /// meets gives its window, in their order, as the log recorded them, which the runtime
        /// takes in place of asking the app core's `reopens`; one it meets beyond them is asked
        /// for. The driver sets them before the message and clears them after it.
        reopens_given: []const M.Window = &.{},
        /// The runs of the sources that are on, in the order they were
        /// turned on.
        runs: std.ArrayList(*RunBox) = .empty,
        /// The runs that ended by themselves while the app core still gives
        /// their request, and their condition holds: off until it gives it anew.
        ended_runs: std.ArrayList(*RunBox) = .empty,
        /// The runs turned on and off since the driver last took them, in
        /// `switched_arena`. A machine without sources has none.
        switched: std.ArrayList(if (has_sources) Switched else void) = .empty,
        switched_arena: ArenaAllocator,
        next_run: u64 = 1,

        /// The app core's answer to a projection, for the argument it was asked with.
        const Answered = struct {
            argument: M.Argument,
            answer: M.Answer,
        };

        /// What the app core gives an action where a view takes it, null for an app action,
        /// as the fields of a context: those of `M.GivenOf(view, action)`, null where it gives
        /// a null.
        const Given = struct {
            /// The place in the stack of the view it was asked for, 0 for the app.
            at: usize,
            view: ?M.View,
            action: M.Action,
            context: M.Context,
        };

        /// A run, with the memory of its request.
        const RunBox = struct {
            arena: ArenaAllocator,
            run: Run,
        };

        /// A slot of blocking and detached calls, a window's or the app's,
        /// with the error of the last of its calls that failed.
        const Slot = struct {
            /// The blocking or detached call, which holds the slot.
            pending: ?*Box = null,
            /// The error of the last failed call, with its operation and its data, until an
            /// accepted action clears it. A route reads it, and an event carries it unless
            /// `err_quiet`: the call followed a quiet route.
            err: ?M.ViewError = null,
            err_quiet: bool = false,
            err_arena: ArenaAllocator,

            fn init(gpa: Allocator) Slot {
                return .{ .err_arena = .init(gpa) };
            }

            /// The blocking call the slot waits for, if any.
            fn waiting(s: *const Slot) ?*const Request {
                const p = s.pending orelse return null;
                return if (p.request.call.mode == .blocking) &p.request else null;
            }

            /// Does the window or the app wait for the blocking call of the slot: one that
            /// asks nothing? While it asks, it waits for the person (`Shown.blocking`).
            fn blocks(s: *const Slot) bool {
                return s.waiting() != null and s.pending.?.asking == null;
            }

            /// Does the call that holds the slot keep the action out? Only the
            /// action that quits and the one that closes get through a blocking
            /// one; beside a detached one, or a blocking one that asks, an
            /// action that could start a blocking or detached operation, or
            /// reopen the window, doesn't.
            fn busy(s: *const Slot, info: ?*const m.Accepted) bool {
                if (s.pending == null) return false;
                if (s.blocks())
                    return info == null or (info.?.def.do != .quit and info.?.def.do != .close);
                return info != null and info.?.exclusive;
            }

            /// Sets the error of the slot to `err`, with its cause and its data copied.
            fn setError(s: *Slot, err: M.ViewError, quiet: bool) void {
                s.err = null; // it points into the arena
                _ = s.err_arena.reset(.retain_capacity);
                s.err = typed.clone(s.err_arena.allocator(), err);
                s.err_quiet = quiet;
            }

            /// The error an event carries, as a route reads it: none after a quiet route.
            fn shown(s: *const Slot) ?ErrorInfo {
                if (s.err_quiet) return null;
                return s.errorInfo();
            }

            /// The error as a route reads it: its name and its cause.
            fn errorInfo(s: *const Slot) ?ErrorInfo {
                const e = s.err orelse return null;
                return .{ .name = e.name, .cause = e.cause };
            }

            fn clearError(s: *Slot) void {
                s.err = null;
                s.err_quiet = false;
            }
        };

        /// The open views of a window, the bottom one first: an array of the
        /// machine's `max_depth`, which no stack is deeper than (`show`).
        const Stack = struct {
            held: [M.max_depth]*FrameBox = undefined,
            len: usize = 0,

            fn views(s: *const Stack) []const *FrameBox {
                return s.held[0..s.len];
            }
        };

        /// What a window has: its id and its params, its stack of open views
        /// and the revision that counts its changes, the error it shows and
        /// its slot of blocking and detached calls, the forms of its open views
        /// with the edits and refusals of each form, its live state and the
        /// answers of the projections read in it, whether a close waits for
        /// its calls, and when it last came to the front.
        const Window = struct {
            id: u64,
            /// Its kind with its params, in `params_arena`.
            window: M.Window,
            params_arena: ArenaAllocator,
            /// The count of the windows opened or brought to the front, at its last time.
            front: u64 = 0,
            /// A close waits for its calls to end.
            closing: bool = false,
            slot: Slot,
            stack: Stack = .{},
            /// Counts the changes of the view stack.
            revision: u64 = 0,
            /// The forms of its open views as `validate` said them last, each in `form_arena`;
            /// asked again once `forms_stand` is false, as the live state is.
            forms: std.ArrayList(*Form) = .empty,
            forms_stand: bool = false,
            form_arena: ArenaAllocator,
            /// How many edits of each form the runtime has received in the session.
            edits: [form_names.len]u64 = @splat(0),
            /// How many submits each form has refused in the session.
            refused: [form_names.len]u64 = @splat(0),
            /// Its live state as the app core gave it last, in `state_arena`;
            /// null when it is to be asked again, as the app's live state is.
            state: ?M.WindowState = null,
            state_arena: ArenaAllocator,
            /// The answers of the projections the conditions read in it while
            /// the live state stands, each with a copy of its argument, in
            /// `answered_arena`. Forgotten with the live state.
            answered: std.ArrayList(Answered) = .empty,
            answered_arena: ArenaAllocator,
            /// What the app core gave the actions of its open views while the live state
            /// stands, by their place in the stack, in `answered_arena`. Forgotten with the
            /// live state.
            given: std.ArrayList(Given) = .empty,
            /// Where an `.openWith` that opened it goes on once its start shows a view, in
            /// `goes_on_arena`; null where none waits.
            goes_on: ?GoesOn = null,
            goes_on_arena: ArenaAllocator,

            /// The window as a hook is handed it.
            fn ref(w: *const Window) M.WindowRef {
                return .{ .id = w.id, .window = w.window };
            }

            fn kind(w: *const Window) M.WindowKind {
                return std.meta.activeTag(w.window);
            }

            /// The top view, if a view is open.
            fn top(w: *const Window) ?Frame {
                if (w.stack.len == 0) return null;
                return w.stack.held[w.stack.len - 1].frame;
            }

            /// The open view nearest the top that declares `list`, if any.
            fn openWithList(w: *const Window, list: M.List) ?Frame {
                var i = w.stack.len;
                while (i > 0) {
                    i -= 1;
                    const open = w.stack.held[i].frame;
                    if (std.mem.indexOfScalar(m.Index, viewDef(open.view).lists, indexOf(list)) != null) return open;
                }
                return null;
            }

            /// The views of the stack, the bottom one first, allocated in `a`.
            fn stackViews(w: *const Window, a: Allocator) []const M.View {
                const views = must(a.alloc(M.View, w.stack.len));
                for (views, w.stack.views()) |*v, f| v.* = f.frame.view;
                return views;
            }
        };

        pub fn create(gpa: Allocator, app: App) *Self {
            const rt = must(gpa.create(Self));
            rt.* = .{
                .gpa = gpa,
                .app = app,
                .arena = .init(gpa),
                .app_slot = .init(gpa),
                .shown_arena = .init(gpa),
                .scratch = .init(gpa),
                .query = .init(gpa),
                .live_arena = .init(gpa),
                .app_answered_arena = .init(gpa),
                .switched_arena = .init(gpa),
                .reopened_arena = .init(gpa),
            };
            return rt;
        }

        pub fn destroy(rt: *Self) void {
            // The calls it still holds did not end, and what listened may be gone.
            rt.probe = null;
            for (rt.opened.items) |w| rt.freeWindow(w);
            rt.opened.deinit(rt.gpa);
            for (rt.closed_windows.items) |w| rt.freeWindow(w);
            rt.closed_windows.deinit(rt.gpa);
            for (rt.retired.items) |*arena| arena.deinit();
            rt.retired.deinit(rt.gpa);
            if (rt.app_slot.pending) |b| rt.freeBox(b);
            rt.app_slot.err_arena.deinit();
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.deinit(rt.gpa);
            for (rt.background.values()) |b| rt.freeBox(b);
            rt.background.deinit(rt.gpa);
            for (rt.draining.values()) |b| rt.freeBox(b);
            rt.draining.deinit(rt.gpa);
            rt.held.deinit(rt.gpa);
            rt.started.deinit(rt.gpa);
            rt.arena.deinit();
            rt.shown_arena.deinit();
            rt.scratch.deinit();
            rt.query.deinit();
            rt.live_arena.deinit();
            rt.app_answered_arena.deinit();
            for (rt.runs.items) |box| rt.freeRun(box);
            rt.runs.deinit(rt.gpa);
            for (rt.ended_runs.items) |box| rt.freeRun(box);
            rt.ended_runs.deinit(rt.gpa);
            rt.switched.deinit(rt.gpa);
            rt.switched_arena.deinit();
            rt.reopened.deinit(rt.gpa);
            rt.reopened_arena.deinit();
            const gpa = rt.gpa;
            gpa.destroy(rt);
        }

        // ---- public API ----

        /// Begins the session at the machine's `start`. Once the machine failed, it returns the
        /// event `failed`, as every message does then.
        pub fn start(rt: *Self) Event {
            rt.heard(.start);
            if (rt.status == .failed) return rt.after(.{ .failed = rt.failed });
            if (rt.status != .new) return rt.after(reject(.start, .already_started, "the session has already started"));
            // Before the start nothing opened, no call was made and no run turned on.
            Always.at(.no_window_before_the_start, rt.opened.items.len == 0 and rt.next_window == main_window);
            Always.at(.no_id_before_the_start, rt.next_id == 1 and rt.next_run == 1 and rt.next_asked == 1);
            Always.at(
                .no_call_before_the_start,
                rt.app_slot.pending == null and rt.background.count() == 0 and rt.draining.count() == 0,
            );
            Always.at(.nothing_held_before_the_start, rt.held.items.len == 0);
            rt.status = .running;
            rt.begin();
            return rt.after(rt.guard(rt.resolveTarget(null, tables.start, null, .none, .{}, null, null, null)));
        }

        /// The open windows, in the order they opened, allocated in `a`.
        pub fn windows(rt: *const Self, a: Allocator) []const M.WindowRef {
            const out = must(a.alloc(M.WindowRef, rt.opened.items.len));
            for (out, rt.opened.items) |*o, w| o.* = w.ref();
            return out;
        }

        /// The window `id` while it is open: its id with its kind and params,
        /// as `windows` lists it and a hook is handed it; null for a window
        /// that closed, or not yet opened, and for an id never handed out. Its
        /// params are valid until the next message.
        pub fn windowOf(rt: *const Self, id: u64) ?M.WindowRef {
            const w = rt.openWindow(id) orelse return null;
            return w.ref();
        }

        /// How many views are open in the window `id`, 0 for one that is not open.
        pub fn depth(rt: *const Self, window: u64) usize {
            const w = rt.openWindow(window) orelse return 0;
            return w.stack.len;
        }

        /// The open view at `index` of the window `id`, counted from the
        /// bottom of its stack: one below its `depth`.
        pub fn frameAt(rt: *const Self, window: u64, index: usize) Frame {
            const w = rt.openWindow(window).?;
            // Past the stack's length its array holds no view.
            Always.at(.view_at_index_open, index < w.stack.len);
            return w.stack.held[index].frame;
        }

        /// The app's error an event carries, with the operation whose call failed and its data:
        /// none after a quiet route.
        pub fn appError(rt: *const Self) ?M.ViewError {
            if (rt.app_slot.err_quiet) return null;
            return rt.app_slot.err;
        }

        /// The revision of the view stack of the window `id`, as its last event says it, null
        /// for one that is not open.
        pub fn revisionOf(rt: *const Self, window: u64) ?u64 {
            const w = rt.openWindow(window) orelse return null;
            return w.revision;
        }

        /// The top view of the window `id`, if it is open and a view is open in it.
        pub fn top(rt: *const Self, window: u64) ?Frame {
            const w = rt.openWindow(window) orelse return null;
            return w.top();
        }

        /// Which part of a quit the app is in. While it decides, the runtime
        /// takes the reports of the calls and the actions of the view the
        /// call a quit runs first asks with; while the quit waits, nothing but
        /// the reports of the calls, and it finishes when the last has ended.
        pub fn quitPhase(rt: *const Self) Quit {
            return switch (rt.status) {
                .deciding => .deciding,
                .quitting => .waiting,
                .new, .running, .finished, .failed => .none,
            };
        }

        /// Is the session on: started, and not finished or failed? It is
        /// while the app decides to quit, and while a quit waits.
        fn inSession(rt: *const Self) bool {
            return rt.status == .running or rt.status == .deciding or rt.status == .quitting;
        }

        /// The blocking call the window `id` waits for, or the app for null, if any.
        pub fn waiting(rt: *const Self, window: ?u64) ?*const Request {
            const id = window orelse return rt.app_slot.waiting();
            const w = rt.openWindow(id) orelse return null;
            return w.slot.waiting();
        }

        /// The live state as the app core publishes it now, for a driver's
        /// own checks. Valid until the next call.
        pub fn state(rt: *Self) *const State {
            rt.changed();
            return rt.liveState();
        }

        /// The live state of the open window `window` as the app core
        /// publishes it now, for a driver's own checks. Valid until the next
        /// call that changes the runtime, or `state`.
        pub fn stateOfWindow(rt: *Self, window: u64) *const M.WindowState {
            return rt.windowStateOf(rt.openWindow(window).?);
        }

        /// The app core's answer to the projection `p` for `argument` in the
        /// open window `window`, or in none for null: the one kept there while
        /// the live state stands, or asked of its `project` hook and kept, with
        /// a copy of the argument, until the live state is forgotten. What the
        /// conditions read, and a driver's query.
        pub fn answer(rt: *Self, window: ?u64, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
            const w = if (window) |id| rt.openWindow(id).? else null;
            return rt.answerIn(w, p, argument);
        }

        fn answerIn(rt: *Self, in: ?*Window, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
            const name = @tagName(p);
            const kept_answers = if (in) |w| &w.answered else &rt.app_answered;
            const arena = if (in) |w| &w.answered_arena else &rt.app_answered_arena;
            for (kept_answers.items) |kept| if (std.meta.activeTag(kept.argument) == p) {
                if (typed.eql(@field(kept.argument, name), argument)) return @field(kept.answer, name);
            };
            const a = arena.allocator();
            const asked = @unionInit(M.Argument, name, typed.clone(a, argument));
            const window: ?M.WindowRef = if (in) |w| w.ref() else null;
            const given = rt.app.vtable.project(a, rt.app.ptr, window, asked, rt.running(a));
            must(kept_answers.append(a, .{ .argument = asked, .answer = given }));
            return @field(given, name);
        }

        /// What the app core gives `action` where `view`, the top view of the open window
        /// `window`, takes it, or gives the app's `action` for a null `view`, which acts in no
        /// window: the answer kept while the live state stands, or asked of its `given` hook
        /// and kept until the live state is forgotten. What the conditions read, what the
        /// context of a send takes, and a driver's query.
        pub fn givenOf(
            rt: *Self,
            window: ?u64,
            comptime view: ?M.View,
            comptime action: M.Action,
        ) M.GivenOf(view, action) {
            const w: ?*Window = if (view == null) null else rt.openWindow(window.?).?;
            const at = if (w) |open| open.stack.len - 1 else 0;
            return rt.givenIn(w, at, view, action);
        }

        /// What the app core gives `action` where `view`, the open view at `index` of the stack
        /// of the open window `window`, takes it, with that view's params, as `givenOf` says it
        /// of the top view.
        pub fn givenAt(
            rt: *Self,
            window: u64,
            index: usize,
            comptime view: M.View,
            comptime action: M.Action,
        ) M.GivenOf(view, action) {
            return rt.givenIn(rt.openWindow(window).?, index, view, action);
        }

        fn givenIn(
            rt: *Self,
            in: ?*Window,
            at: usize,
            comptime view: ?M.View,
            comptime action: M.Action,
        ) M.GivenOf(view, action) {
            const G = M.GivenOf(view, action);
            const context = rt.givenContext(in, at, view, action);
            var out: G = undefined;
            inline for (@typeInfo(G).@"struct".field_names, @typeInfo(G).@"struct".field_types) |name, F| {
                // A field it gives as a `T` is never null.
                @field(out, name) = if (@typeInfo(F) == .optional) @field(context, name) else @field(context, name).?;
            }
            return out;
        }

        /// What the app core gives `action` where `view`, the view at `at` of the stack of `in`,
        /// takes it, with that view's params, or the app's action in none for a null `view`, as
        /// the fields of a context: kept per place in the stack, or asked and kept.
        fn givenContext(rt: *Self, in: ?*Window, at: usize, view: ?M.View, action: M.Action) M.Context {
            const in_stack = if (view == null) 0 else at;
            const kept = if (in) |w| &w.given else &rt.app_given;
            for (kept.items) |g| {
                if (g.at == in_stack and sameView(g.view, view) and g.action == action) return g.context;
            }
            const arena = if (in) |w| &w.answered_arena else &rt.app_answered_arena;
            const a = arena.allocator();
            const params: ?M.ViewParams = if (view) |v| blk: {
                const frame = in.?.stack.held[at].frame;
                Always.at(.given_view_at_its_place, at < in.?.stack.len and frame.view == v);
                break :blk frame.params;
            } else null;
            const window: ?M.WindowRef = if (in) |w| w.ref() else null;
            const context = rt.app.vtable.given(a, rt.app.ptr, window, view, action, params, rt.running(a));
            must(kept.append(a, .{ .at = in_stack, .view = view, .action = action, .context = context }));
            return context;
        }

        /// The fields of what the app core gives the action `info` of `view`, the view at `at`
        /// of the stack of `in`, or the app's in none, set in `context`, each copied to the
        /// message's scratch memory: a field it gives as null too, as the action's `when` read
        /// it. The answer is the one its availability read, while the live state stands.
        fn mergeGiven(
            rt: *Self,
            context: *M.Context,
            in: ?*Window,
            at: usize,
            view: ?M.View,
            info: *const m.Accepted,
        ) void {
            if (comptime !M.has_given) return;
            @setEvalBranchQuota(1_000_000);
            const action = toEnum(M.Action, info.def.action);
            const of: ?M.View = if (info.app) null else view;
            inline for (M.given_places) |p| if (sameView(of, p.view) and action == p.action) {
                const given_context = rt.givenContext(if (info.app) null else in, at, p.view, p.action);
                const a = rt.scratch.allocator();
                inline for (@typeInfo(p.type).@"struct".field_names) |name| {
                    @field(context, name) = typed.clone(a, @field(given_context, name));
                }
                return;
            };
        }

        fn sameView(a: ?M.View, b: ?M.View) bool {
            if (a == null or b == null) return a == null and b == null;
            return a.? == b.?;
        }

        /// The calls in flight as the reading hooks get them, each with the
        /// runtime's record of it, allocated in `a`: those of the slots, the
        /// app's first, then each window's in the order they opened, then
        /// those in the background, in their order. For a driver that calls a
        /// hook itself; valid until the next message.
        pub fn running(rt: *const Self, a: Allocator) []const Running {
            var out: std.ArrayList(Running) = .empty;
            for (rt.slotted(a)) |b| must(out.append(a, rt.runningOf(b)));
            for (rt.background.values()) |b| must(out.append(a, rt.runningOf(b)));
            return out.items;
        }

        /// The calls that hold a slot, the app's first, then each window's
        /// in the order they opened, allocated in `a`.
        fn slotted(rt: *const Self, a: Allocator) []const *Box {
            var out: std.ArrayList(*Box) = .empty;
            if (rt.app_slot.pending) |p| must(out.append(a, p));
            for (rt.opened.items) |w| if (w.slot.pending) |p| must(out.append(a, p));
            return out.items;
        }

        /// Is the call still in flight? False once it ended or a newer one
        /// replaced it, and outside a running session.
        pub fn isInFlight(rt: *const Self, request_id: u64) bool {
            return rt.request(request_id) != null;
        }

        /// The call with this id while it is in flight, null once it ended
        /// or a newer one replaced it, and outside a running session. Valid
        /// until the next call that changes the runtime.
        pub fn request(rt: *const Self, request_id: u64) ?*const Request {
            if (!rt.inSession()) return null;
            return rt.find(request_id);
        }

        /// Does the runtime wait for an outcome under this id? It does for a
        /// call in flight that has begun, but one whose step waits for the
        /// turn of its effect, and for one a newer call replaced while an
        /// effect of it was in flight: its outcome ends that effect, and a
        /// writer's hold on the subject.
        pub fn awaits(rt: *const Self, request_id: u64) bool {
            if (!rt.inSession()) return false;
            if (rt.draining.contains(request_id)) return true;
            const box = rt.findBox(request_id) orelse return false;
            return box.turn == .begun and box.in_effect_turn != .waits and box.asking == null;
        }

        /// Is the id that of a call the runtime made and no longer waits
        /// for? A message about one is an ordinary race, which a driver may
        /// drop.
        pub fn isLate(rt: *const Self, request_id: u64) bool {
            return rt.handedOut(request_id) and !rt.isInFlight(request_id) and !rt.awaits(request_id);
        }

        /// The step the call waits at while the runtime holds it, the
        /// replaced ones among them: that of the effect it waits for, or
        /// waits to be handed while it waits for the turn of that effect; 0
        /// while it waits for a call of its subject. Null for one it no
        /// longer holds.
        pub fn stepAt(rt: *const Self, request_id: u64) ?u32 {
            if (!rt.inSession()) return null;
            const box = rt.heldBox(request_id) orelse return null;
            return box.request.step;
        }

        /// Is the call in flight marked as cancelling (`cancel`)? It is from the cancel until a
        /// step of it ends with `Cancelled`, a question of it ends, a newer call replaces it or it
        /// ends: false for one a newer call replaced. An effect asked for in a call so marked is
        /// cancelled at once: the driver tells its executor.
        pub fn isCancelling(rt: *const Self, request_id: u64) bool {
            const box = rt.findBox(request_id) orelse return false;
            return box.cancelling;
        }

        /// Does the call stop, its window closing or the app quitting, one a newer call
        /// replaced among them? The driver tells the executor of its effect in flight to stop,
        /// and each effect it asks for after comes marked (`Request.stopping`).
        pub fn isStopping(rt: *const Self, request_id: u64) bool {
            const box = rt.heldBox(request_id) orelse return false;
            return box.stopping;
        }

        /// Does the runtime hold the call: made and not let go of, one a newer call replaced
        /// and one that drains among them? A report for a step of it may still reach it.
        pub fn holds(rt: *const Self, request_id: u64) bool {
            return rt.heldBox(request_id) != null;
        }

        /// The view the call asks the person with, while it asks; null for
        /// one that asks nothing, and one the runtime no longer holds.
        pub fn askingWith(rt: *const Self, request_id: u64) ?M.View {
            const box = rt.heldBox(request_id) orelse return null;
            return box.asking;
        }

        /// Where the call is in the turn of its subject, while the runtime
        /// holds it.
        pub fn turnOf(rt: *const Self, request_id: u64) ?Turn {
            const box = rt.heldBox(request_id) orelse return null;
            return box.turn;
        }

        /// The calls the runtime holds, the replaced ones among them, each
        /// with where it is in the turn of its subject and in that of the
        /// effect of its step, in the order they were made, allocated in
        /// `a`: the order of the calls of one subject, and of the steps of
        /// one turn, as a simulation reads it.
        pub fn calls(rt: *const Self, a: Allocator) []const InTurn {
            const out = must(a.alloc(InTurn, rt.held.items.len));
            for (rt.held.items, out) |box, *c| c.* = inTurn(box);
            return out;
        }

        /// Holds the call of `box`, which was just listed in a slot or in the background, among
        /// `held`, in the order of the ids.
        fn hold(rt: *Self, box: *Box) void {
            const id = box.request.call.id;
            const at = std.sort.lowerBound(*Box, rt.held.items, id, orderOfId);
            // Its id is its own: no call the runtime holds has it.
            Always.at(.call_held_once, at == rt.held.items.len or rt.held.items[at].request.call.id != id);
            must(rt.held.insert(rt.gpa, at, box));
        }

        /// Lets go of the call of `box`, which left its slot, the background or the calls that
        /// drain.
        fn unhold(rt: *Self, box: *Box) void {
            const at = std.sort.binarySearch(*Box, rt.held.items, box.request.call.id, orderOfId).?;
            Always.at(.unheld_call_was_held, rt.held.items[at] == box);
            _ = rt.held.orderedRemove(at);
        }

        /// The call with this id that the runtime holds, one a newer call replaced among them.
        fn heldBox(rt: *const Self, request_id: u64) ?*Box {
            const at = std.sort.binarySearch(*Box, rt.held.items, request_id, orderOfId) orelse return null;
            return rt.held.items[at];
        }

        fn orderOfId(id: u64, box: *Box) std.math.Order {
            return std.math.order(id, box.request.call.id);
        }

        /// A call the runtime holds, where it is in its subject's turn, and,
        /// where the effect of its step takes a turn, where it is in that one.
        pub const InTurn = struct {
            request: *const Request,
            turn: Turn,
            effect_turn: ?EffectTurn = null,
        };

        /// Where the step of a call is in the turn its effect takes: it
        /// waits for it, or holds it while its effect is in flight. `asked`
        /// orders the steps of every call by when each asked for its effect:
        /// a step is handed its effect only after every one that asked before it.
        pub const EffectTurn = struct {
            turn: M.Turn,
            holds: bool,
            asked: u64,
        };

        fn inTurn(box: *const Box) InTurn {
            const taken = effectTurnOf(box) orelse return .{ .request = &box.request, .turn = box.turn };
            return .{ .request = &box.request, .turn = box.turn, .effect_turn = .{
                .turn = taken,
                .holds = box.in_effect_turn == .holds,
                .asked = box.asked,
            } };
        }

        /// The turn the step of `box` holds or waits for, null for none.
        fn effectTurnOf(box: *const Box) ?M.Turn {
            return switch (box.in_effect_turn) {
                .none => null,
                .waits, .holds => M.turnOf(box.request.waitsFor().?).?,
            };
        }

        /// Delivers a user action with the payload of its type, `{}` for an
        /// action without one (`M.PayloadOf(action)`), to the window `window`,
        /// or to the app for null. `revision` is that of the window in the
        /// `Shown` event the user acted on; an action of the window sent for
        /// an older view stack is rejected as stale, and an app action is
        /// checked against no revision. A submit whose form is not valid is
        /// refused by the form: the top view is shown again. A message to a
        /// window that closed is `stale`, to an id never handed out
        /// `unknown_request`.
        pub fn send(
            rt: *Self,
            window: ?u64,
            comptime action: M.Action,
            payload: M.PayloadOf(action),
            revision: ?u64,
        ) Event {
            return rt.sendAny(window, action, M.payloadOf(action, payload), revision);
        }

        /// Delivers a user action that arrives at run time, as from the C ABI.
        /// `payload` is the case of the type the action names as its payload,
        /// or `none` for an action without one; any other case is rejected.
        pub fn sendAny(rt: *Self, window: ?u64, action: M.Action, payload: M.Payload, revision: ?u64) Event {
            rt.heard(.{ .send = .{ .window = window, .action = action, .payload = payload, .revision = revision } });
            const message: Message = .{ .send = action };
            if (rt.gate(message, false)) |ev| return rt.after(ev);
            rt.begin();
            const id = window orelse {
                if (rt.status == .deciding) return rt.after(reject(message, .busy, deciding));
                return rt.after(rt.guard(rt.sendApp(action, payload)));
            };
            const w = switch (rt.lookup(message, id)) {
                .open => |w| w,
                .refused => |ev| return rt.after(ev),
            };
            // While the app decides to quit, it takes the actions of the view the call a quit runs
            // first asks with, but the one that quits and the one that closes.
            if (rt.status == .deciding) {
                const asked = rt.quitAsksIn(w) and for (viewDef(w.top().?.view).accepts) |*info| {
                    if (info.def.action == indexOf(action)) break !info.app and !quitsOrCloses(info);
                } else false;
                if (!asked) return rt.after(reject(message, .busy, deciding));
            }
            return rt.after(rt.guard(rt.sendInner(w, action, payload, revision)));
        }

        /// The detail of a message refused while the app decides to quit.
        const deciding = "the app is deciding to quit";

        /// Does the action quit or close the window? It is taken whatever blocks.
        fn quitsOrCloses(info: *const m.Accepted) bool {
            return info.def.do == .quit or info.def.do == .close;
        }

        /// The call of the operation a quit runs first, while the app decides.
        fn quitBox(rt: *const Self) ?*Box {
            if (rt.status != .deciding) return null;
            return rt.background.get(rt.quit_call);
        }

        /// Is the top view of `w` the one the call a quit runs first asks with?
        fn quitAsksIn(rt: *const Self, w: *const Window) bool {
            const box = rt.quitBox() orelse return false;
            const view = box.asking orelse return false;
            const top_view = w.top() orelse return false;
            return box.window == w.id and box.ask_params == null and top_view.view == view;
        }

        /// The open window `id`, or what refuses `message` about it: `stale`
        /// for one that closed, `unknown_request` for an id never handed out.
        fn lookup(rt: *const Self, message: Message, id: u64) union(enum) { open: *Window, refused: Event } {
            if (id < main_window or id >= rt.next_window)
                return .{ .refused = reject(message, .unknown_request, "no such window") };
            const w = rt.openWindow(id) orelse return .{ .refused = reject(message, .stale, "the window closed") };
            return .{ .open = w };
        }

        /// The open window `id`, if it is open.
        fn openWindow(rt: *const Self, id: u64) ?*Window {
            for (rt.opened.items) |w| if (w.id == id) return w;
            return null;
        }

        /// Starts a background task that no source starts. A task a source
        /// starts comes with a run of it (`postTask`), and one an action or an
        /// operation starts is the machine's: `start_task` of either is
        /// refused as `wrong_source`. While a call of the task runs, a start
        /// is refused as `already_running`, but one of a task that runs once
        /// more (`while_running = .once_more`), which marks the call: once it
        /// ends, but cancelled, a call of the task begins in the message that
        /// ended it, where its condition holds then. A start while the call is
        /// cancelling marks it whatever the task's `while_running`, and the
        /// task begins again however the call ends. A task of a kind starts
        /// in the window `window` of that kind, once per window at most, and
        /// one of the app with `window` null: a start with a window for a
        /// task of the app, or with none or one of another kind for a task
        /// of a kind, is refused as `not_available`.
        pub fn startTask(rt: *Self, window: ?u64, task: M.Task) Event {
            rt.heard(.{ .start_task = .{ .window = window, .task = task } });
            const message: Message = .{ .start_task = task };
            if (rt.gate(message, false)) |ev| return rt.after(ev);
            rt.begin();
            if (M.sourceOfTask(task)) |source| return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} starts {t}: it comes with a run of it",
                .{ source, task },
            )));
            if (M.wayStarts(task)) return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} is started by the actions and the operations that name it",
                .{task},
            )));
            const kind = M.kindOfTask(task);
            const id = window orelse {
                if (kind) |k| return rt.after(reject(message, .not_available, print(
                    rt.scratch.allocator(),
                    "{t} is a task of {t}: it starts in a window of it",
                    .{ task, k },
                )));
                return rt.after(rt.guard(rt.startTaskInner(null, task, message)));
            };
            const w = switch (rt.lookup(message, id)) {
                .open => |w| w,
                .refused => |ev| return rt.after(ev),
            };
            if (kind != w.kind()) return rt.after(reject(message, .not_available, print(
                rt.scratch.allocator(),
                "{t} is not a task of the window's kind, {t}",
                .{ task, w.kind() },
            )));
            return rt.after(rt.guard(rt.startTaskInner(w, task, message)));
        }

        /// A run of a source starts a task its source names, as `startTask`
        /// does. A message of a run that is off, or of a task its source
        /// doesn't name, is refused.
        pub fn postTask(rt: *Self, run: u64, task: M.Task) Event {
            rt.heard(.{ .post_task = .{ .run = run, .task = task } });
            const message: Message = .{ .post_task = run };
            if (rt.gate(message, false)) |ev| return rt.after(ev);
            rt.begin();
            const on = switch (rt.onRun(message, run)) {
                .on => |on| on,
                .refused => |ev| return rt.after(ev),
            };
            if (!M.sourceStarts(on.source, task)) return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} doesn't start {t}",
                .{ on.source, task },
            )));
            // A task of the app starts in no window; one of a kind in the window of the run.
            const in: ?*Window = if (M.kindOfTask(task) == null) null else rt.openWindow(on.window.?).?;
            return rt.after(rt.guard(rt.startTaskInner(in, task, message)));
        }

        /// A run of a source posts a notification of a kind its source
        /// names: the app core's `onExternal` hears of it, as of one sent
        /// with `notify`. A message of a run that is off, or of a kind its
        /// source doesn't name, is refused. Returns a fresh `Shown`.
        pub fn post(rt: *Self, run: u64, notification: M.Notification) Event {
            rt.heard(.{ .post = .{ .run = run, .notification = notification } });
            const message: Message = .{ .post = run };
            if (rt.gate(message, true)) |ev| return rt.after(ev);
            rt.begin();
            const on = switch (rt.onRun(message, run)) {
                .on => |on| on,
                .refused => |ev| return rt.after(ev),
            };
            const kind = std.meta.activeTag(notification);
            if (!M.sourcePosts(on.source, kind)) return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} doesn't post {t}",
                .{ on.source, kind },
            )));
            rt.app.vtable.onExternal(rt.app.ptr, rt.refOfRun(on), notification);
            rt.changed();
            return rt.after(rt.guard(rt.snapshot()));
        }

        /// A run of a source ended by itself, with the error it ended with,
        /// or null. It is off: the app core's `onSourceEnded` hears of it, and
        /// the runtime turns it on again once the app core gives its request
        /// anew after a message without it, or its condition holds anew. The
        /// driver tells nothing of a run the runtime turned off: one that is
        /// off already is left alone. An error with data of another name is
        /// `Internal`.
        pub fn endRun(rt: *Self, run: u64, err: ?OpError) Event {
            rt.heard(.{ .end_run = .{ .run = run, .@"error" = err } });
            const message: Message = .{ .end_run = run };
            if (rt.gate(message, true)) |ev| return rt.after(ev);
            rt.begin();
            const on = switch (rt.onRun(message, run)) {
                .on => |on| on,
                .refused => |ev| return rt.after(if (ev.rejected.reason == .run_off) rt.guard(rt.snapshot()) else ev),
            };
            const at = for (rt.runs.items, 0..) |box, i| {
                if (box.run.id == on.id) break i;
            } else unreachable;
            const box = rt.runs.orderedRemove(at);
            // A run is on while the session runs, and nowhere else.
            Always.at(.session_running, rt.status == .running);
            Always.at(.ended_run_is_the_one_named, box.run.id == run and box.run.id < rt.next_run);
            must(rt.ended_runs.append(rt.gpa, box));
            const checked: ?OpError = if (err) |e| rt.checkError(box.run.source, e) else null;
            rt.app.vtable.onSourceEnded(rt.app.ptr, rt.refOfRun(box.run), box.run.request, checked);
            rt.changed();
            return rt.after(rt.guard(rt.snapshot()));
        }

        /// Reports how the effect at `step` of the call `request_id` ended,
        /// the step the call waits at: the call's `step` hook is handed it.
        /// One of a step the call has left is rejected as `stale`, and one of
        /// a step it has not reached, as a call that waits for one of its
        /// subject has none, as `unknown_request`. A late outcome, of a call
        /// that ended, is ignored: the top view is shown again; one of a call
        /// a newer one replaced ends that call, and a writer's hold on its
        /// subject. A failure with an error no effect ends with
        /// (`M.reportable`: `Busy`, `Superseded` and the machine's
        /// `core_errors`) is `Internal`, and so is a result of another effect.
        pub fn resolve(rt: *Self, request_id: u64, step: u32, outcome: Outcome) Event {
            return rt.after(rt.resolveMessage(request_id, step, outcome));
        }

        fn resolveMessage(rt: *Self, request_id: u64, step: u32, outcome: Outcome) Event {
            rt.heard(.{ .resolve = .{ .id = request_id, .step = step, .outcome = outcome } });
            const message: Message = .{ .resolve = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            if (rt.wrongStep(message, request_id, step)) |ev| return ev;
            return rt.guard(rt.resolveInner(request_id, outcome));
        }

        /// The effect at `step` of the call `request_id`, the step the call
        /// waits at, reports progress, with its data. Returns a fresh
        /// `Shown`; data of another effect is rejected, and a step the call
        /// is not at as `resolve` rejects it. Progress of a call that ended
        /// or that a newer one replaced is ignored.
        pub fn progress(rt: *Self, request_id: u64, step: u32, data: M.Progress) Event {
            return rt.after(rt.progressMessage(request_id, step, data));
        }

        fn progressMessage(rt: *Self, request_id: u64, step: u32, data: M.Progress) Event {
            rt.heard(.{ .progress = .{ .id = request_id, .step = step, .data = data } });
            const message: Message = .{ .progress = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            if (rt.wrongStep(message, request_id, step)) |ev| return ev;
            if (rt.findBox(request_id)) |box| {
                const r = &box.request;
                // At a step it reached, the call waits for an effect, which was handed out.
                Always.at(
                    .reported_step_waits_for_its_effect,
                    r.step == step and box.turn == .begun and box.in_effect_turn != .waits,
                );
                const effect = r.waitsFor().?;
                if (std.meta.activeTag(data) != effect) return reject(message, .wrong_payload, print(
                    rt.scratch.allocator(),
                    "the data is that of {t}, not of {t}",
                    .{ std.meta.activeTag(data), effect },
                ));
                _ = box.progress_arena.reset(.retain_capacity);
                box.progress = typed.clone(box.progress_arena.allocator(), data);
                rt.app.vtable.onProgress(rt.app.ptr, box, data);
                rt.changed();
            }
            return rt.guard(rt.snapshot());
        }

        /// Asks to cancel a call in flight: it is marked as cancelling, and
        /// the top view is shown again. The driver tells the executor of the
        /// effect in flight, which then ends it with the error `Cancelled`
        /// (or a result, if it was too late), and `step` is handed that.
        /// The mark holds until a step ends with `Cancelled` or a question
        /// ends: an effect asked for while it holds is cancelled at once, and
        /// so is a question, whose view never opens. A call that is no longer
        /// in flight is left alone. A call of a closing window is not
        /// cancelled: the close waits for it to end.
        pub fn cancel(rt: *Self, request_id: u64) Event {
            return rt.after(rt.cancelMessage(request_id));
        }

        fn cancelMessage(rt: *Self, request_id: u64) Event {
            rt.heard(.{ .cancel = request_id });
            const message: Message = .{ .cancel = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            // While the app decides to quit, only the call a quit runs first can be cancelled.
            if (rt.status == .deciding and request_id != rt.quit_call) return reject(message, .busy, deciding);
            if (rt.findBox(request_id)) |box| {
                if (!box.request.cancellable)
                    return reject(message, .not_cancellable, "the operation can't be cancelled");
                // A close waits for the call to end, as its entry in `running` says.
                if (rt.closingCall(box)) return reject(message, .not_cancellable, "its window is closing");
                const by_end = rt.cancelBox(box) catch return rt.fail(.internal, rt.broken_cause);
                if (by_end) |ev| return ev;
            }
            return rt.guard(rt.snapshot());
        }

        /// Cancels the call of `box`, which is in flight, cancellable and of no closing window:
        /// a call that asks has no effect in flight, and its question ends now, its view closing;
        /// a step that waits for the turn of its effect ends now, its effect never handed. Each
        /// ends `Cancelled`, and the event it led to is returned. Any other call is marked as
        /// cancelling, for its executor to be told, and null is returned.
        fn cancelBox(rt: *Self, box: *Box) Broken!?Event {
            if (box.asking) |view| {
                const a = rt.scratch.allocator();
                const cause = print(a, "the call was cancelled while it asked with {t}", .{view});
                return try rt.askEnded(box, .{ .cancelled = .{ .name = .Cancelled, .cause = cause } });
            }
            if (box.in_effect_turn == .waits) {
                // It asked for the effect, so it has begun and is at that step.
                Always.at(.turn_waiter_has_begun, box.turn == .begun and box.request.step != 0);
                box.in_effect_turn = .none;
                const cause = print(rt.scratch.allocator(), "{t} was cancelled while it waited for its turn", .{
                    box.request.waitsFor().?,
                });
                return try rt.stepEnded(box, .{ .failure = .{ .name = .Cancelled, .cause = cause } });
            }
            // Only a call in flight is marked: one a newer call replaced is not among them.
            Always.at(.call_in_flight, box.turn != .draining);
            box.cancelling = true;
            rt.changed();
            return null;
        }

        /// Does an action that cancels the calls of `op` (`.cancelOf`) sent in the window `id`,
        /// or in none for null, cancel the call of `box`? It does one of `op` made there that is in
        /// flight, cancellable and not cancelling yet, and not of a closing window.
        fn cancelsCall(rt: *const Self, box: *const Box, id: ?u64, op: M.Operation) bool {
            return box.window == id and box.request.call.op == op and box.turn != .draining and
                box.request.cancellable and !box.cancelling and !rt.closingCall(box);
        }

        /// The ids of the calls an action that cancels the calls of `op` sent in the window `id`,
        /// or in none for null, cancels (`cancelsCall`), in `a`: the one that holds the slot
        /// there first, then those in the background in their order.
        fn callsToCancel(rt: *const Self, a: Allocator, id: ?u64, op: M.Operation) []const u64 {
            var out: std.ArrayList(u64) = .empty;
            var to_cancel: ToCancel = .{ .rt = rt, .id = id, .op = op };
            while (to_cancel.next()) |box| must(out.append(a, box.request.call.id));
            return out.items;
        }

        /// Is there a call for an action that cancels the calls of `op` sent in the window `id`, or
        /// in none for null, to cancel? It is offered only while there is.
        fn hasCallToCancel(rt: *const Self, id: ?u64, op: M.Operation) bool {
            var to_cancel: ToCancel = .{ .rt = rt, .id = id, .op = op };
            return to_cancel.next() != null;
        }

        /// The calls an action that cancels the calls of `op` sent in the window `id`, or in
        /// none for null, cancels (`cancelsCall`): the one that holds the slot there first, then
        /// those in the background in their order.
        const ToCancel = struct {
            rt: *const Self,
            id: ?u64,
            op: M.Operation,
            /// 0 for the slot, then 1 past the place in `background` of the next to look at.
            at: usize = 0,

            fn next(it: *ToCancel) ?*Box {
                const rt = it.rt;
                while (it.at <= rt.background.count()) {
                    defer it.at += 1;
                    const box = if (it.at != 0)
                        rt.background.values()[it.at - 1]
                    else
                        rt.slotIn(it.id).pending orelse continue;
                    if (rt.cancelsCall(box, it.id, it.op)) return box;
                }
                return null;
            }
        };

        /// The slot of the open window `id`, or the app's for null.
        fn slotIn(rt: *const Self, id: ?u64) *const Slot {
            return if (id) |w| &rt.openWindow(w).?.slot else &rt.app_slot;
        }

        /// An action that cancels the calls of `op` (`.cancelOf`), sent in the window `id`, or in
        /// none for null: each call it cancels there (`callsToCancel`) is cancelled as `cancel`
        /// cancels it (`cancelBox`), one after the other. Null where the action goes on at its
        /// target; else the event to end the message with, where a call that ended so failed or
        /// finished the session, or left the app other than running.
        fn cancelCalls(rt: *Self, id: ?u64, op: M.Operation) Broken!?Event {
            for (rt.callsToCancel(rt.scratch.allocator(), id, op)) |call| {
                // One that ended as another did, or whose window closed, is left alone.
                const box = rt.findBox(call) orelse continue;
                if (!rt.cancelsCall(box, id, op)) continue;
                const ev = try rt.cancelBox(box) orelse continue;
                if (over(ev) or rt.status != .running) return ev;
            }
            return null;
        }

        /// Reports a change from outside of a kind no source posts. Returns a
        /// fresh `Shown`. A kind a source posts comes with a run of it
        /// (`post`): `notify` of one is refused as `wrong_source`.
        pub fn notify(rt: *Self, notification: M.Notification) Event {
            rt.heard(.{ .notify = notification });
            const kind = std.meta.activeTag(notification);
            const message: Message = .{ .notify = kind };
            if (rt.gate(message, true)) |ev| return rt.after(ev);
            rt.begin();
            if (M.sourceOfKind(kind)) |source| return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} posts {t}: it comes with a run of it",
                .{ source, kind },
            )));
            rt.app.vtable.onExternal(rt.app.ptr, null, notification);
            rt.changed();
            return rt.after(rt.guard(rt.snapshot()));
        }

        /// Shows the open views again.
        pub fn refresh(rt: *Self) Event {
            rt.heard(.refresh);
            // A driver shows the view again for itself: no message names it.
            if (rt.gate(.start, true)) |ev| return rt.after(ev);
            rt.begin();
            return rt.after(rt.guard(rt.snapshot()));
        }

        /// Reports edited fields of a form of the window `window` (not an
        /// action: nothing navigates). Rejected if stale, if the window is
        /// closing or no open view of it has the form. It is counted in the
        /// window's `edits` of the form either way, while the session runs.
        pub fn edit(rt: *Self, window: u64, fields: M.Fields, revision: ?u64) Event {
            return rt.after(rt.editMessage(window, fields, revision));
        }

        fn editMessage(rt: *Self, window: u64, fields: M.Fields, revision: ?u64) Event {
            rt.heard(.{ .edit = .{ .window = window, .fields = fields, .revision = revision } });
            const form = std.meta.activeTag(fields);
            const message: Message = .{ .edit = form };
            if (rt.gate(message, true)) |ev| return ev;
            const w = switch (rt.lookup(message, window)) {
                .open => |w| w,
                .refused => |ev| return ev,
            };
            w.edits[indexOf(form)] += 1;
            rt.begin();
            if (rt.stale(w, message, revision)) |ev| return ev;
            if (w.closing) return reject(message, .busy, "the window is closing");
            // While the app decides to quit, it takes the edits of the form of the view the call a
            // quit runs first asks with alone.
            if (rt.status == .deciding and !(rt.quitAsksIn(w) and M.formOf(w.top().?.view) == form))
                return reject(message, .busy, deciding);
            const open = for (w.stack.views()) |f| {
                if (M.formOf(f.frame.view) == form) break true;
            } else false;
            if (!open) return reject(message, .no_form, print(
                rt.scratch.allocator(),
                "no open view has the form {t}",
                .{form},
            ));
            rt.app.vtable.edit(rt.app.ptr, w.ref(), fields);
            rt.changed();
            return rt.guard(rt.editActions(w, fields));
        }

        /// After an edit of `w` is applied: the actions its fields send (`on_edit`), each where
        /// it is available, by the view nearest the top with the form, in the order of the
        /// form's fields, then the event. While the app decides to quit, an edit takes none.
        fn editActions(rt: *Self, w: *Window, fields: M.Fields) Broken!Event {
            if (comptime M.edit_actions.len == 0) return rt.snapshot();
            if (rt.status != .running) return rt.snapshot();
            const form = std.meta.activeTag(fields);
            const at = formPlace(w, form) orelse return rt.broken("an edit applied with no view of its form");
            const view = w.stack.held[at].frame.view;
            var event: ?Event = null;
            inline for (M.edit_actions) |e| if (e.form == form and e.view == view) {
                // An error at once of an action before may have closed the view or the window.
                if (event != null) {
                    if (rt.status != .running or rt.openWindow(w.id) == null) return event.?;
                    if (formPlace(w, form) != at or w.stack.held[at].frame.view != view) return event.?;
                }
                if (M.editPayload(e, @field(fields, @tagName(e.form)))) |payload| {
                    if (try rt.editAction(w, at, e.action, payload)) |ev| event = ev;
                }
            };
            return event orelse rt.snapshot();
        }

        /// The name of the field at `field` among the fields of `form`.
        fn fieldName(form: M.Form, field: m.Index) []const u8 {
            if (comptime M.edit_actions.len == 0) unreachable; // only an action an edit sends names one
            switch (form) {
                inline else => |f| return @typeInfo(M.FieldsOf(f)).@"struct".field_names[field],
            }
        }

        /// The place in the stack of `w` of the view nearest the top whose form is `form`.
        fn formPlace(w: *const Window, form: M.Form) ?usize {
            var i = w.stack.len;
            while (i > 0) {
                i -= 1;
                if (M.formOf(w.stack.held[i].frame.view) == form) return i;
            }
            return null;
        }

        /// The action `action` an edit sends, taken by the view at `at` of the stack of `w` with
        /// `payload`, the value edited, as a send takes it, but that nothing over the view closes:
        /// the event it led to, or null where it is not available and nothing was taken.
        fn editAction(rt: *Self, w: *Window, at: usize, action: M.Action, payload: M.Payload) Broken!?Event {
            const frame = w.stack.held[at].frame;
            const info = findAction(frame.view, action) orelse return rt.broken("an edit's action its view lacks");
            Always.at(.edit_action_is_sent_by_an_edit, info.def.on_edit != null and !info.app);
            if (rt.refusalAt(w, at, info, rt.liveState()) != null) return null;
            var context = windowContext(w);
            typed.merge(&context, frame.params);
            rt.mergeGiven(&context, w, at, frame.view, info);
            w.slot.clearError();
            typed.merge(&context, M.actionConstants(.of(info), info.place));
            typed.merge(&context, payload);
            rt.besideOf(w.id, info.def.stops, info.def.starts);
            return try rt.resolveTarget(w, info.def.do, action, payload, context, info.def.then, null, null);
        }

        /// A message a driver could not read, as from the C ABI, sent to the
        /// window `window`, null for none: it is rejected as `rejected` says,
        /// and once the machine failed it returns the event `failed`, as every
        /// message does then. An edit of a form the machine has is counted in
        /// the `edits` of the form of the window it was sent to, as one the runtime refuses is,
        /// while the session runs; one to a window that is not open counts
        /// nowhere, as a readable one does. An edit with no window, as a log
        /// written without the window holds, counts in the window in front.
        pub fn refuse(rt: *Self, window: ?u64, rejected: Rejected) Event {
            rt.heard(.{ .refuse = .of(window, rejected) });
            if (rt.status == .failed) return rt.after(.{ .failed = rt.failed });
            if (rt.status == .running or rt.status == .deciding) switch (rejected.message) {
                .edit => |of| if (of) |form| {
                    const w = if (window) |id| rt.openWindow(id) else rt.inFront();
                    if (w) |open| open.edits[indexOf(form)] += 1;
                },
                else => {},
            };
            return rt.after(.{ .rejected = rejected });
        }

        /// The open window that came to the front last, if any is open.
        fn inFront(rt: *const Self) ?*Window {
            var out: ?*Window = null;
            for (rt.opened.items) |w| if (out == null or w.front > out.?.front) {
                out = w;
            };
            return out;
        }

        /// The items of a range of a long list of the view model of an
        /// open view, allocated in `arena`, where the `slice` hook builds
        /// them with that view's params. A shell draws a view under another
        /// from its entry too, so the list is that of the open view nearest
        /// the top of the window `window` that declares it. Null if the
        /// window is not open, the request is stale, or if no open view of
        /// the window declares such a list or the app core has none.
        pub fn slice(
            rt: *Self,
            arena: Allocator,
            window: u64,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) ?[]const M.Item {
            const w = rt.openWindow(window) orelse return null;
            if (revision != null and revision.? != w.revision) return null;
            if (!rt.inSession()) return null;
            const frame = w.openWithList(list) orelse return null;
            return rt.app.vtable.slice(arena, rt.app.ptr, w.ref(), frame, list, offset, limit);
        }

        /// The open view nearest the top of the window `window` that declares
        /// `list`, whose list `slice` reads, if any.
        pub fn openWithList(rt: *const Self, window: u64, list: M.List) ?Frame {
            const w = rt.openWindow(window) orelse return null;
            return w.openWithList(list);
        }

        /// The calls that asked for an effect since the last call and still
        /// wait for it, in any mode: the first effect of a call, and each
        /// one after. The driver runs `effect` of each and reports back with
        /// `resolve`. A call a newer one already replaced isn't included.
        pub fn takeStarted(rt: *Self) []const *const Request {
            const out = rt.startedSince(0);
            rt.started.clearRetainingCapacity();
            return out;
        }

        /// The calls of `started` from `from` on that still wait for an
        /// effect, each once, in `scratch`.
        fn startedSince(rt: *Self, from: usize) []const *const Request {
            var out: std.ArrayList(*const Request) = .empty;
            for (rt.started.items[from..]) |id| {
                const box = rt.findBox(id) orelse continue;
                const r = &box.request;
                if (r.effect == null or box.in_effect_turn == .waits) continue;
                // What is handed out is a step of a call that has begun, numbered from 1.
                Always.at(.handed_out_a_step_of_a_begun_call, r.step != 0 and box.turn == .begun and r.call.id == id);
                for (out.items) |seen| {
                    if (seen == r) break;
                } else must(out.append(rt.scratch.allocator(), r));
            }
            return out.items;
        }

        /// The runs of the sources the runtime turned on and off since the
        /// driver last took them, in the order it did. The driver runs a
        /// source's run from on to off, and tells the runtime what it posts
        /// with `post` and `postTask`, and that it ended by itself with
        /// `endRun`. A run that ended so is off without a word. Valid until
        /// the next message.
        pub fn takeSources(rt: *Self) []const Switched {
            if (comptime !has_sources) return &.{};
            const out = typed.clone(rt.scratch.allocator(), @as([]const Switched, rt.switched.items));
            rt.switched.clearRetainingCapacity();
            _ = rt.switched_arena.reset(.retain_capacity);
            return out;
        }

        /// The runs of the sources that are on, in the order they were
        /// turned on, allocated in `a`.
        pub fn runsOn(rt: *const Self, a: Allocator) []const Run {
            const out = must(a.alloc(Run, rt.runs.items.len));
            for (out, rt.runs.items) |*run, box| run.* = box.run;
            return out;
        }

        /// The run with the id `id` while it is on, null once it is off.
        /// Its request is valid until the next message.
        pub fn runOf(rt: *const Self, id: u64) ?Run {
            for (rt.runs.items) |box| if (box.run.id == id) return box.run;
            return null;
        }

        /// The actions available in the window `window`, what a send to it
        /// takes, as a `shown` event lists them, or with no window for null:
        /// the app's offered there. None for a window that is not open.
        pub fn availableActions(rt: *Self, window: ?u64) []const M.Action {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            const a = rt.query.allocator();
            const id = window orelse return rt.offerApp(a);
            const w = rt.openWindow(id) orelse return &.{};
            return rt.takenIn(w, rt.offersOf(w, a, false), a);
        }

        /// The actions the open view at `index` of the stack of the window
        /// `window` offers, as its entry of a `shown` event lists them. Valid
        /// until the next query or message.
        pub fn offeredAt(rt: *Self, window: u64, index: usize) []const M.Action {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            const w = rt.openWindow(window).?;
            Always.at(.view_at_index_open, index < w.stack.len);
            return rt.offerAt(w, index, rt.query.allocator(), false).actions;
        }

        /// The actions of the open view at `index` of the stack of the window
        /// `window` withheld for a reason of their condition, each with the
        /// words of the app core's `whyNot`, as its entry of a `shown` event
        /// lists them. Valid until the next query or message.
        pub fn withheldAt(rt: *Self, window: u64, index: usize) []const Withheld {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            const w = rt.openWindow(window).?;
            Always.at(.view_at_index_open, index < w.stack.len);
            return rt.offerAt(w, index, rt.query.allocator(), true).withheld;
        }

        /// The actions of the top view of the window `window` withheld for a
        /// reason of their condition, as `withheldAt` says them of it; none
        /// with no view open. Valid until the next query or message.
        pub fn withheld(rt: *Self, window: u64) []const Withheld {
            const depth_now = rt.depth(window);
            if (depth_now == 0) return &.{};
            return rt.withheldAt(window, depth_now - 1);
        }

        pub fn isAvailable(rt: *Self, window: ?u64, action: M.Action) bool {
            for (rt.availableActions(window)) |a| if (a == action) return true;
            return false;
        }

        // ---- message handling ----

        /// A message the runtime received: its record of what the app core states is sometimes
        /// so is installed on the thread until `after`, and the recorder, if one is set, is told.
        fn heard(rt: *Self, input: Input) void {
            rt.stated_before = Stating.enter(&rt.stated);
            const r = rt.recorder orelse return;
            // The message before it was told what it led to.
            Always.at(.recorder_told_what_it_led_to, rt.heard_at == null);
            rt.heard_at = .{ .started = rt.started.items.len, .switched = rt.switched.items.len };
            rt.reopened.clearRetainingCapacity();
            _ = rt.reopened_arena.reset(.retain_capacity);
            r.heard(r.ptr, input);
        }

        /// Tells the recorder, if it heard the message, what the message led to.
        fn led(rt: *Self, ev: Event) void {
            const r = rt.recorder orelse return;
            const at = rt.heard_at orelse return;
            rt.heard_at = null;
            // A message only adds to what the driver takes after it.
            Always.at(
                .message_only_adds_what_the_driver_takes,
                at.started <= rt.started.items.len and at.switched <= rt.switched.items.len,
            );
            r.led(r.ptr, .{
                .event = ev,
                .started = rt.startedSince(at.started),
                .switched = if (comptime has_sources) rt.switched.items[at.switched..] else &.{},
                .reopened = rt.reopened.items,
            });
        }

        /// What a message returns without doing anything, or null while the
        /// session runs. `late` says whether it may arrive after the session
        /// finished, as an outcome or a notification may; an action or a
        /// task may not. While a quit waits, the reports of the calls, a
        /// refresh and what a run posts get through, and every run is off;
        /// any other message is refused as `busy`. While the app decides to
        /// quit, so are actions, edits and cancels too, which are refused
        /// after but where they end the question of the call a quit runs first.
        fn gate(rt: *const Self, message: Message, late: bool) ?Event {
            const not_running = reject(message, .not_running, "no session is running");
            return switch (rt.status) {
                .new => not_running,
                .running => null,
                .deciding => switch (message) {
                    .resolve, .progress, .start, .post, .post_task, .end_run, .send, .edit, .cancel => null,
                    .notify, .start_task => reject(message, .busy, deciding),
                },
                .quitting => switch (message) {
                    // `refresh` names `start`, which `start` itself never asks the gate of.
                    .resolve, .progress, .start, .post, .post_task, .end_run => null,
                    .send, .edit, .notify, .cancel, .start_task => reject(message, .busy, "the app is quitting"),
                },
                .finished => if (late) .finished else not_running,
                .failed => .{ .failed = rt.failed },
            };
        }

        /// After a message: the runs of the sources follow what it left, where
        /// it began, the probe is told what the app core stated is sometimes so in it, and its
        /// event is returned as it is.
        fn after(rt: *Self, ev: Event) Event {
            if (rt.begun) rt.updateSources();
            rt.begun = false;
            // Outside a running session every run is off, and no error route is followed
            // between two messages.
            if (rt.status != .running)
                Always.at(.no_run_outside_a_session, rt.runs.items.len == 0 and rt.ended_runs.items.len == 0);
            Always.at(.no_error_route_left_open, rt.routing == 0);
            rt.tellStated();
            rt.led(ev);
            Always.at(.recorder_told_what_it_led_to, rt.heard_at == null);
            return ev;
        }

        /// Puts back on the thread what was installed before the message, and tells the probe
        /// each name the app core stated in it, once.
        fn tellStated(rt: *Self) void {
            Stating.leave(rt.stated_before);
            if (comptime !Stating.counts) return;
            defer rt.stated = .empty;
            var names = rt.stated.iterator();
            while (names.next()) |name| rt.probed(.{ .sometimes = name });
        }

        /// The run `id` while it is on, or what refuses `message` about it:
        /// an id the runtime never handed out, or a run that is off.
        fn onRun(rt: *const Self, message: Message, id: u64) union(enum) { on: Run, refused: Event } {
            if (id == 0 or id >= rt.next_run) return .{ .refused = reject(message, .unknown_request, "no such run") };
            const on = rt.runOf(id) orelse return .{ .refused = reject(message, .run_off, "the run is off") };
            return .{ .on = on };
        }

        /// Turns the runs of the sources on and off as the machine stands
        /// now. While the session runs and a view is open, a source whose
        /// condition holds is on once per request the app core gives, once
        /// without a type of request; every other run is off. A request
        /// whose run ended by itself stays off while it is given.
        fn updateSources(rt: *Self) void {
            if (comptime noCase(M.SourceRequest)) return;
            if (rt.status != .running) return rt.switchRuns(.all, &.{});
            const a = rt.scratch.allocator();
            for (std.enums.values(M.Source)) |source| {
                const kind = M.kindOfSource(source) orelse {
                    // A source of the app is on with no window open.
                    const given: []const M.SourceRequest = if (!M.conditions.sourceWhen(source, rt.stateCx(null)))
                        &.{}
                    else
                        rt.app.vtable.sources(a, rt.app.ptr, null, source);
                    rt.switchRuns(.{ .of = .{ .source = source, .window = null } }, given);
                    continue;
                };
                for (rt.opened.items) |w| {
                    if (w.kind() != kind) continue;
                    const scope: Scope = .{ .of = .{ .source = source, .window = w.id } };
                    // Off in a window with no view open, and in one a close waits for.
                    if (w.top() == null or w.closing) {
                        rt.switchRuns(scope, &.{});
                        continue;
                    }
                    const given: []const M.SourceRequest = if (!M.conditions.sourceWhen(source, rt.stateCx(w)))
                        &.{}
                    else
                        rt.app.vtable.sources(a, rt.app.ptr, w.ref(), source);
                    rt.switchRuns(scope, given);
                }
            }
        }

        /// Which runs `switchRuns` turns on and off: all of them, those of one window, or those
        /// of a source in a window, or of the app's for none.
        const Scope = union(enum) {
            all,
            window: u64,
            of: struct { source: M.Source, window: ?u64 },

            fn has(s: Scope, run: Run) bool {
                return switch (s) {
                    .all => true,
                    .window => |id| run.window == id,
                    .of => |o| run.source == o.source and run.window == o.window,
                };
            }
        };

        /// Turns the runs of `scope` on and off for the requests `given`: a
        /// run whose request is not given is turned off, and one is turned
        /// on for each request given that has no run on and didn't end, for
        /// the source and the window of `scope`. A request no longer given
        /// that ended is forgotten.
        fn switchRuns(rt: *Self, scope: Scope, given: []const M.SourceRequest) void {
            var i: usize = 0;
            while (i < rt.runs.items.len) {
                const box = rt.runs.items[i];
                if (!scope.has(box.run) or containsRequest(given, box.run.request)) {
                    i += 1;
                    continue;
                }
                _ = rt.runs.orderedRemove(i);
                rt.switchedTo(.{ .off = box.run });
                rt.probed(.{ .source_off = box.run.source });
                rt.freeRun(box);
            }
            i = 0;
            while (i < rt.ended_runs.items.len) {
                const box = rt.ended_runs.items[i];
                if (!scope.has(box.run) or containsRequest(given, box.run.request)) {
                    i += 1;
                    continue;
                }
                _ = rt.ended_runs.orderedRemove(i);
                rt.freeRun(box);
            }
            const which = switch (scope) {
                .of => |o| o,
                else => return,
            };
            for (given, 0..) |wanted, k| {
                if (containsRequest(given[0..k], wanted)) continue; // given twice: one run
                if (holdsRequest(rt.runs.items, scope, wanted) or holdsRequest(rt.ended_runs.items, scope, wanted))
                    continue;
                // A run is turned on while the session runs. Its id is never 0, and greater than
                // that of every run turned on before it: no id is given twice.
                Always.at(.session_running, rt.status == .running);
                Always.at(.run_id_never_zero, rt.next_run != 0);
                if (rt.runs.items.len != 0)
                    Always.at(.run_id_given_once, rt.runs.items[rt.runs.items.len - 1].run.id < rt.next_run);
                const box = must(rt.gpa.create(RunBox));
                box.* = .{ .arena = .init(rt.gpa), .run = undefined };
                const request_copy = typed.clone(box.arena.allocator(), wanted);
                box.run = .{
                    .id = rt.next_run,
                    .source = which.source,
                    .request = request_copy,
                    .window = which.window,
                };
                rt.next_run += 1;
                must(rt.runs.append(rt.gpa, box));
                rt.switchedTo(.{ .on = box.run });
                rt.probed(.{ .source_on = which.source });
            }
            var on: usize = 0;
            for (rt.runs.items) |box| on += @intFromBool(scope.has(box.run));
            // No more runs than requests given, and one at most of a source of one run.
            Always.at(.runs_within_requests, on <= given.len);
            if (tables.sources[indexOf(which.source)].runs == .one) Always.at(.one_run_of_a_source_of_one, on <= 1);
            if (on >= 2) rt.probed(.{ .source_twice = which.source });
        }

        /// Keeps `switched` for the driver, which takes it with `takeSources`.
        fn switchedTo(rt: *Self, switched: Switched) void {
            must(rt.switched.append(rt.gpa, typed.clone(rt.switched_arena.allocator(), switched)));
        }

        /// The window of `run`, as a hook is handed it: null for a run of the app.
        fn refOfRun(rt: *const Self, run: Run) ?M.WindowRef {
            const id = run.window orelse return null;
            return rt.openWindow(id).?.ref();
        }

        /// Is `request` among `requests`? A request is of its source, its case.
        fn containsRequest(requests: []const M.SourceRequest, one: M.SourceRequest) bool {
            for (requests) |r| if (typed.eql(r, one)) return true;
            return false;
        }

        /// Is there a run of the request `one` in `scope` among `boxes`?
        fn holdsRequest(boxes: []const *RunBox, scope: Scope, one: M.SourceRequest) bool {
            for (boxes) |box| if (scope.has(box.run) and typed.eql(box.run.request, one)) return true;
            return false;
        }

        fn freeRun(rt: *Self, box: *RunBox) void {
            if (comptime !has_sources) unreachable;
            box.arena.deinit();
            rt.gpa.destroy(box);
        }

        fn begin(rt: *Self) void {
            // A message begins in a session, with no error route of the one before it left open.
            Always.at(.message_begins_in_a_session, rt.inSession());
            Always.at(.no_error_route_left_open, rt.routing == 0);
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.clearRetainingCapacity();
            for (rt.closed_windows.items) |w| rt.freeWindow(w);
            rt.closed_windows.clearRetainingCapacity();
            for (rt.retired.items) |*arena| arena.deinit();
            rt.retired.clearRetainingCapacity();
            _ = rt.scratch.reset(.retain_capacity);
            rt.steps = 0;
            rt.beside = .empty;
            rt.beside_started = .empty;
            rt.begun = true;
            rt.changed();
        }

        /// Tells the probe, if there is one, the way the machine went.
        fn probed(rt: *const Self, way: Way) void {
            if (rt.probe) |p| p.took(p.ptr, way);
        }

        /// What is broken fails the machine. The tasks the message's actions and calls stop and
        /// start are stopped and started once it has resolved its target (`besideTarget`).
        fn guard(rt: *Self, result: Broken!Event) Event {
            const ev = result catch return rt.fail(.internal, rt.broken_cause);
            return rt.besideTarget(ev) catch rt.fail(.internal, rt.broken_cause);
        }

        /// The tasks an action taken or a call made stops and starts (`m.Action.stops`,
        /// `m.Action.starts`, `m.Operation.stops`, `m.Operation.starts`), where it was taken or
        /// made: in the window `window`, or in none for null.
        const Beside = struct {
            window: ?u64,
            stops: []const m.Index,
            starts: []const m.Index,

            /// A task a way started in the message, in the window or in none.
            const Started = struct { task: M.Task, window: ?u64 };
        };

        /// An action taken in the window `window` or in none, or a call made there, stops `stops`
        /// and starts `starts`: that is done once the message has resolved its target.
        fn besideOf(rt: *Self, window: ?u64, stops: []const m.Index, starts: []const m.Index) void {
            if (stops.len + starts.len == 0) return;
            must(rt.beside.append(rt.scratch.allocator(), .{ .window = window, .stops = stops, .starts = starts }));
        }

        /// The message led to `ev`, its target resolved: where it shows the windows, each action
        /// taken and each call made in it, in their order, has the tasks it names in its `stops`
        /// stopped and then those in its `starts` started, and the windows are shown again. A
        /// call so made in the meantime, by a call a stop ended, adds its own. Where the message
        /// was refused or the session is not running, nothing is stopped or started.
        fn besideTarget(rt: *Self, ev: Event) Broken!Event {
            if (rt.beside.items.len == 0) return ev;
            defer rt.beside = .empty;
            defer rt.beside_started = .empty;
            if (ev != .shown) return ev;
            var i: usize = 0;
            while (i < rt.beside.items.len) : (i += 1) {
                // The list may grow while the tasks are stopped: the way is copied out of it.
                const way = rt.beside.items[i];
                for (way.stops) |task| {
                    if (rt.status != .running) return rt.snapshot();
                    if (try rt.stopTask(way.window, toEnum(M.Task, task))) |end| if (over(end)) return end;
                }
                for (way.starts) |task| {
                    if (rt.status != .running) return rt.snapshot();
                    try rt.startBeside(way.window, toEnum(M.Task, task));
                }
            }
            return rt.snapshot();
        }

        /// A way taken or made in the window `window`, or in none for null, stops `task`: the call
        /// of it there, in its window or in none for a task of the app, that is in flight and not
        /// cancelling, is cancelled as `cancel` cancels it (`cancelBox`). Null, or the event a call
        /// that ended so led to.
        fn stopTask(rt: *Self, window: ?u64, task: M.Task) Broken!?Event {
            const id: ?u64 = if (M.kindOfTask(task) == null) null else window orelse return null;
            for (rt.background.values()) |box| {
                if (box.request.call.task != task or box.window != id) continue;
                // The checks name only tasks whose operation can be cancelled.
                Always.at(.stopped_task_can_be_cancelled, box.request.cancellable);
                if (box.turn == .draining or box.cancelling or rt.closingCall(box)) return null;
                rt.probed(.{ .stopped = box.request.call.id });
                return try rt.cancelBox(box);
            }
            return null;
        }

        /// A way taken or made in the window `window`, or in none for null, starts `task`, in its
        /// window or in none for a task of the app, as `start_task` starts one (`startIn`), once
        /// per message. A start that is not taken says nothing.
        fn startBeside(rt: *Self, window: ?u64, task: M.Task) Broken!void {
            const kind = M.kindOfTask(task);
            const in: ?*Window = if (kind == null) null else rt.openWindow(window orelse return) orelse return;
            // The checks name a task of a kind only where the way is in a window of it.
            if (in) |w| Always.at(.task_beside_in_its_kind, w.kind() == kind.?);
            const id: ?u64 = if (in) |w| w.id else null;
            for (rt.beside_started.items) |s| if (s.task == task and s.window == id) return;
            must(rt.beside_started.append(rt.scratch.allocator(), .{ .task = task, .window = id }));
            _ = try rt.startIn(in, task);
        }

        /// An action sent to the window `w`: one of its own, of its top view
        /// or global, or the app's, which acts in no window. With no view
        /// open, it takes the action that closes and the app's. One the top
        /// view doesn't take is taken by the view nearest the top under it
        /// that only transient views cover and offers it (`takerUnder`): the
        /// views over it close first, each as `.back` closes a view.
        fn sendInner(rt: *Self, w: *Window, action: M.Action, payload: M.Payload, revision: ?u64) Broken!Event {
            const a = rt.scratch.allocator();
            const message: Message = .{ .send = action };
            if (w.closing) return rt.sendClosing(w, action, payload, revision);
            const on_top = w.top();
            var found = if (on_top) |f| findAction(f.view, action) else findWithNoView(action);
            if (found) |info| if (info.app) return rt.sendAppInner(w, info, payload);
            if (rt.stale(w, message, revision)) |ev| return ev;
            if (on_top == null and found == null) return reject(message, .busy, "no view is open yet");
            // The place in the stack of the view that takes the action.
            var at: ?usize = if (on_top == null) null else w.stack.len - 1;
            if (found == null and on_top != null) if (rt.takerUnder(w, action)) |under| {
                at = under;
                found = findAction(w.stack.held[under].frame.view, action);
            };
            // The view the call a quit runs first asks with takes its actions over any call.
            if (w.slot.busy(found) and !rt.quitAsksIn(w)) return reject(message, .busy, rt.waitingFor(&w.slot));
            const info = found orelse
                return reject(message, .no_such_action, print(a, "{t} has no action {t}", .{ on_top.?.view, action }));
            if (info.def.on_edit) |field| {
                // The checks allow `on_edit` only on an action of a view with a form.
                const form = M.formOf(w.stack.held[at.?].frame.view).?;
                const detail = print(a, "an edit of {t}.{s} sends it", .{ form, fieldName(form, field) });
                return reject(message, .not_available, detail);
            }
            const refused = rt.refusalAt(w, at, info, rt.liveState());
            if (refused) |why| switch (why) {
                .busy => return reject(message, .busy, rt.waitingFor(&w.slot)),
                .not_available => |reason| return reject(message, .not_available, withheldFor(a, reason)),
                .form => {},
            };
            if (wrongPayload(a, info, payload)) |ev| return ev;
            const frame: ?Frame = if (at) |i| w.stack.held[i].frame else null;

            // The action is the window's own, and with no view open it is the one that closes.
            Always.at(.action_of_the_window, !info.app and (!w.slot.busy(info) or rt.quitAsksIn(w)));
            if (frame == null) Always.at(.only_close_with_no_view, info.def.do == .close);
            // The window's params, then the view's, then what the action is given, its
            // constants and the payload. It points into the params, which outlive this message
            // even if the view or the window closes, and into the message's copy of what the
            // action is given, the answer its availability read before a view closed.
            var context = windowContext(w);
            if (frame) |f| {
                typed.merge(&context, f.params);
                rt.mergeGiven(&context, w, at.?, f.view, info);
            }
            // The transient views over the view that takes it close.
            if (at) |i| while (w.stack.len > i + 1) rt.pop(w);
            if (refused != null and refused.? == .form) return rt.refuseSubmit(w, frame.?.view);
            w.slot.clearError();
            typed.merge(&context, M.actionConstants(.of(info), info.place));
            typed.merge(&context, payload);
            const form: ?M.Form = if (info.def.valid_form)
                if (viewDef(frame.?.view).form) |index| toEnum(M.Form, index) else null
            else
                null;
            rt.besideOf(w.id, info.def.stops, info.def.starts);
            // The form of an answer that needs a valid one is the view's, which `step` reads.
            if (info.def.question) |end| return rt.questionEnded(w, end, action, payload);
            return rt.resolveTarget(w, info.def.do, action, payload, context, info.def.then, form, null);
        }

        /// An action sent to the window `w`, which is closing: it takes the action that quits
        /// alone, whatever blocks, and the quit is reached in no window, as an app
        /// action sent to the app reaches it, since `w` takes no call more: the call a quit runs
        /// first is made in no window, and a question it asks there fails it.
        fn sendClosing(rt: *Self, w: *Window, action: M.Action, payload: M.Payload, revision: ?u64) Broken!Event {
            const a = rt.scratch.allocator();
            const message: Message = .{ .send = action };
            const info = quitIn(w, action) orelse return reject(message, .busy, "the window is closing");
            if (info.app) return rt.sendAppInner(null, info, payload);
            if (rt.stale(w, message, revision)) |ev| return ev;
            // No call of the window keeps the quit out: its condition alone does.
            const at: ?usize = if (w.stack.len == 0) null else w.stack.len - 1;
            if (rt.refusalAt(w, at, info, rt.liveState())) |why| switch (why) {
                .not_available => |reason| return reject(message, .not_available, withheldFor(a, reason)),
                .busy, .form => return reject(message, .busy, "the window is closing"),
            };
            if (wrongPayload(a, info, payload)) |ev| return ev;
            return rt.quit(null);
        }

        /// The rejection of the action `info` sent with `payload` of another case than the
        /// one it takes, in `a`; null where the payload is its case.
        fn wrongPayload(a: Allocator, info: *const m.Accepted, payload: M.Payload) ?Event {
            const sent = std.meta.activeTag(payload);
            if (indexOf(sent) == info.def.payload) return null;
            const action = toEnum(M.Action, info.def.action);
            const takes = toEnum(std.meta.Tag(M.Payload), info.def.payload);
            const detail = print(a, "{t} takes {t}, not {t}", .{ action, takes, sent });
            return reject(.{ .send = action }, .wrong_payload, detail);
        }

        /// The action that quits as the window `w` takes it, `action` where it is that one: of its
        /// top view, or with no view open of the app's; null for another.
        fn quitIn(w: *const Window, action: M.Action) ?*const m.Accepted {
            const info = if (w.top()) |f| findAction(f.view, action) else findWithNoView(action);
            const found = info orelse return null;
            return if (found.def.do == .quit) found else null;
        }

        /// An action of the view a call asks with, the top view of `w`, answers the question or
        /// cancels it: the call that holds the slot of `w` is handed it, or the call a quit runs
        /// first where it asks there.
        fn questionEnded(rt: *Self, w: *Window, end: m.QuestionEnd, action: M.Action, payload: M.Payload) Broken!Event {
            // Only the call in the slot, or the one a quit runs first, opens the view, and the
            // view stays while it asks.
            const asker = if (rt.quitAsksIn(w)) rt.quitBox() else w.slot.pending;
            const box = asker orelse return rt.broken("an answer while no call asks");
            const view = box.asking orelse return rt.broken("an answer while no call asks");
            Always.at(.asking_view_on_top, w.top().?.view == view);
            switch (end) {
                .cancel => {
                    const cause = print(rt.scratch.allocator(), "the question {t} was cancelled", .{view});
                    return rt.askEnded(box, .{ .cancelled = .{ .name = .Cancelled, .cause = cause } });
                },
                .answer => {
                    const answered: Reply = .{ .answered = .{ .view = view, .action = action, .payload = payload } };
                    return rt.askEnded(box, answered);
                },
            }
        }

        /// The action a window with no view open takes: the one that closes and the app's.
        fn findWithNoView(action: M.Action) ?*const m.Accepted {
            for (tables.app) |*info| if (info.def.action == indexOf(action)) return info;
            return closer(action);
        }

        /// The global action whose `do` is `.close`, if it is `action`.
        fn closer(action: M.Action) ?*const m.Accepted {
            for (closer_accepted) |*info| if (info.def.action == indexOf(action)) return info;
            return null;
        }

        /// The global action whose `do` is `.close`, as a window with no view takes it.
        const closer_accepted: []const m.Accepted = blk: {
            var out: []const m.Accepted = &.{};
            for (tables.global, 0..) |*g, i| if (g.do == .close) {
                out = out ++ .{m.Accepted{ .def = g, .source = null, .place = i, .exclusive = false }};
            };
            break :blk out;
        };

        /// An action sent to the app, with no window.
        fn sendApp(rt: *Self, action: M.Action, payload: M.Payload) Broken!Event {
            const message: Message = .{ .send = action };
            for (tables.app) |*info| {
                if (info.def.action == indexOf(action)) return rt.sendAppInner(null, info, payload);
            }
            const detail = print(rt.scratch.allocator(), "the app has no action {t}", .{action});
            return reject(message, .no_such_action, detail);
        }

        /// The app's action `info`, sent to `to`, null for the app, which acts in no window: no
        /// call of a window keeps it out, the app's slot does, its condition reads the app's
        /// state and what it is given, and its context starts with what it is given. It is
        /// checked against no revision. The one that
        /// quits quits in `to`, where the call a quit runs first is made.
        fn sendAppInner(rt: *Self, to: ?*Window, info: *const m.Accepted, payload: M.Payload) Broken!Event {
            const a = rt.scratch.allocator();
            Always.at(.action_of_the_app, info.app);
            const action = toEnum(M.Action, info.def.action);
            const message: Message = .{ .send = action };
            if (rt.app_slot.busy(info)) return reject(message, .busy, rt.waitingFor(&rt.app_slot));
            if (rt.appRefusal(info, rt.liveState())) |reason|
                return reject(message, .not_available, withheldFor(a, reason));
            if (wrongPayload(a, info, payload)) |ev| return ev;
            rt.app_slot.clearError();
            var context: M.Context = .{};
            rt.mergeGiven(&context, null, 0, null, info);
            typed.merge(&context, M.actionConstants(.app, info.place));
            typed.merge(&context, payload);
            // An action of the app acts in no window.
            rt.besideOf(null, info.def.stops, info.def.starts);
            if (info.def.do == .quit) return rt.quit(to);
            return rt.resolveTarget(null, info.def.do, action, payload, context, info.def.then, null, null);
        }

        /// The context a window's params make: the bottom of every context in it.
        fn windowContext(w: *const Window) M.Context {
            var context: M.Context = .{};
            typed.merge(&context, w.window);
            return context;
        }

        /// Starts `task` in `in`, or in no window for null, for `message`: a `start_task`, or a
        /// `post_task` of a run. While a call of it runs there, a task that runs once more marks
        /// that call, and any other is refused.
        fn startTaskInner(rt: *Self, in: ?*Window, task: M.Task, message: Message) Broken!Event {
            return switch (try rt.startIn(in, task)) {
                .begun, .marked => rt.snapshot(),
                .closing => reject(message, .busy, "the window is closing"),
                .no_view => reject(message, .busy, "no view is open yet"),
                .already_running => reject(message, .already_running, ""),
                .not_available => reject(message, .not_available, "not available in the current state"),
            };
        }

        /// What a start of a task did (`startIn`).
        const TaskStart = enum {
            /// A call of it began.
            begun,
            /// A call of it runs there, and was marked.
            marked,
            /// Its window is closing.
            closing,
            /// Its window shows no view.
            no_view,
            /// A call of it runs there, and the task is refused while it runs.
            already_running,
            /// Its condition doesn't hold.
            not_available,
        };

        /// Starts `task` in `in`, or in no window for null, by whatever starts it: `start_task`, a
        /// run's `post_task`, or an action or a call that names it in its `starts`. While a call of
        /// it runs there, a start marks that call where the call is cancelling, whatever the task's
        /// `while_running`, and the mark holds however the call ends; otherwise a task that runs
        /// once more marks it, and any other is refused.
        fn startIn(rt: *Self, in: ?*Window, task: M.Task) Broken!TaskStart {
            const id: ?u64 = if (in) |w| w.id else null;
            // A task of a kind starts in a window of that kind, one of the app in none.
            Always.at(.task_in_a_window_of_its_kind, M.kindOfTask(task) == if (in) |w| w.kind() else null);
            if (in) |w| {
                if (w.closing) return .closing;
                if (w.top() == null) return .no_view;
            }
            for (rt.background.values()) |b| {
                if (b.request.call.task != task or b.window != id) continue;
                // A call of a window a close waits for is not marked: the start was refused above.
                Always.at(.marked_task_call_runs_on, b.request.call.mode == .concurrent and !b.stopping);
                if (b.cancelling) {
                    // A start the cancel did not cover: it holds past the cancel.
                    b.again = true;
                } else {
                    if (taskDef(task).while_running == .refused) return .already_running;
                    b.once_more = true;
                }
                rt.probed(.{ .while_running = task });
                rt.probed(.{ .marked = .{ .task = task, .id = b.request.call.id, .window = id, .again = b.again } });
                return .marked;
            }
            return switch (try rt.beginTask(in, task)) {
                .begun => .begun,
                .not_available => .not_available,
            };
        }

        /// The call of a task that ended, taken out of the table: one that was marked starts its
        /// task again, in its window or in none, unless it ended `cancelled` and was marked only
        /// before it was cancelling. Where the task's
        /// condition no longer holds, or its window shows no view or a close waits there, the
        /// mark goes, and nothing tells of it, as it does while the app decides to quit.
        fn endedTask(rt: *Self, box: *const Box, cancelled: bool) Broken!void {
            if (!(box.again or (box.once_more and !cancelled)) or rt.status != .running) return;
            // Only a call of a task is marked, and one that stops is not.
            Always.at(.marked_call_of_a_task, box.request.background() and !box.stopping);
            const task = box.request.call.task.?;
            const in = rt.windowOfCall(box);
            if (in) |w| if (w.top() == null or w.closing) return;
            if (try rt.beginTask(in, task) == .begun) rt.probed(.{ .once_more = task });
        }

        /// Makes a call of `task`, which no call of runs there, in `in` with a view open, or in
        /// no window, where its condition holds. One that ends at its first step is the app
        /// core's, as is an error `prepare` fails it with: it is begun all the same.
        fn beginTask(rt: *Self, in: ?*Window, task: M.Task) Broken!enum { begun, not_available } {
            const a = rt.scratch.allocator();
            // No task begins in a window a close waits for, and none while a quit waits or once
            // the session failed or finished.
            Always.at(.session_running, rt.status == .running);
            if (in) |w| Always.at(.task_in_no_closing_window, !w.closing);
            // A task begins in a window with a view open.
            if (in) |w| Always.at(.task_in_a_window_with_a_view, w.top() != null);
            if (!M.conditions.taskWhen(task, rt.stateCx(in))) return .not_available;
            const op = toEnum(M.Operation, taskDef(task).operation);
            const context: M.Context = if (in) |w| windowContext(w) else .{};
            const box = rt.newCall(in, op, .concurrent, context) orelse
                return rt.broken(print(a, "the task {t} supplies no params for {t}", .{ task, op }));
            var keep = false;
            defer if (!keep) rt.freeBox(box);
            box.request.call.task = task;
            switch (rt.prepareCall(box.arena.allocator(), &box.request.call)) {
                // The app core knows of the error it returned, and a task never navigates: it
                // follows no route.
                .fail => |raised| {
                    rt.unrouted(op, .{ .fail = rt.checkError(op, raised) });
                    return .begun;
                },
                .request => |request_of| {
                    rt.fillRequest(box, request_of);
                    rt.holdInBackground(box);
                    keep = true;
                    rt.changed();
                    // Ended at its first step, it is the app core's like any other outcome of a task.
                    const went = rt.firstStep(box);
                    if (went != .going) {
                        rt.unrouted(op, went);
                        rt.drop(box);
                    }
                    return .begun;
                },
            }
        }

        /// A quit was reached in `in`, or in no window for null. In a machine with an operation
        /// a quit runs first, its call is made there, and the app decides (`decide`); in one
        /// without, the quit waits for the calls that run (`waitForCalls`).
        fn quit(rt: *Self, in: ?*Window) Broken!Event {
            // A session that failed or finished reaches no quit, nor one that quits already: no
            // call that ends then follows a target.
            Always.at(.session_running, rt.status == .running);
            if (comptime M.at_quit) |op| return rt.decide(in, op);
            return rt.waitForCalls();
        }

        /// The call of `op`, the operation a quit runs first, is made in `in`, or in no window
        /// for null, as a task's call is made: it holds no slot, so it runs whatever blocks,
        /// and follows no target. While it runs, the app decides to quit: it takes no action
        /// but those of the view the call asks with, and every run of a source is off. One that
        /// ends at its first step, or that `prepare` fails, ends the decision there.
        fn decide(rt: *Self, in: ?*Window, comptime op: M.Operation) Broken!Event {
            rt.status = .deciding;
            rt.probed(.quit_called);
            const context: M.Context = if (in) |w| windowContext(w) else .{};
            // The checks refuse params of the operation a quit runs first.
            const box = rt.newCall(in, op, .concurrent, context).?;
            var keep = false;
            defer if (!keep) rt.freeBox(box);
            switch (rt.prepareCall(box.arena.allocator(), &box.request.call)) {
                .fail => |raised| return rt.decided(.{ .fail = rt.checkError(op, raised) }),
                .request => |request_of| {
                    rt.fillRequest(box, request_of);
                    rt.holdInBackground(box);
                    keep = true;
                    rt.quit_call = box.request.call.id;
                    rt.changed();
                    const went = rt.firstStep(box);
                    if (went == .going) return rt.snapshot();
                    rt.unlist(box);
                    defer rt.freeBox(box);
                    return rt.decided(went);
                },
            }
        }

        /// The call a quit runs first ended as `went`, out of the table: ended `Cancelled`, the
        /// quit is withdrawn (`withdraw`); ended any other way, the quit waits for the calls
        /// that run (`waitForCalls`).
        fn decided(rt: *Self, went: Went) Broken!Event {
            Always.at(.quit_decided_by_its_call, rt.status == .deciding and went != .going);
            // It follows no route, whether the quit goes on or is withdrawn.
            if (comptime M.at_quit) |op| rt.unrouted(op, went) else unreachable;
            rt.quit_call = 0;
            if (went == .fail and went.fail.name == .Cancelled) return rt.withdraw();
            rt.status = .running;
            return rt.waitForCalls();
        }

        /// The quit is withdrawn: the runtime takes actions again, the questions other calls
        /// asked meanwhile open, a window that a call left with no view meanwhile begins again
        /// at its kind's `start`, and the windows are shown as the model says, the runs of the
        /// sources turned on again where they hold. `withdrawn` counts it.
        fn withdraw(rt: *Self) Broken!Event {
            rt.status = .running;
            rt.withdrawn += 1;
            rt.probed(.quit_withdrawn);
            rt.changed();
            // A question shown may change the calls held.
            for (must(rt.scratch.allocator().dupe(*Box, rt.held.items))) |box| {
                if (box.asking != null and box.ask_params != null) try rt.showAsked(box);
            }
            var i: usize = 0;
            while (i < rt.opened.items.len) : (i += 1) {
                const w = rt.opened.items[i];
                if (w.stack.len != 0 or w.slot.pending != null or w.closing) continue;
                const begun = try rt.beginWindow(w);
                if (begun == .failed or begun == .finished) return begun;
            }
            return rt.snapshot();
        }

        /// The quit waits for the calls that run. With no call in flight, the session is
        /// finished. With some, the runtime is quitting, and every call stops
        /// (`stopCalls`): it takes its steps, each effect it asks for told to
        /// stop, and ends where `step` says so, following no target, `then`
        /// or error route. One a newer one replaced is waited for until its
        /// effect ends. The session is finished when the last has ended.
        fn waitForCalls(rt: *Self) Broken!Event {
            Always.at(.session_running, rt.status == .running);
            rt.status = .quitting;
            if (try rt.stopCalls(null)) |ev| return ev;
            rt.changed();
            if (!rt.hasCalls()) {
                rt.status = .finished;
                return .finished;
            }
            rt.probed(.quitting);
            return rt.snapshot();
        }

        /// Does any call run, in a slot or in the background, or one a newer call replaced
        /// wait for its effect in flight?
        pub fn hasCalls(rt: *const Self) bool {
            if (rt.app_slot.pending != null or rt.background.count() != 0) return true;
            if (rt.draining.count() != 0) return true;
            for (rt.opened.items) |w| if (w.slot.pending != null) return true;
            return false;
        }

        /// The calls of the window `of`, or every call for null, stop: each is marked as
        /// stopping and starts no marked task again. One that waits for its subject before its
        /// first step ends, `applyError` handed `Cancelled`; one whose step waits for the turn
        /// of its effect has that step end with `Cancelled`, which `step` is handed, its effect
        /// never asked of an executor. The others go on to their steps, as their effects end.
        /// Null, or the event that failed or finished the session on the way.
        fn stopCalls(rt: *Self, of: ?u64) Broken!?Event {
            const a = rt.scratch.allocator();
            var at_turn: std.ArrayList(u64) = .empty;
            // A call that waits for its subject ends on the way, and leaves the calls held.
            for (must(a.dupe(*Box, rt.held.items))) |box| {
                if (of) |id| if (box.window != id) continue;
                box.once_more = false;
                box.again = false;
                box.stopping = true;
                if (box.turn == .waiting) {
                    // It waits for its subject: no step of it was asked for, and no effect.
                    Always.at(.subject_waiter_asked_nothing, box.request.step == 0 and box.request.effect == null);
                    Always.at(.call_holds_no_turn, box.in_effect_turn == .none);
                    const cause = print(a, "{t} was stopped before it began", .{box.request.call.op});
                    const stopped_err: OpError = .{ .name = .Cancelled, .cause = cause };
                    rt.app.vtable.applyError(rt.app.ptr, &box.request.call, box, stopped_err);
                    rt.unlist(box);
                    rt.freeBox(box);
                    continue;
                }
                if (box.in_effect_turn == .waits or box.asking != null) must(at_turn.append(a, box.request.call.id));
            }
            rt.changed();
            for (at_turn.items) |id| {
                const box = rt.findBox(id) orelse continue;
                // A call that asks has no effect in flight: its question ends now, and its view closes.
                if (box.asking) |view| {
                    const cause = print(a, "the call was stopped while it asked with {t}", .{view});
                    const ev = try rt.askEnded(box, .{ .cancelled = .{ .name = .Cancelled, .cause = cause } });
                    if (ev == .failed or ev == .finished) return ev;
                    continue;
                }
                if (box.in_effect_turn != .waits) continue;
                Always.at(.stopping_turn_waiter_has_begun, box.turn == .begun and box.stopping);
                box.in_effect_turn = .none;
                const cause = print(a, "{t} was stopped while it waited for its turn", .{box.request.waitsFor().?});
                const ev = try rt.stepEnded(box, .{ .failure = .{ .name = .Cancelled, .cause = cause } });
                if (ev == .failed or ev == .finished) return ev;
            }
            return null;
        }

        /// The window `w` closes: at once where no call of it runs, its views closing; where
        /// some do, it is `closing`, and takes no action, and its calls stop (`stopCalls`), one
        /// a newer one replaced waited for until its effect ends. It closes when the last has
        /// ended. Its runs of sources are turned off at the close.
        fn close(rt: *Self, w: *Window) Broken!Event {
            const id = w.id;
            rt.switchRuns(.{ .window = id }, &.{});
            w.closing = true;
            if (try rt.stopCalls(id)) |ev| return ev;
            rt.changed();
            // A step a stopped call took may have ended the window's last call, and closed it.
            if (rt.openWindow(id)) |open| {
                if (rt.windowHasCalls(id)) rt.probed(.{ .closing = open.kind() }) else rt.closeNow(open);
            }
            // A writer of another window may begin now.
            return try rt.beginWaiting() orelse rt.snapshot();
        }

        /// Does a call of the window `id` run, or wait for an effect a newer call replaced?
        fn windowHasCalls(rt: *Self, id: u64) bool {
            for (rt.held.items) |box| if (box.window == id) return true;
            return false;
        }

        /// A call that stopped ended, of the window `of`, null for none: the session is
        /// finished once a quit has no call left, and the window closes once its close has
        /// none of it left.
        fn stoppedEnded(rt: *Self, of: ?u64) Broken!Event {
            // A call stops for a quit, or for the close of its window.
            Always.at(.stops_for_a_quit_or_a_close, rt.status == .quitting or of != null);
            if (rt.status == .quitting) {
                if (rt.hasCalls()) return rt.snapshot();
                rt.status = .finished;
                return .finished;
            }
            if (of) |id| rt.closeIfDone(id);
            return try rt.beginWaiting() orelse rt.snapshot();
        }

        /// Closes the window `id` where a close waits for its calls and none is left. While a
        /// quit waits, no window closes.
        fn closeIfDone(rt: *Self, id: u64) void {
            if (rt.status == .quitting) return;
            const w = rt.openWindow(id) orelse return;
            if (w.closing and !rt.windowHasCalls(id)) rt.closeNow(w);
        }

        /// Closes `w`, whose calls ended: its views close, the app core hears of it, its runs
        /// are off, and it is freed when the next message begins.
        fn closeNow(rt: *Self, w: *Window) void {
            // A window's calls end before it closes.
            Always.at(.window_calls_end_before_it_closes, w.slot.pending == null);
            while (w.stack.len != 0) rt.pop(w);
            Always.at(.closed_window_shows_no_view, w.stack.len == 0);
            rt.app.vtable.onCloseWindow(rt.app.ptr, w.ref());
            rt.switchRuns(.{ .window = w.id }, &.{});
            rt.probed(.{ .window_closed = w.kind() });
            const at = std.mem.indexOfScalar(*Window, rt.opened.items, w).?;
            _ = rt.opened.orderedRemove(at);
            must(rt.closed_windows.append(rt.gpa, w));
            rt.changed();
        }

        fn resolveInner(rt: *Self, request_id: u64, outcome: Outcome) Broken!Event {
            if (rt.draining.fetchOrderedRemove(request_id)) |entry| {
                // The replaced call's effect ended, and with it its hold on the subject and on
                // the turn of the effect.
                const of_window = entry.value.window;
                const stopping = entry.value.stopping;
                // It was replaced with an effect in flight, which it still waited for.
                Always.at(
                    .replaced_call_waits_for_its_effect,
                    entry.value.turn == .draining and entry.value.in_effect_turn != .waits,
                );
                Always.at(
                    .replaced_call_of_the_background,
                    entry.value.request.effect != null and entry.value.request.background(),
                );
                rt.unhold(entry.value);
                rt.release(entry.value);
                rt.freeBox(entry.value);
                rt.changed();
                // Its outcome goes to nobody: `applyError` heard `Superseded`.
                if (stopping) return rt.stoppedEnded(of_window);
                return try rt.beginWaiting() orelse rt.snapshot();
            }
            const box = rt.findBox(request_id) orelse return rt.snapshot(); // late: the call ended
            // The message named the step the call waits at, whose effect was handed out.
            Always.at(
                .resolved_step_was_handed_out,
                box.turn == .begun and box.in_effect_turn != .waits and box.request.step != 0,
            );
            rt.release(box);
            return rt.stepEnded(box, outcome);
        }

        /// The effect of `box`'s step ended with `outcome`, which its `step` is handed. A step
        /// that asks for an effect goes on, and a call that ends goes where its mode says; one
        /// that stops goes nowhere: its window closes, or the app quits.
        fn stepEnded(rt: *Self, box: *Box, outcome: Outcome) Broken!Event {
            // At a step it reached, the call waits for an effect, which holds no turn any more.
            Always.at(.ended_step_was_reached, box.turn == .begun and box.request.step != 0);
            Always.at(.call_holds_no_turn, box.in_effect_turn == .none);
            const effect = box.request.waitsFor().?;
            const checked: Outcome = switch (outcome) {
                .failure => |e| .{ .failure = rt.reportedError(effect, e) },
                .result => |result| if (rt.resultError(effect, result)) |e| .{ .failure = e } else outcome,
            };
            const cancelled = checked == .failure and checked.failure.name == .Cancelled;
            if (cancelled) box.cancelling = false;
            const went = rt.advance(box, .{ .ended = .{ .effect = effect, .outcome = checked } });
            return rt.afterStep(box, went, cancelled);
        }

        /// The question `box`'s call asks ended, `how`: answered, or cancelled, its window
        /// closing or the app quitting. `step` is handed it, and the view it asked with closes
        /// after `step` read what it submitted; the call goes on as `step` answered.
        fn askEnded(rt: *Self, box: *Box, how: Reply) Broken!Event {
            const view = box.asking.?;
            const w = rt.windowOfCall(box).?;
            // It asks at a step it reached, with no effect handed out, from the slot of its window
            // or as the call a quit runs first. A question asked while the app decided to quit
            // has not opened yet.
            Always.at(
                .asking_call_waits_for_no_effect,
                box.turn == .begun and box.request.effect == null and box.in_effect_turn == .none,
            );
            Always.at(.asking_call_in_its_slot, w.slot.pending == box or box.request.call.id == rt.quit_call);
            const open = box.ask_params == null;
            box.ask_params = null;
            if (open) Always.at(.asking_view_on_top, w.top().?.view == view);
            box.asking = null;
            const cancelled = how == .cancelled;
            const asking: Way.Asking = .{ .op = box.request.call.op, .view = view };
            rt.probed(if (cancelled) .{ .question_cancelled = asking } else .{ .answered = asking });
            box.cancelling = false;
            const went = rt.advance(box, .{ .asked = how });
            // Nothing opens over the view a call asks with while it asks.
            if (open) {
                Always.at(.asking_view_on_top, w.top().?.view == view);
                rt.pop(w);
            }
            return rt.afterStep(box, went, cancelled);
        }

        /// Where `box`'s call goes after `step` answered: on, with the view of a question it
        /// asked shown, or to its end.
        fn afterStep(rt: *Self, box: *Box, went: Went, cancelled: bool) Broken!Event {
            if (went == .going) {
                try rt.showAsked(box);
                return rt.snapshot();
            }
            // The call ended: a marked task starts again and the calls that waited for it begin,
            // then its outcome goes where its mode says.
            rt.unlist(box);
            defer rt.freeBox(box);
            if (box.stopping) {
                rt.unrouted(box.request.call.op, went);
                return rt.stoppedEnded(box.window);
            }
            if (box.request.call.id == rt.quit_call) {
                // The calls that waited for it begin before the quit goes on.
                const begun = try rt.beginWaiting();
                if (over(begun)) return begun.?;
                return rt.decided(went);
            }
            try rt.endedTask(box, cancelled);
            const begun = try rt.beginWaiting();
            // One of them failed or finished the session: this call's outcome goes nowhere.
            if (over(begun)) return begun.?;
            // While the app decides to quit, a call that ends follows no target: its window
            // shows its views again, as at `.stay`.
            if (box.request.background() or rt.status == .deciding) {
                rt.unrouted(box.request.call.op, went);
                return begun orelse rt.snapshot();
            }
            return rt.ended(box, went);
        }

        /// A call of `op` that follows no route ended as `went`: the probe hears here the error
        /// it ended with, as no route tells it.
        fn unrouted(rt: *Self, op: M.Operation, went: Went) void {
            if (went == .fail) rt.probed(.{ .unrouted_error = .{ .op = op, .@"error" = went.fail } });
        }

        /// What became of a call that was handed a step.
        const Went = union(enum) {
            /// It asked for an effect, and waits for it.
            going,
            done,
            fail: OpError,
        };

        /// Hands `box`'s `step` the effect that ended, null for its first
        /// step. An effect it asks for is copied into the call, which then
        /// waits for it: the driver takes it with `takeStarted`, marked as
        /// `stopping` where the call stops. After an effect that ends its
        /// call, one it asks for is not: the call fails with `Internal`.
        fn advance(rt: *Self, box: *Box, last: ?Handed) Went {
            const a = rt.scratch.allocator();
            const at = box.request.step;
            if (last) |handed| {
                // It has begun, and is handed the effect it waited for, or the end of its question.
                Always.at(.later_step_of_a_begun_call, box.turn == .begun and at != 0);
                switch (handed) {
                    .ended => |before| Always.at(
                        .handed_the_effect_it_waited_for,
                        box.request.waitsFor().? == before.effect,
                    ),
                    .asked => Always.at(
                        .handed_the_end_of_its_question,
                        box.request.effect == null and box.asking == null,
                    ),
                }
            } else {
                // The first step: no effect was asked for, and a call that stops never begins.
                Always.at(.first_step_asked_nothing, box.turn == .waiting and at == 0 and box.request.effect == null);
                Always.at(.stopping_call_never_begins, !box.stopping and !box.request.stopping);
            }
            Always.at(.call_holds_no_turn, box.in_effect_turn == .none);
            rt.probed(.{ .stepping = &box.request });
            const asked = rt.app.vtable.step(a, rt.app.ptr, box, last);
            rt.changed();
            switch (asked) {
                .ask => |question| {
                    const view = std.meta.activeTag(question);
                    const why: ?[]const u8 = if (box.request.call.task != null)
                        "a call of a task asks nothing"
                    else if (box.window == null)
                        "a call of no window has no window to ask in"
                    else if (box.stopping)
                        "a call that stops asks nothing"
                    else if (last == null)
                        "a call asks where it is handed how an effect ended"
                    else if (last.? == .ended and endsCall(last.?.ended.effect))
                        "its effect ended its call"
                    else if (last.? == .asked and last.?.asked == .cancelled)
                        "its question before was cancelled"
                    else if (rt.windowOfCall(box).?.stack.len == 0)
                        "no view is open in its window to ask over"
                    else
                        null;
                    if (why) |reason| {
                        const cause = print(a, "{t} asked with {t}: {s}", .{ box.request.call.op, view, reason });
                        return .{ .fail = .{ .name = .Internal, .cause = cause } };
                    }
                    // It is at its step with no effect handed out until its question ends.
                    const copy = typed.clone(a, question);
                    _ = box.step_arena.reset(.retain_capacity);
                    box.request.effect = null;
                    box.progress = null;
                    _ = box.progress_arena.reset(.retain_capacity);
                    const asking: Way.Asking = .{ .op = box.request.call.op, .view = view };
                    rt.probed(.{ .question = asking });
                    // Asked while its call is being cancelled, it is cancelled at once: no view opens.
                    if (box.cancelling) {
                        rt.probed(.{ .question_cancelled = asking });
                        box.cancelling = false;
                        const cause = print(a, "the call was cancelled before it asked with {t}", .{view});
                        return rt.advance(box, .{ .asked = .{ .cancelled = .{ .name = .Cancelled, .cause = cause } } });
                    }
                    box.ask_params = typed.clone(box.step_arena.allocator(), copy);
                    box.asking = view;
                    return .going;
                },
                .effect => |request_of| {
                    if (last) |handed| if (handed == .ended and endsCall(handed.ended.effect)) {
                        const before = handed.ended;
                        const cause = print(a, "{t} asked for {t} after {t}, which ends its call", .{
                            box.request.call.op,
                            std.meta.activeTag(request_of),
                            before.effect,
                        });
                        return .{ .fail = .{ .name = .Internal, .cause = cause } };
                    };
                    // The request may point into the effect that ended, which the step arena holds.
                    const copy = typed.clone(a, request_of);
                    _ = box.step_arena.reset(.retain_capacity);
                    box.request.effect = typed.clone(box.step_arena.allocator(), copy);
                    box.request.step += 1;
                    // Told to stop as it is handed out.
                    box.request.stopping = box.stopping;
                    box.turn = .begun;
                    box.progress = null;
                    _ = box.progress_arena.reset(.retain_capacity);
                    // Each step asks after every step before it, of its call and of every other.
                    Always.at(.steps_asked_in_order, box.asked < rt.next_asked);
                    box.asked = rt.next_asked;
                    rt.next_asked += 1;
                    Always.at(.steps_numbered_one_by_one, box.request.step == at + 1);
                    box.in_effect_turn = .none;
                    if (M.turnOf(std.meta.activeTag(copy))) |taken| {
                        // Behind an effect of its turn in flight, or a step that asked before it.
                        if (rt.effectTurnTaken(taken, box)) {
                            box.in_effect_turn = .waits;
                            rt.probed(.{ .turn_waited = taken });
                            return .going;
                        }
                        box.in_effect_turn = .holds;
                    }
                    must(rt.started.append(rt.gpa, box.request.call.id));
                    return .going;
                },
                .done => {
                    rt.probed(.{ .ended = box.request.call.op });
                    return .done;
                },
                .fail => |err| return .{ .fail = rt.checkError(box.request.call.op, err) },
            }
        }

        /// The first step of a call that was just made: it begins unless a
        /// writer of its subject holds the turn, and then waits (`going`).
        fn firstStep(rt: *Self, box: *Box) Went {
            // It was just made, under an id the runtime handed out.
            Always.at(.first_step_of_a_new_call, box.turn == .waiting and box.request.step == 0);
            Always.at(.call_id_handed_out, box.request.call.id != 0 and box.request.call.id < rt.next_id);
            if (rt.turnTaken(box)) return .going;
            return rt.advance(box, null);
        }

        /// Begins the calls that waited for one of their subject and may go
        /// on now, the oldest first. One that ends at its first step ends
        /// here: a blocking or detached one goes where its mode says, which
        /// is the event returned; a background one is the app core's.
        fn beginWaiting(rt: *Self) Broken!?Event {
            var event: ?Event = null;
            outer: while (true) {
                // Each call that goes on changes the calls held: the loop begins again after it.
                for (rt.held.items) |box| {
                    if (box.turn != .waiting) continue;
                    if (rt.turnTaken(box)) continue;
                    const went = rt.advance(box, null);
                    if (went == .going) continue :outer;
                    rt.unlist(box);
                    defer rt.freeBox(box);
                    if (box.request.call.id == rt.quit_call) {
                        event = try rt.decided(went);
                        if (over(event)) return event;
                        continue :outer;
                    }
                    try rt.endedTask(box, false);
                    // While the app decides to quit, a call that ends follows no target.
                    if (!box.request.background() and rt.status != .deciding) {
                        event = try rt.ended(box, went);
                        // The session is over: the calls that wait stay as they are.
                        if (over(event)) return event;
                    } else rt.unrouted(box.request.call.op, went);
                    continue :outer;
                }
                return event;
            }
        }

        /// Did `event` fail or finish the session?
        fn over(event: ?Event) bool {
            const ev = event orelse return false;
            return ev == .failed or ev == .finished;
        }

        /// Where the outcome of a blocking or detached call that ended goes:
        /// a failure to its error route, and success on with its `then`,
        /// which a detached call followed when it was made.
        fn ended(rt: *Self, box: *Box, went: Went) Broken!Event {
            const call = &box.request.call;
            // Only a blocking or detached call goes on from where it ended, and one that stops
            // goes nowhere. It is out of its slot by now.
            Always.at(.goes_on_from_a_slot_call, !box.request.background() and !box.stopping);
            const w = rt.windowOfCall(box);
            Always.at(.ended_call_out_of_its_slot, rt.slotOf(w).pending != box);
            switch (went) {
                .fail => |e| return rt.onError(w, call.op, e, null, call.action, call.payload, box.context),
                .done => {
                    if (call.mode == .detached) return rt.snapshot();
                    const then = box.then_override orelse opDef(call.op).then;
                    if (then == .reopen_with) return rt.reopenWith(w, box, then.reopen_with);
                    if (then == .open_with) return rt.openWith(w, box, then.open_with);
                    const id: ?u64 = if (w) |of| of.id else null;
                    const event = try rt.resolveTarget(
                        w,
                        then,
                        call.action,
                        call.payload,
                        box.context,
                        null,
                        null,
                        call.op,
                    );
                    return rt.wentOn(id, event);
                },
                .going => unreachable,
            }
        }

        /// The window `id` goes on where an `.openWith` that opened it left it to, once the event
        /// of a message in it is `event`: where its start shows a view, its slot is free and no
        /// close waits. Otherwise, and for no window, the event stays.
        fn wentOn(rt: *Self, id: ?u64, event: Event) Broken!Event {
            if (over(event)) return event;
            const w = rt.openWindow(id orelse return event) orelse return event;
            const goes = w.goes_on orelse return event;
            if (w.slot.pending != null or w.closing or w.stack.len == 0) return event;
            w.goes_on = null;
            var at = windowContext(w);
            typed.merge(&at, goes.context);
            return rt.resolveTarget(w, goes.target, goes.action, goes.payload, at, null, null, goes.op);
        }

        /// The call of `box`, made in `in` or in no window for null, is done and goes on to an
        /// `.openWith` of `o.kind`: the window with the params the app core's `reopens` reads
        /// from what the call found, or those a replay gives, comes to the front or opens, as
        /// `.open` opens one, and goes on at `o.target` there with the call's context over the
        /// window's params: at once where it was open and its slot is free, else once its start
        /// shows a view (`wentOn`). A window whose slot a call holds, or that is closing, follows
        /// no target. A recorder is told the params, as of a `.reopenWith`.
        fn openWith(rt: *Self, in: ?*Window, box: *const Box, o: m.Target.OpenAt) Broken!Event {
            const call = &box.request.call;
            Always.at(.reopening_call_blocks, call.mode == .blocking and box.turn != .draining);
            const params = if (rt.reopens_given.len != 0) given: {
                const first = rt.reopens_given[0];
                rt.reopens_given = rt.reopens_given[1..];
                break :given first;
            } else rt.app.vtable.reopens(rt.scratch.allocator(), rt.app.ptr, box);
            const kind = toEnum(M.WindowKind, o.kind);
            if (std.meta.activeTag(params) != kind)
                return rt.broken(print(rt.scratch.allocator(), "{t} opens a window of another kind", .{call.op}));
            if (rt.recorder != null) {
                must(rt.reopened.append(rt.gpa, typed.clone(rt.reopened_arena.allocator(), params)));
            }
            var of_window: M.Context = .{};
            typed.merge(&of_window, params);
            const opened = try rt.openKind(in, kind, of_window, true);
            const w = opened.w;
            if (opened.new) {
                // It goes on once its start shows a view: what the call held is copied, as the
                // call's arena goes with it.
                _ = w.goes_on_arena.reset(.free_all);
                const ga = w.goes_on_arena.allocator();
                w.goes_on = .{
                    .target = o.target.*,
                    .context = typed.clone(ga, box.context),
                    .action = call.action,
                    .payload = typed.clone(ga, call.payload),
                    .op = call.op,
                };
                const id = w.id;
                const started = try rt.beginWindow(w);
                return rt.wentOn(id, started);
            }
            if (w.slot.pending != null or w.closing) return rt.snapshot();
            var at = windowContext(w);
            typed.merge(&at, box.context);
            return rt.resolveTarget(w, o.target.*, call.action, call.payload, at, null, null, call.op);
        }

        /// Does a writer of `box`'s subject hold the turn, or wait for it from
        /// before `box`? A call without a subject waits for none, and one
        /// that only reads its subject neither waits nor holds the turn.
        fn turnTaken(rt: *Self, box: *const Box) bool {
            const subject = box.request.subject orelse return false;
            if (reads(&box.request)) return false;
            const id = box.request.call.id;
            for (rt.held.items) |h| {
                if (h.request.call.id == id or reads(&h.request)) continue;
                const before = h.turn != .waiting or h.request.call.id < id;
                if (before and sameSubject(subject, h.request.subject)) return true;
            }
            return false;
        }

        /// Does the call only read its subject?
        fn reads(r: *const Request) bool {
            return opDef(r.call.op).reads;
        }

        fn sameSubject(a: M.Subject, b: ?M.Subject) bool {
            return typed.eql(a, b orelse return false);
        }

        /// Are two calls of one operation of one subject? The calls of an
        /// operation without a subject are all of none.
        fn oneSubject(a: ?M.Subject, b: ?M.Subject) bool {
            const of_a = a orelse return b == null;
            return sameSubject(of_a, b);
        }

        /// Does another call's step hold `taken`, its effect in flight, or wait for it? Every
        /// step that waits asked before `box`'s, which asks now.
        fn effectTurnTaken(rt: *Self, taken: M.Turn, box: *const Box) bool {
            for (rt.held.items) |h| {
                if (h == box) continue;
                if (effectTurnOf(h) == taken) return true;
            }
            return false;
        }

        /// The effect of `box`'s step ended, or will never be handed: a turn it held is free,
        /// and the step that asked first among those that wait for it is handed its effect.
        fn release(rt: *Self, box: *Box) void {
            const held = box.in_effect_turn;
            // Only a call that asked for an effect holds a turn or waits for one.
            if (held != .none) Always.at(.turn_held_by_an_effect, box.turn != .waiting and box.request.effect != null);
            box.in_effect_turn = .none;
            if (held != .holds) return;
            const freed = M.turnOf(box.request.waitsFor().?).?;
            var next: ?*Box = null;
            for (rt.held.items) |waiter| {
                if (effectTurnOf(waiter) != freed) continue;
                // One effect of a turn is in flight at a time: the one that ended was it.
                Always.at(.one_effect_of_a_turn_in_flight, waiter.in_effect_turn == .waits);
                if (next == null or waiter.asked < next.?.asked) next = waiter;
            }
            const handed = next orelse return;
            // It waited at a step it asked for, and is another call than the one that held.
            Always.at(
                .turn_handed_to_another_waiter,
                handed != box and handed.turn == .begun and handed.in_effect_turn == .waits,
            );
            Always.at(.turn_handed_in_order, handed.request.step != 0 and handed.asked > box.asked);
            handed.in_effect_turn = .holds;
            must(rt.started.append(rt.gpa, handed.request.call.id));
            rt.changed();
        }

        /// Takes `box` out of the table and frees it: a background call that
        /// ended at its first step.
        fn drop(rt: *Self, box: *Box) void {
            rt.unlist(box);
            rt.freeBox(box);
        }

        /// Takes the call of `box` out of the table: it ended.
        fn unlist(rt: *Self, box: *Box) void {
            const id = box.request.call.id;
            box.cancelling = false;
            const slot = rt.slotOf(rt.windowOfCall(box));
            // It is in flight until now: in its slot, or among the calls of the background.
            Always.at(.call_in_flight, box.turn != .draining);
            if (slot.pending == box) {
                Always.at(.slot_call_not_of_the_background, !box.request.background());
                slot.pending = null;
            } else {
                Always.at(.call_of_the_background, box.request.background());
                const listed = rt.background.orderedRemove(id);
                Always.at(.background_call_listed, listed);
            }
            rt.unhold(box);
            rt.changed();
        }

        /// The slot of `in`, or the app's for null.
        fn slotOf(rt: *Self, in: ?*Window) *Slot {
            return if (in) |w| &w.slot else &rt.app_slot;
        }

        /// The call `onError` tells the app core of, with the request it
        /// made, if any.
        const Tell = struct { call: *const OpCall, made: ?*const Box = null };

        /// Follows the error route of `err` in `in`, or in no window for null,
        /// whose error it is, with its name and cause copied there, once: the
        /// operation's, then those of the kind of `in`, then the machine's, as
        /// `m.routeTaken` has it for the checks and the simulator too. The
        /// app core hears of it if `tell` is set: for `Busy`, which no hook of
        /// the call saw, and for the error `prepare` failed the call with,
        /// which a hook that only reads could not keep.
        fn onError(
            rt: *Self,
            in: ?*Window,
            op: M.Operation,
            err: OpError,
            tell: ?Tell,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
        ) Broken!Event {
            // An error in a window ends where an `.openWith` that opened it was to go on.
            if (in) |w| w.goes_on = null;
            const slot = rt.slotOf(in);
            slot.setError(.{ .op = op, .name = err.name, .cause = err.cause, .data = err.data }, false);
            if (tell) |t| {
                rt.app.vtable.applyError(rt.app.ptr, t.call, t.made, err);
                rt.changed();
            }
            const id = indexOf(err.name);
            const kept: OpError = .{ .name = err.name, .cause = slot.err.?.cause, .data = err.data };
            const kind: ?M.WindowKind = if (in) |w| w.kind() else null;
            const kind_index: ?usize = if (kind) |k| indexOf(k) else null;
            // The route the checks and the simulator say a call takes.
            const taken = m.routeTaken(&tables, indexOf(op), kind_index, id) orelse return rt.fail(
                .no_error_route,
                print(rt.scratch.allocator(), "{t}: {t} has no error route ({s})", .{ op, err.name, err.cause }),
            );
            rt.probed(switch (taken.of) {
                .operation => .{ .op_error = .{ .op = op, .route = taken.place, .@"error" = kept } },
                .kind => .{ .kind_error = .{ .op = op, .kind = kind.?, .route = taken.place, .@"error" = kept } },
                .machine => .{ .machine_error = .{ .op = op, .route = taken.place, .@"error" = kept } },
            });
            const next = m.routeOf(&tables, indexOf(op), kind_index, taken);
            slot.err_quiet = next.quiet;
            rt.routing += 1;
            defer rt.routing -= 1;
            const outer = rt.routed;
            defer rt.routed = outer;
            rt.routed = .{ .op = op, .name = err.name, .cause = kept.cause, .data = err.data };
            return rt.resolveTarget(in, next.target, action, payload, context, null, null, op);
        }

        /// Goes to `first` in `in`, or in no window for null, and on from
        /// there, until a view is shown, a window opens or closes or the
        /// machine waits. `first_then` and `first_form` are for the first
        /// operation on the way: the `then` that replaces its own, and the
        /// form the action submitted. `via` is the operation whose `then` or
        /// error route `first` is, if any. A case or the `otherwise` of a
        /// route adds its constants to `context` for what follows it.
        fn resolveTarget(
            rt: *Self,
            in: ?*Window,
            first: m.Target,
            action: ?M.Action,
            payload: M.Payload,
            context_in: M.Context,
            first_then: ?m.Target,
            first_form: ?M.Form,
            via_in: ?M.Operation,
        ) Broken!Event {
            const a = rt.scratch.allocator();
            var context = context_in;
            var target = first;
            var then_override = first_then;
            var form = first_form;
            var via = via_in;
            // The count is the message's, not this call's: an error route can lead back here.
            while (rt.steps < max_steps) {
                rt.steps += 1;
                switch (target) {
                    .replace => |inner| {
                        const w = in orelse return rt.broken("a `replace` with no window");
                        if (w.top()) |f| if (viewDef(f.view).kind != .main) rt.pop(w);
                        target = inner.*;
                        continue;
                    },
                    .quit => return rt.quit(in),
                    .stay, .back, .home => {
                        // `.stay` with no window shows the windows again.
                        const w = in orelse if (target == .stay) return rt.snapshot() else return rt.broken(
                            print(a, "'{t}' with no window", .{target}),
                        );
                        if (w.stack.len == 0)
                            return rt.fail(.no_view, print(a, "'{t}' with no view open", .{target}));
                        if (target == .back and w.stack.len > 1) rt.pop(w);
                        while (target == .home and w.stack.len > 1) rt.pop(w);
                        return rt.snapshot();
                    },
                    .view => |v| {
                        const w = in orelse return rt.broken(print(a, "{t} with no window", .{toEnum(M.View, v)}));
                        try rt.show(w, toEnum(M.View, v), context);
                        return rt.snapshot();
                    },
                    // The view is shown as `.view` shows it, then the machine goes on at the target
                    // in the same window and message, with the same context, the view on top.
                    .over => |o| {
                        const w = in orelse return rt.broken(
                            print(a, "an .over of {t} with no window", .{toEnum(M.View, o.view)}),
                        );
                        try rt.show(w, toEnum(M.View, o.view), context);
                        target = o.target.*;
                        continue;
                    },
                    .open => |k| {
                        const opened = try rt.openKind(in, toEnum(M.WindowKind, k), context, true);
                        if (opened.new) return rt.beginWindow(opened.w);
                        return rt.snapshot();
                    },
                    .open_at => |o| {
                        const opened = try rt.openKind(in, toEnum(M.WindowKind, o.kind), context, true);
                        const w = opened.w;
                        if (opened.new) {
                            const started = try rt.beginWindow(w);
                            if (started != .shown or rt.openWindow(w.id) == null) return started;
                        }
                        // Where a call holds the window's slot, it shows what it waits for; where
                        // a close waits for its calls, it takes no view and no call more.
                        if (w.slot.pending != null or w.closing) return rt.snapshot();
                        var at = windowContext(w);
                        typed.merge(&at, context);
                        return rt.resolveTarget(w, o.target.*, action, payload, at, then_override, form, via);
                    },
                    .open_each => |k| {
                        const kind = toEnum(M.WindowKind, k);
                        const each = rt.app.vtable.opens(a, rt.app.ptr, kind);
                        for (each, 0..) |params, i| {
                            var of_window: M.Context = .{};
                            typed.merge(&of_window, params);
                            // An error of no window is shown in the last, which comes to the front last.
                            const opened = try rt.openKind(in, kind, of_window, i == each.len - 1);
                            if (!opened.new) continue;
                            const started = try rt.beginWindow(opened.w);
                            if (started != .shown) return started;
                        }
                        return rt.snapshot();
                    },
                    .reopen => |k| {
                        const w = in orelse return rt.broken("a `.reopen` with no window");
                        const kind = toEnum(M.WindowKind, k);
                        const params = typed.pickCase(M.Window, kind, context) orelse return rt.broken(
                            print(a, "the window {t} is reopened without a param it requires", .{kind}),
                        );
                        return rt.reopen(w, params, context, via, action, payload);
                    },
                    // A blocking call that is done goes on to them with what it found (`reopenWith`,
                    // `openWith`).
                    .reopen_with => return rt.broken("a `.reopenWith` that no call that is done reached"),
                    .open_with => return rt.broken("an `.openWith` that no call that is done reached"),
                    .cancel_of => |x| {
                        const id: ?u64 = if (in) |w| w.id else null;
                        if (try rt.cancelCalls(id, toEnum(M.Operation, x.operation))) |ev| return ev;
                        // A call that ended so closed its window, or ended the session.
                        if (id) |w| if (rt.openWindow(w) == null or rt.openWindow(w).?.closing) return rt.snapshot();
                        target = x.target.*;
                        continue;
                    },
                    .close => {
                        const w = in orelse return rt.broken("a `.close` with no window");
                        return rt.close(w);
                    },
                    .route => |r| {
                        const route = routeDef(r);
                        const cx: RouteCx = .{
                            .state = rt.liveState(),
                            .view = if (in) |w| if (w.top()) |f| f.view else null else null,
                            .context = context,
                            .payload = payload,
                            .@"error" = rt.slotOf(in).errorInfo(),
                            .answers = .{ .rt = rt, .w = in },
                            .window = if (in) |w| .{ .rt = rt, .w = w } else null,
                        };
                        const which = toEnum(M.Route, r);
                        const taken: ?usize = for (0..route.cases.len) |i| {
                            if (M.conditions.routeCase(which, i, cx)) break i;
                        } else null;
                        if (taken) |i| {
                            rt.probed(.{ .case = .{ .route = which, .case = @intCast(i) } });
                            target = route.cases[i];
                        } else {
                            rt.probed(.{ .otherwise = which });
                            target = route.otherwise;
                        }
                        // The way taken adds its constants to the context, for where it leads.
                        typed.merge(&context, M.routeConstants(which, taken));
                        continue;
                    },
                    .operation => |o| {
                        const op = toEnum(M.Operation, o);
                        // What follows an operation shows no error routed before it.
                        rt.routed = null;
                        if (try rt.runOperation(in, op, action, payload, context, then_override, form)) |event|
                            return event;
                        target = then_override orelse opDef(op).then;
                        then_override = null;
                        form = null;
                        via = op;
                    },
                }
            }
            return rt.fail(.loop, print(a, "more than {d} steps without showing a view", .{max_steps}));
        }

        /// The window of `kind` with the params `context` holds, from `from`,
        /// or from no window for null: brought to the front where it is
        /// open, opened where not, `new`, to begin at its kind's `start`. An
        /// error of a call made in no window goes with it, where `carry`, to
        /// be shown there.
        fn openKind(rt: *Self, from: ?*Window, kind: M.WindowKind, context: M.Context, carry: bool) Broken!Opened {
            const params = typed.pickCase(M.Window, kind, context) orelse return rt.broken(
                print(rt.scratch.allocator(), "the window {t} is opened without a param it requires", .{kind}),
            );
            var out: Opened = undefined;
            if (rt.windowWith(params)) |w| {
                out = .{ .w = w, .new = false };
            } else {
                const w = must(rt.gpa.create(Window));
                w.* = .{
                    .id = rt.next_window,
                    .window = undefined,
                    .params_arena = .init(rt.gpa),
                    .slot = .init(rt.gpa),
                    .form_arena = .init(rt.gpa),
                    .state_arena = .init(rt.gpa),
                    .answered_arena = .init(rt.gpa),
                    .goes_on_arena = .init(rt.gpa),
                };
                w.window = typed.clone(w.params_arena.allocator(), params);
                // Its id is never 0, and greater than that of every window opened before it:
                // no id is given twice.
                Always.at(.window_id_never_zero, w.id >= main_window);
                if (rt.opened.items.len != 0)
                    Always.at(.window_id_given_once, rt.opened.items[rt.opened.items.len - 1].id < w.id);
                rt.next_window += 1;
                must(rt.opened.append(rt.gpa, w));
                rt.app.vtable.onOpenWindow(rt.app.ptr, w.ref());
                rt.probed(.{ .window_opened = kind });
                rt.changed();
                out = .{ .w = w, .new = true };
            }
            rt.toFront(out.w);
            if (from == null and carry) if (rt.app_slot.err) |err| {
                out.w.slot.setError(err, rt.app_slot.err_quiet);
                rt.app_slot.clearError();
            };
            return out;
        }

        /// A window `openKind` opened, `new`, or brought to the front.
        const Opened = struct { w: *Window, new: bool };

        /// Where a window an `.openWith` opened goes on once its start shows a view: the target,
        /// with the context, the action and the payload of the call that found the window, and
        /// its operation.
        const GoesOn = struct {
            target: m.Target,
            context: M.Context,
            action: ?M.Action,
            payload: M.Payload,
            op: M.Operation,
        };

        /// The open window with the kind and the params of `params`, if any.
        fn windowWith(rt: *const Self, params: M.Window) ?*Window {
            for (rt.opened.items) |w| if (typed.eql(w.window, params)) return w;
            return null;
        }

        fn toFront(rt: *Self, w: *Window) void {
            // No window came to the front after the last that was counted.
            Always.at(.fronts_counted, w.front <= rt.fronts);
            rt.fronts += 1;
            w.front = rt.fronts;
        }

        /// Begins `w`, which just opened or took new params, at its kind's
        /// `start`, with its params as the context and nothing else.
        fn beginWindow(rt: *Self, w: *Window) Broken!Event {
            // It just opened or took new params: it shows no view and waits for no call.
            Always.at(.new_window_is_empty, w.stack.len == 0 and w.slot.pending == null);
            Always.at(.window_id_handed_out, w.id >= main_window and w.id < rt.next_window);
            const start_of = tables.windows[indexOf(w.kind())].start;
            // A kind's `start` shows no error routed before it.
            const routed = rt.routed;
            defer rt.routed = routed;
            rt.routed = null;
            return rt.resolveTarget(w, start_of, null, .none, windowContext(w), null, null, null);
        }

        /// The window of the call of `box`, which is done and goes on to a `.reopenWith` of
        /// `kind`, takes the params the app core's `reopens` reads from what the call found, or
        /// those a replay gives (`reopens_given`), as `reopen` does. A recorder is told them.
        fn reopenWith(rt: *Self, in: ?*Window, box: *const Box, kind: m.Index) Broken!Event {
            const call = &box.request.call;
            // The call is a blocking one that is done, and out of its slot.
            Always.at(.reopening_call_blocks, call.mode == .blocking and box.turn != .draining);
            const w = in orelse return rt.broken("a `.reopenWith` with no window");
            Always.at(.reopening_call_out_of_its_slot, w.slot.pending != box and box.window == w.id);
            const params = if (rt.reopens_given.len != 0) given: {
                const first = rt.reopens_given[0];
                rt.reopens_given = rt.reopens_given[1..];
                break :given first;
            } else rt.app.vtable.reopens(rt.scratch.allocator(), rt.app.ptr, box);
            if (std.meta.activeTag(params) != toEnum(M.WindowKind, kind))
                return rt.broken(print(rt.scratch.allocator(), "{t} reopens its window as another kind", .{call.op}));
            if (rt.recorder != null) {
                must(rt.reopened.append(rt.gpa, typed.clone(rt.reopened_arena.allocator(), params)));
            }
            return rt.reopen(w, params, box.context, call.op, call.action, call.payload);
        }

        /// `w` takes `params`, keeping its id: its views close, the app core
        /// hears of a close and an open, its runs of sources are turned off,
        /// and it begins at the kind's `start`. Where another window has those
        /// params, that one comes to the front and `w` stays as it is. Where a
        /// call holds the slot of `w`, the operation `via` it was reached from
        /// fails with `Busy`; met while an error is routed, the routing ends
        /// there instead, and `w` stays as it is with the error that was being
        /// routed. `context` is the action's, which the error route reads.
        fn reopen(
            rt: *Self,
            w: *Window,
            params: M.Window,
            context: M.Context,
            via: ?M.Operation,
            action: ?M.Action,
            payload: M.Payload,
        ) Broken!Event {
            const a = rt.scratch.allocator();
            const kind = std.meta.activeTag(params);
            if (rt.windowWith(params)) |other| if (other != w) {
                rt.toFront(other);
                return rt.snapshot();
            };
            if (w.slot.pending) |p| {
                if (rt.routing != 0) return rt.snapshot();
                const op = via orelse return rt.broken("a `.reopen` while the slot is taken, from no operation");
                const cause = print(a, "waiting for {t}", .{p.request.call.op});
                const busy_now: OpError = .{ .name = .Busy, .cause = cause };
                return rt.onError(w, op, busy_now, null, action, payload, context);
            }
            while (w.stack.len != 0) rt.pop(w);
            // It begins anew: what an `.openWith` left it to go on at goes with what it showed.
            w.goes_on = null;
            rt.app.vtable.onCloseWindow(rt.app.ptr, w.ref());
            rt.switchRuns(.{ .window = w.id }, &.{});
            // The old params stay until the next message: the context may point into them.
            const old = w.params_arena;
            w.params_arena = .init(rt.gpa);
            w.window = typed.clone(w.params_arena.allocator(), params);
            must(rt.retired.append(rt.gpa, old));
            w.slot.clearError();
            rt.app.vtable.onOpenWindow(rt.app.ptr, w.ref());
            rt.probed(.{ .window_reopened = kind });
            rt.toFront(w);
            rt.changed();
            return rt.beginWindow(w);
        }

        /// Runs an operation in `in`, or in no window for null. Returns the
        /// event to stop at, or null to continue with its `then`. A request it
        /// makes is noted in `started`.
        fn runOperation(
            rt: *Self,
            in: ?*Window,
            op: M.Operation,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
            then_override: ?m.Target,
            form: ?M.Form,
        ) Broken!?Event {
            const a = rt.scratch.allocator();
            const mode = opDef(op).mode;
            // The checker makes sure every way to an operation supplies its params.
            const box = rt.newCall(in, op, mode, context) orelse
                return rt.broken(print(a, "{t} is called without a param it requires", .{op}));
            var keep = false;
            defer if (!keep) rt.freeBox(box);
            const ba = box.arena.allocator();
            const call = &box.request.call;
            // The one copy of the payload: the request `prepare` builds may point into it.
            call.action = action;
            call.payload = typed.clone(ba, payload);
            call.form = form;
            const slot = rt.slotOf(in);
            // The slot is taken: the call is not prepared, and fails with `Busy`.
            if (mode != .concurrent) if (slot.pending) |p| {
                const cause = print(a, "waiting for {t}", .{p.request.call.op});
                const busy_now: OpError = .{ .name = .Busy, .cause = cause };
                return try rt.onError(in, op, busy_now, .{ .call = call }, action, payload, context);
            };
            switch (rt.prepareCall(ba, call)) {
                .fail => |raised| {
                    const err = rt.checkError(op, raised);
                    return try rt.onError(in, op, err, .{ .call = call }, action, payload, context);
                },
                .request => |request_of| {
                    rt.fillRequest(box, request_of);
                    // The call is made: what it stops and starts is done once the target is resolved.
                    rt.besideOf(if (in) |w| w.id else null, opDef(op).stops, opDef(op).starts);
                    if (mode == .concurrent) {
                        // The calls that waited for the subject of one replaced begin first, as
                        // they were made before this one; where one of them ends, what it leads
                        // to is done, and this call goes on, unless it failed or finished the
                        // session.
                        if (rt.replaceCalls(op, call.id, box.request.subject)) {
                            const begun = try rt.beginWaiting();
                            if (over(begun)) return begun;
                        }
                        rt.holdInBackground(box);
                    } else {
                        // A slot holds one call: it was free before the call was prepared.
                        Always.at(.slot_holds_one_call, slot.pending == null);
                        box.then_override = then_override;
                        slot.pending = box;
                        rt.hold(box);
                    }
                    keep = true;
                    rt.changed();
                    switch (rt.firstStep(box)) {
                        // The machine waits for a blocking call; any other continues at once.
                        .going => return if (mode == .blocking) try rt.snapshot() else null,
                        // Ended at its first step, it goes on as one that needed no IO, in every mode.
                        .done => {
                            // A `.reopenWith` reads what the call found, while it is there.
                            const then = then_override orelse opDef(op).then;
                            if (mode == .blocking and (then == .reopen_with or then == .open_with)) {
                                rt.unlist(box);
                                defer rt.freeBox(box);
                                if (then == .open_with) return try rt.openWith(in, box, then.open_with);
                                return try rt.reopenWith(in, box, then.reopen_with);
                            }
                            rt.drop(box);
                            return null;
                        },
                        .fail => |err| {
                            rt.unlist(box);
                            defer rt.freeBox(box);
                            return try rt.onError(in, op, err, null, action, payload, context);
                        },
                    }
                },
            }
        }

        /// The latest call of a concurrent operation wins over the calls of
        /// its subject: each older one of `op` and of `subject` but a task's
        /// ends with `Superseded` and takes no further step. Of an operation
        /// without a subject, every call is of none, so each older one does.
        /// One with an effect in flight is kept until that effect ends:
        /// a writer holds the turn of its subject until then, and the effect
        /// the turn it takes. One whose step waits for that turn ends at once,
        /// and with it its hold on its subject: true if one did.
        fn replaceCalls(rt: *Self, op: M.Operation, newer: u64, subject: ?M.Subject) bool {
            const a = rt.scratch.allocator();
            var freed_subject = false;
            var i: usize = 0;
            while (i < rt.background.count()) {
                const old = rt.background.values()[i];
                const of_it = old.request.call.op == op and oneSubject(subject, old.request.subject);
                if (!of_it or old.request.call.task != null) {
                    i += 1;
                    continue;
                }
                // It is in flight, and was made before the call that replaces it.
                Always.at(.replaced_call_is_older, old.request.call.id < newer and old.turn != .draining);
                Always.at(.replaced_call_of_the_background, old.request.background());
                rt.background.orderedRemoveAt(i);
                old.cancelling = false;
                const cause = print(a, "call {d} replaced it", .{newer});
                const superseded: OpError = .{ .name = .Superseded, .cause = cause };
                rt.app.vtable.applyError(rt.app.ptr, &old.request.call, old, superseded);
                // A step that waits for the turn of its effect has none in flight: it ends here.
                if (old.turn == .begun and old.in_effect_turn != .waits) {
                    Always.at(
                        .replaced_call_has_an_effect_in_flight,
                        old.request.effect != null and old.request.step != 0,
                    );
                    old.turn = .draining;
                    must(rt.draining.put(rt.gpa, old.request.call.id, old));
                } else {
                    freed_subject = freed_subject or old.turn == .begun;
                    const of_window = old.window;
                    rt.unhold(old);
                    rt.freeBox(old);
                    // The last call of a window whose close waited may have ended here.
                    if (of_window) |id| rt.closeIfDone(id);
                }
            }
            return freed_subject;
        }

        // ---- views ----

        /// Opens `view` in `w` with the params it declares, taken from `context`.
        fn show(rt: *Self, w: *Window, view: M.View, context: M.Context) Broken!void {
            // The checker makes sure every way to a view supplies its params.
            const params = typed.pickCase(M.ViewParams, view, context) orelse return rt.broken(
                print(rt.scratch.allocator(), "{t} is opened without a param it requires", .{view}),
            );
            return rt.place(w, view, params);
        }

        /// Opens the view a call asked with over its window, on top of whatever is shown, as its
        /// kind opens, with the params `step` gave: once, after the step that asked. While the
        /// app decides to quit, only the question of the call a quit runs first opens; another
        /// opens once the quit is withdrawn, and ends with the quit where it goes on.
        fn showAsked(rt: *Self, box: *Box) Broken!void {
            const of_quit = box.request.call.id == rt.quit_call;
            if (rt.status == .deciding and !of_quit) return;
            const params = box.ask_params orelse return;
            box.ask_params = null;
            const w = rt.windowOfCall(box).?;
            // A call asks from the slot of its window, or as the call a quit runs first, over a view.
            Always.at(.call_asks_from_its_slot_over_a_view, (w.slot.pending == box or of_quit) and w.stack.len != 0);
            const view = std.meta.activeTag(params);
            Always.at(.asks_with_its_view, box.asking.? == view);
            try rt.place(w, view, params);
            Always.at(.asking_view_on_top, w.top().?.view == view);
        }

        /// Opens `view` in `w` with `params`, as its kind opens, holding the error whose route is
        /// followed, if any. A dialog on top that is shown again stays, and takes that error.
        fn place(rt: *Self, w: *Window, view: M.View, params: M.ViewParams) Broken!void {
            const kind = viewDef(view).kind;
            switch (kind) {
                .main => while (w.stack.len != 0) rt.pop(w),
                .dialog => {
                    while (w.top()) |f| {
                        if (viewDef(f.view).kind.rank() == 0) break;
                        rt.pop(w);
                    }
                    if (w.top()) |f| if (f.view == view) {
                        const fb = w.stack.held[w.stack.len - 1];
                        if (rt.routed) |e| fb.frame.@"error" = typed.clone(fb.arena.allocator(), e);
                        return;
                    };
                },
                .foldout, .popover, .menu => while (w.top()) |f| {
                    if (viewDef(f.view).kind.rank() < kind.rank()) break;
                    rt.pop(w);
                },
            }
            // The stacks a window can hold are listed against the bound (stacks.zig).
            if (w.stack.len == M.max_depth) return rt.broken(rt.tooDeep(w, view));
            rt.push(w, view, params);
        }

        /// The cause of a machine that fails as `view` would be one view more than the stack
        /// of `w` holds: the bound, and the stack it would be, by its views' names.
        fn tooDeep(rt: *Self, w: *const Window, view: M.View) []const u8 {
            const a = rt.scratch.allocator();
            var stack: []const u8 = "";
            for (w.stack.views()) |f| stack = print(a, "{s}{t}, ", .{ stack, f.frame.view });
            return print(
                a,
                "a window's stack holds {d} views at most (max_depth), and {t} would be one more: {s}{t}",
                .{ M.max_depth, view, stack, view },
            );
        }

        fn push(rt: *Self, w: *Window, view: M.View, params: M.ViewParams) void {
            const kind = viewDef(view).kind;
            // The stack has room, and what is under the view is what its kind opens over: a
            // main view opens on none, a dialog over a main view or a dialog, and a transient
            // view over one of a lower rank.
            Always.at(.stack_within_depth, w.stack.len < M.max_depth);
            if (w.top()) |under| {
                const rank = viewDef(under.view).kind.rank();
                Always.at(.main_view_opens_on_none, kind != .main);
                Always.at(.view_opens_over_a_lower_rank, if (kind == .dialog) rank == 0 else rank < kind.rank());
            }
            const fb = must(rt.gpa.create(FrameBox));
            fb.arena = .init(rt.gpa);
            fb.frame = .{
                .view = view,
                .params = typed.clone(fb.arena.allocator(), params),
                .@"error" = if (rt.routed) |e| typed.clone(fb.arena.allocator(), e) else null,
            };
            w.stack.held[w.stack.len] = fb;
            w.stack.len += 1;
            w.revision += 1;
            rt.app.vtable.onOpen(rt.app.ptr, w.ref(), fb.frame);
            rt.changed();
        }

        /// Closes the top view of `w`. Its params stay until the next message
        /// begins: the context of the action that closed it may point into them.
        fn pop(rt: *Self, w: *Window) void {
            Always.at(.popped_view_was_open, w.stack.len != 0);
            rt.takeOut(w, w.stack.len - 1);
        }

        /// Closes the view at `index` of the stack of `w`: the views over it are over the view
        /// under it. Its params stay until the next message begins, as `pop` keeps them.
        fn takeOut(rt: *Self, w: *Window, index: usize) void {
            Always.at(.taken_out_view_was_open, index < w.stack.len and w.stack.len <= M.max_depth);
            const fb = w.stack.held[index];
            const held = &w.stack.held;
            std.mem.copyForwards(*FrameBox, held[index .. w.stack.len - 1], held[index + 1 .. w.stack.len]);
            w.stack.len -= 1;
            must(rt.closed.append(rt.gpa, fb));
            w.revision += 1;
            rt.app.vtable.onClose(rt.app.ptr, w.ref(), fb.frame);
            rt.changed();
        }

        /// Opens `view` with `params` at `index` of the stack of `w`, in the place of the view
        /// `takeOut` took from there: the views over that place stay over it.
        fn putIn(rt: *Self, w: *Window, index: usize, view: M.View, params: M.ViewParams) void {
            // It takes the place of one view, and stands where a view of its kind stood.
            Always.at(.put_in_within_depth, index <= w.stack.len and w.stack.len < M.max_depth);
            Always.at(.put_in_where_its_kind_stood, (index == 0) == (viewDef(view).kind == .main));
            const fb = must(rt.gpa.create(FrameBox));
            fb.arena = .init(rt.gpa);
            fb.frame = .{ .view = view, .params = typed.clone(fb.arena.allocator(), params) };
            const held = &w.stack.held;
            std.mem.copyBackwards(*FrameBox, held[index + 1 .. w.stack.len + 1], held[index..w.stack.len]);
            held[index] = fb;
            w.stack.len += 1;
            w.revision += 1;
            rt.app.vtable.onOpen(rt.app.ptr, w.ref(), fb.frame);
            rt.changed();
        }

        /// A view with `requires` is shown only while it holds; otherwise the machine leaves it
        /// where it is, as its `otherwise` says (`leave`). Every view of `w` is checked, from the
        /// top down, and again from the top after each change, but not while `w` waits for a
        /// blocking call or a close waits. While a blocking call asks, `w` waits for the person,
        /// and its views are checked under the question.
        fn leaveViewsThatLostTheirGround(rt: *Self, w: *Window) Broken!void {
            // A view a `requires` leads to holds no error routed before it.
            const routed = rt.routed;
            defer rt.routed = routed;
            rt.routed = null;
            for (0..max_steps) |_| {
                if (w.slot.blocks() or w.closing) return;
                try rt.leave(w, rt.groundLost(w) orelse return);
            }
            return rt.broken(print(
                rt.scratch.allocator(),
                "more than {d} views in a row whose `requires` does not hold",
                .{max_steps},
            ));
        }

        /// The place in the stack of `w` of the view nearest the top whose `requires` does not
        /// hold, if any.
        fn groundLost(rt: *Self, w: *Window) ?usize {
            var index = w.stack.len;
            while (index > 0) {
                index -= 1;
                const frame = w.stack.held[index].frame;
                if (viewDef(frame.view).requires == null) continue;
                if (!M.conditions.requires(frame.view, rt.viewCx(w, index, rt.liveState()))) return index;
            }
            return null;
        }

        /// Leaves the view at `index` of `w`, whose `requires` does not hold, as its `otherwise`
        /// says, the views over it staying: `.back` takes it out; `.home` takes it out with every
        /// view between it and the main view; a view it names of its own kind takes its place; a
        /// main view takes the place of the main view where a main view names it, and of the
        /// whole stack where another view does; a view of another kind opens as its kind opens
        /// over the views under it once it is out. A view a call asks with on top stays there.
        fn leave(rt: *Self, w: *Window, index: usize) Broken!void {
            const left = w.stack.held[index].frame.view;
            const otherwise = viewDef(left).requires.?;
            // The checks allow `.back` and `.home` only of a view other than a main view.
            if (otherwise != .view and index == 0) return rt.broken(print(
                rt.scratch.allocator(),
                "the `requires` of {t} does not hold and no view is below it",
                .{left},
            ));
            switch (otherwise) {
                .back => rt.takeOut(w, index),
                .home => {
                    var at = index;
                    while (at > 0) : (at -= 1) rt.takeOut(w, at);
                },
                .view => |v| {
                    const view = toEnum(M.View, v);
                    const kind = viewDef(view).kind;
                    if (kind == viewDef(left).kind) {
                        // The checks allow a view without required params alone.
                        const params = typed.pickCase(M.ViewParams, view, windowContext(w)) orelse return rt.broken(
                            print(rt.scratch.allocator(), "{t} is opened without a param it requires", .{view}),
                        );
                        rt.takeOut(w, index);
                        return rt.putIn(w, index, view, params);
                    }
                    // What opens over the views under it opens under a question on top.
                    const question: ?*FrameBox = if (index + 1 < w.stack.len and asksWith(w.top().?.view)) q: {
                        w.stack.len -= 1;
                        break :q w.stack.held[w.stack.len];
                    } else null;
                    defer if (question) |q| {
                        Always.at(.stack_within_depth, w.stack.len < M.max_depth);
                        w.stack.held[w.stack.len] = q;
                        w.stack.len += 1;
                    };
                    if (kind != .main) rt.takeOut(w, index);
                    try rt.show(w, view, windowContext(w));
                },
                else => unreachable, // the checks allow only back, home or a view
            }
        }

        /// The first dialog the model opens (`opens`) of the kind of `w` whose condition holds
        /// there opens over whatever `w` shows, as a dialog opens, with the window's params:
        /// where a view is open, no close waits, the slot holds no blocking call, no question
        /// is on top and no view the model opens is open. Did one open?
        fn openWhatTheModelSays(rt: *Self, w: *Window) Broken!bool {
            if (comptime M.machine.opened.len == 0) return false;
            const on_top = w.top() orelse return false;
            if (w.closing or w.slot.waiting() != null or asksWith(on_top.view)) return false;
            for (w.stack.views()) |fb| if (m.openedOf(&M.machine, @backingInt(fb.frame.view)) != null) return false;
            // A view the model opens holds no error routed before it.
            const routed = rt.routed;
            defer rt.routed = routed;
            rt.routed = null;
            const kind = indexOf(w.kind());
            for (M.machine.opened) |o| {
                if (std.mem.indexOfScalar(m.Index, o.kinds, kind) == null) continue;
                const view = toEnum(M.View, o.view);
                if (!M.conditions.opens(view, rt.stateCx(w))) continue;
                try rt.show(w, view, windowContext(w));
                return true;
            }
            return false;
        }

        /// Is `view` one an operation asks with?
        fn asksWith(view: M.View) bool {
            for (M.machine.operations) |op| {
                if (std.mem.indexOfScalar(m.Index, op.asks, @backingInt(view)) != null) return true;
            }
            return false;
        }

        fn makeShown(rt: *Self) Broken!*const Shown {
            // While the app decides to quit, and while quitting, the views stay as they are. A
            // dialog the model opens opens once the views that lost their ground are left, and
            // its condition is checked as any `requires` once it is open.
            if (!rt.quits()) for (rt.opened.items) |w| {
                try rt.leaveViewsThatLostTheirGround(w);
                if (try rt.openWhatTheModelSays(w)) try rt.leaveViewsThatLostTheirGround(w);
            };
            _ = rt.shown_arena.reset(.retain_capacity);
            return rt.picture(rt.shown_arena.allocator());
        }

        /// The picture as the runtime holds it now, in `a`: what a shown event made now would show,
        /// but that a view whose `requires` no longer holds stays, and no dialog the model opens
        /// opens. It changes nothing the runtime shows, and asks the app core's reading hooks
        /// alone: it may be read between messages, and where the runtime tells its recorder what
        /// a message led to. Right after a message the runtime refused, it is the last picture
        /// a shown event showed, value for value, but the count of a refused edit in its form.
        pub fn picture(rt: *Self, a: Allocator) *const Shown {
            const in_flight = rt.running(a);
            const windows_shown = must(a.alloc(OpenWindow, rt.opened.items.len));
            for (windows_shown, rt.opened.items) |*out, w| {
                const ref = w.ref();
                // Every open view shows what the model says now: its view model is built with each
                // event, and what it offers.
                const stack = must(a.alloc(OpenView, w.stack.len));
                const offers = rt.offersOf(w, a, true);
                for (stack, w.stack.views(), offers, 0..) |*open, fb, offered, i| open.* = .{
                    .view = fb.frame.view,
                    .kind = viewDef(fb.frame.view).kind,
                    .params = fb.frame.params,
                    .view_model = rt.app.vtable.viewModel(a, rt.app.ptr, ref, fb.frame, in_flight),
                    .actions = offered.actions,
                    .withheld = offered.withheld,
                    .form = if (rt.formAt(w, fb.frame)) |f| typed.clone(a, f.*) else null,
                    .covered = coveredAt(w, i),
                };
                out.* = .{
                    .id = w.id,
                    .kind = w.kind(),
                    .params = w.window,
                    .stack = stack,
                    .@"error" = w.slot.shown(),
                    .actions = rt.takenIn(w, offers, a),
                    .revision = w.revision,
                    .closing = w.closing,
                    .front = w.front,
                };
            }
            // The model of the app's error is built where the event carries the error.
            var app_error_model: ?M.AppErrorModel = null;
            if (comptime M.AppErrorModel != void) if (rt.appError()) |e| {
                app_error_model = rt.app.vtable.appErrorModel(a, rt.app.ptr, M.appError(e));
            };
            const shown = must(a.create(Shown));
            shown.* = .{
                .windows = windows_shown,
                .app_actions = rt.offerApp(a),
                .@"error" = rt.app_slot.shown(),
                .app_error_model = app_error_model,
                .running = rt.entriesOf(a, in_flight),
                .quit = rt.quitPhase(),
                .withdrawn = rt.withdrawn,
            };
            return shown;
        }

        /// Is a quit on its way: the app decides, or the quit waits?
        fn quits(rt: *const Self) bool {
            return rt.status == .deciding or rt.status == .quitting;
        }

        /// The event of the windows as they are, unless the machine failed
        /// or the session finished. A window with no view open and no blocking
        /// call of its own fails the machine with `no_view`, but while a quit
        /// is on its way or a close of it waits for its calls.
        fn snapshot(rt: *Self) Broken!Event {
            switch (rt.status) {
                .failed => return .{ .failed = rt.failed },
                .finished => return .finished,
                .new, .running, .deciding, .quitting => {},
            }
            if (!rt.quits()) for (rt.opened.items) |w| {
                // A closing window waits for its calls, and closes when the last ends.
                if (w.stack.len != 0 or w.slot.waiting() != null or w.closing) continue;
                return rt.fail(.no_view, print(
                    rt.scratch.allocator(),
                    "no view is open in the window {d} of {t}",
                    .{ w.id, w.kind() },
                ));
            };
            return .{ .shown = try rt.makeShown() };
        }

        // ---- availability ----

        /// The actions an open view offers, and those withheld for a reason of their condition,
        /// each with its words.
        const Offer = struct { actions: []const M.Action, withheld: []const Withheld };

        /// What each open view of `w` offers now, in `a`, the bottom one first (`offerAt`).
        fn offersOf(rt: *Self, w: *Window, a: Allocator, with_withheld: bool) []const Offer {
            const out = must(a.alloc(Offer, w.stack.len));
            for (out, 0..) |*o, i| o.* = rt.offerAt(w, i, a, with_withheld);
            return out;
        }

        /// What a send to `w` takes now, in `a`, from what its open views offer, `offers`: what
        /// its top view offers, then what each view under it that only transient views cover
        /// offers where the top view doesn't take the action, nearest the top first, each once
        /// (`takerUnder`); with no view open, the action that closes and the app's, and while a
        /// close waits the action that quits alone, where its condition holds.
        fn takenIn(rt: *Self, w: *Window, offers: []const Offer, a: Allocator) []const M.Action {
            var actions: std.ArrayList(M.Action) = .empty;
            if (w.stack.len == 0) {
                if (rt.status != .running) return &.{};
                const live = rt.liveState();
                if (w.closing) {
                    if (comptime M.quit_action) |action| if (quitIn(w, action)) |info| {
                        if (rt.refusalAt(w, null, info, live) == null) must(actions.append(a, action));
                    };
                    return actions.items;
                }
                for (closer_accepted) |*info| must(actions.append(a, toEnum(M.Action, info.def.action)));
                for (tables.app) |*info| if (rt.appRefusal(info, live) == null) {
                    must(actions.append(a, toEnum(M.Action, info.def.action)));
                };
                return actions.items;
            }
            const top_index = w.stack.len - 1;
            must(actions.appendSlice(a, offers[top_index].actions));
            const on_top = w.stack.held[top_index].frame.view;
            var i = top_index;
            while (i > 0 and viewDef(w.stack.held[i].frame.view).kind.rank() != 0) {
                i -= 1;
                for (offers[i].actions) |action| {
                    if (findAction(on_top, action) != null) continue;
                    if (std.mem.indexOfScalar(M.Action, actions.items, action) != null) continue;
                    must(actions.append(a, action));
                }
            }
            return actions.items;
        }

        /// The place in the stack of `w` of the view that takes `action`, which its top view
        /// doesn't take: the view nearest the top under it that only transient views cover and
        /// that offers it, or whose form alone refuses it; else the nearest such view that takes
        /// it, which refuses it; null where none takes it.
        fn takerUnder(rt: *Self, w: *Window, action: M.Action) ?usize {
            const live = rt.liveState();
            var nearest: ?usize = null;
            var i = w.stack.len - 1;
            while (i > 0 and viewDef(w.stack.held[i].frame.view).kind.rank() != 0) {
                i -= 1;
                const info = findAction(w.stack.held[i].frame.view, action) orelse continue;
                const refused = rt.refusalAt(w, i, info, live) orelse return i;
                if (refused == .form) return i;
                nearest = nearest orelse i;
            }
            return nearest;
        }

        /// What covers the view at `index` of the stack of `w`.
        fn coveredAt(w: *const Window, index: usize) Covered {
            if (index + 1 == w.stack.len) return .none;
            for (w.stack.views()[index + 1 ..]) |fb| {
                if (viewDef(fb.frame.view).kind == .dialog) return .dialog;
            }
            return .transient;
        }

        /// What the view at `index` of the stack of `w` offers now, in `a`: its actions, global
        /// and the app's among them, each as `refusalAt` says, and those withheld for a reason
        /// of their condition only `with_withheld`, since each asks the app core for its words.
        /// While the app decides to quit, the view the call a quit runs first asks with on top
        /// offers its own actions but the one that quits and the one that closes, and no other
        /// view offers any; while a close waits, none does: the window takes the action that
        /// quits alone (`takenIn`).
        fn offerAt(rt: *Self, w: *Window, index: usize, a: Allocator, with_withheld: bool) Offer {
            var actions: std.ArrayList(M.Action) = .empty;
            const frame = w.stack.held[index].frame;
            const on_top = index + 1 == w.stack.len;
            if (rt.status == .deciding) {
                if (!on_top or !rt.quitAsksIn(w)) return .{ .actions = &.{}, .withheld = &.{} };
                const live = rt.liveState();
                for (viewDef(frame.view).accepts) |*info| {
                    if (info.app or quitsOrCloses(info) or info.def.on_edit != null) continue;
                    if (rt.refusalAt(w, index, info, live) != null) continue;
                    must(actions.append(a, toEnum(M.Action, info.def.action)));
                }
                return .{ .actions = actions.items, .withheld = &.{} };
            }
            if (rt.status != .running) return .{ .actions = &.{}, .withheld = &.{} };
            const live = rt.liveState();
            if (w.closing) {
                if (!on_top) return .{ .actions = &.{}, .withheld = &.{} };
                if (comptime M.quit_action) |action| if (quitIn(w, action)) |info| {
                    if (rt.refusalAt(w, index, info, live) == null) must(actions.append(a, action));
                };
                return .{ .actions = actions.items, .withheld = &.{} };
            }
            var held: std.ArrayList(Withheld) = .empty;
            for (viewDef(frame.view).accepts) |*info| {
                // The shell never sends an action an edit sends: it is neither offered nor withheld.
                if (info.def.on_edit != null) continue;
                const action = toEnum(M.Action, info.def.action);
                const refused = rt.refusalAt(w, index, info, live) orelse {
                    must(actions.append(a, action));
                    continue;
                };
                if (comptime !M.has_reasons) continue;
                if (!with_withheld) continue;
                const reason = switch (refused) {
                    .not_available => |why| why orelse continue,
                    .busy, .form => continue,
                };
                const why = rt.app.vtable.whyNot(a, rt.app.ptr, w.ref(), reason, action);
                must(held.append(a, .{ .action = action, .reason = reason, .why = why }));
            }
            return .{ .actions = actions.items, .withheld = held.items };
        }

        /// The app's actions offered with no window now, in `a`.
        fn offerApp(rt: *Self, a: Allocator) []const M.Action {
            if (rt.status != .running) return &.{};
            const live = rt.liveState();
            var actions: std.ArrayList(M.Action) = .empty;
            for (tables.app) |*info| if (rt.appRefusal(info, live) == null) {
                must(actions.append(a, toEnum(M.Action, info.def.action)));
            };
            return actions.items;
        }

        /// Why the app's action `info` can't run now, or null if it can: the
        /// app's slot keeps it out, it cancels the calls of an operation and
        /// none made in no window is there to cancel (`hasCallToCancel`), or its `when`
        /// doesn't hold, with the reason of a condition that names its
        /// reasons. The reason is null for one kept out.
        fn appRefusal(rt: *Self, info: *const m.Accepted, live: *const State) ?(?M.Reason) {
            if (rt.app_slot.busy(info)) return @as(?M.Reason, null);
            if (info.def.do.cancels()) |op| if (!rt.hasCallToCancel(null, toEnum(M.Operation, op)))
                return @as(?M.Reason, null);
            const cx = .{
                .state = live,
                .given = GivenCx{ .rt = rt, .w = null },
                .answers = Answers{ .rt = rt, .w = null },
            };
            return switch (M.conditions.appVerdict(info.place, cx)) {
                .yes => null,
                .no => |why| why,
            };
        }

        fn findAction(view: M.View, action: M.Action) ?*const m.Accepted {
            for (viewDef(view).accepts) |*info| if (info.def.action == indexOf(action)) return info;
            return null;
        }

        /// The detail of a `busy` rejection by `slot`, in the scratch arena.
        fn waitingFor(rt: *Self, slot: *const Slot) []const u8 {
            return print(rt.scratch.allocator(), "waiting for {t}", .{slot.pending.?.request.call.op});
        }

        /// Why an action `w` takes, of its view at `index` of its stack or, for a null `index`,
        /// the one that closes with no view open, can't run now, or null if it can. An app action
        /// is the app's to refuse. A call that keeps it out comes first, then, for one that
        /// cancels the calls of an operation, that the window has none to cancel, as not
        /// available with no reason, then its `when`, read with the view's own params, error and
        /// what it is given, then its form.
        fn refusalAt(
            rt: *Self,
            w: *Window,
            index: ?usize,
            info: *const m.Accepted,
            live: *const State,
        ) ?Refusal(M.Reason) {
            if (info.app) {
                if (rt.app_slot.busy(info)) return .busy;
                const why = rt.appRefusal(info, live) orelse return null;
                return .{ .not_available = why };
            }
            if (w.slot.busy(info) and !rt.quitAsksIn(w)) return .busy;
            // An action that cancels the calls of an operation has them to cancel, or is kept out.
            if (info.def.do.cancels()) |op| if (!rt.hasCallToCancel(w.id, toEnum(M.Operation, op)))
                return .{ .not_available = null };
            // With no view open, the action that closes is taken whatever its `when`.
            const at = index orelse return null;
            switch (M.conditions.verdict(.of(info), info.place, rt.viewCx(w, at, live))) {
                .yes => {},
                .no => |why| return .{ .not_available = why },
            }
            if (info.def.valid_form) {
                // The checks allow `valid_form` only in a view with a form.
                const form = rt.formAt(w, w.stack.held[at].frame).?;
                if (!form.valid) return .form;
            }
            return null;
        }

        /// A submit sent in `view`, the top view of `w`, whose form is not
        /// valid: the form refuses it. Nothing runs, and the current error
        /// stays; the refusal counts in the form's `refused`, the app core's
        /// `onRefused` hears of it, and the top view is shown again with what
        /// the app core made of it.
        fn refuseSubmit(rt: *Self, w: *Window, view: M.View) Broken!Event {
            const form = M.formOf(view).?;
            w.refused[indexOf(form)] += 1;
            rt.app.vtable.onRefused(rt.app.ptr, w.ref(), form);
            rt.changed();
            return rt.snapshot();
        }

        /// The form of the open view of `frame` in `w` as the app core's `validate` says it
        /// now, or null if the view has none. Asked once per form, and again after `changed`.
        /// Valid until then.
        fn formAt(rt: *Self, w: *Window, frame: Frame) ?*const Form {
            if (comptime form_names.len == 0) return null;
            const index = viewDef(frame.view).form orelse return null;
            const form = toEnum(M.Form, index);
            if (!w.forms_stand) {
                w.forms = .empty;
                _ = w.form_arena.reset(.retain_capacity);
                w.forms_stand = true;
            }
            for (w.forms.items) |held| if (held.form() == form) {
                held.edits = w.edits[index];
                held.refused = w.refused[index];
                return held;
            };
            const a = w.form_arena.allocator();
            const checked = rt.app.vtable.validate(a, rt.app.ptr, w.ref(), form);
            const valid = switch (checked) {
                inline else => |c| c.valid(),
            };
            const held = must(a.create(Form));
            held.* = .{ .valid = valid, .edits = w.edits[index], .refused = w.refused[index], .checked = checked };
            must(w.forms.append(a, held));
            return held;
        }

        /// The rejection of a message sent for an older view stack of `w`.
        fn stale(rt: *Self, w: *const Window, message: Message, revision: ?u64) ?Event {
            const r = revision orelse return null;
            if (r == w.revision) return null;
            return reject(message, .stale, print(
                rt.scratch.allocator(),
                "sent for revision {d}, now at {d}",
                .{ r, w.revision },
            ));
        }

        /// The detail of an action rejected as not available, in `a`: the
        /// condition and the reason it is withheld for, if it has one.
        fn withheldFor(a: Allocator, reason: ?M.Reason) []const u8 {
            const r = reason orelse return "not available in the current state";
            switch (r) {
                inline else => |why, condition| return print(a, "withheld: the condition {t} gives {t}", .{
                    condition,
                    why,
                }),
            }
        }

        fn reject(message: Message, reason: RejectedReason, detail: []const u8) Event {
            return .{ .rejected = .{ .message = message, .reason = reason, .detail = detail } };
        }

        fn unknown(message: Message) Event {
            return reject(message, .unknown_request, "no such request");
        }

        /// The rejection of a message about the effect at `step` of the
        /// call `request_id` where the call is not at that step: `stale` for
        /// a step it has left, `unknown_request` for one it has not reached.
        /// Null for a call at that step, and for one the runtime no longer
        /// holds, which ended: what comes for it is late.
        fn wrongStep(rt: *Self, message: Message, request_id: u64, step: u32) ?Event {
            const box = rt.heldBox(request_id) orelse return null;
            const at = box.request.step;
            if (step != 0 and step < at) return reject(message, .stale, print(
                rt.scratch.allocator(),
                "the call has left step {d}: it waits at step {d}",
                .{ step, at },
            ));
            if (step == 0 or step > at) return reject(message, .unknown_request, print(
                rt.scratch.allocator(),
                "the call has not reached step {d}: it is at step {d}",
                .{ step, at },
            ));
            if (box.in_effect_turn == .waits) return reject(message, .unknown_request, print(
                rt.scratch.allocator(),
                "the effect of step {d} waits for its turn: it was not handed out",
                .{step},
            ));
            // The effect of the step it is at ended with a question: the call has left it.
            if (box.asking) |view| return reject(message, .stale, print(
                rt.scratch.allocator(),
                "the effect of step {d} ended, and the call asks with {t}",
                .{ step, view },
            ));
            return null;
        }

        // ---- helpers ----

        fn fail(rt: *Self, reason: Self.Failed.Reason, cause: []const u8) Event {
            rt.failed = .{ .reason = reason, .cause = must(rt.arena.allocator().dupe(u8, cause)) };
            rt.status = .failed;
            return .{ .failed = rt.failed };
        }

        fn broken(rt: *Self, cause: []const u8) Broken {
            rt.broken_cause = cause;
            return error.Broken;
        }

        /// The live state: built by the app core when it is first read, and
        /// again after `changed`. Valid until then.
        fn liveState(rt: *Self) *const State {
            if (rt.live == null) {
                _ = rt.live_arena.reset(.retain_capacity);
                const a = rt.live_arena.allocator();
                rt.live = rt.app.vtable.state(a, rt.app.ptr, rt.running(a));
            }
            return &rt.live.?;
        }

        /// What the `when` of a task or a source reads in `w`, at its top view, or in no window
        /// for null.
        fn stateCx(rt: *Self, in: ?*Window) StateCx {
            const w = in orelse return .{ .state = rt.liveState(), .view = null, .window = null };
            const view = if (w.top()) |f| f.view else null;
            return .{ .state = rt.liveState(), .view = view, .window = .{ .rt = rt, .w = w } };
        }

        /// What a `when` and a `requires` of the view at `index` of the stack of `w` read, with
        /// the live state `live`: its own params and error, and what the app core gives its
        /// actions.
        fn viewCx(rt: *Self, w: *Window, index: usize, live: *const State) ViewCx {
            const frame = w.stack.held[index].frame;
            return .{
                .state = live,
                .view = frame.view,
                .params = frame.params,
                .@"error" = frame.errorInfo(),
                .answers = .{ .rt = rt, .w = w },
                .window = .{ .rt = rt, .w = w },
                .given = .{ .rt = rt, .w = w, .at = index },
            };
        }

        /// The live state of `w`: built by the app core when a condition first
        /// reads it, and again after `changed`. Valid until then.
        fn windowStateOf(rt: *Self, w: *Window) *const M.WindowState {
            if (w.state == null) {
                _ = w.state_arena.reset(.retain_capacity);
                const a = w.state_arena.allocator();
                w.state = rt.app.vtable.windowState(a, rt.app.ptr, w.ref(), rt.running(a));
            }
            return &w.state.?;
        }

        /// A hook that can change the model was called, or the requests in
        /// flight changed: the live state is no longer the one held, nor are
        /// those of the windows, the forms, the answers of the projections or what
        /// the actions are given.
        fn changed(rt: *Self) void {
            rt.live = null;
            rt.app_answered = .empty;
            rt.app_given = .empty;
            _ = rt.app_answered_arena.reset(.retain_capacity);
            for (rt.opened.items) |w| {
                w.forms_stand = false;
                w.state = null;
                w.answered = .empty;
                w.given = .empty;
                _ = w.answered_arena.reset(.retain_capacity);
            }
        }

        /// The request `prepare` makes of `call`. The model stays as it was.
        fn prepareCall(rt: *Self, a: Allocator, call: *const OpCall) Made {
            return rt.app.vtable.prepare(a, rt.app.ptr, call);
        }

        /// The error `Internal` if a driver resolved an effect with the result of another.
        fn resultError(rt: *Self, effect: M.Effect, result: M.Result) ?OpError {
            const of = std.meta.activeTag(result);
            if (of == effect) return null;
            const cause = print(rt.scratch.allocator(), "{t} result is that of {t}", .{ effect, of });
            return .{ .name = .Internal, .cause = cause };
        }

        /// The error a driver resolved an effect with, checked: `Internal` for
        /// one no effect ends with (`M.reportable`), which only the runtime
        /// or the app core raises.
        fn reportedError(rt: *Self, effect: M.Effect, err: OpError) OpError {
            if (M.reportable(err.name)) return rt.checkError(effect, err);
            const a = rt.scratch.allocator();
            const cause = print(a, "{t} ended with {t}, which only the core raises", .{ effect, err.name });
            return .{ .name = .Internal, .cause = cause };
        }

        /// `err` of `of`, an operation or an effect, or the error `Internal`
        /// if it doesn't carry the data the machine declares for its name.
        fn checkError(rt: *Self, of: anytype, err: OpError) OpError {
            const a = rt.scratch.allocator();
            if (err.data) |data| {
                const data_of = @tagName(std.meta.activeTag(data));
                if (std.mem.eql(u8, data_of, @tagName(err.name))) return err;
                const cause = print(a, "{t} {t}: its data is that of {s}", .{ of, err.name, data_of });
                return .{ .name = .Internal, .cause = cause };
            }
            if (M.dataError(err.name) == null) return err;
            return .{ .name = .Internal, .cause = print(a, "{t} {t}: it has no data", .{ of, err.name }) };
        }

        /// The call with this id that the runtime holds, but for one a newer
        /// call replaced.
        fn find(rt: *const Self, request_id: u64) ?*const Request {
            return if (rt.findBox(request_id)) |box| &box.request else null;
        }

        fn findBox(rt: *const Self, request_id: u64) ?*Box {
            const box = rt.heldBox(request_id) orelse return null;
            return if (box.turn == .draining) null else box;
        }

        /// Did the runtime make a call with this id?
        fn handedOut(rt: *const Self, request_id: u64) bool {
            return request_id > 0 and request_id < rt.next_id;
        }

        /// The entries of the event for `in_flight`, which `running` made:
        /// the `doing` hook is asked once for each call.
        fn entriesOf(rt: *Self, a: Allocator, in_flight: []const Running) []const Entry {
            var out: std.ArrayList(Entry) = .empty;
            const doing = rt.app.vtable.doing;
            for (rt.slotted(a)) |p| must(out.append(a, .of(in_flight[out.items.len], doing(a, rt.app.ptr, p))));
            for (rt.background.values()) |b|
                must(out.append(a, .of(in_flight[out.items.len], doing(a, rt.app.ptr, b))));
            Always.at(.doing_of_each_call_in_flight, out.items.len == in_flight.len);
            return out.items;
        }

        fn runningOf(rt: *const Self, box: *const Box) Running {
            const r = &box.request;
            return .{
                .id = r.call.id,
                .op = r.call.op,
                .mode = r.call.mode,
                .window = box.window,
                .task = r.call.task,
                // While quitting, or a close of its window waits, every executor of it is told to
                // stop, and nothing is left to cancel; while the app decides to quit, nothing but
                // the call a quit runs first.
                .cancellable = r.cancellable and rt.status != .quitting and !rt.closingCall(box) and
                    (rt.status != .deciding or r.call.id == rt.quit_call),
                .cancelling = box.cancelling,
                .subject = r.subject,
                // A step that waits for the turn of its effect has none handed out.
                .effect = if (box.in_effect_turn == .waits) null else r.waitsFor(),
                .progress = box.progress,
                .asking = box.asking,
                .made = box,
            };
        }

        /// The window the call of `box` was made in, null for no window. A
        /// window's calls end before it closes.
        fn windowOfCall(rt: *const Self, box: *const Box) ?*Window {
            const id = box.window orelse return null;
            return rt.openWindow(id).?;
        }

        /// Is the call of `box` one of a window a close waits for?
        fn closingCall(rt: *const Self, box: *const Box) bool {
            const w = rt.windowOfCall(box) orelse return false;
            return w.closing;
        }

        /// Is the call `request_id` one of a window a close waits for? Its
        /// executor is told to stop, as at a quit.
        pub fn isClosing(rt: *const Self, request_id: u64) bool {
            const box = rt.heldBox(request_id) orelse return false;
            return rt.closingCall(box);
        }

        fn newBox(rt: *Self) *Box {
            if (comptime !has_operations) unreachable;
            const box = must(rt.gpa.create(Box));
            box.* = .{
                .arena = .init(rt.gpa),
                .request = undefined,
                .step_arena = .init(rt.gpa),
                .progress_arena = .init(rt.gpa),
            };
            return box;
        }

        /// A box for a call of `op` in `mode`, made in `in` or in no window for null, under the
        /// next id, which it takes, so that no other call has it, whether this one is made or
        /// fails before (`Busy`, or in `prepare`): with the views of `in` as they are now, and
        /// the one copy of `context`, which the params of the call point into. Null, with
        /// nothing made and no id taken, where `context` holds no params of `op`. Its action,
        /// payload, task and form are none: the caller sets those its call has.
        fn newCall(rt: *Self, in: ?*Window, op: M.Operation, mode: m.Mode, context: M.Context) ?*Box {
            const box = rt.newBox();
            const ba = box.arena.allocator();
            box.context = typed.clone(ba, context);
            const params = typed.pickCase(M.OpParams, op, box.context) orelse {
                rt.freeBox(box);
                return null;
            };
            box.window = if (in) |w| w.id else null;
            box.request.call = .{
                .op = op,
                .action = null,
                .payload = .none,
                .params = params,
                .view = if (in) |w| if (w.top()) |f| f.view else null else null,
                .stack = if (in) |w| w.stackViews(ba) else &.{},
                .mode = mode,
                .id = rt.next_id,
                .window = if (in) |w| typed.clone(ba, w.ref()) else null,
            };
            // An id is never 0 and never given twice.
            Always.at(.call_id_never_zero, rt.next_id != 0);
            rt.next_id += 1;
            return box;
        }

        /// Lists the call of `box`, which was just made, among the calls of the background.
        fn holdInBackground(rt: *Self, box: *Box) void {
            const id = box.request.call.id;
            // Its id is its own: no call the runtime holds has it.
            Always.at(.call_id_given_once, !rt.background.contains(id) and !rt.draining.contains(id));
            must(rt.background.put(rt.gpa, id, box));
            rt.hold(box);
        }

        /// Completes the call of `box`, whose `call` is set, with the
        /// request `prepare` made: it is made, and waits for its first step.
        fn fillRequest(rt: *Self, box: *Box, request_of: M.OpRequest) void {
            const call = &box.request.call;
            const def = opDef(call.op);
            // The call has the id `newCall` gave it, and the request is that of its operation.
            // It has not begun, and keeps nothing yet.
            Always.at(.made_call_has_its_id, call.id < rt.next_id and call.id != 0);
            Always.at(.request_of_its_operation, std.meta.activeTag(request_of) == call.op);
            Always.at(.made_call_not_begun, box.turn == .waiting and box.kept == null and !box.stopping);
            box.request.request = request_of;
            box.request.cancellable = def.cancellable;
            box.request.effect = null;
            box.request.step = 0;
            // The subject is copied into the call's arena, as its payload and params are: the
            // runtime compares it with those of the other calls for as long as the call runs, and
            // what the hook returned may point into the model.
            box.request.subject = if (def.subject) blk: {
                const ba = box.arena.allocator();
                break :blk typed.clone(ba, rt.app.vtable.subject(ba, rt.app.ptr, call, request_of));
            } else null;
            makeKept(box);
            box.prepared = true;
            rt.probed(.{ .made = &box.request });
        }

        fn freeBox(rt: *Self, box: *Box) void {
            if (comptime !has_operations) unreachable;
            if (box.prepared) rt.probed(.{ .released = &box.request });
            box.arena.deinit();
            box.step_arena.deinit();
            box.progress_arena.deinit();
            rt.gpa.destroy(box);
        }

        fn freeFrame(rt: *Self, fb: *FrameBox) void {
            fb.arena.deinit();
            rt.gpa.destroy(fb);
        }

        /// Frees what `w` holds: its views, the call in its slot and its arenas.
        fn freeWindow(rt: *Self, w: *Window) void {
            for (w.stack.views()) |f| rt.freeFrame(f);
            if (w.slot.pending) |b| rt.freeBox(b);
            w.slot.err_arena.deinit();
            w.form_arena.deinit();
            w.params_arena.deinit();
            w.state_arena.deinit();
            w.answered_arena.deinit();
            w.goes_on_arena.deinit();
            rt.gpa.destroy(w);
        }

        // ---- the tables ----
        // A machine without routes, operations or tasks has empty tables,
        // which are never indexed.

        fn viewDef(view: M.View) *const m.View {
            return &tables.views[indexOf(view)];
        }

        fn routeDef(route: m.Index) *const m.Route {
            if (comptime tables.routes.len == 0) unreachable;
            return &tables.routes[route];
        }

        fn opDef(op: M.Operation) *const m.Operation {
            if (comptime tables.operations.len == 0) unreachable;
            return &tables.operations[indexOf(op)];
        }

        fn taskDef(task: M.Task) *const m.Task {
            if (comptime tables.tasks.len == 0) unreachable;
            return &tables.tasks[indexOf(task)];
        }

        fn endsCall(effect: M.Effect) bool {
            if (comptime tables.effects.len == 0) unreachable;
            return tables.effects[indexOf(effect)].ends_call;
        }

        fn runsOf(comptime source: M.Source) m.Runs {
            return tables.sources[indexOf(source)].runs;
        }
    };
}

/// Whether the tagged union `U` has no case, and so no value.
fn noCase(comptime U: type) bool {
    return @typeInfo(U).@"union".field_names.len == 0;
}
