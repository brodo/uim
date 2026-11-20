//! Refused: an operation an app action runs, in no window, whose `then` is a `.reopenWith`.

const uim = @import("uim");

const Doc = struct { doc: ?u8 = null };

const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .params = Doc, .start = .to(.Home) }},
    .app = &.{.{ .name = .make, .do = .to(.@"Op.Make") }},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .again, .do = .to(.Home) }} }},
    .operations = &.{.{ .name = .@"Op.Make", .then = .reopenWith(.Doc) }},
};

test {
    _ = uim.Compiled(machine).machine;
}
