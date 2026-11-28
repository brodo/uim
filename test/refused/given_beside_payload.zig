//! Refused: an action is given a param of the name of a field of its payload.

const uim = @import("uim");

const Id = struct { id: []const u8 };
const Selected = struct { id: ?[]const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .open, .do = .to(.Item), .payload = Id, .given = Selected },
        } },
        .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .cancel, .do = .back }} },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
