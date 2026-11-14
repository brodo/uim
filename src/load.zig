//! Reads a machine file (uim/docs/ui-machine-format.md) and its types file
//! into a `machine.Machine`.
//!
//! Loading checks everything the format asks of a machine (section 9). This
//! file checks what a well-formed table needs: the structure of the file,
//! name patterns, unique names, targets, conditions, forms, `then` only after
//! an operation, `validForm` only with a form, `requires.otherwise`, task
//! operations, the types the machine names and the names the runtime reserves
//! in the live state. types.zig reads the types file, and `check.zig` checks
//! what needs the whole machine.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const ziggy = @import("ziggy");
const m = @import("machine.zig");
const check = @import("check.zig");
const types = @import("types.zig");

pub const format_name = "ui-machine/1";

/// Problems found in a machine file, each as "location: message".
pub const Diagnostics = struct {
    gpa: Allocator,
    messages: std.ArrayList([]u8) = .empty,

    pub fn init(gpa: Allocator) Diagnostics {
        return .{ .gpa = gpa };
    }

    pub fn deinit(d: *Diagnostics) void {
        for (d.messages.items) |msg| d.gpa.free(msg);
        d.messages.deinit(d.gpa);
        d.* = undefined;
    }

    pub fn add(d: *Diagnostics, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        const message = try d.gpa.print(fmt, args);
        errdefer d.gpa.free(message);
        try d.messages.append(d.gpa, message);
    }
};

pub const Error = error{ InvalidMachine, OutOfMemory };

/// Loads the machine in `text`, which is Ziggy, with the types in
/// `types_text`, a Ziggy schema. Everything it returns is allocated in
/// `arena`. On `error.InvalidMachine` the problems are in `diags`; those of
/// the types file name it as `source_name` followed by `-schema`.
pub fn load(
    arena: Allocator,
    text: []const u8,
    types_text: []const u8,
    source_name: []const u8,
    diags: *Diagnostics,
) Error!m.Machine {
    return (try loadForm(arena, text, types_text, source_name, diags)).machine;
}

pub const Loaded = struct {
    machine: m.Machine,
    /// The machine's JSON form (format section 1.2): the machine file with a
    /// `$ref` where it names a type, and the JSON Schema of every type under
    /// `$defs`, last.
    form: Value,
};

/// `load`, which also returns the machine's JSON form.
pub fn loadForm(
    arena: Allocator,
    text: []const u8,
    types_text: []const u8,
    source_name: []const u8,
    diags: *Diagnostics,
) Error!Loaded {
    const before = diags.messages.items.len;
    const root = try parse(arena, text, source_name, diags);
    const type_defs = types.parse(arena, types_text, try typesName(arena, source_name), diags) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidMachine => &.{},
    };
    if (diags.messages.items.len != before) return error.InvalidMachine;
    const form = try jsonForm(arena, root, type_defs, source_name, diags);
    var l: Loader = .{ .arena = arena, .diags = diags, .source_name = source_name, .types = type_defs };
    const result = try l.run(form);
    if (form == .object) try check.run(arena, form, result, source_name, diags, before);
    if (diags.messages.items.len != before) return error.InvalidMachine;
    return .{ .machine = result, .form = form };
}

/// The name of the types file of the machine file `source_name`: the same
/// with `-schema` after it, such as `ui.ziggy-schema` for `ui.ziggy`.
pub fn typesName(arena: Allocator, source_name: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(arena, u8, &.{ source_name, "-schema" });
}

/// Where a machine file names a type, and what kind of type it must be.
const TypeSlot = struct { key: []const u8, struct_only: bool };
const view_slots = [_]TypeSlot{
    .{ .key = "params", .struct_only = true },
    .{ .key = "viewModel", .struct_only = true },
};
const operation_slots = [_]TypeSlot{
    .{ .key = "params", .struct_only = true },  .{ .key = "request", .struct_only = false },
    .{ .key = "result", .struct_only = false }, .{ .key = "subject", .struct_only = false },
};

/// The JSON form of the machine `root`: each type it names becomes a `$ref`,
/// and the types become `$defs`. A name that is no type, or a union where the
/// machine needs a struct, is reported and becomes null.
fn jsonForm(
    arena: Allocator,
    root: Value,
    type_defs: []const m.TypeDef,
    source_name: []const u8,
    diags: *Diagnostics,
) Error!Value {
    if (root != .object) return root;
    var f: FormMaker = .{ .arena = arena, .types = type_defs, .source_name = source_name, .diags = diags };
    var top = try root.object.clone(arena);
    try f.slot(&top, "state", "$", true);
    inline for (.{ "errorData", "notifications", "forms" }) |key| {
        try f.each(&top, key, "$", key[0] == 'f');
    }
    try f.actions(&top, "global", "$");
    if (try f.objects(&top, "views")) |views| for (views.keys(), views.values()) |name, *v| {
        const at = try arena.print("$.views.{s}", .{name});
        if (v.* != .object) continue;
        for (view_slots) |s| try f.slot(&v.object, s.key, at, s.struct_only);
        try f.each(&v.object, "lists", at, false);
        try f.actions(&v.object, "actions", at);
    };
    if (try f.objects(&top, "operations")) |ops| for (ops.keys(), ops.values()) |name, *v| {
        if (v.* != .object) continue;
        const at = try arena.print("$.operations.{s}", .{name});
        for (operation_slots) |s| try f.slot(&v.object, s.key, at, s.struct_only);
    };
    try top.put(arena, "$defs", try types.defs(arena, type_defs));
    return .{ .object = top };
}

const FormMaker = struct {
    arena: Allocator,
    types: []const m.TypeDef,
    source_name: []const u8,
    diags: *Diagnostics,

    fn fail(f: *FormMaker, comptime fmt: []const u8, args: anytype, at: []const u8) Allocator.Error!void {
        const message = try f.arena.print(fmt, args);
        try f.diags.add("{s}: {s}: {s}", .{ f.source_name, at, message });
    }

    /// A copy of the object under `key`, put in place of it, or null if there is none.
    fn objects(f: *FormMaker, obj: *ObjectMap, key: []const u8) Allocator.Error!?*ObjectMap {
        const v = obj.getPtr(key) orelse return null;
        if (v.* != .object) return null; // the loader reports it
        v.* = .{ .object = try v.object.clone(f.arena) };
        for (v.object.values()) |*child| if (child.* == .object) {
            child.* = .{ .object = try child.object.clone(f.arena) };
        };
        return &v.object;
    }

    /// Every value of the dictionary under `key` names a type.
    fn each(f: *FormMaker, obj: *ObjectMap, key: []const u8, at: []const u8, struct_only: bool) Allocator.Error!void {
        const v = obj.getPtr(key) orelse return;
        if (v.* != .object) return;
        v.* = .{ .object = try v.object.clone(f.arena) };
        const where = try f.arena.print("{s}.{s}", .{ at, key });
        for (v.object.keys(), v.object.values()) |name, *child|
            child.* = try f.named(child.*, try f.arena.print("{s}.{s}", .{ where, name }), struct_only);
    }

    /// The payload of every action in the dictionary under `key` names a struct.
    fn actions(f: *FormMaker, obj: *ObjectMap, key: []const u8, at: []const u8) Allocator.Error!void {
        const list = try f.objects(obj, key) orelse return;
        for (list.keys(), list.values()) |name, *a| if (a.* == .object)
            try f.slot(&a.object, "payload", try f.arena.print("{s}.{s}.{s}", .{ at, key, name }), true);
    }

    fn slot(f: *FormMaker, obj: *ObjectMap, key: []const u8, at: []const u8, struct_only: bool) Allocator.Error!void {
        const v = obj.getPtr(key) orelse return;
        v.* = try f.named(v.*, try f.arena.print("{s}.{s}", .{ at, key }), struct_only);
    }

    /// The `$ref` of the type `v` names, or null after a problem.
    fn named(f: *FormMaker, v: Value, at: []const u8, struct_only: bool) Allocator.Error!Value {
        if (v != .string) {
            try f.fail("must name a type of the types file, such as \"Path\"", .{}, at);
            return .null;
        }
        const index = types.find(f.types, v.string) orelse {
            try f.fail("no type is called \"{s}\"", .{v.string}, at);
            return .null;
        };
        if (struct_only and f.types[index].body != .@"struct") {
            try f.fail("\"{s}\" is a union; this must be a struct", .{v.string}, at);
            return .null;
        }
        return types.ref(f.arena, v.string);
    }
};

/// Parses the Ziggy document `text` into the tree the loader and the checker
/// walk. A struct and a dictionary both become an object; the parser reports
/// one written where the format asks for the other (section 1.1). On
/// `error.InvalidMachine` the problems are in `diags`.
pub fn parse(arena: Allocator, text: []const u8, source_name: []const u8, diags: *Diagnostics) Error!Value {
    const src = try arena.allocSentinel(u8, text.len, 0);
    @memcpy(src, text);
    var meta: ziggy.Deserializer.Meta = .{
        .error_loc = .zero,
        .missing_field_name = "",
        .doc = .{ .lines = 0, .end = 0 },
    };
    const doc = ziggy.deserializeLeaky(ziggy.Dynamic, arena, src, &meta, .{}) catch |err| {
        const what = switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnexpectedToken, error.UnexpectedValue => "unexpected",
            error.DuplicateField => "duplicate key",
            error.Overflow => "integer out of range",
            error.InvalidEscapeSequence => "invalid escape sequence",
            error.InvalidControlByte => "control character in a string",
            error.InvalidUtf8 => "invalid UTF-8",
            else => @errorName(err),
        };
        const at = meta.error_loc.getSelection(src).start;
        const token = meta.error_loc.slice(src);
        if (token.len == 0) {
            try diags.add("{s}:{d}:{d}: not valid Ziggy: {s} end of file", .{ source_name, at.line, at.col, what });
        } else {
            try diags.add("{s}:{d}:{d}: not valid Ziggy: {s} '{s}'", .{ source_name, at.line, at.col, what, token });
        }
        return error.InvalidMachine;
    };
    // The dynamic value doesn't say whether an object was a struct or a
    // dictionary; the syntax tree does. Node 1 is the document's value.
    const ast = try ziggy.Ast.init(arena, src, .{});
    var c: Converter = .{ .arena = arena, .diags = diags, .source_name = source_name, .ast = ast };
    return c.value(doc, if (ast.nodes.len > 1) 1 else 0, .root, "$");
}

/// What the format asks of a value in a machine file: which container an
/// object is written in (section 1.1), and what its children are.
const Shape = enum {
    /// A key the loader reports as unknown. Its value isn't checked.
    unknown,
    /// A type name, a condition or a constant: dictionaries all the way down.
    data,
    root,
    view,
    requires,
    action,
    route,
    case,
    operation,
    task,
    invariant,
    /// A name, or the struct `.{ .replace = target }`.
    target,
    views,
    actions,
    routes,
    cases,
    operations,
    tasks,
    invariants,
    /// `errors`: error names to targets.
    error_routes,
    /// Names the machine chooses to types: `errorData`, `notifications`,
    /// `forms` and a view's `lists`.
    schemas,

    fn isStruct(s: Shape) ?bool {
        return switch (s) {
            .unknown, .cases => null,
            .root, .view, .requires, .action, .route, .case, .operation, .task, .invariant, .target => true,
            .data, .views, .actions, .routes, .operations, .tasks, .invariants, .error_routes, .schemas => false,
        };
    }

    /// The shape of the value under `key` in an object of this shape.
    fn field(s: Shape, key: []const u8) Shape {
        const fields: []const struct { []const u8, Shape } = switch (s) {
            .unknown => return .unknown,
            .data => return .data,
            .views => return .view,
            .actions => return .action,
            .routes => return .route,
            .operations => return .operation,
            .tasks => return .task,
            .invariants => return .invariant,
            .error_routes => return .target,
            .schemas => return .data,
            .cases => return .unknown,
            .root => &.{
                .{ "state", .data },            .{ "start", .target },
                .{ "errors", .error_routes },   .{ "global", .actions },
                .{ "views", .views },           .{ "routes", .routes },
                .{ "tasks", .tasks },           .{ "operations", .operations },
                .{ "invariants", .invariants }, .{ "errorData", .schemas },
                .{ "notifications", .schemas }, .{ "forms", .schemas },
            },
            .view => &.{
                .{ "params", .data },       .{ "viewModel", .data },  .{ "lists", .schemas },
                .{ "requires", .requires }, .{ "actions", .actions },
            },
            .requires => &.{ .{ "holds", .data }, .{ "otherwise", .target } },
            .action => &.{
                .{ "do", .target },    .{ "then", .target }, .{ "when", .data },
                .{ "payload", .data }, .{ "params", .data }, .{ "drop", .data },
            },
            .route => &.{ .{ "cases", .cases }, .{ "otherwise", .target } },
            .case => &.{ .{ "when", .data }, .{ "do", .target } },
            .operation => &.{
                .{ "then", .target },  .{ "errors", .error_routes }, .{ "params", .data },
                .{ "request", .data }, .{ "result", .data },         .{ "subject", .data },
            },
            .task => &.{.{ "when", .data }},
            .invariant => &.{.{ "holds", .data }},
            .target => &.{.{ "replace", .target }},
        };
        for (fields) |f| if (std.mem.eql(u8, f[0], key)) return f[1];
        return .unknown;
    }

    /// The shape of an element of a list of this shape.
    fn element(s: Shape) Shape {
        return switch (s) {
            .data => .data,
            .cases => .case,
            else => .unknown,
        };
    }
};

/// Turns a Ziggy value into a JSON value and reports what JSON can't hold
/// and objects written in the wrong container.
const Converter = struct {
    arena: Allocator,
    diags: *Diagnostics,
    source_name: []const u8,
    ast: ziggy.Ast,

    /// The children of the syntax node `parent`: fields or array elements.
    fn children(c: *const Converter, parent: u32) ChildIterator {
        const first = parent + 1;
        const has = parent != 0 and first < c.ast.nodes.len and c.ast.nodes[first].parent_idx == parent;
        return .{ .nodes = c.ast.nodes, .next_idx = if (has) first else 0 };
    }

    const ChildIterator = struct {
        nodes: []const ziggy.Ast.Node,
        next_idx: u32,

        fn next(it: *ChildIterator) ?u32 {
            if (it.next_idx == 0) return null;
            const idx = it.next_idx;
            it.next_idx = it.nodes[idx].next_idx;
            return idx;
        }
    };

    fn fail(c: *Converter, comptime fmt: []const u8, args: anytype, at: []const u8) Allocator.Error!void {
        const message = try c.arena.print(fmt, args);
        try c.diags.add("{s}: {s}: {s}", .{ c.source_name, at, message });
    }

    /// Converts `v`, whose syntax node is `node` (0 if there is none), and
    /// checks it against `shape`.
    fn value(c: *Converter, v: ziggy.Dynamic, node: u32, shape: Shape, at: []const u8) Error!Value {
        switch (v) {
            .null => return .null,
            .bool => |b| return .{ .bool = b },
            .integer => |n| return .{ .integer = n },
            .float => |f| {
                if (!std.math.isFinite(f)) try c.fail("a number can't be nan or inf", .{}, at);
                return .{ .float = f };
            },
            .bytes => |s| return .{ .string = s },
            .array => |items| {
                var list: std.json.Array = try .initCapacity(c.arena, items.len);
                var elements = c.children(node);
                for (items, 0..) |item, i| {
                    // An element's value is its first child.
                    const element = if (elements.next()) |e| e + 1 else 0;
                    const item_at = try c.arena.print("{s}[{d}]", .{ at, i });
                    list.appendAssumeCapacity(try c.value(item, element, shape.element(), item_at));
                }
                return .{ .array = list };
            },
            .kv => |kv| {
                if (node != 0 and kv.fields.count() > 0) if (shape.isStruct()) |want_struct| {
                    const is_struct = switch (c.ast.nodes[node].tag) {
                        .braceless_struct, .struct_h, .struct_v => true,
                        else => false,
                    };
                    if (want_struct and !is_struct) {
                        const why = "because the format defines its keys";
                        try c.fail("must be a struct, .{{ .key = value }}, {s}", .{why}, at);
                    } else if (!want_struct and is_struct) {
                        const why = "because the machine chooses its keys";
                        try c.fail("must be a dictionary, {{ \"key\": value }}, {s}", .{why}, at);
                    }
                };
                var obj: ObjectMap = .empty;
                try obj.ensureTotalCapacity(c.arena, kv.fields.count());
                // Ziggy keeps the fields in the order they are written.
                var fields = c.children(node);
                for (kv.fields.keys(), kv.fields.values()) |key, child| {
                    // Ziggy hands out a dictionary's keys as they are written.
                    if (std.mem.indexOfScalar(u8, key, '\\') != null)
                        try c.fail("the key \"{s}\" has an escape sequence; keys can't have them", .{key}, at);
                    const child_at = try c.arena.print("{s}.{s}", .{ at, key });
                    // A field's value is its first child.
                    const child_node = if (fields.next()) |f| f + 1 else 0;
                    obj.putAssumeCapacity(key, try c.value(child, child_node, shape.field(key), child_at));
                }
                return .{ .object = obj };
            },
            .@"enum" => |tag| {
                try c.fail("the enum literal .{s} is not supported; write \"{s}\"", .{ tag, tag }, at);
                return .null;
            },
            .@"union" => |u| {
                try c.fail("the tagged union .{s}(...) is not supported", .{u.tag}, at);
                return .null;
            },
        }
    }
};

const Namespace = enum {
    view,
    route,
    operation,

    fn phrase(ns: Namespace) []const u8 {
        return switch (ns) {
            .view => "a view",
            .route => "a route",
            .operation => "an operation",
        };
    }
};

const NameRef = struct { ns: Namespace, index: usize };

const top_level_keys = [_][]const u8{
    "format",     "comment",       "start",  "state", "$defs",  "errors",
    "errorData",  "invariants",    "global", "views", "routes", "tasks",
    "operations", "notifications", "forms",
};

/// The errors the runtime and the host raise themselves. They carry no data.
pub const own_errors = [_][]const u8{ "Internal", "Busy", "Superseded", "Cancelled" };
const view_keys = [_][]const u8{
    "kind", "comment", "form", "global", "params", "viewModel", "lists", "requires", "actions",
};
const action_keys = [_][]const u8{ "do", "then", "when", "validForm", "payload", "params", "drop", "comment" };
const route_keys = [_][]const u8{ "comment", "cases", "otherwise" };
const operation_keys = [_][]const u8{
    "comment", "then", "errors", "mode", "params", "cancellable", "request", "result", "subject",
};
const task_keys = [_][]const u8{ "comment", "op", "when" };
const invariant_keys = [_][]const u8{ "comment", "holds" };

const Operand = enum { string, number, boolean };

const comparisons = [_]struct { json: []const u8, tag: std.meta.Tag(m.Test), operand: Operand }{
    .{ .json = "StringEquals", .tag = .string_equals, .operand = .string },
    .{ .json = "StringMatches", .tag = .string_matches, .operand = .string },
    .{ .json = "NumericEquals", .tag = .numeric_equals, .operand = .number },
    .{ .json = "NumericLessThan", .tag = .numeric_less_than, .operand = .number },
    .{ .json = "NumericLessThanEquals", .tag = .numeric_less_than_equals, .operand = .number },
    .{ .json = "NumericGreaterThan", .tag = .numeric_greater_than, .operand = .number },
    .{ .json = "NumericGreaterThanEquals", .tag = .numeric_greater_than_equals, .operand = .number },
    .{ .json = "BooleanEquals", .tag = .boolean_equals, .operand = .boolean },
    .{ .json = "IsPresent", .tag = .is_present, .operand = .boolean },
    .{ .json = "IsNull", .tag = .is_null, .operand = .boolean },
    .{ .json = "IsString", .tag = .is_string, .operand = .boolean },
    .{ .json = "IsNumeric", .tag = .is_numeric, .operand = .boolean },
    .{ .json = "IsBoolean", .tag = .is_boolean, .operand = .boolean },
};

const Loader = struct {
    arena: Allocator,
    diags: *Diagnostics,
    source_name: []const u8,

    views: ObjectMap = .empty,
    routes: ObjectMap = .empty,
    operations: ObjectMap = .empty,
    tasks: ObjectMap = .empty,
    invariants: ObjectMap = .empty,
    /// The machine's JSON form; every `$ref` resolves against it.
    doc: Value = .null,
    types: []const m.TypeDef,
    names: std.StringArrayHashMapUnmanaged(NameRef) = .empty,
    actions: std.StringArrayHashMapUnmanaged(void) = .empty,
    forms: std.StringArrayHashMapUnmanaged(void) = .empty,

    fn fail(l: *Loader, comptime fmt: []const u8, args: anytype, at: []const u8) Allocator.Error!void {
        const message = try l.arena.print(fmt, args);
        try l.diags.add("{s}: {s}: {s}", .{ l.source_name, at, message });
    }

    fn sub(l: *Loader, at: []const u8, key: []const u8) Allocator.Error![]const u8 {
        return l.arena.print("{s}.{s}", .{ at, key });
    }

    fn run(l: *Loader, root: Value) Error!m.Machine {
        var result: m.Machine = .{
            .format = format_name,
            .start = .quit,
            .errors = &.{},
            .views = &.{},
            .routes = &.{},
            .operations = &.{},
            .tasks = &.{},
            .invariants = &.{},
            .global = &.{},
            .action_names = &.{},
            .form_names = &.{},
            .form_fields = &.{},
            .state = .{ .type = 0, .json = "{}" },
            .defs = "{}",
            .types = l.types,
        };
        if (root != .object) {
            try l.fail("the machine must be an object", .{}, "$");
            return result;
        }
        const top = root.object;
        l.doc = root;
        try l.checkKeys(top, "$", &top_level_keys);

        const format = top.get("format") orelse Value.null;
        if (format != .string or !std.mem.eql(u8, format.string, format_name))
            try l.fail("must be \"{s}\"", .{format_name}, "$.format");

        l.views = try l.objectAt(top, "views", "$", true);
        l.routes = try l.objectAt(top, "routes", "$", false);
        l.operations = try l.objectAt(top, "operations", "$", true);
        l.tasks = try l.objectAt(top, "tasks", "$", false);
        l.invariants = try l.objectAt(top, "invariants", "$", false);
        const global = try l.objectAt(top, "global", "$", false);
        const errors = try l.objectAt(top, "errors", "$", false);
        const error_data = try l.objectAt(top, "errorData", "$", false);
        const notification_map = try l.objectAt(top, "notifications", "$", false);
        const form_map = try l.objectAt(top, "forms", "$", false);
        const state = if (top.get("state")) |s| try l.schema(s) else blk: {
            try l.fail("missing \"state\"", .{}, "$");
            break :blk null;
        };
        if (state) |s| result.state = s;

        // `$.view`, `$.params`, `$.payload` and `$.error` are the runtime's; the live state can't have them.
        const state_fields: []const m.Field = if (state) |s| l.types[s.type].body.@"struct" else &.{};
        for (state_fields) |field| inline for (.{ "view", "params", "payload", "error" }) |name| {
            if (std.mem.eql(u8, field.name, name))
                try l.fail("\"" ++ name ++ "\" is reserved for the runtime", .{}, "$.state");
        };

        try l.collectNames();
        try l.collectForms(state_fields);
        try l.collectActions(global);

        if (top.get("start")) |start| {
            result.start = try l.target(start, "$.start");
        } else try l.fail("missing \"start\"", .{}, "$");
        result.errors = try l.errorMap(errors, "$.errors");
        result.error_data = try l.errorData(error_data);
        result.notifications = try l.notifications(notification_map);
        result.form_fields = try l.formFields(form_map);

        const views = try l.arena.alloc(m.View, l.views.count());
        for (views, l.views.keys(), l.views.values()) |*v, name, value| v.* = try l.view(name, value);
        result.views = views;

        const routes = try l.arena.alloc(m.Route, l.routes.count());
        for (routes, l.routes.keys(), l.routes.values()) |*r, name, value| r.* = try l.route(name, value);
        result.routes = routes;

        const operations = try l.arena.alloc(m.Operation, l.operations.count());
        for (operations, l.operations.keys(), l.operations.values()) |*o, name, value|
            o.* = try l.operation(name, value);
        result.operations = operations;

        const tasks = try l.arena.alloc(m.Task, l.tasks.count());
        for (tasks, l.tasks.keys(), l.tasks.values()) |*t, name, value| t.* = try l.task(name, value);
        result.tasks = tasks;

        const invariants = try l.arena.alloc(m.Invariant, l.invariants.count());
        for (invariants, l.invariants.keys(), l.invariants.values()) |*i, name, value|
            i.* = try l.invariant(name, value);
        result.invariants = invariants;

        result.global = try l.actionList(global, "$.global", false);
        result.action_names = l.actions.keys();
        result.form_names = l.forms.keys();
        result.defs = try l.json(top.get("$defs") orelse Value{ .object = .empty });
        return result;
    }

    // ---- collecting ----

    fn objectAt(l: *Loader, obj: ObjectMap, key: []const u8, at: []const u8, required: bool) Error!ObjectMap {
        const v = obj.get(key) orelse {
            if (required) try l.fail("missing \"{s}\"", .{key}, at);
            return .empty;
        };
        if (v != .object) {
            try l.fail("must be an object", .{}, try l.sub(at, key));
            return .empty;
        }
        return v.object;
    }

    fn checkKeys(l: *Loader, obj: ObjectMap, at: []const u8, allowed: []const []const u8) Error!void {
        outer: for (obj.keys()) |key| {
            for (allowed) |a| if (std.mem.eql(u8, a, key)) continue :outer;
            try l.fail("unknown key \"{s}\"", .{key}, at);
        }
    }

    fn collectNames(l: *Loader) Error!void {
        const groups = [_]struct { ns: Namespace, map: ObjectMap, path: []const u8 }{
            .{ .ns = .view, .map = l.views, .path = "$.views" },
            .{ .ns = .route, .map = l.routes, .path = "$.routes" },
            .{ .ns = .operation, .map = l.operations, .path = "$.operations" },
        };
        for (groups) |group| {
            for (group.map.keys(), 0..) |name, i| {
                if (!isName(name)) try l.fail("\"{s}\" is not a PascalCase dotted name", .{name}, group.path);
                const entry = try l.names.getOrPut(l.arena, name);
                if (entry.found_existing) {
                    try l.fail("\"{s}\" is already defined as {s}", .{ name, entry.value_ptr.ns.phrase() }, group.path);
                } else entry.value_ptr.* = .{ .ns = group.ns, .index = i };
            }
        }
        for (l.tasks.keys()) |name| {
            if (!isName(name)) try l.fail("\"{s}\" is not a PascalCase dotted name", .{name}, "$.tasks");
            if (l.names.get(name)) |ref|
                try l.fail("\"{s}\" is already defined as {s}", .{ name, ref.ns.phrase() }, "$.tasks");
        }
        for (l.invariants.keys()) |name| if (!isName(name))
            try l.fail("\"{s}\" is not a PascalCase dotted name", .{name}, "$.invariants");
    }

    /// The forms are the fields of the struct of the state's `forms`.
    fn collectForms(l: *Loader, state_fields: []const m.Field) Error!void {
        const forms = for (state_fields) |f| {
            if (std.mem.eql(u8, f.name, "forms")) break f.type;
        } else return;
        const index = switch (forms) {
            .named => |i| i,
            .optional => |inner| if (inner.* == .named) inner.named else return,
            else => return,
        };
        if (l.types[index].body != .@"struct") return;
        for (l.types[index].body.@"struct") |f| try l.forms.put(l.arena, f.name, {});
    }

    fn collectActions(l: *Loader, global: ObjectMap) Error!void {
        try l.collectActionNames(global, "$.global");
        for (l.views.keys(), l.views.values()) |name, v| {
            if (v != .object) continue;
            const actions = v.object.get("actions") orelse continue;
            if (actions != .object) continue;
            try l.collectActionNames(actions.object, try l.arena.print("$.views.{s}.actions", .{name}));
        }
    }

    fn collectActionNames(l: *Loader, actions: ObjectMap, at: []const u8) Error!void {
        for (actions.keys()) |name| {
            if (!isActionName(name)) try l.fail("\"{s}\" is not a lowerCamel dotted action name", .{name}, at);
            try l.actions.put(l.arena, name, {});
        }
    }

    // ---- building ----

    fn view(l: *Loader, name: []const u8, v: Value) Error!m.View {
        const at = try l.arena.print("$.views.{s}", .{name});
        var result: m.View = .{ .name = name, .kind = .main };
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return result;
        }
        const obj = v.object;
        try l.checkKeys(obj, at, &view_keys);

        if (obj.get("kind")) |k| {
            if (k == .string) if (std.meta.stringToEnum(m.Kind, k.string)) |kind| {
                result.kind = kind;
            };
            if (k != .string or std.meta.stringToEnum(m.Kind, k.string) == null)
                try l.fail("\"kind\" must be main, dialog, foldout, popover or menu", .{}, at);
        } else try l.fail("missing \"kind\"", .{}, at);

        result.global = try l.boolAt(obj, "global", at);

        if (obj.get("form")) |f| {
            if (f != .string) {
                try l.fail("\"form\" must be a string", .{}, at);
            } else if (l.forms.getIndex(f.string)) |i| {
                result.form = @intCast(i);
            } else try l.fail("form \"{s}\" is not a field of the state's \"forms\"", .{f.string}, at);
        }

        if (obj.get("params")) |p| result.params = try l.schema(p);
        if (obj.get("viewModel")) |p| result.view_model = try l.schema(p);
        if (obj.get("lists")) |ls| result.lists = try l.lists(ls, try l.sub(at, "lists"));
        if (obj.get("requires")) |r|
            result.requires = try l.requires(r, try l.sub(at, "requires"), name, result.kind == .main);

        const actions = obj.get("actions") orelse Value{ .object = .empty };
        if (actions != .object) {
            try l.fail("\"actions\" must be an object", .{}, at);
        } else {
            if (actions.object.count() == 0 and result.kind != .main)
                try l.fail("a {t} needs at least one action, so it can be left", .{result.kind}, at);
            result.actions = try l.actionList(actions.object, try l.sub(at, "actions"), result.form != null);
        }
        return result;
    }

    fn requires(l: *Loader, v: Value, at: []const u8, view_name: []const u8, is_main: bool) Error!?m.Requires {
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return null;
        }
        try l.checkKeys(v.object, at, &.{ "holds", "otherwise" });
        const holds = v.object.get("holds") orelse {
            try l.fail("missing \"holds\"", .{}, at);
            return null;
        };
        const otherwise = v.object.get("otherwise") orelse {
            try l.fail("missing \"otherwise\"", .{}, at);
            return null;
        };
        if (otherwise != .string) {
            try l.fail("\"otherwise\" must be a string", .{}, at);
            return null;
        }
        const o = otherwise.string;
        if (std.mem.eql(u8, o, "back") or std.mem.eql(u8, o, "home")) {
            if (is_main) try l.fail("a main view's \"otherwise\" must name a view", .{}, at);
        } else if (std.mem.eql(u8, o, view_name)) {
            try l.fail("\"otherwise\" can't be the view itself", .{}, at);
        } else if (l.names.get(o)) |ref| {
            if (ref.ns != .view)
                try l.fail("\"otherwise\" must be back, home or a view, not the {t} \"{s}\"", .{ ref.ns, o }, at);
        } else try l.fail("\"otherwise\" must be back, home or a view, not \"{s}\"", .{o}, at);

        return .{
            .holds = try l.condition(holds, try l.sub(at, "holds")),
            .otherwise = try l.target(otherwise, try l.sub(at, "otherwise")),
        };
    }

    /// `has_form` is false for global actions: the views they are sent in need not have a form.
    fn actionList(l: *Loader, actions: ObjectMap, at: []const u8, has_form: bool) Error![]const m.Action {
        const result = try l.arena.alloc(m.Action, actions.count());
        for (result, actions.keys(), actions.values()) |*a, name, v| {
            const a_at = try l.sub(at, name);
            a.* = .{ .action = @intCast(l.actions.getIndex(name).?), .do = .stay };
            if (v != .object) {
                try l.fail("must be an object", .{}, a_at);
                continue;
            }
            const obj = v.object;
            try l.checkKeys(obj, a_at, &action_keys);

            if (obj.get("do")) |do| {
                a.do = try l.target(do, try l.sub(a_at, "do"));
            } else try l.fail("missing \"do\"", .{}, a_at);

            if (obj.get("then")) |then| {
                if (a.do != .operation) try l.fail("\"then\" is only allowed when \"do\" is an operation", .{}, a_at);
                a.then = try l.target(then, try l.sub(a_at, "then"));
            }
            if (obj.get("when")) |when| a.when = try l.condition(when, try l.sub(a_at, "when"));
            if (try l.boolAt(obj, "validForm", a_at)) {
                if (!has_form) try l.fail("\"validForm\" is used on a view without a form", .{}, a_at);
                a.valid_form = true;
            }
            if (obj.get("payload")) |p| a.payload = try l.schema(p);
            if (obj.get("params")) |p| {
                if (p != .object) try l.fail("\"params\" must be an object", .{}, a_at);
                a.params = try l.json(p);
            }
            if (obj.get("drop")) |d| {
                if (d != .array or d.array.items.len == 0) {
                    try l.fail("\"drop\" must be a non-empty list of param names", .{}, a_at);
                } else {
                    const drop = try l.arena.alloc([]const u8, d.array.items.len);
                    for (drop, d.array.items) |*out, item| {
                        out.* = if (item == .string and item.string.len != 0) item.string else blk: {
                            try l.fail("\"drop\" must list param names", .{}, a_at);
                            break :blk "";
                        };
                    }
                    a.drop = drop;
                }
            }
        }
        return result;
    }

    fn route(l: *Loader, name: []const u8, v: Value) Error!m.Route {
        const at = try l.arena.print("$.routes.{s}", .{name});
        var result: m.Route = .{ .name = name, .cases = &.{}, .otherwise = .stay };
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return result;
        }
        const obj = v.object;
        try l.checkKeys(obj, at, &route_keys);
        const cases = obj.get("cases") orelse Value.null;
        if (cases != .array or cases.array.items.len == 0) {
            try l.fail("\"cases\" must be a non-empty list", .{}, at);
        } else {
            var list: std.ArrayList(m.Case) = .empty;
            for (cases.array.items, 0..) |c, i| {
                const c_at = try l.arena.print("{s}.cases[{d}]", .{ at, i });
                if (c != .object) {
                    try l.fail("must be an object", .{}, c_at);
                    continue;
                }
                try l.checkKeys(c.object, c_at, &.{ "when", "do" });
                const when = c.object.get("when") orelse {
                    try l.fail("missing \"when\"", .{}, c_at);
                    continue;
                };
                const do = c.object.get("do") orelse {
                    try l.fail("missing \"do\"", .{}, c_at);
                    continue;
                };
                try list.append(l.arena, .{
                    .when = try l.condition(when, try l.sub(c_at, "when")),
                    .do = try l.target(do, try l.sub(c_at, "do")),
                });
            }
            result.cases = list.items;
        }
        if (obj.get("otherwise")) |o| {
            result.otherwise = try l.target(o, try l.sub(at, "otherwise"));
        } else try l.fail("missing \"otherwise\"", .{}, at);
        return result;
    }

    fn operation(l: *Loader, name: []const u8, v: Value) Error!m.Operation {
        const at = try l.arena.print("$.operations.{s}", .{name});
        var result: m.Operation = .{ .name = name, .then = .stay };
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return result;
        }
        const obj = v.object;
        try l.checkKeys(obj, at, &operation_keys);
        if (obj.get("then")) |t| {
            result.then = try l.target(t, try l.sub(at, "then"));
        } else try l.fail("missing \"then\"", .{}, at);
        if (obj.get("errors")) |e| {
            if (e == .object) {
                result.errors = try l.errorMap(e.object, try l.sub(at, "errors"));
            } else try l.fail("\"errors\" must be an object", .{}, at);
        }
        if (obj.get("mode")) |mode| {
            const parsed = if (mode == .string) std.meta.stringToEnum(m.Mode, mode.string) else null;
            if (parsed) |p| {
                result.mode = p;
            } else try l.fail("\"mode\" must be blocking, detached or concurrent", .{}, at);
        }
        result.cancellable = try l.boolAt(obj, "cancellable", at);
        if (obj.get("params")) |s| result.params = try l.schema(s);
        if (obj.get("request")) |s| result.request = try l.schema(s);
        if (obj.get("result")) |s| result.result = try l.schema(s);
        if (obj.get("subject")) |s| result.subject = try l.schema(s);
        return result;
    }

    fn task(l: *Loader, name: []const u8, v: Value) Error!m.Task {
        const at = try l.arena.print("$.tasks.{s}", .{name});
        var result: m.Task = .{ .name = name, .operation = 0 };
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return result;
        }
        const obj = v.object;
        try l.checkKeys(obj, at, &task_keys);
        const op = obj.get("op") orelse Value.null;
        const ref = if (op == .string) l.names.get(op.string) else null;
        if (ref != null and ref.?.ns == .operation) {
            result.operation = @intCast(ref.?.index);
        } else try l.fail("\"op\" must name an operation", .{}, at);
        if (obj.get("when")) |when| result.when = try l.condition(when, try l.sub(at, "when"));
        return result;
    }

    fn invariant(l: *Loader, name: []const u8, v: Value) Error!m.Invariant {
        const at = try l.arena.print("$.invariants.{s}", .{name});
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return .{ .name = name, .holds = .{ .all = &.{} } };
        }
        try l.checkKeys(v.object, at, &invariant_keys);
        const holds = v.object.get("holds") orelse {
            try l.fail("missing \"holds\"", .{}, at);
            return .{ .name = name, .holds = .{ .all = &.{} } };
        };
        return .{ .name = name, .holds = try l.condition(holds, try l.sub(at, "holds")) };
    }

    fn errorMap(l: *Loader, map: ObjectMap, at: []const u8) Error![]const m.ErrorRoute {
        const result = try l.arena.alloc(m.ErrorRoute, map.count());
        for (result, map.keys(), map.values()) |*r, name, target_value| r.* = .{
            .error_name = if (std.mem.eql(u8, name, "*")) null else name,
            .target = try l.target(target_value, try l.sub(at, name)),
        };
        return result;
    }

    fn errorData(l: *Loader, map: ObjectMap) Error![]const m.ErrorData {
        var list: std.ArrayList(m.ErrorData) = .empty;
        for (map.keys(), map.values()) |name, v| {
            if (!isName(name)) {
                try l.fail("\"{s}\" is not a PascalCase dotted name", .{name}, "$.errorData");
                continue;
            }
            const own = for (own_errors) |e| {
                if (std.mem.eql(u8, e, name)) break true;
            } else false;
            if (own) {
                try l.fail("{s} is raised by the runtime or the host, without data", .{name}, "$.errorData");
                continue;
            }
            const s = try l.schema(v) orelse continue;
            try list.append(l.arena, .{ .name = name, .schema = s });
        }
        return list.items;
    }

    fn lists(l: *Loader, v: Value, at: []const u8) Error![]const m.List {
        if (v != .object) {
            try l.fail("must be an object", .{}, at);
            return &.{};
        }
        var list: std.ArrayList(m.List) = .empty;
        for (v.object.keys(), v.object.values()) |name, item| {
            if (!isActionName(name)) {
                try l.fail("\"{s}\" is not a lowerCamel dotted list name", .{name}, at);
                continue;
            }
            const s = try l.schema(item) orelse continue;
            try list.append(l.arena, .{ .name = name, .item = s });
        }
        return list.items;
    }

    fn notifications(l: *Loader, map: ObjectMap) Error![]const m.Notification {
        var list: std.ArrayList(m.Notification) = .empty;
        for (map.keys(), map.values()) |kind, v| {
            if (!isActionName(kind)) {
                try l.fail("\"{s}\" is not a lowerCamel dotted notification kind", .{kind}, "$.notifications");
                continue;
            }
            const s = try l.schema(v) orelse continue;
            try list.append(l.arena, .{ .kind = kind, .schema = s });
        }
        return list.items;
    }

    /// The fields of each form, in the order of `forms`.
    fn formFields(l: *Loader, map: ObjectMap) Error![]const ?m.Schema {
        const fields = try l.arena.alloc(?m.Schema, l.forms.count());
        @memset(fields, null);
        for (map.keys(), map.values()) |name, v| {
            const s = try l.schema(v);
            if (l.forms.getIndex(name)) |i| {
                fields[i] = s;
            } else {
                try l.fail("form \"{s}\" is not a field of the state's \"forms\"", .{name}, "$.forms");
            }
        }
        return fields;
    }

    fn target(l: *Loader, v: Value, at: []const u8) Error!m.Target {
        switch (v) {
            .string => |s| {
                if (reserved(s)) |r| return r;
                const ref = l.names.get(s) orelse {
                    try l.fail("unknown target \"{s}\"", .{s}, at);
                    return .stay;
                };
                const index: m.Index = @intCast(ref.index);
                return switch (ref.ns) {
                    .view => .{ .view = index },
                    .route => .{ .route = index },
                    .operation => .{ .operation = index },
                };
            },
            .object => |obj| {
                const inner = obj.get("replace");
                if (obj.count() != 1 or inner == null or inner.? != .string) {
                    try l.fail("an object target must be {{\"replace\": \"<name>\"}}", .{}, at);
                    return .stay;
                }
                if (reserved(inner.?.string) != null) {
                    try l.fail("\"replace\" needs a view, route or operation, not \"{s}\"", .{inner.?.string}, at);
                    return .stay;
                }
                const boxed = try l.arena.create(m.Target);
                boxed.* = try l.target(inner.?, try l.sub(at, "replace"));
                return .{ .replace = boxed };
            },
            else => {
                try l.fail("a target must be a name or {{\"replace\": \"<name>\"}}", .{}, at);
                return .stay;
            },
        }
    }

    fn condition(l: *Loader, v: Value, at: []const u8) Error!m.Condition {
        const empty: m.Condition = .{ .all = &.{} };
        if (v != .object) {
            try l.fail("a condition must be an object", .{}, at);
            return empty;
        }
        const obj = v.object;
        inline for (.{ .{ "And", "all" }, .{ "Or", "any" } }) |pair| {
            if (obj.get(pair[0])) |list| {
                if (obj.count() != 1) try l.fail("\"" ++ pair[0] ++ "\" can't be combined with other keys", .{}, at);
                if (list != .array or list.array.items.len == 0) {
                    try l.fail("\"" ++ pair[0] ++ "\" needs a non-empty list of conditions", .{}, at);
                    return empty;
                }
                const items = try l.arena.alloc(m.Condition, list.array.items.len);
                for (items, list.array.items, 0..) |*out, item, i|
                    out.* = try l.condition(item, try l.arena.print("{s}.{s}[{d}]", .{ at, pair[0], i }));
                return @unionInit(m.Condition, pair[1], items);
            }
        }
        if (obj.get("Not")) |inner| {
            if (obj.count() != 1) try l.fail("\"Not\" can't be combined with other keys", .{}, at);
            const boxed = try l.arena.create(m.Condition);
            boxed.* = try l.condition(inner, try l.sub(at, "Not"));
            return .{ .not = boxed };
        }

        const variable = obj.get("Variable") orelse {
            try l.fail("a condition needs \"Variable\", \"And\", \"Or\" or \"Not\"", .{}, at);
            return empty;
        };
        if (variable != .string or !isVariable(variable.string)) {
            try l.fail("\"Variable\" must be a path like \"$.repo.hasChanges\"", .{}, at);
            return empty;
        }
        if (obj.count() != 2) {
            try l.fail("a comparison needs exactly one operator", .{}, at);
            return empty;
        }
        var path: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, variable.string[2..], '.');
        while (it.next()) |seg| try path.append(l.arena, seg);

        inline for (comparisons) |c| {
            if (obj.get(c.json)) |operand| {
                const t: m.Test = switch (c.operand) {
                    .string => if (operand == .string)
                        @unionInit(m.Test, @tagName(c.tag), operand.string)
                    else blk: {
                        try l.fail("\"" ++ c.json ++ "\" needs a string", .{}, at);
                        break :blk @unionInit(m.Test, @tagName(c.tag), "");
                    },
                    .number => @unionInit(m.Test, @tagName(c.tag), switch (operand) {
                        .integer => |n| @floatFromInt(n),
                        .float => |f| f,
                        else => blk: {
                            try l.fail("\"" ++ c.json ++ "\" needs a number", .{}, at);
                            break :blk 0;
                        },
                    }),
                    .boolean => if (operand == .bool)
                        @unionInit(m.Test, @tagName(c.tag), operand.bool)
                    else blk: {
                        try l.fail("\"" ++ c.json ++ "\" needs a boolean", .{}, at);
                        break :blk @unionInit(m.Test, @tagName(c.tag), false);
                    },
                };
                return .{ .compare = .{ .path = path.items, .test_ = t } };
            }
        }
        try l.fail("unknown comparison operator", .{}, at);
        return empty;
    }

    /// The type a `$ref` names, or null where the machine named no type:
    /// `jsonForm` reported that.
    fn schema(l: *Loader, v: Value) Error!?m.Schema {
        if (v != .object) return null;
        const ref = v.object.get("$ref").?.string;
        const name = ref["#/$defs/".len..];
        var result: m.Schema = .{ .type = types.find(l.types, name).?, .json = try l.json(v) };
        const resolved = resolveRef(l.doc, v);
        if (resolved == .object) {
            if (resolved.object.get("properties")) |props| if (props == .object) {
                result.properties = props.object.keys();
            };
            if (resolved.object.get("required")) |req| if (req == .array) {
                var names: std.ArrayList([]const u8) = .empty;
                for (req.array.items) |item| if (item == .string) try names.append(l.arena, item.string);
                result.required = names.items;
            };
        }
        return result;
    }

    fn json(l: *Loader, v: Value) Error![]const u8 {
        return std.json.Stringify.valueAlloc(l.arena, v, .{});
    }

    fn boolAt(l: *Loader, obj: ObjectMap, key: []const u8, at: []const u8) Error!bool {
        const v = obj.get(key) orelse return false;
        if (v != .bool) {
            try l.fail("\"{s}\" must be true or false", .{key}, at);
            return false;
        }
        return v.bool;
    }
};

fn reserved(s: []const u8) ?m.Target {
    if (std.mem.eql(u8, s, "back")) return .back;
    if (std.mem.eql(u8, s, "home")) return .home;
    if (std.mem.eql(u8, s, "stay")) return .stay;
    if (std.mem.eql(u8, s, "quit")) return .quit;
    return null;
}

/// Resolves a local JSON pointer such as `#/$defs/Path` against `root`.
pub fn lookupRef(root: Value, ref: []const u8) ?Value {
    if (!std.mem.startsWith(u8, ref, "#/")) return null;
    var node = root;
    var it = std.mem.splitScalar(u8, ref[2..], '/');
    while (it.next()) |part| {
        if (node != .object) return null;
        node = node.object.get(part) orelse return null;
    }
    return node;
}

/// Follows top-level `$ref`s. Returns `v` itself if it has none or a reference
/// doesn't resolve.
pub fn resolveRef(root: Value, v: Value) Value {
    var cur = v;
    for (0..32) |_| {
        if (cur != .object) return cur;
        const ref = cur.object.get("$ref") orelse return cur;
        if (ref != .string) return cur;
        cur = lookupRef(root, ref.string) orelse return cur;
    }
    return cur;
}

/// `^[A-Z][A-Za-z0-9]*(\.[A-Z][A-Za-z0-9]*)*$`
fn isName(s: []const u8) bool {
    return isDotted(std.ascii.isUpper, s);
}

/// `^[a-z][A-Za-z0-9]*(\.[a-z][A-Za-z0-9]*)*$`
fn isActionName(s: []const u8) bool {
    return isDotted(std.ascii.isLower, s);
}

fn isDotted(comptime first: fn (u8) bool, s: []const u8) bool {
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |seg| {
        if (seg.len == 0 or !first(seg[0])) return false;
        for (seg[1..]) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    }
    return true;
}

/// `^\$(\.[A-Za-z_][A-Za-z0-9_-]*)+$`
fn isVariable(s: []const u8) bool {
    if (s.len < 3 or s[0] != '$' or s[1] != '.') return false;
    var it = std.mem.splitScalar(u8, s[2..], '.');
    while (it.next()) |seg| {
        if (seg.len == 0 or !(std.ascii.isAlphabetic(seg[0]) or seg[0] == '_')) return false;
        for (seg[1..]) |c| if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
    }
    return true;
}

test "reports unknown targets, missing forms and misplaced then" {
    const bad =
        \\.format = "ui-machine/1",
        \\.start = "Nowhere",
        \\.state = "State",
        \\.views = { "D": .{ .kind = "dialog", .form = "Missing", .actions = {
        \\  "go": .{ .do = "back", .then = "back", .validForm = true } } } },
        \\.operations = {}
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    try std.testing.expectError(
        error.InvalidMachine,
        load(arena.allocator(), bad, "$ = any\nstruct State {}", "test.ziggy", &diags),
    );
    const expected = [_][]const u8{
        "unknown target \"Nowhere\"",
        "form \"Missing\" is not a field of the state's \"forms\"",
        "\"then\" is only allowed",
        "\"validForm\" is used on a view without a form",
    };
    for (expected) |e| {
        var found = false;
        for (diags.messages.items) |msg| found = found or std.mem.indexOf(u8, msg, e) != null;
        if (!found) {
            std.debug.print("missing diagnostic: {s}\n", .{e});
            return error.TestExpectedDiagnostic;
        }
    }
}

test "refuses what names no type, and a union where a struct is needed" {
    const bad =
        \\.format = "ui-machine/1",
        \\.start = "Main",
        \\.state = "Mode",
        \\.views = { "Main": .{ .kind = "main", .params = "Missing", .actions = {
        \\  "go": .{ .do = "stay", .payload = { "properties": {} } } } } },
        \\.operations = {}
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    try std.testing.expectError(
        error.InvalidMachine,
        load(arena.allocator(), bad, "$ = any\nunion Mode { a, b }", "test.ziggy", &diags),
    );
    const expected = [_][]const u8{
        "test.ziggy: $.state: \"Mode\" is a union; this must be a struct",
        "test.ziggy: $.views.Main.params: no type is called \"Missing\"",
        "test.ziggy: $.views.Main.actions.go.payload: must name a type of the types file, such as \"Path\"",
    };
    try std.testing.expectEqual(expected.len, diags.messages.items.len);
    for (expected, diags.messages.items) |e, got| try std.testing.expectEqualStrings(e, got);
}

test "refuses reserved state names and a view that requires itself" {
    const bad =
        \\.format = "ui-machine/1",
        \\.start = "Main",
        \\.state = "State",
        \\.views = { "Main": .{ .kind = "main",
        \\  .requires = .{ .holds = { "Variable": "$.ok", "BooleanEquals": true }, .otherwise = "Main" } } },
        \\.operations = {}
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const state = "$ = any\nstruct State { ok: bool, error: bool }";
    try std.testing.expectError(error.InvalidMachine, load(arena.allocator(), bad, state, "test.ziggy", &diags));
    try std.testing.expectEqual(2, diags.messages.items.len);
    try std.testing.expect(std.mem.indexOf(u8, diags.messages.items[0], "\"error\" is reserved") != null);
    try std.testing.expect(std.mem.indexOf(u8, diags.messages.items[1], "can't be the view itself") != null);
}

test "name patterns" {
    try std.testing.expect(isName("Op.LoadAppState"));
    try std.testing.expect(!isName("op.Load"));
    try std.testing.expect(isActionName("commit.submit"));
    try std.testing.expect(!isActionName("Commit"));
    try std.testing.expect(isVariable("$.repo.has-changes"));
    try std.testing.expect(!isVariable("$repo"));
}
