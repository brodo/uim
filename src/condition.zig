//! Evaluates conditions (ui-machine-format.md, section 6).

const std = @import("std");
const Value = std.json.Value;
const m = @import("machine.zig");
const json = @import("json.zig");

/// What a condition can read. `$.view`, `$.params`, `$.payload` and `$.error`
/// come from here when set; every other path reads the live state.
pub const Context = struct {
    live: Value,
    view: ?Value = null,
    params: ?Value = null,
    payload: ?Value = null,
    @"error": ?Value = null,

    /// The value at `path`, or null if it doesn't exist.
    pub fn lookup(ctx: Context, path: []const []const u8) ?Value {
        if (path.len == 0) return ctx.live;
        const extra: ?Value = inline for (.{ "view", "params", "payload", "error" }) |name| {
            if (std.mem.eql(u8, path[0], name)) break @field(ctx, name);
        } else return json.lookup(ctx.live, path);
        return json.lookup(extra orelse return null, path[1..]);
    }
};

/// Whether `cond` holds. A comparison on a missing variable is false, and a
/// value of the wrong type never matches.
pub fn evaluate(cond: m.Condition, ctx: Context) bool {
    return switch (cond) {
        .all => |items| for (items) |c| {
            if (!evaluate(c, ctx)) break false;
        } else true,
        .any => |items| for (items) |c| {
            if (evaluate(c, ctx)) break true;
        } else false,
        .not => |inner| !evaluate(inner.*, ctx),
        .compare => |cmp| compare(cmp.test_, ctx.lookup(cmp.path)),
    };
}

fn compare(t: m.Test, found: ?Value) bool {
    if (t == .is_present) return (found != null) == t.is_present;
    const v = found orelse return false;
    const n = json.number(v);
    return switch (t) {
        .string_equals => |s| v == .string and std.mem.eql(u8, v.string, s),
        .string_matches => |p| v == .string and glob(v.string, p),
        .numeric_equals => |x| n != null and n.? == x,
        .numeric_less_than => |x| n != null and n.? < x,
        .numeric_less_than_equals => |x| n != null and n.? <= x,
        .numeric_greater_than => |x| n != null and n.? > x,
        .numeric_greater_than_equals => |x| n != null and n.? >= x,
        .boolean_equals => |b| v == .bool and v.bool == b,
        .is_null => |b| (v == .null) == b,
        .is_string => |b| (v == .string) == b,
        .is_numeric => |b| (n != null) == b,
        .is_boolean => |b| (v == .bool) == b,
        .is_present => unreachable,
    };
}

/// `*` matches any run of characters, `\*` (or `\` before any character) that character.
pub fn glob(value: []const u8, pattern: []const u8) bool {
    if (pattern.len == 0) return value.len == 0;
    if (pattern[0] == '*') {
        var i: usize = 0;
        while (i <= value.len) : (i += 1) if (glob(value[i..], pattern[1..])) return true;
        return false;
    }
    var literal = pattern[0];
    var rest = pattern[1..];
    if (literal == '\\' and rest.len != 0) {
        literal = rest[0];
        rest = rest[1..];
    }
    return value.len != 0 and value[0] == literal and glob(value[1..], rest);
}

test "glob" {
    try std.testing.expect(glob("feature/x", "feature/*"));
    try std.testing.expect(glob("a*b", "a\\*b"));
    try std.testing.expect(!glob("axb", "a\\*b"));
    try std.testing.expect(glob("", "*"));
    try std.testing.expect(!glob("abc", "ab"));
}

test "missing variables and wrong types never match" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const live = try std.json.parseFromSliceLeaky(Value, arena_state.allocator(), "{\"a\":{\"b\":true,\"n\":2}}", .{});
    const ctx: Context = .{ .live = live, .view = .{ .string = "Main" } };
    const yes: m.Condition = .{ .compare = .{ .path = &.{ "a", "b" }, .test_ = .{ .boolean_equals = true } } };
    const missing: m.Condition = .{ .compare = .{ .path = &.{ "a", "c" }, .test_ = .{ .boolean_equals = false } } };
    const wrong: m.Condition = .{ .compare = .{ .path = &.{ "a", "b" }, .test_ = .{ .string_equals = "true" } } };
    const absent: m.Condition = .{ .compare = .{ .path = &.{ "payload", "x" }, .test_ = .{ .is_present = false } } };
    const view: m.Condition = .{ .compare = .{ .path = &.{"view"}, .test_ = .{ .string_equals = "Main" } } };
    const n: m.Condition = .{ .compare = .{ .path = &.{ "a", "n" }, .test_ = .{ .numeric_greater_than = 1 } } };
    try std.testing.expect(evaluate(yes, ctx));
    try std.testing.expect(!evaluate(missing, ctx));
    try std.testing.expect(!evaluate(wrong, ctx));
    try std.testing.expect(evaluate(absent, ctx));
    try std.testing.expect(evaluate(view, ctx));
    try std.testing.expect(evaluate(n, ctx));
    try std.testing.expect(evaluate(.{ .all = &.{ yes, n, .{ .not = &missing } } }, ctx));
}
