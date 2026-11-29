//! Helpers for the Zig values of the types of a machine:
//! a deep copy, and taking the fields of one struct from another by name,
//! which is how a view's params and an operation's request come out of a
//! `Context`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const must = @import("must.zig").must;

const no_copy = "no copy of a ";

/// A deep copy of `x`, a value of the types of a machine, in `arena`. Without
/// memory it aborts, as the runtime does. It takes no type it could not copy whole: a slice or an
/// array with a sentinel, an `std.ArrayList`.
pub fn clone(arena: Allocator, x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .void, .bool, .int, .float, .@"enum" => return x,
        .optional => return if (x) |inner| clone(arena, inner) else null,
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.sentinel_ptr != null) @compileError(no_copy ++ @typeName(T) ++ ", which ends in a sentinel");
                if (p.child == u8) return must(arena.dupe(u8, x));
                if (comptime impossible(p.child)) return &.{};
                const items = must(arena.alloc(p.child, x.len));
                for (items, x) |*item, from| item.* = clone(arena, from);
                return items;
            },
            .one => {
                const item = must(arena.create(p.child));
                item.* = clone(arena, x.*);
                return item;
            },
            else => @compileError("no copy of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            // Its copy would have the capacity of the list it was copied from.
            if (comptime isList(T)) @compileError(no_copy ++ @typeName(T) ++ ": copy its items");
            var out: T = undefined;
            inline for (s.field_names) |name| @field(out, name) = clone(arena, @field(x, name));
            return out;
        },
        .array => |a| {
            if (a.sentinel_ptr != null) @compileError(no_copy ++ @typeName(T) ++ ", which ends in a sentinel");
            var out: T = undefined;
            for (&out, x) |*to, from| to.* = clone(arena, from);
            return out;
        },
        .@"union" => switch (x) {
            inline else => |case, tag| return @unionInit(T, @tagName(tag), clone(arena, case)),
        },
        else => @compileError("no copy of a " ++ @typeName(T)),
    }
}

/// Does `clone` take `T`, and `eql` compare two of it all the way down? So it is for what is made
/// of bools, numbers, enums, tagged unions, structs, arrays, slices, `?T` and pointers to one
/// value. It is not for a hash map, a union without a tag, an `std.mem.Allocator`, an `*anyopaque`
/// or a function pointer, nor for a slice or an array with a sentinel, nor for an `std.ArrayList`,
/// whose copy would have the capacity of the list it was copied from.
pub fn copyable(comptime T: type) bool {
    return comptime copyableIn(T, &.{});
}

/// `copyable`, where the types of `within` are being asked of: a type that holds itself is
/// copyable where the rest of it is.
fn copyableIn(comptime T: type, comptime within: []const type) bool {
    @setEvalBranchQuota(1_000_000);
    for (within) |Asked| if (Asked == T) return true;
    const inner: []const type = &(within[0..within.len].* ++ [_]type{T});
    return switch (@typeInfo(T)) {
        .void, .bool, .int, .float, .@"enum" => true,
        .optional => |o| copyableIn(o.child, inner),
        .pointer => |p| switch (p.size) {
            .slice => p.sentinel_ptr == null and copyableIn(p.child, inner),
            .one => copyableIn(p.child, inner),
            else => false,
        },
        .@"struct" => |s| !isList(T) and for (s.field_types) |Field| {
            if (!copyableIn(Field, inner)) break false;
        } else true,
        .array => |a| a.sentinel_ptr == null and copyableIn(a.child, inner),
        .@"union" => |u| u.tag_type != null and for (u.field_types) |Case| {
            if (!copyableIn(Case, inner)) break false;
        } else true,
        else => false,
    };
}

/// Is `T`, a struct, an `std.ArrayList` of some alignment?
fn isList(comptime T: type) bool {
    if (!@hasField(T, "items") or !@hasField(T, "capacity")) return false;
    const items = @typeInfo(@FieldType(T, "items"));
    if (items != .pointer or items.pointer.size != .slice) return false;
    const Of = items.pointer.child;
    if (T == std.array_list.Aligned(Of, null)) return true;
    const alignment = items.pointer.attrs.@"align" orelse return false;
    return T == std.array_list.Aligned(Of, .fromByteUnits(alignment));
}

/// Is there no value of `T`? So it is for the enum of the operations of a
/// machine without operations, for a union none of whose cases has a value,
/// and for a struct that holds one of them. A list of such a type is always
/// empty.
pub fn impossible(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"enum" => |e| e.field_names.len == 0,
        .@"union" => |u| for (u.field_types) |Case| {
            if (!impossible(Case)) break false;
        } else true,
        .@"struct" => |s| for (s.field_types) |Field| {
            if (impossible(Field)) break true;
        } else false,
        else => false,
    };
}

/// Are `a` and `b`, values of the types of a machine, the same all the way down?
pub fn eql(a: anytype, b: @TypeOf(a)) bool {
    const T = @TypeOf(a);
    switch (@typeInfo(T)) {
        .void => return true,
        .bool, .int, .float, .@"enum" => return a == b,
        .optional => {
            if (a == null or b == null) return (a == null) == (b == null);
            return eql(a.?, b.?);
        },
        .pointer => |p| switch (p.size) {
            .slice => {
                if (a.len != b.len) return false;
                if (p.child == u8) return std.mem.eql(u8, a, b);
                if (comptime impossible(p.child)) return true;
                for (a, b) |x, y| if (!eql(x, y)) return false;
                return true;
            },
            .one => return eql(a.*, b.*),
            else => @compileError("no comparison of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            inline for (s.field_names) |name| if (!eql(@field(a, name), @field(b, name))) return false;
            return true;
        },
        .array => {
            for (a, b) |x, y| if (!eql(x, y)) return false;
            return true;
        },
        .@"union" => {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            switch (a) {
                inline else => |case, tag| return eql(case, @field(b, @tagName(tag))),
            }
        },
        else => @compileError("no comparison of a " ++ @typeName(T)),
    }
}

/// `x` as a log holds it: `T.logged(x)` where its type `T`, a struct, a
/// union or an enum, declares `pub fn logged(x: T) T`, and `x` itself
/// otherwise. `logged` is a projection: what it gives, it gives again.
pub fn logged(x: anytype) @TypeOf(x) {
    const T = @TypeOf(x);
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => if (comptime std.meta.hasFn(T, "logged")) T.logged(x) else x,
        else => x,
    };
}

/// Hands `x`, a value of the types of a machine, all the way down to
/// `hasher`, which has `update(bytes)`, as `std.hash.Wyhash` does: values
/// that are the same all the way down, a float by its bits and every NaN as
/// one, hand it the same bytes, and each length and each case is handed with
/// them. Each value is handed as a log holds it (`logged`).
pub fn hash(hasher: anytype, value: anytype) void {
    const T = @TypeOf(value);
    const x = logged(value);
    switch (@typeInfo(T)) {
        .void => {},
        .bool => hasher.update(&[_]u8{@intFromBool(x)}),
        .int => |i| word(hasher, @as(@Int(i.signedness, 128), x)),
        .float => |f| {
            // Every NaN is one, as a log reads one back.
            const one = if (std.math.isNan(x)) std.math.nan(T) else x;
            word(hasher, @as(@Int(.unsigned, f.bits), @bitCast(one)));
        },
        .@"enum" => word(hasher, @backingInt(x)),
        .optional => if (x) |inner| {
            hasher.update(&[_]u8{1});
            hash(hasher, inner);
        } else hasher.update(&[_]u8{0}),
        .pointer => |p| switch (p.size) {
            .slice => {
                word(hasher, x.len);
                if (p.child == u8) return hasher.update(x);
                if (comptime impossible(p.child)) return;
                for (x) |item| hash(hasher, item);
            },
            .one => hash(hasher, x.*),
            else => @compileError("no hash of a " ++ @typeName(T)),
        },
        .@"struct" => |s| inline for (s.field_names) |name| hash(hasher, @field(x, name)),
        .@"union" => {
            if (comptime impossible(T)) unreachable;
            switch (x) {
                inline else => |case, tag| {
                    word(hasher, @backingInt(tag));
                    hash(hasher, case);
                },
            }
        },
        else => @compileError("no hash of a " ++ @typeName(T)),
    }
}

/// A number, as the 16 bytes of its value.
fn word(hasher: anytype, x: anytype) void {
    const wide: u128 = switch (@typeInfo(@TypeOf(x)).int.signedness) {
        .signed => @bitCast(@as(i128, x)),
        .unsigned => x,
    };
    hasher.update(std.mem.asBytes(&std.mem.nativeToLittle(u128, wide)));
}

/// A value of `T`, a type of a machine, with nothing in it: the empty
/// string, 0, false, the first case of an enum, the first case of a union
/// that isn't a pointer, an empty list or map, and null where a value may be
/// absent.
pub fn blank(comptime T: type) T {
    if (T == void) return {};
    switch (@typeInfo(T)) {
        .bool => return false,
        .int, .float => return 0,
        .@"enum" => |e| {
            if (e.field_names.len == 0) @compileError("no blank " ++ @typeName(T) ++ ": it has no case");
            return @field(T, e.field_names[0]);
        },
        .optional => return null,
        .pointer => |p| {
            if (p.size != .slice) @compileError("no blank " ++ @typeName(T));
            return &.{};
        },
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, Field| @field(out, name) = blank(Field);
            return out;
        },
        .@"union" => |u| {
            inline for (u.field_names, u.field_types) |name, Case| {
                const pointer = @typeInfo(Case) == .pointer and @typeInfo(Case).pointer.size == .one;
                if (comptime !pointer) return @unionInit(T, name, blank(Case));
            }
            @compileError("no blank " ++ @typeName(T) ++ ": every case is a pointer");
        },
        else => @compileError("no blank " ++ @typeName(T)),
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
/// a value: `from` is a struct, `void`, an optional or a tagged union of
/// them, such as the action of a call with its payload.
pub fn merge(into: anytype, from: anytype) void {
    const T = @TypeOf(from);
    switch (@typeInfo(T)) {
        .void => {},
        .optional => if (from) |x| merge(into, x),
        .@"union" => switch (from) {
            inline else => |case| merge(into, case),
        },
        .@"struct" => |s| inline for (s.field_names, s.field_types) |name, F| {
            const v = @field(from, name);
            if (@typeInfo(F) == .optional) {
                if (v) |x| @field(into, name) = x;
            } else @field(into, name) = v;
        },
        else => @compileError("no fields in " ++ @typeName(T)),
    }
}

const Item = struct {
    name: []const u8,
    tags: []const []const u8,
    size: ?i64 = null,
};

test "a clone shares no memory with its source" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const Link = struct {
        const Self = @This();
        name: []const u8,
        next: ?*const Self = null,
    };
    const Params = union(enum) { none: void, item: Item, link: Link };
    var name = "abc".*;
    var tag = "t".*;
    const tags = [_][]const u8{&tag};
    const from: Params = .{ .item = .{ .name = &name, .tags = &tags, .size = 3 } };
    const copy = clone(arena_state.allocator(), from);
    name[0] = 'x';
    tag[0] = 'x';
    try std.testing.expectEqualStrings("abc", copy.item.name);
    try std.testing.expectEqualStrings("t", copy.item.tags[0]);
    try std.testing.expectEqual(3, copy.item.size.?);
    const tail: Link = .{ .name = "tail" };
    const head: Params = .{ .link = .{ .name = "head", .next = &tail } };
    const linked = clone(arena_state.allocator(), head);
    try std.testing.expect(linked.link.next.? != &tail);
    try std.testing.expectEqualStrings("tail", linked.link.next.?.name);
    const none: Params = .{ .none = {} };
    try std.testing.expectEqual({}, clone(arena_state.allocator(), none).none);
}

test "a type is copyable where clone copies it whole and eql compares it all the way down" {
    const Link = struct {
        const Self = @This();
        name: []const u8,
        next: ?*const Self = null,
        rest: []const Self = &.{},
    };
    const Kind = enum { a, b };
    const Shape = union(enum) { none: void, item: Item, link: Link, kinds: [2]Kind };
    // Plain values, and what holds them, a type that holds itself among them.
    inline for (.{ void, bool, u7, i128, f64, Kind, []const u8, []u8, ?[]const u8, *const Item, Item, Link, Shape }) |T|
        try std.testing.expect(copyable(T));
    // What `clone` does not take.
    const Untagged = union { a: u8, b: []const u8 };
    inline for (.{
        std.StringHashMapUnmanaged(u8),
        std.AutoHashMapUnmanaged(u8, u8),
        Untagged,
        std.mem.Allocator,
        *anyopaque,
        *const fn () void,
        [:0]const u8,
        [3:0]u8,
        [*]const u8,
        std.ArrayList(u8),
        std.array_list.Aligned(u32, .@"16"),
        struct { names: std.ArrayList([]const u8) },
        union(enum) { list: std.ArrayList(u8), none },
        ?*const anyopaque,
    }) |T| try std.testing.expect(!copyable(T));
}

test "values compare all the way down, and a blank one has nothing in it" {
    const Params = union(enum) { none: void, item: Item };
    const a: Params = .{ .item = .{ .name = "a", .tags = &.{ "x", "y" }, .size = 3 } };
    var name = "a".*;
    const same: Params = .{ .item = .{ .name = &name, .tags = &.{ "x", "y" }, .size = 3 } };
    const other: Params = .{ .item = .{ .name = "a", .tags = &.{"x"}, .size = 3 } };
    const sizeless: Params = .{ .item = .{ .name = "a", .tags = &.{ "x", "y" } } };
    const none: Params = .{ .none = {} };
    try std.testing.expect(eql(a, same));
    try std.testing.expect(!eql(a, other));
    try std.testing.expect(!eql(a, sizeless));
    try std.testing.expect(!eql(a, none));
    const empty: Item = .{ .name = "", .tags = &.{} };
    try std.testing.expect(eql(empty, blank(Item)));
    // A blank union is its first case that isn't a pointer, blank.
    const Nested = union(enum) {
        const Self = @This();
        inner: *const Self,
        item: Item,
    };
    try std.testing.expect(eql(Nested{ .item = empty }, blank(Nested)));
}

test "a blank enum is its first case, whatever integers back its cases" {
    const Level = enum(u8) { low = 1, high = 2 };
    try std.testing.expectEqual(Level.low, blank(Level));
    const Signed = enum(i8) { below = -1, above = 7 };
    var level = blank(struct { signed: Signed, level: Level });
    _ = &level;
    try std.testing.expectEqual(Signed.below, level.signed);
}

test "values that are the same all the way down hash the same, and every NaN as one" {
    const Params = union(enum) { none: void, item: Item, ratio: f64 };
    const Of = struct {
        fn hashOf(x: Params) u64 {
            var h: std.hash.Wyhash = .init(0);
            hash(&h, x);
            return h.final();
        }
    };
    var name = "a".*;
    const a: Params = .{ .item = .{ .name = "a", .tags = &.{ "x", "y" }, .size = 3 } };
    const same: Params = .{ .item = .{ .name = &name, .tags = &.{ "x", "y" }, .size = 3 } };
    try std.testing.expectEqual(Of.hashOf(a), Of.hashOf(same));
    // A length is hashed with what it holds: "xy" is not "x" and "y".
    const joined: Params = .{ .item = .{ .name = "a", .tags = &.{"xy"}, .size = 3 } };
    try std.testing.expect(Of.hashOf(a) != Of.hashOf(joined));
    try std.testing.expect(Of.hashOf(a) != Of.hashOf(.{ .item = .{ .name = "a", .tags = &.{ "x", "y" } } }));
    try std.testing.expect(Of.hashOf(.{ .none = {} }) != Of.hashOf(.{ .ratio = 0 }));
    const nan = std.math.nan(f64);
    try std.testing.expectEqual(Of.hashOf(.{ .ratio = nan }), Of.hashOf(.{ .ratio = -nan }));
    try std.testing.expect(Of.hashOf(.{ .ratio = 0.5 }) != Of.hashOf(.{ .ratio = 0.25 }));
}

test "a struct picked from a context, and merged back" {
    const Context = struct { name: ?[]const u8 = null, size: ?i64 = null, other: ?bool = null };
    const Named = struct { name: []const u8, size: ?i64 };
    const U = union(enum) { named: Named, nothing: void };
    const full: Context = .{ .name = "a", .size = 3 };
    const nameless: Context = .{ .size = 3 };
    const sizeless: Context = .{ .name = "a" };
    const named = pick(Named, full).?;
    try std.testing.expectEqualStrings("a", named.name);
    try std.testing.expectEqual(3, named.size.?);
    try std.testing.expectEqual(null, pick(Named, nameless)); // lacks a field it requires
    try std.testing.expectEqual(null, pick(Named, sizeless).?.size);
    try std.testing.expectEqual({}, pickCase(U, .nothing, full).?.nothing);
    try std.testing.expectEqualStrings("a", pickCase(U, .named, full).?.named.name);

    var into: Context = .{ .name = "old", .size = 1, .other = true };
    const renamed: U = .{ .named = .{ .name = "new", .size = null } };
    merge(&into, renamed);
    try std.testing.expectEqualStrings("new", into.name.?);
    try std.testing.expectEqual(1, into.size.?); // an absent field sets nothing
    const resized: Named = .{ .name = "newer", .size = 9 };
    merge(&into, resized);
    try std.testing.expectEqualStrings("newer", into.name.?);
    try std.testing.expectEqual(9, into.size.?);
}
