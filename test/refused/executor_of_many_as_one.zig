//! Refused by the host: `Executor.typed`, which serves one effect, given an executor whose `run` serves many.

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
    pub fn run(_: *Saver, comptime _: M.Effect, _: *Host.Job, _: N) !void {}
};

test {
    var saver: Saver = .{};
    _ = Host.Executor.typed(.Save, &saver);
}
