//! The C ABI of a core built on `Host`: one opaque core, message calls that
//! only queue, and two callbacks that run on the core thread. An event is a
//! C struct.
//!
//! Every value that crosses has a type in the machine: the params and the
//! view model of a view, the items of its lists, the payload of an action,
//! the payload of an effect (the operation's `request`), its subject and its
//! result, the data of an error whose name `error_data` declares, the data of
//! a notification, the fields of a form and the settings of `create`. Each
//! crosses as a `Shaped`: a pointer to the C struct of its type, to a
//! `uint32_t` for a union without data, or null where the machine names no
//! type. Which one is fixed per view, list, action, operation, error name,
//! notification kind and form, and for the subject and the settings per
//! machine, which an operation has or has not; the
//! header `uim-gen` writes says it, and its typed functions read and pass
//! each as its struct. A function names each of those by its id, a constant
//! of that header whose C enum is the kind's: the index of a view, an
//! operation, an action, a form, a notification kind, a list or a task in the
//! machine. An id out of range refuses the message. Events carry ids too; the
//! header has a function that names each id, for logging. cabi.zig copies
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
//! - `create(gpa, io, env, settings) !*Project` and `destroy(p) void`: `env`
//!   is the core's copy of the environment the shell passed, a
//!   `*const std.process.Environ.Map` that lives as long as the project, and
//!   `settings` the `machine.Settings` the shell created the core with,
//!   valid during the call
//! - `app(p) uim.Runtime(machine).App`
//! - optionally `routes(p) []const uim.Host(machine).Route` and
//!   `timers(p) []const uim.Host(machine).Timer`
//! - optionally `allocator() Allocator`; the default is `std.heap.smp_allocator`
//!
//! The callbacks come with `start`, after `create`, so their context can be
//! the object that owns the core. A message function called before `start`
//! returns at once and the message is dropped.
//!
//! The environment is the shell's to give: `create` takes it as an array of
//! `NAME=value` strings (`readEnviron`) and copies it. The core reads
//! nothing of the process, and links no libc for it. On a POSIX system the
//! core's `Io` has the copy, so a child started through it inherits it and
//! its program is looked up on its `PATH`. On Windows the `Io` of the
//! standard library holds either the process's environment or none, so it
//! holds none: a child gets the copy only through `environ_map`, and the
//! standard library looks its program up on the process's `PATH`.
//!
//! Memory: an event and an effect a callback is passed, and the window
//! `slice` returns, are each an allocation of its own, with everything they
//! point to. They belong to the shell, which gives each back with
//! `release_event`, `release_effect` or `release_window`, from any thread and
//! also after `destroy`: they hold nothing of the core. `destroy` frees none
//! of them. What a function is passed, and everything that points to, is
//! copied before the function returns. When memory runs out, the core aborts.
//!
//! Layout: the structs are `extern`, so they are laid out as a C compiler
//! lays out the same fields in the same order. A string is UTF-8 and ends
//! with a zero byte. An array is a pointer and a count; the pointer must not
//! be read when the count is 0. What can be absent is a null pointer. An enum
//! and an id are a C enum, as wide as a `uint32_t`, a flag a `uint8_t` that is
//! 0 or 1.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const Environ = std.process.Environ;
const m = @import("machine.zig");
const cabi = @import("cabi.zig");
const typed = @import("typed.zig");
const host_mod = @import("host.zig");
const rt_mod = @import("runtime.zig");
const nameOf = host_mod.nameOf;

/// Receives every event, on the core thread. The event is the shell's until
/// it calls `release_event`.
pub const EventFn = *const fn (ctx: ?*anyopaque, event: *const Event) callconv(.c) void;

/// Receives a shell effect to run, on the core thread. The shell reports the
/// outcome with `resolve`, and the effect is the shell's until it calls
/// `release_effect`.
pub const EffectFn = *const fn (ctx: ?*anyopaque, effect: *const Effect) callconv(.c) void;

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
    /// The form of the top view, or null if it has none.
    form: ?*const Form,
    /// The ids of the actions that are available.
    actions: [*]const u32,
    actions_len: usize,
    /// The requests in flight. The one whose mode is blocking, if any, is
    /// the one the machine waits for.
    running: [*]const Running,
    running_len: usize,

    /// The blocking request the machine waits for, if any.
    pub fn blocking(shown: *const Shown) ?*const Running {
        for (shown.running[0..shown.running_len]) |*r| if (r.mode == .blocking) return r;
        return null;
    }
};

/// The form of the top view: whether it is valid, how many edits of it the
/// core has applied, its fields (the struct of the form's fields type), and
/// an error and a hint per field, in the order of the fields, null for none.
pub const Form = extern struct {
    /// The id of the form. It says what `fields` points to.
    form_id: u32,
    valid: u8,
    edits: u64,
    fields: Shaped,
    errors: ?[*]const ?[*:0]const u8,
    hints: ?[*]const ?[*:0]const u8,
    /// How many fields the form has: the length of `errors` and `hints`.
    fields_len: usize,
};

/// A shell effect to run. `op_id` is the id of its operation, which says
/// what `payload` and `subject` point to.
pub const Effect = extern struct {
    request_id: u64,
    op_id: u32,
    payload: Shaped,
    subject: Shaped,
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
/// values of the item type of the list `list`, one after another. Null if
/// there are none.
pub const Window = extern struct {
    list: u32,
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

/// What a value of the ABI is allocated in: one arena that holds the value
/// and everything it points to, and is freed with it.
fn Owned(comptime T: type) type {
    return struct {
        arena: ArenaAllocator,
        value: T,

        const Self = @This();

        /// A new one, with `value` undefined, in an arena of `gpa`.
        fn create(gpa: Allocator) Allocator.Error!*Self {
            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const owned = try arena.allocator().create(Self);
            owned.* = .{ .arena = arena, .value = undefined };
            return owned;
        }

        /// The allocator of what the value points to.
        fn allocator(owned: *Self) Allocator {
            return owned.arena.allocator();
        }

        /// Frees the value that `create` made, and everything it points to.
        fn release(value: *const T) void {
            const owned: *const Self = @alignCast(@fieldParentPtr("value", value));
            var arena = owned.arena;
            arena.deinit();
        }
    };
}

/// An event and the structs it points to, in one allocation.
const EventParts = struct {
    event: Event,
    shown: Shown,
    rejected: Rejected,
    failed: Failed,
    error_info: ErrorInfo,
    form: Form,
};

const OwnedEvent = Owned(EventParts);

/// The `Event` of an event of `Runtime(M)`, in an allocation of its own in
/// `gpa`, which `releaseEvent` frees. `event` is not `waiting`, which the
/// host doesn't pass on.
pub fn writeEvent(comptime M: type, gpa: Allocator, event: rt_mod.Runtime(M).Event) Allocator.Error!*const Event {
    const owned = try OwnedEvent.create(gpa);
    errdefer OwnedEvent.release(&owned.value);
    const a = owned.allocator();
    const b = &owned.value;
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
            if (shown.form) |*f| b.form = try writeForm(M, a, f);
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
                .form = if (shown.form != null) &b.form else null,
                .actions = actions.ptr,
                .actions_len = shown.actions.len,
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

/// The C struct of the form of a `shown` event, in `a`.
fn writeForm(comptime M: type, a: Allocator, f: *const rt_mod.Runtime(M).Form) Allocator.Error!Form {
    switch (f.checked) {
        inline else => |checked, form| {
            const names = @typeInfo(@TypeOf(checked.errors)).@"struct".field_names;
            const errors = try a.alloc(?[*:0]const u8, names.len);
            const hints = try a.alloc(?[*:0]const u8, names.len);
            inline for (names, 0..) |name, i| {
                errors[i] = if (@field(checked.errors, name)) |note| try text(a, note) else null;
                hints[i] = if (@field(checked.hints, name)) |note| try text(a, note) else null;
            }
            return .{
                .form_id = @backingInt(form),
                .valid = @intFromBool(f.valid),
                .edits = f.edits,
                .fields = try cabi.writeValue(a, checked.fields),
                .errors = if (names.len == 0) null else errors.ptr,
                .hints = if (names.len == 0) null else hints.ptr,
                .fields_len = names.len,
            };
        },
    }
}

/// Frees an event `writeEvent` made. Any thread may call it.
pub fn releaseEvent(event: ?*const Event) callconv(.c) void {
    const e = event orelse return;
    const parts: *const EventParts = @alignCast(@fieldParentPtr("event", e));
    OwnedEvent.release(parts);
}

const OwnedEffect = Owned(Effect);

/// Frees an effect the effect callback was passed. Any thread may call it.
pub fn releaseEffect(effect: ?*const Effect) callconv(.c) void {
    OwnedEffect.release(effect orelse return);
}

const OwnedWindow = Owned(Window);

/// Frees a window that `slice` returned. Any thread may call it.
pub fn releaseWindow(window: ?*const Window) callconv(.c) void {
    OwnedWindow.release(window orelse return);
}

fn text(a: Allocator, s: []const u8) Allocator.Error![*:0]const u8 {
    return (try a.dupeSentinel(u8, s, 0)).ptr;
}

/// The functions of the ABI for `Project`, in the C calling convention.
pub fn Abi(comptime Project: type) type {
    return struct {
        const M = blk: {
            cabi.requireLayouts(Project.machine.crossing);
            break :blk Project.machine;
        };
        const Rt = rt_mod.Runtime(M);
        const H = host_mod.Host(M);
        const tables: m.Tables = M.machine;
        const has_operations = tables.operations.len != 0;

        pub const Core = struct {
            gpa: Allocator,
            /// The copy of the environment the shell passed to `create`.
            env: Environ.Map,
            /// The same environment, as the `Io` has it.
            env_block: Environ.Block,
            threaded: Io.Threaded,
            project: *Project,
            runtime: *Rt,
            host: *H,
            /// Set by `start`, before `started`.
            callbacks: Callbacks = undefined,
            started: std.atomic.Value(bool) = .init(false),
        };

        const Callbacks = struct {
            on_event: EventFn,
            on_effect: ?EffectFn,
            ctx: ?*anyopaque,
        };

        /// Creates a core and its threads with `settings`, a pointer to the
        /// C struct of the machine's `Settings`, NULL for a machine without
        /// settings, and `environ`, the environment as `readEnviron` reads it.
        /// Null if that fails, or the settings can't be read. Nothing happens
        /// until `start`.
        pub fn create(settings: Shaped, environ: ?[*:null]const ?[*:0]const u8) callconv(.c) ?*Core {
            return tryCreate(settings, environ) catch null;
        }

        fn tryCreate(settings: Shaped, environ: ?[*:null]const ?[*:0]const u8) !*Core {
            const gpa = if (@hasDecl(Project, "allocator")) Project.allocator() else std.heap.smp_allocator;
            var arena: ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var why: []const u8 = "";
            const read = try cabi.readValue(M.Settings, arena.allocator(), settings, &why);

            const core = try gpa.create(Core);
            errdefer gpa.destroy(core);
            core.* = .{
                .gpa = gpa,
                .env = try readEnviron(gpa, environ),
                .env_block = undefined,
                .threaded = undefined,
                .project = undefined,
                .runtime = undefined,
                .host = undefined,
            };
            errdefer core.env.deinit();
            // On Windows the `Io` holds the process's environment or none, so
            // it holds none: a child gets the environment through `environ_map`.
            core.env_block = if (Environ.Block == Environ.PosixBlock)
                try core.env.createPosixBlock(gpa, .{})
            else
                .empty;
            errdefer core.env_block.deinit(gpa);
            core.threaded = .init(gpa, .{ .environ = .{ .block = core.env_block } });
            errdefer core.threaded.deinit();
            const io = core.threaded.io();
            core.project = try Project.create(gpa, io, &core.env, read);
            errdefer core.project.destroy();
            core.runtime = Rt.create(gpa, core.project.app());
            errdefer core.runtime.destroy();
            core.host = try H.create(gpa, io, core.runtime, .{
                .routes = if (@hasDecl(Project, "routes")) core.project.routes() else &.{},
                .timers = if (@hasDecl(Project, "timers")) core.project.timers() else &.{},
                .ctx = core,
                .onEvent = onEvent,
                .onEffect = onEffect,
            });
            return core;
        }

        /// Handles the messages queued so far, stops every thread and frees
        /// the core. No callback runs after it returns. Not from inside a
        /// callback. The events, effects and windows the shell holds stay
        /// valid until it releases them.
        pub fn destroy(core: ?*Core) callconv(.c) void {
            const c = core orelse return;
            c.host.destroy();
            c.runtime.destroy();
            c.project.destroy();
            c.threaded.deinit();
            c.env_block.deinit(c.gpa);
            c.env.deinit();
            c.gpa.destroy(c);
        }

        /// Passes the callbacks and their context, and begins the session.
        /// `on_effect` may be null: a shell effect then fails as `Internal`.
        /// It sets the flag the message functions read before it queues
        /// anything; a message sent before it is dropped. A second `start`
        /// keeps the callbacks of the first. It is not called concurrently
        /// with itself.
        pub fn start(core: *Core, on_event: EventFn, on_effect: ?EffectFn, ctx: ?*anyopaque) callconv(.c) void {
            if (!core.started.load(.acquire)) {
                core.callbacks = .{ .on_event = on_event, .on_effect = on_effect, .ctx = ctx };
                core.started.store(true, .release);
            }
            core.host.start();
        }

        // ---- messages: queued for the core thread; they return at once ----
        //
        // Before `start` each of them returns at once and queues nothing: such
        // a message is dropped where it is sent.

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
        /// acted on, and `action` is the id of the action, which says what
        /// `payload` points to: the one payload type of the action.
        /// `view_id` is checked to be a view and read for nothing else.
        pub fn send(core: *Core, revision: u64, view_id: u32, action: u32, payload: Shaped) callconv(.c) void {
            if (!core.started.load(.acquire)) return;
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
            const action: M.Action = @fromBackingInt(@intCast(action_id));
            return .{ .send = .{
                .action = action,
                .payload = try readPayload(a, why, action, payload),
                .revision = revision,
            } };
        }

        /// The payload of `action`, read from the C struct of its type; none
        /// for an action without a payload type.
        fn readPayload(a: Allocator, why: *[]const u8, action: M.Action, ptr: Shaped) cabi.ReadError!M.Payload {
            switch (action) {
                inline else => |known| {
                    const T = M.PayloadOf(known);
                    if (T == void) return .none;
                    const p = ptr orelse return invalid(why, "the payload is NULL");
                    const from: *const cabi.Held(T) = @ptrCast(@alignCast(p));
                    return M.payloadOf(known, try cabi.read(T, a, from, why));
                },
            }
        }

        /// `form` is the id of the form. It says what `fields` points to.
        pub fn edit(core: *Core, revision: u64, form: u32, fields: Shaped) callconv(.c) void {
            if (!core.started.load(.acquire)) return;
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
            if (!core.started.load(.acquire)) return;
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
            if (!core.started.load(.acquire)) return;
            core.host.cancel(request_id);
        }

        /// `kind` is the id of the notification kind. It says what `data` points to.
        pub fn notify(core: *Core, kind: u32, data: Shaped) callconv(.c) void {
            if (!core.started.load(.acquire)) return;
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

        /// A window of a long list, the caller's until it calls
        /// `release_window`. `list` is the id of the list. It says what the
        /// items are. Null if the revision is stale, the view has no such
        /// list, it is called from inside a callback or before `start`.
        pub fn slice(core: *Core, revision: u64, list: u32, offset: u32, limit: u32) callconv(.c) ?*Window {
            if (!core.started.load(.acquire)) return null;
            if (list >= count(M.List)) return null;
            const which: M.List = @fromBackingInt(@intCast(list));
            return trySlice(core, revision, which, offset, limit) catch |e| switch (e) {
                error.OutOfMemory => oom(),
                error.WouldDeadlock => return null,
            };
        }

        fn trySlice(
            core: *Core,
            revision: u64,
            list: M.List,
            offset: u32,
            limit: u32,
        ) (Allocator.Error || H.SliceError)!?*Window {
            const owned = try OwnedWindow.create(core.gpa);
            errdefer OwnedWindow.release(&owned.value);
            const a = owned.allocator();
            const window = try core.host.slice(a, list, offset, limit, revision) orelse {
                OwnedWindow.release(&owned.value);
                return null;
            };
            owned.value = .{
                .list = @backingInt(list),
                .items = try cabi.writeItems(M.Item, a, list, window.items),
                .items_len = window.items.len,
            };
            return &owned.value;
        }

        pub const release_event = releaseEvent;
        pub const release_effect = releaseEffect;
        pub const release_window = releaseWindow;

        // ---- callbacks, on the core thread ----

        fn onEvent(ctx: ?*anyopaque, event: Rt.Event) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            if (!core.started.load(.acquire)) return;
            const cb = core.callbacks;
            cb.on_event(cb.ctx, writeEvent(M, core.gpa, event) catch oom());
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
            if (comptime !has_operations) unreachable;
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const on_effect = if (core.started.load(.acquire)) core.callbacks.on_effect else null;
            const run = on_effect orelse return core.host.resolve(request.call.id, .{ .failure = .{
                .name = .Internal,
                .cause = "no executor and no shell runs this operation",
            } });
            run(core.callbacks.ctx, writeEffect(core.gpa, request) catch oom());
        }

        /// The effect of `request`, in an allocation of its own.
        fn writeEffect(gpa: Allocator, request: *const Rt.Request) Allocator.Error!*const Effect {
            const owned = try OwnedEffect.create(gpa);
            errdefer OwnedEffect.release(&owned.value);
            const a = owned.allocator();
            owned.value = .{
                .request_id = request.call.id,
                .op_id = @backingInt(request.call.op),
                .payload = try cabi.writeCase(a, request.payload),
                .subject = if (request.subject) |s| try cabi.writeValue(a, s) else null,
            };
            return &owned.value;
        }
    };
}

/// The environment a shell passes to `create`, as a map: `environ` is an
/// array of `NAME=value` strings that ends with a null pointer, the shape
/// of C's `environ`; null is an empty environment. Each string is UTF-8 and
/// ends with a zero byte. An entry that is not UTF-8, has no `=` or has an
/// empty name is left out; of two entries with one name the later one
/// counts. Everything is copied.
pub fn readEnviron(gpa: Allocator, environ: ?[*:null]const ?[*:0]const u8) Allocator.Error!Environ.Map {
    var map: Environ.Map = .init(gpa);
    errdefer map.deinit();
    const all = environ orelse return map;
    var i: usize = 0;
    while (all[i]) |entry| : (i += 1) {
        const line = std.mem.span(entry);
        if (!std.unicode.utf8ValidateSlice(line)) continue;
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        if (!Environ.Map.validateKeyForPut(line[0..eq])) continue;
        try map.put(line[0..eq], line[eq + 1 ..]);
    }
    return map;
}

test "an environment is read from NAME=value strings" {
    const gpa = std.testing.allocator;
    const entries = [_:null]?[*:0]const u8{
        "PATH=/bin:/usr/bin", "EMPTY=", "A=b=c", "NOEQUALS", "=hidden", "PATH=/opt/bin", "BAD=\xff",
    };
    var map = try readEnviron(gpa, &entries);
    defer map.deinit();
    try std.testing.expectEqual(3, map.count());
    try std.testing.expectEqualStrings("/opt/bin", map.get("PATH").?);
    try std.testing.expectEqualStrings("", map.get("EMPTY").?);
    try std.testing.expectEqualStrings("b=c", map.get("A").?);
    var none = try readEnviron(gpa, null);
    defer none.deinit();
    try std.testing.expectEqual(0, none.count());
}

fn oom() noreturn {
    @panic("the core ran out of memory");
}

/// The functions `exportAll` exports, without the prefix.
pub const function_names = [_][]const u8{
    "create", "destroy", "start",         "send",           "edit",           "resolve", "cancel",
    "notify", "slice",   "release_event", "release_effect", "release_window",
};

/// Exports the ABI of `Project` as `<prefix>_create`, `<prefix>_destroy`,
/// `<prefix>_start`, `<prefix>_send`, `<prefix>_edit`, `<prefix>_resolve`,
/// `<prefix>_cancel`, `<prefix>_notify`, `<prefix>_slice`,
/// `<prefix>_release_event`, `<prefix>_release_effect` and
/// `<prefix>_release_window`.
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
