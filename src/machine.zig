//! The tables a UI machine is compiled into: what the runtime, the C ABI and
//! the simulator index. `Compiled` (compile.zig) builds them at compile time
//! from a machine as its author writes it (def.zig), with the enums that name
//! its views, routes, operations, actions, forms, tasks and sources.
//!
//! The tables hold kinds, targets, modes and error routes, which effects end
//! their call and the turn each takes, and how many runs each source has, and are complete
//! at compile time: nothing is built from them when a runtime is created. The
//! types of the values, the conditions and the names of the actions, forms,
//! payloads, lists, errors and notification kinds are in the compiled
//! machine, not here.
//!
//! Indices (`u16`) point into the slices of the same `Tables`, or are the
//! value of an enum of the compiled machine; the enums have the order of the
//! tables, so `@backingInt(View.X)` is the index of view X.

pub const Index = u16;

/// The index in the tables of `tag`, a value of an enum of a compiled machine.
pub fn indexOf(tag: anytype) Index {
    // An enum without values has no table entries to name.
    if (comptime @typeInfo(@TypeOf(tag)).@"enum".field_names.len == 0) unreachable;
    return @backingInt(tag);
}

/// The value of the enum `E` of a compiled machine with the index `i` of its table.
pub fn toEnum(comptime E: type, i: usize) E {
    // An enum without values has no table entries to name.
    if (comptime @typeInfo(E).@"enum".field_names.len == 0) unreachable;
    return @fromBackingInt(@intCast(i));
}

/// How many values the enum `E` of a compiled machine has: its indices are below it.
pub fn count(comptime E: type) comptime_int {
    return @typeInfo(E).@"enum".field_names.len;
}

pub const Tables = struct {
    /// Where the machine starts, in no window: `.open` of the kind `main`
    /// for a machine that names no windows.
    start: Target,
    /// The kinds of windows, in the order of the `WindowKind` enum.
    windows: []const WindowKind,
    /// Error routes that apply to every operation, after its own and those of the kind of the
    /// window its call is made in: the last fallback, and the one of a call made in no window.
    errors: []const ErrorRoute,
    /// How many errors the machine has, the values of its `Error` enum: the closed set of the
    /// errors a call may end with.
    error_count: Index,
    views: []const View,
    routes: []const Route,
    operations: []const Operation,
    /// The effects, in the order of the `Effect` enum.
    effects: []const Effect,
    tasks: []const Task,
    sources: []const Source,
    /// Actions offered by every view with `global = true`; the one whose
    /// `do` is `.quit` and the one whose `do` is `.close` by every view.
    global: []const Action,
    /// The app's actions, offered in every window and with none, each as
    /// it is accepted with no window.
    app: []const Accepted,
    /// The operation a quit runs first (`def.Machine.at_quit`), null for none.
    at_quit: ?Index = null,
    /// The action that quits: the first of the app's actions whose `do` is `.quit`, else the
    /// first global one; a value of the `Action` enum, null where none quits.
    quit_action: ?Index = null,
    /// The dialogs the model opens (`def.View.opens`), in the order of the views: after every
    /// message, the first whose condition holds opens in a window of its kinds. The digest
    /// hashes it where it has any (digest.zig).
    opened: []const Opened = &.{},
};

/// A dialog the model opens: the view, a value of the `View` enum, and the kinds of windows it
/// opens in, values of the `WindowKind` enum. Its `requires` is `.back`: it closes when its
/// condition stops holding.
pub const Opened = struct {
    view: Index,
    kinds: []const Index,
};

/// The dialog the model opens of the view `v` of `t`, null for a view no condition opens.
pub fn openedOf(t: *const Tables, v: usize) ?*const Opened {
    for (t.opened) |*o| if (o.view == v) return o;
    return null;
}

/// A kind of window.
pub const WindowKind = struct {
    name: []const u8,
    /// Where a new window of it begins, with its params as the context.
    start: Target,
    /// The error routes of a call made in a window of it, after the operation's own and before
    /// the machine's.
    errors: []const ErrorRoute = &.{},
};

/// Where an error route a call takes stands: among its operation's own, those of the kind of the
/// window the call was made in, or the machine's.
pub const RouteOf = enum { operation, kind, machine };

/// An error route a call takes: where it stands, and its place there.
pub const RouteTaken = struct { of: RouteOf, place: Index };

/// The error route a call of the operation `op` of `t`, made in a window of the kind `kind` or in
/// no window for null, takes for the error `e`, a value of the `Error` enum: of the operation's own
/// routes the one that names it, else its `.any`; then so of the kind's; then of the machine's.
/// Null where none does. The operation a quit runs first takes its own alone.
pub fn routeTaken(t: *const Tables, op: usize, kind: ?usize, e: Index) ?RouteTaken {
    for (routeLists(t, op, kind), 0..) |routes, of| if (routeIn(routes, e)) |p| {
        return .{ .of = @fromBackingInt(@intCast(of)), .place = p };
    };
    return null;
}

/// The error routes a call of the operation `op` of `t`, made in a window of the kind `kind` or in
/// no window for null, takes, in the order it takes them in, one list per value of `RouteOf`: the
/// operation's own, those of the kind, none for no window, and the machine's. A list after one with
/// an `.any` is empty, and the operation a quit runs first takes its own alone.
pub fn routeLists(t: *const Tables, op: usize, kind: ?usize) [3][]const ErrorRoute {
    const own = t.operations[op].errors;
    var out: [3][]const ErrorRoute = .{ own, &.{}, &.{} };
    if (t.at_quit) |q| if (q == op) return out;
    if (hasAny(own)) return out;
    if (kind) |k| out[1] = t.windows[k].errors;
    if (!hasAny(out[1])) out[2] = t.errors;
    return out;
}

/// Does one of `routes` take every error (`.any`)?
fn hasAny(routes: []const ErrorRoute) bool {
    for (routes) |r| if (r.@"error" == null) return true;
    return false;
}

/// The route `taken` names, of a call of `op` made in a window of `kind`, or in none for null.
pub fn routeOf(t: *const Tables, op: usize, kind: ?usize, taken: RouteTaken) ErrorRoute {
    return switch (taken.of) {
        .operation => t.operations[op].errors[taken.place],
        .kind => t.windows[kind.?].errors[taken.place],
        .machine => t.errors[taken.place],
    };
}

/// The place in `routes` of the route of the error `e`: the one that names it, else its `.any`.
pub fn routeIn(routes: []const ErrorRoute, e: Index) ?Index {
    for (routes, 0..) |r, i| if (r.@"error") |named| if (named == e) return @intCast(i);
    for (routes, 0..) |r, i| if (r.@"error" == null) return @intCast(i);
    return null;
}

/// Where a target of the tables stands: the field that holds it, by the places of the kind,
/// view, route, operation, action and error route it is of.
pub const Place = union(enum) {
    /// The machine's `start`.
    start,
    /// The `start` of a kind of window.
    window_start: Index,
    /// The `do` or the `then` of an action.
    action: ActionPlace,
    /// The target of a view's `requires`, by the view; `.back` for a dialog the model opens.
    requires: Index,
    /// A case of a route, by its place among the cases, or for null its `otherwise`.
    route: struct { route: Index, case: ?Index },
    /// The `then` of an operation.
    then: Index,
    /// An error route of an operation, by its place among the operation's own.
    operation_error: ErrorPlace,
    /// An error route of a kind of window, by its place among the kind's.
    kind_error: ErrorPlace,
    /// One of the machine's error routes, by its place.
    machine_error: Index,

    /// An action, among the global ones, the app's or those a view declares, and which of its
    /// targets: its `do`, or its `then`.
    pub const ActionPlace = struct { of: ActionsOf, place: Index, then: bool };

    /// The actions an action is among: the global ones, the app's, or those of the view.
    pub const ActionsOf = union(enum) { global, app, view: Index };

    /// An error route, by the operation or the kind it is of and its place there.
    pub const ErrorPlace = struct { of: Index, place: Index };
};

/// A target of the tables, with where it stands.
pub const Placed = struct { place: Place, target: Target };

/// Every target the tables `t` hold, each with where it stands: the machine's start, then the
/// start of each kind, the targets of the global actions, the app's and those of each view with
/// its `requires`, the routes, the `then` and the error routes of each operation, and the error
/// routes of each kind and the machine's.
pub fn targetsOf(comptime t: *const Tables) []const Placed {
    comptime {
        @setEvalBranchQuota(100_000_000);
        var out: []const Placed = &.{.{ .place = .start, .target = t.start }};
        for (t.windows, 0..) |k, ki| out = out ++ .{Placed{ .place = .{ .window_start = ki }, .target = k.start }};
        for (t.global, 0..) |a, i| out = out ++ actionTargets(.global, i, a);
        for (t.app, 0..) |info, i| out = out ++ actionTargets(.app, i, info.def.*);
        for (t.views, 0..) |v, vi| {
            for (v.actions, 0..) |a, i| out = out ++ actionTargets(.{ .view = vi }, i, a);
            if (v.requires) |r| out = out ++ .{Placed{ .place = .{ .requires = vi }, .target = r }};
        }
        for (t.routes, 0..) |r, ri| {
            for (r.cases, 0..) |to, i| {
                out = out ++ .{Placed{ .place = .{ .route = .{ .route = ri, .case = i } }, .target = to }};
            }
            out = out ++ .{Placed{ .place = .{ .route = .{ .route = ri, .case = null } }, .target = r.otherwise }};
        }
        for (t.operations, 0..) |op, oi| {
            out = out ++ .{Placed{ .place = .{ .then = oi }, .target = op.then }};
            for (op.errors, 0..) |e, i| {
                const place: Place = .{ .operation_error = .{ .of = oi, .place = i } };
                out = out ++ .{Placed{ .place = place, .target = e.target }};
            }
        }
        for (t.windows, 0..) |k, ki| for (k.errors, 0..) |e, i| {
            out = out ++ .{Placed{ .place = .{ .kind_error = .{ .of = ki, .place = i } }, .target = e.target }};
        };
        for (t.errors, 0..) |e, i| out = out ++ .{Placed{ .place = .{ .machine_error = i }, .target = e.target }};
        return out;
    }
}

/// `placed`, and after them the targets they hold, each with the place of the one that holds it:
/// the inner one of a `.replace`, of an `.openAt`, of an `.openWith`, of an `.over` and of a
/// `.cancelOf`, and those it holds.
pub fn withHeld(comptime placed: []const Placed) []const Placed {
    comptime {
        @setEvalBranchQuota(100_000_000);
        var out = placed;
        var i = 0;
        while (i < out.len) : (i += 1) switch (out[i].target) {
            .replace => |inner| out = out ++ .{Placed{ .place = out[i].place, .target = inner.* }},
            .open_at, .open_with => |x| out = out ++ .{Placed{ .place = out[i].place, .target = x.target.* }},
            .cancel_of => |x| out = out ++ .{Placed{ .place = out[i].place, .target = x.target.* }},
            .over => |x| out = out ++ .{Placed{ .place = out[i].place, .target = x.target.* }},
            else => {},
        };
        return out;
    }
}

/// The `do` of the action `a`, at `place` among the actions `of`, and its `then`.
fn actionTargets(comptime of: Place.ActionsOf, comptime place: Index, comptime a: Action) []const Placed {
    const at: Place.ActionPlace = .{ .of = of, .place = place, .then = false };
    const do: []const Placed = &.{.{ .place = .{ .action = at }, .target = a.do }};
    const then = a.then orelse return do;
    var then_at = at;
    then_at.then = true;
    return do ++ .{Placed{ .place = .{ .action = then_at }, .target = then }};
}

pub const Kind = enum {
    main,
    dialog,
    foldout,
    popover,
    menu,

    /// Stack rank of a transient view; 0 for main views and dialogs.
    pub fn rank(kind: Kind) u2 {
        return switch (kind) {
            .main, .dialog => 0,
            .foldout => 1,
            .popover => 2,
            .menu => 3,
        };
    }
};

pub const View = struct {
    name: []const u8,
    kind: Kind,
    global: bool = false,
    /// The view's form: a value of the `Form` enum.
    form: ?Index = null,
    /// The lists `slice` reads in the view model: values of the `List` enum.
    lists: []const Index = &.{},
    /// Where the machine goes when the view's `requires` doesn't hold: for a dialog the model
    /// opens, `.back` where its condition stops holding.
    requires: ?Target = null,
    /// The actions the view declares.
    actions: []const Action = &.{},
    /// The actions the view accepts: the global ones if it takes those, its
    /// own in place of a global one of the same name, then the app's that
    /// neither has the name of, then the rest of its own.
    accepts: []const Accepted = &.{},
    /// The kinds of windows it is shown in: values of the `WindowKind` enum.
    kinds: []const Index = &.{},
};

/// An action a view accepts, with what the runtime looks up when it is sent.
pub const Accepted = struct {
    def: *const Action,
    /// The view that declares it, or null for a global or an app action.
    source: ?Index,
    /// It is one of the app's actions, which act in no window.
    app: bool = false,
    /// Its place in that view's actions, in the global ones or in the app's.
    place: Index,
    /// Can it start a blocking or detached operation before a view is shown,
    /// or reopen the window, so that it needs the slot of its window or of
    /// the app?
    exclusive: bool,
};

pub const Action = struct {
    /// The action: a value of the `Action` enum.
    action: Index,
    do: Target,
    then: ?Target = null,
    valid_form: bool = false,
    /// The case of `Payload` it takes: a value of its tag, 0 for none.
    payload: Index = 0,
    /// It ends the question of the call that asks with its view (`def.Target.answer` and
    /// `def.Target.cancel`): its `do` is `.stay`, which it never reaches.
    question: ?QuestionEnd = null,
    /// The field of its view's form whose edit sends it, by its place among the fields: an action
    /// the shell never sends.
    on_edit: ?Index = null,
    /// The tasks it starts beside its target (`def.Action.starts`): values of the `Task` enum.
    starts: []const Index = &.{},
    /// The tasks whose calls it cancels (`def.Action.stops`): values of the `Task` enum.
    stops: []const Index = &.{},
};

/// How an action of a view a call asks with ends the question.
pub const QuestionEnd = enum {
    /// The view closes and `step` is handed the answer.
    answer,
    /// The view closes and the call is cancelled.
    cancel,
};

pub const Route = struct {
    name: []const u8,
    /// The target of each case.
    cases: []const Target,
    otherwise: Target,
};

pub const Mode = enum { blocking, detached, concurrent };

pub const Operation = struct {
    name: []const u8,
    then: Target,
    errors: []const ErrorRoute = &.{},
    mode: Mode = .blocking,
    cancellable: bool = false,
    /// Its request names what it acts on.
    subject: bool = false,
    /// It only reads its subject, and takes no turn of it.
    reads: bool = false,
    /// The views a call of it may ask with: values of the `View` enum.
    asks: []const Index = &.{},
    /// The tasks a call of it starts beside it (`def.Operation.starts`): values of the `Task` enum.
    starts: []const Index = &.{},
    /// The tasks whose calls a call of it cancels (`def.Operation.stops`): values of the `Task`
    /// enum.
    stops: []const Index = &.{},
};

pub const Effect = struct {
    name: []const u8,
    /// It ends every call that asks for it: `step` asks for no effect after it.
    ends_call: bool = false,
    /// The turn it takes: a value of the `Turn` enum.
    turn: ?Index = null,
};

pub const Task = struct {
    name: []const u8,
    operation: Index,
    while_running: WhileRunning = .refused,
    /// The kind of window it runs in, a value of the `WindowKind` enum; null
    /// for a task of the app.
    window: ?Index = null,
};

/// What a start of a task does while a call of it runs.
pub const WhileRunning = enum {
    /// It is refused as `already_running`: the call that runs covers it.
    refused,
    /// It is taken, and marks the call: once the call ends, but cancelled, the task starts
    /// again, where its condition holds. A call is marked once.
    once_more,
};

pub const Source = struct {
    name: []const u8,
    /// The kinds its runs post: values of the `NotificationKind` enum.
    posts: []const Index = &.{},
    /// The tasks its runs start: values of the `Task` enum.
    starts: []const Index = &.{},
    /// It has a type of request: it is on once per request the app core gives.
    requested: bool = false,
    /// How many runs of it are on at once: at most one, or one per request.
    runs: Runs = .one,
    /// The kind of window it is on in, per window of it, a value of the
    /// `WindowKind` enum; null for a source of the app.
    window: ?Index = null,
};

/// How many runs a source with a type of request has at once.
pub const Runs = enum {
    /// At most one: the app core's `sources` hook gives one request or none.
    one,
    /// One per request: the hook gives a list.
    many,
};

pub const ErrorRoute = struct {
    /// The error: a value of the `Error` enum, or null for every other
    /// error (`.any`).
    @"error": ?Index,
    target: Target,
    /// No event shows the error: `def.ErrorRoute.quiet`.
    quiet: bool,
};

pub const Target = union(enum) {
    view: Index,
    route: Index,
    operation: Index,
    back,
    home,
    stay,
    quit,
    /// Close the top view unless it is a main view, then continue with the target.
    replace: *const Target,
    /// The window of the kind with the params of the context.
    open: Index,
    /// The window of the kind, then on in it at the target.
    open_at: OpenAt,
    /// The view, shown as a view target shows it, then on at the target in the same window and
    /// message, the view on top.
    over: Over,
    /// A window of the kind for each params the app core's `opens` gives.
    open_each: Index,
    /// The window of the kind with the params the app core's `reopens` reads from the call that
    /// ended, then on in it at the target once it shows a view.
    open_with: OpenAt,
    /// The window the machine is in, with the params of the context, of the kind.
    reopen: Index,
    /// The window the machine is in, with the params of the kind the app
    /// core's `reopens` reads from the call that ended.
    reopen_with: Index,
    /// Close the window the machine is in.
    close,
    /// Cancel the calls of the operation made where the action is sent, then go on at the
    /// target: the `do` of an action alone (`def.Target.cancelOf`).
    cancel_of: CancelOf,

    pub const OpenAt = struct { kind: Index, target: *const Target };
    pub const CancelOf = struct { operation: Index, target: *const Target };
    pub const Over = struct { view: Index, target: *const Target };

    /// Where the target goes, past the calls a `.cancelOf` cancels first: the target it holds,
    /// or itself for any other.
    pub fn goes(t: Target) Target {
        return switch (t) {
            .cancel_of => |c| c.target.*,
            else => t,
        };
    }

    /// The operation whose calls the target cancels before it goes on, null for one that
    /// cancels none: a value of the `Operation` enum.
    pub fn cancels(t: Target) ?Index {
        return switch (t) {
            .cancel_of => |c| c.operation,
            else => null,
        };
    }
};
