//! The host: drives a `Runtime(M)` from one core thread. Messages from any
//! thread are queued in a mailbox and handled in arrival order, each with
//! the number the mailbox gave it, which the function that queued it
//! returns. A message of the user's names the window it was sent in by its
//! id, or none for the app. Events are pushed to a callback on the core
//! thread, each with every open window and the message it answers
//! (`Answers`); each effect a call asks for goes
//! to the executor of that effect on the threads of an `Io`, or to the shell.
//! The host tells a shell's effect to stop where it tells an executor's job
//! to: at a cancel of its call, in a call marked as cancelling, once its call
//! is no longer in flight, while its call stops at the close of its window or
//! a quit, as the effect it is at and as each it asks for is handed out, and
//! at `destroy`; each at most once, before the event of the message that led
//! to it. Each run of a
//! source the runtime turns on goes to the runner of its source, on a
//! thread of its own until it is off, or to the shell: `every` is the
//! library's runner of an interval, and where an app core gets the time: a
//! run of one whose kind carries a `uim.Instant` reads the clock of the
//! host's `Io` as it posts. The host reads no other clock. Every run
//! turned on is turned off once, by the runtime or at `destroy`, unless it
//! ended by itself.
//!
//! A test that checks nothing happened waits until the host is still
//! (`waitUntil`): settled, every message queued handled, or idle, settled
//! with no job running and no runner of a run turned off yet to return.
//! A thread that sends a message and waits for what it led to, as a shell in a
//! terminal or a script does, drives the host with a `Driver`.
//!
//! Threads: every function of a host except `create` and `destroy` may be
//! called from any thread, also from inside a callback; `slice`,
//! `waitUntil` and the waits of a driver wait for the core thread, so they
//! must not be called from inside one. The allocator must
//! be thread-safe. Between `create` and `destroy` only the core thread touches
//! the runtime and the app core.
//!
//! Memory: what a callback is handed is valid only during the callback. What
//! a message call is handed is copied before the call returns. A job holds a
//! copy of its effect's request and its call's subject, which its executor
//! reads on another thread, and a run a copy of its request, which lives
//! until its runner returns. A range is built in the arena of the caller of
//! `slice`, who waits for it.
//!
//! When memory runs out, the host aborts: an app with a UI can't go on
//! without its core.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const typed = @import("typed.zig");
const rt_mod = @import("runtime.zig");
const def = @import("def.zig");
const m = @import("machine.zig");
const check = @import("check.zig");
const must = @import("must.zig").must;
const Always = @import("assertions.zig").Always;

/// Messages in arrival order. Queuing never fails and never waits for the
/// core thread. Each message is numbered as it is queued, under the lock:
/// 1 for the first, one more for each after it, so the numbers are in the
/// order the core thread handles the messages, whichever thread queued
/// each. A query and the host's stop are not messages, and take none.
fn Mailbox(comptime Message: type) type {
    return struct {
        const Self = @This();

        mutex: Io.Mutex = .init,
        filled: Io.Condition = .init,
        head: ?*Message = null,
        tail: ?*Message = null,
        /// The number of the last message queued.
        numbered: u64 = 0,
        /// The core thread waits for a message, with none queued: it handled every one.
        core_waits: bool = false,
        /// Work of an executor or a runner was out as the core thread began to wait: a job
        /// whose outcome it had not handled, or a run turned off whose runner had not returned.
        work_out: bool = false,
        /// Signalled as the core thread begins to wait (`Host.waitUntil`).
        quiet: Io.Condition = .init,

        /// Queues `msg`, and returns its number: 0 for a query and the stop.
        fn push(mb: *Self, io: Io, msg: *Message) u64 {
            msg.next = null;
            mb.mutex.lockUncancelable(io);
            // Under the lock: once it returns, a wait for the host to settle waits for this one.
            mb.core_waits = false;
            // Read under the lock: once it is queued, the core thread may handle and free the message.
            const number: u64 = if (msg.takesNumber()) mb.numbered + 1 else 0;
            if (number != 0) mb.numbered = number;
            msg.number = number;
            // The queue has a head where it has a tail, the message is not its last already, and
            // the numbers are in the order of the queue.
            Always.at(.mailbox_head_with_tail, (mb.head == null) == (mb.tail == null));
            if (mb.tail) |t| {
                Always.at(.message_queued_once, t != msg and t.next == null);
                if (number != 0) Always.at(.mailbox_numbers_in_order, t.number < number);
            }
            if (mb.tail) |t| t.next = msg else mb.head = msg;
            mb.tail = msg;
            mb.mutex.unlock(io);
            mb.filled.signal(io);
            return number;
        }

        /// Waits for a message. `work_out` says whether work of an executor or a runner is out;
        /// it changes only as the core thread handles a message.
        fn pop(mb: *Self, io: Io, work_out: bool) *Message {
            mb.mutex.lockUncancelable(io);
            defer mb.mutex.unlock(io);
            if (mb.head == null) {
                mb.core_waits = true;
                mb.work_out = work_out;
                // One atomic load where nobody waits for the host to settle.
                mb.quiet.broadcast(io);
                while (mb.head == null) mb.filled.waitUncancelable(io, &mb.mutex);
            }
            // A message was queued, and so the core thread no longer waits.
            Always.at(.core_waits_no_longer, !mb.core_waits);
            return mb.take().?;
        }

        /// The next message if there is one. The caller holds the mutex or is the only thread left.
        fn take(mb: *Self) ?*Message {
            const msg = mb.head orelse {
                Always.at(.empty_mailbox_has_no_tail, mb.tail == null);
                return null;
            };
            // The last of the queue is the one with none after it, and none has a number the
            // mailbox did not give.
            Always.at(.mailbox_tail_is_its_last, mb.tail != null and (msg.next == null) == (mb.tail == msg));
            Always.at(.message_number_given, msg.number <= mb.numbered);
            mb.head = msg.next;
            if (mb.head == null) mb.tail = null;
            return msg;
        }
    };
}

/// The library's runner of a source whose request is an interval,
/// `uim.Every`: each time the interval has passed, a run of the source posts
/// the one kind its source posts, or starts the one task its source starts,
/// until it is off; with `at_once`, also as it is turned on. A kind that
/// carries a `uim.Instant` carries the real time of the clock of the host's
/// `Io`, read as the run posts; any other carries nothing. An interval of 0
/// ends the run at once, with `Internal`. It routes a source with
/// `Host(M).sourceRoute(source, uim.host.every)`; a source that posts more
/// or less than one kind or task, one of a kind that carries anything but
/// nothing or a `uim.Instant`, or one with another type of request doesn't
/// compile (`check.everySource`).
pub const every: Every = .{};

/// The type of `every`.
pub const Every = struct {};

/// What `every`'s runner points to: it holds nothing.
var every_state: u8 = 0;

/// The library's executor of an effect whose request is a wait, `uim.Wait`: it ends with no
/// result once the time has passed, by the clock that goes on while the computer sleeps, or with
/// `Cancelled` as soon as its job is told to stop, as when a newer call replaces its call. It is
/// routed with `Host(M).Executor.of(effect, uim.host.wait)`; an effect with another request, or
/// with a result or progress, doesn't compile (`check.waitEffect`).
pub const wait: Wait = .{};

/// The type of `wait`.
pub const Wait = struct {};

/// What `wait`'s executor points to: it holds nothing.
const WaitState = struct { unused: u8 = 0 };
var wait_state: WaitState = .{};

/// Who sent a message: the shell, an executor (the outcome and the progress
/// of a job, and an effect the host fails itself), or a runner (what a run
/// posts, and a runner that returned).
pub const Sender = enum(u32) { shell = 0, executor = 1, runner = 2 };

/// The host whose core thread runs on the calling thread, null for none: a call that would wait
/// for that host's core thread returns `error.WouldDeadlock`.
threadlocal var core_thread_of: ?*const anyopaque = null;

/// For an `Io` whose tasks share a thread, as the simulator's scheduler does: a host's core
/// thread is a task of it, and no other task is. The `Io` keeps the value of each task, and as it
/// changes from one task to another, swaps in the value of the task it changes to, and keeps
/// the one this returns as the value of the task it leaves.
pub fn swapCoreThread(task_value: ?*const anyopaque) ?*const anyopaque {
    defer core_thread_of = task_value;
    return core_thread_of;
}

/// The host of the compiled machine `M`.
pub fn Host(comptime M: type) type {
    return struct {
        const Self = @This();

        pub const Rt = rt_mod.Runtime(M);
        /// The runtime's event, with every open window, the app's actions
        /// and the app's error.
        pub const Event = Rt.Event;
        pub const Request = Rt.Request;
        pub const Outcome = Rt.Outcome;
        pub const OpError = Rt.OpError;

        /// The message an event answers: its `number`, as the function
        /// that queued it returned it; `message`, which function sent it
        /// and what it was about, as a refusal names it; and who sent it.
        /// `message` is `progress` for a job's progress, `resolve` for its
        /// outcome, `post` and `post_task` for what a run posted, and
        /// `end_run` for a runner that returned.
        pub const Answers = struct {
            number: u64,
            message: Rt.Message,
            sender: Sender,
        };

        /// A machine without operations has no value of `M.Operation`, and
        /// so no call, no outcome and no message about one.
        const has_operations = M.machine.operations.len != 0;
        /// A machine without effects has no value of `M.Effect`, and so no job.
        const has_effects = effect_count != 0;
        const effect_count = m.count(M.Effect);
        const source_count = m.count(M.Source);

        gpa: Allocator,
        io: Io,
        runtime: *Rt,
        options: Options,
        /// The executor of each effect, by its index; null for a shell effect.
        executors: [effect_count]?Executor,
        mailbox: Mailbox(Message) = .{},
        /// The effects an executor is running, by the id of their call.
        /// A call has one in flight at a time. Core thread only.
        jobs: std.AutoArrayHashMapUnmanaged(u64, *Work) = .empty,
        /// The shell's effects that are out, by call and step, in the order
        /// they were handed, each with whether it was told to stop. One
        /// leaves when its outcome is handled, or once it was told to stop
        /// and the runtime no longer waits for it. Core thread only.
        shell_effects: std.AutoArrayHashMapUnmanaged(StepOf, bool) = .empty,
        /// The runner of each source, by its index; null for the shell's.
        runners: [source_count]?Runner,
        /// The runs a runner runs, by their id, until their runner returned.
        /// Core thread only.
        runs: std.AutoArrayHashMapUnmanaged(u64, *RunWork) = .empty,
        /// How many of `runs` the host turned off: their runners are yet to return. Core thread
        /// only.
        runs_turned_off: usize = 0,
        /// The threads of the executors and of the runs.
        group: Io.Group = .init,
        core: Io.Future(void) = undefined,
        /// Holds what one message needs; reset when the next one starts.
        scratch: ArenaAllocator,
        stop: Message = .{ .body = .stop },
        drivers: Drivers = .{},

        /// One effect on its way through an executor. `run` gets it on a
        /// worker thread. `payload` and `subject` are the job's copies of the
        /// effect's request and of the call's subject. It holds nothing of a
        /// host: what it tells the outside goes to `reporter`, so a test runs
        /// an executor on a job of its own (`TestJob`).
        pub const Job = struct {
            /// The id of the call the effect is a step of.
            id: u64,
            /// Which step of the call it is: what it returns and reports is
            /// handed to the runtime under it.
            step: u32,
            effect: M.Effect,
            /// The request of the effect: the case of `effect`.
            payload: M.Request,
            /// What the call acts on, as the app core named it, for an
            /// operation with a subject.
            subject: ?M.Subject,
            /// Lives as long as the job. The outcome `run` returns is allocated here.
            arena: Allocator,
            io: Io,
            reporter: Reporter,
            cancelled: std.atomic.Value(bool) = .init(false),
            /// Set once the job is told to stop, which wakes a `sleep`.
            stop: Io.Event = .unset,
            /// The error `fail` ended the request with.
            failure: ?OpError = null,

            /// Takes the progress a job reports, on the thread of its executor.
            pub const Reporter = struct {
                ptr: ?*anyopaque,
                progress: *const fn (ptr: ?*anyopaque, job: *Job, data: M.Progress) void,
            };

            /// The call was cancelled or replaced, or the host is shutting
            /// down. The executor should stop and return; what it returns
            /// ends the effect all the same, and after `cancel` the call's
            /// `step` is handed it.
            pub fn isCancelled(job: *const Job) bool {
                return job.cancelled.load(.acquire);
            }

            /// Waits for `duration`, or until the job is told to stop: then `error.Canceled`,
            /// which ends the effect with `Cancelled` where `run` returns it. The time is that of
            /// the clock that goes on while the computer sleeps (`Io.Clock.boot`), as a run's
            /// `sleep` is.
            pub fn sleep(job: *Job, duration: Io.Duration) error{Canceled}!void {
                if (job.isCancelled()) return error.Canceled;
                const timeout: Io.Timeout = .{ .duration = .{ .raw = duration, .clock = .boot } };
                job.stop.waitTimeout(job.io, timeout) catch |e| switch (e) {
                    error.Timeout => return,
                    error.Canceled => return error.Canceled,
                };
                return error.Canceled;
            }

            /// Reports progress: the case of the job's effect.
            pub fn progress(job: *Job, data: M.Progress) void {
                job.reporter.progress(job.reporter.ptr, job, data);
            }

            /// Ends the effect with an error: `return job.fail(err, cause)`
            /// from `run`, with the failure `OpError.of(err, cause)`. The
            /// cause and what the data points to must live as long as the
            /// job: the executor builds them in the job's arena.
            pub fn fail(job: *Job, err: anytype, cause: []const u8) error{OpFailed} {
                job.failure = .of(err, cause);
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
                job.stop.set(job.io);
                if (executor) |e| e.vtable.cancel(e.ptr, job);
            }
        };

        /// A step of a call: what a shell's outcome and stop name.
        const StepOf = struct { id: u64, step: u32 };

        /// What the host keeps of a job beside it.
        const Work = struct {
            job: Job,
            host: *Self,
            executor: ?Executor,
            outcome: Outcome = undefined,
            done: Message,
            arena_state: ArenaAllocator,

            /// The work of a job the host made: a `Work` may be aligned more than its job, as
            /// where an outcome holds an `i128`.
            fn of(job: *Job) *Work {
                return @alignCast(@fieldParentPtr("job", job));
            }

            fn cancel(work: *Work) void {
                work.job.cancelWith(work.executor);
            }

            fn reportProgress(ptr: ?*anyopaque, job: *Job, data: M.Progress) void {
                const host: *Self = @ptrCast(@alignCast(ptr.?));
                // The job is one this host made, of a step of a call.
                Always.at(.job_of_this_host, Work.of(job).host == host);
                Always.at(.job_of_a_step, job.id != 0 and job.step != 0);
                const d = host.draft();
                const copy = typed.clone(d.arena, data);
                _ = d.post(.{ .job_progress = .{ .id = job.id, .step = job.step, .data = copy } });
            }
        };

        /// What the host keeps of a run beside it, from when it is turned on
        /// until its runner returned.
        const RunWork = struct {
            run: Run,
            host: *Self,
            runner: Runner,
            /// The error the run ended with, if it ended by itself.
            ended: ?OpError = null,
            /// Whether the host turned it off; its `off` is called once.
            turned_off: std.atomic.Value(bool) = .init(false),
            done: Message,
            arena_state: ArenaAllocator,

            fn of(run: *Run) *RunWork {
                return @fieldParentPtr("run", run);
            }

            /// Sets the run off and tells its runner, once: whether it did so now.
            fn turnOff(work: *RunWork) bool {
                if (work.turned_off.swap(true, .acq_rel)) return false;
                work.run.off.set(work.run.io);
                // Off before its runner is told, so what the runner wakes finds it off.
                Always.at(.run_off_before_its_runner_hears, work.run.isOff());
                work.runner.vtable.off(work.runner.ptr, &work.run);
                return true;
            }

            /// On the thread of the runner.
            fn reportPost(ptr: ?*anyopaque, run: *Run, posted: Run.Posted) u64 {
                const host: *Self = @ptrCast(@alignCast(ptr.?));
                // The run is one this host runs, under an id the runtime gave it.
                Always.at(.run_of_this_host, RunWork.of(run).host == host);
                Always.at(.run_id_given, run.id != 0);
                const d = host.draft();
                return switch (posted) {
                    .notification => |n| d.post(.{ .post = .{
                        .run = run.id,
                        .notification = typed.clone(d.arena, n),
                        .by_shell = false,
                    } }),
                    .task => |task| d.post(.{ .post_task = .{ .run = run.id, .task = task, .by_shell = false } }),
                };
            }
        };

        /// A job of the effect `effect` for a test that runs an executor
        /// itself, without a host. It keeps the progress the executor reports,
        /// and everything is allocated in the arena it is created in.
        pub fn TestJob(comptime effect: M.Effect) type {
            return struct {
                const Test = @This();

                job: Job,
                /// What the executor reported, in order.
                reported: std.ArrayList(M.ProgressOf(effect)) = .empty,

                /// A job with copies of `request` and `subject`.
                pub fn create(arena: Allocator, io: Io, request: M.RequestOf(effect), subject: ?M.Subject) *Test {
                    const tj = must(arena.create(Test));
                    tj.* = .{ .job = .{
                        .id = 1,
                        .step = 1,
                        .effect = effect,
                        .payload = typed.clone(arena, @unionInit(M.Request, @tagName(effect), request)),
                        .subject = typed.clone(arena, subject),
                        .arena = arena,
                        .io = io,
                        .reporter = .{ .ptr = tj, .progress = record },
                    } };
                    return tj;
                }

                /// Runs `executor` on the job: the result of `effect`, or
                /// `error.OpFailed` with the error in `job.failure`.
                pub fn run(tj: *Test, executor: Executor) error{OpFailed}!M.ResultOf(effect) {
                    switch (executor.run(&tj.job)) {
                        .result => |result| return @field(result, @tagName(effect)),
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
                    const of_effect = @field(data, @tagName(effect));
                    must(tj.reported.append(job.arena, typed.clone(job.arena, of_effect)));
                }
            };
        }

        /// Runs effects. `run` is called on a worker thread and may block.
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

            /// Wraps `uim.host.wait`, or a pointer to an implementation of the one effect `effect`.
            /// It declares `run(job: *Job, request: M.RequestOf(effect))
            /// !M.ResultOf(effect)`; a type is `void` where the effect declares
            /// none. An implementation of many effects is routed with
            /// `routesOf`. It may declare `cancel(job: *Job) void`. An error
            /// from `run` is the error `Internal` of the effect;
            /// `error.Canceled` is the error `Cancelled`, and the error of
            /// `job.fail` the error it was given. Routed to another effect,
            /// it fails it as `Internal`.
            pub fn of(comptime effect: M.Effect, impl: anytype) Executor {
                if (@TypeOf(impl) == Wait) {
                    if (comptime check.waitEffect(M.definition, @tagName(effect))) |problem| @compileError(problem);
                    return wrap(effect, WaitState, &wait_state, struct {
                        fn run(_: *WaitState, job: *Job, request: M.RequestOf(effect)) anyerror!M.ResultOf(effect) {
                            const ms: i64 = @intCast(@min(request.milliseconds, std.math.maxInt(i64)));
                            try job.sleep(.fromMilliseconds(ms));
                        }
                    }.run);
                }
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime requireRun(T, .one, effect);
                return wrap(effect, T, impl, struct {
                    fn run(i: *T, job: *Job, request: M.RequestOf(effect)) anyerror!M.ResultOf(effect) {
                        return i.run(job, request);
                    }
                }.run);
            }

            /// The executor of `effect` for an implementation of many, whose
            /// `run(comptime effect: M.Effect, job: *Job, request: M.RequestOf(effect))
            /// !M.ResultOf(effect)` takes the effect (`routesOf`).
            fn ofMany(comptime effect: M.Effect, impl: anytype) Executor {
                const T = @typeInfo(@TypeOf(impl)).pointer.child;
                comptime requireRun(T, .many, effect);
                return wrap(effect, T, impl, struct {
                    fn run(i: *T, job: *Job, request: M.RequestOf(effect)) anyerror!M.ResultOf(effect) {
                        return i.run(effect, job, request);
                    }
                }.run);
            }

            const Form = enum { one, many };

            /// Fails the compilation unless `T.run` is of the form `form`. The
            /// form is told by the type of its first parameter after the
            /// implementation: the job, or the effect.
            fn requireRun(comptime T: type, comptime form: Form, comptime effect: M.Effect) void {
                const one = "run(job: *Job, request: M.RequestOf(effect)) !M.ResultOf(effect)";
                const many = "run(comptime effect: M.Effect, job: *Job, request: M.RequestOf(effect)) " ++
                    "!M.ResultOf(effect)";
                const wanted = switch (form) {
                    .one => "Executor.of(." ++ @tagName(effect) ++ ", impl) serves one effect: " ++
                        @typeName(T) ++ " needs " ++ one ++ "; one that serves many is routed with routesOf",
                    .many => "routesOf serves many effects: " ++ @typeName(T) ++ " needs " ++ many ++
                        "; one that serves one is routed with Executor.of",
                };
                if (!@hasDecl(T, "run")) @compileError(wanted);
                const params = @typeInfo(@TypeOf(T.run)).@"fn".param_types;
                const first: ?type = if (params.len > 1) params[1] else null;
                const fits = switch (form) {
                    .one => first == *Job,
                    .many => first == M.Effect,
                };
                if (!fits) @compileError(wanted);
            }

            fn wrap(
                comptime effect: M.Effect,
                comptime T: type,
                impl: *T,
                comptime call: fn (*T, *Job, M.RequestOf(effect)) anyerror!M.ResultOf(effect),
            ) Executor {
                const name = @tagName(effect);
                const Wrap = struct {
                    fn runJob(p: *anyopaque, job: *Job) Outcome {
                        if (job.effect != effect) return .{ .failure = .{
                            .name = .Internal,
                            .cause = "the executor of " ++ name ++ " was routed to another effect",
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

        /// A route for each effect of `effects` to `impl`, an implementation
        /// of many effects, whose `run(comptime effect, job, request)` takes
        /// the effect; otherwise as `Executor.of`. An effect listed twice,
        /// and an implementation of the form of one effect, don't compile.
        /// Its compile-time work is one pass over `effects`, with the quota
        /// of branches it needs, so a caller raises none.
        pub fn routesOf(comptime effects: []const M.Effect, impl: anytype) [effects.len]Route {
            comptime {
                @setEvalBranchQuota(1000 + 10 * effects.len);
                var seen: [effect_count]bool = @splat(false);
                for (effects) |effect| {
                    if (seen[@backingInt(effect)]) @compileError(@tagName(effect) ++ " is listed twice");
                    seen[@backingInt(effect)] = true;
                }
            }
            var out: [effects.len]Route = undefined;
            inline for (effects, &out) |effect, *route|
                route.* = .{ .effect = effect, .executor = Executor.ofMany(effect, impl) };
            return out;
        }

        /// The executor of an effect.
        pub const Route = struct {
            effect: M.Effect,
            executor: Executor,
        };

        /// A run of a source, as its runner gets it, on a thread of its own:
        /// its id, its source and the host's copy of its request, which live
        /// until the runner returns. What it posts goes to the core thread
        /// as a message of the run; the runtime refuses one of a kind or a
        /// task its source doesn't name. It holds nothing of a host: what it
        /// posts goes to `poster`.
        pub const Run = struct {
            id: u64,
            source: M.Source,
            /// The request of the run: the case of `source`.
            request: M.SourceRequest,
            /// Lives as long as the run.
            arena: Allocator,
            io: Io,
            poster: Poster,
            /// Set once the run is turned off, or the host is destroyed.
            off: Io.Event = .unset,
            /// The error `fail` ended the run with.
            failure: ?OpError = null,

            /// Takes what a run posts, on the thread of its runner, and
            /// returns the number of its message.
            pub const Poster = struct {
                ptr: ?*anyopaque,
                post: *const fn (ptr: ?*anyopaque, run: *Run, posted: Posted) u64,
            };

            /// What a run posts: a notification, or a task to start.
            pub const Posted = union(enum) {
                notification: M.Notification,
                task: M.Task,
            };

            /// Is the run off? Its runner returns once it is.
            pub fn isOff(run: *const Run) bool {
                return run.off.isSet();
            }

            /// Posts a notification of `kind`, one its source names, with
            /// its data, and returns the number of its message.
            pub fn post(run: *Run, comptime kind: M.NotificationKind, data: M.NotificationOf(kind)) u64 {
                return run.postAny(@unionInit(M.Notification, @tagName(kind), data));
            }

            /// Posts a notification: the case of a kind its source names.
            /// Nothing is posted once the run is off: then 0, a number no
            /// message gets.
            pub fn postAny(run: *Run, notification: M.Notification) u64 {
                if (run.isOff()) return 0;
                return run.poster.post(run.poster.ptr, run, .{ .notification = notification });
            }

            /// Starts `task`, one its source names, and returns the number
            /// of its message. A task that can't start now doesn't, and one
            /// that runs once more, started while it runs, starts again once
            /// its call ends: no event says which. Nothing is started once
            /// the run is off: then 0.
            pub fn start(run: *Run, task: M.Task) u64 {
                if (run.isOff()) return 0;
                return run.poster.post(run.poster.ptr, run, .{ .task = task });
            }

            /// Waits for `duration`, or until the run is off: then `error.Off`. The time is that of
            /// the clock that goes on while the computer sleeps (`Io.Clock.boot`), so a wait
            /// that spans a sleep of the computer ends on time, not late by the sleep.
            pub fn sleep(run: *Run, duration: Io.Duration) error{Off}!void {
                const timeout: Io.Timeout = .{ .duration = .{ .raw = duration, .clock = .boot } };
                run.off.waitTimeout(run.io, timeout) catch |e| switch (e) {
                    error.Timeout => return,
                    error.Canceled => return error.Off,
                };
                return error.Off;
            }

            /// Ends the run with an error: `return run.fail(err, cause)`
            /// from the runner's `run`, with the failure `OpError.of(err,
            /// cause)`. The cause and what the data points to live in the
            /// run's arena.
            pub fn fail(run: *Run, err: anytype, cause: []const u8) error{OpFailed} {
                run.failure = .of(err, cause);
                return error.OpFailed;
            }

            /// The error a runner that returned `err` ended the run with.
            fn failed(run: *const Run, err: anyerror) OpError {
                if (err == error.OpFailed) if (run.failure) |f| return f;
                return .{ .name = .Internal, .cause = @errorName(err) };
            }
        };

        /// Runs the runs of a source. `run` is called on a thread of its own
        /// when a run is turned on, and returns once the run is off, or when
        /// it ends by itself, with the error it ended with or null. `off` is
        /// called from another thread when the run is turned off, at most
        /// once, and must not block: it wakes what `run` waits for, if that
        /// is not `Run.sleep`.
        pub const Runner = struct {
            ptr: *anyopaque,
            vtable: *const VTable,

            pub const VTable = struct {
                run: *const fn (*anyopaque, *Run) ?OpError,
                off: *const fn (*anyopaque, *Run) void,
            };
        };

        /// The runner of a source.
        pub const SourceRoute = struct {
            source: M.Source,
            runner: Runner,
        };

        /// The route of `source` to `runner`: `uim.host.every`, or a pointer
        /// to an implementation that declares `run(run: *Run, request:
        /// M.SourceRequestOf(source)) !void`, and may declare `off(run: *Run)
        /// void`. An error from `run` ends the run with `Internal`, and the
        /// error of `run.fail` with the error it was given. A source that
        /// `every` can't run doesn't compile.
        pub fn sourceRoute(comptime source: M.Source, runner: anytype) SourceRoute {
            if (@TypeOf(runner) == Every) {
                if (comptime check.everySource(M.definition, @tagName(source))) |problem| @compileError(problem);
                return .{ .source = source, .runner = .{ .ptr = &every_state, .vtable = &EveryOf(source).vtable } };
            }
            const T = @typeInfo(@TypeOf(runner)).pointer.child;
            const Wrap = struct {
                fn run(p: *anyopaque, r: *Run) ?OpError {
                    const impl: *T = @ptrCast(@alignCast(p));
                    impl.run(r, @field(r.request, @tagName(source))) catch |e| return r.failed(e);
                    return null;
                }
                fn off(p: *anyopaque, r: *Run) void {
                    const impl: *T = @ptrCast(@alignCast(p));
                    if (@hasDecl(T, "off")) impl.off(r);
                }
                const vtable: Runner.VTable = .{ .run = run, .off = off };
            };
            return .{ .source = source, .runner = .{ .ptr = runner, .vtable = &Wrap.vtable } };
        }

        /// `every` for `source`: what its runs post each time the interval has passed.
        fn EveryOf(comptime source: M.Source) type {
            const s = M.definition.sources[@backingInt(source)];
            return struct {
                fn run(_: *anyopaque, r: *Run) ?OpError {
                    const interval: def.Every = @field(r.request, @tagName(source));
                    if (interval.milliseconds == 0) return .{ .name = .Internal, .cause = "an interval of 0" };
                    const ms: i64 = @intCast(@min(interval.milliseconds, std.math.maxInt(i64)));
                    if (interval.at_once) due(r);
                    while (true) {
                        r.sleep(.fromMilliseconds(ms)) catch return null;
                        due(r);
                    }
                }
                /// Posts the one kind, with the time if it carries one, or starts the one task.
                fn due(r: *Run) void {
                    if (s.posts.len == 1) {
                        const kind = @field(M.NotificationKind, @tagName(s.posts[0]));
                        const T = M.NotificationOf(kind);
                        if (comptime T == def.Instant) {
                            _ = r.post(kind, .{ .milliseconds = Io.Clock.real.now(r.io).toMilliseconds() });
                        } else _ = r.post(kind, typed.blank(T));
                    } else _ = r.start(@field(M.Task, @tagName(s.starts[0])));
                }
                fn off(_: *anyopaque, _: *Run) void {}
                const vtable: Runner.VTable = .{ .run = run, .off = off };
            };
        }

        /// What a host is started with. An effect listed twice in `routes`, or a source twice in
        /// `sources`, is refused by `create` (`error.EffectRoutedTwice`, `error.SourceRoutedTwice`),
        /// and `twice` names the first; `routesOf` refuses one listed twice in its own list at
        /// compile time.
        pub const Options = struct {
            /// The executor of each effect that has one; the others are the shell's.
            routes: []const Route = &.{},
            /// The runner of each source that has one; the others are the shell's.
            sources: []const SourceRoute = &.{},
            /// Passed to the callbacks.
            ctx: ?*anyopaque = null,
            /// Called on the core thread with each event the runtime
            /// returns, with the message it answers, but the refusals of
            /// the races the host drops. A `rejected` event is the runtime's, passed on as it
            /// is. A message leads to one event or none: an event that
            /// answers a later number tells that a message before it was
            /// handled with none. Without it, only a driver hears of an event (`driver`).
            onEvent: ?*const fn (ctx: ?*anyopaque, event: Event, answers: Answers) void = null,
            /// Called on the core thread with a call that asks for an effect
            /// of the shell's: its `effect`, at its `step`. The shell reports
            /// back with `resolve`, under the id of the call and that step,
            /// also after it was told to stop (`onEffectStop`). Without it, a
            /// shell effect fails as `Internal`.
            onEffect: ?*const fn (ctx: ?*anyopaque, request: *const Request) void = null,
            /// Called on the core thread with the id of the call and the step
            /// of a shell effect to stop: its call was cancelled, or was
            /// replaced, or the session failed; its call stops, its window
            /// closing or the app quitting; or `destroy` runs. One asked for in
            /// a call marked as cancelling, or by a call that stops
            /// (`Request.stopping`), is handed to `onEffect` and then told at
            /// once. Each effect is told
            /// at most once, before the event of the message that led to it,
            /// and by the time `destroy` returns every one whose outcome was
            /// not handled has been told: one at `destroy` after the last
            /// event, and what the shell sends then is dropped. What stopping
            /// means is the shell's: it ends the effect now, or lets it run to
            /// its end; either way it resolves it, with `Cancelled` where it
            /// stopped it. A stop may cross an outcome already sent. Without
            /// it, the shell hears of no stop.
            onEffectStop: ?*const fn (ctx: ?*anyopaque, request_id: u64, step: u32) void = null,
            /// Called on the core thread with a run of a source of the
            /// shell's that the runtime turned on or off. The shell runs it
            /// from on to off, posts for it with `post` and `postTask`, and
            /// tells of one that ended by itself with `endRun`. A run on at
            /// `destroy` is passed as off then, after the last event; what
            /// the shell sends for it then is dropped. Without it, such a run
            /// posts nothing.
            onRun: ?*const fn (ctx: ?*anyopaque, switched: Rt.Switched) void = null,

            /// An effect or a source routed twice.
            pub const Twice = union(enum) {
                effect: M.Effect,
                source: M.Source,
            };

            /// The first effect listed twice in `routes`, or else the first source listed twice
            /// in `sources`; null where each is listed once at most.
            pub fn twice(options: *const Options) ?Twice {
                var effects: [effect_count]bool = @splat(false);
                for (options.routes) |route| {
                    const i = @backingInt(route.effect);
                    if (effects[i]) return .{ .effect = route.effect };
                    effects[i] = true;
                }
                var sources: [source_count]bool = @splat(false);
                for (options.sources) |route| {
                    const i = @backingInt(route.source);
                    if (sources[i]) return .{ .source = route.source };
                    sources[i] = true;
                }
                return null;
            }
        };

        pub const Message = struct {
            next: ?*Message = null,
            body: Body,
            /// Given by the mailbox as it queues the message; 0 for a query and the stop.
            number: u64 = 0,
            /// Owns the message and what its body points to. Null for a
            /// message that is part of something else.
            arena: ?ArenaAllocator = null,

            /// Is it numbered as it is queued? A query and the stop are not messages.
            fn takesNumber(msg: *const Message) bool {
                return switch (msg.body) {
                    .slice, .follow, .stop => false,
                    else => true,
                };
            }

            /// What an event of the message says it answers.
            fn answers(msg: *const Message) Answers {
                const about: struct { Rt.Message, Sender } = switch (msg.body) {
                    .start => .{ .start, .shell },
                    .send => |s| .{ .{ .send = s.action }, .shell },
                    .edit => |e| .{ .{ .edit = std.meta.activeTag(e.fields) }, .shell },
                    .resolve => |r| if (comptime has_operations) .{ .{ .resolve = r.id }, .shell } else unreachable,
                    .progress => |p| if (comptime has_operations) .{ .{ .progress = p.id }, .shell } else unreachable,
                    .job_progress => |p| if (comptime has_operations)
                        .{ .{ .progress = p.id }, .executor }
                    else
                        unreachable,
                    .cancel => |id| .{ .{ .cancel = id }, .shell },
                    .notify => |n| .{ .{ .notify = std.meta.activeTag(n) }, .shell },
                    .start_task => |s| .{ .{ .start_task = s.task }, .shell },
                    .post => |p| .{ .{ .post = p.run }, if (p.by_shell) .shell else .runner },
                    .post_task => |p| .{ .{ .post_task = p.run }, if (p.by_shell) .shell else .runner },
                    .end_run => |e| .{ .{ .end_run = e.run }, .shell },
                    .run_done => |work| .{ .{ .end_run = work.run.id }, .runner },
                    .refuse => |r| .{ r.message, .shell },
                    .done => |work| .{ .{ .resolve = work.job.id }, .executor },
                    .slice, .follow, .stop => unreachable,
                };
                return .{ .number = msg.number, .message = about[0], .sender = about[1] };
            }

            /// What a message says. What it points to is in the message's arena.
            pub const Body = union(enum) {
                start,
                /// `window` is null for an action sent to the app.
                send: struct { window: ?u64, action: M.Action, payload: M.Payload, revision: ?u64 },
                edit: struct { window: u64, fields: M.Fields, revision: ?u64 },
                resolve: if (has_operations) struct { id: u64, step: u32, outcome: Outcome } else void,
                /// The shell's progress of its effect.
                progress: if (has_operations) struct { id: u64, step: u32, data: M.Progress } else void,
                /// An executor's progress of its job.
                job_progress: if (has_operations) struct { id: u64, step: u32, data: M.Progress } else void,
                cancel: u64,
                notify: M.Notification,
                /// `window` is null for a task of the app.
                start_task: struct { window: ?u64, task: M.Task },
                /// What a run posted: a runner's, or the shell's.
                post: struct { run: u64, notification: M.Notification, by_shell: bool },
                post_task: struct { run: u64, task: M.Task, by_shell: bool },
                /// The shell's run ended by itself.
                end_run: struct { run: u64, @"error": ?OpError },
                /// A runner returned.
                run_done: *RunWork,
                /// A message that could not be read, with the window it was
                /// sent to: it is rejected as it says, and an edit counts there.
                refuse: Rt.Unread,
                done: *Work,
                slice: *Query,
                /// A driver begins to wait for the end of a call (`Driver.waitForEnd`).
                follow: *Driver,
                stop,
            };
        };

        const Query = struct {
            window: u64,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
            arena: Allocator,
            result: ?Range = null,
            done: Io.Event = .unset,
            message: Message,
        };

        pub const CreateError = Allocator.Error || Io.ConcurrentError || error{
            /// An effect is listed twice in `Options.routes` (`Options.twice` names it).
            EffectRoutedTwice,
            /// A source is listed twice in `Options.sources` (`Options.twice` names it).
            SourceRoutedTwice,
        };

        /// Starts the core thread. `runtime` must not have been started, and
        /// must outlive the host. Options that route an effect or a source
        /// twice are refused before anything starts.
        pub fn create(gpa: Allocator, io: Io, runtime: *Rt, options: Options) CreateError!*Self {
            // The session is the host's to start: nothing ran in the runtime yet.
            Always.at(.host_starts_the_session, runtime.status == .new);
            if (options.twice()) |twice| return switch (twice) {
                .effect => error.EffectRoutedTwice,
                .source => error.SourceRoutedTwice,
            };
            const host = try gpa.create(Self);
            errdefer gpa.destroy(host);
            host.* = .{
                .gpa = gpa,
                .io = io,
                .runtime = runtime,
                .options = options,
                .executors = @splat(null),
                .runners = @splat(null),
                .scratch = .init(gpa),
            };
            for (options.routes) |route| host.executors[@backingInt(route.effect)] = route.executor;
            for (options.sources) |route| host.runners[@backingInt(route.source)] = route.runner;
            host.core = try io.concurrent(coreThread, .{host});
            return host;
        }

        /// Has the core thread handle the messages queued so far, then tell
        /// the shell to stop each effect of its own not told yet, through
        /// `onEffectStop`, and turn off every run the runtime holds as on, as
        /// a message turns runs off: a runner's is set off and its runner
        /// told, and a shell's goes to `onRun`. What the shell sends then is
        /// dropped. It then stops the core thread, tells every executor to
        /// stop, and waits for the executors and the runners. No callback
        /// runs after it returns. Not from inside a callback, and after
        /// every driver of the host is destroyed.
        pub fn destroy(host: *Self) void {
            host.shutDown();
            host.gpa.destroy(host);
        }

        fn shutDown(host: *Self) void {
            // The stop is queued once: a host is destroyed once, after its drivers.
            Always.at(.stop_queued_once, host.stop.number == 0 and host.stop.next == null and host.stop.arena == null);
            Always.at(.drivers_gone_before_host, host.drivers.list.items.len == 0);
            _ = host.mailbox.push(host.io, &host.stop);
            host.core.await(host.io);
            if (has_effects) for (host.jobs.values()) |work| {
                work.cancel();
                Always.at(.job_cancelled_at_shutdown, work.job.isCancelled() and work.host == host);
            };
            // A run is left until its runner's return is handled, so the runtime turned it off by a message,
            // or held it as on at the stop: either way it is off.
            for (host.runs.values()) |work| Always.at(.run_off_at_shutdown, work.turned_off.load(.acquire));
            host.group.cancel(host.io);
            while (host.mailbox.take()) |msg| {
                // The stop was the last the core thread took.
                Always.at(.stop_taken_last, msg != &host.stop);
                switch (msg.body) {
                    .slice => |q| q.done.set(host.io),
                    // A driver waits for its query, and no driver outlives its host.
                    .follow => unreachable,
                    else => host.release(msg),
                }
            }
            Always.at(.mailbox_empty_at_shutdown, host.mailbox.head == null and host.mailbox.tail == null);
            host.drivers.list.deinit(host.gpa);
            if (has_effects) for (host.jobs.values()) |work| host.freeWork(work);
            host.jobs.deinit(host.gpa);
            host.shell_effects.deinit(host.gpa);
            for (host.runs.values()) |work| host.freeRunWork(work);
            host.runs.deinit(host.gpa);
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

            /// Queues the message, and returns its number.
            pub fn post(d: Draft, body: Message.Body) u64 {
                d.message.body = body;
                // A draft owns its memory, and is a message: it takes a number. What a job, a
                // run or a query holds as a part of itself is no draft.
                Always.at(.draft_owns_its_memory, d.message.arena != null and d.message.takesNumber());
                Always.at(.draft_is_a_message, body != .done and body != .run_done);
                const number = d.host.mailbox.push(d.host.io, d.message);
                Always.at(.draft_numbered, number != 0);
                return number;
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

        // Each function queues one message and returns its number, which the
        // event that answers it names (`Answers`). It returns at once.

        /// Begins the session.
        pub fn start(host: *Self) u64 {
            return host.draft().post(.start);
        }

        /// Delivers a user action with the payload of its type, `{}` for an
        /// action without one (`M.PayloadOf(action)`), to the window `window`
        /// it was sent in, or to the app for null. `revision` is that of the
        /// window in the `shown` event the user acted on; an action of the
        /// app is checked against none.
        pub fn send(
            host: *Self,
            window: ?u64,
            comptime action: M.Action,
            payload: M.PayloadOf(action),
            revision: ?u64,
        ) u64 {
            return host.sendAny(window, action, M.payloadOf(action, payload), revision);
        }

        /// Delivers a user action that arrives at run time: `payload` is any
        /// case of `M.Payload`, and the runtime rejects one of the wrong type.
        pub fn sendAny(host: *Self, window: ?u64, action: M.Action, payload: M.Payload, revision: ?u64) u64 {
            const d = host.draft();
            return d.post(.{ .send = .{
                .window = window,
                .action = action,
                .payload = typed.clone(d.arena, payload),
                .revision = revision,
            } });
        }

        /// Reports edited form fields of the window `window`.
        pub fn edit(host: *Self, window: u64, fields: M.Fields, revision: ?u64) u64 {
            const d = host.draft();
            return d.post(.{ .edit = .{
                .window = window,
                .fields = typed.clone(d.arena, fields),
                .revision = revision,
            } });
        }

        /// Reports the outcome of the shell effect at `step` of the call
        /// `request_id`, the step `onEffect` was handed: a result of the case
        /// of the effect, or an error. One for a step the call has left is
        /// dropped, as one for a call that ended is.
        pub fn resolve(host: *Self, request_id: u64, step: u32, outcome: Outcome) u64 {
            const d = host.draft();
            const copy = typed.clone(d.arena, outcome);
            return d.post(.{ .resolve = .{ .id = request_id, .step = step, .outcome = copy } });
        }

        /// Reports progress of the shell effect at `step` of the call
        /// `request_id`: the case of the effect. One for a step the call has
        /// left is dropped. An executor reports its own through its job.
        pub fn progress(host: *Self, request_id: u64, step: u32, data: M.Progress) u64 {
            const d = host.draft();
            return d.post(.{ .progress = .{ .id = request_id, .step = step, .data = typed.clone(d.arena, data) } });
        }

        /// Asks to cancel a call in flight. The executor of its effect is told.
        pub fn cancel(host: *Self, request_id: u64) u64 {
            return host.draft().post(.{ .cancel = request_id });
        }

        /// Reports a change from outside, such as a file watcher.
        pub fn notify(host: *Self, notification: M.Notification) u64 {
            const d = host.draft();
            return d.post(.{ .notify = typed.clone(d.arena, notification) });
        }

        /// Starts a background task that no source starts: one of a kind of
        /// window in the window `window`, one of the app with null. Nothing
        /// is reported if it can't start now.
        pub fn startTask(host: *Self, window: ?u64, task: M.Task) u64 {
            return host.draft().post(.{ .start_task = .{ .window = window, .task = task } });
        }

        /// Posts a notification for the shell's run `run_id` of a source: a
        /// kind its source names. One for a run that is off is dropped.
        pub fn post(host: *Self, run_id: u64, notification: M.Notification) u64 {
            const d = host.draft();
            const copy = typed.clone(d.arena, notification);
            return d.post(.{ .post = .{ .run = run_id, .notification = copy, .by_shell = true } });
        }

        /// Starts a task for the shell's run `run_id` of a source: one its
        /// source names. Nothing is reported if it can't start now.
        pub fn postTask(host: *Self, run_id: u64, task: M.Task) u64 {
            return host.draft().post(.{ .post_task = .{ .run = run_id, .task = task, .by_shell = true } });
        }

        /// The shell's run `run_id` of a source ended by itself, with the
        /// error it ended with or null.
        pub fn endRun(host: *Self, run_id: u64, err: ?OpError) u64 {
            const d = host.draft();
            return d.post(.{ .end_run = .{ .run = run_id, .@"error" = typed.clone(d.arena, err) } });
        }

        // ---- queries; they wait for the core thread ----

        pub const SliceError = error{WouldDeadlock};

        /// A range of a long list of the view model of an open view.
        pub const Range = struct {
            /// The view whose list it is.
            view: M.View,
            /// Each the case of the list.
            items: []const M.Item,
        };

        /// A range of a long list of the view model of the open view of the
        /// window `window` nearest its top that declares it, allocated in
        /// `arena`. Null if the window is not open, the request is stale, no
        /// open view of the window has such a list or no session runs.
        /// `error.WouldDeadlock` inside a callback.
        pub fn slice(
            host: *Self,
            arena: Allocator,
            window: u64,
            list: M.List,
            offset: usize,
            limit: usize,
            revision: ?u64,
        ) SliceError!?Range {
            if (host.onCoreThread()) return error.WouldDeadlock;
            var query: Query = .{
                .window = window,
                .list = list,
                .offset = offset,
                .limit = limit,
                .revision = revision,
                .arena = arena,
                .message = .{ .body = undefined },
            };
            query.message.body = .{ .slice = &query };
            _ = host.mailbox.push(host.io, &query.message);
            query.done.waitUncancelable(host.io);
            return query.result;
        }

        /// How still the host is to be for `waitUntil`.
        pub const Quiet = enum {
            /// It handled every message queued, and none is queued: what comes next comes from a
            /// job, a run or the shell. Jobs may run.
            settled,
            /// Settled, and no work of the host's threads is out: no job runs or has an outcome
            /// on its way, and no runner of a run turned off is yet to return. A run that is on
            /// and an effect of the shell's are not the host's work: they may post at any time.
            idle,
        };

        pub const WaitError = error{ Timeout, Canceled, WouldDeadlock };

        /// Waits until the host is `quiet`, for at most `timeout`. It counts what was queued
        /// before it was called, and while it waits: what a job or a run queues later makes the
        /// host busy again, so it is a moment, which a test reads, as one that checks nothing
        /// happened. `error.WouldDeadlock` inside a callback, where the core thread would wait
        /// for itself; on the thread of an executor, its own job keeps the host from being
        /// idle. Where nobody waits, it costs the core thread one atomic load each time it
        /// begins to wait for a message.
        pub fn waitUntil(host: *Self, quiet: Quiet, timeout: Io.Timeout) WaitError!void {
            if (host.onCoreThread()) return error.WouldDeadlock;
            const deadline = timeout.toDeadline(host.io);
            const mb = &host.mailbox;
            mb.mutex.lockUncancelable(host.io);
            defer mb.mutex.unlock(host.io);
            while (!mb.core_waits or (quiet == .idle and mb.work_out)) {
                try mb.quiet.waitTimeout(host.io, &mb.mutex, deadline);
            }
        }

        // ---- drivers; they wait for the core thread ----

        /// The drivers of a host, and what each waits for, under `mutex`.
        const Drivers = struct {
            mutex: Io.Mutex = .init,
            /// Broadcast as the core thread hands the drivers an event.
            changed: Io.Condition = .init,
            list: std.ArrayList(*Driver) = .empty,
            /// How many there are, read by the core thread before it takes the lock: a host
            /// without a driver pays one atomic load per event.
            count: std.atomic.Value(usize) = .init(0),
        };

        /// A thread that drives the host by its messages and waits for what each led to: a shell
        /// that is not driven by events, as one in a terminal is, a tool that runs a script
        /// against the app, a test. It is made with `driver`, and destroyed before its host.
        ///
        /// It hears of every event the host delivers, beside the event callback, which stays as
        /// it is: the event of each message it waits for, and the newest *picture*, the latest
        /// event that is not a refusal: a `shown`, `finished` or `failed`. It keeps a copy of
        /// that one, so a wait that begins after an event came still sees it.
        ///
        /// It has each message function of the host, which queues the message as the host's does
        /// and returns what the message led to instead of its number: the event of the message
        /// itself. For an action that begins a call, that is the `shown` that holds the call in
        /// `running`. What the call then leads to comes later, in the event of the message that
        /// ends it: `waitForEnd` waits for that, and `waitUntil` for the host to be still, so for
        /// the calls of its jobs to end. Each returns the newest picture no wait of the driver
        /// returned yet, so a picture is handed once.
        ///
        /// Threads: a driver is used by one thread at a time. Each of its functions is a wait,
        /// which waits for the core thread,
        /// so inside a callback each returns `error.WouldDeadlock`; on the thread of an executor,
        /// its own job keeps the host from being idle and its own call from ending, so those
        /// waits end in their timeout. Each wait waits for at most `timeout`, and ends with
        /// `error.Canceled` where the task that waits is cancelled; the message it sent is
        /// handled all the same.
        ///
        /// Memory: what a wait returns is the driver's, valid until its next wait or `destroy`.
        pub const Driver = struct {
            host: *Self,
            /// How long each wait waits at most.
            timeout: Io.Timeout,
            /// What a wait returns: reset as the next one begins. The core thread copies the event
            /// a wait waits for into it, under the lock, while it waits.
            returned: ArenaAllocator,
            /// The copy of the newest picture, which the core thread makes under the lock.
            seen: ArenaAllocator,
            /// The query of `waitForEnd`, which the core thread answers in the order of its
            /// mailbox. It is the driver's again once the core thread took it (`queued`).
            query: Message = .{ .body = undefined },

            // Under the lock of the drivers:
            /// `query` is in the mailbox, or being handled: a wait that ended before the core
            /// thread took it left it there, and the next wait and `destroy` wait for it.
            queued: bool = false,
            /// The number of the message whose event a wait waits for; 0 for none.
            awaited: u64 = 0,
            /// The message `awaited` was handled, and the event it led to, null for none.
            answered: bool = false,
            answer: ?Event = null,
            /// The id of the call whose end a wait waits for; 0 for none. Set once it ended.
            call: u64 = 0,
            ended: bool = false,
            /// The newest picture, and the number of the message it answers; null before the
            /// first.
            picture: ?Event = null,
            picture_number: u64 = 0,
            /// The number of the newest picture a wait returned.
            handed: u64 = 0,

            /// Leaves the host, once the core thread took the query a wait that ended left
            /// queued. Not while a wait of the driver runs.
            pub fn destroy(d: *Driver) void {
                const host = d.host;
                const ds = &host.drivers;
                ds.mutex.lockUncancelable(host.io);
                // No wait of the driver runs: it waits for nothing.
                Always.at(.driver_waits_for_nothing, d.awaited == 0 and d.call == 0);
                while (d.queued) ds.changed.waitUncancelable(host.io, &ds.mutex);
                const index = std.mem.findScalar(*Driver, ds.list.items, d).?;
                _ = ds.list.swapRemove(index);
                ds.count.store(ds.list.items.len, .release);
                ds.mutex.unlock(host.io);
                d.returned.deinit();
                d.seen.deinit();
                host.gpa.destroy(d);
            }

            // Each function queues the message that the host's function of its name queues, and
            // waits for the event the message led to: a `rejected` one with its reason where it
            // was refused, and null where the host handled it with none, as a race it drops or a
            // task that can't start now.

            pub fn start(d: *Driver) WaitError!?Event {
                return d.answerOf(Self.start, .{});
            }

            pub fn send(
                d: *Driver,
                window: ?u64,
                comptime action: M.Action,
                payload: M.PayloadOf(action),
                revision: ?u64,
            ) WaitError!?Event {
                return d.answerOf(Self.send, .{ window, action, payload, revision });
            }

            pub fn sendAny(
                d: *Driver,
                window: ?u64,
                action: M.Action,
                payload: M.Payload,
                revision: ?u64,
            ) WaitError!?Event {
                return d.answerOf(Self.sendAny, .{ window, action, payload, revision });
            }

            pub fn edit(d: *Driver, window: u64, fields: M.Fields, revision: ?u64) WaitError!?Event {
                return d.answerOf(Self.edit, .{ window, fields, revision });
            }

            pub fn resolve(d: *Driver, request_id: u64, step: u32, outcome: Outcome) WaitError!?Event {
                return d.answerOf(Self.resolve, .{ request_id, step, outcome });
            }

            pub fn progress(d: *Driver, request_id: u64, step: u32, data: M.Progress) WaitError!?Event {
                return d.answerOf(Self.progress, .{ request_id, step, data });
            }

            pub fn cancel(d: *Driver, request_id: u64) WaitError!?Event {
                return d.answerOf(Self.cancel, .{request_id});
            }

            pub fn notify(d: *Driver, notification: M.Notification) WaitError!?Event {
                return d.answerOf(Self.notify, .{notification});
            }

            pub fn startTask(d: *Driver, window: ?u64, task: M.Task) WaitError!?Event {
                return d.answerOf(Self.startTask, .{ window, task });
            }

            pub fn post(d: *Driver, run_id: u64, notification: M.Notification) WaitError!?Event {
                return d.answerOf(Self.post, .{ run_id, notification });
            }

            pub fn postTask(d: *Driver, run_id: u64, task: M.Task) WaitError!?Event {
                return d.answerOf(Self.postTask, .{ run_id, task });
            }

            pub fn endRun(d: *Driver, run_id: u64, err: ?OpError) WaitError!?Event {
                return d.answerOf(Self.endRun, .{ run_id, err });
            }

            /// Queues a message with the host's `message` function and `args`, and waits for its
            /// event.
            fn answerOf(d: *Driver, comptime message: anytype, args: anytype) WaitError!?Event {
                const host = d.host;
                if (host.onCoreThread()) return error.WouldDeadlock;
                const deadline = d.timeout.toDeadline(host.io);
                const ds = &host.drivers;
                ds.mutex.lockUncancelable(host.io);
                defer ds.mutex.unlock(host.io);
                d.begin();
                // Queued under the lock: the core thread hands the driver the event of the message
                // however soon it handles it.
                const number: u64 = @call(.auto, message, .{host} ++ args);
                Always.at(.message_numbered, number != 0);
                d.awaited = number;
                defer d.awaited = 0;
                while (!d.answered) try ds.changed.waitTimeout(host.io, &ds.mutex, deadline);
                const event = d.answer orelse return null;
                if (event != .rejected) d.handed = @max(d.handed, number);
                return event;
            }

            /// Waits until the host is `quiet` (`Host.waitUntil`), and returns the newest picture
            /// if no wait of the driver returned it yet, null otherwise: what the host's jobs led
            /// to, once they ended.
            pub fn waitUntil(d: *Driver, quiet: Quiet) WaitError!?Event {
                const host = d.host;
                try host.waitUntil(quiet, d.timeout);
                const ds = &host.drivers;
                ds.mutex.lockUncancelable(host.io);
                defer ds.mutex.unlock(host.io);
                d.begin();
                return d.newest();
            }

            /// Waits until the call `call`, an id of `running`, is no longer in flight, and
            /// returns the newest picture if no wait of the driver returned it yet, null
            /// otherwise. A call that ended before, or that the runtime never handed out, has
            /// ended at once: the core thread answers in the order of its mailbox, after every
            /// message queued before.
            pub fn waitForEnd(d: *Driver, call: u64) WaitError!?Event {
                const host = d.host;
                if (host.onCoreThread()) return error.WouldDeadlock;
                const deadline = d.timeout.toDeadline(host.io);
                const ds = &host.drivers;
                ds.mutex.lockUncancelable(host.io);
                defer ds.mutex.unlock(host.io);
                d.begin();
                // The query is rewritten only once the core thread took it: a wait before this
                // one may have ended while it was queued.
                while (d.queued) try ds.changed.waitTimeout(host.io, &ds.mutex, deadline);
                d.call = call;
                d.ended = false;
                defer d.call = 0;
                // Queued under the lock: the core thread answers it however soon it takes it.
                d.query = .{ .body = .{ .follow = d } };
                d.queued = true;
                _ = host.mailbox.push(host.io, &d.query);
                while (!d.ended) try ds.changed.waitTimeout(host.io, &ds.mutex, deadline);
                return d.newest();
            }

            /// Begins a wait: what the last one returned is freed. The lock is held.
            fn begin(d: *Driver) void {
                _ = d.returned.reset(.retain_capacity);
                d.answered = false;
                d.answer = null;
            }

            /// The newest picture, copied for the caller, if no wait returned it. The lock is held.
            fn newest(d: *Driver) ?Event {
                const picture = d.picture orelse return null;
                if (d.picture_number <= d.handed) return null;
                d.handed = d.picture_number;
                return typed.clone(d.returned.allocator(), picture);
            }
        };

        /// A driver of the host, whose waits wait for at most `timeout`. From any thread.
        pub fn driver(host: *Self, timeout: Io.Timeout) *Driver {
            const d = must(host.gpa.create(Driver));
            d.* = .{ .host = host, .timeout = timeout, .returned = .init(host.gpa), .seen = .init(host.gpa) };
            const ds = &host.drivers;
            ds.mutex.lockUncancelable(host.io);
            defer ds.mutex.unlock(host.io);
            must(ds.list.append(host.gpa, d));
            ds.count.store(ds.list.items.len, .release);
            return d;
        }

        /// On the core thread, as an event is delivered: each driver keeps it as its newest
        /// picture unless it is a refusal, gets it where it waits for its message, and hears
        /// whether the call it waits for ended, once the core thread took its query.
        fn tellDrivers(host: *Self, event: Event, answers: Answers) void {
            const ds = &host.drivers;
            if (ds.count.load(.acquire) == 0) return;
            ds.mutex.lockUncancelable(host.io);
            defer ds.mutex.unlock(host.io);
            for (ds.list.items) |d| {
                if (event != .rejected) {
                    _ = d.seen.reset(.retain_capacity);
                    d.picture = typed.clone(d.seen.allocator(), event);
                    d.picture_number = answers.number;
                }
                if (d.awaited == answers.number) {
                    // A message leads to one event or none.
                    Always.at(.one_event_per_message, !d.answered);
                    d.answer = typed.clone(d.returned.allocator(), event);
                    d.answered = true;
                }
                // A wait is answered in the order of the mailbox: an event before its query was
                // taken comes of a message queued before the call it waits for may have begun.
                if (d.call != 0 and !d.queued and !host.runtime.isInFlight(d.call)) d.ended = true;
            }
            ds.changed.broadcast(host.io);
        }

        /// On the core thread, once the message `number` is handled: a driver that waits for
        /// its event and got none learns that it led to none.
        fn handledWithNone(host: *Self, number: u64) void {
            const ds = &host.drivers;
            if (ds.count.load(.acquire) == 0) return;
            ds.mutex.lockUncancelable(host.io);
            defer ds.mutex.unlock(host.io);
            for (ds.list.items) |d| if (d.awaited == number and !d.answered) {
                d.answered = true;
                ds.changed.broadcast(host.io);
            };
        }

        /// On the core thread: a driver begins to wait for the end of a call, which ended if it
        /// is not in flight now; one whose wait ended waits for none. Its query is the driver's
        /// again: the core thread no longer holds it once it is handled.
        fn follow(host: *Self, d: *Driver) void {
            const ds = &host.drivers;
            ds.mutex.lockUncancelable(host.io);
            defer ds.mutex.unlock(host.io);
            Always.at(.driver_queued, d.queued);
            d.queued = false;
            if (d.call != 0 and !host.runtime.isInFlight(d.call)) d.ended = true;
            ds.changed.broadcast(host.io);
        }

        // ---- the core thread ----

        /// Whether the calling thread, or on an `Io` of tasks the calling task, is the host's
        /// core thread (`swapCoreThread`).
        fn onCoreThread(host: *const Self) bool {
            return core_thread_of == @as(*const anyopaque, host);
        }

        fn coreThread(host: *Self) void {
            core_thread_of = host;
            defer core_thread_of = null;
            // The number of the last message handled.
            var handled: u64 = 0;
            while (true) {
                const msg = host.mailbox.pop(host.io, host.jobs.count() != 0 or host.runs_turned_off != 0);
                const last = msg.body == .stop;
                _ = host.scratch.reset(.retain_capacity);
                // Handling a message that is part of a job or a query may free it.
                const owned = msg.arena != null;
                // The messages are handled in the order of their numbers, none left out; a query
                // and the stop have none, and own no memory.
                if (msg.takesNumber()) {
                    Always.at(.messages_handled_in_order, msg.number == handled + 1);
                    handled = msg.number;
                } else Always.at(.unnumbered_owns_nothing, msg.number == 0 and !owned);
                // Handling a message that is part of a job or a run frees it.
                const number = msg.number;
                host.handle(msg);
                if (number != 0) host.handledWithNone(number);
                if (owned) host.release(msg);
                if (last) return;
            }
        }

        fn handle(host: *Self, msg: *Message) void {
            const rt = host.runtime;
            switch (msg.body) {
                .stop => {
                    host.stopAllShellEffects();
                    return host.turnOffAll();
                },
                .start => host.emit(msg, rt.start()),
                .refuse => |r| host.emit(msg, r.to(rt)),
                .send => |s| host.emit(msg, rt.sendAny(s.window, s.action, s.payload, s.revision)),
                .edit => |e| host.emit(msg, rt.edit(e.window, e.fields, e.revision)),
                .notify => |n| host.emit(msg, rt.notify(n)),
                // A message about a call that ended or was replaced, or about a step the call has left
                // (`dropped`), is an ordinary race, and dropped.
                .progress => |p| {
                    if (comptime !has_operations) unreachable;
                    if (gone(rt, p.id)) return;
                    if (host.jobsStep(p.id, p.step)) return host.notTheShells(msg);
                    host.emit(msg, rt.progress(p.id, p.step, p.data));
                },
                .job_progress => |p| {
                    if (comptime !has_operations) unreachable;
                    if (gone(rt, p.id)) return;
                    host.emit(msg, rt.progress(p.id, p.step, p.data));
                },
                .resolve => |r| {
                    if (comptime !has_operations) unreachable;
                    if (rt.isLate(r.id)) return;
                    if (host.jobsStep(r.id, r.step)) return host.notTheShells(msg);
                    const event = rt.resolve(r.id, r.step, r.outcome);
                    // Its outcome is handled where the runtime no longer waits for it.
                    if (!waitsAt(rt, r.id, r.step)) {
                        _ = host.shell_effects.orderedRemove(.{ .id = r.id, .step = r.step });
                    }
                    host.emit(msg, event);
                },
                .cancel => |id| {
                    if (gone(rt, id)) return;
                    const event = rt.cancel(id);
                    // Its executor is told before the event, the others after it (`stopJobs`).
                    if (event == .shown) if (host.jobs.get(id)) |work| work.cancel();
                    host.emit(msg, event);
                },
                .start_task => |s| host.emit(msg, rt.startTask(s.window, s.task)),
                .post => |p| {
                    if (p.by_shell and host.runs.contains(p.run)) return host.notTheShells(msg);
                    host.emit(msg, rt.post(p.run, p.notification));
                },
                .post_task => |p| {
                    if (p.by_shell and host.runs.contains(p.run)) return host.notTheShells(msg);
                    host.emit(msg, rt.postTask(p.run, p.task));
                },
                .end_run => |e| {
                    if (host.runs.contains(e.run)) return host.notTheShells(msg);
                    host.emit(msg, rt.endRun(e.run, e.@"error"));
                },
                .run_done => |work| {
                    // A run is the host's from when it is turned on until its runner returned.
                    const held = work.host == host and host.runs.get(work.run.id) == work;
                    Always.at(.run_held_until_its_runner_returned, held);
                    _ = host.runs.swapRemove(work.run.id);
                    defer host.freeRunWork(work);
                    // A run the host turned off is off in the runtime already.
                    if (work.turned_off.load(.acquire)) {
                        host.runs_turned_off -= 1;
                    } else host.emit(msg, rt.endRun(work.run.id, work.ended));
                },
                .done => |work| {
                    if (comptime !has_effects) unreachable;
                    Always.at(.done_job_of_this_host, work.host == host and work.job.id != 0 and work.job.step != 0);
                    // The job is its call's until its outcome is handled (`newWork`). It leaves
                    // the jobs before the outcome is, which may ask for the call's next effect.
                    const kept = host.jobs.fetchSwapRemove(work.job.id);
                    Always.at(.done_job_was_held, kept != null and kept.?.value == work);
                    defer host.freeWork(work);
                    if (rt.awaits(work.job.id)) host.emit(msg, rt.resolve(work.job.id, work.job.step, work.outcome));
                },
                .slice => |q| {
                    defer q.done.set(host.io);
                    q.result = host.answer(q);
                },
                .follow => |d| host.follow(d),
            }
            host.stopJobs();
        }

        /// Is the effect of the call `id` to be told to stop, or to start told? Its call is
        /// cancelling, no longer in flight, replaced or ended by a failure, or stops, its window
        /// closing or the app quitting, or a quit waits. While the app decides to quit, no effect
        /// is told to stop but where its call is cancelling.
        fn toStop(rt: *const Rt, id: u64) bool {
            return rt.quitPhase() == .waiting or !rt.isInFlight(id) or rt.isStopping(id) or rt.isCancelling(id);
        }

        /// After a message and its event: tells each job to stop where `toStop` says, once.
        /// What stopping means is the executor's, which ends at once or goes on to its end.
        fn stopJobs(host: *Self) void {
            if (comptime !has_effects) return;
            for (host.jobs.values()) |work| {
                if (toStop(host.runtime, work.job.id)) work.cancel();
            }
        }

        /// Does a job of an executor run the step `step` of the call `id`? A shell's report of
        /// another step of it, one it has left or not reached, is the runtime's to judge.
        fn jobsStep(host: *const Self, id: u64, step: u32) bool {
            const work = host.jobs.get(id) orelse return false;
            return work.job.step == step;
        }

        /// Refuses a shell's message about a call whose effect an executor
        /// runs, or about a run a runner runs.
        fn notTheShells(host: *Self, msg: *const Message) void {
            const answers = msg.answers();
            host.deliver(.{ .rejected = .{
                .message = answers.message,
                .reason = .not_available,
                .detail = switch (answers.message) {
                    .post, .post_task, .end_run => "a runner of the core runs this run",
                    else => "an executor runs the effect of this call",
                },
            } }, answers);
        }

        /// Is the id that of a call that ended, or that a newer one replaced?
        /// Progress and cancelling for it are dropped.
        fn gone(rt: *const Rt, id: u64) bool {
            return rt.isLate(id) or (rt.awaits(id) and !rt.isInFlight(id));
        }

        /// Runs the effects the message asked for, turns the runs of the
        /// sources on and off as it left them, and pushes its event, which
        /// answers `msg`.
        fn emit(host: *Self, msg: *const Message, event: Event) void {
            for (host.runtime.takeStarted()) |request| host.dispatch(request);
            for (host.runtime.takeSources()) |switched| host.switchRun(switched);
            host.stopShellEffects();
            if (!dropped(event)) host.deliver(event, msg.answers());
        }

        /// Hands `event` to the shell's callback and to the drivers.
        fn deliver(host: *Self, event: Event, answers: Answers) void {
            if (host.options.onEvent) |onEvent| onEvent(host.options.ctx, event, answers);
            host.tellDrivers(event, answers);
        }

        /// Is `event` one the shell doesn't hear of? A message of a run that
        /// is off, and a result, a failure or progress of a step its call has
        /// left, are ordinary races, and a task that can't start now is not
        /// the shell's business.
        fn dropped(event: Event) bool {
            const rejected = switch (event) {
                .rejected => |r| r,
                else => return false,
            };
            if (rejected.reason == .run_off) return true;
            return switch (rejected.message) {
                .resolve, .progress => rejected.reason == .stale,
                .start_task, .post_task => switch (rejected.reason) {
                    .not_running, .busy, .not_available, .already_running => true,
                    else => false,
                },
                else => false,
            };
        }

        // ---- runs ----

        /// Passes a run the runtime turned on or off on: to the runner of
        /// its source, or to the shell.
        fn switchRun(host: *Self, switched: Rt.Switched) void {
            if (comptime source_count == 0) unreachable;
            const r = switch (switched) {
                inline else => |r| r,
            };
            const runner = host.runners[@backingInt(r.source)] orelse {
                if (host.options.onRun) |onRun| onRun(host.options.ctx, switched);
                return;
            };
            switch (switched) {
                .on => host.startRun(r, runner),
                .off => if (host.runs.get(r.id)) |work| {
                    if (work.turnOff()) host.runs_turned_off += 1;
                },
            }
        }

        /// At the host's stop: passes every run the runtime holds as on on as
        /// turned off, after the event of the last message. It answers no
        /// message and leads to no event. The runtime is not told: it holds
        /// the runs as on until it is destroyed.
        fn turnOffAll(host: *Self) void {
            if (comptime source_count == 0) return;
            for (host.runtime.runsOn(host.scratch.allocator())) |r| host.switchRun(.{ .off = r });
        }

        /// Runs `r` on a thread of its own, with a copy of its request.
        fn startRun(host: *Self, r: Rt.Run, runner: Runner) void {
            // The runtime turns a run on once, under an id of its own that is never 0.
            Always.at(.run_turned_on_once, r.id != 0 and !host.runs.contains(r.id));
            const work = must(host.gpa.create(RunWork));
            work.* = .{
                .run = .{
                    .id = r.id,
                    .source = r.source,
                    .request = undefined,
                    .arena = undefined,
                    .io = host.io,
                    .poster = .{ .ptr = host, .post = RunWork.reportPost },
                },
                .host = host,
                .runner = runner,
                .done = .{ .body = .{ .run_done = work } },
                .arena_state = .init(host.gpa),
            };
            work.run.arena = work.arena_state.allocator();
            work.run.request = typed.clone(work.run.arena, r.request);
            must(host.runs.put(host.gpa, r.id, work));
            host.group.concurrent(host.io, runSource, .{work}) catch {
                work.ended = .{ .name = .Internal, .cause = "no thread to run the source on" };
                _ = host.mailbox.push(host.io, &work.done);
            };
        }

        /// On the thread of a run.
        fn runSource(work: *RunWork) void {
            // Nothing ended the run before its runner ran.
            Always.at(.run_not_ended_before_its_runner, work.ended == null);
            work.ended = work.runner.vtable.run(work.runner.ptr, &work.run);
            // The core thread may free the run as soon as it is queued.
            _ = work.host.mailbox.push(work.run.io, &work.done);
        }

        fn freeRunWork(host: *Self, work: *RunWork) void {
            if (comptime source_count == 0) unreachable;
            work.arena_state.deinit();
            host.gpa.destroy(work);
        }

        fn answer(host: *Self, q: *const Query) ?Range {
            const rt = host.runtime;
            // The caller waits, so its arena is this thread's to use.
            const items = rt.slice(q.arena, q.window, q.list, q.offset, q.limit, q.revision) orelse return null;
            return .{ .items = items, .view = rt.openWithList(q.window, q.list).?.view };
        }

        // ---- effects ----

        /// Passes the effect a call asks for on: to its executor on a worker
        /// thread, or to the shell. One asked for in a call marked as
        /// cancelling, or by a call that stops, starts cancelled (`toStop`).
        fn dispatch(host: *Self, request: *const Request) void {
            if (comptime !has_effects) unreachable;
            const effect = request.waitsFor().?;
            // What the runtime hands out is a step of a call, numbered from 1, under the id of
            // the call, which is never 0.
            Always.at(.handed_out_a_step, request.call.id != 0 and request.step != 0);
            const executor = host.executors[@backingInt(effect)] orelse {
                const onEffect = host.options.onEffect orelse
                    return host.failLater(request, "no executor and no shell runs this effect");
                const key: StepOf = .{ .id = request.call.id, .step = request.step };
                // A step of a call is handed out once.
                Always.at(.shell_step_handed_out_once, !host.shell_effects.contains(key));
                must(host.shell_effects.put(host.gpa, key, false));
                onEffect(host.options.ctx, request);
                // Handed, then told at once, as an executor's job starts cancelled.
                if (toStop(host.runtime, key.id)) host.stopShellEffect(host.shell_effects.getIndex(key).?);
                return;
            };
            const work = host.newWork(request, executor);
            if (toStop(host.runtime, request.call.id)) work.job.cancelled.store(true, .release);
            host.group.concurrent(host.io, runWork, .{work}) catch {
                work.outcome = .{ .failure = .{ .name = .Internal, .cause = "no thread to run the executor on" } };
                _ = host.mailbox.push(host.io, &work.done);
            };
        }

        /// Tells the shell to stop the effect at `index` of `shell_effects`,
        /// unless it was told.
        fn stopShellEffect(host: *Self, index: usize) void {
            const told = &host.shell_effects.values()[index];
            if (told.*) return;
            told.* = true;
            const key = host.shell_effects.keys()[index];
            // It names a step of a call, as the shell was handed it.
            Always.at(.shell_effect_of_a_step, key.id != 0 and key.step != 0);
            if (host.options.onEffectStop) |onEffectStop| onEffectStop(host.options.ctx, key.id, key.step);
        }

        /// After a message, before its event: tells the shell to stop each effect of its own
        /// where `toStop` says, then forgets each one told that the runtime no longer waits for.
        fn stopShellEffects(host: *Self) void {
            if (comptime !has_effects) return;
            const rt = host.runtime;
            for (host.shell_effects.keys(), 0..) |key, index| {
                if (toStop(rt, key.id)) host.stopShellEffect(index);
            }
            var index: usize = 0;
            while (index < host.shell_effects.count()) {
                const key = host.shell_effects.keys()[index];
                if (host.shell_effects.values()[index] and !waitsAt(rt, key.id, key.step)) {
                    host.shell_effects.orderedRemoveAt(index);
                } else index += 1;
            }
        }

        /// At the host's stop: tells the shell to stop each effect of its
        /// own not told yet, after the event of the last message. It answers
        /// no message and leads to no event.
        fn stopAllShellEffects(host: *Self) void {
            for (0..host.shell_effects.count()) |index| host.stopShellEffect(index);
        }

        /// Does the runtime wait for the outcome of `step` of the call `id`?
        fn waitsAt(rt: *const Rt, id: u64, step: u32) bool {
            return rt.awaits(id) and rt.stepAt(id) == step;
        }

        /// Fails an effect once the current message is handled.
        fn failLater(host: *Self, request: *const Request, cause: []const u8) void {
            const work = host.newWork(request, null);
            // No executor runs it: its outcome is the host's.
            Always.at(.hosts_own_outcome_has_no_executor, work.executor == null);
            work.outcome = .{ .failure = .{ .name = .Internal, .cause = cause } };
            _ = host.mailbox.push(host.io, &work.done);
        }

        /// On a worker thread.
        fn runWork(work: *Work) void {
            work.outcome = work.executor.?.run(&work.job);
            // The core thread may free the work as soon as it is queued.
            _ = work.host.mailbox.push(work.job.io, &work.done);
        }

        /// The job copies the request of the effect and the subject of the
        /// call: the executor reads them on another thread, also once the
        /// runtime has asked for the next effect or freed a call that ended.
        fn newWork(host: *Self, request: *const Request, executor: ?Executor) *Work {
            if (comptime !has_effects) unreachable;
            const work = must(host.gpa.create(Work));
            work.* = .{
                .job = .{
                    .id = request.call.id,
                    .step = request.step,
                    .effect = request.waitsFor().?,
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
            work.job.payload = typed.clone(arena, request.effect.?);
            work.job.subject = typed.clone(arena, request.subject);
            // The job is of the step the call waits at, and its request the case of its effect.
            Always.at(.job_of_the_step_waited_at, work.job.id != 0 and work.job.step != 0);
            Always.at(.job_request_of_its_effect, std.meta.activeTag(work.job.payload) == work.job.effect);
            // A call has one job at a time: the runtime hands out a call's next step only with
            // the outcome of the one it waits at, which a shell can't report for a call of a
            // job, and ids are never handed out twice. So the job of a step is the call's from
            // here until its `done` is handled, and nothing replaces it in the jobs.
            const slot = must(host.jobs.getOrPut(host.gpa, work.job.id));
            Always.at(.job_held_once, !slot.found_existing);
            slot.value_ptr.* = work;
            return work;
        }

        fn freeWork(host: *Self, work: *Work) void {
            if (comptime !has_effects) unreachable;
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
