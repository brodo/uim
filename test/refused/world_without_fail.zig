//! Refused by the simulator: a world without the hook `fail`, for a machine with an error of
//! error_data that an executor fails with.

const uim = @import("uim");

const Why = struct { why: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .error_data = &.{.{ .name = .@"Save.Failed", .type = Why }},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .save, .do = .to(.@"Op.Save") }} }},
    .operations = &.{.{ .name = .@"Op.Save", .then = .stay, .effects = &.{.Save} }},
    .effects = &.{.{ .name = .Save }},
};

const World = struct {};

test {
    const S = uim.sim.Simulation(uim.Compiled(machine));
    var world: World = .{};
    _ = S.World.of(&world);
}
