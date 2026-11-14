//! uim-gen: writes the C header of the ABI of one machine. The build compiles
//! it with the machine as the module `machine`, which declares `M`, the
//! compiled machine (`uim.Compiled(...)`).
//!
//!     uim-gen --prefix=<prefix> <out.h>
//!
//! `--prefix` is the one the project passes to `uim.abi.exportAll`.

const std = @import("std");
const uim = @import("uim");
const M = @import("machine").M;

const usage = "usage: uim-gen --prefix=<prefix> <out.h>\n";

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var prefix: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "--prefix=")) {
            prefix = arg["--prefix=".len..];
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
        std.debug.print("uim-gen: the prefix \"{s}\" is not a C identifier\n", .{prefix.?});
        return 1;
    }
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try uim.header.write(M, prefix.?, &out.writer);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = out_path.?, .data = out.written() });
    return 0;
}
