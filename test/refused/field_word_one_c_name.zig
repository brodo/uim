//! Refused by the header: a word of a form's field called `hint`, whose function would have the C
//! name of the function that reads the hint of a field.

const std = @import("std");
const uim = @import("uim");

const Note = struct {
    title: ?[]const u8 = null,

    pub fn hint(_: std.meta.FieldEnum(Note)) []const u8 {
        return "A title";
    }
};

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{.{ .name = .Note, .type = Note }},
    .views = &.{.{ .name = .Home, .kind = .main, .form = .Note }},
};

test {
    var buffer: [64]u8 = undefined;
    var discarding: std.Io.Writer.Discarding = .init(&buffer);
    try uim.header.write(uim.Compiled(machine), "t", &discarding.writer);
}
