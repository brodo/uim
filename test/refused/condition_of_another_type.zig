//! Refused by the checks: a condition whose function takes another type than the variable it reads.

const uim = @import("uim");

const Status = enum { idle, busy };
const Sync = struct { status: Status };
const State = struct { sync: Sync };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .idle, .reads = &.{.state(.@"sync.status")} }},
    .holds = conditions,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .stay, .when = .idle }} }},
};

const conditions = struct {
    pub fn idle(busy: bool) bool {
        return !busy;
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
