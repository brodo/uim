//! The C structs `uim-gen` makes of a machine's types: what it calls them,
//! how each kind of field is held, and what it refuses.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compiler = @import("compiler");
const gen = compiler.gen;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What `uim-gen` makes of a machine: the header for the prefix `t`, the
/// Zig source, and the problems.
const Output = struct {
    arena: std.heap.ArenaAllocator,
    header: []const u8 = "",
    zig: []const u8 = "",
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
        "$ = any\nstruct State {{ forms: Forms }}\nstruct Forms {{ F: ?Form }}\nstruct Form {{ valid: bool }}\n{s}",
        .{machine.types},
    );

    var diags: gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    var header: std.Io.Writer.Allocating = .init(a);
    var zig: std.Io.Writer.Allocating = .init(a);
    const source: gen.Source = .{ .machine = text, .types = types, .name = "test.ziggy" };
    const failed: ?gen.Error = blk: {
        gen.generateHeader(gpa, source, prefix, &header.writer, &diags) catch |e| break :blk e;
        gen.generate(gpa, source, &zig.writer, &diags) catch |e| break :blk e;
        break :blk null;
    };
    out.header = header.written();
    out.zig = zig.written();
    out.problems = try std.mem.join(a, "\n", diags.messages.items);
    if (failed) |e| if (e != error.InvalidMachine) return e;
    return out;
}

test "every kind of field" {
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
        \\    labels: {:}bytes,
        \\    sizes: ?{:}int,
        \\    deeps: {:}Deep,
        \\    kinds: {:}Kind,
        \\    next: ?Request,
        \\    all: []Request,
        \\}
        \\union Kind { a, b_c }
        \\struct Inner { deep: ?[]Deep }
        \\struct Deep { x: bool }
        ,
        .request = "Request",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    // Every struct is declared before any is defined, so one can point to another.
    try out.has(
        \\typedef struct t_Inner t_Inner;
        \\typedef struct t_Deep t_Deep;
        \\typedef struct t_Request t_Request;
        \\typedef struct t_bytes_entry t_bytes_entry;
        \\typedef struct t_int_entry t_int_entry;
        \\typedef struct t_Deep_entry t_Deep_entry;
        \\typedef struct t_Kind_entry t_Kind_entry;
        \\
        \\typedef uint32_t t_Kind;
        \\enum {
        \\    T_Kind_a = 0,
        \\    T_Kind_b_c = 1,
        \\};
        \\
        \\struct t_Inner {
        \\    uint8_t has_deep;
        \\    const t_Deep *deep;
        \\    size_t deep_len;
        \\};
        \\
        \\struct t_Deep {
        \\    uint8_t x;
        \\};
        \\
        \\struct t_Request {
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
        \\    const t_bytes_entry *labels;
        \\    size_t labels_len;
        \\    uint8_t has_sizes;
        \\    const t_int_entry *sizes;
        \\    size_t sizes_len;
        \\    const t_Deep_entry *deeps;
        \\    size_t deeps_len;
        \\    const t_Kind_entry *kinds;
        \\    size_t kinds_len;
        \\    const t_Request *next; /* NULL if absent */
        \\    const t_Request *all;
        \\    size_t all_len;
        \\};
        \\
        \\/* An entry of a map. */
        \\struct t_bytes_entry {
        \\    const char *key;
        \\    const char *value;
        \\};
        \\
        \\/* An entry of a map. */
        \\struct t_int_entry {
        \\    const char *key;
        \\    int64_t value;
        \\};
        \\
        \\/* An entry of a map. */
        \\struct t_Deep_entry {
        \\    const char *key;
        \\    t_Deep value;
        \\};
        \\
        \\/* An entry of a map. */
        \\struct t_Kind_entry {
        \\    const char *key;
        \\    t_Kind value;
        \\};
        \\
    );
    try out.has("T_OP_Op_Run = 0, /* payload: t_Request; subject: NULL; result: NULL */");

    // The Zig side: the same structs, and the type that names its struct.
    try out.zigHas("pub const Request = extern struct {\n        /// a name\n        /// constraint: minLength 1\n" ++
        "        name: ?[*:0]const u8,\n");
    try out.zigHas("        has_maybe: u8 = 0,\n        maybe: ?[*:0]const u8 = null,\n");
    try out.zigHas("        has_optList: u8 = 0,\n        optList: ?[*]const ?[*:0]const u8 = null,\n");
    try out.zigHas("        optList_len: usize = 0,\n");
    try out.zigHas("        kind: u32,\n        list: ?[*]const f64,\n        list_len: usize,\n");
    try out.zigHas("        inner: c.Inner,\n");
    try out.zigHas("        has_optInner: u8 = 0,\n        optInner: c.Deep = undefined,\n");
    try out.zigHas("        labels: ?[*]const cabi.Entry(?[*:0]const u8),\n        labels_len: usize,\n");
    try out.zigHas("        sizes: ?[*]const cabi.Entry(i64) = null,\n        sizes_len: usize = 0,\n");
    try out.zigHas("        deeps: ?[*]const cabi.Entry(c.Deep),\n");
    try out.zigHas("        kinds: ?[*]const cabi.Entry(u32),\n");
    try out.zigHas("        next: ?*const c.Request = null,\n        all: ?[*]const c.Request,\n");
    try out.zigHas("        next: ?*const types.Request = null,\n");
    try out.zigHas("        pub const C = c.Request;\n");
}

test "without a type there is nothing to pass" {
    var out = try generate(.{});
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: NULL */");
    try out.has("T_OP_Op_Run = 0, /* payload: NULL; subject: NULL; result: NULL */");
    try out.has("    T_ERROR_UNDECLARED = 0, /* data: NULL */\n");
    try out.has("/* The payloads of t_send, by view and action, and what they point to: no action takes a payload */");
    try out.has("/* The lists of t_slice, by view, and what their items are: the views have no lists */");
    try out.has("/* The actions: `action` of t_send, and the `actions` of t_shown. */\nenum {\n    T_ACTION_go = 0,\n};");
    try out.has("/* The forms: `form` of t_edit, and what its `fields` point to. */\n" ++
        "enum {\n    T_FORM_F = 0, /* fields: NULL */\n};");
    // C has no enum without constants.
    try out.has("/* The notification kinds: `kind` of t_notify, and what its `data` points to. " ++
        "None: the machine declares no notifications. */");
    try out.has("/* The lists: `list` of t_slice. None: the views have no lists. */");
    try out.lacks("JSON");
}

test "a struct is named as its type, and defined once, after the structs it holds" {
    var out = try generate(.{
        .types =
        \\struct Paths {
        \\    all: []Path,
        \\    first: Path,
        \\    /// which
        \\    kind: Kind,
        \\    other: ?Kind,
        \\}
        \\struct Path { path: ?bytes }
        \\union Kind { a, b }
        \\struct Unused { x: {:}float }
        ,
        .params = "Path",
        .payload = "Path",
        .request = "Paths",
        .result = "Paths",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try expectEqual(1, std.mem.count(u8, out.header, "struct t_Path {"));
    try expectEqual(1, std.mem.count(u8, out.header, "struct t_Paths {"));
    try expectEqual(1, std.mem.count(u8, out.header, "typedef uint32_t t_Kind;"));
    try out.has("T_VIEW_Home = 0, /* params: t_Path; view model: NULL */");
    try out.has("/* The payloads of t_send, by view and action, and what they point to:\n *   Home 'go': t_Path */");
    try out.has("T_OP_Op_Run = 0, /* payload: t_Paths; subject: NULL; result: t_Paths */");
    try out.has(
        \\struct t_Paths {
        \\    const t_Path *all;
        \\    size_t all_len;
        \\    t_Path first;
        \\    /* which */
        \\    t_Kind kind;
        \\    uint8_t has_other;
        \\    t_Kind other;
        \\};
    );
    const held = std.mem.indexOf(u8, out.header, "struct t_Path {").?;
    try expect(held < std.mem.indexOf(u8, out.header, "struct t_Paths {").?);
    // Types no value of the ABI has are not declared: the state, and what no slot names.
    try out.lacks("Unused");
    try out.lacks("t_State");
    try out.lacks("float_entry");
    // The Zig side has the struct of every type.
    try out.zigHas("pub const Unused = extern struct {\n        x: ?[*]const cabi.Entry(f64),\n");
    try out.zigHas("pub const State = extern struct {");
}

test "a union without data and a struct without fields, as a whole value" {
    var out = try generate(.{
        .types = "union Kind { a, b }\nstruct Nothing {}\nstruct Holder { nothing: Nothing }",
        .request = "Kind",
        .result = "Nothing",
        .subject = "Holder",
        .lists = "{'kinds': 'Kind'}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("T_OP_Op_Run = 0, /* payload: t_Kind, an enum; subject: t_Holder; result: NULL */");
    try out.has(" *   Home 'kinds': t_Kind, an enum */");
    try out.has("struct t_Nothing {\n    uint8_t unused; /* C has no struct without fields */\n};");
    try out.zigHas("pub const Nothing = extern struct {\n        unused: u8 = 0,\n    };");
}

test "what has no C name fails the generation" {
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "struct Bad { default: bytes }", "Bad.default: the field has no C name" },
        .{ "struct Bad { a: []bytes, a_len: int }", "Bad: the fields a and a_len both need the C name a_len" },
        .{ "struct Bad { has_a: int, a: ?int }", "Bad: the fields has_a and a both need the C name has_a" },
        .{ "struct Bad { a_len: int, a: {:}int }", "Bad: the fields a_len and a both need the C name a_len" },
    };
    for (cases) |case| {
        var out = try generate(.{ .types = case[0], .request = "Bad" });
        defer out.deinit();
        try expectEqualStrings(case[1], out.problems);
    }
    // A field that only the state has needs no C name: the header leaves its struct out.
    var out = try generate(.{ .types = "struct Unused { default: bytes }" });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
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
    try out.has("    T_ACTION_go = 0,\n    T_ACTION_menu = 1,\n    T_ACTION_file_open = 2,\n");
    try out.has(" *   File.Menu 'file.open': t_P");
    try out.zigHas("        has_type: u8 = 0,\n        type: u32 = 0,\n");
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
        .{
            .{ .types = "struct int_entry { a: {:}int }", .request = "int_entry" },
            "the type int_entry and the entries of a map both make the C name t_int_entry",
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
    try out.has("struct my_App_P {");
    try out.has("MY_APP_VIEW_Home = 0, /* params: my_App_P; view model: NULL */");
    try out.has("void my_App_send(my_App_core *core, uint64_t revision, uint32_t view_id, uint32_t action,");
    try out.has("    const uint32_t *actions; /* the MY_APP_ACTION_ constants of the available actions */");
    try out.has("    MY_APP_ACTION_go = 0,\n");
    try out.lacks("$p");
    try out.lacks("$P");
}

test "the data of an error is selected by an error id" {
    var out = try generate(.{
        .types = "struct Conflict { files: ?[]bytes }\nunion Kind { a, b }",
        .error_data = "{'Git.MergeConflict': 'Conflict', 'Git.Odd': 'Kind'}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("    T_ERROR_UNDECLARED = 0, /* data: NULL */\n");
    try out.has("    T_ERROR_Git_MergeConflict = 1, /* data: t_Conflict */\n");
    try out.has("    T_ERROR_Git_Odd = 2, /* data: t_Kind, an enum */\n");
    try out.zigHas(".{ .name = \"Git.MergeConflict\", .schema = .{ .type = ");
}

test "view models, list items, subjects, notifications and form fields are structs too" {
    var out = try generate(.{
        .types =
        \\struct Path { path: bytes }
        \\struct Model { title: ?bytes }
        \\struct Fields { name: ?bytes }
        \\struct Loose { value: {:}bytes }
        ,
        .view_model = "Model",
        .lists = "{'rows': 'Path'}",
        .subject = "Path",
        .notifications = "{'moved': 'Path', 'any': 'Loose'}",
        .forms = "{'F': 'Fields'}",
    });
    defer out.deinit();
    try expectEqualStrings("", out.problems);
    try out.has("T_VIEW_Home = 0, /* params: NULL; view model: t_Model */");
    try out.has("T_OP_Op_Run = 0, /* payload: NULL; subject: t_Path; result: NULL */");
    try out.has("/* The lists of t_slice, by view, and what their items are:\n *   Home 'rows': t_Path */");
    try out.has("    T_NOTIFICATION_moved = 0, /* data: t_Path */\n    T_NOTIFICATION_any = 1, /* data: t_Loose */\n");
    try out.has("    T_FORM_F = 0, /* fields: t_Fields */\n");
    try out.has("/* The lists: `list` of t_slice. */\nenum {\n    T_LIST_rows = 0,\n};");
    try out.has("typedef struct t_window {");
    try out.has("t_window *t_slice(t_core *core, uint64_t revision, uint32_t list, uint32_t offset, " ++
        "uint32_t limit);");
    try out.has("void t_edit(t_core *core, uint64_t revision, uint32_t form, const void *fields);");
    try out.has("void t_notify(t_core *core, uint32_t kind, const void *data);");
    try out.zigHas(".view_model = .{ .type = ");
    try out.zigHas(".lists = &.{");
    try out.zigHas(".subject = .{ .type = ");
    try out.zigHas(".notifications = &.{");
    try out.zigHas(".form_fields = &.{");
}
