//! Refused by the checks: a task whose condition reads a param, which a task doesn't have.

const uim = @import("uim");

const Path = struct { path: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .conditions = &.{.{ .name = .hasPath, .reads = &.{.param(.path)} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.File), .payload = Path }} },
        .{ .name = .File, .kind = .dialog, .params = Path, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    .operations = &.{.{ .name = .@"Op.Sync", .then = .stay }},
    .tasks = &.{.{ .name = .Sync, .op = .@"Op.Sync", .when = .hasPath }},
};

const conditions = struct {
    pub fn hasPath(path: []const u8) bool {
        return path.len != 0;
    }
};

test {
    _ = uim.Compiled(machine).machine;
}
