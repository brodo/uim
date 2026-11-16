//! Refused by the header and the C ABI: a payload with a list of lists, which gets a struct of its own.

const std = @import("std");
const uim = @import("uim");

const Pick = struct { rows: []const []const i64 };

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
