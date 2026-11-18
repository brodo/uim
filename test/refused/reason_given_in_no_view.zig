//! Refused by the checks: a condition that names a reason it gives for no value of what it reads.

const uim = @import("uim");

const State = struct { on: bool = false };
const Off = enum { off, gone };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .on, .reads = &.{.state(.on)}, .why = Off }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .stay, .when = .on }} }},
};

const conditions = struct {
    pub fn on(value: bool) uim.Holds(Off) {
        return if (value) .yes else .{ .no = .off };
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
