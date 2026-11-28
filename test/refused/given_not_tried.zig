//! Refused: an action given a note that may be null opens a dialog that needs one, and its
//! condition reads a string beside the note, which has too many values to try, so it proves
//! nothing, though it holds for no note.

const uim = @import("uim");

const Id = struct { id: []const u8 };
const Selected = struct { id: ?[]const u8 };

const conditions = struct {
    pub fn titled(id: ?[]const u8, title: []const u8) bool {
        return id != null and title.len != 0;
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct { title: []const u8 = "" },
    .conditions = &.{.{ .name = .titled, .reads = &.{ .param(.id), .state(.title) } }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .delete, .do = .to(.Confirm), .when = .titled, .given = Selected },
        } },
        .{ .name = .Confirm, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .cancel, .do = .back }} },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
