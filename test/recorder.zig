//! What the callbacks of a host record on its threads, for the test thread to read and to wait
//! for: a value of the test's own type under a lock, with a condition that wakes each wait when
//! it may have changed. A test waits for what it waits for, for at most `timeout`, with no fixed
//! pause (`docs/architecture.md`, section 5: Host).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// How long a wait waits at most.
pub const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

pub fn Recorder(comptime T: type) type {
    return struct {
        const Self = @This();

        io: Io,
        mutex: Io.Mutex = .init,
        changed: Io.Condition = .init,
        /// What was recorded: read and changed between `lock` and `unlock`, and by `wait`'s `look`.
        seen: T,

        /// What was recorded, held until `unlock`.
        pub fn lock(r: *Self) *T {
            r.mutex.lockUncancelable(r.io);
            return &r.seen;
        }

        /// Lets what was recorded go, and wakes each wait.
        pub fn unlock(r: *Self) void {
            r.mutex.unlock(r.io);
            r.changed.broadcast(r.io);
        }

        /// Waits until `look` finds what it looks for in what was recorded, for at most `timeout`,
        /// and returns it. `look(seen, context)` runs under the lock, returns null where it finds
        /// nothing yet, and may move a cursor of `T`.
        pub fn wait(r: *Self, context: anytype, comptime look: anytype) !Found(@TypeOf(look)) {
            const deadline = timeout.toDeadline(r.io);
            r.mutex.lockUncancelable(r.io);
            defer r.mutex.unlock(r.io);
            while (true) {
                if (look(&r.seen, context)) |found| return found;
                try r.changed.waitTimeout(r.io, &r.mutex, deadline);
            }
        }
    };
}

/// What a `look` of `Recorder.wait` finds: its return type, without the optional.
fn Found(comptime Look: type) type {
    return @typeInfo(@typeInfo(Look).@"fn".return_type.?).optional.child;
}

/// Marks of a byte each, in the order they were made, the first 32 of them, and how far a test
/// has read them: what a recorder that marks each thing it is handed records.
pub const Marks = struct {
    bytes: [32]u8 = undefined,
    len: usize = 0,
    /// The marks before this one were read past by `upTo`.
    cursor: usize = 0,

    pub fn add(m: *Marks, marks: []const u8) void {
        for (marks) |b| if (m.len < m.bytes.len) {
            m.bytes[m.len] = b;
            m.len += 1;
        };
    }

    pub fn all(m: *const Marks) []const u8 {
        return m.bytes[0..m.len];
    }

    /// The marks up to the end of the next `part` past those read, which are read past it.
    pub fn upTo(m: *Marks, part: []const u8) ?[]const u8 {
        const at = std.mem.indexOfPos(u8, m.all(), m.cursor, part) orelse return null;
        m.cursor = at + part.len;
        return m.bytes[0..m.cursor];
    }
};

/// Lines of text, each owned, and how many of them a test has read: what a recorder that writes
/// what it is handed as text records.
pub const Lines = struct {
    items: std.ArrayList([]const u8) = .empty,
    /// The lines before this one were returned by `next`.
    cursor: usize = 0,

    pub fn deinit(l: *Lines, gpa: Allocator) void {
        for (l.items.items) |line| gpa.free(line);
        l.items.deinit(gpa);
        l.* = undefined;
    }

    /// Adds `line`, which the lines own from here on.
    pub fn add(l: *Lines, gpa: Allocator, line: []const u8) void {
        l.items.append(gpa, line) catch @panic("out of memory");
    }

    /// The next line not read yet, if there is one.
    pub fn next(l: *Lines, _: void) ?[]const u8 {
        if (l.cursor == l.items.items.len) return null;
        l.cursor += 1;
        return l.items.items[l.cursor - 1];
    }

    /// How many lines are not read yet.
    pub fn pending(l: *const Lines) usize {
        return l.items.items.len - l.cursor;
    }
};
