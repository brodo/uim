//! Refused by the host: `routesOf`, which serves many effects, given an executor whose `run` serves one.

const uim = @import("uim");

const N = struct { n: i64 };

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{.{ .name = .save, .do = .to(.@"Op.Save"), .payload = N }},
    }},
    .operations = &.{.{ .name = .@"Op.Save", .then = .stay, .request = N, .effects = &.{.Save} }},
    .effects = &.{.{ .name = .Save, .request = N }},
});
const Host = uim.Host(M);

const Saver = struct {
    pub fn run(_: *Saver, _: *Host.Job, _: N) !void {}
};

test {
    var saver: Saver = .{};
    _ = Host.routesOf(&.{.Save}, &saver);
}
