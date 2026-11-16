//! Refused by the header and the C ABI: a payload whose list holds an array, which no C type holds.

const std = @import("std");
const uim = @import("uim");

const Row = struct { cells: [4]u8 };
const Pick = struct { rows: []const Row };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .pick, .do = .back, .payload = Pick }} }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
