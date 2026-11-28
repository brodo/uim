//! Refused by `App.of`: an app core without the `given` hook for what an action of its machine
//! is given.

const std = @import("std");
const uim = @import("uim");

const Id = struct { id: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Item), .given = Id }} },
        .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .cancel, .do = .back }} },
    },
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
