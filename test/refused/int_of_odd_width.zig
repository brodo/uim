//! Refused by the header and the C ABI: a payload with an int of a width C has no type for.

const std = @import("std");
const uim = @import("uim");

const Where = struct { line: u7 };
const Pick = struct { where: Where };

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
