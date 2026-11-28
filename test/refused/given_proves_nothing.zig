//! Refused: an action given a note that may be null opens a dialog that needs one, and its
//! condition holds with none, so it proves nothing.

const uim = @import("uim");

const Id = struct { id: []const u8 };
const Selected = struct { id: ?[]const u8 };

const conditions = struct {
    pub fn idle(_: ?[]const u8, busy: bool) bool {
        return !busy;
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct { busy: bool = false },
    .conditions = &.{.{ .name = .idle, .reads = &.{ .param(.id), .state(.busy) } }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .delete, .do = .to(.Confirm), .when = .idle, .given = Selected },
        } },
        .{ .name = .Confirm, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .cancel, .do = .back }} },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
