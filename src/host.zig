//! The host: drives a `Runtime` from one core thread. Messages from any
//! thread are queued in a mailbox and handled in arrival order. Events are
//! pushed to a callback on the core thread, requests go to executors on the
//! threads of an `Io`, or to the shell as effects.
//!
//! Threads: every function of `Host` except `create` and `destroy` may be
//! called from any thread, also from inside a callback; `slice` waits for the
//! core thread, so it must not be called from inside one. The allocator must
//! be thread-safe. Between `create` and `destroy` only the core thread touches
//! the runtime and the app core.
//!
//! Memory: what a callback is handed is valid only during the callback.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const Value = std.json.Value;
const m = @import("machine.zig");
const json = @import("json.zig");
const cstruct = @import("cstruct.zig");
const typed_mod = @import("typed.zig");
const rt_mod = @import("runtime.zig");
const Runtime = rt_mod.Runtime;
const Event = rt_mod.Event;
const Request = rt_mod.Request;
const Outcome = rt_mod.Outcome;
const OpError = rt_mod.OpError;

/// JSON that crosses into the core thread: as text, which the core thread
/// parses, as a value, or as a C struct. Each is copied when the message is
/// queued, a struct as the value it holds.
pub const Data = union(enum) {
    none,
    text: []const u8,
    value: Value,
    @"struct": struct { layout: *const cstruct.Struct, ptr: *const anyopaque },

    fn copy(data: Data, a: Allocator) Allocator.Error!Data {
        return switch (data) {
            .none => .none,
            .text => |t| .{ .text = try a.dupe(u8, t) },
            .value => |v| .{ .value = try json.clone(a, v) },
            .@"struct" => |s| .{ .value = try cstruct.read(a, s.layout, s.ptr) },
        };
    }

    /// Null for `none`. Text is parsed into `a`.
    fn parse(data: Data, a: Allocator) error{ OutOfMemory, InvalidJson }!?Value {
        return switch (data) {
            .none => null,
            .value => |v| v,
            .@"struct" => unreachable, // copied as a value when it was queued
            .text => |t| std.json.parseFromSliceLeaky(Value, a, t, .{}) catch |e| switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.InvalidJson,
            },
        };
    }
};

/// What a shell reports for an effect: its result, or the error it ended with.
pub const Reported = union(enum) {
    result: Data,
    failure: struct { name: []const u8, cause: []const u8 = "", data: Data = .none },

    fn copy(reported: Reported, a: Allocator) Allocator.Error!Reported {
        return switch (reported) {
            .result => |r| .{ .result = try r.copy(a) },
            .failure => |f| .{ .failure = .{
                .name = try a.dupe(u8, f.name),
                .cause = try a.dupe(u8, f.cause),
                .data = try f.data.copy(a),
            } },
        };
    }
};

/// One request on its way through an executor. `run` gets it on a worker
/// thread and may use every field but `host`'s internals.
pub const Job = struct {
    id: u64,
    op: []const u8,
    payload: Value,
    /// What the request acts on, as the app core named it.
    subject: Value,
    /// Lives as long as the job. The outcome `run` returns is allocated here.
    arena: Allocator,
    io: Io,
    host: *Host,
    executor: ?Executor,
    cancelled: std.atomic.Value(bool) = .init(false),
    /// The error `fail` ended the request with.
    failure: ?OpError = null,
    outcome: Outcome = undefined,
    done: Message,
    arena_state: ArenaAllocator,

    /// The request was cancelled or replaced, or the host is shutting down.
    /// The executor should stop and return; what it returns is then ignored,
    /// except after `cancel`, where it resolves the request.
    pub fn isCancelled(job: *const Job) bool {
        return job.cancelled.load(.acquire);
    }

    /// Reports progress. A report is dropped if memory runs out.
    pub fn progress(job: *Job, data: Value) void {
        job.host.progress(job.id, .{ .value = data }) catch return;
    }

    /// Ends the request with an error: `return job.fail(err, cause)` from
    /// `run`. `err` is an error name, or a value of a tagged union whose field
    /// names are error names and whose payloads are their data, such as the
    /// `Failure` of a file `uim-gen --zig` wrote. The name, the cause and the
    /// data must live as long as the job; the data is copied into its arena.
    pub fn fail(job: *Job, err: anytype, cause: []const u8) error{ OpFailed, OutOfMemory } {
        job.failure = switch (@typeInfo(@TypeOf(err))) {
            .@"union" => blk: {
                const name, const data = try typed_mod.failureOf(job.arena, err);
                break :blk .{ .name = name, .cause = cause, .data = data };
            },
            else => .{ .name = err, .cause = cause },
        };
        return error.OpFailed;
    }

    /// The outcome of an error `run` returned.
    fn failed(job: *Job, err: anyerror) Outcome {
        if (err == error.OpFailed) if (job.failure) |f| return .{ .failure = f };
        if (err == error.Canceled) return .{ .failure = .{ .name = "Cancelled" } };
        return .{ .failure = .{ .name = "Internal", .cause = @errorName(err) } };
    }

    fn cancel(job: *Job) void {
        if (job.cancelled.swap(true, .acq_rel)) return;
        if (job.executor) |e| e.vtable.cancel(e.ptr, job);
    }
};

/// Runs requests. `run` is called on a worker thread and may block. `cancel`
/// is called from another thread while `run` is running, at most once per
/// job, and must not block.
pub const Executor = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        run: *const fn (*anyopaque, *Job) Outcome,
        cancel: *const fn (*anyopaque, *Job) void,
    };

    /// Wraps a pointer to an implementation. It declares
    /// `run(job: *Job) !Outcome`, and may declare `cancel(job: *Job) void`.
    /// An error from `run` is the error `Internal` of the operation;
    /// `error.Canceled` is the error `Cancelled`, and the error of `job.fail`
    /// the error it was given.
    pub fn of(impl: anytype) Executor {
        const T = @typeInfo(@TypeOf(impl)).pointer.child;
        const Wrap = struct {
            fn run(p: *anyopaque, job: *Job) Outcome {
                return implOf(T, p).run(job) catch |e| job.failed(e);
            }
            const vtable: VTable = .{ .run = run, .cancel = cancelOf(T) };
        };
        return .{ .ptr = impl, .vtable = &Wrap.vtable };
    }

    /// Wraps a pointer to an implementation of the operation `Op`, one of the
    /// `Op` namespace of a file `uim-gen --zig` wrote. The implementation
    /// declares `run(job: *Job, request: Op.Request) !Op.Result`, and may
    /// declare `cancel(job: *Job) void`. The job's payload is parsed into
    /// `Op.Request`, and the result is turned back into a value, which the
    /// runtime checks against the schema as before. Errors are those of `of`;
    /// a payload that doesn't parse is the error `Internal`.
    pub fn typed(comptime Op: type, impl: anytype) Executor {
        const T = @typeInfo(@TypeOf(impl)).pointer.child;
        const Wrap = struct {
            fn run(p: *anyopaque, job: *Job) Outcome {
                const request = typed_mod.fromValue(Op.Request, job.arena, job.payload) catch |e|
                    return .{ .failure = .{ .name = "Internal", .cause = switch (e) {
                        error.OutOfMemory => "OutOfMemory",
                        error.WrongType => "the payload has a value of another type than " ++
                            @typeName(Op.Request) ++ " says",
                        error.MissingField => "the payload lacks a field of " ++ @typeName(Op.Request),
                    } } };
                const result: Op.Result = implOf(T, p).run(job, request) catch |e| return job.failed(e);
                return .{ .result = typed_mod.toValue(job.arena, result) catch |e| return job.failed(e) };
            }
            const vtable: VTable = .{ .run = run, .cancel = cancelOf(T) };
        };
        return .{ .ptr = impl, .vtable = &Wrap.vtable };
    }

    fn implOf(comptime T: type, p: *anyopaque) *T {
        return @ptrCast(@alignCast(p));
    }

    fn cancelOf(comptime T: type) *const fn (*anyopaque, *Job) void {
        return struct {
            fn cancel(p: *anyopaque, job: *Job) void {
                if (@hasDecl(T, "cancel")) implOf(T, p).cancel(job);
            }
        }.cancel;
    }
};

/// The executor for an operation.
pub const Route = struct {
    op: []const u8,
    executor: Executor,
};

/// Starts a task every so often, for as long as the host lives.
pub const Timer = struct {
    task: []const u8,
    every: Io.Duration,
};

pub const Options = struct {
    /// Operations without a route are shell effects.
    routes: []const Route = &.{},
    timers: []const Timer = &.{},
    /// Passed to the callbacks.
    ctx: ?*anyopaque = null,
    /// Called on the core thread with `shown`, `rejected`, `finished` and
    /// `failed` events, never with `requested`.
    onEvent: *const fn (ctx: ?*anyopaque, event: Event) void,
    /// Called on the core thread with a shell effect to run. The shell
    /// reports back with `resolve`. Without it, a shell effect fails as
    /// `Internal`.
    onEffect: ?*const fn (ctx: ?*anyopaque, request: *const Request) void = null,
};

const Message = struct {
    next: ?*Message = null,
    body: Body,
    /// Owns the message and what its body points to. Null for a message that
    /// is part of something else.
    arena: ?ArenaAllocator = null,

    const Body = union(enum) {
        start,
        send: struct { action: []const u8, payload: Data, revision: ?u64, view: ?usize = null },
        edit: struct { form: []const u8, fields: Data, revision: ?u64 },
        resolve: struct { id: u64, outcome: Reported },
        progress: struct { id: u64, data: Data },
        cancel: u64,
        notify: struct { kind: []const u8, data: Data },
        start_task: m.Index,
        done: *Job,
        slice: *Query,
        out_of_memory,
        stop,
    };
};

const Query = struct {
    list: []const u8,
    offset: usize,
    limit: usize,
    revision: ?u64,
    arena: Allocator,
    result: Allocator.Error!?Host.Window = null,
    done: Io.Event = .unset,
    message: Message,
};

/// Messages in arrival order. Queuing never fails and never waits for the
/// core thread.
const Mailbox = struct {
    mutex: Io.Mutex = .init,
    filled: Io.Condition = .init,
    head: ?*Message = null,
    tail: ?*Message = null,

    fn push(mb: *Mailbox, io: Io, msg: *Message) void {
        msg.next = null;
        mb.mutex.lockUncancelable(io);
        if (mb.tail) |t| t.next = msg else mb.head = msg;
        mb.tail = msg;
        mb.mutex.unlock(io);
        mb.filled.signal(io);
    }

    /// Waits for a message.
    fn pop(mb: *Mailbox, io: Io) *Message {
        mb.mutex.lockUncancelable(io);
        defer mb.mutex.unlock(io);
        while (mb.head == null) mb.filled.waitUncancelable(io, &mb.mutex);
        return mb.take().?;
    }

    /// The next message if there is one. The caller holds the mutex or is the only thread left.
    fn take(mb: *Mailbox) ?*Message {
        const msg = mb.head orelse return null;
        mb.head = msg.next;
        if (mb.head == null) mb.tail = null;
        return msg;
    }
};

/// The host whose core thread this is.
threadlocal var on_core_thread_of: ?*const Host = null;

pub const Host = struct {
    gpa: Allocator,
    io: Io,
    runtime: *Runtime,
    options: Options,
    /// The executor of each operation, by its index; null for a shell effect.
    executors: []const ?Executor,
    mailbox: Mailbox = .{},
    /// Requests an executor is running, by id. Core thread only.
    jobs: std.AutoArrayHashMapUnmanaged(u64, *Job) = .empty,
    /// The executors' and the timers' threads.
    group: Io.Group = .init,
    core: Io.Future(void) = undefined,
    /// Holds what one message needs; reset when the next one starts.
    scratch: ArenaAllocator,
    /// Memory ran out: nothing is handled any more.
    dead: bool = false,
    lost_a_message: std.atomic.Value(bool) = .init(false),
    out_of_memory: Message = .{ .body = .out_of_memory },
    stop: Message = .{ .body = .stop },

    pub const CreateError = Allocator.Error || Io.ConcurrentError || error{ UnknownOperation, UnknownTask };

    /// Starts the core thread and the timers. `runtime` must not have been
    /// started, and must outlive the host.
    pub fn create(gpa: Allocator, io: Io, runtime: *Runtime, options: Options) CreateError!*Host {
        const machine = runtime.machine;
        const executors = try gpa.alloc(?Executor, machine.operations.len);
        errdefer gpa.free(executors);
        @memset(executors, null);
        for (options.routes) |route| {
            const op = indexOf(machine.operations, route.op) orelse return error.UnknownOperation;
            executors[op] = route.executor;
        }
        for (options.timers) |timer| _ = indexOf(machine.tasks, timer.task) orelse return error.UnknownTask;

        const host = try gpa.create(Host);
        errdefer gpa.destroy(host);
        host.* = .{
            .gpa = gpa,
            .io = io,
            .runtime = runtime,
            .options = options,
            .executors = executors,
            .scratch = .init(gpa),
        };
        host.core = try io.concurrent(run, .{host});
        errdefer host.shutDown();
        for (options.timers) |timer| {
            const task = indexOf(machine.tasks, timer.task).?;
            try host.group.concurrent(io, tick, .{ host, task, timer.every });
        }
        return host;
    }

    /// Stops the core thread once it has handled the messages queued so far,
    /// then waits for the executors, which are told to stop. No callback runs
    /// after it returns.
    pub fn destroy(host: *Host) void {
        host.shutDown();
        host.gpa.free(host.executors);
        host.gpa.destroy(host);
    }

    fn shutDown(host: *Host) void {
        host.mailbox.push(host.io, &host.stop);
        host.core.await(host.io);
        for (host.jobs.values()) |job| job.cancel();
        host.group.cancel(host.io);
        while (host.mailbox.take()) |msg| switch (msg.body) {
            .slice => |q| q.done.set(host.io),
            else => host.release(msg),
        };
        for (host.jobs.values()) |job| host.freeJob(job);
        host.jobs.deinit(host.gpa);
        host.scratch.deinit();
    }

    // ---- messages; safe from any thread ----

    /// Begins the session.
    pub fn start(host: *Host) Allocator.Error!void {
        const msg, _ = try host.newMessage();
        host.post(msg, .start);
    }

    /// Delivers a user action. `revision` is that of the `shown` event the user acted on.
    pub fn send(host: *Host, action: []const u8, payload: Data, revision: ?u64) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .send = .{
            .action = try a.dupe(u8, action),
            .payload = try payload.copy(a),
            .revision = revision,
        } });
    }

    /// Delivers a user action that was sent for the view with the index
    /// `view`. It is rejected unless that view is the top one.
    pub fn sendFrom(host: *Host, view: usize, action: []const u8, payload: Data, revision: ?u64) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .send = .{
            .action = try a.dupe(u8, action),
            .payload = try payload.copy(a),
            .revision = revision,
            .view = view,
        } });
    }

    /// Reports edited form fields.
    pub fn edit(host: *Host, form: []const u8, fields: Data, revision: ?u64) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .edit = .{
            .form = try a.dupe(u8, form),
            .fields = try fields.copy(a),
            .revision = revision,
        } });
    }

    /// Reports the outcome of a shell effect. A result without data is null.
    /// Text that is not JSON fails the request as `Internal`.
    pub fn resolve(host: *Host, request_id: u64, outcome: Reported) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .resolve = .{ .id = request_id, .outcome = try outcome.copy(a) } });
    }

    /// Reports progress of a request in flight.
    pub fn progress(host: *Host, request_id: u64, data: Data) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .progress = .{ .id = request_id, .data = try data.copy(a) } });
    }

    /// Asks to cancel a request in flight. Its executor is told.
    pub fn cancel(host: *Host, request_id: u64) Allocator.Error!void {
        const msg, _ = try host.newMessage();
        host.post(msg, .{ .cancel = request_id });
    }

    /// Reports a change from outside, such as a file watcher.
    pub fn notify(host: *Host, kind: []const u8, data: Data) Allocator.Error!void {
        const msg, const a = try host.newMessage();
        errdefer host.release(msg);
        host.post(msg, .{ .notify = .{ .kind = try a.dupe(u8, kind), .data = try data.copy(a) } });
    }

    /// Starts a background task. Nothing is reported if it can't start now.
    pub fn startTask(host: *Host, task: []const u8) (Allocator.Error || error{UnknownTask})!void {
        const index = indexOf(host.runtime.machine.tasks, task) orelse return error.UnknownTask;
        const msg, _ = try host.newMessage();
        host.post(msg, .{ .start_task = index });
    }

    /// For a caller that can't report a failed message call: the host fails
    /// with `OutOfMemory`, as it does when the core thread runs out of memory.
    pub fn reportOutOfMemory(host: *Host) void {
        if (host.lost_a_message.swap(true, .acq_rel)) return;
        host.mailbox.push(host.io, &host.out_of_memory);
    }

    // ---- queries; they wait for the core thread ----

    pub const SliceError = Allocator.Error || error{WouldDeadlock};

    /// A window into a long list of the top view's view model.
    pub const Window = struct {
        /// The index of the view whose list it is.
        view: m.Index,
        items: []const Value,
    };

    /// A window into a long list of the top view's view model, allocated in
    /// `arena`. Null if the request is stale, the view has no such list or no
    /// session runs. `error.WouldDeadlock` inside a callback.
    pub fn slice(
        host: *Host,
        arena: Allocator,
        list: []const u8,
        offset: usize,
        limit: usize,
        revision: ?u64,
    ) SliceError!?Window {
        if (on_core_thread_of == host) return error.WouldDeadlock;
        var query: Query = .{
            .list = list,
            .offset = offset,
            .limit = limit,
            .revision = revision,
            .arena = arena,
            .message = .{ .body = undefined },
        };
        query.message.body = .{ .slice = &query };
        host.mailbox.push(host.io, &query.message);
        query.done.waitUncancelable(host.io);
        return query.result;
    }

    // ---- the core thread ----

    fn run(host: *Host) void {
        on_core_thread_of = host;
        defer on_core_thread_of = null;
        while (true) {
            const msg = host.mailbox.pop(host.io);
            const last = msg.body == .stop;
            _ = host.scratch.reset(.retain_capacity);
            // Handling a message that is part of a job or a query may free it.
            const owned = msg.arena != null;
            host.handle(msg) catch host.die();
            if (owned) host.release(msg);
            if (last) return;
        }
    }

    fn die(host: *Host) void {
        if (host.dead) return;
        host.dead = true;
        host.options.onEvent(host.options.ctx, .{ .failed = .{
            .name = "OutOfMemory",
            .cause = "the host ran out of memory",
        } });
    }

    fn handle(host: *Host, msg: *Message) Allocator.Error!void {
        const rt = host.runtime;
        const a = host.scratch.allocator();
        if (host.dead) return switch (msg.body) {
            .slice => |q| q.done.set(host.io),
            .done => |job| host.forget(job),
            else => {},
        };
        switch (msg.body) {
            .stop => return,
            .out_of_memory => return host.die(),
            .start => try host.deliver("start", rt.start()),
            .send => |s| {
                if (s.view) |view| if (rt.top()) |frame| {
                    if (frame.view != view) return host.reject(s.action, "sent for another view than the one shown");
                };
                const payload = s.payload.parse(a) catch |e| return host.refuse(s.action, e);
                try host.deliver(s.action, rt.send(s.action, payload, s.revision));
            },
            .edit => |e| {
                const label = try a.print("edit:{s}", .{e.form});
                const fields = e.fields.parse(a) catch |err| return host.refuse(label, err);
                try host.deliver(label, rt.edit(e.form, fields orelse json.emptyObject(), e.revision));
            },
            .notify => |n| {
                const label = try a.print("notify:{s}", .{n.kind});
                const data = n.data.parse(a) catch |e| return host.refuse(label, e);
                try host.deliver(label, rt.notify(n.kind, data orelse .null));
            },
            .progress => |p| {
                if (!rt.isInFlight(p.id)) return;
                // A report that isn't JSON is dropped; the request goes on.
                const data = p.data.parse(a) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.InvalidJson => return,
                };
                try host.deliver("progress", rt.progress(p.id, data orelse .null));
            },
            .resolve => |r| {
                if (!rt.isInFlight(r.id)) return;
                const label = try a.print("resolve:{d}", .{r.id});
                if (host.jobs.contains(r.id)) return host.reject(label, "an executor runs this request");
                try host.deliver(label, rt.resolve(r.id, try outcomeOf(a, r.outcome)));
            },
            .cancel => |id| {
                const label = try a.print("cancel:{d}", .{id});
                const request = rt.cancel(id) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return host.reject(label, reasonOf(e)),
                };
                if (request == null) return;
                if (host.jobs.get(id)) |job| job.cancel();
                try host.deliver(label, rt.refresh());
            },
            .start_task => |task| {
                // A task that can't start now is not the shell's business.
                const event = rt.startTask(task) catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return,
                };
                if (event != .rejected) try host.emit(event);
            },
            .done => |job| {
                defer host.forget(job);
                if (rt.isInFlight(job.id)) try host.deliver("resolve", rt.resolve(job.id, job.outcome));
            },
            .slice => |q| {
                defer q.done.set(host.io);
                q.result = host.answer(q);
            },
        }
        // Work nobody waits for any more is told to stop.
        for (host.jobs.values()) |job| if (!rt.isInFlight(job.id)) job.cancel();
    }

    /// Hands on what the runtime made of a message. A call that broke the
    /// runtime's contract is rejected.
    fn deliver(host: *Host, label: []const u8, result: rt_mod.Error!Event) Allocator.Error!void {
        const event = result catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return host.reject(label, reasonOf(e)),
        };
        try host.emit(event);
    }

    /// Runs the requests the message made and pushes its event. A request the
    /// machine waits for becomes a `shown` event with `busy` set.
    fn emit(host: *Host, first: Event) Allocator.Error!void {
        const rt = host.runtime;
        var event = first;
        if (event == .requested) {
            try host.dispatch(event.requested);
            event = rt.refresh() catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable, // a session that made a request has started
            };
        }
        const started = rt.takeStarted() catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable, // it only allocates
        };
        for (started) |request| try host.dispatch(request);
        // With no view open yet, there is nothing to show while it waits.
        if (event != .requested) host.options.onEvent(host.options.ctx, event);
    }

    fn reject(host: *Host, label: []const u8, reason: []const u8) void {
        host.options.onEvent(host.options.ctx, .{ .rejected = .{
            .action = label,
            .reason = reason,
            .shown = host.runtime.last_shown,
        } });
    }

    fn refuse(host: *Host, label: []const u8, e: error{ OutOfMemory, InvalidJson }) Allocator.Error!void {
        switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidJson => host.reject(label, "invalid JSON"),
        }
    }

    fn answer(host: *Host, q: *const Query) Allocator.Error!?Window {
        const rt = host.runtime;
        const failed_before = rt.status == .failed;
        const items = rt.slice(q.list, q.offset, q.limit, q.revision) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        // A `slice` hook that broke its contract fails the machine.
        if (!failed_before and rt.status == .failed) host.options.onEvent(host.options.ctx, .{ .failed = rt.failed });
        const array = try json.clone(q.arena, items orelse return null);
        return .{ .view = rt.top().?.view, .items = array.array.items };
    }

    // ---- requests ----

    /// Passes a request on: to its executor on a worker thread, or to the shell.
    fn dispatch(host: *Host, request: *const Request) Allocator.Error!void {
        const executor = host.executors[request.call.op] orelse {
            if (host.options.onEffect) |onEffect| return onEffect(host.options.ctx, request);
            return host.failLater(request, "no executor and no shell runs this operation");
        };
        const job = try host.newJob(request, executor);
        host.group.concurrent(host.io, work, .{job}) catch {
            job.outcome = .{ .failure = .{ .name = "Internal", .cause = "no thread to run the executor on" } };
            host.mailbox.push(host.io, &job.done);
        };
    }

    /// Fails a request once the current message is handled.
    fn failLater(host: *Host, request: *const Request, cause: []const u8) Allocator.Error!void {
        const job = try host.newJob(request, null);
        job.outcome = .{ .failure = .{ .name = "Internal", .cause = cause } };
        host.mailbox.push(host.io, &job.done);
    }

    /// On a worker thread.
    fn work(job: *Job) void {
        const executor = job.executor.?;
        job.outcome = executor.vtable.run(executor.ptr, job);
        // The core thread may free the job as soon as it is queued.
        job.host.mailbox.push(job.io, &job.done);
    }

    /// On a timer's thread.
    fn tick(host: *Host, task: m.Index, every: Io.Duration) Io.Cancelable!void {
        while (true) {
            try host.io.sleep(every, .awake);
            // A tick is skipped if memory runs out.
            const msg, _ = host.newMessage() catch continue;
            host.post(msg, .{ .start_task = task });
        }
    }

    /// The executor works on a copy: the runtime frees a request that a newer one replaced.
    fn newJob(host: *Host, request: *const Request, executor: ?Executor) Allocator.Error!*Job {
        const job = try host.gpa.create(Job);
        job.* = .{
            .id = request.call.id,
            .op = request.call.op_name, // the machine's, which outlives the host
            .payload = undefined,
            .subject = undefined,
            .arena = undefined,
            .io = host.io,
            .host = host,
            .executor = executor,
            .done = .{ .body = .{ .done = job } },
            .arena_state = .init(host.gpa),
        };
        errdefer host.freeJob(job);
        job.arena = job.arena_state.allocator();
        job.payload = try json.clone(job.arena, request.payload);
        job.subject = try json.clone(job.arena, request.subject);
        try host.jobs.put(host.gpa, job.id, job);
        return job;
    }

    fn forget(host: *Host, job: *Job) void {
        _ = host.jobs.swapRemove(job.id);
        host.freeJob(job);
    }

    fn freeJob(host: *Host, job: *Job) void {
        job.arena_state.deinit();
        host.gpa.destroy(job);
    }

    // ---- message memory ----

    /// A message and the allocator for what its body points to.
    fn newMessage(host: *Host) Allocator.Error!struct { *Message, Allocator } {
        const msg = try host.gpa.create(Message);
        msg.* = .{ .body = undefined, .arena = .init(host.gpa) };
        return .{ msg, msg.arena.?.allocator() };
    }

    fn post(host: *Host, msg: *Message, body: Message.Body) void {
        msg.body = body;
        host.mailbox.push(host.io, msg);
    }

    fn release(host: *Host, msg: *Message) void {
        if (msg.arena) |*arena| {
            arena.deinit();
            host.gpa.destroy(msg);
        }
    }
};

/// The index of the operation or task called `name`.
fn indexOf(items: anytype, name: []const u8) ?m.Index {
    for (items, 0..) |item, i| if (std.mem.eql(u8, item.name, name)) return @intCast(i);
    return null;
}

fn reasonOf(e: rt_mod.Error) []const u8 {
    return switch (e) {
        error.OutOfMemory => unreachable, // handled by the caller
        error.AlreadyStarted => "the session has already started",
        error.NotRunning => "no session is running",
        error.UnknownRequest => "no such request",
        error.NotCancellable => "the operation can't be cancelled",
        error.NoSuchList => "no such list",
    };
}

/// The outcome a shell reported for an effect.
fn outcomeOf(a: Allocator, reported: Reported) Allocator.Error!Outcome {
    const data, const what = switch (reported) {
        .result => |r| .{ r, "the result is not JSON" },
        .failure => |f| .{ f.data, "the data of the error is not JSON" },
    };
    const value = data.parse(a) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidJson => return .{ .failure = .{ .name = "Internal", .cause = what } },
    } orelse .null;
    return switch (reported) {
        .result => .{ .result = value },
        .failure => |f| .{ .failure = .{ .name = f.name, .cause = f.cause, .data = value } },
    };
}
