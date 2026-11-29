//! Refused: an action whose payload is no struct, named where it stands.

const uim = @import("uim");

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .pick, .do = .stay, .payload = u8 }} }},
};

test {
    _ = uim.Compiled(machine).machine;
}
