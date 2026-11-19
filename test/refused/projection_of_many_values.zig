//! Refused by the checks: a projection whose answer has too many values to try.

const uim = @import("uim");

const Item = struct { id: []const u8 };
const ItemInfo = struct { name: []const u8, size: u64 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .projections = &.{.{ .name = .infoOf, .of = .param(.id), .type = ?ItemInfo }},
    .conditions = &.{.{ .name = .known, .reads = &.{.projection(.infoOf)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Menu), .payload = Item }} },
        .{ .name = .Menu, .kind = .menu, .params = Item, .actions = &.{
            .{ .name = .move, .do = .back, .when = .known },
        } },
    },
};

const conditions = struct {
    pub fn known(info: ?ItemInfo) bool {
        return info != null;
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
