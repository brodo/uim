//! The C ABI of a core built on `Host`: one opaque core, message calls that
//! only queue, and two callbacks that run on the core thread. All data is
//! UTF-8 JSON.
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
//! Memory: a string passed to a callback is valid only during the callback.
//! A string passed to a function is copied before the function returns. The
//! string `slice` returns belongs to the caller, who frees it with `free`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = std.Io.Writer;
const Value = std.json.Value;
const host_mod = @import("host.zig");
const Host = host_mod.Host;
const rt_mod = @import("runtime.zig");
const Runtime = rt_mod.Runtime;
const Event = rt_mod.Event;
const Request = rt_mod.Request;

/// Receives every event as JSON (`writeEvent`), on the core thread.
pub const EventFn = *const fn (ctx: ?*anyopaque, event_json: [*:0]const u8) callconv(.c) void;

/// Receives a shell effect to run, on the core thread. The shell reports its
/// outcome with `resolve`.
pub const EffectFn = *const fn (
    ctx: ?*anyopaque,
    request_id: u64,
    op: [*:0]const u8,
    payload_json: [*:0]const u8,
    subject_json: [*:0]const u8,
) callconv(.c) void;

/// What the shell gets when even the event can't be written.
const out_of_memory_event = "{\"type\":\"failed\",\"error\":\"OutOfMemory\",\"cause\":\"the host ran out of memory\"}";

/// Writes an event as one JSON object with a `type`:
/// - `shown`: `view`, `kind`, `params`, `stack`, `error` (null or `name` and `cause`),
///   `viewModel`, `actions`, `busy` (null or an operation), `running` (each with `id`, `op`,
///   `mode`, `task`, `cancellable`, `cancelling`) and `revision`
/// - `rejected`: `action` and `reason`
/// - `finished`
/// - `failed`: `error` and `cause`
pub fn writeEvent(w: *Writer, event: Event) Writer.Error!void {
    var s: std.json.Stringify = .{ .writer = w };
    try s.beginObject();
    try s.objectField("type");
    switch (event) {
        .shown => |shown| {
            try s.write("shown");
            try s.objectField("view");
            try s.write(shown.view);
            try s.objectField("kind");
            try s.write(@tagName(shown.kind));
            try s.objectField("params");
            try s.write(shown.params);
            try s.objectField("stack");
            try s.write(shown.stack);
            try s.objectField("error");
            if (shown.@"error") |e| {
                try s.beginObject();
                try s.objectField("name");
                try s.write(e.name);
                try s.objectField("cause");
                try s.write(e.cause);
                try s.endObject();
            } else try s.write(null);
            try s.objectField("viewModel");
            try s.write(shown.view_model);
            try s.objectField("actions");
            try s.write(shown.actions);
            try s.objectField("busy");
            try s.write(shown.busy);
            try s.objectField("running");
            try s.beginArray();
            for (shown.running) |r| {
                try s.beginObject();
                try s.objectField("id");
                try s.write(r.id);
                try s.objectField("op");
                try s.write(r.op_name);
                try s.objectField("mode");
                try s.write(@tagName(r.mode));
                try s.objectField("task");
                try s.write(r.task);
                try s.objectField("cancellable");
                try s.write(r.cancellable);
                try s.objectField("cancelling");
                try s.write(r.cancelling);
                try s.endObject();
            }
            try s.endArray();
            try s.objectField("revision");
            try s.write(shown.revision);
        },
        .rejected => |rejected| {
            try s.write("rejected");
            try s.objectField("action");
            try s.write(rejected.action);
            try s.objectField("reason");
            try s.write(rejected.reason);
        },
        .finished => try s.write("finished"),
        .failed => |failed| {
            try s.write("failed");
            try s.objectField("error");
            try s.write(failed.name);
            try s.objectField("cause");
            try s.write(failed.cause);
        },
        .requested => unreachable, // the host runs requests; it doesn't push them
    }
    try s.endObject();
}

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
            /// The strings of the callback that is running. Core thread only.
            buffer: Writer.Allocating,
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
                .buffer = .init(gpa),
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
            c.buffer.deinit();
            c.gpa.destroy(c);
        }

        // ---- messages: queued for the core thread; they return at once ----

        pub fn start(core: *Core) callconv(.c) void {
            core.host.start() catch core.host.reportOutOfMemory();
        }

        /// `revision` is that of the `shown` event the user acted on.
        pub fn send(core: *Core, revision: u64, action: [*:0]const u8, payload_json: ?[*:0]const u8) callconv(.c) void {
            core.host.send(std.mem.span(action), data(payload_json), revision) catch core.host.reportOutOfMemory();
        }

        pub fn edit(core: *Core, revision: u64, form: [*:0]const u8, fields_json: ?[*:0]const u8) callconv(.c) void {
            core.host.edit(std.mem.span(form), data(fields_json), revision) catch core.host.reportOutOfMemory();
        }

        /// The outcome of a shell effect: `{"result": …}` or `{"error": {"name": …, "cause": …, "data": …}}`.
        pub fn resolve(core: *Core, request_id: u64, outcome_json: ?[*:0]const u8) callconv(.c) void {
            core.host.resolve(request_id, data(outcome_json)) catch core.host.reportOutOfMemory();
        }

        pub fn cancel(core: *Core, request_id: u64) callconv(.c) void {
            core.host.cancel(request_id) catch core.host.reportOutOfMemory();
        }

        pub fn notify(core: *Core, kind: [*:0]const u8, data_json: ?[*:0]const u8) callconv(.c) void {
            core.host.notify(std.mem.span(kind), data(data_json)) catch core.host.reportOutOfMemory();
        }

        // ---- queries: answered by the core thread; not from inside a callback ----

        /// A window of a long list as JSON, to be freed with `free`. Null if
        /// the revision is stale, the view has no such list, or it is called
        /// from inside a callback.
        pub fn slice(core: *Core, revision: u64, list: [*:0]const u8, offset: u32, limit: u32) callconv(.c) ?[*:0]u8 {
            const text = core.host.slice(core.gpa, std.mem.span(list), offset, limit, revision) catch |e| switch (e) {
                error.OutOfMemory => {
                    core.host.reportOutOfMemory();
                    return null;
                },
                error.WouldDeadlock => return null,
            };
            return if (text) |t| t.ptr else null;
        }

        /// Frees a string that `slice` returned.
        pub fn free(core: *Core, text: ?[*:0]u8) callconv(.c) void {
            if (text) |t| core.gpa.free(std.mem.span(t));
        }

        // ---- callbacks, on the core thread ----

        fn onEvent(ctx: ?*anyopaque, event: Event) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const w = &core.buffer.writer;
            w.end = 0;
            const written = if (writeEvent(w, event)) |_| w.writeByte(0) else |e| e;
            written catch {
                // The host reports that once; it is small enough to fit after that.
                core.host.reportOutOfMemory();
                if (event == .failed) core.on_event(core.ctx, out_of_memory_event);
                return;
            };
            const text = core.buffer.written();
            core.on_event(core.ctx, text[0 .. text.len - 1 :0]);
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Request) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const w = &core.buffer.writer;
            w.end = 0;
            const ends = writeEffect(w, request) catch {
                core.host.reportOutOfMemory();
                return;
            };
            const text = core.buffer.written();
            core.on_effect.?(
                core.ctx,
                request.call.id,
                text[0..ends[0] :0],
                text[ends[0] + 1 .. ends[1] :0],
                text[ends[1] + 1 .. ends[2] :0],
            );
        }

        /// Writes the operation, the payload and the subject, each followed by
        /// a zero byte. Returns where the zero bytes are.
        fn writeEffect(w: *Writer, request: *const Request) Writer.Error![3]usize {
            var ends: [3]usize = undefined;
            try w.writeAll(request.call.op_name);
            ends[0] = w.end;
            try w.writeByte(0);
            try std.json.Stringify.value(request.payload, .{}, w);
            ends[1] = w.end;
            try w.writeByte(0);
            try std.json.Stringify.value(request.subject, .{}, w);
            ends[2] = w.end;
            try w.writeByte(0);
            return ends;
        }

        fn data(text: ?[*:0]const u8) host_mod.Data {
            return if (text) |t| .{ .text = std.mem.span(t) } else .none;
        }
    };
}

/// Exports the ABI of `Project` as `<prefix>_create`, `<prefix>_destroy`,
/// `<prefix>_start`, `<prefix>_send`, `<prefix>_edit`, `<prefix>_resolve`,
/// `<prefix>_cancel`, `<prefix>_notify`, `<prefix>_slice` and `<prefix>_free`.
pub fn exportAll(comptime Project: type, comptime prefix: []const u8) void {
    const F = Abi(Project);
    const names = .{ "create", "destroy", "start", "send", "edit", "resolve", "cancel", "notify", "slice", "free" };
    inline for (names) |name| {
        @export(&@field(F, name), .{ .name = prefix ++ "_" ++ name });
    }
}
