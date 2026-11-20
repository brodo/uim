//! Refused: a `.reopenWith` an action goes to: it is the `then` of an operation alone.

const uim = @import("uim");

const Doc = struct { doc: ?u8 = null };

const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .params = Doc, .start = .to(.Home) }},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .reopenWith(.Doc) }} }},
};

test {
    _ = uim.Compiled(machine).machine;
}
