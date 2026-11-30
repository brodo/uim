//! Refused by `Compiled`: a param of a view and a field of a payload of one name and two types,
//! which an action's context holds as one.

const uim = @import("uim");

const Doc = struct { title: []const u8 };
const Count = struct { title: u32 };

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .actions = &.{.{ .name = .count, .do = .stay, .payload = Count }},
        },
        .{ .name = .Edit, .kind = .main, .params = Doc },
    },
});

test {
    _ = M.Context;
}
