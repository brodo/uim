//! The Zig types of a machine, in the file `uim-gen` writes: every struct and
//! union of the types file as a Zig type in the namespace `types`, and the
//! errors with data (`Failure`). The core and the executors work on these
//! types (ADR 0026).
//!
//! - `bytes` is `[]const u8`, `int` `i64`, `float` `f64`, `bool` `bool`
//! - `[]T` is `[]const T`, and `{:}T` is `[]const uim.machine.Entry(T)`
//! - `?T` is `?T = null`, or `?*const T = null` where `T` holds the struct
//!   itself other than through a list or a map
//! - a union whose cases carry no data is an `enum`
//! - a struct names the struct it crosses the C ABI as: `C`, one of the
//!   namespace `c` (gen_c.zig)
//!
//! Next to them: `Context`, with a `?T` field for every param and payload
//! field name (ADR 0025); `Payload`, a union with a case for every type an
//! action names as its payload, and `none` (ADR 0031); the unions the app
//! core's hooks and the executors take and return, one case per view,
//! operation, form, notification kind or list, `void` for a case without a
//! type; and `actionConstants`, the constant params of each action as a
//! `Context`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Value = std.json.Value;
const m = @import("uim").machine;
const gen_c = @import("gen_c.zig");

pub const Diagnostics = gen_c.Diagnostics;
pub const Error = gen_c.Error;

/// Writes the types of `machine` as Zig source, unformatted. On
/// `error.InvalidMachine` a type takes the name `types` or `c`, a payload
/// type is called `none`, or a constant param doesn't fit its type; `diags`
/// says which.
pub fn emit(
    arena: Allocator,
    machine: m.Machine,
    form: Value,
    w: *Writer,
    diags: *Diagnostics,
) (Error || Writer.Error)!void {
    // Inside `types` a type is named as `types.X`: a bare `Form` would also be the file's enum.
    for (machine.types) |t| if (std.mem.eql(u8, t.name, "types") or std.mem.eql(u8, t.name, "c")) {
        try diags.add("the type {s} takes the name of a namespace of the generated file", .{t.name});
        return error.InvalidMachine;
    };

    try w.writeAll(
        \\/// The errors the machine declares data for, each with its data: what
        \\/// `Job.fail` of a host takes. An error without declared data is failed by name.
        \\pub const Failure = union(enum) {
        \\
    );
    for (machine.error_data) |d| {
        try w.print("{f}: ", .{std.zig.fmtId(d.name)});
        try schemaType(machine, d.schema, w);
        try w.writeAll(",\n");
    }
    try w.writeAll(
        \\};
        \\
        \\/// The structs and unions of the types file, as Zig types.
        \\pub const types = struct {
        \\
    );
    for (machine.types, 0..) |t, i| {
        for (t.doc) |line| try w.print("/// {s}\n", .{line});
        switch (t.body) {
            .@"enum" => |names| {
                try w.print("pub const {f} = enum {{\n", .{std.zig.fmtId(t.name)});
                for (names) |name| try w.print("{f},\n", .{std.zig.fmtId(name)});
                try w.writeAll("};\n\n");
            },
            .@"struct" => |fields| {
                try w.print("pub const {f} = struct {{\n", .{std.zig.fmtId(t.name)});
                for (fields) |f| {
                    for (f.doc) |line| try w.print("/// {s}\n", .{line});
                    try w.print("{f}: ", .{std.zig.fmtId(f.name)});
                    try zigType(machine, f.type, @intCast(i), w);
                    try w.writeAll(if (f.type == .optional) " = null,\n" else ",\n");
                }
                try w.print("\n/// The struct a value crosses the C ABI as.\npub const C = c.{f};\n", .{
                    std.zig.fmtId(t.name),
                });
                try w.writeAll("};\n\n");
            },
        }
    }
    try w.writeAll("};\n\n");
    try emitContext(arena, machine, form, w, diags);
    try emitUnions(arena, machine, w);
}

/// No type of the machine: a field of `Context` holds no struct that could
/// hold it.
const no_owner = std.math.maxInt(m.Index);

const Names = std.array_hash_map.String(m.Type);

/// The fields of `schema`'s struct, by name and without `?`, added to `names`.
fn collect(arena: Allocator, machine: m.Machine, names: *Names, schema: ?m.Schema) Allocator.Error!void {
    const sc = schema orelse return;
    switch (machine.types[sc.type].body) {
        .@"enum" => {},
        .@"struct" => |fields| for (fields) |f| {
            const t = if (f.type == .optional) f.type.optional.* else f.type;
            const entry = try names.getOrPut(arena, f.name);
            if (!entry.found_existing) entry.value_ptr.* = t;
        },
    }
}

fn emitContext(
    arena: Allocator,
    machine: m.Machine,
    form: Value,
    w: *Writer,
    diags: *Diagnostics,
) (Error || Writer.Error)!void {
    // The payload types, each once, in the order the actions name them.
    var payload: Names = .empty;
    var payload_types: std.ArrayList(m.Index) = .empty;
    const action_lists = try arena.alloc([]const m.Action, machine.views.len + 1);
    for (action_lists[0..machine.views.len], machine.views) |*list, v| list.* = v.actions;
    action_lists[machine.views.len] = machine.global;
    for (action_lists) |list| for (list) |a| {
        const schema = a.payload orelse continue;
        try collect(arena, machine, &payload, schema);
        if (std.mem.indexOfScalar(m.Index, payload_types.items, schema.type) != null) continue;
        if (std.mem.eql(u8, machine.types[schema.type].name, "none")) {
            try diags.add("the payload type none takes the name of the payload of an action without one", .{});
            return error.InvalidMachine;
        }
        try payload_types.append(arena, schema.type);
    };
    var context: Names = .empty;
    for (machine.views) |v| try collect(arena, machine, &context, v.params);
    for (machine.operations) |o| try collect(arena, machine, &context, o.params);
    for (payload.keys(), payload.values()) |k, v| if (!context.contains(k)) try context.put(arena, k, v);

    try w.writeAll(
        \\/// An action's context: every param and payload field name of the machine,
        \\/// each with its one type (ADR 0025). A view or an operation takes the
        \\/// fields it declares from it.
        \\pub const Context = struct {
        \\
    );
    try fieldsOf(machine, context, w);
    try w.writeAll(
        \\};
        \\
        \\/// An action's payload: the case of the type the action names as its
        \\/// payload in the view it is sent in, or `none` for an action without
        \\/// one (ADR 0031). `$.payload.x` reads `x` of whichever case it is, and
        \\/// is never `$.params.x`.
        \\pub const Payload = union(enum) {
        \\none,
        \\
    );
    for (payload_types.items) |i| {
        const name = std.zig.fmtId(machine.types[i].name);
        try w.print("{f}: types.{f},\n", .{ name, name });
    }
    try w.writeAll(
        \\};
        \\
        \\/// The constant `params` of the action at `action` in `view`'s actions, or
        \\/// in the global actions if `view` is null.
        \\pub fn actionConstants(view: ?View, action: usize) Context {
        \\
    );
    // The constants are in the machine's JSON form, not in its tables.
    const views = try arena.alloc(?Value, machine.views.len);
    var any = false;
    for (views, machine.views) |*actions, v| {
        actions.* = actionsOf(child(form, "views"), v.name);
        any = any or hasConstants(machine, v.actions, actions.*);
    }
    const global = child(form, "global");
    any = any or hasConstants(machine, machine.global, global);
    if (!any) return w.writeAll("_ = .{ view, action };\nreturn .{};\n}\n\n");
    try w.writeAll("const v: usize = if (view) |x| @backingInt(x) else machine.views.len;\nreturn switch (v) {\n");
    for (machine.views, views, 0..) |v, actions, i| {
        const arm: Arm = .{ .index = i, .where = v.name, .list = v.actions, .actions = actions };
        try constantsArm(machine, context, arm, w, diags);
    }
    const arm: Arm = .{ .index = machine.views.len, .where = "global", .list = machine.global, .actions = global };
    try constantsArm(machine, context, arm, w, diags);
    try w.writeAll("else => .{},\n};\n}\n\n");
}

fn fieldsOf(machine: m.Machine, names: Names, w: *Writer) Writer.Error!void {
    for (names.keys(), names.values()) |k, t| {
        try w.print("{f}: ?", .{std.zig.fmtId(k)});
        try zigType(machine, t, no_owner, w);
        try w.writeAll(" = null,\n");
    }
}

/// The value of `key` in the object `v`, if there is one.
fn child(v: ?Value, key: []const u8) ?Value {
    const obj = v orelse return null;
    return if (obj == .object) obj.object.get(key) else null;
}

/// The actions of the view `name`, as the JSON form has them.
fn actionsOf(views: ?Value, name: []const u8) ?Value {
    return child(child(views, name), "actions");
}

/// The constant `params` of `action`, among `actions` of the JSON form.
fn constantsOf(machine: m.Machine, action: m.Action, actions: ?Value) ?Value {
    const params = child(child(actions, machine.action_names[action.action]), "params") orelse return null;
    return if (params == .object) params else null;
}

fn hasConstants(machine: m.Machine, list: []const m.Action, actions: ?Value) bool {
    for (list) |a| if (constantsOf(machine, a, actions) != null) return true;
    return false;
}

/// The actions of one view, or the global ones: an arm of `actionConstants`.
const Arm = struct {
    index: usize,
    where: []const u8,
    list: []const m.Action,
    /// The same actions in the JSON form.
    actions: ?Value,
};

fn constantsArm(
    machine: m.Machine,
    context: Names,
    arm: Arm,
    w: *Writer,
    diags: *Diagnostics,
) (Error || Writer.Error)!void {
    if (!hasConstants(machine, arm.list, arm.actions)) return;
    try w.print("{d} => switch (action) {{\n", .{arm.index});
    for (arm.list, 0..) |a, j| if (constantsOf(machine, a, arm.actions)) |parsed| {
        try w.print("{d} => .{{", .{j});
        for (parsed.object.keys(), parsed.object.values()) |k, v| {
            const t = context.get(k) orelse continue; // no view or operation declares it, so it is dropped
            try w.print(" .{f} = ", .{std.zig.fmtId(k)});
            if (!try literal(machine, t, v, no_owner, w)) {
                try diags.add("{s} {s}: the constant {f} for \"{s}\" doesn't fit its type", .{
                    arm.where, machine.action_names[a.action], std.json.fmt(v, .{}), k,
                });
                return error.InvalidMachine;
            }
            try w.writeByte(',');
        }
        try w.writeAll(" },\n");
    };
    try w.writeAll("else => .{},\n},\n");
}

/// Writes `v` as a Zig literal of `t` and returns true, or returns false if it isn't a value of `t`.
fn literal(machine: m.Machine, t: m.Type, v: Value, owner: m.Index, w: *Writer) Writer.Error!bool {
    switch (t) {
        .optional => |inner| {
            if (v == .null) {
                try w.writeAll("null");
                return true;
            }
            if (gen_c.holdsByValue(machine, inner.*, owner, 0)) try w.writeByte('&');
            return literal(machine, inner.*, v, owner, w);
        },
        .bytes => if (v == .string) {
            try w.print("{f}", .{quoted(v.string)});
            return true;
        },
        .bool => if (v == .bool) {
            try w.print("{}", .{v.bool});
            return true;
        },
        .int => switch (v) {
            .integer => |n| {
                try w.print("{d}", .{n});
                return true;
            },
            .float => |f| if (@round(f) == f and @abs(f) < 0x1p63) {
                try w.print("{d}", .{@as(i64, @intFromFloat(f))});
                return true;
            },
            else => {},
        },
        .float => switch (v) {
            .integer => |n| {
                try w.print("{d}.0", .{n});
                return true;
            },
            .float => |f| {
                try w.print("{e}", .{f});
                return true;
            },
            else => {},
        },
        .array => |item| if (v == .array) {
            try w.writeAll("&.{");
            for (v.array.items) |x| {
                if (!try literal(machine, item.*, x, owner, w)) return false;
                try w.writeByte(',');
            }
            try w.writeByte('}');
            return true;
        },
        .dict => |item| if (v == .object) {
            try w.writeAll("&.{");
            for (v.object.keys(), v.object.values()) |k, x| {
                try w.print(".{{ .key = {f}, .value = ", .{quoted(k)});
                if (!try literal(machine, item.*, x, owner, w)) return false;
                try w.writeAll(" },");
            }
            try w.writeByte('}');
            return true;
        },
        .named => |i| switch (machine.types[i].body) {
            .@"enum" => |cases| if (v == .string) for (cases) |c| {
                if (!std.mem.eql(u8, c, v.string)) continue;
                try w.print(".{f}", .{std.zig.fmtId(c)});
                return true;
            },
            .@"struct" => |fields| if (v == .object) {
                for (v.object.keys()) |k| for (fields) |f| {
                    if (std.mem.eql(u8, f.name, k)) break;
                } else return false;
                try w.writeAll(".{");
                for (fields) |f| {
                    const x = v.object.get(f.name) orelse if (f.type == .optional) continue else return false;
                    try w.print(" .{f} = ", .{std.zig.fmtId(f.name)});
                    if (!try literal(machine, f.type, x, i, w)) return false;
                    try w.writeByte(',');
                }
                try w.writeAll(" }");
                return true;
            },
        },
    }
    return false;
}

/// A tagged union over `Enum` with one case per item of `items`, named by
/// `nameOf(item)` and of the type `schemaOf(item)`, or `void`.
fn unionOf(
    comptime doc: []const u8,
    comptime name: []const u8,
    comptime Enum: []const u8,
    machine: m.Machine,
    items: anytype,
    comptime schemaOf: anytype,
    w: *Writer,
) Writer.Error!void {
    // Zig refuses an empty enum as the tag of a union.
    try w.writeAll(doc ++ "pub const " ++ name ++ " = union(");
    try w.writeAll(if (items.len == 0) "enum" else Enum);
    try w.writeAll(") {\n");
    for (items) |item| {
        try w.print("{f}: ", .{std.zig.fmtId(item.name)});
        try schemaType(machine, schemaOf(item), w);
        try w.writeAll(",\n");
    }
    try w.writeAll("};\n\n");
}

const Named = struct { name: []const u8, schema: ?m.Schema };

fn emitUnions(arena: Allocator, machine: m.Machine, w: *Writer) (Allocator.Error || Writer.Error)!void {
    const S = struct {
        fn params(v: anytype) ?m.Schema {
            return v.params;
        }
        fn viewModel(v: m.View) ?m.Schema {
            return v.view_model;
        }
        fn request(o: m.Operation) ?m.Schema {
            return o.request;
        }
        fn result(o: m.Operation) ?m.Schema {
            return o.result;
        }
        fn subject(o: m.Operation) ?m.Schema {
            return o.subject;
        }
        fn progress(o: m.Operation) ?m.Schema {
            return o.progress;
        }
        fn schema(n: Named) ?m.Schema {
            return n.schema;
        }
    };
    const views = machine.views;
    const ops = machine.operations;
    try unionOf("/// The params an open view holds.\n", "ViewParams", "View", machine, views, S.params, w);
    try unionOf("/// What the shell renders for a view.\n", "ViewModel", "View", machine, views, S.viewModel, w);
    try unionOf("/// The params of an operation's call.\n", "OpParams", "Operation", machine, ops, S.params, w);
    try unionOf("/// The payload of an operation's request.\n", "Request", "Operation", machine, ops, S.request, w);
    try unionOf("/// The result of an operation's request.\n", "Result", "Operation", machine, ops, S.result, w);
    try unionOf("/// What an operation's request acts on.\n", "Subject", "Operation", machine, ops, S.subject, w);
    const progress_doc = "/// What an operation's request reports progress with.\n";
    try unionOf(progress_doc, "Progress", "Operation", machine, ops, S.progress, w);

    try w.writeAll("/// The fields an edit of a form sends.\npub const Fields = union(");
    try w.writeAll(if (machine.form_names.len == 0) "enum" else "Form");
    try w.writeAll(") {\n");
    for (machine.form_names, machine.form_fields) |name, fields| {
        try w.print("{f}: ", .{std.zig.fmtId(name)});
        try schemaType(machine, fields, w);
        try w.writeAll(",\n");
    }
    try w.writeAll("};\n\n");

    try w.writeAll("/// The kinds of `notify`.\npub const NotificationKind = enum {\n");
    for (machine.notifications) |n| try w.print("{f},\n", .{std.zig.fmtId(n.kind)});
    try w.writeAll("};\n\n/// A change from outside, with its data.\npub const Notification = union(");
    try w.writeAll(if (machine.notifications.len == 0) "enum" else "NotificationKind");
    try w.writeAll(") {\n");
    for (machine.notifications) |n| {
        try w.print("{f}: ", .{std.zig.fmtId(n.kind)});
        try schemaType(machine, n.schema, w);
        try w.writeAll(",\n");
    }
    try w.writeAll("};\n\n");

    // The lists by name, each once: a list has one item type (check.zig).
    var lists: std.ArrayList(Named) = .empty;
    for (machine.views) |v| for (v.lists) |l| {
        for (lists.items) |seen| {
            if (std.mem.eql(u8, seen.name, l.name)) break;
        } else try lists.append(arena, .{ .name = l.name, .schema = l.item });
    };
    try w.writeAll("/// The lists `slice` reads.\npub const List = enum {\n");
    for (lists.items) |l| try w.print("{f},\n", .{std.zig.fmtId(l.name)});
    try w.writeAll("};\n\n");
    try unionOf("/// An item of a list.\n", "Item", "List", machine, lists.items, S.schema, w);
}

fn schemaType(machine: m.Machine, schema: ?m.Schema, w: *Writer) Writer.Error!void {
    const s = schema orelse return w.writeAll("void");
    try w.print("types.{f}", .{std.zig.fmtId(machine.types[s.type].name)});
}

/// `t` as the type of a field of the struct `owner`.
fn zigType(machine: m.Machine, t: m.Type, owner: m.Index, w: *Writer) Writer.Error!void {
    switch (t) {
        .bytes => try w.writeAll("[]const u8"),
        .int => try w.writeAll("i64"),
        .float => try w.writeAll("f64"),
        .bool => try w.writeAll("bool"),
        .named => |i| try w.print("types.{f}", .{std.zig.fmtId(machine.types[i].name)}),
        .optional => |inner| {
            try w.writeAll(if (gen_c.holdsByValue(machine, inner.*, owner, 0)) "?*const " else "?");
            try zigType(machine, inner.*, owner, w);
        },
        .array => |item| {
            try w.writeAll("[]const ");
            try zigType(machine, item.*, owner, w);
        },
        .dict => |item| {
            try w.writeAll("[]const @import(\"uim\").machine.Entry(");
            try zigType(machine, item.*, owner, w);
            try w.writeAll(")");
        },
    }
}

fn quoted(bytes: []const u8) std.fmt.Alt([]const u8, writeQuoted) {
    return .{ .data = bytes };
}

fn writeQuoted(bytes: []const u8, w: *Writer) Writer.Error!void {
    try w.writeByte('"');
    try std.zig.stringEscape(bytes, w);
    try w.writeByte('"');
}
