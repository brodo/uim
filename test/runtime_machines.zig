//! The machines of runtime_test.zig, each a namespace with its `machine` and `M`, the
//! compiled one. They share the types below. An operation that needs IO lists
//! one effect of its name without `Op.`, which has the operation's request type,
//! but for `steps`, whose operations take several.

const uim = @import("uim");

pub const State = struct {
    ok: bool,
    x: ?i64 = null,
};

pub const Watcher = struct {
    ok: ?bool = null,
    x: ?i64 = null,
};

pub const FFields = struct {
    name: ?[]const u8 = null,
};

pub const N = struct {
    n: i64,
};

pub const MaybeN = struct {
    n: ?i64 = null,
};

pub const X = struct {
    x: ?[]const u8 = null,
};

pub const Mode = struct {
    mode: ?[]const u8 = null,
};

pub const ModeX = struct {
    mode: ?[]const u8 = null,
    x: ?[]const u8 = null,
};

/// A param that only the ways of a route set.
pub const Pace = struct {
    pace: []const u8,
};

pub const Row = struct {
    n: ?i64 = null,
};

pub const Named = struct {
    view: ?[]const u8 = null,
};

pub const Repo = struct {
    repo: []const u8,
};

pub const OpRequest = struct {
    op: []const u8,
};

pub const Done = struct {
    done: []const u8,
};

pub const Conflict = struct {
    files: []const []const u8,
};

pub const Percent = struct {
    percent: i64,
};

pub const Bare = struct {
    ok: ?bool = null,
};

/// A label: a key and its value.
pub const Label = struct { key: []const u8, value: []const u8 };

/// What a call of `steps` acts on.
pub const Folder = struct { path: []const u8 };

/// The folder an action of `steps` names; the home folder without one.
pub const Target = struct { path: ?[]const u8 = null };

pub const Paths = struct { paths: []const []const u8 };
pub const Note = struct { note: []const u8 };
pub const Sealed = struct { id: []const u8 };
pub const Count = struct { files: i64 };
pub const SaveRequest = struct { note: []const u8, paths: []const []const u8 };

/// Operations of several steps on folders: a save clears what was staged,
/// writes the files, seals them with a note and counts the files; a pull
/// fetches and counts; a peek counts. A look and a survey count too, and only
/// read their folder: a survey blocks the view. The calls of one folder that
/// write it run one at a time, and those that only read it beside them.
pub const steps = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .subject = Folder,
        .other_errors = &.{.@"Disk.Clash"},
        .errors = &.{ .{ .name = .Cancelled, .do = .stay }, .{ .name = .any, .do = .to(.Err) } },
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .save, .do = .to(.@"Op.Save"), .payload = Target },
                    .{ .name = .pull, .do = .to(.@"Op.Pull"), .payload = Target },
                    .{ .name = .peek, .do = .to(.@"Op.Peek"), .payload = Target },
                    .{ .name = .look, .do = .to(.@"Op.Look"), .payload = Target },
                    .{ .name = .survey, .do = .to(.@"Op.Survey"), .payload = Target },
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
            .{
                .name = .@"Op.Save",
                .then = .stay,
                .request = SaveRequest,
                .keeps = Left,
                .subject = true,
                .effects = &.{ .@"Disk.Clear", .@"Disk.Write", .@"Disk.Seal", .@"Disk.Scan" },
            },
            .{
                .name = .@"Op.Pull",
                .then = .stay,
                .mode = .concurrent,
                .cancellable = true,
                .keeps = Left,
                .subject = true,
                .effects = &.{ .@"Net.Fetch", .@"Disk.Scan" },
            },
            .{ .name = .@"Op.Peek", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.@"Disk.Scan"} },
            .{
                .name = .@"Op.Look",
                .then = .stay,
                .mode = .concurrent,
                .subject = true,
                .reads = true,
                .effects = &.{.@"Disk.Scan"},
            },
            .{ .name = .@"Op.Survey", .then = .stay, .subject = true, .reads = true, .effects = &.{.@"Disk.Scan"} },
        },
        .effects = &.{
            .{ .name = .@"Disk.Clear" },
            .{ .name = .@"Disk.Write", .request = Paths },
            .{ .name = .@"Disk.Seal", .request = Note, .result = Sealed },
            .{ .name = .@"Disk.Scan", .result = Count },
            .{ .name = .@"Net.Fetch", .progress = Percent },
        },
    };

    pub const M = uim.Compiled(machine);

    /// What a save or a pull keeps between its steps: how many steps
    /// ended, and the error a step failed with, which fails the operation
    /// once the files are counted.
    pub const Left = struct {
        ended: u32 = 0,
        failure: ?M.OpError = null,
    };
};

pub const actions = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{
            .{ .name = .ok, .reads = &.{.state(.ok)} },
            .{ .name = .notViewIsHome, .reads = &.{.view} },
            .{ .name = .hasParamsXInModeX, .reads = &.{.params} },
            .{ .name = .payloadNAbove10, .reads = &.{.payload} },
            .{ .name = .hasPayloadMode, .reads = &.{.payload} },
        },
        .holds = conditions,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .global = &.{
            .{ .name = .g, .do = .to(.@"Op.A") },
            .{ .name = .guarded, .do = .to(.@"Op.A") },
        },
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .global = true,
                .actions = &.{
                    .{ .name = .guarded, .do = .to(.@"Op.A"), .when = .ok },
                    .{ .name = .notHere, .do = .to(.@"Op.A"), .when = .notViewIsHome },
                    .{ .name = .typed, .do = .to(.R), .payload = N },
                    .{ .name = .withParams, .do = .to(.D), .payload = X, .params = .of(.{ .mode = "squash" }) },
                    .{ .name = .constant, .do = .to(.ByMode), .params = .of(.{ .mode = "squash" }) },
                    .{ .name = .byMode, .do = .to(.ByMode), .payload = Mode },
                    .{ .name = .override, .do = .to(.@"Op.A"), .then = .to(.D) },
                    .{ .name = .pace, .do = .to(.PaceOf) },
                    .{ .name = .moded, .do = .to(.ModeOf), .params = .of(.{ .mode = "squash" }) },
                },
            },
            .{
                .name = .Paced,
                .kind = .dialog,
                .params = Pace,
                .actions = &.{.{ .name = .close, .do = .back }},
            },
            .{
                .name = .D,
                .kind = .dialog,
                .form = .F,
                .params = ModeX,
                .actions = &.{
                    .{ .name = .submit, .do = .to(.@"Op.A"), .valid_form = true },
                    .{ .name = .close, .do = .back },
                    .{ .name = .onX, .do = .to(.Home), .when = .hasParamsXInModeX },
                    .{ .name = .again, .do = .replace(.D) },
                    .{ .name = .fixup, .do = .replace(.D), .params = .of(.{ .mode = "fixup" }) },
                },
            },
            .{
                .name = .Big,
                .kind = .main,
            },
            .{
                .name = .Small,
                .kind = .main,
            },
        },
        .routes = &.{
            .{ .name = .R, .cases = &.{
                .{ .when = .payloadNAbove10, .do = .to(.Big) },
            }, .otherwise = .to(.Small) },
            .{ .name = .ByMode, .cases = &.{
                .{ .when = .hasPayloadMode, .do = .to(.Big) },
            }, .otherwise = .to(.Small) },
            // Each way sets the param its view requires.
            .{
                .name = .PaceOf,
                .cases = &.{.{ .when = .ok, .do = .to(.Paced), .params = .of(.{ .pace = "fast" }) }},
                .otherwise = .to(.Paced),
                .otherwise_params = .of(.{ .pace = "slow" }),
            },
            // The case's constant wins over the action's, and reaches the operation; the otherwise
            // keeps the action's.
            .{
                .name = .ModeOf,
                .cases = &.{.{ .when = .ok, .do = .to(.@"Op.A"), .params = .of(.{ .mode = "rebase" }) }},
                .otherwise = .to(.@"Op.A"),
            },
        },
        .operations = &.{
            .{ .name = .@"Op.A", .then = .back, .params = Mode, .effects = &.{.A} },
        },
        .effects = &.{.{ .name = .A }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }

        pub fn notViewIsHome(view: View) bool {
            return !(view == .Home);
        }

        pub fn hasParamsXInModeX(params: ModeX) bool {
            return params.x != null;
        }

        pub fn payloadNAbove10(payload: Payload) bool {
            return (switch (payload) {
                .N => |p| p.n > 10,
                else => false,
            });
        }

        pub fn hasPayloadMode(payload: Payload) bool {
            return (switch (payload) {
                .Mode => |p| p.mode != null,
                else => false,
            });
        }
    };
};

pub const bare = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = Bare,
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .quit, .do = .quit },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const error_data = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.@"E.Other"},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .error_data = &.{ .{ .name = .@"E.Conflict", .type = Conflict }, .{ .name = .@"E.Lost", .type = Done } },
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .go, .do = .to(.@"Op.Go") },
                },
            },
            .{
                .name = .Conflicts,
                .kind = .dialog,
                .actions = &.{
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
            .{
                .name = .@"Op.Go",
                .then = .stay,
                .errors = &.{.{ .name = .@"E.Conflict", .do = .to(.Conflicts) }},
                .effects = &.{.Go},
            },
            .{ .name = .@"Op.Bg", .then = .stay, .effects = &.{.Bg} },
        },
        .effects = &.{ .{ .name = .Go }, .{ .name = .Bg } },
        .tasks = &.{
            .{ .name = .Tick, .op = .@"Op.Bg" },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const error_loop = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.@"E.X"},
        .errors = &.{.{ .name = .any, .do = .to(.@"Op.A") }},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .go, .do = .to(.@"Op.A") },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.A", .then = .stay, .effects = &.{.A} },
        },
        .effects = &.{.{ .name = .A }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const form = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .form = .F,
                .actions = &.{
                    .{ .name = .q, .do = .quit },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const lists = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .lists = &.{ .{ .name = .rows, .type = Row }, .{ .name = .cols, .type = Row } },
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .lists = &.{.{ .name = .others, .type = Row }},
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const loop = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .loop, .do = .to(.R) },
                },
            },
        },
        .routes = &.{
            .{ .name = .R, .cases = &.{
                .{ .when = .ok, .do = .to(.R) },
            }, .otherwise = .to(.Home) },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const modes = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{ .Rejected, .Boom },
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .load, .do = .to(.@"Op.Load"), .payload = MaybeN },
                    .{ .name = .save, .do = .to(.@"Op.Save") },
                    .{ .name = .maybeSave, .do = .to(.R) },
                    .{ .name = .loadThenSave, .do = .to(.@"Op.Load"), .then = .to(.@"Op.Save") },
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .quit, .do = .quit },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .push, .do = .to(.@"Op.Push") },
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Other,
                .kind = .main,
                .actions = &.{
                    .{ .name = .home, .do = .to(.Home) },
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
        .routes = &.{
            .{ .name = .R, .cases = &.{
                .{ .when = .ok, .do = .to(.Other) },
            }, .otherwise = .to(.@"Op.Save") },
        },
        .operations = &.{
            .{ .name = .@"Op.Load", .then = .stay, .mode = .concurrent, .effects = &.{.Load} },
            .{ .name = .@"Op.Push", .then = .back, .mode = .detached, .cancellable = true, .effects = &.{.Push} },
            .{ .name = .@"Op.Save", .then = .to(.Other), .effects = &.{.Save} },
        },
        .effects = &.{ .{ .name = .Load, .result = MaybeN }, .{ .name = .Push }, .{ .name = .Save } },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const navigation = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.@"E.Other"},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Dlg) },
                    .{ .name = .menu, .do = .to(.Menu) },
                    .{ .name = .fold, .do = .to(.Fold) },
                    .{ .name = .other, .do = .to(.Other) },
                },
            },
            .{
                .name = .Other,
                .kind = .main,
                .actions = &.{
                    .{ .name = .home, .do = .to(.Home) },
                },
            },
            .{
                .name = .Dlg,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .inner, .do = .to(.Dlg2) },
                    .{ .name = .close, .do = .back },
                    .{ .name = .run, .do = .to(.@"Op.Done") },
                    .{ .name = .fail, .do = .to(.@"Op.Fails") },
                },
            },
            .{
                .name = .Dlg2,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                    .{ .name = .home, .do = .home },
                },
            },
            .{
                .name = .Fold,
                .kind = .foldout,
                .actions = &.{
                    .{ .name = .menu, .do = .to(.Menu) },
                    .{ .name = .dlg, .do = .to(.Dlg) },
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Menu,
                .kind = .menu,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                    .{ .name = .fold, .do = .to(.Fold) },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Swap,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.Done", .then = .back, .effects = &.{.Done} },
            .{ .name = .@"Op.Fails", .then = .stay, .effects = &.{.Fails}, .errors = &.{
                .{ .name = .@"E.Swap", .do = .replace(.Swap) },
                .{ .name = .@"E.Stay", .do = .stay },
            } },
        },
        .effects = &.{ .{ .name = .Done }, .{ .name = .Fails } },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const no_ground = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .dialog,
                .requires = .{ .holds = .ok, .otherwise = .back },
                .actions = &.{
                    .{ .name = .x, .do = .stay },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const quit = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .q, .do = .quit },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

/// What a reducer gets and does: the request of its call, a call that names
/// only the actions that can reach its operation, a result it refuses, and
/// `Busy` before `prepare`.
pub const reducers = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.@"Op.Init"),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{ .Refused, .Boom },
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .subject = Repo,
        .tasks = &.{.{ .name = .Bg, .op = .@"Op.Load" }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .save, .do = .to(.@"Op.Save") },
                    .{ .name = .load, .do = .to(.@"Op.Load"), .payload = MaybeN },
                    .{ .name = .reload, .do = .to(.R) },
                    .{ .name = .push, .do = .to(.@"Op.Push") },
                    .{ .name = .retry, .do = .to(.@"Op.Check") },
                    // Its `then` replaces that of Op.Check, so it never reaches Op.Load.
                    .{ .name = .check, .do = .to(.@"Op.Check"), .then = .stay },
                    .{ .name = .choose, .do = .to(.Pick) },
                },
            },
            .{
                .name = .Pick,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .pick, .do = .to(.@"Op.Save"), .payload = MaybeN },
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
            .{
                .name = .Done,
                .kind = .main,
                .actions = &.{
                    .{ .name = .home, .do = .to(.Home) },
                },
            },
        },
        .routes = &.{
            .{ .name = .R, .cases = &.{.{ .when = .ok, .do = .to(.@"Op.Load") }}, .otherwise = .stay },
        },
        .operations = &.{
            .{ .name = .@"Op.Init", .then = .to(.Home), .mode = .concurrent, .effects = &.{.Init} },
            .{ .name = .@"Op.Save", .then = .to(.Done), .request = OpRequest, .effects = &.{.Save} },
            .{
                .name = .@"Op.Load",
                .then = .stay,
                .mode = .concurrent,
                .request = OpRequest,
                .subject = true,
                .effects = &.{.Load},
            },
            .{ .name = .@"Op.Push", .then = .stay, .mode = .detached, .request = OpRequest, .effects = &.{.Push} },
            // A concurrent operation whose failure leads to a blocking one.
            .{
                .name = .@"Op.Check",
                .then = .to(.@"Op.Load"),
                .mode = .concurrent,
                .errors = &.{.{ .name = .any, .do = .to(.@"Op.Save") }},
                .effects = &.{.Check},
            },
        },
        .effects = &.{
            .{ .name = .Init },
            .{ .name = .Save, .request = OpRequest, .result = MaybeN },
            .{ .name = .Load, .request = OpRequest, .result = MaybeN, .progress = Percent },
            .{ .name = .Push, .request = OpRequest },
            .{ .name = .Check },
        },
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const requests = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{.@"Git.Boom"},
        .core_errors = &.{.@"Form.Invalid"},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .view_model = Named,
                .actions = &.{
                    .{ .name = .run, .do = .to(.@"Op.A") },
                    .{ .name = .pure, .do = .to(.@"Op.P") },
                    .{ .name = .check, .do = .to(.@"Op.Check") },
                    .{ .name = .guarded, .do = .to(.@"Op.A"), .when = .ok },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Done,
                .kind = .main,
                .actions = &.{
                    .{ .name = .home, .do = .to(.Home) },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.A", .then = .to(.Done), .effects = &.{.A} },
            // It needs no IO: it lists no effect.
            .{ .name = .@"Op.P", .then = .to(.Done) },
            .{
                .name = .@"Op.Check",
                .then = .to(.Done),
                .errors = &.{.{ .name = .@"Form.Invalid", .do = .stay }},
                .effects = &.{.Check},
            },
        },
        .effects = &.{ .{ .name = .A }, .{ .name = .Check } },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const requires = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .extra, .do = .to(.Extra) },
                    .{ .name = .ask, .do = .to(.Ask) },
                },
            },
            .{
                .name = .Extra,
                .kind = .main,
                .requires = .{ .holds = .ok, .otherwise = .to(.Home) },
                .actions = &.{
                    .{ .name = .ask, .do = .to(.Ask) },
                    .{ .name = .run, .do = .to(.@"Op.Slow") },
                },
            },
            .{
                .name = .Ask,
                .kind = .dialog,
                .requires = .{ .holds = .ok, .otherwise = .back },
                .actions = &.{
                    .{ .name = .close, .do = .back },
                    .{ .name = .more, .do = .to(.More) },
                },
            },
            .{
                .name = .More,
                .kind = .dialog,
                .requires = .{ .holds = .ok, .otherwise = .home },
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.Slow", .then = .stay, .effects = &.{.Slow} },
        },
        .effects = &.{.{ .name = .Slow }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const revisions = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Ask) },
                },
            },
            .{
                .name = .Ask,
                .kind = .dialog,
                .form = .F,
                .actions = &.{
                    .{ .name = .submit, .do = .to(.@"Op.A") },
                    .{ .name = .cancel, .do = .back },
                },
            },
            .{
                .name = .Sure,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .submit, .do = .to(.@"Op.B") },
                    .{ .name = .cancel, .do = .back },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.A", .then = .to(.Sure), .effects = &.{.A} },
            .{ .name = .@"Op.B", .then = .home, .effects = &.{.B} },
        },
        .effects = &.{ .{ .name = .A }, .{ .name = .B } },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const subjects = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .named, .do = .to(.@"Op.Named") },
                    .{ .name = .bare, .do = .to(.@"Op.Bare") },
                },
            },
        },
        .subject = Repo,
        .operations = &.{
            .{ .name = .@"Op.Named", .then = .stay, .subject = true, .effects = &.{.Named} },
            .{ .name = .@"Op.Bare", .then = .stay, .effects = &.{.Bare} },
        },
        .effects = &.{ .{ .name = .Named }, .{ .name = .Bare } },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const tasks = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .errors = &.{ .{ .name = .Cancelled, .do = .stay }, .{ .name = .any, .do = .to(.Err) } },
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .run, .do = .to(.@"Op.A") },
                    .{ .name = .slow, .do = .to(.@"Op.Slow") },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Elsewhere,
                .kind = .main,
            },
        },
        .operations = &.{
            .{ .name = .@"Op.A", .then = .to(.Elsewhere), .request = OpRequest, .effects = &.{.A} },
            .{ .name = .@"Op.Slow", .then = .to(.Elsewhere), .cancellable = true, .effects = &.{.Slow} },
            .{ .name = .@"Op.Bg", .then = .to(.Elsewhere), .effects = &.{.Bg} },
        },
        .effects = &.{
            .{ .name = .A, .request = OpRequest, .result = Done },
            .{ .name = .Slow, .progress = Percent },
            .{ .name = .Bg },
        },
        .tasks = &.{
            .{ .name = .Tick, .op = .@"Op.Bg", .when = .ok },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

pub const unrouted = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.Unrouted},
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .a, .do = .to(.@"Op.X") },
                },
            },
        },
        .operations = &.{
            .{ .name = .@"Op.X", .then = .back, .effects = &.{.X} },
        },
        .effects = &.{.{ .name = .X }},
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};

pub const view_models = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .notifications = &.{.{ .name = .watcher, .type = Watcher }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .view_model = Named,
                .actions = &.{
                    .{ .name = .open, .do = .to(.Bare) },
                    .{ .name = .pop, .do = .to(.Pop) },
                },
            },
            .{
                .name = .Bare,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
            .{
                .name = .Pop,
                .kind = .popover,
                .view_model = Named,
                .actions = &.{
                    .{ .name = .close, .do = .back },
                },
            },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;
};
