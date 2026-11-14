//! The machines of runtime_test.zig. build.zig writes each as
//! `<name>.ziggy` with `types` as its types file and runs `uim-gen` on it;
//! the test imports the generated file as `rt_<name>`.

pub const Machine = struct { name: []const u8, text: []const u8 };

/// A machine file with the standard live state, the notification `watcher`,
/// the form `F` with the field `name` and `start: Home`; `body` adds the rest.
fn doc(comptime body: []const u8) []const u8 {
    return
    \\.format = "ui-machine/1", .start = "Home",
    \\.state = "State",
    \\.notifications = {"watcher": "Watcher"},
    \\.forms = {"F": "FFields"},
    ++ body;
}

/// The types of every machine.
pub const types =
    \\$ = any
    \\struct State { ok: bool, x: ?int, forms: Forms }
    \\struct Forms { F: ?Form }
    \\struct Form { valid: bool, errors: ?{:}bytes, hints: ?{:}bytes }
    \\struct Watcher { ok: ?bool, x: ?int }
    \\struct FFields { name: ?bytes }
    \\struct N { n: int }
    \\struct MaybeN { n: ?int }
    \\struct X { x: ?bytes }
    \\struct Mode { mode: ?bytes }
    \\struct ModeX { mode: ?bytes, x: ?bytes }
    \\struct Row { n: ?int }
    \\struct Named { view: ?bytes }
    \\struct Repo { repo: bytes }
    \\struct OpRequest { op: bytes }
    \\struct Done { done: bytes }
    \\struct Conflict { files: []bytes }
    \\struct Percent { percent: int }
    \\struct Bare { ok: ?bool }
    \\
;

const quit_only =
    \\.views = {"Home": .{ .kind = "main", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
;

pub const machines = [_]Machine{
    // Nothing but views: no operation, task, form, notification or list.
    .{ .name = "bare", .text =
    \\.format = "ui-machine/1", .start = "Home", .state = "Bare",
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }, "quit": .{ .do = "quit" }} },
    \\  "Dlg": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
    \\.operations = {}, .errors = {}
    },
    .{ .name = "navigation", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }, "menu": .{ .do = "Menu" },
        \\           "fold": .{ .do = "Fold" }, "other": .{ .do = "Other" }} },
        \\  "Other": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} },
        \\  "Dlg": .{ .kind = "dialog", .actions = {"inner": .{ .do = "Dlg2" }, "close": .{ .do = "back" },
        \\      "run": .{ .do = "Op.Done" },
        \\          "fail": .{ .do = "Op.Fails" }} },
        \\  "Dlg2": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }, "home": .{ .do = "home" }} },
        \\  "Fold": .{ .kind = "foldout", .actions = {"menu": .{ .do = "Menu" }, "dlg": .{ .do = "Dlg" },
        \\           "close": .{ .do = "back" }} },
        \\  "Menu": .{ .kind = "menu", .actions = {"close": .{ .do = "back" }, "fold": .{ .do = "Fold" }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
        \\  "Swap": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
        \\},
        \\.operations = {
        \\  "Op.Done": .{ .then = "back" },
        \\  "Op.Fails": .{ .then = "stay", .errors = {"E.Swap": .{ .replace = "Swap" }, "E.Stay": "stay"} }
        \\},
        \\.errors = {"*": "Err"}
    ) },
    .{ .name = "actions", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .global = true, .actions = {
        \\    "guarded": .{ .do = "Op.A", .when = {"Variable": "$.ok", "BooleanEquals": true} },
        \\    "notHere": .{ .do = "Op.A", .when = {"Not": {"Variable": "$.view", "StringEquals": "Home"}} },
        \\    "typed": .{ .do = "R", .payload = "N" },
        \\    "withParams": .{ .do = "D", .params = {"mode": "squash"},
        \\                    .payload = "X" },
        \\    "constant": .{ .do = "ByMode", .params = {"mode": "squash"} },
        \\    "byMode": .{ .do = "ByMode", .payload = "Mode" },
        \\    "override": .{ .do = "Op.A", .then = "D" }} },
        \\  "D": .{ .kind = "dialog", .form = "F",
        \\        .params = "ModeX", .actions = {
        \\    "submit": .{ .do = "Op.A", .validForm = true }, "close": .{ .do = "back" },
        \\    "onX": .{ .do = "Home", .when = {"Variable": "$.params.x", "IsPresent": true} },
        \\    "again": .{ .do = .{ .replace = "D" } }, "fresh": .{ .do = .{ .replace = "D" }, .drop = ["x"] }} },
        \\  "Big": .{ .kind = "main", .actions = {} },
        \\  "Small": .{ .kind = "main", .actions = {} }
        \\},
        \\.operations = {"Op.A": .{ .then = "back", .params = "Mode" }},
        \\.routes = {
        \\  "R": .{ .cases = [.{ .when = {"Variable": "$.payload.n", "NumericGreaterThan": 10},
        \\    .do = "Big" }], .otherwise = "Small" },
        \\  "ByMode": .{ .cases = [.{ .when = {"Variable": "$.payload.mode", "IsPresent": true},
        \\    .do = "Big" }], .otherwise = "Small" }},
        \\.global = {"g": .{ .do = "Op.A" }, "guarded": .{ .do = "Op.A" }}
    ) },
    .{ .name = "requires", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"extra": .{ .do = "Extra" }, "ask": .{ .do = "Ask" }} },
        \\  "Extra": .{ .kind = "main", .actions = {"ask": .{ .do = "Ask" }, "run": .{ .do = "Op.Slow" }},
        \\            .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "Home" } },
        \\  "Ask": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }, "more": .{ .do = "More" }},
        \\          .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" } },
        \\  "More": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }},
        \\           .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "home" } }
        \\},
        \\.operations = {"Op.Slow": .{ .then = "stay" }}
    ) },
    .{ .name = "unrouted", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"a": .{ .do = "Op.X" }} }},
        \\.operations = {"Op.X": .{ .then = "back" }}
    ) },
    .{ .name = "loop", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"loop": .{ .do = "R" }} }},
        \\.operations = {},
        \\.routes = {"R": .{ .cases = [.{ .when = {"Variable": "$.ok", "BooleanEquals": true}, .do = "R" }],
        \\    .otherwise = "Home" }}
    ) },
    .{ .name = "error_loop", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"go": .{ .do = "Op.A" }} }},
        \\.operations = {"Op.A": .{ .then = "stay" }},
        \\.errors = {"*": "Op.A"}
    ) },
    .{ .name = "no_ground", .text = doc(
        \\.views = {"Home": .{ .kind = "dialog", .actions = {"x": .{ .do = "stay" }},
        \\  .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" } }},
        \\.operations = {}
    ) },
    .{ .name = "hooks", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .lists = {"rows": "Row"},
        \\                   .actions = {"open": .{ .do = "Dlg" }} },
        \\          "Dlg": .{ .kind = "dialog", .form = "F", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {"Op.Bg": .{ .then = "stay" }},
        \\.tasks = {"Tick": .{ .op = "Op.Bg" }}
    ) },
    .{ .name = "lists", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .lists = {"rows": "Row", "cols": "Row"},
        \\  .actions = {"open": .{ .do = "Dlg" }} },
        \\  "Dlg": .{ .kind = "dialog", .lists = {"others": "Row"}, .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {}
    ) },
    .{ .name = "view_models", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .viewModel = "Named",
        \\    .actions = {"open": .{ .do = "Bare" }} },
        \\  "Bare": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {}
    ) },
    .{ .name = "subjects", .text = doc(
        \\.views = {"Home": .{ .kind = "main",
        \\  .actions = {"named": .{ .do = "Op.Named" }, "bare": .{ .do = "Op.Bare" }} }},
        \\.operations = {
        \\  "Op.Named": .{ .then = "stay", .subject = "Repo" },
        \\  "Op.Bare": .{ .then = "stay" }}
    ) },
    .{ .name = "quit", .text = doc(quit_only) },
    .{ .name = "form", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .form = "F", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ) },
    .{ .name = "requests", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .viewModel = "Named",
        \\           .actions = {"run": .{ .do = "Op.A" }, "pure": .{ .do = "Op.P" },
        \\           "check": .{ .do = "Op.Check" },
        \\           "guarded": .{ .do = "Op.A", .when = {"Variable": "$.ok", "BooleanEquals": true} }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
        \\  "Done": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} }
        \\},
        \\.operations = {"Op.A": .{ .then = "Done" }, "Op.P": .{ .then = "Done" }, "Op.Check": .{ .then = "Done",
        \\    .errors = {"Form.Invalid": "stay"} }},
        \\.errors = {"*": "Err"}
    ) },
    .{ .name = "tasks", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"run": .{ .do = "Op.A" }, "slow": .{ .do = "Op.Slow" }} },
        \\          "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
        \\          "Elsewhere": .{ .kind = "main", .actions = {} }},
        \\.operations = {
        \\  "Op.A": .{ .then = "Elsewhere", .request = "OpRequest", .result = "Done" },
        \\  "Op.Slow": .{ .then = "Elsewhere", .cancellable = true, .progress = "Percent" },
        \\  "Op.Bg": .{ .then = "Elsewhere" }
        \\},
        \\.errors = {"Cancelled": "stay", "*": "Err"},
        \\.tasks = {"Tick": .{ .op = "Op.Bg", .when = {"Variable": "$.ok", "BooleanEquals": true} }}
    ) },
    .{ .name = "revisions", .text = doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"open": .{ .do = "Ask" }} },
        \\          "Ask": .{ .kind = "dialog", .form = "F",
        \\                    .actions = {"submit": .{ .do = "Op.A" }, "cancel": .{ .do = "back" }} },
        \\          "Sure": .{ .kind = "dialog",
        \\                     .actions = {"submit": .{ .do = "Op.B" }, "cancel": .{ .do = "back" }} }},
        \\.operations = {"Op.A": .{ .then = "Sure" }, "Op.B": .{ .then = "home" }}
    ) },
    .{ .name = "modes", .text = doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"load": .{ .do = "Op.Load",
        \\      .payload = "MaybeN" },
        \\           "save": .{ .do = "Op.Save" }, "maybeSave": .{ .do = "R" }, "loadThenSave": .{ .do = "Op.Load",
        \\               .then = "Op.Save" },
        \\           "open": .{ .do = "Dlg" }, "quit": .{ .do = "quit" }} },
        \\  "Dlg": .{ .kind = "dialog", .actions = {"push": .{ .do = "Op.Push" }, "close": .{ .do = "back" }} },
        \\  "Other": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
        \\},
        \\.operations = {"Op.Load": .{ .mode = "concurrent", .then = "stay", .result = "MaybeN" },
        \\               "Op.Push": .{ .mode = "detached", .then = "back", .cancellable = true },
        \\               "Op.Save": .{ .then = "Other" }},
        \\.routes = {"R": .{ .cases = [.{ .when = {"Variable": "$.ok", "BooleanEquals": true}, .do = "Other" }],
        \\    .otherwise = "Op.Save" }},
        \\.errors = {"*": "Err"}
    ) },
    .{ .name = "error_data", .text = doc(
        \\.errorData = {"E.Conflict": "Conflict", "E.Lost": "Done"},
        \\.views = {"Home": .{ .kind = "main", .actions = {"go": .{ .do = "Op.Go" }} },
        \\          "Conflicts": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
        \\          "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {"Op.Go": .{ .then = "stay", .errors = {"E.Conflict": "Conflicts"} },
        \\               "Op.Bg": .{ .then = "stay" }},
        \\.errors = {"*": "Err"},
        \\.tasks = {"Tick": .{ .op = "Op.Bg" }}
    ) },
};
