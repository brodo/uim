//! Which schemas `uim-gen` makes C structs of, what it calls them, and what
//! it says about the others.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const gen = uim.gen;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

/// What `uim-gen` makes of a machine: the header for the prefix `t`, the
/// notes about schemas that stay JSON text, and the problems.
const Output = struct {
    arena: std.heap.ArenaAllocator,
    header: []const u8 = "",
    zig: []const u8 = "",
    notes: []const u8 = "",
    problems: []const u8 = "",

    fn deinit(o: *Output) void {
        o.arena.deinit();
        o.* = undefined;
    }

    /// The header has `needle`, in which `'` stands for `"`.
    fn has(o: *Output, needle: []const u8) !void {
        const text = try quoted(o.arena.allocator(), needle);
        if (std.mem.indexOf(u8, o.header, text) != null) return;
        std.debug.print("the header has no\n{s}\nit is\n{s}\n", .{ text, o.header });
        return error.TestExpectedContains;
    }

    fn lacks(o: *const Output, needle: []const u8) !void {
        if (std.mem.indexOf(u8, o.header, needle) == null) return;
        std.debug.print("the header has\n{s}\n", .{needle});
        return error.TestUnexpectedContains;
    }

    /// The Zig source has `needle`.
    fn zigHas(o: *const Output, needle: []const u8) !void {
        if (std.mem.indexOf(u8, o.zig, needle) != null) return;
        std.debug.print("the Zig source has no\n{s}\nit is\n{s}\n", .{ needle, o.zig });
        return error.TestExpectedContains;
    }

    /// A note has `needle`, in which `'` stands for `"`.
    fn hasNote(o: *Output, needle: []const u8) !void {
        const text = try quoted(o.arena.allocator(), needle);
        if (std.mem.indexOf(u8, o.notes, text) != null) return;
        std.debug.print("no note has\n{s}\nthey are\n{s}\n", .{ text, o.notes });
        return error.TestExpectedContains;
    }
};

/// `text` with `"` in place of `'`.
fn quoted(arena: Allocator, text: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, arena, text, "'", "\"");
}

/// A machine with one view, `Home`, and one operation, `Op.Run`. In each
/// part `'` stands for `"`.
const Machine = struct {
    defs: []const u8 = "{}",
    /// The params of `Home`, if any.
    params: ?[]const u8 = null,
    /// The payload of the action `go` of `Home`, if any.
    payload: ?[]const u8 = null,
    request: ?[]const u8 = null,
    result: ?[]const u8 = null,
    /// More actions of `Home`, and more views.
    actions: []const u8 = "",
    views: []const u8 = "",
    /// The top-level `errorData`.
    error_data: []const u8 = "{}",
    /// The view model and the lists of `Home`, if any.
    view_model: ?[]const u8 = null,
    lists: ?[]const u8 = null,
    /// The subject of `Op.Run`, if any.
    subject: ?[]const u8 = null,
    /// The top-level `notifications` and `forms`; the live state declares the form `F`.
    notifications: []const u8 = "{}",
    forms: []const u8 = "{}",
};

fn generate(machine: Machine) !Output {
    return generateFor(machine, "t");
}

fn generateFor(machine: Machine, prefix: []const u8) !Output {
    const gpa = std.testing.allocator;
    var out: Output = .{ .arena = .init(gpa) };
    errdefer out.deinit();
    const a = out.arena.allocator();
    const text = try quoted(a, try a.print(
        \\.format = "ui-machine/1", .start = "Home",
        \\.state = {{"type": "object", "properties": {{"forms": {{"properties": {{"F": {{}}}}}}}}}},
        \\.defs = {s},
        \\.views = {{ "Home": .{{ .kind = "main", {s} {s} {s} .actions = {{
        \\  "go": .{{ .do = "Op.Run", {s} }} {s} }} }} {s} }},
        \\.operations = {{ "Op.Run": .{{ .then = "stay", {s} {s} {s} }} }},
        \\.errors = {{"*": "stay"}},
        \\.errorData = {s},
        \\.notifications = {s},
        \\.forms = {s}
    , .{
        machine.defs,
        if (machine.params) |s| try a.print(".params = {s},", .{s}) else "",
        if (machine.view_model) |s| try a.print(".viewModel = {s},", .{s}) else "",
        if (machine.lists) |s| try a.print(".lists = {s},", .{s}) else "",
        if (machine.payload) |s| try a.print(".payload = {s},", .{s}) else "",
        machine.actions,
        machine.views,
        if (machine.request) |s| try a.print(".request = {s},", .{s}) else "",
        if (machine.result) |s| try a.print(".result = {s},", .{s}) else "",
        if (machine.subject) |s| try a.print(".subject = {s},", .{s}) else "",
        machine.error_data,
        machine.notifications,
        machine.forms,
    }));

    var diags: gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var notes: gen.Diagnostics = .init(gpa);
    defer notes.deinit();
    var header: std.Io.Writer.Allocating = .init(a);
    var zig: std.Io.Writer.Allocating = .init(a);
    const failed: ?gen.Error = blk: {
        gen.generateHeader(gpa, text, "test.ziggy", prefix, &header.writer, &diags, &notes) catch |e| break :blk e;
        gen.generate(gpa, text, "test.ziggy", &zig.writer, &diags) catch |e| break :blk e;
        break :blk null;
    };
    out.header = header.written();
    out.zig = zig.written();
    out.notes = try std.mem.join(a, "\n", notes.messages.items);
    out.problems = try std.mem.join(a, "\n", diags.messages.items);
    if (failed) |e| if (e != error.InvalidMachine) return e;
    return out;
}

test "every kind of schema that has a C type" {
    var out = try generate(.{ .request =
        \\{"type": "object", "required": ["name", "count", "ratio", "on", "kind", "list", "inner", "maybe"],
        \\ "additionalProperties": false, "properties": {
        \\  "name": {"type": "string", "minLength": 1, "description": "a name"},
        \\  "count": {"type": "integer", "minimum": 0, "maximum": 9},
        \\  "ratio": {"type": "number"},
        \\  "on": {"type": "boolean"},
        \\  "kind": {"type": "string", "enum": ["a", "b-c"]},
        \\  "list": {"type": "array", "minItems": 1, "items": {"type": "number"}},
        \\  "inner": {"type": "object", "properties": {"deep": {"type": "array", "items": {
        \\    "type": "object", "required": ["x"], "properties": {"x": {"type": "boolean"}}}}}},
        \\  "maybe": {"type": ["null", "string"]},
        \\  "opt": {"type": "integer"},
        \\  "optList": {"type": ["array", "null"], "items": {"type": "string"}},
        \\  "optKind": {"enum": ["x", null]},
        \\  "optInner": {"type": "object", "required": ["y"], "properties": {"y": {"type": "number"}}}}}
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings("", out.notes);
    try out.has(
        \\/* Op.Run request.kind */
        \\typedef uint32_t t_Op_Run_request_kind;
        \\enum {
        \\    T_Op_Run_request_kind_a = 0,
        \\    T_Op_Run_request_kind_b_c = 1,
        \\};
        \\
        \\/* Op.Run request.inner.deep[] */
        \\typedef struct t_Op_Run_request_inner_deep {
        \\    uint8_t x;
        \\} t_Op_Run_request_inner_deep;
        \\
        \\/* Op.Run request.inner */
        \\typedef struct t_Op_Run_request_inner {
        \\    uint8_t has_deep;
        \\    const t_Op_Run_request_inner_deep *deep;
        \\    size_t deep_len;
        \\} t_Op_Run_request_inner;
        \\
        \\/* Op.Run request.optKind */
        \\typedef uint32_t t_Op_Run_request_optKind;
        \\enum {
        \\    T_Op_Run_request_optKind_x = 0,
        \\};
        \\
        \\/* Op.Run request.optInner */
        \\typedef struct t_Op_Run_request_optInner {
        \\    double y;
        \\} t_Op_Run_request_optInner;
        \\
        \\/* Op.Run request */
        \\typedef struct t_Op_Run_request {
        \\    const char *name;
        \\    int64_t count;
        \\    double ratio;
        \\    uint8_t on;
        \\    t_Op_Run_request_kind kind;
        \\    const double *list;
        \\    size_t list_len;
        \\    t_Op_Run_request_inner inner;
        \\    uint8_t has_maybe;
        \\    const char *maybe;
        \\    uint8_t has_opt;
        \\    int64_t opt;
        \\    uint8_t has_optList;
        \\    const char *const *optList;
        \\    size_t optList_len;
        \\    uint8_t has_optKind;
        \\    t_Op_Run_request_optKind optKind;
        \\    uint8_t has_optInner;
        \\    t_Op_Run_request_optInner optInner;
        \\} t_Op_Run_request;
        \\
    );
    try out.has("T_OP_Op_Run = 0, /* payload: t_Op_Run_request; subject: NULL; result: JSON text */");
    try out.has(" * payloads of effects: 1 as structs, 0 as JSON text because of their schema, 0 without a schema\n");

    // The Zig side: the same structs, and the layout the schema points to.
    try out.zigHas("pub const Op_Run_request = extern struct {\n        name: [*:0]const u8,\n");
    try out.zigHas("        has_maybe: u8 = 0,\n        maybe: ?[*:0]const u8 = null,\n");
    try out.zigHas("        has_optList: u8 = 0,\n        optList: ?[*]const [*:0]const u8 = null,\n");
    try out.zigHas("        optList_len: usize = 0,\n");
    try out.zigHas("        list: ?[*]const f64,\n        list_len: usize,\n        inner: Op_Run_request_inner,\n");
    try out.zigHas("pub const Op_Run_request_kind = enum(u32) {\n        a,\n        @\"b-c\",\n    };");
    try out.zigHas(", .layout = &layouts.Op_Run_request");
}

test "params and payloads are objects whether or not they say so" {
    var out = try generate(.{
        .params =
        \\{"properties": {"path": {"type": "string"}}}
        ,
        .payload =
        \\{"required": ["n"], "properties": {"n": {"type": "integer"}}}
        ,
        .request =
        \\{"required": ["n"], "properties": {"n": {"type": "integer"}}}
        ,
    });
    defer out.deinit();
    try out.has("typedef struct t_Home_params {\n    uint8_t has_path;\n    const char *path;\n} t_Home_params;");
    try out.has("/* Home \"go\" payload */\ntypedef struct t_Home_go_payload {\n    int64_t n;\n} t_Home_go_payload;");
    try out.has("T_VIEW_Home = 0, /* params: t_Home_params; view model: NULL */");
    try expectEqualStrings("Op.Run request: a schema without a type has no C type", out.notes);
}

test "without a schema: no params, no payload, and JSON text for an effect" {
    var out = try generate(.{});
    defer out.deinit();
    try expectEqualStrings("", out.notes);
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: NULL */");
    try out.has("T_OP_Op_Run = 0, /* payload: JSON text; subject: NULL; result: JSON text */");
    try out.has(" * params of views: 0 as structs, 0 as JSON text because of their schema, 1 without a schema\n");
    try out.has(" * payloads of actions: 0 as structs, 0 as JSON text because of their schema, 1 without a schema\n");
    try out.lacks("_go_payload");
    try out.lacks("Payloads that are JSON text");
    try expect(std.mem.indexOf(u8, out.zig, ".layout") == null);
}

test "a $ref is the struct of the definition, declared once" {
    var out = try generate(.{
        .defs =
        \\{"Path": {"type": "object", "properties": {"path": {"type": "string"}}},
        \\ "Name": {"type": "string", "minLength": 1},
        \\ "Kind": {"enum": ["a", "b"]},
        \\ "Paths": {"type": "object", "required": ["all", "first", "name", "kind"], "properties": {
        \\   "all": {"type": "array", "items": {"$ref": "#/$defs/Path"}},
        \\   "first": {"$ref": "#/$defs/Path"},
        \\   "name": {"$ref": "#/$defs/Name"},
        \\   "kind": {"$ref": "#/$defs/Kind", "description": "which"},
        \\   "other": {"$ref": "#/$defs/Kind"}}},
        \\ "Unused": {"anyOf": [{"type": "string"}]}}
        ,
        .params = "{\"$ref\": \"#/$defs/Path\"}",
        .payload = "{\"$ref\": \"#/$defs/Path\"}",
        .request = "{\"$ref\": \"#/$defs/Paths\"}",
        .result = "{\"$ref\": \"#/$defs/Paths\"}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.notes);
    try expectEqualStrings("", out.problems);
    try expectEqual(1, std.mem.count(u8, out.header, "typedef struct t_Path {"));
    try expectEqual(1, std.mem.count(u8, out.header, "typedef struct t_Paths {"));
    try expectEqual(1, std.mem.count(u8, out.header, "typedef uint32_t t_Kind;"));
    try out.has("/* Home params */\ntypedef t_Path t_Home_params;");
    try out.has("/* Home \"go\" payload */\ntypedef t_Path t_Home_go_payload;");
    try out.has("typedef t_Paths t_Op_Run_request;");
    try out.has("typedef t_Paths t_Op_Run_result;");
    try out.has(
        \\typedef struct t_Paths {
        \\    const t_Path *all;
        \\    size_t all_len;
        \\    t_Path first;
        \\    const char *name;
        \\    t_Kind kind;
        \\    uint8_t has_other;
        \\    t_Kind other;
        \\} t_Paths;
    );
    // A struct is declared after the structs it holds.
    const held = std.mem.indexOf(u8, out.header, "typedef struct t_Path {").?;
    try expect(held < std.mem.indexOf(u8, out.header, "typedef struct t_Paths {").?);
    try out.lacks("Unused");
    try out.zigHas("pub const Home_params = Path;");
    try expectEqual(4, std.mem.count(u8, out.zig, ", .layout = &layouts.Path"));
}

/// A schema without a C type, and why it has none.
const Case = struct {
    schema: []const u8,
    why: []const u8,
    /// Whether it has a C type as a property of an object.
    only_as_a_whole: bool = false,
};

fn property(comptime schema: []const u8, comptime why: []const u8) Case {
    return .{
        .schema = "{'type': 'object', 'properties': {'a': " ++ schema ++ "}}",
        .why = "Op.Run request.a: " ++ why,
    };
}

fn whole(comptime schema: []const u8, comptime why: []const u8) Case {
    return .{ .schema = schema, .why = why };
}

test "a schema without a C type crosses as JSON text, as a whole" {
    const strings = "{'type': 'array', 'items': {'type': 'string'}}";
    const cases = [_]Case{
        property("{'anyOf': [{'type': 'string'}]}", "'anyOf' has no C type"),
        property("{'const': 1}", "'const' has no C type"),
        property("{}", "a schema without a type has no C type"),
        property("{'properties': {'b': {'type': 'string'}}}", "a schema without a type has no C type"),
        property("{'type': ['string', 'integer']}", "more than one type has no C type"),
        property("{'type': 'null'}", "only null has no C type"),
        property("{'enum': [1, 2]}", "an enum of other values than strings has no C type"),
        property("{'type': 'integer', 'enum': ['x']}", "an enum of other values than strings has no C type"),
        property("{'enum': [null]}", "an enum without strings has no C type"),
        property("{'enum': ['x', 'x']}", "an enum that names 'x' twice has no C type"),
        property("{'enum': ['']}", "an empty enum string has no C name"),
        property("{'type': 'array'}", "an array without 'items' has no C type"),
        property("{'type': 'array', 'items': " ++ strings ++ "}", "an array of arrays has no C type"),
        property(
            "{'type': 'array', 'items': {'type': ['string', 'null']}}",
            "an array of items that may be null has no C type",
        ),
        property("{'type': 'object'}", "an object without 'properties' has no C type"),
        whole(
            "{'type': 'object', 'additionalProperties': {'type': 'string'}, 'properties': {'a': {'type': 'string'}}}",
            "Op.Run request: 'additionalProperties' as a schema has no C type",
        ),
        whole(
            "{'type': 'object', 'propertyNames': {'minLength': 1}, 'properties': {'a': {'type': 'string'}}}",
            "Op.Run request: 'propertyNames' has no C type",
        ),
        whole(
            "{'type': 'object', 'properties': {'default': {'type': 'string'}}}",
            "Op.Run request: the property 'default' has no C name",
        ),
        whole(
            "{'type': 'object', 'properties': {'1st': {'type': 'string'}}}",
            "Op.Run request: the property '1st' has no C name",
        ),
        whole(
            "{'type': 'object', 'properties': {'a-b': {'type': 'string'}, 'a_b': {'type': 'string'}}}",
            "Op.Run request: the properties 'a-b' and 'a_b' both need the C name a_b",
        ),
        whole(
            "{'type': 'object', 'properties': {'a': " ++ strings ++ ", 'a_len': {'type': 'integer'}}}",
            "Op.Run request: the properties 'a' and 'a_len' both need the C name a_len",
        ),
        whole(
            "{'type': 'object', 'properties': {'has_a': {'type': 'integer'}, 'a': {'type': 'integer'}}}",
            "Op.Run request: the properties 'has_a' and 'a' both need the C name has_a",
        ),
        .{ .schema = strings, .why = "Op.Run request: is not an object", .only_as_a_whole = true },
        .{ .schema = "{'type': 'string'}", .why = "Op.Run request: is not an object", .only_as_a_whole = true },
        .{
            .schema = "{'type': ['object', 'null'], 'properties': {'a': {'type': 'string'}}}",
            .why = "Op.Run request: may be null as a whole",
            .only_as_a_whole = true,
        },
        .{ .schema = "{'$ref': '#/$defs/Name'}", .why = "Op.Run request: is not an object", .only_as_a_whole = true },
        whole("{'$ref': '#/$defs/Loop'}", "$defs.Loop.next: $defs.Loop refers to itself, which has no C type"),
        whole("{'$ref': '#/$defs/Bad'}", "$defs.Bad.x: 'anyOf' has no C type"),
        whole(
            "{'$ref': '#/$defs/Ok/properties/a'}",
            "Op.Run request: a $ref to #/$defs/Ok/properties/a has no C type, only one to #/$defs/Name has",
        ),
        whole(
            "{'$ref': '#/$defs/Ok', 'required': ['a']}",
            "Op.Run request: a $ref beside other keywords has no C type",
        ),
    };
    var scratch: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    for (cases) |case| {
        var out = try generate(.{
            .defs =
            \\{"Loop": {"type": "object", "properties": {"next": {"$ref": "#/$defs/Loop"}}},
            \\ "Bad": {"type": "object", "properties": {
            \\   "ok": {"type": "object", "properties": {"n": {"type": "integer"}}},
            \\   "x": {"anyOf": [{"type": "string"}]}}},
            \\ "Name": {"type": "string"},
            \\ "Ok": {"type": "object", "properties": {
            \\   "a": {"type": "object", "properties": {"n": {"type": "integer"}}}}}}
            ,
            .request = case.schema,
            // The same schema where it is nested: the whole value is JSON text.
            .result = try a.print(
                "{{'type': 'object', 'properties': {{" ++
                    "'before': {{'type': 'object', 'properties': {{'n': {{'type': 'integer'}}}}}}, 'it': {s}}}}}",
                .{case.schema},
            ),
        });
        defer out.deinit();
        errdefer std.debug.print("for {s}\n", .{case.schema});
        try expectEqualStrings("", out.problems);
        try out.hasNote(case.why);
        try out.has(try a.print("T_OP_Op_Run = 0, /* payload: JSON text ({s}); subject: NULL; result: ", .{case.why}));
        try out.lacks("t_Op_Run_request");
        // Nothing is left of a struct that was planned before the schema turned out to have none.
        try out.lacks("t_Loop");
        try out.lacks("t_Bad");
        if (case.only_as_a_whole) {
            try out.has("} t_Op_Run_result;");
        } else {
            try out.lacks("t_Op_Run_result");
            try expect(std.mem.indexOf(u8, out.zig, "layouts.Op_Run") == null);
        }
    }
}

test "a payload without a C type is listed with its reason" {
    var out = try generate(.{ .payload = "{'properties': {'any': {'type': ['string', 'integer']}}}" });
    defer out.deinit();
    try out.has(
        \\/* Payloads that are JSON text:
        \\ * Home "go" (Home "go" payload.any: more than one type has no C type)
        \\ */
    );
    try out.has(" * payloads of actions: 0 as structs, 1 as JSON text because of their schema, 0 without a schema\n");
}

test "names that are not C identifiers get one, and the header says which" {
    var out = try generate(.{
        .defs = "{'Line-Range': {'type': 'object', 'properties': {" ++
            "'from-line': {'type': 'integer'}, 'type': {'enum': ['a b', 'c.d']}}}}",
        .payload = "{'$ref': '#/$defs/Line-Range'}",
        .actions = ", 'menu': .{ .do = 'File.Menu' }",
        .views = ", 'File.Menu': .{ .kind = 'menu', .params = {'properties': {'p': {'type': 'string'}}}, " ++
            ".actions = {'file.open': .{ .do = 'back', .payload = {'properties': {'p': {'type': 'string'}}} }} }",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has(
        \\/* $defs.Line-Range */
        \\typedef struct t_Line_Range {
        \\    uint8_t has_from_line;
        \\    int64_t from_line;
        \\    uint8_t has_type;
        \\    t_Line_Range_type type;
        \\} t_Line_Range;
    );
    try out.has("    T_Line_Range_type_a_b = 0,\n    T_Line_Range_type_c_d = 1,\n");
    try out.has("T_VIEW_File_Menu = 1, /* params: t_File_Menu_params; view model: NULL */");
    try out.has("/* File.Menu 'file.open' payload */\ntypedef struct t_File_Menu_file_open_payload {");
    try out.has("T_OP_Op_Run = 0,");
    // In Zig a field keeps the C name, and the layout the name in JSON.
    try out.zigHas("        has_type: u8 = 0,\n        type: Line_Range_type = undefined,\n");
    try out.zigHas(".{ .name = \"from-line\", .type = .integer, .offset = @offsetOf(c.Line_Range, \"from_line\")");
}

test "two schemas that need the same C name fail the generation" {
    const one = "{'type': 'object', 'properties': {'a': {'type': 'string'}}}";
    const cases = [_]struct { Machine, []const u8 }{
        .{
            .{
                .defs = "{'Home_params': " ++ one ++ "}",
                .params = "{'properties': {'b': {'type': 'string'}}}",
                .payload = "{'$ref': '#/$defs/Home_params'}",
            },
            "Home params and $defs.Home_params both make the C type Home_params",
        },
        .{
            .{
                .defs = "{'A': {'type': 'object', 'properties': {'b': " ++ one ++ "}}, 'A_b': " ++ one ++ "}",
                .request = "{'$ref': '#/$defs/A'}",
                .result = "{'$ref': '#/$defs/A_b'}",
            },
            "$defs.A.b and $defs.A_b both make the C type A_b",
        },
        .{
            .{ .request = "{'type': 'object', 'properties': {'k': {'enum': ['a-b', 'a_b']}}}" },
            "Op.Run request.k and Op.Run request.k both make the C name T_Op_Run_request_k_a_b",
        },
        .{
            .{ .defs = "{'event': " ++ one ++ "}", .request = "{'$ref': '#/$defs/event'}" },
            "the ABI and $defs.event both make the C name t_event",
        },
        .{
            .{ .error_data = "{'UNDECLARED': {}}" },
            "the ABI and UNDECLARED both make the C name T_ERROR_UNDECLARED",
        },
        .{
            .{
                .defs = "{'E_A_data': " ++ one ++ "}",
                .request = "{'$ref': '#/$defs/E_A_data'}",
                .error_data = "{'E.A': " ++ one ++ "}",
            },
            "$defs.E_A_data and E.A data both make the C type E_A_data",
        },
    };
    for (cases) |case| {
        var out = try generate(case[0]);
        defer out.deinit();
        try expectEqualStrings(case[1], out.problems);
    }
}

test "the prefix is a C identifier" {
    for ([_][]const u8{ "", "9lives", "a-b", "int" }) |prefix| {
        var out = try generateFor(.{}, prefix);
        defer out.deinit();
        try expect(std.mem.indexOf(u8, out.problems, "is not a C identifier") != null);
    }
    var out = try generateFor(.{ .params = "{'properties': {'p': {'type': 'string'}}}" }, "my_App");
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("#ifndef MY_APP_UIM_H\n");
    try out.has("typedef struct my_App_Home_params {");
    try out.has("MY_APP_VIEW_Home = 0, /* params: my_App_Home_params; view model: NULL */");
    try out.has("void my_App_send(my_App_core *core, uint64_t revision, uint32_t view_id, const char *action,");
    try out.lacks("$p");
    try out.lacks("$P");
}

test "the data of an error is a struct, selected by an error id" {
    var out = try generate(.{
        .defs = "{'Conflict': {'type': 'object', 'properties': " ++
            "{'files': {'type': 'array', 'items': {'type': 'string'}}}}}",
        .error_data = "{'Git.MergeConflict': {'$ref': '#/$defs/Conflict'}, 'Git.Odd': {'type': 'string'}}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings("Git.Odd data: is not an object", out.notes);
    try out.has(" * data of errors: 1 as structs, 1 as JSON text because of their schema, 0 without a schema\n");
    try out.has("    T_ERROR_UNDECLARED = 0, /* data: JSON text */\n");
    try out.has("    T_ERROR_Git_MergeConflict = 1, /* data: t_Git_MergeConflict_data */\n");
    try out.has("    T_ERROR_Git_Odd = 2, /* data: JSON text (Git.Odd data: is not an object) */\n");
    try out.has("typedef t_Conflict t_Git_MergeConflict_data;\n");
    try out.zigHas(".{ .name = \"Git.MergeConflict\", .schema = .{ .json = ");
    try out.zigHas(", .layout = &layouts.Conflict");
}

test "view models, list items, subjects, notifications and form fields are structs too" {
    var out = try generate(.{
        .defs = "{'Path': {'type': 'object', 'required': ['path'], 'properties': {'path': {'type': 'string'}}}}",
        .view_model = "{'properties': {'title': {'type': 'string'}}}",
        .lists = "{'rows': {'$ref': '#/$defs/Path'}, 'odd': {'type': 'string'}}",
        .subject = "{'$ref': '#/$defs/Path'}",
        .notifications = "{'moved': {'$ref': '#/$defs/Path'}, 'any': {}}",
        .forms = "{'F': {'properties': {'name': {'type': 'string'}}}}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings(
        "Home \"odd\" item: is not an object\nnotification \"any\" data: a schema without a type has no C type",
        out.notes,
    );
    try out.has(" * view models: 1 as structs, 0 as JSON text because of their schema, 0 without a schema\n");
    try out.has(" * items of lists: 1 as structs, 1 as JSON text because of their schema, 0 without a schema\n");
    try out.has(" * subjects of effects: 1 as structs, 0 as JSON text because of their schema, 0 without a schema\n");
    try out.has(" * data of notifications: 1 as structs, 1 as JSON text because of their schema, 0 without a schema\n");
    try out.has(" * fields of forms: 1 as structs, 0 as JSON text because of their schema, 0 without a schema\n");
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: t_Home_view_model */");
    try out.has("T_OP_Op_Run = 0, /* payload: JSON text; subject: t_Op_Run_subject; result: JSON text */");
    try out.has("/* The lists of t_slice, by view, and what their items are:\n" ++
        " *   Home \"rows\": t_Home_rows_item\n" ++
        " *   Home \"odd\": JSON text (Home \"odd\" item: is not an object) */");
    try out.has("/* The kinds of t_notify, and what its `data` points to:\n" ++
        " *   \"moved\": t_notification_moved\n" ++
        " *   \"any\": JSON text (notification \"any\" data: a schema without a type has no C type) */");
    try out.has("/* The forms of t_edit, and what its `fields` point to:\n *   F: t_F_fields */");
    try out.has("typedef struct t_Home_view_model {");
    try out.has("typedef t_Path t_Home_rows_item;");
    try out.has("typedef t_Path t_Op_Run_subject;");
    try out.has("typedef t_Path t_notification_moved;");
    try out.has("typedef struct t_F_fields {");
    try out.has("typedef struct t_window {");
    try out.has("t_window *t_slice(t_core *core, uint64_t revision, const char *list, uint32_t offset, " ++
        "uint32_t limit);");
    try out.zigHas(".view_model = .{ .json = ");
    try out.zigHas(".lists = &.{");
    try out.zigHas(".subject = .{ .json = ");
    try out.zigHas(".notifications = &.{");
    try out.zigHas(".form_fields = &.{");
}

test "without these schemas there is nothing to pass" {
    var out = try generate(.{});
    defer out.deinit();
    try expectEqualStrings("", out.notes);
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: NULL */");
    try out.has("T_OP_Op_Run = 0, /* payload: JSON text; subject: NULL; result: JSON text */");
    try out.has("/* The lists of t_slice, by view, and what their items are: the views have no lists */");
    try out.has("/* The kinds of t_notify, and what its `data` points to: the machine declares no " ++
        "notifications, so every kind is refused */");
    try out.has("/* The forms of t_edit, and what its `fields` point to:\n *   F: NULL */");
}
