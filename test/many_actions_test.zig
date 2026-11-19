//! A machine of 1100 actions in one view and 1100 cases in one route, in
//! many_actions_machine.zig: the library compiles it and makes its runtime with the compiler's
//! default limit of branches, which the test leaves as it is, and the last action and the last
//! case each hand on the constant param they set.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const types = @import("many_actions_machine.zig");
const g = types.M;
const Rt = uim.Runtime(g);
const expectEqual = std.testing.expectEqual;

const Core = struct {
    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) types.State {
        return .{};
    }
};

test "the last of 1100 actions hands on the constant param it sets" {
    try expectEqual(1101, @typeInfo(g.Action).@"enum".field_names.len);
    var core: Core = .{};
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    const shown = rt.start().shown;
    try expectEqual(.Home, shown.top().view);
    _ = rt.send(.a1097, {}, shown.revision);
    try expectEqual(.Home, rt.top().?.view);
    _ = rt.send(.open, {}, rt.revision);
    try expectEqual(7, rt.top().?.params.Item.n);
}

test "the last of 1100 cases of a route hands on the constant param it sets" {
    var core: Core = .{};
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    const shown = rt.start().shown;
    _ = rt.send(.route, {}, shown.revision);
    try expectEqual(9, rt.top().?.params.Item.n);
}
