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
//! a message call is handed is copied before the call returns. A job holds a
//! copy of its request's payload and subject, which its executor reads on
//! another thread. A window is built in the arena of the caller of `slice`,
//! who waits for it.
//!
//! When memory runs out, the host aborts: an app with a UI can't go on
//! without its core.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const typed = @import("typed.zig");
const rt_mod = @import("runtime.zig");
const must = @import("must.zig").must;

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

/// The host of the compiled machine `M`.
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
        jobs: std.AutoArrayHashMapUnmanaged(u64, *Work) = .empty,
        /// The executors' and the timers' threads.
        group: Io.Group = .init,
        core: Io.Future(void) = undefined,
        /// Holds what one message needs; reset when the next one starts.
        scratch: ArenaAllocator,
        stop: Message = .{ .body = .stop },

        /// The host whose core thread this is.
        threadlocal var on_core_thread_of: ?*const Self = null;

        /// One request on its way through an executor. `run` gets it on a
        /// worker thread. `payload` and `subject` are the job's copies of the
        /// request's. It holds nothing of a host: what it tells the outside
        /// goes to `reporter`, so a test runs an executor on a job of its own
        /// (`TestJob`).
        pub const Job = struct {
            id: u64,
            op: M.Operation,
            /// The case of `op`.
            payload: M.Request,
            /// What the request acts on, as the app core named it, for an
            /// operation with a subject.
            subject: ?M.Subject,
            /// Lives as long as the job. The outcome `run` returns is allocated here.
            arena: Allocator,
            io: Io,
            reporter: Reporter,
            cancelled: std.atomic.Value(bool) = .init(false),
            /// The error `fail` ended the request with.
            failure: ?OpError = null,

            /// Takes the progress a job reports, on the thread of its executor.
            pub const Reporter = struct {
                ptr: ?*anyopaque,
                progress: *const fn (ptr: ?*anyopaque, job: *Job, data: M.Progress) void,
            };

            /// The request was cancelled or replaced, or the host is shutting
            /// down. The executor should stop and return; what it returns is
            /// then ignored, except after `cancel`, where it resolves the request.
            pub fn isCancelled(job: *const Job) bool {
                return job.cancelled.load(.acquire);
            }

            /// Reports progress: the case of the job's operation.
            pub fn progress(job: *Job, data: M.Progress) void {
                job.reporter.progress(job.reporter.ptr, job, data);
            }

            /// Ends the request with an error: `return job.fail(err, cause)`
            /// from `run`. `err` is an `M.Error`, or a value of `M.Failure`,
            /// whose case is the error and carries the data. The
            /// cause and what the data points to must live as long as the
            /// job: the executor builds them in the job's arena.
            pub fn fail(job: *Job, err: anytype, cause: []const u8) error{OpFailed} {
                const T = @TypeOf(err);
                job.failure = if (T == M.Error or T == @TypeOf(.name))
                    .{ .name = err, .cause = cause }
                else blk: {
                    const failure: M.Failure = err;
                    const name = switch (failure) {
                        inline else => |_, tag| @field(M.Error, @tagName(tag)),
                    };
                    break :blk .{ .name = name, .cause = cause, .data = failure };
                };
                return error.OpFailed;
            }

            /// The outcome of an error `run` returned.
            fn failed(job: *Job, err: anyerror) Outcome {
                if (err == error.OpFailed) if (job.failure) |f| return .{ .failure = f };
                if (err == error.Canceled) return .{ .failure = .{ .name = .Cancelled } };
                return .{ .failure = .{ .name = .Internal, .cause = @errorName(err) } };
            }

            /// Marks the job as cancelled and tells `executor`, once.
            fn cancelWith(job: *Job, executor: ?Executor) void {
                if (job.cancelled.swap(true, .acq_rel)) return;
                if (executor) |e| e.vtable.cancel(e.ptr, job);
            }
        };

        /// What the host keeps of a job beside it.
        const Work = struct {
            job: Job,
            host: *Self,
            executor: ?Executor,
            outcome: Outcome = undefined,
            done: Message,
            arena_state: ArenaAllocator,

            fn of(job: *Job) *Work {
                return @fieldParentPtr("job", job);
            }

            fn cancel(work: *Work) void {
                work.job.cancelWith(work.executor);
            }

            fn reportProgress(ptr: ?*anyopaque, job: *Job, data: M.Progress) void {
                const host: *Self = @ptrCast(@alignCast(ptr.?));
                host.progress(job.id, data);
            }
        };

        /// A job of the operation `op` for a test that runs an executor
        /// itself, without a host. It keeps the progress the executor reports,
        /// and everything is allocated in the arena it is created in.
        pub fn TestJob(comptime op: M.Operation) type {
            return struct {
                const Test = @This();

                job: Job,
                /// What the executor reported, in order.
                reported: std.ArrayList(M.ProgressOf(op)) = .empty,

                /// A job with copies of `request` and `subject`.
                pub fn create(arena: Allocator, io: Io, request: M.RequestOf(op), subject: ?M.Subject) *Test {
                    const tj = must(arena.create(Test));
                    tj.* = .{ .job = .{
                        .id = 1,
                        .op = op,
                        .payload = typed.clone(arena, @unionInit(M.Request, @tagName(op), request)),
                        .subject = typed.clone(arena, subject),
                        .arena = arena,
                        .io = io,
                        .reporter = .{ .ptr = tj, .progress = record },
                    } };
                    return tj;
                }

                /// Runs `executor` on the job: the result of `op`, or
                /// `error.OpFailed` with the error in `job.failure`.
                pub fn run(tj: *Test, executor: Executor) error{OpFailed}!M.ResultOf(op) {
                    switch (executor.run(&tj.job)) {
                        .result => |result| return @field(result, @tagName(op)),
                        .failure => |failure| {
                            tj.job.failure = failure;
                            return error.OpFailed;
                        },
                    }
                }

                /// Marks the job as cancelled and tells `executor`, as a host does.
                pub fn cancel(tj: *Test, executor: ?Executor) void {
                    tj.job.cancelWith(executor);
                }

                fn record(ptr: ?*anyopaque, job: *Job, data: M.Progress) void {
                    const tj: *Test = @ptrCast(@alignCast(ptr.?));
                    const of_op = @field(data, @tagName(op));
                    must(tj.reported.append(job.arena, typed.clone(job.arena, of_op)));
                }
            };
        }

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

            /// Runs the executor on `job`, on the caller's thread.
            pub fn run(e: Executor, job: *Job) Outcome {
                return e.vtable.run(e.ptr, job);
            }

            /// Wraps a pointer to an implementation of the one operation `op`.
            /// It declares `run(job: *Job, request: M.RequestOf(op))
            /// !M.ResultOf(op)`; a type is `void` where the operation declares
            /// none. An implementation of many operations is routed with
            /// `routesOf`. It may declare `cancel(job: *Job) void`. An error
            /// from `run` is the error `Internal` of the operation;
            /// `error.Canceled` is the error `Cancelled`, and the error of
            /// `job.fail` the error it was given. Routed to another operation,
            /// it fails the request as `Internal`.
            pub fn typed(comptime op: M.Operation, impl: anytype) Executor {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime requireRun(T, .one, op);
                return wrap(op, T, impl, struct {
                    fn run(i: *T, job: *Job, request: M.RequestOf(op)) anyerror!M.ResultOf(op) {
                        return i.run(job, request);
                    }
                }.run);
            }

            /// The executor of `op` for an implementation of many, whose
            /// `run(comptime op: M.Operation, job: *Job, request: M.RequestOf(op))
            /// !M.ResultOf(op)` takes the operation (`routesOf`).
            fn ofMany(comptime op: M.Operation, impl: anytype) Executor {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime requireRun(T, .many, op);
                return wrap(op, T, impl, struct {
                    fn run(i: *T, job: *Job, request: M.RequestOf(op)) anyerror!M.ResultOf(op) {
                        return i.run(op, job, request);
                    }
                }.run);
            }

            const Form = enum { one, many };

            /// Fails the compilation unless `T.run` is of the form `form`. The
            /// form is told by the type of its first parameter after the
            /// implementation: the job, or the operation.
            fn requireRun(comptime T: type, comptime form: Form, comptime op: M.Operation) void {
                const one = "run(job: *Job, request: M.RequestOf(op)) !M.ResultOf(op)";
                const many = "run(comptime op: M.Operation, job: *Job, request: M.RequestOf(op)) !M.ResultOf(op)";
                const wanted = switch (form) {
                    .one => "Executor.typed(." ++ @tagName(op) ++ ", impl) serves one operation: " ++
                        @typeName(T) ++ " needs " ++ one ++ "; one that serves many is routed with routesOf",
                    .many => "routesOf serves many operations: " ++ @typeName(T) ++ " needs " ++ many ++
                        "; one that serves one is routed with Executor.typed",
                };
                if (!@hasDecl(T, "run")) @compileError(wanted);
                const params = @typeInfo(@TypeOf(T.run)).@"fn".param_types;
                const first: ?type = if (params.len > 1) params[1] else null;
                const fits = switch (form) {
                    .one => first == *Job,
                    .many => first == M.Operation,
                };
                if (!fits) @compileError(wanted);
            }

            fn wrap(
                comptime op: M.Operation,
                comptime T: type,
                impl: *T,
                comptime call: fn (*T, *Job, M.RequestOf(op)) anyerror!M.ResultOf(op),
            ) Executor {
                const name = @tagName(op);
                const Wrap = struct {
                    fn runJob(p: *anyopaque, job: *Job) Outcome {
                        if (job.op != op) return .{ .failure = .{
                            .name = .Internal,
                            .cause = "the executor of " ++ name ++ " was routed to another operation",
                        } };
                        const request = @field(job.payload, name);
                        const result = call(implOf(T, p), job, request) catch |e| return job.failed(e);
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

        /// A route for each operation of `ops` to `impl`, an implementation of
        /// many operations, whose `run(comptime op, job, request)` takes the
        /// operation; otherwise as `Executor.typed`. An operation listed twice,
        /// and an implementation of the form of one operation, don't compile.
        pub fn routesOf(comptime ops: []const M.Operation, impl: anytype) [ops.len]Route {
            comptime for (ops, 0..) |op, i| for (ops[0..i]) |earlier| {
                if (op == earlier) @compileError(@tagName(op) ++ " is listed twice");
            };
            var out: [ops.len]Route = undefined;
            inline for (ops, &out) |op, *route| route.* = .{ .op = op, .executor = Executor.ofMany(op, impl) };
            return out;
        }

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
            /// and `failed` events, never with `waiting`. A `rejected` event
            /// is the runtime's, passed on as it is.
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
                send: struct { action: M.Action, payload: M.Payload, revision: ?u64 },
                edit: struct { fields: M.Fields, revision: ?u64 },
                resolve: if (has_operations) struct { id: u64, outcome: Outcome } else void,
                progress: if (has_operations) struct { id: u64, data: M.Progress } else void,
                cancel: u64,
                notify: M.Notification,
                start_task: M.Task,
                /// A message that could not be read: it is rejected as it says.
                refuse: Rt.Rejected,
                done: *Work,
                slice: *Query,
                stop,
            };
        };

        const Query = struct {
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
            arena: Allocator,
            result: ?Window = null,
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
            if (has_operations) for (host.jobs.values()) |work| work.cancel();
            host.group.cancel(host.io);
            while (host.mailbox.take()) |msg| switch (msg.body) {
                .slice => |q| q.done.set(host.io),
                else => host.release(msg),
            };
            if (has_operations) for (host.jobs.values()) |work| host.freeWork(work);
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

        pub fn draft(host: *Self) Draft {
            const msg = must(host.gpa.create(Message));
            msg.* = .{ .body = undefined, .arena = .init(host.gpa) };
            return .{ .host = host, .message = msg, .arena = msg.arena.?.allocator() };
        }

        /// Begins the session.
        pub fn start(host: *Self) void {
            host.draft().post(.start);
        }

        /// Delivers a user action with the payload of its type, `{}` for an
        /// action without one (`M.PayloadOf(action)`). `revision` is that of
        /// the `shown` event the user acted on.
        pub fn send(host: *Self, comptime action: M.Action, payload: M.PayloadOf(action), revision: ?u64) void {
            host.sendAny(action, M.payloadOf(action, payload), revision);
        }

        /// Delivers a user action that arrives at run time: `payload` is any
        /// case of `M.Payload`, and the runtime rejects one of the wrong type.
        pub fn sendAny(host: *Self, action: M.Action, payload: M.Payload, revision: ?u64) void {
            const d = host.draft();
            d.post(.{ .send = .{
                .action = action,
                .payload = typed.clone(d.arena, payload),
                .revision = revision,
            } });
        }

        /// Reports edited form fields.
        pub fn edit(host: *Self, fields: M.Fields, revision: ?u64) void {
            const d = host.draft();
            d.post(.{ .edit = .{ .fields = typed.clone(d.arena, fields), .revision = revision } });
        }

        /// Reports the outcome of a shell effect: a result of the case of
        /// the request's operation, or an error.
        pub fn resolve(host: *Self, request_id: u64, outcome: Outcome) void {
            const d = host.draft();
            d.post(.{ .resolve = .{ .id = request_id, .outcome = typed.clone(d.arena, outcome) } });
        }

        /// Reports progress of a request in flight: the case of its operation.
        pub fn progress(host: *Self, request_id: u64, data: M.Progress) void {
            const d = host.draft();
            d.post(.{ .progress = .{ .id = request_id, .data = typed.clone(d.arena, data) } });
        }

        /// Asks to cancel a request in flight. Its executor is told.
        pub fn cancel(host: *Self, request_id: u64) void {
            host.draft().post(.{ .cancel = request_id });
        }

        /// Reports a change from outside, such as a file watcher.
        pub fn notify(host: *Self, notification: M.Notification) void {
            const d = host.draft();
            d.post(.{ .notify = typed.clone(d.arena, notification) });
        }

        /// Starts a background task. Nothing is reported if it can't start now.
        pub fn startTask(host: *Self, task: M.Task) void {
            host.draft().post(.{ .start_task = task });
        }

        // ---- queries; they wait for the core thread ----

        pub const SliceError = error{WouldDeadlock};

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
                host.handle(msg);
                if (owned) host.release(msg);
                if (last) return;
            }
        }

        fn handle(host: *Self, msg: *Message) void {
            const rt = host.runtime;
            switch (msg.body) {
                .stop => return,
                .start => host.emit(rt.start()),
                .refuse => |r| return host.options.onEvent(host.options.ctx, .{ .rejected = r }),
                .send => |s| host.emit(rt.sendAny(s.action, s.payload, s.revision)),
                .edit => |e| host.emit(rt.edit(e.fields, e.revision)),
                .notify => |n| host.emit(rt.notify(n)),
                // A message about a request that ended is an ordinary race, and dropped.
                .progress => |p| {
                    if (comptime !has_operations) unreachable;
                    if (rt.isLate(p.id)) return;
                    host.emit(rt.progress(p.id, p.data));
                },
                .resolve => |r| {
                    if (comptime !has_operations) unreachable;
                    if (rt.isLate(r.id)) return;
                    if (host.jobs.contains(r.id)) return host.options.onEvent(host.options.ctx, .{ .rejected = .{
                        .message = .{ .resolve = r.id },
                        .reason = .not_available,
                        .detail = "an executor runs this request",
                    } });
                    host.emit(rt.resolve(r.id, r.outcome));
                },
                .cancel => |id| {
                    if (rt.isLate(id)) return;
                    const event = rt.cancel(id);
                    if (event == .shown) if (host.jobs.get(id)) |work| work.cancel();
                    host.emit(event);
                },
                .start_task => |task| {
                    // A task that can't start now is not the shell's business.
                    const event = rt.startTask(task);
                    if (event != .rejected) host.emit(event);
                },
                .done => |work| {
                    defer host.forget(work);
                    if (rt.isInFlight(work.job.id)) host.emit(rt.resolve(work.job.id, work.outcome));
                },
                .slice => |q| {
                    defer q.done.set(host.io);
                    q.result = host.answer(q);
                },
            }
            // Work nobody waits for any more is told to stop.
            if (has_operations) for (host.jobs.values()) |work| if (!rt.isInFlight(work.job.id)) work.cancel();
        }

        /// Runs the requests the message started and pushes its event.
        fn emit(host: *Self, event: Event) void {
            for (host.runtime.takeStarted()) |request| host.dispatch(request);
            // With no view open yet, there is nothing to show while the machine waits.
            if (event != .waiting) host.options.onEvent(host.options.ctx, event);
        }

        fn answer(host: *Self, q: *const Query) ?Window {
            const rt = host.runtime;
            // The caller waits, so its arena is this thread's to use.
            const items = rt.slice(q.arena, q.list, q.offset, q.limit, q.revision) orelse return null;
            return .{ .items = items, .view = rt.top().?.view };
        }

        // ---- requests ----

        /// Passes a request on: to its executor on a worker thread, or to the shell.
        fn dispatch(host: *Self, request: *const Request) void {
            if (comptime !has_operations) unreachable;
            const executor = host.executors[@backingInt(request.call.op)] orelse {
                if (host.options.onEffect) |onEffect| return onEffect(host.options.ctx, request);
                return host.failLater(request, "no executor and no shell runs this operation");
            };
            const work = host.newWork(request, executor);
            host.group.concurrent(host.io, runWork, .{work}) catch {
                work.outcome = .{ .failure = .{ .name = .Internal, .cause = "no thread to run the executor on" } };
                host.mailbox.push(host.io, &work.done);
            };
        }

        /// Fails a request once the current message is handled.
        fn failLater(host: *Self, request: *const Request, cause: []const u8) void {
            const work = host.newWork(request, null);
            work.outcome = .{ .failure = .{ .name = .Internal, .cause = cause } };
            host.mailbox.push(host.io, &work.done);
        }

        /// On a worker thread.
        fn runWork(work: *Work) void {
            work.outcome = work.executor.?.run(&work.job);
            // The core thread may free the work as soon as it is queued.
            work.host.mailbox.push(work.job.io, &work.done);
        }

        /// On a timer's thread.
        fn tick(host: *Self, task: M.Task, every: Io.Duration) Io.Cancelable!void {
            while (true) {
                try host.io.sleep(every, .awake);
                host.startTask(task);
            }
        }

        /// The job copies the payload and the subject of the request: the
        /// executor reads them on another thread, also once the runtime has
        /// freed a request that ended or that a newer one replaced.
        fn newWork(host: *Self, request: *const Request, executor: ?Executor) *Work {
            const work = must(host.gpa.create(Work));
            work.* = .{
                .job = .{
                    .id = request.call.id,
                    .op = request.call.op,
                    .payload = undefined,
                    .subject = undefined,
                    .arena = undefined,
                    .io = host.io,
                    .reporter = .{ .ptr = host, .progress = Work.reportProgress },
                },
                .host = host,
                .executor = executor,
                .done = .{ .body = .{ .done = work } },
                .arena_state = .init(host.gpa),
            };
            const arena = work.arena_state.allocator();
            work.job.arena = arena;
            work.job.payload = typed.clone(arena, request.payload);
            work.job.subject = typed.clone(arena, request.subject);
            must(host.jobs.put(host.gpa, work.job.id, work));
            return work;
        }

        fn forget(host: *Self, work: *Work) void {
            if (comptime !has_operations) unreachable;
            _ = host.jobs.swapRemove(work.job.id);
            host.freeWork(work);
        }

        fn freeWork(host: *Self, work: *Work) void {
            if (comptime !has_operations) unreachable;
            work.arena_state.deinit();
            host.gpa.destroy(work);
        }

        fn release(host: *Self, msg: *Message) void {
            if (msg.arena) |*arena| {
                arena.deinit();
                host.gpa.destroy(msg);
            }
        }
    };
}

/// The name of a value of an enum of a compiled machine.
pub fn nameOf(tag: anytype) [:0]const u8 {
    if (comptime @typeInfo(@TypeOf(tag)).@"enum".field_names.len == 0) unreachable;
    return @tagName(tag);
}
