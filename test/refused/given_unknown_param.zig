//! Refused: an action is given a field that no view, operation or payload declares as a param.

const uim = @import("uim");

const Given = struct { nope: u32 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .stay, .given = Given }} },
    },
};

test {
    _ = uim.Compiled(machine).machine;
}
