//! Refused by the header and the C ABI: the data of a notification with a float of a width C has no type for.

const std = @import("std");
const uim = @import("uim");

const Saved = struct { ratio: ?f16 = null };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main }},
    .notifications = &.{.{ .name = .Saved, .type = Saved }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
