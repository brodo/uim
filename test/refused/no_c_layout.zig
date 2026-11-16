//! Refused by the header and the C ABI: a payload with an untagged union, which has no C layout.

const std = @import("std");
const uim = @import("uim");

const Either = union { number: i64, text: []const u8 };
const Pick = struct { either: Either };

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
