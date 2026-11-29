//! The values the simulator makes for a payload: a value of an enum is one of its cases, whatever
//! integers back them; an int narrower than three bits takes the values it has; and a candidate
//! of the world's that its field can't hold is a violation that names the field.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const gpa = std.testing.allocator;

/// Cases backed by integers other than their places.
pub const Level = enum(i8) { low = -1, none = 0, high = 7 };
pub const Pick = struct { level: Level, bit: u1, two: i2, count: u2 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{
        .{ .name = .pick, .do = .stay, .payload = Pick },
    } }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core and its world, which offers `count` as a candidate.
const Core = struct {
    count: ?i64 = null,

    const Make = struct {
        count: ?i64 = null,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .count = mk.count });
        }
    };

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn candidates(
        c: *Core,
        a: Allocator,
        _: S.Place,
        field: []const u8,
        _: ?*const Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        const count = c.count orelse return null;
        if (!std.mem.eql(u8, field, "count")) return null;
        const held = try a.create([1]i64);
        held.* = .{count};
        return .{ .int = held };
    }
};

/// The payloads of the messages the session sent, as its history says them.
fn sent(a: Allocator, history: []const S.HistoryEntry) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (history) |entry| {
        if (entry != .message) continue;
        const own = entry.message.own orelse continue;
        try out.appendSlice(a, own.sent.what);
        try out.append(a, '\n');
    }
    return out.items;
}

test "a value of an enum is one of its cases, and an int narrower than three bits one it has" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const mk: Core.Make = .{};
    var text: std.ArrayList(u8) = .empty;
    for (0..4) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 60);
        defer course.deinit();
        if (course.problem) |p| {
            std.debug.print("{s}\n", .{p});
            return error.TestUnexpectedViolation;
        }
        try text.appendSlice(arena.allocator(), try sent(arena.allocator(), course.history));
    }
    for ([_][]const u8{
        "\"level\":\"low\"", "\"level\":\"high\"", "\"bit\":1", "\"two\":1", "\"count\":3",
    }) |value| if (std.mem.indexOf(u8, text.items, value) == null) {
        std.debug.print("no payload holds {s}:\n{s}\n", .{ value, text.items });
        return error.TestExpectedValue;
    };
}

test "a candidate its field can't hold is a violation that names the field" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .count = 9 };
    const v = (try S.simulateScheduled(gpa, &mk, 1, 20)) orelse return error.TestExpectedViolation;
    defer v.deinit();
    try std.testing.expectEqualStrings("the candidate 9 for count is not a u2", v.problem);
}
