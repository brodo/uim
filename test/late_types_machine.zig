//! A machine whose conditions and what its call keeps are made of the compiled machine, each in
//! a file of its own that imports no machine: late_types_conditions.zig (`holds_of`) and
//! late_types_kept.zig (`keeps_of`).

const uim = @import("uim");
const conditions = @import("late_types_conditions.zig");
const kept = @import("late_types_kept.zig");

pub const State = struct { ready: bool = true };
/// Whether a try is meant: the route goes on to the operation only for one.
pub const Pick = struct { again: bool };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .canTry, .reads = &.{ .view, .state(.ready) } },
        .{ .name = .wantsAgain, .reads = &.{.payload} },
        .{ .name = .failedOnDisk, .reads = &.{.@"error"} },
    },
    .holds_of = conditions.Of,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .@"try", .do = .to(.@"Try.Route"), .when = .canTry, .payload = Pick },
        } },
        .{ .name = .Failed, .kind = .dialog, .actions = &.{
            .{ .name = .dismiss, .do = .back, .when = .failedOnDisk },
        } },
    },
    .routes = &.{.{
        .name = .@"Try.Route",
        .cases = &.{.{ .when = .wantsAgain, .do = .to(.@"Op.Try") }},
        .otherwise = .stay,
    }},
    .operations = &.{.{
        .name = .@"Op.Try",
        .then = .stay,
        .keeps_of = kept.Of,
        .effects = &.{.Write},
        .errors = &.{.{ .name = .any, .do = .to(.Failed) }},
    }},
    .effects = &.{.{ .name = .Write }},
    .other_errors = &.{.@"Disk.Full"},
};

pub const M = uim.Compiled(machine);
