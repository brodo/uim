//! Copies a value between a Zig type `uim-gen` wrote and its C struct, the
//! one the C ABI passes (abi.zig, ADR 0026). A value crosses with one copy in
//! each direction.
//!
//! How a type is held in C, as gen_c.zig writes the structs:
//! - `bytes` is a `const char *`: UTF-8 that ends with a zero byte
//! - `int` is an `int64_t`, `float` a `double`, `bool` a `uint8_t`
//! - a union without data is a `uint32_t`, the number of its case
//! - a struct is the C struct `T.C`, field by field
//! - `[]T` is a pointer `x` and a count `x_len`
//! - `{:}T` is a pointer `x` to `Entry`s of a key and a value, and a count `x_len`
//! - `?T` has a `has_x` in front of it; with `has_x` 0 the value is absent
//! - `?T` where `T` holds the struct itself is a pointer that is null when absent
//! - a struct without fields is one `uint8_t` nobody reads, since C has no
//!   empty struct; where the ABI passes a pointer to a value, it passes null
//!
//! Reading checks what C can get wrong: a string that is NULL or not UTF-8,
//! an array that is NULL though its count is not 0, and an enum out of range.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ReadError = error{
    OutOfMemory,
    /// The C value holds what its type can't; `why` says what.
    Invalid,
};

/// An entry of a `{:}T` in C. `V` is how the value is held.
pub fn Entry(comptime V: type) type {
    return extern struct {
        key: ?[*:0]const u8,
        value: V,
    };
}

/// How a value of `T` is held in C: as a field, as an item of an array and
/// as what a pointer of the ABI points to.
pub fn Held(comptime T: type) type {
    if (T == []const u8) return ?[*:0]const u8;
    return switch (@typeInfo(T)) {
        .int => i64,
        .float => f64,
        .bool => u8,
        .@"enum" => u32,
        .@"struct" => if (isEntry(T)) Entry(Held(@FieldType(T, "value"))) else T.C,
        else => @compileError("no C type holds a " ++ @typeName(T)),
    };
}

fn isEntry(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasDecl(T, "map_entry");
}

/// The name of `T` without its namespace.
fn short(comptime T: type) []const u8 {
    comptime {
        const name = @typeName(T);
        const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
        return name[dot + 1 ..];
    }
}

fn invalid(comptime reason: []const u8, why: *[]const u8) ReadError {
    why.* = reason;
    return error.Invalid;
}

/// A copy of the C string `ptr` in `arena`. `what` names it in `why`.
pub fn readText(
    arena: Allocator,
    comptime what: []const u8,
    ptr: ?[*:0]const u8,
    why: *[]const u8,
) ReadError![]const u8 {
    const text = std.mem.span(ptr orelse return invalid(what ++ " is NULL", why));
    if (!std.unicode.utf8ValidateSlice(text)) return invalid(what ++ " is not UTF-8", why);
    return arena.dupe(u8, text);
}

/// The value of type `T` that `from` holds, copied into `arena`. On
/// `error.Invalid`, `why` says what is wrong, in text that lives forever.
pub fn read(comptime T: type, arena: Allocator, from: *const Held(T), why: *[]const u8) ReadError!T {
    return readHeld(T, arena, short(T), from, why);
}

fn readHeld(
    comptime T: type,
    arena: Allocator,
    comptime at: []const u8,
    from: *const Held(T),
    why: *[]const u8,
) ReadError!T {
    if (T == []const u8) return readText(arena, at, from.*, why);
    switch (@typeInfo(T)) {
        .int, .float => return from.*,
        .bool => return from.* != 0,
        .@"enum" => |e| {
            if (from.* >= e.field_names.len) return invalid(at ++ " is not a case of " ++ short(T), why);
            return @fromBackingInt(@intCast(from.*));
        },
        .@"struct" => |s| {
            if (comptime isEntry(T)) return .{
                .key = try readText(arena, "a key of " ++ at, from.key, why),
                .value = try readHeld(@FieldType(T, "value"), arena, at ++ "{}", &from.value, why),
            };
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, F| {
                const field_at = comptime short(T) ++ "." ++ name;
                @field(out, name) = switch (@typeInfo(F)) {
                    .optional => |o| if (comptime isBox(o.child)) blk: {
                        const Child = @typeInfo(o.child).pointer.child;
                        const ptr = @field(from, name) orelse break :blk null;
                        const box = try arena.create(Child);
                        box.* = try readHeld(Child, arena, field_at, ptr, why);
                        break :blk box;
                    } else if (@field(from, "has_" ++ name) == 0)
                        null
                    else
                        try readField(o.child, arena, name, field_at, from, why),
                    else => try readField(F, arena, name, field_at, from, why),
                };
            }
            return out;
        },
        else => comptime unreachable, // `Held` refused it
    }
}

/// Is `T` the pointer of a `?*const S`, a struct that holds itself?
fn isBox(comptime T: type) bool {
    const info = @typeInfo(T);
    return info == .pointer and info.pointer.size == .one;
}

/// The field `name` of the C struct `from`, without its `?`: a list or a map
/// is two fields, anything else one.
fn readField(
    comptime F: type,
    arena: Allocator,
    comptime name: []const u8,
    comptime at: []const u8,
    from: anytype,
    why: *[]const u8,
) ReadError!F {
    if (F == []const u8 or @typeInfo(F) != .pointer) return readHeld(F, arena, at, &@field(from, name), why);
    const Item = @typeInfo(F).pointer.child;
    const len = @field(from, name ++ "_len");
    if (len == 0) return &.{};
    const items = @field(from, name) orelse return invalid(at ++ " is NULL, but " ++ name ++ "_len is not 0", why);
    const out = try arena.alloc(Item, len);
    for (out, items[0..len]) |*item, *held| item.* = try readHeld(Item, arena, at ++ "[]", held, why);
    return out;
}

/// `x` as it is held in C. Strings, arrays and what a struct that holds
/// itself points to are allocated in `arena`.
pub fn write(arena: Allocator, x: anytype) Allocator.Error!Held(@TypeOf(x)) {
    const T = @TypeOf(x);
    if (T == []const u8) return (try arena.dupeSentinel(u8, x, 0)).ptr;
    switch (@typeInfo(T)) {
        .int, .float => return x,
        .bool => return @intFromBool(x),
        .@"enum" => return @backingInt(x),
        .@"struct" => |s| {
            if (comptime isEntry(T)) return .{ .key = try write(arena, x.key), .value = try write(arena, x.value) };
            var out: T.C = std.mem.zeroes(T.C);
            inline for (s.field_names, s.field_types) |name, F| {
                const v = @field(x, name);
                switch (@typeInfo(F)) {
                    .optional => |o| if (comptime isBox(o.child)) {
                        if (v) |inner| {
                            const box = try arena.create(Held(@typeInfo(o.child).pointer.child));
                            box.* = try write(arena, inner.*);
                            @field(out, name) = box;
                        }
                    } else if (v) |inner| {
                        @field(out, "has_" ++ name) = 1;
                        try writeField(arena, name, &out, inner);
                    },
                    else => try writeField(arena, name, &out, v),
                }
            }
            return out;
        },
        else => comptime unreachable, // `Held` refused it
    }
}

fn writeField(arena: Allocator, comptime name: []const u8, out: anytype, v: anytype) Allocator.Error!void {
    const F = @TypeOf(v);
    if (F == []const u8 or @typeInfo(F) != .pointer) {
        @field(out, name) = try write(arena, v);
        return;
    }
    @field(out, name ++ "_len") = v.len;
    if (v.len == 0) return;
    const items = try arena.alloc(Held(@typeInfo(F).pointer.child), v.len);
    for (items, v) |*held, item| held.* = try write(arena, item);
    @field(out, name) = items.ptr;
}

/// Is `T` a struct without fields? Nothing is passed for one.
fn isBare(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".field_names.len == 0;
}

/// Is the tagged union `U` without a case? No value of it exists then.
pub fn isEmpty(comptime U: type) bool {
    return @typeInfo(U).@"union".field_names.len == 0;
}

/// The case `tag` of the tagged union `U`, read from what `ptr` points to:
/// the C value of that case's type. A case of `void` or of a struct without
/// fields reads nothing.
pub fn readCase(
    comptime U: type,
    arena: Allocator,
    tag: std.meta.Tag(U),
    ptr: ?*const anyopaque,
    why: *[]const u8,
) ReadError!U {
    if (comptime isEmpty(U)) unreachable else switch (tag) {
        inline else => |t| {
            const F = @FieldType(U, @tagName(t));
            if (F == void) return @unionInit(U, @tagName(t), {});
            if (comptime isBare(F)) return @unionInit(U, @tagName(t), .{});
            const p = ptr orelse return invalid("the " ++ short(F) ++ " is NULL", why);
            const from: *const Held(F) = @ptrCast(@alignCast(p));
            return @unionInit(U, @tagName(t), try read(F, arena, from, why));
        },
    }
}

/// A pointer to the value of `u`'s case as it is held in C, in `arena`.
/// Null for a case of `void` or of a struct without fields.
pub fn writeCase(arena: Allocator, u: anytype) Allocator.Error!?*const anyopaque {
    if (comptime isEmpty(@TypeOf(u))) unreachable else switch (u) {
        inline else => |x| {
            if (@TypeOf(x) == void or comptime isBare(@TypeOf(x))) return null;
            const out = try arena.create(Held(@TypeOf(x)));
            out.* = try write(arena, x);
            return out;
        },
    }
}

/// A pointer to `items`, each of the case `tag`, one after another as they
/// are held in C, in `arena`. Null if there are none, or for a case of `void`.
pub fn writeItems(
    comptime U: type,
    arena: Allocator,
    tag: std.meta.Tag(U),
    items: []const U,
) Allocator.Error!?*const anyopaque {
    if (comptime isEmpty(U)) unreachable else switch (tag) {
        inline else => |t| {
            const F = @FieldType(U, @tagName(t));
            if (F == void or comptime isBare(F)) return null;
            if (items.len == 0) return null;
            const out = try arena.alloc(Held(F), items.len);
            for (out, items) |*held, item| held.* = try write(arena, @field(item, @tagName(t)));
            return out.ptr;
        },
    }
}

const machine = @import("machine.zig");

const Speed = enum { fast, slow };

const Where = struct {
    x: i64,
    label: ?[]const u8 = null,
    next: ?*const Where = null,

    pub const C = extern struct {
        x: i64,
        has_label: u8 = 0,
        label: ?[*:0]const u8 = null,
        next: ?*const C = null,
    };
};

const Pick = struct {
    name: []const u8,
    ratio: ?f64 = null,
    flag: bool,
    mode: ?Speed = null,
    tags: []const []const u8,
    places: ?[]const Where = null,
    labels: []const machine.Entry(i64),
    where: ?Where = null,

    pub const C = extern struct {
        name: ?[*:0]const u8,
        has_ratio: u8 = 0,
        ratio: f64 = 0,
        flag: u8,
        has_mode: u8 = 0,
        mode: u32 = 0,
        tags: ?[*]const ?[*:0]const u8,
        tags_len: usize,
        has_places: u8 = 0,
        places: ?[*]const Where.C = null,
        places_len: usize = 0,
        labels: ?[*]const Entry(i64),
        labels_len: usize,
        has_where: u8 = 0,
        where: Where.C = undefined,
    };
};

test "a struct goes to C and comes back" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const tail: Where = .{ .x = 2 };
    const pick: Pick = .{
        .name = "n",
        .ratio = 0.5,
        .flag = true,
        .mode = .slow,
        .tags = &.{ "a", "b" },
        .places = &.{.{ .x = 1, .label = "one", .next = &tail }},
        .labels = &.{.{ .key = "k", .value = 7 }},
    };
    const held = try write(a, pick);
    try std.testing.expectEqualStrings("n", std.mem.span(held.name.?));
    try std.testing.expectEqual(1, held.has_ratio);
    try std.testing.expectEqual(1, held.mode);
    try std.testing.expectEqual(2, held.tags_len);
    try std.testing.expectEqualStrings("b", std.mem.span(held.tags.?[1].?));
    try std.testing.expectEqual(0, held.has_where);
    try std.testing.expectEqual(2, held.places.?[0].next.?.x);
    try std.testing.expectEqualStrings("k", std.mem.span(held.labels.?[0].key.?));

    var why: []const u8 = "";
    const back = try read(Pick, a, &held, &why);
    try std.testing.expectEqualStrings("n", back.name);
    try std.testing.expectEqual(0.5, back.ratio.?);
    try std.testing.expect(back.flag);
    try std.testing.expectEqual(.slow, back.mode.?);
    try std.testing.expectEqualStrings("a", back.tags[0]);
    try std.testing.expectEqualStrings("one", back.places.?[0].label.?);
    try std.testing.expectEqual(2, back.places.?[0].next.?.x);
    try std.testing.expectEqual(null, back.places.?[0].next.?.next);
    try std.testing.expectEqual(7, back.labels[0].value);
    try std.testing.expectEqual(null, back.where);
}

test "what C can get wrong is refused, with the place" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const good: Pick.C = .{ .name = "n", .flag = 2, .tags = null, .tags_len = 0, .labels = null, .labels_len = 0 };
    var why: []const u8 = "";
    try std.testing.expect((try read(Pick, a, &good, &why)).flag);

    const Case = struct { Pick.C, []const u8 };
    var cases: [6]Case = @splat(.{ good, "" });
    cases[0][0].name = null;
    cases[0][1] = "Pick.name is NULL";
    cases[1][0].name = "\xff";
    cases[1][1] = "Pick.name is not UTF-8";
    cases[2][0].has_mode = 1;
    cases[2][0].mode = 2;
    cases[2][1] = "Pick.mode is not a case of Speed";
    cases[3][0].tags_len = 1;
    cases[3][1] = "Pick.tags is NULL, but tags_len is not 0";
    const tags = [_]?[*:0]const u8{null};
    cases[4][0].tags = &tags;
    cases[4][0].tags_len = 1;
    cases[4][1] = "Pick.tags[] is NULL";
    const labels = [_]Entry(i64){.{ .key = null, .value = 1 }};
    cases[5][0].labels = &labels;
    cases[5][0].labels_len = 1;
    cases[5][1] = "a key of Pick.labels[] is NULL";
    for (cases) |case| {
        try std.testing.expectError(error.Invalid, read(Pick, a, &case[0], &why));
        try std.testing.expectEqualStrings(case[1], why);
    }
}

test "the cases of a union: a struct, an enum and nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const U = union(enum) { where: Where, speed: Speed, nothing: void };
    var why: []const u8 = "";

    const where: U = .{ .where = .{ .x = 3 } };
    const ptr = (try writeCase(a, where)).?;
    try std.testing.expectEqual(3, (try readCase(U, a, .where, ptr, &why)).where.x);
    const speed: U = .{ .speed = .slow };
    const number: *const u32 = @ptrCast(@alignCast((try writeCase(a, speed)).?));
    try std.testing.expectEqual(1, number.*);
    try std.testing.expectEqual(.slow, (try readCase(U, a, .speed, number, &why)).speed);
    const nothing: U = .{ .nothing = {} };
    try std.testing.expectEqual(null, try writeCase(a, nothing));
    try std.testing.expectEqual({}, (try readCase(U, a, .nothing, null, &why)).nothing);
    try std.testing.expectError(error.Invalid, readCase(U, a, .where, null, &why));
    try std.testing.expectEqualStrings("the Where is NULL", why);

    const items = [_]U{ .{ .where = .{ .x = 1 } }, .{ .where = .{ .x = 2 } } };
    const many: [*]const Where.C = @ptrCast(@alignCast((try writeItems(U, a, .where, &items)).?));
    try std.testing.expectEqual(2, many[1].x);
    try std.testing.expectEqual(null, try writeItems(U, a, .where, &.{}));
}
