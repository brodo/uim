//! Refused: a machine that names a model of the app's error where no operation's error can stay
//! the app's: the page's error opens the window, which shows it, so no model would be built.

const uim = @import("uim");

const Model = struct { title: []const u8 };

const machine: uim.Machine = .{
    .start = .stay,
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{ .{ .name = .open, .do = .open(.Doc) }, .{ .name = .page, .do = .to(.@"Op.OpenPage") } },
    .app_error_model = Model,
    .views = &.{.{ .name = .DocView, .kind = .main }},
    .operations = &.{.{ .name = .@"Op.OpenPage", .then = .stay }},
    .errors = &.{.{ .name = .any, .do = .open(.Doc) }},
};

test {
    _ = uim.Compiled(machine).machine;
}
