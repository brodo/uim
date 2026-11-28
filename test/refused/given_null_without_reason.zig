//! Refused: a condition that names its reasons takes as a `T` a param the action is given as a
//! `?T`, so it is not called while nothing is given, and no reason says why.

const uim = @import("uim");

const Id = struct { id: []const u8 };
const Selected = struct { id: ?[]const u8 };
const Why = enum { busy };

const conditions = struct {
    pub fn idle(_: []const u8, busy: bool) uim.Holds(Why) {
        return if (busy) .{ .no = .busy } else .yes;
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct { busy: bool = false },
    .conditions = &.{.{ .name = .idle, .reads = &.{ .param(.id), .state(.busy) }, .why = Why }},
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
