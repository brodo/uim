//! Refused: an action that goes to a name that is no view, route or operation.

const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .to(.Nowhere) }} }},
};

test {
    _ = uim.Compiled(machine).machine;
}
