//! Compiles a UI machine file (uim/docs/ui-machine-format.md) and its types
//! file into a Zig source file. The output declares enums that name the
//! machine's views, routes, operations, actions, forms, tasks and invariants,
//! and one `machine` value of type `uim.machine.Machine` that the runtime
//! runs, the Zig types of its types file (gen_zig.zig) and their C structs
//! (gen_c.zig). `generateHeader` writes the C header of the ABI for the
//! machine, and `generateJson` the machine's JSON form, for tools that don't
//! read Ziggy.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Value = std.json.Value;
const m = @import("uim").machine;
const load = @import("load.zig");
const gen_c = @import("gen_c.zig");
const gen_zig = @import("gen_zig.zig");

pub const Diagnostics = load.Diagnostics;

pub const Error = error{ InvalidMachine, OutOfMemory, WriteFailed };

/// A machine file and its types file.
pub const Source = struct {
    /// The machine, in Ziggy.
    machine: []const u8,
    /// Its types, in Ziggy schema.
    types: []const u8,
    /// The machine file's name, for messages and the comment the output starts with.
    name: []const u8,
};

/// Generates the Zig source for the machine of `source` and writes it to
/// `out`. On `error.InvalidMachine` the problems are in `diags` and nothing
/// has been written.
pub fn generate(gpa: Allocator, source: Source, out: *Writer, diags: *Diagnostics) Error!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const loaded = try load.loadForm(arena, source.machine, source.types, source.name, diags);
    const machine = loaded.machine;
    const plan = try gen_c.plan(arena, machine, diags);

    // A writer into memory fails only when memory runs out.
    var raw: Writer.Allocating = .init(arena);
    emit(arena, machine, loaded.form, plan, source.name, &raw.writer, diags) catch |e| switch (e) {
        error.InvalidMachine => return error.InvalidMachine,
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    try format(gpa, arena, &raw, source.name, out, diags);
}

/// Formats the Zig source in `raw` the way `zig fmt` would, which also proves
/// it parses, and writes it to `out`.
fn format(
    gpa: Allocator,
    arena: Allocator,
    raw: *Writer.Allocating,
    source_name: []const u8,
    out: *Writer,
    diags: *Diagnostics,
) Error!void {
    const source = try raw.toOwnedSliceSentinel(0);
    var tree = try std.zig.Ast.parse(gpa, source, .{});
    defer tree.deinit(gpa);
    if (tree.errors.len != 0) {
        const parse_error = tree.errors[0];
        const loc = tree.tokenLocation(0, parse_error.token);
        var msg: Writer.Allocating = .init(arena);
        tree.renderError(parse_error, &msg.writer) catch return error.OutOfMemory;
        try diags.add("{s}: internal error, generated code does not parse: {s} at line {d}: {s}", .{
            source_name, msg.written(), loc.line + 1, source[loc.line_start..loc.line_end],
        });
        return error.InvalidMachine;
    }
    // Rendered into memory first, so that `WriteFailed` is only ever about `out`.
    var formatted: Writer.Allocating = .init(arena);
    tree.render(gpa, &formatted.writer, .{}) catch return error.OutOfMemory;
    try out.writeAll(formatted.written());
}

/// Writes the C header of the ABI that `abi.exportAll` exports under `prefix`
/// for the machine of `source` to `out`. On `error.InvalidMachine` the problems
/// are in `diags` and nothing has been written.
pub fn generateHeader(
    gpa: Allocator,
    source: Source,
    prefix: []const u8,
    out: *Writer,
    diags: *Diagnostics,
) Error!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const machine = try load.load(arena, source.machine, source.types, source.name, diags);
    const plan = try gen_c.plan(arena, machine, diags);
    // Written into memory first, so that `WriteFailed` is only ever about `out`.
    var header: Writer.Allocating = .init(arena);
    gen_c.emitHeader(arena, machine, plan, prefix, source.name, &header.writer, diags) catch |e| switch (e) {
        error.InvalidMachine => return error.InvalidMachine,
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    try out.writeAll(header.written());
}

/// Writes the JSON form of the machine of `source` to `out`: the machine file
/// with the same keys in the same order, a `$ref` where it names a type, and
/// the JSON Schema of every type under `$defs`, last (load.zig). `schema`, if
/// given, becomes the root's first key, `$schema`. An object or array that
/// fits on a line of `json_width` characters stays on one line. On
/// `error.InvalidMachine` the problems are in `diags` and nothing has been
/// written.
pub fn generateJson(
    gpa: Allocator,
    source: Source,
    schema: ?[]const u8,
    out: *Writer,
    diags: *Diagnostics,
) Error!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var root = (try load.loadForm(arena, source.machine, source.types, source.name, diags)).form;
    if (schema) |ref| {
        var with_schema: std.json.ObjectMap = .empty;
        try with_schema.ensureTotalCapacity(arena, root.object.count() + 1);
        with_schema.putAssumeCapacity("$schema", .{ .string = ref });
        for (root.object.keys(), root.object.values()) |key, child| with_schema.putAssumeCapacity(key, child);
        root = .{ .object = with_schema };
    }

    // Rendered into memory first, so that `WriteFailed` is only ever about `out`.
    var rendered: Writer.Allocating = .init(arena);
    writeJson(arena, root, 0, &rendered.writer) catch return error.OutOfMemory;
    rendered.writer.writeByte('\n') catch return error.OutOfMemory;
    try out.writeAll(rendered.written());
}

/// The longest line `generateJson` puts an object or array on.
pub const json_width = 110;

const JsonError = Writer.Error || Allocator.Error;

/// Writes `v`, whose first line starts at column `indent`.
fn writeJson(arena: Allocator, v: Value, indent: usize, w: *Writer) JsonError!void {
    var flat: Writer.Allocating = .init(arena);
    try writeJsonFlat(v, &flat.writer);
    const line = flat.written();
    const fits = indent + (std.unicode.utf8CountCodepoints(line) catch line.len) <= json_width;
    switch (v) {
        .object => |obj| if (!fits) {
            try w.writeAll("{\n");
            for (obj.keys(), obj.values(), 0..) |key, child, i| {
                if (i != 0) try w.writeAll(",\n");
                try w.splatByteAll(' ', indent + 2);
                try writeJsonString(key, w);
                try w.writeAll(": ");
                try writeJson(arena, child, indent + 2, w);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', indent);
            return w.writeByte('}');
        },
        .array => |arr| if (!fits) {
            try w.writeAll("[\n");
            for (arr.items, 0..) |child, i| {
                if (i != 0) try w.writeAll(",\n");
                try w.splatByteAll(' ', indent + 2);
                try writeJson(arena, child, indent + 2, w);
            }
            try w.writeByte('\n');
            try w.splatByteAll(' ', indent);
            return w.writeByte(']');
        },
        else => {},
    }
    try w.writeAll(line);
}

/// Writes `v` on one line.
fn writeJsonFlat(v: Value, w: *Writer) Writer.Error!void {
    switch (v) {
        .null => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .integer => |n| try w.print("{d}", .{n}),
        .float => |f| {
            // A float keeps a fraction, so that it reads back as a float.
            var buf: [64]u8 = undefined;
            const digits = std.fmt.bufPrint(&buf, "{d}", .{f}) catch unreachable;
            try w.writeAll(digits);
            if (std.mem.indexOfAny(u8, digits, ".e") == null) try w.writeAll(".0");
        },
        .number_string => |s| try w.writeAll(s),
        .string => |s| try writeJsonString(s, w),
        .array => |arr| {
            try w.writeByte('[');
            for (arr.items, 0..) |child, i| {
                if (i != 0) try w.writeAll(", ");
                try writeJsonFlat(child, w);
            }
            try w.writeByte(']');
        },
        .object => |obj| {
            try w.writeByte('{');
            for (obj.keys(), obj.values(), 0..) |key, child, i| {
                if (i != 0) try w.writeAll(", ");
                try writeJsonString(key, w);
                try w.writeAll(": ");
                try writeJsonFlat(child, w);
            }
            try w.writeByte('}');
        },
    }
}

/// Writes `bytes` as a JSON string. Only what JSON requires is escaped.
fn writeJsonString(bytes: []const u8, w: *Writer) Writer.Error!void {
    try w.writeByte('"');
    for (bytes) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0x08 => try w.writeAll("\\b"),
        0x0c => try w.writeAll("\\f"),
        else => if (c < 0x20) try w.print("\\u{x:0>4}", .{c}) else try w.writeByte(c),
    };
    try w.writeByte('"');
}

/// Writes `machine` as Zig source, unformatted. `form` is its JSON form, as
/// `load.loadForm` returns it, and `plan` is `gen_c.plan` of it.
pub fn emit(
    arena: Allocator,
    machine: m.Machine,
    form: Value,
    plan: gen_c.Plan,
    source_name: []const u8,
    w: *Writer,
    diags: *Diagnostics,
) (Error || Writer.Error)!void {
    const e: Emitter = .{ .machine = machine, .w = w };
    try w.print(
        \\//! Generated by uim-gen from {s}. Do not edit; change the machine file and rebuild.
        \\
        \\const m = @import("uim").machine;
        \\const cabi = @import("uim").cabi;
        \\
        \\
    , .{source_name});
    try e.enumOf("View", "Views of the machine.", machine.views);
    try e.enumOf("Route", "Routes of the machine.", machine.routes);
    try e.enumOf("Operation", "Operations of the machine.", machine.operations);
    try e.enumOf("Task", "Background tasks the host can start.", machine.tasks);
    try e.enumOf("Invariant", "Conditions that must hold after every message.", machine.invariants);
    try e.enumOfNames("Action", "Every action name used in the machine.", machine.action_names);
    try e.enumOfNames("Form", "Form ids declared under `state.properties.forms`.", machine.form_names);
    try gen_zig.emit(arena, machine, form, w, diags);
    try e.conditions();
    try gen_c.emitZig(plan, w);

    try w.writeAll("pub const machine: m.Machine = .{\n");
    try w.print(".format = {f},\n.start = ", .{quoted(machine.format)});
    try e.target(machine.start);
    try w.writeAll(",\n.errors = ");
    try e.errorRoutes(machine.errors);
    try w.writeAll(",\n.error_data = &.{\n");
    for (machine.error_data) |d| {
        try w.print(".{{ .name = {f}, .schema = ", .{quoted(d.name)});
        try e.schema(d.schema);
        try w.writeAll(" },\n");
    }
    try w.writeAll("},\n.notifications = &.{\n");
    for (machine.notifications) |n| {
        try w.print(".{{ .kind = {f}, .schema = ", .{quoted(n.kind)});
        try e.schema(n.schema);
        try w.writeAll(" },\n");
    }
    try w.writeAll("},\n.views = &.{\n");
    for (machine.views) |v| try e.view(v);
    try w.writeAll("},\n.routes = &.{\n");
    for (machine.routes) |r| try e.route(r);
    try w.writeAll("},\n.operations = &.{\n");
    for (machine.operations) |o| try e.operation(o);
    try w.writeAll("},\n.tasks = &.{\n");
    for (machine.tasks) |t| {
        try w.print(".{{ .name = {f}, .operation = ", .{quoted(t.name)});
        try e.index("Operation", machine.operations[t.operation].name);
        if (t.when) |when| {
            try w.writeAll(", .when = ");
            try e.condition(when);
        }
        try w.writeAll(" },\n");
    }
    try w.writeAll("},\n.invariants = &.{\n");
    for (machine.invariants) |i| {
        try w.print(".{{ .name = {f}, .holds = ", .{quoted(i.name)});
        try e.condition(i.holds);
        try w.writeAll(" },\n");
    }
    try w.writeAll("},\n.global = ");
    try e.actions(machine.global);
    try w.writeAll(",\n.action_names = ");
    try e.strings(machine.action_names);
    try w.writeAll(",\n.form_names = ");
    try e.strings(machine.form_names);
    try w.writeAll(",\n.form_fields = &.{\n");
    for (machine.form_fields) |fields| {
        if (fields) |f| try e.schema(f) else try w.writeAll("null");
        try w.writeAll(",\n");
    }
    try w.writeAll("},\n.state = ");
    try e.schema(machine.state);
    try w.writeAll(",\n.types = &.{\n");
    for (machine.types) |t| try e.typeDef(t);
    try w.writeAll("},\n};\n");
}

const Emitter = struct {
    machine: m.Machine,
    w: *Writer,

    fn enumOf(e: Emitter, type_name: []const u8, doc: []const u8, items: anytype) Writer.Error!void {
        // Zig wants an enum without values backed by `noreturn`.
        const backing = if (items.len == 0) "noreturn" else "m.Index";
        try e.w.print("/// {s}\npub const {s} = enum({s}) {{\n", .{ doc, type_name, backing });
        for (items) |item| try e.w.print("{f},\n", .{std.zig.fmtIdPU(item.name)});
        try e.w.writeAll("};\n\n");
    }

    fn enumOfNames(e: Emitter, type_name: []const u8, doc: []const u8, names: []const []const u8) Writer.Error!void {
        const backing = if (names.len == 0) "noreturn" else "m.Index";
        try e.w.print("/// {s}\npub const {s} = enum({s}) {{\n", .{ doc, type_name, backing });
        for (names) |name| try e.w.print("{f},\n", .{std.zig.fmtIdPU(name)});
        try e.w.writeAll("};\n\n");
    }

    fn index(e: Emitter, type_name: []const u8, name: []const u8) Writer.Error!void {
        try e.w.print("@backingInt({s}.{f})", .{ type_name, std.zig.fmtIdPU(name) });
    }

    fn strings(e: Emitter, items: []const []const u8) Writer.Error!void {
        try e.w.writeAll("&.{");
        for (items) |s| try e.w.print("{f},", .{quoted(s)});
        try e.w.writeAll("}");
    }

    fn view(e: Emitter, v: m.View) Writer.Error!void {
        const w = e.w;
        try w.print(".{{\n.name = {f},\n.kind = .{t},\n", .{ quoted(v.name), v.kind });
        if (v.global) try w.writeAll(".global = true,\n");
        if (v.form) |f| {
            try w.writeAll(".form = ");
            try e.index("Form", e.machine.form_names[f]);
            try w.writeAll(",\n");
        }
        if (v.params) |p| {
            try w.writeAll(".params = ");
            try e.schema(p);
            try w.writeAll(",\n");
        }
        if (v.view_model) |p| {
            try w.writeAll(".view_model = ");
            try e.schema(p);
            try w.writeAll(",\n");
        }
        if (v.lists.len != 0) {
            try w.writeAll(".lists = &.{\n");
            for (v.lists) |l| {
                try w.print(".{{ .name = {f}, .item = ", .{quoted(l.name)});
                try e.schema(l.item);
                try w.writeAll(" },\n");
            }
            try w.writeAll("},\n");
        }
        if (v.requires) |r| {
            try w.writeAll(".requires = .{ .holds = ");
            try e.condition(r.holds);
            try w.writeAll(", .otherwise = ");
            try e.target(r.otherwise);
            try w.writeAll(" },\n");
        }
        try w.writeAll(".actions = ");
        try e.actions(v.actions);
        try w.writeAll(",\n},\n");
    }

    fn actions(e: Emitter, list: []const m.Action) Writer.Error!void {
        const w = e.w;
        try w.writeAll("&.{\n");
        for (list) |a| {
            try w.writeAll(".{\n.action = ");
            try e.index("Action", e.machine.action_names[a.action]);
            try w.writeAll(",\n.do = ");
            try e.target(a.do);
            try w.writeAll(",\n");
            if (a.then) |t| {
                try w.writeAll(".then = ");
                try e.target(t);
                try w.writeAll(",\n");
            }
            if (a.when) |c| {
                try w.writeAll(".when = ");
                try e.condition(c);
                try w.writeAll(",\n");
            }
            if (a.valid_form) try w.writeAll(".valid_form = true,\n");
            if (a.payload) |p| {
                try w.writeAll(".payload = ");
                try e.schema(p);
                try w.writeAll(",\n");
            }
            if (a.drop.len != 0) {
                try w.writeAll(".drop = ");
                try e.strings(a.drop);
                try w.writeAll(",\n");
            }
            try w.writeAll("},\n");
        }
        try w.writeAll("}");
    }

    fn route(e: Emitter, r: m.Route) Writer.Error!void {
        const w = e.w;
        try w.print(".{{\n.name = {f},\n.cases = &.{{\n", .{quoted(r.name)});
        for (r.cases) |c| {
            try w.writeAll(".{ .when = ");
            try e.condition(c.when);
            try w.writeAll(", .do = ");
            try e.target(c.do);
            try w.writeAll(" },\n");
        }
        try w.writeAll("},\n.otherwise = ");
        try e.target(r.otherwise);
        try w.writeAll(",\n},\n");
    }

    fn operation(e: Emitter, o: m.Operation) Writer.Error!void {
        const w = e.w;
        try w.print(".{{\n.name = {f},\n.then = ", .{quoted(o.name)});
        try e.target(o.then);
        try w.writeAll(",\n");
        if (o.errors.len != 0) {
            try w.writeAll(".errors = ");
            try e.errorRoutes(o.errors);
            try w.writeAll(",\n");
        }
        if (o.mode != .blocking) try w.print(".mode = .{t},\n", .{o.mode});
        if (o.cancellable) try w.writeAll(".cancellable = true,\n");
        inline for (.{ "params", "request", "result", "subject", "progress" }) |key| {
            if (@field(o, key)) |s| {
                try w.writeAll("." ++ key ++ " = ");
                try e.schema(s);
                try w.writeAll(",\n");
            }
        }
        try w.writeAll("},\n");
    }

    fn errorRoutes(e: Emitter, routes: []const m.ErrorRoute) Writer.Error!void {
        try e.w.writeAll("&.{\n");
        for (routes) |r| {
            if (r.error_name) |name| {
                try e.w.print(".{{ .error_name = {f}, .target = ", .{quoted(name)});
            } else try e.w.writeAll(".{ .error_name = null, .target = ");
            try e.target(r.target);
            try e.w.writeAll(" },\n");
        }
        try e.w.writeAll("}");
    }

    fn target(e: Emitter, t: m.Target) Writer.Error!void {
        const w = e.w;
        switch (t) {
            .view => |i| {
                try w.writeAll(".{ .view = ");
                try e.index("View", e.machine.views[i].name);
                try w.writeAll(" }");
            },
            .route => |i| {
                try w.writeAll(".{ .route = ");
                try e.index("Route", e.machine.routes[i].name);
                try w.writeAll(" }");
            },
            .operation => |i| {
                try w.writeAll(".{ .operation = ");
                try e.index("Operation", e.machine.operations[i].name);
                try w.writeAll(" }");
            },
            .back, .home, .stay, .quit => try w.print(".{t}", .{t}),
            .replace => |inner| {
                try w.writeAll(".{ .replace = &");
                try e.target(inner.*);
                try w.writeAll(" }");
            },
        }
    }

    fn condition(e: Emitter, c: m.Condition) Writer.Error!void {
        const w = e.w;
        switch (c) {
            .all, .any => |items| {
                try w.print(".{{ .{t} = &.{{", .{c});
                for (items) |item| {
                    try e.condition(item);
                    try w.writeAll(", ");
                }
                try w.writeAll("} }");
            },
            .not => |inner| {
                try w.writeAll(".{ .not = &");
                try e.condition(inner.*);
                try w.writeAll(" }");
            },
            .compare => |cmp| {
                try w.writeAll(".{ .compare = .{ .path = ");
                try e.strings(cmp.path);
                try w.writeAll(", .test_ = ");
                try e.testLiteral(cmp.test_);
                try w.writeAll(" } }");
            },
        }
    }

    /// `t` as a Zig literal of `m.Test`.
    fn testLiteral(e: Emitter, t: m.Test) Writer.Error!void {
        const w = e.w;
        try w.print(".{{ .{t} = ", .{t});
        switch (t) {
            .string_equals, .string_matches => |s| try w.print("{f}", .{quoted(s)}),
            .numeric_equals,
            .numeric_less_than,
            .numeric_less_than_equals,
            .numeric_greater_than,
            .numeric_greater_than_equals,
            => |n| try w.print("{e}", .{n}),
            .boolean_equals,
            .is_present,
            .is_null,
            .is_string,
            .is_numeric,
            .is_boolean,
            => |b| try w.print("{}", .{b}),
        }
        try w.writeAll(" }");
    }

    /// `c` as a Zig expression over `cx` (see `conditions`).
    fn expr(e: Emitter, c: m.Condition) Writer.Error!void {
        const w = e.w;
        switch (c) {
            .all, .any => |items| {
                if (items.len == 0) return w.writeAll(if (c == .all) "true" else "false");
                try w.writeByte('(');
                for (items, 0..) |item, i| {
                    if (i != 0) try w.writeAll(if (c == .all) " and " else " or ");
                    try e.expr(item);
                }
                try w.writeByte(')');
            },
            .not => |inner| {
                try w.writeAll("!");
                try e.expr(inner.*);
            },
            .compare => |cmp| {
                const extra = [_][]const u8{ "view", "params", "payload", "error" };
                const root, const path = for (extra) |name| {
                    if (cmp.path.len != 0 and std.mem.eql(u8, cmp.path[0], name)) break .{ name, cmp.path[1..] };
                } else .{ "state", cmp.path };
                try w.writeAll("uc.compare(&.{");
                for (path, 0..) |step, i| try w.print("{s}{f}", .{ if (i == 0) " " else ", ", quoted(step) });
                try w.writeAll(if (path.len == 0) "}, " else " }, ");
                try e.testLiteral(cmp.test_);
                try w.print(", cx.{f})", .{std.zig.fmtId(root)});
            },
        }
    }

    /// The machine's conditions as Zig functions over its types: one per
    /// kind of place, which takes the place by its indices and a `cx`.
    fn conditions(e: Emitter) Writer.Error!void {
        const w = e.w;
        const machine = e.machine;
        try w.writeAll(
            \\/// The machine's conditions as Zig code over its types. Each function
            \\/// takes where the condition stands and `cx`, with the fields a
            \\/// condition there may read: `state` and `view` (a `?View`) always;
            \\/// `params` in a `when`, a `requires` and a route; `payload` and
            \\/// `error` in a route. They may be values of the generated types,
            \\/// tagged unions of them, pointers, optionals or `{}` for none;
            \\/// `uim.condition.compare` reads them. A place without a condition
            \\/// holds.
            \\pub const conditions = struct {
            \\const uc = @import("uim").condition;
            \\
            \\/// The `when` of the action at `action` in `view`'s actions, or in the
            \\/// global actions if `view` is null.
            \\pub fn when(view: ?View, action: usize, cx: anytype) bool {
            \\
        );
        var any = false;
        for (machine.views) |v| for (v.actions) |a| {
            any = any or a.when != null;
        };
        for (machine.global) |a| any = any or a.when != null;
        if (!any) {
            try w.writeAll("_ = .{ view, action, cx };\nreturn true;\n}\n\n");
        } else {
            try w.writeAll("const v: usize = if (view) |x| @backingInt(x) else machine.views.len;\n");
            try w.writeAll("return switch (v) {\n");
            for (machine.views, 0..) |v, i| try e.whenArm(i, v.actions);
            try e.whenArm(machine.views.len, machine.global);
            try w.writeAll("else => true,\n};\n}\n\n");
        }

        try w.writeAll("/// The `requires` of `view`.\npub fn requires(view: View, cx: anytype) bool {\n");
        var arms: usize = 0;
        for (machine.views) |v| if (v.requires != null) {
            arms += 1;
        };
        if (arms == 0) {
            try w.writeAll("_ = .{ view, cx };\nreturn true;\n}\n\n");
        } else {
            try w.writeAll("return switch (@backingInt(view)) {\n");
            for (machine.views, 0..) |v, i| if (v.requires) |r| {
                try w.print("{d} => ", .{i});
                try e.expr(r.holds);
                try w.writeAll(",\n");
            };
            try w.writeAll("else => true,\n};\n}\n\n");
        }

        try w.writeAll("/// The `when` of the case at `case` in `route`.\n");
        try w.writeAll("pub fn routeCase(route: Route, case: usize, cx: anytype) bool {\n");
        if (machine.routes.len == 0) {
            try w.writeAll("_ = .{ route, case, cx };\nreturn true;\n}\n\n");
        } else {
            try w.writeAll("return switch (@backingInt(route)) {\n");
            for (machine.routes, 0..) |r, i| {
                try w.print("{d} => switch (case) {{\n", .{i});
                for (r.cases, 0..) |c, j| {
                    try w.print("{d} => ", .{j});
                    try e.expr(c.when);
                    try w.writeAll(",\n");
                }
                try w.writeAll("else => true,\n},\n");
            }
            try w.writeAll("else => true,\n};\n}\n\n");
        }

        try byIndex("taskWhen", "task", "Task", "The `when` of `task`.", "when", e, machine.tasks);
        const invariants = machine.invariants;
        try byIndex("invariantHolds", "invariant", "Invariant", "Whether `invariant` holds.", "holds", e, invariants);
        try w.writeAll("};\n\n");
    }

    fn whenArm(e: Emitter, view_index: usize, list: []const m.Action) Writer.Error!void {
        const w = e.w;
        for (list) |a| {
            if (a.when != null) break;
        } else return;
        try w.print("{d} => switch (action) {{\n", .{view_index});
        for (list, 0..) |a, j| if (a.when) |c| {
            try w.print("{d} => ", .{j});
            try e.expr(c);
            try w.writeAll(",\n");
        };
        try w.writeAll("else => true,\n},\n");
    }

    /// The function `function`, which takes a value of the enum `Enum` and
    /// evaluates the condition in `field` of the element it indexes in `items`.
    fn byIndex(
        comptime function: []const u8,
        comptime name: []const u8,
        comptime Enum: []const u8,
        comptime doc: []const u8,
        comptime field: []const u8,
        e: Emitter,
        items: anytype,
    ) Writer.Error!void {
        const w = e.w;
        try w.writeAll("/// " ++ doc ++ "\n");
        try w.writeAll("pub fn " ++ function ++ "(" ++ name ++ ": " ++ Enum ++ ", cx: anytype) bool {\n");
        var arms: usize = 0;
        for (items) |item| if (@as(?m.Condition, @field(item, field)) != null) {
            arms += 1;
        };
        if (arms == 0) return w.writeAll("_ = .{ " ++ name ++ ", cx };\nreturn true;\n}\n\n");
        try w.writeAll("return switch (@backingInt(" ++ name ++ ")) {\n");
        for (items, 0..) |item, i| if (@as(?m.Condition, @field(item, field))) |c| {
            try w.print("{d} => ", .{i});
            try e.expr(c);
            try w.writeAll(",\n");
        };
        try w.writeAll("else => true,\n};\n}\n\n");
    }

    fn typeDef(e: Emitter, t: m.TypeDef) Writer.Error!void {
        const w = e.w;
        try w.print(".{{\n.name = {f},\n", .{quoted(t.name)});
        switch (t.body) {
            .@"enum" => |cases| {
                try w.writeAll(".body = .{ .@\"enum\" = ");
                try e.strings(cases);
            },
            .@"struct" => |fields| {
                try w.writeAll(".body = .{ .@\"struct\" = &.{\n");
                for (fields) |f| {
                    try w.print(".{{ .name = {f}, .type = ", .{quoted(f.name)});
                    try e.typeExpr(f.type);
                    try w.writeAll(" },\n");
                }
                try w.writeAll("}");
            },
        }
        try w.writeAll(" },\n},\n");
    }

    fn typeExpr(e: Emitter, t: m.Type) Writer.Error!void {
        switch (t) {
            .bytes, .int, .float, .bool => try e.w.print(".{t}", .{t}),
            .named => |i| try e.w.print(".{{ .named = {d} }}", .{i}),
            .optional, .array, .dict => |inner| {
                try e.w.print(".{{ .{t} = &@as(m.Type, ", .{t});
                try e.typeExpr(inner.*);
                try e.w.writeAll(") }");
            },
        }
    }

    fn schema(e: Emitter, s: m.Schema) Writer.Error!void {
        try e.w.print(".{{ .type = {d} }}", .{s.type});
    }
};

/// Formats `bytes` as a Zig string literal, quotes included.
fn quoted(bytes: []const u8) std.fmt.Alt([]const u8, writeQuoted) {
    return .{ .data = bytes };
}

fn writeQuoted(bytes: []const u8, w: *Writer) Writer.Error!void {
    try w.writeByte('"');
    try std.zig.stringEscape(bytes, w);
    try w.writeByte('"');
}

test "generates a parseable table for a minimal machine" {
    const minimal =
        \\.format = "ui-machine/1",
        \\.start = "Op.Load",
        \\.state = "State",
        \\.views = {
        \\  "Main": .{ .kind = "main", .actions = { "open": .{ .do = "Prompt.Ask" } } },
        \\  "Dialog": .{ .kind = "dialog", .form = "F", .actions = {
        \\    "dialog.submit": .{ .do = "Op.Load", .validForm = true, .then = "back" },
        \\    "dialog.cancel": .{ .do = "back" } } }
        \\},
        \\.routes = {
        \\  "Prompt.Ask": .{
        \\    .cases = [ .{ .when = { "Variable": "$.app.ask", "BooleanEquals": true }, .do = "Dialog" } ],
        \\                  .otherwise = .{ .replace = "Main" } }
        \\},
        \\.operations = { "Op.Load": .{ .then = "Main", .errors = { "*": "stay" } } }
    ;
    const types =
        \\$ = any
        \\struct State { app: App, forms: Forms }
        \\struct App { ask: ?bool }
        \\struct Forms { F: ?Form }
        \\struct Form { valid: bool }
    ;
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const source: Source = .{ .machine = minimal, .types = types, .name = "test.ziggy" };
    try generate(std.testing.allocator, source, &out.writer, &diags);
    const src = out.written();
    const view_enum = "pub const View = enum(m.Index) {\n    Main,\n    Dialog,\n};";
    try std.testing.expect(std.mem.indexOf(u8, src, view_enum) != null);
    try std.testing.expect(std.mem.indexOf(u8, src, "@\"Prompt.Ask\"") != null);
    const replace = ".otherwise = .{ .replace = &.{ .view = @backingInt(View.Main) } }";
    try std.testing.expect(std.mem.indexOf(u8, src, replace) != null);
    const ask = ".{ .name = \"ask\", .type = .{ .optional = &@as(m.Type, .bool) } },";
    try std.testing.expect(std.mem.indexOf(u8, src, ask) != null);
}

test "writes the JSON form of a machine, short containers on one line" {
    const machine =
        \\// The app.
        \\.format = "ui-machine/1",
        \\.start = "Main",
        \\.state = "State",
        \\.views = { "Main": .{ .kind = "main", .comment = "a \"quoted\" word", .actions = {} } },
        \\.operations = {},
    ;
    const types =
        \\$ = any
        \\
        \\/// What the conditions read.
        \\struct State {
        \\    name: bytes,
        \\    /// constraint: minimum 0
        \\    count: ?int,
        \\}
    ;
    const expected =
        \\{
        \\  "$schema": "ui-machine.schema.json",
        \\  "format": "ui-machine/1",
        \\  "start": "Main",
        \\  "state": {"$ref": "#/$defs/State"},
        \\  "views": {"Main": {"kind": "main", "comment": "a \"quoted\" word", "actions": {}}},
        \\  "operations": {},
        \\  "$defs": {
        \\    "State": {
        \\      "description": "What the conditions read.",
        \\      "type": "object",
        \\      "properties": {"name": {"type": "string"}, "count": {"type": ["integer", "null"]}},
        \\      "required": ["name"],
        \\      "additionalProperties": false
        \\    }
        \\  }
        \\}
        \\
    ;
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const source: Source = .{ .machine = machine, .types = types, .name = "test.ziggy" };
    try generateJson(std.testing.allocator, source, "ui-machine.schema.json", &out.writer, &diags);
    try std.testing.expectEqualStrings(expected, out.written());
}

test "the Zig types point to a type that holds itself and refuse the name types" {
    const machine =
        \\.format = "ui-machine/1",
        \\.start = "Main",
        \\.state = "State",
        \\.views = { "Main": .{ .kind = "main", .actions = {} } },
        \\.operations = {},
    ;
    var diags: Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const chain = "$ = any\nstruct State { first: ?Link, labels: {:}bytes }\nstruct Link { name: bytes, next: ?Link }";
    const gpa = std.testing.allocator;
    try generate(gpa, .{ .machine = machine, .types = chain, .name = "t.ziggy" }, &out.writer, &diags);
    const expected = [_][]const u8{
        "next: ?*const types.Link = null,",
        "first: ?types.Link = null,",
        "labels: []const @import(\"uim\").machine.Entry([]const u8),",
    };
    for (expected) |line| try std.testing.expect(std.mem.indexOf(u8, out.written(), line) != null);

    out.clearRetainingCapacity();
    const named = "$ = any\nstruct State { a: ?types }\nstruct types { b: bool }";
    try std.testing.expectError(
        error.InvalidMachine,
        generate(gpa, .{ .machine = machine, .types = named, .name = "t.ziggy" }, &out.writer, &diags),
    );
    try std.testing.expectEqualStrings(
        "the type types takes the name of a namespace of the generated file",
        diags.messages.items[0],
    );
    try std.testing.expectEqual(0, out.written().len);
}

test "Payload has a case for each payload type, once, and refuses a payload type called none" {
    const machine =
        \\.format = "ui-machine/1",
        \\.start = "Main",
        \\.state = "State",
        \\.views = { "Main": .{ .kind = "main", .actions = {
        \\    "a": .{ .do = "stay", .payload = "Id" },
        \\    "b": .{ .do = "stay", .payload = "Id" },
        \\    "c": .{ .do = "stay", .payload = "Name" },
        \\    "d": .{ .do = "stay" },
        \\} } },
        \\.operations = {},
    ;
    const gpa = std.testing.allocator;
    var diags: Diagnostics = .init(gpa);
    defer diags.deinit();
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const types = "$ = any\nstruct State { ok: bool }\nstruct Id { id: bytes }\nstruct Name { name: ?bytes }";
    try generate(gpa, .{ .machine = machine, .types = types, .name = "t.ziggy" }, &out.writer, &diags);
    const expected =
        \\pub const Payload = union(enum) {
        \\    none,
        \\    Id: types.Id,
        \\    Name: types.Name,
        \\};
    ;
    try std.testing.expect(std.mem.indexOf(u8, out.written(), expected) != null);

    out.clearRetainingCapacity();
    const named = "$ = any\nstruct State { ok: bool }\nstruct Id { id: bytes }\nstruct Name { name: ?bytes }\n" ++
        "struct none { n: int }";
    const refused =
        \\.format = "ui-machine/1", .start = "Main", .state = "State",
        \\.views = { "Main": .{ .kind = "main", .actions = { "a": .{ .do = "stay", .payload = "none" } } } },
        \\.operations = {},
    ;
    try std.testing.expectError(
        error.InvalidMachine,
        generate(gpa, .{ .machine = refused, .types = named, .name = "t.ziggy" }, &out.writer, &diags),
    );
    try std.testing.expectEqualStrings(
        "the payload type none takes the name of the payload of an action without one",
        diags.messages.items[0],
    );
}
