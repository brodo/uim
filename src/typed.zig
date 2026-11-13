//! Zig values of the types `uim-gen --zig` writes, as `std.json.Value`s and
//! back: what `host.Executor.typed` turns a job's payload into and its result
//! back from.
//!
//! How a value is typed, as gen_zig.zig writes the types:
//! - an object is a struct with one field per property, named as the property
//! - a string is a `[]const u8`, a boolean a `bool`, an integer an `i64`, a
//!   number an `f64`, a string `enum` a Zig `enum`, an array a `[]const T`
//! - a property that is not required is `?T = null`: absent or null, it is
//!   null, and null, it is left out
//! - a required property that may be null is `?T` without a default: it must
//!   be there, and null is written as null
//! - a schema without a Zig type is a `std.json.Value`, taken and given as it is

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const Error = error{
    OutOfMemory,
    /// A value is not of the type its field says, or not one of an enum's strings.
    WrongType,
    /// A field without a default is not in the object.
    MissingField,
};

/// The value of type `T` that `v` holds, allocated in `arena`. Properties
/// that `T` has no field for are ignored. Strings and `std.json.Value`s may
/// point into `v`.
pub fn fromValue(comptime T: type, arena: Allocator, v: Value) Error!T {
    if (T == Value) return v;
    if (T == []const u8) return if (v == .string) v.string else error.WrongType;
    switch (@typeInfo(T)) {
        .bool => return if (v == .bool) v.bool else error.WrongType,
        .int => return switch (v) {
            .integer => |n| std.math.cast(T, n) orelse error.WrongType,
            .float => |f| if (@round(f) == f and f >= -0x1p63 and f < 0x1p63)
                std.math.cast(T, @as(i64, @intFromFloat(f))) orelse error.WrongType
            else
                error.WrongType,
            .number_string => |s| std.fmt.parseInt(T, s, 10) catch error.WrongType,
            else => error.WrongType,
        },
        .float => return switch (v) {
            .integer => |n| @floatFromInt(n),
            .float => |f| @floatCast(f),
            .number_string => |s| std.fmt.parseFloat(T, s) catch error.WrongType,
            else => error.WrongType,
        },
        .@"enum" => {
            if (v != .string) return error.WrongType;
            return std.meta.stringToEnum(T, v.string) orelse error.WrongType;
        },
        .optional => |o| return if (v == .null) null else try fromValue(o.child, arena, v),
        .pointer => |p| {
            if (p.size != .slice) @compileError("no JSON value is a " ++ @typeName(T));
            if (v != .array) return error.WrongType;
            const items = try arena.alloc(p.child, v.array.items.len);
            for (items, v.array.items) |*item, from| item.* = try fromValue(p.child, arena, from);
            return items;
        },
        .@"struct" => |s| {
            if (v != .object) return error.WrongType;
            var out: T = undefined;
            inline for (s.field_names, s.field_types, s.field_attrs) |name, Field, attrs| {
                if (v.object.get(name)) |item| {
                    @field(out, name) = try fromValue(Field, arena, item);
                } else if (attrs.defaultValue(Field)) |default| {
                    @field(out, name) = default;
                } else return error.MissingField;
            }
            return out;
        },
        else => @compileError("no JSON value is a " ++ @typeName(T)),
    }
}

/// `x` as a `std.json.Value`, allocated in `arena`. A null field with a
/// default is left out; other fields are written in the order of the struct.
/// Strings and `std.json.Value`s point into `x`.
pub fn toValue(arena: Allocator, x: anytype) Allocator.Error!Value {
    const T = @TypeOf(x);
    if (T == Value) return x;
    if (T == []const u8 or T == []u8) return .{ .string = x };
    switch (@typeInfo(T)) {
        .bool => return .{ .bool = x },
        .int, .comptime_int => return .{ .integer = x },
        .float, .comptime_float => return .{ .float = x },
        .@"enum" => return .{ .string = @tagName(x) },
        .enum_literal => return .{ .string = @tagName(x) },
        .optional => return if (x) |inner| toValue(arena, inner) else .null,
        .pointer => |p| switch (p.size) {
            .slice => {
                var items: std.json.Array = try .initCapacity(arena, x.len);
                for (x) |item| items.appendAssumeCapacity(try toValue(arena, item));
                return .{ .array = items };
            },
            // A string literal, or a pointer to a value.
            .one => return if (@typeInfo(p.child) == .array) .{ .string = x } else toValue(arena, x.*),
            else => @compileError("no JSON value is a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            var obj: std.json.ObjectMap = .empty;
            try obj.ensureTotalCapacity(arena, s.field_names.len);
            inline for (s.field_names, s.field_types, s.field_attrs) |name, Field, attrs| {
                const item = @field(x, name);
                const omit = @typeInfo(Field) == .optional and attrs.default_value_ptr != null and item == null;
                if (!omit) obj.putAssumeCapacity(name, try toValue(arena, item));
            }
            return .{ .object = obj };
        },
        else => @compileError("no JSON value is a " ++ @typeName(T)),
    }
}

/// The name and the data of a value of a tagged union whose field names are
/// error names, such as the `Failure` of a file `uim-gen --zig` wrote.
pub fn failureOf(arena: Allocator, failure: anytype) Allocator.Error!struct { []const u8, Value } {
    switch (failure) {
        inline else => |data, tag| return .{ @tagName(tag), try toValue(arena, data) },
    }
}

const Mode = enum { fast, @"very-slow" };

const Item = struct {
    name: []const u8,
    tags: []const []const u8,
    size: ?i64 = null,
};

const Shape = struct {
    count: i64,
    note: ?[]const u8,
    ratio: ?f64 = null,
    mode: ?Mode = null,
    items: ?[]const Item = null,
    any: Value = .null,
};

fn parse(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

fn expectThereAndBack(comptime T: type, arena: Allocator, text: []const u8, back: []const u8) !void {
    const x = try fromValue(T, arena, try parse(arena, text));
    const out = try std.json.Stringify.valueAlloc(arena, try toValue(arena, x), .{});
    try std.testing.expectEqualStrings(back, out);
}

test "a value as a struct and back: absent fields are left out, required nulls stay" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try expectThereAndBack(Shape, a, "{\"count\":2,\"note\":null}", "{\"count\":2,\"note\":null,\"any\":null}");
    try expectThereAndBack(
        Shape,
        a,
        "{\"items\":[{\"tags\":[\"x\"],\"name\":\"a\",\"size\":null},{\"name\":\"b\",\"tags\":[],\"size\":3}]," ++
            "\"mode\":\"very-slow\",\"ratio\":1,\"note\":\"n\",\"count\":2.0,\"extra\":true,\"any\":{\"k\":[1]}}",
        "{\"count\":2,\"note\":\"n\",\"ratio\":1,\"mode\":\"very-slow\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\"]},{\"name\":\"b\",\"tags\":[],\"size\":3}]," ++
            "\"any\":{\"k\":[1]}}",
    );
}

test "a value that doesn't fit the struct" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cases = [_]struct { []const u8, Error }{
        .{ "{\"note\":null}", error.MissingField },
        .{ "{\"count\":1}", error.MissingField },
        .{ "{\"count\":1.5,\"note\":null}", error.WrongType },
        .{ "{\"count\":\"1\",\"note\":null}", error.WrongType },
        .{ "{\"count\":1,\"note\":null,\"mode\":\"slow\"}", error.WrongType },
        .{ "{\"count\":1,\"note\":null,\"items\":[{\"name\":\"a\"}]}", error.MissingField },
        .{ "[]", error.WrongType },
    };
    for (cases) |case| {
        const text, const expected = case;
        try std.testing.expectError(expected, fromValue(Shape, a, try parse(a, text)));
    }
}

test "a failure is its tag's name and its data" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const Failure = union(enum) { @"Git.Conflict": struct { path: []const u8 }, @"Git.Odd": Value };
    const name, const data = try failureOf(a, Failure{ .@"Git.Conflict" = .{ .path = "a.txt" } });
    try std.testing.expectEqualStrings("Git.Conflict", name);
    try std.testing.expectEqualStrings("a.txt", data.object.get("path").?.string);
}
