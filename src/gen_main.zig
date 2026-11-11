//! uim-gen: compiles a UI machine file into Zig source.
//!
//!     uim-gen <machine.json> <out.zig>

const std = @import("std");
const gen = @import("uim").gen;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: uim-gen <machine.json> <out.zig>\n", .{});
        return 2;
    }
    const in_path = args[1];
    const out_path = args[2];

    const cwd = std.Io.Dir.cwd();
    const json_text = cwd.readFileAlloc(io, in_path, gpa, .limited(64 * 1024 * 1024)) catch |err| {
        std.debug.print("uim-gen: can't read {s}: {t}\n", .{ in_path, err });
        return 1;
    };
    defer gpa.free(json_text);

    var diags: gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();

    gen.generate(gpa, json_text, std.fs.path.basename(in_path), &out.writer, &diags) catch |err| switch (err) {
        error.InvalidMachine => {
            for (diags.messages.items) |msg| std.debug.print("{s}\n", .{msg});
            std.debug.print("uim-gen: {d} problem(s) in {s}\n", .{ diags.messages.items.len, in_path });
            return 1;
        },
        else => return err,
    };

    try cwd.writeFile(io, .{ .sub_path = out_path, .data = out.written() });
    return 0;
}
