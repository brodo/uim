//! Refused by the header and the C ABI: a payload with a union(enum) without a case.

const std = @import("std");
const uim = @import("uim");

const Shape = union(enum) {};
const Pick = struct { shape: ?Shape = null };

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
