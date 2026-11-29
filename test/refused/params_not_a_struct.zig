//! Refused: an operation whose params are no struct, named where it stands.

const uim = @import("uim");

const Which = enum { a, b };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .run, .do = .to(.@"Op.Run") }} }},
    .operations = &.{.{ .name = .@"Op.Run", .then = .stay, .params = Which }},
};

test {
    _ = uim.Compiled(machine).machine;
}
