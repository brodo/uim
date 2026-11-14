//! Evaluates conditions (ui-machine-format.md, section 6): on the live state
//! as a `std.json.Value` (`evaluate`), and on the Zig types `uim-gen` writes
//! (`compare`, which the generated conditions call).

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

    /// The value at `path`, or null if it doesn't exist. A field left out of
    /// an object that exists is `.null`, as a `?T` that is null.
    pub fn lookup(ctx: Context, path: []const []const u8) ?Value {
        if (path.len == 0) return ctx.live;
        const extra: ?Value = inline for (.{ "view", "params", "payload", "error" }) |name| {
            if (std.mem.eql(u8, path[0], name)) break @field(ctx, name);
        } else return field(ctx.live, path);
        return field(extra orelse return null, path[1..]);
    }

    fn field(v: Value, path: []const []const u8) ?Value {
        if (path.len == 0) return v;
        const parent = json.lookup(v, path[0 .. path.len - 1]) orelse return null;
        if (parent != .object) return null;
        return parent.object.get(path[path.len - 1]) orelse .null;
    }
};

/// Whether `cond` holds. A comparison on a missing variable is false, and a
/// value of the wrong type never matches. A null field and one left out of an
/// object that exists are the same: not present, and null.
pub fn evaluate(cond: m.Condition, ctx: Context) bool {
    return switch (cond) {
        .all => |items| for (items) |c| {
            if (!evaluate(c, ctx)) break false;
        } else true,
        .any => |items| for (items) |c| {
            if (evaluate(c, ctx)) break true;
        } else false,
        .not => |inner| !evaluate(inner.*, ctx),
        .compare => |cmp| compareValue(cmp.test_, ctx.lookup(cmp.path)),
    };
}

fn compareValue(t: m.Test, found: ?Value) bool {
    if (t == .is_present) return (found != null and found.? != .null) == t.is_present;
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

/// What a path finds in a typed value: nothing, a null `?T` at its end, or a value.
pub fn Found(comptime T: type) type {
    return union(enum) { missing, null, value: T };
}

/// The type `path` finds in a value of type `T`, without `?` and `*const`.
/// `void` where no value of `T` holds the path.
pub fn Leaf(comptime T: type, comptime path: []const []const u8) type {
    switch (@typeInfo(T)) {
        .optional => |o| return Leaf(o.child, path),
        .pointer => |p| if (p.size == .one) return Leaf(p.child, path),
        else => {},
    }
    if (path.len == 0) return T;
    if (T == void) return void;
    switch (@typeInfo(T)) {
        .pointer => |p| return if (comptime isEntry(p.child)) Leaf(@FieldType(p.child, "value"), path[1..]) else void,
        .@"struct" => return if (@hasField(T, path[0])) Leaf(@FieldType(T, path[0]), path[1..]) else void,
        .@"union" => |u| {
            for (u.field_types) |Case| if (Leaf(Case, path) != void) return Leaf(Case, path);
            return void;
        },
        else => return void,
    }
}

/// What `path` finds in `x`, a value of a type of the generated file: a step
/// through a null `?T` or a missing field or key finds nothing, and a step
/// through a tagged union reads its active case.
pub fn lookup(comptime path: []const []const u8, x: anytype) Found(Leaf(@TypeOf(x), path)) {
    const T = @TypeOf(x);
    const L = Leaf(T, path);
    switch (@typeInfo(T)) {
        .optional => return if (x) |inner| lookup(path, inner) else if (path.len == 0) .null else .missing,
        .pointer => |p| if (p.size == .one) return lookup(path, x.*),
        else => {},
    }
    if (L == void) return .missing;
    if (path.len == 0) return .{ .value = x };
    switch (@typeInfo(T)) {
        .pointer => {
            for (x) |e| if (std.mem.eql(u8, e.key, path[0])) return lookup(path[1..], e.value);
            return .missing;
        },
        .@"struct" => return lookup(path[1..], @field(x, path[0])),
        .@"union" => switch (x) {
            inline else => |case| return if (Leaf(@TypeOf(case), path) == L) lookup(path, case) else .missing,
        },
        else => comptime unreachable, // `Leaf` is void
    }
}

/// Whether the comparison `t` holds for `path` in `x`. As `evaluate`, a
/// comparison on a missing variable is false, and one on a value of another
/// type never matches. `IsNull` holds for a `?T` that is null where the path
/// up to it exists. A union's case is a string.
pub fn compare(comptime path: []const []const u8, comptime t: m.Test, x: anytype) bool {
    const found = lookup(path, x);
    const kind = comptime kindOf(@FieldType(@TypeOf(found), "value"));
    switch (t) {
        .is_present => |b| return (found == .value) == b,
        .is_null => |b| return found != .missing and (found == .null) == b,
        else => {},
    }
    const v = switch (found) {
        .value => |v| v,
        .missing, .null => return false,
    };
    return switch (t) {
        .is_present, .is_null => unreachable,
        .is_string => |b| (kind == .string) == b,
        .is_numeric => |b| (kind == .number) == b,
        .is_boolean => |b| (kind == .boolean) == b,
        .boolean_equals => |b| if (kind == .boolean) v == b else false,
        .string_equals => |s| if (kind == .string) std.mem.eql(u8, text(v), s) else false,
        .string_matches => |p| if (kind == .string) glob(text(v), p) else false,
        inline .numeric_equals,
        .numeric_less_than,
        .numeric_less_than_equals,
        .numeric_greater_than,
        .numeric_greater_than_equals,
        => |n, tag| if (kind != .number) false else {
            const f: f64 = if (@typeInfo(@TypeOf(v)) == .int) @floatFromInt(v) else v;
            return switch (tag) {
                .numeric_equals => f == n,
                .numeric_less_than => f < n,
                .numeric_less_than_equals => f <= n,
                .numeric_greater_than => f > n,
                .numeric_greater_than_equals => f >= n,
                else => comptime unreachable,
            };
        },
    };
}

const Kind = enum { string, number, boolean, other };

fn kindOf(comptime T: type) Kind {
    return switch (@typeInfo(T)) {
        .@"enum" => .string,
        .int, .float => .number,
        .bool => .boolean,
        else => if (T == []const u8) .string else .other,
    };
}

fn text(v: anytype) []const u8 {
    return if (@typeInfo(@TypeOf(v)) == .@"enum") @tagName(v) else v;
}

fn isEntry(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "map_entry");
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

test "a null field and one left out of an object that exists are the same" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const live = try std.json.parseFromSliceLeaky(Value, arena_state.allocator(), "{\"a\":{\"n\":null}}", .{});
    const ctx: Context = .{ .live = live };
    for ([_][]const []const u8{ &.{ "a", "n" }, &.{ "a", "x" } }) |path| {
        try std.testing.expect(evaluate(.{ .compare = .{ .path = path, .test_ = .{ .is_null = true } } }, ctx));
        try std.testing.expect(evaluate(.{ .compare = .{ .path = path, .test_ = .{ .is_present = false } } }, ctx));
    }
    const deeper: m.Condition = .{ .compare = .{ .path = &.{ "b", "x" }, .test_ = .{ .is_null = true } } };
    try std.testing.expect(!evaluate(deeper, ctx));
}

test "typed: paths through structs, ?T, pointers, maps and unions" {
    const Speed = enum { fast, slow };
    const Repo = struct { path: []const u8, operation: ?Speed = null, count: i64 = 0, ratio: ?f64 = null };
    const Link = struct {
        const Self = @This();
        name: []const u8,
        next: ?*const Self = null,
    };
    const State = struct {
        repo: ?Repo = null,
        ok: bool = true,
        labels: []const m.Entry([]const u8) = &.{},
        link: ?Link = null,
    };
    const Params = union(enum) { a: struct { path: []const u8 }, b: struct { path: ?[]const u8 = null }, c: void };
    const tail: Link = .{ .name = "tail" };
    const s: State = .{
        .repo = .{ .path = "/r", .operation = .slow, .count = 3 },
        .labels = &.{.{ .key = "k", .value = "v" }},
        .link = .{ .name = "head", .next = &tail },
    };
    const none: State = .{};
    const t = std.testing;
    try t.expect(compare(&.{ "repo", "path" }, .{ .string_equals = "/r" }, s));
    try t.expect(compare(&.{ "repo", "operation" }, .{ .string_equals = "slow" }, s));
    try t.expect(compare(&.{ "repo", "operation" }, .{ .string_matches = "s*" }, s));
    try t.expect(compare(&.{ "repo", "count" }, .{ .numeric_greater_than = 2.5 }, s));
    try t.expect(!compare(&.{ "repo", "count" }, .{ .string_equals = "3" }, s));
    try t.expect(compare(&.{"ok"}, .{ .boolean_equals = true }, s));
    try t.expect(compare(&.{ "labels", "k" }, .{ .string_equals = "v" }, s));
    try t.expect(compare(&.{ "labels", "x" }, .{ .is_present = false }, s));
    try t.expect(compare(&.{ "link", "next", "name" }, .{ .string_equals = "tail" }, s));
    try t.expect(compare(&.{ "link", "next", "next" }, .{ .is_null = true }, s));
    // `IsNull` needs the path up to the null; a missing variable never matches.
    try t.expect(compare(&.{ "repo", "ratio" }, .{ .is_null = true }, s));
    try t.expect(!compare(&.{ "repo", "operation" }, .{ .is_null = true }, s));
    try t.expect(compare(&.{ "repo", "operation" }, .{ .is_null = false }, s));
    try t.expect(compare(&.{"repo"}, .{ .is_null = true }, none));
    try t.expect(!compare(&.{ "repo", "operation" }, .{ .is_null = true }, none));
    try t.expect(!compare(&.{ "repo", "operation" }, .{ .is_null = false }, none));
    try t.expect(!compare(&.{ "repo", "count" }, .{ .numeric_equals = 0 }, none));
    try t.expect(compare(&.{ "repo", "count" }, .{ .is_present = false }, none));
    try t.expect(compare(&.{ "repo", "count" }, .{ .is_numeric = true }, s));
    try t.expect(compare(&.{ "repo", "operation" }, .{ .is_string = true }, s));
    try t.expect(!compare(&.{ "repo", "operation" }, .{ .is_string = false }, none));
    // The active case of a union, which may not declare the field.
    const a: Params = .{ .a = .{ .path = "x" } };
    const b: Params = .{ .b = .{} };
    const c: Params = .c;
    try t.expect(compare(&.{"path"}, .{ .string_equals = "x" }, a));
    try t.expect(compare(&.{"path"}, .{ .is_null = true }, b));
    try t.expect(compare(&.{"path"}, .{ .is_present = false }, c));
    try t.expect(!compare(&.{"path"}, .{ .is_null = true }, c));
    // Nothing to read: no value, or no such field.
    try t.expect(compare(&.{"x"}, .{ .is_present = false }, {}));
    try t.expect(!compare(&.{"nothing"}, .{ .is_null = true }, s));
    try t.expect(!compare(&.{ "ok", "deeper" }, .{ .boolean_equals = true }, s));
}
