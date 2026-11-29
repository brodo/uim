//! The shelf in a terminal: `zig build shelf` in `uim/` runs it on the file `shelf.txt` of the
//! folder it runs in, with the commands typed on its standard input (shell.zig).

const std = @import("std");
const shell = @import("shell.zig");

pub fn main(init: std.process.Init) !void {
    var in_buffer: [4096]u8 = undefined;
    var out_buffer: [4096]u8 = undefined;
    var in = std.Io.File.stdin().reader(init.io, &in_buffer);
    var out = std.Io.File.stdout().writer(init.io, &out_buffer);
    try shell.run(init.gpa, init.io, std.Io.Dir.cwd(), &in.interface, &out.interface, .{});
}
