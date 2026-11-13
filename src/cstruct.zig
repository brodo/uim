//! C structs for the values a machine shapes. `uim-gen` turns a schema into an
//! `extern struct` and a `Struct` that describes it; `read` makes a
//! `std.json.Value` of such a struct, and `Buffer` writes a value as one.
//!
//! How a schema becomes a struct:
//! - an object is a struct with one field per property, in the order of
//!   `properties`; a nested object is a struct by value
//! - a string is a `const char *`: UTF-8 that ends with a zero byte
//! - a boolean is a `uint8_t` that is 0 or 1, an integer an `int64_t`, a
//!   number a `double`
//! - a string `enum` is a `uint32_t`: the index of the string in the schema
//! - an array is a pointer `x` and a `size_t x_len`; the pointer must not be
//!   read when the count is 0
//! - a property that is not required, or that may be null, has a
//!   `uint8_t has_x` in front of it. With `has_x` 0 the value is absent and
//!   `x` must not be read. A property that is both is absent in either case;
//!   read back, it is left out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const json = @import("json.zig");

pub const Type = union(enum) {
    string,
    boolean,
    integer,
    number,
    /// The strings of the enum; the value is an index into them.
    @"enum": []const []const u8,
    object: *const Struct,
    /// The type of the items, which is not an array.
    array: *const Type,

    fn size(t: Type) usize {
        return switch (t) {
            .string => @sizeOf(usize),
            .boolean => 1,
            .integer => @sizeOf(i64),
            .number => @sizeOf(f64),
            .@"enum" => @sizeOf(u32),
            .object => |s| s.size,
            .array => unreachable, // an array has two fields
        };
    }

    fn alignment(t: Type) usize {
        return switch (t) {
            .string => @alignOf(usize),
            .boolean => 1,
            .integer => @alignOf(i64),
            .number => @alignOf(f64),
            .@"enum" => @alignOf(u32),
            .object => |s| s.alignment,
            .array => unreachable,
        };
    }
};

/// The layout of one `extern struct`.
pub const Struct = struct {
    size: usize,
    alignment: usize,
    fields: []const Field,
};

pub const Field = struct {
    /// The property in JSON.
    name: []const u8,
    type: Type,
    /// Where the value is in the struct; for an array, its pointer.
    offset: usize,
    /// Where the count of an array is.
    len: usize = 0,
    /// Where the `has_` flag is, for a property that can be absent.
    has: ?usize = null,
    /// Whether an absent value reads back as null rather than left out.
    required: bool = true,
};

fn load(comptime T: type, at: [*]const u8) T {
    return @bitCast(at[0..@sizeOf(T)].*);
}

/// The value of the struct at `ptr`, which `layout` describes, copied into
/// `arena`. What the struct can hold but its type can't is a value the type
/// refuses: an enum out of range stays a number, and a `NULL` string is null.
pub fn read(arena: Allocator, layout: *const Struct, ptr: *const anyopaque) Allocator.Error!Value {
    return readStruct(arena, layout, @ptrCast(ptr));
}

fn readStruct(a: Allocator, layout: *const Struct, base: [*]const u8) Allocator.Error!Value {
    var obj: std.json.ObjectMap = .empty;
    try obj.ensureTotalCapacity(a, layout.fields.len);
    for (layout.fields) |f| {
        if (f.has) |has| if (base[has] == 0) {
            if (f.required) obj.putAssumeCapacity(f.name, .null);
            continue;
        };
        obj.putAssumeCapacity(f.name, switch (f.type) {
            .array => |item| blk: {
                const count = load(usize, base + f.len);
                var items: std.json.Array = try .initCapacity(a, count);
                if (count != 0) {
                    const first: [*]const u8 = @ptrFromInt(load(usize, base + f.offset));
                    for (0..count) |i| items.appendAssumeCapacity(try readValue(a, item.*, first + i * item.size()));
                }
                break :blk .{ .array = items };
            },
            else => try readValue(a, f.type, base + f.offset),
        });
    }
    return .{ .object = obj };
}

fn readValue(a: Allocator, t: Type, at: [*]const u8) Allocator.Error!Value {
    return switch (t) {
        .string => {
            const address = load(usize, at);
            if (address == 0) return .null;
            const text: [*:0]const u8 = @ptrFromInt(address);
            return .{ .string = try a.dupe(u8, std.mem.span(text)) };
        },
        .boolean => .{ .bool = at[0] != 0 },
        .integer => .{ .integer = load(i64, at) },
        .number => .{ .float = load(f64, at) },
        .@"enum" => |names| {
            const index = load(u32, at);
            // Out of range it stays a number, which no enum admits.
            return if (index < names.len) .{ .string = names[index] } else .{ .integer = index };
        },
        .object => |s| readStruct(a, s, at),
        .array => unreachable, // an array is not an item
    };
}

/// Writes values as structs into memory it keeps and reuses, so writing
/// allocates nothing once that memory has grown. Used by one thread:
/// `clear`, then `write` for each value, then `finish`, then `at`.
pub const Buffer = struct {
    gpa: Allocator,
    /// The structs, the arrays and the strings they point to. A pointer is
    /// stored as an offset into `bytes` until `finish`: `bytes` moves when it grows.
    bytes: std.array_list.Aligned(u8, max_alignment) = .empty,
    /// Where the pointers are in `bytes`.
    pointers: std.ArrayList(usize) = .empty,

    const max_alignment: std.mem.Alignment = .@"8";

    pub fn init(gpa: Allocator) Buffer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Buffer) void {
        b.bytes.deinit(b.gpa);
        b.pointers.deinit(b.gpa);
        b.* = undefined;
    }

    pub fn clear(b: *Buffer) void {
        b.bytes.clearRetainingCapacity();
        b.pointers.clearRetainingCapacity();
    }

    /// Writes `value` as the struct that `layout` describes and returns where
    /// it is, for `at`. A property that is missing or of another type than its
    /// schema says, which the runtime has refused before, is absent, zero or
    /// empty.
    pub fn write(b: *Buffer, layout: *const Struct, value: Value) Allocator.Error!usize {
        const start = try b.reserve(layout.size, layout.alignment);
        try b.fillStruct(start, layout, value);
        return start;
    }

    /// Writes the items of `values` as structs that `layout` describes, one
    /// after another, and returns where the first is, for `at`.
    pub fn writeArray(b: *Buffer, layout: *const Struct, values: []const Value) Allocator.Error!usize {
        const stride = std.mem.alignForward(usize, layout.size, layout.alignment);
        const start = try b.reserve(stride * values.len, layout.alignment);
        for (values, 0..) |v, i| try b.fillStruct(start + i * stride, layout, v);
        return start;
    }

    /// Makes the offsets pointers. Nothing is written after it until `clear`.
    pub fn finish(b: *Buffer) void {
        const base = @intFromPtr(b.bytes.items.ptr);
        for (b.pointers.items) |where| b.store(usize, where, base + b.fetch(usize, where));
        b.pointers.clearRetainingCapacity();
    }

    /// The struct that `write` put at `offset`, valid until the next `clear`.
    pub fn at(b: *const Buffer, offset: usize) *const anyopaque {
        return &b.bytes.items[offset];
    }

    /// Room for `size` zero bytes.
    fn reserve(b: *Buffer, size: usize, alignment: usize) Allocator.Error!usize {
        std.debug.assert(alignment <= max_alignment.toByteUnits());
        const start = std.mem.alignForward(usize, b.bytes.items.len, alignment);
        try b.bytes.appendNTimes(b.gpa, 0, start - b.bytes.items.len + size);
        return start;
    }

    fn store(b: *Buffer, comptime T: type, where: usize, value: T) void {
        b.bytes.items[where..][0..@sizeOf(T)].* = @bitCast(value);
    }

    fn fetch(b: *const Buffer, comptime T: type, where: usize) T {
        return @bitCast(b.bytes.items[where..][0..@sizeOf(T)].*);
    }

    fn point(b: *Buffer, where: usize, target: usize) Allocator.Error!void {
        try b.pointers.append(b.gpa, where);
        b.store(usize, where, target);
    }

    fn fillStruct(b: *Buffer, start: usize, layout: *const Struct, value: Value) Allocator.Error!void {
        for (layout.fields) |f| {
            const item: Value = if (value == .object) value.object.get(f.name) orelse .null else .null;
            if (f.has) |has| {
                if (item == .null) continue;
                b.bytes.items[start + has] = 1;
            }
            switch (f.type) {
                .array => |of| {
                    if (item != .array or item.array.items.len == 0) continue;
                    const items = item.array.items;
                    const first = try b.reserve(items.len * of.size(), of.alignment());
                    for (items, 0..) |v, i| try b.fillValue(first + i * of.size(), of.*, v);
                    try b.point(start + f.offset, first);
                    b.store(usize, start + f.len, items.len);
                },
                else => try b.fillValue(start + f.offset, f.type, item),
            }
        }
    }

    fn fillValue(b: *Buffer, where: usize, t: Type, value: Value) Allocator.Error!void {
        switch (t) {
            .string => {
                if (value != .string) return b.store(usize, where, @intFromPtr(@as([*:0]const u8, "")));
                const text = b.bytes.items.len;
                try b.bytes.ensureUnusedCapacity(b.gpa, value.string.len + 1);
                b.bytes.appendSliceAssumeCapacity(value.string);
                b.bytes.appendAssumeCapacity(0);
                try b.point(where, text);
            },
            .boolean => b.bytes.items[where] = @intFromBool(value == .bool and value.bool),
            .integer => b.store(i64, where, switch (value) {
                .integer => |n| n,
                else => if (json.number(value)) |x| std.math.lossyCast(i64, x) else 0,
            }),
            .number => b.store(f64, where, json.number(value) orelse 0),
            .@"enum" => |names| b.store(u32, where, for (names, 0..) |name, i| {
                if (value == .string and std.mem.eql(u8, name, value.string)) break @intCast(i);
            } else 0),
            .object => |s| try b.fillStruct(where, s, value),
            .array => unreachable, // an array is not an item
        }
    }
};
