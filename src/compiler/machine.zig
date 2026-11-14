//! The compiler's form of a UI machine (ADR 0033): what the loader fills
//! from a machine file and its types file, and the only thing the checker
//! and the generators read. It holds what the tables an app links
//! (`uim.machine`) leave out: the fields and the doc comments of the types,
//! the trees of the conditions, and the constants of an action. `uim-gen`
//! writes the tables, the Zig types, the conditions and the C header from it.
//! `Value` is what a machine file is parsed into, and the data of a constant.
//!
//! Indices (`Index`) point into the slices of the same `Machine`, as in the
//! tables, which have the same order.

const std = @import("std");
const tables = @import("uim").machine;

pub const Index = tables.Index;
pub const Kind = tables.Kind;
pub const Mode = tables.Mode;
pub const Target = tables.Target;
pub const ErrorRoute = tables.ErrorRoute;
pub const Schema = tables.Schema;
/// A comparison's test, as the generated conditions pass it to `uim.condition.compare`.
pub const Test = @import("uim").condition.Test;

pub const Machine = struct {
    format: []const u8,
    start: Target,
    /// Error routes that apply to every operation, after its own.
    errors: []const ErrorRoute,
    /// The type of each error name's data, from the top-level `errorData`.
    error_data: []const ErrorData = &.{},
    /// The type of the data of each kind of `notify`, from the top-level `notifications`.
    notifications: []const Notification = &.{},
    views: []const View,
    routes: []const Route,
    operations: []const Operation,
    tasks: []const Task,
    invariants: []const Invariant,
    /// Actions offered by every view with `global = true`.
    global: []const Action,
    /// Every action name used anywhere, in the order of the generated `Action` enum.
    action_names: []const []const u8,
    /// Form ids from the `forms` of the live state's type, in the order of the generated `Form` enum.
    form_names: []const []const u8,
    /// The type of the fields an edit of each form sends, in the order of
    /// `form_names`, from the top-level `forms`. Null for a form it doesn't
    /// list, which takes no fields.
    form_fields: []const ?Schema,
    /// The type of the live state.
    state: Schema,
    /// The structs and unions of the types file, in its order. `Schema.type`
    /// and `Type.named` are indices into it.
    types: []const TypeDef = &.{},
};

/// A type expression of the types file.
pub const Type = union(enum) {
    bytes,
    int,
    float,
    bool,
    /// A struct or union, by its index in `Machine.types`.
    named: Index,
    /// `?T`: may be null or left out.
    optional: *const Type,
    /// `[]T`
    array: *const Type,
    /// `{:}T`: a map from strings to values of the type.
    dict: *const Type,
};

/// A struct or union of the types file.
pub const TypeDef = struct {
    name: []const u8,
    /// Its doc comment, line by line, without the slashes.
    doc: []const []const u8 = &.{},
    body: union(enum) {
        @"struct": []const Field,
        /// A union whose cases carry no data, by case name.
        @"enum": []const []const u8,
    },
};

pub const Field = struct {
    name: []const u8,
    type: Type,
    /// Its doc comment, as `TypeDef.doc`.
    doc: []const []const u8 = &.{},
};

pub const View = struct {
    name: []const u8,
    kind: Kind,
    global: bool = false,
    form: ?Index = null,
    params: ?Schema = null,
    view_model: ?Schema = null,
    /// The lists `slice` reads in the view model, with the type of their items.
    lists: []const List = &.{},
    requires: ?Requires = null,
    actions: []const Action = &.{},
};

pub const List = tables.List;
pub const Notification = tables.Notification;
pub const ErrorData = tables.ErrorData;

pub const Requires = struct {
    holds: Condition,
    otherwise: Target,
};

pub const Action = struct {
    /// Index into `Machine.action_names`.
    action: Index,
    do: Target,
    then: ?Target = null,
    when: ?Condition = null,
    valid_form: bool = false,
    payload: ?Schema = null,
    drop: []const []const u8 = &.{},
    /// Its constant `params`, in the order of the machine file.
    constants: []const Constant = &.{},
};

/// A constant an action adds to its context. The value is data, as the
/// machine file has it.
pub const Constant = struct {
    name: []const u8,
    value: Value,
};

/// A value of a machine file: what the loader reads the file into, and the
/// data of a constant. A struct and a dictionary of the file are both an
/// `object`, whose keys are in the order they are written.
pub const Value = union(enum) {
    null,
    bool: bool,
    integer: i64,
    float: f64,
    string: []const u8,
    array: []const Value,
    object: Object,

    pub const Object = struct {
        names: []const []const u8 = &.{},
        items: []const Value = &.{},

        pub const empty: Object = .{};

        pub fn count(o: Object) usize {
            return o.names.len;
        }

        pub fn keys(o: Object) []const []const u8 {
            return o.names;
        }

        pub fn values(o: Object) []const Value {
            return o.items;
        }

        /// The value under `key`, if there is one.
        pub fn get(o: Object, key: []const u8) ?Value {
            for (o.names, o.items) |name, item| if (std.mem.eql(u8, name, key)) return item;
            return null;
        }
    };

    /// Writes the value on one line, for a message: strings in double
    /// quotes, a list in brackets and an object in braces.
    pub fn format(v: Value, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (v) {
            .null => try w.writeAll("null"),
            .bool => |b| try w.print("{}", .{b}),
            .integer => |n| try w.print("{d}", .{n}),
            .float => |f| try w.print("{d}", .{f}),
            .string => |s| try writeString(s, w),
            .array => |items| {
                try w.writeByte('[');
                for (items, 0..) |item, i| {
                    if (i != 0) try w.writeByte(',');
                    try item.format(w);
                }
                try w.writeByte(']');
            },
            .object => |o| {
                try w.writeByte('{');
                for (o.names, o.items, 0..) |name, item, i| {
                    if (i != 0) try w.writeByte(',');
                    try writeString(name, w);
                    try w.writeByte(':');
                    try item.format(w);
                }
                try w.writeByte('}');
            },
        }
    }

    fn writeString(s: []const u8, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.writeByte('"');
        for (s) |c| switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\t' => try w.writeAll("\\t"),
            '\r' => try w.writeAll("\\r"),
            else => if (c < 0x20) try w.print("\\u{x:0>4}", .{c}) else try w.writeByte(c),
        };
        try w.writeByte('"');
    }
};

test "a value is written on one line" {
    const v: Value = .{ .object = .{
        .names = &.{ "a", "b" },
        .items = &.{ .{ .array = &.{ .{ .integer = 1 }, .{ .float = 1.5 }, .null, .{ .bool = true } } }, .{ .string = "x\"y\n" } },
    } };
    var buffer: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{f}", .{v});
    try std.testing.expectEqualStrings("{\"a\":[1,1.5,null,true],\"b\":\"x\\\"y\\n\"}", text);
    try std.testing.expectEqual(1.5, v.object.get("a").?.array[1].float);
    try std.testing.expectEqual(null, v.object.get("c"));
}

pub const Route = struct {
    name: []const u8,
    cases: []const Case,
    otherwise: Target,
};

pub const Case = struct {
    when: Condition,
    do: Target,
};

pub const Operation = tables.Operation;

pub const Task = struct {
    name: []const u8,
    operation: Index,
    when: ?Condition = null,
};

pub const Invariant = struct {
    name: []const u8,
    holds: Condition,
};

pub const Condition = union(enum) {
    compare: Comparison,
    all: []const Condition,
    any: []const Condition,
    not: *const Condition,
};

pub const Comparison = struct {
    /// The variable's path without the leading `$`: `$.repo.hasChanges` is `{"repo", "hasChanges"}`.
    path: []const []const u8,
    test_: Test,
};
