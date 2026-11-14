//! The tables a UI machine is compiled into. `uim-gen` turns a machine file
//! (uim/docs/ui-machine-format.md) into a Zig source file that declares one
//! `Machine` value built from these types, plus enums that name its views,
//! routes, operations, actions, forms, tasks and invariants.
//!
//! Indices (`u16`) point into the slices of the same `Machine`; the generated
//! enums have the same order, so `@backingInt(View.X)` is the index of view X.
//!
//! The values a machine describes have types from the Ziggy schema file beside
//! the machine file (`Machine.types`). Each `Schema` names one of them and
//! carries the JSON Schema made from it, which the runtime checks values with.

const cstruct = @import("cstruct.zig");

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
    invariants: []const Invariant,
    /// Actions offered by every view with `global = true`.
    global: []const Action,
    /// Every action name used anywhere, in the order of the generated `Action` enum.
    action_names: []const []const u8,
    /// Form ids from `state.properties.forms.properties`, in the order of the generated `Form` enum.
    form_names: []const []const u8,
    /// The schema of the fields an edit of each form sends, in the order of
    /// `form_names`, from the top-level `forms`. Null for a form it doesn't
    /// list, which takes no fields.
    form_fields: []const ?Schema,
    /// The type of the live state.
    state: Schema,
    /// The JSON Schema of every type, by name, as one JSON object: the
    /// machine's `$defs`. Every schema is a `$ref` into them, such as
    /// `#/$defs/Path`.
    defs: []const u8,
    /// The structs and unions of the types file, in its order. `Schema.type`
    /// and `Type.named` are indices into it.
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

/// A type expression of the types file.
pub const Type = union(enum) {
    bytes,
    int,
    float,
    bool,
    /// A struct or union, by its index in `Machine.types`.
    named: Index,
    /// `?T`: may be null or left out.
    optional: *const Type,
    /// `[]T`
    array: *const Type,
    /// `{:}T`: a map from strings to values of the type.
    dict: *const Type,
};

/// A struct or union of the types file.
pub const TypeDef = struct {
    name: []const u8,
    /// Its doc comment, line by line, without the slashes.
    doc: []const []const u8 = &.{},
    body: union(enum) {
        @"struct": []const Field,
        /// A union whose cases carry no data, by case name.
        @"enum": []const []const u8,
    },
};

pub const Field = struct {
    name: []const u8,
    type: Type,
    /// Its doc comment, line by line, without the slashes.
    doc: []const []const u8 = &.{},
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

pub const Requires = struct {
    holds: Condition,
    otherwise: Target,
};

pub const Action = struct {
    /// Index into `Machine.action_names`.
    action: Index,
    do: Target,
    then: ?Target = null,
    when: ?Condition = null,
    valid_form: bool = false,
    payload: ?Schema = null,
    /// Constant params added to the action's context, as a JSON object.
    params: ?[]const u8 = null,
    drop: []const []const u8 = &.{},
};

pub const Route = struct {
    name: []const u8,
    cases: []const Case,
    otherwise: Target,
};

pub const Case = struct {
    when: Condition,
    do: Target,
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
};

pub const Task = struct {
    name: []const u8,
    operation: Index,
    when: ?Condition = null,
};

pub const Invariant = struct {
    name: []const u8,
    holds: Condition,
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

/// A type the machine names, with its JSON Schema, kept as JSON text for the
/// runtime's validator, and what the runtime needs most often taken out of it.
pub const Schema = struct {
    /// The struct or union, by its index in `Machine.types`.
    type: Index,
    /// `{"$ref": "#/$defs/<name>"}`.
    json: []const u8,
    /// Property names of an object schema (after resolving a top-level `$ref`).
    properties: []const []const u8 = &.{},
    required: []const []const u8 = &.{},
    /// The C struct its values cross the C ABI as. Null if they cross as JSON
    /// text: the type is outside what `uim-gen` makes structs of, or the
    /// machine was loaded rather than generated.
    layout: ?*const cstruct.Struct = null,
};

pub const Condition = union(enum) {
    compare: Comparison,
    all: []const Condition,
    any: []const Condition,
    not: *const Condition,
};

pub const Comparison = struct {
    /// The variable's path without the leading `$`: `$.repo.hasChanges` is `{"repo", "hasChanges"}`.
    path: []const []const u8,
    test_: Test,
};

pub const Test = union(enum) {
    string_equals: []const u8,
    string_matches: []const u8,
    numeric_equals: f64,
    numeric_less_than: f64,
    numeric_less_than_equals: f64,
    numeric_greater_than: f64,
    numeric_greater_than_equals: f64,
    boolean_equals: bool,
    is_present: bool,
    is_null: bool,
    is_string: bool,
    is_numeric: bool,
    is_boolean: bool,
};
