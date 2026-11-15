//! The machines of sim_test.zig, each a namespace with its `machine` and `M`, the
//! compiled one. They share the types below.

const uim = @import("uim");

pub const State = struct {
    ok: bool,
};

pub const FFields = struct {
    title: ?[]const u8 = null,
    amend: ?bool = null,
};

pub const Watched = struct {};

pub const Pick = struct {
    path: []const u8,
    deep: ?bool = null,
    depth: ?i64 = null,
    tags: ?[]const Tag = null,
    figure: ?Figure = null,
};

/// One of several things: the simulator chooses a case and makes its value.
pub const Figure = union(enum) {
    none,
    file: []const u8,
    count: i64,
    mark: Tag,
    at: At,
    around: *const Figure,
    many: Many,
};

pub const At = struct { line: i64 };

pub const Many = struct { figures: []const Figure };

pub const Tag = enum { a, b };

pub const Percent = struct {
    percent: i64,
};

pub const Why = struct {
    why: []const u8,
    again: ?*const Why = null,
};

pub const busy = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.Sometimes},
        .core_errors = &.{.@"Form.Invalid"},
        .conditions = conditions,
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .error_data = &.{.{ .name = .@"E.Slow", .type = Why }},
        .notifications = &.{.{ .name = .watcher, .type = Watched }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .ask, .do = .to(.Ask) },
                    .{ .name = .flip, .do = .to(.@"Op.Flip") },
                    .{ .name = .pick, .do = .to(.@"Op.Pick"), .payload = Pick },
                    .{ .name = .slow, .do = .to(.@"Op.Slow") },
                    .{ .name = .push, .do = .to(.@"Op.Push") },
                    .{ .name = .q, .do = .quit },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .run, .do = .to(.@"Op.Run") },
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Ask,
                .kind = .dialog,
                .form = .F,
                .actions = &.{
                    .{ .name = .submit, .do = .to(.@"Op.Run"), .valid_form = true },
                    .{ .name = .cancel, .do = .back },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.Run", .then = .back, .effects = &.{.Run} },
            // It needs no IO.
            .{ .name = .@"Op.Flip", .then = .stay, .mode = .concurrent },
            .{ .name = .@"Op.Pick", .then = .stay, .mode = .concurrent, .effects = &.{.Pick} },
            .{
                .name = .@"Op.Slow",
                .then = .stay,
                .errors = &.{.{ .name = .@"E.Slow", .do = .stay }},
                .cancellable = true,
                .effects = &.{.Slow},
            },
            .{ .name = .@"Op.Push", .then = .stay, .mode = .detached, .cancellable = true, .effects = &.{.Push} },
            .{ .name = .@"Op.Bg", .then = .stay, .mode = .concurrent, .effects = &.{.Bg} },
        },
        .effects = &.{
            .{ .name = .Run },
            .{ .name = .Pick },
            .{ .name = .Slow },
            .{ .name = .Push, .progress = Percent },
            .{ .name = .Bg },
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
};

pub const no_way_out = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.Sometimes},
        .conditions = conditions,
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watched }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .flip, .do = .to(.@"Op.Flip") },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .run, .do = .to(.@"Op.Run") },
                    .{ .name = .close, .do = .back, .when = .notOk },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.Run", .then = .back, .effects = &.{.Run} },
            .{ .name = .@"Op.Flip", .then = .stay, .mode = .concurrent },
        },
        .effects = &.{.{ .name = .Run }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn notOk(s: *const State) bool {
            return !s.ok;
        }
    };
};

pub const plain = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.Sometimes},
        .conditions = conditions,
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watched }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .flip, .do = .to(.@"Op.Flip") },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .run, .do = .to(.@"Op.Run") },
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.Run", .then = .back, .effects = &.{.Run} },
            .{ .name = .@"Op.Flip", .then = .stay, .mode = .concurrent },
        },
        .effects = &.{.{ .name = .Run }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {};
};

/// A machine whose view model and result hold an `i128`, which has no C
/// layout. It runs on the runtime and in the simulator; only the C ABI and
/// the header ask for a C layout, and refuse it.
pub const unlaid = struct {
    pub const Tally = struct {
        count: i128,
    };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .views = &.{.{
            .name = .Home,
            .kind = .main,
            .view_model = Tally,
            .actions = &.{.{ .name = .bump, .do = .to(.@"Op.Bump") }},
        }},
        .operations = &.{.{ .name = .@"Op.Bump", .then = .stay, .mode = .concurrent, .effects = &.{.Bump} }},
        .effects = &.{.{ .name = .Bump, .result = Tally }},
    };

    pub const M = uim.Compiled(machine);
};
