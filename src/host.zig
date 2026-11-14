//! The host: drives a `Runtime(M)` from one core thread. Messages from any
//! thread are queued in a mailbox and handled in arrival order. Events are
//! pushed to a callback on the core thread, requests go to executors on the
//! threads of an `Io`, or to the shell as effects.
//!
//! Threads: every function of a host except `create` and `destroy` may be
//! called from any thread, also from inside a callback; `slice` waits for the
//! core thread, so it must not be called from inside one. The allocator must
//! be thread-safe. Between `create` and `destroy` only the core thread touches
//! the runtime and the app core.
//!
//! Memory: what a callback is handed is valid only during the callback. What
//! a message call is handed is copied before the call returns. A job holds
//! the runtime's request (`Runtime.retain`) and reads its payload and its
//! subject, so a request is not copied for its executor. A window is built
//! in the arena of the caller of `slice`, who waits for it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const typed = @import("typed.zig");
const rt_mod = @import("runtime.zig");

/// Messages in arrival order. Queuing never fails and never waits for the
/// core thread.
fn Mailbox(comptime Message: type) type {
    return struct {
        const Self = @This();

        mutex: Io.Mutex = .init,
        filled: Io.Condition = .init,
        head: ?*Message = null,
        tail: ?*Message = null,

        fn push(mb: *Self, io: Io, msg: *Message) void {
            msg.next = null;
            mb.mutex.lockUncancelable(io);
            if (mb.tail) |t| t.next = msg else mb.head = msg;
            mb.tail = msg;
            mb.mutex.unlock(io);
            mb.filled.signal(io);
        }

        /// Waits for a message.
        fn pop(mb: *Self, io: Io) *Message {
            mb.mutex.lockUncancelable(io);
            defer mb.mutex.unlock(io);
            while (mb.head == null) mb.filled.waitUncancelable(io, &mb.mutex);
            return mb.take().?;
        }

        /// The next message if there is one. The caller holds the mutex or is the only thread left.
        fn take(mb: *Self) ?*Message {
            const msg = mb.head orelse return null;
            mb.head = msg.next;
            if (mb.head == null) mb.tail = null;
            return msg;
        }
    };
}

/// The host of the machine in `M`, a file `uim-gen` wrote.
pub fn Host(comptime M: type) type {
    return struct {
        const Self = @This();

        pub const Rt = rt_mod.Runtime(M);
        pub const Event = Rt.Event;
        pub const Request = Rt.Request;
        pub const Outcome = Rt.Outcome;
        pub const OpError = Rt.OpError;

        /// A machine without operations has no value of `M.Operation`, and
        /// so no request, no outcome and no job.
        const has_operations = M.machine.operations.len != 0;

        gpa: Allocator,
        io: Io,
        runtime: *Rt,
        options: Options,
        /// The executor of each operation, by its index; null for a shell effect.
        executors: [M.machine.operations.len]?Executor,
        mailbox: Mailbox(Message) = .{},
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

        /// The host whose core thread this is.
        threadlocal var on_core_thread_of: ?*const Self = null;

        /// One request on its way through an executor. `run` gets it on a
        /// worker thread and may use every field but `host`'s internals.
        /// `payload` and `subject` are the runtime's request's: they live as
        /// long as the job and must not be changed.
        pub const Job = struct {
            id: u64,
            op: M.Operation,
            /// The case of `op`.
            payload: M.Request,
            /// What the request acts on, as the app core named it: the case of `op`.
            subject: M.Subject,
            /// The runtime's request, which the job holds until it is freed.
            request: *const Request,
            /// Lives as long as the job. The outcome `run` returns is allocated here.
            arena: Allocator,
            io: Io,
            host: *Self,
            executor: ?Executor,
            cancelled: std.atomic.Value(bool) = .init(false),
            /// The error `fail` ended the request with.
            failure: ?OpError = null,
            outcome: Outcome = undefined,
            done: Message,
            arena_state: ArenaAllocator,

            /// The request was cancelled or replaced, or the host is shutting
            /// down. The executor should stop and return; what it returns is
            /// then ignored, except after `cancel`, where it resolves the request.
            pub fn isCancelled(job: *const Job) bool {
                return job.cancelled.load(.acquire);
            }

            /// Reports progress: the case of the job's operation. A report
            /// is dropped if memory runs out.
            pub fn progress(job: *Job, data: M.Progress) void {
                job.host.progress(job.id, data) catch return;
            }

            /// Ends the request with an error: `return job.fail(err, cause)`
            /// from `run`. `err` is an error name, or a value of `M.Failure`,
            /// whose case is the name and carries the data. The name, the
            /// cause and what the data points to must live as long as the
            /// job: the executor builds them in the job's arena.
            pub fn fail(job: *Job, err: anytype, cause: []const u8) error{OpFailed} {
                job.failure = switch (@typeInfo(@TypeOf(err))) {
                    .pointer => .{ .name = err, .cause = cause },
                    else => blk: {
                        const failure: M.Failure = err;
                        const name = switch (failure) {
                            inline else => |_, tag| @tagName(tag),
                        };
                        break :blk .{ .name = name, .cause = cause, .data = failure };
                    },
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

        /// Runs requests. `run` is called on a worker thread and may block.
        /// `cancel` is called from another thread while `run` is running, at
        /// most once per job, and must not block.
        pub const Executor = struct {
            ptr: *anyopaque,
            vtable: *const VTable,

            pub const VTable = struct {
                run: *const fn (*anyopaque, *Job) Outcome,
                cancel: *const fn (*anyopaque, *Job) void,
            };

            /// Wraps a pointer to an implementation. It declares
            /// `run(job: *Job) !Outcome`, and may declare
            /// `cancel(job: *Job) void`. An error from `run` is the error
            /// `Internal` of the operation; `error.Canceled` is the error
            /// `Cancelled`, and the error of `job.fail` the error it was given.
            pub fn of(impl: anytype) Executor {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                const Wrap = struct {
                    fn runJob(p: *anyopaque, job: *Job) Outcome {
                        return implOf(T, p).run(job) catch |e| job.failed(e);
                    }
                    const vtable: VTable = .{ .run = runJob, .cancel = cancelOf(T) };
                };
                return .{ .ptr = impl, .vtable = &Wrap.vtable };
            }

            /// Wraps a pointer to an implementation of the operation `op`. It
            /// declares `run(job: *Job, request: Request) !Result`, with the
            /// types of `op`'s cases of `M.Request` and `M.Result`, `void`
            /// for one the operation doesn't declare, and may declare
            /// `cancel(job: *Job) void`. Errors are those of `of`. Routed to
            /// another operation, it fails the request as `Internal`.
            pub fn typed(comptime op: M.Operation, impl: anytype) Executor {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                const name = @tagName(op);
                const Wrap = struct {
                    fn runJob(p: *anyopaque, job: *Job) Outcome {
                        if (job.op != op) return .{ .failure = .{
                            .name = "Internal",
                            .cause = "the executor of " ++ name ++ " was routed to another operation",
                        } };
                        const result = implOf(T, p).run(job, @field(job.payload, name)) catch |e| return job.failed(e);
                        return .{ .result = @unionInit(M.Result, name, result) };
                    }
                    const vtable: VTable = .{ .run = runJob, .cancel = cancelOf(T) };
                };
                return .{ .ptr = impl, .vtable = &Wrap.vtable };
            }

            fn implOf(comptime T: type, p: *anyopaque) *T {
                return @ptrCast(@alignCast(p));
            }

            fn cancelOf(comptime T: type) *const fn (*anyopaque, *Job) void {
                return struct {
                    fn cancelJob(p: *anyopaque, job: *Job) void {
                        if (@hasDecl(T, "cancel")) implOf(T, p).cancel(job);
                    }
                }.cancelJob;
            }
        };

        /// The executor for an operation.
        pub const Route = struct {
            op: M.Operation,
            executor: Executor,
        };

        /// Starts a task every so often, for as long as the host lives.
        pub const Timer = struct {
            task: M.Task,
            every: Io.Duration,
        };

        pub const Options = struct {
            /// Operations without a route are shell effects.
            routes: []const Route = &.{},
            timers: []const Timer = &.{},
            /// Passed to the callbacks.
            ctx: ?*anyopaque = null,
            /// Called on the core thread with `shown`, `rejected`, `finished`
            /// and `failed` events, never with `requested`.
            onEvent: *const fn (ctx: ?*anyopaque, event: Event) void,
            /// Called on the core thread with a shell effect to run. The
            /// shell reports back with `resolve`. Without it, a shell effect
            /// fails as `Internal`.
            onEffect: ?*const fn (ctx: ?*anyopaque, request: *const Request) void = null,
        };

        pub const Message = struct {
            next: ?*Message = null,
            body: Body,
            /// Owns the message and what its body points to. Null for a
            /// message that is part of something else.
            arena: ?ArenaAllocator = null,

            /// What a message says. What it points to is in the message's arena.
            pub const Body = union(enum) {
                start,
                send: struct { action: M.Action, payload: M.Payload, revision: ?u64, view: ?M.View = null },
                edit: struct { fields: M.Fields, revision: ?u64 },
                resolve: if (has_operations) struct { id: u64, outcome: Outcome } else void,
                progress: if (has_operations) struct { id: u64, data: M.Progress } else void,
                cancel: u64,
                notify: M.Notification,
                start_task: M.Task,
                /// A message that could not be read: it is rejected with `reason`.
                refuse: struct { label: []const u8, reason: []const u8 },
                done: *Job,
                slice: *Query,
                out_of_memory,
                stop,
            };
        };

        const Query = struct {
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
            arena: Allocator,
            result: Allocator.Error!?Window = null,
            done: Io.Event = .unset,
            message: Message,
        };

        pub const CreateError = Allocator.Error || Io.ConcurrentError;

        /// Starts the core thread and the timers. `runtime` must not have
        /// been started, and must outlive the host.
        pub fn create(gpa: Allocator, io: Io, runtime: *Rt, options: Options) CreateError!*Self {
            const host = try gpa.create(Self);
            errdefer gpa.destroy(host);
            host.* = .{
                .gpa = gpa,
                .io = io,
                .runtime = runtime,
                .options = options,
                .executors = @splat(null),
                .scratch = .init(gpa),
            };
            for (options.routes) |route| host.executors[@backingInt(route.op)] = route.executor;
            host.core = try io.concurrent(run, .{host});
            errdefer host.shutDown();
            for (options.timers) |timer| try host.group.concurrent(io, tick, .{ host, timer.task, timer.every });
            return host;
        }

        /// Stops the core thread once it has handled the messages queued so
        /// far, then waits for the executors, which are told to stop. No
        /// callback runs after it returns.
        pub fn destroy(host: *Self) void {
            host.shutDown();
            host.gpa.destroy(host);
        }

        fn shutDown(host: *Self) void {
            host.mailbox.push(host.io, &host.stop);
            host.core.await(host.io);
            if (has_operations) for (host.jobs.values()) |job| job.cancel();
            host.group.cancel(host.io);
            while (host.mailbox.take()) |msg| switch (msg.body) {
                .slice => |q| q.done.set(host.io),
                else => host.release(msg),
            };
            if (has_operations) for (host.jobs.values()) |job| host.freeJob(job);
            host.jobs.deinit(host.gpa);
            host.scratch.deinit();
        }

        // ---- messages; safe from any thread ----

        /// A message that is not queued yet. What its body points to is
        /// allocated in `arena`, so that a value is copied once on its way
        /// in. It ends with `post` or `discard`.
        pub const Draft = struct {
            host: *Self,
            message: *Message,
            arena: Allocator,

            /// Queues the message.
            pub fn post(d: Draft, body: Message.Body) void {
                d.message.body = body;
                d.host.mailbox.push(d.host.io, d.message);
            }

            pub fn discard(d: Draft) void {
                d.host.release(d.message);
            }
        };

        pub fn draft(host: *Self) Allocator.Error!Draft {
            const msg = try host.gpa.create(Message);
            msg.* = .{ .body = undefined, .arena = .init(host.gpa) };
            return .{ .host = host, .message = msg, .arena = msg.arena.?.allocator() };
        }

        /// Begins the session.
        pub fn start(host: *Self) Allocator.Error!void {
            (try host.draft()).post(.start);
        }

        /// Delivers a user action. `revision` is that of the `shown` event the user acted on.
        pub fn send(host: *Self, action: M.Action, payload: M.Payload, revision: ?u64) Allocator.Error!void {
            return host.sendFrom(null, action, payload, revision);
        }

        /// Delivers a user action that was sent for `view`. It is rejected
        /// unless that view is the top one.
        pub fn sendFrom(
            host: *Self,
            view: ?M.View,
            action: M.Action,
            payload: M.Payload,
            revision: ?u64,
        ) Allocator.Error!void {
            const d = try host.draft();
            errdefer d.discard();
            d.post(.{ .send = .{
                .action = action,
                .payload = try typed.clone(d.arena, payload),
                .revision = revision,
                .view = view,
            } });
        }

        /// Reports edited form fields.
        pub fn edit(host: *Self, fields: M.Fields, revision: ?u64) Allocator.Error!void {
            const d = try host.draft();
            errdefer d.discard();
            d.post(.{ .edit = .{ .fields = try typed.clone(d.arena, fields), .revision = revision } });
        }

        /// Reports the outcome of a shell effect: a result of the case of
        /// the request's operation, or an error.
        pub fn resolve(host: *Self, request_id: u64, outcome: Outcome) Allocator.Error!void {
            const d = try host.draft();
            errdefer d.discard();
            d.post(.{ .resolve = .{ .id = request_id, .outcome = try typed.clone(d.arena, outcome) } });
        }

        /// Reports progress of a request in flight: the case of its operation.
        pub fn progress(host: *Self, request_id: u64, data: M.Progress) Allocator.Error!void {
            const d = try host.draft();
            errdefer d.discard();
            d.post(.{ .progress = .{ .id = request_id, .data = try typed.clone(d.arena, data) } });
        }

        /// Asks to cancel a request in flight. Its executor is told.
        pub fn cancel(host: *Self, request_id: u64) Allocator.Error!void {
            (try host.draft()).post(.{ .cancel = request_id });
        }

        /// Reports a change from outside, such as a file watcher.
        pub fn notify(host: *Self, notification: M.Notification) Allocator.Error!void {
            const d = try host.draft();
            errdefer d.discard();
            d.post(.{ .notify = try typed.clone(d.arena, notification) });
        }

        /// Starts a background task. Nothing is reported if it can't start now.
        pub fn startTask(host: *Self, task: M.Task) Allocator.Error!void {
            (try host.draft()).post(.{ .start_task = task });
        }

        /// For a caller that can't report a failed message call: the host
        /// fails with `OutOfMemory`, as it does when the core thread runs
        /// out of memory.
        pub fn reportOutOfMemory(host: *Self) void {
            if (host.lost_a_message.swap(true, .acq_rel)) return;
            host.mailbox.push(host.io, &host.out_of_memory);
        }

        // ---- queries; they wait for the core thread ----

        pub const SliceError = Allocator.Error || error{WouldDeadlock};

        /// A window into a long list of the top view's view model.
        pub const Window = struct {
            /// The view whose list it is.
            view: M.View,
            /// Each the case of the list.
            items: []const M.Item,
        };

        /// A window into a long list of the top view's view model, allocated
        /// in `arena`. Null if the request is stale, the view has no such
        /// list or no session runs. `error.WouldDeadlock` inside a callback.
        pub fn slice(
            host: *Self,
            arena: Allocator,
            list: M.List,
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

        fn run(host: *Self) void {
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

        fn die(host: *Self) void {
            if (host.dead) return;
            host.dead = true;
            host.options.onEvent(host.options.ctx, .{ .failed = .{
                .name = "OutOfMemory",
                .cause = "the host ran out of memory",
            } });
        }

        fn handle(host: *Self, msg: *Message) Allocator.Error!void {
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
                .refuse => |r| return host.reject(r.label, r.reason),
                .send => |s| {
                    const label = nameOf(s.action);
                    if (s.view) |view| if (rt.top()) |frame| {
                        if (frame.view != view) return host.reject(label, "sent for another view than the one shown");
                    };
                    try host.deliver(label, rt.send(s.action, s.payload, s.revision));
                },
                .edit => |e| try host.deliver(labelOf("edit:", e.fields), rt.edit(e.fields, e.revision)),
                .notify => |n| try host.deliver(labelOf("notify:", n), rt.notify(n)),
                .progress => |p| {
                    if (comptime !has_operations) unreachable;
                    if (!rt.isInFlight(p.id)) return;
                    try host.deliver("progress", rt.progress(p.id, p.data));
                },
                .resolve => |r| {
                    if (comptime !has_operations) unreachable;
                    if (!rt.isInFlight(r.id)) return;
                    const label = try std.fmt.allocPrint(a, "resolve:{d}", .{r.id});
                    if (host.jobs.contains(r.id)) return host.reject(label, "an executor runs this request");
                    try host.deliver(label, rt.resolve(r.id, r.outcome));
                },
                .cancel => |id| {
                    const label = try std.fmt.allocPrint(a, "cancel:{d}", .{id});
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
            if (has_operations) for (host.jobs.values()) |job| if (!rt.isInFlight(job.id)) job.cancel();
        }

        /// Hands on what the runtime made of a message. A call that broke
        /// the runtime's contract is rejected.
        fn deliver(host: *Self, label: []const u8, result: rt_mod.Error!Event) Allocator.Error!void {
            const event = result catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return host.reject(label, reasonOf(e)),
            };
            try host.emit(event);
        }

        /// Runs the requests the message made and pushes its event. A
        /// request the machine waits for becomes a `shown` event with `busy` set.
        fn emit(host: *Self, first: Event) Allocator.Error!void {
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

        fn reject(host: *Self, label: []const u8, reason: []const u8) void {
            host.options.onEvent(host.options.ctx, .{ .rejected = .{ .action = label, .reason = reason } });
        }

        fn answer(host: *Self, q: *const Query) Allocator.Error!?Window {
            const rt = host.runtime;
            const failed_before = rt.status == .failed;
            // The caller waits, so its arena is this thread's to use.
            const items = rt.slice(q.arena, q.list, q.offset, q.limit, q.revision) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
            // A `slice` hook that broke its contract fails the machine.
            if (!failed_before and rt.status == .failed)
                host.options.onEvent(host.options.ctx, .{ .failed = rt.failed });
            return .{ .view = rt.top().?.view, .items = items orelse return null };
        }

        // ---- requests ----

        /// Passes a request on: to its executor on a worker thread, or to the shell.
        fn dispatch(host: *Self, request: *const Request) Allocator.Error!void {
            if (comptime !has_operations) unreachable;
            const executor = host.executors[@backingInt(request.call.op)] orelse {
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
        fn failLater(host: *Self, request: *const Request, cause: []const u8) Allocator.Error!void {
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
        fn tick(host: *Self, task: M.Task, every: Io.Duration) Io.Cancelable!void {
            while (true) {
                try host.io.sleep(every, .awake);
                // A tick is skipped if memory runs out.
                host.startTask(task) catch continue;
            }
        }

        /// The job holds the request, so its payload and its subject stay
        /// while the executor reads them, also once a newer request replaced it.
        fn newJob(host: *Self, request: *const Request, executor: ?Executor) Allocator.Error!*Job {
            const job = try host.gpa.create(Job);
            host.runtime.retain(request);
            job.* = .{
                .id = request.call.id,
                .op = request.call.op,
                .payload = request.payload,
                .subject = request.subject,
                .request = request,
                .arena = undefined,
                .io = host.io,
                .host = host,
                .executor = executor,
                .done = .{ .body = .{ .done = job } },
                .arena_state = .init(host.gpa),
            };
            errdefer host.freeJob(job);
            job.arena = job.arena_state.allocator();
            try host.jobs.put(host.gpa, job.id, job);
            return job;
        }

        fn forget(host: *Self, job: *Job) void {
            if (comptime !has_operations) unreachable;
            _ = host.jobs.swapRemove(job.id);
            host.freeJob(job);
        }

        fn freeJob(host: *Self, job: *Job) void {
            if (comptime !has_operations) unreachable;
            host.runtime.release(job.request);
            job.arena_state.deinit();
            host.gpa.destroy(job);
        }

        fn release(host: *Self, msg: *Message) void {
            if (msg.arena) |*arena| {
                arena.deinit();
                host.gpa.destroy(msg);
            }
        }
    };
}

/// The name of a value of an enum of a generated file.
pub fn nameOf(tag: anytype) [:0]const u8 {
    if (comptime @typeInfo(@TypeOf(tag)).@"enum".field_names.len == 0) unreachable;
    return @tagName(tag);
}

/// `prefix` and the name of the case of the tagged union `u`.
fn labelOf(comptime prefix: []const u8, u: anytype) []const u8 {
    if (comptime @typeInfo(@TypeOf(u)).@"union".field_names.len == 0) unreachable;
    switch (u) {
        inline else => |_, tag| return prefix ++ @tagName(tag),
    }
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
