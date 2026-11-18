//! Refused: a way of a route that sets a param no view and no operation declares.

const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .routes = &.{.{
        .name = .@"Export.Route",
        .cases = &.{},
        .otherwise = .to(.Export),
        .otherwise_params = .of(.{ .format = 1 }),
    }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .actions = &.{.{ .name = .@"export", .do = .to(.@"Export.Route") }},
        },
        .{ .name = .Export, .kind = .main },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
