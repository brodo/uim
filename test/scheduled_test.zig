//! `uim.sim.Scheduled`, the `Io` whose tasks run as fibers on the thread of the test, in an order
//! its seed gives (architecture.md section 5.1):
//!
//! - a task runs to its end on a stack of its own and hands its result back, under the allocator
//!   that checks for leaks;
//! - `Io.Mutex`, `Io.Condition` and `Io.Event` wait only through the futex functions of the
//!   `Io`, so the scheduler sees every wait;
//! - one seed gives the same order twice, and other seeds other orders;
//! - tasks that wait for each other end as "every task waits", which says who waits for what,
//!   and are freed where they wait;
//! - the time is the scheduler's: hours of sleep take no time;
//! - a task that is cancelled leaves its wait, and a group waits for its tasks;
//! - a cancel of a task that awaits a task or a group reaches what it awaits, as on threads.
//!
//! Sessions of the simulator through a host on it are in hosted_test.zig, and what a run of an
//! interval posts on it in time_test.zig.

const std = @import("std");
const Io = std.Io;
const uim = @import("uim");
const Scheduled = uim.sim.Scheduled;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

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
    const s = try Scheduled.create(gpa, seed, .{});
    defer s.destroy();
    const io = s.io();
    var a = try io.concurrent(letters, .{ io, log, 'a' });
    var b = try io.concurrent(letters, .{ io, log, 'b' });
    var c = try io.concurrent(letters, .{ io, log, 'c' });
    try expectEqual('a', a.await(io));
    try expectEqual('b', b.await(io));
    try expectEqual('c', c.await(io));
    try expectEqual(3, s.started);
}

test "tasks run as fibers to their end, hand their results back and leak nothing" {
    if (!Scheduled.supported) return error.SkipZigTest;
    var log: Log = .{};
    try order(1, &log);
    try expectEqual(9, log.len);
    for ("abc") |letter| try expectEqual(3, std.mem.count(u8, log.text(), &.{letter}));
}

test "one seed gives the same order twice, and other seeds give other orders" {
    if (!Scheduled.supported) return error.SkipZigTest;
    var first: Log = .{};
    try order(7, &first);
    var again: Log = .{};
    try order(7, &again);
    try expectEqualStrings(first.text(), again.text());
    var others: usize = 0;
    for (0..20) |seed| {
        var log: Log = .{};
        try order(seed, &log);
        others += @intFromBool(!std.mem.eql(u8, log.text(), first.text()));
    }
    try expect(others >= 10);
}

fn deep(io: Io, left: usize) usize {
    var room: [4096]u8 = undefined;
    @memset(&room, @truncate(left));
    io.sleep(.fromMilliseconds(1), .awake) catch {};
    return if (left == 0) room[0] else deep(io, left - 1) + room[1];
}

test "a task has the stack its scheduler was made with, and many tasks come and go" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const s = try Scheduled.create(gpa, 2, .{ .stack_size = 1024 * 1024 });
    defer s.destroy();
    const io = s.io();
    // A good part of the stack, in frames of more than 4096 bytes.
    var one = try io.concurrent(deep, .{ io, 50 });
    try expectEqual(1275, one.await(io));
    // More tasks than any fixed number, eight at a time: each one's stack is freed as it ends.
    for (0..100) |_| {
        var some: [8]Io.Future(usize) = undefined;
        for (&some) |*f| f.* = try io.concurrent(deep, .{ io, 2 });
        for (&some) |*f| try expectEqual(3, f.await(io));
    }
    try expectEqual(801, s.started);
    try expectEqual(0, s.tasks.items.len);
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
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..50) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var q: Queue = .{};
        var consumer = try io.concurrent(Queue.consume, .{ &q, io });
        var one = try io.concurrent(Queue.produce, .{ &q, io, 100 });
        var two = try io.concurrent(Queue.produce, .{ &q, io, 200 });
        // The task of the test waits at the event, which the consumer sets once it has every item.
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

fn awaits(io: Io, other: *Io.Future(void)) void {
    other.await(io);
}

test "tasks that wait for each other end as every task waits, which says who waits for what" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var a: Io.Event = .unset;
        var b: Io.Event = .unset;
        var first = try io.concurrent(waitsFor, .{ io, &a, &b });
        _ = try io.concurrent(waitsFor, .{ io, &b, &a });
        _ = try io.concurrent(waitsFor, .{ io, &b, &a });
        _ = try io.concurrent(awaits, .{ io, &first });
        try std.testing.expectError(error.EveryTaskWaits, s.drain());
        // Whatever the order they ran in: the first at one event, the next two at the other.
        var out: Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try out.writer.print("{f}", .{s.waits()});
        try expectEqualStrings("every task waits: task 0 for every other task; task 1 at futex 1; " ++
            "task 2 at futex 2; task 3 at futex 2; task 4 for task 1", out.written());
        // No task runs after that, and the tasks are freed where they wait.
        try std.testing.expectError(error.EveryTaskWaits, s.drain());
    }
}

test "tasks that all end drain with no error" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const s = try Scheduled.create(gpa, 4, .{});
    defer s.destroy();
    const io = s.io();
    var log: Log = .{};
    var a = try io.concurrent(letters, .{ io, &log, 'a' });
    var b = try io.concurrent(letters, .{ io, &log, 'b' });
    try s.drain();
    try expectEqual(6, log.len);
    try expectEqual('a', a.await(io));
    try expectEqual('b', b.await(io));
}

// ---- the time ----

fn sleeps(io: Io, hours: i64) i96 {
    io.sleep(.fromSeconds(hours * 3600), .real) catch {};
    return Io.Timestamp.now(io, .real).nanoseconds;
}

test "hours of sleep take no time, and the clock says they passed" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const real = std.testing.io;
    const began = Io.Timestamp.now(real, .awake);
    const s = try Scheduled.create(gpa, 5, .{});
    defer s.destroy();
    const io = s.io();
    try expectEqual(Scheduled.start, Io.Timestamp.now(io, .real).nanoseconds);
    var two = try io.concurrent(sleeps, .{ io, 2 });
    var one = try io.concurrent(sleeps, .{ io, 1 });
    const hour: i96 = 3600 * std.time.ns_per_s;
    try expectEqual(Scheduled.start + hour, one.await(io));
    try expectEqual(Scheduled.start + 2 * hour, two.await(io));
    const took = began.durationTo(Io.Timestamp.now(real, .awake));
    try expect(took.nanoseconds < std.time.ns_per_s);
}

test "a wait with a timeout ends at its time where nothing wakes it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const s = try Scheduled.create(gpa, 6, .{});
    defer s.destroy();
    const io = s.io();
    var never: Io.Event = .unset;
    const minute: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } };
    try std.testing.expectError(error.Timeout, never.waitTimeout(io, minute));
    try expectEqual(Scheduled.start + 60 * std.time.ns_per_s, Io.Timestamp.now(io, .awake).nanoseconds);
}

// ---- a cancel, and a group ----

fn waitsLong(io: Io, event: *Io.Event) bool {
    event.wait(io) catch return true;
    return false;
}

test "a task that is cancelled leaves its wait" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var never: Io.Event = .unset;
        var task = try io.concurrent(waitsLong, .{ io, &never });
        try expect(task.cancel(io));
    }
}

fn counts(io: Io, count: *usize, off: *Io.Event) void {
    count.* += 1;
    off.wait(io) catch {};
    count.* += 1;
}

test "a group waits for its tasks, and its cancel ends their waits" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var group: Io.Group = .init;
        var count: usize = 0;
        var off: Io.Event = .unset;
        for (0..5) |_| try group.concurrent(io, counts, .{ io, &count, &off });
        off.set(io);
        try group.await(io);
        try expectEqual(10, count);
        // Again, and none is told to go on: the cancel ends each wait.
        var never: Io.Event = .unset;
        for (0..5) |_| try group.concurrent(io, counts, .{ io, &count, &never });
        group.cancel(io);
        try expectEqual(20, count);
        try expectEqual(10, s.started);
        try expectEqual(0, s.tasks.items.len);
    }
}

fn awaitsGroup(io: Io, count: *usize, never: *Io.Event) bool {
    var group: Io.Group = .init;
    for (0..3) |_| group.concurrent(io, counts, .{ io, count, never }) catch return false;
    group.await(io) catch return true;
    return false;
}

test "a cancel of a task that awaits a group reaches its tasks, and the await ends Canceled" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var count: usize = 0;
        var never: Io.Event = .unset;
        var task = try io.concurrent(awaitsGroup, .{ io, &count, &never });
        try expect(task.cancel(io));
        try expectEqual(6, count);
        try expectEqual(0, s.tasks.items.len);
    }
}

/// Awaits a task of its own, and says what it returned and whether a cancel was left for it after.
/// The task it awaits takes a cancel where `takes`, and ends without a point to take one otherwise.
fn awaitsFuture(io: Io, takes: bool, never: *Io.Event) [2]bool {
    var future = (if (takes) io.concurrent(waitsLong, .{ io, never }) else io.concurrent(takesNoCancel, .{io})) catch
        unreachable;
    const cancelled = future.await(io);
    const left = if (io.checkCancel()) false else |_| true;
    return .{ cancelled, left };
}

fn takesNoCancel(io: Io) bool {
    const was = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(was);
    io.sleep(.fromMilliseconds(1), .awake) catch return false;
    return true;
}

test "a cancel of a task that awaits another reaches it, and stays with the first where it is not taken" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const s = try Scheduled.create(gpa, seed, .{});
        defer s.destroy();
        const io = s.io();
        var never: Io.Event = .unset;
        // The task it awaits takes the cancel: it is not left for the first.
        var taken = try io.concurrent(awaitsFuture, .{ io, true, &never });
        try expectEqual([2]bool{ true, false }, taken.cancel(io));
        // The task it awaits ends without taking it: the first still has it after its await.
        var left = try io.concurrent(awaitsFuture, .{ io, false, &never });
        try expectEqual([2]bool{ true, true }, left.cancel(io));
    }
}

test "a file fails on it: it is an Io for threading and the time" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const s = try Scheduled.create(gpa, 1, .{});
    defer s.destroy();
    try expect(std.meta.isError(Io.Dir.cwd().openFile(s.io(), "build.zig", .{})));
}
