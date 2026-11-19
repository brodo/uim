//! Refused: an app action, which acts in no window, that goes on to a view.

const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .stay,
    .state = struct {},
    .windows = &.{.{ .name = .Main, .start = .to(.Home) }},
    .app = &.{
        .{ .name = .open, .do = .open(.Main) },
        .{ .name = .home, .do = .to(.Home) },
    },
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .again, .do = .to(.Home) }} }},
};

test {
    _ = uim.Compiled(machine).machine;
}
