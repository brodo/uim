//! The C ABI of a core built on `Host`: one opaque core, message calls that
//! only queue, and two callbacks that run on the core thread. An event is a
//! C struct.
//!
//! Every value that crosses has a schema in the machine: the params and the
//! view model of a view, the items of its lists, the payload of an action,
//! the payload of an effect (the operation's `request`), its subject and its
//! result, the data of an error whose name `errorData` declares, the data of
//! a notification and the fields of a form. Each crosses as a `Shaped`: a
//! pointer to a C struct that `uim-gen` made of the schema (cstruct.zig), to
//! JSON text, or null. Which one is fixed per view, list, action, operation,
//! error name, notification kind and form; the header `uim-gen` writes says it:
//! - a struct, if the schema has a `layout`
//! - JSON text, if it has none: the schema is outside what becomes a struct,
//!   or the machine was loaded rather than generated
//! - without a schema, the params and the view model of a view, the payload
//!   of an action, the subject of an effect and the fields of a form are
//!   null, since there is nothing to pass; the payload and the result of an
//!   effect and the data of an error are JSON text, since they may be anything
//!
//! A project exports it under its own prefix:
//!
//!     comptime { uim.abi.exportAll(App, "app"); }
//!
//! The project type declares:
//! - `machine: *const uim.machine.Machine`
//! - `create(gpa, io) !*Project` and `destroy(p) void`
//! - `app(p) uim.App`
//! - optionally `routes(p) []const host.Route` and `timers(p) []const host.Timer`
//! - optionally `allocator() Allocator`; the default is `std.heap.smp_allocator`
//!
//! Memory: what a callback is passed, and everything that points to, is valid
//! only during the callback. What a function is passed, and everything that
//! points to, is copied before the function returns. The window `slice`
//! returns, and everything it points to, belongs to the caller, who frees it
//! with `free`.
//!
//! Layout: the structs are `extern`, so they are laid out as a C compiler
//! lays out the same fields in the same order. A string is UTF-8 and ends
//! with a zero byte. An array is a pointer and a count; the pointer must not
//! be read when the count is 0. What can be absent is a null pointer. An enum
//! is a `uint32_t`, a flag a `uint8_t` that is 0 or 1.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = std.Io.Writer;
const Value = std.json.Value;
const m = @import("machine.zig");
const cstruct = @import("cstruct.zig");
const host_mod = @import("host.zig");
const Host = host_mod.Host;
const rt_mod = @import("runtime.zig");
const Runtime = rt_mod.Runtime;
const Request = rt_mod.Request;

/// Receives every event, on the core thread.
pub const EventFn = *const fn (ctx: ?*anyopaque, event: *const Event) callconv(.c) void;

/// Receives a shell effect to run, on the core thread. `op_id` is the index
/// of the operation `op` in the machine. The shell reports the outcome with
/// `resolve`.
pub const EffectFn = *const fn (
    ctx: ?*anyopaque,
    request_id: u64,
    op_id: u32,
    op: [*:0]const u8,
    payload: Shaped,
    subject: Shaped,
) callconv(.c) void;

/// A value without a schema, as JSON text.
pub const Json = [*:0]const u8;

/// A value with a schema in the machine: a pointer to its C struct, to JSON
/// text, or null.
pub const Shaped = ?*const anyopaque;

/// How the values of one schema cross.
pub const Slot = union(enum) {
    /// There is no value: null.
    none,
    /// As JSON text.
    json,
    /// As the C struct this describes.
    @"struct": *const cstruct.Struct,

    fn of(schema: ?m.Schema, without: Slot) Slot {
        const s = schema orelse return without;
        return if (s.layout) |layout| .{ .@"struct" = layout } else .json;
    }

    /// The params of view number `view`.
    pub fn params(machine: *const m.Machine, view: usize) Slot {
        return of(machine.views[view].params, .none);
    }

    /// The view model of view number `view`.
    pub fn viewModel(machine: *const m.Machine, view: usize) Slot {
        return of(machine.views[view].view_model, .none);
    }

    /// An item of the list `list` of view number `view`; null if the view
    /// has no such list.
    pub fn item(machine: *const m.Machine, view: usize, list: []const u8) ?Slot {
        for (machine.views[view].lists) |l| if (std.mem.eql(u8, l.name, list)) return of(l.item, .json);
        return null;
    }

    /// The payload of `action` in view number `view`. An action the view
    /// doesn't have takes none.
    pub fn payload(machine: *const m.Machine, view: usize, action: []const u8) Slot {
        if (view >= machine.views.len) return .none;
        const v = machine.views[view];
        const lists: [2][]const m.Action = .{ v.actions, if (v.global) machine.global else &.{} };
        for (lists) |list| for (list) |a| {
            if (std.mem.eql(u8, machine.action_names[a.action], action)) return of(a.payload, .none);
        };
        return .none;
    }

    /// The payload of the effect of operation number `op`.
    pub fn request(machine: *const m.Machine, op: usize) Slot {
        return of(machine.operations[op].request, .json);
    }

    /// The result of the effect of operation number `op`.
    pub fn result(machine: *const m.Machine, op: usize) Slot {
        return of(machine.operations[op].result, .json);
    }

    /// The subject of the effect of operation number `op`.
    pub fn subject(machine: *const m.Machine, op: usize) Slot {
        return of(machine.operations[op].subject, .none);
    }

    /// The data of a notification of `kind`. A kind the machine doesn't
    /// declare is refused, so its data is not read.
    pub fn notification(machine: *const m.Machine, kind: []const u8) Slot {
        for (machine.notifications) |n| if (std.mem.eql(u8, n.kind, kind)) return of(n.schema, .json);
        return .none;
    }

    /// The fields of an edit of `form`. A form the machine doesn't declare
    /// is refused, so its fields are not read.
    pub fn fields(machine: *const m.Machine, form: []const u8) Slot {
        for (machine.form_names, machine.form_fields) |name, f| if (std.mem.eql(u8, name, form)) return of(f, .none);
        return .none;
    }

    /// The data of the error with id `error_id`: `error_undeclared`, or one
    /// more than its index in `Machine.error_data`.
    pub fn errorData(machine: *const m.Machine, error_id: u32) Slot {
        if (error_id == error_undeclared or error_id > machine.error_data.len) return .json;
        return of(machine.error_data[error_id - 1].schema, .json);
    }

    /// What the shell passed for this slot.
    fn data(slot: Slot, value: Shaped) host_mod.Data {
        const ptr = value orelse return .none;
        return switch (slot) {
            .none => .none,
            .json => .{ .text = std.mem.span(@as([*:0]const u8, @ptrCast(ptr))) },
            .@"struct" => |layout| .{ .@"struct" = .{ .layout = layout, .ptr = ptr } },
        };
    }
};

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
/// back with `send`, `edit` and `slice`.
pub const Shown = extern struct {
    revision: u64,
    view: [*:0]const u8,
    /// The index of `view` in the machine. It says what `params` and
    /// `view_model` point to.
    view_id: u32,
    kind: Kind,
    params: Shaped,
    /// The open views, the top one last.
    stack: [*]const [*:0]const u8,
    stack_len: usize,
    /// The error that led to this view, or null.
    @"error": ?*const ErrorInfo,
    view_model: Shaped,
    actions: [*]const [*:0]const u8,
    actions_len: usize,
    /// The blocking operation the machine waits for, or null.
    busy: ?[*:0]const u8,
    running: [*]const Running,
    running_len: usize,
};

pub const ErrorInfo = extern struct {
    name: [*:0]const u8,
    cause: [*:0]const u8,
};

/// A request in flight. `id` is what `cancel` takes.
pub const Running = extern struct {
    id: u64,
    op: [*:0]const u8,
    /// The background task it belongs to, or null.
    task: ?[*:0]const u8,
    mode: Mode,
    cancellable: u8,
    cancelling: u8,
};

/// An action, edit or task was refused and nothing ran.
pub const Rejected = extern struct {
    action: [*:0]const u8,
    reason: [*:0]const u8,
};

/// The machine is broken: a bug, not a user error.
pub const Failed = extern struct {
    @"error": [*:0]const u8,
    cause: [*:0]const u8,
};

/// The outcome of a shell effect, for `resolve`.
pub const Outcome = extern struct {
    /// The error the effect ended with, or null if it succeeded.
    @"error": ?*const OpError = null,
    /// The result, if `error` is null. Null is the JSON value null.
    result: Shaped = null,
};

/// A window of a long list, from `slice`. `items` points to `items_len`
/// structs of the list's item type, one after another, or to JSON text of
/// the array if its items cross as JSON text.
pub const Window = extern struct {
    items: Shaped,
    items_len: usize,
};

/// The `error_id` of an error whose name the machine declares no data for.
pub const error_undeclared: u32 = 0;

/// A failed effect. `name` selects the error route.
pub const OpError = extern struct {
    name: [*:0]const u8,
    /// Null is the empty string.
    cause: ?[*:0]const u8 = null,
    /// The id of `name`: one more than its index in `Machine.error_data`, or
    /// `error_undeclared`. It says what `data` points to.
    error_id: u32 = error_undeclared,
    /// Null is the JSON value null.
    data: Shaped = null,
};

const out_of_memory_failed: Failed = .{ .@"error" = "OutOfMemory", .cause = "the host ran out of memory" };

/// What the shell gets when even the event can't be built.
pub const out_of_memory_event: Event = .{ .type = .failed, .failed = &out_of_memory_failed };

/// Builds the `Event` of a runtime event in memory it keeps and reuses, so
/// building one allocates nothing once that memory has grown. Used by one
/// thread.
pub const EventBuffer = struct {
    gpa: Allocator,
    /// The strings of the event, each followed by a zero byte.
    text: Writer.Allocating,
    /// Where each string starts in `text`, in the order written; `absent` for a null one.
    offsets: std.ArrayList(usize) = .empty,
    /// The stack, then the actions.
    names: std.ArrayList([*:0]const u8) = .empty,
    running: std.ArrayList(Running) = .empty,
    /// The params and the view model of the view, if they are structs.
    structs: cstruct.Buffer,
    error_info: ErrorInfo = undefined,
    shown: Shown = undefined,
    rejected: Rejected = undefined,
    failed: Failed = undefined,
    event: Event = undefined,

    const absent = std.math.maxInt(usize);

    /// The view of a `shown` event: its index in the machine, and how its
    /// params and its view model cross.
    pub const View = struct {
        id: u32 = 0,
        params: Slot = .json,
        view_model: Slot = .json,
    };

    pub fn init(gpa: Allocator) EventBuffer {
        return .{ .gpa = gpa, .text = .init(gpa), .structs = .init(gpa) };
    }

    pub fn deinit(b: *EventBuffer) void {
        b.text.deinit();
        b.offsets.deinit(b.gpa);
        b.names.deinit(b.gpa);
        b.running.deinit(b.gpa);
        b.structs.deinit();
        b.* = undefined;
    }

    /// The event as the ABI passes it, valid until the next `fill` or
    /// `deinit`. `event` is not `requested`. `view` is that of a `shown` event.
    pub fn fill(b: *EventBuffer, event: rt_mod.Event, view: View) Allocator.Error!*const Event {
        b.text.writer.end = 0;
        b.structs.clear();
        b.offsets.clearRetainingCapacity();
        b.names.clearRetainingCapacity();
        b.running.clearRetainingCapacity();
        // The strings are written first: `text` moves when it grows.
        switch (event) {
            .shown => |shown| {
                try b.names.ensureTotalCapacity(b.gpa, shown.stack.len + shown.actions.len);
                try b.running.ensureTotalCapacity(b.gpa, shown.running.len);
                try b.string(shown.view);
                const params_at = try b.shaped(view.params, shown.params);
                const view_model_at = try b.shaped(view.view_model, shown.view_model);
                try b.optional(if (shown.@"error") |e| e.name else null);
                try b.optional(if (shown.@"error") |e| e.cause else null);
                try b.optional(shown.busy);
                for (shown.stack) |name| try b.string(name);
                for (shown.actions) |name| try b.string(name);
                for (shown.running) |r| {
                    try b.string(r.op_name);
                    try b.optional(r.task);
                }

                var next: usize = 6;
                for (0..shown.stack.len + shown.actions.len) |_| {
                    b.names.appendAssumeCapacity(b.at(next).?);
                    next += 1;
                }
                for (shown.running) |r| {
                    b.running.appendAssumeCapacity(.{
                        .id = r.id,
                        .op = b.at(next).?,
                        .task = b.at(next + 1),
                        .mode = switch (r.mode) {
                            .blocking => .blocking,
                            .detached => .detached,
                            .concurrent => .concurrent,
                        },
                        .cancellable = @intFromBool(r.cancellable),
                        .cancelling = @intFromBool(r.cancelling),
                    });
                    next += 2;
                }
                b.structs.finish();
                if (shown.@"error" != null) b.error_info = .{ .name = b.at(3).?, .cause = b.at(4).? };
                b.shown = .{
                    .revision = shown.revision,
                    .view = b.at(0).?,
                    .view_id = view.id,
                    .kind = switch (shown.kind) {
                        .main => .main,
                        .dialog => .dialog,
                        .foldout => .foldout,
                        .popover => .popover,
                        .menu => .menu,
                    },
                    .params = b.pointer(view.params, params_at, 1),
                    .stack = b.names.items.ptr,
                    .stack_len = shown.stack.len,
                    .@"error" = if (shown.@"error" != null) &b.error_info else null,
                    .view_model = b.pointer(view.view_model, view_model_at, 2),
                    .actions = b.names.items.ptr + shown.stack.len,
                    .actions_len = shown.actions.len,
                    .busy = b.at(5),
                    .running = b.running.items.ptr,
                    .running_len = shown.running.len,
                };
                b.event = .{ .type = .shown, .shown = &b.shown };
            },
            .rejected => |rejected| {
                try b.string(rejected.action);
                try b.string(rejected.reason);
                b.rejected = .{ .action = b.at(0).?, .reason = b.at(1).? };
                b.event = .{ .type = .rejected, .rejected = &b.rejected };
            },
            .finished => b.event = .{ .type = .finished },
            .failed => |failed| {
                try b.string(failed.name);
                try b.string(failed.cause);
                b.failed = .{ .@"error" = b.at(0).?, .cause = b.at(1).? };
                b.event = .{ .type = .failed, .failed = &b.failed };
            },
            .requested => unreachable, // the host runs requests; it doesn't push them
        }
        return &b.event;
    }

    /// Writes `value` as `slot` says: as a struct, or as the next string,
    /// JSON text or absent. Returns where a struct is.
    fn shaped(b: *EventBuffer, slot: Slot, value: Value) Allocator.Error!usize {
        switch (slot) {
            .none => try b.optional(null),
            .json => try b.json(value),
            .@"struct" => |layout| {
                try b.optional(null);
                return b.structs.write(layout, value);
            },
        }
        return 0;
    }

    /// What `shaped` wrote, once all is written: the struct at `struct_at`,
    /// or string number `index`.
    fn pointer(b: *const EventBuffer, slot: Slot, struct_at: usize, index: usize) Shaped {
        return if (slot == .@"struct") b.structs.at(struct_at) else b.at(index);
    }

    fn string(b: *EventBuffer, s: []const u8) Allocator.Error!void {
        const w = &b.text.writer;
        try b.offsets.append(b.gpa, w.end);
        w.writeAll(s) catch return error.OutOfMemory;
        w.writeByte(0) catch return error.OutOfMemory;
    }

    fn optional(b: *EventBuffer, s: ?[]const u8) Allocator.Error!void {
        if (s) |present| return b.string(present);
        try b.offsets.append(b.gpa, absent);
    }

    fn json(b: *EventBuffer, value: Value) Allocator.Error!void {
        const w = &b.text.writer;
        try b.offsets.append(b.gpa, w.end);
        std.json.Stringify.value(value, .{}, w) catch return error.OutOfMemory;
        w.writeByte(0) catch return error.OutOfMemory;
    }

    /// The string written as number `index`, once all are written.
    fn at(b: *const EventBuffer, index: usize) ?[*:0]const u8 {
        const offset = b.offsets.items[index];
        if (offset == absent) return null;
        return @ptrCast(b.text.writer.buffer[offset..].ptr);
    }
};

/// The functions of the ABI for `Project`, in the C calling convention.
pub fn Abi(comptime Project: type) type {
    return struct {
        pub const Core = struct {
            gpa: Allocator,
            threaded: Io.Threaded,
            project: *Project,
            runtime: *Runtime,
            host: *Host,
            on_event: EventFn,
            on_effect: ?EffectFn,
            ctx: ?*anyopaque,
            /// The event of the callback that is running. Core thread only.
            events: EventBuffer,
            /// The strings of the effect callback that is running. Core thread only.
            buffer: Writer.Allocating,
            /// Its payload, if that is a struct. Core thread only.
            structs: cstruct.Buffer,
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
                .buffer = .init(gpa),
                .structs = .init(gpa),
            };
            errdefer core.threaded.deinit();
            const io = core.threaded.io();
            core.project = try Project.create(gpa, io);
            errdefer core.project.destroy();
            core.runtime = try Runtime.create(gpa, Project.machine, core.project.app(), .{});
            errdefer core.runtime.destroy();
            core.host = try Host.create(gpa, io, core.runtime, .{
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
            c.buffer.deinit();
            c.structs.deinit();
            c.gpa.destroy(c);
        }

        // ---- messages: queued for the core thread; they return at once ----

        pub fn start(core: *Core) callconv(.c) void {
            core.host.start() catch core.host.reportOutOfMemory();
        }

        /// `revision` and `view_id` are those of the `shown` event the user
        /// acted on. `view_id` and `action` say what `payload` points to. An
        /// action sent for another view than the top one is rejected.
        pub fn send(
            core: *Core,
            revision: u64,
            view_id: u32,
            action: [*:0]const u8,
            payload: Shaped,
        ) callconv(.c) void {
            const name = std.mem.span(action);
            const slot: Slot = .payload(Project.machine, view_id, name);
            core.host.sendFrom(view_id, name, slot.data(payload), revision) catch core.host.reportOutOfMemory();
        }

        /// `form` says what `fields` points to.
        pub fn edit(core: *Core, revision: u64, form: [*:0]const u8, fields: Shaped) callconv(.c) void {
            const name = std.mem.span(form);
            const slot: Slot = .fields(Project.machine, name);
            core.host.edit(name, slot.data(fields), revision) catch core.host.reportOutOfMemory();
        }

        /// The outcome of the shell effect `request_id`. `op_id` is the one
        /// the effect callback was passed; it says what `outcome.result`
        /// points to. An unknown `op_id`, a null `outcome` or an `error_id`
        /// that isn't the one of the error's name fails the request as
        /// `Internal`.
        pub fn resolve(core: *Core, request_id: u64, op_id: u32, outcome: ?*const Outcome) callconv(.c) void {
            core.host.resolve(request_id, reported(op_id, outcome)) catch core.host.reportOutOfMemory();
        }

        fn reported(op_id: u32, outcome: ?*const Outcome) host_mod.Reported {
            const machine: *const m.Machine = Project.machine;
            if (op_id >= machine.operations.len)
                return .{ .failure = .{ .name = "Internal", .cause = "resolved with an unknown operation id" } };
            const o = outcome orelse
                return .{ .failure = .{ .name = "Internal", .cause = "resolved without an outcome" } };
            if (o.@"error") |e| {
                const name = std.mem.span(e.name);
                if (e.error_id != errorId(machine, name)) return .{ .failure = .{
                    .name = "Internal",
                    .cause = "resolved with an error id that isn't its name's",
                } };
                return .{ .failure = .{
                    .name = name,
                    .cause = if (e.cause) |cause| std.mem.span(cause) else "",
                    .data = Slot.errorData(machine, e.error_id).data(e.data),
                } };
            }
            return .{ .result = Slot.result(machine, op_id).data(o.result) };
        }

        pub fn cancel(core: *Core, request_id: u64) callconv(.c) void {
            core.host.cancel(request_id) catch core.host.reportOutOfMemory();
        }

        /// `kind` says what `data` points to.
        pub fn notify(core: *Core, kind: [*:0]const u8, data: Shaped) callconv(.c) void {
            const name = std.mem.span(kind);
            const slot: Slot = .notification(Project.machine, name);
            core.host.notify(name, slot.data(data)) catch core.host.reportOutOfMemory();
        }

        // ---- queries: answered by the core thread; not from inside a callback ----

        /// A window of a long list, to be freed with `free`. The list of the
        /// view shown at `revision` says what its items are. Null if the
        /// revision is stale, the view has no such list, or it is called from
        /// inside a callback.
        pub fn slice(core: *Core, revision: u64, list: [*:0]const u8, offset: u32, limit: u32) callconv(.c) ?*Window {
            return trySlice(core, revision, std.mem.span(list), offset, limit) catch |e| switch (e) {
                error.OutOfMemory => {
                    core.host.reportOutOfMemory();
                    return null;
                },
                error.WouldDeadlock => return null,
            };
        }

        /// A window and the memory its items are in.
        const Owned = struct {
            window: Window,
            structs: cstruct.Buffer,
            text: ?[:0]u8 = null,
        };

        fn trySlice(core: *Core, revision: u64, list: []const u8, offset: u32, limit: u32) Host.SliceError!?*Window {
            var arena: std.heap.ArenaAllocator = .init(core.gpa);
            defer arena.deinit();
            const window = try core.host.slice(arena.allocator(), list, offset, limit, revision) orelse return null;
            const owned = try core.gpa.create(Owned);
            owned.* = .{ .window = .{ .items = null, .items_len = window.items.len }, .structs = .init(core.gpa) };
            errdefer {
                owned.structs.deinit();
                core.gpa.destroy(owned);
            }
            // The host found the list on that view.
            switch (Slot.item(Project.machine, window.view, list).?) {
                .none => unreachable, // an item has a schema
                .json => {
                    var text: Writer.Allocating = .init(core.gpa);
                    defer text.deinit();
                    std.json.Stringify.value(window.items, .{}, &text.writer) catch return error.OutOfMemory;
                    const t = try text.toOwnedSliceSentinel(0);
                    owned.text = t;
                    owned.window.items = t.ptr;
                },
                .@"struct" => |layout| {
                    const at = try owned.structs.writeArray(layout, window.items);
                    owned.structs.finish();
                    if (window.items.len != 0) owned.window.items = owned.structs.at(at);
                },
            }
            return &owned.window;
        }

        /// Frees a window that `slice` returned.
        pub fn free(core: *Core, window: ?*Window) callconv(.c) void {
            const w = window orelse return;
            const owned: *Owned = @fieldParentPtr("window", w);
            owned.structs.deinit();
            if (owned.text) |t| core.gpa.free(t);
            core.gpa.destroy(owned);
        }

        // ---- callbacks, on the core thread ----

        fn onEvent(ctx: ?*anyopaque, event: rt_mod.Event) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const machine: *const m.Machine = Project.machine;
            var view: EventBuffer.View = .{};
            if (event == .shown) {
                // Every view the runtime shows is one of the machine's.
                const index = for (machine.views, 0..) |v, i| {
                    if (std.mem.eql(u8, v.name, event.shown.view)) break i;
                } else unreachable;
                view = .{
                    .id = @intCast(index),
                    .params = .params(machine, index),
                    .view_model = .viewModel(machine, index),
                };
            }
            const built = core.events.fill(event, view) catch {
                // The host reports that once, with an event that needs no memory.
                core.host.reportOutOfMemory();
                if (event == .failed) core.on_event(core.ctx, &out_of_memory_event);
                return;
            };
            core.on_event(core.ctx, built);
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Request) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const w = &core.buffer.writer;
            w.end = 0;
            core.structs.clear();
            const slots: [2]Slot = .{
                .request(Project.machine, request.call.op),
                .subject(Project.machine, request.call.op),
            };
            const written = writeEffect(w, &core.structs, slots, request) catch {
                core.host.reportOutOfMemory();
                return;
            };
            core.structs.finish();
            const strings = core.buffer.written();
            const ends = written.ends;
            var values: [2]Shaped = undefined;
            for (&values, slots, written.structs, 0..) |*v, slot, at, i| v.* = switch (slot) {
                .none => null,
                .json => strings[ends[i] + 1 .. ends[i + 1] :0].ptr,
                .@"struct" => core.structs.at(at),
            };
            core.on_effect.?(core.ctx, request.call.id, request.call.op, strings[0..ends[0] :0], values[0], values[1]);
        }

        /// Writes the operation, then the payload and the subject: each
        /// that is JSON text as text, each that is a struct as a struct. Each
        /// text is followed by a zero byte. Returns where the zero bytes are,
        /// and where the structs are.
        fn writeEffect(
            w: *Writer,
            structs: *cstruct.Buffer,
            slots: [2]Slot,
            request: *const Request,
        ) (Writer.Error || Allocator.Error)!struct { ends: [3]usize, structs: [2]usize } {
            var ends: [3]usize = undefined;
            var at: [2]usize = .{ 0, 0 };
            try w.writeAll(request.call.op_name);
            ends[0] = w.end;
            try w.writeByte(0);
            const values: [2]Value = .{ request.payload, request.subject };
            for (slots, values, 0..) |slot, value, i| {
                switch (slot) {
                    .none => {},
                    .json => try std.json.Stringify.value(value, .{}, w),
                    .@"struct" => |layout| at[i] = try structs.write(layout, value),
                }
                ends[i + 1] = w.end;
                try w.writeByte(0);
            }
            return .{ .ends = ends, .structs = at };
        }

        fn errorId(machine: *const m.Machine, name: []const u8) u32 {
            for (machine.error_data, 1..) |d, id| if (std.mem.eql(u8, d.name, name)) return @intCast(id);
            return error_undeclared;
        }
    };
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
