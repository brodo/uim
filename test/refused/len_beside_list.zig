//! Refused by the header and the C ABI: a payload with a field `x_len` beside a list `x`, which C
//! holds with an `x_len` of its own beside it.

const std = @import("std");
const uim = @import("uim");

const Pick = struct { lines: []const i64, lines_len: u64 };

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
