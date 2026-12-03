//! `Scheduled`: an `std.Io` for threading and the time, whose tasks all run on the thread that
//! made it, one at a time, in an order its seed gives.
//!
//! Each task is a fiber: it has a stack of its own, and the scheduler changes from one to the
//! next with `std.Io.fiber.contextSwitch`. It chooses the task that goes on wherever a task calls
//! the `Io`: as a task is started, awaited or cancelled, at a wait for a lock that is held, for a
//! condition or for an event (the futex functions, which `Io.Mutex`, `Io.Condition` and
//! `Io.Event` wait through), as one of those wakes a task, at a sleep, and as a task ends; and
//! where a caller gives it a turn (`turn`). It chooses among the tasks that can go on with a
//! generator of its seed, and nothing else decides an order: no thread is started and no task
//! waits at a real futex. A lock taken free and a signal no task waits for never reach the `Io`,
//! so code that would run on between them gives turns of its own.
//!
//! The time is the scheduler's. It starts at `Scheduled.start` and moves only when no task can
//! go on and one sleeps or waits with a timeout: then it is the time the earliest of them wakes
//! at. Every clock reads it.
//!
//! Where no task can go on and none sleeps, every task waits. `drain` returns it as an error to
//! the task of the thread that made the scheduler, which runs no task after that; `waits` says
//! what each task waits for, and `destroy` frees the tasks where they wait.
//!
//! Everything else of the `Io` is `std.Io.failing`'s: a file, a process, the network and
//! randomness fail on it.
//!
//! It runs on aarch64 and x86_64 (`Scheduled.supported`). Elsewhere `create` does not compile: a
//! test asks `supported` first and is skipped.
//!
//! Two tasks never run at once on it, so it finds no data race. Under the thread sanitizer each
//! task is a fiber of the sanitizer's, which it is told of at each change of task
//! (`sanitizer.zig`): what one task did happens before what the next does, and a race the
//! sanitizer reports is one with another thread. Nothing of it is safe to call from another
//! thread.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const Io = std.Io;
const fiber = Io.fiber;
const guard = @import("guard.zig");
const Always = @import("assertions.zig").Always;
const host = @import("host.zig");
const sanitizer = @import("sanitizer.zig");

pub const Scheduled = struct {
    gpa: Allocator,
    prng: std.Random.DefaultPrng,
    /// The size of a task's stack, whole pages, without the page that guards it.
    stack_size: usize,
    /// The size of the page that guards the end of each stack, which comes first in its block.
    guard_size: usize,
    /// The pages that guard the stacks may not be read or written: the platform protects
    /// memory. Where it does not, the word at a stack's end is all that is looked at.
    guarded: ?bool = null,
    /// The task of the thread that made it: it has the thread's own stack.
    main: Task,
    current: *Task,
    /// Every other task that was started and not let go of, in the order they were started. A
    /// task of a group is let go of as it ends, any other as it is awaited.
    tasks: std.ArrayList(*Task) = .empty,
    /// The tasks that ended and whose stacks are not kept in `spare` yet: a task ends on its own
    /// stack, and the next one to run keeps it.
    ended: ?*Task = null,
    /// The stacks of tasks that ended, which the next tasks started take before a new one is
    /// allocated: a stack is mapped and unmapped by an allocator of pages, and its pages fault
    /// in as a task first writes them. They are freed with the scheduler.
    spare: std.ArrayList([]u8) = .empty,
    /// The time, in nanoseconds since the epoch.
    now: i96 = start,
    /// How many tasks were started.
    started: u32 = 0,
    /// How many times it changed from one task to another.
    switches: u64 = 0,
    /// A hash of the tasks it changed to, in order: two schedulers that took the same course
    /// have the same.
    course: u64 = 0,
    /// Every task waits: no task runs any more.
    stuck: bool = false,

    /// Has this target fibers the scheduler can run on?
    pub const supported = fiber.supported and switch (builtin.cpu.arch) {
        .aarch64, .x86_64 => true,
        else => false,
    };

    /// The time a scheduler starts at: 2026-01-01T00:00:00Z, in nanoseconds since the epoch.
    pub const start: i96 = 1_767_225_600 * std.time.ns_per_s;

    pub const Options = struct {
        /// The size of the stack of each task, in bytes, rounded up to whole pages. Below its
        /// end is a page that may not be read or written, where the platform protects memory:
        /// a task that needs more than its stack faults there, and the process ends. The
        /// scheduler also looks at the word at the stack's end at each change of task, and
        /// panics where it was written.
        stack_size: usize = default_stack_size,
    };

    /// As much as `std.Thread` gives a thread, 16 MiB. A stack goes to the next task started as
    /// its task ends, and a page of it that no task wrote costs no memory with an allocator that
    /// maps pages.
    pub const default_stack_size = std.Thread.SpawnConfig.default_stack_size;

    pub const Error = error{
        /// No task can go on, none sleeps, and some have not ended.
        EveryTaskWaits,
    };

    /// What the word at the end of a stack holds.
    const canary: u64 = 0x5ca1ab1e_0ddba11;

    const Task = struct {
        /// 0 for the task of the thread, then 1, 2 and so on in the order they were started.
        id: u32,
        scheduled: *Scheduled,
        kind: Kind,
        context: fiber.Context = undefined,
        state: State = .ready,
        /// The time a wait or a sleep ends by itself.
        wake_at: ?i96 = null,
        cancel_requested: bool = false,
        /// It took a cancel in an await, and passed it on to the task or the group it awaits.
        cancel_passed: bool = false,
        protection: Io.CancelProtection = .unblocked,
        /// The block of its stack, the page that guards it first: null for the task of the
        /// thread, and once the task ended and its stack is kept in `spare`.
        stack: ?[]u8 = null,
        /// The copy of what the task was started with and, for a future, room for its result.
        closure: []u8 = &.{},
        closure_alignment: Alignment = .@"1",
        /// The next of `Scheduled.ended`.
        next_ended: ?*Task = null,
        /// The host whose core thread the task is, which the host reads from a variable of the
        /// thread: it is the task's while it runs (`host.swapCoreThread`).
        core_thread: ?*const anyopaque = null,
        /// Its fiber of the thread sanitizer's: the thread's own for the task of the thread, one
        /// of its own for any other, destroyed as the task is freed (`sanitizer.zig`).
        sanitized: sanitizer.Fiber,
    };

    const State = union(enum) {
        ready,
        futex: struct { ptr: *const u32, cancelable: bool },
        sleeping,
        /// A cancel of a task that waits where `cancelable` reaches what it waits for: the task
        /// awaited, or each task of the group. One that cancels them itself waits where it is not.
        awaiting: struct { task: *Task, cancelable: bool },
        group: struct { group: *Io.Group, cancelable: bool },
        /// The task of the thread lets the others run until all of them ended (`drain`).
        draining,
        done,
    };

    const Kind = union(enum) {
        main,
        future: struct {
            start: *const fn (context: *const anyopaque, result: *anyopaque) void,
            /// Where the result is in `Task.closure`.
            result_at: usize,
        },
        member: struct {
            start: *const fn (context: *const anyopaque) void,
            group: *Io.Group,
        },
    };

    /// A scheduler whose order is that of `seed`. It is freed with `destroy`.
    pub fn create(gpa: Allocator, seed: u64, options: Options) Allocator.Error!*Scheduled {
        if (!supported) @compileError("uim.sim.Scheduled has no fibers on this target: ask Scheduled.supported first");
        Always.at(.stack_of_a_page_at_least, options.stack_size >= 4096);
        const s = try gpa.create(Scheduled);
        const page = guard.size();
        s.* = .{
            .gpa = gpa,
            .prng = .init(seed),
            .stack_size = std.mem.alignForward(usize, options.stack_size, page),
            .guard_size = page,
            .main = .{ .id = 0, .scheduled = s, .kind = .main, .sanitized = sanitizer.current() },
            .current = undefined,
        };
        s.current = &s.main;
        return s;
    }

    /// Frees the scheduler and the tasks that are left, each where it waits: none of them runs
    /// on. From the task of the thread that made it.
    pub fn destroy(s: *Scheduled) void {
        Always.at(.destroyed_from_the_main_task, s.current == &s.main);
        s.reap();
        for (s.tasks.items) |task| s.free(task);
        s.tasks.deinit(s.gpa);
        for (s.spare.items) |stack| s.freeStack(stack);
        s.spare.deinit(s.gpa);
        s.gpa.destroy(s);
    }

    /// The `Io`. It is valid until `destroy`.
    pub fn io(s: *Scheduled) Io {
        return .{ .userdata = s, .vtable = &vtable };
    }

    /// A turn of the scheduler's, for a caller that is not the `Io`: the task that calls it goes
    /// on now or after others, as the seed has it.
    pub fn turn(s: *Scheduled) void {
        s.yield();
    }

    /// From the task of the thread that made it: lets the other tasks run until all of them
    /// ended. `error.EveryTaskWaits` where none of them can go on, none sleeps and some have
    /// not ended: no task runs after that, and what is left is to ask `waits` and to `destroy`.
    /// While a task sleeps again and again, it does not return.
    pub fn drain(s: *Scheduled) Error!void {
        Always.at(.drained_from_the_main_task, s.current == &s.main);
        if (!s.stuck) {
            s.main.state = .draining;
            s.yield();
        }
        if (s.stuck) return error.EveryTaskWaits;
    }

    /// What each task that has not ended waits for, as one line: "every task waits: …". A task
    /// is named by its number, 0 for the task of the thread and then in the order they were
    /// started, and a futex, which is a lock, a condition or an event, by a number of its own, so
    /// that two tasks at the same one show.
    pub fn waits(s: *const Scheduled) Waits {
        return .{ .scheduled = s };
    }

    pub const Waits = struct {
        scheduled: *const Scheduled,

        pub fn format(w: Waits, writer: *Io.Writer) Io.Writer.Error!void {
            const s = w.scheduled;
            try writer.writeAll("every task waits:");
            var first = true;
            for (0..s.count()) |i| {
                const task = s.at(i);
                if (task.state == .done) continue;
                try writer.writeAll(if (first) " " else "; ");
                first = false;
                try writer.print("task {d}", .{task.id});
                switch (task.state) {
                    .ready => try writer.writeAll(" can go on"),
                    .futex => try writer.print(" at futex {d}", .{s.futexNumber(i)}),
                    .sleeping => try writer.writeAll(" sleeps"),
                    .awaiting => |a| try writer.print(" for task {d}", .{a.task.id}),
                    .group => try writer.writeAll(" for the tasks of its group"),
                    .draining => try writer.writeAll(" for every other task"),
                    .done => unreachable,
                }
            }
        }
    };

    /// The number of the futex the task at `index` waits at: 1 for the first futex a task waits
    /// at, in the order of the tasks, 2 for the next other one.
    fn futexNumber(s: *const Scheduled, index: usize) usize {
        const ptr = s.at(index).state.futex.ptr;
        var number: usize = 1;
        for (0..index) |i| {
            const earlier = s.at(i);
            if (earlier.state != .futex) continue;
            if (earlier.state.futex.ptr == ptr) return s.futexNumber(i);
            // Counted once, where it shows first.
            const shown_before = for (0..i) |j| {
                const before = s.at(j);
                if (before.state == .futex and before.state.futex.ptr == earlier.state.futex.ptr) break true;
            } else false;
            if (!shown_before) number += 1;
        }
        return number;
    }

    const vtable: Io.VTable = table: {
        var v = Io.failing.vtable.*;
        v.async = async;
        v.concurrent = concurrent;
        v.await = await;
        v.cancel = cancel;
        v.groupAsync = groupAsync;
        v.groupConcurrent = groupConcurrent;
        v.groupAwait = groupAwait;
        v.groupCancel = groupCancel;
        v.recancel = recancel;
        v.swapCancelProtection = swapCancelProtection;
        v.checkCancel = checkCancel;
        v.futexWait = futexWait;
        v.futexWaitUncancelable = futexWaitUncancelable;
        v.futexWake = futexWake;
        v.now = nowOf;
        v.sleep = sleep;
        break :table v;
    };

    fn of(userdata: ?*anyopaque) *Scheduled {
        return @ptrCast(@alignCast(userdata.?));
    }

    /// How many tasks there are, the task of the thread among them.
    fn count(s: *const Scheduled) usize {
        return s.tasks.items.len + 1;
    }

    /// The task of the thread at 0, then the others in the order they were started.
    fn at(s: *const Scheduled, index: usize) *Task {
        return if (index == 0) @constCast(&s.main) else s.tasks.items[index - 1];
    }

    // ---- the fibers ----

    /// A task that runs `kind` on a stack of its own, with a copy of `context` at the start of
    /// a closure of `closure_len` bytes. It can go on, and is not chosen yet.
    fn spawn(
        s: *Scheduled,
        kind: Kind,
        context: []const u8,
        closure_len: usize,
        closure_alignment: Alignment,
    ) Allocator.Error!*Task {
        try s.tasks.ensureUnusedCapacity(s.gpa, 1);
        // Room to keep its stack once it ended, so that `reap` allocates nothing: there are never
        // more stacks than tasks were held at once.
        try s.spare.ensureTotalCapacity(s.gpa, s.tasks.items.len + 1);
        const task = try s.gpa.create(Task);
        errdefer s.gpa.destroy(task);
        // A task started with nothing has a closure of a byte: an allocator hands out no block of none.
        const closure_size = @max(closure_len, 1);
        const closure = s.gpa.rawAlloc(closure_size, closure_alignment, @returnAddress()) orelse
            return error.OutOfMemory;
        errdefer s.gpa.rawFree(closure[0..closure_size], closure_alignment, @returnAddress());
        @memcpy(closure[0..context.len], context);
        // Not through `alloc`, which fills what it hands out in a safe build: a stack is large,
        // and a task writes a small part of it. A stack kept in `spare` keeps its guard.
        const stack = if (s.spare.pop()) |kept| kept.ptr else made: {
            const block = s.gpa.rawAlloc(s.blockSize(), s.blockAlignment(), @returnAddress()) orelse
                return error.OutOfMemory;
            const protected = guard.protect(block[0..s.guard_size]);
            if (s.guarded == null) s.guarded = protected;
            // A platform protects every page or none.
            Always.at(.every_stack_guarded_or_none, s.guarded == protected);
            break :made block;
        };
        errdefer comptime unreachable;
        @as(*align(1) u64, @ptrCast(stack + s.guard_size)).* = canary;
        const slot: **Task = @ptrFromInt(@intFromPtr(stack) + s.blockSize() - 16);
        slot.* = task;
        // The address a fiber's first function would return to is 0, where a walk of its stack
        // ends: an allocator that checks for leaks walks it at every allocation.
        const returns_to: *usize = @ptrFromInt(@intFromPtr(slot) - 8);
        returns_to.* = 0;
        s.started += 1;
        task.* = .{
            .id = s.started,
            .scheduled = s,
            .kind = kind,
            .sanitized = sanitizer.create(),
            .stack = stack[0..s.blockSize()],
            .closure = closure[0..closure_size],
            .closure_alignment = closure_alignment,
            .context = switch (builtin.cpu.arch) {
                .aarch64 => .{ .sp = @intFromPtr(slot), .fp = 0, .pc = @intFromPtr(&entry) },
                .x86_64 => .{ .rsp = @intFromPtr(slot) - 8, .rbp = 0, .rip = @intFromPtr(&entry) },
                else => unreachable,
            },
        };
        s.tasks.appendAssumeCapacity(task);
        return task;
    }

    /// Where a fiber begins. On aarch64 the stack pointer is at the slot that holds its task; on
    /// x86_64 it is a word below, at the address the function returns to, as after a call.
    fn entry() callconv(.naked) void {
        switch (builtin.cpu.arch) {
            .aarch64 => asm volatile (
                \\ mov x0, sp
                \\ mov x30, #0
                \\ b %[run]
                :
                : [run] "X" (&run),
            ),
            .x86_64 => asm volatile (
                \\ leaq 8(%%rsp), %%rdi
                \\ jmp %[run:P]
                :
                : [run] "X" (&run),
            ),
            else => unreachable,
        }
    }

    fn run(slot: *const *Task) callconv(.withStackAlign(.c, 16)) noreturn {
        const task = slot.*;
        const s = task.scheduled;
        s.reap();
        switch (task.kind) {
            .main => unreachable,
            .future => |f| f.start(task.closure.ptr, task.closure.ptr + f.result_at),
            .member => |m| {
                m.start(task.closure.ptr);
                m.group.state -= 1;
            },
        }
        task.state = .done;
        task.next_ended = s.ended;
        s.ended = task;
        s.yield();
        unreachable; // a task that ended is not chosen again
    }

    /// Keeps the stack of each task that ended, and frees a task of a group. Never called on
    /// the stack of one of them.
    fn reap(s: *Scheduled) void {
        while (s.ended) |task| {
            s.ended = task.next_ended;
            task.next_ended = null;
            s.keepStack(task);
            if (task.kind == .member) s.letGo(task);
        }
    }

    fn keepStack(s: *Scheduled, task: *Task) void {
        const stack = task.stack orelse return;
        checkStack(task);
        s.spare.appendAssumeCapacity(stack);
        task.stack = null;
    }

    fn checkStack(task: *const Task) void {
        const stack = task.stack orelse return;
        const s = task.scheduled;
        if (@as(*align(1) const u64, @ptrCast(stack.ptr + s.guard_size)).* != canary)
            std.debug.panic("task {d} wrote past its stack of {d} bytes", .{ task.id, s.stack_size });
    }

    /// A stack's block: the page that guards it, then the stack.
    fn blockSize(s: *const Scheduled) usize {
        return s.guard_size + s.stack_size;
    }

    fn blockAlignment(s: *const Scheduled) Alignment {
        return .fromByteUnits(s.guard_size);
    }

    fn freeStack(s: *Scheduled, stack: []u8) void {
        if (s.guarded == true) guard.release(stack[0..s.guard_size]);
        s.gpa.rawFree(stack, s.blockAlignment(), @returnAddress());
    }

    /// Frees `task`, which is one of `tasks`.
    fn letGo(s: *Scheduled, task: *Task) void {
        const index = std.mem.indexOfScalar(*Task, s.tasks.items, task).?;
        _ = s.tasks.orderedRemove(index);
        s.free(task);
    }

    fn free(s: *Scheduled, task: *Task) void {
        sanitizer.destroy(task.sanitized);
        if (task.stack) |stack| s.freeStack(stack);
        s.gpa.rawFree(task.closure, task.closure_alignment, @returnAddress());
        s.gpa.destroy(task);
    }

    // ---- the scheduler ----

    /// Chooses the task that goes on, and changes to it.
    fn yield(s: *Scheduled) void {
        const next = s.pick();
        const prev = s.current;
        if (next == prev) return;
        checkStack(prev);
        s.switches += 1;
        s.course = std.hash.Wyhash.hash(s.course, std.mem.asBytes(&next.id));
        s.current = next;
        prev.core_thread = host.swapCoreThread(next.core_thread);
        sanitizer.switchTo(next.sanitized);
        _ = fiber.contextSwitch(&.{ .old = &prev.context, .new = &next.context });
        s.reap();
    }

    fn canGoOn(s: *const Scheduled, task: *const Task) bool {
        return switch (task.state) {
            .ready => true,
            .awaiting => |a| a.task.state == .done,
            .group => |g| g.group.state == 0,
            .draining => for (s.tasks.items) |other| {
                if (other.state != .done) break false;
            } else true,
            .futex, .sleeping, .done => false,
        };
    }

    fn pick(s: *Scheduled) *Task {
        if (s.stuck) return &s.main;
        while (true) {
            var able: usize = 0;
            var earliest: ?i96 = null;
            for (0..s.count()) |i| {
                const task = s.at(i);
                if (task.wake_at) |time| {
                    if (time <= s.now) {
                        task.wake_at = null;
                        task.state = .ready;
                    } else if (earliest == null or time < earliest.?) earliest = time;
                }
                able += @intFromBool(s.canGoOn(task));
            }
            if (able != 0) {
                var skip = s.prng.random().uintLessThan(usize, able);
                for (0..s.count()) |i| {
                    const task = s.at(i);
                    if (!s.canGoOn(task)) continue;
                    if (skip == 0) {
                        task.state = .ready;
                        return task;
                    }
                    skip -= 1;
                }
                unreachable;
            }
            if (earliest) |time| {
                s.now = time;
                continue;
            }
            // Every task waits. The task of the thread hears of it where it lets the others run;
            // where it waits in the `Io` itself, no task is left to return to.
            if (s.main.state != .draining) std.debug.panic("{f}", .{s.waits()});
            s.stuck = true;
            return &s.main;
        }
    }

    /// The current task was asked to stop, and takes it: its wait ends with `Canceled`.
    fn takeCancel(s: *Scheduled) bool {
        const task = s.current;
        if (!task.cancel_requested or task.protection != .unblocked) return false;
        task.cancel_requested = false;
        return true;
    }

    /// Asks `task` to stop. Where it waits at a point that takes a cancel, it takes it: a wait at
    /// a futex or a sleep ends, and an await passes it on to what it awaits, once, as
    /// `Io.Future.await` and `Io.Group.await` have it (`waitFor`, `waitForGroup`).
    fn requestCancel(task: *Task) void {
        if (task.state == .done) return;
        task.cancel_requested = true;
        if (task.protection != .unblocked or task.cancel_passed) return;
        switch (task.state) {
            .futex => |f| if (f.cancelable) wake(task),
            .sleeping => wake(task),
            // A task that ended takes no cancel: it stays with the one that awaits it.
            .awaiting => |a| if (a.cancelable and a.task.state != .done) {
                task.cancel_passed = true;
                requestCancel(a.task);
            },
            .group => |g| if (g.cancelable) {
                task.cancel_passed = true;
                task.scheduled.cancelGroup(g.group);
            },
            .ready, .draining, .done => {},
        }
    }

    fn wake(task: *Task) void {
        task.state = .ready;
        task.wake_at = null;
    }

    fn cancelGroup(s: *Scheduled, group: *Io.Group) void {
        for (s.tasks.items) |task| switch (task.kind) {
            .member => |m| if (m.group == group) requestCancel(task),
            else => {},
        };
    }

    /// The current task waits for `task` to end. Where `cancelable`, a cancel it took in the
    /// wait went on to `task`, and stays its own after where `task` ended without taking it.
    fn waitFor(s: *Scheduled, task: *Task, cancelable: bool) void {
        if (task.state == .done) return;
        const current = s.current;
        current.state = .{ .awaiting = .{ .task = task, .cancelable = cancelable } };
        // One asked to stop before the await takes it as the wait begins.
        if (cancelable and current.cancel_requested) requestCancel(current);
        s.yield();
        if (!current.cancel_passed) return;
        current.cancel_passed = false;
        current.cancel_requested = task.cancel_requested;
    }

    /// The current task waits for the tasks of `group` to end. Where `cancelable`, a cancel it
    /// took in the wait went on to each of them, and the wait ends with `error.Canceled`.
    fn waitForGroup(s: *Scheduled, group: *Io.Group, cancelable: bool) Io.Cancelable!void {
        if (group.state != 0) {
            const current = s.current;
            current.state = .{ .group = .{ .group = group, .cancelable = cancelable } };
            if (cancelable and current.cancel_requested) requestCancel(current);
            s.yield();
            if (current.cancel_passed) {
                current.cancel_passed = false;
                current.cancel_requested = false;
                group.token.store(null, .release);
                return error.Canceled;
            }
        }
        group.token.store(null, .release);
    }

    fn deadline(s: *const Scheduled, timeout: Io.Timeout) ?i96 {
        return switch (timeout) {
            .none => null,
            .duration => |d| s.now + d.raw.nanoseconds,
            .deadline => |t| t.raw.nanoseconds,
        };
    }

    // ---- the functions of the `Io` ----

    fn async(
        userdata: ?*anyopaque,
        result: []u8,
        result_alignment: Alignment,
        context: []const u8,
        context_alignment: Alignment,
        begin: *const fn (context: *const anyopaque, result: *anyopaque) void,
    ) ?*Io.AnyFuture {
        return concurrent(userdata, result.len, result_alignment, context, context_alignment, begin) catch {
            begin(context.ptr, result.ptr);
            return null;
        };
    }

    fn concurrent(
        userdata: ?*anyopaque,
        result_len: usize,
        result_alignment: Alignment,
        context: []const u8,
        context_alignment: Alignment,
        begin: *const fn (context: *const anyopaque, result: *anyopaque) void,
    ) Io.ConcurrentError!*Io.AnyFuture {
        const s = of(userdata);
        const result_at = result_alignment.forward(context.len);
        const task = s.spawn(
            .{ .future = .{ .start = begin, .result_at = result_at } },
            context,
            result_at + result_len,
            context_alignment.max(result_alignment),
        ) catch return error.ConcurrencyUnavailable;
        s.yield();
        return @ptrCast(task);
    }

    fn await(userdata: ?*anyopaque, any_future: *Io.AnyFuture, result: []u8, _: Alignment) void {
        const s = of(userdata);
        const task: *Task = @ptrCast(@alignCast(any_future));
        s.waitFor(task, true);
        s.handBack(task, result);
    }

    fn cancel(userdata: ?*anyopaque, any_future: *Io.AnyFuture, result: []u8, _: Alignment) void {
        const s = of(userdata);
        const task: *Task = @ptrCast(@alignCast(any_future));
        requestCancel(task);
        s.waitFor(task, false);
        s.handBack(task, result);
    }

    /// Copies the result of `task`, which ended, and frees it.
    fn handBack(s: *Scheduled, task: *Task, result: []u8) void {
        @memcpy(result, task.closure[task.kind.future.result_at..][0..result.len]);
        s.letGo(task);
    }

    fn groupAsync(
        userdata: ?*anyopaque,
        group: *Io.Group,
        context: []const u8,
        context_alignment: Alignment,
        begin: *const fn (context: *const anyopaque) void,
    ) void {
        groupConcurrent(userdata, group, context, context_alignment, begin) catch begin(context.ptr);
    }

    fn groupConcurrent(
        userdata: ?*anyopaque,
        group: *Io.Group,
        context: []const u8,
        context_alignment: Alignment,
        begin: *const fn (context: *const anyopaque) void,
    ) Io.ConcurrentError!void {
        const s = of(userdata);
        _ = s.spawn(.{ .member = .{ .start = begin, .group = group } }, context, context.len, context_alignment) catch
            return error.ConcurrencyUnavailable;
        // `Group.state` is how many of its tasks have not ended.
        group.state += 1;
        group.token.store(s, .release);
        s.yield();
    }

    fn groupAwait(userdata: ?*anyopaque, group: *Io.Group, _: *anyopaque) Io.Cancelable!void {
        return of(userdata).waitForGroup(group, true);
    }

    fn groupCancel(userdata: ?*anyopaque, group: *Io.Group, _: *anyopaque) void {
        const s = of(userdata);
        s.cancelGroup(group);
        s.waitForGroup(group, false) catch unreachable;
    }

    fn recancel(userdata: ?*anyopaque) void {
        of(userdata).current.cancel_requested = true;
    }

    fn swapCancelProtection(userdata: ?*anyopaque, new: Io.CancelProtection) Io.CancelProtection {
        const task = of(userdata).current;
        defer task.protection = new;
        return task.protection;
    }

    fn checkCancel(userdata: ?*anyopaque) Io.Cancelable!void {
        if (of(userdata).takeCancel()) return error.Canceled;
    }

    fn futexWait(userdata: ?*anyopaque, ptr: *const u32, expected: u32, timeout: Io.Timeout) Io.Cancelable!void {
        const s = of(userdata);
        if (s.takeCancel()) return error.Canceled;
        if (@atomicLoad(u32, ptr, .seq_cst) != expected) return;
        s.current.state = .{ .futex = .{ .ptr = ptr, .cancelable = true } };
        s.current.wake_at = s.deadline(timeout);
        s.yield();
        if (s.takeCancel()) return error.Canceled;
    }

    fn futexWaitUncancelable(userdata: ?*anyopaque, ptr: *const u32, expected: u32) void {
        const s = of(userdata);
        if (@atomicLoad(u32, ptr, .seq_cst) != expected) return;
        s.current.state = .{ .futex = .{ .ptr = ptr, .cancelable = false } };
        s.yield();
    }

    fn waitsAt(task: *const Task, ptr: *const u32) bool {
        return task.state == .futex and task.state.futex.ptr == ptr;
    }

    fn futexWake(userdata: ?*anyopaque, ptr: *const u32, max_waiters: u32) void {
        const s = of(userdata);
        var waiting: usize = 0;
        for (0..s.count()) |i| waiting += @intFromBool(waitsAt(s.at(i), ptr));
        var left = max_waiters;
        while (waiting != 0 and left != 0) : ({
            waiting -= 1;
            left -= 1;
        }) {
            var skip = s.prng.random().uintLessThan(usize, waiting);
            for (0..s.count()) |i| {
                const task = s.at(i);
                if (!waitsAt(task, ptr)) continue;
                if (skip == 0) {
                    task.state = .ready;
                    task.wake_at = null;
                    break;
                }
                skip -= 1;
            }
        }
        s.yield();
    }

    fn nowOf(userdata: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        return .{ .nanoseconds = of(userdata).now };
    }

    fn sleep(userdata: ?*anyopaque, timeout: Io.Timeout) Io.Cancelable!void {
        const s = of(userdata);
        if (s.takeCancel()) return error.Canceled;
        s.current.state = .sleeping;
        s.current.wake_at = s.deadline(timeout);
        s.yield();
        if (s.takeCancel()) return error.Canceled;
    }
};
