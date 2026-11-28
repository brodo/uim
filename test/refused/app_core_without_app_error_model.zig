//! Refused by `App.of`: an app core without the `appErrorModel` hook for the model of the app's
//! error its machine names.

const std = @import("std");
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
    .errors = &.{.{ .name = .any, .do = .stay }},
};

const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

const Core = struct {
    pub fn state(_: *const Core, _: std.mem.Allocator, _: []const Rt.Running) M.State {
        return .{};
    }
};

test {
    var core: Core = .{};
    _ = Rt.App.of(&core);
}
