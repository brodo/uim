//! The tables a UI machine is compiled into. `uim-gen` turns a machine file
//! (uim/docs/ui-machine-format.md) into a Zig source file that declares one
//! `Machine` value built from these types, plus enums that name its views,
//! routes, operations, actions, forms and tasks.
//!
//! The tables hold what the runtime, the C ABI and the simulator index:
//! names, kinds, targets, modes, error routes, and for each value the index
//! of its type. The conditions are functions of the generated file, and the
//! types are its Zig types; the compiler has a form of its own for the rest
//! (compiler/machine.zig, ADR 0033).
//!
//! Indices (`u16`) point into the slices of the same `Machine`; the generated
//! enums have the same order, so `@backingInt(View.X)` is the index of view X.

pub const Index = u16;

pub const Machine = struct {
    format: []const u8,
    start: Target,
    /// Error routes that apply to every operation, after its own.
    errors: []const ErrorRoute,
    /// The schema of each error name's data, from the top-level `errorData`.
    /// An error's id on the C ABI is its index here plus one; 0 is an error
    /// without declared data.
    error_data: []const ErrorData = &.{},
    /// The schema of the data of each kind of `notify`, from the top-level
    /// `notifications`. A kind it doesn't name is refused.
    notifications: []const Notification = &.{},
    views: []const View,
    routes: []const Route,
    operations: []const Operation,
    tasks: []const Task,
    /// Actions offered by every view with `global = true`.
    global: []const Action,
    /// Every action name used anywhere, in the order of the generated `Action` enum.
    action_names: []const []const u8,
    /// Form ids from the `forms` of the live state's type, in the order of the generated `Form` enum.
    form_names: []const []const u8,
    /// The schema of the fields an edit of each form sends, in the order of
    /// `form_names`, from the top-level `forms`. Null for a form it doesn't
    /// list, which takes no fields.
    form_fields: []const ?Schema,
    /// The type of the live state.
    state: Schema,
    /// The structs and unions of the types file, in its order, by name: the
    /// generated file has each as a Zig type in `types`. `Schema.type` is an
    /// index into it.
    types: []const TypeDef = &.{},
};

/// An entry of a `{:}T` in the Zig types `uim-gen` writes: a map is a slice of them.
pub fn Entry(comptime V: type) type {
    return struct {
        key: []const u8,
        value: V,
        /// Tells a map's entries from the items of a list of structs.
        pub const map_entry = true;
    };
}

/// A struct or union of the types file.
pub const TypeDef = struct {
    name: []const u8,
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
    params: ?Schema = null,
    /// The schema of the view model. Without it the view model is `{}`.
    view_model: ?Schema = null,
    /// The lists `slice` reads in the view model, with the schema of their items.
    lists: []const List = &.{},
    requires: ?Requires = null,
    actions: []const Action = &.{},
};

pub const List = struct {
    name: []const u8,
    item: Schema,
};

pub const Notification = struct {
    kind: []const u8,
    schema: Schema,
};

/// Where the machine goes when the view's `requires` doesn't hold. The
/// condition is `conditions.requires` of the generated file.
pub const Requires = struct {
    otherwise: Target,
};

pub const Action = struct {
    /// Index into `Machine.action_names`.
    action: Index,
    do: Target,
    then: ?Target = null,
    valid_form: bool = false,
    payload: ?Schema = null,
    /// The params of the view that the action's constants clear: those whose
    /// constant is null.
    clears: []const []const u8 = &.{},
};

pub const Route = struct {
    name: []const u8,
    /// The target of each case. Whether a case applies is
    /// `conditions.routeCase` of the generated file.
    cases: []const Target,
    otherwise: Target,
};

pub const Mode = enum { blocking, detached, concurrent };

pub const Operation = struct {
    name: []const u8,
    then: Target,
    errors: []const ErrorRoute = &.{},
    mode: Mode = .blocking,
    params: ?Schema = null,
    cancellable: bool = false,
    request: ?Schema = null,
    result: ?Schema = null,
    /// The schema of the subject of its request. Without it the subject is null.
    subject: ?Schema = null,
    /// The type of the data its request reports progress with. Without it a
    /// progress report carries none.
    progress: ?Schema = null,
};

pub const Task = struct {
    name: []const u8,
    operation: Index,
};

pub const ErrorData = struct {
    name: []const u8,
    schema: Schema,
};

pub const ErrorRoute = struct {
    /// An error name, or null for `"*"`.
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

/// A type the machine names: the struct or union, by its index in `Machine.types`.
pub const Schema = struct {
    type: Index,
};
