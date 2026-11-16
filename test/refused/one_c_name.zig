//! Refused by the header: two types of one name, in two namespaces, which C names alike.

const std = @import("std");
const uim = @import("uim");

const files = struct {
    const Item = struct { path: []const u8 };
};
const tags = struct {
    const Item = struct { tag: []const u8 };
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{
            .{ .name = .file, .do = .back, .payload = files.Item },
            .{ .name = .tag, .do = .back, .payload = tags.Item },
        },
    }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
