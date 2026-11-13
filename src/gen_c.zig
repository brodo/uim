//! The C side of `uim-gen`: plans which types of a machine become C structs
//! (cstruct.zig says how), and writes those structs as Zig `extern struct`s
//! with their layouts, and as a C header of the whole ABI (abi.zig).
//!
//! A struct of the types file becomes a C struct of the same name if it holds
//! nothing but `bytes`, `int`, `float`, `bool`, unions without data (a C
//! enum), structs that do the same, arrays of those, and `?` of any of these.
//! Anything else, `any`, `{:}T`, an array of arrays or of `?T`, or a struct
//! that holds itself, and the whole value crosses as JSON text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const m = @import("machine.zig");
const load = @import("load.zig");
const abi = @import("abi.zig");

pub const Diagnostics = load.Diagnostics;
pub const Error = error{ InvalidMachine, OutOfMemory };

pub const Slot = union(enum) {
    /// No type, and nothing to pass.
    none,
    /// JSON text, and why: null if there is no type.
    json: ?[]const u8,
    /// The name of the struct in `Plan.types`.
    @"struct": []const u8,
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
    /// The field of the type, and the property in JSON.
    name: []const u8,
    /// Its name in C and Zig.
    ident: []const u8,
    type: Type,
    /// Whether a `has_` flag precedes it: it is `?T`, so it may be null or
    /// left out.
    flagged: bool,
    /// Its doc comment, line by line.
    doc: []const []const u8,
};

/// A type with a name, the type's own. Names are C identifiers without the prefix.
pub const Named = struct {
    name: []const u8,
    /// Its doc comment, line by line.
    doc: []const []const u8,
    body: union(enum) {
        @"struct": []const Field,
        /// The cases, in the order of the union.
        @"enum": []const []const u8,
    },
};

pub const Plan = struct {
    /// Every type a slot uses, after the types it holds.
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
    /// One line for each value that crosses as JSON text, and why.
    fallbacks: []const []const u8,

    fn find(p: Plan, name: []const u8) Named {
        for (p.types) |t| if (std.mem.eql(u8, t.name, name)) return t;
        unreachable; // a type is planned before it is named
    }
};

/// Plans the C structs of `machine`. The types of the types file are unique,
/// so nothing can fail but memory.
pub fn plan(arena: Allocator, machine: m.Machine) Allocator.Error!Plan {
    var p: Planner = .{ .arena = arena, .machine = machine };
    p.status = try arena.alloc(Status, machine.types.len);
    @memset(p.status, .unknown);

    const params = try arena.alloc(Slot, machine.views.len);
    const view_models = try arena.alloc(Slot, machine.views.len);
    const lists = try arena.alloc([]const Slot, machine.views.len);
    const payloads = try arena.alloc([]const Slot, machine.views.len);
    for (machine.views, params, view_models, lists, payloads) |v, *slot, *view_model, *items, *list| {
        slot.* = try p.slot(v.params, try join(arena, &.{ v.name, " params" }), .none);
        view_model.* = try p.slot(v.view_model, try join(arena, &.{ v.name, " view model" }), .none);
        const item_slots = try arena.alloc(Slot, v.lists.len);
        for (v.lists, item_slots) |l, *item| {
            const origin = try arena.print("{s} \"{s}\" item", .{ v.name, l.name });
            item.* = try p.slot(l.item, origin, .{ .json = null });
        }
        items.* = item_slots;
        list.* = try p.actions(v.actions, v.name);
    }
    const global_payloads = try p.actions(machine.global, "global");
    const requests = try arena.alloc(Slot, machine.operations.len);
    const results = try arena.alloc(Slot, machine.operations.len);
    const subjects = try arena.alloc(Slot, machine.operations.len);
    for (machine.operations, requests, results, subjects) |o, *request, *result, *subject| {
        const without: Slot = .{ .json = null };
        request.* = try p.slot(o.request, try join(arena, &.{ o.name, " request" }), without);
        result.* = try p.slot(o.result, try join(arena, &.{ o.name, " result" }), without);
        // Without a type the subject is null.
        subject.* = try p.slot(o.subject, try join(arena, &.{ o.name, " subject" }), .none);
    }
    const error_data = try arena.alloc(Slot, machine.error_data.len);
    for (machine.error_data, error_data) |d, *slot|
        slot.* = try p.slot(d.schema, try join(arena, &.{ d.name, " data" }), .{ .json = null });
    const notifications = try arena.alloc(Slot, machine.notifications.len);
    for (machine.notifications, notifications) |n, *slot|
        slot.* = try p.slot(n.schema, try arena.print("notification \"{s}\" data", .{n.kind}), .{ .json = null });
    const form_fields = try arena.alloc(Slot, machine.form_names.len);
    for (machine.form_names, machine.form_fields, form_fields) |form, fields, *slot|
        slot.* = try p.slot(fields, try join(arena, &.{ "form ", form, " fields" }), .none);

    return .{
        .types = try p.used(&.{
            params,                       view_models,     try flatten(arena, lists),
            try flatten(arena, payloads), global_payloads, requests,
            results,                      subjects,        error_data,
            notifications,                form_fields,
        }),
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

/// What became of a type of the types file.
const Status = union(enum) {
    unknown,
    /// Being planned: meeting it again is a cycle.
    open,
    planned,
    /// Why it has no C type.
    unsupported: []const u8,
};

const Planner = struct {
    arena: Allocator,
    machine: m.Machine,
    /// By type of the types file.
    status: []Status = &.{},
    types: std.ArrayList(Named) = .empty,
    fallbacks: std.ArrayList([]const u8) = .empty,
    /// Why the type at hand has no C type, after `error.Unsupported`.
    reason: []const u8 = "",

    const Unsupported = error{ Unsupported, OutOfMemory };

    fn actions(p: *Planner, list: []const m.Action, view: []const u8) Allocator.Error![]const Slot {
        const a = p.arena;
        const slots = try a.alloc(Slot, list.len);
        for (list, slots) |action, *out| {
            const origin = try a.print("{s} \"{s}\" payload", .{ view, p.machine.action_names[action.action] });
            out.* = try p.slot(action.payload, origin, .none);
        }
        return slots;
    }

    /// The slot of a value of `schema`; `without` is the slot without one.
    /// `origin` says what the value is, for the line that says why it crosses
    /// as JSON text.
    fn slot(p: *Planner, schema: ?m.Schema, origin: []const u8, without: Slot) Allocator.Error!Slot {
        const s = schema orelse return without;
        const def = p.machine.types[s.type];
        const why: ?[]const u8 = if (def.body == .@"enum")
            try p.arena.print("{s} is a union, not a struct", .{def.name})
        else
            try p.named(s.type);
        if (why) |reason| {
            const line = try p.arena.print("{s}: {s}", .{ origin, reason });
            try p.fallbacks.append(p.arena, line);
            return .{ .json = line };
        }
        return .{ .@"struct" = def.name };
    }

    /// Plans the type at `index` and what it holds; returns why it has no C type, or null.
    fn named(p: *Planner, index: m.Index) Allocator.Error!?[]const u8 {
        switch (p.status[index]) {
            .planned => return null,
            .unsupported => |why| return why,
            .open => return try p.arena.print("{s} holds itself, which has no C type", .{p.machine.types[index].name}),
            .unknown => {},
        }
        p.status[index] = .open;
        const def = p.machine.types[index];
        const body: @FieldType(Named, "body") = switch (def.body) {
            // A case is part of a constant's name, `<PREFIX>_<type>_<case>`, so any is one.
            .@"enum" => |cases| .{ .@"enum" = cases },
            .@"struct" => |fields| blk: {
                const out = try p.arena.alloc(Field, fields.len);
                var taken: std.array_hash_map.String([]const u8) = .empty;
                for (fields, out) |f, *field| {
                    const at = try join(p.arena, &.{ def.name, ".", f.name });
                    const flagged = f.type == .optional;
                    const t = p.typeOf(if (flagged) f.type.optional.* else f.type, at) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.Unsupported => return p.unsupported(index, p.reason),
                    };
                    const field_ident = try ident(p.arena, f.name);
                    if (!isFieldName(field_ident))
                        return p.unsupported(index, try p.arena.print("{s}: the field has no C name", .{at}));
                    field.* = .{ .name = f.name, .ident = field_ident, .type = t, .flagged = flagged, .doc = f.doc };
                    const names: [3]?[]const u8 = .{
                        field_ident,
                        if (flagged) try join(p.arena, &.{ "has_", field_ident }) else null,
                        if (t == .array) try join(p.arena, &.{ field_ident, "_len" }) else null,
                    };
                    for (names) |maybe| if (maybe) |c_name| {
                        const entry = try taken.getOrPut(p.arena, c_name);
                        if (entry.found_existing) return p.unsupported(index, try p.arena.print(
                            "{s}: the fields {s} and {s} both need the C name {s}",
                            .{ def.name, entry.value_ptr.*, f.name, c_name },
                        ));
                        entry.value_ptr.* = f.name;
                    };
                }
                break :blk .{ .@"struct" = out };
            },
        };
        p.status[index] = .planned;
        try p.types.append(p.arena, .{ .name = def.name, .doc = def.doc, .body = body });
        return null;
    }

    /// The planned types that a struct slot uses, directly or through
    /// another type, in the order they were planned. A type planned for one
    /// that turned out to have no C type is left out.
    fn used(p: *Planner, slots: []const []const Slot) Allocator.Error![]const Named {
        var names: std.array_hash_map.String(void) = .empty;
        var pending: std.ArrayList([]const u8) = .empty;
        for (slots) |list| for (list) |s| if (s == .@"struct") try pending.append(p.arena, s.@"struct");
        while (pending.pop()) |name| {
            if ((try names.getOrPut(p.arena, name)).found_existing) continue;
            const t = for (p.types.items) |t| {
                if (std.mem.eql(u8, t.name, name)) break t;
            } else unreachable; // a slot names a planned type
            if (t.body == .@"struct") for (t.body.@"struct") |f| {
                var ft = f.type;
                while (ft == .array) ft = ft.array.*;
                switch (ft) {
                    .@"enum", .object => |n| try pending.append(p.arena, n),
                    else => {},
                }
            };
        }
        var out: std.ArrayList(Named) = .empty;
        for (p.types.items) |t| if (names.contains(t.name)) try out.append(p.arena, t);
        return out.items;
    }

    fn unsupported(p: *Planner, index: m.Index, why: []const u8) []const u8 {
        p.status[index] = .{ .unsupported = why };
        return why;
    }

    fn fail(p: *Planner, comptime fmt: []const u8, args: anytype) Unsupported {
        p.reason = p.arena.print(fmt, args) catch return error.OutOfMemory;
        return error.Unsupported;
    }

    /// The C type of a field's type, without its `?`.
    fn typeOf(p: *Planner, t: m.Type, at: []const u8) Unsupported!Type {
        return switch (t) {
            .bytes => .string,
            .bool => .boolean,
            .int => .integer,
            .float => .number,
            .any => p.fail("{s}: any has no C type", .{at}),
            .dict => p.fail("{s}: {{:}} has no C type", .{at}),
            .optional => p.fail("{s}: ?? has no C type", .{at}),
            .named => |i| {
                if (try p.named(i)) |why| return p.fail("{s}", .{why});
                const name = p.machine.types[i].name;
                return if (p.machine.types[i].body == .@"enum") .{ .@"enum" = name } else .{ .object = name };
            },
            .array => |item| {
                if (item.* == .optional) return p.fail("{s}: an array of items that may be null has no C type", .{at});
                if (item.* == .array) return p.fail("{s}: an array of arrays has no C type", .{at});
                const boxed = try p.arena.create(Type);
                boxed.* = try p.typeOf(item.*, try join(p.arena, &.{ at, "[]" }));
                return .{ .array = boxed };
            },
        };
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

/// `<view> "<action>"` for each action of each view, then `global "<action>"`
/// for each global one, in the order of `payloadSlots`.
fn payloadNames(arena: Allocator, machine: m.Machine) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (machine.views) |v| for (v.actions) |a| if (a.payload != null) {
        try names.append(arena, try arena.print("{s} \"{s}\"", .{ v.name, machine.action_names[a.action] }));
    };
    for (machine.global) |a| if (a.payload != null) {
        try names.append(arena, try arena.print("global \"{s}\"", .{machine.action_names[a.action]}));
    };
    return names.items;
}

fn payloadSlots(arena: Allocator, machine: m.Machine, p: Plan) Allocator.Error![]const Slot {
    var slots: std.ArrayList(Slot) = .empty;
    for (machine.views, p.payloads) |v, list| for (v.actions, list) |a, slot| if (a.payload != null) {
        try slots.append(arena, slot);
    };
    for (machine.global, p.global_payloads) |a, slot| if (a.payload != null) try slots.append(arena, slot);
    return slots.items;
}

fn flatten(arena: Allocator, lists: []const []const Slot) Allocator.Error![]const Slot {
    var out: std.ArrayList(Slot) = .empty;
    for (lists) |list| try out.appendSlice(arena, list);
    return out.items;
}

// ---- Zig ----

/// Writes the structs of `p` as Zig source, unformatted: the namespace `c` of
/// `extern struct`s and enums, and `layouts`, which describes each struct.
pub fn emitZig(p: Plan, w: *Writer) Writer.Error!void {
    try w.writeAll(
        \\/// The C structs of the machine's types: what the params of a view, the
        \\/// payload of an action, the payload and result of an effect and the data
        \\/// of an error cross the C ABI as. `uim.cstruct` says how a type becomes a struct.
        \\pub const c = struct {
        \\
    );
    for (p.types) |t| {
        try docComment(t.doc, w);
        switch (t.body) {
            .@"enum" => |names| {
                try w.print("pub const {s} = enum(u32) {{\n", .{t.name});
                for (names) |name| try w.print("{f},\n", .{std.zig.fmtId(name)});
                try w.writeAll("};\n");
            },
            .@"struct" => |fields| {
                try w.print("pub const {s} = extern struct {{\n", .{t.name});
                for (fields) |f| {
                    const id = std.zig.fmtId(f.ident);
                    try docComment(f.doc, w);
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
            if (f.flagged) try w.writeAll(", .required = false");
            try w.writeAll(" },\n");
        }
        try w.writeAll("},\n};\n");
    }
    try w.writeAll("};\n\n");
}

/// Writes `doc` as a `///` comment, one line each.
fn docComment(doc: []const []const u8, w: *Writer) Writer.Error!void {
    for (doc) |line| try w.print("/// {s}\n", .{line});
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
        // Qualified: a type may have the name of an enum of the generated file, such as `Operation`.
        .@"enum", .object => |name| try w.print("c.{s}", .{name}),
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
        \\ * The values with a type in the machine are `const void *`: the params
        \\ * and the view model of a view, the items of its lists, the payload of an
        \\ * action, the payload, the subject and the result of an effect, the data
        \\ * of an error and of a notification, and the fields of a form. What one
        \\ * points to is fixed per view, list, action, operation, error name,
        \\ * notification kind and form, and written next to each below: a struct,
        \\ * JSON text (a `const char *`), or nothing (NULL). In a struct, a field
        \\ * whose type is `?T` has a `has_x` in front of it; with `has_x` 0 the
        \\ * value is absent and `x` must not be read. Without a type a view has no
        \\ * params and an empty view model, an action no payload, an effect no
        \\ * subject and a form no fields; the payload and the result of an effect
        \\ * and the data of an error are JSON text.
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
    try h.byName(
        "The payloads of {s}_send, by view and action, and what they point to:",
        "no action takes a payload",
        try payloadNames(arena, machine),
        try payloadSlots(arena, machine, p),
    );
    try w.writeAll("/* The structs, named as the types of the machine's types file. */\n\n");
    for (p.types) |t| try h.named(t);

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
            " * {s}: {d} as structs, {d} as JSON text because of their type, {d} without a type\n",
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
            .@"struct" => |name| try h.w.print("{s}_{s}", .{ h.prefix, name }),
        }
    }

    /// Writes `text` so that it can't end a comment.
    fn comment(h: *Header, text: []const u8) Writer.Error!void {
        for (text, 0..) |ch, i| {
            if (ch == '/' and i > 0 and text[i - 1] == '*') try h.w.writeByte(' ');
            try h.w.writeByte(if (ch == '\n') ' ' else ch);
        }
    }

    /// Writes `doc` as a C comment, indented by `indent`.
    fn docComment(h: *Header, doc: []const []const u8, indent: []const u8) Writer.Error!void {
        for (doc, 0..) |line, i| {
            try h.w.print("{s}{s}", .{ indent, if (i == 0) "/* " else " * " });
            try h.comment(line);
            try h.w.writeAll(if (i + 1 == doc.len) " */\n" else "\n");
        }
    }

    fn named(h: *Header, t: Named) (Allocator.Error || Writer.Error)!void {
        const w = h.w;
        const name = try join(h.arena, &.{ h.prefix, "_", t.name });
        const origin = try join(h.arena, &.{ "the type ", t.name });
        try h.declare(name, origin);
        try h.docComment(t.doc, "");
        switch (t.body) {
            .@"enum" => |values| {
                try w.print("typedef uint32_t {s};\nenum {{\n", .{name});
                for (values, 0..) |value, i| {
                    const constant = try join(h.arena, &.{ h.upper, "_", t.name, "_", try ident(h.arena, value) });
                    try h.declare(constant, origin);
                    try w.print("    {s} = {d},\n", .{ constant, i });
                }
                try w.writeAll("};\n\n");
            },
            .@"struct" => |fields| {
                try w.print("typedef struct {s} {{\n", .{name});
                for (fields) |f| {
                    try h.docComment(f.doc, "    ");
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
