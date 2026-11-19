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
    start: Target,
    /// Error routes that apply to every operation, after its own.
    errors: []const ErrorRoute,
    views: []const View,
    routes: []const Route,
    operations: []const Operation,
    /// The effects, in the order of the `Effect` enum.
    effects: []const Effect,
    tasks: []const Task,
    sources: []const Source,
    /// Actions offered by every view with `global = true`.
    global: []const Action,
};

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
    /// own in place of a global one of the same name, then the rest of its own.
    accepts: []const Accepted = &.{},
};

/// An action a view accepts, with what the runtime looks up when it is sent.
pub const Accepted = struct {
    def: *const Action,
    /// The view that declares it, or null for a global action.
    source: ?Index,
    /// Its place in that view's actions, or in the global ones.
    place: Index,
    /// Can it start a blocking or detached operation before a view is shown?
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
};
