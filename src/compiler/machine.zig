//! The compiler's form of a UI machine (ADR 0033): what the loader fills
//! from a machine file and its types file, and the only thing the checker
//! and the generators read. It holds what the tables an app links
//! (`uim.machine`) leave out: the fields and the doc comments of the types,
//! the trees of the conditions, and the constants of an action. `uim-gen`
//! writes the tables, the Zig types, the conditions and the C header from it.
//!
//! Indices (`Index`) point into the slices of the same `Machine`, as in the
//! tables, which have the same order.

const std = @import("std");
const tables = @import("uim").machine;

pub const Index = tables.Index;
pub const Kind = tables.Kind;
pub const Mode = tables.Mode;
pub const Target = tables.Target;
pub const ErrorRoute = tables.ErrorRoute;
pub const Schema = tables.Schema;
/// A comparison's test, as the generated conditions pass it to `uim.condition.compare`.
pub const Test = @import("uim").condition.Test;

pub const Machine = struct {
    format: []const u8,
    start: Target,
    /// Error routes that apply to every operation, after its own.
    errors: []const ErrorRoute,
    /// The type of each error name's data, from the top-level `errorData`.
    error_data: []const ErrorData = &.{},
    /// The type of the data of each kind of `notify`, from the top-level `notifications`.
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
    /// Form ids from the `forms` of the live state's type, in the order of the generated `Form` enum.
    form_names: []const []const u8,
    /// The type of the fields an edit of each form sends, in the order of
    /// `form_names`, from the top-level `forms`. Null for a form it doesn't
    /// list, which takes no fields.
    form_fields: []const ?Schema,
    /// The type of the live state.
    state: Schema,
    /// The structs and unions of the types file, in its order. `Schema.type`
    /// and `Type.named` are indices into it.
    types: []const TypeDef = &.{},
};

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
    /// Its doc comment, as `TypeDef.doc`.
    doc: []const []const u8 = &.{},
};

pub const View = struct {
    name: []const u8,
    kind: Kind,
    global: bool = false,
    form: ?Index = null,
    params: ?Schema = null,
    view_model: ?Schema = null,
    /// The lists `slice` reads in the view model, with the type of their items.
    lists: []const List = &.{},
    requires: ?Requires = null,
    actions: []const Action = &.{},
};

pub const List = tables.List;
pub const Notification = tables.Notification;
pub const ErrorData = tables.ErrorData;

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
    drop: []const []const u8 = &.{},
    /// Its constant `params`, in the order of the machine file.
    constants: []const Constant = &.{},
};

/// A constant an action adds to its context. The value is data, as the
/// machine file has it.
pub const Constant = struct {
    name: []const u8,
    value: std.json.Value,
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

pub const Operation = tables.Operation;

pub const Task = struct {
    name: []const u8,
    operation: Index,
    when: ?Condition = null,
};

pub const Invariant = struct {
    name: []const u8,
    holds: Condition,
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
