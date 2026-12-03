//! The checks of a machine that Zig's compiler doesn't make (src/check.zig):
//! each test compiles a small machine with one mistake and reads the problem
//! `uim.Compiled` would fail the compilation with.

const std = @import("std");
const uim = @import("uim");
const Machine = uim.Machine;
const View = uim.def.View;
const Action = uim.def.Action;
const Operation = uim.def.Operation;

const State = struct {
    ok: bool = true,
};
const Id = struct { id: []const u8 };
const MaybeId = struct { id: ?[]const u8 = null };
const Name = struct { name: ?[]const u8 = null };

const conditions = struct {
    pub fn ok(value: bool) bool {
        return value;
    }
};

const close: Action = .{ .name = .close, .do = .back };

/// A main view `Home` with `actions`.
fn home(comptime actions: []const Action) View {
    return .{ .name = .Home, .kind = .main, .actions = actions };
}

/// A dialog `Item` that requires an `id`.
const item: View = .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{close} };

fn machineOf(comptime views: []const View, comptime operations: []const Operation) Machine {
    return .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .views = views,
        .operations = operations,
    };
}

fn expectProblem(comptime machine: Machine, expected: []const u8) !void {
    const problem = comptime uim.Compiled(machine).problem;
    try std.testing.expectEqualStrings(expected, problem orelse "no problem");
}

fn expectFine(comptime machine: Machine) !void {
    const problem = comptime uim.Compiled(machine).problem;
    try std.testing.expectEqual(null, problem);
}

test "everything can be reached from start or a task" {
    try expectProblem(
        machineOf(&.{ home(&.{}), .{ .name = .Lost, .kind = .main } }, &.{}),
        "views.Lost: can't be reached from \"start\", an app action or a task",
    );
    try expectProblem(
        machineOf(&.{home(&.{})}, &.{.{ .name = .@"Op.Idle", .then = .stay }}),
        "operations.Op.Idle: can't be reached from \"start\", an app action or a task",
    );
    // A task reaches its operation, an error route its view, a requires its otherwise.
    comptime var machine = machineOf(
        &.{
            home(&.{.{ .name = .go, .do = .to(.@"Op.Go") }}),
            .{ .name = .Err, .kind = .dialog, .actions = &.{close} },
            .{ .name = .Else, .kind = .main, .requires = .{ .holds = .ok, .otherwise = .to(.Home) } },
        },
        &.{
            .{ .name = .@"Op.Go", .then = .to(.Else), .errors = &.{.{ .name = .any, .do = .to(.Err) }} },
            .{ .name = .@"Op.Bg", .then = .stay },
        },
    );
    machine.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.Bg", .when = .ok }};
    try expectFine(machine);
    // A task's call follows no target: what only its operation leads to is reached by nothing,
    // its `then` and its error routes alike, and so is a fallback only it would leave an error to.
    comptime var task_then = machineOf(&.{
        home(&.{}),
        .{ .name = .Done, .kind = .dialog, .actions = &.{close} },
    }, &.{.{ .name = .@"Op.Bg", .then = .to(.Done) }});
    task_then.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.Bg" }};
    try expectProblem(task_then, "views.Done: can't be reached from \"start\", an app action or a task");
    comptime var task_error = machineOf(&.{
        home(&.{}),
        .{ .name = .Err, .kind = .dialog, .actions = &.{close} },
    }, &.{.{ .name = .@"Op.Bg", .then = .stay, .errors = &.{.{ .name = .any, .do = .to(.Err) }} }});
    task_error.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.Bg" }};
    try expectProblem(task_error, "views.Err: can't be reached from \"start\", an app action or a task");
    comptime var task_fallback = machineOf(&.{home(&.{})}, &.{.{ .name = .@"Op.Bg", .then = .stay }});
    task_fallback.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.Bg" }};
    task_fallback.errors = &.{.{ .name = .any, .do = .stay }};
    try expectProblem(task_fallback, "errors.any: no operation leaves an error to it");
}

test "an action has one payload type in the whole machine" {
    const pick: Action = .{ .name = .pick, .do = .back, .payload = Id };
    const pick_name: Action = .{ .name = .pick, .do = .back, .payload = Name };
    const pick_none: Action = .{ .name = .pick, .do = .back };
    const open: Action = .{ .name = .open, .do = .to(.Item), .payload = Id };
    const dialog = struct {
        fn of(comptime actions: []const Action) View {
            return .{ .name = .Item, .kind = .dialog, .params = Id, .actions = actions };
        }
    }.of;
    try expectProblem(
        machineOf(&.{ home(&.{ open, pick }), dialog(&.{ close, pick_name }) }, &.{}),
        "views.Item.actions.pick: the action takes check_test.Name, but check_test.Id in " ++
            "views.Home.actions.pick; an action has one payload type in the whole machine",
    );
    try expectProblem(
        machineOf(&.{ home(&.{ open, pick }), dialog(&.{ close, pick_none }) }, &.{}),
        "views.Item.actions.pick: the action takes no payload, but check_test.Id in " ++
            "views.Home.actions.pick; an action has one payload type in the whole machine",
    );
    try expectFine(machineOf(&.{ home(&.{ open, pick }), dialog(&.{ close, pick }) }, &.{}));
}

test "the parts of a machine fit" {
    try expectProblem(
        machineOf(&.{ home(&.{}), home(&.{}) }, &.{}),
        "views.Home: the name is already defined",
    );
    try expectProblem(
        machineOf(&.{home(&.{ close, close })}, &.{}),
        "views.Home.actions.close: the action is already defined",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .go, .do = .stay, .when = .missing }})}, &.{}),
        "views.Home.actions.go: the conditions have no \"missing\"",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .go, .do = .stay, .valid_form = true }})}, &.{}),
        "views.Home.actions.go: \"valid_form\" is used on a view without a form",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .go, .do = .stay, .then = .back }})}, &.{}),
        "views.Home.actions.go: \"then\" needs a \"do\" that is an operation",
    );
    try expectProblem(
        machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Dlg) }}), .{ .name = .Dlg, .kind = .dialog } }, &.{}),
        "views.Dlg: a view that is not a main view needs an action, so it can be left",
    );
    comptime var main_requires = home(&.{});
    main_requires.requires = comptime .{ .holds = .ok, .otherwise = .back };
    try expectProblem(machineOf(&.{main_requires}, &.{}), "views.Home.requires: \"otherwise\" must be a view");
    // The view a main view's `otherwise` names takes its place at the bottom of the stack.
    main_requires.requires = comptime .{ .holds = .ok, .otherwise = .to(.Dlg) };
    const dlg: View = .{ .name = .Dlg, .kind = .dialog, .actions = &.{close} };
    try expectProblem(
        machineOf(&.{ main_requires, dlg }, &.{}),
        "views.Home.requires: \"otherwise\" of a main view must be a main view, which takes its place " ++
            "under the views over it, but Dlg is a dialog",
    );
    comptime var forms = machineOf(&.{home(&.{})}, &.{});
    forms.forms = comptime &.{.{ .name = .G, .type = Id }};
    try expectProblem(forms, "forms.G.id: a field of a form is ?T, so that an edit can leave it out");
    forms.forms = comptime &.{ .{ .name = .G, .type = Name }, .{ .name = .G, .type = Name } };
    try expectProblem(forms, "forms.G: the name is already defined");
    comptime var own = machineOf(&.{home(&.{})}, &.{});
    own.error_data = comptime &.{.{ .name = .Cancelled, .type = Id }};
    try expectProblem(own, "error_data.Cancelled: the runtime raises this error itself, without data");
    comptime var core = machineOf(&.{home(&.{})}, &.{});
    core.core_errors = comptime &.{.Busy};
    try expectProblem(core, "core_errors.Busy: the runtime raises this error itself");
    core.core_errors = comptime &.{ .@"Form.Invalid", .@"Form.Invalid" };
    try expectProblem(core, "core_errors.Form.Invalid: the error is already listed");
    core.core_errors = comptime &.{.@"Form.Invalid"};
    core.other_errors = comptime &.{.@"Form.Invalid"};
    try expectProblem(
        core,
        "core_errors.Form.Invalid: the error is also one of other_errors; a core error is declared here alone",
    );
    core.other_errors = comptime &.{};
    try expectFine(core);
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .run, .do = .to(.@"Op.X") }})}, &.{
            .{ .name = .@"Op.X", .then = .stay, .subject = true },
        }),
        "operations.Op.X: it has a subject, but the machine names no subject type",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .run, .do = .to(.@"Op.X") }})}, &.{
            .{ .name = .@"Op.X", .then = .stay, .reads = true },
        }),
        "operations.Op.X: it reads its subject, but has none: set \"subject\", or leave out \"reads\"",
    );
    comptime var with_form = home(&.{.{ .name = .submit, .do = .stay, .valid_form = true }});
    with_form.form = .F;
    comptime var fine = machineOf(&.{with_form}, &.{});
    fine.forms = comptime &.{.{ .name = .F, .type = Name }};
    try expectFine(fine);
}

test "params, a view model and a payload are structs, and where one isn't is named" {
    comptime var params = home(&.{});
    params.params = u8;
    try expectProblem(machineOf(&.{params}, &.{}), "views.Home: u8 must be a struct");
    comptime var model = home(&.{});
    model.view_model = u8;
    try expectProblem(machineOf(&.{model}, &.{}), "views.Home: u8 must be a struct");
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .pick, .do = .stay, .payload = u8 }})}, &.{}),
        "views.Home.actions.pick: a payload is a struct",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .run, .do = .to(.@"Op.X") }})}, &.{
            .{ .name = .@"Op.X", .then = .stay, .params = u8 },
        }),
        "operations.Op.X: u8 must be a struct",
    );
    comptime var window = windowed(&.{}, &.{});
    window.windows = comptime &.{
        .{ .name = .Doc, .params = u8, .state = DocState, .start = .to(.Home) },
        .{ .name = .Lib, .state = LibState, .start = .to(.Shelf) },
    };
    try expectProblem(window, "windows.Doc: u8 must be a struct");
}

/// `machine` with the one condition `cond`, whose function `holds` declares.
fn withCondition(comptime machine: Machine, comptime cond: uim.def.Condition, comptime holds: type) Machine {
    comptime var out = machine;
    out.conditions = &.{cond};
    out.holds = holds;
    return out;
}

/// Functions of conditions, each of another form.
const functions = struct {
    pub fn ok(value: bool) bool {
        return value;
    }
    pub fn path(p: []const u8) bool {
        return p.len != 0;
    }
    pub fn whole(s: *const State) bool {
        return s.ok;
    }
    pub fn copy(s: State) u8 {
        return @intFromBool(s.ok);
    }
    pub const constant = true;
};

test "a condition's function takes the variables it reads, each of its type" {
    const go: Action = comptime .{ .name = .go, .do = .stay, .when = .ok };
    const base = comptime machineOf(&.{home(&.{go})}, &.{});
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{ .state(.ok), .live } }, functions),
        "conditions.ok: it reads 2 variables, but its function takes 1 parameter",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{.live} }, functions),
        "conditions.ok: it reads the live state, but its function takes a bool there; " ++
            "it takes a check_test.State or a *const check_test.State",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{.view} }, functions),
        "conditions.ok: it reads the view, a View, but its function takes a bool there",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{.state(.@"ok.deeper")} }, functions),
        "conditions.ok: the live state has no ok.deeper",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{.param(.nope)} }, functions),
        "conditions.ok: it reads the param \"nope\", which no view, operation or payload declares",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = &.{.state(.ok)} }, struct {}),
        "conditions.ok: holds has no function \"ok\"",
    );
    const constant: Action = comptime .{ .name = .go, .do = .stay, .when = .constant };
    try expectProblem(
        withCondition(machineOf(&.{home(&.{constant})}, &.{}), .{ .name = .constant }, functions),
        "conditions.constant: holds.constant is a bool, not a function",
    );
    const copy: Action = comptime .{ .name = .go, .do = .stay, .when = .copy };
    try expectProblem(
        withCondition(machineOf(&.{home(&.{copy})}, &.{}), .{ .name = .copy, .reads = &.{.live} }, functions),
        "conditions.copy: its function returns a u8, not a bool",
    );
    comptime var twice = base;
    twice.conditions = comptime &.{ .{ .name = .ok, .reads = &.{.state(.ok)} }, .{ .name = .ok } };
    try expectProblem(twice, "conditions.ok: the name is already defined");
    // The live state whole, by pointer; and a param of the type of the view's or `?` of it.
    const whole: Action = comptime .{ .name = .go, .do = .stay, .when = .whole };
    const by_pointer = comptime machineOf(&.{home(&.{whole})}, &.{});
    try expectFine(withCondition(by_pointer, .{ .name = .whole, .reads = &.{.live} }, functions));
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .path };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, reveal } };
    const open: Action = comptime .{ .name = .open, .do = .to(.Item), .payload = Id };
    const with_file = comptime machineOf(&.{ home(&.{open}), file }, &.{});
    const reads_id: uim.def.Condition = .{ .name = .path, .reads = &.{.param(.id)} };
    try expectProblem(
        withCondition(with_file, reads_id, struct {
            pub fn path(id: u8) bool {
                return id != 0;
            }
        }),
        "conditions.path: it reads the param id, a []const u8, but its function takes a u8 there",
    );
    try expectFine(withCondition(with_file, reads_id, functions));
}

/// A route whose condition takes the view as a `View`, where it may be null.
const RoutedView = struct {
    const machine: Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .notHome, .reads = &.{.view} }},
        .holds = RoutedView,
        .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .pick, .do = .to(.Pick) }} }},
        .routes = &.{.{ .name = .Pick, .cases = &.{.{ .when = .notHome, .do = .stay }}, .otherwise = .stay }},
    };
    const M = uim.Compiled(machine);

    pub fn notHome(view: M.View) bool {
        return view != .Home;
    }
};

test "a condition reads only what its place has" {
    const Pick = struct { id: []const u8 };
    const go: Action = comptime .{ .name = .go, .do = .stay, .when = .ok };
    try expectProblem(
        withCondition(machineOf(&.{home(&.{go})}, &.{}), .{ .name = .ok, .reads = &.{.payload} }, struct {
            pub fn ok(_: anytype) bool {
                return true;
            }
        }),
        "views.Home.actions.go: the condition \"ok\" reads the payload, which only a route has",
    );
    comptime var ticking = machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = Pick }}), item }, &.{
        .{ .name = .@"Op.X", .then = .stay },
    });
    ticking.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.X", .when = .path }};
    try expectProblem(
        withCondition(ticking, .{ .name = .path, .reads = &.{.param(.id)} }, functions),
        "tasks.Tick: the condition \"path\" reads the param id, which a task doesn't have",
    );
    comptime var routed = machineOf(&.{home(&.{.{ .name = .pick, .do = .to(.Pick) }})}, &.{});
    routed.routes = comptime &.{.{ .name = .Pick, .cases = &.{.{ .when = .ok, .do = .stay }}, .otherwise = .stay }};
    try expectProblem(
        withCondition(routed, .{ .name = .ok, .reads = &.{.params} }, functions),
        "routes.Pick.cases[0]: the condition \"ok\" reads the params, which a route doesn't have: " ++
            "it reads the context",
    );
    try expectProblem(
        RoutedView.machine,
        "routes.Pick.cases[0]: the condition \"notHome\" reads the view, a ?View in a route, " ++
            "where no view may be open yet, but its function takes a View",
    );
    // The params of a view's own action are the view's.
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .whole };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, reveal } };
    try expectProblem(
        withCondition(machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = Pick }}), file }, &.{}), .{
            .name = .whole,
            .reads = &.{.params},
        }, functions),
        "views.Item.actions.reveal: the condition \"whole\" reads the params, a check_test.Id here, " ++
            "but its function takes a *const check_test.State",
    );
}

/// The reasons of the conditions below.
const Why = enum { off, gone };
const Other = enum { off };
const Open = enum(u8) { off, _ };
const NoWhy = enum {};

/// Functions of conditions that name their reasons, each of another form.
const reasoned = struct {
    pub fn ok(value: bool) uim.Holds(Why) {
        return if (value) .yes else .{ .no = .off };
    }
    /// Gives `gone` for no value.
    pub fn some(value: bool) uim.Holds(Why) {
        return if (value) .yes else .{ .no = .off };
    }
    pub fn other(value: bool) uim.Holds(Other) {
        return if (value) .yes else .{ .no = .off };
    }
    pub fn plain(value: bool) bool {
        return value;
    }
    pub fn path(p: []const u8) uim.Holds(Why) {
        return if (p.len != 0) .yes else .{ .no = .off };
    }
    pub fn maybePath(p: ?[]const u8) uim.Holds(Why) {
        return if (p == null) .{ .no = .gone } else if (p.?.len == 0) .{ .no = .off } else .yes;
    }
    pub fn view(v: anytype) uim.Holds(Why) {
        _ = v;
        return .yes;
    }
};

test "a condition that names its reasons returns them in a uim.Holds, and an action is withheld for each" {
    const go: Action = comptime .{ .name = .go, .do = .stay, .when = .ok };
    const base = comptime machineOf(&.{home(&.{go})}, &.{});
    const reads_ok: []const uim.def.Read = &.{.state(.ok)};
    const other: Action = comptime .{ .name = .go, .do = .stay, .when = .other };
    const reads_other: uim.def.Condition = .{ .name = .other, .reads = &.{.state(.ok)}, .why = Other };
    try expectFine(withCondition(machineOf(&.{home(&.{other})}, &.{}), reads_other, reasoned));
    // Its reasons are an exhaustive enum with a value.
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok, .why = State }, reasoned),
        "conditions.ok: its reasons, check_test.State, are not an enum",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok, .why = Open }, reasoned),
        "conditions.ok: its reasons, check_test.Open, are not an exhaustive enum: every way it fails is a value",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok, .why = NoWhy }, reasoned),
        "conditions.ok: its reasons, check_test.NoWhy, have no value: a condition that can fail fails for a reason",
    );
    // Its function returns them, and one that names none returns a bool.
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok, .why = Why }, functions),
        "conditions.ok: it names its reasons, so its function returns a uim.Holds(check_test.Why), not a bool",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok, .why = Other }, reasoned),
        "conditions.ok: it names its reasons, so its function returns a uim.Holds(check_test.Other), " ++
            "not a uim.Holds(check_test.Why)",
    );
    try expectProblem(
        withCondition(base, .{ .name = .ok, .reads = reads_ok }, reasoned),
        "conditions.ok: its function returns a uim.Holds(check_test.Why), not a bool; " ++
            "a condition whose function says why names its reasons in `why`",
    );
}

test "every reason of a condition is given in a view where an action's `when` names it" {
    const go: Action = comptime .{ .name = .go, .do = .stay, .when = .some };
    const some: uim.def.Condition = .{ .name = .some, .reads = &.{.state(.ok)}, .why = Why };
    try expectProblem(
        withCondition(machineOf(&.{home(&.{go})}, &.{}), some, reasoned),
        "conditions.some: it gives the reason gone for no value of what it reads, " ++
            "in any view where an action's `when` names it and can hold",
    );
    // A reason given only where the condition can't hold is not given: the action is never there.
    const reads_ok: []const uim.def.Read = &.{.state(.ok)};
    comptime var ticking = machineOf(&.{home(&.{})}, &.{.{ .name = .@"Op.X", .then = .stay }});
    ticking.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.X", .when = .ok }};
    try expectProblem(
        withCondition(ticking, .{ .name = .ok, .reads = reads_ok, .why = Why }, reasoned),
        "conditions.ok: it names its reasons, but no action's `when` names it, so no action is withheld for one",
    );
    // A condition that reads only the view and holds, and one not tried, give every reason they name.
    const looks: Action = comptime .{ .name = .go, .do = .stay, .when = .view };
    const view: uim.def.Condition = .{ .name = .view, .reads = &.{.view}, .why = Why };
    try expectProblem(
        withCondition(machineOf(&.{home(&.{looks})}, &.{}), view, reasoned),
        "conditions.view: it gives the reason off for no value of what it reads, " ++
            "in any view where an action's `when` names it and can hold",
    );
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .path };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, reveal } };
    const open: Action = comptime .{ .name = .open, .do = .to(.Item), .payload = Id };
    const reads_id: uim.def.Condition = .{ .name = .path, .reads = &.{.param(.id)}, .why = Why };
    try expectFine(withCondition(machineOf(&.{ home(&.{open}), file }, &.{}), reads_id, reasoned));
}

test "a condition that names its reasons takes as a ?T a param its view holds as one" {
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .path };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = MaybeId, .actions = &.{ close, reveal } };
    const open: Action = comptime .{ .name = .open, .do = .to(.Item), .payload = Id };
    const with_file = comptime machineOf(&.{ home(&.{open}), file }, &.{});
    try expectProblem(
        withCondition(with_file, .{ .name = .path, .reads = &.{.param(.id)}, .why = Why }, reasoned),
        "views.Item.actions.reveal: the condition \"path\" names its reasons, but its function takes the param id " ++
            "as a []const u8, which is not called while the param is null here: it takes a ?[]const u8",
    );
    const maybe: uim.def.Condition = .{ .name = .maybePath, .reads = &.{.param(.id)}, .why = Why };
    const reveal_maybe: Action = comptime .{ .name = .reveal, .do = .back, .when = .maybePath };
    const maybe_file: View = comptime .{
        .name = .Item,
        .kind = .dialog,
        .params = MaybeId,
        .actions = &.{ close, reveal_maybe },
    };
    try expectFine(withCondition(machineOf(&.{ home(&.{open}), maybe_file }, &.{}), maybe, reasoned));
    // So does a global action, in each view that accepts it.
    comptime var global = machineOf(&.{
        home(&.{open}),
        .{ .name = .Item, .kind = .dialog, .global = true, .params = MaybeId, .actions = &.{close} },
    }, &.{});
    global.global = comptime &.{reveal};
    try expectProblem(
        withCondition(global, .{ .name = .path, .reads = &.{.param(.id)}, .why = Why }, reasoned),
        "global.actions.reveal in views.Item: the condition \"path\" names its reasons, but its function takes " ++
            "the param id as a []const u8, which is not called while the param is null here: it takes a ?[]const u8",
    );
}

/// `machine` with the projections `projections`.
fn withProjections(comptime machine: Machine, comptime projections: []const uim.def.Projection) Machine {
    comptime var out = machine;
    out.projections = projections;
    return out;
}

const Kind = enum { file, folder };

/// Functions of conditions that read a projection.
const projected = struct {
    pub fn ok(value: bool) bool {
        return value;
    }
    pub fn small(value: u8) bool {
        return value != 0;
    }
    pub fn maybe(value: ?bool) bool {
        return value orelse false;
    }
    pub fn why(value: bool) uim.Holds(Why) {
        return if (value) .yes else .{ .no = .off };
    }
    pub fn whyMaybe(value: ?bool) uim.Holds(Why) {
        return if (value == null) .{ .no = .gone } else if (value.?) .yes else .{ .no = .off };
    }
};

test "a projection is declared once, takes a param and answers with few values, and is read where a param is" {
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .ok };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, reveal } };
    const open: Action = comptime .{ .name = .open, .do = .to(.Item), .payload = Id };
    const base = comptime machineOf(&.{ home(&.{open}), file }, &.{});
    const movable: uim.def.Projection = .{ .name = .movable, .of = .param(.id), .type = bool };
    const reads: uim.def.Condition = .{ .name = .ok, .reads = &.{.projection(.movable)} };
    try expectFine(withProjections(withCondition(base, reads, projected), &.{movable}));
    // An answer of a bool, an exhaustive enum or an optional of one.
    try expectFine(withProjections(withCondition(base, .{ .name = .ok, .reads = &.{.projection(.kind)} }, struct {
        pub fn ok(kind: ?Kind) bool {
            return kind == .folder;
        }
    }), &.{.{ .name = .kind, .of = .param(.id), .type = ?Kind }}));
    try expectProblem(
        withCondition(base, reads, projected),
        "conditions.ok: it reads the projection \"movable\", which the machine doesn't declare",
    );
    try expectProblem(
        withProjections(withCondition(base, reads, projected), &.{ movable, movable }),
        "projections.movable: the name is already defined",
    );
    const reading = comptime withCondition(base, reads, projected);
    try expectProblem(
        withProjections(reading, &.{.{ .name = .movable, .of = .param(.id), .type = Id }}),
        "projections.movable: its answer, a check_test.Id, has too many values to try; " ++
            "a projection answers a bool, an exhaustive enum or an optional of one",
    );
    try expectProblem(
        withProjections(reading, &.{.{ .name = .movable, .of = .param(.id), .type = u8 }}),
        "projections.movable: its answer, a u8, has too many values to try; " ++
            "a projection answers a bool, an exhaustive enum or an optional of one",
    );
    // Its argument is a param the machine declares.
    try expectProblem(
        withProjections(reading, &.{.{ .name = .movable, .of = .live, .type = bool }}),
        "projections.movable: it takes the live state, but a projection takes a param, `.param(.name)`; " ++
            "one that takes nothing is the live state",
    );
    try expectProblem(
        withProjections(withCondition(base, reads, projected), &.{
            .{ .name = .movable, .of = .state(.ok), .type = bool },
        }),
        "projections.movable: it takes the state ok, but a projection takes a param, `.param(.name)`; " ++
            "one that takes nothing is the live state",
    );
    try expectProblem(
        withProjections(withCondition(base, reads, projected), &.{
            .{ .name = .movable, .of = .param(.nope), .type = bool },
        }),
        "projections.movable: it takes the param \"nope\", which no view, operation or payload declares",
    );
    // The function takes the answer, or `?` of it.
    const small: Action = comptime .{ .name = .reveal, .do = .back, .when = .small };
    const small_file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, small } };
    try expectProblem(
        withProjections(withCondition(machineOf(&.{ home(&.{open}), small_file }, &.{}), .{
            .name = .small,
            .reads = &.{.projection(.movable)},
        }, projected), &.{movable}),
        "conditions.small: it reads the projection movable, a bool, but its function takes a u8 there",
    );
    const maybe: Action = comptime .{ .name = .reveal, .do = .back, .when = .maybe };
    const maybe_file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, maybe } };
    try expectFine(withProjections(withCondition(machineOf(&.{ home(&.{open}), maybe_file }, &.{}), .{
        .name = .maybe,
        .reads = &.{.projection(.movable)},
    }, projected), &.{movable}));
    // Not in a task or a source, which hold no param.
    comptime var ticking = withProjections(withCondition(base, reads, projected), &.{movable});
    ticking.operations = comptime &.{.{ .name = .@"Op.X", .then = .stay }};
    ticking.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.X", .when = .ok }};
    try expectProblem(
        ticking,
        "tasks.Tick: the condition \"ok\" reads the projection movable, which a task doesn't have",
    );
    // A condition with reasons takes the answer as a `?A` where the view holds the param as a `?T`.
    const asks: Action = comptime .{ .name = .reveal, .do = .back, .when = .why };
    const maybe_id: View = comptime .{
        .name = .Item,
        .kind = .dialog,
        .params = MaybeId,
        .actions = &.{ close, asks },
    };
    try expectProblem(
        withProjections(withCondition(machineOf(&.{ home(&.{open}), maybe_id }, &.{}), .{
            .name = .why,
            .reads = &.{.projection(.movable)},
            .why = Why,
        }, projected), &.{movable}),
        "views.Item.actions.reveal: the condition \"why\" names its reasons, but its function takes the projection " ++
            "movable as a bool, which is not called while the param id is null here: it takes a ?bool",
    );
    const asks_maybe: Action = comptime .{ .name = .reveal, .do = .back, .when = .whyMaybe };
    const maybe_asks: View = comptime .{
        .name = .Item,
        .kind = .dialog,
        .params = MaybeId,
        .actions = &.{ close, asks_maybe },
    };
    try expectFine(withProjections(withCondition(machineOf(&.{ home(&.{open}), maybe_asks }, &.{}), .{
        .name = .whyMaybe,
        .reads = &.{.projection(.movable)},
        .why = Why,
    }, projected), &.{movable}));
}

test "an app core answers the projections of its machine, in a hook that only reads" {
    const reveal: Action = comptime .{ .name = .reveal, .do = .back, .when = .ok };
    const file: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{ close, reveal } };
    const open: Action = comptime .{ .name = .open, .do = .to(.Item), .payload = Id };
    const M = uim.Compiled(withProjections(
        withCondition(machineOf(&.{ home(&.{open}), file }, &.{}), .{
            .name = .ok,
            .reads = &.{.projection(.movable)},
        }, projected),
        &.{.{ .name = .movable, .of = .param(.id), .type = bool }},
    ));
    const Mute = struct {
        pub fn state() void {}
    };
    const Answers = struct {
        pub fn state() void {}
        pub fn project(_: *const @This()) void {}
    };
    const Writes = struct {
        pub fn state() void {}
        pub fn project(_: *@This()) void {}
    };
    try std.testing.expectEqualStrings(
        @typeName(Mute) ++ " has no `project` hook for the machine's projections",
        comptime uim.check.appCore(Mute, M).?,
    );
    try std.testing.expectEqual(null, comptime uim.check.appCore(Answers, M));
    try std.testing.expectEqualStrings(
        @typeName(Writes) ++ ".project must take *const " ++ @typeName(Writes) ++ ": it only reads",
        comptime uim.check.appCore(Writes, M).?,
    );
    // A machine without projections needs none.
    try std.testing.expectEqual(null, comptime uim.check.appCore(Mute, uim.Compiled(machineOf(&.{home(&.{})}, &.{}))));
}

test "every required param is supplied on every way to a view or operation" {
    const open: Action = comptime .{ .name = .open, .do = .to(.Item) };
    try expectProblem(
        machineOf(&.{ home(&.{open}), item }, &.{}),
        "views.Home.actions.open: reaches Item without its required params: id",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .open, .do = .to(.@"Op.X") }})}, &.{
            .{ .name = .@"Op.X", .then = .stay, .params = Id },
        }),
        "views.Home.actions.open: reaches Op.X without its required params: id",
    );
    // Through a route, and through the `then` of an operation.
    comptime var routed = machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Pick) }}), item }, &.{
        .{ .name = .@"Op.X", .then = .to(.Item) },
    });
    routed.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .stay }},
        .otherwise = .to(.@"Op.X"),
    }};
    try expectProblem(routed, "views.Home.actions.open: reaches Item without its required params: id");
    // `start`, a task and a `requires` supply nothing.
    comptime var started = machineOf(&.{ home(&.{}), item }, &.{});
    started.start = comptime .to(.Item);
    try expectProblem(started, "views.Home: can't be reached from \"start\", an app action or a task");
    comptime var ticking = machineOf(&.{home(&.{})}, &.{.{ .name = .@"Op.X", .then = .stay, .params = Id }});
    ticking.tasks = comptime &.{.{ .name = .Tick, .op = .@"Op.X" }};
    try expectProblem(ticking, "tasks.Tick: reaches Op.X without its required params: id");

    // Supplied by the payload, by a constant, or by the view the action is sent in.
    try expectFine(machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = Id }}), item }, &.{}));
    try expectFine(machineOf(
        &.{ home(&.{.{ .name = .open, .do = .to(.Item), .params = .of(.{ .id = "7" }) }}), item },
        &.{},
    ));
    const again: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{
        close,
        .{ .name = .more, .do = .to(.@"Op.X") },
    } };
    const with_payload = comptime home(&.{.{ .name = .open, .do = .to(.Item), .payload = Id }});
    try expectFine(machineOf(&.{ with_payload, again }, &.{.{ .name = .@"Op.X", .then = .back, .params = Id }}));
    // A payload supplies only the fields that aren't optional.
    try expectProblem(
        machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = MaybeId }}), item }, &.{}),
        "views.Home.actions.open: reaches Item without its required params: id",
    );
}

test "a case or the otherwise of a route supplies the params its constants set, on its own way" {
    const open: Action = comptime .{ .name = .open, .do = .to(.Pick) };
    // The case supplies `id`, the otherwise doesn't: the way through the otherwise lacks it.
    comptime var one_way = machineOf(&.{ home(&.{open}), item }, &.{});
    one_way.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .to(.Item), .params = .of(.{ .id = "7" }) }},
        .otherwise = .to(.Item),
    }};
    try expectProblem(one_way, "views.Home.actions.open: reaches Item without its required params: id");
    // Both ways supply it, the otherwise with constants of its own.
    comptime var both = one_way;
    both.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .to(.Item), .params = .of(.{ .id = "7" }) }},
        .otherwise = .to(.Item),
        .otherwise_params = .of(.{ .id = "8" }),
    }};
    try expectFine(both);
    // Through an operation and its `then`, from a route after the one that set it.
    comptime var chained = machineOf(&.{ home(&.{open}), item }, &.{
        .{ .name = .@"Op.X", .then = .to(.Next), .params = Id },
    });
    chained.routes = comptime &.{
        .{ .name = .Pick, .cases = &.{}, .otherwise = .to(.@"Op.X"), .otherwise_params = .of(.{ .id = "7" }) },
        .{ .name = .Next, .cases = &.{.{ .when = .ok, .do = .to(.Item) }}, .otherwise = .stay },
    };
    try expectFine(chained);
    // A way that reaches a node with less than one before it is followed again: the otherwise is
    // followed first, and supplies `id`.
    comptime var twice = machineOf(&.{ home(&.{open}), item }, &.{.{ .name = .@"Op.X", .then = .to(.Item) }});
    twice.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .to(.@"Op.X") }},
        .otherwise = .to(.@"Op.X"),
        .otherwise_params = .of(.{ .id = "7" }),
    }};
    try expectProblem(twice, "views.Home.actions.open: reaches Item without its required params: id");
    // A constant of a route's way is never null either.
    comptime var nulled = both;
    nulled.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .to(.Item), .params = .of(.{ .id = null }) }},
        .otherwise = .to(.Item),
        .otherwise_params = .of(.{ .id = "8" }),
    }};
    try expectProblem(nulled, "routes.Pick.cases[0]: the constant \"id\" is null; a constant sets a value");
    nulled.routes = comptime &.{.{
        .name = .Pick,
        .cases = &.{.{ .when = .ok, .do = .to(.Item), .params = .of(.{ .id = "7" }) }},
        .otherwise = .to(.Item),
        .otherwise_params = .of(.{ .id = null }),
    }};
    try expectProblem(nulled, "routes.Pick.otherwise: the constant \"id\" is null; a constant sets a value");
}

test "a constant is never null" {
    const nulled: View = comptime .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{
        close,
        .{ .name = .more, .do = .replace(.Item), .params = .of(.{ .id = null }) },
    } };
    try expectProblem(
        machineOf(&.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = Id }}), nulled }, &.{}),
        "views.Item.actions.more: the constant \"id\" is null; a constant sets a value",
    );
}

test "a global action is checked in every global view it is sent in" {
    comptime var with_params = home(&.{.{ .name = .open, .do = .to(.Item), .payload = Id }});
    with_params.global = true;
    comptime var global_item = item;
    global_item.global = true;
    comptime var machine = machineOf(
        &.{ with_params, global_item },
        &.{.{ .name = .@"Op.X", .then = .stay, .params = Id }},
    );
    machine.global = comptime &.{.{ .name = .run, .do = .to(.@"Op.X") }};
    try expectProblem(machine, "global.actions.run (sent in Home): reaches Op.X without its required params: id");
    // A view's own action of that name wins.
    with_params.actions = comptime &.{
        .{ .name = .open, .do = .to(.Item), .payload = Id },
        .{ .name = .run, .do = .stay },
    };
    machine.views = comptime &.{ with_params, global_item };
    try expectFine(machine);
}

test "a detached operation doesn't continue with a blocking one, and its error routes close no view" {
    const go = comptime home(&.{.{ .name = .go, .do = .to(.@"Op.Sync") }});
    try expectProblem(
        machineOf(&.{go}, &.{
            .{ .name = .@"Op.Sync", .mode = .detached, .then = .to(.@"Op.Save") },
            .{ .name = .@"Op.Save", .then = .stay },
        }),
        "operations.Op.Sync: the \"then\" of a detached operation can't start a blocking or detached one",
    );
    try expectProblem(
        machineOf(&.{go}, &.{
            .{ .name = .@"Op.Sync", .mode = .detached, .then = .stay, .errors = &.{.{ .name = .@"E.X", .do = .back }} },
        }),
        "operations.Op.Sync.errors.E.X: the error route of a detached operation can't close a view",
    );
    comptime var global_route = machineOf(&.{go}, &.{.{ .name = .@"Op.Sync", .mode = .detached, .then = .stay }});
    global_route.errors = comptime &.{.{ .name = .any, .do = .home }};
    try expectProblem(
        global_route,
        "errors.any: the detached operation Op.Sync leaves an error to it, so it can't close a view",
    );
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .go, .do = .to(.@"Op.Sync"), .then = .to(.@"Op.Save") }})}, &.{
            .{ .name = .@"Op.Sync", .mode = .detached, .then = .stay },
            .{ .name = .@"Op.Save", .then = .stay },
        }),
        "views.Home.actions.go: the \"then\" of a detached operation can't start a blocking or detached one",
    );
    // A concurrent operation in between is followed to its `then`.
    try expectProblem(
        machineOf(&.{go}, &.{
            .{ .name = .@"Op.Sync", .mode = .detached, .then = .to(.@"Op.Load") },
            .{ .name = .@"Op.Load", .mode = .concurrent, .then = .to(.@"Op.Save") },
            .{ .name = .@"Op.Save", .then = .stay },
        }),
        "operations.Op.Sync: the \"then\" of a detached operation can't start a blocking or detached one",
    );
    try expectFine(machineOf(&.{go}, &.{
        .{ .name = .@"Op.Sync", .mode = .detached, .then = .to(.@"Op.Load") },
        .{ .name = .@"Op.Load", .mode = .concurrent, .then = .stay },
    }));
}

test "an operation lists effects the machine has, and some operation lists every effect" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    comptime var machine = machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .effects = &.{.Read} }});
    try expectProblem(machine, "operations.Op.Run.effects.Read: the machine has no such effect");
    machine.effects = comptime &.{ .{ .name = .Read }, .{ .name = .Write } };
    try expectProblem(machine, "effects.Write: no operation lists the effect");
    machine.effects = comptime &.{ .{ .name = .Read }, .{ .name = .Read } };
    try expectProblem(machine, "effects.Read: the name is already defined");
    machine.effects = comptime &.{ .{ .name = .Read }, .{ .name = .done } };
    try expectProblem(machine, "effects.done: an effect can't be called \"done\": `step` answers with it");
    machine.effects = comptime &.{.{ .name = .Read }};
    machine.operations = comptime &.{.{ .name = .@"Op.Run", .then = .stay, .effects = &.{ .Read, .Read } }};
    try expectProblem(machine, "operations.Op.Run.effects.Read: the effect is already listed");
    machine.operations = comptime &.{.{ .name = .@"Op.Run", .then = .stay, .effects = &.{.Read} }};
    try expectFine(machine);
}

test "an effect takes a turn the machine names, and a turn is named once" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    comptime var machine = machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .effects = &.{.Save} }});
    machine.effects = comptime &.{.{ .name = .Save, .turn = .Library }};
    try expectProblem(machine, "effects.Save.turn: the machine names no turn Library in `turns`");
    machine.turns = comptime &.{ .Library, .Library };
    try expectProblem(machine, "turns.Library: the turn is already named");
    machine.turns = comptime &.{ .Library, .Settings };
    try expectFine(machine);
    const M = uim.Compiled(machine);
    try std.testing.expectEqual(M.Turn.Library, M.turnOf(.Save).?);
    try std.testing.expectEqual(2, @typeInfo(M.Turn).@"enum".field_names.len);
}

test "what the app core states is sometimes so is named once" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    comptime var machine = machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay }});
    machine.sometimes = comptime &.{ .many_pages, .many_pages };
    try expectProblem(machine, "sometimes.many_pages: the name is already named");
    machine.sometimes = comptime &.{ .many_pages, .retried };
    try expectFine(machine);
    try std.testing.expectEqual(2, @typeInfo(uim.Compiled(machine).Sometimes).@"enum".field_names.len);
}

const Off = enum { off };

const relating_conditions = struct {
    pub fn shown(view: anytype) bool {
        _ = view;
        return true;
    }
    pub fn withheld(value: bool) uim.Holds(Off) {
        return if (value) .yes else .{ .no = .off };
    }
    pub fn ofPayload(payload: anytype) bool {
        _ = payload;
        return true;
    }
    pub fn named(name: anytype) bool {
        _ = name;
        return true;
    }
};

/// A machine whose relations are `relations`, beside conditions a relation can't be: one with
/// reasons, one that reads the payload and one that reads a param no view holds.
fn relating(comptime relations: []const uim.def.Relation) Machine {
    return .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{
            .{ .name = .shown, .reads = &.{.view} },
            .{ .name = .withheld, .reads = &.{.state(.ok)}, .why = Off },
            .{ .name = .ofPayload, .reads = &.{.payload} },
            .{ .name = .named, .reads = &.{.param(.name)} },
        },
        .holds = relating_conditions,
        .views = &.{home(&.{
            .{ .name = .run, .do = .stay, .when = .withheld },
            .{ .name = .rename, .do = .stay, .payload = Name },
        })},
        .relations = relations,
    };
}

test "a relation is named once, a condition without reasons that reads what every open view has" {
    try expectFine(relating(&.{.{ .always = .shown }}));
    try expectProblem(
        relating(&.{ .{ .always = .shown }, .{ .always = .shown } }),
        "relations.shown: the relation is already named",
    );
    try expectProblem(relating(&.{.{ .always = .missing }}), "relations.missing: the conditions have no \"missing\"");
    try expectProblem(
        relating(&.{.{ .always = .withheld }}),
        "relations.withheld: the condition names its reasons, check_test.Off; " ++
            "a relation is a condition without reasons, which always holds",
    );
    try expectProblem(
        relating(&.{.{ .always = .ofPayload }}),
        "relations.ofPayload: the condition \"ofPayload\" reads the payload, which a relation doesn't have; " ++
            "it reads what holds in every open view: the state, a window's, the view, a param and a projection",
    );
    try expectProblem(
        relating(&.{.{ .always = .named }}),
        "relations.named: it stands in no view: none holds each param it reads",
    );
}

test "what a call keeps is a struct whose every field has a default" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    const Counted = struct { steps: u32 = 0, found: ?[]const u8 = null };
    const Bare = struct { steps: u32 = 0, found: []const u8 };
    try expectFine(machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps = Counted }}));
    try expectProblem(
        machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps = Bare }}),
        "operations.Op.Run.keeps.found: a field of what a call keeps needs a default: a call starts with .{}",
    );
    try expectProblem(
        machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps = u32 }}),
        "operations.Op.Run.keeps: what a call keeps is a struct",
    );
}

/// What a call keeps, made of the compiled machine: the error a step failed with.
fn KeptError(comptime M: type) type {
    return struct { failure: ?M.OpError = null };
}

/// As `KeptError`, with a field that has no default.
fn KeptBare(comptime M: type) type {
    return struct { failure: M.OpError };
}

fn KeptNumber(comptime _: type) type {
    return u32;
}

test "what keeps_of gives is checked as keeps is, and an operation gives one of them" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    const machine = comptime machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps_of = KeptError }});
    try expectFine(machine);
    const M = uim.Compiled(machine);
    try std.testing.expect(M.KeptOf(.@"Op.Run") == KeptError(M));
    try expectProblem(
        machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps_of = KeptBare }}),
        "operations.Op.Run.keeps_of.failure: a field of what a call keeps needs a default: a call starts with .{}",
    );
    try expectProblem(
        machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .keeps_of = KeptNumber }}),
        "operations.Op.Run.keeps_of: what a call keeps is a struct",
    );
    try expectProblem(
        machineOf(&.{run}, &.{.{
            .name = .@"Op.Run",
            .then = .stay,
            .keeps = struct { steps: u32 = 0 },
            .keeps_of = KeptError,
        }}),
        "operations.Op.Run.keeps_of: the operation gives keeps too: it gives one of them",
    );
}

/// The functions of the conditions, made of the compiled machine.
fn holdsOf(comptime M: type) type {
    return struct {
        pub fn ok(view: M.View) bool {
            return view == .Home;
        }
    };
}

fn holdsNone(comptime _: type) type {
    return struct {};
}

fn holdsConstant(comptime _: type) type {
    return struct {
        pub const ok = true;
    };
}

/// `machineOf`, its condition `ok` reading the view, with its functions made by `of`.
fn withHoldsOf(comptime views: []const View, comptime of: fn (comptime type) type) Machine {
    comptime var out = machineOf(views, &.{});
    out.conditions = &.{.{ .name = .ok, .reads = &.{.view} }};
    out.holds = (Machine{ .start = .stay, .state = State, .views = &.{} }).holds;
    out.holds_of = of;
    return out;
}

test "what holds_of gives is checked as holds is, and a machine gives one of them" {
    const go: Action = comptime .{ .name = .go, .do = .stay, .when = .ok };
    const views = comptime &[_]View{home(&.{go})};
    try expectFine(withHoldsOf(views, holdsOf));
    try expectProblem(withHoldsOf(views, holdsNone), "conditions.ok: holds_of(M) has no function \"ok\"");
    try expectProblem(
        withHoldsOf(views, holdsConstant),
        "conditions.ok: holds_of(M).ok is a bool, not a function",
    );
    comptime var both = withHoldsOf(views, holdsOf);
    both.holds = conditions;
    try expectProblem(both, "holds_of: the machine gives holds too: it gives one of them");
}

test "an app core has the hooks its machine needs, and `step` for one with effects" {
    const Read = struct { path: []const u8 };
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    comptime var machine = machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay, .effects = &.{.Read} }});
    machine.effects = comptime &.{.{ .name = .Read, .request = Read }};
    const M = uim.Compiled(machine);
    const Stateless = struct {};
    const Steps = struct {
        pub fn state() void {}
        pub fn step() void {}
    };
    const NoSteps = struct {
        pub fn state() void {}
    };
    try std.testing.expectEqualStrings(
        @typeName(Stateless) ++ " has no `state` hook",
        comptime uim.check.appCore(Stateless, M).?,
    );
    try std.testing.expectEqualStrings(
        @typeName(NoSteps) ++ " has no `step` hook for the machine's effects",
        comptime uim.check.appCore(NoSteps, M).?,
    );
    try std.testing.expectEqual(null, comptime uim.check.appCore(Steps, M));
    // A machine without effects needs no `step`: every call is done at its first.
    const Bare = uim.Compiled(machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay }}));
    try std.testing.expectEqual(null, comptime uim.check.appCore(NoSteps, Bare));
    // An operation's request needs `prepare`.
    machine.operations = comptime &.{.{ .name = .@"Op.Run", .then = .stay, .request = Read, .effects = &.{.Read} }};
    try std.testing.expectEqualStrings(
        @typeName(Steps) ++ " has no `prepare` hook for the requests of the machine's operations",
        comptime uim.check.appCore(Steps, uim.Compiled(machine)).?,
    );
}

test "an app core words the reasons of a machine whose conditions name them, in a hook that only reads" {
    const other: Action = comptime .{ .name = .go, .do = .stay, .when = .other };
    const reads_other: uim.def.Condition = .{ .name = .other, .reads = &.{.state(.ok)}, .why = Other };
    const M = uim.Compiled(withCondition(machineOf(&.{home(&.{other})}, &.{}), reads_other, reasoned));
    const Mute = struct {
        pub fn state() void {}
    };
    const Words = struct {
        pub fn state() void {}
        pub fn whyNot(_: *const @This()) void {}
    };
    const Writes = struct {
        pub fn state() void {}
        pub fn whyNot(_: *@This()) void {}
    };
    try std.testing.expectEqualStrings(
        @typeName(Mute) ++ " has no `whyNot` hook for the reasons of other",
        comptime uim.check.appCore(Mute, M).?,
    );
    try std.testing.expectEqual(null, comptime uim.check.appCore(Words, M));
    try std.testing.expectEqualStrings(
        @typeName(Writes) ++ ".whyNot must take *const " ++ @typeName(Writes) ++ ": it only reads",
        comptime uim.check.appCore(Writes, M).?,
    );
    // A machine whose conditions name no reasons needs none.
    try std.testing.expectEqual(null, comptime uim.check.appCore(Mute, uim.Compiled(machineOf(&.{home(&.{})}, &.{}))));
}

test "a reading hook takes a const app core or one by value, and a hook that changes the model takes `*T`" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    const M = uim.Compiled(machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay }}));
    const Const = struct {
        pub fn state(_: *const @This()) void {}
        pub fn prepare(_: *const @This()) void {}
        pub fn viewModel(_: *const @This()) void {}
        pub fn validate(_: *const @This()) void {}
        pub fn doing(_: *const @This()) void {}
        pub fn slice(_: *const @This()) void {}
        pub fn subject(_: *const @This()) void {}
        pub fn step(_: *@This()) void {}
        pub fn onOpen(_: *@This()) void {}
    };
    const Copied = struct {
        pub fn state(_: @This()) void {}
        pub fn viewModel(_: @This()) void {}
    };
    try std.testing.expectEqual(null, comptime uim.check.appCore(Const, M));
    try std.testing.expectEqual(null, comptime uim.check.appCore(Copied, M));
    const hooks = .{ "state", "prepare", "viewModel", "validate", "doing", "slice", "subject" };
    inline for (hooks) |hook| {
        const Writes = struct {
            const Self = @This();
            pub fn state(_: if (std.mem.eql(u8, hook, "state")) *Self else *const Self) void {}
            pub fn prepare(_: if (std.mem.eql(u8, hook, "prepare")) *Self else *const Self) void {}
            pub fn viewModel(_: if (std.mem.eql(u8, hook, "viewModel")) *Self else *const Self) void {}
            pub fn validate(_: if (std.mem.eql(u8, hook, "validate")) *Self else *const Self) void {}
            pub fn doing(_: if (std.mem.eql(u8, hook, "doing")) *Self else *const Self) void {}
            pub fn slice(_: if (std.mem.eql(u8, hook, "slice")) *Self else *const Self) void {}
            pub fn subject(_: if (std.mem.eql(u8, hook, "subject")) *Self else *const Self) void {}
        };
        const name = @typeName(Writes);
        try std.testing.expectEqualStrings(
            name ++ "." ++ hook ++ " must take *const " ++ name ++ ": it only reads",
            comptime uim.check.appCore(Writes, M).?,
        );
    }
}

test "a text is a constant of UTF-8, and the text of an enum is a function of its value" {
    const fine = struct {
        pub const save = "Save";
        pub const ellipsis: []const u8 = "Working\u{2026}";
    };
    comptime var machine = machineOf(&.{home(&.{})}, &.{});
    machine.texts = fine;
    try expectFine(machine);

    machine.texts = struct {
        pub const count = 3;
    };
    try expectProblem(machine, "texts.count: a text is a []const u8 or a string literal, not a comptime_int");
    machine.texts = struct {
        pub var changing: []const u8 = "now";
    };
    try expectProblem(machine, "texts.changing: a text is a pub const, not a var");
    machine.texts = struct {
        pub const broken = "\xff";
    };
    try expectProblem(machine, "texts.broken: the text is not UTF-8");
    machine.texts = struct {
        pub const cut = "a\x00b";
    };
    try expectProblem(machine, "texts.cut: the text holds a zero byte, which ends a C string");
    machine.texts = struct {
        x: u8,
    };
    try expectProblem(machine, "texts.x: a text is a pub const, not a field");
    machine.texts = u8;
    try expectProblem(machine, "texts: the texts are a namespace: a struct of constants");

    // The text of an enum among the types that cross.
    try expectFine(withEnum(Said));
    try expectProblem(
        withEnum(Wrong),
        @typeName(Wrong) ++ ".text: the text of an enum is `pub fn text(value: @This()) []const u8`, not a " ++
            @typeName(@TypeOf(Wrong.text)),
    );
    try expectProblem(withEnum(Bytes), @typeName(Bytes) ++ ".text: of yes: the text is not UTF-8");
    // Every word of an enum is checked as its text is.
    try expectProblem(withEnum(Helped), @typeName(Helped) ++ ".help: of no: the text holds a zero byte, " ++
        "which ends a C string");

    // The text of a tagged union is that of its case: it takes the tag.
    try expectFine(withEnum(Answer));
    try expectProblem(
        withEnum(ByValue),
        @typeName(ByValue) ++ ".text: the text of a union is `pub fn text(tag: std.meta.Tag(@This())) " ++
            "[]const u8`, not a " ++ @typeName(@TypeOf(ByValue.text)),
    );
}

/// Tagged unions with a text, one right and one wrong.
pub const Answer = union(enum) {
    yes,
    because: []const u8,

    pub fn text(tag: std.meta.Tag(Answer)) []const u8 {
        return if (tag == .yes) "Yes" else "Because";
    }
};
pub const ByValue = union(enum) {
    yes,

    pub fn text(_: ByValue) []const u8 {
        return "Yes";
    }
};

/// A machine whose view model holds a list of `E`.
fn withEnum(comptime E: type) Machine {
    const Model = struct { said: ?[]const E = null };
    return machineOf(&.{.{ .name = .Home, .kind = .main, .view_model = Model }}, &.{});
}

/// Enums with a text, one right and two wrong.
pub const Said = enum {
    yes,
    no,

    pub fn text(value: Said) []const u8 {
        return if (value == .yes) "Yes" else "No";
    }
};
pub const Wrong = enum {
    yes,

    pub fn text(_: Wrong) ?[]const u8 {
        return null;
    }
};
pub const Bytes = enum {
    yes,

    pub fn text(_: Bytes) []const u8 {
        return "\xc3";
    }
};
/// A word beside its text, whose word of `no` can't be a C string.
pub const Helped = enum {
    yes,
    no,

    pub fn text(value: Helped) []const u8 {
        return if (value == .yes) "Yes" else "No";
    }

    pub fn help(value: Helped) []const u8 {
        return if (value == .yes) "Say yes" else "Say\x00no";
    }
};

test "a form that declares labels labels every field, and one that declares none has none" {
    try expectFine(withForm(Name)); // no labels
    try expectFine(withForm(Labelled));
    try expectProblem(
        withForm(Unlabelled),
        "forms.Note.label: of body: the label is empty; a form that declares labels labels every field",
    );
    try expectProblem(withForm(Cut), "forms.Note.label: of title: the text holds a zero byte, which ends a C string");
    try expectProblem(
        withForm(Optional),
        "forms.Note.label: the label of a field is `pub fn label(field: std.meta.FieldEnum(@This())) []const u8`, " ++
            "not a " ++ @typeName(@TypeOf(Optional.label)),
    );
}

test "every word of a form's field is checked as a text, and one other than its label may be empty" {
    try expectFine(withForm(Prompted));
    try expectProblem(withForm(Broken), "forms.Note.placeholder: of body: the text is not UTF-8");
    const words = comptime uim.check.fieldWordsOf(Prompted);
    try std.testing.expectEqual(2, words.len);
    try std.testing.expectEqualStrings("placeholder", words[1]);
}

/// A machine whose one view has the form `Note` of the fields type `F`.
fn withForm(comptime F: type) Machine {
    comptime var machine = machineOf(&.{.{ .name = .Home, .kind = .main, .form = .Note }}, &.{});
    machine.forms = &.{.{ .name = .Note, .type = F }};
    return machine;
}

/// Fields types with labels, one right and three wrong.
pub const Labelled = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,

    pub fn label(field: std.meta.FieldEnum(Labelled)) []const u8 {
        return switch (field) {
            .title => "Title",
            .body => "Body",
        };
    }
};
pub const Unlabelled = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,

    pub fn label(field: std.meta.FieldEnum(Unlabelled)) []const u8 {
        return switch (field) {
            .title => "Title",
            else => "",
        };
    }
};
pub const Cut = struct {
    title: ?[]const u8 = null,

    pub fn label(_: std.meta.FieldEnum(Cut)) []const u8 {
        return "a\x00b";
    }
};
pub const Optional = struct {
    title: ?[]const u8 = null,

    pub fn label(_: std.meta.FieldEnum(Optional)) ?[]const u8 {
        return null;
    }
};

/// Fields types with a word beside the label: an empty one, and one that is not UTF-8.
pub const Prompted = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,

    pub fn label(field: std.meta.FieldEnum(Prompted)) []const u8 {
        return @tagName(field);
    }

    pub fn placeholder(field: std.meta.FieldEnum(Prompted)) []const u8 {
        return if (field == .title) "A title" else "";
    }
};
pub const Broken = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,

    pub fn placeholder(field: std.meta.FieldEnum(Broken)) []const u8 {
        return if (field == .title) "A title" else "\xc3";
    }
};

// ---- sources ----

const Nothing = struct {};

/// A machine whose task `Tick` runs `Op.Bg`, with the notifications `tick`, `tock` and `time`, and `sources`.
fn withSources(comptime sources: []const uim.def.Source) Machine {
    comptime var machine = machineOf(&.{home(&.{close_quit})}, &.{.{ .name = .@"Op.Bg", .then = .stay }});
    machine.tasks = comptime &.{ .{ .name = .Tick, .op = .@"Op.Bg" }, .{ .name = .Tock, .op = .@"Op.Bg" } };
    machine.notifications = comptime &.{
        .{ .name = .tick, .type = Nothing },
        .{ .name = .tock, .type = Id },
        .{ .name = .time, .type = uim.Instant },
    };
    machine.sources = sources;
    return machine;
}

const close_quit: Action = .{ .name = .quit, .do = .quit };

test "a source posts kinds the machine declares and starts tasks it has, none of them another source's" {
    try expectFine(withSources(&.{
        .{ .name = .Clock, .posts = &.{.tick}, .starts = &.{.Tick}, .when = .ok, .request = uim.Every },
        .{ .name = .Other, .posts = &.{.tock}, .starts = &.{.Tock} },
    }));
    try expectProblem(
        withSources(&.{.{ .name = .Clock, .posts = &.{.chime} }}),
        "sources.Clock.posts.chime: the machine declares no such notification",
    );
    try expectProblem(
        withSources(&.{.{ .name = .Clock, .starts = &.{.Ring} }}),
        "sources.Clock.starts.Ring: the machine has no such task",
    );
    try expectProblem(
        withSources(&.{ .{ .name = .Clock, .posts = &.{.tick} }, .{ .name = .Other, .posts = &.{.tick} } }),
        "sources.Other.posts.tick: the source Clock posts it too; a kind comes from one source",
    );
    try expectProblem(
        withSources(&.{ .{ .name = .Clock, .starts = &.{.Tick} }, .{ .name = .Other, .starts = &.{.Tick} } }),
        "sources.Other.starts.Tick: the source Clock starts it too; a task is started by one source",
    );
    try expectProblem(
        withSources(&.{.{ .name = .Clock, .posts = &.{ .tick, .tick } }}),
        "sources.Clock.posts.tick: the kind is already listed",
    );
    try expectProblem(
        withSources(&.{ .{ .name = .Clock }, .{ .name = .Clock } }),
        "sources.Clock: the name is already defined",
    );
    try expectProblem(
        withSources(&.{.{ .name = .Clock, .posts = &.{.tick}, .runs = .many }}),
        "sources.Clock: it has many runs, but no type of request: set \"request\", or leave out \"runs\"",
    );
    try expectFine(withSources(&.{.{ .name = .Clock, .posts = &.{.tock}, .request = Id, .runs = .many }}));
    try expectProblem(
        withSources(&.{.{ .name = .Clock, .when = .never }}),
        "sources.Clock: the conditions have no \"never\"",
    );
    comptime var reading = withSources(&.{.{ .name = .Clock, .when = .path }});
    reading.views = comptime &.{ home(&.{.{ .name = .open, .do = .to(.Item), .payload = Id }}), item };
    try expectProblem(
        withCondition(reading, .{ .name = .path, .reads = &.{.param(.id)} }, functions),
        "sources.Clock: the condition \"path\" reads the param id, which a source doesn't have",
    );
}

test "a source with a type of request needs the app core's `sources` hook" {
    const M = uim.Compiled(withSources(&.{.{ .name = .Clock, .posts = &.{.tick}, .request = uim.Every }}));
    const Plain = struct {
        pub fn state() void {}
    };
    const Giving = struct {
        pub fn state() void {}
        pub fn sources() void {}
    };
    try std.testing.expectEqualStrings(
        @typeName(Plain) ++ " has no `sources` hook for the requests of Clock",
        comptime uim.check.appCore(Plain, M).?,
    );
    try std.testing.expectEqual(null, comptime uim.check.appCore(Giving, M));
    // One without a type of request is on once while its condition holds: no hook gives its requests.
    try std.testing.expectEqual(null, comptime uim.check.appCore(Plain, uim.Compiled(withSources(&.{.{
        .name = .Clock,
        .posts = &.{.tick},
    }}))));
}

test "`uim.host.every` runs a source with an interval that posts one kind of nothing or a time, or starts one task" {
    const every = uim.check.everySource;
    try std.testing.expectEqual(null, comptime every(withSources(&.{
        .{ .name = .Clock, .posts = &.{.tick}, .request = uim.Every },
    }), "Clock"));
    try std.testing.expectEqual(null, comptime every(withSources(&.{
        .{ .name = .Clock, .posts = &.{.time}, .request = uim.Every },
    }), "Clock"));
    try std.testing.expectEqual(null, comptime every(withSources(&.{
        .{ .name = .Clock, .starts = &.{.Tick}, .request = uim.Every },
    }), "Clock"));
    try std.testing.expectEqualStrings(
        "sources.Clock: uim.host.every runs a source that posts one kind or starts one task, " ++
            "but it posts 1 and starts 1",
        comptime every(withSources(&.{
            .{ .name = .Clock, .posts = &.{.tick}, .starts = &.{.Tick}, .request = uim.Every },
        }), "Clock").?,
    );
    try std.testing.expectEqualStrings(
        "sources.Clock: uim.host.every runs a source whose request is uim.Every, not check_test.Id",
        comptime every(withSources(&.{.{ .name = .Clock, .posts = &.{.tick}, .request = Id }}), "Clock").?,
    );
    try std.testing.expectEqualStrings(
        "sources.Clock: uim.host.every runs a source whose request is uim.Every, not none",
        comptime every(withSources(&.{.{ .name = .Clock, .posts = &.{.tick} }}), "Clock").?,
    );
    try std.testing.expectEqualStrings(
        "sources.Clock: uim.host.every runs a source that posts a kind that carries nothing or a uim.Instant, " ++
            "but tock carries a check_test.Id",
        comptime every(withSources(&.{.{ .name = .Clock, .posts = &.{.tock}, .request = uim.Every }}), "Clock").?,
    );
}

// ---- the windows ----

const DocRef = struct { doc: []const u8 };
const DocState = struct { dirty: bool };
const LibState = struct { dirty: u8 };

const window_conditions = struct {
    pub fn ok(value: bool) bool {
        return value;
    }
    pub fn clean(dirty: anytype) bool {
        return dirty == 0 or dirty == false;
    }
};

/// A machine of two kinds, `Doc`, with params and a state, and `Lib`, which the app's actions
/// `new` and `lib` open; with `app` and `global` beside them.
fn windowed(comptime app: []const Action, comptime global: []const Action) Machine {
    const own = [_]Action{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .lib, .do = .open(.Lib) },
    };
    return .{
        .start = .stay,
        .state = State,
        .conditions = &.{
            .{ .name = .ok, .reads = &.{.state(.ok)} },
            .{ .name = .clean, .reads = &.{.window(.dirty)} },
        },
        .holds = window_conditions,
        .windows = &.{
            .{ .name = .Doc, .params = DocRef, .state = DocState, .start = .to(.Home) },
            .{ .name = .Lib, .state = LibState, .start = .to(.Shelf) },
        },
        .app = &(own ++ app[0..app.len].*),
        .global = global,
        .views = &.{
            .{ .name = .Home, .kind = .main, .global = true, .actions = &.{
                .{ .name = .save, .do = .stay, .when = .clean },
            } },
            .{ .name = .Shelf, .kind = .main, .global = true },
        },
    };
}

test "with windows: what runs in no window goes to no view, nor closes or reopens one" {
    try expectFine(windowed(&.{}, &.{.{ .name = .close, .do = .close }}));
    try expectProblem(
        windowed(&.{.{ .name = .home, .do = .to(.Home) }}, &.{}),
        "app.actions.home: it goes on to the view Home where it runs in no window: " ++
            "from the start, an app action or an app task",
    );
    try expectProblem(
        windowed(&.{.{ .name = .shut, .do = .close }}, &.{}),
        "app.actions.shut: an app action acts in no window, so it closes none: the action that closes is a global one",
    );
    try expectProblem(
        windowed(&.{}, &.{ .{ .name = .close, .do = .close }, .{ .name = .shut, .do = .close } }),
        "global: one global action closes a window at most",
    );
    try expectProblem(
        windowed(&.{.{ .name = .again, .do = .openAt(.Doc, .reopen(.Lib)), .payload = DocRef }}, &.{}),
        "app.actions.again: it reaches a .reopen with no action or operation on the way, which has no window to reopen",
    );
}

test "with windows: an app action reads nothing of a window, and .window has one type in each kind read in" {
    try expectProblem(
        windowed(&.{.{ .name = .check, .do = .stay, .when = .clean }}, &.{}),
        "app.actions.check: the condition \"clean\" reads the window's dirty, which an app action, " ++
            "which acts in no window, doesn't have",
    );
    // A global action every view takes reads `dirty` in `Lib` too, where it is a u8.
    try expectProblem(
        windowed(&.{}, &.{.{ .name = .tidy, .do = .stay, .when = .clean }}),
        "global.actions.tidy in views.Shelf: it reads the window's dirty, a u8 in Lib but a bool elsewhere; " ++
            "a value of a window's state has one type in every kind it is read in",
    );
    try std.testing.expectEqual(bool, uim.Compiled(windowed(&.{}, &.{})).WindowValue("dirty"));
}

test "with windows: a relation reads of a window what each kind of each view it stands in has" {
    // A relation stands in every view, so it reads `dirty` in `Lib` too, where it is a u8.
    comptime var machine = windowed(&.{}, &.{});
    machine.relations = &.{.{ .always = .clean }};
    try expectProblem(
        machine,
        "relations.clean in views.Shelf: it reads the window's dirty, a u8 in Lib but a bool elsewhere; " ++
            "a value of a window's state has one type in every kind it is read in",
    );
}

test "a machine that names no windows closes none, and an openAt opens a kind whose start takes no slot" {
    try expectProblem(
        machineOf(&.{home(&.{.{ .name = .shut, .do = .close }})}, &.{}),
        "views.Home.actions.shut: the machine names no windows: its one window is never closed",
    );
    const find: []const Action = &.{.{ .name = .find, .do = .openAt(.Doc, .to(.Home)), .payload = DocRef }};
    try expectFine(windowed(find, &.{}));
    const loading = comptime blk: {
        var m = windowed(find, &.{});
        var kinds = m.windows[0..2].*;
        kinds[0].start = .to(.@"Op.Load");
        const done = kinds;
        m.windows = &done;
        m.operations = &.{.{ .name = .@"Op.Load", .then = .to(.Home) }};
        break :blk m;
    };
    try expectProblem(
        loading,
        "app.actions.find: it opens Doc at a target, but the kind's start can take the window's slot before a view",
    );
}

const MaybeDoc = struct { doc: ?[]const u8 = null };

/// A machine of one kind of window, `Doc`, whose dialog `Pick` takes its own place with
/// `Op.Go` (`.replace`), its action's `then` `then`, among the operations `operations`.
fn replacing(comptime then: uim.def.Target, comptime operations: []const Operation) Machine {
    return .{
        .start = .open(.Doc),
        .state = State,
        .windows = &.{.{ .name = .Doc, .params = MaybeDoc, .start = .to(.Home) }},
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .pick, .do = .to(.Pick) }} },
            .{ .name = .Pick, .kind = .dialog, .actions = &.{
                close,
                .{ .name = .go, .do = .replace(.@"Op.Go"), .then = then },
            } },
        },
        .operations = operations,
    };
}

test "an action's then replaces that of the operation its .replace runs, and is checked as one" {
    const blocking: Operation = .{ .name = .@"Op.Go", .then = .stay };
    const fine = comptime replacing(.reopenWith(.Doc), &.{blocking});
    try expectFine(fine);
    try std.testing.expectEqual(.Doc, comptime uim.Compiled(fine).reopenKindOf(.@"Op.Go"));
    try expectProblem(
        replacing(.reopenWith(.Doc), &.{.{ .name = .@"Op.Go", .then = .stay, .mode = .concurrent }}),
        "views.Pick.actions.go: a .reopenWith follows a blocking operation alone: a concurrent one follows its " ++
            "then when its call is made, before the call found anything",
    );
    try expectProblem(
        replacing(.to(.@"Op.Save"), &.{
            .{ .name = .@"Op.Go", .then = .stay, .mode = .detached },
            .{ .name = .@"Op.Save", .then = .stay },
        }),
        "views.Pick.actions.go: the \"then\" of a detached operation can't start a blocking or detached one",
    );
}

/// A machine whose operation `op` asks with the dialog `ask`, with the views `more` and the
/// effects `effects`.
fn askingMachine(
    comptime op: Operation,
    comptime ask: View,
    comptime more: []const View,
    comptime effects: []const uim.def.Effect,
) Machine {
    return .{
        .start = .to(.Home),
        .state = State,
        .views = &[_]View{
            .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .go, .do = .to(.@"Op.Ask") }} },
            ask,
        } ++ more,
        .operations = &.{op},
        .effects = effects,
        .errors = &.{.{ .name = .any, .do = .stay }},
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
    };
}

/// The dialog `Ask` with `actions`.
fn askView(comptime actions: []const Action) View {
    return .{ .name = .Ask, .kind = .dialog, .actions = actions };
}

const work: []const uim.def.Effect = &.{.{ .name = .Work }};
const asks_op: Operation = .{
    .name = .@"Op.Ask",
    .then = .stay,
    .cancellable = true,
    .effects = &.{.Work},
    .asks = &.{.Ask},
};
const ask_view: View = .{ .name = .Ask, .kind = .dialog, .actions = &.{
    .{ .name = .yes, .do = .answer },
    .{ .name = .no, .do = .cancel },
} };

test "an operation that asks names views, once each, is blocking or detached and cancellable" {
    try expectFine(askingMachine(asks_op, ask_view, &.{}, work));
    comptime var detached = asks_op;
    detached.mode = .detached;
    try expectFine(askingMachine(detached, ask_view, &.{}, work));
    comptime var nowhere = asks_op;
    nowhere.asks = &.{ .Ask, .Nowhere };
    try expectProblem(
        askingMachine(nowhere, ask_view, &.{}, work),
        "operations.Op.Ask.asks.Nowhere: the machine has no such view",
    );
    comptime var twice = asks_op;
    twice.asks = &.{ .Ask, .Ask };
    try expectProblem(
        askingMachine(twice, ask_view, &.{}, work),
        "operations.Op.Ask.asks.Ask: the view is already listed",
    );
    comptime var concurrent = asks_op;
    concurrent.mode = .concurrent;
    try expectProblem(
        askingMachine(concurrent, ask_view, &.{}, work),
        "operations.Op.Ask.asks: a concurrent operation never navigates, so it asks nothing: a call that asks " ++
            "is blocking or detached",
    );
    comptime var stuck = asks_op;
    stuck.cancellable = false;
    try expectProblem(
        askingMachine(stuck, ask_view, &.{}, work),
        "operations.Op.Ask.asks: a question can be cancelled, so an operation that asks is cancellable",
    );
}

/// An operation that asks and lists the effect `effect`, called `name`, is refused; one that asks
/// nothing may list it.
fn expectEffectOfQuestion(comptime effect: uim.def.Name, comptime name: []const u8) !void {
    comptime var op = asks_op;
    op.effects = &.{effect};
    try expectProblem(
        askingMachine(op, ask_view, &.{}, &.{.{ .name = effect }}),
        "operations.Op.Ask.effects." ++ name ++ ": an operation that asks lists no effect called \"" ++ name ++
            "\": its question is called so in `step`",
    );
    comptime var quiet = op;
    quiet.asks = &.{};
    try expectFine(.{
        .start = .to(.Home),
        .state = State,
        .views = &.{home(&.{.{ .name = .go, .do = .to(.@"Op.Ask") }})},
        .operations = &.{quiet},
        .effects = &.{.{ .name = effect }},
    });
}

test "an operation that asks lists no effect called ask or asked; one that asks nothing may" {
    try expectEffectOfQuestion(.ask, "ask");
    try expectEffectOfQuestion(.asked, "asked");
}

test "a view an operation asks with is a dialog that answers and cancels, and is left by nothing else" {
    try expectProblem(
        askingMachine(asks_op, askView(&.{.{ .name = .no, .do = .cancel }}), &.{}, work),
        "views.Ask: a view an operation asks with needs an action that answers",
    );
    try expectProblem(
        askingMachine(asks_op, askView(&.{.{ .name = .yes, .do = .answer }}), &.{}, work),
        "views.Ask: a view an operation asks with needs an action that cancels",
    );
    try expectProblem(
        askingMachine(asks_op, .{ .name = .Ask, .kind = .dialog, .actions = &.{
            .{ .name = .yes, .do = .answer },
            .{ .name = .no, .do = .cancel },
            .{ .name = .later, .do = .back },
        } }, &.{}, work),
        "views.Ask.actions.later: an action of a view an operation asks with answers, cancels, stays, quits or " ++
            "closes the window: it is left by the end of its question alone",
    );
    // Its other actions stay, quit or close.
    try expectFine(askingMachine(asks_op, .{ .name = .Ask, .kind = .dialog, .actions = &.{
        .{ .name = .yes, .do = .answer },
        .{ .name = .no, .do = .cancel },
        .{ .name = .again, .do = .stay },
        .{ .name = .quit, .do = .quit },
    } }, &.{}, work));
    try expectProblem(
        askingMachine(asks_op, .{ .name = .Ask, .kind = .popover, .actions = ask_view.actions }, &.{}, work),
        "views.Ask: a view an operation asks with is a dialog",
    );
    comptime var required = ask_view;
    required.requires = .{ .holds = .ok, .otherwise = .back };
    try expectProblem(
        askingMachine(asks_op, required, &.{}, work),
        "views.Ask: a view an operation asks with has no requires: it stays while its call asks",
    );
    comptime var global = ask_view;
    global.global = true;
    try expectProblem(
        askingMachine(asks_op, global, &.{}, work),
        "views.Ask: a view an operation asks with takes no global actions but the ones that quit and close",
    );
}

test "no target opens a view an operation asks with, and .answer and .cancel are an action's of such a view" {
    try expectProblem(
        askingMachine(asks_op, ask_view, &.{.{ .name = .Opener, .kind = .dialog, .actions = &.{
            .{ .name = .ask, .do = .to(.Ask) },
            .{ .name = .leave, .do = .back },
        } }}, work),
        "views.Opener.actions.ask: it opens Ask, which an operation asks with: only its call opens it",
    );
    try expectProblem(
        askingMachine(asks_op, ask_view, &.{.{ .name = .Lone, .kind = .dialog, .actions = &.{
            .{ .name = .yes, .do = .answer },
            .{ .name = .leave, .do = .back },
        } }}, work),
        "views.Lone.actions.yes: it answers or cancels a question, but no operation asks with the view",
    );
    comptime var elsewhere = asks_op;
    elsewhere.errors = &.{.{ .name = .any, .do = .cancel }};
    try expectProblem(
        askingMachine(elsewhere, ask_view, &.{}, work),
        "operations.Op.Ask.errors.any: .answer and .cancel are the do of an action of a view an operation asks with",
    );
}

test "the params of a view an operation asks with are those step gives: no way supplies them" {
    // `Ask` requires an `id`, which neither `Home` nor its action has: `step` gives it with `ask`.
    comptime var with_id = ask_view;
    with_id.params = Id;
    const m = askingMachine(asks_op, with_id, &.{}, work);
    try expectFine(m);
    try std.testing.expectEqual(Id, @FieldType(uim.Compiled(m).AskOf(.@"Op.Ask"), "Ask"));
}

/// A machine whose app quits, and whose `at_quit` is `save`, with `views` beside `Home` and
/// `tasks`; `Home` takes `home_actions`.
fn quittingMachine(
    comptime save: Operation,
    comptime home_actions: []const Action,
    comptime tasks: []const uim.def.Task,
) Machine {
    return .{
        .start = .to(.Home),
        .state = State,
        .app = &.{.{ .name = .quit, .do = .quit }},
        .at_quit = .@"Op.Save",
        .views = &.{home(home_actions)},
        .operations = &.{save},
        .effects = &.{.{ .name = .Write }},
        .tasks = tasks,
    };
}

const save_op: Operation = .{ .name = .@"Op.Save", .then = .quit, .effects = &.{.Write} };

test "the operation a quit runs first quits after it, has no error routes, params or mode, and nothing reaches it" {
    try expectFine(quittingMachine(save_op, &.{}, &.{}));
    // The tables name it, and the action that quits.
    const tables = uim.Compiled(quittingMachine(save_op, &.{}, &.{})).machine;
    try std.testing.expectEqual(0, tables.at_quit.?);
    try std.testing.expect(tables.quit_action != null);

    comptime var stays = save_op;
    stays.then = .stay;
    try expectProblem(
        quittingMachine(stays, &.{}, &.{}),
        "operations.Op.Save: a quit runs it first, and quits after it: its `then` is .quit",
    );
    comptime var routed = save_op;
    routed.errors = &.{.{ .name = .any, .do = .quit }};
    try expectProblem(
        quittingMachine(routed, &.{}, &.{}),
        "operations.Op.Save.errors: a quit runs it first: however its call ends, the quit goes on, or is " ++
            "withdrawn where it ends Cancelled, so it has no error routes",
    );
    comptime var with_params = save_op;
    with_params.params = Id;
    try expectProblem(
        quittingMachine(with_params, &.{}, &.{}),
        "operations.Op.Save: a quit runs it first in the window the quit is in: it takes no params",
    );
    comptime var concurrent = save_op;
    concurrent.mode = .concurrent;
    try expectProblem(
        quittingMachine(concurrent, &.{}, &.{}),
        "operations.Op.Save: a quit runs it first, beside every call, holding no slot: it names no mode",
    );
    try expectProblem(
        quittingMachine(save_op, &.{.{ .name = .save, .do = .to(.@"Op.Save") }}, &.{}),
        "views.Home.actions.save: it reaches Op.Save, which a quit runs first, at the quit and nowhere else",
    );
    try expectProblem(
        quittingMachine(save_op, &.{}, &.{.{ .name = .Saving, .op = .@"Op.Save" }}),
        "tasks.Saving: it runs Op.Save, which a quit runs first, at the quit and nowhere else",
    );
    // With no way to a quit, it can't be reached.
    comptime var silent = quittingMachine(save_op, &.{}, &.{});
    silent.app = &.{};
    try expectProblem(silent, "operations.Op.Save: can't be reached from \"start\", an app action or a task");
}

test "the question of the operation a quit runs first counts over every stack" {
    // `Home` opens `Deep`, a dialog; the save's dialog over it makes a stack of three.
    const deep: View = .{ .name = .Deep, .kind = .dialog, .actions = &.{close} };
    const sure: View = .{ .name = .Sure, .kind = .dialog, .actions = &.{
        .{ .name = .yes, .do = .answer },
        .{ .name = .no, .do = .cancel },
    } };
    comptime var asks = save_op;
    asks.cancellable = true;
    asks.asks = &.{.Sure};
    comptime var m = quittingMachine(asks, &.{.{ .name = .deep, .do = .to(.Deep) }}, &.{});
    m.views = &.{ m.views[0], deep, sure };
    m.max_depth = 2;
    try expectFine(m);
    try std.testing.expectEqualStrings(
        "a window of main can hold a stack of 3 views, and the machine's max_depth is 2: Home, Deep, Sure",
        uim.stacks.problem(uim.Compiled(m)).?,
    );
}

test "an action that cancels names an operation its calls can be cancelled of, made where it is taken" {
    const sync: Action = .{ .name = .sync, .do = .to(.@"Op.Sync") };
    const stop: Action = .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .stay) };
    const op: Operation = .{ .name = .@"Op.Sync", .mode = .detached, .then = .stay, .cancellable = true };
    try expectFine(machineOf(&.{home(&.{ sync, stop })}, &.{op}));
    comptime var fixed = op;
    fixed.cancellable = false;
    try expectProblem(
        machineOf(&.{home(&.{ sync, stop })}, &.{fixed}),
        "views.Home.actions.stop: a call of Op.Sync can't be cancelled, so no action cancels it",
    );
    // An app action cancels the calls made in no window.
    comptime var app = machineOf(&.{home(&.{sync})}, &.{op});
    app.app = &.{stop};
    try expectProblem(
        app,
        "app.actions.stop: a call of Op.Sync is made in a window alone, and an app action cancels those made in none",
    );
    // Where a call of the operation holds the slot, the target after it waits for no slot.
    const fetch: Operation = .{ .name = .@"Op.Fetch", .then = .stay };
    const then_fetch: Action = .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .to(.@"Op.Fetch")) };
    try expectProblem(
        machineOf(&.{home(&.{ sync, then_fetch })}, &.{ op, fetch }),
        "views.Home.actions.stop: it goes on to start a blocking or detached operation, or to reopen the " ++
            "window, where a call of Op.Sync holds the window's slot until it ends",
    );
    // Beside a concurrent call, it may.
    comptime var beside = op;
    beside.mode = .concurrent;
    try expectFine(machineOf(&.{home(&.{ sync, then_fetch })}, &.{ beside, fetch }));
}

test "a .cancelOf is the do of an action alone, and goes on at a target that ends no question" {
    const sync: Action = .{ .name = .sync, .do = .to(.@"Op.Sync") };
    const op: Operation = .{ .name = .@"Op.Sync", .mode = .concurrent, .then = .stay, .cancellable = true };
    comptime var then = op;
    then.then = .cancelOf(.@"Op.Sync", .stay);
    try expectProblem(
        machineOf(&.{home(&.{sync})}, &.{then}),
        "operations.Op.Sync: a .cancelOf is the do of an action alone, and holds no other",
    );
    const twice: Action = .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .cancelOf(.@"Op.Sync", .stay)) };
    try expectProblem(
        machineOf(&.{home(&.{ sync, twice })}, &.{op}),
        "views.Home.actions.stop: a .cancelOf is the do of an action alone, and holds no other",
    );
    try expectProblem(
        machineOf(&.{home(&.{ sync, .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .cancel) } })}, &.{op}),
        "views.Home.actions.stop: .cancelOf goes on at a target that ends no question: .answer and .cancel are " ++
            "those of a view an operation asks with",
    );
    // A view an operation asks with ends its question, and cancels no other call.
    const sure: View = .{ .name = .Sure, .kind = .dialog, .actions = &.{
        .{ .name = .yes, .do = .answer },
        .{ .name = .no, .do = .cancel },
        .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .stay) },
    } };
    comptime var asks = op;
    asks.mode = .detached;
    asks.asks = &.{.Sure};
    try expectProblem(
        machineOf(&.{ home(&.{sync}), sure }, &.{asks}),
        "views.Sure.actions.stop: an action of a view an operation asks with answers, cancels, stays, quits or " ++
            "closes the window: it is left by the end of its question alone",
    );
    // A `then` follows an operation, which a .cancelOf is not.
    try expectProblem(
        machineOf(&.{home(&.{ sync, .{ .name = .stop, .do = .cancelOf(.@"Op.Sync", .stay), .then = .stay } })}, &.{op}),
        "views.Home.actions.stop: \"then\" needs a \"do\" that is an operation",
    );
}

/// `Alert`, a dialog the model opens where `ok` holds, which settles it with an operation.
const alert: View = .{ .name = .Alert, .kind = .dialog, .opens = .{ .when = .ok }, .actions = &.{
    .{ .name = .settle, .do = .to(.@"Op.Settle") },
} };
const settle: Operation = .{ .name = .@"Op.Settle", .mode = .concurrent, .then = .stay };

test "a view the model opens is a dialog without requires, opened by its condition alone" {
    try expectFine(machineOf(&.{ home(&.{}), alert }, &.{settle}));
    comptime var menu = alert;
    menu.kind = .menu;
    try expectProblem(machineOf(&.{ home(&.{}), menu }, &.{settle}), "views.Alert: a view the model opens is a dialog");
    comptime var resting = alert;
    resting.requires = .{ .holds = .ok, .otherwise = .back };
    try expectProblem(
        machineOf(&.{ home(&.{}), resting }, &.{settle}),
        "views.Alert: a view the model opens has no requires: its condition is that",
    );
    try expectProblem(
        machineOf(&.{ home(&.{.{ .name = .alert, .do = .to(.Alert) }}), alert }, &.{settle}),
        "views.Home.actions.alert: it opens Alert, which the model opens: only its condition opens it",
    );
    // Going back from it would show it again at once.
    comptime var later = alert;
    later.actions = alert.actions ++ .{Action{ .name = .later, .do = .back }};
    try expectProblem(
        machineOf(&.{ home(&.{}), later }, &.{settle}),
        "views.Alert.actions.later: a view the model opens is left when its condition stops holding",
    );
    // A view an operation asks with is opened by its call.
    comptime var asked = alert;
    asked.actions = &.{ .{ .name = .yes, .do = .answer }, .{ .name = .no, .do = .cancel } };
    const fetch: Operation = .{
        .name = .@"Op.Fetch",
        .mode = .detached,
        .then = .stay,
        .cancellable = true,
        .asks = &.{.Alert},
    };
    try expectProblem(
        machineOf(&.{ home(&.{.{ .name = .fetch, .do = .to(.@"Op.Fetch") }}), asked }, &.{fetch}),
        "views.Alert: a view an operation asks with is opened by its call alone",
    );
}

test "the condition a view the model opens on reads no param, and it holds no params but its window's" {
    comptime var unknown = alert;
    unknown.opens = .{ .when = .nope };
    try expectProblem(
        machineOf(&.{ home(&.{}), unknown }, &.{settle}),
        "views.Alert.opens: the conditions have no \"nope\"",
    );
    comptime var reads = machineOf(&.{ home(&.{}), alert }, &.{settle});
    reads.conditions = &.{.{ .name = .ok, .reads = &.{.param(.id)} }};
    reads.holds = struct {
        pub fn ok(id: ?[]const u8) bool {
            return id != null;
        }
    };
    comptime var holding = alert;
    holding.params = MaybeId;
    reads.views = &.{ home(&.{}), holding };
    try expectProblem(
        reads,
        "views.Alert.opens: the condition \"ok\" reads the param id, which a dialog the model opens, over any " ++
            "view, doesn't have",
    );
    // Its params are its window's, of which a machine that names no windows has none.
    comptime var required = alert;
    required.params = Id;
    try expectProblem(
        machineOf(&.{ home(&.{}), required }, &.{settle}),
        "views.Alert.opens: reaches Alert without its required params: id",
    );
}

test "a view the model opens names the kinds it opens in where the machine names windows" {
    comptime var in_one = alert;
    in_one.opens = .{ .when = .ok, .in = &.{.main} };
    try expectProblem(
        machineOf(&.{ home(&.{}), in_one }, &.{settle}),
        "views.Alert.opens.in: the machine names no windows: the view opens in its one window, and `in` is left out",
    );
    comptime var docs = machineOf(&.{ home(&.{}), alert }, &.{settle});
    docs.start = .open(.Doc);
    docs.windows = &.{.{ .name = .Doc, .start = .to(.Home) }};
    try expectProblem(docs, "views.Alert.opens.in: the machine names windows: `in` names the kinds it opens in");
    comptime var twice = alert;
    twice.opens = .{ .when = .ok, .in = &.{ .Doc, .Doc } };
    docs.views = &.{ home(&.{}), twice };
    try expectProblem(docs, "views.Alert.opens.in.Doc: the kind is already listed");
    comptime var in_doc = alert;
    in_doc.opens = .{ .when = .ok, .in = &.{.Doc} };
    docs.views = &.{ home(&.{}), in_doc };
    try expectFine(docs);
}
