//! Zig values of the types `uim-gen` writes, as `std.json.Value`s and back:
//! what `host.Executor.typed` turns a job's payload into and its result back
//! from.
//!
//! How a value is typed, as gen_zig.zig writes the types:
//! - an object is a struct with one field per property, named as the property
//! - a string is a `[]const u8`, a boolean a `bool`, an integer an `i64`, a
//!   number an `f64`, a string `enum` a Zig `enum`, an array a `[]const T`
//! - an object of a `{:}T` is a slice of `machine.Entry(T)`, in its order
//! - a `*const T` is the `T` it points to, and `void` is null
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
    if (T == void) return;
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
            if (p.size == .one) {
                const item = try arena.create(p.child);
                item.* = try fromValue(p.child, arena, v);
                return item;
            }
            if (p.size != .slice) @compileError("no JSON value is a " ++ @typeName(T));
            if (comptime isEntry(p.child)) {
                if (v != .object) return error.WrongType;
                const entries = try arena.alloc(p.child, v.object.count());
                for (entries, v.object.keys(), v.object.values()) |*e, key, from|
                    e.* = .{ .key = key, .value = try fromValue(@FieldType(p.child, "value"), arena, from) };
                return entries;
            }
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
    if (T == void) return .null;
    if (T == []const u8 or T == []u8) return .{ .string = x };
    switch (@typeInfo(T)) {
        .bool => return .{ .bool = x },
        .int, .comptime_int => return .{ .integer = x },
        .float, .comptime_float => return .{ .float = x },
        .@"enum" => return .{ .string = @tagName(x) },
        .enum_literal => return .{ .string = @tagName(x) },
        .optional => return if (x) |inner| toValue(arena, inner) else .null,
        .pointer => |p| switch (p.size) {
            .slice => if (comptime isEntry(p.child)) {
                var obj: std.json.ObjectMap = .empty;
                try obj.ensureTotalCapacity(arena, x.len);
                for (x) |e| obj.putAssumeCapacity(e.key, try toValue(arena, e.value));
                return .{ .object = obj };
            } else {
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

/// The struct `T` with each field taken from the field of the same name of
/// `from`, such as a view's params from a `Context`. A field of `from` is
/// `?X`, and `T`'s is `X` or `?X`. Null if `from` lacks a field `T` requires.
/// `T` may be `void`, which takes nothing.
pub fn pick(comptime T: type, from: anytype) ?T {
    if (T == void) return {};
    var out: T = undefined;
    const s = @typeInfo(T).@"struct";
    inline for (s.field_names, s.field_types) |name, F| {
        const v = @field(from, name);
        @field(out, name) = if (@typeInfo(F) == .optional) v else v orelse return null;
    }
    return out;
}

/// The case `tag` of the tagged union `U`, picked from `from` (`pick`).
pub fn pickCase(comptime U: type, tag: std.meta.Tag(U), from: anytype) ?U {
    switch (tag) {
        inline else => |t| {
            const case = pick(@FieldType(U, @tagName(t)), from) orelse return null;
            return @unionInit(U, @tagName(t), case);
        },
    }
}

/// Sets each field of `into`, such as a `Context`, that `from` has and holds
/// a value: `from` is a struct, `void`, or a tagged union of them.
/// `skip(name)` keeps a field as it is.
pub fn merge(into: anytype, from: anytype, skip: anytype) void {
    const T = @TypeOf(from);
    switch (@typeInfo(T)) {
        .void => {},
        .@"union" => switch (from) {
            inline else => |case| merge(into, case, skip),
        },
        .@"struct" => |s| inline for (s.field_names, s.field_types) |name, F| {
            if (!skip.skip(name)) {
                const v = @field(from, name);
                if (@typeInfo(F) == .optional) {
                    if (v) |x| @field(into, name) = x;
                } else @field(into, name) = v;
            }
        },
        else => @compileError("no fields in " ++ @typeName(T)),
    }
}

/// A `skip` for `merge` that keeps no field.
pub const KeepNone = struct {
    pub fn skip(_: KeepNone, _: []const u8) bool {
        return false;
    }
};
pub const keep_none: KeepNone = .{};

/// A `skip` for `merge` that keeps the fields named in `names`.
pub const Keep = struct {
    names: []const []const u8,

    pub fn skip(k: Keep, name: []const u8) bool {
        for (k.names) |n| if (std.mem.eql(u8, n, name)) return true;
        return false;
    }
};

fn isEntry(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "map_entry");
}

/// The name and the data of a value of a tagged union whose field names are
/// error names, such as the `Failure` of a file `uim-gen` wrote.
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
