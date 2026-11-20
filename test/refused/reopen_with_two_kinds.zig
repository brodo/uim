//! Refused: an operation whose own `then` reopens its window as one kind, and an action's
//! `then` as another: `reopens` gives the params of one kind per operation.

const uim = @import("uim");

const Doc = struct { doc: ?u8 = null };
const Sheet = struct { sheet: ?u8 = null };

const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{
        .{ .name = .Doc, .params = Doc, .start = .to(.Home) },
        .{ .name = .Sheet, .params = Sheet, .start = .to(.Home) },
    },
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{
        .{ .name = .make, .do = .to(.@"Op.Make") },
        .{ .name = .sheet, .do = .to(.@"Op.Make"), .then = .reopenWith(.Sheet) },
    } }},
    .operations = &.{.{ .name = .@"Op.Make", .then = .reopenWith(.Doc) }},
};

test {
    _ = uim.Compiled(machine).machine;
}
