//! Refused by `App.of`: an app core without the `reopens` hook for an operation whose `then` is a
//! `.reopenWith`.

const std = @import("std");
const uim = @import("uim");

const Doc = struct { doc: ?u8 = null };

const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .params = Doc, .start = .to(.Home) }},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .make, .do = .to(.@"Op.Make") }} }},
    .operations = &.{.{ .name = .@"Op.Make", .then = .reopenWith(.Doc) }},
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
