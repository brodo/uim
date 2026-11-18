//! Refused by the header: a view whose name after `shown_` is that of the function that reads a
//! view model by its type.

const std = @import("std");
const uim = @import("uim");

const Model = struct { title: []const u8 };
const Other = struct { count: u32 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .view_model = Model },
        .{ .name = .as_Model, .kind = .main, .view_model = Other },
    },
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
