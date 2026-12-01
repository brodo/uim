//! What `uim.Compiled` builds for the machine in places_machine.zig: the
//! enums of its names, its tables, `Context`, `Payload`, the unions of the
//! app core's hooks, the constants of its actions, and its conditions in
//! every place one stands; and, on a machine of windows of its own, the condition of the `when` of
//! an app's action, and which actions are the app's.

const std = @import("std");
const uim = @import("uim");
const t = @import("places_machine.zig");
const g = t.M;
const c = g.conditions;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

fn state(status: t.Status, store: ?t.Store) t.State {
    return .{ .sync = .{ .status = status, .labels = &.{.{ .key = "auto", .value = "on" }} }, .store = store };
}

/// What a `when` and a `requires` read. The machine has no projections: nothing answers them.
const ViewCx = struct {
    state: *const t.State,
    view: ?g.View,
    params: g.ViewParams,
    @"error": ?g.ErrorInfo = null,
    answers: void = {},
    window: ?void = null,
};

fn at(s: *const t.State, params: g.ViewParams) ViewCx {
    return .{ .state = s, .view = std.meta.activeTag(params), .params = params };
}

test "the enums name the views, routes, operations, tasks and actions in their order" {
    try expectEqual(.{ 0, 1 }, .{ @backingInt(g.View.Home), @backingInt(g.View.Detail) });
    try expectEqual(0, @backingInt(g.Route.Pick));
    try expectEqual(1, @backingInt(g.Operation.@"Op.Tag"));
    try expectEqual(0, @backingInt(g.Task.AutoSync));
    // The global actions come first, then each view's.
    const actions = [_][]const u8{
        "count", "plain", "free", "sync", "open", "pick", "fixed", "tagged", "close", "reveal",
    };
    try expectEqual(actions.len, @typeInfo(g.Action).@"enum".field_names.len);
    for (actions, comptime uim.compile.tagNames(g.Action)) |want, have| try expectEqualStrings(want, have);
    try expectEqual(8, @backingInt(g.Action.close));
    // A machine without forms, notifications, lists or error data has enums without names.
    inline for (.{ g.Form, g.NotificationKind, g.List }) |E| try expectEqual(0, @typeInfo(E).@"enum".field_names.len);
    try expectEqual(0, @typeInfo(g.Failure).@"union".field_names.len);
    try expectEqual(t.State, g.State);
}

test "the tables hold targets, modes and the case of each payload" {
    const tables = g.machine;
    // A machine that names no windows opens its one window, of the kind `main`, at its start.
    try expectEqual(uim.machine.Target{ .open = 0 }, tables.start);
    try expectEqualStrings("main", tables.windows[0].name);
    try expectEqual(uim.machine.Target{ .view = 0 }, tables.windows[0].start);
    try expectEqual(1, @typeInfo(g.WindowKind).@"enum".field_names.len);
    try expectEqual(1, g.kindsOf(.Home).len);
    const home = tables.views[0];
    try expectEqualStrings("Home", home.name);
    try expect(home.global and home.kind == .main and home.requires == null);
    try expectEqual(uim.machine.Target{ .operation = 0 }, home.actions[2].do);
    try expectEqual(uim.machine.Target{ .route = 0 }, home.actions[4].do);
    const payloads = @typeInfo(g.Payload).@"union".field_names;
    try expectEqualStrings("none", payloads[home.actions[0].payload]);
    try expectEqualStrings("Path", payloads[home.actions[3].payload]);
    try expectEqualStrings("Pick", payloads[home.actions[4].payload]);
    try expectEqual(uim.machine.Target.back, tables.views[1].requires.?);
    try expectEqual(2, tables.routes[0].cases.len);
    try expectEqual(uim.machine.Target.stay, tables.routes[0].otherwise);
    try expectEqual(.concurrent, tables.operations[0].mode);
    try expectEqual(0, tables.tasks[0].operation);
    try expectEqual(null, g.problem);
}

test "Context has a ?T field for every name, and Payload a case for every payload type" {
    const ctx: g.Context = .{};
    try expectEqual(null, ctx.path);
    try expectEqual(?[]const u8, @FieldType(g.Context, "path"));
    try expectEqual(?i64, @FieldType(g.Context, "count"));
    try expectEqual(?t.Where, @FieldType(g.Context, "where"));
    try expectEqual(?[]const t.StatusLabel, @FieldType(g.Context, "tags"));
    try expectEqual(3, @typeInfo(g.Payload).@"union".field_names.len);
    try expectEqual(void, @FieldType(g.Payload, "none"));
    try expectEqual(t.Path, @FieldType(g.Payload, "Path"));
    try expectEqual(t.Pick, @FieldType(g.Payload, "Pick"));
    try expect(!@hasField(g.Payload, "Tagged")); // only the params of an operation
}

test "the unions of the hooks have a case for each view, operation and effect" {
    try expectEqual(void, @FieldType(g.ViewParams, "Home"));
    try expectEqual(t.Path, @FieldType(g.ViewParams, "Detail"));
    try expectEqual(t.Tagged, @FieldType(g.OpParams, "Op.Tag"));
    try expectEqual(void, @FieldType(g.OpParams, "Op.Sync"));
    try expectEqual(t.Tagged, @FieldType(g.OpRequest, "Op.Tag"));
    try expectEqual(t.Tagged, @FieldType(g.Request, "Tag"));
    try expectEqual(t.Store, @FieldType(g.Result, "Tag"));
    try expectEqual(void, g.Subject); // the machine names no subject type
    try expectEqual(t.Tagged, g.OpRequestOf(.@"Op.Tag"));
    try expectEqual(t.Store, g.ResultOf(.Tag));
    try expectEqual(t.Path, g.ViewParamsOf(.Detail));
    try expectEqual(void, @FieldType(g.ViewModel, "Detail"));
    try expectEqual(0, @typeInfo(g.Fields).@"union".field_names.len);
    try expectEqual(0, @typeInfo(g.Notification).@"union".field_names.len);
    try expectEqual(0, @typeInfo(g.Item).@"union".field_names.len);
    // What crosses the C ABI, each once: the params, the payloads, and the request and the result of an effect.
    try expectEqual(4, g.crossing.len);
}

test "the constant params of an action" {
    const fixed = g.actionConstants(.{ .view = .Home }, 5);
    try expectEqualStrings("/fixed", fixed.path.?);
    try expectEqualStrings("f", fixed.label.?);
    const tagged = g.actionConstants(.{ .view = .Home }, 6);
    try expectEqualStrings("a", tagged.tags.?[0].key);
    try expectEqual(t.Status.idle, tagged.tags.?[0].value);
    try expectEqual(3, tagged.where.?.next.?.x);
    try expectEqual(null, g.actionConstants(.{ .view = .Home }, 0).path);
    try expectEqual(null, g.actionConstants(.global, 0).path);
}

test "a view takes its params from a context, and a context takes a view's params" {
    var ctx = g.actionConstants(.{ .view = .Home }, 5);
    const params = uim.typed.pickCase(g.ViewParams, .Detail, ctx).?;
    try expectEqualStrings("/fixed", params.Detail.path);
    try expect(uim.typed.pickCase(g.ViewParams, .Home, ctx) != null);
    try expect(uim.typed.pickCase(g.ViewParams, .Detail, g.Context{}) == null); // `path` is required
    // Optional fields may be missing.
    try expectEqual(null, uim.typed.pick(t.Tagged, g.Context{}).?.label);
    // A payload overrides.
    const picked: g.Payload = .{ .Pick = .{ .count = 1, .label = "p" } };
    const opened: g.Payload = .{ .Path = .{ .path = "/new" } };
    uim.typed.merge(&ctx, opened);
    uim.typed.merge(&ctx, picked);
    try expectEqualStrings("/new", ctx.path.?);
    try expectEqualStrings("p", ctx.label.?);
}

test "the when of an action reads the state, and the params of its view" {
    const idle = state(.idle, null);
    const busy = state(.busy, null);
    try expect(c.when(.{ .view = .Home }, 2, at(&idle, .{ .Home = {} })));
    try expect(!c.when(.{ .view = .Home }, 2, at(&busy, .{ .Home = {} })));
    try expect(c.when(.{ .view = .Home }, 0, at(&busy, .{ .Home = {} }))); // no condition
    try expect(c.when(.{ .view = .Home }, 1, at(&busy, .{ .Home = {} }))); // one that reads nothing
    try expect(c.when(.{ .view = .Detail }, 1, at(&idle, .{ .Detail = .{ .path = "/a" } })));
    try expect(!c.when(.{ .view = .Detail }, 1, at(&idle, .{ .Detail = .{ .path = "a" } })));
}

test "a global action's when reads the top view and the params of whichever view it is" {
    const idle = state(.idle, null);
    try expect(c.when(.global, 0, at(&idle, .{ .Detail = .{ .path = "/a" } })));
    try expect(!c.when(.global, 0, at(&idle, .{ .Detail = .{ .path = "" } })));
    try expect(!c.when(.global, 0, at(&idle, .{ .Home = {} })));
}

test "requires, routes and tasks" {
    const open = state(.idle, .{ .open = true });
    const closed = state(.idle, .{ .open = false });
    const none = state(.idle, null);
    const detail: g.ViewParams = .{ .Detail = .{ .path = "/a" } };
    try expect(c.requires(.Detail, at(&open, detail)));
    try expect(!c.requires(.Detail, at(&closed, detail)));
    try expect(!c.requires(.Detail, at(&none, detail)));
    try expect(c.requires(.Home, at(&none, .{ .Home = {} }))); // no condition

    const RouteCx = struct {
        state: *const t.State,
        view: ?g.View = .Home,
        context: g.Context = .{},
        payload: g.Payload,
        @"error": ?g.ErrorInfo = null,
    };
    const failed: ?g.ErrorInfo = .{ .name = .@"Sync.Failed", .cause = "" };
    try expect(c.routeCase(.Pick, 0, RouteCx{ .state = &none, .payload = .{ .Pick = .{ .count = 2 } } }));
    try expect(!c.routeCase(.Pick, 0, RouteCx{ .state = &none, .payload = .{ .Pick = .{ .count = 1 } } }));
    // A payload of another type, or none, has no count.
    try expect(!c.routeCase(.Pick, 0, RouteCx{ .state = &none, .payload = .{ .Path = .{ .path = "/a" } } }));
    try expect(!c.routeCase(.Pick, 0, RouteCx{ .state = &none, .payload = .none }));
    try expect(c.routeCase(.Pick, 1, RouteCx{ .state = &none, .payload = .none, .@"error" = failed }));
    try expect(!c.routeCase(.Pick, 1, RouteCx{ .state = &none, .payload = .none }));
    const labelled: g.Context = .{ .label = "x" };
    try expect(!c.routeCase(.Pick, 1, RouteCx{
        .state = &none,
        .context = labelled,
        .payload = .none,
        .@"error" = failed,
    }));
    // With no view open yet.
    try expect(c.routeCase(.Pick, 1, RouteCx{ .state = &none, .view = null, .payload = .none, .@"error" = failed }));

    const TaskCx = struct { state: *const t.State, view: ?g.View };
    try expect(c.taskWhen(.AutoSync, TaskCx{ .state = &none, .view = .Home }));
    try expect(!c.taskWhen(.AutoSync, TaskCx{ .state = &none, .view = .Detail }));
    const off: t.State = .{ .sync = .{ .status = .idle, .labels = &.{} } };
    try expect(!c.taskWhen(.AutoSync, TaskCx{ .state = &off, .view = .Home }));
}

test "the compiled machine says which variables each condition reads, and where each stands" {
    try expectEqual(8, @typeInfo(g.Condition).@"enum".field_names.len);
    const variables = [_][]const u8{
        "state.sync.status", "live", "param.path", "view", "params", "payload", "context", "error", "state.sync.labels",
    };
    for (variables, comptime uim.compile.tagNames(g.Variable)) |want, have| try expectEqualStrings(want, have);
    try expectEqual(t.Status, g.ValueOf(.@"state.sync.status"));
    try expectEqual([]const t.Label, g.ValueOf(.@"state.sync.labels"));
    try expectEqual(t.State, g.ValueOf(.live));
    try expectEqual(?[]const u8, g.ValueOf(.@"param.path"));
    try expectEqual(g.View, g.ValueOf(.view));
    try expectEqual(?g.ErrorInfo, g.ValueOf(.@"error"));
    const reads = comptime c.reads(.autoIsOn);
    try expectEqual(2, reads.len);
    try expectEqual(g.Variable.@"state.sync.labels", reads[0]);
    try expectEqual(g.Variable.view, reads[1]);
    try expectEqual(0, comptime c.reads(.always).len);

    try expectEqual(g.Condition.notBusy, comptime c.whenOf(.Home, .sync).?);
    try expectEqual(g.Condition.onDetailWithPath, comptime c.whenOf(.Detail, .count).?); // a global one
    try expectEqual(null, comptime c.whenOf(.Home, .plain));
    try expectEqual(null, comptime c.whenOf(.Home, .reveal)); // Home doesn't accept it
    try expectEqual(g.Condition.storeOpen, comptime c.requiresOf(.Detail).?);
    try expectEqual(null, comptime c.requiresOf(.Home));
    try expectEqual(g.Condition.syncFailedWithoutLabel, comptime c.caseOf(.Pick, 1));
    try expectEqual(g.Condition.autoIsOn, comptime c.taskWhenOf(.AutoSync).?);

    const busy = state(.busy, .{ .open = true });
    try expectEqual(t.Status.busy, c.valueOf(.@"state.sync.status", &busy));
    try expect(c.valueOf(.live, &busy).store.?.open);
}

test "a condition that reads a param the top view doesn't hold doesn't hold, nor one whose T is null" {
    const R = @import("sim_machines.zig").reads.M;
    const r = R.conditions;
    const s: R.State = .{ .ok = true };
    const At = struct {
        state: *const R.State,
        view: ?R.View,
        params: R.ViewParams,
        @"error": ?R.ErrorInfo = null,
        answers: void = {},
        window: ?void = null,
    };
    const home: At = .{ .state = &s, .view = .Home, .params = .{ .Home = {} } };
    const empty: At = .{ .state = &s, .view = .Maybe, .params = .{ .Maybe = .{} } };
    const filled: At = .{ .state = &s, .view = .Maybe, .params = .{ .Maybe = .{ .path = "a" } } };
    // `reveal` takes the path as a `[]const u8`: not in Home, nor where it is null.
    try expect(!r.when(.global, 0, home) and !r.when(.global, 0, empty) and r.when(.global, 0, filled));
    // `forget` takes it as a `?[]const u8`, and gets the null.
    try expect(!r.when(.global, 1, home) and r.when(.global, 1, empty) and !r.when(.global, 1, filled));
    // `home` and `stay` read nothing but the view: worked out at compile time.
    try expect(!r.when(.global, 2, home) and r.when(.global, 2, empty));
    try expect(!r.when(.{ .view = .Home }, 2, home));
    try expect(comptime !r.canHold(.Home, .{ .view = .Home }, 2) and r.canHold(.Maybe, .global, 2));
}

/// The fields of a form whose type labels each of them.
const Note = struct {
    title: ?[]const u8 = null,
    pinned: ?bool = null,

    pub fn label(field: std.meta.FieldEnum(Note)) []const u8 {
        return switch (field) {
            .title => "Title",
            .pinned => "Pin to the top",
        };
    }
};

test "a form's fields as an enum, and the label of each field of a form that declares labels" {
    const F = uim.Compiled(.{
        .start = .to(.Home),
        .state = struct {},
        .forms = &.{
            .{ .name = .Note, .type = Note },
            .{ .name = .Plain, .type = struct { title: ?[]const u8 = null } },
        },
        .views = &.{.{ .name = .Home, .kind = .main, .form = .Note }},
    });
    try expectEqual(null, F.problem);
    try expectEqual(std.meta.FieldEnum(Note), F.FieldOf(.Note));
    try expectEqual(1, @backingInt(F.FieldOf(.Note).pinned));
    try expectEqualStrings("Title", F.labelOf(.Note, .title).?);
    try expectEqualStrings("Pin to the top", F.labelOf(.Note, .pinned).?);
    // A form whose type declares no label has none.
    try expectEqual(null, F.labelOf(.Plain, .title));
}

/// A machine of one view, whose names, types and tables a test changes one at a time.
fn little(comptime view: uim.def.Name, comptime Model: type, comptime global: bool) type {
    return uim.Compiled(.{
        .start = .to(view),
        .state = struct {},
        .views = &.{.{ .name = view, .kind = .main, .view_model = Model, .global = global }},
    });
}

test "a machine's digest is made when it is compiled, and differs with its names, its types and its tables" {
    const Model = struct { title: []const u8, count: u32 };
    const Tree = struct { name: []const u8, children: []const @This() };
    const digests = comptime [_]u64{
        little(.Home, Model, false).digest,
        // Another name of the view, of a field, a type of a field, a view that takes the global actions.
        little(.Start, Model, false).digest,
        little(.Home, struct { name: []const u8, count: u32 }, false).digest,
        little(.Home, struct { title: []const u8, count: u64 }, false).digest,
        little(.Home, Model, true).digest,
        // A type that holds itself.
        little(.Home, Tree, false).digest,
    };
    for (digests, 0..) |a, i| for (digests[i + 1 ..]) |b| try expect(a != b);
    // The same machine, compiled again, has the same digest; and so does a type of the same fields.
    try expectEqual(digests[0], comptime little(.Home, Model, false).digest);
    try expectEqual(digests[0], comptime little(.Home, struct { title: []const u8, count: u32 }, false).digest);
    try expect(g.digest != digests[0]);
}

fn stacking(comptime depth: ?usize) type {
    const view: uim.def.View = .{ .name = .Home, .kind = .main, .view_model = struct {} };
    if (depth) |d| return uim.Compiled(.{ .start = .to(.Home), .state = struct {}, .views = &.{view}, .max_depth = d });
    return uim.Compiled(.{ .start = .to(.Home), .state = struct {}, .views = &.{view} });
}

test "a machine's digest differs with the depth of its stacks, where it names one other than the default" {
    const plain = comptime stacking(null).digest;
    try expectEqual(plain, comptime stacking(uim.def.default_max_depth).digest);
    try expect(plain != comptime stacking(3).digest);
    try expect(comptime stacking(3).digest != stacking(4).digest);
}

/// A machine of windows whose app has actions of its own, one with a `when` and one without, for
/// `appWhenOf`.
const AppActions = struct {
    pub const State = struct { open: bool };

    pub const holds = struct {
        pub fn canQuit(open: bool) bool {
            return !open;
        }
    };

    pub const machine: uim.Machine = .{
        .start = .open(.Main),
        .state = State,
        .conditions = &.{.{ .name = .canQuit, .reads = &.{.state(.open)} }},
        .holds = holds,
        .windows = &.{.{ .name = .Main, .start = .to(.Home) }},
        .app = &.{
            .{ .name = .about, .do = .open(.Main) },
            .{ .name = .quit, .do = .quit, .when = .canQuit },
        },
        .global = &.{.{ .name = .close, .do = .close, .when = .canQuit }},
        .views = &.{.{ .name = .Home, .kind = .main, .global = true, .actions = &.{
            .{ .name = .refresh, .do = .stay, .when = .canQuit },
        } }},
    };

    pub const M = uim.Compiled(machine);
};

test "appWhenOf names the condition of the when of an app's action, and none for one of a view" {
    const a = AppActions.M.conditions;
    try expectEqual(AppActions.M.Condition.canQuit, comptime a.appWhenOf(.quit).?);
    try expectEqual(null, comptime a.appWhenOf(.about));
    // An action of a view, or a global one, is not the app's, whatever its when.
    try expectEqual(null, comptime a.appWhenOf(.refresh));
    try expectEqual(null, comptime a.appWhenOf(.close));
    try expectEqual(AppActions.M.Condition.canQuit, comptime a.whenOf(.Home, .refresh).?);
}

test "isApp holds for an app's action, and not for one of a view or a global one" {
    try expect(AppActions.M.isApp(.about));
    try expect(AppActions.M.isApp(.quit));
    try expect(!AppActions.M.isApp(.refresh));
    try expect(!AppActions.M.isApp(.close));
}
