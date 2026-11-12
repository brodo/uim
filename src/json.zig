//! Helpers for `std.json.Value`: deep copies, equality, and the JSON Schema
//! subset the runtime checks payloads, params, requests, results and the live
//! state with.
//!
//! Supported keywords: type, const, enum, properties, required,
//! additionalProperties, propertyNames, items, minItems, minLength, minimum,
//! maximum, minProperties, maxProperties, anyOf, and `$ref` to `#/...` in the
//! root document. Annotations (title, description, ...) are ignored.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const load = @import("load.zig");

/// A deep copy of `v` allocated in `gpa`.
pub fn clone(gpa: Allocator, v: Value) Allocator.Error!Value {
    return switch (v) {
        .null, .bool, .integer, .float => v,
        .number_string => |s| .{ .number_string = try gpa.dupe(u8, s) },
        .string => |s| .{ .string = try gpa.dupe(u8, s) },
        .array => |arr| blk: {
            var out: std.json.Array = try .initCapacity(gpa, arr.items.len);
            for (arr.items) |item| out.appendAssumeCapacity(try clone(gpa, item));
            break :blk .{ .array = out };
        },
        .object => |obj| blk: {
            var out: ObjectMap = .empty;
            try out.ensureTotalCapacity(gpa, obj.count());
            for (obj.keys(), obj.values()) |k, item| out.putAssumeCapacity(try gpa.dupe(u8, k), try clone(gpa, item));
            break :blk .{ .object = out };
        },
    };
}

/// An empty JSON object.
pub fn emptyObject() Value {
    return .{ .object = .empty };
}

/// The number in `v`, if it is one.
pub fn number(v: Value) ?f64 {
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

/// JSON equality: numbers compare by value, objects ignore key order.
pub fn eql(a: Value, b: Value) bool {
    if (number(a)) |x| if (number(b)) |y| return x == y;
    return switch (a) {
        .null => b == .null,
        .bool => |x| b == .bool and b.bool == x,
        .string => |x| b == .string and std.mem.eql(u8, x, b.string),
        .array => |x| b == .array and x.items.len == b.array.items.len and for (x.items, b.array.items) |p, q| {
            if (!eql(p, q)) break false;
        } else true,
        .object => |x| b == .object and x.count() == b.object.count() and for (x.keys(), x.values()) |k, p| {
            const q = b.object.get(k) orelse break false;
            if (!eql(p, q)) break false;
        } else true,
        .integer, .float, .number_string => false,
    };
}

/// Follows `path` through nested objects. Null if a step is missing or not an object.
pub fn lookup(v: Value, path: []const []const u8) ?Value {
    var cur = v;
    for (path) |key| {
        if (cur != .object) return null;
        cur = cur.object.get(key) orelse return null;
    }
    return cur;
}

/// Collects schema violations as "path: message" strings.
pub const Problems = struct {
    arena: Allocator,
    list: std.ArrayList([]const u8) = .empty,

    pub fn ok(p: Problems) bool {
        return p.list.items.len == 0;
    }

    /// The first `max` problems joined with "; ".
    pub fn summary(p: Problems, max: usize) Allocator.Error![]const u8 {
        const n = @min(max, p.list.items.len);
        return std.mem.join(p.arena, "; ", p.list.items[0..n]);
    }

    fn add(p: *Problems, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try p.list.append(p.arena, try p.arena.print(fmt, args));
    }
};

/// Checks `value` against `schema`; `$ref`s resolve against `root`.
/// Problems are allocated in `problems.arena`.
pub fn validate(problems: *Problems, schema: Value, value: Value, root: Value, path: []const u8) Allocator.Error!void {
    const s = switch (schema) {
        .bool => |allowed| return if (!allowed) problems.add("{s}: not allowed", .{path}),
        .object => |obj| obj,
        else => return,
    };
    if (s.count() == 0) return;
    if (s.get("$ref")) |ref| {
        if (ref == .string) if (load.lookupRef(root, ref.string)) |target| {
            try validate(problems, target, value, root, path);
        } else try problems.add("{s}: can't resolve $ref {s}", .{ path, ref.string });
        if (s.count() == 1) return;
    }
    if (s.get("type")) |t| {
        const matches = switch (t) {
            .string => |name| hasType(value, name),
            .array => |names| for (names.items) |name| {
                if (name == .string and hasType(value, name.string)) break true;
            } else false,
            else => true,
        };
        if (!matches) return problems.add("{s}: expected {f}, got {t}", .{ path, std.json.fmt(t, .{}), value });
    }
    if (s.get("const")) |c| if (!eql(value, c))
        try problems.add("{s}: must be {f}", .{ path, std.json.fmt(c, .{}) });
    if (s.get("enum")) |e| if (e == .array) {
        for (e.array.items) |item| {
            if (eql(value, item)) break;
        } else try problems.add("{s}: must be one of {f}", .{ path, std.json.fmt(e, .{}) });
    };
    if (s.get("anyOf")) |alternatives| if (alternatives == .array) {
        var best: ?Problems = null;
        for (alternatives.array.items) |alt| {
            var attempt: Problems = .{ .arena = problems.arena };
            try validate(&attempt, alt, value, root, path);
            if (attempt.ok()) break;
            if (best == null or attempt.list.items.len < best.?.list.items.len) best = attempt;
        } else try problems.add("{s}: matches no alternative ({s})", .{
            path, if (best) |b| try b.summary(2) else "",
        });
    };
    switch (value) {
        .string => |str| if (s.get("minLength")) |min| if (number(min)) |n| {
            if (@as(f64, @floatFromInt(std.unicode.utf8CountCodepoints(str) catch str.len)) < n)
                try problems.add("{s}: shorter than {d}", .{ path, n });
        },
        .integer, .float, .number_string => {
            const x = number(value).?;
            if (s.get("minimum")) |min| if (number(min)) |n| if (x < n)
                try problems.add("{s}: below {d}", .{ path, n });
            if (s.get("maximum")) |max| if (number(max)) |n| if (x > n)
                try problems.add("{s}: above {d}", .{ path, n });
        },
        .array => |arr| {
            if (s.get("minItems")) |min| if (number(min)) |n| {
                if (@as(f64, @floatFromInt(arr.items.len)) < n)
                    try problems.add("{s}: fewer than {d} items", .{ path, n });
            };
            if (s.get("items")) |items| for (arr.items, 0..) |item, i| {
                try validate(problems, items, item, root, try problems.arena.print("{s}[{d}]", .{ path, i }));
            };
        },
        .object => |obj| try validateObject(problems, s, obj, root, path),
        else => {},
    }
}

fn validateObject(
    problems: *Problems,
    s: ObjectMap,
    obj: ObjectMap,
    root: Value,
    path: []const u8,
) Allocator.Error!void {
    const count: f64 = @floatFromInt(obj.count());
    if (s.get("minProperties")) |min| if (number(min)) |n| if (count < n)
        try problems.add("{s}: fewer than {d} properties", .{ path, n });
    if (s.get("maxProperties")) |max| if (number(max)) |n| if (count > n)
        try problems.add("{s}: more than {d} properties", .{ path, n });
    if (s.get("required")) |req| if (req == .array) for (req.array.items) |key| {
        if (key == .string and !obj.contains(key.string))
            try problems.add("{s}: missing \"{s}\"", .{ path, key.string });
    };
    const props: ObjectMap = if (s.get("properties")) |p| (if (p == .object) p.object else .empty) else .empty;
    const extra = s.get("additionalProperties") orelse Value{ .bool = true };
    for (obj.keys(), obj.values()) |key, item| {
        const sub = try problems.arena.print("{s}.{s}", .{ path, key });
        if (s.get("propertyNames")) |names| try validate(problems, names, .{ .string = key }, root, sub);
        if (props.get(key)) |prop| {
            try validate(problems, prop, item, root, sub);
        } else switch (extra) {
            .bool => |allowed| if (!allowed) try problems.add("{s}: unexpected property", .{sub}),
            .object => try validate(problems, extra, item, root, sub),
            else => {},
        }
    }
}

fn hasType(v: Value, name: []const u8) bool {
    const eq = std.mem.eql;
    if (eq(u8, name, "object")) return v == .object;
    if (eq(u8, name, "array")) return v == .array;
    if (eq(u8, name, "string")) return v == .string;
    if (eq(u8, name, "boolean")) return v == .bool;
    if (eq(u8, name, "null")) return v == .null;
    if (eq(u8, name, "number")) return number(v) != null;
    if (eq(u8, name, "integer")) return switch (v) {
        .integer => true,
        // A number without a fractional part is an integer, however it is written.
        .float, .number_string => if (number(v)) |x| std.math.isFinite(x) and @floor(x) == x else false,
        else => false,
    };
    return false;
}

fn parse(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

fn check(arena: Allocator, schema: []const u8, value: []const u8) ![]const []const u8 {
    var problems: Problems = .{ .arena = arena };
    const s = try parse(arena, schema);
    try validate(&problems, s, try parse(arena, value), s, "$");
    return problems.list.items;
}

test "validate" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const obj =
        \\{"type":"object","required":["p"],"additionalProperties":false,
        \\ "properties":{"p":{"type":"string","minLength":1},"n":{"type":"integer","minimum":0}}}
    ;
    try std.testing.expectEqual(0, (try check(a, obj, "{\"p\":\"x\",\"n\":3}")).len);
    try std.testing.expectEqual(1, (try check(a, obj, "{}")).len);
    try std.testing.expectEqual(1, (try check(a, obj, "{\"p\":\"x\",\"q\":1}")).len);
    try std.testing.expectEqual(2, (try check(a, obj, "{\"p\":\"\",\"n\":-1}")).len);
    try std.testing.expectEqual(0, (try check(a, obj, "{\"p\":\"x\",\"n\":3.0}")).len);
    try std.testing.expectEqual(1, (try check(a, obj, "{\"p\":\"x\",\"n\":3.5}")).len);
    const refs =
        \\{"$defs":{"P":{"enum":["a","b"]}},"anyOf":[{"$ref":"#/$defs/P"},{"type":"null"}]}
    ;
    try std.testing.expectEqual(0, (try check(a, refs, "\"a\"")).len);
    try std.testing.expectEqual(0, (try check(a, refs, "null")).len);
    try std.testing.expectEqual(1, (try check(a, refs, "\"c\"")).len);
}

test "eql and clone" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const v = try parse(a, "{\"x\":[1,2.0,{\"y\":null}],\"z\":\"s\"}");
    const c = try clone(a, v);
    try std.testing.expect(eql(v, c));
    try std.testing.expect(eql(try parse(a, "{\"z\":\"s\",\"x\":[1.0,2,{\"y\":null}]}"), c));
    try std.testing.expect(!eql(try parse(a, "{\"z\":\"t\",\"x\":[1,2,{\"y\":null}]}"), c));
}
