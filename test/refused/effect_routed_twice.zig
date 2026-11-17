//! Refused by the host: `routesOf` given an effect twice.

const uim = @import("uim");

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{.{ .name = .save, .do = .to(.@"Op.Save") }},
    }},
    .operations = &.{.{ .name = .@"Op.Save", .then = .stay, .effects = &.{ .Save, .Load } }},
    .effects = &.{ .{ .name = .Save }, .{ .name = .Load } },
});
const Host = uim.Host(M);

const Saver = struct {
    pub fn run(_: *Saver, comptime effect: M.Effect, _: *Host.Job, _: M.RequestOf(effect)) !M.ResultOf(effect) {}
};

test {
    var saver: Saver = .{};
    _ = Host.routesOf(&.{ .Save, .Load, .Save }, &saver);
}
