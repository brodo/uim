//! The executor of the shelf's effects (uim/docs/getting-started.md): it reads and writes the
//! shelf as a file of a folder, a line per book, `x ` before a book that was read and `- ` before
//! one that was not. It runs on a thread of the host's `Io`, and decides nothing.

const std = @import("std");
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Job = uim.Host(M).Job;

// doc:begin store
pub const Store = struct {
    dir: std.Io.Dir,
    sub_path: []const u8 = "shelf.txt",

    /// Runs either effect: `effect` is known at compile time, and so are the types of its
    /// request and its result.
    pub fn run(s: *Store, comptime effect: M.Effect, job: *Job, request: M.RequestOf(effect)) !M.ResultOf(effect) {
        switch (effect) {
            .@"Shelf.Read" => {
                const text = s.dir.readFileAlloc(job.io, s.sub_path, job.arena, .limited(1 << 20)) catch |e|
                    switch (e) {
                        error.FileNotFound => return .{ .books = &.{} },
                        else => return job.fail(.@"Store.Failed", @errorName(e)),
                    };
                return .{ .books = try parse(job.arena, text) };
            },
            .@"Shelf.Write" => {
                const text = try format(job.arena, request.books);
                s.dir.writeFile(job.io, .{ .sub_path = s.sub_path, .data = text }) catch |e|
                    return job.fail(.@"Store.Failed", @errorName(e));
            },
        }
    }
};
// doc:end

/// The books of the text of a shelf's file.
pub fn parse(arena: std.mem.Allocator, text: []const u8) ![]const shelf.Book {
    var books: std.ArrayList(shelf.Book) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len < 2) continue;
        try books.append(arena, .{ .title = line[2..], .read = line[0] == 'x' });
    }
    return books.items;
}

/// The text of a shelf's file of `books`.
pub fn format(arena: std.mem.Allocator, books: []const shelf.Book) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    for (books) |book| try out.writer.print("{s} {s}\n", .{ if (book.read) "x" else "-", book.title });
    return out.written();
}
