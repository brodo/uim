//! Refused by the header: a word of a union called `tag`, whose function would have the C name of
//! the union's enum of cases.

const std = @import("std");
const uim = @import("uim");

const Shape = union(enum) {
    none,
    label: []const u8,

    pub fn tag(case: std.meta.Tag(Shape)) []const u8 {
        return @tagName(case);
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{.{ .name = .draw, .do = .back, .payload = Shape }},
    }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
