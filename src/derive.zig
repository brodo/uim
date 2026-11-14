//! Types built at compile time from the tables and the types of a machine
//! (ADR 0036): an enum of names, a tagged union with a case per name, the
//! `Context` of the params and payload fields, and the C struct of a type.
//!
//! What Zig 0.17 asks of them:
//! - An enum without names can't be built by `@Enum`, since no array of its
//!   backing type `noreturn` exists. It is written out.
//! - A built struct can't name itself, so where a C struct points to a
//!   struct, the pointer is a `?*const anyopaque`. The layout is the same.
//! - A function a table holds can't name a built type in its signature: the
//!   type would depend on the table and the table on the function. Its body
//!   can.

const std = @import("std");

/// An enum with a case per name, in their order: the value of a case is its
/// index.
pub fn EnumOf(comptime names: []const []const u8) type {
    if (names.len == 0) return enum(noreturn) {};
    var values: [names.len]u16 = undefined;
    for (&values, 0..) |*v, i| v.* = i;
    return @Enum(u16, .exhaustive, names, &values);
}

/// A union tagged by `Tag`, an enum of `names`, with the case of each name of
/// its type in `types`.
pub fn UnionOf(comptime Tag: type, comptime names: []const []const u8, comptime types: []const type) type {
    return @Union(.auto, Tag, names, types[0..names.len], &@splat(.{}));
}

/// A struct with a `?T = null` field for every field name of the structs
/// `sources`, where `T` is the field's type without `?`. Two fields of one
/// name must have one type.
pub fn ContextOf(comptime sources: []const type) type {
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (sources) |S| {
        const s = @typeInfo(S).@"struct";
        next: for (s.field_names, s.field_types) |name, F| {
            const T = ?Bare(F);
            for (names, types) |have, Have| if (std.mem.eql(u8, have, name)) {
                if (Have != T) @compileError("\"" ++ name ++ "\" is a " ++ @typeName(Have) ++ " and a " ++ @typeName(T));
                continue :next;
            };
            names = names ++ .{name};
            types = types ++ .{T};
        }
    }
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (&attrs, types) |*a, T| {
        const none: T = null;
        a.* = .{ .default_value_ptr = @ptrCast(&none) };
    }
    return @Struct(.auto, null, names, types[0..names.len], &attrs);
}

/// `F` without its `?`.
fn Bare(comptime F: type) type {
    return if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
}

/// How a value of `T` is held in C: as a field, as an item of an array and
/// as what a pointer of the ABI points to. A type C can't lay out is a
/// compile error.
pub fn Held(comptime T: type) type {
    if (T == []const u8) return ?[*:0]const u8;
    return switch (@typeInfo(T)) {
        .int => |i| switch (i.bits) {
            8, 16, 32, 64 => T,
            else => @compileError("C has no type for a " ++ @typeName(T)),
        },
        .float => |f| switch (f.bits) {
            32, 64 => T,
            else => @compileError("C has no type for a " ++ @typeName(T)),
        },
        .bool => u8,
        .@"enum" => u32,
        .@"struct" => C(T),
        else => @compileError("no C type holds a " ++ @typeName(T)),
    };
}

/// The C struct of the struct `T`, field by field:
/// - `[]const X` is a pointer `x` and a `usize` `x_len`
/// - `?X` has a `u8` `has_x` in front of it
/// - `?*const X` is a pointer, null when absent
/// - a struct without fields has one `u8` `unused`
/// Every field is zero by default.
pub fn C(comptime T: type) type {
    const s = @typeInfo(T).@"struct";
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (s.field_names, s.field_types) |name, F| {
        const B = Bare(F);
        const pointer = B != []const u8 and @typeInfo(B) == .pointer;
        if (pointer and @typeInfo(B).pointer.size == .one) {
            if (B == F) @compileError(@typeName(T) ++ "." ++ name ++ ": a pointer must be a ?*const");
            names = names ++ .{name};
            types = types ++ .{?*const anyopaque};
            continue;
        }
        if (B != F) {
            names = names ++ .{"has_" ++ name};
            types = types ++ .{u8};
        }
        if (pointer) {
            if (@typeInfo(B).pointer.size != .slice) @compileError("no C type holds a " ++ @typeName(B));
            _ = Item(@typeInfo(B).pointer.child, T);
            names = names ++ .{ name, name ++ "_len" };
            types = types ++ .{ ?*const anyopaque, usize };
        } else {
            names = names ++ .{name};
            types = types ++ .{Held(B)};
        }
    }
    if (names.len == 0) {
        names = &.{"unused"};
        types = &.{u8};
    }
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (&attrs, types) |*a, F| {
        const zero: F = std.mem.zeroes(F);
        a.* = .{ .default_value_ptr = @ptrCast(&zero) };
    }
    return @Struct(.@"extern", null, names, types[0..names.len], &attrs);
}

/// Checks that `X` can be an item of a list of the struct `Owner`: a
/// string, a number, a flag, an enum or a struct. `Owner` itself is one,
/// though its C struct is still being built.
fn Item(comptime X: type, comptime Owner: type) void {
    if (X == Owner or X == []const u8) return;
    switch (@typeInfo(X)) {
        .int, .float, .bool, .@"enum", .@"struct" => {},
        else => @compileError("no C type holds a list of " ++ @typeName(X)),
    }
}

test "an enum, a union and a context from names and types" {
    const Path = struct { path: []const u8, label: ?[]const u8 = null };
    const Pick = struct { count: u32, label: []const u8 };
    const names: []const []const u8 = &.{ "Home", "Op.Sync" };
    const E = EnumOf(names);
    try std.testing.expectEqual(1, @backingInt(E.@"Op.Sync"));
    try std.testing.expectEqual(0, @typeInfo(EnumOf(&.{})).@"enum".field_names.len);
    const U = UnionOf(E, names, &.{ void, Path });
    const u: U = .{ .@"Op.Sync" = .{ .path = "/a" } };
    try std.testing.expectEqualStrings("/a", u.@"Op.Sync".path);
    const none = UnionOf(EnumOf(&.{}), &.{}, &.{});
    try std.testing.expectEqual(0, @typeInfo(none).@"union".field_names.len);
    const Context = ContextOf(&.{ Path, Pick });
    const cx: Context = .{ .count = 3 };
    try std.testing.expectEqual(?u32, @TypeOf(cx.count));
    try std.testing.expectEqual(?[]const u8, @TypeOf(cx.label));
    try std.testing.expectEqual(null, cx.path);
}

test "the C struct of a struct that holds itself and of an int of each width" {
    const Chain = struct {
        const Self = @This();
        name: []const u8,
        next: ?*const Self = null,
        kids: []const Self = &.{},
        small: u8,
        wide: ?i32 = null,
    };
    const H = Held(Chain);
    const s = @typeInfo(H).@"struct";
    const expected = [_][]const u8{ "name", "next", "kids", "kids_len", "small", "has_wide", "wide" };
    try std.testing.expectEqual(expected.len, s.field_names.len);
    inline for (expected, s.field_names) |want, have| try std.testing.expectEqualStrings(want, have);
    try std.testing.expectEqual(.@"extern", s.layout);
    try std.testing.expectEqual(u8, @FieldType(H, "small"));
    try std.testing.expectEqual(i32, @FieldType(H, "wide"));
    const zero: H = .{};
    try std.testing.expectEqual(null, zero.next);
    try std.testing.expectEqual(u8, @FieldType(Held(struct {}), "unused"));
}
