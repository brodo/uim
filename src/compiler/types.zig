//! Reads the types file of a machine, a Ziggy schema (ADR 0024), into
//! `machine.TypeDef`s, and makes JSON Schema of them for the runtime's
//! validator and for the machine's JSON form.
//!
//! Every type is declared at the top level, as a struct or as a union whose
//! cases carry no data. The root expression `$ = …` that a Ziggy schema needs
//! is not read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const ziggy = @import("ziggy");
const Ast = ziggy.schema.Ast;
const Tokenizer = ziggy.schema.Tokenizer;
const m = @import("uim").machine;
const load = @import("load.zig");

pub const Error = error{ InvalidMachine, OutOfMemory };

/// A doc comment line that keeps a constraint JSON Schema could say and a type
/// can't, such as `constraint: minLength 1` (ADR 0024). It isn't a description.
pub const constraint_prefix = "constraint:";

/// Reads the Ziggy schema in `text`. Everything it returns is allocated in
/// `arena`. On `error.InvalidMachine` the problems are in `diags`, each as
/// `source_name:line:column: message`.
pub fn parse(
    arena: Allocator,
    text: []const u8,
    source_name: []const u8,
    diags: *load.Diagnostics,
) Error![]const m.TypeDef {
    const src = try arena.allocSentinel(u8, text.len, 0);
    @memcpy(src, text);
    const ast = try Ast.init(arena, src);
    var p: Parser = .{ .arena = arena, .src = src, .ast = ast, .source_name = source_name, .diags = diags };
    if (ast.errors.len != 0) {
        for (ast.errors) |e| try p.fail("{f}", .{e.tag}, e.main_location);
        return error.InvalidMachine;
    }
    return p.run();
}

const Parser = struct {
    arena: Allocator,
    src: [:0]const u8,
    ast: Ast,
    source_name: []const u8,
    diags: *load.Diagnostics,
    failed: bool = false,
    /// The index of each type, by name.
    names: std.array_hash_map.String(m.Index) = .empty,

    fn fail(p: *Parser, comptime fmt: []const u8, args: anytype, loc: Tokenizer.Token.Loc) Allocator.Error!void {
        const at = loc.getSelection(p.src).start;
        const message = try p.arena.print(fmt, args);
        try p.diags.add("{s}:{d}:{d}: {s}", .{ p.source_name, at.line, at.col, message });
        p.failed = true;
    }

    fn run(p: *Parser) Error![]const m.TypeDef {
        const nodes = p.ast.nodes;
        var containers: std.ArrayList(u32) = .empty;
        for (nodes, 0..) |n, i| {
            if (n.tag != .@"struct" and n.tag != .@"union") continue;
            const idx: u32 = @intCast(i);
            const name = p.ast.containerInfo(p.src, idx).name;
            if (n.parent_idx != 0) {
                const why = "every type needs a name of its own";
                try p.fail("declare {s} at the top level; {s}", .{ name.slice(p.src), why }, name);
                continue;
            }
            try p.names.put(p.arena, name.slice(p.src), @intCast(containers.items.len));
            try containers.append(p.arena, idx);
        }

        const out = try p.arena.alloc(m.TypeDef, containers.items.len);
        for (out, containers.items) |*def, idx| {
            const node = nodes[idx];
            def.* = .{
                .name = p.ast.containerInfo(p.src, idx).name.slice(p.src),
                .doc = try p.docOf(node),
                .body = undefined,
            };
            var fields: std.ArrayList(m.Field) = .empty;
            var cases: std.ArrayList([]const u8) = .empty;
            for (nodes, 0..) |f, i| {
                if (f.parent_idx != idx or (f.tag != .struct_field and f.tag != .union_field)) continue;
                const field_idx: u32 = @intCast(i);
                var t: Tokenizer = .initFrom(f.loc.start);
                const name = t.next(p.src).loc.slice(p.src);
                const expr = p.ast.fieldTypeExpr(field_idx);
                if (f.tag == .union_field) {
                    if (expr) |e| try p.fail("the case {s} of {s} carries data; a union whose cases " ++
                        "carry data has no C layout yet", .{ name, def.name }, e.loc);
                    try cases.append(p.arena, name);
                    continue;
                }
                const e = expr.?; // a struct field always has a type
                var it = e.it;
                const field_type = try p.typeExpr(&it, e.loc);
                try fields.append(p.arena, .{ .name = name, .type = field_type, .doc = try p.docOf(f) });
            }
            def.body = if (node.tag == .@"struct") .{ .@"struct" = fields.items } else .{ .@"enum" = cases.items };
        }
        if (p.failed) return error.InvalidMachine;
        return out;
    }

    /// Reads one type expression, which ends at `loc.end`.
    fn typeExpr(p: *Parser, it: *Tokenizer, loc: Tokenizer.Token.Loc) Allocator.Error!m.Type {
        const tok = it.next(p.src);
        const text = tok.loc.slice(p.src);
        const inner: m.Type = switch (tok.tag) {
            .bytes_kw, .opt_bytes_kw => .bytes,
            .int_kw, .opt_int_kw => .int,
            .float_kw, .opt_float_kw => .float,
            .bool_kw, .opt_bool_kw => .bool,
            .any_kw => {
                try p.fail("any is not a type a value can have; give the field a type", .{}, tok.loc);
                return .bytes;
            },
            .identifier, .opt_identifier => blk: {
                const name = if (tok.tag == .opt_identifier) text[1..] else text;
                const index = p.names.get(name) orelse {
                    try p.fail("no type is called {s}", .{name}, tok.loc);
                    break :blk .bytes;
                };
                break :blk .{ .named = index };
            },
            .slice_sigil, .opt_slice_sigil => .{ .array = try p.box(try p.itemType("an item of a list", it, loc)) },
            .dict_sigil, .opt_dict_sigil => .{ .dict = try p.box(try p.itemType("a value of a map", it, loc)) },
            else => {
                try p.fail("expected a type", .{}, tok.loc);
                return .bytes;
            },
        };
        return switch (tok.tag) {
            .opt_bytes_kw,
            .opt_int_kw,
            .opt_float_kw,
            .opt_bool_kw,
            .opt_identifier,
            .opt_slice_sigil,
            .opt_dict_sigil,
            => .{ .optional = try p.box(inner) },
            else => inner,
        };
    }

    /// The type of the items of a list or of the values of a map: one that
    /// has a C layout there.
    fn itemType(
        p: *Parser,
        comptime what: []const u8,
        it: *Tokenizer,
        loc: Tokenizer.Token.Loc,
    ) Allocator.Error!m.Type {
        var peek = it.*;
        const at = peek.next(p.src).loc;
        const t = try p.typeExpr(it, loc);
        switch (t) {
            .bytes, .int, .float, .bool, .named => {},
            .optional, .array, .dict => try p.fail(what ++ " is bytes, int, float, bool or a type by its name; " ++
                "a ?T, a list or a map there has no C layout, so give it a struct of its own", .{}, at),
        }
        return t;
    }

    fn box(p: *Parser, t: m.Type) Allocator.Error!*const m.Type {
        const out = try p.arena.create(m.Type);
        out.* = t;
        return out;
    }

    fn docOf(p: *Parser, node: Ast.Node) Allocator.Error![]const []const u8 {
        if (node.docs_offset == 0) return &.{};
        var text: std.Io.Writer.Allocating = .init(p.arena);
        Ast.collectDocs(p.src, node.docs_offset, &text.writer) catch return error.OutOfMemory;
        var lines: std.ArrayList([]const u8) = .empty;
        var split = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text.written(), "\n"), '\n');
        while (split.next()) |line| try lines.append(p.arena, line);
        return lines.items;
    }
};

/// The index of the type called `name`, if there is one.
pub fn find(types: []const m.TypeDef, name: []const u8) ?m.Index {
    for (types, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return @intCast(i);
    return null;
}

/// Are two type expressions the same type?
pub fn eql(a: m.Type, b: m.Type) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .bytes, .int, .float, .bool => true,
        .named => |i| i == b.named,
        .optional => |inner| eql(inner.*, b.optional.*),
        .array => |item| eql(item.*, b.array.*),
        .dict => |value| eql(value.*, b.dict.*),
    };
}

/// A type expression as the types file writes it, such as `?[]Hunk`.
pub fn print(arena: Allocator, types: []const m.TypeDef, t: m.Type) Allocator.Error![]const u8 {
    return switch (t) {
        .bytes, .int, .float, .bool => @tagName(t),
        .named => |i| types[i].name,
        .optional => |inner| arena.print("?{s}", .{try print(arena, types, inner.*)}),
        .array => |item| arena.print("[]{s}", .{try print(arena, types, item.*)}),
        .dict => |value| arena.print("{{:}}{s}", .{try print(arena, types, value.*)}),
    };
}

/// `{"$ref": "#/$defs/<name>"}`
pub fn ref(arena: Allocator, name: []const u8) Allocator.Error!Value {
    var out: ObjectMap = .empty;
    try out.put(arena, "$ref", .{ .string = try arena.print("#/$defs/{s}", .{name}) });
    return .{ .object = out };
}

/// The JSON Schema of every type, by name: the machine's `$defs`. A struct is
/// an object that has exactly its fields and requires those that aren't
/// optional; a union is an `enum` of its cases' names; a doc comment is a
/// `description`, without its constraint lines.
pub fn defs(arena: Allocator, types: []const m.TypeDef) Allocator.Error!Value {
    var out: ObjectMap = .empty;
    for (types) |t| {
        var schema: ObjectMap = .empty;
        if (try description(arena, t.doc)) |d| try schema.put(arena, "description", d);
        switch (t.body) {
            .@"struct" => |fields| {
                try schema.put(arena, "type", .{ .string = "object" });
                var props: ObjectMap = .empty;
                var required: std.json.Array = .init(arena);
                for (fields) |f| {
                    var prop = try typeSchema(arena, types, f.type);
                    if (try description(arena, f.doc)) |d| {
                        var with: ObjectMap = .empty;
                        try with.put(arena, "description", d);
                        for (prop.object.keys(), prop.object.values()) |k, v| try with.put(arena, k, v);
                        prop = .{ .object = with };
                    }
                    try props.put(arena, f.name, prop);
                    if (f.type != .optional) try required.append(.{ .string = f.name });
                }
                try schema.put(arena, "properties", .{ .object = props });
                if (required.items.len != 0) try schema.put(arena, "required", .{ .array = required });
                try schema.put(arena, "additionalProperties", .{ .bool = false });
            },
            .@"enum" => |cases| {
                var list: std.json.Array = .init(arena);
                for (cases) |c| try list.append(.{ .string = c });
                try schema.put(arena, "enum", .{ .array = list });
            },
        }
        try out.put(arena, t.name, .{ .object = schema });
    }
    return .{ .object = out };
}

/// The JSON Schema of a type expression. `?T` also admits null.
fn typeSchema(arena: Allocator, types: []const m.TypeDef, t: m.Type) Allocator.Error!Value {
    var out: ObjectMap = .empty;
    switch (t) {
        .bytes, .int, .float, .bool => try out.put(arena, "type", .{ .string = jsonType(t) }),
        .named => |i| return ref(arena, types[i].name),
        .array => |item| {
            try out.put(arena, "type", .{ .string = "array" });
            try out.put(arena, "items", try typeSchema(arena, types, item.*));
        },
        .dict => |value| {
            try out.put(arena, "type", .{ .string = "object" });
            try out.put(arena, "additionalProperties", try typeSchema(arena, types, value.*));
        },
        .optional => |inner| switch (inner.*) {
            .named => |i| {
                var any: std.json.Array = .init(arena);
                try any.append(try ref(arena, types[i].name));
                var null_schema: ObjectMap = .empty;
                try null_schema.put(arena, "type", .{ .string = "null" });
                try any.append(.{ .object = null_schema });
                try out.put(arena, "anyOf", .{ .array = any });
            },
            else => {
                var schema = try typeSchema(arena, types, inner.*);
                var both: std.json.Array = .init(arena);
                try both.append(schema.object.get("type").?);
                try both.append(.{ .string = "null" });
                try schema.object.put(arena, "type", .{ .array = both });
                return schema;
            },
        },
    }
    return .{ .object = out };
}

fn jsonType(t: m.Type) []const u8 {
    return switch (t) {
        .bytes => "string",
        .int => "integer",
        .float => "number",
        .bool => "boolean",
        else => unreachable,
    };
}

/// A doc comment as one line, without its constraint lines; null if nothing is left.
fn description(arena: Allocator, doc: []const []const u8) Allocator.Error!?Value {
    var kept: std.ArrayList([]const u8) = .empty;
    for (doc) |line| if (!std.mem.startsWith(u8, line, constraint_prefix)) try kept.append(arena, line);
    if (kept.items.len == 0) return null;
    return .{ .string = try std.mem.join(arena, " ", kept.items) };
}

test "reads structs, unions, docs and every kind of type expression" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diags: load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const types = try parse(arena,
        \\$ = any
        \\
        \\/// A thing.
        \\struct Thing {
        \\    /// Its name.
        \\    /// constraint: minLength 1
        \\    name: bytes,
        \\    size: ?int,
        \\    tags: []bytes,
        \\    mode: ?Mode,
        \\    extra: {:}bytes,
        \\    ratio: ?float,
        \\}
        \\
        \\union Mode {
        \\    fast,
        \\    slow,
        \\}
        \\
    , "test.ziggy-schema", &diags);
    try std.testing.expectEqual(2, types.len);
    try std.testing.expectEqualStrings("Thing", types[0].name);
    try std.testing.expectEqualStrings("A thing.", types[0].doc[0]);
    const fields = types[0].body.@"struct";
    try std.testing.expectEqual(6, fields.len);
    try std.testing.expectEqualStrings("constraint: minLength 1", fields[0].doc[1]);
    try std.testing.expectEqual(m.Type.int, fields[1].type.optional.*);
    try std.testing.expectEqual(1, fields[3].type.optional.named);
    try std.testing.expectEqualStrings("slow", types[1].body.@"enum"[1]);

    const json = try std.json.Stringify.valueAlloc(arena, try defs(arena, types), .{});
    try std.testing.expectEqualStrings(
        \\{"Thing":{"description":"A thing.","type":"object","properties":{
    ++
        \\"name":{"description":"Its name.","type":"string"},
    ++
        \\"size":{"type":["integer","null"]},"tags":{"type":"array","items":{"type":"string"}},
    ++
        \\"mode":{"anyOf":[{"$ref":"#/$defs/Mode"},{"type":"null"}]},
    ++
        \\"extra":{"type":"object","additionalProperties":{"type":"string"}},
    ++
        \\"ratio":{"type":["number","null"]}},"required":["name","tags","extra"],"additionalProperties":false},
    ++
        \\"Mode":{"enum":["fast","slow"]}}
    , json);
}

test "refuses nested types and unions whose cases carry data" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var diags: load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    try std.testing.expectError(error.InvalidMachine, parse(arena_state.allocator(),
        \\$ = any
        \\struct A {
        \\    b: []Inner,
        \\    struct Inner { x: int }
        \\}
        \\union U { a: int, b }
        \\
    , "t.ziggy-schema", &diags));
    const expected = [_][]const u8{
        "t.ziggy-schema:4:12: declare Inner at the top level; every type needs a name of its own",
        "t.ziggy-schema:3:10: no type is called Inner",
        "t.ziggy-schema:6:14: the case a of U carries data; a union whose cases carry data has no C layout yet",
    };
    try std.testing.expectEqual(expected.len, diags.messages.items.len);
    for (expected, diags.messages.items) |e, got| try std.testing.expectEqualStrings(e, got);
}

test "refuses lists and maps of what has no C layout" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var diags: load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const text = "$ = any\nstruct A { a: [][]int, b: []?A, c: {:}[]int, d: ?[]{:}int, ok: ?{:}A, fine: []A }";
    try std.testing.expectError(error.InvalidMachine, parse(arena_state.allocator(), text, "t.ziggy-schema", &diags));
    const item = "an item of a list is bytes, int, float, bool or a type by its name; ";
    const value = "a value of a map is bytes, int, float, bool or a type by its name; ";
    const rest = "a ?T, a list or a map there has no C layout, so give it a struct of its own";
    const expected = [_][]const u8{
        "t.ziggy-schema:2:17: " ++ item ++ rest,
        "t.ziggy-schema:2:29: " ++ item ++ rest,
        "t.ziggy-schema:2:39: " ++ value ++ rest,
        "t.ziggy-schema:2:52: " ++ item ++ rest,
    };
    try std.testing.expectEqual(expected.len, diags.messages.items.len);
    for (expected, diags.messages.items) |e, got| try std.testing.expectEqualStrings(e, got);
}

test "reports what Ziggy schema refuses, with its place" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var diags: load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectError(error.InvalidMachine, parse(arena, "struct A { x: int }", "t.ziggy-schema", &diags));
    const undeclared = "$ = any\nstruct A { x: B }";
    try std.testing.expectError(error.InvalidMachine, parse(arena, undeclared, "t.ziggy-schema", &diags));
    try std.testing.expectEqualStrings("t.ziggy-schema:1:1: missing root type expression", diags.messages.items[0]);
    try std.testing.expectEqualStrings("t.ziggy-schema:2:15: undeclared identifier", diags.messages.items[1]);
}

test "refuses any" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var diags: load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const text = "$ = any\nstruct A { x: any, y: ?{:}any }";
    try std.testing.expectError(error.InvalidMachine, parse(arena_state.allocator(), text, "t.ziggy-schema", &diags));
    const expected = [_][]const u8{
        "t.ziggy-schema:2:15: any is not a type a value can have; give the field a type",
        "t.ziggy-schema:2:27: any is not a type a value can have; give the field a type",
    };
    try std.testing.expectEqual(expected.len, diags.messages.items.len);
    for (expected, diags.messages.items) |e, got| try std.testing.expectEqualStrings(e, got);
}
