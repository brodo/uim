//! The cases of `Payload` where two payload types share a name without their namespace: the
//! machine compiles and runs, and only its C header refuses the two, which would have one C
//! name (test/refused/one_c_name.zig).

const std = @import("std");
const uim = @import("uim");

const files = struct {
    const Item = struct { path: []const u8 };
};
const tags = struct {
    const Item = struct { tag: []const u8 };
};
const Pick = struct { count: u32 };
/// A type called as the case of no payload.
const none = struct { why: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{
            .{ .name = .file, .do = .stay, .payload = files.Item },
            .{ .name = .tag, .do = .stay, .payload = tags.Item },
            .{ .name = .pick, .do = .stay, .payload = Pick },
            .{ .name = .skip, .do = .stay, .payload = none },
            .{ .name = .quit, .do = .quit },
        },
    }},
};

const M = uim.Compiled(machine);

test "a payload type is a case of its name, and of its whole name where another shares the name" {
    const names = @typeInfo(M.Payload).@"union".field_names;
    try std.testing.expectEqual(5, names.len);
    try std.testing.expectEqualStrings("none", names[0]);
    try std.testing.expectEqualStrings(@typeName(files.Item), names[1]);
    try std.testing.expectEqualStrings(@typeName(tags.Item), names[2]);
    try std.testing.expectEqualStrings("Pick", names[3]);
    try std.testing.expectEqualStrings(@typeName(none), names[4]);

    const file = M.payloadOf(.file, .{ .path = "a" });
    const tag = M.payloadOf(.tag, .{ .tag = "b" });
    try std.testing.expectEqualStrings("a", @field(file, @typeName(files.Item)).path);
    try std.testing.expectEqualStrings("b", @field(tag, @typeName(tags.Item)).tag);
    try std.testing.expectEqual(3, M.payloadOf(.pick, .{ .count = 3 }).Pick.count);
}

test "a machine of two payload types of one name runs" {
    const R = uim.Runtime(M);
    const Core = struct {
        pub fn state(_: *const @This(), _: std.mem.Allocator, _: []const R.Running) M.State {
            return .{};
        }
    };
    var core: Core = .{};
    const rt: *R = .create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    const main = uim.runtime.main_window;
    const file = rt.send(main, .file, .{ .path = "a" }, 1);
    const revision = file.shown.windows[0].revision;
    try std.testing.expect(rt.send(main, .tag, .{ .tag = "b" }, revision) == .shown);
}
