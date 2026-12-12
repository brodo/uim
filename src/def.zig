//! A UI machine as its author writes it: Zig data of these types
//! (uim/docs/ui-machine-format.md). The types of the values it describes are
//! plain Zig types, and its conditions are a list, each with the variables it
//! reads, whose functions a namespace it names declares (`holds`), or one it
//! makes of the compiled machine (`holds_of`), for functions typed on the
//! compiled machine's types. What a call keeps is a type too (`keeps`), or one
//! made of the compiled machine (`keeps_of`). `Compiled` (compile.zig) checks
//! one and builds what the runtime runs.
//!
//!     pub const machine: uim.Machine = .{
//!         .start = .to(.@"Op.LoadAppState"),
//!         .state = State,
//!         .conditions = &.{.{ .name = .hasTrash, .reads = &.{.state(.@"trash.count")} }},
//!         .holds = conditions,
//!         .views = &.{
//!             .{ .name = .NotesView, .kind = .main, .actions = &.{
//!                 .{ .name = .@"trash.open", .do = .to(.TrashView), .when = .hasTrash },
//!             } },
//!         },
//!     };

const tables = @import("machine.zig");

/// A name in a machine, written as an enum literal: `.NotesView`, or
/// `.@"Op.Sync"` for one that is not a Zig identifier.
pub const Name = @TypeOf(.name);

pub const Kind = tables.Kind;
pub const Mode = tables.Mode;
pub const WhileRunning = tables.WhileRunning;
pub const Runs = tables.Runs;

/// The most views a window's stack holds where the machine names no `max_depth`.
pub const default_max_depth: usize = 8;

pub const Machine = struct {
    /// Where the machine starts. With `windows`, it runs in no window and
    /// goes on to a target that opens windows; without, it is where the
    /// one window of the kind `main` begins.
    start: Target,
    /// The type of the live state of the app, a struct.
    state: type,
    /// The kinds of windows, each with its params, its live state and where
    /// a new window of it begins. A machine that names none has one kind,
    /// `main`, without params or state, opened at the start at `start` and
    /// never closed.
    windows: []const Window = &.{},
    /// The most views the stack of one window holds, its main view counted.
    /// `uim.stacks` lists the stacks a window can hold and refuses a machine
    /// where one is deeper; the runtime keeps a stack in an array of it.
    max_depth: usize = default_max_depth,
    /// The app's actions, offered whatever window is in front and with
    /// none: sent with no window, or to a window where no action of its
    /// own has the name, they act in no window, with a context of what each
    /// is given alone.
    app: []const Action = &.{},
    /// The conditions the machine names, each with the variables it reads.
    conditions: []const Condition = &.{},
    /// The projections of the model that take a param, each with the param
    /// it takes and the type of its answer, which has few values. A
    /// condition reads one as a variable, `Read.projection`, and the app
    /// core answers it with its `project` hook.
    projections: []const Projection = &.{},
    /// The namespace of the functions of the conditions: the public function
    /// of a condition's name, which takes the variables the condition reads,
    /// in their order, and returns `bool`, or `Holds(why)` for a condition
    /// that names its reasons. A machine gives this or `holds_of`, not both.
    holds: type = struct {},
    /// The namespace of the functions of the conditions as a function of the
    /// compiled machine, which `Compiled` calls with itself: for functions
    /// typed on its `View`, `Payload` or `ErrorInfo` in a file that names no
    /// machine, `pub fn Of(comptime M: type) type`. What it gives is checked
    /// as `holds` is.
    holds_of: ?fn (comptime M: type) type = null,
    views: []const View,
    /// Actions offered by every view with `global = true`.
    global: []const Action = &.{},
    routes: []const Route = &.{},
    operations: []const Operation = &.{},
    /// The pieces of IO the operations ask for, each with its types. An
    /// operation lists those it may ask for in its `effects`.
    effects: []const Effect = &.{},
    /// The turns of effects: each names what many calls of different
    /// subjects touch for one step, such as a file of the app's. An effect
    /// takes the one it names (`Effect.turn`): of the effects that take one
    /// turn, one is in flight at a time, in the order the steps asked for them.
    turns: []const Name = &.{},
    tasks: []const Task = &.{},
    /// Where the messages come from that arrive without being asked for:
    /// each source with the kinds of notification it posts and the tasks it
    /// starts. A host runs a source by a route of the project, the shell
    /// one without.
    sources: []const Source = &.{},
    /// Error routes that apply to every operation, after its own and those of the kind of the
    /// window its call is made in: the last fallback everywhere, and the one alone of a call
    /// made in no window. In a machine that names no windows, those of its one window.
    errors: []const ErrorRoute = &.{},
    /// The type of the model of the app's error, a struct: what a shell shows of the error of a
    /// call made in no window that no window shows, which the app core's `appErrorModel` builds
    /// from the operation that failed and the error. Null: the app's error has no model, and a
    /// shell shows its cause.
    app_error_model: ?type = null,
    /// The operation a quit runs first, whose `then` is `.quit`: a call of it is made at every
    /// quit, beside every call, and saves or asks before the app ends. Ended `Cancelled`, the
    /// quit is withdrawn; ended otherwise, the quit waits for the calls that run. No action,
    /// route, `then`, error route or task reaches it, and it has no error routes. Null: a quit
    /// waits for the calls that run at once.
    at_quit: ?Name = null,
    /// The type of the data of each error name that carries data.
    error_data: []const Typed = &.{},
    /// The errors the app raises that have no data and no route of their
    /// own. With the runtime's own errors, those of `error_data`, those
    /// an error route names and `core_errors`, they are the errors of the
    /// machine: `Error`.
    other_errors: []const Name = &.{},
    /// The errors only the app core raises, from `prepare` or `step`, such
    /// as `Form.Invalid`: no effect ends with one. The runtime turns one a
    /// driver resolves an effect with into `Internal`, and the simulator
    /// never fails an effect with one.
    core_errors: []const Name = &.{},
    /// The type of the data of each kind of `notify`.
    notifications: []const Typed = &.{},
    /// The forms, each with the type of its fields: a struct whose every
    /// field is `?T`. An edit sends some of them; the app core holds them
    /// all. The library holds the rest of a form: whether it is valid, an
    /// error and a hint per field, and how many edits it has had. A fields
    /// type may declare `pub fn label(field: std.meta.FieldEnum(@This()))
    /// []const u8`, a label that is not empty for every field; the header
    /// has `<prefix>_<Form>_label(field)` for it.
    forms: []const Typed = &.{},
    /// The type of what a call acts on: one for the whole machine. An
    /// operation with `subject = true` names one with each call. The calls
    /// of one subject that write it run one at a time, so the runtime
    /// compares subjects: a subject is made of values that can be compared.
    subject: ?type = null,
    /// The app's text that never changes, the same on every platform: a
    /// namespace whose public declarations are each a text, such as
    /// `pub const save = "Save";`. The header has a string constant
    /// `<P>_TEXT_<name>` for each.
    texts: type = struct {},
    /// The type of the settings a shell creates a core with, a struct. The
    /// C ABI hands them to the project's `create`; the runtime never reads them.
    settings: ?type = null,
    /// What the app core states is sometimes so, each by its name, with
    /// `uim.Sometimes(M).at(.name, condition)` where it holds: each is a point
    /// of the simulation, which some session or journey must reach. A name no
    /// line states is one no session reaches. Nothing else reads them: no table,
    /// no header and no log holds one.
    sometimes: []const Name = &.{},
    /// How values of the state go together: each a condition that holds of
    /// every state the runtime shows, in every open view that holds each param
    /// it reads. The trial of an action's condition in a view tries only the
    /// values the view's `requires` and these leave, so a reason they rule out
    /// there is no point; the simulator holds each of every view it shows.
    relations: []const Relation = &.{},
};

/// How values of the state go together (`Machine.relations`): `.{ .always = .name }`.
pub const Relation = struct {
    /// A condition the machine declares, without reasons, that always holds.
    always: Name,
};

/// A name the machine chooses, with the type of its values.
pub const Typed = struct {
    name: Name,
    type: type,
};

/// A kind of window: its name, the type of its params, which tell two
/// windows of it apart (none for a kind with one window at most), the type
/// of its live state (none for a kind with no state of its own), the
/// target a new window of it begins at, with its params as the context, and
/// the error routes of the calls made in its windows.
pub const Window = struct {
    name: Name,
    /// The type of the params, a struct.
    params: ?type = null,
    /// The type of the live state of a window of it, a struct, which the
    /// app core's `windowState` gives and `Read.window` reads.
    state: ?type = null,
    start: Target,
    /// The error routes of a call made in a window of it, as an operation's: taken for an error
    /// the operation routes none of, before the machine's `errors`.
    errors: []const ErrorRoute = &.{},
};

/// Where to go next: `.to(.Name)` for a view, a route or an operation,
/// `.back`, `.home`, `.stay`, `.quit`, `.replace(.Name)`, or a target of the
/// windows: `.open(.Kind)`, `.openAt(.Kind, target)`, `.openEach(.Kind)`,
/// `.openWith(.Kind, target)`, `.reopen(.Kind)`, `.reopenWith(.Kind)` and
/// `.close`; as the `do` of
/// an action of a view an operation asks with, `.answer` and `.cancel`; and,
/// as the `do` of any other action, `.cancelOf(.Op, target)`.
pub const Target = struct {
    where: enum {
        name,
        back,
        home,
        stay,
        quit,
        open,
        open_at,
        over,
        open_each,
        open_with,
        reopen,
        reopen_with,
        close,
        answer,
        cancel,
        cancel_of,
    },
    /// The view, route or operation, the kind of window, or the operation
    /// `.cancelOf` cancels the calls of.
    name: ?Name = null,
    /// Close the top view unless it is a main view, then continue with `name`.
    replaces: bool = false,
    /// Where `.openAt` and `.openWith` go on in the window, where `.over` goes on over its view,
    /// and where `.cancelOf` goes on.
    at: ?*const Target = null,

    /// Close the top view. The bottom main view is never closed.
    pub const back: Target = .{ .where = .back };
    /// Close everything above the main view.
    pub const home: Target = .{ .where = .home };
    /// Show the top view again; in no window, the windows.
    pub const stay: Target = .{ .where = .stay };
    /// End the session.
    pub const quit: Target = .{ .where = .quit };
    /// Close the window it is reached in, once its calls have ended.
    pub const close: Target = .{ .where = .close };
    /// In a view an operation asks with (`Operation.asks`): hand the call that
    /// asked the answer, the view and the action with its payload, and close
    /// the view after `step` read it and its form.
    pub const answer: Target = .{ .where = .answer };
    /// In a view an operation asks with: cancel the call that asked, as the
    /// driver's `cancel` does, and close the view.
    pub const cancel: Target = .{ .where = .cancel };

    /// The view, route or operation called `name`.
    pub fn to(name: Name) Target {
        return .{ .where = .name, .name = name };
    }

    /// Close the top view unless it is a main view, then go to `name`.
    pub fn replace(name: Name) Target {
        return .{ .where = .name, .name = name, .replaces = true };
    }

    /// The window of `kind` with the params of the context: brought to the
    /// front where it is open, opened at its kind's `start` where not.
    pub fn open(kind: Name) Target {
        return .{ .where = .open, .name = kind };
    }

    /// As `open`, and then on in that window at `at`, where its slot is free.
    pub fn openAt(kind: Name, comptime at: Target) Target {
        const held = at;
        return .{ .where = .open_at, .name = kind, .at = &held };
    }

    /// The view `view`, shown as `.to(view)` shows it, and then on at `at` in the same window and
    /// the same message, with the same context, `view` on top: a view opened over it, a route, an
    /// operation or `.stay`.
    pub fn over(view: Name, comptime at: Target) Target {
        const held = at;
        return .{ .where = .over, .name = view, .at = &held };
    }

    /// Cancel each call of the operation `op` made where the action is sent, in
    /// its window or, for an app action, in none, as the driver's `cancel`
    /// does, then go on at `then`. The action is offered only while such a
    /// call is in flight and not cancelling. The `do` of an action alone, and
    /// of none of a view an operation asks with.
    pub fn cancelOf(op: Name, comptime then: Target) Target {
        const held = then;
        return .{ .where = .cancel_of, .name = op, .at = &held };
    }

    /// A window of `kind` for each params the app core's `opens` gives, in
    /// its order: each that is not open begins at its kind's `start`.
    pub fn openEach(kind: Name) Target {
        return .{ .where = .open_each, .name = kind };
    }

    /// The window of `kind` with the params the app core's `reopens` reads
    /// from the call that ended, brought to the front or opened at its kind's
    /// `start`, and then on in it at `at`, with the call's context over the
    /// window's params: at once where it was open, else once its start shows
    /// a view; not where its slot is taken, its start ends at an error or it
    /// closes first. The `then` of a blocking operation, its own or an
    /// action's, and nothing else.
    pub fn openWith(kind: Name, comptime at: Target) Target {
        const held = at;
        return .{ .where = .open_with, .name = kind, .at = &held };
    }

    /// The window the machine is in takes the params of the context, of
    /// `kind`, keeping its id: its views close and it begins at the kind's
    /// `start`. Where another window has those params, that one comes to
    /// the front instead.
    pub fn reopen(kind: Name) Target {
        return .{ .where = .reopen, .name = kind };
    }

    /// As `reopen`, with the params of `kind` the app core's `reopens` reads
    /// from the call that ended: the `then` of a blocking operation, its own
    /// or an action's, and nothing else.
    pub fn reopenWith(kind: Name) Target {
        return .{ .where = .reopen_with, .name = kind };
    }
};

pub const View = struct {
    name: Name,
    kind: Kind,
    /// Also accepts the machine's `global` actions.
    global: bool = false,
    /// The name of one of the machine's `forms`.
    form: ?Name = null,
    /// The type of the params the view holds, a struct.
    params: ?type = null,
    /// The type of the view model, a struct.
    view_model: ?type = null,
    /// The long lists `slice` reads, each with the type of its items.
    lists: []const Typed = &.{},
    requires: ?Requires = null,
    /// A dialog the model opens, by a condition and no action.
    opens: ?Opens = null,
    actions: []const Action = &.{},
};

/// A condition: a name the machine uses where it asks whether something
/// holds, and the variables its function reads.
pub const Condition = struct {
    name: Name,
    /// What the function takes, in its order.
    reads: []const Read = &.{},
    /// The reasons it doesn't hold, an exhaustive enum of the ways it fails.
    /// Its function then returns `Holds(why)`: `.yes`, or `.no` with the
    /// reason, which an action of the top view whose `when` names it is
    /// withheld for. Without it, the function returns `bool`.
    why: ?type = null,
};

/// What the function of a condition that names its reasons returns: it
/// holds, `.yes`, or it doesn't, `.no` with the reason, a value of `Why`.
/// Each way it fails names its reason: `.no` has no value without one.
pub fn Holds(comptime Why: type) type {
    return union(enum) {
        yes,
        no: Why,

        /// The enum of the reasons.
        pub const Reason = Why;

        /// Whether it holds.
        pub fn holds(h: @This()) bool {
            return h == .yes;
        }
    };
}

/// A variable a condition reads: `.state(.@"sync.status")`, `.view`,
/// `.param(.path)`, `.projection(.movable)`, `.window(.@"store.busy")`, ….
/// What a condition reads, its place must have: a task has no params and no
/// projections, only a route has the context and the payload, a route and a
/// view's own action and `requires` the error, and what stands in no window, an `app` action, a task or a source of the
/// app, reads nothing of a window.
pub const Read = struct {
    of: Of,
    /// The path through the state's structs, or the name of the param or
    /// of the projection.
    name: ?Name = null,

    pub const Of = enum { live, state, view, param, params, context, payload, @"error", projection, window };

    /// The live state, whole: `State` or `*const State`.
    pub const live: Read = .{ .of = .live };
    /// The top view: `View`, or `?View` in a route, where no view may be open yet.
    pub const view: Read = .{ .of = .view };
    /// The params of the top view, whole: the view's params type in one of
    /// its own actions and its `requires`, `ViewParams` in a global action.
    pub const params: Read = .{ .of = .params };
    /// In a route, the action's context: `Context`.
    pub const context: Read = .{ .of = .context };
    /// In a route, the action's payload: `Payload`.
    pub const payload: Read = .{ .of = .payload };
    /// In a route, the error that led there; in a view's own action and its
    /// `requires`, the error the view holds: `?ErrorInfo`.
    pub const @"error": Read = .{ .of = .@"error" };

    /// A value of the live state, by its path through the state's structs:
    /// `.state(.@"sync.status")`.
    pub fn state(path: Name) Read {
        return .{ .of = .state, .name = path };
    }

    /// A param of the top view, by its name; in a route, the field of that
    /// name of the context.
    pub fn param(name: Name) Read {
        return .{ .of = .param, .name = name };
    }

    /// A projection the machine declares, by its name: the app core's
    /// answer for the argument the top view holds, of the projection's
    /// param; in a route, for the field of that name of the context.
    pub fn projection(name: Name) Read {
        return .{ .of = .projection, .name = name };
    }

    /// A value of the live state of the window the condition stands in,
    /// by its path through the structs of its kind's `state`: one type in
    /// every kind it is read in.
    pub fn window(path: Name) Read {
        return .{ .of = .window, .name = path };
    }
};

/// A projection of the model that takes a param: a fact of the model about
/// a value a view holds, such as whether the item a menu is on can be moved.
///
///     .{ .name = .movable, .of = .param(.id), .type = bool }
pub const Projection = struct {
    name: Name,
    /// The param it takes as its argument: `.param(.id)`.
    of: Read,
    /// The type of its answer: a `bool`, an exhaustive enum or an optional
    /// of one.
    type: type,
};

/// The view is shown only while the condition `holds`.
pub const Requires = struct {
    holds: Name,
    otherwise: Target,
};

/// A dialog the model opens: after every message, in each open window of
/// the kinds `in` where the condition `when` holds and nothing keeps it out,
/// it opens over whatever is shown, and it closes when `when` stops holding.
///
///     .opens = .{ .when = .changedOnDisk, .in = &.{.Document} }
pub const Opens = struct {
    /// The condition it opens on. It reads the live state, the window's
    /// state and the view on top, and no param.
    when: Name,
    /// The kinds of windows it opens in; left out in a machine that names
    /// no windows.
    in: []const Name = &.{},
};

pub const Action = struct {
    name: Name,
    do: Target,
    /// Replaces the `then` of the operation `do` names.
    then: ?Target = null,
    /// The name of a condition: the action is available while it holds.
    when: ?Name = null,
    /// The action also needs the view's form to be valid.
    valid_form: bool = false,
    /// The type of the payload, a struct.
    payload: ?type = null,
    /// Constants added to the action's context: `.of(.{ .format = .pdf })`.
    /// Each sets its param to a value; none is null.
    params: ?Constants = null,
    /// The type of what the app core gives the action, a struct: its `given` hook answers it
    /// from the model, such as the item selected, and its fields fill the action's context by
    /// their names after the top view's params. The action's `when` reads a param of its name
    /// from it, and every projection of that param. Each field is a param some view, operation
    /// or payload declares, of its type up to `?`, and none has the name of a field of the
    /// payload or of a constant.
    given: ?type = null,
    /// A field of the view's form whose edit sends the action, in the message of the edit, with
    /// the value edited as its payload: `struct { <field>: T }` for a field `?T`. The shell never
    /// sends it. Its `do` leads to no view: `.stay`, a concurrent operation whose `then` stays,
    /// or a route whose ways do.
    on_edit: ?Name = null,
    /// The tasks the action starts where it is taken, beside its target: once the message has
    /// resolved its target, after its `stops`, each where its `when` holds, as a start of the
    /// driver's does while a call of it runs. A task of its window's kind, or the app's.
    starts: []const Name = &.{},
    /// The tasks whose calls the action cancels where it is taken, once the message has resolved
    /// its target and before its `starts`: a call of each that is in flight and not cancelling,
    /// as the driver's `cancel` cancels one. It changes nothing of whether the action is
    /// offered. Each runs an operation that is `cancellable`.
    stops: []const Name = &.{},
};

/// The constant params of an action, or of a case or the `otherwise` of a route: a struct
/// literal with a field per param.
pub const Constants = struct {
    Literal: type,
    ptr: *const anyopaque,

    pub fn of(comptime literal: anytype) Constants {
        return .{ .Literal = @TypeOf(literal), .ptr = &literal };
    }

    pub fn names(comptime c: Constants) []const [:0]const u8 {
        return @typeInfo(c.Literal).@"struct".field_names;
    }

    pub fn value(comptime c: Constants) c.Literal {
        const literal: *const c.Literal = @ptrCast(@alignCast(c.ptr));
        return literal.*;
    }
};

pub const Route = struct {
    name: Name,
    /// Checked in order; the first whose condition holds wins.
    cases: []const Case,
    otherwise: Target,
    /// Constants added to the action's context when `otherwise` is taken, as a case's `params`.
    otherwise_params: ?Constants = null,
};

pub const Case = struct {
    /// The name of a condition.
    when: Name,
    do: Target,
    /// Constants added to the action's context when the case is taken: `.of(.{ .format = .pdf })`.
    /// Each sets its param to a value, for the views and operations the case leads to; none is null.
    params: ?Constants = null,
};

pub const Operation = struct {
    name: Name,
    then: Target,
    errors: []const ErrorRoute = &.{},
    mode: Mode = .blocking,
    /// The type of the params it reads from the action's context, a struct.
    params: ?type = null,
    cancellable: bool = false,
    /// The type of what the call is to do, with every value it needs: the
    /// app core's `prepare` makes it from the model once, and every step of
    /// the call reads it. No executor gets it.
    request: ?type = null,
    /// The type of what a call keeps between its steps, a struct whose every
    /// field has a default: a call starts with `.{}`. Only the app core's
    /// `step` writes it, and it lives as long as the call. It crosses no C ABI.
    /// An operation gives this or `keeps_of`, not both.
    keeps: ?type = null,
    /// What a call keeps as a function of the compiled machine, which
    /// `Compiled` calls with itself: for a type that holds one of its types,
    /// such as `?M.OpError`, in a file that names no machine. What it gives
    /// is checked as `keeps` is.
    keeps_of: ?fn (comptime M: type) type = null,
    /// The call names what it acts on: a value of the machine's `subject`.
    subject: bool = false,
    /// A call of it only reads its subject: it neither waits for the turn of
    /// its subject nor holds it, and starts beside the calls that do. Only
    /// an operation with a subject reads one.
    reads: bool = false,
    /// The effects the app core's `step` may ask for in a call of it.
    effects: []const Name = &.{},
    /// The dialogs a call of it may ask the person with: where `step` is
    /// handed how an effect ended, it may answer `ask` with one of them and
    /// its params. The runtime opens it over the call's window, and the call
    /// waits, with no effect handed out, until an action of it answers
    /// (`.answer`) or cancels (`.cancel`). Only a blocking or a detached,
    /// cancellable operation names any.
    asks: []const Name = &.{},
    /// The tasks a call of it starts beside it, where the call is made, by an action, a route,
    /// a `then` or an error route, and not where `prepare` failed it or it failed with `Busy`:
    /// once the message has resolved its target, after its `stops`, as `Action.starts`. A task
    /// of the kind every call of it is made in, or the app's. The operation of a task, and the
    /// one a quit runs first, name none.
    starts: []const Name = &.{},
    /// The tasks whose calls a call of it cancels where it is made, before its `starts`, as
    /// `Action.stops`.
    stops: []const Name = &.{},
};

/// One piece of IO, such as one command: what the app core's `step` asks
/// for, and what an executor runs.
pub const Effect = struct {
    name: Name,
    /// The type of what the step asks for.
    request: ?type = null,
    /// The type of a successful result.
    result: ?type = null,
    /// The type of the data a progress report carries.
    progress: ?type = null,
    /// It ends every call that asks for it: after it, `step` answers `done` or an error, and
    /// the runtime fails a call whose `step` asks for an effect with `Internal`.
    ends_call: bool = false,
    /// The turn it takes, one of the machine's `turns`: a step that asks for
    /// it waits until no effect of the turn asked for before it is in flight,
    /// and holds the turn while it runs. It never waits for a call's subject.
    turn: ?Name = null,
};

pub const ErrorRoute = struct {
    /// An error name, or `.any` for every other error.
    name: Name,
    do: Target,
    /// The error is not shown: the event the route leads to carries none, nor do those after
    /// it, and the error shown before it is cleared. `step` and the hook of the call are handed
    /// it all the same, and a route it leads to reads it.
    quiet: bool = false,
};

pub const Task = struct {
    name: Name,
    /// The operation it runs, as a concurrent request.
    op: Name,
    /// The name of a condition: the task starts only while it holds.
    when: ?Name = null,
    /// What a start of the task does while a call of it runs.
    while_running: WhileRunning = .refused,
    /// The kind of window it runs in, once per window at most; null for a
    /// task of the app, which runs in no window. In a machine that names
    /// no windows, every task is of the kind `main`.
    window: ?Name = null,
};

/// Where messages come from that arrive without being asked for, such as a
/// watched folder or an interval. A source is on once per request while its
/// condition holds, at most once where it has one run: each request is a run
/// of it, which posts the kinds and starts the tasks the source names, and
/// nothing else.
pub const Source = struct {
    name: Name,
    /// The kinds of notification its runs post: names of `notifications`.
    /// No other source posts one of them.
    posts: []const Name = &.{},
    /// The tasks its runs start. No other source starts one of them.
    starts: []const Name = &.{},
    /// The name of a condition: the source is on only while it holds. It
    /// reads the live state and the top view.
    when: ?Name = null,
    /// The type of what a run of it is asked to do: the app core's `sources`
    /// hook gives them, and each is a run. Without it, the source is on once
    /// while its condition holds.
    request: ?type = null,
    /// How many runs it has at once, for a source with a type of request: the
    /// `sources` hook answers `?R` for `.one`, `[]const R` for `.many`.
    runs: Runs = .one,
    /// The kind of window it is on in, per window of that kind while its
    /// condition holds there; null for a source of the app, which is on with
    /// no window open. In a machine that names no windows, every source is
    /// of the kind `main`.
    window: ?Name = null,
};

/// An interval, the request of a source that `uim.host.every` runs: each
/// time it has passed, the run posts the one kind its source posts, or
/// starts the one task it starts. With `at_once`, a run also posts, or
/// starts, as it is turned on.
pub const Every = struct {
    milliseconds: u64,
    at_once: bool = false,

    pub fn seconds(n: u64) Every {
        return .{ .milliseconds = n * 1000 };
    }

    pub fn minutes(n: u64) Every {
        return .{ .milliseconds = n * 60 * 1000 };
    }

    /// The interval, posting also as a run is turned on.
    pub fn atOnce(interval: Every) Every {
        var out = interval;
        out.at_once = true;
        return out;
    }
};

/// A wait, the request of an effect that `uim.host.wait` runs: the effect ends with no result once
/// the time has passed, or with `Cancelled` as soon as it is told to stop, as when a newer call
/// replaces its call. A call that waits so in its first step starts its work once the person
/// paused: a read an edit starts, which the next edit replaces while it waits.
pub const Wait = struct {
    milliseconds: u64,

    pub fn seconds(n: u64) Wait {
        return .{ .milliseconds = n * 1000 };
    }
};

/// A time: milliseconds since the Unix epoch, UTC. A source run by
/// `uim.host.every` whose kind carries one posts the time its host's clock
/// read as it posted; it is the one data such a kind carries besides
/// nothing. It is not monotonic: a wall clock is set, and jumps.
pub const Instant = struct {
    milliseconds: i64,
};

/// A text that is secret, such as a password: a log holds only whether it is
/// empty, the empty text for an empty one and "•" for any other, and the
/// check of each line hashes that. A field of a form of type `?Secret` is a
/// secret field: the header has it as the struct `<prefix>_Secret` with its
/// text, by which a shell draws it as a field that hides what is typed. The
/// store of the forms overwrites its bytes before it frees them. The app core
/// sees what was typed; a replay of a log hands it what the log holds.
pub const Secret = struct {
    text: []const u8,

    /// What a log holds of `secret`: whether it is empty.
    pub fn logged(secret: Secret) Secret {
        return .{ .text = if (secret.text.len == 0) "" else "•" };
    }
};
