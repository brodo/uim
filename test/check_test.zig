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
    pub fn ok(s: *const State) bool {
        return s.ok;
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
    return .{ .start = .to(.Home), .state = State, .conditions = conditions, .views = views, .operations = operations };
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
        "views.Lost: can't be reached from \"start\" or a task",
    );
    try expectProblem(
        machineOf(&.{home(&.{})}, &.{.{ .name = .@"Op.Idle", .then = .stay }}),
        "operations.Op.Idle: can't be reached from \"start\" or a task",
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
    comptime var with_form = home(&.{.{ .name = .submit, .do = .stay, .valid_form = true }});
    with_form.form = .F;
    comptime var fine = machineOf(&.{with_form}, &.{});
    fine.forms = comptime &.{.{ .name = .F, .type = Name }};
    try expectFine(fine);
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
    try expectProblem(started, "views.Home: can't be reached from \"start\" or a task");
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
    try expectProblem(global_route, "errors.any: detached operations use this route, so it can't close a view");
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

test "a reading hook takes a const app core or one by value, and a hook that changes the model takes `*T`" {
    const run = comptime home(&.{.{ .name = .run, .do = .to(.@"Op.Run") }});
    const M = uim.Compiled(machineOf(&.{run}, &.{.{ .name = .@"Op.Run", .then = .stay }}));
    const Const = struct {
        pub fn state(_: *const @This()) void {}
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
    const hooks = .{ "state", "viewModel", "validate", "doing", "slice", "subject" };
    inline for (hooks) |hook| {
        const Writes = struct {
            const Self = @This();
            pub fn state(_: if (std.mem.eql(u8, hook, "state")) *Self else *const Self) void {}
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
        pub const commit = "Commit";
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
