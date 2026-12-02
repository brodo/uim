//! The sessions of the simulator that run now, for a process that ends in one.
//!
//! An assertion that fails in a session ends the process (`uim.Always`, `std.debug.assert`),
//! and nothing a session would return is returned. So each session of the simulator is entered
//! here while it runs, with a function that writes what names it: its kind, its seed, the call
//! that runs it again and its messages or its history so far. As the process ends abnormally,
//! they are written to the standard error:
//!
//! - **By the signal of an abort.** The first session a process enters installs a handler of
//!   `SIGABRT`, which stays for the rest of the process. Zig's panic writes its line and its
//!   stack trace and aborts, the handler writes the sessions after them, puts back what handled
//!   the signal before it and raises the signal again, so the process ends as it would without
//!   it. A process that runs no session has no handler of the simulator's. Where the platform
//!   has no such signal (`signalled`), nothing is installed, and a test names no session.
//! - **By the panic handler of a program,** whose root file declares
//!   `pub const panic = uim.sim.panic;`: the sessions are written before Zig's panic line, on
//!   every platform. A test can't install it: the root of a test's build is its runner.
//!
//! Either way they are written once, without allocating, by `write(2)` from a buffer on the
//! stack.
//!
//! Which sessions: those the thread that ends the process entered, where it entered one, as a
//! seed of an exploration on a thread of its own did, or a session on a scheduler, whose tasks
//! all run on the thread that entered it. Where it entered none, every session that runs: a
//! session through a host on real threads fails on the host's core thread or an executor's.
//!
//! No thread reads what another may change, or what may be gone. A session is read in full
//! (`Session.name`) by the thread that entered it, where that thread ends the process, as all
//! the tasks of a scheduler run on it. Any other thread reads what the session wrote of itself
//! into the table as it was entered (`Session.lasting`), which stays the table's until the
//! session leaves: a session that leaves while it is read waits for the read to end. So a
//! session through a host on real threads, whose own thread waits for the host, is named by
//! what it was given as it began, and by the file it keeps its history in, where it keeps one.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const Writer = std.Io.Writer;

/// A session that runs, as the thread that runs it enters it. It stays where it is until it is
/// left.
pub const Session = struct {
    context: *const anyopaque,
    /// Writes what names the session, for the thread that entered it: lines that begin with two
    /// spaces and end with a line end. It allocates nothing and takes no lock.
    name: *const fn (context: *const anyopaque, w: *Writer) Writer.Error!void,
    /// Writes what names the session and stays as it runs, in the same form, once, as it is
    /// entered: what a thread that did not enter it reads. Of what is longer than the table
    /// holds of a session, the rest is left out.
    lasting: *const fn (context: *const anyopaque, w: *Writer) Writer.Error!void,
};

/// The place of a session among those that run, or none where more ran than there are places:
/// such a session is not named.
pub const Place = ?u8;

/// How many sessions are named at once: more than a machine has cores to explore on.
const places = 64;

/// How much of what lasts of a session the table holds.
const lasting_bytes = 1536;

/// A place of the table, which one thread at a time writes or reads, as its `state` says.
const Entry = struct {
    state: std.atomic.Value(State) = .init(.free),
    /// The thread that entered the session.
    thread: std.Thread.Id = undefined,
    session: *const Session = undefined,
    lasting: [lasting_bytes]u8 = undefined,
    lasting_len: usize = 0,

    const State = enum(u8) {
        free,
        /// The thread that enters a session writes the place.
        entering,
        /// A session runs: anyone may read the place, after taking it.
        running,
        /// A thread reads the place; the session leaves once it is read.
        reading,
    };
};

var running: [places]Entry = @splat(.{});

/// How many sessions were entered with no place free, since the process started.
var unplaced: std.atomic.Value(u32) = .init(0);

/// The sessions were written: a process names them once.
var named: std.atomic.Value(bool) = .init(false);

/// Has the platform the signal of an abort, which the simulator handles?
pub const signalled = switch (builtin.os.tag) {
    .linux, .freebsd, .netbsd, .openbsd, .dragonfly, .illumos => true,
    else => |tag| tag.isDarwin(),
};

var installed: std.atomic.Value(bool) = .init(false);

/// What handled the signal before the simulator did.
var before: if (signalled) posix.Sigaction else void = undefined;

/// The calling thread runs `session` from now on. It installs the handler of the abort signal,
/// where the process has none of the simulator's yet.
pub fn enter(session: *const Session) Place {
    return enterOn(session, std.Thread.getCurrentId());
}

/// `enter`, as the thread `thread` would.
fn enterOn(session: *const Session, thread: std.Thread.Id) Place {
    install();
    for (&running, 0..) |*place, i| {
        if (place.state.cmpxchgStrong(.free, .entering, .acquire, .monotonic) != null) continue;
        place.thread = thread;
        place.session = session;
        var w: Writer = .fixed(&place.lasting);
        session.lasting(session.context, &w) catch {
            // The line cut off is ended, and a line says that more was left out.
            const cut = "\n  ...\n";
            w.end = place.lasting.len - cut.len;
            @memcpy(place.lasting[w.end..], cut);
            w.end = place.lasting.len;
        };
        place.lasting_len = w.end;
        place.state.store(.running, .release);
        return @intCast(i);
    }
    _ = unplaced.fetchAdd(1, .monotonic);
    return null;
}

/// The session at `place` ended. Where a thread reads it, it waits until it is read.
pub fn leave(place: Place) void {
    const i = place orelse return;
    while (running[i].state.cmpxchgWeak(.running, .free, .release, .monotonic) != null) {
        std.Thread.yield() catch {};
    }
}

fn install() void {
    if (comptime !signalled) return;
    if (installed.load(.acquire)) return;
    if (installed.cmpxchgStrong(false, true, .acq_rel, .acquire) != null) return;
    const action: posix.Sigaction = .{
        .handler = .{ .handler = onAbort },
        .mask = posix.sigemptyset(),
        .flags = 0,
    };
    posix.sigaction(.ABRT, &action, &before);
}

/// The process aborts: the sessions, and then what handled the signal before.
fn onAbort(_: posix.SIG) callconv(.c) void {
    nameOnce();
    posix.sigaction(.ABRT, &before, null);
    // The signal is held back while its handler runs, and delivered as this returns.
    posix.raise(.ABRT) catch {};
}

/// A panic handler for the root file of a program that runs sessions:
/// `pub const panic = uim.sim.panic;`. It writes the sessions that run and then panics as Zig
/// does: the message, the stack trace and an abort.
pub const panic = std.debug.FullPanic(panicNamed);

fn panicNamed(msg: []const u8, first_trace_addr: ?usize) noreturn {
    @branchHint(.cold);
    nameOnce();
    std.debug.defaultPanic(msg, first_trace_addr orelse @returnAddress());
}

/// Writes the sessions to the standard error, the first time it is called.
fn nameOnce() void {
    if (named.swap(true, .acq_rel)) return;
    var buffer: [1024]u8 = undefined;
    var w: Writer = .{ .vtable = &.{ .drain = drainToStderr }, .buffer = &buffer };
    write(&w) catch return;
    w.flush() catch {};
}

/// What names the sessions that run, as the calling thread ends the process: its own, or all of
/// them where it entered none; nothing where none runs.
pub fn write(w: *Writer) Writer.Error!void {
    const me = std.Thread.getCurrentId();
    var mine: usize = 0;
    var all: usize = 0;
    for (&running) |*place| if (take(place)) {
        defer place.state.store(.running, .release);
        all += 1;
        if (place.thread == me) mine += 1;
    };
    if (all == 0) return;
    if (mine != 0) {
        try w.writeAll("\nuim: the process ends in a session of the simulator, on its thread:\n");
    } else {
        try w.print(
            "\nuim: the process ends on a thread that entered no session of the simulator; {d} ran:\n",
            .{all},
        );
    }
    // A session entered since is named too, and one that left since is not.
    for (&running) |*place| if (take(place)) {
        defer place.state.store(.running, .release);
        if (place.thread == me) {
            try place.session.name(place.session.context, w);
        } else if (mine == 0) try w.writeAll(place.lasting[0..place.lasting_len]);
    };
    const more = unplaced.load(.monotonic);
    if (more != 0) try w.print("  {d} more sessions were entered with no place to be named from\n", .{more});
    try w.writeAll("\n");
}

/// Takes the place of a session that runs, to read it: true where one runs there. The reader
/// gives it back by storing `running`.
fn take(place: *Entry) bool {
    return place.state.cmpxchgStrong(.running, .reading, .acquire, .monotonic) == null;
}

/// The buffer and then `data`, by `write(2)` to the standard error.
fn drainToStderr(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
    toStderr(w.buffer[0..w.end]);
    w.end = 0;
    var taken: usize = 0;
    for (data[0 .. data.len - 1]) |bytes| {
        toStderr(bytes);
        taken += bytes.len;
    }
    const pattern = data[data.len - 1];
    for (0..splat) |_| {
        toStderr(pattern);
        taken += pattern.len;
    }
    return taken;
}

fn toStderr(bytes: []const u8) void {
    if (comptime !@hasDecl(posix.system, "write")) return;
    var rest = bytes;
    while (rest.len != 0) {
        const rc = posix.system.write(posix.STDERR_FILENO, rest.ptr, rest.len);
        switch (posix.errno(rc)) {
            .SUCCESS => rest = rest[@intCast(rc)..],
            .INTR => {},
            else => return,
        }
    }
}

test "the sessions of the calling thread are named, and what lasts of all of them where it has none" {
    const Named = struct {
        text: []const u8,
        /// What changes as the session runs, which only its own thread reads.
        now: []const u8 = "",

        fn name(context: *const anyopaque, w: *Writer) Writer.Error!void {
            const n: *const @This() = @ptrCast(@alignCast(context));
            try w.print("  {s} {s}\n", .{ n.text, n.now });
        }

        fn lasting(context: *const anyopaque, w: *Writer) Writer.Error!void {
            const n: *const @This() = @ptrCast(@alignCast(context));
            try w.print("  {s}\n", .{n.text});
        }
    };
    var buffer: [4096]u8 = undefined;

    var w: Writer = .fixed(&buffer);
    try write(&w);
    try std.testing.expectEqualStrings("", w.buffered());

    var here: Named = .{ .text = "here" };
    const mine: Session = .{ .context = &here, .name = Named.name, .lasting = Named.lasting };
    const me = std.Thread.getCurrentId();
    const first = enter(&mine);
    here.now = "now";
    const there: Named = .{ .text = "there" };
    const other: Session = .{ .context = &there, .name = Named.name, .lasting = Named.lasting };
    // As a session another thread entered: no thread has the id of this one and one more.
    const second = enterOn(&other, me +% 1);

    w = .fixed(&buffer);
    try write(&w);
    try std.testing.expectEqualStrings(
        "\nuim: the process ends in a session of the simulator, on its thread:\n  here now\n\n",
        w.buffered(),
    );

    // As though both were entered elsewhere: what they wrote as they were entered, in the order
    // of their places.
    leave(first);
    const first_elsewhere = enterOn(&mine, me +% 2);
    here.now = "later";
    w = .fixed(&buffer);
    try write(&w);
    try std.testing.expectEqualStrings(
        "\nuim: the process ends on a thread that entered no session of the simulator; 2 ran:\n" ++
            "  here\n  there\n\n",
        w.buffered(),
    );

    // What lasts of a session is cut where the table holds no more of it.
    leave(second);
    const xs: [2 * lasting_bytes]u8 = @splat('x');
    const long: Named = .{ .text = &xs };
    const longer: Session = .{ .context = &long, .name = Named.name, .lasting = Named.lasting };
    const third = enterOn(&longer, me +% 1);
    w = .fixed(&buffer);
    try write(&w);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "there") == null);
    try std.testing.expect(std.mem.indexOf(u8, w.buffered(), "x\n  ...\n") != null);
    leave(third);
    leave(first_elsewhere);
}
