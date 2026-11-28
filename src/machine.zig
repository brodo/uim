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
};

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
    if (routeIn(t.operations[op].errors, e)) |p| return .{ .of = .operation, .place = p };
    if (t.at_quit) |q| if (q == op) return null;
    if (kind) |k| if (routeIn(t.windows[k].errors, e)) |p| return .{ .of = .kind, .place = p };
    if (routeIn(t.errors, e)) |p| return .{ .of = .machine, .place = p };
    return null;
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
    /// Where the machine goes when the view's `requires` doesn't hold.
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
    /// A window of the kind for each params the app core's `opens` gives.
    open_each: Index,
    /// The window the machine is in, with the params of the context, of the kind.
    reopen: Index,
    /// The window the machine is in, with the params of the kind the app
    /// core's `reopens` reads from the call that ended.
    reopen_with: Index,
    /// Close the window the machine is in.
    close,

    pub const OpenAt = struct { kind: Index, target: *const Target };
};
