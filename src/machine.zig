//! The tables a UI machine is compiled into: what the runtime, the C ABI and
//! the simulator index. `Compiled` (compile.zig) builds them at compile time
//! from a machine as its author writes it (def.zig), with the enums that name
//! its views, routes, operations, actions, forms and tasks.
//!
//! The tables hold names, kinds, targets, modes and error routes. The types
//! of the values and the conditions are in the compiled machine, not here.
//!
//! Indices (`u16`) point into the slices of the same `Tables`; the enums have
//! the same order, so `@backingInt(View.X)` is the index of view X.

pub const Index = u16;

pub const Tables = struct {
    start: Target,
    /// Error routes that apply to every operation, after its own.
    errors: []const ErrorRoute,
    /// The error names that carry data. An error's id on the C ABI is its
    /// index here plus one; 0 is an error without declared data.
    error_names: []const []const u8,
    /// The kinds of `notify`. A kind it doesn't name is refused.
    notification_names: []const []const u8,
    views: []const View,
    routes: []const Route,
    operations: []const Operation,
    tasks: []const Task,
    /// Actions offered by every view with `global = true`.
    global: []const Action,
    /// Every action name used anywhere, in the order of the `Action` enum.
    action_names: []const []const u8,
    /// Form ids, in the order of the `Form` enum.
    form_names: []const []const u8,
    /// The names of the cases of `Payload`: `none`, then the payload types.
    payload_names: []const []const u8,
    /// The names of the lists, in the order of the `List` enum.
    list_names: []const []const u8,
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
    form: ?Index = null,
    /// The lists `slice` reads in the view model: indices into `list_names`.
    lists: []const Index = &.{},
    /// Where the machine goes when the view's `requires` doesn't hold.
    requires: ?Target = null,
    actions: []const Action = &.{},
};

pub const Action = struct {
    /// Index into `Tables.action_names`.
    action: Index,
    do: Target,
    then: ?Target = null,
    valid_form: bool = false,
    /// The case of `Payload` it takes: an index into `payload_names`, 0 for none.
    payload: Index = 0,
    /// The params of the view that the action's constants clear: those whose
    /// constant is null.
    clears: []const []const u8 = &.{},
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
};

pub const Task = struct {
    name: []const u8,
    operation: Index,
};

pub const ErrorRoute = struct {
    /// An error name, or null for every other error (`.any`).
    error_name: ?[]const u8,
    target: Target,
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
