//! Refused by the checks: an operation that only reads its subject, but has none.

const uim = @import("uim");

const Folder = struct { path: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .subject = Folder,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .look, .do = .to(.@"Op.Look") }} }},
    .operations = &.{.{ .name = .@"Op.Look", .then = .stay, .mode = .concurrent, .reads = true }},
};

test {
    _ = uim.Compiled(machine).machine;
}
