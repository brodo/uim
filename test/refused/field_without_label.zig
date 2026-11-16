//! Refused by the checks: a form whose fields type declares labels, with one field it doesn't label.

const std = @import("std");
const uim = @import("uim");

const Note = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,

    pub fn label(field: std.meta.FieldEnum(Note)) []const u8 {
        return switch (field) {
            .title => "Title",
            .body => "",
        };
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{.{ .name = .Note, .type = Note }},
    .views = &.{.{ .name = .Home, .kind = .main, .form = .Note }},
};

test {
    _ = uim.Compiled(machine).machine;
}
