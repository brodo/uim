//! Refused: a concurrent operation whose `then` is a `.openWith`: it follows its `then` when its
//! call is made, before the call found anything.

const uim = @import("uim");

const Doc = struct { doc: ?u8 = null };

const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .params = Doc, .start = .to(.Home) }},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .make, .do = .to(.@"Op.Make") }} }},
    .operations = &.{.{ .name = .@"Op.Make", .then = .openWith(.Doc, .to(.Home)), .mode = .concurrent }},
};

test {
    _ = uim.Compiled(machine).machine;
}
