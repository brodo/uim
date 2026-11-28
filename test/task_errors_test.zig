//! A task's call follows no route: an error its `prepare` returns, and every error of its steps,
//! are the app core's alone. So `M.FailedInTheApp` (docs/adr/0270-the-apps-error-has-a-model-the-
//! app-core-builds.md) and `M.FailedInto(view)` (docs/adr/0269-a-view-an-error-opens-holds-the-
//! error.md) name no operation that only a task runs, though the routes it would take go on in no
//! window or open a view.
//!
//! The machine opens a page, an app action, and refreshes, a task of the app, both in no window,
//! where the machine's route stays; a document saves, an action of its view, and polls, a task of
//! its kind, both in the window, where the kind's route opens the error dialog. A sync runs as an
//! action of the view and as a task of the kind.

const std = @import("std");
const uim = @import("uim");
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

pub const AppErrorModel = struct { title: []const u8 };

pub const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView), .errors = &.{.{ .name = .any, .do = .to(.ErrorDialog) }} }},
    .app = &.{.{ .name = .page, .do = .to(.@"Op.OpenPage") }},
    .app_error_model = AppErrorModel,
    .tasks = &.{
        .{ .name = .refresh, .op = .@"Op.Refresh" },
        .{ .name = .poll, .op = .@"Op.Poll", .window = .Doc },
        .{ .name = .sync, .op = .@"Op.Sync", .window = .Doc },
    },
    .views = &.{
        .{ .name = .DocView, .kind = .main, .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
        } },
        .{ .name = .ErrorDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
    },
    .operations = &.{
        .{ .name = .@"Op.OpenPage", .then = .stay },
        .{ .name = .@"Op.Refresh", .then = .stay },
        .{ .name = .@"Op.Save", .then = .stay },
        .{ .name = .@"Op.Poll", .then = .stay },
        .{ .name = .@"Op.Sync", .then = .stay },
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);

test "an operation only a task runs is named by no enum of the errors routed" {
    const app = @typeInfo(M.FailedInTheApp).@"enum".field_names;
    try expectEqual(1, app.len);
    try expectEqualStrings("Op.OpenPage", app[0]);
    try expectEqual(null, M.failedInTheApp(.@"Op.Refresh"));
    const into = @typeInfo(M.FailedInto(.ErrorDialog)).@"enum".field_names;
    try expectEqual(2, into.len);
    try expectEqualStrings("Op.Save", into[0]);
    try expectEqualStrings("Op.Sync", into[1]);
    try expectEqual(null, M.failedInto(.ErrorDialog, .@"Op.Poll"));
}
