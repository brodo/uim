//! A small machine for host_test.zig: operations in every mode, a task, a
//! list, notifications and a form no view has.

const uim = @import("uim");

pub const State = struct {};

pub const Model = struct {
    last: []const []const u8,
    settled: i64,
    progress: i64,
    external: i64,
};

pub const Watched = struct {
    a: ?[]const i64 = null,
};

pub const Nothing = struct {};

pub const Row = struct {
    n: i64,
};

pub const N = struct {
    n: ?i64 = null,
};

pub const Step = struct {
    n: i64,
};

pub const Subject = struct {
    repo: []const u8,
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .other_errors = &.{ .@"Clipboard.Denied", .@"Git.Failed" },
    // Only the app core raises it: an executor that reports it ends its request with `Internal`.
    .core_errors = &.{.@"Input.Invalid"},
    .conditions = conditions,
    .errors = &.{ .{ .name = .Cancelled, .do = .stay }, .{ .name = .any, .do = .to(.Err) } },
    .error_data = &.{.{ .name = .@"Clipboard.Busy", .type = Subject }},
    .notifications = &.{ .{ .name = .watcher, .type = Watched }, .{ .name = .appActivated, .type = Nothing } },
    .forms = &.{.{ .name = .Rename, .type = Nothing }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .view_model = Model,
            .lists = &.{.{ .name = .rows, .type = Row }},
            .actions = &.{
                .{ .name = .save, .do = .to(.@"Op.Save") },
                .{ .name = .load, .do = .to(.@"Op.Load"), .payload = N },
                .{ .name = .push, .do = .to(.@"Op.Push") },
                .{ .name = .copy, .do = .to(.@"Op.Copy") },
                .{ .name = .quit, .do = .quit },
            },
        },
        .{
            .name = .Saved,
            .kind = .main,
            .view_model = Model,
            .lists = &.{.{ .name = .rows, .type = Row }},
            .actions = &.{
                .{ .name = .home, .do = .to(.Home) },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .view_model = Model,
            .actions = &.{
                .{ .name = .close, .do = .back },
            },
        },
    },
    .subject = Subject,
    .operations = &.{
        .{ .name = .@"Op.Save", .then = .to(.Saved), .request = N, .result = N, .subject = true },
        .{ .name = .@"Op.Load", .then = .stay, .mode = .concurrent, .request = N, .result = N, .subject = true },
        .{
            .name = .@"Op.Push",
            .then = .stay,
            .mode = .detached,
            .cancellable = true,
            .request = N,
            .result = N,
            .subject = true,
            .progress = Step,
        },
        .{ .name = .@"Op.Copy", .then = .stay, .request = N, .result = N, .subject = true },
        .{ .name = .@"Op.Bg", .then = .stay, .mode = .concurrent, .request = N, .result = N, .subject = true },
    },
    .tasks = &.{
        .{ .name = .Tick, .op = .@"Op.Bg" },
    },
};

pub const M = uim.Compiled(machine);
const View = M.View;
const ViewParams = M.ViewParams;
const Context = M.Context;
const Payload = M.Payload;

pub const conditions = struct {};
