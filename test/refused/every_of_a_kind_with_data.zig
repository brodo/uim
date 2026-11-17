//! Refused by the host: `uim.host.every` routed to a source whose kind carries neither nothing nor a time.

const uim = @import("uim");

const Count = struct { n: u32 };

const M = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .quit, .do = .quit }} }},
    .notifications = &.{.{ .name = .tick, .type = Count }},
    .sources = &.{.{ .name = .Clock, .posts = &.{.tick}, .request = uim.Every }},
});
const Host = uim.Host(M);

test {
    _ = Host.sourceRoute(.Clock, uim.host.every);
}
