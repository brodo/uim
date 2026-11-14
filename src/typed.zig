//! Helpers for the Zig values of the types `uim-gen` writes (gen_zig.zig):
//! a deep copy, and taking the fields of one struct from another by name,
//! which is how a view's params and an operation's request come out of a
//! `Context`.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A deep copy of `x`, a value of the types `uim-gen` writes, in `arena`.
pub fn clone(arena: Allocator, x: anytype) Allocator.Error!@TypeOf(x) {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .void, .bool, .int, .float, .@"enum" => return x,
        .optional => return if (x) |inner| try clone(arena, inner) else null,
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8) return arena.dupe(u8, x);
                if (comptime impossible(p.child)) return &.{};
                const items = try arena.alloc(p.child, x.len);
                for (items, x) |*item, from| item.* = try clone(arena, from);
                return items;
            },
            .one => {
                const item = try arena.create(p.child);
                item.* = try clone(arena, x.*);
                return item;
            },
            else => @compileError("no copy of a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names) |name| @field(out, name) = try clone(arena, @field(x, name));
            return out;
        },
        .@"union" => switch (x) {
            inline else => |case, tag| return @unionInit(T, @tagName(tag), try clone(arena, case)),
        },
        else => @compileError("no copy of a " ++ @typeName(T)),
    }
}

/// Is there no value of `T`? So it is for the enum of the operations of a
/// machine without operations, and for a struct that holds one. A list of
/// such a type is always empty.
fn impossible(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"enum" => |e| e.field_names.len == 0,
        .@"union" => |u| u.field_names.len == 0,
        .@"struct" => |s| for (s.field_types) |Field| {
            if (impossible(Field)) break true;
        } else false,
        else => false,
    };
}

/// Are `a` and `b`, values of the types `uim-gen` writes, the same all the way down?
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
        .@"union" => {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            switch (a) {
                inline else => |case, tag| return eql(case, @field(b, @tagName(tag))),
            }
        },
        else => @compileError("no comparison of a " ++ @typeName(T)),
    }
}

/// A value of `T`, a type `uim-gen` writes, with nothing in it: the empty
/// string, 0, false, the first case of a union, an empty list or map, and
/// null where a value may be absent.
pub fn blank(comptime T: type) T {
    if (T == void) return {};
    if (T == []const u8) return "";
    switch (@typeInfo(T)) {
        .bool => return false,
        .int, .float => return 0,
        .@"enum" => return @fromBackingInt(@intCast(0)),
        .optional => return null,
        .pointer => return &.{},
        .@"struct" => |s| {
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, Field| @field(out, name) = blank(Field);
            return out;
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
    const copy = try clone(arena_state.allocator(), from);
    name[0] = 'x';
    tag[0] = 'x';
    try std.testing.expectEqualStrings("abc", copy.item.name);
    try std.testing.expectEqualStrings("t", copy.item.tags[0]);
    try std.testing.expectEqual(3, copy.item.size.?);
    const tail: Link = .{ .name = "tail" };
    const head: Params = .{ .link = .{ .name = "head", .next = &tail } };
    const linked = try clone(arena_state.allocator(), head);
    try std.testing.expect(linked.link.next.? != &tail);
    try std.testing.expectEqualStrings("tail", linked.link.next.?.name);
    const none: Params = .{ .none = {} };
    try std.testing.expectEqual({}, (try clone(arena_state.allocator(), none)).none);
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
    merge(&into, renamed, keep_none);
    try std.testing.expectEqualStrings("new", into.name.?);
    try std.testing.expectEqual(1, into.size.?); // an absent field sets nothing
    const resized: Named = .{ .name = "kept", .size = 9 };
    const keep_name: Keep = .{ .names = &.{"name"} };
    merge(&into, resized, keep_name);
    try std.testing.expectEqualStrings("new", into.name.?);
    try std.testing.expectEqual(9, into.size.?);
}
