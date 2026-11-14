//! The runtime: `Runtime(M)` runs the machine of a file `uim-gen` wrote
//! against a project's `App`, on the Zig types of that file
//! (ui-machine-format.md, section 10). It is pure: it never does IO, and is
//! driven with `start`, `send`, `edit`, `resolve`, `progress`, `cancel`,
//! `notify`, `refresh` and `startTask`. Each returns the event a shell sees;
//! the requests it started come out of `takeStarted`, which the driver calls
//! after every message.
//!
//! Memory: an `Event` and everything it points to stay valid until the next
//! call that changes the runtime (every call except `takeStarted`, `cancel`,
//! `retain`, `release` and the queries). Values the runtime hands to `App`
//! hooks are valid only during the hook; the hooks copy what they keep.
//! Values a hook returns are allocated with the allocator it is given.
//!
//! Who owns a value: a request in flight owns one copy of the context and
//! the payload of the action behind it, which its call, its `then` and its
//! error routes read. An open view owns its params, and a view that closes
//! while a message is handled lives until the next message begins, so the
//! context of an action points into the top view's params. A request is
//! counted: the runtime holds it while it is in flight, and a driver that
//! needs it longer holds it with `retain` and lets go with `release`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const m = @import("machine.zig");
const condition = @import("condition.zig");
const typed = @import("typed.zig");

/// A message that takes more steps than this through routes, operations and
/// error routes without showing a view fails the machine.
pub const max_steps = 1000;

pub const ErrorInfo = struct { name: []const u8, cause: []const u8 };

/// The machine is broken: a bug, not a user error. Every later message returns it again.
pub const Failed = struct {
    name: []const u8,
    cause: []const u8,
};

/// Errors that mean the caller broke the runtime's contract.
pub const Error = error{
    OutOfMemory,
    /// `start` was called twice.
    AlreadyStarted,
    /// A message arrived before `start` or after the session finished.
    NotRunning,
    /// A request id the runtime never handed out.
    UnknownRequest,
    /// `cancel` for a request whose operation isn't cancellable.
    NotCancellable,
    /// `slice` for a list the top view doesn't have. The app core's `slice`
    /// hook returns it; the machine doesn't change.
    NoSuchList,
};

/// The app core broke its contract where no operation can take the blame.
const Broken = error{Broken};
const Err = Allocator.Error || Broken;

/// The runtime of the machine in `M`, a file `uim-gen` wrote.
pub fn Runtime(comptime M: type) type {
    return struct {
        const Self = @This();
        /// The tables, known at compile time.
        const tables: *const m.Machine = &M.machine;

        /// A machine without operations has no value of `M.Operation`, and so
        /// none of a call, a request or the box of one.
        const has_operations = M.machine.operations.len != 0;

        /// The live state the conditions read.
        pub const State = @field(M.types, M.machine.types[M.machine.state.type].name);

        /// A failed operation. `name` selects the error route, e.g.
        /// "Git.MergeConflict". `data` reaches `App.applyError`. An error whose
        /// name the machine declares in `errorData` carries the data of that
        /// name; one from an executor or from `App.prepare` that doesn't
        /// becomes `Internal`.
        pub const OpError = struct {
            name: []const u8,
            cause: []const u8 = "",
            data: ?M.Failure = null,
        };

        /// An open view and the params it holds.
        pub const Frame = struct {
            view: M.View,
            params: M.ViewParams,
        };

        /// The context of an operation: which one, the user action behind it,
        /// and where it happened. For a background task `action` is null and
        /// `task` names the task. `id` is the id of the request the call
        /// makes, if it makes one.
        pub const OpCall = struct {
            op: M.Operation,
            action: ?M.Action,
            payload: M.Payload,
            params: M.OpParams,
            view: ?M.View,
            stack: []const M.View,
            task: ?M.Task = null,
            mode: m.Mode,
            id: u64,
        };

        /// One effect request. `call` says which operation it is for, under
        /// which id and in which mode. The app core builds `payload`;
        /// `subject` is what the request acts on, as the app core named it.
        pub const Request = struct {
            call: OpCall,
            payload: M.Request,
            cancellable: bool,
            subject: M.Subject,

            /// The outcome never navigates: a concurrent operation, or a task.
            pub fn background(r: *const Request) bool {
                return r.call.mode == .concurrent;
            }
        };

        /// What `App.prepare` makes of an operation.
        pub const Prepared = union(enum) {
            /// One effect request with this payload, the case of the call's operation.
            request: M.Request,
            /// No IO needed; the runtime calls `App.apply` with no result at once.
            none,
            /// Fail before any request, e.g. `Form.Invalid`.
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
        };

        /// The top view changed, was shown again, or its data changed. Render
        /// `view_model` and enable exactly `actions`. `busy` names the
        /// blocking operation the machine waits for. `revision` changes
        /// whenever the view stack changes; the shell passes it back with
        /// `send`, `edit` and `slice`. `params` are those of the open view,
        /// and `error` is the runtime's: neither is a copy.
        pub const Shown = struct {
            view: M.View,
            kind: m.Kind,
            params: M.ViewParams,
            stack: []const M.View,
            @"error": ?ErrorInfo,
            view_model: M.ViewModel,
            actions: []const M.Action,
            busy: ?M.Operation,
            running: []const Running,
            revision: u64,
        };

        /// An action, edit, progress report or task was refused and nothing
        /// ran. `action` names it: the action, `edit:<form>`,
        /// `progress:<operation>` or `task:<task>`.
        pub const Rejected = struct {
            action: []const u8,
            reason: []const u8,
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
        /// with `App.of(&impl)`. A hook error in `prepare`, `apply` or
        /// `applyError` is the error `Internal` of that operation; in any
        /// other hook it fails the machine.
        pub const App = struct {
            ptr: *anyopaque,
            vtable: *const VTable,

            pub const VTable = struct {
                state: *const fn (Allocator, *anyopaque) anyerror!State,
                prepare: *const fn (Allocator, *anyopaque, *const OpCall) anyerror!Prepared,
                subject: *const fn (Allocator, *anyopaque, *const OpCall) anyerror!M.Subject,
                apply: *const fn (*anyopaque, *const OpCall, ?M.Result) anyerror!void,
                applyError: *const fn (*anyopaque, *const OpCall, OpError) anyerror!void,
                onProgress: *const fn (*anyopaque, *const OpCall, M.Progress) anyerror!void,
                viewModel: *const fn (Allocator, *anyopaque, Frame) anyerror!M.ViewModel,
                slice: *const fn (Allocator, *anyopaque, Frame, M.List, usize, usize) anyerror![]const M.Item,
                edit: *const fn (*anyopaque, M.Fields) anyerror!void,
                onOpen: *const fn (*anyopaque, Frame) anyerror!void,
                onClose: *const fn (*anyopaque, Frame) anyerror!void,
                onExternal: *const fn (*anyopaque, M.Notification) anyerror!void,
            };

            /// Wraps a pointer to an implementation. It declares:
            /// - `state(arena) !State`: the live state the conditions read.
            /// - `prepare(arena, call) !Prepared`: the request for an operation. It may be left
            ///   out if no operation has a request type; every operation then makes an empty request.
            /// - `subject(arena, call) !M.Subject`: what the request acts on. It may be left out if
            ///   no operation has a subject type.
            /// - `viewModel(arena, frame) !M.ViewModel`: what the shell renders. It may be left out
            ///   if no view has a view model type.
            /// And any of:
            /// - `apply(call, result) !void`, `applyError(call, err) !void`: the reducers. The
            ///   result is null for a call that made no request.
            /// - `onProgress(call, data) !void`, `edit(fields) !void`, `onExternal(notification) !void`.
            /// - `slice(arena, frame, list, offset, limit) ![]const M.Item`: a window of a long
            ///   list, or `error.NoSuchList` if the view has no such list. Default: `error.NoSuchList`.
            /// - `onOpen(frame) !void`, `onClose(frame) !void`: set up and discard per-view state.
            pub fn of(impl: anytype) App {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime {
                    if (!@hasDecl(T, "state")) @compileError(@typeName(T) ++ " has no `state` hook");
                    const typed_hooks = .{ "prepare", "subject", "viewModel" };
                    for (typed_hooks, .{ M.Request, M.Subject, M.ViewModel }) |hook_name, U| {
                        if (@hasDecl(T, hook_name) or allVoid(U)) continue;
                        @compileError(@typeName(T) ++ " has no `" ++ hook_name ++ "` hook for the machine's types");
                    }
                }
                const Wrap = struct {
                    fn self(p: *anyopaque) *T {
                        return @ptrCast(@alignCast(p));
                    }
                    fn state(a: Allocator, p: *anyopaque) anyerror!State {
                        return self(p).state(a);
                    }
                    fn prepare(a: Allocator, p: *anyopaque, call: *const OpCall) anyerror!Prepared {
                        if (comptime !has_operations) unreachable;
                        if (@hasDecl(T, "prepare")) return self(p).prepare(a, call);
                        return .{ .request = voidCase(M.Request, call.op) };
                    }
                    fn subject(a: Allocator, p: *anyopaque, call: *const OpCall) anyerror!M.Subject {
                        if (comptime !has_operations) unreachable;
                        return if (@hasDecl(T, "subject")) self(p).subject(a, call) else voidCase(M.Subject, call.op);
                    }
                    fn apply(p: *anyopaque, call: *const OpCall, result: ?M.Result) anyerror!void {
                        if (@hasDecl(T, "apply")) return self(p).apply(call, result);
                    }
                    fn applyError(p: *anyopaque, call: *const OpCall, err: OpError) anyerror!void {
                        if (@hasDecl(T, "applyError")) return self(p).applyError(call, err);
                    }
                    fn onProgress(p: *anyopaque, call: *const OpCall, data: M.Progress) anyerror!void {
                        if (@hasDecl(T, "onProgress")) return self(p).onProgress(call, data);
                    }
                    fn viewModel(a: Allocator, p: *anyopaque, frame: Frame) anyerror!M.ViewModel {
                        if (@hasDecl(T, "viewModel")) return self(p).viewModel(a, frame);
                        return voidCase(M.ViewModel, frame.view);
                    }
                    fn sliceHook(
                        a: Allocator,
                        p: *anyopaque,
                        frame: Frame,
                        list: M.List,
                        offset: usize,
                        limit: usize,
                    ) ![]const M.Item {
                        if (@hasDecl(T, "slice")) return self(p).slice(a, frame, list, offset, limit);
                        return error.NoSuchList;
                    }
                    fn editHook(p: *anyopaque, fields: M.Fields) anyerror!void {
                        if (@hasDecl(T, "edit")) return self(p).edit(fields);
                    }
                    fn onOpen(p: *anyopaque, frame: Frame) anyerror!void {
                        if (@hasDecl(T, "onOpen")) return self(p).onOpen(frame);
                    }
                    fn onClose(p: *anyopaque, frame: Frame) anyerror!void {
                        if (@hasDecl(T, "onClose")) return self(p).onClose(frame);
                    }
                    fn onExternal(p: *anyopaque, notification: M.Notification) anyerror!void {
                        if (@hasDecl(T, "onExternal")) return self(p).onExternal(notification);
                    }
                    const vtable: VTable = .{
                        .state = state,
                        .prepare = prepare,
                        .subject = subject,
                        .apply = apply,
                        .applyError = applyError,
                        .onProgress = onProgress,
                        .viewModel = viewModel,
                        .slice = sliceHook,
                        .edit = editHook,
                        .onOpen = onOpen,
                        .onClose = onClose,
                        .onExternal = onExternal,
                    };
                };
                return .{ .ptr = impl, .vtable = &Wrap.vtable };
            }
        };

        pub const Options = struct {};

        /// An action as the runtime looks it up: compiled once per view.
        const ActionInfo = struct {
            action: M.Action,
            def: *const m.Action,
            /// The view that declares it, or null for a global action.
            source: ?M.View,
            /// Its index in that view's actions, or in the global ones.
            index: usize,
            /// Could it start a blocking or detached operation before a view is shown?
            exclusive: bool,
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
            /// Who holds it: the runtime while it is in flight, and whoever
            /// called `retain`. Core thread only.
            refs: u32 = 1,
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

        /// What a task's `when` and an invariant read.
        const StateCx = struct {
            state: *const State,
            view: ?M.View,
        };

        gpa: Allocator,
        /// The tables, as a value the compiler doesn't know: a machine without
        /// routes, operations or tasks has empty ones that are never indexed.
        machine: *const m.Machine,
        app: App,
        /// Compiled tables and the failure, for the runtime's lifetime.
        arena: ArenaAllocator,
        /// By view: its actions, a global one first unless the view has its own of that name.
        view_actions: []const []const ActionInfo,
        stack: std.ArrayList(*FrameBox) = .empty,
        /// The views the current message closed. Freed when the next one begins.
        closed: std.ArrayList(*FrameBox) = .empty,
        status: enum { new, running, finished, failed } = .new,
        failed: Failed = .{ .name = "", .cause = "" },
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
        broken_cause: []const u8 = "",
        /// Steps the current message has taken in `resolveTarget`.
        steps: usize = 0,

        pub fn create(gpa: Allocator, app: App, options: Options) !*Self {
            _ = options;
            const rt = try gpa.create(Self);
            errdefer gpa.destroy(rt);
            rt.* = .{
                .gpa = gpa,
                .machine = tables,
                .app = app,
                .arena = .init(gpa),
                .view_actions = &.{},
                .err_arena = .init(gpa),
                .shown_arena = .init(gpa),
                .scratch = .init(gpa),
                .query = .init(gpa),
            };
            errdefer rt.arena.deinit();
            rt.view_actions = try compile(rt.arena.allocator());
            return rt;
        }

        pub fn destroy(rt: *Self) void {
            for (rt.stack.items) |f| rt.freeFrame(f);
            rt.stack.deinit(rt.gpa);
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.deinit(rt.gpa);
            if (rt.pending) |b| rt.unref(b);
            for (rt.background.values()) |b| rt.unref(b);
            rt.background.deinit(rt.gpa);
            rt.cancelling.deinit(rt.gpa);
            rt.started.deinit(rt.gpa);
            rt.arena.deinit();
            rt.err_arena.deinit();
            rt.shown_arena.deinit();
            rt.scratch.deinit();
            rt.query.deinit();
            const gpa = rt.gpa;
            gpa.destroy(rt);
        }

        // ---- public API ----

        /// Begins the session at the machine's `start`.
        pub fn start(rt: *Self) Error!Event {
            if (rt.status != .new) return error.AlreadyStarted;
            rt.status = .running;
            rt.begin();
            return rt.guard(rt.resolveTarget(rt.machine.start, null, .{}, .{}, null));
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

        /// Is the request still in flight? False once it was resolved or
        /// replaced, and outside a running session.
        pub fn isInFlight(rt: *const Self, request_id: u64) bool {
            if (rt.status != .running) return false;
            if (rt.background.contains(request_id)) return true;
            return if (rt.pending) |p| p.request.call.id == request_id else false;
        }

        /// Delivers a user action. `payload` holds the fields of the action's
        /// payload type; one that lacks a required field, or holds a field
        /// the action doesn't declare, is rejected. `revision` is that of the
        /// `Shown` event the user acted on; an action sent for an older view
        /// stack is rejected as stale.
        pub fn send(rt: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Error!Event {
            if (rt.status == .failed) return .{ .failed = rt.failed };
            if (rt.status != .running) return error.NotRunning;
            rt.begin();
            return rt.guard(rt.sendInner(action, payload, revision));
        }

        /// Starts a background task (the host calls this, e.g. from a timer).
        pub fn startTask(rt: *Self, task: M.Task) Error!Event {
            if (rt.status == .failed) return .{ .failed = rt.failed };
            if (rt.status != .running) return error.NotRunning;
            rt.begin();
            return rt.guard(rt.startTaskInner(task));
        }

        /// Reports the outcome of a request in flight. A late outcome, for a
        /// request a newer one replaced, is ignored.
        pub fn resolve(rt: *Self, request_id: u64, outcome: Outcome) Error!Event {
            if (rt.status == .failed) return .{ .failed = rt.failed };
            if (rt.status == .finished) return .finished;
            _ = try rt.inFlight(request_id);
            rt.begin();
            return rt.guard(rt.resolveInner(request_id, outcome));
        }

        /// A request in flight reports progress, with the data of its
        /// operation. Returns a fresh `Shown`; data of another operation is rejected.
        pub fn progress(rt: *Self, request_id: u64, data: M.Progress) Error!Event {
            if (try rt.gate()) |ev| return ev;
            rt.begin();
            const request = try rt.inFlight(request_id);
            if (request) |r| if (std.meta.activeTag(data) != r.call.op) {
                const a = rt.scratch.allocator();
                return reject(
                    try a.print("progress:{t}", .{r.call.op}),
                    try a.print("the data is that of {t}", .{std.meta.activeTag(data)}),
                );
            };
            return rt.guard(blk: {
                if (request) |r|
                    rt.hook("onProgress", rt.app.vtable.onProgress(rt.app.ptr, &r.call, data)) catch |e| break :blk e;
                break :blk rt.snapshot();
            });
        }

        /// Asks to cancel a request in flight. Returns the request; the host
        /// tells its executor, which then resolves it with the error
        /// `Cancelled` (or a result, if it was too late). Null if it is no
        /// longer in flight.
        pub fn cancel(rt: *Self, request_id: u64) Error!?*const Request {
            const request = try rt.inFlight(request_id) orelse return null;
            if (!request.cancellable) return error.NotCancellable;
            try rt.cancelling.put(rt.gpa, request_id, {});
            return request;
        }

        /// Reports a change from outside, such as a file watcher. Returns a fresh `Shown`.
        pub fn notify(rt: *Self, notification: M.Notification) Error!Event {
            if (try rt.gate()) |ev| return ev;
            rt.begin();
            return rt.guard(blk: {
                rt.hook("onExternal", rt.app.vtable.onExternal(rt.app.ptr, notification)) catch |e| break :blk e;
                break :blk rt.snapshot();
            });
        }

        /// Shows the top view again.
        pub fn refresh(rt: *Self) Error!Event {
            if (try rt.gate()) |ev| return ev;
            rt.begin();
            return rt.guard(rt.snapshot());
        }

        /// Reports edited fields of a form (not an action: nothing
        /// navigates). Rejected if stale or no open view has the form.
        pub fn edit(rt: *Self, fields: M.Fields, revision: ?u64) Error!Event {
            if (try rt.gate()) |ev| return ev;
            rt.begin();
            const a = rt.scratch.allocator();
            const form = @tagName(std.meta.activeTag(fields));
            const name = try a.print("edit:{s}", .{form});
            if (try rt.stale(revision)) |reason| return reject(name, reason);
            const open = for (rt.stack.items) |f| {
                const form_index = rt.machine.views[@backingInt(f.frame.view)].form orelse continue;
                if (std.mem.eql(u8, rt.machine.form_names[form_index], form)) break true;
            } else false;
            if (!open) return reject(name, try a.print("no open view has the form {s}", .{form}));
            return rt.guard(blk: {
                rt.hook("edit", rt.app.vtable.edit(rt.app.ptr, fields)) catch |e| break :blk e;
                break :blk rt.snapshot();
            });
        }

        /// The items of a window into a long list of the top view's view
        /// model, allocated in `arena`, where the `slice` hook builds them.
        /// Null if the request is stale. `error.NoSuchList` if the top view
        /// declares no such list, or the app core has none; any other error
        /// of the hook fails the machine, and so does an item of another list.
        pub fn slice(
            rt: *Self,
            arena: Allocator,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) Error!?[]const M.Item {
            if (revision != null and revision.? != rt.revision) return null;
            if (rt.status != .running) return null;
            const frame = rt.top() orelse return null;
            for (rt.machine.views[@backingInt(frame.view)].lists) |l| {
                if (std.mem.eql(u8, l.name, @tagName(list))) break;
            } else return error.NoSuchList;
            const items = rt.app.vtable.slice(arena, rt.app.ptr, frame, list, offset, limit) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                if (e == error.NoSuchList) return error.NoSuchList;
                _ = try rt.fail("Internal", try rt.scratch.allocator().print("slice: {t}", .{e}));
                return null;
            };
            for (items) |item| if (std.meta.activeTag(item) != list) {
                _ = try rt.fail("Internal", try rt.scratch.allocator().print(
                    "slice: an item of {t} in {t} is an item of {t}",
                    .{ list, frame.view, std.meta.activeTag(item) },
                ));
                return null;
            };
            return items;
        }

        /// The requests started since the last call that are still in
        /// flight, in any mode. The driver runs each and reports back with
        /// `resolve`. One a newer request already replaced isn't included.
        pub fn takeStarted(rt: *Self) Error![]const *const Request {
            var out: std.ArrayList(*const Request) = .empty;
            for (rt.started.items) |id| {
                if (rt.background.get(id)) |b| {
                    try out.append(rt.scratch.allocator(), &b.request);
                } else if (rt.pending) |p| {
                    if (p.request.call.id == id) try out.append(rt.scratch.allocator(), &p.request);
                }
            }
            rt.started.clearRetainingCapacity();
            return out.items;
        }

        /// Holds `request` beyond the time it is in flight: what it points to
        /// stays until `release`. The count changes on the core thread only;
        /// another thread may read the request while it is held.
        pub fn retain(rt: *Self, request: *const Request) void {
            _ = rt;
            boxOf(request).refs += 1;
        }

        /// Lets go of a request held with `retain`.
        pub fn release(rt: *Self, request: *const Request) void {
            rt.unref(boxOf(request));
        }

        /// The actions available in the top view.
        pub fn availableActions(rt: *Self) Error![]const M.Action {
            _ = rt.query.reset(.retain_capacity);
            return rt.available(rt.query.allocator()) catch |e| switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                error.Broken => {
                    _ = try rt.fail("Internal", rt.broken_cause);
                    return &.{};
                },
            };
        }

        pub fn isAvailable(rt: *Self, action: M.Action) Error!bool {
            for (try rt.availableActions()) |a| if (a == action) return true;
            return false;
        }

        /// The machine's invariants that don't hold right now.
        pub fn violatedInvariants(rt: *Self) Error![]const M.Invariant {
            _ = rt.query.reset(.retain_capacity);
            const frame = rt.top() orelse return &.{};
            if (rt.machine.invariants.len == 0) return &.{};
            const a = rt.query.allocator();
            const live = rt.liveState(a) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Broken => {
                    _ = try rt.fail("Internal", rt.broken_cause);
                    return &.{};
                },
            };
            const cx: StateCx = .{ .state = &live, .view = frame.view };
            var out: std.ArrayList(M.Invariant) = .empty;
            for (0..rt.machine.invariants.len) |i| {
                const invariant = toEnum(M.Invariant, i);
                if (!M.conditions.invariantHolds(invariant, cx)) try out.append(a, invariant);
            }
            return out.items;
        }

        // ---- message handling ----

        /// What `progress`, `notify`, `refresh` and `edit` return without
        /// doing anything, or null while the session runs.
        fn gate(rt: *const Self) Error!?Event {
            return switch (rt.status) {
                .new => error.NotRunning,
                .running => null,
                .finished => .finished,
                .failed => .{ .failed = rt.failed },
            };
        }

        fn begin(rt: *Self) void {
            for (rt.closed.items) |f| rt.freeFrame(f);
            rt.closed.clearRetainingCapacity();
            _ = rt.scratch.reset(.retain_capacity);
            rt.steps = 0;
        }

        /// A broken app core fails the machine.
        fn guard(rt: *Self, result: Err!Event) Allocator.Error!Event {
            return result catch |e| switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                error.Broken => rt.fail("Internal", rt.broken_cause),
            };
        }

        fn sendInner(rt: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Err!Event {
            const name = @tagName(action);
            if (try rt.stale(revision)) |reason| return reject(name, reason);
            const frame = rt.top() orelse return reject(name, "no view is open yet");
            const found = rt.findAction(frame.view, action);
            const a = rt.scratch.allocator();
            if (try rt.busyReason(a, found)) |reason| return reject(name, reason);
            const info = found orelse
                return reject(name, try a.print("{t} has no action '{s}'", .{ frame.view, name }));
            if (try rt.unavailableReason(a, info, null)) |reason| return reject(name, reason);
            if (try payloadProblem(a, info.def.payload, payload)) |problem|
                return reject(name, try a.print("invalid payload: {s}", .{problem}));

            rt.err = null;
            // The top view's params without the dropped ones, then the action's
            // constants, then the payload. It points into the view's params,
            // which outlive this message even if the view closes.
            var context: M.Context = .{};
            const keep: typed.Keep = .{ .names = info.def.drop };
            typed.merge(&context, frame.params, keep);
            typed.merge(&context, M.actionConstants(info.source, info.index), typed.keep_none);
            typed.merge(&context, payload, typed.keep_none);
            return rt.resolveTarget(info.def.do, action, payload, context, info.def.then);
        }

        fn startTaskInner(rt: *Self, task: M.Task) Err!Event {
            const def = &rt.machine.tasks[@backingInt(task)];
            const a = rt.scratch.allocator();
            const name = try a.print("task:{s}", .{def.name});
            const frame = rt.top() orelse return reject(name, "no view is open yet");
            for (rt.background.values()) |b| {
                if (b.request.call.task) |t| if (t == task) return reject(name, "already running");
            }
            const live = try rt.liveState(a);
            const cx: StateCx = .{ .state = &live, .view = frame.view };
            if (!M.conditions.taskWhen(task, cx)) return reject(name, "not available in the current state");
            const op = toEnum(M.Operation, def.operation);
            const none: M.Context = .{};
            const params = typed.pickCase(M.OpParams, op, none) orelse
                return rt.broken(try a.print("the task {s} supplies no params for {t}", .{ def.name, op }));
            const box = try rt.newBox();
            var keep = false;
            defer if (!keep) rt.unref(box);
            const ba = box.arena.allocator();
            box.request.call = .{
                .op = op,
                .action = null,
                .payload = .{},
                .params = params,
                .view = frame.view,
                .stack = try rt.stackViews(ba),
                .task = task,
                .mode = .concurrent,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            const prepared = rt.app.vtable.prepare(ba, rt.app.ptr, call) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.settle(call, null, try internal(a, e));
            };
            switch (prepared) {
                .fail => |err| return rt.settle(call, null, try rt.checkError(op, err)),
                .none => return rt.settle(call, null, null),
                .request => |payload| {
                    if (try rt.requestError(op, payload)) |err| return rt.settle(call, null, err);
                    try rt.fillRequest(box, payload);
                    try rt.started.ensureUnusedCapacity(rt.gpa, 1);
                    try rt.background.put(rt.gpa, box.request.call.id, box);
                    keep = true;
                    rt.started.appendAssumeCapacity(box.request.call.id);
                    return rt.snapshot();
                },
            }
        }

        fn resolveInner(rt: *Self, request_id: u64, outcome: Outcome) Err!Event {
            _ = rt.cancelling.remove(request_id);
            const a = rt.scratch.allocator();
            if (rt.background.fetchOrderedRemove(request_id)) |entry| {
                const box = entry.value;
                defer rt.unref(box);
                const call = &box.request.call;
                return switch (outcome) {
                    .failure => |err| rt.settle(call, null, try rt.checkError(call.op, err)),
                    .result => |result| rt.settle(call, result, try rt.resultError(call.op, result)),
                };
            }
            const box = rt.pending orelse return rt.snapshot(); // late: a newer request replaced it
            if (box.request.call.id != request_id) return rt.snapshot();
            rt.pending = null;
            defer rt.unref(box);
            const call = &box.request.call;
            var err: ?OpError = switch (outcome) {
                .failure => |e| try rt.checkError(call.op, e),
                .result => |result| try rt.resultError(call.op, result),
            };
            if (err == null) {
                rt.app.vtable.apply(rt.app.ptr, call, outcome.result) catch |e| {
                    if (e == error.OutOfMemory) return error.OutOfMemory;
                    err = try internal(a, e);
                };
            }
            if (err) |e| return rt.onError(call.op, e, call, call.action, call.payload, box.context);
            if (box.request.call.mode == .detached) return rt.snapshot();
            const target = box.then_override orelse rt.machine.operations[@backingInt(call.op)].then;
            return rt.resolveTarget(target, call.action, call.payload, box.context, null);
        }

        /// Hands the outcome of a task or a concurrent operation to the app
        /// core. It never navigates.
        fn settle(rt: *Self, call: *const OpCall, result: ?M.Result, err_in: ?OpError) Err!Event {
            var err = err_in;
            if (err == null) {
                rt.app.vtable.apply(rt.app.ptr, call, result) catch |e| {
                    if (e == error.OutOfMemory) return error.OutOfMemory;
                    err = try internal(rt.scratch.allocator(), e);
                };
            }
            if (err) |e| {
                rt.app.vtable.applyError(rt.app.ptr, call, e) catch |hook_err| {
                    if (hook_err == error.OutOfMemory) return error.OutOfMemory;
                    const cause = try rt.scratch.allocator().print("applyError for {t}: {t}", .{ call.op, hook_err });
                    return rt.fail("Internal", cause);
                };
            }
            return rt.snapshot();
        }

        /// Follows the error route of `err`, whose name and cause are copied
        /// here, once. `call` is set if a request was made: the app core
        /// then hears of the error.
        fn onError(
            rt: *Self,
            op: M.Operation,
            err: OpError,
            call: ?*const OpCall,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
        ) Err!Event {
            const a = rt.scratch.allocator();
            rt.err = null; // it points into the arena
            _ = rt.err_arena.reset(.retain_capacity);
            rt.err = .{
                .name = try rt.err_arena.allocator().dupe(u8, err.name),
                .cause = try rt.err_arena.allocator().dupe(u8, err.cause),
            };
            if (call) |c| {
                rt.app.vtable.applyError(rt.app.ptr, c, err) catch |e| {
                    if (e == error.OutOfMemory) return error.OutOfMemory;
                    return rt.fail("Internal", try a.print("applyError for {t}: {t}", .{ op, e }));
                };
            }
            const next = errorRoute(rt.machine.operations[@backingInt(op)].errors, err.name) orelse
                errorRoute(rt.machine.errors, err.name) orelse
                return rt.fail(err.name, try a.print("{t}: {s} (no error route)", .{ op, err.cause }));
            return rt.resolveTarget(next, action, payload, context, null);
        }

        fn resolveTarget(
            rt: *Self,
            first: m.Target,
            action: ?M.Action,
            payload: M.Payload,
            context: M.Context,
            first_then: ?m.Target,
        ) Err!Event {
            const a = rt.scratch.allocator();
            var target = first;
            var then_override = first_then;
            // The count is the message's, not this call's: an error route can lead back here.
            while (rt.steps < max_steps) {
                rt.steps += 1;
                switch (target) {
                    .replace => |inner| {
                        if (rt.top()) |f| if (rt.machine.views[@backingInt(f.view)].kind != .main) try rt.pop();
                        target = inner.*;
                        continue;
                    },
                    .quit => {
                        rt.status = .finished;
                        return .finished;
                    },
                    .stay, .back, .home => {
                        if (rt.stack.items.len == 0)
                            return rt.fail("Machine.NoView", try a.print("'{t}' with no view open", .{target}));
                        if (target == .back and rt.stack.items.len > 1) try rt.pop();
                        while (target == .home and rt.stack.items.len > 1) try rt.pop();
                        return .{ .shown = try rt.makeShown() };
                    },
                    .view => |v| {
                        try rt.show(toEnum(M.View, v), context);
                        return .{ .shown = try rt.makeShown() };
                    },
                    .route => |r| {
                        const route = rt.machine.routes[r];
                        const live = try rt.liveState(a);
                        const cx: RouteCx = .{
                            .state = &live,
                            .view = if (rt.top()) |f| f.view else null,
                            .params = context,
                            .payload = payload,
                            .@"error" = rt.err,
                        };
                        target = for (route.cases, 0..) |c, i| {
                            if (M.conditions.routeCase(toEnum(M.Route, r), i, cx)) break c.do;
                        } else route.otherwise;
                        continue;
                    },
                    .operation => |o| {
                        const op = toEnum(M.Operation, o);
                        if (try rt.runOperation(op, action, payload, context, then_override)) |event| return event;
                        target = then_override orelse rt.machine.operations[o].then;
                        then_override = null;
                    },
                }
            }
            return rt.fail("Machine.Loop", try a.print("more than {d} steps without showing a view", .{max_steps}));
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
        ) Err!?Event {
            const a = rt.scratch.allocator();
            const def = &rt.machine.operations[@backingInt(op)];
            const mode = def.mode;
            const box = try rt.newBox();
            var keep = false;
            defer if (!keep) rt.unref(box);
            const ba = box.arena.allocator();
            // The one copy of the context and the payload: the call and the
            // request `prepare` builds may point into it.
            box.context = try typed.clone(ba, context);
            // The checker makes sure every way to an operation supplies its params.
            const params = typed.pickCase(M.OpParams, op, box.context) orelse
                return rt.broken(try a.print("{t} is called without a param it requires", .{op}));
            box.request.call = .{
                .op = op,
                .action = action,
                .payload = try typed.clone(ba, payload),
                .params = params,
                .view = if (rt.top()) |f| f.view else null,
                .stack = try rt.stackViews(ba),
                .mode = mode,
                .id = rt.next_id,
            };
            const call = &box.request.call;
            const prepared = rt.app.vtable.prepare(ba, rt.app.ptr, call) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                const event = try rt.onError(op, try internal(a, e), null, action, payload, context);
                return event;
            };
            switch (prepared) {
                .fail => |raised| return try rt.onError(op, try rt.checkError(op, raised), null, action, payload, context),
                .none => {
                    rt.app.vtable.apply(rt.app.ptr, call, null) catch |e| {
                        if (e == error.OutOfMemory) return error.OutOfMemory;
                        return try rt.onError(op, try internal(a, e), null, action, payload, context);
                    };
                    return null;
                },
                .request => |request_payload| {
                    if (try rt.requestError(op, request_payload)) |err|
                        return try rt.onError(op, err, call, action, payload, context);
                    if (mode != .concurrent) if (rt.pending) |p| {
                        const cause = try a.print("waiting for {t}", .{p.request.call.op});
                        const busy: OpError = .{ .name = "Busy", .cause = cause };
                        return try rt.onError(op, busy, call, action, payload, context);
                    };
                    try rt.fillRequest(box, request_payload);
                    try rt.started.ensureUnusedCapacity(rt.gpa, 1);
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
                            defer rt.unref(old);
                            const superseded: OpError = .{
                                .name = "Superseded",
                                .cause = try a.print("request {d} replaced it", .{box.request.call.id}),
                            };
                            rt.app.vtable.applyError(rt.app.ptr, &old.request.call, superseded) catch |e| {
                                if (e == error.OutOfMemory) return error.OutOfMemory;
                                return try rt.fail("Internal", try a.print("applyError for {t}: {t}", .{ op, e }));
                            };
                        }
                        try rt.background.put(rt.gpa, box.request.call.id, box);
                    } else {
                        box.then_override = then_override;
                        rt.pending = box;
                    }
                    keep = true;
                    rt.started.appendAssumeCapacity(box.request.call.id);
                    // The machine waits for a blocking request; any other continues at once.
                    return if (mode == .blocking) try rt.snapshot() else null;
                },
            }
        }

        // ---- views ----

        /// Opens `view` with the params it declares, taken from `context`.
        fn show(rt: *Self, view: M.View, context: M.Context) Err!void {
            // The checker makes sure every way to a view supplies its params.
            const params = typed.pickCase(M.ViewParams, view, context) orelse return rt.broken(
                try rt.scratch.allocator().print("{t} is opened without a param it requires", .{view}),
            );
            const kind = rt.machine.views[@backingInt(view)].kind;
            switch (kind) {
                .main => while (rt.stack.items.len != 0) try rt.pop(),
                .dialog => {
                    while (rt.top()) |f| {
                        if (rt.machine.views[@backingInt(f.view)].kind.rank() == 0) break;
                        try rt.pop();
                    }
                    if (rt.top()) |f| if (f.view == view) return;
                },
                .foldout, .popover, .menu => while (rt.top()) |f| {
                    if (rt.machine.views[@backingInt(f.view)].kind.rank() < kind.rank()) break;
                    try rt.pop();
                },
            }
            try rt.push(view, params);
        }

        fn push(rt: *Self, view: M.View, params: M.ViewParams) Err!void {
            const fb = try rt.gpa.create(FrameBox);
            fb.arena = .init(rt.gpa);
            {
                errdefer rt.freeFrame(fb);
                fb.frame = .{ .view = view, .params = try typed.clone(fb.arena.allocator(), params) };
                try rt.stack.append(rt.gpa, fb);
            }
            rt.revision += 1;
            try rt.hook("onOpen", rt.app.vtable.onOpen(rt.app.ptr, fb.frame));
        }

        /// Closes the top view. Its params stay until the next message
        /// begins: the context of the action that closed it may point into them.
        fn pop(rt: *Self) Err!void {
            try rt.closed.ensureUnusedCapacity(rt.gpa, 1);
            rt.revision += 1;
            const fb = rt.stack.pop().?;
            rt.closed.appendAssumeCapacity(fb);
            try rt.hook("onClose", rt.app.vtable.onClose(rt.app.ptr, fb.frame));
        }

        /// A view with `requires` is only shown while it holds; otherwise the
        /// machine goes where it says. Only the top view is checked, and not
        /// while the machine waits for a blocking request.
        fn leaveViewsThatLostTheirGround(rt: *Self) Err!void {
            const a = rt.scratch.allocator();
            for (0..max_steps) |_| {
                const frame = rt.top() orelse return;
                const requires = rt.machine.views[@backingInt(frame.view)].requires orelse return;
                if (rt.waiting() != null) return;
                const live = try rt.liveState(a);
                const cx: ViewCx = .{ .state = &live, .view = frame.view, .params = frame.params };
                if (M.conditions.requires(frame.view, cx)) return;
                if (requires.otherwise != .view and rt.stack.items.len == 1) return rt.broken(try a.print(
                    "the `requires` of {t} does not hold and no view is below it",
                    .{frame.view},
                ));
                switch (requires.otherwise) {
                    .back => try rt.pop(),
                    .home => while (rt.stack.items.len > 1) try rt.pop(),
                    .view => |v| try rt.show(toEnum(M.View, v), .{}),
                    else => unreachable, // the loader allows only back, home or a view
                }
            }
            return rt.broken(try a.print("more than {d} views in a row whose `requires` does not hold", .{max_steps}));
        }

        fn makeShown(rt: *Self) Err!*const Shown {
            try rt.leaveViewsThatLostTheirGround();
            _ = rt.shown_arena.reset(.retain_capacity);
            const a = rt.shown_arena.allocator();
            const frame = rt.top().?;
            const view_model = rt.app.vtable.viewModel(a, rt.app.ptr, frame) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.broken(try rt.scratch.allocator().print("viewModel: {t}", .{e}));
            };
            if (std.meta.activeTag(view_model) != frame.view) return rt.broken(try rt.scratch.allocator().print(
                "the view model of {t} is that of {t}",
                .{ frame.view, std.meta.activeTag(view_model) },
            ));
            const shown = try a.create(Shown);
            shown.* = .{
                .view = frame.view,
                .kind = rt.machine.views[@backingInt(frame.view)].kind,
                .params = frame.params,
                .stack = try rt.stackViews(a),
                .@"error" = rt.err,
                .view_model = view_model,
                .actions = try rt.available(a),
                .busy = if (rt.waiting()) |w| w.call.op else null,
                .running = try rt.runningList(a),
                .revision = rt.revision,
            };
            return shown;
        }

        fn snapshot(rt: *Self) Err!Event {
            switch (rt.status) {
                .failed => return .{ .failed = rt.failed },
                .finished => return .finished,
                .new, .running => {},
            }
            if (rt.stack.items.len == 0) {
                if (rt.pending != null) return .waiting;
                return rt.fail("Machine.NoView", "no view is open");
            }
            return .{ .shown = try rt.makeShown() };
        }

        // ---- availability ----

        fn available(rt: *Self, a: Allocator) Err![]const M.Action {
            if (rt.status != .running) return &.{};
            const frame = rt.top() orelse return &.{};
            const live = try rt.liveState(a);
            var out: std.ArrayList(M.Action) = .empty;
            for (rt.view_actions[@backingInt(frame.view)]) |*info| {
                if (try rt.unavailableReason(a, info, &live) == null) try out.append(a, info.action);
            }
            return out.items;
        }

        fn findAction(rt: *const Self, view: M.View, action: M.Action) ?*const ActionInfo {
            for (rt.view_actions[@backingInt(view)]) |*info| if (info.action == action) return info;
            return null;
        }

        /// Why an action can't run beside the request that holds the slot. The reason is allocated in `a`.
        fn busyReason(rt: *Self, a: Allocator, info: ?*const ActionInfo) Err!?[]const u8 {
            const p = rt.pending orelse return null;
            const blocked = if (rt.waiting() != null)
                info == null or info.?.def.do != .quit
            else
                info != null and info.?.exclusive;
            if (!blocked) return null;
            const reason = try a.print("busy: waiting for {t}", .{p.request.call.op});
            return reason;
        }

        /// Why an action of the top view can't run now, or null if it can. The reason is allocated in `a`.
        fn unavailableReason(rt: *Self, a: Allocator, info: *const ActionInfo, live_in: ?*const State) Err!?[]const u8 {
            if (try rt.busyReason(a, info)) |reason| return reason;
            const frame = rt.top().?;
            var fresh: State = undefined;
            const live = live_in orelse blk: {
                fresh = try rt.liveState(a);
                break :blk &fresh;
            };
            const cx: ViewCx = .{ .state = live, .view = frame.view, .params = frame.params };
            if (!M.conditions.when(info.source, info.index, cx)) return "not available in the current state";
            if (info.def.valid_form) {
                const form = rt.machine.views[@backingInt(frame.view)].form orelse return "the view has no form";
                if (!formValid(live, form)) {
                    const reason = try a.print("form {s} is not valid", .{rt.machine.form_names[form]});
                    return reason;
                }
            }
            return null;
        }

        /// Whether the live state publishes the form as valid. A form it doesn't publish is not.
        fn formValid(live: *const State, form: m.Index) bool {
            inline for (comptime M.machine.form_names, 0..) |name, i| {
                const path = &.{ "forms", name, "valid" };
                if (i == form) return condition.compare(path, .{ .boolean_equals = true }, live);
            }
            return false;
        }

        fn stale(rt: *Self, revision: ?u64) Allocator.Error!?[]const u8 {
            const r = revision orelse return null;
            if (r == rt.revision) return null;
            const a = rt.scratch.allocator();
            const reason = try a.print("stale: sent for revision {d}, now at {d}", .{ r, rt.revision });
            return reason;
        }

        fn reject(action: []const u8, reason: []const u8) Event {
            return .{ .rejected = .{ .action = action, .reason = reason } };
        }

        // ---- helpers ----

        fn fail(rt: *Self, name: []const u8, cause: []const u8) Allocator.Error!Event {
            const a = rt.arena.allocator();
            rt.failed = .{ .name = try a.dupe(u8, name), .cause = try a.dupe(u8, cause) };
            rt.status = .failed;
            return .{ .failed = rt.failed };
        }

        fn broken(rt: *Self, cause: []const u8) Broken {
            rt.broken_cause = cause;
            return error.Broken;
        }

        /// Calls an app-core hook that has no operation to route an error to.
        fn hook(rt: *Self, comptime name: []const u8, result: anyerror!void) Err!void {
            result catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.broken(try rt.scratch.allocator().print(name ++ ": {t}", .{e}));
            };
        }

        fn liveState(rt: *Self, a: Allocator) Err!State {
            return rt.app.vtable.state(a, rt.app.ptr) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.broken(try a.print("state: {t}", .{e}));
            };
        }

        /// The error `Internal` if `prepare` built the request of another operation.
        fn requestError(rt: *Self, op: M.Operation, request: M.Request) Allocator.Error!?OpError {
            const of = std.meta.activeTag(request);
            if (of == op) return null;
            const cause = try rt.scratch.allocator().print("{t} request is that of {t}", .{ op, of });
            return .{ .name = "Internal", .cause = cause };
        }

        /// The error `Internal` if a request was resolved with the result of another operation.
        fn resultError(rt: *Self, op: M.Operation, result: M.Result) Allocator.Error!?OpError {
            const of = std.meta.activeTag(result);
            if (of == op) return null;
            const cause = try rt.scratch.allocator().print("{t} result is that of {t}", .{ op, of });
            return .{ .name = "Internal", .cause = cause };
        }

        /// `err`, or the error `Internal` if it doesn't carry the data the
        /// machine declares for its name.
        fn checkError(rt: *Self, op: M.Operation, err: OpError) Allocator.Error!OpError {
            const a = rt.scratch.allocator();
            if (err.data) |data| {
                const of = @tagName(std.meta.activeTag(data));
                if (std.mem.eql(u8, of, err.name)) return err;
                const cause = try a.print("{t} {s}: its data is that of {s}", .{ op, err.name, of });
                return .{ .name = "Internal", .cause = cause };
            }
            for (rt.machine.error_data) |d| {
                if (std.mem.eql(u8, d.name, err.name)) break;
            } else return err;
            return .{ .name = "Internal", .cause = try a.print("{t} {s}: it has no data", .{ op, err.name }) };
        }

        fn inFlight(rt: *Self, request_id: u64) Error!?*const Request {
            if (rt.background.get(request_id)) |b| return &b.request;
            if (rt.pending) |p| if (p.request.call.id == request_id) return &p.request;
            if (request_id > 0 and request_id < rt.next_id) return null;
            return error.UnknownRequest;
        }

        fn runningList(rt: *Self, a: Allocator) Allocator.Error![]const Running {
            var out: std.ArrayList(Running) = .empty;
            if (rt.pending) |p| try out.append(a, rt.running(&p.request));
            for (rt.background.values()) |b| try out.append(a, rt.running(&b.request));
            return out.items;
        }

        fn running(rt: *Self, r: *const Request) Running {
            return .{
                .id = r.call.id,
                .op = r.call.op,
                .mode = r.call.mode,
                .task = r.call.task,
                .cancellable = r.cancellable,
                .cancelling = rt.cancelling.contains(r.call.id),
            };
        }

        fn stackViews(rt: *Self, a: Allocator) Allocator.Error![]const M.View {
            const views = try a.alloc(M.View, rt.stack.items.len);
            for (views, rt.stack.items) |*v, f| v.* = f.frame.view;
            return views;
        }

        fn newBox(rt: *Self) Allocator.Error!*Box {
            if (comptime !has_operations) unreachable;
            const box = try rt.gpa.create(Box);
            box.* = .{ .arena = .init(rt.gpa), .request = undefined };
            return box;
        }

        /// Completes the request of `box`, whose `call` is set.
        fn fillRequest(rt: *Self, box: *Box, payload: M.Request) Err!void {
            const call = &box.request.call;
            const subject = rt.app.vtable.subject(box.arena.allocator(), rt.app.ptr, call) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.broken(try rt.scratch.allocator().print("subject: {t}", .{e}));
            };
            if (std.meta.activeTag(subject) != call.op) return rt.broken(try rt.scratch.allocator().print(
                "the subject of {t} is that of {t}",
                .{ call.op, std.meta.activeTag(subject) },
            ));
            box.request.payload = payload;
            box.request.cancellable = rt.machine.operations[@backingInt(call.op)].cancellable;
            box.request.subject = subject;
            rt.next_id = call.id + 1;
        }

        fn boxOf(request: *const Request) *Box {
            if (comptime !has_operations) unreachable;
            const box: *const Box = @fieldParentPtr("request", request);
            return @constCast(box);
        }

        /// One holder of `box` lets go; the last one frees it.
        fn unref(rt: *Self, box: *Box) void {
            if (comptime !has_operations) unreachable;
            box.refs -= 1;
            if (box.refs != 0) return;
            box.arena.deinit();
            rt.gpa.destroy(box);
        }

        fn freeFrame(rt: *Self, fb: *FrameBox) void {
            fb.arena.deinit();
            rt.gpa.destroy(fb);
        }

        fn internal(a: Allocator, e: anyerror) Allocator.Error!OpError {
            return .{ .name = "Internal", .cause = try a.print("{t}", .{e}) };
        }

        /// What is wrong with `payload` as the payload of an action whose
        /// payload type is `schema`, or null.
        fn payloadProblem(a: Allocator, schema: ?m.Schema, payload: M.Payload) Allocator.Error!?[]const u8 {
            inline for (@typeInfo(M.Payload).@"struct".field_names) |name| {
                const set = @field(payload, name) != null;
                const declared = if (schema) |s| contains(s.properties, name) else false;
                if (set and !declared) {
                    const problem = try a.print("unexpected field \"{s}\"", .{name});
                    return problem;
                }
                if (!set and declared and contains(schema.?.required, name)) {
                    const problem = try a.print("missing \"{s}\"", .{name});
                    return problem;
                }
            }
            return null;
        }

        // ---- compiling ----

        fn compile(a: Allocator) ![]const []const ActionInfo {
            const view_actions = try a.alloc([]const ActionInfo, tables.views.len);
            for (view_actions, tables.views, 0..) |*out, v, vi| {
                var list: std.ArrayList(ActionInfo) = .empty;
                if (v.global) for (tables.global, 0..) |*g, i| try list.append(a, try actionInfo(a, g, null, i));
                for (v.actions, 0..) |*act, i| {
                    const info = try actionInfo(a, act, toEnum(M.View, vi), i);
                    for (list.items) |*existing| {
                        if (existing.action == info.action) {
                            existing.* = info;
                            break;
                        }
                    } else try list.append(a, info);
                }
                out.* = list.items;
            }
            return view_actions;
        }

        fn actionInfo(a: Allocator, act: *const m.Action, source: ?M.View, index: usize) !ActionInfo {
            var seen = try std.DynamicBitSetUnmanaged.initEmpty(a, tables.routes.len + tables.operations.len);
            return .{
                .action = toEnum(M.Action, act.action),
                .def = act,
                .source = source,
                .index = index,
                .exclusive = reachesExclusive(tables, act.do, act.then, &seen),
            };
        }
    };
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

/// The case `tag` of `U`, a union whose cases are all `void`.
fn voidCase(comptime U: type, tag: anytype) U {
    switch (tag) {
        inline else => |t| return @unionInit(U, @tagName(t), {}),
    }
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn errorRoute(routes: []const m.ErrorRoute, name: []const u8) ?m.Target {
    for (routes) |r| if (r.error_name) |n| if (std.mem.eql(u8, n, name)) return r.target;
    for (routes) |r| if (r.error_name == null) return r.target;
    return null;
}

/// Can resolving `target` start a blocking or detached operation before it
/// shows a view? Routes may take any case, and a concurrent operation
/// continues with its `then` at once.
fn reachesExclusive(
    machine: *const m.Machine,
    target: m.Target,
    then_override: ?m.Target,
    seen: *std.DynamicBitSetUnmanaged,
) bool {
    switch (target) {
        .replace => |inner| return reachesExclusive(machine, inner.*, then_override, seen),
        .back, .home, .stay, .quit, .view => return false,
        .route => |r| {
            if (seen.isSet(r)) return false;
            seen.set(r);
            const route = machine.routes[r];
            for (route.cases) |c| if (reachesExclusive(machine, c.do, then_override, seen)) return true;
            return reachesExclusive(machine, route.otherwise, then_override, seen);
        },
        .operation => |o| {
            if (seen.isSet(machine.routes.len + o)) return false;
            seen.set(machine.routes.len + o);
            const op = machine.operations[o];
            if (op.mode != .concurrent) return true;
            return reachesExclusive(machine, then_override orelse op.then, null, seen);
        },
    }
}
