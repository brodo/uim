//! The C ABI of a core built on `Host`: one opaque core, message calls that
//! only queue, and two callbacks that run on the core thread. An event is a
//! C struct.
//!
//! Every value that crosses has a type in the machine: the params and the
//! view model of a view, the items of its lists, the payload of an action,
//! the payload of an effect (the operation's `request`), its subject and its
//! result, the data of an error whose name `error_data` declares, the data of
//! a notification and the fields of a form. Each crosses as a `Shaped`: a
//! pointer to the C struct of its type, to a `uint32_t` for a union without
//! data, or null where the machine names no type. Which one is fixed per
//! view, list, action, operation, error name, notification kind and form, and
//! for the subject per machine, which an operation has or has not; the
//! header `uim-gen` writes says it. A function names each of those by its id,
//! a `uint32_t` constant of that header: the index of a view, an operation,
//! an action, a form, a notification kind, a list or a task in the machine.
//! An id out of range refuses the message. Events carry ids too; the header
//! has a table of the names of each kind of id, for logging. cabi.zig copies
//! a value between its Zig type and its C struct, once in each direction, and
//! checks what comes in.
//! A value that fails the check refuses its message with a `rejected` event,
//! or fails its effect as `Internal`.
//!
//! A project exports it under its own prefix:
//!
//!     comptime { uim.abi.exportAll(App, "app"); }
//!
//! The project type declares:
//! - `machine`: the compiled machine, `uim.Compiled(...)`
//! - `create(gpa, io) !*Project` and `destroy(p) void`
//! - `app(p) uim.Runtime(machine).App`
//! - optionally `routes(p) []const uim.Host(machine).Route` and
//!   `timers(p) []const uim.Host(machine).Timer`
//! - optionally `allocator() Allocator`; the default is `std.heap.smp_allocator`
//!
//! Memory: what a callback is passed, and everything that points to, is valid
//! only during the callback. What a function is passed, and everything that
//! points to, is copied before the function returns. The window `slice`
//! returns, and everything it points to, belongs to the caller, who frees it
//! with `free`. When memory runs out, the core aborts.
//!
//! Layout: the structs are `extern`, so they are laid out as a C compiler
//! lays out the same fields in the same order. A string is UTF-8 and ends
//! with a zero byte. An array is a pointer and a count; the pointer must not
//! be read when the count is 0. What can be absent is a null pointer. An enum
//! is a `uint32_t`, a flag a `uint8_t` that is 0 or 1.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const m = @import("machine.zig");
const cabi = @import("cabi.zig");
const typed = @import("typed.zig");
const host_mod = @import("host.zig");
const rt_mod = @import("runtime.zig");
const nameOf = host_mod.nameOf;

/// Receives every event, on the core thread.
pub const EventFn = *const fn (ctx: ?*anyopaque, event: *const Event) callconv(.c) void;

/// Receives a shell effect to run, on the core thread. `op_id` is the index
/// of the operation in the machine. The shell reports the outcome with
/// `resolve`.
pub const EffectFn = *const fn (
    ctx: ?*anyopaque,
    request_id: u64,
    op_id: u32,
    payload: Shaped,
    subject: Shaped,
) callconv(.c) void;

/// A value with a type in the machine: a pointer to its C struct, to the
/// `uint32_t` of a union without data, or null without a type.
pub const Shaped = ?*const anyopaque;

pub const EventType = enum(u32) { shown = 1, rejected = 2, finished = 3, failed = 4 };

/// The kind of a view.
pub const Kind = enum(u32) { main = 0, dialog = 1, foldout = 2, popover = 3, menu = 4 };

/// How an operation runs.
pub const Mode = enum(u32) { blocking = 0, detached = 1, concurrent = 2 };

/// An event. `type` says which of the pointers is set; the others are null,
/// and `finished` sets none.
pub const Event = extern struct {
    type: EventType,
    shown: ?*const Shown = null,
    rejected: ?*const Rejected = null,
    failed: ?*const Failed = null,
};

/// The top view changed, was shown again, or its data changed. The shell
/// renders `view_model` and enables exactly `actions`, and passes `revision`
/// back with `send`, `edit` and `slice`, and `view_id` with `send`.
pub const Shown = extern struct {
    revision: u64,
    /// The index of the view in the machine. It says what `params` and
    /// `view_model` point to.
    view_id: u32,
    kind: Kind,
    params: Shaped,
    /// The ids of the open views, the top one last.
    stack: [*]const u32,
    stack_len: usize,
    /// The error that led to this view, or null.
    @"error": ?*const ErrorInfo,
    view_model: Shaped,
    /// The ids of the actions that are available.
    actions: [*]const u32,
    actions_len: usize,
    /// Whether the machine waits for a blocking operation: `busy` is its id.
    has_busy: u8,
    busy: u32,
    running: [*]const Running,
    running_len: usize,
};

pub const ErrorInfo = extern struct {
    /// The id of the error: its value in the machine's `Error` enum.
    error_id: u32,
    cause: [*:0]const u8,
};

/// A request in flight. `id` is what `cancel` takes.
pub const Running = extern struct {
    id: u64,
    /// The id of its operation.
    op: u32,
    /// Whether it belongs to a background task: `task` is the task's id.
    has_task: u8,
    task: u32,
    mode: Mode,
    cancellable: u8,
    cancelling: u8,
};

/// The functions whose message can be refused.
pub const MessageKind = enum(u32) {
    start = 0,
    send = 1,
    edit = 2,
    notify = 3,
    progress = 4,
    resolve = 5,
    cancel = 6,
    start_task = 7,
};

/// A message was refused and nothing ran. `message` says which function
/// sent it, and `id` what it was about: the id of the action of a `send`,
/// of the form of an `edit`, of the kind of a `notify` and of the task of
/// a `start_task`, and the request id of a `progress`, a `resolve` and a
/// `cancel`. `has_id` is 0 for a `start`, and for an id the machine
/// doesn't have. `reason` says why, and is what a shell compares; `detail`
/// says more, for logs.
pub const Rejected = extern struct {
    message: MessageKind,
    has_id: u8,
    id: u64,
    reason: rt_mod.RejectedReason,
    detail: [*:0]const u8,
};

/// The machine is broken: a bug, not a user error.
pub const Failed = extern struct {
    reason: rt_mod.Failed.Reason,
    cause: [*:0]const u8,
};

/// The outcome of a shell effect, for `resolve`.
pub const Outcome = extern struct {
    /// The error the effect ended with, or null if it succeeded.
    @"error": ?*const OpError = null,
    /// The result, if `error` is null: the operation's result type. Not
    /// read for an operation without one.
    result: Shaped = null,
};

/// A window of a long list, from `slice`. `items` points to `items_len`
/// values of the list's item type, one after another. Null if there are none.
pub const Window = extern struct {
    items: Shaped,
    items_len: usize,
};

/// A failed effect. The error selects the error route.
pub const OpError = extern struct {
    /// The id of the error: its value in the machine's `Error` enum. It
    /// says what `data` points to.
    error_id: u32,
    /// Null is the empty string.
    cause: ?[*:0]const u8 = null,
    /// The data of the error. Not read for an error without data.
    data: Shaped = null,
};

/// Builds the `Event` of an event of `Runtime(M)` in memory it keeps and
/// reuses, so building one allocates nothing once that memory has grown.
/// Used by one thread.
pub fn EventBuffer(comptime M: type) type {
    return struct {
        const Self = @This();
        const Rt = rt_mod.Runtime(M);

        /// What the event points to.
        arena: ArenaAllocator,
        error_info: ErrorInfo = undefined,
        shown: Shown = undefined,
        rejected: Rejected = undefined,
        failed: Failed = undefined,
        event: Event = undefined,

        pub fn init(gpa: Allocator) Self {
            return .{ .arena = .init(gpa) };
        }

        pub fn deinit(b: *Self) void {
            b.arena.deinit();
            b.* = undefined;
        }

        /// The event as the ABI passes it, valid until the next `fill` or
        /// `deinit`. `event` is not `waiting`, which the host doesn't pass on.
        pub fn fill(b: *Self, event: Rt.Event) Allocator.Error!*const Event {
            _ = b.arena.reset(.retain_capacity);
            const a = b.arena.allocator();
            switch (event) {
                .shown => |shown| {
                    const stack = try a.alloc(u32, shown.stack.len);
                    for (stack, shown.stack) |*id, view| id.* = @backingInt(view);
                    const actions = try a.alloc(u32, shown.actions.len);
                    for (actions, shown.actions) |*id, action| id.* = @backingInt(action);
                    const running = try a.alloc(Running, shown.running.len);
                    for (running, shown.running) |*out, r| out.* = .{
                        .id = r.id,
                        .op = @backingInt(r.op),
                        .has_task = @intFromBool(r.task != null),
                        .task = if (r.task) |task| @backingInt(task) else 0,
                        .mode = switch (r.mode) {
                            .blocking => .blocking,
                            .detached => .detached,
                            .concurrent => .concurrent,
                        },
                        .cancellable = @intFromBool(r.cancellable),
                        .cancelling = @intFromBool(r.cancelling),
                    };
                    if (shown.@"error") |e|
                        b.error_info = .{ .error_id = @backingInt(e.name), .cause = try text(a, e.cause) };
                    b.shown = .{
                        .revision = shown.revision,
                        .view_id = @backingInt(shown.view),
                        .kind = switch (shown.kind) {
                            .main => .main,
                            .dialog => .dialog,
                            .foldout => .foldout,
                            .popover => .popover,
                            .menu => .menu,
                        },
                        .params = try cabi.writeCase(a, shown.params),
                        .stack = stack.ptr,
                        .stack_len = shown.stack.len,
                        .@"error" = if (shown.@"error" != null) &b.error_info else null,
                        .view_model = try cabi.writeCase(a, shown.view_model),
                        .actions = actions.ptr,
                        .actions_len = shown.actions.len,
                        .has_busy = @intFromBool(shown.busy != null),
                        .busy = if (shown.busy) |op| @backingInt(op) else 0,
                        .running = running.ptr,
                        .running_len = running.len,
                    };
                    b.event = .{ .type = .shown, .shown = &b.shown };
                },
                .rejected => |rejected| {
                    const id: ?u64 = switch (rejected.message) {
                        .start => null,
                        .send => |action| if (action) |x| idOf(x) else null,
                        .edit => |form| if (form) |x| idOf(x) else null,
                        .notify => |kind| if (kind) |x| idOf(x) else null,
                        .progress, .resolve, .cancel => |request_id| request_id,
                        .start_task => |task| idOf(task),
                    };
                    b.rejected = .{
                        .message = switch (rejected.message) {
                            inline else => |_, tag| @field(MessageKind, @tagName(tag)),
                        },
                        .has_id = @intFromBool(id != null),
                        .id = id orelse 0,
                        .reason = rejected.reason,
                        .detail = try text(a, rejected.detail),
                    };
                    b.event = .{ .type = .rejected, .rejected = &b.rejected };
                },
                .finished => b.event = .{ .type = .finished },
                .failed => |failed| {
                    b.failed = .{ .reason = failed.reason, .cause = try text(a, failed.cause) };
                    b.event = .{ .type = .failed, .failed = &b.failed };
                },
                .waiting => unreachable,
            }
            return &b.event;
        }

        fn text(a: Allocator, s: []const u8) Allocator.Error![*:0]const u8 {
            return (try a.dupeSentinel(u8, s, 0)).ptr;
        }
    };
}

/// The functions of the ABI for `Project`, in the C calling convention.
pub fn Abi(comptime Project: type) type {
    return struct {
        const M = Project.machine;
        const Rt = rt_mod.Runtime(M);
        const H = host_mod.Host(M);
        const tables: m.Tables = M.machine;
        const has_operations = tables.operations.len != 0;

        pub const Core = struct {
            gpa: Allocator,
            threaded: Io.Threaded,
            project: *Project,
            runtime: *Rt,
            host: *H,
            on_event: EventFn,
            on_effect: ?EffectFn,
            ctx: ?*anyopaque,
            /// The event of the callback that is running. Core thread only.
            events: EventBuffer(M),
            /// The payload and the subject of the effect callback that is running. Core thread only.
            effects: ArenaAllocator,
        };

        /// Creates a core and its threads. Null if that fails. Nothing happens until `start`.
        pub fn create(on_event: EventFn, on_effect: ?EffectFn, ctx: ?*anyopaque) callconv(.c) ?*Core {
            return tryCreate(on_event, on_effect, ctx) catch null;
        }

        fn tryCreate(on_event: EventFn, on_effect: ?EffectFn, ctx: ?*anyopaque) !*Core {
            const gpa = if (@hasDecl(Project, "allocator")) Project.allocator() else std.heap.smp_allocator;
            const core = try gpa.create(Core);
            errdefer gpa.destroy(core);
            core.* = .{
                .gpa = gpa,
                .threaded = .init(gpa, .{}),
                .project = undefined,
                .runtime = undefined,
                .host = undefined,
                .on_event = on_event,
                .on_effect = on_effect,
                .ctx = ctx,
                .events = .init(gpa),
                .effects = .init(gpa),
            };
            errdefer core.threaded.deinit();
            const io = core.threaded.io();
            core.project = try Project.create(gpa, io);
            errdefer core.project.destroy();
            core.runtime = Rt.create(gpa, core.project.app());
            errdefer core.runtime.destroy();
            core.host = try H.create(gpa, io, core.runtime, .{
                .routes = if (@hasDecl(Project, "routes")) core.project.routes() else &.{},
                .timers = if (@hasDecl(Project, "timers")) core.project.timers() else &.{},
                .ctx = core,
                .onEvent = onEvent,
                .onEffect = if (on_effect != null) onEffect else null,
            });
            return core;
        }

        /// Handles the messages queued so far, stops every thread and frees
        /// the core. No callback runs after it returns. Not from inside a callback.
        pub fn destroy(core: ?*Core) callconv(.c) void {
            const c = core orelse return;
            c.host.destroy();
            c.runtime.destroy();
            c.project.destroy();
            c.threaded.deinit();
            c.events.deinit();
            c.effects.deinit();
            c.gpa.destroy(c);
        }

        // ---- messages: queued for the core thread; they return at once ----

        pub fn start(core: *Core) callconv(.c) void {
            core.host.start();
        }

        /// Queues the message `build` makes in the draft's arena. One it
        /// can't read is queued as refused, as the message `label`.
        fn post(core: *Core, label: Rt.Message, build: anytype, args: anytype) void {
            const d = core.host.draft();
            var why: []const u8 = "";
            const body = @call(.auto, build, .{ d.arena, &why } ++ args) catch |e| switch (e) {
                error.OutOfMemory => oom(),
                error.Invalid => return d.post(.{ .refuse = .{
                    .message = label,
                    .reason = .unreadable,
                    .detail = why,
                } }),
            };
            d.post(body);
        }

        fn invalid(why: *[]const u8, reason: []const u8) cabi.ReadError {
            why.* = reason;
            return error.Invalid;
        }

        /// `revision` and `view_id` are those of the `shown` event the user
        /// acted on, and `action` is the id of the action. `view_id` and
        /// `action` say what `payload` points to; `view_id` is used for
        /// nothing else.
        pub fn send(core: *Core, revision: u64, view_id: u32, action: u32, payload: Shaped) callconv(.c) void {
            const known: ?M.Action = if (action < count(M.Action)) @fromBackingInt(@intCast(action)) else null;
            post(core, .{ .send = known }, sendBody, .{ revision, view_id, action, payload });
        }

        fn sendBody(
            a: Allocator,
            why: *[]const u8,
            revision: u64,
            view_id: u32,
            action_id: u32,
            payload: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (view_id >= tables.views.len) return invalid(why, "the machine has no such view");
            if (action_id >= count(M.Action)) return invalid(why, "the machine has no such action");
            const view: M.View = @fromBackingInt(@intCast(view_id));
            const action: M.Action = @fromBackingInt(@intCast(action_id));
            return .{ .send = .{
                .action = action,
                .payload = try readPayload(a, why, view, action, payload),
                .revision = revision,
            } };
        }

        /// The payload of `action` in `view`: the case of the type the
        /// action declares there, read from its C struct. An action the view
        /// doesn't have, or one without a payload type, takes none.
        fn readPayload(
            a: Allocator,
            why: *[]const u8,
            view: M.View,
            action: M.Action,
            ptr: Shaped,
        ) cabi.ReadError!M.Payload {
            const v = tables.views[@backingInt(view)];
            const lists: [2][]const m.Action = .{ v.actions, if (v.global) tables.global else &.{} };
            const index = for (lists) |list| {
                const def = for (list) |def| {
                    if (def.action == @backingInt(action)) break def;
                } else continue;
                break def.payload;
            } else return .none;
            inline for (@typeInfo(M.Payload).@"union".field_names, 0..) |name, case| {
                const T = @FieldType(M.Payload, name);
                if (T != void and case == index) {
                    const p = ptr orelse return invalid(why, "the payload is NULL");
                    const from: *const cabi.Held(T) = @ptrCast(@alignCast(p));
                    return @unionInit(M.Payload, name, try cabi.read(T, a, from, why));
                }
            }
            return .none;
        }

        /// `form` is the id of the form. It says what `fields` points to.
        pub fn edit(core: *Core, revision: u64, form: u32, fields: Shaped) callconv(.c) void {
            const known: ?M.Form = if (form < count(M.Form)) @fromBackingInt(@intCast(form)) else null;
            post(core, .{ .edit = known }, editBody, .{ revision, form, fields });
        }

        fn editBody(
            a: Allocator,
            why: *[]const u8,
            revision: u64,
            form_id: u32,
            fields: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (form_id >= count(M.Form)) return invalid(why, "the machine has no such form");
            const form: M.Form = @fromBackingInt(@intCast(form_id));
            return .{ .edit = .{ .fields = try cabi.readCase(M.Fields, a, form, fields, why), .revision = revision } };
        }

        /// The outcome of the shell effect `request_id`. `op_id` is the one
        /// the effect callback was passed; it says what `outcome.result`
        /// points to. An unknown `op_id`, a null `outcome`, an unknown
        /// `error_id`, or a result or data that
        /// can't be read fails the request as `Internal`.
        pub fn resolve(core: *Core, request_id: u64, op_id: u32, outcome: ?*const Outcome) callconv(.c) void {
            if (comptime !has_operations) return;
            const d = core.host.draft();
            const reported = outcomeOf(d.arena, op_id, outcome) catch oom();
            d.post(.{ .resolve = .{ .id = request_id, .outcome = reported } });
        }

        fn internal(cause: []const u8) Rt.Outcome {
            return .{ .failure = .{ .name = .Internal, .cause = cause } };
        }

        fn outcomeOf(a: Allocator, op_id: u32, outcome: ?*const Outcome) Allocator.Error!Rt.Outcome {
            if (op_id >= tables.operations.len) return internal("resolved with an unknown operation id");
            const op: M.Operation = @fromBackingInt(@intCast(op_id));
            const o = outcome orelse return internal("resolved without an outcome");
            var why: []const u8 = "";
            const e = o.@"error" orelse {
                const result = cabi.readCase(M.Result, a, op, o.result, &why) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Invalid => return internal(why),
                };
                return .{ .result = result };
            };
            return .{ .failure = failureOf(a, e, &why) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => return internal(why),
            } };
        }

        fn failureOf(a: Allocator, e: *const OpError, why: *[]const u8) cabi.ReadError!Rt.OpError {
            if (e.error_id >= count(M.Error)) return invalid(why, "resolved with an unknown error id");
            const name: M.Error = @fromBackingInt(@intCast(e.error_id));
            const cause = if (e.cause) |cause| try cabi.readText(a, "the cause of the error", cause, why) else "";
            inline for (@typeInfo(M.Failure).@"union".field_names, 0..) |with_data, i| {
                if (std.mem.eql(u8, with_data, @tagName(name))) {
                    const tag: std.meta.Tag(M.Failure) = @fromBackingInt(i);
                    return .{ .name = name, .cause = cause, .data = try cabi.readCase(M.Failure, a, tag, e.data, why) };
                }
            }
            return .{ .name = name, .cause = cause };
        }

        pub fn cancel(core: *Core, request_id: u64) callconv(.c) void {
            core.host.cancel(request_id);
        }

        /// `kind` is the id of the notification kind. It says what `data` points to.
        pub fn notify(core: *Core, kind: u32, data: Shaped) callconv(.c) void {
            const known: ?M.NotificationKind =
                if (kind < count(M.NotificationKind)) @fromBackingInt(@intCast(kind)) else null;
            post(core, .{ .notify = known }, notifyBody, .{ kind, data });
        }

        fn notifyBody(a: Allocator, why: *[]const u8, kind_id: u32, data: Shaped) cabi.ReadError!H.Message.Body {
            if (kind_id >= count(M.NotificationKind))
                return invalid(why, "the machine declares no such notification");
            const kind: M.NotificationKind = @fromBackingInt(@intCast(kind_id));
            return .{ .notify = try cabi.readCase(M.Notification, a, kind, data, why) };
        }

        // ---- queries: answered by the core thread; not from inside a callback ----

        /// A window of a long list, to be freed with `free`. `list` is the
        /// id of the list. It says what the items are. Null if the revision
        /// is stale, the view has no such list, or it is called from inside
        /// a callback.
        pub fn slice(core: *Core, revision: u64, list: u32, offset: u32, limit: u32) callconv(.c) ?*Window {
            if (list >= count(M.List)) return null;
            const which: M.List = @fromBackingInt(@intCast(list));
            return trySlice(core, revision, which, offset, limit) catch |e| switch (e) {
                error.OutOfMemory => oom(),
                error.WouldDeadlock => return null,
            };
        }

        /// A window and the memory its items are in, which holds it too.
        const Owned = struct {
            window: Window,
            arena: ArenaAllocator,
        };

        fn trySlice(
            core: *Core,
            revision: u64,
            list: M.List,
            offset: u32,
            limit: u32,
        ) (Allocator.Error || H.SliceError)!?*Window {
            var arena: ArenaAllocator = .init(core.gpa);
            errdefer arena.deinit();
            const a = arena.allocator();
            const window = try core.host.slice(a, list, offset, limit, revision) orelse {
                arena.deinit();
                return null;
            };
            const owned = try a.create(Owned);
            owned.window = .{
                .items = try cabi.writeItems(M.Item, a, list, window.items),
                .items_len = window.items.len,
            };
            owned.arena = arena;
            return &owned.window;
        }

        /// Frees a window that `slice` returned.
        pub fn free(core: *Core, window: ?*Window) callconv(.c) void {
            _ = core;
            const w = window orelse return;
            const owned: *Owned = @fieldParentPtr("window", w);
            var arena = owned.arena;
            arena.deinit();
        }

        // ---- callbacks, on the core thread ----

        fn onEvent(ctx: ?*anyopaque, event: Rt.Event) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            core.on_event(core.ctx, core.events.fill(event) catch oom());
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
            if (comptime !has_operations) unreachable;
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            _ = core.effects.reset(.retain_capacity);
            const a = core.effects.allocator();
            const payload = cabi.writeCase(a, request.payload) catch oom();
            const subject = if (request.subject) |s| cabi.writeValue(a, s) catch oom() else null;
            core.on_effect.?(core.ctx, request.call.id, @backingInt(request.call.op), payload, subject);
        }
    };
}

fn oom() noreturn {
    @panic("the core ran out of memory");
}

/// The functions `exportAll` exports, without the prefix.
pub const function_names = [_][]const u8{
    "create", "destroy", "start", "send", "edit", "resolve", "cancel", "notify", "slice", "free",
};

/// Exports the ABI of `Project` as `<prefix>_create`, `<prefix>_destroy`,
/// `<prefix>_start`, `<prefix>_send`, `<prefix>_edit`, `<prefix>_resolve`,
/// `<prefix>_cancel`, `<prefix>_notify`, `<prefix>_slice` and `<prefix>_free`.
pub fn exportAll(comptime Project: type, comptime prefix: []const u8) void {
    const F = Abi(Project);
    inline for (function_names) |name| {
        @export(&@field(F, name), .{ .name = prefix ++ "_" ++ name });
    }
}

/// How many values an enum of a compiled machine has: its ids are below it.
fn count(comptime E: type) comptime_int {
    return @typeInfo(E).@"enum".field_names.len;
}

/// The id of a value of an enum of a compiled machine.
fn idOf(tag: anytype) u64 {
    if (comptime @typeInfo(@TypeOf(tag)).@"enum".field_names.len == 0) unreachable;
    return @backingInt(tag);
}
