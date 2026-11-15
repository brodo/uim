//! The runtime: `Runtime(M)` runs the compiled machine `M` (compile.zig)
//! against a project's `App`, on the Zig types of that machine
//! (ui-machine-format.md, section 10). It is pure: it never does IO, and is
//! driven with `start`, `send` (or `sendAny`), `edit`, `resolve`, `progress`,
//! `cancel`, `notify`, `refresh` and `startTask`. Each returns the event a shell sees,
//! `rejected` for a message it refuses; the requests it started come out of
//! `takeStarted`, which the driver calls after every message.
//!
//! Memory: an `Event` and everything it points to stay valid until the next
//! call that changes the runtime (every call except `takeStarted` and the
//! queries). Values the runtime hands to `App` hooks are valid only during
//! the hook; the hooks copy what they keep. The request a call carries lives
//! while it is in flight, through the hook that ends it. Values a hook returns are
//! allocated with the allocator it is given. When memory runs out, the
//! runtime aborts, as the host does: no message and no hook returns
//! `OutOfMemory`.
//!
//! Types: the runtime stores the values of a machine in its unions, one case
//! per view, operation, form or list. A hook of the app core never sees one:
//! it is called for a view, an operation, a form or a list that is known at
//! compile time, with the types of that case. A driver hands a union in, with
//! `resolve`, `progress`, `edit` and `notify`, and the runtime checks its case.
//!
//! Who owns a value: a request in flight owns one copy of the context and
//! the payload of the action behind it, which its call, its `then` and its
//! error routes read. An open view owns its params, and a view that closes
//! while a message is handled lives until the next message begins, so the
//! context of an action points into the top view's params. A request lives
//! while it is in flight; a driver that needs it longer copies it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const m = @import("machine.zig");
const typed = @import("typed.zig");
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

/// Why a message was refused.
pub const RejectedReason = enum(u32) {
    /// The message arrived before `start`, or it is an action or a task and
    /// the session has finished.
    not_running = 0,
    /// `start` was called twice.
    already_started = 1,
    /// The message was sent for an older view stack.
    stale = 2,
    /// The machine waits for a request that keeps the action out.
    busy = 3,
    /// The top view has no such action.
    no_such_action = 4,
    /// The `when` of the action or the task doesn't hold, or the request is
    /// not the sender's to resolve.
    not_available = 5,
    /// The action needs a valid form, and the view's form is not.
    form_not_valid = 6,
    /// The payload is not the case of the action, or the progress data not
    /// that of the request's operation.
    wrong_payload = 7,
    /// No open view has the form of the edit.
    no_form = 8,
    /// A request id the runtime never handed out.
    unknown_request = 9,
    /// The operation of the request can't be cancelled.
    not_cancellable = 10,
    /// The task is running already.
    already_running = 11,
    /// A value of the message could not be read, as it can across the C ABI.
    unreadable = 12,
};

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

        /// The live state the conditions read.
        pub const State = M.State;

        /// The error that led to a view.
        pub const ErrorInfo = M.ErrorInfo;

        /// A failed operation. `name` selects the error route, e.g.
        /// `Git.MergeConflict`. `data` reaches `App.applyError`. An error whose
        /// name the machine declares in `error_data` carries the data of that
        /// name; one from an executor or from `App.prepare` that doesn't
        /// becomes `Internal`.
        pub const OpError = struct {
            name: M.Error,
            cause: []const u8 = "",
            data: ?M.Failure = null,

            /// The failure `err` and `cause` say: `err` is an `M.Error` (or
            /// its enum literal), or a value of `M.Failure`, whose case is
            /// the error and carries the data.
            pub fn of(err: anytype, cause: []const u8) OpError {
                const T = @TypeOf(err);
                if (T == M.Error or T == @TypeOf(.enum_literal)) return .{ .name = err, .cause = cause };
                const failure: M.Failure = err;
                const name = switch (failure) {
                    inline else => |_, tag| @field(M.Error, @tagName(tag)),
                };
                return .{ .name = name, .cause = cause, .data = failure };
            }
        };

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
        /// the id of the request the call makes, if it makes one.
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
        /// without one if `op` can run without one (`M.CallAction(op)`). `request` is the
        /// request `prepare` made, and `subject` what it acts on: both null
        /// before the request is made and for a call that makes none, and
        /// `subject` for an operation without a subject.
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
                request: ?M.RequestOf(op),
                subject: ?M.Subject,
            };
        }

        /// One effect request. `call` says which operation it is for, under
        /// which id and in which mode. The app core builds `payload`, the
        /// case of the call's operation; `subject` is what the request acts
        /// on, as the app core named it, for an operation with a subject.
        pub const Request = struct {
            call: OpCall,
            payload: M.Request,
            cancellable: bool,
            subject: ?M.Subject,

            /// The outcome never navigates: a concurrent operation, or a task.
            pub fn background(r: *const Request) bool {
                return r.call.mode == .concurrent;
            }
        };

        /// What the `prepare` hook makes of the operation `op`.
        pub fn Prepared(comptime op: M.Operation) type {
            return union(enum) {
                /// One effect request with this payload.
                request: M.RequestOf(op),
                /// No IO needed; the runtime calls `apply` with no result at once.
                none,
                /// Fail before any request, e.g. `Form.Invalid`.
                fail: OpError,
            };
        }

        /// What a `prepare` hook made, with the request as the runtime stores it.
        const Made = union(enum) {
            request: M.Request,
            none,
            fail: OpError,
        };

        /// How a request ended. A result is the case of the request's operation.
        pub const Outcome = union(enum) {
            result: M.Result,
            failure: OpError,
        };

        pub const Running = struct {
            id: u64,
            op: M.Operation,
            mode: m.Mode,
            /// The background task it belongs to, if any.
            task: ?M.Task,
            cancellable: bool,
            cancelling: bool,
            /// What the request acts on, for an operation with a subject.
            subject: ?M.Subject,
            /// The data of its latest progress report: the case of `op`.
            progress: ?M.Progress,
            /// What it is doing, in the app's words: what the app core's
            /// `doing` hook says of it, and empty for an app core without one.
            doing: []const u8 = "",
        };

        /// What the app core's `validate` hook says of the form `form`: its
        /// fields as the app core holds them, and an error and a hint per
        /// field, null for none. The form is valid when no field has an error.
        pub fn Checked(comptime form: M.Form) type {
            return struct {
                fields: M.FieldsOf(form),
                errors: M.NotesOf(form) = .{},
                hints: M.NotesOf(form) = .{},

                pub fn valid(c: Checked(form)) bool {
                    inline for (@typeInfo(M.NotesOf(form)).@"struct".field_names) |name| {
                        if (@field(c.errors, name) != null) return false;
                    }
                    return true;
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
        /// core's `validate` said of it, whether it is valid, and how many
        /// edits of it the runtime has received in the session, those it
        /// refused too. A shell that counts the edits it sends for the form
        /// knows by `edits` whether the event includes every one of them.
        pub const Form = struct {
            valid: bool,
            edits: u64,
            checked: CheckedForm,

            /// Which form it is.
            pub fn form(f: *const Form) M.Form {
                return std.meta.activeTag(f.checked);
            }
        };

        /// The top view changed, was shown again, or its data changed. Render
        /// `view_model` and enable exactly `actions`. `running` lists the
        /// requests in flight; `blocking` finds the one the machine waits for.
        /// `revision` changes whenever the view stack changes; the shell
        /// passes it back with `send`, `edit` and `slice`. `params` are those
        /// of the open view, and `error` is the runtime's: neither is a copy.
        /// `form` is the form of the top view, if it has one.
        pub const Shown = struct {
            view: M.View,
            kind: m.Kind,
            params: M.ViewParams,
            stack: []const M.View,
            @"error": ?ErrorInfo,
            view_model: M.ViewModel,
            form: ?Form,
            actions: []const M.Action,
            running: []const Running,
            revision: u64,

            /// The blocking request the machine waits for, if any: the entry
            /// of `running` whose mode is blocking.
            pub fn blocking(shown: *const Shown) ?*const Running {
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
        /// `cancel` hold the id of the request. A `send`, an `edit` or a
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
        };

        pub const Event = union(enum) {
            shown: *const Shown,
            /// The machine waits for a blocking request and no view is open
            /// yet, as it can at `start`. There is nothing to show.
            waiting,
            rejected: Rejected,
            finished,
            failed: Failed,
        };

        /// The project-specific, side-effect-free part of the core. Build one
        /// with `App.of(&impl)`. A hook can't fail: it allocates with `must`,
        /// `prepare` fails its operation by returning `fail`, and `apply`
        /// refuses a result by returning an error.
        pub const App = struct {
            ptr: *anyopaque,
            vtable: *const VTable,

            /// The hooks on the runtime's unions. `of` builds them from the
            /// typed hooks of an implementation.
            pub const VTable = struct {
                state: *const fn (Allocator, *anyopaque, []const Running) State,
                prepare: *const fn (Allocator, *anyopaque, *const OpCall) Made,
                subject: *const fn (Allocator, *anyopaque, *const OpCall, M.Request) M.Subject,
                apply: *const fn (*anyopaque, *const OpCall, ?*const Request, ?M.Result) ?OpError,
                applyError: *const fn (*anyopaque, *const OpCall, ?*const Request, OpError) void,
                onProgress: *const fn (*anyopaque, *const OpCall, *const Request, M.Progress) void,
                viewModel: *const fn (Allocator, *anyopaque, Frame, []const Running) M.ViewModel,
                doing: *const fn (Allocator, *anyopaque, *const Request) []const u8,
                slice: *const fn (Allocator, *anyopaque, Frame, M.List, usize, usize) ?[]const M.Item,
                edit: *const fn (*anyopaque, M.Fields) void,
                validate: *const fn (Allocator, *anyopaque, M.Form) CheckedForm,
                onOpen: *const fn (*anyopaque, Frame) void,
                onClose: *const fn (*anyopaque, Frame) void,
                onExternal: *const fn (*anyopaque, M.Notification) void,
            };

            /// Wraps a pointer to an implementation. Each hook that is about
            /// an operation, a view, a list, a form or a notification kind
            /// takes it as a `comptime` parameter and is called with the
            /// types of that one: `M.OpParamsOf(op)` in `Call(op)`,
            /// `M.RequestOf(op)` in `Prepared(op)`, `M.ResultOf(op)`,
            /// `M.ProgressOf(op)`, `M.ViewParamsOf(view)`, `M.ViewModelOf(view)`,
            /// `M.ItemOf(list)`, `M.FieldsOf(form)` and `M.NotificationOf(kind)`,
            /// each `void` for one without a type. `running` are the requests
            /// in flight. The implementation declares:
            /// - `state(arena, running) State`: the live state the conditions read.
            /// - `prepare(arena, comptime op, call: Call(op)) Prepared(op)`: the request for an
            ///   operation. It may be left out if no operation has a request type; every
            ///   operation then makes an empty request.
            /// - `subject(arena, comptime op, call: Call(op)) M.Subject`: what the request acts
            ///   on, asked for an operation with a subject once `call.request` is made. It may
            ///   be left out if there is none.
            /// - `viewModel(arena, comptime view, params, running) M.ViewModelOf(view)`: what the
            ///   shell renders. It may be left out if no view has a view model type.
            /// - `validate(arena, comptime form) Checked(form)`: the fields of the form as the
            ///   app core holds them, with an error and a hint per field. It may be left out if
            ///   the machine has no forms. It must not change the model.
            /// And any of:
            /// - `apply(comptime op, call: Call(op), result: ?M.ResultOf(op)) ?OpError`,
            ///   `applyError(comptime op, call: Call(op), err) void`: the reducers. The result
            ///   is null for a call that made no request. `apply` refuses the result by
            ///   returning an error: the runtime then handles it as the request's failure,
            ///   calls `applyError` with it and follows the error route. An `apply` that
            ///   never refuses may return `void`. `applyError` hears of every error of a call
            ///   but the one its own `prepare` returned.
            /// - `onProgress(comptime op, call: Call(op), data: M.ProgressOf(op)) void`.
            /// - `doing(arena, comptime op, call: Call(op)) []const u8`: what a request in
            ///   flight is doing, in the app's words, asked whenever `running` is built. It is
            ///   the `doing` of the request's entry, which is empty without the hook. It must
            ///   not change the model.
            /// - `edit(comptime form, fields: M.FieldsOf(form)) void`.
            /// - `onExternal(comptime kind, data: M.NotificationOf(kind)) void`.
            /// - `slice(arena, comptime view, comptime list, params, offset, limit) ?[]const M.ItemOf(list)`:
            ///   a window of a long list of the view, or null if the app core has none.
            ///   Default: null.
            /// - `onOpen(comptime view, params) void`, `onClose(comptime view, params) void`:
            ///   set up and discard per-view state.
            pub fn of(impl: anytype) App {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime {
                    if (!@hasDecl(T, "state")) @compileError(@typeName(T) ++ " has no `state` hook");
                    for (.{ "prepare", "viewModel" }, .{ M.Request, M.ViewModel }) |hook_name, U| {
                        if (@hasDecl(T, hook_name) or allVoid(U)) continue;
                        @compileError(@typeName(T) ++ " has no `" ++ hook_name ++ "` hook for the machine's types");
                    }
                    if (!@hasDecl(T, "validate") and !noCase(M.Fields))
                        @compileError(@typeName(T) ++ " has no `validate` hook for the machine's forms");
                    if (!@hasDecl(T, "subject")) for (tables.operations) |o| {
                        if (o.subject) @compileError(@typeName(T) ++ " has no `subject` hook for " ++ o.name);
                    };
                }
                const Wrap = struct {
                    fn self(p: *anyopaque) *T {
                        return @ptrCast(@alignCast(p));
                    }
                    fn callOf(comptime op: M.Operation, call: *const OpCall, made: ?*const Request) Call(op) {
                        return .{
                            .action = M.callAction(op, call.action, call.payload),
                            .params = @field(call.params, @tagName(op)),
                            .form = call.form,
                            .view = call.view,
                            .stack = call.stack,
                            .task = call.task,
                            .mode = call.mode,
                            .id = call.id,
                            .request = if (made) |r| @field(r.payload, @tagName(op)) else null,
                            .subject = if (made) |r| r.subject else null,
                        };
                    }
                    fn stateHook(a: Allocator, p: *anyopaque, in_flight: []const Running) State {
                        return self(p).state(a, in_flight);
                    }
                    fn prepare(a: Allocator, p: *anyopaque, call: *const OpCall) Made {
                        if (comptime !has_operations) unreachable;
                        switch (call.op) {
                            inline else => |op| {
                                const name = @tagName(op);
                                if (comptime !@hasDecl(T, "prepare"))
                                    return .{ .request = @unionInit(M.Request, name, {}) };
                                const prepared: Prepared(op) = self(p).prepare(a, op, callOf(op, call, null));
                                return switch (prepared) {
                                    .request => |made| .{ .request = @unionInit(M.Request, name, made) },
                                    .none => .none,
                                    .fail => |err| .{ .fail = err },
                                };
                            },
                        }
                    }
                    fn subject(a: Allocator, p: *anyopaque, call: *const OpCall, payload: M.Request) M.Subject {
                        if (comptime !has_operations or !@hasDecl(T, "subject")) unreachable;
                        switch (call.op) {
                            inline else => |op| {
                                if (comptime !tables.operations[@backingInt(op)].subject) unreachable;
                                var of_op = callOf(op, call, null);
                                of_op.request = @field(payload, @tagName(op));
                                return self(p).subject(a, op, of_op);
                            },
                        }
                    }
                    fn apply(p: *anyopaque, call: *const OpCall, made: ?*const Request, result: ?M.Result) ?OpError {
                        if (comptime !has_operations or !@hasDecl(T, "apply")) return null;
                        switch (call.op) {
                            inline else => |op| {
                                const of_op: ?M.ResultOf(op) = if (result) |r| @field(r, @tagName(op)) else null;
                                const refused = self(p).apply(op, callOf(op, call, made), of_op);
                                return if (@TypeOf(refused) == void) null else refused;
                            },
                        }
                    }
                    fn applyError(p: *anyopaque, call: *const OpCall, made: ?*const Request, err: OpError) void {
                        if (comptime !has_operations or !@hasDecl(T, "applyError")) return;
                        switch (call.op) {
                            inline else => |op| self(p).applyError(op, callOf(op, call, made), err),
                        }
                    }
                    fn onProgress(p: *anyopaque, call: *const OpCall, made: *const Request, data: M.Progress) void {
                        if (comptime !has_operations or !@hasDecl(T, "onProgress")) return;
                        switch (data) {
                            inline else => |of_op, op| self(p).onProgress(op, callOf(op, call, made), of_op),
                        }
                    }
                    fn viewModel(a: Allocator, p: *anyopaque, frame: Frame, in_flight: []const Running) M.ViewModel {
                        switch (frame.params) {
                            inline else => |params, view| {
                                const name = @tagName(view);
                                if (comptime !@hasDecl(T, "viewModel")) return @unionInit(M.ViewModel, name, {});
                                const model: M.ViewModelOf(view) = self(p).viewModel(a, view, params, in_flight);
                                return @unionInit(M.ViewModel, name, model);
                            },
                        }
                    }
                    fn doing(a: Allocator, p: *anyopaque, made: *const Request) []const u8 {
                        if (comptime !has_operations or !@hasDecl(T, "doing")) return "";
                        switch (made.call.op) {
                            inline else => |op| return self(p).doing(a, op, callOf(op, &made.call, made)),
                        }
                    }
                    fn sliceHook(
                        a: Allocator,
                        p: *anyopaque,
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
                                            self(p).slice(a, view, of_view, params, offset, limit) orelse return null;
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
                    fn validate(a: Allocator, p: *anyopaque, form: M.Form) CheckedForm {
                        if (comptime noCase(M.Fields)) unreachable;
                        switch (form) {
                            inline else => |f| {
                                const checked: Checked(f) = self(p).validate(a, f);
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
                    const vtable: VTable = .{
                        .state = stateHook,
                        .prepare = prepare,
                        .subject = subject,
                        .apply = apply,
                        .applyError = applyError,
                        .onProgress = onProgress,
                        .viewModel = viewModel,
                        .doing = doing,
                        .slice = sliceHook,
                        .edit = editHook,
                        .validate = validate,
                        .onOpen = onOpen,
                        .onClose = onClose,
                        .onExternal = onExternal,
                    };
                };
                return .{ .ptr = impl, .vtable = &Wrap.vtable };
            }
        };

        /// A request in flight, with what the machine needs when it ends.
        /// `arena` holds everything it points to.
        const Box = struct {
            arena: ArenaAllocator,
            request: Request,
            then_override: ?m.Target = null,
            /// The context of the action behind it. The params of the call
            /// point into it; its `then` and its error routes read it.
            context: M.Context = .{},
            /// The data of the latest progress report, in `progress_arena`.
            progress: ?M.Progress = null,
            progress_arena: ArenaAllocator,
        };

        const FrameBox = struct {
            arena: ArenaAllocator,
            frame: Frame,
        };

        /// What a `when` and a `requires` read.
        const ViewCx = struct {
            state: *const State,
            view: ?M.View,
            params: M.ViewParams,
        };

        /// What a route's case reads.
        const RouteCx = struct {
            state: *const State,
            view: ?M.View,
            params: M.Context,
            payload: M.Payload,
            @"error": ?ErrorInfo,
        };

        /// What a task's `when` reads.
        const StateCx = struct {
            state: *const State,
            view: ?M.View,
        };

        gpa: Allocator,
        app: App,
        /// Holds the cause of the failure, for the runtime's lifetime.
        arena: ArenaAllocator,
        stack: std.ArrayList(*FrameBox) = .empty,
        /// The views the current message closed. Freed when the next one begins.
        closed: std.ArrayList(*FrameBox) = .empty,
        status: enum { new, running, finished, failed } = .new,
        failed: Failed = .{ .reason = .internal, .cause = "" },
        err: ?ErrorInfo = null,
        err_arena: ArenaAllocator,
        pending: ?*Box = null,
        background: std.AutoArrayHashMapUnmanaged(u64, *Box) = .empty,
        cancelling: std.AutoHashMapUnmanaged(u64, void) = .empty,
        /// Counts the changes of the view stack.
        revision: u64 = 0,
        started: std.ArrayList(u64) = .empty,
        next_id: u64 = 1,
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
        /// The form of the top view as `validate` said it last, in
        /// `form_arena`. Null when it is to be asked again, as `live` is.
        form: ?Form = null,
        form_arena: ArenaAllocator,
        /// How many edits of each form the runtime has received in the session.
        edits: [form_names.len]u64 = @splat(0),
        broken_cause: []const u8 = "",
        /// Steps the current message has taken in `resolveTarget`.
        steps: usize = 0,

        pub fn create(gpa: Allocator, app: App) *Self {
            const rt = must(gpa.create(Self));
            rt.* = .{
                .gpa = gpa,
                .app = app,
                .arena = .init(gpa),
                .err_arena = .init(gpa),
                .shown_arena = .init(gpa),
                .scratch = .init(gpa),
                .query = .init(gpa),
                .live_arena = .init(gpa),
                .form_arena = .init(gpa),
            };
            return rt;
        }

        pub fn destroy(rt: *Self) void {
            for (rt.stack.items) |f| rt.freeFrame(f);
            rt.stack.deinit(rt.gpa);
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.deinit(rt.gpa);
            if (rt.pending) |b| rt.freeBox(b);
            for (rt.background.values()) |b| rt.freeBox(b);
            rt.background.deinit(rt.gpa);
            rt.cancelling.deinit(rt.gpa);
            rt.started.deinit(rt.gpa);
            rt.arena.deinit();
            rt.err_arena.deinit();
            rt.shown_arena.deinit();
            rt.scratch.deinit();
            rt.query.deinit();
            rt.live_arena.deinit();
            rt.form_arena.deinit();
            const gpa = rt.gpa;
            gpa.destroy(rt);
        }

        // ---- public API ----

        /// Begins the session at the machine's `start`.
        pub fn start(rt: *Self) Event {
            if (rt.status != .new) return reject(.start, .already_started, "the session has already started");
            rt.status = .running;
            rt.begin();
            return rt.guard(rt.resolveTarget(tables.start, null, .none, .{}, null, null));
        }

        /// How many views are open.
        pub fn depth(rt: *const Self) usize {
            return rt.stack.items.len;
        }

        /// The open view at `index`, counted from the bottom of the stack.
        pub fn frameAt(rt: *const Self, index: usize) Frame {
            return rt.stack.items[index].frame;
        }

        /// The top view, if a view is open.
        pub fn top(rt: *const Self) ?Frame {
            if (rt.stack.items.len == 0) return null;
            return rt.stack.items[rt.stack.items.len - 1].frame;
        }

        /// The blocking request the machine waits for, if any.
        pub fn waiting(rt: *const Self) ?*const Request {
            const p = rt.pending orelse return null;
            return if (p.request.call.mode == .blocking) &p.request else null;
        }

        /// The live state as the app core publishes it now, for a driver's
        /// own checks. Valid until the next call.
        pub fn state(rt: *Self) *const State {
            rt.changed();
            return rt.liveState();
        }

        /// Is the request still in flight? False once it was resolved or
        /// replaced, and outside a running session.
        pub fn isInFlight(rt: *const Self, request_id: u64) bool {
            return rt.request(request_id) != null;
        }

        /// The request with this id while it is in flight, null once it was
        /// resolved or replaced and outside a running session. Valid until
        /// the next call that changes the runtime.
        pub fn request(rt: *const Self, request_id: u64) ?*const Request {
            if (rt.status != .running) return null;
            return rt.find(request_id);
        }

        /// Is the id that of a request the runtime handed out and no longer
        /// waits for? A message about one is an ordinary race, which a
        /// driver may drop.
        pub fn isLate(rt: *const Self, request_id: u64) bool {
            return rt.handedOut(request_id) and !rt.isInFlight(request_id);
        }

        /// Delivers a user action with the payload of its type, `{}` for an
        /// action without one (`M.PayloadOf(action)`). `revision` is that of
        /// the `Shown` event the user acted on; an action sent for an older
        /// view stack is rejected as stale.
        pub fn send(rt: *Self, comptime action: M.Action, payload: M.PayloadOf(action), revision: ?u64) Event {
            return rt.sendAny(action, M.payloadOf(action, payload), revision);
        }

        /// Delivers a user action that arrives at run time, as from the C ABI.
        /// `payload` is the case of the type the action names as its payload,
        /// or `none` for an action without one; any other case is rejected.
        pub fn sendAny(rt: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Event {
            if (rt.gate(.{ .send = action }, false)) |ev| return ev;
            rt.begin();
            return rt.guard(rt.sendInner(action, payload, revision));
        }

        /// Starts a background task (the host calls this, e.g. from a timer).
        pub fn startTask(rt: *Self, task: M.Task) Event {
            if (rt.gate(.{ .start_task = task }, false)) |ev| return ev;
            rt.begin();
            return rt.guard(rt.startTaskInner(task));
        }

        /// Reports the outcome of a request in flight. A late outcome, for a
        /// request a newer one replaced, is ignored: the top view is shown again.
        /// A failure with an error no request ends with (`M.reportable`:
        /// `Busy`, `Superseded` and the machine's `core_errors`) is `Internal`.
        pub fn resolve(rt: *Self, request_id: u64, outcome: Outcome) Event {
            const message: Message = .{ .resolve = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            return rt.guard(rt.resolveInner(request_id, outcome));
        }

        /// A request in flight reports progress, with the data of its
        /// operation. Returns a fresh `Shown`; data of another operation is rejected.
        pub fn progress(rt: *Self, request_id: u64, data: M.Progress) Event {
            const message: Message = .{ .progress = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            if (rt.findBox(request_id)) |box| {
                const r = &box.request;
                if (std.meta.activeTag(data) != r.call.op) return reject(message, .wrong_payload, print(
                    rt.scratch.allocator(),
                    "the data is that of {t}, not of {t}",
                    .{ std.meta.activeTag(data), r.call.op },
                ));
                _ = box.progress_arena.reset(.retain_capacity);
                box.progress = typed.clone(box.progress_arena.allocator(), data);
                rt.app.vtable.onProgress(rt.app.ptr, &r.call, r, data);
                rt.changed();
            }
            return rt.guard(rt.snapshot());
        }

        /// Asks to cancel a request in flight: it is marked as cancelling,
        /// and the top view is shown again. The driver tells the executor,
        /// which then resolves the request with the error `Cancelled` (or a
        /// result, if it was too late). A request that is no longer in
        /// flight is left alone.
        pub fn cancel(rt: *Self, request_id: u64) Event {
            const message: Message = .{ .cancel = request_id };
            if (rt.gate(message, true)) |ev| return ev;
            if (!rt.handedOut(request_id)) return unknown(message);
            rt.begin();
            if (rt.find(request_id)) |r| {
                if (!r.cancellable)
                    return reject(message, .not_cancellable, "the operation can't be cancelled");
                must(rt.cancelling.put(rt.gpa, request_id, {}));
                rt.changed();
            }
            return rt.guard(rt.snapshot());
        }

        /// Reports a change from outside, such as a file watcher. Returns a fresh `Shown`.
        pub fn notify(rt: *Self, notification: M.Notification) Event {
            if (rt.gate(.{ .notify = std.meta.activeTag(notification) }, true)) |ev| return ev;
            rt.begin();
            rt.app.vtable.onExternal(rt.app.ptr, notification);
            rt.changed();
            return rt.guard(rt.snapshot());
        }

        /// Shows the top view again.
        pub fn refresh(rt: *Self) Event {
            // A driver shows the view again for itself: no message names it.
            if (rt.gate(.start, true)) |ev| return ev;
            rt.begin();
            return rt.guard(rt.snapshot());
        }

        /// Reports edited fields of a form (not an action: nothing
        /// navigates). Rejected if stale or no open view has the form. It
        /// is counted in the form's `edits` either way, while the session runs.
        pub fn edit(rt: *Self, fields: M.Fields, revision: ?u64) Event {
            const form = std.meta.activeTag(fields);
            const message: Message = .{ .edit = form };
            if (rt.gate(message, true)) |ev| return ev;
            rt.edits[indexOf(form)] += 1;
            rt.begin();
            if (rt.stale(message, revision)) |ev| return ev;
            const open = for (rt.stack.items) |f| {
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
            if (rt.status == .running) switch (rejected.message) {
                .edit => |of| if (of) |form| {
                    rt.edits[indexOf(form)] += 1;
                },
                else => {},
            };
            return .{ .rejected = rejected };
        }

        /// The items of a window into a long list of the top view's view
        /// model, allocated in `arena`, where the `slice` hook builds them.
        /// Null if the request is stale, or if the top view declares no such
        /// list or the app core has none.
        pub fn slice(
            rt: *Self,
            arena: Allocator,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) ?[]const M.Item {
            if (revision != null and revision.? != rt.revision) return null;
            if (rt.status != .running) return null;
            const frame = rt.top() orelse return null;
            for (viewDef(frame.view).lists) |l| {
                if (l == indexOf(list)) break;
            } else return null;
            return rt.app.vtable.slice(arena, rt.app.ptr, frame, list, offset, limit);
        }

        /// The requests started since the last call that are still in
        /// flight, in any mode. The driver runs each and reports back with
        /// `resolve`. One a newer request already replaced isn't included.
        pub fn takeStarted(rt: *Self) []const *const Request {
            var out: std.ArrayList(*const Request) = .empty;
            for (rt.started.items) |id| {
                if (rt.find(id)) |r| must(out.append(rt.scratch.allocator(), r));
            }
            rt.started.clearRetainingCapacity();
            return out.items;
        }

        /// The actions available in the top view.
        pub fn availableActions(rt: *Self) []const M.Action {
            _ = rt.query.reset(.retain_capacity);
            rt.changed();
            return rt.available(rt.query.allocator());
        }

        pub fn isAvailable(rt: *Self, action: M.Action) bool {
            for (rt.availableActions()) |a| if (a == action) return true;
            return false;
        }

        // ---- message handling ----

        /// What a message returns without doing anything, or null while the
        /// session runs. `late` says whether it may arrive after the session
        /// finished, as an outcome or a notification may; an action or a
        /// task may not.
        fn gate(rt: *const Self, message: Message, late: bool) ?Event {
            const not_running = reject(message, .not_running, "no session is running");
            return switch (rt.status) {
                .new => not_running,
                .running => null,
                .finished => if (late) .finished else not_running,
                .failed => .{ .failed = rt.failed },
            };
        }

        fn begin(rt: *Self) void {
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.clearRetainingCapacity();
            _ = rt.scratch.reset(.retain_capacity);
            rt.steps = 0;
            rt.changed();
        }

        /// What is broken fails the machine.
        fn guard(rt: *Self, result: Broken!Event) Event {
            return result catch rt.fail(.internal, rt.broken_cause);
        }

        fn sendInner(rt: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Broken!Event {
            const a = rt.scratch.allocator();
            const message: Message = .{ .send = action };
            if (rt.stale(message, revision)) |ev| return ev;
            const frame = rt.top() orelse return reject(message, .busy, "no view is open yet");
            const found = findAction(frame.view, action);
            if (rt.busy(found)) return reject(message, .busy, rt.waitingFor());
            const info = found orelse
                return reject(message, .no_such_action, print(a, "{t} has no action {t}", .{ frame.view, action }));
            if (rt.refusal(info, rt.liveState())) |reason| return reject(message, reason, switch (reason) {
                .busy => rt.waitingFor(),
                .form_not_valid => print(a, "the form of {t} is not valid", .{frame.view}),
                else => "not available in the current state",
            });
            if (indexOf(std.meta.activeTag(payload)) != info.def.payload) return reject(message, .wrong_payload, print(
                a,
                "{t} takes {t}, not {t}",
                .{ action, toEnum(std.meta.Tag(M.Payload), info.def.payload), std.meta.activeTag(payload) },
            ));

            rt.err = null;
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
            return rt.resolveTarget(info.def.do, action, payload, context, info.def.then, form);
        }

        fn startTaskInner(rt: *Self, task: M.Task) Broken!Event {
            const a = rt.scratch.allocator();
            const message: Message = .{ .start_task = task };
            const frame = rt.top() orelse return reject(message, .busy, "no view is open yet");
            for (rt.background.values()) |b| {
                if (b.request.call.task) |t| if (t == task) return reject(message, .already_running, "");
            }
            const cx: StateCx = .{ .state = rt.liveState(), .view = frame.view };
            if (!M.conditions.taskWhen(task, cx))
                return reject(message, .not_available, "not available in the current state");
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
                .stack = rt.stackViews(ba),
                .task = task,
                .mode = .concurrent,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            switch (rt.prepareCall(ba, call)) {
                .fail => |err| return rt.settle(call, null, null, rt.checkError(op, err), false),
                .none => return rt.settle(call, null, null, null, true),
                .request => |payload| {
                    rt.fillRequest(box, payload);
                    must(rt.background.put(rt.gpa, call.id, box));
                    keep = true;
                    must(rt.started.append(rt.gpa, call.id));
                    return rt.snapshot();
                },
            }
        }

        fn resolveInner(rt: *Self, request_id: u64, outcome: Outcome) Broken!Event {
            _ = rt.cancelling.remove(request_id);
            if (rt.background.fetchOrderedRemove(request_id)) |entry| {
                const box = entry.value;
                defer rt.freeBox(box);
                const call = &box.request.call;
                return switch (outcome) {
                    .failure => |err| rt.settle(call, &box.request, null, rt.reportedError(call.op, err), true),
                    .result => |result| rt.settle(call, &box.request, result, rt.resultError(call.op, result), true),
                };
            }
            const box = rt.pending orelse return rt.snapshot(); // late: a newer request replaced it
            if (box.request.call.id != request_id) return rt.snapshot();
            rt.pending = null;
            defer rt.freeBox(box);
            const call = &box.request.call;
            const err: ?OpError = switch (outcome) {
                .failure => |e| rt.reportedError(call.op, e),
                .result => |result| rt.resultError(call.op, result) orelse rt.applyResult(call, &box.request, result),
            };
            const tell: Tell = .{ .call = call, .made = &box.request };
            if (err) |e| return rt.onError(call.op, e, tell, call.action, call.payload, box.context);
            if (box.request.call.mode == .detached) return rt.snapshot();
            const target = box.then_override orelse opDef(call.op).then;
            return rt.resolveTarget(target, call.action, call.payload, box.context, null, null);
        }

        /// Hands `result` to the app core's `apply`: the error it refuses
        /// the result with, checked like an executor's, or null.
        fn applyResult(rt: *Self, call: *const OpCall, made: ?*const Request, result: ?M.Result) ?OpError {
            const refused = rt.app.vtable.apply(rt.app.ptr, call, made, result);
            rt.changed();
            return if (refused) |e| rt.checkError(call.op, e) else null;
        }

        /// Hands the outcome of a task or a concurrent operation to the app
        /// core. It never navigates. `tell` is false for an error `prepare`
        /// returned, which the app core knows of.
        fn settle(
            rt: *Self,
            call: *const OpCall,
            made: ?*const Request,
            result: ?M.Result,
            err: ?OpError,
            tell: bool,
        ) Broken!Event {
            const failed = err orelse rt.applyResult(call, made, result);
            if (failed) |e| if (tell) {
                rt.app.vtable.applyError(rt.app.ptr, call, made, e);
                rt.changed();
            };
            return rt.snapshot();
        }

        /// The call `onError` tells the app core of, with the request it
        /// made, if any.
        const Tell = struct { call: *const OpCall, made: ?*const Request = null };

        /// Follows the error route of `err`, whose name and cause are copied
        /// here, once. The app core hears of it if `tell` is set: for every
        /// error but one its `prepare` returned.
        fn onError(
            rt: *Self,
            op: M.Operation,
            err: OpError,
            tell: ?Tell,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
        ) Broken!Event {
            rt.err = null; // it points into the arena
            _ = rt.err_arena.reset(.retain_capacity);
            rt.err = .{ .name = err.name, .cause = must(rt.err_arena.allocator().dupe(u8, err.cause)) };
            if (tell) |t| {
                rt.app.vtable.applyError(rt.app.ptr, t.call, t.made, err);
                rt.changed();
            }
            const id = indexOf(err.name);
            const next = errorRoute(opDef(op).errors, id) orelse errorRoute(tables.errors, id) orelse
                return rt.fail(.no_error_route, print(
                    rt.scratch.allocator(),
                    "{t}: {t} has no error route ({s})",
                    .{ op, err.name, err.cause },
                ));
            return rt.resolveTarget(next, action, payload, context, null, null);
        }

        /// Goes to `first` and on from there, until a view is shown or the
        /// machine waits. `first_then` and `first_form` are for the first
        /// operation on the way: the `then` that replaces its own, and the
        /// form the action submitted.
        fn resolveTarget(
            rt: *Self,
            first: m.Target,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
            first_then: ?m.Target,
            first_form: ?M.Form,
        ) Broken!Event {
            const a = rt.scratch.allocator();
            var target = first;
            var then_override = first_then;
            var form = first_form;
            // The count is the message's, not this call's: an error route can lead back here.
            while (rt.steps < max_steps) {
                rt.steps += 1;
                switch (target) {
                    .replace => |inner| {
                        if (rt.top()) |f| if (viewDef(f.view).kind != .main) rt.pop();
                        target = inner.*;
                        continue;
                    },
                    .quit => {
                        rt.status = .finished;
                        return .finished;
                    },
                    .stay, .back, .home => {
                        if (rt.stack.items.len == 0)
                            return rt.fail(.no_view, print(a, "'{t}' with no view open", .{target}));
                        if (target == .back and rt.stack.items.len > 1) rt.pop();
                        while (target == .home and rt.stack.items.len > 1) rt.pop();
                        return .{ .shown = try rt.makeShown() };
                    },
                    .view => |v| {
                        try rt.show(toEnum(M.View, v), context);
                        return .{ .shown = try rt.makeShown() };
                    },
                    .route => |r| {
                        const route = routeDef(r);
                        const cx: RouteCx = .{
                            .state = rt.liveState(),
                            .view = if (rt.top()) |f| f.view else null,
                            .params = context,
                            .payload = payload,
                            .@"error" = rt.err,
                        };
                        target = for (route.cases, 0..) |do, i| {
                            if (M.conditions.routeCase(toEnum(M.Route, r), i, cx)) break do;
                        } else route.otherwise;
                        continue;
                    },
                    .operation => |o| {
                        const op = toEnum(M.Operation, o);
                        if (try rt.runOperation(op, action, payload, context, then_override, form)) |event|
                            return event;
                        target = then_override orelse opDef(op).then;
                        then_override = null;
                        form = null;
                    },
                }
            }
            return rt.fail(.loop, print(a, "more than {d} steps without showing a view", .{max_steps}));
        }

        /// Runs an operation. Returns the event to stop at, or null to
        /// continue with its `then`. A request it makes is noted in `started`.
        fn runOperation(
            rt: *Self,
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
                .view = if (rt.top()) |f| f.view else null,
                .stack = rt.stackViews(ba),
                .mode = mode,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            // The slot is taken: the call is not prepared, so the app core changes nothing for a
            // request that is never made.
            if (mode != .concurrent) if (rt.pending) |p| {
                const cause = print(a, "waiting for {t}", .{p.request.call.op});
                const busy_now: OpError = .{ .name = .Busy, .cause = cause };
                return try rt.onError(op, busy_now, .{ .call = call }, action, payload, context);
            };
            switch (rt.prepareCall(ba, call)) {
                .fail => |raised| return try rt.onError(op, rt.checkError(op, raised), null, action, payload, context),
                .none => {
                    const refused = rt.applyResult(call, null, null) orelse return null;
                    return try rt.onError(op, refused, .{ .call = call }, action, payload, context);
                },
                .request => |request_payload| {
                    rt.fillRequest(box, request_payload);
                    if (mode == .concurrent) {
                        // The latest request for an operation wins; tasks' requests aren't replaced.
                        var i: usize = 0;
                        while (i < rt.background.count()) {
                            const old = rt.background.values()[i];
                            if (old.request.call.op != op or old.request.call.task != null) {
                                i += 1;
                                continue;
                            }
                            rt.background.orderedRemoveAt(i);
                            _ = rt.cancelling.remove(old.request.call.id);
                            defer rt.freeBox(old);
                            const superseded: OpError = .{
                                .name = .Superseded,
                                .cause = print(a, "request {d} replaced it", .{call.id}),
                            };
                            rt.app.vtable.applyError(rt.app.ptr, &old.request.call, &old.request, superseded);
                        }
                        must(rt.background.put(rt.gpa, call.id, box));
                    } else {
                        box.then_override = then_override;
                        rt.pending = box;
                    }
                    keep = true;
                    rt.changed();
                    must(rt.started.append(rt.gpa, call.id));
                    // The machine waits for a blocking request; any other continues at once.
                    return if (mode == .blocking) try rt.snapshot() else null;
                },
            }
        }

        // ---- views ----

        /// Opens `view` with the params it declares, taken from `context`.
        fn show(rt: *Self, view: M.View, context: M.Context) Broken!void {
            // The checker makes sure every way to a view supplies its params.
            const params = typed.pickCase(M.ViewParams, view, context) orelse return rt.broken(
                print(rt.scratch.allocator(), "{t} is opened without a param it requires", .{view}),
            );
            const kind = viewDef(view).kind;
            switch (kind) {
                .main => while (rt.stack.items.len != 0) rt.pop(),
                .dialog => {
                    while (rt.top()) |f| {
                        if (viewDef(f.view).kind.rank() == 0) break;
                        rt.pop();
                    }
                    if (rt.top()) |f| if (f.view == view) return;
                },
                .foldout, .popover, .menu => while (rt.top()) |f| {
                    if (viewDef(f.view).kind.rank() < kind.rank()) break;
                    rt.pop();
                },
            }
            rt.push(view, params);
        }

        fn push(rt: *Self, view: M.View, params: M.ViewParams) void {
            const fb = must(rt.gpa.create(FrameBox));
            fb.arena = .init(rt.gpa);
            fb.frame = .{ .view = view, .params = typed.clone(fb.arena.allocator(), params) };
            must(rt.stack.append(rt.gpa, fb));
            rt.revision += 1;
            rt.app.vtable.onOpen(rt.app.ptr, fb.frame);
            rt.changed();
        }

        /// Closes the top view. Its params stay until the next message
        /// begins: the context of the action that closed it may point into them.
        fn pop(rt: *Self) void {
            const fb = rt.stack.pop().?;
            must(rt.closed.append(rt.gpa, fb));
            rt.revision += 1;
            rt.app.vtable.onClose(rt.app.ptr, fb.frame);
            rt.changed();
        }

        /// A view with `requires` is only shown while it holds; otherwise the
        /// machine goes where it says. Only the top view is checked, and not
        /// while the machine waits for a blocking request.
        fn leaveViewsThatLostTheirGround(rt: *Self) Broken!void {
            const a = rt.scratch.allocator();
            for (0..max_steps) |_| {
                const frame = rt.top() orelse return;
                const otherwise = viewDef(frame.view).requires orelse return;
                if (rt.waiting() != null) return;
                const cx: ViewCx = .{ .state = rt.liveState(), .view = frame.view, .params = frame.params };
                if (M.conditions.requires(frame.view, cx)) return;
                if (otherwise != .view and rt.stack.items.len == 1) return rt.broken(print(
                    a,
                    "the `requires` of {t} does not hold and no view is below it",
                    .{frame.view},
                ));
                switch (otherwise) {
                    .back => rt.pop(),
                    .home => while (rt.stack.items.len > 1) rt.pop(),
                    .view => |v| try rt.show(toEnum(M.View, v), .{}),
                    else => unreachable, // the checks allow only back, home or a view
                }
            }
            return rt.broken(print(a, "more than {d} views in a row whose `requires` does not hold", .{max_steps}));
        }

        fn makeShown(rt: *Self) Broken!*const Shown {
            try rt.leaveViewsThatLostTheirGround();
            _ = rt.shown_arena.reset(.retain_capacity);
            const a = rt.shown_arena.allocator();
            const frame = rt.top().?;
            const running = rt.runningList(a);
            const view_model = rt.app.vtable.viewModel(a, rt.app.ptr, frame, running);
            const shown = must(a.create(Shown));
            shown.* = .{
                .view = frame.view,
                .kind = viewDef(frame.view).kind,
                .params = frame.params,
                .stack = rt.stackViews(a),
                .@"error" = rt.err,
                .view_model = view_model,
                .form = if (rt.topForm()) |f| typed.clone(a, f.*) else null,
                .actions = rt.available(a),
                .running = running,
                .revision = rt.revision,
            };
            return shown;
        }

        fn snapshot(rt: *Self) Broken!Event {
            switch (rt.status) {
                .failed => return .{ .failed = rt.failed },
                .finished => return .finished,
                .new, .running => {},
            }
            if (rt.stack.items.len == 0) {
                if (rt.pending != null) return .waiting;
                return rt.fail(.no_view, "no view is open");
            }
            return .{ .shown = try rt.makeShown() };
        }

        // ---- availability ----

        fn available(rt: *Self, a: Allocator) []const M.Action {
            if (rt.status != .running) return &.{};
            const frame = rt.top() orelse return &.{};
            const live = rt.liveState();
            var out: std.ArrayList(M.Action) = .empty;
            for (viewDef(frame.view).accepts) |*info| {
                if (rt.refusal(info, live) == null) must(out.append(a, toEnum(M.Action, info.def.action)));
            }
            return out.items;
        }

        fn findAction(view: M.View, action: M.Action) ?*const m.Accepted {
            for (viewDef(view).accepts) |*info| if (info.def.action == indexOf(action)) return info;
            return null;
        }

        /// The view that declares an action it accepts, or null for a global one.
        fn sourceOf(info: *const m.Accepted) ?M.View {
            return if (info.source) |view| toEnum(M.View, view) else null;
        }

        /// Does the request that holds the slot keep the action out? Only
        /// quitting gets through a blocking one; beside a detached one, an
        /// action that could start a blocking or detached operation doesn't.
        fn busy(rt: *const Self, info: ?*const m.Accepted) bool {
            if (rt.pending == null) return false;
            if (rt.waiting() != null) return info == null or info.?.def.do != .quit;
            return info != null and info.?.exclusive;
        }

        /// The detail of a `busy` rejection, in the scratch arena.
        fn waitingFor(rt: *Self) []const u8 {
            return print(rt.scratch.allocator(), "waiting for {t}", .{rt.pending.?.request.call.op});
        }

        /// Why an action of the top view can't run now, or null if it can.
        fn refusal(rt: *Self, info: *const m.Accepted, live: *const State) ?RejectedReason {
            if (rt.busy(info)) return .busy;
            const frame = rt.top().?;
            const cx: ViewCx = .{ .state = live, .view = frame.view, .params = frame.params };
            if (!M.conditions.when(sourceOf(info), info.place, cx)) return .not_available;
            if (info.def.valid_form) {
                const form = rt.topForm() orelse return .form_not_valid;
                if (!form.valid) return .form_not_valid;
            }
            return null;
        }

        /// The form of the top view as the app core's `validate` says it
        /// now, or null if the top view has none. Asked once, and again
        /// after `changed`. Valid until then.
        fn topForm(rt: *Self) ?*const Form {
            if (comptime form_names.len == 0) return null;
            const frame = rt.top() orelse return null;
            const index = viewDef(frame.view).form orelse return null;
            const form = toEnum(M.Form, index);
            if (rt.form) |*held| if (held.form() == form) {
                held.edits = rt.edits[index];
                return held;
            };
            _ = rt.form_arena.reset(.retain_capacity);
            const checked = rt.app.vtable.validate(rt.form_arena.allocator(), rt.app.ptr, form);
            const valid = switch (checked) {
                inline else => |c| c.valid(),
            };
            rt.form = .{ .valid = valid, .edits = rt.edits[index], .checked = checked };
            return &rt.form.?;
        }

        /// The rejection of a message sent for an older view stack.
        fn stale(rt: *Self, message: Message, revision: ?u64) ?Event {
            const r = revision orelse return null;
            if (r == rt.revision) return null;
            return reject(message, .stale, print(
                rt.scratch.allocator(),
                "sent for revision {d}, now at {d}",
                .{ r, rt.revision },
            ));
        }

        fn reject(message: Message, reason: RejectedReason, detail: []const u8) Event {
            return .{ .rejected = .{ .message = message, .reason = reason, .detail = detail } };
        }

        fn unknown(message: Message) Event {
            return reject(message, .unknown_request, "no such request");
        }

        // ---- helpers ----

        fn fail(rt: *Self, reason: Failed.Reason, cause: []const u8) Event {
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
                rt.live = rt.app.vtable.state(a, rt.app.ptr, rt.runningList(a));
            }
            return &rt.live.?;
        }

        /// A hook that can change the model was called, or the requests in
        /// flight changed: the live state is no longer the one held.
        fn changed(rt: *Self) void {
            rt.live = null;
            rt.form = null;
        }

        fn prepareCall(rt: *Self, a: Allocator, call: *const OpCall) Made {
            defer rt.changed();
            return rt.app.vtable.prepare(a, rt.app.ptr, call);
        }

        /// The error `Internal` if a driver resolved a request with the result of another operation.
        fn resultError(rt: *Self, op: M.Operation, result: M.Result) ?OpError {
            const of = std.meta.activeTag(result);
            if (of == op) return null;
            const cause = print(rt.scratch.allocator(), "{t} result is that of {t}", .{ op, of });
            return .{ .name = .Internal, .cause = cause };
        }

        /// The error a driver resolved a request with, checked: `Internal` for
        /// one no request ends with (`M.reportable`), which only the runtime
        /// or the app core raises.
        fn reportedError(rt: *Self, op: M.Operation, err: OpError) OpError {
            if (M.reportable(err.name)) return rt.checkError(op, err);
            const a = rt.scratch.allocator();
            const cause = print(a, "{t} ended with {t}, which only the core raises", .{ op, err.name });
            return .{ .name = .Internal, .cause = cause };
        }

        /// `err`, or the error `Internal` if it doesn't carry the data the
        /// machine declares for its name.
        fn checkError(rt: *Self, op: M.Operation, err: OpError) OpError {
            const a = rt.scratch.allocator();
            if (err.data) |data| {
                const of = @tagName(std.meta.activeTag(data));
                if (std.mem.eql(u8, of, @tagName(err.name))) return err;
                const cause = print(a, "{t} {t}: its data is that of {s}", .{ op, err.name, of });
                return .{ .name = .Internal, .cause = cause };
            }
            for (@typeInfo(M.Failure).@"union".field_names) |declared| {
                if (std.mem.eql(u8, declared, @tagName(err.name))) break;
            } else return err;
            return .{ .name = .Internal, .cause = print(a, "{t} {t}: it has no data", .{ op, err.name }) };
        }

        /// The request with this id that the runtime holds.
        fn find(rt: *const Self, request_id: u64) ?*const Request {
            return if (rt.findBox(request_id)) |box| &box.request else null;
        }

        fn findBox(rt: *const Self, request_id: u64) ?*Box {
            if (rt.background.get(request_id)) |b| return b;
            if (rt.pending) |p| if (p.request.call.id == request_id) return p;
            return null;
        }

        /// Did the runtime make a request with this id?
        fn handedOut(rt: *const Self, request_id: u64) bool {
            return request_id > 0 and request_id < rt.next_id;
        }

        fn runningList(rt: *Self, a: Allocator) []const Running {
            var out: std.ArrayList(Running) = .empty;
            if (rt.pending) |p| must(out.append(a, rt.runningOf(a, p)));
            for (rt.background.values()) |b| must(out.append(a, rt.runningOf(a, b)));
            return out.items;
        }

        fn runningOf(rt: *Self, a: Allocator, box: *const Box) Running {
            const r = &box.request;
            return .{
                .id = r.call.id,
                .op = r.call.op,
                .mode = r.call.mode,
                .task = r.call.task,
                .cancellable = r.cancellable,
                .cancelling = rt.cancelling.contains(r.call.id),
                .subject = r.subject,
                .progress = box.progress,
                .doing = rt.app.vtable.doing(a, rt.app.ptr, r),
            };
        }

        fn stackViews(rt: *Self, a: Allocator) []const M.View {
            const views = must(a.alloc(M.View, rt.stack.items.len));
            for (views, rt.stack.items) |*v, f| v.* = f.frame.view;
            return views;
        }

        fn newBox(rt: *Self) *Box {
            if (comptime !has_operations) unreachable;
            const box = must(rt.gpa.create(Box));
            box.* = .{ .arena = .init(rt.gpa), .request = undefined, .progress_arena = .init(rt.gpa) };
            return box;
        }

        /// Completes the request of `box`, whose `call` is set: it is made.
        fn fillRequest(rt: *Self, box: *Box, payload: M.Request) void {
            const call = &box.request.call;
            const def = opDef(call.op);
            box.request.payload = payload;
            box.request.cancellable = def.cancellable;
            box.request.subject = if (def.subject)
                rt.app.vtable.subject(box.arena.allocator(), rt.app.ptr, call, payload)
            else
                null;
            rt.next_id = call.id + 1;
        }

        fn freeBox(rt: *Self, box: *Box) void {
            if (comptime !has_operations) unreachable;
            box.arena.deinit();
            box.progress_arena.deinit();
            rt.gpa.destroy(box);
        }

        fn freeFrame(rt: *Self, fb: *FrameBox) void {
            fb.arena.deinit();
            rt.gpa.destroy(fb);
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

/// Whether every case of the tagged union `U` is `void`.
fn allVoid(comptime U: type) bool {
    for (@typeInfo(U).@"union".field_types) |Case| if (Case != void) return false;
    return true;
}

/// Whether the tagged union `U` has no case, and so no value.
fn noCase(comptime U: type) bool {
    return @typeInfo(U).@"union".field_names.len == 0;
}

fn errorRoute(routes: []const m.ErrorRoute, id: m.Index) ?m.Target {
    for (routes) |r| if (r.@"error") |e| if (e == id) return r.target;
    for (routes) |r| if (r.@"error" == null) return r.target;
    return null;
}
