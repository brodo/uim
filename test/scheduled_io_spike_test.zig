//! A spike for the proposal "a session through the host runs on a scheduler the simulator
//! controls" (docs/adr/proposed/ of the project that proposes it): `Scheduled`, an `std.Io` that
//! runs every task as a fiber on the thread of the test and chooses the next one by a seed,
//! wherever a task calls it. It tries what the proposal relies on:
//!
//! - a fiber started and left with `std.Io.fiber.contextSwitch` runs a task to its end, under the
//!   allocator that checks for leaks;
//! - `Io.Mutex`, `Io.Condition` and `Io.Event` wait only through the futex functions of the
//!   `Io`, so the scheduler sees every wait;
//! - one seed gives the same order twice, and two seeds give two orders;
//! - tasks that wait for each other end as "every task waits", not as a test that hangs;
//! - the time is the scheduler's: an hour of sleep takes no time;
//! - a host created on it runs sessions of the simulator to their quit, each seed the same
//!   course twice, and a fault that shows only in some orders is found.
//!
//! What it found: a lock taken free and a signal no task waits for never reach the `Io`, so the
//! core thread, which waits for nothing while its mailbox holds a message, is given a turn of
//! the scheduler's at every event (`session`); and the address a fiber's first function returns
//! to is 0, or a walk of its stack, which the allocator that checks for leaks makes, reads past
//! its end (`spawn`). It runs on aarch64 and is not tried on x86_64.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const Io = std.Io;
const fiber = Io.fiber;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;
const hosted = @import("hosted_test.zig");

/// An `Io` for threading and the time alone: one task runs at a time, each a fiber, and the
/// next is chosen by the seed where a task starts another, waits, wakes another, sleeps or ends.
const Scheduled = struct {
    gpa: Allocator,
    prng: std.Random.DefaultPrng,
    /// The task of the thread that made it: it has the thread's own stack.
    main: Task,
    current: *Task,
    /// Every other task that has not been let go of, in the order they were started.
    tasks: std.ArrayList(*Task) = .empty,
    /// The stack of each task that has not ended: the slot at its top holds the task.
    stacks: std.AutoHashMapUnmanaged(*Task, []align(16) u8) = .empty,
    /// What a task that ended leaves for the next one to free: it ran on its stack to the end.
    dead_stacks: std.ArrayList([]align(16) u8) = .empty,
    dead_tasks: std.ArrayList(*Task) = .empty,
    next_id: u32 = 1,
    /// The time, in nanoseconds: it moves only when no task can go on and one waits for a time.
    now: i96 = start,
    /// The id of each task the scheduler changed to, in order.
    trace: std.ArrayList(u32) = .empty,

    /// 2026-01-01T00:00:00Z.
    const start: i96 = 1_767_225_600 * std.time.ns_per_s;
    const stack_size = 1024 * 1024;

    const Task = struct {
        id: u32,
        sched: *Scheduled,
        context: fiber.Context = undefined,
        state: State = .ready,
        /// The time a wait or a sleep ends by itself.
        wake_at: ?i96 = null,
        cancel_requested: bool = false,
        protection: Io.CancelProtection = .unblocked,
        kind: Kind,
    };

    const State = union(enum) {
        ready,
        futex: struct { ptr: *const u32, cancelable: bool },
        sleeping,
        awaiting: *Task,
        group: *Io.Group,
        /// The main task lets the others run until none can go on (`drain`).
        draining,
        done,
    };

    const Kind = union(enum) {
        main,
        future: struct {
            start: *const fn (context: *const anyopaque, result: *anyopaque) void,
            context: []align(16) u8,
            result: []align(16) u8,
        },
        member: struct {
            start: *const fn (context: *const anyopaque) void,
            context: []align(16) u8,
            group: *Io.Group,
        },
    };

    fn create(a: Allocator, seed: u64) !*Scheduled {
        const s = try a.create(Scheduled);
        s.* = .{ .gpa = a, .prng = .init(seed), .main = .{ .id = 0, .sched = s, .kind = .main }, .current = undefined };
        s.current = &s.main;
        return s;
    }

    /// Frees what is left, the tasks given up where they wait among it.
    fn destroy(s: *Scheduled) void {
        s.reap();
        for (s.tasks.items) |task| {
            switch (task.kind) {
                .main => unreachable,
                .future => |f| {
                    s.gpa.free(f.context);
                    s.gpa.free(f.result);
                },
                .member => |m| if (task.state != .done) s.gpa.free(m.context),
            }
            if (task.state != .done) s.gpa.free(s.stackOf(task));
            s.gpa.destroy(task);
        }
        s.tasks.deinit(s.gpa);
        s.stacks.deinit(s.gpa);
        s.dead_stacks.deinit(s.gpa);
        s.dead_tasks.deinit(s.gpa);
        s.trace.deinit(s.gpa);
        s.gpa.destroy(s);
    }

    fn io(s: *Scheduled) Io {
        return .{ .userdata = s, .vtable = &vtable };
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

    // ---- the fibers ----

    fn stackOf(s: *Scheduled, task: *Task) []align(16) u8 {
        return s.stacks.fetchRemove(task).?.value;
    }

    fn spawn(s: *Scheduled, kind: Kind) !*Task {
        const task = try s.gpa.create(Task);
        errdefer s.gpa.destroy(task);
        const stack = try s.gpa.alignedAlloc(u8, .@"16", stack_size);
        errdefer s.gpa.free(stack);
        try s.stacks.put(s.gpa, task, stack);
        errdefer _ = s.stacks.remove(task);
        try s.tasks.append(s.gpa, task);
        const slot: **Task = @ptrFromInt(@intFromPtr(stack.ptr) + stack.len - 16);
        slot.* = task;
        // The address a fiber's first function would return to is 0, where a walk of its stack
        // ends: the allocator that checks for leaks walks it at every allocation.
        const returns_to: *usize = @ptrFromInt(@intFromPtr(slot) - 8);
        returns_to.* = 0;
        task.* = .{
            .id = s.next_id,
            .sched = s,
            .kind = kind,
            .context = switch (builtin.cpu.arch) {
                .aarch64 => .{ .sp = @intFromPtr(slot), .fp = 0, .pc = @intFromPtr(&entry) },
                .x86_64 => .{ .rsp = @intFromPtr(slot) - 8, .rbp = 0, .rip = @intFromPtr(&entry) },
                else => |arch| @compileError("no fiber on " ++ @tagName(arch)),
            },
        };
        s.next_id += 1;
        return task;
    }

    /// Where a fiber begins: the stack pointer is at the slot that holds its task.
    fn entry() callconv(.naked) void {
        switch (builtin.cpu.arch) {
            .aarch64 => asm volatile (
                \\ mov x0, sp
                \\ mov x30, #0
                \\ b %[call]
                :
                : [call] "X" (&call),
            ),
            .x86_64 => asm volatile (
                \\ leaq 8(%%rsp), %%rdi
                \\ jmp %[call:P]
                :
                : [call] "X" (&call),
            ),
            else => |arch| @compileError("no fiber on " ++ @tagName(arch)),
        }
    }

    fn call(slot: *const *Task) callconv(.withStackAlign(.c, 16)) noreturn {
        const task = slot.*;
        const s = task.sched;
        s.reap();
        switch (task.kind) {
            .main => unreachable,
            .future => |f| f.start(f.context.ptr, f.result.ptr),
            .member => |m| {
                m.start(m.context.ptr);
                m.group.state -= 1;
                s.gpa.free(m.context);
                s.dead_tasks.append(s.gpa, task) catch @panic("out of memory");
            },
        }
        task.state = .done;
        s.dead_stacks.append(s.gpa, s.stackOf(task)) catch @panic("out of memory");
        s.yield();
        unreachable; // a task that ended is not chosen again
    }

    /// Frees what the tasks that ended left. Never called on the stack of one of them.
    fn reap(s: *Scheduled) void {
        for (s.dead_stacks.items) |stack| s.gpa.free(stack);
        s.dead_stacks.clearRetainingCapacity();
        for (s.dead_tasks.items) |task| {
            s.forget(task);
            s.gpa.destroy(task);
        }
        s.dead_tasks.clearRetainingCapacity();
    }

    fn forget(s: *Scheduled, task: *Task) void {
        const at = std.mem.indexOfScalar(*Task, s.tasks.items, task).?;
        _ = s.tasks.orderedRemove(at);
    }

    // ---- the scheduler ----

    /// Chooses the task that goes on, and changes to it.
    fn yield(s: *Scheduled) void {
        const next = s.pick();
        const prev = s.current;
        if (next == prev) return;
        s.trace.append(s.gpa, next.id) catch @panic("out of memory");
        s.current = next;
        _ = fiber.contextSwitch(&.{ .old = &prev.context, .new = &next.context });
        s.reap();
    }

    fn canGoOn(task: *const Task) bool {
        return switch (task.state) {
            .ready => true,
            .awaiting => |other| other.state == .done,
            .group => |g| g.state == 0,
            .futex, .sleeping, .draining, .done => false,
        };
    }

    fn pick(s: *Scheduled) *Task {
        while (true) {
            var able: [256]*Task = undefined;
            var n: usize = 0;
            var earliest: ?i96 = null;
            var all: [257]*Task = undefined;
            all[0] = &s.main;
            @memcpy(all[1..][0..s.tasks.items.len], s.tasks.items);
            for (all[0 .. s.tasks.items.len + 1]) |task| {
                if (task.wake_at) |at| {
                    if (at <= s.now) {
                        task.wake_at = null;
                        task.state = .ready;
                    } else if (earliest == null or at < earliest.?) earliest = at;
                }
                if (canGoOn(task)) {
                    able[n] = task;
                    n += 1;
                }
            }
            if (n != 0) {
                const chosen = able[s.prng.random().uintLessThan(usize, n)];
                chosen.state = .ready;
                return chosen;
            }
            if (earliest) |at| {
                s.now = at;
                continue;
            }
            if (s.main.state == .draining) {
                s.main.state = .ready;
                continue;
            }
            std.debug.print("every task waits:\n", .{});
            for (all[0 .. s.tasks.items.len + 1]) |task| std.debug.print("  task {d}: {t}\n", .{ task.id, task.state });
            @panic("every task waits");
        }
    }

    /// A turn of the scheduler's, for a caller that is not the `Io`.
    fn turn(ptr: *anyopaque) void {
        const s: *Scheduled = @ptrCast(@alignCast(ptr));
        s.yield();
    }

    /// From the main task: lets the others run until none of them can go on. An error where
    /// some of them wait still, for what no task that can go on will do.
    fn drain(s: *Scheduled) error{EveryTaskWaits}!void {
        std.debug.assert(s.current == &s.main);
        s.main.state = .draining;
        s.yield();
        for (s.tasks.items) |task| if (task.state != .done) return error.EveryTaskWaits;
    }

    /// The current task was asked to stop, and takes it: its wait ends with `Canceled`.
    fn takeCancel(s: *Scheduled) bool {
        const task = s.current;
        if (!task.cancel_requested or task.protection != .unblocked) return false;
        task.cancel_requested = false;
        return true;
    }

    fn requestCancel(task: *Task) void {
        if (task.state == .done) return;
        task.cancel_requested = true;
        if (task.protection != .unblocked) return;
        const wakes = switch (task.state) {
            .futex => |f| f.cancelable,
            .sleeping => true,
            else => false,
        };
        if (wakes) {
            task.state = .ready;
            task.wake_at = null;
        }
    }

    fn deadline(s: *Scheduled, timeout: Io.Timeout) ?i96 {
        return switch (timeout) {
            .none => null,
            .duration => |d| s.now + d.raw.nanoseconds,
            .deadline => |t| t.raw.nanoseconds,
        };
    }

    // ---- the functions of the `Io` ----

    fn dupe(s: *Scheduled, bytes: []const u8) ![]align(16) u8 {
        const copy = try s.gpa.alignedAlloc(u8, .@"16", bytes.len);
        @memcpy(copy, bytes);
        return copy;
    }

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
        std.debug.assert(result_alignment.toByteUnits() <= 16 and context_alignment.toByteUnits() <= 16);
        const ctx = s.dupe(context) catch return error.ConcurrencyUnavailable;
        const result = s.gpa.alignedAlloc(u8, .@"16", result_len) catch @panic("out of memory");
        const task = s.spawn(.{ .future = .{ .start = begin, .context = ctx, .result = result } }) catch
            @panic("out of memory");
        s.yield();
        return @ptrCast(task);
    }

    fn await(userdata: ?*anyopaque, any_future: *Io.AnyFuture, result: []u8, _: Alignment) void {
        const s = of(userdata);
        const task: *Task = @ptrCast(@alignCast(any_future));
        if (task.state != .done) {
            s.current.state = .{ .awaiting = task };
            s.yield();
        }
        const f = task.kind.future;
        @memcpy(result, f.result[0..result.len]);
        s.gpa.free(f.context);
        s.gpa.free(f.result);
        s.forget(task);
        s.gpa.destroy(task);
    }

    fn cancel(userdata: ?*anyopaque, any_future: *Io.AnyFuture, result: []u8, alignment: Alignment) void {
        requestCancel(@ptrCast(@alignCast(any_future)));
        await(userdata, any_future, result, alignment);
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
        std.debug.assert(context_alignment.toByteUnits() <= 16);
        const ctx = s.dupe(context) catch return error.ConcurrencyUnavailable;
        _ = s.spawn(.{ .member = .{ .start = begin, .context = ctx, .group = group } }) catch @panic("out of memory");
        group.state += 1;
        group.token.store(s, .release);
        s.yield();
    }

    fn groupAwait(userdata: ?*anyopaque, group: *Io.Group, _: *anyopaque) Io.Cancelable!void {
        const s = of(userdata);
        if (group.state != 0) {
            s.current.state = .{ .group = group };
            s.yield();
        }
        group.token.store(null, .release);
    }

    fn groupCancel(userdata: ?*anyopaque, group: *Io.Group, token: *anyopaque) void {
        const s = of(userdata);
        for (s.tasks.items) |task| switch (task.kind) {
            .member => |m| if (m.group == group) requestCancel(task),
            else => {},
        };
        groupAwait(userdata, group, token) catch unreachable;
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

    fn futexWake(userdata: ?*anyopaque, ptr: *const u32, max_waiters: u32) void {
        const s = of(userdata);
        var waiting: [256]*Task = undefined;
        var n: usize = 0;
        if (s.main.state == .futex and s.main.state.futex.ptr == ptr) {
            waiting[n] = &s.main;
            n += 1;
        }
        for (s.tasks.items) |task| if (task.state == .futex and task.state.futex.ptr == ptr) {
            waiting[n] = task;
            n += 1;
        };
        var left = max_waiters;
        while (n != 0 and left != 0) : (left -= 1) {
            const at = s.prng.random().uintLessThan(usize, n);
            waiting[at].state = .ready;
            waiting[at].wake_at = null;
            waiting[at] = waiting[n - 1];
            n -= 1;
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

const supported = fiber.supported and builtin.cpu.arch != .riscv64;

// ---- fibers ----

const Log = struct {
    items: [64]u8 = undefined,
    len: usize = 0,

    fn add(log: *Log, c: u8) void {
        log.items[log.len] = c;
        log.len += 1;
    }

    fn text(log: *const Log) []const u8 {
        return log.items[0..log.len];
    }
};

fn letters(io: Io, log: *Log, letter: u8) u32 {
    for (0..3) |_| {
        log.add(letter);
        io.sleep(.fromMilliseconds(1), .awake) catch {};
    }
    return letter;
}

fn order(seed: u64, log: *Log) !void {
    const s = try Scheduled.create(gpa, seed);
    defer s.destroy();
    const io = s.io();
    var a = try io.concurrent(letters, .{ io, log, 'a' });
    var b = try io.concurrent(letters, .{ io, log, 'b' });
    var c = try io.concurrent(letters, .{ io, log, 'c' });
    try expectEqual('a', a.await(io));
    try expectEqual('b', b.await(io));
    try expectEqual('c', c.await(io));
}

test "tasks run as fibers to their end, hand their results back and leak nothing" {
    if (!supported) return error.SkipZigTest;
    var log: Log = .{};
    try order(1, &log);
    try expectEqual(9, log.len);
    for ("abc") |letter| try expectEqual(3, std.mem.count(u8, log.text(), &.{letter}));
}

test "one seed gives the same order twice, and other seeds give other orders" {
    if (!supported) return error.SkipZigTest;
    var first: Log = .{};
    try order(7, &first);
    var again: Log = .{};
    try order(7, &again);
    try std.testing.expectEqualStrings(first.text(), again.text());
    var others: usize = 0;
    for (0..20) |seed| {
        var log: Log = .{};
        try order(seed, &log);
        others += @intFromBool(!std.mem.eql(u8, log.text(), first.text()));
    }
    try expect(others >= 10);
}

// ---- a mutex, a condition and an event ----

const Queue = struct {
    mutex: Io.Mutex = .init,
    filled: Io.Condition = .init,
    items: [8]u32 = undefined,
    len: usize = 0,
    closed: Io.Event = .unset,

    fn produce(q: *Queue, io: Io, from: u32) void {
        for (0..4) |i| {
            q.mutex.lockUncancelable(io);
            q.items[q.len] = from + @as(u32, @intCast(i));
            q.len += 1;
            q.mutex.unlock(io);
            q.filled.signal(io);
        }
    }

    fn consume(q: *Queue, io: Io) u32 {
        var sum: u32 = 0;
        for (0..8) |_| {
            q.mutex.lockUncancelable(io);
            while (q.len == 0) q.filled.waitUncancelable(io, &q.mutex);
            q.len -= 1;
            sum += q.items[q.len];
            q.mutex.unlock(io);
        }
        q.closed.set(io);
        return sum;
    }
};

test "a mutex, a condition and an event wait through the scheduler alone" {
    if (!supported) return error.SkipZigTest;
    for (0..50) |seed| {
        const s = try Scheduled.create(gpa, seed);
        defer s.destroy();
        const io = s.io();
        var q: Queue = .{};
        var consumer = try io.concurrent(Queue.consume, .{ &q, io });
        var one = try io.concurrent(Queue.produce, .{ &q, io, 100 });
        var two = try io.concurrent(Queue.produce, .{ &q, io, 200 });
        // The main task waits at the event, which the consumer sets once it has every item.
        try q.closed.wait(io);
        try expectEqual(100 + 101 + 102 + 103 + 200 + 201 + 202 + 203, consumer.await(io));
        one.await(io);
        two.await(io);
    }
}

// ---- every task waits ----

fn waitsFor(io: Io, mine: *Io.Event, theirs: *Io.Event) void {
    theirs.waitUncancelable(io);
    mine.set(io);
}

test "two tasks that wait for each other end as every task waits" {
    if (!supported) return error.SkipZigTest;
    const s = try Scheduled.create(gpa, 3);
    defer s.destroy();
    const io = s.io();
    var a: Io.Event = .unset;
    var b: Io.Event = .unset;
    _ = try io.concurrent(waitsFor, .{ io, &a, &b });
    _ = try io.concurrent(waitsFor, .{ io, &b, &a });
    try std.testing.expectError(error.EveryTaskWaits, s.drain());
}

// ---- the time ----

fn sleeps(io: Io, hours: i64) i96 {
    io.sleep(.fromSeconds(hours * 3600), .real) catch {};
    return Io.Timestamp.now(io, .real).nanoseconds;
}

test "an hour of sleep takes no time, and the clock says it passed" {
    if (!supported) return error.SkipZigTest;
    const real = std.testing.io;
    const began = Io.Timestamp.now(real, .awake);
    const s = try Scheduled.create(gpa, 5);
    defer s.destroy();
    const io = s.io();
    var two = try io.concurrent(sleeps, .{ io, 2 });
    var one = try io.concurrent(sleeps, .{ io, 1 });
    const hour: i96 = 3600 * std.time.ns_per_s;
    try expectEqual(Scheduled.start + hour, one.await(io));
    try expectEqual(Scheduled.start + 2 * hour, two.await(io));
    const took = began.durationTo(Io.Timestamp.now(real, .awake));
    try expect(took.nanoseconds < std.time.ns_per_s);
}

// ---- a host ----

const Ran = struct {
    violated: bool,
    history: usize,
    switches: usize,
    tasks: usize,
    hash: u64,
};

/// A session of `make` on a scheduler of `seed`. The world's check gives the scheduler a turn at
/// every event: the core thread takes its locks free and signals where no task waits, which
/// never reaches the `Io`, so without the turn it handles message after message while the
/// executors it started wait.
fn session(make: hosted.Core.Make, seed: u64, budget: usize) !Ran {
    const s = try Scheduled.create(gpa, seed);
    defer s.destroy();
    var maker = make;
    maker.between = .{ .ptr = s, .call = Scheduled.turn };
    const found = try hosted.S.simulateHosted(gpa, s.io(), &maker, seed, budget);
    defer if (found) |v| v.deinit();
    try s.drain();
    return .{
        .violated = found != null,
        .history = if (found) |v| v.history.len else 0,
        .switches = s.trace.items.len,
        .tasks = s.next_id,
        .hash = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(s.trace.items)),
    };
}

test "sessions through a host on the scheduler keep the invariants, each seed the same course twice" {
    if (!supported) return error.SkipZigTest;
    const fine: hosted.Core.Make = .{ .checks_calls = true };
    var courses: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer courses.deinit(gpa);
    var switches: usize = 0;
    var tasks: usize = 0;
    for (0..40) |seed| {
        const first = try session(fine, seed, 150);
        const again = try session(fine, seed, 150);
        try expect(!first.violated);
        try expectEqual(first, again);
        switches += first.switches;
        tasks += first.tasks;
        try courses.put(gpa, first.hash, {});
    }
    // A session quits now and then before its budget, so some are short: on the whole they
    // change tasks often and start an executor for every few messages.
    try expect(switches > 40 * 50);
    try expect(tasks > 40 * 20);
    try expect(courses.count() >= 30);
}

test "a fault that shows only in some orders is found on the scheduler, by the same seeds each time" {
    if (!supported) return error.SkipZigTest;
    const planted: hosted.Core.Make = .{ .planted = true };
    var found: usize = 0;
    for (0..64) |seed| {
        const first = try session(planted, seed, 60);
        const again = try session(planted, seed, 60);
        try expectEqual(first, again);
        found += @intFromBool(first.violated);
    }
    // 35 of the 64 on aarch64; which ones goes by the seeds alone.
    try expect(found >= 16);
}
