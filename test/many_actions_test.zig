//! A machine of 1100 actions in one view and 1100 cases in one route, in
//! many_actions_machine.zig: the library compiles it and makes its runtime with the compiler's
//! default limit of branches, which the test leaves as it is, the last action and the last
//! case each hand on the constant param they set, and its header is written and its log replayed.
//! The simulator's points of it have none of the 1099 cases that hold for no values, nor the
//! `otherwise` after the last, which always holds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const types = @import("many_actions_machine.zig");
const g = types.M;
const Rt = uim.Runtime(g);
const main = uim.runtime.main_window;
const expect = std.testing.expect;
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
    const shown = rt.start().shown.windows[0];
    try expectEqual(.Home, shown.top().?.view);
    const sent = rt.send(main, .a1097, {}, shown.revision).shown.windows[0];
    try expectEqual(.Home, rt.top(main).?.view);
    _ = rt.send(main, .open, {}, sent.revision);
    try expectEqual(7, rt.top(main).?.params.Item.n);
}

test "the header of the machine of 1100 actions is written" {
    var discarding: std.Io.Writer.Discarding = .init(&.{});
    try uim.header.write(g, "many", &discarding.writer);
    try expect(discarding.count > 0);
}

test "the log of a session of the machine of 1100 actions is written, read back and replayed" {
    const gpa = std.testing.allocator;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: uim.MessageLog(g) = .init(&out.writer, {}, null);
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    rt.recorder = log.recorder();
    const shown = rt.start().shown.windows[0];
    const sent = rt.send(main, .a1097, {}, shown.revision).shown.windows[0];
    _ = rt.send(main, .route, {}, sent.revision);

    var read = try uim.MessageLog(g).Reader.init(gpa, out.written());
    defer read.deinit();
    var again: Core = .{};
    const fresh = Rt.create(gpa, .of(&again));
    defer fresh.destroy();
    var replay = try read.replaying(fresh);
    var count: usize = 0;
    while (try replay.next()) |replayed| : (count += 1) {
        try expect(replayed.event == .shown);
        try expectEqual(null, replayed.differs);
    }
    try expectEqual(3, count);
    try expectEqual(9, fresh.top(main).?.params.Item.n);
}

test "of the 1100 cases of a route and its otherwise, only the last case, which holds, has a point" {
    const S = uim.sim.Simulation(g);
    // 2 views, 1101 actions, the last case and a change from outside that notified nothing.
    try expectEqual(1105, S.points.len);
    for (S.points) |p| switch (p) {
        .case => |x| try expectEqual(1099, x.case),
        .otherwise => return error.TestUnexpectedPoint,
        else => {},
    };
}

test "the last of 1100 cases of a route hands on the constant param it sets" {
    var core: Core = .{};
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    const shown = rt.start().shown.windows[0];
    _ = rt.send(main, .route, {}, shown.revision);
    try expectEqual(9, rt.top(main).?.params.Item.n);
}
