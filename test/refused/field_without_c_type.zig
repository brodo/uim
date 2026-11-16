//! Refused by the header and the C ABI: the items of a list of a view hold a list of arrays, which no C type holds.

const std = @import("std");
const uim = @import("uim");

const Row = struct { cells: [4]u8 };
const Pick = struct { rows: []const Row };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .lists = &.{.{ .name = .picks, .type = Pick }} }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
