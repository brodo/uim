//! The runtime: runs a `machine.Machine` against a project's `App`
//! (ui-machine-format.md, section 10). It is pure: it never does IO, and is
//! driven with `start`, `send`, `edit`, `resolve`, `progress`, `cancel`,
//! `notify`, `refresh` and `startTask`.
//!
//! Memory: an `Event` and everything it points to stay valid until the next
//! call that changes the runtime (every call except `takeStarted`, `cancel`
//! and the queries). Values the runtime hands to `App` hooks are valid only
//! during the hook; the hooks copy what they keep. Values a hook returns are
//! allocated with the allocator it is given.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const m = @import("machine.zig");
const json = @import("json.zig");
const condition = @import("condition.zig");
const load = @import("load.zig");

/// A message that takes more steps than this through routes, operations and
/// error routes without showing a view fails the machine.
pub const max_steps = 1000;

/// A failed operation. `name` selects the error route, e.g. "Git.MergeConflict".
/// `data` reaches `App.applyError`, e.g. the status a conflict left behind. If
/// the machine declares a schema for `name` in `errorData`, an error from an
/// executor or from `App.prepare` whose data doesn't match it becomes `Internal`.
pub const OpError = struct {
    name: []const u8,
    cause: []const u8 = "",
    data: Value = .null,
};

/// An open view and the params it holds.
pub const Frame = struct {
    view: m.Index,
    name: []const u8,
    params: Value,
};

/// The context of an operation: which one, the user action behind it, and
/// where it happened. For a background task `action` is null and `task` names
/// the task. `id` is the id of the request the call makes, if it makes one.
pub const OpCall = struct {
    op: m.Index,
    op_name: []const u8,
    action: ?[]const u8,
    payload: Value,
    params: Value,
    view: ?[]const u8,
    stack: []const []const u8,
    task: ?[]const u8 = null,
    mode: m.Mode,
    id: u64,
};

/// One effect request. `call` says which operation it is for, under which id
/// and in which mode. The app core builds `payload`; `subject` is what the
/// request acts on, as the app core named it. The runtime only passes it on.
pub const Request = struct {
    call: OpCall,
    payload: Value,
    cancellable: bool,
    subject: Value,

    /// The outcome never navigates: a concurrent operation, or a task.
    pub fn background(r: *const Request) bool {
        return r.call.mode == .concurrent;
    }
};

/// What `App.prepare` makes of an operation.
pub const Prepared = union(enum) {
    /// One effect request with this payload.
    request: Value,
    /// No IO needed; the runtime calls `App.apply` with a null result at once.
    none,
    /// Fail before any request, e.g. `Form.Invalid`.
    fail: OpError,
};

/// How a request ended.
pub const Outcome = union(enum) {
    result: Value,
    failure: OpError,
};

pub const ErrorInfo = struct { name: []const u8, cause: []const u8 };

pub const Running = struct {
    id: u64,
    op_name: []const u8,
    mode: m.Mode,
    /// The background task it belongs to, if any.
    task: ?[]const u8,
    cancellable: bool,
    cancelling: bool,
};

/// The top view changed, was shown again, or its data changed. Render
/// `view_model` and enable exactly `actions`. `busy` names the blocking
/// operation the machine waits for. `revision` changes whenever the view
/// stack changes; the shell passes it back with `send`, `edit` and `slice`.
pub const Shown = struct {
    view: []const u8,
    kind: m.Kind,
    params: Value,
    stack: []const []const u8,
    @"error": ?ErrorInfo,
    view_model: Value,
    actions: []const []const u8,
    busy: ?[]const u8,
    running: []const Running,
    revision: u64,
};

/// An action, edit or task was refused and nothing ran. `shown` is the last view shown.
pub const Rejected = struct {
    action: []const u8,
    reason: []const u8,
    shown: ?*const Shown,
};

/// The machine is broken: a bug, not a user error. Every later message returns it again.
pub const Failed = struct {
    name: []const u8,
    cause: []const u8,
};

pub const Event = union(enum) {
    shown: *const Shown,
    /// Run the request and report back with `resolve`. Returned for blocking operations and tasks.
    requested: *const Request,
    rejected: Rejected,
    finished,
    failed: Failed,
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
    /// `slice` for a list the top view's view model doesn't have. The app
    /// core's `slice` hook returns it; the machine doesn't change.
    NoSuchList,
};

/// The project-specific, side-effect-free part of the core. Build one with
/// `App.of(&impl)`; every hook the implementation doesn't declare has a
/// default. A hook error in `prepare`, `apply` or `applyError` is the error
/// `Internal` of that operation; in any other hook it fails the machine.
pub const App = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        state: *const fn (Allocator, *anyopaque) anyerror!Value,
        prepare: *const fn (Allocator, *anyopaque, *const OpCall) anyerror!Prepared,
        subject: *const fn (Allocator, *anyopaque, *const OpCall) anyerror!Value,
        apply: *const fn (*anyopaque, *const OpCall, Value) anyerror!void,
        applyError: *const fn (*anyopaque, *const OpCall, OpError) anyerror!void,
        onProgress: *const fn (*anyopaque, *const OpCall, Value) anyerror!void,
        viewModel: *const fn (Allocator, *anyopaque, Frame) anyerror!Value,
        slice: *const fn (Allocator, *anyopaque, Frame, []const u8, usize, usize) anyerror!Value,
        edit: *const fn (*anyopaque, []const u8, Value) anyerror!void,
        onOpen: *const fn (*anyopaque, Frame) anyerror!void,
        onClose: *const fn (*anyopaque, Frame) anyerror!void,
        onExternal: *const fn (*anyopaque, []const u8, Value) anyerror!void,
    };

    /// Wraps a pointer to an implementation. It may declare any of:
    /// - `state(arena) !Value`: the live state the conditions read. Default: `{}`.
    /// - `prepare(arena, call) !Prepared`: the request for an operation. Default: an empty request.
    /// - `subject(arena, call) !Value`: what the request acts on. Default: null.
    /// - `apply(call, result) !void`, `applyError(call, err) !void`: the reducers.
    /// - `onProgress(call, data) !void`, `edit(form, fields) !void`, `onExternal(kind, data) !void`.
    /// - `viewModel(arena, frame) !Value`: what the shell renders. Default: `{}`.
    /// - `slice(arena, frame, list, offset, limit) !Value`: a window of a long list, or
    ///   `error.NoSuchList` if the view has no such list. Default: `error.NoSuchList`.
    /// - `onOpen(frame) !void`, `onClose(frame) !void`: set up and discard per-view state.
    pub fn of(impl: anytype) App {
        const T = @typeInfo(@TypeOf(impl)).pointer.child;
        const Wrap = struct {
            fn self(p: *anyopaque) *T {
                return @ptrCast(@alignCast(p));
            }
            fn state(a: Allocator, p: *anyopaque) anyerror!Value {
                return if (@hasDecl(T, "state")) self(p).state(a) else json.emptyObject();
            }
            fn prepare(a: Allocator, p: *anyopaque, call: *const OpCall) anyerror!Prepared {
                return if (@hasDecl(T, "prepare")) self(p).prepare(a, call) else .{ .request = json.emptyObject() };
            }
            fn subject(a: Allocator, p: *anyopaque, call: *const OpCall) anyerror!Value {
                return if (@hasDecl(T, "subject")) self(p).subject(a, call) else .null;
            }
            fn apply(p: *anyopaque, call: *const OpCall, result: Value) anyerror!void {
                if (@hasDecl(T, "apply")) return self(p).apply(call, result);
            }
            fn applyError(p: *anyopaque, call: *const OpCall, err: OpError) anyerror!void {
                if (@hasDecl(T, "applyError")) return self(p).applyError(call, err);
            }
            fn onProgress(p: *anyopaque, call: *const OpCall, data: Value) anyerror!void {
                if (@hasDecl(T, "onProgress")) return self(p).onProgress(call, data);
            }
            fn viewModel(a: Allocator, p: *anyopaque, frame: Frame) anyerror!Value {
                return if (@hasDecl(T, "viewModel")) self(p).viewModel(a, frame) else json.emptyObject();
            }
            fn slice(a: Allocator, p: *anyopaque, frame: Frame, list: []const u8, offset: usize, limit: usize) !Value {
                return if (@hasDecl(T, "slice")) self(p).slice(a, frame, list, offset, limit) else error.NoSuchList;
            }
            fn edit(p: *anyopaque, form: []const u8, fields: Value) anyerror!void {
                if (@hasDecl(T, "edit")) return self(p).edit(form, fields);
            }
            fn onOpen(p: *anyopaque, frame: Frame) anyerror!void {
                if (@hasDecl(T, "onOpen")) return self(p).onOpen(frame);
            }
            fn onClose(p: *anyopaque, frame: Frame) anyerror!void {
                if (@hasDecl(T, "onClose")) return self(p).onClose(frame);
            }
            fn onExternal(p: *anyopaque, kind: []const u8, data: Value) anyerror!void {
                if (@hasDecl(T, "onExternal")) return self(p).onExternal(kind, data);
            }
            const vtable: VTable = .{
                .state = state,
                .prepare = prepare,
                .subject = subject,
                .apply = apply,
                .applyError = applyError,
                .onProgress = onProgress,
                .viewModel = viewModel,
                .slice = slice,
                .edit = edit,
                .onOpen = onOpen,
                .onClose = onClose,
                .onExternal = onExternal,
            };
        };
        return .{ .ptr = impl, .vtable = &Wrap.vtable };
    }
};

pub const Options = struct {
    /// Check what the app core builds against the machine's schemas: the live
    /// state each time it is read, every view model, the items `slice`
    /// returns and the subject of every request. On in debug builds unless set.
    check_app: bool = builtin.mode == .debug,
};

/// An action as the runtime looks it up: compiled once per view.
const ActionInfo = struct {
    name: []const u8,
    def: *const m.Action,
    /// The payload as an object schema.
    payload: Value,
    /// The action's constant params, or an empty object.
    params: Value,
    /// Could it start a blocking or detached operation before a view is shown?
    exclusive: bool,
};

const Compiled = struct {
    /// `{"$defs": …}`: the root that `$ref`s outside the state schema resolve against.
    doc: Value,
    state_schema: Value,
    view_actions: []const []const ActionInfo,
    view_params: []const Value,
    op_params: []const Value,
    op_request: []const ?Value,
    op_result: []const ?Value,
    /// By `Machine.error_data`.
    error_data: []const Value,
    /// By view: the view model as an object schema.
    view_models: []const Value,
    /// By view, then by list as in `View.lists`.
    list_items: []const []const Value,
    /// By operation; `{"type": "null"}` for one without `subject`.
    op_subject: []const Value,
    /// By `Machine.notifications`.
    notifications: []const Value,
    /// By form: the fields as an object schema.
    form_fields: []const Value,
};

/// A request in flight, with what the machine needs when it ends.
const Box = struct {
    arena: ArenaAllocator,
    request: Request,
    then_override: ?m.Target = null,
    action: ?[]const u8 = null,
    payload: Value = .null,
    params: Value = .null,
};

const FrameBox = struct {
    arena: ArenaAllocator,
    frame: Frame,
};

/// The app core broke its contract where no operation can take the blame.
const Broken = error{Broken};

/// Which side of an operation a schema describes.
const Side = enum { request, result };
const Err = Allocator.Error || Broken;

pub const Runtime = struct {
    gpa: Allocator,
    machine: *const m.Machine,
    app: App,
    options: Options,
    /// Compiled tables and the failure, for the runtime's lifetime.
    arena: ArenaAllocator,
    compiled: Compiled,
    stack: std.ArrayList(*FrameBox) = .empty,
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
    shown_arenas: [2]ArenaAllocator,
    shown_index: u1 = 0,
    last_shown: ?*const Shown = null,
    /// Holds the event of the current message; reset when the next one starts.
    scratch: ArenaAllocator,
    /// Holds query results; reset with each query.
    query: ArenaAllocator,
    broken_cause: []const u8 = "",
    /// Steps the current message has taken in `resolveTarget`.
    steps: usize = 0,

    /// Creates a runtime for `machine`, which must outlive it.
    pub fn create(gpa: Allocator, machine: *const m.Machine, app: App, options: Options) !*Runtime {
        const rt = try gpa.create(Runtime);
        errdefer gpa.destroy(rt);
        rt.* = .{
            .gpa = gpa,
            .machine = machine,
            .app = app,
            .options = options,
            .arena = .init(gpa),
            .compiled = undefined,
            .err_arena = .init(gpa),
            .shown_arenas = .{ .init(gpa), .init(gpa) },
            .scratch = .init(gpa),
            .query = .init(gpa),
        };
        errdefer rt.arena.deinit();
        rt.compiled = try compile(rt.arena.allocator(), machine);
        return rt;
    }

    pub fn destroy(rt: *Runtime) void {
        for (rt.stack.items) |f| rt.freeFrame(f);
        rt.stack.deinit(rt.gpa);
        if (rt.pending) |b| rt.freeBox(b);
        for (rt.background.values()) |b| rt.freeBox(b);
        rt.background.deinit(rt.gpa);
        rt.cancelling.deinit(rt.gpa);
        rt.started.deinit(rt.gpa);
        rt.arena.deinit();
        rt.err_arena.deinit();
        for (&rt.shown_arenas) |*a| a.deinit();
        rt.scratch.deinit();
        rt.query.deinit();
        const gpa = rt.gpa;
        gpa.destroy(rt);
    }

    // ---- public API ----

    /// Begins the session at the machine's `start`.
    pub fn start(rt: *Runtime) Error!Event {
        if (rt.status != .new) return error.AlreadyStarted;
        rt.status = .running;
        rt.begin();
        return rt.guard(rt.resolveTarget(rt.machine.start, null, json.emptyObject(), json.emptyObject(), null));
    }

    /// How many views are open.
    pub fn depth(rt: *const Runtime) usize {
        return rt.stack.items.len;
    }

    /// The open view at `index`, counted from the bottom of the stack.
    pub fn frameAt(rt: *const Runtime, index: usize) Frame {
        return rt.stack.items[index].frame;
    }

    /// The top view, if a view is open.
    pub fn top(rt: *const Runtime) ?Frame {
        if (rt.stack.items.len == 0) return null;
        return rt.stack.items[rt.stack.items.len - 1].frame;
    }

    /// The blocking request the machine waits for, if any.
    pub fn waiting(rt: *const Runtime) ?*const Request {
        const p = rt.pending orelse return null;
        return if (p.request.call.mode == .blocking) &p.request else null;
    }

    /// Is the request still in flight? False once it was resolved or replaced,
    /// and outside a running session.
    pub fn isInFlight(rt: *const Runtime, request_id: u64) bool {
        if (rt.status != .running) return false;
        if (rt.background.contains(request_id)) return true;
        return if (rt.pending) |p| p.request.call.id == request_id else false;
    }

    /// Delivers a user action. `revision` is that of the `Shown` event the
    /// user acted on; an action sent for an older view stack is rejected as stale.
    pub fn send(rt: *Runtime, action: []const u8, payload: ?Value, revision: ?u64) Error!Event {
        if (rt.status == .failed) return .{ .failed = rt.failed };
        if (rt.status != .running) return error.NotRunning;
        rt.begin();
        return rt.guard(rt.sendInner(action, payload orelse json.emptyObject(), revision));
    }

    /// Starts a background task (the host calls this, e.g. from a timer).
    pub fn startTask(rt: *Runtime, task: m.Index) Error!Event {
        if (rt.status == .failed) return .{ .failed = rt.failed };
        if (rt.status != .running) return error.NotRunning;
        rt.begin();
        return rt.guard(rt.startTaskInner(task));
    }

    /// Reports the outcome of a request in flight. A late outcome, for a
    /// request a newer one replaced, is ignored.
    pub fn resolve(rt: *Runtime, request_id: u64, outcome: Outcome) Error!Event {
        if (rt.status == .failed) return .{ .failed = rt.failed };
        if (rt.status == .finished) return .finished;
        _ = try rt.inFlight(request_id);
        rt.begin();
        return rt.guard(rt.resolveInner(request_id, outcome));
    }

    /// A request in flight reports progress. Returns a fresh `Shown`.
    pub fn progress(rt: *Runtime, request_id: u64, data: Value) Error!Event {
        if (try rt.gate()) |ev| return ev;
        rt.begin();
        const request = try rt.inFlight(request_id);
        return rt.guard(blk: {
            if (request) |r|
                rt.hook("onProgress", rt.app.vtable.onProgress(rt.app.ptr, &r.call, data)) catch |e| break :blk e;
            break :blk rt.snapshot();
        });
    }

    /// Asks to cancel a request in flight. Returns the request; the host tells
    /// its executor, which then resolves it with the error `Cancelled` (or a
    /// result, if it was too late). Null if it is no longer in flight.
    pub fn cancel(rt: *Runtime, request_id: u64) Error!?*const Request {
        const request = try rt.inFlight(request_id) orelse return null;
        if (!request.cancellable) return error.NotCancellable;
        try rt.cancelling.put(rt.gpa, request_id, {});
        return request;
    }

    /// Reports a change from outside, such as a file watcher. Returns a fresh `Shown`.
    /// A kind the machine doesn't declare, or data that doesn't match the
    /// schema of its kind, is rejected.
    pub fn notify(rt: *Runtime, kind: []const u8, data: Value) Error!Event {
        if (try rt.gate()) |ev| return ev;
        rt.begin();
        const a = rt.scratch.allocator();
        const index = for (rt.machine.notifications, 0..) |n, i| {
            if (std.mem.eql(u8, n.kind, kind)) break i;
        } else return rt.reject(try a.print("notify:{s}", .{kind}), "the machine declares no such notification");
        var problems: json.Problems = .{ .arena = a };
        try json.validate(&problems, rt.compiled.notifications[index], data, rt.compiled.doc, "data");
        if (!problems.ok()) {
            const reason = try a.print("invalid data: {s}", .{try problems.summary(3)});
            return rt.reject(try a.print("notify:{s}", .{kind}), reason);
        }
        return rt.guard(blk: {
            rt.hook("onExternal", rt.app.vtable.onExternal(rt.app.ptr, kind, data)) catch |e| break :blk e;
            break :blk rt.snapshot();
        });
    }

    /// Shows the top view again.
    pub fn refresh(rt: *Runtime) Error!Event {
        if (try rt.gate()) |ev| return ev;
        rt.begin();
        return rt.guard(rt.snapshot());
    }

    /// Reports edited form fields (not an action: nothing navigates). Rejected
    /// if stale, no open view has the form, or the fields don't match the
    /// form's schema.
    pub fn edit(rt: *Runtime, form: []const u8, fields: Value, revision: ?u64) Error!Event {
        if (try rt.gate()) |ev| return ev;
        rt.begin();
        const a = rt.scratch.allocator();
        const name = try a.print("edit:{s}", .{form});
        if (try rt.stale(revision)) |reason| return rt.reject(name, reason);
        const open = for (rt.stack.items) |f| {
            const form_index = rt.machine.views[f.frame.view].form orelse continue;
            if (std.mem.eql(u8, rt.machine.form_names[form_index], form)) break form_index;
        } else null;
        const index = open orelse return rt.reject(name, try a.print("no open view has the form {s}", .{form}));
        var problems: json.Problems = .{ .arena = a };
        try json.validate(&problems, rt.compiled.form_fields[index], fields, rt.compiled.doc, "fields");
        if (!problems.ok()) return rt.reject(name, try a.print("invalid fields: {s}", .{try problems.summary(3)}));
        return rt.guard(blk: {
            rt.hook("edit", rt.app.vtable.edit(rt.app.ptr, form, fields)) catch |e| break :blk e;
            break :blk rt.snapshot();
        });
    }

    /// The items of a window into a long list of the top view's view model,
    /// as a JSON array. Null if the request is stale. `error.NoSuchList` if
    /// the top view declares no such list, or the app core has none; any
    /// other error of the hook fails the machine, and so does a hook that
    /// returns anything but an array.
    pub fn slice(rt: *Runtime, list: []const u8, offset: usize, limit: usize, revision: ?u64) Error!?Value {
        if (revision != null and revision.? != rt.revision) return null;
        if (rt.status != .running) return null;
        const frame = rt.top() orelse return null;
        const index = for (rt.machine.views[frame.view].lists, 0..) |l, i| {
            if (std.mem.eql(u8, l.name, list)) break i;
        } else return error.NoSuchList;
        _ = rt.query.reset(.retain_capacity);
        const a = rt.query.allocator();
        const items = rt.app.vtable.slice(a, rt.app.ptr, frame, list, offset, limit) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            if (e == error.NoSuchList) return error.NoSuchList;
            _ = try rt.fail("Internal", try rt.scratch.allocator().print("slice: {t}", .{e}));
            return null;
        };
        if (items != .array) {
            _ = try rt.fail("Internal", try rt.scratch.allocator().print("slice: {s} is not an array", .{list}));
            return null;
        }
        if (rt.options.check_app) {
            var problems: json.Problems = .{ .arena = a };
            const schema = rt.compiled.list_items[frame.view][index];
            for (items.array.items) |item| try json.validate(&problems, schema, item, rt.compiled.doc, "item");
            if (!problems.ok()) {
                _ = try rt.fail("Internal", try rt.scratch.allocator().print(
                    "slice: an item of {s} in {s} does not match its schema: {s}",
                    .{ list, frame.name, try problems.summary(3) },
                ));
                return null;
            }
        }
        return items;
    }

    /// The detached and concurrent requests started since the last call that
    /// are still in flight. The driver runs them like a `Requested` one.
    pub fn takeStarted(rt: *Runtime) Error![]const *const Request {
        var out: std.ArrayList(*const Request) = .empty;
        for (rt.started.items) |id| {
            if (rt.background.get(id)) |b| {
                try out.append(rt.scratch.allocator(), &b.request);
            } else if (rt.pending) |p| if (p.request.call.id == id) try out.append(rt.scratch.allocator(), &p.request);
        }
        rt.started.clearRetainingCapacity();
        return out.items;
    }

    /// The actions available in the top view.
    pub fn availableActions(rt: *Runtime) Error![]const []const u8 {
        _ = rt.query.reset(.retain_capacity);
        return rt.available(rt.query.allocator()) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Broken => {
                _ = try rt.fail("Internal", rt.broken_cause);
                return &.{};
            },
        };
    }

    pub fn isAvailable(rt: *Runtime, action: []const u8) Error!bool {
        for (try rt.availableActions()) |a| if (std.mem.eql(u8, a, action)) return true;
        return false;
    }

    /// The names of the machine's invariants that don't hold right now.
    pub fn violatedInvariants(rt: *Runtime) Error![]const []const u8 {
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
        var out: std.ArrayList([]const u8) = .empty;
        for (rt.machine.invariants) |inv| {
            if (!condition.evaluate(inv.holds, .{ .live = live, .view = .{ .string = frame.name } }))
                try out.append(a, inv.name);
        }
        return out.items;
    }

    // ---- message handling ----

    /// What `progress`, `notify`, `refresh` and `edit` return without doing
    /// anything, or null while the session runs.
    fn gate(rt: *const Runtime) Error!?Event {
        return switch (rt.status) {
            .new => error.NotRunning,
            .running => null,
            .finished => .finished,
            .failed => .{ .failed = rt.failed },
        };
    }

    fn begin(rt: *Runtime) void {
        _ = rt.scratch.reset(.retain_capacity);
        rt.steps = 0;
    }

    /// A broken app core fails the machine.
    fn guard(rt: *Runtime, result: Err!Event) Allocator.Error!Event {
        return result catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Broken => rt.fail("Internal", rt.broken_cause),
        };
    }

    fn sendInner(rt: *Runtime, action: []const u8, payload: Value, revision: ?u64) Err!Event {
        if (try rt.stale(revision)) |reason| return rt.reject(action, reason);
        const frame = rt.top() orelse return rt.reject(action, "no view is open yet");
        const info = rt.findAction(frame.view, action);
        const a = rt.scratch.allocator();
        if (try rt.busyReason(a, info)) |reason| return rt.reject(action, reason);
        if (info == null) return rt.reject(action, try a.print("{s} has no action '{s}'", .{ frame.name, action }));
        if (try rt.unavailableReason(a, info.?, null)) |reason| return rt.reject(action, reason);
        var problems: json.Problems = .{ .arena = a };
        try json.validate(&problems, info.?.payload, payload, rt.compiled.doc, "payload");
        if (!problems.ok()) return rt.reject(action, try a.print("invalid payload: {s}", .{try problems.summary(100)}));

        rt.clearError();
        const merged = try merge(a, &.{ info.?.params, payload });
        // The top view may close while the action resolves, so its params are copied.
        const top_params = try json.clone(a, frame.params);
        var kept: ObjectMap = .empty;
        if (top_params == .object) for (top_params.object.keys(), top_params.object.values()) |k, v| {
            for (info.?.def.drop) |d| {
                if (std.mem.eql(u8, d, k)) break;
            } else try kept.put(a, k, v);
        };
        const params = try merge(a, &.{ .{ .object = kept }, merged });
        return rt.resolveTarget(info.?.def.do, info.?.name, merged, params, info.?.def.then);
    }

    fn startTaskInner(rt: *Runtime, task_index: m.Index) Err!Event {
        const task = &rt.machine.tasks[task_index];
        const a = rt.scratch.allocator();
        const name = try a.print("task:{s}", .{task.name});
        const frame = rt.top() orelse return rt.reject(name, "no view is open yet");
        for (rt.background.values()) |b| {
            if (b.request.call.task) |t| if (std.mem.eql(u8, t, task.name)) return rt.reject(name, "already running");
        }
        if (task.when) |when| {
            const ctx: condition.Context = .{ .live = try rt.liveState(a), .view = .{ .string = frame.name } };
            if (!condition.evaluate(when, ctx)) return rt.reject(name, "not available in the current state");
        }
        const op = task.operation;
        const box = try rt.newBox();
        var keep = false;
        defer if (!keep) rt.freeBox(box);
        const ba = box.arena.allocator();
        box.request.call = .{
            .op = op,
            .op_name = rt.machine.operations[op].name,
            .action = null,
            .payload = json.emptyObject(),
            .params = json.emptyObject(),
            .view = frame.name,
            .stack = try rt.stackNames(ba),
            .task = task.name,
            .mode = .concurrent,
            .id = rt.next_id,
        };
        const call = &box.request.call;
        const prepared = rt.app.vtable.prepare(ba, rt.app.ptr, call) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return rt.settle(call, .null, try internal(a, e));
        };
        switch (prepared) {
            .fail => |err| return rt.settle(call, .null, try rt.checkError(op, err)),
            .none => return rt.settle(call, .null, null),
            .request => |payload| {
                if (try rt.checkIo(.request, op, payload)) |err| return rt.settle(call, .null, err);
                try rt.fillRequest(box, payload);
                try rt.background.put(rt.gpa, box.request.call.id, box);
                keep = true;
                return .{ .requested = &box.request };
            },
        }
    }

    fn resolveInner(rt: *Runtime, request_id: u64, outcome: Outcome) Err!Event {
        _ = rt.cancelling.remove(request_id);
        const a = rt.scratch.allocator();
        if (rt.background.fetchOrderedRemove(request_id)) |entry| {
            const box = entry.value;
            defer rt.freeBox(box);
            const call = &box.request.call;
            return switch (outcome) {
                .failure => |err| rt.settle(call, .null, try rt.checkError(call.op, err)),
                .result => |result| rt.settle(call, result, try rt.checkIo(.result, call.op, result)),
            };
        }
        const box = rt.pending orelse return rt.snapshot(); // late: a newer request replaced it
        if (box.request.call.id != request_id) return rt.snapshot();
        rt.pending = null;
        defer rt.freeBox(box);
        const call = &box.request.call;
        var err: ?OpError = switch (outcome) {
            .failure => |e| try rt.checkError(call.op, e),
            .result => |result| try rt.checkIo(.result, call.op, result),
        };
        if (err == null) {
            rt.app.vtable.apply(rt.app.ptr, call, outcome.result) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                err = try internal(a, e);
            };
        }
        if (err) |e| return rt.onError(call.op, e, call, box.action, box.payload, box.params);
        if (box.request.call.mode == .detached) return rt.snapshot();
        const target = box.then_override orelse rt.machine.operations[call.op].then;
        return rt.resolveTarget(target, box.action, box.payload, box.params, null);
    }

    /// Hands the outcome of a task or a concurrent operation to the app core.
    /// It never navigates.
    fn settle(rt: *Runtime, call: *const OpCall, result: Value, err_in: ?OpError) Err!Event {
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
                const cause = try rt.scratch.allocator().print("applyError for {s}: {t}", .{ call.op_name, hook_err });
                return rt.fail("Internal", cause);
            };
        }
        return rt.snapshot();
    }

    fn onError(
        rt: *Runtime,
        op: m.Index,
        err: OpError,
        call: ?*const OpCall,
        action: ?[]const u8,
        payload: Value,
        params: Value,
    ) Err!Event {
        const a = rt.scratch.allocator();
        rt.err = null; // it points into the arena
        _ = rt.err_arena.reset(.retain_capacity);
        rt.err = .{
            .name = try rt.err_arena.allocator().dupe(u8, err.name),
            .cause = try rt.err_arena.allocator().dupe(u8, err.cause),
        };
        const op_name = rt.machine.operations[op].name;
        if (call) |c| {
            rt.app.vtable.applyError(rt.app.ptr, c, err) catch |e| {
                if (e == error.OutOfMemory) return error.OutOfMemory;
                return rt.fail("Internal", try a.print("applyError for {s}: {t}", .{ op_name, e }));
            };
        }
        const next = errorRoute(rt.machine.operations[op].errors, err.name) orelse
            errorRoute(rt.machine.errors, err.name) orelse
            return rt.fail(err.name, try a.print("{s}: {s} (no error route)", .{ op_name, err.cause }));
        return rt.resolveTarget(next, action, payload, params, null);
    }

    fn resolveTarget(
        rt: *Runtime,
        first: m.Target,
        action: ?[]const u8,
        payload: Value,
        params: Value,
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
                    if (rt.top()) |f| if (rt.machine.views[f.view].kind != .main) try rt.pop();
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
                    if (try rt.show(v, params)) |problem| return rt.fail("Machine.Params", problem);
                    return .{ .shown = try rt.makeShown() };
                },
                .route => |r| {
                    const route = rt.machine.routes[r];
                    const ctx: condition.Context = .{
                        .live = try rt.liveState(a),
                        .view = if (rt.top()) |f| .{ .string = f.name } else .null,
                        .params = params,
                        .payload = payload,
                        .@"error" = try rt.errorValue(a),
                    };
                    target = for (route.cases) |c| {
                        if (condition.evaluate(c.when, ctx)) break c.do;
                    } else route.otherwise;
                    continue;
                },
                .operation => |op| {
                    if (try rt.runOperation(op, action, payload, params, then_override)) |event| return event;
                    target = then_override orelse rt.machine.operations[op].then;
                    then_override = null;
                },
            }
        }
        return rt.fail("Machine.Loop", try a.print("more than {d} steps without showing a view", .{max_steps}));
    }

    /// Runs an operation. Returns the event to stop at, or null to continue with its `then`.
    fn runOperation(
        rt: *Runtime,
        op: m.Index,
        action: ?[]const u8,
        payload: Value,
        params: Value,
        then_override: ?m.Target,
    ) Err!?Event {
        const a = rt.scratch.allocator();
        const def = &rt.machine.operations[op];
        var problems: json.Problems = .{ .arena = a };
        const scoped = try rt.scope(&problems, rt.compiled.op_params[op], params);
        if (!problems.ok()) {
            const cause = try a.print("{s} params: {s}", .{ def.name, try problems.summary(3) });
            const event = try rt.onError(op, .{ .name = "Internal", .cause = cause }, null, action, payload, params);
            return event;
        }
        const mode = def.mode;
        const box = try rt.newBox();
        var keep = false;
        defer if (!keep) rt.freeBox(box);
        const ba = box.arena.allocator();
        box.request.call = .{
            .op = op,
            .op_name = def.name,
            .action = action,
            .payload = try json.clone(ba, payload),
            .params = try json.clone(ba, scoped),
            .view = if (rt.top()) |f| f.name else null,
            .stack = try rt.stackNames(ba),
            .mode = mode,
            .id = rt.next_id,
        };
        const call = &box.request.call;
        const prepared = rt.app.vtable.prepare(ba, rt.app.ptr, call) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            const event = try rt.onError(op, try internal(a, e), null, action, payload, params);
            return event;
        };
        switch (prepared) {
            .fail => |raised| {
                const err = try rt.checkError(op, raised);
                const copy: OpError = .{ .name = try a.dupe(u8, err.name), .cause = try a.dupe(u8, err.cause) };
                return try rt.onError(op, copy, null, action, payload, params);
            },
            .none => {
                rt.app.vtable.apply(rt.app.ptr, call, .null) catch |e| {
                    if (e == error.OutOfMemory) return error.OutOfMemory;
                    return try rt.onError(op, try internal(a, e), null, action, payload, params);
                };
                return null;
            },
            .request => |request_payload| {
                if (try rt.checkIo(.request, op, request_payload)) |err|
                    return try rt.onError(op, err, call, action, payload, params);
                if (mode != .concurrent) if (rt.pending) |p| {
                    const cause = try a.print("waiting for {s}", .{p.request.call.op_name});
                    const busy: OpError = .{ .name = "Busy", .cause = cause };
                    return try rt.onError(op, busy, call, action, payload, params);
                };
                try rt.fillRequest(box, request_payload);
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
                            .name = "Superseded",
                            .cause = try a.print("request {d} replaced it", .{box.request.call.id}),
                        };
                        rt.app.vtable.applyError(rt.app.ptr, &old.request.call, superseded) catch |e| {
                            if (e == error.OutOfMemory) return error.OutOfMemory;
                            return try rt.fail("Internal", try a.print("applyError for {s}: {t}", .{ def.name, e }));
                        };
                    }
                    try rt.background.put(rt.gpa, box.request.call.id, box);
                } else {
                    box.then_override = then_override;
                    box.action = action;
                    box.payload = try json.clone(ba, payload);
                    box.params = try json.clone(ba, params);
                    rt.pending = box;
                }
                keep = true;
                if (mode == .blocking) return .{ .requested = &box.request };
                try rt.started.append(rt.gpa, box.request.call.id);
                return null;
            },
        }
    }

    // ---- views ----

    /// Opens `view` with the params it declares, taken from `context`. Returns a problem, or null.
    fn show(rt: *Runtime, view: m.Index, context: Value) Err!?[]const u8 {
        const a = rt.scratch.allocator();
        var problems: json.Problems = .{ .arena = a };
        const params = try rt.scope(&problems, rt.compiled.view_params[view], context);
        if (!problems.ok()) {
            const problem = try a.print("{s}: {s}", .{ rt.machine.views[view].name, try problems.summary(3) });
            return problem;
        }
        const kind = rt.machine.views[view].kind;
        switch (kind) {
            .main => while (rt.stack.items.len != 0) try rt.pop(),
            .dialog => {
                while (rt.top()) |f| {
                    if (rt.machine.views[f.view].kind.rank() == 0) break;
                    try rt.pop();
                }
                if (rt.top()) |f| if (f.view == view) return null;
            },
            .foldout, .popover, .menu => while (rt.top()) |f| {
                if (rt.machine.views[f.view].kind.rank() < kind.rank()) break;
                try rt.pop();
            },
        }
        try rt.push(view, params);
        return null;
    }

    fn push(rt: *Runtime, view: m.Index, params: Value) Err!void {
        const fb = try rt.gpa.create(FrameBox);
        fb.arena = .init(rt.gpa);
        {
            errdefer rt.freeFrame(fb);
            const cloned = try json.clone(fb.arena.allocator(), params);
            fb.frame = .{ .view = view, .name = rt.machine.views[view].name, .params = cloned };
            try rt.stack.append(rt.gpa, fb);
        }
        rt.revision += 1;
        try rt.hook("onOpen", rt.app.vtable.onOpen(rt.app.ptr, fb.frame));
    }

    fn pop(rt: *Runtime) Err!void {
        rt.revision += 1;
        const fb = rt.stack.pop().?;
        defer rt.freeFrame(fb);
        try rt.hook("onClose", rt.app.vtable.onClose(rt.app.ptr, fb.frame));
    }

    /// A view with `requires` is only shown while it holds; otherwise the
    /// machine goes where it says. Only the top view is checked, and not
    /// while the machine waits for a blocking request.
    fn leaveViewsThatLostTheirGround(rt: *Runtime) Err!void {
        const a = rt.scratch.allocator();
        for (0..max_steps) |_| {
            const frame = rt.top() orelse return;
            const requires = rt.machine.views[frame.view].requires orelse return;
            if (rt.waiting() != null) return;
            const ctx: condition.Context = .{
                .live = try rt.liveState(a),
                .view = .{ .string = frame.name },
                .params = frame.params,
            };
            if (condition.evaluate(requires.holds, ctx)) return;
            if (requires.otherwise != .view and rt.stack.items.len == 1) return rt.broken(try a.print(
                "the `requires` of {s} does not hold and no view is below it",
                .{frame.name},
            ));
            switch (requires.otherwise) {
                .back => try rt.pop(),
                .home => while (rt.stack.items.len > 1) try rt.pop(),
                .view => |v| if (try rt.show(v, json.emptyObject())) |problem| return rt.broken(
                    try a.print("the `requires` of {s} leads to a view that can't open: {s}", .{ frame.name, problem }),
                ),
                else => unreachable, // the loader allows only back, home or a view
            }
        }
        return rt.broken(try a.print("more than {d} views in a row whose `requires` does not hold", .{max_steps}));
    }

    fn makeShown(rt: *Runtime) Err!*const Shown {
        try rt.leaveViewsThatLostTheirGround();
        const next = 1 - rt.shown_index;
        _ = rt.shown_arenas[next].reset(.retain_capacity);
        const a = rt.shown_arenas[next].allocator();
        const frame = rt.top().?;
        const view_model = rt.app.vtable.viewModel(a, rt.app.ptr, frame) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return rt.broken(try rt.scratch.allocator().print("viewModel: {t}", .{e}));
        };
        if (rt.options.check_app) {
            var problems: json.Problems = .{ .arena = a };
            try json.validate(&problems, rt.compiled.view_models[frame.view], view_model, rt.compiled.doc, "viewModel");
            if (!problems.ok()) return rt.broken(try rt.scratch.allocator().print(
                "the view model of {s} does not match its schema: {s}",
                .{ frame.name, try problems.summary(3) },
            ));
        }
        const shown = try a.create(Shown);
        shown.* = .{
            .view = frame.name,
            .kind = rt.machine.views[frame.view].kind,
            .params = try json.clone(a, frame.params),
            .stack = try rt.stackNames(a),
            .@"error" = if (rt.err) |e| .{ .name = try a.dupe(u8, e.name), .cause = try a.dupe(u8, e.cause) } else null,
            .view_model = view_model,
            .actions = try rt.available(a),
            .busy = if (rt.waiting()) |w| w.call.op_name else null,
            .running = try rt.runningList(a),
            .revision = rt.revision,
        };
        rt.shown_index = next;
        rt.last_shown = shown;
        return shown;
    }

    fn snapshot(rt: *Runtime) Err!Event {
        switch (rt.status) {
            .failed => return .{ .failed = rt.failed },
            .finished => return .finished,
            .new, .running => {},
        }
        if (rt.stack.items.len == 0) {
            if (rt.pending) |p| return .{ .requested = &p.request };
            return rt.fail("Machine.NoView", "no view is open");
        }
        return .{ .shown = try rt.makeShown() };
    }

    // ---- availability ----

    fn available(rt: *Runtime, a: Allocator) Err![]const []const u8 {
        if (rt.status != .running) return &.{};
        const frame = rt.top() orelse return &.{};
        const live = try rt.liveState(a);
        var out: std.ArrayList([]const u8) = .empty;
        for (rt.compiled.view_actions[frame.view]) |*info| {
            if (try rt.unavailableReason(a, info, live) == null) try out.append(a, info.name);
        }
        return out.items;
    }

    fn findAction(rt: *const Runtime, view: m.Index, name: []const u8) ?*const ActionInfo {
        for (rt.compiled.view_actions[view]) |*info| if (std.mem.eql(u8, info.name, name)) return info;
        return null;
    }

    /// Why an action can't run beside the request that holds the slot. The reason is allocated in `a`.
    fn busyReason(rt: *Runtime, a: Allocator, info: ?*const ActionInfo) Err!?[]const u8 {
        const p = rt.pending orelse return null;
        const blocked = if (rt.waiting() != null)
            info == null or info.?.def.do != .quit
        else
            info != null and info.?.exclusive;
        if (!blocked) return null;
        const reason = try a.print("busy: waiting for {s}", .{p.request.call.op_name});
        return reason;
    }

    /// Why an action of the top view can't run now, or null if it can. The reason is allocated in `a`.
    fn unavailableReason(rt: *Runtime, a: Allocator, info: *const ActionInfo, live_in: ?Value) Err!?[]const u8 {
        if (try rt.busyReason(a, info)) |reason| return reason;
        const frame = rt.top().?;
        const live = live_in orelse try rt.liveState(a);
        if (info.def.when) |when| {
            const ctx: condition.Context = .{ .live = live, .view = .{ .string = frame.name }, .params = frame.params };
            if (!condition.evaluate(when, ctx)) return "not available in the current state";
        }
        if (info.def.valid_form) {
            const form = rt.machine.views[frame.view].form orelse return "the view has no form";
            const name = rt.machine.form_names[form];
            const valid = json.lookup(live, &.{ "forms", name, "valid" });
            if (valid == null or valid.? != .bool or !valid.?.bool) {
                const reason = try a.print("form {s} is not valid", .{name});
                return reason;
            }
        }
        return null;
    }

    fn stale(rt: *Runtime, revision: ?u64) Allocator.Error!?[]const u8 {
        const r = revision orelse return null;
        if (r == rt.revision) return null;
        const a = rt.scratch.allocator();
        const reason = try a.print("stale: sent for revision {d}, now at {d}", .{ r, rt.revision });
        return reason;
    }

    fn reject(rt: *Runtime, action: []const u8, reason: []const u8) Event {
        return .{ .rejected = .{ .action = action, .reason = reason, .shown = rt.last_shown } };
    }

    // ---- helpers ----

    fn fail(rt: *Runtime, name: []const u8, cause: []const u8) Allocator.Error!Event {
        const a = rt.arena.allocator();
        rt.failed = .{ .name = try a.dupe(u8, name), .cause = try a.dupe(u8, cause) };
        rt.status = .failed;
        return .{ .failed = rt.failed };
    }

    fn broken(rt: *Runtime, cause: []const u8) Broken {
        rt.broken_cause = cause;
        return error.Broken;
    }

    /// Calls an app-core hook that has no operation to route an error to.
    fn hook(rt: *Runtime, comptime name: []const u8, result: anyerror!void) Err!void {
        result catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return rt.broken(try rt.scratch.allocator().print(name ++ ": {t}", .{e}));
        };
    }

    fn liveState(rt: *Runtime, a: Allocator) Err!Value {
        const live = rt.app.vtable.state(a, rt.app.ptr) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return rt.broken(try a.print("state: {t}", .{e}));
        };
        if (rt.options.check_app) {
            var problems: json.Problems = .{ .arena = a };
            try json.validate(&problems, rt.compiled.state_schema, live, rt.compiled.state_schema, "$");
            if (!problems.ok()) return rt.broken(try a.print(
                "app state does not match the machine's state schema: {s}",
                .{try problems.summary(5)},
            ));
        }
        return live;
    }

    fn clearError(rt: *Runtime) void {
        rt.err = null;
    }

    fn errorValue(rt: *Runtime, a: Allocator) Allocator.Error!Value {
        const e = rt.err orelse return .null;
        var obj: ObjectMap = .empty;
        try obj.put(a, "name", .{ .string = e.name });
        try obj.put(a, "cause", .{ .string = e.cause });
        return .{ .object = obj };
    }

    /// What a view or operation takes from `context`: only the params its
    /// schema declares, checked against that schema.
    fn scope(rt: *Runtime, problems: *json.Problems, schema: Value, context: Value) Allocator.Error!Value {
        const a = problems.arena;
        var params: ObjectMap = .empty;
        const props = schema.object.get("properties");
        if (props != null and props.? == .object and context == .object) {
            for (context.object.keys(), context.object.values()) |k, v| {
                if (props.?.object.contains(k)) try params.put(a, k, v);
            }
        }
        const result: Value = .{ .object = params };
        try json.validate(problems, schema, result, rt.compiled.doc, "params");
        return result;
    }

    fn checkIo(rt: *Runtime, comptime which: Side, op: m.Index, value: Value) Allocator.Error!?OpError {
        const schemas = if (which == .request) rt.compiled.op_request else rt.compiled.op_result;
        const schema = schemas[op] orelse return null;
        const a = rt.scratch.allocator();
        var problems: json.Problems = .{ .arena = a };
        try json.validate(&problems, schema, value, rt.compiled.doc, @tagName(which));
        if (problems.ok()) return null;
        return .{ .name = "Internal", .cause = try a.print("{s} {t} does not match its schema: {s}", .{
            rt.machine.operations[op].name, which, try problems.summary(3),
        }) };
    }

    /// `err`, or the error `Internal` if its data doesn't match the schema
    /// the machine declares for its name.
    fn checkError(rt: *Runtime, op: m.Index, err: OpError) Allocator.Error!OpError {
        const index = for (rt.machine.error_data, 0..) |d, i| {
            if (std.mem.eql(u8, d.name, err.name)) break i;
        } else return err;
        const a = rt.scratch.allocator();
        var problems: json.Problems = .{ .arena = a };
        try json.validate(&problems, rt.compiled.error_data[index], err.data, rt.compiled.doc, "data");
        if (problems.ok()) return err;
        return .{ .name = "Internal", .cause = try a.print("{s} {s}: its data does not match its schema: {s}", .{
            rt.machine.operations[op].name, err.name, try problems.summary(3),
        }) };
    }

    fn inFlight(rt: *Runtime, request_id: u64) Error!?*const Request {
        if (rt.background.get(request_id)) |b| return &b.request;
        if (rt.pending) |p| if (p.request.call.id == request_id) return &p.request;
        if (request_id > 0 and request_id < rt.next_id) return null;
        return error.UnknownRequest;
    }

    fn runningList(rt: *Runtime, a: Allocator) Allocator.Error![]const Running {
        var out: std.ArrayList(Running) = .empty;
        if (rt.pending) |p| try out.append(a, rt.running(&p.request));
        for (rt.background.values()) |b| try out.append(a, rt.running(&b.request));
        return out.items;
    }

    fn running(rt: *Runtime, r: *const Request) Running {
        return .{
            .id = r.call.id,
            .op_name = r.call.op_name,
            .mode = r.call.mode,
            .task = r.call.task,
            .cancellable = r.cancellable,
            .cancelling = rt.cancelling.contains(r.call.id),
        };
    }

    fn stackNames(rt: *Runtime, a: Allocator) Allocator.Error![]const []const u8 {
        const names = try a.alloc([]const u8, rt.stack.items.len);
        for (names, rt.stack.items) |*n, f| n.* = f.frame.name;
        return names;
    }

    fn newBox(rt: *Runtime) Allocator.Error!*Box {
        const box = try rt.gpa.create(Box);
        box.* = .{ .arena = .init(rt.gpa), .request = undefined };
        return box;
    }

    /// Completes the request of `box`, whose `call` is set.
    fn fillRequest(rt: *Runtime, box: *Box, payload: Value) Err!void {
        const call = &box.request.call;
        const subject = rt.app.vtable.subject(box.arena.allocator(), rt.app.ptr, call) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return rt.broken(try rt.scratch.allocator().print("subject: {t}", .{e}));
        };
        if (rt.options.check_app) {
            const a = rt.scratch.allocator();
            var problems: json.Problems = .{ .arena = a };
            try json.validate(&problems, rt.compiled.op_subject[call.op], subject, rt.compiled.doc, "subject");
            if (!problems.ok()) return rt.broken(try a.print(
                "the subject of {s} does not match its schema: {s}",
                .{ call.op_name, try problems.summary(3) },
            ));
        }
        box.request.payload = payload;
        box.request.cancellable = rt.machine.operations[call.op].cancellable;
        box.request.subject = subject;
        rt.next_id = call.id + 1;
    }

    fn freeBox(rt: *Runtime, box: *Box) void {
        box.arena.deinit();
        rt.gpa.destroy(box);
    }

    fn freeFrame(rt: *Runtime, fb: *FrameBox) void {
        fb.arena.deinit();
        rt.gpa.destroy(fb);
    }
};

fn internal(a: Allocator, e: anyerror) Allocator.Error!OpError {
    return .{ .name = "Internal", .cause = try a.print("{t}", .{e}) };
}

fn errorRoute(routes: []const m.ErrorRoute, name: []const u8) ?m.Target {
    for (routes) |r| if (r.error_name) |n| if (std.mem.eql(u8, n, name)) return r.target;
    for (routes) |r| if (r.error_name == null) return r.target;
    return null;
}

/// Objects merged left to right; later keys win.
fn merge(a: Allocator, parts: []const Value) Allocator.Error!Value {
    var out: ObjectMap = .empty;
    for (parts) |p| if (p == .object) for (p.object.keys(), p.object.values()) |k, v| try out.put(a, k, v);
    return .{ .object = out };
}

// ---- compiling ----

fn compile(a: Allocator, machine: *const m.Machine) !Compiled {
    const defs = try std.json.parseFromSliceLeaky(Value, a, machine.defs, .{});
    var doc: ObjectMap = .empty;
    try doc.put(a, "$defs", defs);
    const root: Value = .{ .object = doc };

    const view_params = try a.alloc(Value, machine.views.len);
    for (view_params, machine.views) |*p, v| p.* = try objectSchema(a, root, v.params);
    const op_params = try a.alloc(Value, machine.operations.len);
    const op_request = try a.alloc(?Value, machine.operations.len);
    const op_result = try a.alloc(?Value, machine.operations.len);
    for (machine.operations, op_params, op_request, op_result) |o, *p, *req, *res| {
        p.* = try objectSchema(a, root, o.params);
        req.* = if (o.request) |s| try std.json.parseFromSliceLeaky(Value, a, s.json, .{}) else null;
        res.* = if (o.result) |s| try std.json.parseFromSliceLeaky(Value, a, s.json, .{}) else null;
    }

    const error_data = try a.alloc(Value, machine.error_data.len);
    for (error_data, machine.error_data) |*out, d|
        out.* = try std.json.parseFromSliceLeaky(Value, a, d.schema.json, .{});

    const view_models = try a.alloc(Value, machine.views.len);
    const list_items = try a.alloc([]const Value, machine.views.len);
    for (view_models, list_items, machine.views) |*vm, *items, v| {
        vm.* = try objectSchema(a, root, v.view_model);
        const schemas = try a.alloc(Value, v.lists.len);
        for (schemas, v.lists) |*out, l| out.* = try std.json.parseFromSliceLeaky(Value, a, l.item.json, .{});
        items.* = schemas;
    }
    const op_subject = try a.alloc(Value, machine.operations.len);
    for (op_subject, machine.operations) |*out, o| out.* = if (o.subject) |s|
        try std.json.parseFromSliceLeaky(Value, a, s.json, .{})
    else
        try std.json.parseFromSliceLeaky(Value, a, "{\"type\": \"null\"}", .{});
    const notifications = try a.alloc(Value, machine.notifications.len);
    for (notifications, machine.notifications) |*out, n|
        out.* = try std.json.parseFromSliceLeaky(Value, a, n.schema.json, .{});
    const form_fields = try a.alloc(Value, machine.form_fields.len);
    for (form_fields, machine.form_fields) |*out, f| out.* = try objectSchema(a, root, f);

    const view_actions = try a.alloc([]const ActionInfo, machine.views.len);
    for (view_actions, machine.views) |*out, v| {
        var list: std.ArrayList(ActionInfo) = .empty;
        if (v.global) for (machine.global) |*g| try list.append(a, try actionInfo(a, root, machine, g));
        for (v.actions) |*act| {
            const info = try actionInfo(a, root, machine, act);
            for (list.items) |*existing| {
                if (std.mem.eql(u8, existing.name, info.name)) {
                    existing.* = info;
                    break;
                }
            } else try list.append(a, info);
        }
        out.* = list.items;
    }

    return .{
        .doc = root,
        .state_schema = try std.json.parseFromSliceLeaky(Value, a, machine.state_schema, .{}),
        .view_actions = view_actions,
        .view_params = view_params,
        .op_params = op_params,
        .op_request = op_request,
        .op_result = op_result,
        .error_data = error_data,
        .view_models = view_models,
        .list_items = list_items,
        .op_subject = op_subject,
        .notifications = notifications,
        .form_fields = form_fields,
    };
}

fn actionInfo(a: Allocator, root: Value, machine: *const m.Machine, act: *const m.Action) !ActionInfo {
    return .{
        .name = machine.action_names[act.action],
        .def = act,
        .payload = try objectSchema(a, root, act.payload),
        .params = if (act.params) |p| try std.json.parseFromSliceLeaky(Value, a, p, .{}) else json.emptyObject(),
        .exclusive = blk: {
            var seen = try std.DynamicBitSetUnmanaged.initEmpty(a, machine.routes.len + machine.operations.len);
            break :blk reachesExclusive(machine, act.do, act.then, &seen);
        },
    };
}

/// A payload or params schema: always an object, with `additionalProperties`
/// false unless set otherwise. A top-level `$ref` is merged in.
pub fn objectSchema(a: Allocator, root: Value, schema: ?m.Schema) !Value {
    var out: ObjectMap = .empty;
    try out.put(a, "type", .{ .string = "object" });
    try out.put(a, "additionalProperties", .{ .bool = false });
    const s = schema orelse return .{ .object = out };
    const parsed = try std.json.parseFromSliceLeaky(Value, a, s.json, .{});
    if (parsed != .object) return .{ .object = out };
    if (parsed.object.get("$ref")) |ref| if (ref == .string) if (load.lookupRef(root, ref.string)) |target| {
        if (target == .object) for (target.object.keys(), target.object.values()) |k, v| try out.put(a, k, v);
    };
    for (parsed.object.keys(), parsed.object.values()) |k, v| {
        if (!std.mem.eql(u8, k, "$ref")) try out.put(a, k, v);
    }
    return .{ .object = out };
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
