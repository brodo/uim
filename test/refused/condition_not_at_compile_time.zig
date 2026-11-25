//! Refused by Zig's compiler: a condition tried at compile time whose function reads a global
//! `var`, which compile time can't read. Zig gives no way to tell before its own error, so the
//! error is Zig's, at the line of the function (issue e610940).

const uim = @import("uim");

const State = struct { on: bool = false };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .on, .reads = &.{.state(.on)} }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .stay, .when = .on }} }},
};

var allowed: bool = true;

const conditions = struct {
    pub fn on(value: bool) bool {
        return value and allowed;
    }
};

test {
    // The runtime and the simulator ask it of every action with a `when`.
    _ = uim.Compiled(machine).conditions.canHold(.Home, .{ .view = .Home }, 0);
}
