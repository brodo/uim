//! A small machine for host_test.zig: operations in every mode, a task, a
//! list, notifications, a form no view has, and sources: two intervals, one
//! that starts the task and one that posts, a folder per request that a
//! runner of the test watches, and one of the shell's; and a route that leads
//! back to itself while the shell's source is wanted, which fails the session.

const uim = @import("uim");

pub const State = struct {
    /// The shell's source is on.
    shell: bool = false,
};

/// What the sources are asked to do, set by a notification.
pub const Wanted = struct {
    shell: ?bool = null,
    /// The interval of the task, in milliseconds; 0 for none.
    tick: ?u64 = null,
    /// The interval of the pulse, in milliseconds; 0 for none.
    pulse: ?u64 = null,
    folders: ?[]const Subject = null,
};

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
    item: []const u8,
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .other_errors = &.{ .@"Clipboard.Denied", .@"Store.Failed" },
    // Only the app core raises it: an executor that reports it ends its request with `Internal`.
    .core_errors = &.{.@"Input.Invalid"},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay }, .{ .name = .any, .do = .to(.Err) } },
    .error_data = &.{.{ .name = .@"Clipboard.Busy", .type = Subject }},
    .notifications = &.{
        .{ .name = .watcher, .type = Watched },
        .{ .name = .appActivated, .type = Nothing },
        .{ .name = .want, .type = Wanted },
        .{ .name = .pulse, .type = Nothing },
        .{ .name = .changed, .type = Row },
        .{ .name = .seen, .type = Row },
    },
    .conditions = &.{.{ .name = .shellWanted, .reads = &.{.state(.shell)} }},
    .holds = struct {
        pub fn shellWanted(on: bool) bool {
            return on;
        }
    },
    .sources = &.{
        .{ .name = .Ticking, .starts = &.{.Tick}, .request = uim.Every },
        .{ .name = .Pulse, .posts = &.{.pulse}, .request = uim.Every },
        .{ .name = .Folder, .posts = &.{.changed}, .request = Subject, .runs = .many },
        .{ .name = .Shell, .posts = &.{.seen}, .when = .shellWanted },
    },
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
                .{ .name = .paste, .do = .to(.@"Op.Paste") },
                .{ .name = .quit, .do = .quit },
                .{ .name = .spin, .do = .to(.Spin) },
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
    .routes = &.{
        .{ .name = .Spin, .cases = &.{.{ .when = .shellWanted, .do = .to(.Spin) }}, .otherwise = .to(.Home) },
    },
    .subject = Subject,
    // Each operation asks for one effect of its name without `Op.`, with the call's request, but
    // a paste, which reads the clipboard, the shell's, and saves what it read.
    .operations = &.{
        .{ .name = .@"Op.Paste", .then = .stay, .request = N, .subject = true, .effects = &.{ .Copy, .Save } },
        .{ .name = .@"Op.Save", .then = .to(.Saved), .request = N, .subject = true, .effects = &.{.Save} },
        .{
            .name = .@"Op.Load",
            .then = .stay,
            .mode = .concurrent,
            .request = N,
            .subject = true,
            .effects = &.{.Load},
        },
        .{
            .name = .@"Op.Push",
            .then = .stay,
            .mode = .detached,
            .cancellable = true,
            .request = N,
            .subject = true,
            .effects = &.{.Push},
        },
        .{ .name = .@"Op.Copy", .then = .stay, .request = N, .subject = true, .effects = &.{.Copy} },
        .{ .name = .@"Op.Bg", .then = .stay, .mode = .concurrent, .request = N, .subject = true, .effects = &.{.Bg} },
    },
    .effects = &.{
        .{ .name = .Save, .request = N, .result = N },
        .{ .name = .Load, .request = N, .result = N },
        .{ .name = .Push, .request = N, .result = N, .progress = Step },
        .{ .name = .Copy, .request = N, .result = N },
        .{ .name = .Bg, .request = N, .result = N },
    },
    .tasks = &.{
        .{ .name = .Tick, .op = .@"Op.Bg" },
    },
};

pub const M = uim.Compiled(machine);
