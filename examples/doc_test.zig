//! The docs show the example's code as it is. A doc names the part of a file it shows on the line
//! before the block, `<!-- shelf: core.zig calls -->`, and the block holds the lines between
//! `doc:begin calls` and `doc:end` of `examples/shelf/core.zig`. The build copies the docs and the
//! example beside this file, which reads both.

const std = @import("std");

const docs = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "getting-started.md", .text = @embedFile("docs/getting-started.md") },
    .{ .name = "simulation.md", .text = @embedFile("docs/simulation.md") },
};

const files = [_]struct { name: []const u8, text: []const u8 }{
    .{ .name = "abi.zig", .text = @embedFile("shelf/abi.zig") },
    .{ .name = "core.zig", .text = @embedFile("shelf/core.zig") },
    .{ .name = "machine.zig", .text = @embedFile("shelf/machine.zig") },
    .{ .name = "shelf_test.zig", .text = @embedFile("shelf/shelf_test.zig") },
    .{ .name = "shell.c", .text = @embedFile("shelf/shell.c") },
    .{ .name = "shell.zig", .text = @embedFile("shelf/shell.zig") },
    .{ .name = "store.zig", .text = @embedFile("shelf/store.zig") },
    .{ .name = "world.zig", .text = @embedFile("shelf/world.zig") },
};

test "each block a doc shows of the example is the part of the file it names" {
    var shown: usize = 0;
    for (docs) |doc| {
        var lines = std.mem.splitScalar(u8, doc.text, '\n');
        var n: usize = 0;
        while (lines.next()) |line| {
            n += 1;
            const marker = std.mem.trim(u8, line, " ");
            if (!std.mem.startsWith(u8, marker, "<!-- shelf: ")) continue;
            var words = std.mem.tokenizeScalar(u8, marker["<!-- shelf: ".len..], ' ');
            const file = words.next().?;
            const part = words.next().?;
            const fence = lines.next() orelse "";
            if (!std.mem.startsWith(u8, fence, "```")) return fail(doc.name, n, "no block follows it", .{});
            const block_start = lines.index.?;
            while (lines.next()) |l| if (std.mem.eql(u8, l, "```")) break;
            const block = doc.text[block_start .. lines.index.? - "```\n".len];
            const region = regionOf(file, part) orelse return fail(doc.name, n, "{s} has no part {s}", .{ file, part });
            if (!std.mem.eql(u8, block, region)) {
                return fail(doc.name, n, "the block differs from {s} {s}:\n{s}", .{ file, part, region });
            }
            shown += 1;
        }
    }
    try std.testing.expect(shown != 0);
}

/// The lines of `file` between the marks of `part`, each with its newline.
fn regionOf(file: []const u8, part: []const u8) ?[]const u8 {
    const text = for (files) |f| {
        if (std.mem.eql(u8, f.name, file)) break f.text;
    } else return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var start: ?usize = null;
    while (lines.next()) |line| {
        const mark = std.mem.trim(u8, line, " /*");
        if (start) |s| {
            if (std.mem.eql(u8, mark, "doc:end")) return text[s .. lines.index.? - line.len - 1];
        } else if (std.mem.startsWith(u8, mark, "doc:begin ") and std.mem.eql(u8, mark["doc:begin ".len..], part)) {
            start = lines.index.?;
        }
    }
    return null;
}

fn fail(doc: []const u8, line: usize, comptime fmt: []const u8, args: anytype) error{TestUnexpectedResult} {
    std.debug.print("{s}:{d}: " ++ fmt ++ "\n", .{ doc, line } ++ args);
    return error.TestUnexpectedResult;
}
