//! What ADR 0036 asks Zig to build at compile time, tried on the machine of
//! test/generated.ziggy written as Zig data: the enums of the names,
//! `Context`, `Payload`, the unions over views and operations, conditions as
//! Zig functions, and the C struct of each type. Each is compared with what
//! `uim-gen` writes as text for the same machine.

const std = @import("std");
const uim = @import("uim");
const derive = uim.derive;
const g = @import("generated_machine");
const typed = @import("typed_machine");
const t = g.types;
const expect = std.testing.expect;

/// A condition: a function of a `cx` with the fields it may read. It takes
/// `anytype`, since `cx.view` is of an enum built from the table that holds
/// the function.
const Condition = struct {
    Fn: type,
    ptr: *const anyopaque,

    fn of(comptime f: anytype) Condition {
        return .{ .Fn = @TypeOf(f), .ptr = &f };
    }

    fn holds(comptime c: ?Condition, cx: anytype) bool {
        const cond = c orelse return true;
        const f: *const cond.Fn = @ptrCast(@alignCast(cond.ptr));
        return f(cx);
    }
};

const Action = struct {
    name: []const u8,
    do: []const u8,
    when: ?Condition = null,
    payload: ?type = null,
};

const View = struct {
    name: []const u8,
    kind: uim.machine.Kind,
    params: ?type = null,
    view_model: ?type = null,
    requires: ?Condition = null,
    actions: []const Action = &.{},
};

const Case = struct { when: Condition, do: []const u8 };
const Route = struct { name: []const u8, cases: []const Case, otherwise: []const u8 };

const Operation = struct {
    name: []const u8,
    then: []const u8,
    mode: uim.machine.Mode = .blocking,
    params: ?type = null,
    request: ?type = null,
    result: ?type = null,
};

const Task = struct { name: []const u8, op: []const u8, when: ?Condition = null };

const Machine = struct {
    start: []const u8,
    state: type,
    views: []const View,
    global: []const Action = &.{},
    routes: []const Route = &.{},
    operations: []const Operation = &.{},
    tasks: []const Task = &.{},
};

const machine: Machine = .{
    .start = "Home",
    .state = t.State,
    .views = &.{
        .{ .name = "Home", .kind = .main, .actions = &.{
            .{ .name = "plain", .do = "stay" },
            .{ .name = "sync", .do = "Op.Sync", .when = .of(notBusy) },
            .{ .name = "open", .do = "Detail", .payload = t.Path },
            .{ .name = "pick", .do = "Pick", .payload = t.Pick },
            .{ .name = "fixed", .do = "Detail" },
            .{ .name = "tagged", .do = "Op.Tag" },
        } },
        .{ .name = "Detail", .kind = .dialog, .params = t.Path, .requires = .of(repoOpen), .actions = &.{
            .{ .name = "close", .do = "back" },
            .{ .name = "reveal", .do = "back", .when = .of(pathIsAbsolute) },
        } },
    },
    .global = &.{
        .{ .name = "count", .do = "stay", .when = .of(onDetail) },
    },
    .routes = &.{
        .{ .name = "Pick", .cases = &.{
            .{ .when = .of(atLeastTwo), .do = "Home" },
            .{ .when = .of(syncFailedWithoutLabel), .do = "stay" },
        }, .otherwise = "stay" },
    },
    .operations = &.{
        .{ .name = "Op.Sync", .then = "stay", .mode = .concurrent },
        .{ .name = "Op.Tag", .then = "stay", .params = t.Tagged, .request = t.Tagged, .result = t.Repo },
    },
    .tasks = &.{
        .{ .name = "AutoSync", .op = "Op.Sync", .when = .of(autoIsOn) },
    },
};

fn notBusy(cx: anytype) bool {
    return cx.state.sync.status != .busy;
}

fn repoOpen(cx: anytype) bool {
    const repo = cx.state.repo orelse return false;
    return repo.open;
}

fn pathIsAbsolute(cx: anytype) bool {
    return std.mem.startsWith(u8, cx.params.path, "/");
}

/// Names a case of the enum that is built from the table this stands in.
fn onDetail(cx: anytype) bool {
    return cx.view == Views.Detail;
}

fn atLeastTwo(cx: anytype) bool {
    return cx.payload.count >= 2;
}

fn syncFailedWithoutLabel(cx: anytype) bool {
    const failed = cx.@"error" orelse return false;
    return std.mem.eql(u8, failed.name, "Sync.Failed") and cx.payload.label == null;
}

fn autoIsOn(cx: anytype) bool {
    for (cx.state.sync.labels) |label| {
        if (std.mem.eql(u8, label.key, "auto")) return std.mem.eql(u8, label.value, "on");
    }
    return false;
}

fn names(comptime items: anytype) []const []const u8 {
    var out: []const []const u8 = &.{};
    for (items) |item| out = out ++ .{item.name};
    return out;
}

/// The type each item names in `field`, or `void`.
fn typesOf(comptime items: anytype, comptime field: []const u8) []const type {
    var out: []const type = &.{};
    for (items) |item| out = out ++ .{@field(item, field) orelse void};
    return out;
}

const Views = derive.EnumOf(names(machine.views));
const Routes = derive.EnumOf(names(machine.routes));
const Operations = derive.EnumOf(names(machine.operations));
const Tasks = derive.EnumOf(names(machine.tasks));

/// Every action name, once: the global ones first, then each view's.
const Actions = derive.EnumOf(blk: {
    var out: []const []const u8 = &.{};
    var lists: []const []const Action = &.{machine.global};
    for (machine.views) |v| lists = lists ++ .{v.actions};
    for (lists) |list| next: for (list) |a| {
        for (out) |have| if (std.mem.eql(u8, have, a.name)) continue :next;
        out = out ++ .{a.name};
    };
    break :blk out;
});

/// The payload types, each once, in the order the actions name them.
const payload_types: []const type = blk: {
    var out: []const type = &.{};
    var lists: []const []const Action = &.{};
    for (machine.views) |v| lists = lists ++ .{v.actions};
    lists = lists ++ .{machine.global};
    for (lists) |list| next: for (list) |a| {
        const P = a.payload orelse continue;
        for (out) |have| if (have == P) continue :next;
        out = out ++ .{P};
    };
    break :blk out;
};

const Context = derive.ContextOf(blk: {
    var out: []const type = &.{};
    for (machine.views) |v| if (v.params) |P| {
        out = out ++ .{P};
    };
    for (machine.operations) |o| if (o.params) |P| {
        out = out ++ .{P};
    };
    break :blk out ++ payload_types;
});

const Payload = blk: {
    var case_names: []const []const u8 = &.{"none"};
    var case_types: []const type = &.{void};
    for (payload_types) |P| {
        const name = @typeName(P);
        case_names = case_names ++ .{name[std.mem.lastIndexOfScalar(u8, name, '.').? + 1 ..]};
        case_types = case_types ++ .{P};
    }
    break :blk derive.UnionOf(derive.EnumOf(case_names), case_names, case_types);
};

const ViewParams = derive.UnionOf(Views, names(machine.views), typesOf(machine.views, "params"));
const ViewModel = derive.UnionOf(Views, names(machine.views), typesOf(machine.views, "view_model"));
const OpParams = derive.UnionOf(Operations, names(machine.operations), typesOf(machine.operations, "params"));
const Request = derive.UnionOf(Operations, names(machine.operations), typesOf(machine.operations, "request"));
const Result = derive.UnionOf(Operations, names(machine.operations), typesOf(machine.operations, "result"));

/// Do `A` and `B`, two enums, structs or unions, have the same fields in the
/// same order, of the same types?
fn expectSameFields(comptime A: type, comptime B: type) !void {
    const a = switch (@typeInfo(A)) {
        inline .@"enum", .@"struct", .@"union" => |info| info,
        else => comptime unreachable,
    };
    const b = switch (@typeInfo(B)) {
        inline .@"enum", .@"struct", .@"union" => |info| info,
        else => comptime unreachable,
    };
    try std.testing.expectEqual(b.field_names.len, a.field_names.len);
    inline for (a.field_names, b.field_names) |have, want| {
        try std.testing.expectEqualStrings(want, have);
        if (@typeInfo(A) != .@"enum") try std.testing.expectEqual(@FieldType(B, want), @FieldType(A, have));
    }
}

test "the enums of the names are those uim-gen writes" {
    try expectSameFields(Views, g.View);
    try expectSameFields(Routes, g.Route);
    try expectSameFields(Operations, g.Operation);
    try expectSameFields(Tasks, g.Task);
    try expectSameFields(Actions, g.Action);
    try std.testing.expectEqual(@backingInt(g.Operation.@"Op.Tag"), @backingInt(Operations.@"Op.Tag"));
    // A machine without forms has an enum without names.
    try expectSameFields(derive.EnumOf(&.{}), g.Form);
}

test "Context, Payload and the unions over views and operations are those uim-gen writes" {
    try expectSameFields(Context, g.Context);
    const none: Context = .{};
    try std.testing.expectEqual(null, none.path);
    try expectSameFields(Payload, g.Payload);
    try expectSameFields(ViewParams, g.ViewParams);
    try expectSameFields(ViewModel, g.ViewModel);
    try expectSameFields(OpParams, g.OpParams);
    try expectSameFields(Request, g.Request);
    try expectSameFields(Result, g.Result);
    // A built union is switched on and picked from a Context like a written one.
    const cx: Context = .{ .path = "/a" };
    const params = uim.typed.pickCase(ViewParams, .Detail, cx).?;
    switch (params) {
        .Home => return error.TestUnexpectedResult,
        .Detail => |p| try std.testing.expectEqualStrings("/a", p.path),
    }
    const copy = try uim.typed.clone(std.testing.allocator, params);
    defer std.testing.allocator.free(copy.Detail.path);
    try expect(uim.typed.eql(params, copy));
}

fn state(status: t.Status, repo: ?t.Repo) t.State {
    return .{ .sync = .{ .status = status, .labels = &.{.{ .key = "auto", .value = "on" }} }, .repo = repo };
}

test "conditions as Zig functions hold where the conditions uim-gen writes hold" {
    const c = g.conditions;
    const home = machine.views[0];
    const detail = machine.views[1];
    const path: t.Path = .{ .path = "/a" };
    const relative: t.Path = .{ .path = "a" };
    inline for (.{ state(.idle, null), state(.busy, null), state(.idle, .{ .open = true }) }) |s| {
        const at_home = .{ .state = s, .view = Views.Home, .params = {} };
        try std.testing.expectEqual(
            c.when(.Home, 1, .{ .state = s, .view = @as(?g.View, .Home), .params = {} }),
            Condition.holds(home.actions[1].when, at_home),
        );
        try expect(Condition.holds(home.actions[0].when, at_home)); // no condition
        inline for (.{ path, relative }) |p| {
            const generated = .{ .state = s, .view = @as(?g.View, .Detail), .params = p };
            const at_detail = .{ .state = s, .view = Views.Detail, .params = p };
            try std.testing.expectEqual(c.requires(.Detail, generated), Condition.holds(detail.requires, at_detail));
            try std.testing.expectEqual(c.when(.Detail, 1, generated), Condition.holds(detail.actions[1].when, at_detail));
        }
        try std.testing.expectEqual(
            c.taskWhen(.AutoSync, .{ .state = s, .view = @as(?g.View, .Home) }),
            Condition.holds(machine.tasks[0].when, at_home),
        );
    }
    // A condition whose body names the enum built from its own table.
    const idle = state(.idle, null);
    try expect(Condition.holds(machine.global[0].when, .{ .state = idle, .view = Views.Detail }));
    try expect(!Condition.holds(machine.global[0].when, .{ .state = idle, .view = Views.Home }));

    const failed: ?uim.runtime.ErrorInfo = .{ .name = "Sync.Failed", .cause = "" };
    const no_error: ?uim.runtime.ErrorInfo = null;
    const cases = machine.routes[0].cases;
    inline for (.{ t.Pick{ .count = 2 }, t.Pick{ .count = 1 }, t.Pick{ .count = 1, .label = "x" } }) |pick| {
        inline for (.{ failed, no_error }) |err| {
            const cx = .{ .state = idle, .view = Views.Home, .params = {}, .payload = pick, .@"error" = err };
            const generated = .{
                .state = idle,
                .view = @as(?g.View, .Home),
                .params = {},
                .payload = pick,
                .@"error" = err,
            };
            try std.testing.expectEqual(c.routeCase(.Pick, 0, generated), Condition.holds(cases[0].when, cx));
            try std.testing.expectEqual(c.routeCase(.Pick, 1, generated), Condition.holds(cases[1].when, cx));
        }
    }
}

/// Is the C struct built for `T` laid out as `T.C`, the one `uim-gen` writes?
fn expectSameLayout(comptime T: type) !void {
    const Built = derive.C(T);
    const built = @typeInfo(Built).@"struct";
    const written = @typeInfo(T.C).@"struct";
    try std.testing.expectEqual(.@"extern", built.layout);
    try std.testing.expectEqual(written.field_names.len, built.field_names.len);
    try std.testing.expectEqual(@sizeOf(T.C), @sizeOf(Built));
    try std.testing.expectEqual(@alignOf(T.C), @alignOf(Built));
    inline for (built.field_names, written.field_names) |have, want| {
        try std.testing.expectEqualStrings(want, have);
        try std.testing.expectEqual(@offsetOf(T.C, want), @offsetOf(Built, have));
        try std.testing.expectEqual(@sizeOf(@FieldType(T.C, want)), @sizeOf(@FieldType(Built, have)));
    }
}

test "the C struct built for each type is laid out as the one uim-gen writes" {
    var structs: usize = 0;
    inline for (.{ typed.types, t }) |types| {
        inline for (@typeInfo(types).@"struct".decl_names) |name| {
            const T = @field(types, name);
            if (@typeInfo(T) == .@"struct") {
                try expectSameLayout(T);
                structs += 1;
            }
        }
    }
    // Among them `Tree` and `Chain`, which hold themselves, and `Loose`, with a map.
    try expect(structs >= 20);
    try expect(@hasDecl(typed.types, "Tree") and @hasDecl(typed.types, "Chain"));
}
