//! The runtime: `Runtime(M)` runs the compiled machine `M` (compile.zig)
//! against a project's `App`, on the Zig types of that machine
//! (ui-machine-format.md, section 10). It is pure: it never does IO, and is
//! driven with `start`, `send` (or `sendAny`), `edit`, `resolve`, `progress`,
//! `cancel`, `notify`, `refresh`, `startTask`, and `post`, `postTask` and
//! `endRun` of a run of a source. Each returns the event a shell sees,
//! `rejected` for a message it refuses; the effects it asked for come out of
//! `takeStarted`, and the runs of the sources it turned on and off out of
//! `takeSources`, which the driver calls after every message. A driver that
//! counts where the machine goes, as the simulator does, sets `probe`, which
//! is told each case of a route and each error route taken, each call that
//! ended without an error, each run turned on and off, and each start of a
//! task taken while it ran and each call of one run once more. A driver that
//! records a session sets `recorder`, which is told each message the runtime
//! receives, with its data, and what it led to (`message_log.zig` writes them
//! and replays them).
//!
//! After each message the runtime turns the runs of the sources on and off:
//! while a view is open, a source whose condition holds is on once per
//! request the app core's `sources` gives, once without a type of request,
//! each request a run with an id of its own. A message of a source names its
//! run, and one of a run that is off, or of a kind or a task its source
//! doesn't name, is refused.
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
const typed = @import("typed.zig");
const check = @import("check.zig");
const must = @import("must.zig").must;

/// A message that takes more steps than this through routes, operations and
/// error routes without showing a view fails the machine.
pub const max_steps = 1000;

/// The machine is broken: a bug, not a user error. Every later message returns it again.
pub const Failed = struct {
    reason: Reason,
    cause: []const u8,

    pub const Reason = enum(u32) {
        /// The app core and the machine disagree: a view that may not be
        /// shown has no view below it, or a param is missing.
        internal = 0,
        /// A target that needs an open view was reached with none open.
        no_view = 1,
        /// More than `max_steps` steps without showing a view.
        loop = 2,
        /// An operation failed with an error that has no error route.
        no_error_route = 3,
    };
};

/// `Failed` by a name that `Runtime(M).Failed` doesn't hide.
const MachineFailed = Failed;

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
    /// that of the request's operation.
    wrong_payload = 6,
    /// No open view has the form of the edit.
    no_form = 7,
    /// A request id the runtime never handed out, or a step its call has
    /// not reached.
    unknown_request = 8,
    /// The operation of the request can't be cancelled.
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

        /// The live state the conditions read.
        pub const State = M.State;

        /// The error that led to a view.
        pub const ErrorInfo = M.ErrorInfo;

        /// A failed operation or effect (`M.OpError`). `name` selects the
        /// error route, e.g. `Sync.Conflict`.
        pub const OpError = M.OpError;

        /// An open view and the params it holds.
        pub const Frame = struct {
            view: M.View,
            params: M.ViewParams,
        };

        /// The context of an operation: which one, the user action behind it,
        /// and where it happened. For a background task `action` is null and
        /// `task` names the task. `form` is the form the action submitted:
        /// that of the view it was sent in, for an action that needs a valid
        /// form; only the first operation the action runs has it. `id` is
        /// the id of the call, which each of its effects is resolved under.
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
        /// A function that `step` and another hook of a call both use takes
        /// a `Call(op)`, and `step` hands it `call.read()`.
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
                request: ?M.OpRequestOf(op),
                subject: ?M.Subject,
                step: ?M.StepOf(op),
                effect: ?M.Effect,
                kept: ?*const M.KeptOf(op),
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
        /// the empty request every such call has.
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
                request: M.OpRequestOf(op),
                subject: ?M.Subject,
                step: ?M.StepOf(op),
                effect: ?M.Effect,
                kept: *M.KeptOf(op),
                keep: Allocator,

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

        /// What the `step` hook answered, on the runtime's unions.
        pub const Asked = union(enum) {
            effect: M.Request,
            done,
            fail: OpError,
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
            task: ?M.Task,
            cancellable: bool,
            cancelling: bool,
            subject: ?M.Subject,
            effect: ?M.Effect,
            progress: ?M.Progress,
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
        /// event. `params` are the runtime's, not a copy.
        pub const OpenView = struct {
            view: M.View,
            kind: m.Kind,
            params: M.ViewParams,
            view_model: M.ViewModel,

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

        /// A view opened or closed, was shown again, or the data of an open
        /// view changed. `stack` is the open views, the bottom one first and
        /// the top one last, never empty: render each from its entry, and
        /// enable exactly `actions`, those of the top view and the global
        /// ones. `withheld` are the actions of the top view not offered for a
        /// reason of their condition, each with its words; no action is in
        /// both. An action whose condition names no reasons or can't hold in
        /// the view, one a call keeps out and a submit whose form is not
        /// valid are in neither. `running` lists the calls in flight, each
        /// with its progress and what it is doing, the same for every view;
        /// `blocking` finds the one the machine waits for. `revision` changes
        /// whenever the view stack changes; the shell passes it back with
        /// `send`, `edit` and `slice`. `error` is the runtime's, not a copy.
        /// `form` is the form of the top view, if it has one. `quitting`
        /// says that a quit waits for the calls of `running` to end: no
        /// action is offered, and none of them can be cancelled.
        pub const Shown = struct {
            stack: []const OpenView,
            @"error": ?ErrorInfo,
            form: ?Form,
            actions: []const M.Action,
            withheld: []const Withheld,
            running: []const Entry,
            revision: u64,
            quitting: bool,

            /// The top view: the last entry of `stack`, which takes the input.
            pub fn top(shown: *const Shown) *const OpenView {
                return &shown.stack[shown.stack.len - 1];
            }

            /// The entry of `view`, wherever it is in the stack: the one
            /// nearest the top if it is open more than once.
            pub fn find(shown: *const Shown, view: M.View) ?*const OpenView {
                var i = shown.stack.len;
                while (i > 0) {
                    i -= 1;
                    if (shown.stack[i].view == view) return &shown.stack[i];
                }
                return null;
            }

            /// The view model of `view`, wherever it is in the stack, as
            /// `find` finds its entry.
            pub fn modelOf(shown: *const Shown, comptime view: M.View) ?M.ViewModelOf(view) {
                return (shown.find(view) orelse return null).modelOf(view);
            }

            /// The params of `view`, wherever it is in the stack, as `find`
            /// finds its entry.
            pub fn paramsOf(shown: *const Shown, comptime view: M.View) ?M.ViewParamsOf(view) {
                return (shown.find(view) orelse return null).paramsOf(view);
            }

            /// The blocking call the machine waits for, if any: the entry
            /// of `running` whose mode is blocking.
            pub fn blocking(shown: *const Shown) ?*const Entry {
                for (shown.running) |*r| if (r.mode == .blocking) return r;
                return null;
            }
        };

        /// A message was refused and nothing ran. `detail` says more about
        /// the reason, for logs; it is not for comparing.
        pub const Rejected = struct {
            message: Message,
            reason: RejectedReason,
            detail: []const u8 = "",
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
            /// The machine waits for a blocking call and no view is open
            /// yet, as it can at `start`. There is nothing to show.
            waiting,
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
                prepare: *const fn (Allocator, *const anyopaque, *const OpCall) Made,
                subject: *const fn (Allocator, *const anyopaque, *const OpCall, M.OpRequest) M.Subject,
                step: *const fn (Allocator, *anyopaque, *Box, ?Ending) Asked,
                applyError: *const fn (*anyopaque, *const OpCall, ?*const Box, OpError) void,
                onProgress: *const fn (*anyopaque, *const Box, M.Progress) void,
                viewModel: *const fn (Allocator, *const anyopaque, Frame, []const Running) M.ViewModel,
                doing: *const fn (Allocator, *const anyopaque, *const Box) []const u8,
                whyNot: *const fn (Allocator, *const anyopaque, M.Reason, M.Action) []const u8,
                slice: *const fn (Allocator, *const anyopaque, Frame, M.List, usize, usize) ?[]const M.Item,
                edit: *const fn (*anyopaque, M.Fields) void,
                onRefused: *const fn (*anyopaque, M.Form) void,
                validate: *const fn (Allocator, *const anyopaque, M.Form) CheckedForm,
                onOpen: *const fn (*anyopaque, Frame) void,
                onClose: *const fn (*anyopaque, Frame) void,
                onExternal: *const fn (*anyopaque, M.Notification) void,
                sources: *const fn (Allocator, *const anyopaque, M.Source) []const M.SourceRequest,
                onSourceEnded: *const fn (*anyopaque, M.SourceRequest, ?OpError) void,
                project: *const fn (Allocator, *const anyopaque, M.Argument, []const Running) M.Answer,
            };

            /// Wraps a pointer to an implementation. Each hook that is about
            /// an operation, a view, a list, a form or a notification kind
            /// takes it as a `comptime` parameter and is called with the
            /// types of that one: `M.OpParamsOf(op)` and `M.KeptOf(op)` in
            /// `Call(op)` and `StepCall(op)`,
            /// `M.OpRequestOf(op)` in `Prepared(op)`, `M.Last(op)` and
            /// `M.Next(op)`, built from the effects `op` lists,
            /// `M.StepProgress(op)`, `M.ViewParamsOf(view)`, `M.ViewModelOf(view)`,
            /// `M.ItemOf(list)`, `M.FieldsOf(form)` and `M.NotificationOf(kind)`,
            /// each `void` for one without a type. `running` are the calls
            /// in flight, as data with the latest progress of each; what each is doing is the
            /// event's. The reading hooks, `state`, `prepare`, `viewModel`, `validate`, `doing`,
            /// `whyNot`, `slice`, `subject`, `sources` and `project`, are called on a `*const` implementation
            /// and take `*const T`
            /// or `T`: `of` refuses one that takes a pointer it can write through. What one
            /// allocates comes from its arena. The other hooks take `*T` and change the model.
            /// The implementation declares:
            /// - `state(arena, running) State`: the live state the conditions read.
            /// - `prepare(arena, comptime op, call: Call(op)) Prepared(op)`: the request of a
            ///   call, made once from the model, or the error that fails it at once. It changes
            ///   nothing: what a call changes when it starts, its first `step` changes. It may be
            ///   left out if no operation has a request type; every call then has an empty one.
            /// - `step(arena, comptime op, call: StepCall(op), last: ?M.Last(op)) M.Next(op)`: the
            ///   reducer, which orders the steps of a call. `last` is null for the first step;
            ///   after that it is the effect that ended, with its result or its error, which
            ///   includes `Cancelled`. It folds that into the model and answers with the request
            ///   of the next effect, with `done`, or with the error that fails the operation.
            ///   It reads `call.request`, which `prepare` made. What it found on the way it keeps
            ///   in `call.kept`, allocated with `call.keep`, for the steps after; `call.read()` is
            ///   the call as the other hooks get it, for a function they share. It may be left out
            ///   if the machine has no effects: every call is then done at its first step.
            /// - `subject(arena, comptime op, call: Call(op)) M.Subject`: what the call acts on,
            ///   asked for an operation with a subject once `call.request` is made. It may be
            ///   left out if there is none.
            /// - `viewModel(arena, comptime view, params, running) M.ViewModelOf(view)`: what the
            ///   shell renders of an open view, asked for each open view, with its own params,
            ///   whenever a `Shown` event is built. It may be left out if no view has a view
            ///   model type.
            /// - `validate(arena, comptime form) Checked(form)`: the fields of the form as the
            ///   app core holds them, with an error and a hint per field and the fields that are
            ///   quiet, not valid with nothing to show yet. It may be left out if the machine has
            ///   no forms.
            /// - `sources(arena, comptime source) M.SourceRequestsOf(source)`: the requests of a
            ///   source whose condition holds, asked after each message for a source with a type
            ///   of request: each is a run of it. A source of one run answers `?R`, a request or
            ///   none, and one of many `[]const R`, where a request given twice is one run. It may
            ///   be left out if no source has a type of request.
            /// - `whyNot(arena, comptime condition, reason: M.ReasonOf(condition), action: M.Action)
            ///   []const u8`: the reason an action of the top view is withheld for, in the app's
            ///   words for that action, asked once for each entry of `withheld` when a `shown`
            ///   event is built. It switches over the reasons of the condition, so a reason with
            ///   no words doesn't compile. It may be left out if no condition names its reasons.
            /// - `project(arena, comptime projection, argument: M.ArgumentOf(projection), running)
            ///   M.AnswerOf(projection)`: the answer of a projection of the model for an argument,
            ///   asked when a condition first reads it while the live state stands, and kept as
            ///   long as the live state is. It switches over the projections, so one without an
            ///   answer doesn't compile. It may be left out if the machine declares none.
            /// And any of:
            /// - `applyError(comptime op, call: Call(op), err) void`: an error of a call that no
            ///   `step` saw: `Busy`, when the slot is taken and the call is not prepared, the
            ///   error `prepare` failed the call with, which a hook that only reads could not
            ///   keep, and `Superseded`, when a newer call replaced it. `call.kept` is what a
            ///   replaced call kept, which the runtime frees.
            /// - `onProgress(comptime op, call: Call(op), data: M.StepProgress(op)) void`.
            /// - `doing(arena, comptime op, call: Call(op)) []const u8`: what a call in flight
            ///   is doing, in the app's words, asked once per call when a `shown` event is
            ///   built; `call.step` is its step, `call.effect` its effect and `call.kept` what it
            ///   kept. It is the `doing` of the call's entry in the event, which is empty without
            ///   the hook.
            /// - `edit(comptime form, fields: M.FieldsOf(form)) void`.
            /// - `onRefused(comptime form) void`: the form of the top view refused a submit,
            ///   an action with `valid_form`, because it was not valid. The top view is shown
            ///   again after it, so an app core that shows more of a form after a submit, such
            ///   as the errors of its quiet fields, does so here.
            /// - `onExternal(comptime kind, data: M.NotificationOf(kind)) void`: a notification,
            ///   with `notify` or from a run of the source that posts the kind.
            /// - `onSourceEnded(comptime source, request: M.SourceRequestOf(source), err: ?OpError)
            ///   void`: a run of the source ended by itself, with the error it ended with or none.
            /// - `slice(arena, comptime view, comptime list, params, offset, limit) ?[]const M.ItemOf(list)`:
            ///   a window of a long list of the view, or null if the app core has none.
            ///   Default: null.
            /// - `onOpen(comptime view, params) void`, `onClose(comptime view, params) void`:
            ///   set up and discard per-view state.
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
                        return out;
                    }
                    fn stateHook(a: Allocator, p: *const anyopaque, in_flight: []const Running) State {
                        return reader(p).state(a, in_flight);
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
                                    .request => |made| .{ .request = @unionInit(M.OpRequest, name, made) },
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
                    fn step(a: Allocator, p: *anyopaque, made: *Box, last: ?Ending) Asked {
                        if (comptime !has_operations) unreachable;
                        if (comptime !@hasDecl(T, "step")) return .done;
                        // The step types of every operation are built in this one function.
                        @setEvalBranchQuota(1_000_000);
                        switch (made.request.call.op) {
                            inline else => |op| {
                                const of_op: ?M.Last(op) = if (last) |l| lastOf(op, l) else null;
                                const next: M.Next(op) = self(p).step(a, op, stepCallOf(op, made), of_op);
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
                        frame: Frame,
                        in_flight: []const Running,
                    ) M.ViewModel {
                        switch (frame.params) {
                            inline else => |params, view| {
                                const name = @tagName(view);
                                if (comptime !@hasDecl(T, "viewModel")) return @unionInit(M.ViewModel, name, {});
                                const model: M.ViewModelOf(view) = reader(p).viewModel(a, view, params, in_flight);
                                return @unionInit(M.ViewModel, name, model);
                            },
                        }
                    }
                    fn doing(a: Allocator, p: *const anyopaque, made: *const Box) []const u8 {
                        if (comptime !has_operations or !@hasDecl(T, "doing")) return "";
                        switch (made.request.call.op) {
                            inline else => |op| return reader(p).doing(a, op, callOf(op, &made.request.call, made)),
                        }
                    }
                    fn whyNot(a: Allocator, p: *const anyopaque, reason: M.Reason, action: M.Action) []const u8 {
                        if (comptime !M.has_reasons) unreachable;
                        switch (reason) {
                            inline else => |why, tag| {
                                const condition = comptime @field(M.Condition, @tagName(tag));
                                return reader(p).whyNot(a, condition, why, action);
                            },
                        }
                    }
                    fn sliceHook(
                        a: Allocator,
                        p: *const anyopaque,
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
                                        const items: []const M.ItemOf(of_view) =
                                            reader(p).slice(a, view, of_view, params, offset, limit) orelse return null;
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
                    fn editHook(p: *anyopaque, fields: M.Fields) void {
                        if (comptime noCase(M.Fields) or !@hasDecl(T, "edit")) return;
                        switch (fields) {
                            inline else => |of_form, form| self(p).edit(form, of_form),
                        }
                    }
                    fn onRefused(p: *anyopaque, form: M.Form) void {
                        if (comptime noCase(M.Fields) or !@hasDecl(T, "onRefused")) return;
                        switch (form) {
                            inline else => |f| self(p).onRefused(f),
                        }
                    }
                    fn validate(a: Allocator, p: *const anyopaque, form: M.Form) CheckedForm {
                        if (comptime noCase(M.Fields)) unreachable;
                        switch (form) {
                            inline else => |f| {
                                const checked: Checked(f) = reader(p).validate(a, f);
                                return @unionInit(CheckedForm, @tagName(f), checked);
                            },
                        }
                    }
                    fn onOpen(p: *anyopaque, frame: Frame) void {
                        if (comptime !@hasDecl(T, "onOpen")) return;
                        switch (frame.params) {
                            inline else => |params, view| self(p).onOpen(view, params),
                        }
                    }
                    fn onClose(p: *anyopaque, frame: Frame) void {
                        if (comptime !@hasDecl(T, "onClose")) return;
                        switch (frame.params) {
                            inline else => |params, view| self(p).onClose(view, params),
                        }
                    }
                    fn onExternal(p: *anyopaque, notification: M.Notification) void {
                        if (comptime noCase(M.Notification) or !@hasDecl(T, "onExternal")) return;
                        switch (notification) {
                            inline else => |data, kind| self(p).onExternal(kind, data),
                        }
                    }
                    fn sourcesHook(a: Allocator, p: *const anyopaque, source: M.Source) []const M.SourceRequest {
                        if (comptime noCase(M.SourceRequest)) unreachable;
                        switch (source) {
                            inline else => |s| {
                                const name = @tagName(s);
                                if (comptime M.SourceRequestOf(s) == void or !@hasDecl(T, "sources"))
                                    return &.{@unionInit(M.SourceRequest, name, {})};
                                // A source of one run answers a request or none, one of many a list.
                                const R = M.SourceRequestOf(s);
                                const answered: M.SourceRequestsOf(s) = reader(p).sources(a, s);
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
                    fn onSourceEnded(p: *anyopaque, of_run: M.SourceRequest, err: ?OpError) void {
                        if (comptime noCase(M.SourceRequest) or !@hasDecl(T, "onSourceEnded")) return;
                        switch (of_run) {
                            inline else => |of_source, source| self(p).onSourceEnded(source, of_source, err),
                        }
                    }
                    fn project(
                        a: Allocator,
                        p: *const anyopaque,
                        argument: M.Argument,
                        in_flight: []const Running,
                    ) M.Answer {
                        if (comptime noCase(M.Argument)) unreachable;
                        switch (argument) {
                            inline else => |of_projection, projection| {
                                const given: M.AnswerOf(projection) =
                                    reader(p).project(a, projection, of_projection, in_flight);
                                return @unionInit(M.Answer, @tagName(projection), given);
                            },
                        }
                    }
                    const vtable: VTable = .{
                        .state = stateHook,
                        .prepare = prepare,
                        .subject = subject,
                        .step = step,
                        .applyError = applyError,
                        .onProgress = onProgress,
                        .viewModel = viewModel,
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
                .request = if (made_request) |r| @field(r.request, @tagName(op)) else null,
                .subject = if (made_request) |r| r.subject else null,
                .step = if (made_request) |r| if (r.effect) |e| stepOf(op, e) else null else null,
                .effect = if (made_request) |r| r.waitsFor() else null,
                .kept = if (made) |b| keptOf(op, b) else null,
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
        fn lastOf(comptime op: M.Operation, ending: Ending) M.Last(op) {
            const names = comptime @typeInfo(M.Last(op)).@"union".field_names;
            inline for (names) |name| {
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
        };

        const FrameBox = struct {
            arena: ArenaAllocator,
            frame: Frame,
        };

        /// What a `when` and a `requires` read. The projections are answered
        /// by the runtime, `answers.answer(p, argument)`.
        const ViewCx = struct {
            state: *const State,
            view: ?M.View,
            params: M.ViewParams,
            answers: *Self,
        };

        /// What a route's case reads.
        const RouteCx = struct {
            state: *const State,
            view: ?M.View,
            context: M.Context,
            payload: M.Payload,
            @"error": ?ErrorInfo,
            answers: *Self,
        };

        /// What a task's `when` reads.
        const StateCx = struct {
            state: *const State,
            view: ?M.View,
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
            /// An error route of the machine's, by its place among them, for the error a call of
            /// `op` ended with, whose cause is valid while the probe is told.
            machine_error: struct { op: M.Operation, route: m.Index, @"error": OpError },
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
            /// A marked call of the task ended, and a call of it began in its place.
            once_more: M.Task,
            /// A quit was reached while calls ran: the runtime waits for them.
            quitting,
            /// A step asked for an effect of the turn while one asked for before it was in
            /// flight: it waits for its turn.
            turn_waited: M.Turn,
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
            send: struct { action: M.Action, payload: M.Payload, revision: ?u64 },
            edit: struct { fields: M.Fields, revision: ?u64 },
            resolve: struct { id: u64, step: u32, outcome: Outcome },
            progress: struct { id: u64, step: u32, data: M.Progress },
            cancel: u64,
            notify: M.Notification,
            start_task: M.Task,
            post: struct { run: u64, notification: M.Notification },
            post_task: struct { run: u64, task: M.Task },
            end_run: struct { run: u64, @"error": ?OpError },
            refresh,
            refuse: Rejected,
        };

        /// What the runtime tells of each message it receives, refused ones
        /// too: `heard` before it handles it, and `led` with what it led to
        /// once it is handled; a log records them (`message_log.zig`). The
        /// data of `input` is the driver's and valid until `led` returns,
        /// and what `led` is handed until it returns. Neither copies what it
        /// keeps or calls the runtime.
        pub const Recorder = struct {
            ptr: *anyopaque,
            heard: *const fn (ptr: *anyopaque, input: Input) void,
            led: *const fn (ptr: *anyopaque, led: Led) void,
        };

        /// What a message led to, as a recorder is told: the event the
        /// message function returns, the calls that asked for an effect in
        /// it, as `takeStarted` hands them out after it, and the runs of the
        /// sources it turned on and off, as `takeSources` does.
        pub const Led = struct {
            event: Event,
            started: []const *const Request,
            switched: []const Switched,
        };

        gpa: Allocator,
        app: App,
        /// Holds the cause of the failure, for the runtime's lifetime.
        arena: ArenaAllocator,
        /// The window: its views, its error, its form and its slot.
        window: Window,
        /// The views the current message closed. Freed when the next one begins.
        closed: std.ArrayList(*FrameBox) = .empty,
        /// `quitting` while a quit waits for the calls that run: the session
        /// takes their reports, and finishes when the last has ended.
        status: enum { new, running, quitting, finished, failed } = .new,
        failed: Self.Failed = .{ .reason = .internal, .cause = "" },
        /// The concurrent calls and those of tasks, in the order they were made.
        background: std.AutoArrayHashMapUnmanaged(u64, *Box) = .empty,
        /// The calls a newer one replaced while an effect of theirs was in flight.
        draining: std.AutoArrayHashMapUnmanaged(u64, *Box) = .empty,
        /// The calls marked as cancelling, until a step of theirs ends with
        /// `Cancelled` or they end.
        cancelling: std.AutoHashMapUnmanaged(u64, void) = .empty,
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
        /// The answers of the projections the conditions read while the live
        /// state stands, each with a copy of its argument, in
        /// `answered_arena`. Forgotten with the live state.
        answered: std.ArrayList(Answered) = .empty,
        answered_arena: ArenaAllocator,
        broken_cause: []const u8 = "",
        /// Steps the current message has taken in `resolveTarget`.
        steps: usize = 0,
        /// Told each case of a route and each error route the machine
        /// takes, each call that ends without an error, and each run of a
        /// source turned on and off. A host and the C ABI set none.
        probe: ?Probe = null,
        /// Told each message the runtime receives, with its data, and what
        /// it led to. A host sets none; a driver that records a session
        /// does, and so does the C ABI when the shell asks it to.
        recorder: ?Recorder = null,
        /// Where `started` and `switched` stood when the recorder heard the
        /// message at hand, which it is told what it led to after; null
        /// between two messages and without a recorder.
        heard_at: ?struct { started: usize, switched: usize } = null,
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

        /// A run, with the memory of its request.
        const RunBox = struct {
            arena: ArenaAllocator,
            run: Run,
        };

        /// What a window has: its stack of open views and the revision that
        /// counts its changes, the error it shows, the form of its top view
        /// with the edits and refusals of each form, and its slot of blocking
        /// and detached calls.
        const Window = struct {
            stack: std.ArrayList(*FrameBox) = .empty,
            /// Counts the changes of the view stack.
            revision: u64 = 0,
            /// The error of the last failed call, until an accepted action clears it. A route reads
            /// it, and an event carries it unless `err_quiet`: the call followed a quiet route.
            err: ?ErrorInfo = null,
            err_quiet: bool = false,
            err_arena: ArenaAllocator,
            /// The blocking or detached call, which holds the slot.
            pending: ?*Box = null,
            /// The form of the top view as `validate` said it last, in
            /// `form_arena`. Null when it is to be asked again, as the live state is.
            form: ?Form = null,
            form_arena: ArenaAllocator,
            /// How many edits of each form the runtime has received in the session.
            edits: [form_names.len]u64 = @splat(0),
            /// How many submits each form has refused in the session.
            refused: [form_names.len]u64 = @splat(0),

            fn init(gpa: Allocator) Window {
                return .{ .err_arena = .init(gpa), .form_arena = .init(gpa) };
            }

            /// The top view, if a view is open.
            fn top(w: *const Window) ?Frame {
                if (w.stack.items.len == 0) return null;
                return w.stack.items[w.stack.items.len - 1].frame;
            }

            /// The blocking call the window waits for, if any.
            fn waiting(w: *const Window) ?*const Request {
                const p = w.pending orelse return null;
                return if (p.request.call.mode == .blocking) &p.request else null;
            }

            /// Does the call that holds the slot keep the action out? Only
            /// quitting gets through a blocking one; beside a detached one, an
            /// action that could start a blocking or detached operation doesn't.
            fn busy(w: *const Window, info: ?*const m.Accepted) bool {
                if (w.pending == null) return false;
                if (w.waiting() != null) return info == null or info.?.def.do != .quit;
                return info != null and info.?.exclusive;
            }

            /// The open view nearest the top that declares `list`, if any.
            fn openWithList(w: *const Window, list: M.List) ?Frame {
                var i = w.stack.items.len;
                while (i > 0) {
                    i -= 1;
                    const open = w.stack.items[i].frame;
                    if (std.mem.indexOfScalar(m.Index, viewDef(open.view).lists, indexOf(list)) != null) return open;
                }
                return null;
            }

            /// The views of the stack, the bottom one first, allocated in `a`.
            fn stackViews(w: *const Window, a: Allocator) []const M.View {
                const views = must(a.alloc(M.View, w.stack.items.len));
                for (views, w.stack.items) |*v, f| v.* = f.frame.view;
                return views;
            }
        };

        pub fn create(gpa: Allocator, app: App) *Self {
            const rt = must(gpa.create(Self));
            rt.* = .{
                .gpa = gpa,
                .app = app,
                .arena = .init(gpa),
                .window = .init(gpa),
                .shown_arena = .init(gpa),
                .scratch = .init(gpa),
                .query = .init(gpa),
                .live_arena = .init(gpa),
                .answered_arena = .init(gpa),
                .switched_arena = .init(gpa),
            };
            return rt;
        }

        pub fn destroy(rt: *Self) void {
            rt.freeWindow(&rt.window);
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.deinit(rt.gpa);
            for (rt.background.values()) |b| rt.freeBox(b);
            rt.background.deinit(rt.gpa);
            for (rt.draining.values()) |b| rt.freeBox(b);
            rt.draining.deinit(rt.gpa);
            rt.cancelling.deinit(rt.gpa);
            rt.started.deinit(rt.gpa);
            rt.arena.deinit();
            rt.shown_arena.deinit();
            rt.scratch.deinit();
            rt.query.deinit();
            rt.live_arena.deinit();
            rt.answered_arena.deinit();
            for (rt.runs.items) |box| rt.freeRun(box);
            rt.runs.deinit(rt.gpa);
            for (rt.ended_runs.items) |box| rt.freeRun(box);
            rt.ended_runs.deinit(rt.gpa);
            rt.switched.deinit(rt.gpa);
            rt.switched_arena.deinit();
            const gpa = rt.gpa;
            gpa.destroy(rt);
        }

        // ---- public API ----

        /// Begins the session at the machine's `start`.
        pub fn start(rt: *Self) Event {
            rt.heard(.start);
            if (rt.status != .new) return rt.after(reject(.start, .already_started, "the session has already started"));
            rt.status = .running;
            rt.begin();
            return rt.after(rt.guard(rt.resolveTarget(&rt.window, tables.start, null, .none, .{}, null, null)));
        }

        /// How many views are open.
        pub fn depth(rt: *const Self) usize {
            return rt.window.stack.items.len;
        }

        /// The open view at `index`, counted from the bottom of the stack.
        pub fn frameAt(rt: *const Self, index: usize) Frame {
            return rt.window.stack.items[index].frame;
        }

        /// The top view, if a view is open.
        pub fn top(rt: *const Self) ?Frame {
            return rt.window.top();
        }

        /// Does a quit wait for the calls that run? The runtime then takes
        /// nothing but their reports, and finishes when the last has ended.
        pub fn quitting(rt: *const Self) bool {
            return rt.status == .quitting;
        }

        /// Is the session on: started, and not finished or failed? It is
        /// while a quit waits.
        fn inSession(rt: *const Self) bool {
            return rt.status == .running or rt.status == .quitting;
        }

        /// The blocking call the machine waits for, if any.
        pub fn waiting(rt: *const Self) ?*const Request {
            return rt.window.waiting();
        }

        /// The live state as the app core publishes it now, for a driver's
        /// own checks. Valid until the next call.
        pub fn state(rt: *Self) *const State {
            rt.changed();
            return rt.liveState();
        }

        /// The app core's answer to the projection `p` for `argument`: the
        /// one kept while the live state stands, or asked of its `project`
        /// hook and kept, with a copy of the argument, until the live state
        /// is forgotten. What the conditions read, and a driver's query.
        pub fn answer(rt: *Self, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
            const name = @tagName(p);
            for (rt.answered.items) |kept| switch (kept.argument) {
                p => |of| if (typed.eql(of, argument)) return @field(kept.answer, name),
                else => {},
            };
            const a = rt.answered_arena.allocator();
            const asked = @unionInit(M.Argument, name, typed.clone(a, argument));
            const given = rt.app.vtable.project(a, rt.app.ptr, asked, rt.running(a));
            must(rt.answered.append(a, .{ .argument = asked, .answer = given }));
            return @field(given, name);
        }

        /// The calls in flight as the reading hooks get them, each with the
        /// runtime's record of it, allocated in `a`: the pending one first,
        /// then those in the background, in their order. For a driver that
        /// calls a hook itself; valid until the next message.
        pub fn running(rt: *const Self, a: Allocator) []const Running {
            var out: std.ArrayList(Running) = .empty;
            if (rt.window.pending) |p| must(out.append(a, rt.runningOf(p)));
            for (rt.background.values()) |b| must(out.append(a, rt.runningOf(b)));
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
            return box.turn == .begun and box.in_effect_turn != .waits;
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
            const box = rt.draining.get(request_id) orelse rt.findBox(request_id) orelse return null;
            return box.request.step;
        }

        /// Is the call marked as cancelling? An effect asked for in a call
        /// so marked is cancelled at once: the driver tells its executor.
        pub fn isCancelling(rt: *const Self, request_id: u64) bool {
            return rt.cancelling.contains(request_id);
        }

        /// Where the call is in the turn of its subject, while the runtime
        /// holds it.
        pub fn turnOf(rt: *const Self, request_id: u64) ?Turn {
            if (rt.draining.get(request_id)) |box| return box.turn;
            const box = rt.findBox(request_id) orelse return null;
            return box.turn;
        }

        /// The calls the runtime holds, the replaced ones among them, each
        /// with where it is in the turn of its subject and in that of the
        /// effect of its step, in the order they were made, allocated in
        /// `a`: the order of the calls of one subject, and of the steps of
        /// one turn, as a simulation reads it.
        pub fn calls(rt: *const Self, a: Allocator) []const InTurn {
            var out: std.ArrayList(InTurn) = .empty;
            if (rt.window.pending) |p| must(out.append(a, inTurn(p)));
            for (rt.background.values()) |b| must(out.append(a, inTurn(b)));
            for (rt.draining.values()) |b| must(out.append(a, inTurn(b)));
            std.mem.sort(InTurn, out.items, {}, struct {
                fn less(_: void, x: InTurn, y: InTurn) bool {
                    return x.request.call.id < y.request.call.id;
                }
            }.less);
            return out.items;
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
            return .{ .request = &box.request, .turn = box.turn, .effect_turn = switch (box.in_effect_turn) {
                .none => null,
                .waits, .holds => .{
                    .turn = M.turnOf(box.request.waitsFor().?).?,
                    .holds = box.in_effect_turn == .holds,
                    .asked = box.asked,
                },
            } };
        }

        /// Delivers a user action with the payload of its type, `{}` for an
        /// action without one (`M.PayloadOf(action)`). `revision` is that of
        /// the `Shown` event the user acted on; an action sent for an older
        /// view stack is rejected as stale. A submit whose form is not valid
        /// is refused by the form: the top view is shown again.
        pub fn send(rt: *Self, comptime action: M.Action, payload: M.PayloadOf(action), revision: ?u64) Event {
            return rt.sendAny(action, M.payloadOf(action, payload), revision);
        }

        /// Delivers a user action that arrives at run time, as from the C ABI.
        /// `payload` is the case of the type the action names as its payload,
        /// or `none` for an action without one; any other case is rejected.
        pub fn sendAny(rt: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Event {
            rt.heard(.{ .send = .{ .action = action, .payload = payload, .revision = revision } });
            if (rt.gate(.{ .send = action }, false)) |ev| return rt.after(ev);
            rt.begin();
            return rt.after(rt.guard(rt.sendInner(&rt.window, action, payload, revision)));
        }

        /// Starts a background task that no source starts. A task a source
        /// starts comes with a run of it (`postTask`): `start_task` of one is
        /// refused as `wrong_source`. While a call of the task runs, a start
        /// is refused as `already_running`, but one of a task that runs once
        /// more (`while_running = .once_more`), which marks the call: once it
        /// ends, but cancelled, a call of the task begins in the message that
        /// ended it, where its condition holds then.
        pub fn startTask(rt: *Self, task: M.Task) Event {
            rt.heard(.{ .start_task = task });
            const message: Message = .{ .start_task = task };
            if (rt.gate(message, false)) |ev| return rt.after(ev);
            rt.begin();
            if (M.sourceOfTask(task)) |source| return rt.after(reject(message, .wrong_source, print(
                rt.scratch.allocator(),
                "{t} starts {t}: it comes with a run of it",
                .{ source, task },
            )));
            return rt.after(rt.guard(rt.startTaskInner(&rt.window, task, message)));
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
            return rt.after(rt.guard(rt.startTaskInner(&rt.window, task, message)));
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
            rt.app.vtable.onExternal(rt.app.ptr, notification);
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
            must(rt.ended_runs.append(rt.gpa, box));
            const checked: ?OpError = if (err) |e| rt.checkError(box.run.source, e) else null;
            rt.app.vtable.onSourceEnded(rt.app.ptr, box.run.request, checked);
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
                // At a step it reached, the call waits for an effect.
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
        /// The mark holds until a step ends with `Cancelled`: an effect asked
        /// for while it holds is cancelled at once. A call that is no longer
        /// in flight is left alone.
        pub fn cancel(rt: *Self, request_id: u64) Event {
            return rt.after(rt.cancelMessage(request_id));
        }

        fn cancelMessage(rt: *Self, request_id: u64) Event {
            rt.heard(.{ .cancel = request_id });
            const message: Message = .{ .cancel = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            if (rt.findBox(request_id)) |box| {
                if (!box.request.cancellable)
                    return reject(message, .not_cancellable, "the operation can't be cancelled");
                // A step that waits for the turn of its effect ends now, its effect never handed.
                if (box.in_effect_turn == .waits) {
                    box.in_effect_turn = .none;
                    const cause = print(rt.scratch.allocator(), "{t} was cancelled while it waited for its turn", .{
                        box.request.waitsFor().?,
                    });
                    return rt.guard(rt.stepEnded(box, .{ .failure = .{ .name = .Cancelled, .cause = cause } }));
                }
                must(rt.cancelling.put(rt.gpa, request_id, {}));
                rt.changed();
            }
            return rt.guard(rt.snapshot());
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
            rt.app.vtable.onExternal(rt.app.ptr, notification);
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

        /// Reports edited fields of a form (not an action: nothing
        /// navigates). Rejected if stale or no open view has the form. It
        /// is counted in the form's `edits` either way, while the session runs.
        pub fn edit(rt: *Self, fields: M.Fields, revision: ?u64) Event {
            return rt.after(rt.editMessage(fields, revision));
        }

        fn editMessage(rt: *Self, fields: M.Fields, revision: ?u64) Event {
            rt.heard(.{ .edit = .{ .fields = fields, .revision = revision } });
            const form = std.meta.activeTag(fields);
            const message: Message = .{ .edit = form };
            if (rt.gate(message, true)) |ev| return ev;
            const w = &rt.window;
            w.edits[indexOf(form)] += 1;
            rt.begin();
            if (rt.stale(w, message, revision)) |ev| return ev;
            const open = for (w.stack.items) |f| {
                if (M.formOf(f.frame.view) == form) break true;
            } else false;
            if (!open) return reject(message, .no_form, print(
                rt.scratch.allocator(),
                "no open view has the form {t}",
                .{form},
            ));
            rt.app.vtable.edit(rt.app.ptr, fields);
            rt.changed();
            return rt.guard(rt.snapshot());
        }

        /// A message a driver could not read, as from the C ABI: it is
        /// rejected as `rejected` says. An edit of a form the machine has is
        /// counted in the form's `edits`, as one the runtime refuses is,
        /// while the session runs.
        pub fn refuse(rt: *Self, rejected: Rejected) Event {
            rt.heard(.{ .refuse = rejected });
            if (rt.status == .running) switch (rejected.message) {
                .edit => |of| if (of) |form| {
                    rt.window.edits[indexOf(form)] += 1;
                },
                else => {},
            };
            return rt.after(.{ .rejected = rejected });
        }

        /// The items of a window into a long list of the view model of an
        /// open view, allocated in `arena`, where the `slice` hook builds
        /// them with that view's params. A shell draws a view under another
        /// from its entry too, so the list is that of the open view nearest
        /// the top that declares it. Null if the request is stale, or if no
        /// open view declares such a list or the app core has none.
        pub fn slice(
            rt: *Self,
            arena: Allocator,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) ?[]const M.Item {
            const w = &rt.window;
            if (revision != null and revision.? != w.revision) return null;
            if (!rt.inSession()) return null;
            const frame = w.openWithList(list) orelse return null;
            return rt.app.vtable.slice(arena, rt.app.ptr, frame, list, offset, limit);
        }

        /// The open view nearest the top that declares `list`, whose list
        /// `slice` reads, if any.
        pub fn openWithList(rt: *const Self, list: M.List) ?Frame {
            return rt.window.openWithList(list);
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

        /// The actions available in the top view.
        pub fn availableActions(rt: *Self) []const M.Action {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            return rt.offer(&rt.window, rt.query.allocator(), false).actions;
        }

        /// The actions of the top view withheld for a reason of their
        /// condition, each with the words of the app core's `whyNot`, as a
        /// `shown` event lists them. Valid until the next query or message.
        pub fn withheld(rt: *Self) []const Withheld {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            return rt.offer(&rt.window, rt.query.allocator(), true).withheld;
        }

        pub fn isAvailable(rt: *Self, action: M.Action) bool {
            for (rt.availableActions()) |a| if (a == action) return true;
            return false;
        }

        // ---- message handling ----

        /// Tells the recorder, if one is set, of a message the runtime received.
        fn heard(rt: *Self, input: Input) void {
            const r = rt.recorder orelse return;
            rt.heard_at = .{ .started = rt.started.items.len, .switched = rt.switched.items.len };
            r.heard(r.ptr, input);
        }

        /// Tells the recorder, if it heard the message, what the message led to.
        fn led(rt: *Self, ev: Event) void {
            const r = rt.recorder orelse return;
            const at = rt.heard_at orelse return;
            rt.heard_at = null;
            r.led(r.ptr, .{
                .event = ev,
                .started = rt.startedSince(at.started),
                .switched = if (comptime has_sources) rt.switched.items[at.switched..] else &.{},
            });
        }

        /// What a message returns without doing anything, or null while the
        /// session runs. `late` says whether it may arrive after the session
        /// finished, as an outcome or a notification may; an action or a
        /// task may not. While a quit waits, the reports of the calls, a
        /// refresh and what a run posts get through, and every run is off;
        /// any other message is refused as `busy`.
        fn gate(rt: *const Self, message: Message, late: bool) ?Event {
            const not_running = reject(message, .not_running, "no session is running");
            return switch (rt.status) {
                .new => not_running,
                .running => null,
                .quitting => switch (message) {
                    // `refresh` names `start`, which `start` itself never asks the gate of.
                    .resolve, .progress, .start, .post, .post_task, .end_run => null,
                    .send, .edit, .notify, .cancel, .start_task => reject(message, .busy, "the app is quitting"),
                },
                .finished => if (late) .finished else not_running,
                .failed => .{ .failed = rt.failed },
            };
        }

        /// After a message: the runs of the sources follow what it left, and
        /// its event is returned as it is.
        fn after(rt: *Self, ev: Event) Event {
            rt.updateSources();
            rt.led(ev);
            return ev;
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
            const frame = if (rt.status == .running) rt.window.top() else null;
            const view = if (frame) |f| f.view else {
                rt.turn(null, &.{});
                return;
            };
            const cx: StateCx = .{ .state = rt.liveState(), .view = view };
            for (std.enums.values(M.Source)) |source| {
                const given: []const M.SourceRequest = if (!M.conditions.sourceWhen(source, cx))
                    &.{}
                else
                    rt.app.vtable.sources(rt.scratch.allocator(), rt.app.ptr, source);
                rt.turn(source, given);
            }
        }

        /// Turns the runs of `source`, of every source if null, on and off
        /// for the requests `given`: a run whose request is not given is
        /// turned off, and one is turned on for each request given that has
        /// no run on and didn't end. A request no longer given that ended is
        /// forgotten.
        fn turn(rt: *Self, source: ?M.Source, given: []const M.SourceRequest) void {
            var i: usize = 0;
            while (i < rt.runs.items.len) {
                const box = rt.runs.items[i];
                if (!ofSource(box, source) or containsRequest(given, box.run.request)) {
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
                if (!ofSource(box, source) or containsRequest(given, box.run.request)) {
                    i += 1;
                    continue;
                }
                _ = rt.ended_runs.orderedRemove(i);
                rt.freeRun(box);
            }
            const which = source orelse return;
            for (given, 0..) |wanted, k| {
                if (containsRequest(given[0..k], wanted)) continue; // given twice: one run
                if (holdsRequest(rt.runs.items, wanted) or holdsRequest(rt.ended_runs.items, wanted)) continue;
                const box = must(rt.gpa.create(RunBox));
                box.* = .{ .arena = .init(rt.gpa), .run = undefined };
                const request_copy = typed.clone(box.arena.allocator(), wanted);
                box.run = .{ .id = rt.next_run, .source = which, .request = request_copy };
                rt.next_run += 1;
                must(rt.runs.append(rt.gpa, box));
                rt.switchedTo(.{ .on = box.run });
                rt.probed(.{ .source_on = which });
            }
            var on: usize = 0;
            for (rt.runs.items) |box| on += @intFromBool(box.run.source == which);
            if (on >= 2) rt.probed(.{ .source_twice = which });
        }

        /// Keeps `switched` for the driver, which takes it with `takeSources`.
        fn switchedTo(rt: *Self, switched: Switched) void {
            must(rt.switched.append(rt.gpa, typed.clone(rt.switched_arena.allocator(), switched)));
        }

        fn ofSource(box: *const RunBox, source: ?M.Source) bool {
            return source == null or box.run.source == source.?;
        }

        /// Is `request` among `requests`? A request is of its source, its case.
        fn containsRequest(requests: []const M.SourceRequest, one: M.SourceRequest) bool {
            for (requests) |r| if (typed.eql(r, one)) return true;
            return false;
        }

        /// Is there a run of the request `one` among `boxes`?
        fn holdsRequest(boxes: []const *RunBox, one: M.SourceRequest) bool {
            for (boxes) |box| if (typed.eql(box.run.request, one)) return true;
            return false;
        }

        fn freeRun(rt: *Self, box: *RunBox) void {
            if (comptime !has_sources) unreachable;
            box.arena.deinit();
            rt.gpa.destroy(box);
        }

        fn begin(rt: *Self) void {
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.clearRetainingCapacity();
            _ = rt.scratch.reset(.retain_capacity);
            rt.steps = 0;
            rt.changed();
        }

        /// Tells the probe, if there is one, the way the machine went.
        fn probed(rt: *const Self, way: Way) void {
            if (rt.probe) |p| p.took(p.ptr, way);
        }

        /// What is broken fails the machine.
        fn guard(rt: *Self, result: Broken!Event) Event {
            return result catch rt.fail(.internal, rt.broken_cause);
        }

        fn sendInner(rt: *Self, w: *Window, action: M.Action, payload: M.Payload, revision: ?u64) Broken!Event {
            const a = rt.scratch.allocator();
            const message: Message = .{ .send = action };
            if (rt.stale(w, message, revision)) |ev| return ev;
            const frame = w.top() orelse return reject(message, .busy, "no view is open yet");
            const found = findAction(frame.view, action);
            if (w.busy(found)) return reject(message, .busy, rt.waitingFor(w));
            const info = found orelse
                return reject(message, .no_such_action, print(a, "{t} has no action {t}", .{ frame.view, action }));
            const refused = rt.refusal(w, info, rt.liveState());
            if (refused) |why| switch (why) {
                .busy => return reject(message, .busy, rt.waitingFor(w)),
                .not_available => |reason| return reject(message, .not_available, withheldFor(a, reason)),
                .form => {},
            };
            if (indexOf(std.meta.activeTag(payload)) != info.def.payload) return reject(message, .wrong_payload, print(
                a,
                "{t} takes {t}, not {t}",
                .{ action, toEnum(std.meta.Tag(M.Payload), info.def.payload), std.meta.activeTag(payload) },
            ));
            if (refused != null and refused.? == .form) return rt.refuseSubmit(w, frame.view);

            w.err = null;
            w.err_quiet = false;
            // The top view's params, then the action's constants, then the
            // payload. It points into the view's params, which outlive this
            // message even if the view closes.
            var context: M.Context = .{};
            typed.merge(&context, frame.params);
            typed.merge(&context, M.actionConstants(sourceOf(info), info.place));
            typed.merge(&context, payload);
            const form: ?M.Form = if (info.def.valid_form)
                if (viewDef(frame.view).form) |index| toEnum(M.Form, index) else null
            else
                null;
            return rt.resolveTarget(w, info.def.do, action, payload, context, info.def.then, form);
        }

        /// Starts `task` in `w`, for `message`: a `start_task`, or a `post_task` of a run. While
        /// a call of it runs, a task that runs once more marks that call, and any other is refused.
        fn startTaskInner(rt: *Self, w: *Window, task: M.Task, message: Message) Broken!Event {
            if (w.top() == null) return reject(message, .busy, "no view is open yet");
            for (rt.background.values()) |b| {
                if (b.request.call.task != task) continue;
                if (taskDef(task).while_running == .refused) return reject(message, .already_running, "");
                b.once_more = true;
                rt.probed(.{ .while_running = task });
                return rt.snapshot();
            }
            return switch (try rt.beginTask(w, task)) {
                .begun => rt.snapshot(),
                .not_available => reject(message, .not_available, "not available in the current state"),
            };
        }

        /// The call of a task that ended, taken out of the table: one that was marked starts its
        /// task again, unless it ended `cancelled`. Where the task's condition no longer holds,
        /// the mark goes, and nothing tells of it.
        fn endedTask(rt: *Self, box: *const Box, cancelled: bool) Broken!void {
            if (!box.once_more or cancelled) return;
            const task = box.request.call.task.?;
            const w = rt.windowOfCall(box);
            if (w.top() == null) return;
            if (try rt.beginTask(w, task) == .begun) rt.probed(.{ .once_more = task });
        }

        /// Makes a call of `task`, which no call of runs, with a view of `w` open, where its
        /// condition holds. One that ends at its first step is the app core's, as is an error
        /// `prepare` fails it with: it is begun all the same.
        fn beginTask(rt: *Self, w: *Window, task: M.Task) Broken!enum { begun, not_available } {
            const a = rt.scratch.allocator();
            const frame = w.top().?;
            const cx: StateCx = .{ .state = rt.liveState(), .view = frame.view };
            if (!M.conditions.taskWhen(task, cx)) return .not_available;
            const op = toEnum(M.Operation, taskDef(task).operation);
            const none: M.Context = .{};
            const params = typed.pickCase(M.OpParams, op, none) orelse
                return rt.broken(print(a, "the task {t} supplies no params for {t}", .{ task, op }));
            const box = rt.newBox();
            var keep = false;
            defer if (!keep) rt.freeBox(box);
            const ba = box.arena.allocator();
            box.request.call = .{
                .op = op,
                .action = null,
                .payload = .none,
                .params = params,
                .view = frame.view,
                .stack = w.stackViews(ba),
                .task = task,
                .mode = .concurrent,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            switch (rt.prepareCall(ba, call)) {
                // The app core knows of the error it returned, and a task never navigates.
                .fail => return .begun,
                .request => |request_of| {
                    rt.fillRequest(box, request_of);
                    must(rt.background.put(rt.gpa, call.id, box));
                    keep = true;
                    rt.changed();
                    // Ended at its first step, it is the app core's like any other outcome of a task.
                    if (rt.firstStep(box) != .going) rt.drop(box);
                    return .begun;
                },
            }
        }

        /// A quit was reached. With no call that waits for an effect, the
        /// session is finished. With some, the runtime is quitting: a call
        /// that waits for its turn ends now, the turn of its subject or that
        /// of the effect of its step, as does one a newer one replaced, and
        /// each that waits for an effect ends with its report, asking for no
        /// further step; no marked task starts again. The session is
        /// finished when the last has ended.
        fn quit(rt: *Self) Broken!Event {
            for (rt.calls(rt.scratch.allocator())) |held| {
                const box: *Box = @alignCast(@fieldParentPtr("request", @constCast(held.request)));
                box.once_more = false;
                if (held.turn != .waiting and box.in_effect_turn != .waits) continue;
                rt.unlist(box);
                rt.freeBox(box);
            }
            for (rt.draining.values()) |b| {
                _ = rt.cancelling.remove(b.request.call.id);
                rt.freeBox(b);
            }
            rt.draining.clearRetainingCapacity();
            rt.changed();
            if (rt.window.pending == null and rt.background.count() == 0) {
                rt.status = .finished;
                return .finished;
            }
            rt.status = .quitting;
            rt.probed(.quitting);
            return rt.snapshot();
        }

        /// While quitting, the call of `box` reported how its effect ended: it
        /// ends with it, and takes no step. The session is finished once no
        /// call is left.
        fn endQuitting(rt: *Self, box: *Box) Broken!Event {
            rt.unlist(box);
            rt.freeBox(box);
            if (rt.window.pending == null and rt.background.count() == 0) {
                rt.status = .finished;
                return .finished;
            }
            return rt.snapshot();
        }

        fn resolveInner(rt: *Self, request_id: u64, outcome: Outcome) Broken!Event {
            if (rt.draining.fetchOrderedRemove(request_id)) |entry| {
                // The replaced call's effect ended, and with it its hold on the subject and on
                // the turn of the effect.
                rt.release(entry.value);
                rt.freeBox(entry.value);
                rt.changed();
                return try rt.beginWaiting() orelse rt.snapshot();
            }
            const box = rt.findBox(request_id) orelse return rt.snapshot(); // late: the call ended
            if (rt.status == .quitting) return rt.endQuitting(box);
            rt.release(box);
            return rt.stepEnded(box, outcome);
        }

        /// The effect of `box`'s step ended with `outcome`, which its `step` is handed. A step
        /// that asks for an effect goes on, and a call that ends goes where its mode says.
        fn stepEnded(rt: *Self, box: *Box, outcome: Outcome) Broken!Event {
            const request_id = box.request.call.id;
            // At a step it reached, the call waits for an effect.
            const effect = box.request.waitsFor().?;
            const checked: Outcome = switch (outcome) {
                .failure => |e| .{ .failure = rt.reportedError(effect, e) },
                .result => |result| if (rt.resultError(effect, result)) |e| .{ .failure = e } else outcome,
            };
            const cancelled = checked == .failure and checked.failure.name == .Cancelled;
            if (cancelled) _ = rt.cancelling.remove(request_id);
            const went = rt.advance(box, .{ .effect = effect, .outcome = checked });
            if (went == .going) return rt.snapshot();
            // The call ended: a marked task starts again and the calls that waited for it begin,
            // then its outcome goes where its mode says.
            rt.unlist(box);
            defer rt.freeBox(box);
            try rt.endedTask(box, cancelled);
            const begun = try rt.beginWaiting();
            if (box.request.background()) return begun orelse rt.snapshot();
            return rt.ended(box, went);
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
        /// waits for it: the driver takes it with `takeStarted`. After an
        /// effect that ends its call, one it asks for is not: the call fails
        /// with `Internal`.
        fn advance(rt: *Self, box: *Box, last: ?Ending) Went {
            const a = rt.scratch.allocator();
            const asked = rt.app.vtable.step(a, rt.app.ptr, box, last);
            rt.changed();
            switch (asked) {
                .effect => |request_of| {
                    if (last) |before| if (endsCall(before.effect)) {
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
                    box.turn = .begun;
                    box.progress = null;
                    _ = box.progress_arena.reset(.retain_capacity);
                    box.asked = rt.next_asked;
                    rt.next_asked += 1;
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
                const held = rt.calls(rt.scratch.allocator());
                for (held) |h| {
                    if (h.turn != .waiting) continue;
                    const box: *Box = @alignCast(@fieldParentPtr("request", @constCast(h.request)));
                    if (rt.turnTaken(box)) continue;
                    const went = rt.advance(box, null);
                    if (went == .going) continue :outer;
                    rt.unlist(box);
                    defer rt.freeBox(box);
                    try rt.endedTask(box, false);
                    if (!box.request.background()) event = try rt.ended(box, went);
                    continue :outer;
                }
                return event;
            }
        }

        /// Where the outcome of a blocking or detached call that ended goes:
        /// a failure to its error route, and success on with its `then`,
        /// which a detached call followed when it was made.
        fn ended(rt: *Self, box: *Box, went: Went) Broken!Event {
            const call = &box.request.call;
            const w = rt.windowOfCall(box);
            switch (went) {
                .fail => |e| return rt.onError(w, call.op, e, null, call.action, call.payload, box.context),
                .done => {
                    if (call.mode == .detached) return rt.snapshot();
                    const then = box.then_override orelse opDef(call.op).then;
                    return rt.resolveTarget(w, then, call.action, call.payload, box.context, null, null);
                },
                .going => unreachable,
            }
        }

        /// Does a writer of `box`'s subject hold the turn, or wait for it from
        /// before `box`? A call without a subject waits for none, and one
        /// that only reads its subject neither waits nor holds the turn.
        fn turnTaken(rt: *Self, box: *const Box) bool {
            const subject = box.request.subject orelse return false;
            if (reads(&box.request)) return false;
            const id = box.request.call.id;
            for (rt.calls(rt.scratch.allocator())) |h| {
                if (h.request.call.id == id or reads(h.request)) continue;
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

        /// Does another call's step hold `turn`, its effect in flight, or wait for it? Every
        /// step that waits asked before `box`'s, which asks now.
        fn effectTurnTaken(rt: *Self, taken: M.Turn, box: *const Box) bool {
            for (rt.calls(rt.scratch.allocator())) |h| {
                if (h.request == &box.request) continue;
                const t = h.effect_turn orelse continue;
                if (t.turn == taken) return true;
            }
            return false;
        }

        /// The effect of `box`'s step ended, or will never be handed: a turn it held is free,
        /// and the step that asked first among those that wait for it is handed its effect.
        fn release(rt: *Self, box: *Box) void {
            const held = box.in_effect_turn;
            box.in_effect_turn = .none;
            if (held != .holds) return;
            const freed = M.turnOf(box.request.waitsFor().?).?;
            var next: ?*Box = null;
            for (rt.calls(rt.scratch.allocator())) |h| {
                const t = h.effect_turn orelse continue;
                if (t.turn != freed) continue;
                // One effect of a turn is in flight at a time: the one that ended was it.
                std.debug.assert(!t.holds);
                const waiter: *Box = @alignCast(@fieldParentPtr("request", @constCast(h.request)));
                if (next == null or waiter.asked < next.?.asked) next = waiter;
            }
            const handed = next orelse return;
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
            _ = rt.cancelling.remove(id);
            const w = rt.windowOfCall(box);
            if (w.pending == box) w.pending = null else _ = rt.background.orderedRemove(id);
            rt.changed();
        }

        /// The call `onError` tells the app core of, with the request it
        /// made, if any.
        const Tell = struct { call: *const OpCall, made: ?*const Box = null };

        /// Follows the error route of `err` in `w`, whose error it is, with
        /// its name and cause copied there, once. The app core hears of it if
        /// `tell` is set: for `Busy`, which no hook of the call saw, and for
        /// the error `prepare` failed the call with, which a hook that only
        /// reads could not keep.
        fn onError(
            rt: *Self,
            w: *Window,
            op: M.Operation,
            err: OpError,
            tell: ?Tell,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
        ) Broken!Event {
            w.err = null; // it points into the arena
            _ = w.err_arena.reset(.retain_capacity);
            w.err = .{ .name = err.name, .cause = must(w.err_arena.allocator().dupe(u8, err.cause)) };
            if (tell) |t| {
                rt.app.vtable.applyError(rt.app.ptr, t.call, t.made, err);
                rt.changed();
            }
            const id = indexOf(err.name);
            const kept: OpError = .{ .name = err.name, .cause = w.err.?.cause, .data = err.data };
            const next = if (errorRoute(opDef(op).errors, id)) |found| blk: {
                rt.probed(.{ .op_error = .{ .op = op, .route = found.place, .@"error" = kept } });
                break :blk found;
            } else if (errorRoute(tables.errors, id)) |found| blk: {
                rt.probed(.{ .machine_error = .{ .op = op, .route = found.place, .@"error" = kept } });
                break :blk found;
            } else return rt.fail(.no_error_route, print(
                rt.scratch.allocator(),
                "{t}: {t} has no error route ({s})",
                .{ op, err.name, err.cause },
            ));
            w.err_quiet = next.quiet;
            return rt.resolveTarget(w, next.target, action, payload, context, null, null);
        }

        /// Goes to `first` in `w` and on from there, until a view is shown or
        /// the machine waits. `first_then` and `first_form` are for the first
        /// operation on the way: the `then` that replaces its own, and the
        /// form the action submitted. A case or the `otherwise` of a route
        /// adds its constants to `context` for what follows it.
        fn resolveTarget(
            rt: *Self,
            w: *Window,
            first: m.Target,
            action: ?M.Action,
            payload: M.Payload,
            context_in: M.Context,
            first_then: ?m.Target,
            first_form: ?M.Form,
        ) Broken!Event {
            const a = rt.scratch.allocator();
            var context = context_in;
            var target = first;
            var then_override = first_then;
            var form = first_form;
            // The count is the message's, not this call's: an error route can lead back here.
            while (rt.steps < max_steps) {
                rt.steps += 1;
                switch (target) {
                    .replace => |inner| {
                        if (w.top()) |f| if (viewDef(f.view).kind != .main) rt.pop(w);
                        target = inner.*;
                        continue;
                    },
                    .quit => return rt.quit(),
                    .stay, .back, .home => {
                        if (w.stack.items.len == 0)
                            return rt.fail(.no_view, print(a, "'{t}' with no view open", .{target}));
                        if (target == .back and w.stack.items.len > 1) rt.pop(w);
                        while (target == .home and w.stack.items.len > 1) rt.pop(w);
                        return .{ .shown = try rt.makeShown() };
                    },
                    .view => |v| {
                        try rt.show(w, toEnum(M.View, v), context);
                        return .{ .shown = try rt.makeShown() };
                    },
                    .route => |r| {
                        const route = routeDef(r);
                        const cx: RouteCx = .{
                            .state = rt.liveState(),
                            .view = if (w.top()) |f| f.view else null,
                            .context = context,
                            .payload = payload,
                            .@"error" = w.err,
                            .answers = rt,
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
                        if (try rt.runOperation(w, op, action, payload, context, then_override, form)) |event|
                            return event;
                        target = then_override orelse opDef(op).then;
                        then_override = null;
                        form = null;
                    },
                }
            }
            return rt.fail(.loop, print(a, "more than {d} steps without showing a view", .{max_steps}));
        }

        /// Runs an operation in `w`. Returns the event to stop at, or null to
        /// continue with its `then`. A request it makes is noted in `started`.
        fn runOperation(
            rt: *Self,
            w: *Window,
            op: M.Operation,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
            then_override: ?m.Target,
            form: ?M.Form,
        ) Broken!?Event {
            const a = rt.scratch.allocator();
            const mode = opDef(op).mode;
            const box = rt.newBox();
            var keep = false;
            defer if (!keep) rt.freeBox(box);
            const ba = box.arena.allocator();
            // The one copy of the context and the payload: the call and the
            // request `prepare` builds may point into it.
            box.context = typed.clone(ba, context);
            // The checker makes sure every way to an operation supplies its params.
            const params = typed.pickCase(M.OpParams, op, box.context) orelse
                return rt.broken(print(a, "{t} is called without a param it requires", .{op}));
            box.request.call = .{
                .op = op,
                .action = action,
                .payload = typed.clone(ba, payload),
                .params = params,
                .form = form,
                .view = if (w.top()) |f| f.view else null,
                .stack = w.stackViews(ba),
                .mode = mode,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            // The slot is taken: the call is not prepared, and fails with `Busy`.
            if (mode != .concurrent) if (w.pending) |p| {
                const cause = print(a, "waiting for {t}", .{p.request.call.op});
                const busy_now: OpError = .{ .name = .Busy, .cause = cause };
                return try rt.onError(w, op, busy_now, .{ .call = call }, action, payload, context);
            };
            switch (rt.prepareCall(ba, call)) {
                .fail => |raised| {
                    const err = rt.checkError(op, raised);
                    return try rt.onError(w, op, err, .{ .call = call }, action, payload, context);
                },
                .request => |request_of| {
                    rt.fillRequest(box, request_of);
                    if (mode == .concurrent) {
                        // The calls that waited for the subject of one replaced begin first, as
                        // they were made before this one; where one of them ends, what it leads
                        // to is done, and this call goes on.
                        if (rt.replaceCalls(op, call.id)) _ = try rt.beginWaiting();
                        must(rt.background.put(rt.gpa, call.id, box));
                    } else {
                        box.then_override = then_override;
                        w.pending = box;
                    }
                    keep = true;
                    rt.changed();
                    switch (rt.firstStep(box)) {
                        // The machine waits for a blocking call; any other continues at once.
                        .going => return if (mode == .blocking) try rt.snapshot() else null,
                        // Ended at its first step, it goes on as one that needed no IO, in every mode.
                        .done => {
                            rt.drop(box);
                            return null;
                        },
                        .fail => |err| {
                            rt.unlist(box);
                            defer rt.freeBox(box);
                            return try rt.onError(w, op, err, null, action, payload, context);
                        },
                    }
                },
            }
        }

        /// The latest call of a concurrent operation wins: each older one of
        /// `op` but a task's ends with `Superseded` and takes no further
        /// step. One with an effect in flight is kept until that effect ends:
        /// a writer holds the turn of its subject until then, and the effect
        /// the turn it takes. One whose step waits for that turn ends at once,
        /// and with it its hold on its subject: true if one did.
        fn replaceCalls(rt: *Self, op: M.Operation, newer: u64) bool {
            const a = rt.scratch.allocator();
            var freed_subject = false;
            var i: usize = 0;
            while (i < rt.background.count()) {
                const old = rt.background.values()[i];
                if (old.request.call.op != op or old.request.call.task != null) {
                    i += 1;
                    continue;
                }
                rt.background.orderedRemoveAt(i);
                _ = rt.cancelling.remove(old.request.call.id);
                const cause = print(a, "call {d} replaced it", .{newer});
                const superseded: OpError = .{ .name = .Superseded, .cause = cause };
                rt.app.vtable.applyError(rt.app.ptr, &old.request.call, old, superseded);
                // A step that waits for the turn of its effect has none in flight: it ends here.
                if (old.turn == .begun and old.in_effect_turn != .waits) {
                    old.turn = .draining;
                    must(rt.draining.put(rt.gpa, old.request.call.id, old));
                } else {
                    freed_subject = freed_subject or old.turn == .begun;
                    rt.freeBox(old);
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
            const kind = viewDef(view).kind;
            switch (kind) {
                .main => while (w.stack.items.len != 0) rt.pop(w),
                .dialog => {
                    while (w.top()) |f| {
                        if (viewDef(f.view).kind.rank() == 0) break;
                        rt.pop(w);
                    }
                    if (w.top()) |f| if (f.view == view) return;
                },
                .foldout, .popover, .menu => while (w.top()) |f| {
                    if (viewDef(f.view).kind.rank() < kind.rank()) break;
                    rt.pop(w);
                },
            }
            rt.push(w, view, params);
        }

        fn push(rt: *Self, w: *Window, view: M.View, params: M.ViewParams) void {
            const fb = must(rt.gpa.create(FrameBox));
            fb.arena = .init(rt.gpa);
            fb.frame = .{ .view = view, .params = typed.clone(fb.arena.allocator(), params) };
            must(w.stack.append(rt.gpa, fb));
            w.revision += 1;
            rt.app.vtable.onOpen(rt.app.ptr, fb.frame);
            rt.changed();
        }

        /// Closes the top view of `w`. Its params stay until the next message
        /// begins: the context of the action that closed it may point into them.
        fn pop(rt: *Self, w: *Window) void {
            const fb = w.stack.pop().?;
            must(rt.closed.append(rt.gpa, fb));
            w.revision += 1;
            rt.app.vtable.onClose(rt.app.ptr, fb.frame);
            rt.changed();
        }

        /// A view with `requires` is only shown while it holds; otherwise the
        /// machine goes where it says. Only the top view of `w` is checked,
        /// and not while it waits for a blocking call.
        fn leaveViewsThatLostTheirGround(rt: *Self, w: *Window) Broken!void {
            const a = rt.scratch.allocator();
            for (0..max_steps) |_| {
                const frame = w.top() orelse return;
                const otherwise = viewDef(frame.view).requires orelse return;
                if (w.waiting() != null) return;
                const cx: ViewCx = .{
                    .state = rt.liveState(),
                    .view = frame.view,
                    .params = frame.params,
                    .answers = rt,
                };
                if (M.conditions.requires(frame.view, cx)) return;
                if (otherwise != .view and w.stack.items.len == 1) return rt.broken(print(
                    a,
                    "the `requires` of {t} does not hold and no view is below it",
                    .{frame.view},
                ));
                switch (otherwise) {
                    .back => rt.pop(w),
                    .home => while (w.stack.items.len > 1) rt.pop(w),
                    .view => |v| try rt.show(w, toEnum(M.View, v), .{}),
                    else => unreachable, // the checks allow only back, home or a view
                }
            }
            return rt.broken(print(a, "more than {d} views in a row whose `requires` does not hold", .{max_steps}));
        }

        fn makeShown(rt: *Self) Broken!*const Shown {
            const w = &rt.window;
            // While quitting, the views stay as they are.
            if (rt.status != .quitting) try rt.leaveViewsThatLostTheirGround(w);
            _ = rt.shown_arena.reset(.retain_capacity);
            const a = rt.shown_arena.allocator();
            const in_flight = rt.running(a);
            // Every open view shows what the model says now: its view model is built with each event.
            const stack = must(a.alloc(OpenView, w.stack.items.len));
            for (stack, w.stack.items) |*open, fb| open.* = .{
                .view = fb.frame.view,
                .kind = viewDef(fb.frame.view).kind,
                .params = fb.frame.params,
                .view_model = rt.app.vtable.viewModel(a, rt.app.ptr, fb.frame, in_flight),
            };
            const entries = rt.entriesOf(a, in_flight);
            const offered = rt.offer(w, a, true);
            const shown = must(a.create(Shown));
            shown.* = .{
                .stack = stack,
                .@"error" = if (w.err_quiet) null else w.err,
                .form = if (rt.topForm(w)) |f| typed.clone(a, f.*) else null,
                .actions = offered.actions,
                .withheld = offered.withheld,
                .running = entries,
                .revision = w.revision,
                .quitting = rt.status == .quitting,
            };
            return shown;
        }

        fn snapshot(rt: *Self) Broken!Event {
            switch (rt.status) {
                .failed => return .{ .failed = rt.failed },
                .finished => return .finished,
                .new, .running, .quitting => {},
            }
            if (rt.window.stack.items.len == 0) {
                if (rt.window.pending != null or rt.status == .quitting) return .waiting;
                return rt.fail(.no_view, "no view is open");
            }
            return .{ .shown = try rt.makeShown() };
        }

        // ---- availability ----

        /// The actions of the top view that are offered, and those withheld
        /// for a reason of their condition, each with its words.
        const Offer = struct { actions: []const M.Action, withheld: []const Withheld };

        /// What the top view of `w` offers now, in `a`; the actions withheld
        /// only `with_withheld`, since each asks the app core for its words.
        fn offer(rt: *Self, w: *Window, a: Allocator, with_withheld: bool) Offer {
            if (rt.status != .running) return .{ .actions = &.{}, .withheld = &.{} };
            const frame = w.top() orelse return .{ .actions = &.{}, .withheld = &.{} };
            const live = rt.liveState();
            var actions: std.ArrayList(M.Action) = .empty;
            var held: std.ArrayList(Withheld) = .empty;
            for (viewDef(frame.view).accepts) |*info| {
                const action = toEnum(M.Action, info.def.action);
                const refused = rt.refusal(w, info, live) orelse {
                    must(actions.append(a, action));
                    continue;
                };
                if (comptime !M.has_reasons) continue;
                if (!with_withheld) continue;
                const reason = switch (refused) {
                    .not_available => |why| why orelse continue,
                    .busy, .form => continue,
                };
                const why = rt.app.vtable.whyNot(a, rt.app.ptr, reason, action);
                must(held.append(a, .{ .action = action, .reason = reason, .why = why }));
            }
            return .{ .actions = actions.items, .withheld = held.items };
        }

        fn findAction(view: M.View, action: M.Action) ?*const m.Accepted {
            for (viewDef(view).accepts) |*info| if (info.def.action == indexOf(action)) return info;
            return null;
        }

        /// The view that declares an action it accepts, or null for a global one.
        fn sourceOf(info: *const m.Accepted) ?M.View {
            return if (info.source) |view| toEnum(M.View, view) else null;
        }

        /// The detail of a `busy` rejection in `w`, in the scratch arena.
        fn waitingFor(rt: *Self, w: *const Window) []const u8 {
            return print(rt.scratch.allocator(), "waiting for {t}", .{w.pending.?.request.call.op});
        }

        /// Why an action of the top view of `w` can't run now, or null if it can.
        /// A call that keeps it out comes first, then its `when`, then its form.
        fn refusal(rt: *Self, w: *Window, info: *const m.Accepted, live: *const State) ?Refusal(M.Reason) {
            if (w.busy(info)) return .busy;
            const frame = w.top().?;
            const cx: ViewCx = .{ .state = live, .view = frame.view, .params = frame.params, .answers = rt };
            switch (M.conditions.verdict(sourceOf(info), info.place, cx)) {
                .yes => {},
                .no => |why| return .{ .not_available = why },
            }
            if (info.def.valid_form) {
                // The checks allow `valid_form` only in a view with a form.
                const form = rt.topForm(w).?;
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
            rt.app.vtable.onRefused(rt.app.ptr, form);
            rt.changed();
            return rt.snapshot();
        }

        /// The form of the top view of `w` as the app core's `validate` says
        /// it now, or null if the top view has none. Asked once, and again
        /// after `changed`. Valid until then.
        fn topForm(rt: *Self, w: *Window) ?*const Form {
            if (comptime form_names.len == 0) return null;
            const frame = w.top() orelse return null;
            const index = viewDef(frame.view).form orelse return null;
            const form = toEnum(M.Form, index);
            if (w.form) |*held| if (held.form() == form) {
                held.edits = w.edits[index];
                held.refused = w.refused[index];
                return held;
            };
            _ = w.form_arena.reset(.retain_capacity);
            const checked = rt.app.vtable.validate(w.form_arena.allocator(), rt.app.ptr, form);
            const valid = switch (checked) {
                inline else => |c| c.valid(),
            };
            w.form = .{ .valid = valid, .edits = w.edits[index], .refused = w.refused[index], .checked = checked };
            return &w.form.?;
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
            const box = rt.draining.get(request_id) orelse rt.findBox(request_id) orelse return null;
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

        /// A hook that can change the model was called, or the requests in
        /// flight changed: the live state is no longer the one held, nor are
        /// the answers of the projections.
        fn changed(rt: *Self) void {
            rt.live = null;
            rt.window.form = null;
            rt.answered = .empty;
            _ = rt.answered_arena.reset(.retain_capacity);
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
            for (@typeInfo(M.Failure).@"union".field_names) |declared| {
                if (std.mem.eql(u8, declared, @tagName(err.name))) break;
            } else return err;
            return .{ .name = .Internal, .cause = print(a, "{t} {t}: it has no data", .{ of, err.name }) };
        }

        /// The call with this id that the runtime holds, but for one a newer
        /// call replaced.
        fn find(rt: *const Self, request_id: u64) ?*const Request {
            return if (rt.findBox(request_id)) |box| &box.request else null;
        }

        fn findBox(rt: *const Self, request_id: u64) ?*Box {
            if (rt.background.get(request_id)) |b| return b;
            if (rt.window.pending) |p| if (p.request.call.id == request_id) return p;
            return null;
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
            if (rt.window.pending) |p| must(out.append(a, .of(in_flight[out.items.len], doing(a, rt.app.ptr, p))));
            for (rt.background.values()) |b|
                must(out.append(a, .of(in_flight[out.items.len], doing(a, rt.app.ptr, b))));
            std.debug.assert(out.items.len == in_flight.len);
            return out.items;
        }

        fn runningOf(rt: *const Self, box: *const Box) Running {
            const r = &box.request;
            return .{
                .id = r.call.id,
                .op = r.call.op,
                .mode = r.call.mode,
                .task = r.call.task,
                // While quitting, every executor is told to stop, and nothing is left to cancel.
                .cancellable = r.cancellable and rt.status != .quitting,
                .cancelling = rt.cancelling.contains(r.call.id),
                .subject = r.subject,
                // A step that waits for the turn of its effect has none handed out.
                .effect = if (box.in_effect_turn == .waits) null else r.waitsFor(),
                .progress = box.progress,
                .made = box,
            };
        }

        /// The window the call of `box` was made in: the runtime's one window.
        fn windowOfCall(rt: *Self, box: *const Box) *Window {
            _ = box;
            return &rt.window;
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

        /// Completes the call of `box`, whose `call` is set, with the
        /// request `prepare` made: it is made, and waits for its first step.
        fn fillRequest(rt: *Self, box: *Box, request_of: M.OpRequest) void {
            const call = &box.request.call;
            const def = opDef(call.op);
            box.request.request = request_of;
            box.request.cancellable = def.cancellable;
            box.request.effect = null;
            box.request.step = 0;
            box.request.subject = if (def.subject)
                rt.app.vtable.subject(box.arena.allocator(), rt.app.ptr, call, request_of)
            else
                null;
            makeKept(box);
            rt.next_id = call.id + 1;
        }

        fn freeBox(rt: *Self, box: *Box) void {
            if (comptime !has_operations) unreachable;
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
            for (w.stack.items) |f| rt.freeFrame(f);
            w.stack.deinit(rt.gpa);
            if (w.pending) |b| rt.freeBox(b);
            w.err_arena.deinit();
            w.form_arena.deinit();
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

/// The index of a value of an enum of a compiled machine in the machine's tables.
fn indexOf(tag: anytype) m.Index {
    // An enum without values has no table entries to name.
    if (comptime @typeInfo(@TypeOf(tag)).@"enum".field_names.len == 0) unreachable;
    return @backingInt(tag);
}

/// The value of the enum `E` with the index `i` of a machine's table.
fn toEnum(comptime E: type, i: usize) E {
    // An enum without values has no table entries to name.
    if (comptime @typeInfo(E).@"enum".field_names.len == 0) unreachable;
    return @fromBackingInt(@intCast(i));
}

/// Whether the tagged union `U` has no case, and so no value.
fn noCase(comptime U: type) bool {
    return @typeInfo(U).@"union".field_names.len == 0;
}

/// An error route, with its place among the routes it was found in.
const FoundRoute = struct {
    place: m.Index,
    target: m.Target,
    quiet: bool,

    fn of(r: m.ErrorRoute, i: usize) FoundRoute {
        return .{ .place = @intCast(i), .target = r.target, .quiet = r.quiet };
    }
};

/// The route of the error `id` among `routes`: the first that names it,
/// else the first for any error.
fn errorRoute(routes: []const m.ErrorRoute, id: m.Index) ?FoundRoute {
    for (routes, 0..) |r, i| if (r.@"error") |e| if (e == id) return .of(r, i);
    for (routes, 0..) |r, i| if (r.@"error" == null) return .of(r, i);
    return null;
}
