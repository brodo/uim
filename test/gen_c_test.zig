//! Which types `uim-gen` makes C structs of, what it calls them, and what
//! it says about the others.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const gen = uim.gen;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What `uim-gen` makes of a machine: the header for the prefix `t`, the
/// notes about values that stay JSON text, and the problems.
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

/// A machine with one view, `Home`, and one operation, `Op.Run`, and its
/// types. In each part `'` stands for `"`; a type is named by its name.
const Machine = struct {
    /// The types besides the state's, in Ziggy schema.
    types: []const u8 = "",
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
        \\.format = "ui-machine/1", .start = "Home", .state = "State",
        \\.views = {{ "Home": .{{ .kind = "main", {s} {s} {s} .actions = {{
        \\  "go": .{{ .do = "Op.Run", {s} }} {s} }} }} {s} }},
        \\.operations = {{ "Op.Run": .{{ .then = "stay", {s} {s} {s} }} }},
        \\.errors = {{"*": "stay"}},
        \\.errorData = {s},
        \\.notifications = {s},
        \\.forms = {s}
    , .{
        if (machine.params) |s| try a.print(".params = '{s}',", .{s}) else "",
        if (machine.view_model) |s| try a.print(".viewModel = '{s}',", .{s}) else "",
        if (machine.lists) |s| try a.print(".lists = {s},", .{s}) else "",
        if (machine.payload) |s| try a.print(".payload = '{s}',", .{s}) else "",
        machine.actions,
        machine.views,
        if (machine.request) |s| try a.print(".request = '{s}',", .{s}) else "",
        if (machine.result) |s| try a.print(".result = '{s}',", .{s}) else "",
        if (machine.subject) |s| try a.print(".subject = '{s}',", .{s}) else "",
        machine.error_data,
        machine.notifications,
        machine.forms,
    }));
    const types = try a.print(
        "$ = any\nstruct State {{ forms: Forms }}\nstruct Forms {{ F: ?{{:}}any }}\n{s}",
        .{machine.types},
    );

    var diags: gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var notes: gen.Diagnostics = .init(gpa);
    defer notes.deinit();
    var header: std.Io.Writer.Allocating = .init(a);
    var zig: std.Io.Writer.Allocating = .init(a);
    const source: gen.Source = .{ .machine = text, .types = types, .name = "test.ziggy" };
    const failed: ?gen.Error = blk: {
        gen.generateHeader(gpa, source, prefix, &header.writer, &diags, &notes) catch |e| break :blk e;
        gen.generate(gpa, source, &zig.writer, &diags) catch |e| break :blk e;
        break :blk null;
    };
    out.header = header.written();
    out.zig = zig.written();
    out.notes = try std.mem.join(a, "\n", notes.messages.items);
    out.problems = try std.mem.join(a, "\n", diags.messages.items);
    if (failed) |e| if (e != error.InvalidMachine) return e;
    return out;
}

test "every kind of field that has a C type" {
    var out = try generate(.{
        .types =
        \\struct Request {
        \\    /// a name
        \\    /// constraint: minLength 1
        \\    name: bytes,
        \\    count: int,
        \\    ratio: float,
        \\    on: bool,
        \\    kind: Kind,
        \\    list: []float,
        \\    inner: Inner,
        \\    maybe: ?bytes,
        \\    opt: ?int,
        \\    optList: ?[]bytes,
        \\    optKind: ?Kind,
        \\    optInner: ?Deep,
        \\}
        \\union Kind { a, b_c }
        \\struct Inner { deep: ?[]Deep }
        \\struct Deep { x: bool }
        ,
        .request = "Request",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings("", out.notes);
    try out.has(
        \\typedef uint32_t t_Kind;
        \\enum {
        \\    T_Kind_a = 0,
        \\    T_Kind_b_c = 1,
        \\};
        \\
        \\typedef struct t_Deep {
        \\    uint8_t x;
        \\} t_Deep;
        \\
        \\typedef struct t_Inner {
        \\    uint8_t has_deep;
        \\    const t_Deep *deep;
        \\    size_t deep_len;
        \\} t_Inner;
        \\
        \\typedef struct t_Request {
        \\    /* a name
        \\     * constraint: minLength 1 */
        \\    const char *name;
        \\    int64_t count;
        \\    double ratio;
        \\    uint8_t on;
        \\    t_Kind kind;
        \\    const double *list;
        \\    size_t list_len;
        \\    t_Inner inner;
        \\    uint8_t has_maybe;
        \\    const char *maybe;
        \\    uint8_t has_opt;
        \\    int64_t opt;
        \\    uint8_t has_optList;
        \\    const char *const *optList;
        \\    size_t optList_len;
        \\    uint8_t has_optKind;
        \\    t_Kind optKind;
        \\    uint8_t has_optInner;
        \\    t_Deep optInner;
        \\} t_Request;
        \\
    );
    try out.has("T_OP_Op_Run = 0, /* payload: t_Request; subject: NULL; result: JSON text */");
    try out.has(" * payloads of effects: 1 as structs, 0 as JSON text because of their type, 0 without a type\n");

    // The Zig side: the same structs, and the layout the slot points to.
    try out.zigHas("pub const Request = extern struct {\n        /// a name\n        /// constraint: minLength 1\n" ++
        "        name: [*:0]const u8,\n");
    try out.zigHas("        has_maybe: u8 = 0,\n        maybe: ?[*:0]const u8 = null,\n");
    try out.zigHas("        has_optList: u8 = 0,\n        optList: ?[*]const [*:0]const u8 = null,\n");
    try out.zigHas("        optList_len: usize = 0,\n");
    try out.zigHas("        list: ?[*]const f64,\n        list_len: usize,\n        inner: c.Inner,\n");
    try out.zigHas("pub const Kind = enum(u32) {\n        a,\n        b_c,\n    };");
    try out.zigHas(", .layout = &layouts.Request");
}

test "without a type: no params, no payload, and JSON text for an effect" {
    var out = try generate(.{});
    defer out.deinit();
    try expectEqualStrings("", out.notes);
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: NULL */");
    try out.has("T_OP_Op_Run = 0, /* payload: JSON text; subject: NULL; result: JSON text */");
    try out.has(" * params of views: 0 as structs, 0 as JSON text because of their type, 1 without a type\n");
    try out.has(" * payloads of actions: 0 as structs, 0 as JSON text because of their type, 1 without a type\n");
    try out.has("/* The payloads of t_send, by view and action, and what they point to: no action takes a payload */");
    try expect(std.mem.indexOf(u8, out.zig, ".layout") == null);
}

test "a struct is named as its type, and declared once, after the types it holds" {
    var out = try generate(.{
        .types =
        \\struct Path { path: ?bytes }
        \\union Kind { a, b }
        \\struct Paths {
        \\    all: []Path,
        \\    first: Path,
        \\    /// which
        \\    kind: Kind,
        \\    other: ?Kind,
        \\}
        \\struct Unused { x: any }
        ,
        .params = "Path",
        .payload = "Path",
        .request = "Paths",
        .result = "Paths",
    });
    defer out.deinit();
    try expectEqualStrings("", out.notes);
    try expectEqualStrings("", out.problems);
    try expectEqual(1, std.mem.count(u8, out.header, "typedef struct t_Path {"));
    try expectEqual(1, std.mem.count(u8, out.header, "typedef struct t_Paths {"));
    try expectEqual(1, std.mem.count(u8, out.header, "typedef uint32_t t_Kind;"));
    try out.has("T_VIEW_Home = 0, /* params: t_Path; view model: NULL */");
    try out.has("/* The payloads of t_send, by view and action, and what they point to:\n *   Home 'go': t_Path */");
    try out.has("T_OP_Op_Run = 0, /* payload: t_Paths; subject: NULL; result: t_Paths */");
    try out.has(
        \\typedef struct t_Paths {
        \\    const t_Path *all;
        \\    size_t all_len;
        \\    t_Path first;
        \\    /* which */
        \\    t_Kind kind;
        \\    uint8_t has_other;
        \\    t_Kind other;
        \\} t_Paths;
    );
    const held = std.mem.indexOf(u8, out.header, "typedef struct t_Path {").?;
    try expect(held < std.mem.indexOf(u8, out.header, "typedef struct t_Paths {").?);
    // Types no value of the ABI has are not declared: the state, and what no slot names.
    try out.lacks("Unused");
    try out.lacks("t_State");
    try expectEqual(4, std.mem.count(u8, out.zig, ", .layout = &layouts.Path"));
}

/// A type `Bad` without a C type, and why it has none.
const Case = struct {
    types: []const u8,
    why: []const u8,
    /// Whether it has a C type as a field of a struct.
    only_as_a_whole: bool = false,
};

test "a type without a C type crosses as JSON text, as a whole" {
    const cases = [_]Case{
        .{ .types = "struct Bad { a: any }", .why = "Bad.a: any has no C type" },
        .{ .types = "struct Bad { a: {:}bytes }", .why = "Bad.a: {:} has no C type" },
        .{ .types = "struct Bad { a: [][]bytes }", .why = "Bad.a: an array of arrays has no C type" },
        .{ .types = "struct Bad { a: []?bytes }", .why = "Bad.a: an array of items that may be null has no C type" },
        .{ .types = "struct Bad { default: bytes }", .why = "Bad.default: the field has no C name" },
        .{
            .types = "struct Bad { a: []bytes, a_len: int }",
            .why = "Bad: the fields a and a_len both need the C name a_len",
        },
        .{
            .types = "struct Bad { has_a: int, a: ?int }",
            .why = "Bad: the fields has_a and a both need the C name has_a",
        },
        .{ .types = "struct Bad { next: ?Bad }", .why = "Bad holds itself, which has no C type" },
        .{ .types = "struct Bad { deep: Deeper }\nstruct Deeper { x: any }", .why = "Deeper.x: any has no C type" },
        .{ .types = "union Bad { a, b }", .why = "Bad is a union, not a struct", .only_as_a_whole = true },
    };
    var scratch: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    for (cases) |case| {
        var out = try generate(.{
            // The same type where it is nested: the whole value is JSON text.
            .types = try a.print(
                "{s}\nstruct Outer {{ before: Okay, it: Bad }}\nstruct Okay {{ n: ?int }}",
                .{case.types},
            ),
            .request = "Bad",
            .result = "Outer",
        });
        defer out.deinit();
        errdefer std.debug.print("for {s}\n", .{case.types});
        try expectEqualStrings("", out.problems);
        try out.hasNote(try a.print("Op.Run request: {s}", .{case.why}));
        const line = "T_OP_Op_Run = 0, /* payload: JSON text (Op.Run request: {s}); subject: NULL; result: ";
        try out.has(try a.print(line, .{case.why}));
        if (case.only_as_a_whole) {
            try out.has("} t_Outer;");
        } else {
            try out.lacks("t_Bad");
            try out.lacks("t_Outer");
            // Nothing is left of a struct planned before the type turned out to have none.
            try out.lacks("t_Okay");
            try expect(std.mem.indexOf(u8, out.zig, "layouts.Outer") == null);
        }
    }
}

test "a payload without a C type is listed with its reason" {
    var out = try generate(.{ .types = "struct Loose { value: any }", .payload = "Loose" });
    defer out.deinit();
    try out.has("/* The payloads of t_send, by view and action, and what they point to:\n" ++
        " *   Home 'go': JSON text (Home 'go' payload: Loose.value: any has no C type) */");
    try out.has(" * payloads of actions: 0 as structs, 1 as JSON text because of their type, 0 without a type\n");
}

test "names that are not C identifiers get one" {
    var out = try generate(.{
        .types = "struct Range { from_line: ?int, type: ?Kind }\nunion Kind { a, b }\nstruct P { p: ?bytes }",
        .payload = "Range",
        .actions = ", 'menu': .{ .do = 'File.Menu' }",
        .views = ", 'File.Menu': .{ .kind = 'menu', .params = 'P', " ++
            ".actions = {'file.open': .{ .do = 'back', .payload = 'P' }} }",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("T_VIEW_File_Menu = 1, /* params: t_P; view model: NULL */");
    try out.has(" *   File.Menu 'file.open': t_P");
    try out.zigHas("        has_type: u8 = 0,\n        type: c.Kind = undefined,\n");
}

test "two things that need the same C name fail the generation" {
    const one = "struct One { a: ?bytes }";
    const cases = [_]struct { Machine, []const u8 }{
        .{
            .{ .types = "struct event { a: ?bytes }", .request = "event" },
            "the ABI and the type event both make the C name t_event",
        },
        .{
            .{ .types = one, .error_data = "{'UNDECLARED': 'One'}" },
            "the ABI and UNDECLARED both make the C name T_ERROR_UNDECLARED",
        },
        .{
            .{
                .types = "union A { b_c }\nunion A_b { c }\nstruct Both { x: A, y: A_b }",
                .request = "Both",
            },
            "the type A and the type A_b both make the C name T_A_b_c",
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
    var out = try generateFor(.{ .types = "struct P { p: ?bytes }", .params = "P" }, "my_App");
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("#ifndef MY_APP_UIM_H\n");
    try out.has("typedef struct my_App_P {");
    try out.has("MY_APP_VIEW_Home = 0, /* params: my_App_P; view model: NULL */");
    try out.has("void my_App_send(my_App_core *core, uint64_t revision, uint32_t view_id, const char *action,");
    try out.lacks("$p");
    try out.lacks("$P");
}

test "the data of an error is a struct, selected by an error id" {
    var out = try generate(.{
        .types = "struct Conflict { files: ?[]bytes }\nunion Kind { a, b }",
        .error_data = "{'Git.MergeConflict': 'Conflict', 'Git.Odd': 'Kind'}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings("Git.Odd data: Kind is a union, not a struct", out.notes);
    try out.has(" * data of errors: 1 as structs, 1 as JSON text because of their type, 0 without a type\n");
    try out.has("    T_ERROR_UNDECLARED = 0, /* data: JSON text */\n");
    try out.has("    T_ERROR_Git_MergeConflict = 1, /* data: t_Conflict */\n");
    try out.has("    T_ERROR_Git_Odd = 2, /* data: JSON text (Git.Odd data: Kind is a union, not a struct) */\n");
    try out.zigHas(".{ .name = \"Git.MergeConflict\", .schema = .{ .type = ");
    try out.zigHas(", .layout = &layouts.Conflict");
}

test "view models, list items, subjects, notifications and form fields are structs too" {
    var out = try generate(.{
        .types =
        \\struct Path { path: bytes }
        \\struct Model { title: ?bytes }
        \\struct Fields { name: ?bytes }
        \\struct Loose { value: any }
        \\union Kind { a, b }
        ,
        .view_model = "Model",
        .lists = "{'rows': 'Path', 'odd': 'Kind'}",
        .subject = "Path",
        .notifications = "{'moved': 'Path', 'any': 'Loose'}",
        .forms = "{'F': 'Fields'}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqualStrings(
        "Home \"odd\" item: Kind is a union, not a struct\nnotification \"any\" data: Loose.value: any has no C type",
        out.notes,
    );
    try out.has(" * view models: 1 as structs, 0 as JSON text because of their type, 0 without a type\n");
    try out.has(" * items of lists: 1 as structs, 1 as JSON text because of their type, 0 without a type\n");
    try out.has(" * subjects of effects: 1 as structs, 0 as JSON text because of their type, 0 without a type\n");
    try out.has(" * data of notifications: 1 as structs, 1 as JSON text because of their type, 0 without a type\n");
    try out.has(" * fields of forms: 1 as structs, 0 as JSON text because of their type, 0 without a type\n");
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: t_Model */");
    try out.has("T_OP_Op_Run = 0, /* payload: JSON text; subject: t_Path; result: JSON text */");
    try out.has("/* The lists of t_slice, by view, and what their items are:\n" ++
        " *   Home 'rows': t_Path\n" ++
        " *   Home 'odd': JSON text (Home 'odd' item: Kind is a union, not a struct) */");
    try out.has("/* The kinds of t_notify, and what its `data` points to:\n" ++
        " *   'moved': t_Path\n" ++
        " *   'any': JSON text (notification 'any' data: Loose.value: any has no C type) */");
    try out.has("/* The forms of t_edit, and what its `fields` point to:\n *   F: t_Fields */");
    try out.has("typedef struct t_window {");
    try out.has("t_window *t_slice(t_core *core, uint64_t revision, const char *list, uint32_t offset, " ++
        "uint32_t limit);");
    try out.zigHas(".view_model = .{ .type = ");
    try out.zigHas(".lists = &.{");
    try out.zigHas(".subject = .{ .type = ");
    try out.zigHas(".notifications = &.{");
    try out.zigHas(".form_fields = &.{");
}

test "without these types there is nothing to pass" {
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
