//! Refused by the checks: a task whose condition reads a projection, which takes a param a task doesn't have.

const uim = @import("uim");

const Item = struct { id: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .projections = &.{.{ .name = .movable, .of = .param(.id), .type = bool }},
    .conditions = &.{.{ .name = .movable, .reads = &.{.projection(.movable)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Menu), .payload = Item }} },
        .{ .name = .Menu, .kind = .menu, .params = Item, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    .operations = &.{.{ .name = .@"Op.Sync", .then = .stay }},
    .tasks = &.{.{ .name = .Sync, .op = .@"Op.Sync", .when = .movable }},
};

const conditions = struct {
    pub fn movable(value: bool) bool {
        return value;
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
