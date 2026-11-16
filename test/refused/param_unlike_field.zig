//! Refused by the store of the forms: a param of a view of another type than the field of its name in the
//! view's form.

const uim = @import("uim");

const Note = struct { title: ?[]const u8 = null };
const Numbered = struct { title: i64 };

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{.{ .name = .Note, .type = Note }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .actions = &.{.{ .name = .edit, .do = .to(.Edit), .params = .of(.{ .title = 1 }) }},
        },
        .{ .name = .Edit, .kind = .main, .form = .Note, .params = Numbered },
    },
});

test {
    _ = uim.FormStore(M);
}
