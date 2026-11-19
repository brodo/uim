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

/// What a view shows of the state.
pub const Shows = struct {
    ok: bool,
};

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

/// Takes every kind of message the simulator sends: a task it starts, and
/// two sources, one of lines, two while `ok` holds and one while it doesn't,
/// whose runs post what the world says, and an interval that starts a task
/// while `ok` holds.
pub const busy = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .isOk, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{.Sometimes},
        .core_errors = &.{.@"Form.Invalid"},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .error_data = &.{.{ .name = .@"E.Slow", .type = Why }},
        .notifications = &.{ .{ .name = .watcher, .type = Watched }, .{ .name = .seen, .type = At } },
        .sources = &.{
            .{ .name = .Lines, .posts = &.{.seen}, .request = At, .runs = .many },
            .{ .name = .Beat, .starts = &.{.Pulse}, .when = .isOk, .request = uim.Every },
        },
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
            .{ .name = .Pulse, .op = .@"Op.Bg" },
        },
    };

    pub const M = uim.Compiled(machine);
    const View = M.View;
    const ViewParams = M.ViewParams;
    const Context = M.Context;
    const Payload = M.Payload;

    pub const conditions = struct {
        pub fn isOk(ok: bool) bool {
            return ok;
        }
    };

    /// The lines whose runs are on: two while `ok` holds, one while it doesn't.
    pub fn lines(ok: bool) []const At {
        return if (ok) &.{ .{ .line = 1 }, .{ .line = 2 } } else &.{.{ .line = 1 }};
    }
};

pub const no_way_out = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .notOk, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{.Sometimes},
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
        pub fn notOk(ok: bool) bool {
            return !ok;
        }
    };
};

pub const plain = struct {
    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .other_errors = &.{.Sometimes},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .notifications = &.{.{ .name = .watcher, .type = Watched }},
        .forms = &.{.{ .name = .F, .type = FFields }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .view_model = Shows,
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
};

/// `plain` with an error that carries data, which only the app core raises: no executor fails
/// with it.
pub const core_data = struct {
    pub const machine: uim.Machine = blk: {
        var m = plain.machine;
        m.core_errors = &.{.@"Form.Invalid"};
        m.error_data = &.{.{ .name = .@"Form.Invalid", .type = Why }};
        break :blk m;
    };

    pub const M = uim.Compiled(machine);
};

/// Six doors, each with six actions: one opens the next door, the others go
/// back to the first. The third door opens through a gate that holds while
/// `$.ok` does. Behind the sixth is a vault with an operation that can fail.
pub const locks = struct {
    const Name = uim.def.Name;

    /// A door whose action `right` goes `to`, and whose other actions go home.
    fn door(
        comptime name: Name,
        comptime kind: uim.def.Kind,
        comptime right: Name,
        comptime to: uim.def.Target,
    ) uim.def.View {
        var actions: []const uim.def.Action = &.{};
        inline for (.{ .a, .b, .c, .d, .e, .f }) |action| {
            const do: uim.def.Target = if (action == right) to else .home;
            actions = actions ++ [_]uim.def.Action{.{ .name = action, .do = do }};
        }
        return .{ .name = name, .kind = kind, .actions = actions };
    }

    pub const machine: uim.Machine = .{
        .start = .to(.Door1),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .other_errors = &.{ .Sometimes, .Rarely },
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .views = &.{
            door(.Door1, .main, .c, .to(.Door2)),
            door(.Door2, .dialog, .f, .to(.Door3)),
            door(.Door3, .dialog, .a, .to(.Gate)),
            door(.Door4, .dialog, .e, .to(.Door5)),
            door(.Door5, .dialog, .b, .to(.Door6)),
            door(.Door6, .dialog, .d, .to(.Vault)),
            .{
                .name = .Vault,
                .kind = .dialog,
                .actions = &.{
                    .{ .name = .open, .do = .to(.@"Op.Open") },
                    .{ .name = .close, .do = .home },
                },
            },
            .{
                .name = .Err,
                .kind = .dialog,
                .actions = &.{.{ .name = .close, .do = .back }},
            },
        },
        .routes = &.{
            .{ .name = .Gate, .cases = &.{.{ .when = .ok, .do = .to(.Door4) }}, .otherwise = .home },
        },
        .operations = &.{
            .{
                .name = .@"Op.Open",
                .then = .stay,
                .errors = &.{.{ .name = .Sometimes, .do = .stay }},
                .effects = &.{.Open},
            },
        },
        .effects = &.{.{ .name = .Open }},
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

/// A main view whose action `up` turns a dial a step on and whose six others
/// turn it back to the start, each through an operation, and an action
/// `open`, which leads to a vault, available only while the dial is at its
/// last step: five `up`s in a row.
pub const dial = struct {
    pub const Step = enum { s0, s1, s2, s3, s4, s5 };
    pub const Dial = struct { step: Step = .s0 };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = Dial,
        .conditions = &.{.{ .name = .atLast, .reads = &.{.state(.step)} }},
        .holds = conditions,
        .other_errors = &.{.Sometimes},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{
                .{ .name = .up, .do = .to(.@"Op.Up") },
                .{ .name = .a, .do = .to(.@"Op.Reset") },
                .{ .name = .b, .do = .to(.@"Op.Reset") },
                .{ .name = .c, .do = .to(.@"Op.Reset") },
                .{ .name = .d, .do = .to(.@"Op.Reset") },
                .{ .name = .e, .do = .to(.@"Op.Reset") },
                .{ .name = .f, .do = .to(.@"Op.Reset") },
                .{ .name = .open, .do = .to(.Vault), .when = .atLast },
            } },
            .{ .name = .Vault, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .home }} },
            .{ .name = .Err, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
        },
        .operations = &.{
            .{ .name = .@"Op.Up", .then = .stay, .effects = &.{.Tick} },
            .{ .name = .@"Op.Reset", .then = .stay, .effects = &.{.Tick} },
        },
        .effects = &.{.{ .name = .Tick }},
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn atLast(step: Step) bool {
            return step == .s5;
        }
    };
};

/// A main view with sixteen actions that are always available, eight of
/// which open a small dialog, a menu, and a global action `go` that is
/// available only while `$.ok` holds, which the world decides when it
/// begins. In the main view `go` does nothing; the menu has a `go` of its
/// own, which opens the first of three doors in a row, with a vault behind
/// the last.
pub const lottery = struct {
    const Name = uim.def.Name;

    /// A dialog whose `on` goes `to`, and whose five other actions go home.
    fn door(comptime name: Name, comptime to: Name) uim.def.View {
        var actions: []const uim.def.Action = &.{.{ .name = .on, .do = .to(to) }};
        for (.{ .a, .b, .c, .d, .e }) |action|
            actions = actions ++ [_]uim.def.Action{.{ .name = action, .do = .home }};
        const done = actions;
        return .{ .name = name, .kind = .dialog, .actions = done };
    }

    /// A dialog with two actions that stay and one that goes back.
    fn nook(comptime name: Name) uim.def.View {
        return .{ .name = name, .kind = .dialog, .actions = &.{
            .{ .name = .x, .do = .stay },
            .{ .name = .y, .do = .stay },
            .{ .name = .close, .do = .back },
        } };
    }

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .ok, .reads = &.{.state(.ok)} }},
        .holds = conditions,
        .global = &.{.{ .name = .go, .do = .stay, .when = .ok }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .global = true,
                .actions = &.{
                    .{ .name = .menu, .do = .to(.Menu) },
                    .{ .name = .a, .do = .to(.Na) },
                    .{ .name = .b, .do = .to(.Nb) },
                    .{ .name = .c, .do = .to(.Nc) },
                    .{ .name = .d, .do = .to(.Nd) },
                    .{ .name = .e, .do = .to(.Ne) },
                    .{ .name = .f, .do = .to(.Nf) },
                    .{ .name = .g, .do = .to(.Ng) },
                    .{ .name = .h, .do = .to(.Nh) },
                    .{ .name = .i, .do = .stay },
                    .{ .name = .j, .do = .stay },
                    .{ .name = .k, .do = .stay },
                    .{ .name = .l, .do = .stay },
                    .{ .name = .m, .do = .stay },
                    .{ .name = .n, .do = .stay },
                    .{ .name = .o, .do = .stay },
                    .{ .name = .p, .do = .stay },
                },
            },
            nook(.Na),
            nook(.Nb),
            nook(.Nc),
            nook(.Nd),
            nook(.Ne),
            nook(.Nf),
            nook(.Ng),
            nook(.Nh),
            .{
                .name = .Menu,
                .kind = .dialog,
                .global = true,
                .actions = &.{
                    .{ .name = .go, .do = .to(.Door1), .when = .ok },
                    .{ .name = .close, .do = .back },
                },
            },
            door(.Door1, .Door2),
            door(.Door2, .Door3),
            door(.Door3, .Vault),
            .{ .name = .Vault, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .home }} },
        },
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn ok(value: bool) bool {
            return value;
        }
    };
};

/// A main view with sixteen actions that stay, one that turns a switch on or
/// off, and one that opens a menu. The menu's `go` leads to a route that asks
/// in a dialog while the switch is on, and opens a vault otherwise; its
/// sixteen other actions close it. The switch starts on, so the first `go`
/// sent asks.
pub const prompted = struct {
    const fillers = .{ .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m, .n, .o, .p };

    pub const Switch = struct { asks: bool = true };

    /// `first`, then the sixteen actions that each go `to`.
    fn among(comptime first: []const uim.def.Action, comptime to: uim.def.Target) []const uim.def.Action {
        var actions = first;
        for (fillers) |name| actions = actions ++ [_]uim.def.Action{.{ .name = name, .do = to }};
        const done = actions;
        return done;
    }

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = Switch,
        .conditions = &.{.{ .name = .asks, .reads = &.{.state(.asks)} }},
        .holds = conditions,
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = among(&.{
                .{ .name = .toggle, .do = .to(.@"Op.Toggle") },
                .{ .name = .menu, .do = .to(.Menu) },
            }, .stay) },
            .{ .name = .Menu, .kind = .menu, .actions = among(&.{.{ .name = .go, .do = .to(.@"Go.Route") }}, .back) },
            .{ .name = .Ask, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .home }} },
            .{ .name = .Vault, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .home }} },
        },
        .routes = &.{
            .{ .name = .@"Go.Route", .cases = &.{.{ .when = .asks, .do = .to(.Ask) }}, .otherwise = .to(.Vault) },
        },
        .operations = &.{.{ .name = .@"Op.Toggle", .then = .stay, .mode = .concurrent }},
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn asks(value: bool) bool {
            return value;
        }
    };
};

/// A dialog whose form opens invalid: each of its four fields must be filled
/// in. Its `join` needs the form valid and leads to a view nothing else opens.
/// A second form opens valid.
pub const signup = struct {
    pub const Member = struct {
        name: ?[]const u8 = null,
        mail: ?[]const u8 = null,
        street: ?[]const u8 = null,
        city: ?[]const u8 = null,
    };

    pub const Note = struct {
        text: ?[]const u8 = null,
    };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .forms = &.{
            .{ .name = .Member, .type = Member },
            .{ .name = .Note, .type = Note },
        },
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .actions = &.{
                    .{ .name = .sign, .do = .to(.Sign) },
                    .{ .name = .note, .do = .to(.Remark) },
                    .{ .name = .wait, .do = .stay },
                },
            },
            .{
                .name = .Sign,
                .kind = .dialog,
                .form = .Member,
                .actions = &.{
                    .{ .name = .join, .do = .to(.Joined), .valid_form = true },
                    .{ .name = .cancel, .do = .back },
                },
            },
            .{
                .name = .Remark,
                .kind = .dialog,
                .form = .Note,
                .actions = &.{
                    .{ .name = .keep, .do = .back, .valid_form = true },
                    .{ .name = .cancel, .do = .back },
                },
            },
            .{
                .name = .Joined,
                .kind = .dialog,
                .actions = &.{.{ .name = .close, .do = .home }},
            },
        },
    };

    pub const M = uim.Compiled(machine);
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

/// A main view and two dialogs, one that holds a path and one that may, and
/// conditions that read the path or the view. `reveal` needs a path, `forget`
/// one that is null, and `home` and `stay` a view other than the main one. In
/// the main view, which holds no path, none of them can hold; in `File`, which
/// isn't global, the global ones aren't accepted.
pub const reads = struct {
    pub const Path = struct { path: []const u8 };
    pub const MaybePath = struct { path: ?[]const u8 = null };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{
            .{ .name = .hasPath, .reads = &.{.param(.path)} },
            .{ .name = .lacksPath, .reads = &.{.param(.path)} },
            .{ .name = .away, .reads = &.{.view} },
        },
        .holds = conditions,
        .global = &.{
            .{ .name = .reveal, .do = .stay, .when = .hasPath },
            .{ .name = .forget, .do = .stay, .when = .lacksPath },
            .{ .name = .home, .do = .home, .when = .away },
        },
        .views = &.{
            .{ .name = .Home, .kind = .main, .global = true, .actions = &.{
                .{ .name = .open, .do = .to(.File), .payload = Path },
                .{ .name = .maybe, .do = .to(.Maybe) },
                .{ .name = .stay, .do = .stay, .when = .away },
            } },
            .{ .name = .File, .kind = .dialog, .params = Path, .actions = &.{.{ .name = .close, .do = .back }} },
            .{ .name = .Maybe, .kind = .dialog, .global = true, .params = MaybePath, .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .fill, .do = .replace(.Maybe), .params = .of(.{ .path = "a" }) },
            } },
        },
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn hasPath(path: []const u8) bool {
            return path.len != 0;
        }

        pub fn lacksPath(path: ?[]const u8) bool {
            return path == null;
        }

        pub fn away(view: M.View) bool {
            return view != .Home;
        }
    };
};

/// A main view and a dialog, and conditions that read values of the state
/// beside the view. `peek` needs the flag and the dialog, so no value of the
/// flag makes it hold in the main view; `pick` needs a mode, which is
/// optional, and the main view, or the dialog and the mode `c`. `wide`
/// reads three values of sixteen each beside the view, more combinations
/// than are tried, so it is taken as able to hold in the main view, where it
/// never does.
pub const values = struct {
    pub const Mode = enum { a, b, c };
    pub const Sixteen = enum { s0, s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, s12, s13, s14, s15 };
    pub const Values = struct {
        ok: bool = false,
        mode: ?Mode = null,
        x: Sixteen = .s0,
        y: Sixteen = .s0,
        z: Sixteen = .s0,
    };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = Values,
        .conditions = &.{
            .{ .name = .okAway, .reads = &.{ .state(.ok), .view } },
            .{ .name = .modeHere, .reads = &.{ .view, .state(.mode) } },
            .{ .name = .wideAway, .reads = &.{ .state(.x), .state(.y), .state(.z), .view } },
        },
        .holds = conditions,
        .global = &.{
            .{ .name = .peek, .do = .stay, .when = .okAway },
            .{ .name = .pick, .do = .stay, .when = .modeHere },
            .{ .name = .wide, .do = .stay, .when = .wideAway },
        },
        .views = &.{
            .{ .name = .Home, .kind = .main, .global = true, .actions = &.{
                .{ .name = .open, .do = .to(.Dialog) },
            } },
            .{ .name = .Dialog, .kind = .dialog, .global = true, .actions = &.{.{ .name = .close, .do = .back }} },
        },
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn okAway(ok: bool, view: M.View) bool {
            return ok and view != .Home;
        }

        pub fn modeHere(view: M.View, mode: ?Mode) bool {
            return if (view == .Home) mode != null else mode == .c;
        }

        pub fn wideAway(x: Sixteen, y: Sixteen, z: Sixteen, view: M.View) bool {
            return view != .Home and x == y and y == z;
        }
    };
};

/// Routes whose ways only some places take. `Go.Route` takes its first case where the main
/// view is on top, its second for no value of the flag, and its `otherwise` elsewhere: `go`
/// takes the first case in `Home` and the `otherwise` in `Other`, where `swap` pops the dialog
/// and takes either. `Pick.Route` reads the speed, which `pick` sets to `fast`: its `otherwise` is
/// taken from no place.
pub const ways = struct {
    pub const Speed = enum { slow, fast };
    pub const Picked = struct { speed: Speed };
    pub const Flag = struct { on: bool = false };

    pub const machine: uim.Machine = .{
        .start = .to(.Home),
        .state = Flag,
        .conditions = &.{
            .{ .name = .atHome, .reads = &.{.view} },
            .{ .name = .never, .reads = &.{.state(.on)} },
            .{ .name = .fast, .reads = &.{.param(.speed)} },
        },
        .holds = conditions,
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{
                .{ .name = .go, .do = .to(.@"Go.Route") },
                .{ .name = .open, .do = .to(.Other) },
                .{ .name = .pick, .do = .to(.@"Pick.Route"), .params = .of(.{ .speed = Speed.fast }) },
            } },
            .{ .name = .Other, .kind = .dialog, .actions = &.{
                .{ .name = .go, .do = .to(.@"Go.Route") },
                .{ .name = .swap, .do = .replace(.@"Go.Route") },
                .{ .name = .close, .do = .back },
            } },
            .{ .name = .Done, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
            .{ .name = .Fast, .kind = .dialog, .params = Picked, .actions = &.{.{ .name = .close, .do = .back }} },
        },
        .routes = &.{
            .{ .name = .@"Go.Route", .cases = &.{
                .{ .when = .atHome, .do = .to(.Done) },
                .{ .when = .never, .do = .home },
            }, .otherwise = .stay },
            .{ .name = .@"Pick.Route", .cases = &.{.{ .when = .fast, .do = .to(.Fast) }}, .otherwise = .stay },
        },
    };

    pub const M = uim.Compiled(machine);

    pub const conditions = struct {
        pub fn atHome(view: ?M.View) bool {
            return if (view) |v| v == .Home else false;
        }

        pub fn never(on: bool) bool {
            return on and !on;
        }

        pub fn fast(speed: Speed) bool {
            return speed == .fast;
        }
    };
};
