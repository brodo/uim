//! Refused by the host: `uim.host.every` routed to a source that posts two kinds.

const uim = @import("uim");

const Nothing = struct {};

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .quit, .do = .quit }} }},
    .notifications = &.{ .{ .name = .tick, .type = Nothing }, .{ .name = .tock, .type = Nothing } },
    .sources = &.{.{ .name = .Clock, .posts = &.{ .tick, .tock }, .request = uim.Every }},
});
const Host = uim.Host(M);

test {
    _ = Host.sourceRoute(.Clock, uim.host.every);
}
