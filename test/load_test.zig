//! What the loader checks in a machine file (README.md): every case is a
//! machine with one mistake and the problem the loader reports for it. The
//! checks that need the whole machine are in check_test.zig.

const std = @import("std");
const uim = @import("uim");
const m = uim.machine;
const load = uim.load;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// A machine file with the format, `start: Home` and a live state with `ok`
/// and the form `F`; `body` adds the rest.
fn doc(comptime body: []const u8) []const u8 {
    return
    \\.format = "ui-machine/1", .start = "Home",
    \\.state = {"type": "object", "properties": {
    \\  "ok": {"type": "boolean"},
    \\  "forms": {"type": "object", "properties": {"F": {"type": "object"}}}}},
    ++ body;
}

/// A machine whose only view is Home, with `home` as the rest of that view.
fn home(comptime rest: []const u8) []const u8 {
    return doc(".views = {\"Home\": .{ .kind = \"main\"" ++ rest ++ " }}, " ++
        ".operations = {\"Op.A\": .{ .then = \"stay\" }}");
}

/// A machine whose view Home has the action `go` with `when` as its condition.
fn when(comptime condition: []const u8) []const u8 {
    return home(", .actions = {\"go\": .{ .do = \"stay\", .when = " ++ condition ++ " }}");
}

/// A machine with Home and the operation Op.A, plus `rest` at the top level.
fn with(comptime rest: []const u8) []const u8 {
    return doc(".views = {\"Home\": .{ .kind = \"main\" }}, " ++
        ".operations = {\"Op.A\": .{ .then = \"stay\" }}, " ++ rest);
}

const Case = struct { machine: []const u8, problem: []const u8 };

/// Loads every case and expects a diagnostic that contains its problem.
fn expectProblems(cases: []const Case) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var missing: usize = 0;
    for (cases) |case| {
        var diags: load.Diagnostics = .init(arena);
        const result = load.load(arena, case.machine, "test.ziggy", &diags);
        const found = for (diags.messages.items) |msg| {
            if (std.mem.indexOf(u8, msg, case.problem) != null) break true;
        } else false;
        if (result == error.InvalidMachine and found) continue;
        missing += 1;
        std.debug.print("expected the problem: {s}\n  in: {s}\n", .{ case.problem, case.machine });
        for (diags.messages.items) |msg| std.debug.print("  got: {s}\n", .{msg});
    }
    try expectEqual(0, missing);
}

fn expectTarget(expected: m.Target, actual: m.Target) !void {
    try expectEqual(expected, actual);
}

test "the structure of the file" {
    try expectProblems(&.{
        .{ .machine = "{", .problem = "test.ziggy:1:2: not valid Ziggy: unexpected end of file" },
        .{
            .machine = ".format = \"ui-machine/1\",\n.start = ]",
            .problem = "test.ziggy:2:10: not valid Ziggy: unexpected ']'",
        },
        .{ .machine = "[]", .problem = "the machine must be an object" },
        .{ .machine = with(".start = \"Home\""), .problem = "not valid Ziggy: duplicate key '.start'" },
        .{
            .machine = with(".routes = {\"R\": 1, \"R\": 2}"),
            .problem = "not valid Ziggy: duplicate key '\"R\"'",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = .main }}, .operations = {}"),
            .problem = "$.views.Home.kind: the enum literal .main is not supported; write \"main\"",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = .replace(\"Home\") }}"),
            .problem = "$.views.Home.actions.go.do: the tagged union .replace(...) is not supported",
        },
        .{
            .machine = with(".defs = {\"A\": {\"minimum\": inf}}"),
            .problem = "$.$defs.A.minimum: a number can't be nan or inf",
        },
        .{ .machine = with("\"$defs\": {}"), .problem = "not valid Ziggy" },
        .{
            .machine = ".format = \"other/1\", .start = \"quit\", .state = {}, .views = {}, " ++
                ".operations = {}",
            .problem = "$.format: must be \"ui-machine/1\"",
        },
        .{ .machine = ".format = \"ui-machine/1\"", .problem = "missing \"views\"" },
        .{ .machine = ".format = \"ui-machine/1\"", .problem = "missing \"operations\"" },
        .{ .machine = ".format = \"ui-machine/1\"", .problem = "missing \"state\"" },
        .{ .machine = ".format = \"ui-machine/1\"", .problem = "missing \"start\"" },
        .{ .machine = with(".extra = 1"), .problem = "$: unknown key \"extra\"" },
        .{ .machine = with(".routes = []"), .problem = "$.routes: must be an object" },
        .{ .machine = home(", .colour = \"red\""), .problem = "$.views.Home: unknown key \"colour\"" },
        .{
            .machine = doc(".views = {\"Home\": 1}, .operations = {}"),
            .problem = "$.views.Home: must be an object",
        },
        .{ .machine = doc(".views = {\"Home\": {}}, .operations = {}"), .problem = "missing \"kind\"" },
        .{ .machine = home(", .global = \"yes\""), .problem = "\"global\" must be true or false" },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"window\" }}, .operations = {}"),
            .problem = "\"kind\" must be main, dialog, foldout, popover or menu",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }, \"Dlg\": .{ .kind = \"dialog\" }}, " ++
                ".operations = {}"),
            .problem = "$.views.Dlg: a dialog needs at least one action, so it can be left",
        },
    });
}

test "names" {
    try expectProblems(&.{
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }, \"side\": .{ .kind = \"main\" }}, " ++
                ".operations = {}"),
            .problem = "$.views: \"side\" is not a PascalCase dotted name",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, " ++
                ".operations = {\"Op.\": .{ .then = \"stay\" }}"),
            .problem = "$.operations: \"Op.\" is not a PascalCase dotted name",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, " ++
                ".operations = {\"Home\": .{ .then = \"stay\" }}"),
            .problem = "$.operations: \"Home\" is already defined as a view",
        },
        .{
            .machine = with(".routes = {\"Op.A\": .{ .cases = [], .otherwise = \"stay\" }}"),
            .problem = "\"Op.A\" is already defined as a route",
        },
        .{
            .machine = with(".tasks = {\"Op.A\": .{ .op = \"Op.A\" }}"),
            .problem = "$.tasks: \"Op.A\" is already defined as an operation",
        },
        .{
            .machine = with(".tasks = {\"tick\": .{ .op = \"Op.A\" }}"),
            .problem = "$.tasks: \"tick\" is not a PascalCase",
        },
        .{
            .machine = with(".invariants = {\"no-loss\": .{ .holds = {\"Variable\": \"$.ok\", " ++
                "\"IsPresent\": true} }}"),
            .problem = "$.invariants: \"no-loss\" is not a PascalCase",
        },
        .{
            .machine = home(", .actions = {\"Go\": .{ .do = \"stay\" }}"),
            .problem = "$.views.Home.actions: \"Go\" is not a lowerCamel dotted action name",
        },
        .{
            .machine = with(".global = {\"app quit\": .{ .do = \"quit\" }}"),
            .problem = "$.global: \"app quit\" is not a lowerCamel dotted action name",
        },
    });
}

test "targets" {
    try expectProblems(&.{
        .{ .machine = home(", .actions = {\"go\": {}}"), .problem = "$.views.Home.actions.go: missing \"do\"" },
        .{ .machine = home(", .actions = {\"go\": .{ .do = \"Nowhere\" }}"), .problem = "unknown target \"Nowhere\"" },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = 7 }}"),
            .problem = "a target must be a name or {\"replace\"",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = .{ .push = \"Home\" } }}"),
            .problem = "an object target must be {\"replace\": \"<name>\"}",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = .{ .replace = \"back\" } }}"),
            .problem = "\"replace\" needs a view, route or operation, not \"back\"",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = .{ .replace = \"Nowhere\" } }}"),
            .problem = "do.replace: unknown target \"Nowhere\"",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"Home\", .then = \"back\" }}"),
            .problem = "\"then\" is only allowed when \"do\" is an operation",
        },
        .{ .machine = with(".errors = {\"*\": \"Nowhere\"}"), .problem = "$.errors.*: unknown target \"Nowhere\"" },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, .operations = {\"Op.A\": {}}"),
            .problem = "$.operations.Op.A: missing \"then\"",
        },
        .{
            .machine = doc(
                \\.views = {"Home": .{ .kind = "main" }},
                \\.operations = {"Op.A": .{ .then = "stay", .errors = {"E.X": "Gone"} }}
            ),
            .problem = "$.operations.Op.A.errors.E.X: unknown target \"Gone\"",
        },
    });
}

test "conditions" {
    try expectProblems(&.{
        .{ .machine = when("true"), .problem = "go.when: a condition must be an object" },
        .{ .machine = when("{}"), .problem = "a condition needs \"Variable\", \"And\", \"Or\" or \"Not\"" },
        .{ .machine = when("{\"Variable\": \"ok\", \"IsPresent\": true}"), .problem = "\"Variable\" must be a path" },
        .{
            .machine = when("{\"Variable\": \"$.a..b\", \"IsPresent\": true}"),
            .problem = "\"Variable\" must be a path",
        },
        .{ .machine = when("{\"Variable\": \"$.ok\"}"), .problem = "a comparison needs exactly one operator" },
        .{
            .machine = when("{\"Variable\": \"$.ok\", \"IsPresent\": true, \"IsNull\": false}"),
            .problem = "a comparison needs exactly one operator",
        },
        .{ .machine = when("{\"Variable\": \"$.ok\", \"Equals\": 1}"), .problem = "unknown comparison operator" },
        .{
            .machine = when("{\"Variable\": \"$.ok\", \"StringEquals\": 1}"),
            .problem = "\"StringEquals\" needs a string",
        },
        .{
            .machine = when("{\"Variable\": \"$.ok\", \"NumericLessThan\": \"1\"}"),
            .problem = "\"NumericLessThan\" needs a number",
        },
        .{
            .machine = when("{\"Variable\": \"$.ok\", \"BooleanEquals\": \"true\"}"),
            .problem = "\"BooleanEquals\" needs a boolean",
        },
        .{ .machine = when("{\"And\": []}"), .problem = "\"And\" needs a non-empty list of conditions" },
        .{ .machine = when("{\"Or\": {}}"), .problem = "\"Or\" needs a non-empty list of conditions" },
        .{
            .machine = when("{\"Or\": [{\"Variable\": \"$.ok\", \"IsPresent\": true}], \"Variable\": \"$.ok\"}"),
            .problem = "\"Or\" can't be combined with other keys",
        },
        .{
            .machine = when("{\"Not\": {\"Variable\": \"$.ok\", \"IsPresent\": true}, \"IsNull\": true}"),
            .problem = "\"Not\" can't be combined with other keys",
        },
        .{ .machine = when("{\"And\": [{\"Not\": 1}]}"), .problem = "when.And[0].Not: a condition must be an object" },
    });
}

test "forms, actions and schemas" {
    try expectProblems(&.{
        .{ .machine = home(", .form = 1"), .problem = "\"form\" must be a string" },
        .{ .machine = home(", .form = \"G\""), .problem = "form \"G\" is not declared under state.properties.forms" },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .validForm = true }}"),
            .problem = "\"validForm\" is used on a view without a form",
        },
        .{
            // Also on a global action, whichever views it is sent in.
            .machine = doc(".global = {\"all\": .{ .do = \"stay\", .validForm = true }}, " ++
                ".views = {\"Home\": .{ .kind = \"main\", .global = true, .form = \"F\" }}, " ++
                ".operations = {}"),
            .problem = "$.global.all: \"validForm\" is used on a view without a form",
        },
        .{ .machine = home(", .actions = []"), .problem = "\"actions\" must be an object" },
        .{ .machine = home(", .actions = {\"go\": \"stay\"}"), .problem = "actions.go: must be an object" },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .params = [] }}"),
            .problem = "\"params\" must be an object",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .drop = [] }}"),
            .problem = "\"drop\" must be a non-empty list of param names",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .drop = [1] }}"),
            .problem = "\"drop\" must list param names",
        },
        .{ .machine = home(", .params = true"), .problem = "$.views.Home.params: must be a JSON Schema object" },
        .{
            .machine = home(", .params = {\"$ref\": \"#/$defs/Missing\"}"),
            .problem = "$.views.Home.params: can't resolve $ref \"#/$defs/Missing\"",
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .payload = {\"$ref\": \"other.json#/x\"} }}"),
            .problem = "payload: can't resolve $ref",
        },
        .{
            .machine = with(".defs = {\"A\": {\"items\": {\"$ref\": \"#/$defs/B\"}}}"),
            .problem = "$.$defs: can't resolve $ref \"#/$defs/B\"",
        },
        .{
            .machine = ".format = \"ui-machine/1\", .start = \"quit\", .views = {}, .operations = {}," ++
                " .state = {\"properties\": {\"a\": {\"$ref\": \"#/$defs/A\"}}}, .defs = {\"A\": {}}",
            .problem = "$.state: can't resolve $ref \"#/$defs/A\"", // the state schema is its own root
        },
        .{
            .machine = ".format = \"ui-machine/1\", .start = \"quit\", .views = {}, " ++
                ".operations = {}, .state = 1",
            .problem = "$.state: must be a JSON Schema object",
        },
    });
}

test "requires" {
    const holds = ".holds = {\"Variable\": \"$.ok\", \"BooleanEquals\": true}";
    const dialog = struct {
        fn with(comptime requires: []const u8) []const u8 {
            return doc(".views = {\"Home\": .{ .kind = \"main\" }, \"Dlg\": .{ .kind = \"dialog\"," ++
                " .actions = {\"close\": .{ .do = \"back\" }}, .requires = " ++ requires ++ " }}," ++
                " .operations = {\"Op.A\": .{ .then = \"stay\" }}");
        }
    }.with;
    try expectProblems(&.{
        .{ .machine = dialog("\"back\""), .problem = "$.views.Dlg.requires: must be an object" },
        .{ .machine = dialog(".{ .otherwise = \"back\" }"), .problem = "requires: missing \"holds\"" },
        .{ .machine = dialog(".{ " ++ holds ++ " }"), .problem = "requires: missing \"otherwise\"" },
        .{ .machine = dialog(".{ " ++ holds ++ ", .otherwise = 1 }"), .problem = "\"otherwise\" must be a string" },
        .{
            .machine = dialog(".{ " ++ holds ++ ", .otherwise = \"back\", .else = 1 }"),
            .problem = "unknown key \"else\"",
        },
        .{
            .machine = dialog(".{ " ++ holds ++ ", .otherwise = \"Op.A\" }"),
            .problem = "\"otherwise\" must be back, home or a view, not the operation \"Op.A\"",
        },
        .{
            .machine = dialog(".{ " ++ holds ++ ", .otherwise = \"stay\" }"),
            .problem = "\"otherwise\" must be back, home or a view, not \"stay\"",
        },
        .{
            .machine = dialog(".{ " ++ holds ++ ", .otherwise = \"Dlg\" }"),
            .problem = "\"otherwise\" can't be the view itself",
        },
        .{
            .machine = home(", .requires = .{ " ++ holds ++ ", .otherwise = \"home\" }"),
            .problem = "a main view's \"otherwise\" must name a view",
        },
    });
}

test "routes, operations, tasks and invariants" {
    const case = ".{ .when = {\"Variable\": \"$.ok\", \"IsPresent\": true}, .do = \"Home\" }";
    try expectProblems(&.{
        .{ .machine = with(".routes = {\"R\": 1}"), .problem = "$.routes.R: must be an object" },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [], .otherwise = \"Home\" }}"),
            .problem = "$.routes.R: \"cases\" must be a non-empty list",
        },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [" ++ case ++ "] }}"),
            .problem = "$.routes.R: missing \"otherwise\"",
        },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [.{ .do = \"Home\" }], .otherwise = \"Home\" }}"),
            .problem = "$.routes.R.cases[0]: missing \"when\"",
        },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [" ++ case ++ ", .{ .when = {} }], " ++
                ".otherwise = \"Home\" }}"),
            .problem = "$.routes.R.cases[1]: missing \"do\"",
        },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [" ++ case ++ "], .otherwise = \"Home\", " ++
                ".default = 1 }}"),
            .problem = "$.routes.R: unknown key \"default\"",
        },
        .{
            .machine = doc(
                \\.views = {"Home": .{ .kind = "main" }},
                \\.operations = {"Op.A": .{ .then = "stay", .mode = "parallel" }}
            ),
            .problem = "\"mode\" must be blocking, detached or concurrent",
        },
        .{
            .machine = doc(
                \\.views = {"Home": .{ .kind = "main" }},
                \\.operations = {"Op.A": .{ .then = "stay", .cancellable = 1, .errors = [] }}
            ),
            .problem = "\"cancellable\" must be true or false",
        },
        .{
            .machine = doc(
                \\.views = {"Home": .{ .kind = "main" }},
                \\.operations = {"Op.A": .{ .then = "stay", .cancellable = 1, .errors = [] }}
            ),
            .problem = "\"errors\" must be an object",
        },
        .{
            .machine = doc(
                \\.views = {"Home": .{ .kind = "main" }},
                \\.operations = {"Op.A": .{ .then = "stay", .result = [] }}
            ),
            .problem = "$.operations.Op.A.result: must be a JSON Schema object",
        },
        .{ .machine = with(".tasks = {\"Tick\": {}}"), .problem = "$.tasks.Tick: \"op\" must name an operation" },
        .{ .machine = with(".tasks = {\"Tick\": .{ .op = \"Home\" }}"), .problem = "\"op\" must name an operation" },
        .{
            .machine = with(".tasks = {\"Tick\": .{ .op = \"Op.A\", .every = 5 }}"),
            .problem = "unknown key \"every\"",
        },
        .{ .machine = with(".invariants = {\"Safe\": {}}"), .problem = "$.invariants.Safe: missing \"holds\"" },
        .{ .machine = with(".invariants = {\"Safe\": []}"), .problem = "$.invariants.Safe: must be an object" },
    });
}

test "error data" {
    try expectProblems(&.{
        .{ .machine = with(".errorData = []"), .problem = "$.errorData: must be an object" },
        .{
            .machine = with(".errorData = {\"git.conflict\": {}}"),
            .problem = "$.errorData: \"git.conflict\" is not a PascalCase dotted name",
        },
        .{
            .machine = with(".errorData = {\"*\": {}}"),
            .problem = "$.errorData: \"*\" is not a PascalCase dotted name",
        },
        .{
            .machine = with(".errorData = {\"Cancelled\": {}}"),
            .problem = "$.errorData: Cancelled is raised by the runtime or the host, without data",
        },
        .{
            .machine = with(".errorData = {\"Internal\": {}}"),
            .problem = "$.errorData: Internal is raised by the runtime or the host, without data",
        },
        .{
            .machine = with(".errorData = {\"E.A\": 1}"),
            .problem = "$.errorData.E.A: must be a JSON Schema object",
        },
        .{
            .machine = with(".errorData = {\"E.A\": {\"$ref\": \"#/$defs/Gone\"}}"),
            .problem = "$.errorData.E.A: can't resolve $ref \"#/$defs/Gone\"",
        },
        .{
            .machine = with(".errorData = {\"E.A\": {\"pattern\": \"x\"}}"),
            .problem = "$.errorData.E.A: \"pattern\" is not supported in schemas",
        },
    });
}

test "view models, lists, subjects, notifications and form fields" {
    try expectProblems(&.{
        .{ .machine = home(", .viewModel = 1"), .problem = "$.views.Home.viewModel: must be a JSON Schema object" },
        .{
            .machine = home(", .viewModel = {\"$ref\": \"#/$defs/Gone\"}"),
            .problem = "$.views.Home.viewModel: can't resolve $ref \"#/$defs/Gone\"",
        },
        .{ .machine = home(", .lists = []"), .problem = "$.views.Home.lists: must be an object" },
        .{
            .machine = home(", .lists = {\"Rows\": {}}"),
            .problem = "$.views.Home.lists: \"Rows\" is not a lowerCamel dotted list name",
        },
        .{
            .machine = home(", .lists = {\"rows\": {\"pattern\": \"x\"}}"),
            .problem = "$.views.Home.lists.rows: \"pattern\" is not supported in schemas",
        },
        .{
            .machine = home(", .lists = .{ .rows = {} }"),
            .problem = "$.views.Home.lists: must be a dictionary",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, " ++
                ".operations = {\"Op.A\": .{ .then = \"stay\", .subject = 1 }}"),
            .problem = "$.operations.Op.A.subject: must be a JSON Schema object",
        },
        .{ .machine = with(".notifications = []"), .problem = "$.notifications: must be an object" },
        .{
            .machine = with(".notifications = {\"Status\": {}}"),
            .problem = "$.notifications: \"Status\" is not a lowerCamel dotted notification kind",
        },
        .{
            .machine = with(".notifications = {\"status\": {\"$ref\": \"#/$defs/Gone\"}}"),
            .problem = "$.notifications.status: can't resolve $ref \"#/$defs/Gone\"",
        },
        .{ .machine = with(".forms = []"), .problem = "$.forms: must be an object" },
        .{
            .machine = with(".forms = {\"G\": {}}"),
            .problem = "$.forms: form \"G\" is not declared under state.properties.forms.properties",
        },
        .{
            .machine = with(".forms = {\"F\": {\"maxLength\": 1}}"),
            .problem = "$.forms.F: \"maxLength\" is not supported in schemas",
        },
    });
}

test "every problem of a file is reported, not only the first" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diags: load.Diagnostics = .init(arena);
    const machine = doc(
        \\.views = {"Home": .{ .kind = "main", .form = "G", .actions = {"go": .{ .do = "Gone" }} }},
        \\.operations = {"Op.A": .{ .mode = "slow" }}
    );
    try std.testing.expectError(error.InvalidMachine, load.load(arena, machine, "ui.ziggy", &diags));
    try expectEqual(4, diags.messages.items.len);
    for (diags.messages.items) |msg| try expect(std.mem.startsWith(u8, msg, "ui.ziggy: $."));
}

test "an object is written as a struct or a dictionary, as the format says" {
    const dict = "must be a dictionary, { \"key\": value }, because the machine chooses its keys";
    const strct = "must be a struct, .{ .key = value }, because the format defines its keys";
    try expectProblems(&.{
        .{
            .machine = "{\"format\": \"ui-machine/1\", \"start\": \"Home\", \"state\": {}, " ++
                "\"views\": {\"Home\": .{ .kind = \"main\" }}, \"operations\": {}}",
            .problem = "$: " ++ strct,
        },
        .{
            .machine = doc(".views = .{ .Home = .{ .kind = \"main\" } }, .operations = {}"),
            .problem = "$.views: " ++ dict,
        },
        .{
            .machine = doc(".views = {\"Home\": { \"kind\": \"main\" }}, .operations = {}"),
            .problem = "$.views.Home: " ++ strct,
        },
        .{
            .machine = home(", .actions = .{ .go = .{ .do = \"stay\" } }"),
            .problem = "$.views.Home.actions: " ++ dict,
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = {\"replace\": \"Home\"} }}"),
            .problem = "$.views.Home.actions.go.do: " ++ strct,
        },
        .{
            .machine = home(", .actions = {\"go\": .{ .do = \"stay\", .params = .{ .format = \"pdf\" } }}"),
            .problem = "$.views.Home.actions.go.params: " ++ dict,
        },
        .{
            .machine = when("{\"Not\": .{ .Variable = \"$.ok\", .IsPresent = true }}"),
            .problem = "$.views.Home.actions.go.when.Not: " ++ dict,
        },
        .{
            .machine = home(", .requires = { \"holds\": {\"Variable\": \"$.ok\", \"IsPresent\": true}, " ++
                "\"otherwise\": \"Home\" }"),
            .problem = "$.views.Home.requires: " ++ strct,
        },
        .{
            .machine = with(".defs = {\"A\": {\"anyOf\": [{\"type\": \"string\"}, .{ .type = \"null\" }]}}"),
            .problem = "$.$defs.A.anyOf[1]: " ++ dict,
        },
        .{
            .machine = with(".routes = {\"R\": .{ .cases = [{\"when\": {\"Variable\": \"$.ok\", " ++
                "\"IsPresent\": true}, \"do\": \"Home\"}], .otherwise = \"Home\" }}"),
            .problem = "$.routes.R.cases[0]: " ++ strct,
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, " ++
                ".operations = {\"Op.A\": .{ .errors = .{ .Busy = \"stay\" } }}"),
            .problem = "$.operations.Op.A.errors: " ++ dict,
        },
        .{
            .machine = with(".tasks = {\"T\": { \"op\": \"Op.A\" }}"),
            .problem = "$.tasks.T: " ++ strct,
        },
        .{
            .machine = with(".errorData = .{ .Conflict = {\"type\": \"object\"} }"),
            .problem = "$.errorData: " ++ dict,
        },
        .{
            .machine = with(".errorData = {\"E.A\": .{ .type = \"object\" }}"),
            .problem = "$.errorData.E.A: " ++ dict,
        },
        .{
            .machine = with(".invariants = .{ .Safe = .{ .holds = {\"Variable\": \"$.ok\", \"IsPresent\": true} } }"),
            .problem = "$.invariants: " ++ dict,
        },
    });
}

test "an empty object may be written {}" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diags: load.Diagnostics = .init(arena);
    _ = try load.load(arena, doc(
        \\.views = {"Home": .{ .kind = "main", .params = {}, .actions = {"go": .{ .do = "Op.A", .payload = {} }} }},
        \\.operations = {"Op.A": .{ .then = "stay", .errors = {} }}, .routes = {}
    ), "test.ziggy", &diags);
    try expectEqual(0, diags.messages.items.len);
}

test "a well-formed machine becomes tables" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diags: load.Diagnostics = .init(arena);
    const machine = try load.load(arena, doc(
        \\.defs = {"Item": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]}},
        \\.errors = {"E.Known": "Err", "*": "stay"},
        \\.errorData = {"E.Known": {"$ref": "#/$defs/Item"}},
        \\.global = {"app.quit": .{ .do = "quit" }},
        \\.views = {
        \\  "Home": .{ .kind = "main", .global = true, .params = {"properties": {"id": {"type": "string"}}},
        \\    .actions = {
        \\    "open": .{ .do = "Dlg", .payload = {"$ref": "#/$defs/Item"}, .params = {"mode": "new"} },
        \\    "run": .{ .do = "Op.A", .then = .{ .replace = "Home" }, .drop = ["id"],
        \\            .when = {"And": [{"Variable": "$.ok", "BooleanEquals": true},
        \\                             {"Not": {"Variable": "$.params.id", "StringMatches": "tmp-*"}}]} }} },
        \\  "Dlg": .{ .kind = "dialog", .form = "F", .params = {"$ref": "#/$defs/Item"},
        \\    .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" },
        \\    .actions = {"submit": .{ .do = "Pick", .validForm = true }, "close": .{ .do = "back" }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
        \\},
        \\.routes = {"Pick": .{
        \\  .cases = [.{ .when = {"Variable": "$.payload.n", "NumericGreaterThan": 1.5}, .do = "home" }],
        \\  .otherwise = "Op.A" }},
        \\.operations = {"Op.A": .{ .then = "back", .mode = "detached", .cancellable = true,
        \\                        .errors = {"E.Busy": "stay"}, .result = {"type": "object"} }},
        \\.tasks = {"Tick": .{ .op = "Op.A", .when = {"Variable": "$.ok", "IsPresent": true} }},
        \\.invariants = {"Safe": .{ .holds = {"Or": [{"Variable": "$.view", "StringEquals": "Home"},
        \\                                         {"Variable": "$.ok", "IsBoolean": true}]} }}
    ), "test.ziggy", &diags);
    try expectEqual(0, diags.messages.items.len);

    try expectEqualStrings("ui-machine/1", machine.format);
    try expectTarget(.{ .view = 0 }, machine.start);
    try expectEqual(3, machine.views.len);
    try expectEqualStrings("F", machine.form_names[0]);
    // Global actions come first in the action names, then each view's.
    try expectEqualStrings("app.quit", machine.action_names[0]);
    try expectEqual(5, machine.action_names.len); // close is one name for two views
    try expectEqual(m.Target.quit, machine.global[0].do);
    try expectEqualStrings("E.Known", machine.errors[0].error_name.?);
    try expectTarget(.{ .view = 2 }, machine.errors[0].target);
    try expect(machine.errors[1].error_name == null);
    try expectEqual(1, machine.error_data.len);
    try expectEqualStrings("E.Known", machine.error_data[0].name);
    try expectEqualStrings("id", machine.error_data[0].schema.required[0]);

    const home_view = machine.views[0];
    try expect(home_view.global and home_view.kind == .main and home_view.form == null);
    const open = home_view.actions[0];
    try expectTarget(.{ .view = 1 }, open.do);
    try expectEqualStrings("{\"mode\":\"new\"}", open.params.?);
    // The property and required names come from the schema the `$ref` points at.
    try expectEqualStrings("id", open.payload.?.properties[0]);
    try expectEqualStrings("id", open.payload.?.required[0]);
    const run = home_view.actions[1];
    try expectTarget(.{ .operation = 0 }, run.do);
    try expectTarget(.{ .view = 0 }, run.then.?.replace.*);
    try expectEqualStrings("id", run.drop[0]);
    const not = run.when.?.all[1].not.compare;
    try expectEqual(2, not.path.len);
    try expectEqualStrings("params", not.path[0]);
    try expectEqualStrings("tmp-*", not.test_.string_matches);

    const dlg = machine.views[1];
    try expectEqual(0, dlg.form.?);
    try expectEqual(m.Target.back, dlg.requires.?.otherwise);
    try expect(dlg.actions[0].valid_form);
    try expectTarget(.{ .route = 0 }, dlg.actions[0].do);

    const pick = machine.routes[0];
    try expectEqual(1.5, pick.cases[0].when.compare.test_.numeric_greater_than);
    try expectEqual(m.Target.home, pick.cases[0].do);
    try expectTarget(.{ .operation = 0 }, pick.otherwise);

    const op = machine.operations[0];
    try expect(op.mode == .detached and op.cancellable and op.request == null);
    try expectEqualStrings("{\"type\":\"object\"}", op.result.?.json);
    try expectEqualStrings("E.Busy", op.errors[0].error_name.?);
    try expectEqual(0, machine.tasks[0].operation);
    try expect(machine.tasks[0].when.?.compare.test_.is_present);
    try expectEqual(2, machine.invariants[0].holds.any.len);
}
