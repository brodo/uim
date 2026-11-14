//! The Zig code `uim-gen` writes for the machine in test/generated.ziggy:
//! its conditions in every place one stands, on values of the generated
//! types; `Context`, `Payload` and the constants of actions; the unions of
//! the app core's hooks; and taking params from a `Context`.

const std = @import("std");
const uim = @import("uim");
const g = @import("generated_machine");
const t = g.types;
const c = g.conditions;
const expect = std.testing.expect;

const Path = t.Path;
const home: ?g.View = .Home;
const detail: ?g.View = .Detail;

fn state(status: t.Status, repo: ?t.Repo) t.State {
    return .{ .sync = .{ .status = status, .labels = &.{.{ .key = "auto", .value = "on" }} }, .repo = repo };
}

test "the when of an action reads the state, and the params of its view" {
    const idle = state(.idle, null);
    const busy = state(.busy, null);
    try expect(c.when(.Home, 1, .{ .state = idle, .view = home, .params = {} }));
    try expect(!c.when(.Home, 1, .{ .state = busy, .view = home, .params = {} }));
    try expect(c.when(.Home, 0, .{ .state = busy, .view = home, .params = {} })); // no condition
    try expect(c.when(.Detail, 1, .{ .state = idle, .view = detail, .params = Path{ .path = "/a" } }));
    try expect(!c.when(.Detail, 1, .{ .state = idle, .view = detail, .params = Path{ .path = "a" } }));
}

test "a global action's when reads the params of whichever view is on top" {
    const Params = union(g.View) { Home: void, Detail: Path };
    const idle = state(.idle, null);
    try expect(c.when(null, 0, .{ .state = idle, .view = detail, .params = Params{ .Detail = .{ .path = "/a" } } }));
    try expect(!c.when(null, 0, .{ .state = idle, .view = home, .params = Params{ .Home = {} } }));
}

const RouteCx = struct {
    state: t.State,
    view: ?g.View = .Home,
    params: void = {},
    payload: t.Pick,
    @"error": ?uim.runtime.ErrorInfo,
};

fn routeCx(s: t.State, payload: t.Pick, err: ?uim.runtime.ErrorInfo) RouteCx {
    return .{ .state = s, .payload = payload, .@"error" = err };
}

test "requires, routes, tasks and invariants" {
    const open = state(.idle, .{ .open = true });
    const closed = state(.idle, .{ .open = false });
    const none = state(.idle, null);
    const path: Path = .{ .path = "/a" };
    try expect(c.requires(.Detail, .{ .state = open, .view = detail, .params = path }));
    try expect(!c.requires(.Detail, .{ .state = closed, .view = detail, .params = path }));
    try expect(!c.requires(.Detail, .{ .state = none, .view = detail, .params = path }));
    try expect(c.requires(.Home, .{ .state = none, .view = detail, .params = path }));

    const two: t.Pick = .{ .count = 2 };
    const one: t.Pick = .{ .count = 1 };
    const labelled: t.Pick = .{ .count = 1, .label = "x" };
    const no_error: ?uim.runtime.ErrorInfo = null;
    const failed: ?uim.runtime.ErrorInfo = .{ .name = "Sync.Failed", .cause = "" };
    try expect(c.routeCase(.Pick, 0, routeCx(none, two, no_error)));
    try expect(!c.routeCase(.Pick, 0, routeCx(none, one, no_error)));
    try expect(c.routeCase(.Pick, 1, routeCx(none, one, failed)));
    try expect(!c.routeCase(.Pick, 1, routeCx(none, one, no_error)));
    try expect(!c.routeCase(.Pick, 1, routeCx(none, labelled, failed)));

    try expect(c.taskWhen(.AutoSync, .{ .state = none, .view = home }));
    const off: t.State = .{ .sync = .{ .status = .idle, .labels = &.{} } };
    try expect(!c.taskWhen(.AutoSync, .{ .state = off, .view = home }));

    try expect(c.invariantHolds(.DetailNeedsRepo, .{ .state = none, .view = home }));
    try expect(c.invariantHolds(.DetailNeedsRepo, .{ .state = open, .view = detail }));
    try expect(!c.invariantHolds(.DetailNeedsRepo, .{ .state = closed, .view = detail }));
}

test "a route reads a payload field from whichever case the payload is" {
    const none = state(.idle, null);
    const Cx = struct {
        state: t.State,
        view: ?g.View = .Home,
        params: void = {},
        payload: g.Payload,
        @"error": ?uim.runtime.ErrorInfo,
    };
    const failed: ?uim.runtime.ErrorInfo = .{ .name = "Sync.Failed", .cause = "" };
    const two: Cx = .{ .state = none, .payload = .{ .Pick = .{ .count = 2 } }, .@"error" = null };
    const one: Cx = .{ .state = none, .payload = .{ .Pick = .{ .count = 1 } }, .@"error" = failed };
    const path: Cx = .{ .state = none, .payload = .{ .Path = .{ .path = "/a" } }, .@"error" = failed };
    const nothing: Cx = .{ .state = none, .payload = .none, .@"error" = failed };
    try expect(c.routeCase(.Pick, 0, two)); // $.payload.count >= 2
    try expect(!c.routeCase(.Pick, 0, one));
    try expect(!c.routeCase(.Pick, 0, path)); // a case without `count`
    try expect(!c.routeCase(.Pick, 0, nothing));
    try expect(c.routeCase(.Pick, 1, one)); // $.payload.label is null
    try expect(!c.routeCase(.Pick, 1, path)); // there is no label to be null
    try expect(!c.routeCase(.Pick, 1, nothing));
}

test "Context has a ?T field for every name, and Payload a case for every payload type" {
    const ctx: g.Context = .{};
    try std.testing.expectEqual(null, ctx.path);
    try std.testing.expectEqual(?[]const u8, @FieldType(g.Context, "path"));
    try std.testing.expectEqual(?i64, @FieldType(g.Context, "count"));
    try std.testing.expectEqual(?t.Where, @FieldType(g.Context, "where"));
    try std.testing.expectEqual(?[]const uim.machine.Entry(t.Status), @FieldType(g.Context, "tags"));
    try std.testing.expectEqual(3, @typeInfo(g.Payload).@"union".field_names.len);
    try std.testing.expectEqual(void, @FieldType(g.Payload, "none"));
    try std.testing.expectEqual(t.Path, @FieldType(g.Payload, "Path"));
    try std.testing.expectEqual(t.Pick, @FieldType(g.Payload, "Pick"));
    try expect(!@hasField(g.Payload, "Tagged")); // only the params of an operation
    try std.testing.expectEqual(?*const t.Where, @FieldType(t.Where, "next"));
}

test "the constant params of an action, without names nothing declares" {
    const fixed = g.actionConstants(.Home, 4);
    try std.testing.expectEqualStrings("/fixed", fixed.path.?);
    try std.testing.expectEqualStrings("f", fixed.label.?);
    const tagged = g.actionConstants(.Home, 5);
    try std.testing.expectEqualStrings("a", tagged.tags.?[0].key);
    try std.testing.expectEqual(t.Status.idle, tagged.tags.?[0].value);
    try std.testing.expectEqual(3, tagged.where.?.next.?.x);
    const none = g.actionConstants(null, 0);
    try std.testing.expectEqual(null, none.path);
}

test "the unions of the hooks have a case for each view, operation, form, kind and list" {
    try std.testing.expectEqual(void, @FieldType(g.ViewParams, "Home"));
    try std.testing.expectEqual(t.Path, @FieldType(g.ViewParams, "Detail"));
    try std.testing.expectEqual(t.Tagged, @FieldType(g.OpParams, "Op.Tag"));
    try std.testing.expectEqual(void, @FieldType(g.OpParams, "Op.Sync"));
    try std.testing.expectEqual(t.Tagged, @FieldType(g.Request, "Op.Tag"));
    try std.testing.expectEqual(t.Repo, @FieldType(g.Result, "Op.Tag"));
    try std.testing.expectEqual(void, @FieldType(g.Subject, "Op.Tag"));
    try std.testing.expectEqual(void, @FieldType(g.ViewModel, "Detail"));
    try std.testing.expectEqual(0, @typeInfo(g.Fields).@"union".field_names.len);
    try std.testing.expectEqual(0, @typeInfo(g.Notification).@"union".field_names.len);
    try std.testing.expectEqual(0, @typeInfo(g.Item).@"union".field_names.len);
}

test "a view takes its params from a context, and a context takes a view's params" {
    var ctx = g.actionConstants(.Home, 4);
    const params = uim.typed.pickCase(g.ViewParams, .Detail, ctx).?;
    try std.testing.expectEqualStrings("/fixed", params.Detail.path);
    try expect(uim.typed.pickCase(g.ViewParams, .Home, ctx) != null);
    try expect(uim.typed.pickCase(g.ViewParams, .Detail, g.Context{}) == null); // `path` is required
    // Optional fields may be missing.
    const op = uim.typed.pick(t.Tagged, g.Context{}).?;
    try std.testing.expectEqual(null, op.label);

    // A payload overrides; a dropped name keeps what the context had.
    const payload: g.Payload = .{ .Pick = .{ .count = 1, .label = "p" } };
    const opened: g.Payload = .{ .Path = .{ .path = "/new" } };
    uim.typed.merge(&ctx, opened, uim.typed.keep_none);
    const keep_label: uim.typed.Keep = .{ .names = &.{"label"} };
    uim.typed.merge(&ctx, payload, keep_label);
    try std.testing.expectEqualStrings("/new", ctx.path.?);
    try std.testing.expectEqualStrings("f", ctx.label.?);
    var from_view: g.Context = .{};
    uim.typed.merge(&from_view, params, uim.typed.keep_none);
    const home_params: g.ViewParams = .{ .Home = {} };
    uim.typed.merge(&from_view, home_params, uim.typed.keep_none);
    try std.testing.expectEqualStrings("/fixed", from_view.path.?);
}
