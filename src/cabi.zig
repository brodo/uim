//! Copies a value between a Zig type of a machine and its C struct, the one
//! the C ABI passes (abi.zig). A value crosses with one copy in each
//! direction. The C struct of a type is built at compile time (`Held`); the
//! header `uim-gen` writes declares the same layout.
//!
//! How a type is held in C:
//! - `[]const u8` is a `const char *`: UTF-8 that ends with a zero byte
//! - an int of 8, 16, 32 or 64 bits is the C int of that width, `f32` a
//!   `float`, `f64` a `double`, `bool` a `uint8_t`
//! - an exhaustive enum is a `uint32_t`, the number of its case, its place
//!   among the cases, whatever value Zig gives the case
//! - a struct is its C struct, field by field
//! - `[]const T` is a pointer `x` and a count `x_len`
//! - `?T` has a `has_x` in front of it; with `has_x` 0 the value is absent
//! - `?*const T`, for a struct that holds itself, is a pointer that is null
//!   when absent
//! - a struct without fields is one `uint8_t` nobody reads, since C has no
//!   empty struct; where the ABI passes a pointer to a value, it passes null
//! - a `union(enum)` is a struct of its `tag`, the index of its case, and a
//!   pointer per case that holds a value, named for the case and null unless
//!   the tag names it (`Union`); a string case is its `const char *`
//!
//! Any other type has no C layout: the C ABI and the header refuse it with a
//! compile error that names where it is (`requireLayouts`), an untagged,
//! `extern` or `packed` union among them. Nor has a struct with a field
//! `has_x` beside a `?T` called `x`, or `x_len` beside a list `x`: its C
//! struct would have two fields of one name. The header refuses besides a
//! field and a case with a value that C or C++ can't call by its name
//! (`requireNames`). A built struct can't name itself, so every pointer of
//! a C struct to a struct is a `?*const anyopaque` here; the layout is the
//! same.
//!
//! Reading checks what C can get wrong: a string that is NULL or not UTF-8,
//! an array that is NULL though its count is not 0, an enum or a tag out of
//! range, and a NULL pointer of the case a tag names. The pointers of the
//! other cases are not read.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const ReadError = error{
    OutOfMemory,
    /// The C value holds what its type can't; `why` says what.
    Invalid,
};

/// Refuses with a compile error a type of `crossing` that has no C layout. The
/// C ABI and the header ask it of every type that crosses (`M.crossing`); a
/// machine that only runs on the runtime or in the simulator needs none.
///
/// Each of `crossing` has a type, `T`, and where in the machine it is found,
/// `at`. The error names that place, then the path from the type, through
/// the names of fields and cases, with `[]` for the items of a list, as in
/// `views.Home.actions.pick.payload: in app.Pick.where.line: C has no type for a u7`.
pub fn requireLayouts(comptime crossing: anytype) void {
    require(crossing, false);
}

/// `requireLayouts`, which refuses besides, with the place, a field and a
/// case with a value that C and C++ can't call by its name (`nameRefusal`):
/// what a header that declares the structs needs.
pub fn requireNames(comptime crossing: anytype) void {
    require(crossing, true);
}

fn require(comptime crossing: anytype, comptime names: bool) void {
    comptime {
        var types: [crossing.len]type = undefined;
        var ins: [crossing.len][]const u8 = undefined;
        for (&types, &ins, crossing) |*T, *in, c| {
            T.* = c.T;
            in.* = c.at ++ ": in ";
        }
        requireIn(&types, &ins, names);
    }
}

/// `requireLayouts`, and `requireNames` where `names` is set, with the errors
/// of a type of `types` starting with the text of the same index in `ins`.
fn requireIn(comptime types: []const type, comptime ins: []const []const u8, comptime names: bool) void {
    comptime {
        @setEvalBranchQuota(1_000_000);
        var seen: []const type = &.{};
        for (types, ins) |Root, in| {
            var queue: []const Place = &.{.{ .T = Root, .at = in ++ @typeName(Root) }};
            while (queue.len != 0) {
                const place = queue[0];
                queue = queue[1..];
                if (std.mem.indexOfScalar(type, seen, place.T) != null) continue;
                seen = seen ++ .{place.T};
                queue = queue ++ placesIn(place.T, place.at, names);
            }
        }
        for (types) |T| _ = Held(T);
    }
}

/// A type that crosses, and its place: where in the machine the type that
/// holds it is found, if known, and the path from that type.
const Place = struct { T: type, at: []const u8 };

/// The places of the types `T` holds, which is at `at`. Refuses `T` with a
/// compile error that names the place if C has no layout for it, or where
/// `names` is set, a field or a case with a value C can't call by its name.
fn placesIn(comptime T: type, comptime at: []const u8, comptime names: bool) []const Place {
    if (refusal(T)) |why| @compileError(at ++ ": " ++ why);
    if (T == []const u8) return &.{};
    var out: []const Place = &.{};
    switch (@typeInfo(T)) {
        .@"struct" => |s| for (s.field_names) |name| {
            const field_at = at ++ "." ++ name;
            if (fieldRefusal(T, name)) |why| @compileError(field_at ++ ": " ++ why);
            if (names) if (nameRefusal(name)) |why| @compileError(field_at ++ ": " ++ why);
            const F = @FieldType(T, name);
            out = out ++ .{switch (shapeOf(T, name)) {
                .plain => Place{ .T = F, .at = field_at },
                .optional => Place{ .T = @typeInfo(F).optional.child, .at = field_at },
                .box => Place{ .T = Pointee(T, name), .at = field_at },
                .list, .optional_list => Place{ .T = Pointee(T, name), .at = field_at ++ "[]" },
            }};
        },
        .@"union" => |u| for (u.field_names) |name| {
            const case_at = at ++ "." ++ name;
            if (std.mem.eql(u8, name, "tag")) @compileError(case_at ++ ": " ++ tag_case);
            if (caseRefusal(T, name)) |why| @compileError(case_at ++ ": " ++ why);
            // A case without a value has no field of the C struct to call.
            if (names and caseShapeOf(T, name) != .none) if (nameRefusal(name)) |why|
                @compileError(case_at ++ ": " ++ why);
            switch (caseShapeOf(T, name)) {
                .none, .text => {},
                .value, .ref => out = out ++ .{Place{ .T = CaseValue(T, name), .at = case_at }},
            }
        },
        else => {},
    }
    return out;
}

/// Refuses `T`, which C has no layout for, with the compile error of
/// `requireLayouts`, which names the place in `T` C lacks a layout for.
fn refused(comptime T: type) noreturn {
    requireIn(&.{T}, &.{""}, false);
    unreachable;
}

/// Why C or C++ can't call a field `name`, or null if both can: it is no
/// identifier, of ASCII letters, digits and `_` that doesn't begin with a
/// digit, or a word one of them reserves, up to C23 and C++20.
pub fn nameRefusal(name: []const u8) ?[]const u8 {
    if (name.len == 0 or std.ascii.isDigit(name[0]))
        return "C can't call a field so: its name begins with a letter or _";
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_')
        return "C can't call a field so: its name has letters, digits and _ alone";
    for (reserved) |word| if (std.mem.eql(u8, word, name))
        return "C or C++ reserves the word, so a field can't be called so";
    return null;
}

/// The words C, up to C23, and C++, up to C++20, reserve: their keywords and C++'s alternative
/// tokens.
const reserved = [_][]const u8{
    "alignas",       "alignof",   "and",              "and_eq",       "asm",           "auto",
    "bitand",        "bitor",     "bool",             "break",        "case",          "catch",
    "char",          "char8_t",   "char16_t",         "char32_t",     "class",         "compl",
    "concept",       "const",     "consteval",        "constexpr",    "constinit",     "const_cast",
    "continue",      "co_await",  "co_return",        "co_yield",     "decltype",      "default",
    "delete",        "do",        "double",           "dynamic_cast", "else",          "enum",
    "explicit",      "export",    "extern",           "false",        "float",         "for",
    "friend",        "goto",      "if",               "inline",       "int",           "long",
    "mutable",       "namespace", "new",              "noexcept",     "not",           "not_eq",
    "nullptr",       "operator",  "or",               "or_eq",        "private",       "protected",
    "public",        "register",  "reinterpret_cast", "requires",     "restrict",      "return",
    "short",         "signed",    "sizeof",           "static",       "static_assert", "static_cast",
    "struct",        "switch",    "template",         "this",         "thread_local",  "throw",
    "true",          "try",       "typedef",          "typeid",       "typename",      "typeof",
    "typeof_unqual", "union",     "unsigned",         "using",        "virtual",       "void",
    "volatile",      "wchar_t",   "while",            "xor",          "xor_eq",
};

/// Why C has no layout for a value of `T` itself, not counting its fields and
/// cases, or null if it has one.
fn refusal(comptime T: type) ?[]const u8 {
    if (T == []const u8) return null;
    return switch (@typeInfo(T)) {
        .int => |i| switch (i.bits) {
            8, 16, 32, 64 => null,
            else => "C has no type for a " ++ @typeName(T),
        },
        .float => |f| switch (f.bits) {
            32, 64 => null,
            else => "C has no type for a " ++ @typeName(T),
        },
        .bool, .@"struct" => null,
        .@"enum" => |e| if (e.mode != .exhaustive)
            "C has no layout for the enum " ++ @typeName(T) ++
                ": an enum that crosses is exhaustive, each of its values a case the header names"
        else
            null,
        .@"union" => |u| if (u.tag_type == null or u.layout != .auto)
            "C has no layout for the union " ++ @typeName(T) ++ ": a union that crosses is a union(enum)"
        else if (u.field_names.len == 0)
            "C has no layout for " ++ @typeName(T) ++ ", which has no case"
        else
            null,
        else => "no C type holds a " ++ @typeName(T),
    };
}

const tag_case = "a case is a field beside the tag of the C struct, so it can't be called tag";

/// How a value of `T` is held in C: as a field, as an item of an array and
/// as what a pointer of the ABI points to.
pub fn Held(comptime T: type) type {
    if (comptime refusal(T) != null) refused(T);
    if (T == []const u8) return ?[*:0]const u8;
    return switch (@typeInfo(T)) {
        .int, .float => T,
        .bool => u8,
        .@"enum" => u32,
        .@"struct" => C(T),
        .@"union" => Union(T),
        else => comptime unreachable, // `refusal` refused it
    };
}

/// How the case `name` of the tagged union `U` is held in its C struct.
pub const CaseShape = enum {
    /// No field: the case holds no value, as `void` or a struct without fields.
    none,
    /// A `const char *`: the case is a string.
    text,
    /// A pointer to the value as it is held in C.
    value,
    /// A pointer to the value as it is held in C, for a case of `*const T`,
    /// through which a union may hold itself.
    ref,
};

pub fn caseShapeOf(comptime U: type, comptime name: []const u8) CaseShape {
    const F = @FieldType(U, name);
    if (F == void or isBare(F)) return .none;
    if (F == []const u8) return .text;
    if (comptime caseRefusal(U, name)) |why| @compileError(@typeName(U) ++ "." ++ name ++ ": " ++ why);
    return switch (@typeInfo(F)) {
        .pointer => .ref,
        else => .value,
    };
}

/// Why the case `name` of the tagged union `U` has no C layout, not counting
/// what its value holds, or null if it has one.
fn caseRefusal(comptime U: type, comptime name: []const u8) ?[]const u8 {
    const F = @FieldType(U, name);
    if (F == void or isBare(F) or F == []const u8) return null;
    return switch (@typeInfo(F)) {
        .int, .float, .bool, .@"enum", .@"struct", .@"union" => null,
        .pointer => |p| if (p.size == .one and p.attrs.@"const" and
            (@typeInfo(p.child) == .@"struct" or @typeInfo(p.child) == .@"union"))
            null
        else
            "a case is a value, a *const to a struct or a union, or a string, not a " ++
                @typeName(F) ++ "; a list gets a struct of its own",
        .optional => "a case can't be a ?T; a case without a value is void",
        else => "no C type holds a " ++ @typeName(F),
    };
}

/// The type of the value of the case `name` of `U`: what its pointer points
/// to, for a case of `*const T` the `T`.
pub fn CaseValue(comptime U: type, comptime name: []const u8) type {
    const F = @FieldType(U, name);
    return if (comptime caseShapeOf(U, name) == .ref) @typeInfo(F).pointer.child else F;
}

/// The C struct of the tagged union `U`: `tag`, the index of the case, and a
/// field per case that holds a value, named for the case: a pointer to the
/// value, null unless `tag` names the case. Every field is zero by default.
pub fn Union(comptime U: type) type {
    @setEvalBranchQuota(1_000_000);
    if (refusal(U) != null) refused(U);
    const u = @typeInfo(U).@"union";
    var names: []const []const u8 = &.{"tag"};
    var types: []const type = &.{u32};
    for (u.field_names) |name| {
        if (std.mem.eql(u8, name, "tag") or caseRefusal(U, name) != null) refused(U);
        switch (caseShapeOf(U, name)) {
            .none => continue,
            .text => types = types ++ .{?[*:0]const u8},
            .value => {
                if (refusal(@FieldType(U, name)) != null) refused(U);
                _ = Held(@FieldType(U, name));
                types = types ++ .{?*const anyopaque};
            },
            .ref => types = types ++ .{?*const anyopaque},
        }
        names = names ++ .{name};
    }
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (&attrs, types) |*a, F| {
        const zero: F = std.mem.zeroes(F);
        a.* = .{ .default_value_ptr = @ptrCast(&zero) };
    }
    return @Struct(.@"extern", null, names, types[0..names.len], &attrs);
}

/// The index of the case `name` of the tagged union `U`: its tag in C.
fn caseIndex(comptime U: type, comptime name: []const u8) u32 {
    for (@typeInfo(U).@"union".field_names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    unreachable;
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
    if (comptime fieldRefusal(Owner, name)) |why| @compileError(@typeName(Owner) ++ "." ++ name ++ ": " ++ why);
    const F = @FieldType(Owner, name);
    const optional = @typeInfo(F) == .optional;
    const B = if (optional) @typeInfo(F).optional.child else F;
    if (B == []const u8 or @typeInfo(B) != .pointer) return if (optional) .optional else .plain;
    return switch (@typeInfo(B).pointer.size) {
        .one => .box,
        else => if (optional) .optional_list else .list,
    };
}

/// Why the field `name` of `Owner` has no C layout, not counting what it
/// holds, or null if it has one: a pointer C can't hold, or a field the C
/// struct adds beside it, `has_<name>` or `<name>_len`, that `Owner` has too.
fn fieldRefusal(comptime Owner: type, comptime name: []const u8) ?[]const u8 {
    const F = @FieldType(Owner, name);
    const optional = @typeInfo(F) == .optional;
    const B = if (optional) @typeInfo(F).optional.child else F;
    const list = B != []const u8 and @typeInfo(B) == .pointer and @typeInfo(B).pointer.size == .slice;
    const boxed = @typeInfo(B) == .pointer and @typeInfo(B).pointer.size == .one;
    if (optional and !boxed and @hasField(Owner, "has_" ++ name))
        return "C holds a ?T with a has_" ++ name ++ " in front of it, which is a field of " ++ short(Owner) ++
            " too; one of the two is named otherwise";
    if (list and @hasField(Owner, name ++ "_len"))
        return "C holds a list with a " ++ name ++ "_len beside it, which is a field of " ++ short(Owner) ++
            " too; one of the two is named otherwise";
    if (B == []const u8 or @typeInfo(B) != .pointer) return null;
    const p = @typeInfo(B).pointer;
    return switch (p.size) {
        .one => {
            const held = @typeInfo(p.child) == .@"struct" or @typeInfo(p.child) == .@"union";
            if (!optional or !p.attrs.@"const" or !held) return "a pointer must be a ?*const to a struct or a union";
            return null;
        },
        .slice => {
            if (!p.attrs.@"const") return "a list must be a []const";
            if (p.child != []const u8) switch (@typeInfo(p.child)) {
                .int, .float, .bool, .@"enum", .@"struct", .@"union" => {},
                else => return "no C type holds a list of " ++ @typeName(p.child),
            };
            return null;
        },
        else => "no C type holds a " ++ @typeName(B),
    };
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
        if (fieldRefusal(T, name) != null) refused(T);
        const shape = shapeOf(T, name);
        switch (shape) {
            .plain => if (refusal(F) != null) refused(T),
            .optional => if (refusal(@typeInfo(F).optional.child) != null) refused(T),
            .box, .list, .optional_list => {},
        }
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

/// `error.Invalid`, with `reason` in `why`.
pub fn invalid(comptime reason: []const u8, why: *[]const u8) ReadError {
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
            if (comptime numbered(T)) return @fromBackingInt(@intCast(from.*));
            inline for (e.field_names, 0..) |name, i| if (from.* == i) return @field(T, name);
            unreachable;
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
        .@"union" => |u| {
            if (from.tag >= u.field_names.len) return invalid(at ++ ".tag is not a case of " ++ short(T), why);
            inline for (u.field_names, 0..) |name, i| if (from.tag == i) {
                const case_at = at ++ "." ++ name;
                const V = CaseValue(T, name);
                const value: @FieldType(T, name) = switch (comptime caseShapeOf(T, name)) {
                    .none => if (V == void) {} else .{},
                    .text => try readText(arena, case_at, @field(from, name), why),
                    .value, .ref => blk: {
                        const p = @field(from, name) orelse return invalid(case_at ++ " is NULL", why);
                        const held: *const Held(V) = @ptrCast(@alignCast(p));
                        // A union in a union is named as its type, so a union that holds itself
                        // is read by one function.
                        const inner_at = comptime if (@typeInfo(V) == .@"union") short(V) else case_at;
                        const read_value = try readHeld(V, arena, inner_at, held, why);
                        if (comptime caseShapeOf(T, name) == .value) break :blk read_value;
                        const box = try arena.create(V);
                        box.* = read_value;
                        break :blk box;
                    },
                };
                return @unionInit(T, name, value);
            };
            unreachable;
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
        .@"enum" => |e| {
            if (comptime numbered(T)) return @intCast(@backingInt(x));
            inline for (e.field_names, 0..) |name, i| if (x == @field(T, name)) return i;
            unreachable; // an enum that crosses is exhaustive
        },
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
        .@"union" => switch (x) {
            inline else => |v, tag| {
                const name = @tagName(tag);
                var out: Held(T) = .{ .tag = comptime caseIndex(T, name) };
                switch (comptime caseShapeOf(T, name)) {
                    .none => {},
                    .text => @field(out, name) = try write(arena, v),
                    .value => {
                        const held = try arena.create(Held(@TypeOf(v)));
                        held.* = try write(arena, v);
                        @field(out, name) = held;
                    },
                    .ref => {
                        const held = try arena.create(Held(@TypeOf(v.*)));
                        held.* = try write(arena, v.*);
                        @field(out, name) = held;
                    },
                }
                return out;
            },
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

/// Is the value of each case of the enum `T` its number, its place among the cases? Then a
/// value crosses as it is; else as the number of its case, as the header names it.
fn numbered(comptime T: type) bool {
    const values = @typeInfo(T).@"enum".field_values;
    @setEvalBranchQuota(1000 + 10 * values.len);
    for (values, 0..) |v, i| if (v != i) return false;
    return true;
}

/// Is `T` a struct without fields? Nothing is passed for one.
pub fn isBare(comptime T: type) bool {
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

const Figure = union(enum) {
    none,
    label: []const u8,
    speed: Speed,
    size: i32,
    at: Where,
    not: *const Figure,
    group: Group,
    empty: struct {},
};

const Group = struct {
    shapes: []const Figure,
    top: ?*const Figure = null,
};

const Drawing = struct {
    first: ?Figure = null,
    group: Group,
};

test "the C struct of a tagged union: its tag and a pointer per case with a value" {
    const s = @typeInfo(Held(Figure)).@"struct";
    const expected = [_][]const u8{ "tag", "label", "speed", "size", "at", "not", "group" };
    try std.testing.expectEqual(expected.len, s.field_names.len);
    inline for (expected, s.field_names) |want, have| try std.testing.expectEqualStrings(want, have);
    try std.testing.expectEqual(.@"extern", s.layout);
    try std.testing.expectEqual(u32, @FieldType(Held(Figure), "tag"));
    try std.testing.expectEqual(?[*:0]const u8, @FieldType(Held(Figure), "label"));
    try std.testing.expectEqual(?*const anyopaque, @FieldType(Held(Figure), "at"));
    // A union of cases without values is its tag.
    try std.testing.expectEqual(1, @typeInfo(Held(union(enum) { a, b })).@"struct".field_names.len);
    // A field, an item of a list and the box of a struct may hold a union.
    try std.testing.expectEqual(Held(Figure), @FieldType(Held(Drawing), "first"));
    try std.testing.expectEqual(Shape.list, shapeOf(Group, "shapes"));
    try std.testing.expectEqual(Shape.box, shapeOf(Group, "top"));
}

test "a tagged union goes to C and comes back, case by case" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const inner: Figure = .{ .label = "in" };
    const shapes = [_]Figure{
        .none,
        .{ .label = "l" },
        .{ .speed = .slow },
        .{ .size = -3 },
        .{ .at = .{ .x = 5, .label = "five" } },
        .{ .not = &inner },
        .{ .group = .{
            .shapes = &.{ .{ .size = 1 }, .{ .not = &.{ .group = .{ .shapes = &.{} } } } },
            .top = &.none,
        } },
        .{ .empty = .{} },
    };
    for (shapes, 0..) |shape, i| {
        const held = try write(a, shape);
        try std.testing.expectEqual(i, held.tag);
        const back = try read(Figure, a, &held, &why);
        try std.testing.expectEqualStrings(try jsonOf(a, shape), try jsonOf(a, back));
    }
    // Only the pointer of the case is set.
    const at = try write(a, shapes[4]);
    try std.testing.expectEqual(null, at.label);
    try std.testing.expectEqual(null, at.not);
    const where: *const Held(Where) = @ptrCast(@alignCast(at.at.?));
    try std.testing.expectEqual(5, where.x);
    try std.testing.expectEqualStrings("l", std.mem.span((try write(a, shapes[1])).label.?));
    const none = try write(a, @as(Figure, .none));
    try std.testing.expectEqual(.{ null, null, null }, .{ none.label, none.at, none.group });
}

test "a tag out of range and a NULL case are refused, and other cases are not read" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const bogus: *const anyopaque = @ptrFromInt(0x8);
    // The tag names `size`; the pointers of the other cases are garbage that is not read.
    const size: i32 = 4;
    const good: Held(Figure) = .{ .tag = 3, .size = &size, .at = bogus, .label = @ptrCast(bogus) };
    try std.testing.expectEqual(4, (try read(Figure, a, &good, &why)).size);

    const Case = struct { Held(Figure), []const u8 };
    const cases = [_]Case{
        .{ .{ .tag = 8 }, "Figure.tag is not a case of Figure" },
        .{ .{ .tag = 1 }, "Figure.label is NULL" },
        .{ .{ .tag = 4 }, "Figure.at is NULL" },
        .{ .{ .tag = 5 }, "Figure.not is NULL" },
    };
    for (cases) |case| {
        try std.testing.expectError(error.Invalid, read(Figure, a, &case[0], &why));
        try std.testing.expectEqualStrings(case[1], why);
    }
    // Inside a struct, the place is the field's.
    const first: Held(Drawing) = .{ .has_first = 1, .first = .{ .tag = 6 } };
    try std.testing.expectError(error.Invalid, read(Drawing, a, &first, &why));
    try std.testing.expectEqualStrings("Drawing.first.group is NULL", why);
}

fn jsonOf(a: Allocator, x: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, x, .{ .emit_null_optional_fields = false });
}

test "an enum crosses as the number of its case, whatever value Zig gives it" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const Level = enum(i8) { low = -1, high = 7 };
    const Signed = enum(i8) { off, on };
    var why: []const u8 = "";
    try std.testing.expectEqual(1, try write(arena_state.allocator(), Level.high));
    const one: u32 = 1;
    try std.testing.expectEqual(.high, try read(Level, arena_state.allocator(), &one, &why));
    try std.testing.expectEqual(1, try write(arena_state.allocator(), Signed.on));
    try std.testing.expectEqual(.on, try read(Signed, arena_state.allocator(), &one, &why));
    const two: u32 = 2;
    try std.testing.expectError(error.Invalid, read(Level, arena_state.allocator(), &two, &why));
    try std.testing.expectEqualStrings("Level is not a case of Level", why);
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
