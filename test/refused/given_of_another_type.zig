//! Refused: an action is given a param of another type than the views declare it with.

const uim = @import("uim");

const Id = struct { id: []const u8 };
const Given = struct { id: u32 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Item), .given = Given }} },
        .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .cancel, .do = .back }} },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
