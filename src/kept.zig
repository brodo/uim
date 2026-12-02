//! The file a session of the simulator keeps its history in as it goes, so that a process an
//! assertion ends leaves it (sim.zig, `Simulation(M).Keep`): each line is written and flushed as
//! it comes, and the file stays where the session ended at a violation or did not end. What the
//! lines hold is the simulator's; this file creates, writes, closes and deletes the file.

const std = @import("std");

/// Where a session keeps its history: a directory, and the `Io` that writes real files there,
/// whatever `Io` the session runs on; and the build the session runs on, which the head of its
/// history names.
pub const Keep = struct {
    io: std.Io,
    dir: std.Io.Dir,
    /// A text the project's build hands in, such as the commit it was made from; null names none.
    build: ?[]const u8 = null,
};

/// The file of a session's history. It stays where it is while it is open: its writer points
/// into it. A file that can't be created, or a write that fails, leaves the rest out.
pub const File = struct {
    keep: Keep,
    name: []const u8,
    file: std.Io.File = undefined,
    out: std.Io.File.Writer = undefined,
    buffer: [4096]u8 = undefined,
    /// The file was created.
    opened: bool = false,
    failed: bool = false,
    closed: bool = false,

    /// Creates the file `name` in the directory of `keep`, or empties the one there.
    pub fn open(f: *File, keep: Keep, name: []const u8) void {
        f.* = .{ .keep = keep, .name = name };
        f.file = keep.dir.createFile(keep.io, name, .{}) catch return;
        f.opened = true;
        f.out = f.file.writer(keep.io, &f.buffer);
    }

    /// The writer of the next line, null where nothing more is written. The caller flushes it as
    /// the line ends, and calls `failedWrite` where a write fails.
    pub fn writer(f: *File) ?*std.Io.Writer {
        if (!f.opened or f.failed or f.closed) return null;
        return &f.out.interface;
    }

    pub fn failedWrite(f: *File) void {
        f.failed = true;
    }

    /// Closes the file: it stays, or it is deleted.
    pub fn close(f: *File, stays: bool) void {
        if (!f.opened or f.closed) return;
        f.closed = true;
        f.file.close(f.keep.io);
        if (!stays) f.keep.dir.deleteFile(f.keep.io, f.name) catch {};
    }
};
