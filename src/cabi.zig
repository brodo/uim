//! Copies a value between a Zig type of a machine and its C struct, the one
//! the C ABI passes (abi.zig). A value crosses with one copy in each
//! direction. The C struct of a type is built at compile time (`Held`); the
//! header `uim-gen` writes declares the same layout.
//!
//! How a type is held in C:
//! - `[]const u8` is a `const char *`: UTF-8 that ends with a zero byte
//! - an int of 8, 16, 32 or 64 bits is the C int of that width, `f32` a
//!   `float`, `f64` a `double`, `bool` a `uint8_t`
//! - an enum is a `uint32_t`, the number of its case
//! - a struct is its C struct, field by field
//! - `[]const T` is a pointer `x` and a count `x_len`
//! - `?T` has a `has_x` in front of it; with `has_x` 0 the value is absent
//! - `?*const T`, for a struct that holds itself, is a pointer that is null
//!   when absent
//! - a struct without fields is one `uint8_t` nobody reads, since C has no
//!   empty struct; where the ABI passes a pointer to a value, it passes null
//!
//! Any other type has no C layout: the C ABI and the header refuse it with a
//! compile error (`requireLayouts`). A built struct can't name itself, so
//! every pointer of a C struct to a struct is a `?*const anyopaque` here;
//! the layout is the same.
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

/// Refuses with a compile error a type of `types` that has no C layout. The
/// C ABI and the header ask it of every type that crosses (`M.crossing`); a
/// machine that only runs on the runtime or in the simulator needs none.
pub fn requireLayouts(comptime types: []const type) void {
    for (types) |T| _ = Held(T);
}

/// How a value of `T` is held in C: as a field, as an item of an array and
/// as what a pointer of the ABI points to.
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

/// How the field of type `F` of a struct is held in C.
pub const Shape = enum {
    /// One field of `Held`.
    plain,
    /// A `has_x` and one field.
    optional,
    /// A pointer and a count.
    list,
    /// A `has_x`, a pointer and a count.
    optional_list,
    /// A pointer, null when absent: `?*const T`.
    box,
};

pub fn shapeOf(comptime Owner: type, comptime name: []const u8) Shape {
    const F = @FieldType(Owner, name);
    const optional = @typeInfo(F) == .optional;
    const B = if (optional) @typeInfo(F).optional.child else F;
    if (B == []const u8 or @typeInfo(B) != .pointer) return if (optional) .optional else .plain;
    const p = @typeInfo(B).pointer;
    const at = @typeName(Owner) ++ "." ++ name;
    switch (p.size) {
        .one => {
            if (!optional or !p.attrs.@"const" or @typeInfo(p.child) != .@"struct")
                @compileError(at ++ ": a pointer must be a ?*const to a struct");
            return .box;
        },
        .slice => {
            if (!p.attrs.@"const") @compileError(at ++ ": a list must be a []const");
            if (p.child != []const u8) switch (@typeInfo(p.child)) {
                .int, .float, .bool, .@"enum", .@"struct" => {},
                else => @compileError(at ++ ": no C type holds a list of " ++ @typeName(p.child)),
            };
            return if (optional) .optional_list else .list;
        },
        else => @compileError(at ++ ": no C type holds a " ++ @typeName(B)),
    }
}

/// The type of the items of the list, or of what the box points to, in the
/// field `name` of `Owner`.
pub fn Pointee(comptime Owner: type, comptime name: []const u8) type {
    const F = @FieldType(Owner, name);
    const B = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
    return @typeInfo(B).pointer.child;
}

/// The C struct of the struct `T`. Every field is zero by default.
pub fn C(comptime T: type) type {
    @setEvalBranchQuota(1_000_000);
    const s = @typeInfo(T).@"struct";
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    for (s.field_names, s.field_types) |name, F| {
        const shape = shapeOf(T, name);
        if (shape == .optional or shape == .optional_list) {
            names = names ++ .{"has_" ++ name};
            types = types ++ .{u8};
        }
        names = names ++ .{name};
        switch (shape) {
            .plain => types = types ++ .{Held(F)},
            .optional => types = types ++ .{Held(@typeInfo(F).optional.child)},
            .box => types = types ++ .{?*const anyopaque},
            .list, .optional_list => {
                names = names ++ .{name ++ "_len"};
                types = types ++ .{ ?*const anyopaque, usize };
            },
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
            var out: T = undefined;
            inline for (s.field_names) |name| {
                const field_at = comptime short(T) ++ "." ++ name;
                const absent = switch (comptime shapeOf(T, name)) {
                    .optional, .optional_list => @field(from, "has_" ++ name) == 0,
                    .box => @field(from, name) == null,
                    .plain, .list => false,
                };
                @field(out, name) = if (absent) null else switch (comptime shapeOf(T, name)) {
                    .plain => try readHeld(@FieldType(T, name), arena, field_at, &@field(from, name), why),
                    .optional => try readHeld(
                        @typeInfo(@FieldType(T, name)).optional.child,
                        arena,
                        field_at,
                        &@field(from, name),
                        why,
                    ),
                    .box => blk: {
                        const Child = Pointee(T, name);
                        const ptr: *const Held(Child) = @ptrCast(@alignCast(@field(from, name).?));
                        const box = try arena.create(Child);
                        box.* = try readHeld(Child, arena, field_at, ptr, why);
                        break :blk box;
                    },
                    .list, .optional_list => blk: {
                        const Item = Pointee(T, name);
                        const len = @field(from, name ++ "_len");
                        if (len == 0) break :blk &.{};
                        const ptr = @field(from, name) orelse
                            return invalid(field_at ++ " is NULL, but " ++ name ++ "_len is not 0", why);
                        const items: [*]const Held(Item) = @ptrCast(@alignCast(ptr));
                        const list = try arena.alloc(Item, len);
                        for (list, items[0..len]) |*item, *held|
                            item.* = try readHeld(Item, arena, field_at ++ "[]", held, why);
                        break :blk list;
                    },
                };
            }
            return out;
        },
        else => comptime unreachable, // `Held` refused it
    }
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
            var out: Held(T) = .{};
            inline for (s.field_names) |name| {
                const v = @field(x, name);
                switch (comptime shapeOf(T, name)) {
                    .plain => @field(out, name) = try write(arena, v),
                    .optional => if (v) |inner| {
                        @field(out, "has_" ++ name) = 1;
                        @field(out, name) = try write(arena, inner);
                    },
                    .box => if (v) |inner| {
                        const box = try arena.create(Held(Pointee(T, name)));
                        box.* = try write(arena, inner.*);
                        @field(out, name) = box;
                    },
                    .list => try writeList(arena, name, &out, v),
                    .optional_list => if (v) |inner| {
                        @field(out, "has_" ++ name) = 1;
                        try writeList(arena, name, &out, inner);
                    },
                }
            }
            return out;
        },
        else => comptime unreachable, // `Held` refused it
    }
}

fn writeList(arena: Allocator, comptime name: []const u8, out: anytype, v: anytype) Allocator.Error!void {
    @field(out, name ++ "_len") = v.len;
    if (v.len == 0) return;
    const items = try arena.alloc(Held(@typeInfo(@TypeOf(v)).pointer.child), v.len);
    for (items, v) |*held, item| held.* = try write(arena, item);
    @field(out, name) = @ptrCast(items.ptr);
}

/// The items of the list `name` of the C struct `from` of `Owner`, for
/// reading what `write` made.
pub fn itemsOf(
    comptime Owner: type,
    comptime name: []const u8,
    from: *const Held(Owner),
) []const Held(Pointee(Owner, name)) {
    const len = @field(from, name ++ "_len");
    if (len == 0) return &.{};
    const ptr: [*]const Held(Pointee(Owner, name)) = @ptrCast(@alignCast(@field(from, name).?));
    return ptr[0..len];
}

/// What the box `name` of the C struct `from` of `Owner` points to, or null.
pub fn boxOf(
    comptime Owner: type,
    comptime name: []const u8,
    from: *const Held(Owner),
) ?*const Held(Pointee(Owner, name)) {
    return @ptrCast(@alignCast(@field(from, name) orelse return null));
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
            return @unionInit(U, @tagName(t), try readValue(F, arena, ptr, why));
        },
    }
}

/// The value of type `T` that `ptr` points to, as `writeValue` writes it:
/// nothing is read for `void` or a struct without fields, and else a null
/// `ptr` is `error.Invalid`.
pub fn readValue(comptime T: type, arena: Allocator, ptr: ?*const anyopaque, why: *[]const u8) ReadError!T {
    if (T == void) return {};
    if (comptime isBare(T)) return .{};
    const p = ptr orelse return invalid("the " ++ short(T) ++ " is NULL", why);
    const from: *const Held(T) = @ptrCast(@alignCast(p));
    return read(T, arena, from, why);
}

/// A pointer to the value of `u`'s case as it is held in C, in `arena`.
/// Null for a case of `void` or of a struct without fields.
pub fn writeCase(arena: Allocator, u: anytype) Allocator.Error!?*const anyopaque {
    if (comptime isEmpty(@TypeOf(u))) unreachable else switch (u) {
        inline else => |x| return writeValue(arena, x),
    }
}

/// A pointer to `x` as it is held in C, in `arena`. Null for `void` and for
/// a struct without fields.
pub fn writeValue(arena: Allocator, x: anytype) Allocator.Error!?*const anyopaque {
    if (@TypeOf(x) == void or comptime isBare(@TypeOf(x))) return null;
    const out = try arena.create(Held(@TypeOf(x)));
    out.* = try write(arena, x);
    return out;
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

const Speed = enum { fast, slow };

const Where = struct {
    x: i64,
    label: ?[]const u8 = null,
    next: ?*const Where = null,
};

const Pick = struct {
    name: []const u8,
    ratio: ?f64 = null,
    flag: bool,
    mode: ?Speed = null,
    tags: []const []const u8,
    places: ?[]const Where = null,
    small: u8 = 0,
    wide: ?i32 = null,
    where: ?Where = null,
};

test "the C struct of a struct: a field per field, in the widths of its ints" {
    const s = @typeInfo(Held(Pick)).@"struct";
    const expected = [_][]const u8{
        "name",       "has_ratio", "ratio",      "flag",  "has_mode", "mode", "tags",      "tags_len",
        "has_places", "places",    "places_len", "small", "has_wide", "wide", "has_where", "where",
    };
    try std.testing.expectEqual(expected.len, s.field_names.len);
    inline for (expected, s.field_names) |want, have| try std.testing.expectEqualStrings(want, have);
    try std.testing.expectEqual(.@"extern", s.layout);
    try std.testing.expectEqual(u8, @FieldType(Held(Pick), "small"));
    try std.testing.expectEqual(i32, @FieldType(Held(Pick), "wide"));
    try std.testing.expectEqual(Held(Where), @FieldType(Held(Pick), "where"));
    try std.testing.expectEqual(?*const anyopaque, @FieldType(Held(Where), "next"));
    try std.testing.expectEqual(u8, @FieldType(Held(struct {}), "unused"));
    try std.testing.expectEqual(f32, Held(f32));
}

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
        .small = 200,
        .wide = -7,
    };
    const held = try write(a, pick);
    try std.testing.expectEqualStrings("n", std.mem.span(held.name.?));
    try std.testing.expectEqual(1, held.has_ratio);
    try std.testing.expectEqual(1, held.mode);
    try std.testing.expectEqual(2, held.tags_len);
    try std.testing.expectEqualStrings("b", std.mem.span(itemsOf(Pick, "tags", &held)[1].?));
    try std.testing.expectEqual(0, held.has_where);
    try std.testing.expectEqual(2, boxOf(Where, "next", &itemsOf(Pick, "places", &held)[0]).?.x);
    try std.testing.expectEqual(-7, held.wide);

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
    try std.testing.expectEqual(200, back.small);
    try std.testing.expectEqual(-7, back.wide.?);
    try std.testing.expectEqual(null, back.where);
}

test "what C can get wrong is refused, with the place" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const good: Held(Pick) = .{ .name = "n", .flag = 2 };
    var why: []const u8 = "";
    try std.testing.expect((try read(Pick, a, &good, &why)).flag);

    const Case = struct { Held(Pick), []const u8 };
    var cases: [5]Case = @splat(.{ good, "" });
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

    const list = [_]U{ .{ .where = .{ .x = 1 } }, .{ .where = .{ .x = 2 } } };
    const many: [*]const Held(Where) = @ptrCast(@alignCast((try writeItems(U, a, .where, &list)).?));
    try std.testing.expectEqual(2, many[1].x);
    try std.testing.expectEqual(null, try writeItems(U, a, .where, &.{}));
}
