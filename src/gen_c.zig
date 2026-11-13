//! The C side of `uim-gen`: plans which schemas of a machine become C structs
//! (cstruct.zig says how), and writes those structs as Zig `extern struct`s
//! with their layouts, and as a C header of the whole ABI (abi.zig).
//!
//! A schema becomes a struct if it is an object, directly or through a `$ref`
//! to `#/$defs/Name`, and holds nothing but: objects with `properties`,
//! strings, booleans, integers, numbers, `enum`s of strings, arrays of those
//! with `items`, `$ref`s to `#/$defs/Name`, and `null` as a second type or as
//! an enum value for a property. Keywords that only restrict a value, such as
//! `minimum`, don't matter: the runtime checks them. Anything else, and the
//! whole value crosses as JSON text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Value = std.json.Value;
const m = @import("machine.zig");
const load = @import("load.zig");
const abi = @import("abi.zig");

pub const Diagnostics = load.Diagnostics;
pub const Error = error{ InvalidMachine, OutOfMemory };

/// How the values of one schema cross the C ABI.
pub const Slot = union(enum) {
    /// No schema, and nothing to pass.
    none,
    /// JSON text, and why: null if there is no schema.
    json: ?[]const u8,
    @"struct": struct {
        /// The type named after the view, action or operation.
        name: []const u8,
        /// The struct it is: `name`, or the `$defs` struct it refers to.
        layout: []const u8,
    },
};

pub const Type = union(enum) {
    string,
    boolean,
    integer,
    number,
    /// The name of an enum in `Plan.types`.
    @"enum": []const u8,
    /// The name of a struct in `Plan.types`.
    object: []const u8,
    array: *const Type,
};

pub const Field = struct {
    /// The property in JSON.
    name: []const u8,
    /// Its name in C and Zig.
    ident: []const u8,
    type: Type,
    required: bool,
    /// Whether a `has_` flag precedes it: it is not required, or may be null.
    flagged: bool,
};

/// A type with a name. Names are C identifiers without the prefix.
pub const Named = struct {
    name: []const u8,
    /// The schema it is made of, such as `$defs.Path` or `Op.Commit request`.
    origin: []const u8,
    body: union(enum) {
        @"struct": []const Field,
        /// The strings, in the order of the schema.
        @"enum": []const []const u8,
        /// Another name for a struct.
        alias: []const u8,
    },
    owner: usize,
};

pub const Plan = struct {
    /// Every type, after the types it holds.
    types: []const Named,
    /// By view.
    params: []const Slot,
    view_models: []const Slot,
    /// By view, then by list as in `View.lists`.
    lists: []const []const Slot,
    /// By view, then by action as in `View.actions`.
    payloads: []const []const Slot,
    /// By action as in `Machine.global`.
    global_payloads: []const Slot,
    /// By operation.
    requests: []const Slot,
    results: []const Slot,
    subjects: []const Slot,
    /// By `Machine.error_data`.
    error_data: []const Slot,
    /// By `Machine.notifications`.
    notifications: []const Slot,
    /// By form, as in `Machine.form_names`.
    form_fields: []const Slot,
    /// One line for each schema that crosses as JSON text, and why.
    fallbacks: []const []const u8,

    fn find(p: Plan, name: []const u8) Named {
        for (p.types) |t| if (std.mem.eql(u8, t.name, name)) return t;
        unreachable; // a type is planned before it is named
    }
};

/// Plans the C structs of `machine`. On `error.InvalidMachine` two types have
/// the same name, and `diags` says which.
pub fn plan(arena: Allocator, machine: m.Machine, diags: *Diagnostics) Error!Plan {
    var doc: std.json.ObjectMap = .empty;
    try doc.put(arena, "$defs", try parse(arena, machine.defs));
    var p: Planner = .{ .arena = arena, .defs = doc.get("$defs").? };

    const params = try arena.alloc(Slot, machine.views.len);
    const view_models = try arena.alloc(Slot, machine.views.len);
    const lists = try arena.alloc([]const Slot, machine.views.len);
    const payloads = try arena.alloc([]const Slot, machine.views.len);
    for (machine.views, params, view_models, lists, payloads) |v, *slot, *view_model, *items, *list| {
        const name = try ident(arena, v.name);
        const origin = try join(arena, &.{ v.name, " params" });
        slot.* = try p.slot(v.params, try join(arena, &.{ name, "_params" }), origin, .none);
        const vm_origin = try join(arena, &.{ v.name, " view model" });
        view_model.* = try p.slot(v.view_model, try join(arena, &.{ name, "_view_model" }), vm_origin, .none);
        const item_slots = try arena.alloc(Slot, v.lists.len);
        for (v.lists, item_slots) |l, *item| {
            const item_name = try join(arena, &.{ name, "_", try ident(arena, l.name), "_item" });
            const item_origin = try arena.print("{s} \"{s}\" item", .{ v.name, l.name });
            item.* = try p.slot(l.item, item_name, item_origin, .{ .json = null });
        }
        items.* = item_slots;
        list.* = try p.actions(machine, v.actions, name, v.name);
    }
    const global_payloads = try p.actions(machine, machine.global, "global", "global");
    const requests = try arena.alloc(Slot, machine.operations.len);
    const results = try arena.alloc(Slot, machine.operations.len);
    const subjects = try arena.alloc(Slot, machine.operations.len);
    for (machine.operations, requests, results, subjects) |o, *request, *result, *subject| {
        const name = try ident(arena, o.name);
        const without: Slot = .{ .json = null };
        const request_origin = try join(arena, &.{ o.name, " request" });
        request.* = try p.slot(o.request, try join(arena, &.{ name, "_request" }), request_origin, without);
        const result_origin = try join(arena, &.{ o.name, " result" });
        result.* = try p.slot(o.result, try join(arena, &.{ name, "_result" }), result_origin, without);
        const subject_origin = try join(arena, &.{ o.name, " subject" });
        subject.* = try p.subject(o.subject, try join(arena, &.{ name, "_subject" }), subject_origin);
    }
    const error_data = try arena.alloc(Slot, machine.error_data.len);
    for (machine.error_data, error_data) |d, *slot| {
        const name = try join(arena, &.{ try ident(arena, d.name), "_data" });
        slot.* = try p.slot(d.schema, name, try join(arena, &.{ d.name, " data" }), .{ .json = null });
    }
    const notifications = try arena.alloc(Slot, machine.notifications.len);
    for (machine.notifications, notifications) |n, *slot| {
        const name = try join(arena, &.{ "notification_", try ident(arena, n.kind) });
        const origin = try arena.print("notification \"{s}\" data", .{n.kind});
        slot.* = try p.slot(n.schema, name, origin, .{ .json = null });
    }
    const form_fields = try arena.alloc(Slot, machine.form_names.len);
    for (machine.form_names, machine.form_fields, form_fields) |form, fields, *slot| {
        const name = try join(arena, &.{ try ident(arena, form), "_fields" });
        slot.* = try p.slot(fields, name, try join(arena, &.{ "form ", form, " fields" }), .none);
    }

    var failed = false;
    for (p.types.items, 0..) |t, i| for (p.types.items[0..i]) |other| {
        if (!std.mem.eql(u8, t.name, other.name)) continue;
        try diags.add("{s} and {s} both make the C type {s}", .{ other.origin, t.origin, t.name });
        failed = true;
    };
    if (failed) return error.InvalidMachine;
    return .{
        .types = p.types.items,
        .params = params,
        .view_models = view_models,
        .lists = lists,
        .payloads = payloads,
        .global_payloads = global_payloads,
        .requests = requests,
        .results = results,
        .subjects = subjects,
        .error_data = error_data,
        .notifications = notifications,
        .form_fields = form_fields,
        .fallbacks = p.fallbacks.items,
    };
}

fn parse(arena: Allocator, text: []const u8) Allocator.Error!Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{}) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable, // the loader wrote it
    };
}

fn join(arena: Allocator, parts: []const []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(arena, u8, parts);
}

/// `name` as part of a C identifier: what is not a letter, a digit or `_` becomes `_`.
pub fn ident(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    const out = try arena.dupe(u8, name);
    for (out) |*ch| if (!std.ascii.isAlphanumeric(ch.*) and ch.* != '_') {
        ch.* = '_';
    };
    return out;
}

/// What a field can't be called in C or C++.
const reserved = [_][]const u8{
    "auto",     "break",   "case",      "char",     "const",    "continue", "default",  "do",
    "double",   "else",    "enum",      "extern",   "float",    "for",      "goto",     "if",
    "inline",   "int",     "long",      "register", "restrict", "return",   "short",    "signed",
    "sizeof",   "static",  "struct",    "switch",   "typedef",  "union",    "unsigned", "void",
    "volatile", "while",   "bool",      "true",     "false",    "class",    "delete",   "friend",
    "new",      "private", "protected", "public",   "template", "this",     "throw",    "try",
    "catch",    "virtual", "namespace", "operator", "using",    "typename", "explicit", "export",
    "mutable",  "and",     "or",        "not",      "xor",      "typeof",   "nullptr",  "alignas",
    "alignof",  "asm",
};

fn isFieldName(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (reserved) |word| if (std.mem.eql(u8, word, name)) return false;
    return true;
}

const Planner = struct {
    arena: Allocator,
    /// The machine's `$defs`.
    defs: Value,
    types: std.ArrayList(Named) = .empty,
    /// What each `$defs` schema referred to so far has become.
    seen: std.array_hash_map.String(Def) = .empty,
    fallbacks: std.ArrayList([]const u8) = .empty,
    /// Why the schema at hand has no C type, after `error.Unsupported`.
    reason: []const u8 = "",
    owners: usize = 0,

    const Def = union(enum) {
        /// Being planned: a `$ref` to it from inside is a cycle.
        open,
        done: Typed,
        unsupported: []const u8,
    };

    const Typed = struct { type: Type, nullable: bool = false };

    const Unsupported = error{ Unsupported, OutOfMemory };

    fn fail(p: *Planner, comptime fmt: []const u8, args: anytype, at: []const u8) Unsupported {
        p.reason = p.arena.print("{s}: " ++ fmt, .{at} ++ args) catch return error.OutOfMemory;
        return error.Unsupported;
    }

    fn actions(
        p: *Planner,
        machine: m.Machine,
        list: []const m.Action,
        view_ident: []const u8,
        view: []const u8,
    ) Allocator.Error![]const Slot {
        const a = p.arena;
        const slots = try a.alloc(Slot, list.len);
        for (list, slots) |action, *out| {
            const action_name = machine.action_names[action.action];
            const name = try join(a, &.{ view_ident, "_", try ident(a, action_name), "_payload" });
            const origin = try a.print("{s} \"{s}\" payload", .{ view, action_name });
            out.* = try p.slot(action.payload, name, origin, .none);
        }
        return slots;
    }

    /// The slot of `schema`, whose struct is called `name`. `without` is the
    /// slot of a missing schema; `none` there also says that the schema is an
    /// object whether or not it says so, as the params of a view and the
    /// payload of an action are.
    fn slot(p: *Planner, schema: ?m.Schema, name: []const u8, origin: []const u8, without: Slot) Allocator.Error!Slot {
        const s = schema orelse return without;
        const owner = p.newOwner();
        const layout = p.top(try parse(p.arena, s.json), name, origin, owner, without == .none) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => {
                p.disown(owner);
                try p.fallbacks.append(p.arena, p.reason);
                return .{ .json = p.reason };
            },
        };
        if (!std.mem.eql(u8, layout, name))
            try p.add(name, origin, .{ .alias = layout }, owner);
        return .{ .@"struct" = .{ .name = name, .layout = layout } };
    }

    /// The slot of the subject of an operation: like that of a result, but
    /// without a schema the subject is null.
    fn subject(p: *Planner, schema: ?m.Schema, name: []const u8, origin: []const u8) Allocator.Error!Slot {
        if (schema == null) return .none;
        return p.slot(schema, name, origin, .{ .json = null });
    }

    /// The name of the struct a whole value is.
    fn add(
        p: *Planner,
        name: []const u8,
        origin: []const u8,
        body: @FieldType(Named, "body"),
        owner: usize,
    ) Allocator.Error!void {
        try p.types.append(p.arena, .{ .name = name, .origin = origin, .body = body, .owner = owner });
    }

    fn top(
        p: *Planner,
        schema: Value,
        name: []const u8,
        origin: []const u8,
        owner: usize,
        object: bool,
    ) Unsupported![]const u8 {
        const typed = try p.typeOf(schema, name, origin, owner, object);
        if (typed.nullable) return p.fail("may be null as a whole", .{}, origin);
        if (typed.type != .object) return p.fail("is not an object", .{}, origin);
        return typed.type.object;
    }

    fn newOwner(p: *Planner) usize {
        p.owners += 1;
        return p.owners;
    }

    /// Drops the types planned for a schema that turned out to have no C type.
    fn disown(p: *Planner, owner: usize) void {
        var kept: usize = 0;
        for (p.types.items) |t| if (t.owner != owner) {
            p.types.items[kept] = t;
            kept += 1;
        };
        p.types.items.len = kept;
    }

    /// Keywords that say what a value is made of. The others only restrict it.
    const shaping = [_][]const u8{ "type", "enum", "properties", "required", "additionalProperties", "items" };
    const restricting = [_][]const u8{
        "minLength",   "minimum", "maximum",  "minItems", "minProperties", "maxProperties", "title",
        "description", "comment", "$comment", "default",  "examples",      "$schema",
    };

    fn typeOf(
        p: *Planner,
        schema: Value,
        name: []const u8,
        at: []const u8,
        owner: usize,
        implicit_object: bool,
    ) Unsupported!Typed {
        const a = p.arena;
        if (schema != .object) return p.fail("is not a schema object", .{}, at);
        const s = schema.object;
        var shaped = false;
        for (s.keys()) |key| {
            if (std.mem.eql(u8, key, "$ref")) continue;
            if (isOneOf(key, &shaping)) {
                shaped = true;
            } else if (!isOneOf(key, &restricting)) return p.fail("\"{s}\" has no C type", .{key}, at);
        }
        if (s.get("$ref")) |ref| {
            if (shaped) return p.fail("a $ref beside other keywords has no C type", .{}, at);
            return p.def(ref.string, at);
        }

        var nullable = false;
        var kind: ?[]const u8 = null;
        if (s.get("type")) |t| {
            const names: []const Value = switch (t) {
                .string => &.{t},
                .array => |list| list.items,
                else => return p.fail("\"type\" is neither a string nor a list", .{}, at),
            };
            for (names) |type_name| {
                if (type_name != .string) return p.fail("\"type\" is neither a string nor a list of them", .{}, at);
                if (std.mem.eql(u8, type_name.string, "null")) {
                    nullable = true;
                } else if (kind == null) {
                    kind = type_name.string;
                } else return p.fail("more than one type has no C type", .{}, at);
            }
            if (kind == null) return p.fail("only null has no C type", .{}, at);
        }

        if (s.get("enum")) |e| {
            if (e != .array) return p.fail("\"enum\" is not a list", .{}, at);
            if (kind != null and !std.mem.eql(u8, kind.?, "string"))
                return p.fail("an enum of other values than strings has no C type", .{}, at);
            var names: std.ArrayList([]const u8) = .empty;
            for (e.array.items) |item| switch (item) {
                .null => nullable = true,
                .string => |text| {
                    if (text.len == 0) return p.fail("an empty enum string has no C name", .{}, at);
                    for (names.items) |earlier| if (std.mem.eql(u8, earlier, text))
                        return p.fail("an enum that names \"{s}\" twice has no C type", .{text}, at);
                    try names.append(a, text);
                },
                else => return p.fail("an enum of other values than strings has no C type", .{}, at),
            };
            if (names.items.len == 0) return p.fail("an enum without strings has no C type", .{}, at);
            try p.add(name, at, .{ .@"enum" = names.items }, owner);
            return .{ .type = .{ .@"enum" = name }, .nullable = nullable };
        }

        if (kind == null and !implicit_object) return p.fail("a schema without a type has no C type", .{}, at);
        const of = kind orelse "object";
        const eql = std.mem.eql;
        if (eql(u8, of, "string")) return .{ .type = .string, .nullable = nullable };
        if (eql(u8, of, "boolean")) return .{ .type = .boolean, .nullable = nullable };
        if (eql(u8, of, "integer")) return .{ .type = .integer, .nullable = nullable };
        if (eql(u8, of, "number")) return .{ .type = .number, .nullable = nullable };
        if (eql(u8, of, "array")) {
            const items = s.get("items") orelse return p.fail("an array without \"items\" has no C type", .{}, at);
            const item = try p.typeOf(items, name, try join(a, &.{ at, "[]" }), owner, false);
            if (item.nullable) return p.fail("an array of items that may be null has no C type", .{}, at);
            if (item.type == .array) return p.fail("an array of arrays has no C type", .{}, at);
            const boxed = try a.create(Type);
            boxed.* = item.type;
            return .{ .type = .{ .array = boxed }, .nullable = nullable };
        }
        if (!eql(u8, of, "object")) return p.fail("the type \"{s}\" has no C type", .{of}, at);

        const props = s.get("properties") orelse Value{ .null = {} };
        if (props != .object or props.object.count() == 0)
            return p.fail("an object without \"properties\" has no C type", .{}, at);
        if (s.get("additionalProperties")) |extra| if (extra != .bool)
            return p.fail("\"additionalProperties\" as a schema has no C type", .{}, at);
        var fields: std.ArrayList(Field) = .empty;
        var taken: std.array_hash_map.String([]const u8) = .empty;
        for (props.object.keys(), props.object.values()) |key, prop| {
            const field_ident = try ident(a, key);
            if (!isFieldName(field_ident)) return p.fail("the property \"{s}\" has no C name", .{key}, at);
            const prop_name = try join(a, &.{ name, "_", field_ident });
            const typed = try p.typeOf(prop, prop_name, try join(a, &.{ at, ".", key }), owner, false);
            const required = if (s.get("required")) |list| list == .array and for (list.array.items) |item| {
                if (item == .string and eql(u8, item.string, key)) break true;
            } else false else false;
            const field: Field = .{
                .name = key,
                .ident = field_ident,
                .type = typed.type,
                .required = required,
                .flagged = !required or typed.nullable,
            };
            const names: [3]?[]const u8 = .{
                field_ident,
                if (field.flagged) try join(a, &.{ "has_", field_ident }) else null,
                if (field.type == .array) try join(a, &.{ field_ident, "_len" }) else null,
            };
            for (names) |maybe| if (maybe) |field_name| {
                const entry = try taken.getOrPut(a, field_name);
                if (entry.found_existing) return p.fail(
                    "the properties \"{s}\" and \"{s}\" both need the C name {s}",
                    .{ entry.value_ptr.*, key, field_name },
                    at,
                );
                entry.value_ptr.* = key;
            };
            try fields.append(a, field);
        }
        try p.add(name, at, .{ .@"struct" = fields.items }, owner);
        return .{ .type = .{ .object = name }, .nullable = nullable };
    }

    /// The type of the `$defs` schema that `ref` points to, planned once.
    fn def(p: *Planner, ref: []const u8, at: []const u8) Unsupported!Typed {
        const a = p.arena;
        const prefix = "#/$defs/";
        if (!std.mem.startsWith(u8, ref, prefix) or std.mem.indexOfScalar(u8, ref[prefix.len..], '/') != null)
            return p.fail("a $ref to {s} has no C type, only one to #/$defs/Name has", .{ref}, at);
        const def_name = ref[prefix.len..];
        const origin = try join(a, &.{ "$defs.", def_name });
        if (p.seen.get(def_name)) |known| switch (known) {
            .open => return p.fail("{s} refers to itself, which has no C type", .{origin}, at),
            .done => |typed| return typed,
            .unsupported => |why| {
                p.reason = why;
                return error.Unsupported;
            },
        };
        try p.seen.put(a, def_name, .open);
        const owner = p.newOwner();
        const schema = p.defs.object.get(def_name).?; // the loader resolved every $ref
        const typed = p.typeOf(schema, try ident(a, def_name), origin, owner, false) catch |e| {
            if (e == error.Unsupported) {
                p.disown(owner);
                p.seen.putAssumeCapacity(def_name, .{ .unsupported = p.reason });
            }
            return e;
        };
        p.seen.putAssumeCapacity(def_name, .{ .done = typed });
        return typed;
    }
};

/// `<view> "<list>"` for each list of each view, in the order of `Plan.lists`.
fn listNames(arena: Allocator, machine: m.Machine) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (machine.views) |v| for (v.lists) |l| {
        try names.append(arena, try arena.print("{s} \"{s}\"", .{ v.name, l.name }));
    };
    return names.items;
}

fn notificationNames(arena: Allocator, machine: m.Machine) Allocator.Error![]const []const u8 {
    const names = try arena.alloc([]const u8, machine.notifications.len);
    for (names, machine.notifications) |*name, n| name.* = try arena.print("\"{s}\"", .{n.kind});
    return names;
}

fn flatten(arena: Allocator, lists: []const []const Slot) Allocator.Error![]const Slot {
    var out: std.ArrayList(Slot) = .empty;
    for (lists) |list| try out.appendSlice(arena, list);
    return out.items;
}

fn isOneOf(key: []const u8, list: []const []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, key)) return true;
    return false;
}

// ---- Zig ----

/// Writes the structs of `p` as Zig source, unformatted: the namespace `c` of
/// `extern struct`s and enums, and `layouts`, which describes each struct.
pub fn emitZig(p: Plan, w: *Writer) Writer.Error!void {
    try w.writeAll(
        \\/// The C structs of the machine's schemas: what the params of a view, the
        \\/// payload of an action, the payload and result of an effect and the data
        \\/// of an error cross the C ABI as. `uim.cstruct` says how a schema becomes a struct.
        \\pub const c = struct {
        \\
    );
    for (p.types) |t| {
        try w.print("/// {s}\n", .{t.origin});
        switch (t.body) {
            .alias => |target| try w.print("pub const {s} = {s};\n", .{ t.name, target }),
            .@"enum" => |names| {
                try w.print("pub const {s} = enum(u32) {{\n", .{t.name});
                for (names) |name| try w.print("{f},\n", .{std.zig.fmtId(name)});
                try w.writeAll("};\n");
            },
            .@"struct" => |fields| {
                try w.print("pub const {s} = extern struct {{\n", .{t.name});
                for (fields) |f| {
                    const id = std.zig.fmtId(f.ident);
                    if (f.flagged) try w.print("has_{s}: u8 = 0,\n", .{f.ident});
                    switch (f.type) {
                        .array => |item| {
                            try w.print("{f}: ?[*]const {f}", .{ id, zigType(item.*, false) });
                            if (f.flagged) try w.writeAll(" = null");
                            try w.print(",\n{s}_len: usize", .{f.ident});
                            if (f.flagged) try w.writeAll(" = 0");
                        },
                        else => {
                            try w.print("{f}: {f}", .{ id, zigType(f.type, f.flagged) });
                            if (f.flagged) try w.writeAll(if (f.type == .string) " = null" else " = undefined");
                        },
                    }
                    try w.writeAll(",\n");
                }
                try w.writeAll("};\n");
            },
        }
    }
    try w.writeAll("};\n\nconst layouts = struct {\n");
    for (p.types) |t| {
        if (t.body != .@"struct") continue;
        try w.print(
            "const {0s}: cs.Struct = .{{\n.size = @sizeOf(c.{0s}),\n.alignment = @alignOf(c.{0s}),\n.fields = &.{{\n",
            .{t.name},
        );
        for (t.body.@"struct") |f| {
            try w.print(".{{ .name = {f}, .type = ", .{quoted(f.name)});
            try layoutType(p, f.type, w);
            try w.print(", .offset = @offsetOf(c.{s}, {f})", .{ t.name, quoted(f.ident) });
            if (f.type == .array) try w.print(", .len = @offsetOf(c.{s}, \"{s}_len\")", .{ t.name, f.ident });
            if (f.flagged) try w.print(", .has = @offsetOf(c.{s}, \"has_{s}\")", .{ t.name, f.ident });
            if (!f.required) try w.writeAll(", .required = false");
            try w.writeAll(" },\n");
        }
        try w.writeAll("},\n};\n");
    }
    try w.writeAll("};\n\n");
}

const ZigType = struct { type: Type, optional: bool };

fn zigType(t: Type, optional: bool) std.fmt.Alt(ZigType, writeZigType) {
    return .{ .data = .{ .type = t, .optional = optional } };
}

fn writeZigType(t: ZigType, w: *Writer) Writer.Error!void {
    switch (t.type) {
        .string => try w.writeAll(if (t.optional) "?[*:0]const u8" else "[*:0]const u8"),
        .boolean => try w.writeAll("u8"),
        .integer => try w.writeAll("i64"),
        .number => try w.writeAll("f64"),
        .@"enum", .object => |name| try w.writeAll(name),
        .array => unreachable, // an array is two fields
    }
}

fn layoutType(p: Plan, t: Type, w: *Writer) Writer.Error!void {
    switch (t) {
        .string, .boolean, .integer, .number => try w.print(".{t}", .{t}),
        .@"enum" => |name| {
            try w.writeAll(".{ .@\"enum\" = &.{");
            for (p.find(name).body.@"enum") |text| try w.print("{f},", .{quoted(text)});
            try w.writeAll("} }");
        },
        .object => |name| try w.print(".{{ .object = &layouts.{s} }}", .{name}),
        .array => |item| {
            try w.writeAll(".{ .array = &@as(cs.Type, ");
            try layoutType(p, item.*, w);
            try w.writeAll(") }");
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

// ---- C ----

/// What the header declares for every machine. `$p` is the prefix, `$P` the
/// prefix in capitals. The structs are those of abi.zig, field by field.
const fixed_types =
    \\typedef struct $p_core $p_core;
    \\
    \\typedef uint32_t $p_event_type;
    \\enum { $P_EVENT_SHOWN = 1, $P_EVENT_REJECTED = 2, $P_EVENT_FINISHED = 3, $P_EVENT_FAILED = 4 };
    \\
    \\/* The kind of a view. */
    \\typedef uint32_t $p_kind;
    \\enum { $P_KIND_MAIN = 0, $P_KIND_DIALOG = 1, $P_KIND_FOLDOUT = 2, $P_KIND_POPOVER = 3, $P_KIND_MENU = 4 };
    \\
    \\/* How an operation runs. */
    \\typedef uint32_t $p_mode;
    \\enum { $P_MODE_BLOCKING = 0, $P_MODE_DETACHED = 1, $P_MODE_CONCURRENT = 2 };
    \\
    \\typedef struct $p_error_info {
    \\    const char *name;
    \\    const char *cause;
    \\} $p_error_info;
    \\
    \\/* A request in flight. `id` is what $p_cancel takes. */
    \\typedef struct $p_running {
    \\    uint64_t id;
    \\    const char *op;
    \\    const char *task; /* the background task it belongs to, or NULL */
    \\    $p_mode mode;
    \\    uint8_t cancellable;
    \\    uint8_t cancelling;
    \\} $p_running;
    \\
    \\/* The top view changed, was shown again, or its data changed. Render
    \\ * `view_model`, enable exactly `actions`, and pass `revision` and `view_id`
    \\ * back with $p_send. */
    \\typedef struct $p_shown {
    \\    uint64_t revision;
    \\    const char *view;
    \\    uint32_t view_id; /* a $P_VIEW_ constant; it says what `params` and `view_model` point to */
    \\    $p_kind kind;
    \\    const void *params;
    \\    const char *const *stack; /* the open views, the top one last */
    \\    size_t stack_len;
    \\    const $p_error_info *error; /* the error that led to this view, or NULL */
    \\    const void *view_model;
    \\    const char *const *actions;
    \\    size_t actions_len;
    \\    const char *busy; /* the blocking operation the machine waits for, or NULL */
    \\    const $p_running *running;
    \\    size_t running_len;
    \\} $p_shown;
    \\
    \\/* An action, edit or task was refused and nothing ran. */
    \\typedef struct $p_rejected {
    \\    const char *action;
    \\    const char *reason;
    \\} $p_rejected;
    \\
    \\/* The machine is broken: a bug, not a user error. */
    \\typedef struct $p_failed {
    \\    const char *error;
    \\    const char *cause;
    \\} $p_failed;
    \\
    \\/* `type` says which of the pointers is set; the others are NULL, and
    \\ * $P_EVENT_FINISHED sets none. */
    \\typedef struct $p_event {
    \\    $p_event_type type;
    \\    const $p_shown *shown;
    \\    const $p_rejected *rejected;
    \\    const $p_failed *failed;
    \\} $p_event;
    \\
    \\/* A failed effect. `name` selects the error route. */
    \\typedef struct $p_op_error {
    \\    const char *name;
    \\    const char *cause; /* NULL is the empty string */
    \\    uint32_t error_id; /* the $P_ERROR_ constant of `name`; it says what `data` points to */
    \\    const void *data; /* NULL is null */
    \\} $p_op_error;
    \\
    \\/* A window of a long list, from $p_slice. `items` points to `items_len`
    \\ * items of the list one after another: structs of its item type, or JSON
    \\ * text of the array if they cross as JSON text. */
    \\typedef struct $p_window {
    \\    const void *items;
    \\    size_t items_len;
    \\} $p_window;
    \\
    \\/* The outcome of a shell effect, for $p_resolve. */
    \\typedef struct $p_outcome {
    \\    const $p_op_error *error; /* NULL if the effect succeeded */
    \\    const void *result; /* if `error` is NULL; what it points to depends on the operation */
    \\} $p_outcome;
    \\
    \\/* Receives every event, on the core thread. */
    \\typedef void (*$p_event_fn)(void *ctx, const $p_event *event);
    \\
    \\/* Receives a shell effect to run, on the core thread. `op_id` is a $P_OP_
    \\ * constant; it says what `payload` and `subject` point to. The shell
    \\ * reports the outcome with $p_resolve. */
    \\typedef void (*$p_effect_fn)(void *ctx, uint64_t request_id, uint32_t op_id, const char *op,
    \\                             const void *payload, const void *subject);
    \\
;

const fixed_functions =
    \\/* Creates a core and its threads. NULL if that fails. `on_effect` may be
    \\ * NULL. Nothing happens until $p_start. */
    \\$p_core *$p_create($p_event_fn on_event, $p_effect_fn on_effect, void *ctx);
    \\
    \\/* Handles the messages queued so far, stops every thread and frees the
    \\ * core. No callback runs after it returns. Not from inside a callback. */
    \\void $p_destroy($p_core *core);
    \\
    \\/* Messages: queued for the core thread; they return at once. */
    \\void $p_start($p_core *core);
    \\/* `revision` and `view_id` are those of the $p_shown the user acted on.
    \\ * `view_id` and `action` say what `payload` points to. An action sent for
    \\ * another view than the top one is rejected. */
    \\void $p_send($p_core *core, uint64_t revision, uint32_t view_id, const char *action,
    \\             const void *payload);
    \\/* `form` says what `fields` points to. */
    \\void $p_edit($p_core *core, uint64_t revision, const char *form, const void *fields);
    \\/* `op_id` is the one the effect callback was passed. */
    \\void $p_resolve($p_core *core, uint64_t request_id, uint32_t op_id, const $p_outcome *outcome);
    \\void $p_cancel($p_core *core, uint64_t request_id);
    \\/* `kind` says what `data` points to. A kind the machine doesn't declare is refused. */
    \\void $p_notify($p_core *core, const char *kind, const void *data);
    \\
    \\/* Queries: answered by the core thread; not from inside a callback. */
    \\/* A window of a long list of the view shown at `revision`, to be freed with
    \\ * $p_free. NULL if the revision is stale, the view has no such list, or it
    \\ * is called from inside a callback. */
    \\$p_window *$p_slice($p_core *core, uint64_t revision, const char *list, uint32_t offset, uint32_t limit);
    \\void $p_free($p_core *core, $p_window *window);
    \\
;

/// The names `fixed_types` and `fixed_functions` declare, without the prefix.
const fixed_names = [_][]const u8{
    "core",     "event_type", "kind",  "mode",     "error_info", "running",  "shown",
    "rejected", "failed",     "event", "op_error", "outcome",    "event_fn", "effect_fn",
    "window",
} ++ abi.function_names;

const fixed_constants = [_][]const u8{
    "EVENT_SHOWN",      "EVENT_REJECTED", "EVENT_FINISHED", "EVENT_FAILED",  "KIND_MAIN",     "KIND_DIALOG",
    "KIND_FOLDOUT",     "KIND_POPOVER",   "KIND_MENU",      "MODE_BLOCKING", "MODE_DETACHED", "MODE_CONCURRENT",
    "ERROR_UNDECLARED",
};

/// Writes the C header of the ABI that `abi.exportAll` exports under `prefix`
/// for `machine`. On `error.InvalidMachine` the header would declare a name
/// twice or `prefix` is no C identifier; `diags` says which, and nothing
/// useful has been written.
pub fn emitHeader(
    arena: Allocator,
    machine: m.Machine,
    p: Plan,
    prefix: []const u8,
    source_name: []const u8,
    w: *Writer,
    diags: *Diagnostics,
) (Error || Writer.Error)!void {
    if (!isFieldName(prefix) or !std.mem.eql(u8, prefix, try ident(arena, prefix))) {
        try diags.add("the prefix \"{s}\" is not a C identifier", .{prefix});
        return error.InvalidMachine;
    }
    const upper = try std.ascii.allocUpperString(arena, prefix);
    var h: Header = .{ .arena = arena, .p = p, .prefix = prefix, .upper = upper, .w = w, .diags = diags };
    for (fixed_names) |name| try h.declare(try join(arena, &.{ prefix, "_", name }), "the ABI");
    for (fixed_constants) |name| try h.declare(try join(arena, &.{ upper, "_", name }), "the ABI");

    try w.print(
        \\/* Generated by uim-gen from {s}. Do not edit; change the machine file and rebuild.
        \\ *
        \\ * The C ABI of the core: one opaque core, message calls that only queue,
        \\ * and two callbacks that run on the core thread.
        \\ *
        \\ * Memory: what a callback is passed, and everything that points to, is
        \\ * valid only during the callback. What a function is passed, and
        \\ * everything that points to, is copied before the function returns. The
        \\ * window {s}_slice returns belongs to the caller, who frees it with {s}_free.
        \\ *
        \\ * A string is UTF-8 and ends with a zero byte. An array is a pointer `x`
        \\ * and a count `x_len`; the pointer must not be read when the count is 0.
        \\ * An enum is a uint32_t, a flag a uint8_t that is 0 or 1.
        \\ *
        \\ * The values with a schema in the machine are `const void *`: the params
        \\ * and the view model of a view, the items of its lists, the payload of an
        \\ * action, the payload, the subject and the result of an effect, the data
        \\ * of an error and of a notification, and the fields of a form. What one
        \\ * points to is fixed per view, list, action, operation, error name,
        \\ * notification kind and form, and written next to each below: a struct,
        \\ * JSON text (a `const char *`), or nothing (NULL). In a struct, a property
        \\ * that is not required or may be null has a `has_x` in front of it; with
        \\ * `has_x` 0 the value is absent and `x` must not be read. Without a schema
        \\ * a view has no params and an empty view model, an action no payload, an
        \\ * effect no subject and a form no fields; the payload and the result of
        \\ * an effect and the data of an error are JSON text.
        \\ *
        \\
    , .{ source_name, prefix, prefix });
    try h.count("params of views", &.{p.params});
    try h.count("view models", &.{p.view_models});
    try h.count("items of lists", p.lists);
    var all_payloads: std.ArrayList(Slot) = .empty;
    for (p.payloads) |list| try all_payloads.appendSlice(arena, list);
    try all_payloads.appendSlice(arena, p.global_payloads);
    try h.count("payloads of actions", &.{all_payloads.items});
    try h.count("payloads of effects", &.{p.requests});
    try h.count("subjects of effects", &.{p.subjects});
    try h.count("results of effects", &.{p.results});
    try h.count("data of errors", &.{p.error_data});
    try h.count("data of notifications", &.{p.notifications});
    try h.count("fields of forms", &.{p.form_fields});
    try w.print(
        \\ */
        \\#ifndef {0s}_UIM_H
        \\#define {0s}_UIM_H
        \\
        \\#include <stddef.h>
        \\#include <stdint.h>
        \\
        \\#ifdef __cplusplus
        \\extern "C" {{
        \\#endif
        \\
        \\
    , .{upper});
    try h.fixed(fixed_types);

    try w.print(
        "\n/* The views: `view_id` of {s}_shown, and what its `params` and `view_model` point to. */\nenum {{\n",
        .{prefix},
    );
    for (machine.views, p.params, p.view_models, 0..) |v, params, view_model, i| {
        const name = try join(arena, &.{ upper, "_VIEW_", try ident(arena, v.name) });
        try h.declare(name, v.name);
        try w.print("    {s} = {d}, /* params: ", .{ name, i });
        try h.pointee(params);
        try w.writeAll("; view model: ");
        try h.pointee(view_model);
        try w.writeAll(" */\n");
    }
    try w.writeAll(
        \\};
        \\
        \\/* The operations: `op_id` of an effect, and what its `payload`, its `subject`
        \\ * and its `result` point to. */
        \\enum {
        \\
    );
    for (machine.operations, p.requests, p.subjects, p.results, 0..) |o, request, subject, result, i| {
        const name = try join(arena, &.{ upper, "_OP_", try ident(arena, o.name) });
        try h.declare(name, o.name);
        try w.print("    {s} = {d}, /* payload: ", .{ name, i });
        try h.pointee(request);
        try w.writeAll("; subject: ");
        try h.pointee(subject);
        try w.writeAll("; result: ");
        try h.pointee(result);
        try w.writeAll(" */\n");
    }
    try w.print(
        \\}};
        \\
        \\/* The errors: `error_id` of {0s}_op_error, and what its `data` points to.
        \\ * {1s}_ERROR_UNDECLARED is for a name the machine declares no data for. */
        \\enum {{
        \\    {1s}_ERROR_UNDECLARED = 0, /* data: JSON text */
        \\
    , .{ prefix, upper });
    for (machine.error_data, p.error_data, 1..) |d, slot, i| {
        const name = try join(arena, &.{ upper, "_ERROR_", try ident(arena, d.name) });
        try h.declare(name, d.name);
        try w.print("    {s} = {d}, /* data: ", .{ name, i });
        try h.pointee(slot);
        try w.writeAll(" */\n");
    }
    try w.writeAll("};\n\n");
    try h.byName(
        "The lists of {s}_slice, by view, and what their items are:",
        "the views have no lists",
        try listNames(arena, machine),
        try flatten(arena, p.lists),
    );
    try h.byName(
        "The kinds of {s}_notify, and what its `data` points to:",
        "the machine declares no notifications, so every kind is refused",
        try notificationNames(arena, machine),
        p.notifications,
    );
    try h.byName(
        "The forms of {s}_edit, and what its `fields` point to:",
        "the machine has no forms",
        machine.form_names,
        p.form_fields,
    );
    try w.writeAll(
        \\/* The structs. A `..._params` and a `..._view_model` are the params and
        \\ * the view model of that view, a `<view>_<list>_item` an item of that list,
        \\ * a `..._request`, a `..._subject` and a `..._result` the payload, the
        \\ * subject and the result of that operation's effect, a `..._data` the data
        \\ * of that error, a `notification_<kind>` the data of that notification, a
        \\ * `<form>_fields` the fields of an edit of that form, and a
        \\ * `<view>_<action>_payload` the payload of that action in that view;
        \\ * `global` stands for every view that has the global actions. An action
        \\ * without a payload type here takes none: pass NULL. */
        \\
    );
    for (p.types) |t| try h.named(t);

    var json_payloads = false;
    for (machine.views, p.payloads) |v, slots| for (v.actions, slots) |action, slot| {
        try h.jsonPayload(&json_payloads, v.name, machine.action_names[action.action], slot);
    };
    for (machine.global, p.global_payloads) |action, slot|
        try h.jsonPayload(&json_payloads, "global", machine.action_names[action.action], slot);
    if (json_payloads) try w.writeAll(" */\n\n");

    try h.fixed(fixed_functions);
    try w.print(
        \\
        \\#ifdef __cplusplus
        \\}}
        \\#endif
        \\
        \\#endif /* {s}_UIM_H */
        \\
    , .{upper});
    if (h.failed) return error.InvalidMachine;
}

const Header = struct {
    arena: Allocator,
    p: Plan,
    prefix: []const u8,
    upper: []const u8,
    w: *Writer,
    diags: *Diagnostics,
    /// What made each name the header declares.
    declared: std.array_hash_map.String([]const u8) = .empty,
    failed: bool = false,

    fn declare(h: *Header, name: []const u8, origin: []const u8) Allocator.Error!void {
        const entry = try h.declared.getOrPut(h.arena, name);
        if (entry.found_existing) {
            try h.diags.add("{s} and {s} both make the C name {s}", .{ entry.value_ptr.*, origin, name });
            h.failed = true;
        } else entry.value_ptr.* = origin;
    }

    /// Writes `text` with the prefix in place of `$p` and `$P`.
    fn fixed(h: *Header, text: []const u8) (Allocator.Error || Writer.Error)!void {
        const lower = try std.mem.replaceOwned(u8, h.arena, text, "$p", h.prefix);
        try h.w.writeAll(try std.mem.replaceOwned(u8, h.arena, lower, "$P", h.upper));
    }

    fn count(h: *Header, what: []const u8, lists: []const []const Slot) Writer.Error!void {
        var structs: usize = 0;
        var fallbacks: usize = 0;
        var without: usize = 0;
        for (lists) |list| for (list) |slot| switch (slot) {
            .@"struct" => structs += 1,
            .json => |why| if (why == null) {
                without += 1;
            } else {
                fallbacks += 1;
            },
            .none => without += 1,
        };
        try h.w.print(
            " * {s}: {d} as structs, {d} as JSON text because of their schema, {d} without a schema\n",
            .{ what, structs, fallbacks, without },
        );
    }

    /// A comment that lists `names`, each with what a `const void *` of its
    /// slot points to, or says `empty` if there are none.
    fn byName(
        h: *Header,
        comptime title: []const u8,
        empty: []const u8,
        names: []const []const u8,
        slots: []const Slot,
    ) Writer.Error!void {
        try h.w.print("/* " ++ title, .{h.prefix});
        if (names.len == 0) try h.w.print(" {s}", .{empty});
        for (names, slots) |name, slot| {
            try h.w.writeAll("\n *   ");
            try h.comment(name);
            try h.w.writeAll(": ");
            try h.pointee(slot);
        }
        try h.w.writeAll(" */\n\n");
    }

    /// What a `const void *` of `slot` points to.
    fn pointee(h: *Header, slot: Slot) Writer.Error!void {
        switch (slot) {
            .none => try h.w.writeAll("NULL"),
            .json => |why| if (why) |reason| {
                try h.w.writeAll("JSON text (");
                try h.comment(reason);
                try h.w.writeAll(")");
            } else try h.w.writeAll("JSON text"),
            .@"struct" => |s| try h.w.print("{s}_{s}", .{ h.prefix, s.name }),
        }
    }

    /// Writes `text` so that it can't end a comment.
    fn comment(h: *Header, text: []const u8) Writer.Error!void {
        for (text, 0..) |ch, i| {
            if (ch == '/' and i > 0 and text[i - 1] == '*') try h.w.writeByte(' ');
            try h.w.writeByte(if (ch == '\n') ' ' else ch);
        }
    }

    fn jsonPayload(h: *Header, any: *bool, view: []const u8, action: []const u8, slot: Slot) Writer.Error!void {
        if (slot != .json) return;
        try h.w.writeAll(if (any.*) " * " else "/* Payloads that are JSON text:\n * ");
        any.* = true;
        try h.comment(view);
        try h.w.writeAll(" \"");
        try h.comment(action);
        try h.w.writeAll("\" (");
        try h.comment(slot.json.?);
        try h.w.writeAll(")\n");
    }

    fn named(h: *Header, t: Named) (Allocator.Error || Writer.Error)!void {
        const w = h.w;
        const name = try join(h.arena, &.{ h.prefix, "_", t.name });
        try h.declare(name, t.origin);
        try w.writeAll("/* ");
        try h.comment(t.origin);
        try w.writeAll(" */\n");
        switch (t.body) {
            .alias => |target| try w.print("typedef {s}_{s} {s};\n\n", .{ h.prefix, target, name }),
            .@"enum" => |values| {
                try w.print("typedef uint32_t {s};\nenum {{\n", .{name});
                for (values, 0..) |value, i| {
                    const constant = try join(h.arena, &.{ h.upper, "_", t.name, "_", try ident(h.arena, value) });
                    try h.declare(constant, t.origin);
                    try w.print("    {s} = {d},\n", .{ constant, i });
                }
                try w.writeAll("};\n\n");
            },
            .@"struct" => |fields| {
                try w.print("typedef struct {s} {{\n", .{name});
                for (fields) |f| {
                    if (f.flagged) try w.print("    uint8_t has_{s};\n", .{f.ident});
                    switch (f.type) {
                        .array => |item| {
                            try w.writeAll("    const ");
                            try h.cType(item.*);
                            try w.print("{s}*{s};\n    size_t {s}_len;\n", .{
                                if (item.* == .string) "const " else "", f.ident, f.ident,
                            });
                        },
                        else => {
                            try w.writeAll("    ");
                            if (f.type == .string) try w.writeAll("const ");
                            try h.cType(f.type);
                            try w.print("{s};\n", .{f.ident});
                        },
                    }
                }
                try w.print("}} {s};\n\n", .{name});
            },
        }
    }

    /// The C type of `t`, up to where the name of a field follows.
    fn cType(h: *Header, t: Type) Writer.Error!void {
        switch (t) {
            .string => try h.w.writeAll("char *"),
            .boolean => try h.w.writeAll("uint8_t "),
            .integer => try h.w.writeAll("int64_t "),
            .number => try h.w.writeAll("double "),
            .@"enum", .object => |name| try h.w.print("{s}_{s} ", .{ h.prefix, name }),
            .array => unreachable, // an array is two fields
        }
    }
};
