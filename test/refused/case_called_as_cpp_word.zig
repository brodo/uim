//! Refused by the header: a case with a value called as a word C++20 reserves, which its field in
//! the C struct of the union would be called.

const std = @import("std");
const uim = @import("uim");

const Shape = union(enum) { concept: []const u8, none };
const Pick = struct { shape: Shape };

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
