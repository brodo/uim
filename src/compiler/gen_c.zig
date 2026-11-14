//! The C side of `uim-gen`: plans the C struct of every type of a machine,
//! and writes those structs as Zig `extern struct`s (the namespace `c` of the
//! generated file) and as a C header of the whole ABI (abi.zig).
//!
//! `uim.cabi` says how a type is held in C and copies between the two. A
//! struct of the types file becomes a C struct of the same name; a union
//! without data is a `uint32_t`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const m = @import("machine.zig");
const load = @import("load.zig");
const abi = @import("uim").abi;

pub const Diagnostics = load.Diagnostics;
pub const Error = error{ InvalidMachine, OutOfMemory };

/// What a `const void *` of the ABI points to.
pub const Slot = union(enum) {
    /// No type, or a struct without fields: nothing to pass, so NULL.
    none,
    /// The struct of this name.
    @"struct": []const u8,
    /// A `uint32_t`, the number of a case of the union of this name.
    @"enum": []const u8,
};

pub const Type = union(enum) {
    string,
    boolean,
    integer,
    number,
    /// The name of a union without data.
    @"enum": []const u8,
    /// The name of a struct.
    object: []const u8,
    /// A pointer and a count.
    array: *const Type,
    /// A pointer to entries of a key and a value of this type, and a count.
    map: *const Type,
};

/// How a field says that its value is absent.
pub const Presence = enum {
    /// It is always there.
    required,
    /// `?T`: a `has_` flag precedes it.
    flagged,
    /// `?T` where `T` holds the struct itself: a pointer that is null.
    pointer,
};

pub const Field = struct {
    /// The field of the type, in C and in Zig.
    name: []const u8,
    type: Type,
    presence: Presence,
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
    /// Every type of the machine, in its order.
    all: []const Named,
    /// The types a value of the ABI uses, each after the structs it holds
    /// by value: what the header declares.
    types: []const Named,
    /// The value types of the maps in `types`: each has an entry struct in the header.
    entries: []const Type,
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
};

/// Plans the C structs of `machine`. On `error.InvalidMachine` two fields of
/// a struct need the same C name; `diags` says which.
pub fn plan(arena: Allocator, machine: m.Machine, diags: *Diagnostics) Error!Plan {
    const all = try arena.alloc(Named, machine.types.len);
    var failed = false;
    for (machine.types, all, 0..) |def, *named, index| {
        named.* = .{
            .name = def.name,
            .doc = def.doc,
            .body = switch (def.body) {
                // A case is part of a constant's name, `<PREFIX>_<type>_<case>`, so any is one.
                .@"enum" => |cases| .{ .@"enum" = cases },
                .@"struct" => |fields| blk: {
                    const out = try arena.alloc(Field, fields.len);
                    var taken: std.array_hash_map.String([]const u8) = .empty;
                    for (fields, out) |f, *field| {
                        const optional = f.type == .optional;
                        const inner = if (optional) f.type.optional.* else f.type;
                        const presence: Presence = if (!optional)
                            .required
                        else if (holdsByValue(machine, inner, @intCast(index), 0))
                            .pointer
                        else
                            .flagged;
                        const t = try typeOf(arena, machine, inner);
                        field.* = .{ .name = f.name, .type = t, .presence = presence, .doc = f.doc };
                        const names: [3]?[]const u8 = .{
                            f.name,
                            if (presence == .flagged) try join(arena, &.{ "has_", f.name }) else null,
                            if (t == .array or t == .map) try join(arena, &.{ f.name, "_len" }) else null,
                        };
                        for (names) |maybe| if (maybe) |c_name| {
                            const entry = try taken.getOrPut(arena, c_name);
                            if (entry.found_existing) {
                                try diags.add("{s}: the fields {s} and {s} both need the C name {s}", .{
                                    def.name, entry.value_ptr.*, f.name, c_name,
                                });
                                failed = true;
                            } else entry.value_ptr.* = f.name;
                        };
                    }
                    break :blk .{ .@"struct" = out };
                },
            },
        };
    }
    if (failed) return error.InvalidMachine;

    var p: Planner = .{ .arena = arena, .machine = machine, .all = all };
    p.state = try arena.alloc(Planner.State, machine.types.len);
    @memset(p.state, .unused);

    const params = try arena.alloc(Slot, machine.views.len);
    const view_models = try arena.alloc(Slot, machine.views.len);
    const lists = try arena.alloc([]const Slot, machine.views.len);
    const payloads = try arena.alloc([]const Slot, machine.views.len);
    for (machine.views, params, view_models, lists, payloads) |v, *slot, *view_model, *items, *list| {
        slot.* = try p.slot(v.params);
        view_model.* = try p.slot(v.view_model);
        const item_slots = try arena.alloc(Slot, v.lists.len);
        for (v.lists, item_slots) |l, *item| item.* = try p.slot(l.item);
        items.* = item_slots;
        list.* = try p.actions(v.actions);
    }
    const global_payloads = try p.actions(machine.global);
    const requests = try arena.alloc(Slot, machine.operations.len);
    const results = try arena.alloc(Slot, machine.operations.len);
    const subjects = try arena.alloc(Slot, machine.operations.len);
    for (machine.operations, requests, results, subjects) |o, *request, *result, *subject| {
        request.* = try p.slot(o.request);
        result.* = try p.slot(o.result);
        subject.* = try p.slot(o.subject);
    }
    const error_data = try arena.alloc(Slot, machine.error_data.len);
    for (machine.error_data, error_data) |d, *slot| slot.* = try p.slot(d.schema);
    const notifications = try arena.alloc(Slot, machine.notifications.len);
    for (machine.notifications, notifications) |n, *slot| slot.* = try p.slot(n.schema);
    const form_fields = try arena.alloc(Slot, machine.form_names.len);
    for (machine.form_fields, form_fields) |fields, *slot| slot.* = try p.slot(fields);

    return .{
        .all = all,
        .types = try p.ordered(),
        .entries = p.entries.items,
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
    };
}

/// Can a value of `t` hold a value of the type `target` other than through a
/// list or a map? `depth` stops at a cycle that doesn't pass `target`. The
/// types file has no cycle without a `?T`, a list or a map in it.
pub fn holdsByValue(machine: m.Machine, t: m.Type, target: m.Index, depth: usize) bool {
    if (depth > machine.types.len) return false;
    return switch (t) {
        .bytes, .int, .float, .bool, .array, .dict => false,
        .optional => |inner| holdsByValue(machine, inner.*, target, depth),
        .named => |i| i == target or switch (machine.types[i].body) {
            .@"enum" => false,
            .@"struct" => |fields| for (fields) |f| {
                if (holdsByValue(machine, f.type, target, depth + 1)) break true;
            } else false,
        },
    };
}

/// The C type of a field's type, without its `?`.
fn typeOf(arena: Allocator, machine: m.Machine, t: m.Type) Allocator.Error!Type {
    return switch (t) {
        .bytes => .string,
        .bool => .boolean,
        .int => .integer,
        .float => .number,
        .named => |i| if (machine.types[i].body == .@"enum")
            .{ .@"enum" = machine.types[i].name }
        else
            .{ .object = machine.types[i].name },
        .optional => unreachable, // types.zig refuses a `?T` inside a type
        inline .array, .dict => |item, tag| {
            const boxed = try arena.create(Type);
            boxed.* = try typeOf(arena, machine, item.*);
            return if (tag == .array) .{ .array = boxed } else .{ .map = boxed };
        },
    };
}

/// The name of the entry struct of a map of `value`, without the prefix.
fn entryName(arena: Allocator, value: Type) Allocator.Error![]const u8 {
    return join(arena, &.{
        switch (value) {
            .string => "bytes",
            .boolean => "bool",
            .integer => "int",
            .number => "float",
            .@"enum", .object => |name| name,
            .array, .map => unreachable, // types.zig refuses them as the value of a map
        },
        "_entry",
    });
}

/// Finds the types the values of the ABI use.
const Planner = struct {
    arena: Allocator,
    machine: m.Machine,
    all: []const Named,
    /// By type of the types file.
    state: []State = &.{},
    entries: std.ArrayList(Type) = .empty,

    const State = enum { unused, used, declared };

    fn actions(p: *Planner, list: []const m.Action) Allocator.Error![]const Slot {
        const slots = try p.arena.alloc(Slot, list.len);
        for (list, slots) |action, *out| out.* = try p.slot(action.payload);
        return slots;
    }

    /// The slot of a value of `schema`.
    fn slot(p: *Planner, schema: ?m.Schema) Allocator.Error!Slot {
        const s = schema orelse return .none;
        const def = p.machine.types[s.type];
        if (def.body == .@"struct" and def.body.@"struct".len == 0) return .none;
        try p.use(s.type);
        return if (def.body == .@"enum") .{ .@"enum" = def.name } else .{ .@"struct" = def.name };
    }

    /// Marks the type at `index`, and every type it names, as used.
    fn use(p: *Planner, index: m.Index) Allocator.Error!void {
        if (p.state[index] != .unused) return;
        p.state[index] = .used;
        const fields = switch (p.all[index].body) {
            .@"enum" => return,
            .@"struct" => |fields| fields,
        };
        for (fields) |f| {
            if (f.type == .map) {
                const name = try entryName(p.arena, f.type.map.*);
                for (p.entries.items) |seen| {
                    if (std.mem.eql(u8, try entryName(p.arena, seen), name)) break;
                } else try p.entries.append(p.arena, f.type.map.*);
            }
            const inner = switch (f.type) {
                .array, .map => |item| item.*,
                else => f.type,
            };
            switch (inner) {
                .@"enum", .object => |name| try p.use(p.indexOf(name)),
                else => {},
            }
        }
    }

    fn indexOf(p: *Planner, name: []const u8) m.Index {
        for (p.machine.types, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return @intCast(i);
        unreachable; // a field names a type of the machine
    }

    /// The used types, each after the structs it holds by value.
    fn ordered(p: *Planner) Allocator.Error![]const Named {
        var out: std.ArrayList(Named) = .empty;
        for (0..p.all.len) |i| try p.declare(@intCast(i), &out);
        return out.items;
    }

    fn declare(p: *Planner, index: m.Index, out: *std.ArrayList(Named)) Allocator.Error!void {
        if (p.state[index] != .used) return;
        p.state[index] = .declared;
        if (p.all[index].body == .@"struct") for (p.all[index].body.@"struct") |f| {
            if (f.type == .object and f.presence != .pointer) try p.declare(p.indexOf(f.type.object), out);
        };
        try out.append(p.arena, p.all[index]);
    }
};

/// The `name` of each of `items`.
fn namesOf(arena: Allocator, items: anytype) Allocator.Error![]const []const u8 {
    const out = try arena.alloc([]const u8, items.len);
    for (out, items) |*name, item| name.* = item.name;
    return out;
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

/// `<view> "<list>"` for each list of each view, in the order of `Plan.lists`.
fn listNames(arena: Allocator, machine: m.Machine) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (machine.views) |v| for (v.lists) |l| {
        try names.append(arena, try arena.print("{s} \"{s}\"", .{ v.name, l.name }));
    };
    return names.items;
}

/// The lists of the machine by name, each once, in the order the views name
/// them: the order of the generated `List` enum, and so the ids of the lists.
/// A list name has one item type (check.zig).
pub fn listsOf(arena: Allocator, machine: m.Machine) Allocator.Error![]const m.List {
    var lists: std.ArrayList(m.List) = .empty;
    for (machine.views) |v| for (v.lists) |l| {
        for (lists.items) |seen| {
            if (std.mem.eql(u8, seen.name, l.name)) break;
        } else try lists.append(arena, l);
    };
    return lists.items;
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
/// `extern struct`s, one for each struct of the types file.
pub fn emitZig(p: Plan, w: *Writer) Writer.Error!void {
    try w.writeAll(
        \\/// The C structs of the machine's types: what a value crosses the C ABI
        \\/// as. `uim.cabi` says how a type is held in C.
        \\pub const c = struct {
        \\
    );
    for (p.all) |t| {
        const fields = switch (t.body) {
            .@"enum" => continue,
            .@"struct" => |fields| fields,
        };
        try docComment(t.doc, w);
        try w.print("pub const {f} = extern struct {{\n", .{std.zig.fmtId(t.name)});
        // C has no struct without fields.
        if (fields.len == 0) try w.writeAll("unused: u8 = 0,\n");
        for (fields) |f| {
            const flagged = f.presence == .flagged;
            try docComment(f.doc, w);
            if (flagged) try w.print("{f}: u8 = 0,\n", .{fmtPrefixed("has_", f.name)});
            if (f.presence == .pointer) {
                try w.print("{f}: ?*const {f} = null,\n", .{ std.zig.fmtId(f.name), held(f.type) });
                continue;
            }
            switch (f.type) {
                .array, .map => {
                    try w.print("{f}: ?[*]const {f}", .{ std.zig.fmtId(f.name), held(f.type) });
                    if (flagged) try w.writeAll(" = null");
                    try w.print(",\n{f}: usize", .{fmtSuffixed(f.name, "_len")});
                    if (flagged) try w.writeAll(" = 0");
                },
                else => {
                    try w.print("{f}: {f}", .{ std.zig.fmtId(f.name), held(f.type) });
                    if (flagged) try w.writeAll(switch (f.type) {
                        .string => " = null",
                        .object => " = undefined",
                        else => " = 0",
                    });
                },
            }
            try w.writeAll(",\n");
        }
        try w.writeAll("};\n");
    }
    try w.writeAll("};\n\n");
}

/// Writes `doc` as a `///` comment, one line each.
fn docComment(doc: []const []const u8, w: *Writer) Writer.Error!void {
    for (doc) |line| try w.print("/// {s}\n", .{line});
}

const Joined = struct { a: []const u8, b: []const u8 };

/// `prefix` and `name` as one Zig identifier.
fn fmtPrefixed(prefix: []const u8, name: []const u8) std.fmt.Alt(Joined, writeJoined) {
    return .{ .data = .{ .a = prefix, .b = name } };
}

/// `name` and `suffix` as one Zig identifier.
fn fmtSuffixed(name: []const u8, suffix: []const u8) std.fmt.Alt(Joined, writeJoined) {
    return .{ .data = .{ .a = name, .b = suffix } };
}

fn writeJoined(j: Joined, w: *Writer) Writer.Error!void {
    // The same test `std.zig.fmtId` makes, on the two parts as one name.
    const plain = std.zig.isValidId(j.a) and std.zig.isValidId(j.b) and j.a.len != 0;
    if (plain) return w.print("{s}{s}", .{ j.a, j.b });
    try w.writeAll("@\"");
    try std.zig.stringEscape(j.a, w);
    try std.zig.stringEscape(j.b, w);
    try w.writeByte('"');
}

/// How a value of `t` is held in a C struct, as a Zig type: the item of an
/// array, the entry of a map.
fn held(t: Type) std.fmt.Alt(Type, writeHeld) {
    return .{ .data = t };
}

fn writeHeld(t: Type, w: *Writer) Writer.Error!void {
    switch (t) {
        .string => try w.writeAll("?[*:0]const u8"),
        .boolean => try w.writeAll("u8"),
        .integer => try w.writeAll("i64"),
        .number => try w.writeAll("f64"),
        .@"enum" => try w.writeAll("u32"),
        // Qualified: a type may have the name of an enum of the generated file, such as `Operation`.
        .object => |name| try w.print("c.{f}", .{std.zig.fmtId(name)}),
        .array => |item| try writeHeld(item.*, w),
        .map => |value| try w.print("cabi.Entry({f})", .{held(value.*)}),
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
    \\    uint32_t op; /* a $P_OP_ constant */
    \\    uint8_t has_task; /* whether it belongs to a background task */
    \\    uint32_t task; /* a $P_TASK_ constant, if `has_task` */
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
    \\    uint32_t view_id; /* a $P_VIEW_ constant; it says what `params` and `view_model` point to */
    \\    $p_kind kind;
    \\    const void *params;
    \\    const uint32_t *stack; /* the $P_VIEW_ constants of the open views, the top one last */
    \\    size_t stack_len;
    \\    const $p_error_info *error; /* the error that led to this view, or NULL */
    \\    const void *view_model;
    \\    const uint32_t *actions; /* the $P_ACTION_ constants of the available actions */
    \\    size_t actions_len;
    \\    uint8_t has_busy; /* whether the machine waits for a blocking operation */
    \\    uint32_t busy; /* its $P_OP_ constant, if `has_busy` */
    \\    const $p_running *running;
    \\    size_t running_len;
    \\} $p_shown;
    \\
    \\/* A message was refused and nothing ran. `action` says which: the name of
    \\ * the action, or what the message was, such as `edit:<form>`. */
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
    \\    const void *data; /* not read for $P_ERROR_UNDECLARED */
    \\} $p_op_error;
    \\
    \\/* A window of a long list, from $p_slice. `items` points to `items_len`
    \\ * items of the list one after another, each of its item type. NULL if
    \\ * there are none. */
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
    \\typedef void (*$p_effect_fn)(void *ctx, uint64_t request_id, uint32_t op_id,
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
    \\/* `revision` and `view_id` are those of the $p_shown the user acted on, and
    \\ * `action` is a $P_ACTION_ constant. `view_id` and `action` say what
    \\ * `payload` points to; `view_id` is used for nothing else. */
    \\void $p_send($p_core *core, uint64_t revision, uint32_t view_id, uint32_t action,
    \\             const void *payload);
    \\/* `form` is a $P_FORM_ constant; it says what `fields` points to. */
    \\void $p_edit($p_core *core, uint64_t revision, uint32_t form, const void *fields);
    \\/* `op_id` is the one the effect callback was passed. */
    \\void $p_resolve($p_core *core, uint64_t request_id, uint32_t op_id, const $p_outcome *outcome);
    \\void $p_cancel($p_core *core, uint64_t request_id);
    \\/* `kind` is a $P_NOTIFICATION_ constant; it says what `data` points to. */
    \\void $p_notify($p_core *core, uint32_t kind, const void *data);
    \\
    \\/* Queries: answered by the core thread; not from inside a callback. */
    \\/* A window of a long list of the view shown at `revision`, to be freed with
    \\ * $p_free. `list` is a $P_LIST_ constant. NULL if the revision is stale, the
    \\ * view has no such list, or it is called from inside a callback. */
    \\$p_window *$p_slice($p_core *core, uint64_t revision, uint32_t list, uint32_t offset, uint32_t limit);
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
        \\ * an enum (a uint32_t), or nothing (NULL) where the machine names no type.
        \\ *
        \\ * In a struct, a field whose type is `?T` has a `has_x` in front of it;
        \\ * with `has_x` 0 the value is absent and `x` must not be read. A `?T`
        \\ * whose `T` holds the struct itself is a pointer instead, NULL when
        \\ * absent. A `{{:}}T` is an array of entries, each a key and a value.
        \\ *
        \\ * A function names a view, an operation, an action, a form, a
        \\ * notification kind, a list and a task by its id, a constant declared
        \\ * below, and so does an event. After the constants of each kind is a
        \\ * table of their names, for logging: `{s}_view_names[view_id]`.
        \\ *
        \\ * What the core is passed is checked: an id out of range, a string that
        \\ * is NULL or not UTF-8, an array that is NULL though its count is not 0
        \\ * and an enum out of range refuse the message with a {s}_rejected event,
        \\ * or fail the effect as `Internal`.
        \\
    , .{ source_name, prefix, prefix, prefix, prefix });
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
    try w.writeAll("};\n");
    try h.tableOf("view", machine.views);
    try w.writeAll(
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
    try w.writeAll("};\n");
    try h.tableOf("op", machine.operations);
    try w.print(
        \\/* The errors: `error_id` of {0s}_op_error, and what its `data` points to.
        \\ * {1s}_ERROR_UNDECLARED is for a name the machine declares no data for. */
        \\enum {{
        \\    {1s}_ERROR_UNDECLARED = 0, /* data: NULL */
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

    const no_slots: []const Slot = &.{};
    try h.ids("The actions: `action` of {s}_send, and the `actions` of {s}_shown.", "the machine has no actions", .{
        .infix = "_ACTION_",
        .names = machine.action_names,
        .slots = no_slots,
    });
    try h.ids("The forms: `form` of {s}_edit, and what its `fields` point to.", "the machine has no forms", .{
        .infix = "_FORM_",
        .names = machine.form_names,
        .slots = p.form_fields,
        .what = "fields",
    });
    const kinds = try arena.alloc([]const u8, machine.notifications.len);
    for (kinds, machine.notifications) |*kind, n| kind.* = n.kind;
    try h.ids(
        "The notification kinds: `kind` of {s}_notify, and what its `data` points to.",
        "the machine declares no notifications",
        .{ .infix = "_NOTIFICATION_", .names = kinds, .slots = p.notifications, .what = "data" },
    );
    const lists = try listsOf(arena, machine);
    const list_names = try arena.alloc([]const u8, lists.len);
    for (list_names, lists) |*name, l| name.* = l.name;
    try h.ids("The lists: `list` of {s}_slice.", "the views have no lists", .{
        .infix = "_LIST_",
        .names = list_names,
        .slots = no_slots,
    });
    try h.ids("The tasks: `task` of {s}_running.", "the machine has no tasks", .{
        .infix = "_TASK_",
        .names = try namesOf(arena, machine.tasks),
        .slots = no_slots,
    });
    try h.byName(
        "The lists of {s}_slice, by view, and what their items are:",
        "the views have no lists",
        try listNames(arena, machine),
        try flatten(arena, p.lists),
    );
    try h.byName(
        "The payloads of {s}_send, by view and action, and what they point to:",
        "no action takes a payload",
        try payloadNames(arena, machine),
        try payloadSlots(arena, machine, p),
    );
    try w.writeAll("/* The types, named as those of the machine's types file. */\n\n");
    for (p.types) |t| if (t.body == .@"struct") {
        const name = try join(arena, &.{ prefix, "_", t.name });
        try h.declare(name, try join(arena, &.{ "the type ", t.name }));
        try w.print("typedef struct {0s} {0s};\n", .{name});
    };
    for (p.entries) |value| {
        const name = try join(arena, &.{ prefix, "_", try entryName(arena, value) });
        try h.declare(name, "the entries of a map");
        try w.print("typedef struct {0s} {0s};\n", .{name});
    }
    if (p.types.len != 0) try w.writeAll("\n");
    for (p.types) |t| if (t.body == .@"enum") try h.named(t);
    for (p.types) |t| if (t.body == .@"struct") try h.named(t);
    for (p.entries) |value| {
        try w.print("/* An entry of a map. */\nstruct {s}_{s} {{\n    const char *key;\n    ", .{
            prefix, try entryName(arena, value),
        });
        if (value == .string) try w.writeAll("const ");
        try h.cType(value);
        try w.writeAll("value;\n};\n\n");
    }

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

    /// The ids of `names`, each its index: an enum of constants called
    /// `<PREFIX><infix><name>`, each with what a `const void *` of its slot
    /// points to if `slots` has one. A comment that says `empty` if there
    /// are none, since C has no enum without constants.
    fn ids(
        h: *Header,
        comptime title: []const u8,
        empty: []const u8,
        of: struct { infix: []const u8, names: []const []const u8, slots: []const Slot, what: []const u8 = "" },
    ) (Allocator.Error || Writer.Error)!void {
        const args = if (comptime std.mem.count(u8, title, "{s}") == 2) .{ h.prefix, h.prefix } else .{h.prefix};
        try h.w.print("/* " ++ title, args);
        if (of.names.len == 0) return h.w.print(" None: {s}. */\n\n", .{empty});
        try h.w.writeAll(" */\nenum {\n");
        for (of.names, 0..) |item, i| {
            const name = try join(h.arena, &.{ h.upper, of.infix, try ident(h.arena, item) });
            try h.declare(name, item);
            try h.w.print("    {s} = {d},", .{ name, i });
            if (of.slots.len != 0) {
                try h.w.print(" /* {s}: ", .{of.what});
                try h.pointee(of.slots[i]);
                try h.w.writeAll(" */");
            }
            try h.w.writeAll("\n");
        }
        try h.w.writeAll("};\n");
        // `_ACTION_` names the table `<prefix>_action_names`.
        const kind = try std.ascii.allocLowerString(h.arena, of.infix[1 .. of.infix.len - 1]);
        try h.nameTable(kind, of.names);
    }

    /// The table of the names of `items`, which have a `name`, by their id.
    fn tableOf(h: *Header, kind: []const u8, items: anytype) (Allocator.Error || Writer.Error)!void {
        try h.nameTable(kind, try namesOf(h.arena, items));
    }

    /// `<prefix>_<kind>_names`: the name of each id of a kind, for logging.
    /// Nothing if there are none, since C has no array without items.
    fn nameTable(h: *Header, kind: []const u8, items: []const []const u8) (Allocator.Error || Writer.Error)!void {
        if (items.len == 0) return h.w.writeAll("\n");
        const table = try join(h.arena, &.{ h.prefix, "_", kind, "_names" });
        try h.declare(table, "the ABI");
        try h.w.print("static const char *const {s}[] = {{\n", .{table});
        for (items) |item| try h.w.print("    {f},\n", .{quoted(item)});
        try h.w.writeAll("};\n\n");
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
            .@"struct" => |name| try h.w.print("{s}_{s}", .{ h.prefix, name }),
            .@"enum" => |name| try h.w.print("{s}_{s}, an enum", .{ h.prefix, name }),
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
        try h.docComment(t.doc, "");
        switch (t.body) {
            .@"enum" => |values| {
                try h.declare(name, origin);
                try w.print("typedef uint32_t {s};\nenum {{\n", .{name});
                for (values, 0..) |value, i| {
                    const constant = try join(h.arena, &.{ h.upper, "_", t.name, "_", try ident(h.arena, value) });
                    try h.declare(constant, origin);
                    try w.print("    {s} = {d},\n", .{ constant, i });
                }
                try w.writeAll("};\n\n");
            },
            // Declared before, so that a struct can point to one that comes later.
            .@"struct" => |fields| {
                try w.print("struct {s} {{\n", .{name});
                if (fields.len == 0) try w.writeAll("    uint8_t unused; /* C has no struct without fields */\n");
                for (fields) |f| {
                    if (!isFieldName(f.name)) {
                        try h.diags.add("{s}.{s}: the field has no C name", .{ t.name, f.name });
                        h.failed = true;
                    }
                    try h.docComment(f.doc, "    ");
                    if (f.presence == .flagged) try w.print("    uint8_t has_{s};\n", .{f.name});
                    switch (f.type) {
                        .array => |item| {
                            try w.writeAll("    const ");
                            try h.cType(item.*);
                            try w.print("{s}*{s};\n    size_t {s}_len;\n", .{
                                if (item.* == .string) "const " else "", f.name, f.name,
                            });
                        },
                        .map => |value| try w.print("    const {s}_{s} *{s};\n    size_t {s}_len;\n", .{
                            h.prefix, try entryName(h.arena, value.*), f.name, f.name,
                        }),
                        else => if (f.presence == .pointer) {
                            try w.writeAll("    const ");
                            try h.cType(f.type);
                            try w.print("*{s}; /* NULL if absent */\n", .{f.name});
                        } else {
                            try w.writeAll("    ");
                            if (f.type == .string) try w.writeAll("const ");
                            try h.cType(f.type);
                            try w.print("{s};\n", .{f.name});
                        },
                    }
                }
                try w.writeAll("};\n\n");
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
            .array, .map => unreachable, // each is two fields
        }
    }
};
