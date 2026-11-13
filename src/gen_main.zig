//! uim-gen: compiles a UI machine file into Zig source, or writes the C header
//! of its ABI, or the Zig types of its executors, or writes it as JSON.
//!
//!     uim-gen <machine.ziggy> <out.zig>
//!     uim-gen --header --prefix=<prefix> <machine.ziggy> <out.h>
//!     uim-gen --zig <machine.ziggy> <out.zig>
//!     uim-gen --json [--schema=<ref>] <machine.ziggy> <out.json>
//!
//! The types file is read from beside the machine file: `<machine.ziggy>-schema`.
//! `--prefix` is the one the project passes to `uim.abi.exportAll`. Writing
//! the header prints a note for each value that crosses the ABI as JSON text
//! rather than as a struct. `--schema` gives the JSON a root `$schema`.

const std = @import("std");
const gen = @import("uim").gen;

const usage =
    \\usage: uim-gen <machine.ziggy> <out.zig>
    \\       uim-gen --header --prefix=<prefix> <machine.ziggy> <out.h>
    \\       uim-gen --zig <machine.ziggy> <out.zig>
    \\       uim-gen --json [--schema=<ref>] <machine.ziggy> <out.json>
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const gpa = init.gpa;
    const io = init.io;

    var json = false;
    var header = false;
    var types = false;
    var prefix: ?[]const u8 = null;
    var schema: ?[]const u8 = null;
    var paths: [2][]const u8 = undefined;
    var path_count: usize = 0;
    const args = try init.minimal.args.toSlice(arena);
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--json")) {
            json = true;
        } else if (std.mem.eql(u8, arg, "--header")) {
            header = true;
        } else if (std.mem.eql(u8, arg, "--zig")) {
            types = true;
        } else if (std.mem.startsWith(u8, arg, "--prefix=")) {
            prefix = arg["--prefix=".len..];
        } else if (std.mem.startsWith(u8, arg, "--schema=")) {
            schema = arg["--schema=".len..];
        } else if (std.mem.startsWith(u8, arg, "--") or path_count == paths.len) {
            path_count = 0;
            break;
        } else {
            paths[path_count] = arg;
            path_count += 1;
        }
    }
    if (path_count != paths.len or (schema != null and !json) or (prefix != null) != header or
        @as(u8, @intFromBool(json)) + @intFromBool(header) + @intFromBool(types) > 1)
    {
        std.debug.print(usage, .{});
        return 2;
    }
    const in_path = paths[0];
    const out_path = paths[1];

    const cwd = std.Io.Dir.cwd();
    const text = cwd.readFileAlloc(io, in_path, gpa, .limited(64 * 1024 * 1024)) catch |err| {
        std.debug.print("uim-gen: can't read {s}: {t}\n", .{ in_path, err });
        return 1;
    };
    defer gpa.free(text);
    const types_path = try std.mem.concat(arena, u8, &.{ in_path, "-schema" });
    const types_text = cwd.readFileAlloc(io, types_path, gpa, .limited(64 * 1024 * 1024)) catch |err| {
        std.debug.print("uim-gen: can't read the types file {s}: {t}\n", .{ types_path, err });
        return 1;
    };
    defer gpa.free(types_text);

    var diags: gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var notes: gen.Diagnostics = .init(gpa);
    defer notes.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();

    const source: gen.Source = .{ .machine = text, .types = types_text, .name = std.fs.path.basename(in_path) };
    const result = if (json)
        gen.generateJson(gpa, source, schema, &out.writer, &diags)
    else if (header)
        gen.generateHeader(gpa, source, prefix.?, &out.writer, &diags, &notes)
    else if (types)
        gen.generateTypes(gpa, source, &out.writer, &diags)
    else
        gen.generate(gpa, source, &out.writer, &diags);
    result catch |err| switch (err) {
        error.InvalidMachine => {
            for (diags.messages.items) |msg| std.debug.print("{s}\n", .{msg});
            std.debug.print("uim-gen: {d} problem(s) in {s}\n", .{ diags.messages.items.len, in_path });
            return 1;
        },
        else => return err,
    };

    for (notes.messages.items) |msg| std.debug.print("uim-gen: note: JSON text: {s}\n", .{msg});
    try cwd.writeFile(io, .{ .sub_path = out_path, .data = out.written() });
    return 0;
}
