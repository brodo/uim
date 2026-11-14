//! The checks that need the whole machine (format section 9): every case is a
//! machine with one mistake and the problem reported for it, or a machine
//! close to a mistake that is accepted.

const std = @import("std");
const compiler = @import("compiler");
const load = compiler.load;

/// A machine file with the format, `start: Home` and a live state with `ok`,
/// the dictionary `repo` and the struct `user`; `body` adds the rest. Its
/// types are `types`.
fn doc(comptime body: []const u8) []const u8 {
    return
    \\.format = "ui-machine/1", .start = "Home", .state = "State",
    ++ body;
}

/// The types of every machine of the tests.
const types =
    \\$ = any
    \\struct State { ok: ?bool, repo: ?{:}Repo, user: ?User }
    \\struct Repo { hasChanges: ?bool }
    \\struct User { name: ?bytes }
    \\struct Id { id: bytes }
    \\struct IntId { id: int }
    \\struct Number { id: ?int }
    \\struct Text { id: ?bytes }
    \\struct Float { id: ?float }
;

/// A machine whose view Home has the action `go` with `when` as its condition.
fn when(comptime condition: []const u8) []const u8 {
    return doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {\"go\": .{ .do = \"stay\", " ++
        ".when = " ++ condition ++ " }} }}, .operations = {}");
}

fn present(comptime variable: []const u8) []const u8 {
    return "{\"Variable\": \"" ++ variable ++ "\", \"IsPresent\": true}";
}

const needs_id = "\"Id\"";
const number = "\"Number\"";
const text = "\"Text\"";
const close = "\"close\": .{ .do = \"back\" }";
/// The dialog Item, which requires the param `id`.
const item = "\"Item\": .{ .kind = \"dialog\", .params = " ++ needs_id ++ ", .actions = {" ++ close ++ "} }";

/// The main view Home without actions, as the only view.
const only_home = ".views = {\"Home\": .{ .kind = \"main\" }}, ";
const op_a = ".operations = {\"Op.A\": .{ .then = \"stay\" }}";

const Case = struct { machine: []const u8, problem: []const u8 };

/// Loads every case and expects exactly one diagnostic, which contains its problem.
fn expectProblems(cases: []const Case) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var wrong: usize = 0;
    for (cases) |case| {
        var diags: load.Diagnostics = .init(arena);
        const result = load.load(arena, case.machine, types, "test.ziggy", &diags);
        const msgs = diags.messages.items;
        if (result == error.InvalidMachine and msgs.len == 1 and
            std.mem.indexOf(u8, msgs[0], case.problem) != null) continue;
        wrong += 1;
        std.debug.print("expected only the problem: {s}\n  in: {s}\n", .{ case.problem, case.machine });
        for (msgs) |msg| std.debug.print("  got: {s}\n", .{msg});
    }
    try std.testing.expectEqual(0, wrong);
}

fn expectAccepted(machines: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var wrong: usize = 0;
    for (machines) |machine| {
        var diags: load.Diagnostics = .init(arena);
        if (load.load(arena, machine, types, "test.ziggy", &diags)) |_| continue else |_| {}
        wrong += 1;
        std.debug.print("expected no problem in: {s}\n", .{machine});
        for (diags.messages.items) |msg| std.debug.print("  got: {s}\n", .{msg});
    }
    try std.testing.expectEqual(0, wrong);
}

test "a variable must be in the state's type" {
    try expectProblems(&.{
        .{ .machine = when(present("$.nope")), .problem = "go.when: $.nope is not in the state's type" },
        .{ .machine = when(present("$.ok.deeper")), .problem = "$.ok.deeper is not in the state's type" },
        .{ .machine = when(present("$.user.age")), .problem = "$.user.age is not in the state's type" },
        .{
            .machine = when("{\"And\": [" ++ present("$.ok") ++ ", {\"Not\": " ++ present("$.nope") ++ "}]}"),
            .problem = "$.nope is not in the state's type",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, .operations = {}, " ++
                ".invariants = {\"Safe\": .{ .holds = " ++ present("$.nope") ++ " }}"),
            .problem = "$.invariants.Safe.holds: $.nope is not in the state's type",
        },
    });
    try expectAccepted(&.{
        when(present("$.ok")),
        when(present("$.user.name")), // through a `?User`
        when(present("$.repo.main.hasChanges")), // a dictionary has every key
        when(present("$.view")),
    });
}

test "$.params, $.payload and $.error are only available in some places" {
    const home = ".views = {\"Home\": .{ .kind = \"main\", .actions = {\"go\": .{ .do = \"R\" }} }}, ";
    try expectProblems(&.{
        .{ .machine = when(present("$.payload.x")), .problem = "go.when: $.payload.x is not available here" },
        .{ .machine = when(present("$.error.name")), .problem = "$.error.name is not available here" },
        .{ .machine = when(present("$.params.id")), .problem = "$.params.id is not a declared param of the view" },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {\"go\": .{ .do = \"V\" }} }, " ++
                "\"V\": .{ .kind = \"dialog\", .actions = {" ++ close ++ "}, .requires = .{ .holds = " ++
                present("$.params.id") ++ ", .otherwise = \"back\" } }}, .operations = {}"),
            .problem = "$.views.V.requires.holds: $.params.id is not a declared param of the view",
        },
        .{
            // A global action may read what a global view declares; no view here declares `id`.
            .machine = doc(".global = {\"all\": .{ .do = \"stay\", .when = " ++ present("$.params.id") ++ " }}, " ++
                ".views = {\"Home\": .{ .kind = \"main\", .global = true }}, .operations = {}"),
            .problem = "$.global.all.when: $.params.id is not a declared param of the view",
        },
        .{
            .machine = doc(only_home ++ op_a ++ ", " ++
                ".tasks = {\"Tick\": .{ .op = \"Op.A\", .when = " ++ present("$.params.id") ++ " }}"),
            .problem = "$.tasks.Tick.when: $.params.id is not available here",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, .operations = {}, " ++
                ".invariants = {\"Safe\": .{ .holds = " ++ present("$.error.name") ++ " }}"),
            .problem = "$.invariants.Safe.holds: $.error.name is not available here",
        },
    });
    try expectAccepted(&.{
        // A route may read all of them, and any param.
        doc(home ++ ".routes = {\"R\": .{ .cases = [.{ .when = {\"Or\": [" ++ present("$.payload.x") ++ ", " ++
            present("$.error.name") ++ ", " ++ present("$.params.id") ++ "]}, .do = \"stay\" }], " ++
            ".otherwise = \"stay\" }}, .operations = {}"),
        doc(".global = {\"all\": .{ .do = \"stay\", .when = " ++ present("$.params.id") ++
            ", .drop = [\"id\"] }}, " ++
            ".views = {\"Home\": .{ .kind = \"main\", .global = true, .params = " ++ text ++
            " }}, .operations = {}"),
    });
}

test "an action only drops params its view declares" {
    try expectProblems(&.{.{
        .machine = doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {\"a\": .{ .do = \"stay\", " ++
            ".drop = [\"id\"] }} }}, .operations = {}"),
        .problem = "$.views.Home.actions.a: drops \"id\", which is not a declared param of the view",
    }});
}

test "everything can be reached from start or a task" {
    try expectProblems(&.{
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }, \"Lost\": .{ .kind = \"main\" }}, " ++
                ".operations = {}"),
            .problem = "$.views.Lost: can't be reached from \"start\" or a task",
        },
        .{
            .machine = doc(only_home ++ op_a),
            .problem = "$.operations.Op.A: can't be reached",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\" }}, .operations = {}, .routes = {\"R\": " ++
                ".{ .cases = [.{ .when = " ++ present("$.ok") ++ ", .do = \"R\" }], .otherwise = \"Home\" }}"),
            .problem = "$.routes.R: can't be reached",
        },
        .{
            // A global action leads nowhere from a view that isn't global.
            .machine = doc(".global = {\"all\": .{ .do = \"Op.A\" }}, .views = {\"Home\": .{ .kind = \"main\" }}, " ++
                ".operations = {\"Op.A\": .{ .then = \"stay\" }}"),
            .problem = "$.operations.Op.A: can't be reached",
        },
    });
    try expectAccepted(&.{
        // By a task, an error route, a `then`, a `requires` and a global action.
        doc(".global = {\"all\": .{ .do = \"Op.B\", .then = \"Done\" }}, .errors = {\"*\": \"Err\"}, " ++
            ".views = {" ++
            "\"Home\": .{ .kind = \"main\", .global = true, .requires = .{ .holds = " ++ present("$.ok") ++
            ", .otherwise = \"Other\" } }, \"Other\": .{ .kind = \"main\" }, \"Done\": .{ .kind = \"main\" }, " ++
            "\"Err\": .{ .kind = \"dialog\", .actions = {" ++ close ++ "} }}, " ++
            ".operations = {\"Op.A\": .{ .then = \"stay\" }, \"Op.B\": .{ .then = \"stay\" }}, " ++
            ".tasks = {\"Tick\": .{ .op = \"Op.A\" }}"),
    });
}

test "a detached operation doesn't continue with one that needs the slot, and its errors close no view" {
    const views = ".views = {\"Home\": .{ .kind = \"main\", .actions = {\"push\": .{ .do = \"Op.Push\" }, " ++
        "\"save\": .{ .do = \"Op.Save\" }, \"load\": .{ .do = \"Op.Load\" }} }}, ";
    const save = "\"Op.Save\": .{ .then = \"stay\" }, \"Op.Load\": .{ .then = \"stay\", .mode = \"concurrent\" }";
    try expectProblems(&.{
        .{
            .machine = doc(views ++
                ".operations = {\"Op.Push\": .{ .then = \"Op.Save\", .mode = \"detached\" }, " ++ save ++ "}"),
            .problem = "$.operations.Op.Push.then: a detached operation can't continue with a blocking or detached one",
        },
        .{
            // Through a route and a concurrent operation.
            .machine = doc(views ++ ".routes = {\"R\": .{ .cases = [.{ .when = " ++ present("$.ok") ++
                ", .do = \"stay\" }], .otherwise = \"Op.Load\" }}, .operations = {" ++
                "\"Op.Push\": .{ .then = \"R\", .mode = \"detached\" }, \"Op.Save\": .{ .then = \"stay\" }, " ++
                "\"Op.Load\": .{ .then = \"Op.Save\", .mode = \"concurrent\" }}"),
            .problem = "$.operations.Op.Push.then: a detached operation can't continue",
        },
        .{
            .machine = doc(views ++ ".operations = {\"Op.Push\": .{ .then = \"stay\", .mode = \"detached\", " ++
                ".errors = {\"Rejected\": .{ .replace = \"Home\" }} }, " ++ save ++ "}"),
            .problem = "$.operations.Op.Push.errors.Rejected: the error route of a detached operation " ++
                "can't close a view",
        },
        .{
            .machine = doc(views ++ ".errors = {\"Cancelled\": \"back\"}, .operations = {" ++
                "\"Op.Push\": .{ .then = \"stay\", .mode = \"detached\" }, " ++ save ++ "}"),
            .problem = "$.errors.Cancelled: detached operations use this route, so it can't close a view",
        },
        .{
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {" ++
                "\"push\": .{ .do = \"Op.Push\", " ++
                ".then = \"Op.Save\" }, \"load\": .{ .do = \"Op.Load\" }} }}, .operations = {" ++
                "\"Op.Push\": .{ .then = \"stay\", .mode = \"detached\" }, " ++ save ++ "}"),
            .problem = "$.views.Home.actions.push.then: a detached operation can't continue",
        },
    });
    try expectAccepted(&.{
        // A concurrent operation, a view and an error route that stays are fine; so is `back` without a detached one.
        doc(views ++ ".errors = {\"*\": \"stay\"}, .operations = {\"Op.Push\": .{ .then = \"Op.Load\", " ++
            ".mode = \"detached\", .errors = {\"Rejected\": \"Home\"} }, " ++ save ++ "}"),
        doc(views ++ ".errors = {\"*\": \"back\"}, .operations = {\"Op.Push\": .{ .then = \"Op.Save\" }, " ++
            save ++ "}"),
    });
}

test "required params are supplied on every way in" {
    const home = "\"Home\": .{ .kind = \"main\", .actions = {\"open\": .{ .do = ";
    try expectProblems(&.{
        .{
            .machine = doc(".views = {" ++ home ++ "\"Item\" }} }, " ++ item ++ "}, .operations = {}"),
            .problem = "$.views.Home.actions.open: reaches Item without its required params: id",
        },
        .{
            .machine = doc(".views = {" ++ home ++ "\"Op.X\" }} }, " ++ item ++ "}, " ++
                ".operations = {\"Op.X\": .{ .then = \"Item\" }}"),
            .problem = "$.views.Home.actions.open: reaches Item without its required params: id",
        },
        .{
            // Through a route, and by an error route.
            .machine = doc(".views = {" ++ home ++ "\"R\" }} }, " ++ item ++
                "}, .routes = {\"R\": .{ .cases = [.{ .when = " ++
                present("$.ok") ++ ", .do = \"stay\" }], .otherwise = \"Op.X\" }}, " ++
                ".operations = {\"Op.X\": .{ .then = \"stay\", .errors = {\"Gone\": \"Item\"} }}"),
            .problem = "$.views.Home.actions.open: reaches Item without its required params: id",
        },
        .{
            .machine = doc(".views = {" ++ home ++ "\"Op.X\" }} }}, " ++
                ".operations = {\"Op.X\": .{ .then = \"stay\", .params = " ++ needs_id ++ " }}"),
            .problem = "$.views.Home.actions.open: reaches Op.X without its required params: id",
        },
        .{
            .machine = doc(".views = {" ++ home ++ "\"Item\", .payload = " ++ needs_id ++ " }} }, " ++
                "\"Item\": .{ .kind = \"dialog\", .params = " ++ needs_id ++ ", .actions = {" ++ close ++
                ", \"more\": .{ .do = .{ .replace = \"Item\" }, .drop = [\"id\"] }} }}, .operations = {}"),
            .problem = "$.views.Item.actions.more: reaches Item without its required params: id",
        },
        .{
            .machine = ".format = \"ui-machine/1\", .start = \"Item\", .state = \"State\", .views = {" ++
                "\"Item\": .{ .kind = \"main\", .params = " ++ needs_id ++ " }}, .operations = {}",
            .problem = "$.start: reaches Item without its required params: id",
        },
        .{
            .machine = doc(only_home ++ ".operations = {\"Op.X\": .{ .then = \"stay\", " ++
                ".params = " ++ needs_id ++ " }}, .tasks = {\"Tick\": .{ .op = \"Op.X\" }}"),
            .problem = "$.tasks.Tick: reaches Op.X without its required params: id",
        },
        .{
            .machine = doc(".views = {" ++ home ++ "\"Item\", .payload = " ++ needs_id ++
                " }}, .requires = .{ .holds = " ++
                present("$.ok") ++ ", .otherwise = \"Item\" } }, " ++ item ++ "}, .operations = {}"),
            .problem = "$.views.Home.requires.otherwise: reaches Item without its required params: id",
        },
        .{
            // A global action is checked in every global view it is sent in.
            .machine = doc(".global = {\"open\": .{ .do = \"Item\" }}, .views = {" ++
                "\"Home\": .{ .kind = \"main\", .global = true }, " ++ item ++ "}, .operations = {}"),
            .problem = "$.global.open (sent in Home): reaches Item without its required params: id",
        },
    });
    try expectAccepted(&.{
        // Supplied by the payload, as a constant, or by the view the action is sent in.
        doc(".views = {" ++ home ++ "\"Item\", .payload = " ++ needs_id ++ " }} }, " ++ item ++
            "}, .operations = {}"),
        doc(".views = {" ++ home ++ "\"Item\", .params = {\"id\": \"7\"} }} }, " ++ item ++ "}, .operations = {}"),
        doc(".views = {" ++ home ++ "\"Item\", .payload = " ++ needs_id ++ " }} }, " ++
            "\"Item\": .{ .kind = \"dialog\", .params = " ++ needs_id ++ ", .actions = {" ++ close ++
            ", \"more\": .{ .do = \"Op.X\" }} }}, .operations = {\"Op.X\": .{ .then = \"back\", .params = " ++
            needs_id ++ " }}"),
        // A payload type supplies the fields that aren't optional.
        doc(".views = {" ++ home ++ "\"Item\", .payload = \"Id\" }} }, " ++ item ++ "}, .operations = {}"),
    });
}

test "a param or payload field has one type in the whole machine" {
    const home = "\"Home\": .{ .kind = \"main\", .actions = {\"open\": .{ .do = \"Item\", ";
    const dialog = "\"Item\": .{ .kind = \"dialog\", .params = " ++ number ++ ", .actions = {" ++ close;
    const rule = "; a param or payload field has one type in the whole machine";
    try expectProblems(&.{
        .{
            .machine = doc(".views = {" ++ home ++ ".payload = " ++ text ++ " }} }, " ++ dialog ++
                "} }}, .operations = {}"),
            .problem = "$.views.Item.params: \"id\" is int, but bytes in $.views.Home.actions.open.payload" ++ rule,
        },
        .{
            .machine = doc(".views = {" ++ home ++ ".payload = " ++ number ++ " }} }, " ++ dialog ++
                ", \"run\": .{ .do = \"Op.X\" }} }}, .operations = {\"Op.X\": .{ .then = \"back\", .params = " ++
                text ++ " }}"),
            .problem = "$.operations.Op.X.params: \"id\" is bytes, but int in $.views.Home.actions.open.payload" ++
                rule,
        },
        .{
            // Also where neither leads to the other.
            .machine = doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {" ++ close ++ "} }}, " ++
                ".operations = {}, .global = {\"a\": .{ .do = \"stay\", .payload = \"IntId\" }, " ++
                "\"b\": .{ .do = \"stay\", .payload = \"Float\" }}"),
            .problem = "$.global.b.payload: \"id\" is float, but int in $.global.a.payload" ++ rule,
        },
    });
    try expectAccepted(&.{
        // `?T` and `T` are the same field.
        doc(".views = {" ++ home ++ ".payload = \"IntId\" }} }, " ++ dialog ++ "} }}, .operations = {}"),
    });
}

test "a list has one item type in the whole machine" {
    const home = "\"Home\": .{ .kind = \"main\", .lists = {\"rows\": \"Repo\"}, .actions = {" ++
        "\"open\": .{ .do = \"Other\" }} }, ";
    const other = "\"Other\": .{ .kind = \"main\", .lists = {\"rows\": ";
    try expectProblems(&.{.{
        .machine = doc(".views = {" ++ home ++ other ++ "\"User\"}, .actions = {} }}, .operations = {}"),
        .problem = "$.views.Other.lists.rows: the list \"rows\" holds User, but Repo in $.views.Home.lists.rows; " ++
            "a list has one item type in the whole machine",
    }});
    try expectAccepted(&.{doc(".views = {" ++ home ++ other ++ "\"Repo\"}, .actions = {} }}, .operations = {}")});
}

test "a constant fits the type of the param it gives" {
    const home = "\"Home\": .{ .kind = \"main\", .actions = {\"open\": .{ .do = \"Item\", ";
    const dialog = "\"Item\": .{ .kind = \"dialog\", .params = " ++ number ++ ", .actions = {" ++ close;
    try expectProblems(&.{.{
        .machine = doc(".views = {" ++ home ++ ".params = {\"id\": \"7\"} }} }, " ++ dialog ++
            "} }}, .operations = {}"),
        .problem = "$.views.Home.actions.open: the constant \"7\" doesn't fit the param \"id\" of Item " ++
            "(expected int, got \"7\")",
    }});
    try expectAccepted(&.{
        // `3.0` is an integer.
        doc(".views = {" ++ home ++ ".params = {\"id\": 3.0} }} }, " ++ dialog ++ "} }}, .operations = {}"),
        // A payload field that is always there overrides a constant.
        doc(".views = {" ++ home ++ ".payload = \"IntId\", " ++
            ".params = {\"id\": \"7\"} }} }, " ++ dialog ++ "} }}, .operations = {}"),
    });
}

test "the later checks wait until the earlier ones find nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var diags: load.Diagnostics = .init(arena);
    // An unknown variable, a dropped param that isn't declared and an unreachable view.
    const machine = doc(".views = {\"Home\": .{ .kind = \"main\", .actions = {" ++
        "\"a\": .{ .do = \"stay\", .drop = [\"id\"], " ++
        ".when = " ++ present("$.nope") ++ " }} }, \"Lost\": .{ .kind = \"main\" }}, .operations = {}");
    try std.testing.expectError(error.InvalidMachine, load.load(arena, machine, types, "test.ziggy", &diags));
    try std.testing.expectEqual(2, diags.messages.items.len);
}
