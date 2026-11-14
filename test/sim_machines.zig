//! The machines of sim_test.zig, as text. The build writes each as a machine
//! file beside one copy of `types` and runs `uim-gen` on it; the test imports
//! the generated file as `sim_<name>`.

pub const Machine = struct {
    name: []const u8,
    text: []const u8,
};

const head =
    \\.format = "ui-machine/1", .start = "Home", .state = "State",
    \\.forms = {"F": "FFields"},
    \\.notifications = {"watcher": "Watched"},
;

/// The types of every machine of the tests.
pub const types =
    \\$ = any
    \\struct State { ok: bool, forms: Forms }
    \\struct Forms { F: ?Form }
    \\struct Form { valid: bool }
    \\struct FFields { title: ?bytes, amend: ?bool }
    \\struct Watched {}
    \\struct Pick { path: bytes, deep: ?bool, depth: ?int, tags: ?[]Tag }
    \\union Tag { a, b }
    \\struct Percent { percent: int }
    \\struct Why { why: bytes, again: ?Why }
;

/// A main view, a dialog that runs a blocking operation, and a concurrent
/// operation without a request. `close_when` guards the dialog's way out.
fn planted(comptime close_when: []const u8, comptime more: []const u8) []const u8 {
    return head ++
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }, "flip": .{ .do = "Op.Flip" }} },
        \\  "Dlg": .{ .kind = "dialog", .actions = {"run": .{ .do = "Op.Run" }, "close": .{ .do = "back"
    ++ close_when ++
        \\ }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {"Op.Run": .{ .then = "back" }, "Op.Flip": .{ .mode = "concurrent", .then = "stay" }},
        \\.errors = {"*": "Err"}
    ++ more;
}

const plain = planted("", "");
const with_invariant = planted("",
    \\, .invariants = {"AlwaysOk": .{ .holds = {"Variable": "$.ok", "BooleanEquals": true} }}
);
const no_way_out = planted(", .when = {\"Variable\": \"$.ok\", \"BooleanEquals\": false}", "");

/// Every kind of message has something to do here: a form, payloads with
/// values to pick, all three operation modes, cancelling and a task.
const busy = head ++
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {
    \\    "open": .{ .do = "Dlg" }, "ask": .{ .do = "Ask" }, "flip": .{ .do = "Op.Flip" },
    \\    "pick": .{ .do = "Op.Pick", .payload = "Pick" },
    \\    "slow": .{ .do = "Op.Slow" }, "push": .{ .do = "Op.Push" }, "q": .{ .do = "quit" }} },
    \\  "Dlg": .{ .kind = "dialog", .actions = {"run": .{ .do = "Op.Run" }, "close": .{ .do = "back" }} },
    \\  "Ask": .{ .kind = "dialog", .form = "F", .actions = {
    \\    "submit": .{ .do = "Op.Run", .validForm = true }, "cancel": .{ .do = "back" }} },
    \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
    \\.operations = {
    \\  "Op.Run": .{ .then = "back" },
    \\  "Op.Flip": .{ .mode = "concurrent", .then = "stay" },
    \\  "Op.Pick": .{ .mode = "concurrent", .then = "stay" },
    \\  "Op.Slow": .{ .then = "stay", .cancellable = true, .errors = {"E.Slow": "stay"} },
    \\  "Op.Push": .{ .mode = "detached", .then = "stay", .cancellable = true, .progress = "Percent" },
    \\  "Op.Bg": .{ .mode = "concurrent", .then = "stay" }},
    \\.tasks = {"Tick": .{ .op = "Op.Bg" }},
    \\.errors = {"*": "Err"},
    \\.errorData = {"E.Slow": "Why"},
    \\.invariants = {"Sane": .{ .holds = {"Variable": "$.ok", "IsBoolean": true} }}
;

pub const machines = [_]Machine{
    .{ .name = "plain", .text = plain },
    .{ .name = "with_invariant", .text = with_invariant },
    .{ .name = "no_way_out", .text = no_way_out },
    .{ .name = "busy", .text = busy },
};
