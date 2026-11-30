//! uim-gen: writes the C header of the ABI of one machine. The build compiles
//! it with the machine as the module `machine`, which declares `M`, the
//! compiled machine (`uim.Compiled(...)`).
//!
//!     uim-gen --prefix=<prefix> [--source=<folder> ...] [--deps=<file>] <out.h>
//!
//! `--prefix` is the one the project passes to `uim.abi.exportAll`. Each
//! `--source` is a folder whose files declare types of the machine, the folder
//! of its module's root first: the header carries the doc comments it reads
//! there (`uim.docs`). `--deps` names a file it writes the files it read to,
//! as a Makefile's rule, so that the build writes the header again when one
//! of them changes.

const std = @import("std");
const uim = @import("uim");
const M = @import("machine").M;

const usage = "usage: uim-gen --prefix=<prefix> [--source=<folder> ...] [--deps=<file>] <out.h>\n";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var prefix: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var deps_path: ?[]const u8 = null;
    var sources: std.ArrayList([]const u8) = .empty;
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "--prefix=")) {
            prefix = arg["--prefix=".len..];
        } else if (std.mem.startsWith(u8, arg, "--source=")) {
            try sources.append(arena, arg["--source=".len..]);
        } else if (std.mem.startsWith(u8, arg, "--deps=")) {
            deps_path = arg["--deps=".len..];
        } else if (std.mem.startsWith(u8, arg, "--") or out_path != null) {
            std.debug.print(usage, .{});
            return 2;
        } else out_path = arg;
    }
    if (prefix == null or out_path == null) {
        std.debug.print(usage, .{});
        return 2;
    }
    if (!uim.header.isPrefix(prefix.?)) {
        std.debug.print(
            "uim-gen: the prefix \"{s}\" is not a C identifier of at most {d} characters with a lowercase " ++
                "letter, which keeps the names after it apart from the constants after its capitals\n",
            .{ prefix.?, uim.header.max_prefix_len },
        );
        return 1;
    }

    // The doc comments of the files that may declare the types of the header.
    var docs: uim.docs.Docs = .init(init.gpa);
    defer docs.deinit();
    var read: std.StringArrayHashMapUnmanaged(void) = .empty;
    var tried: std.StringHashMapUnmanaged(void) = .empty;
    for (comptime uim.header.documented(M)) |name| for (try uim.docs.filesOf(arena, name)) |file| {
        if ((try tried.getOrPut(arena, file.path)).found_existing) continue;
        for (sources.items) |folder| {
            const path = try std.fs.path.join(arena, &.{ folder, file.path });
            const source = std.Io.Dir.cwd().readFileAllocOptions(io, path, arena, .unlimited, .of(u8), 0) catch |err|
                switch (err) {
                    error.FileNotFound, error.NotDir => continue,
                    else => |e| return e,
                };
            try docs.add(file.prefix, source);
            try read.put(arena, path, {});
            break;
        }
    };

    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try uim.header.writeDocumented(M, prefix.?, &docs, &out.writer);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path.?, .data = out.written() });

    if (deps_path) |deps| {
        var rule: std.Io.Writer.Allocating = .init(init.gpa);
        defer rule.deinit();
        try escaped(&rule.writer, out_path.?);
        try rule.writer.writeByte(':');
        for (read.keys()) |path| {
            try rule.writer.writeAll(" \\\n  ");
            try escaped(&rule.writer, path);
        }
        try rule.writer.writeByte('\n');
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = deps, .data = rule.written() });
    }
    return 0;
}

/// Writes `path` as a Makefile's rule reads it: a space with a backslash before it.
fn escaped(w: *std.Io.Writer, path: []const u8) std.Io.Writer.Error!void {
    for (path) |ch| {
        if (ch == ' ') try w.writeByte('\\');
        try w.writeByte(ch);
    }
}
