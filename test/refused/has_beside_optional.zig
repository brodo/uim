//! Refused by the header and the C ABI: a payload with a field `has_x` beside an optional `x`,
//! which C holds with a `has_x` of its own in front of it.

const std = @import("std");
const uim = @import("uim");

const Pick = struct { count: ?u32 = null, has_count: bool };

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
