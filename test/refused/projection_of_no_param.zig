//! Refused by the checks: a projection whose argument is not a param.

const uim = @import("uim");

const State = struct { open: bool = false };
const Item = struct { id: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .projections = &.{.{ .name = .movable, .of = .state(.open), .type = bool }},
    .conditions = &.{.{ .name = .movable, .reads = &.{.projection(.movable)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Menu), .payload = Item }} },
        .{ .name = .Menu, .kind = .menu, .params = Item, .actions = &.{
            .{ .name = .move, .do = .back, .when = .movable },
        } },
    },
};

const conditions = struct {
    pub fn movable(value: bool) bool {
        return value;
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
