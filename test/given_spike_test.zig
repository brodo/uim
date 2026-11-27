//! The spike of what an action is given by the app core, the proposal
//! docs/adr/proposed/an-action-takes-what-the-app-core-gives-it.md: what the design relies on in
//! the compiler, tried on today's library from outside it, with a table of the places that are
//! given something beside the machine, where the format would hold it.
//!
//! - A hook typed per place, `given(comptime view, comptime action)`, whose type the table
//!   names, is found from the ids an action is sent with by a loop over the places alone, not
//!   over every view and action, and compiles for a view of 1101 actions, each given a value,
//!   with the compiler's default limit of branches in the test's own code.
//! - What a place is given fills the machine's `Context` by the names of its fields, each of the
//!   type the context has for it, so a dialog takes a required param from it.
//! - A condition reads a param from what the action is given, and a projection of it, as it
//!   reads one of the top view: its function and the projection's answer are the machine's own.
//! - A condition whose function takes a param as a `?T` is tried at compile time with the param
//!   null and every value of the few-valued variables beside it: where it holds for none, the
//!   param is there wherever it holds, which the checks can count as supplying it.

const std = @import("std");
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

pub const State = struct { syncing: bool = false, title: []const u8 = "" };

/// A note, by its id.
pub const NoteId = struct { id: []const u8 };
/// The note selected, null while none is: what the main view's Delete is given.
pub const Selected = struct { id: ?[]const u8 = null };

pub const DeleteWithheld = enum { noneSelected, pinned, syncing };

/// The menu of a note has Delete, for the note it is on; the menu bar has it too, on the main
/// view, for the note selected, which the app core keeps. One condition says both.
pub const machine: uim.Machine = .{
    .start = .to(.Notes),
    .state = State,
    .projections = &.{.{ .name = .pinned, .of = .param(.id), .type = bool }},
    .conditions = &.{
        .{
            .name = .canDelete,
            .reads = &.{ .param(.id), .projection(.pinned), .state(.syncing) },
            .why = DeleteWithheld,
        },
        .{ .name = .canCopy, .reads = &.{ .param(.id), .state(.syncing) } },
        .{ .name = .titled, .reads = &.{ .param(.id), .state(.title) } },
    },
    .holds = conditions,
    .views = &.{
        .{ .name = .Notes, .kind = .main, .actions = &.{
            .{ .name = .@"note.contextMenu", .do = .to(.NoteMenu), .payload = NoteId },
            .{ .name = .quit, .do = .quit },
        } },
        .{ .name = .NoteMenu, .kind = .menu, .params = NoteId, .actions = &.{
            .{ .name = .@"note.delete", .do = .to(.ConfirmDelete), .when = .canDelete },
            .{ .name = .@"note.copy", .do = .stay, .when = .canCopy },
            .{ .name = .@"note.share", .do = .stay, .when = .titled },
            .{ .name = .dismiss, .do = .back },
        } },
        .{ .name = .ConfirmDelete, .kind = .dialog, .params = NoteId, .actions = &.{
            .{ .name = .confirm, .do = .to(.@"Op.Delete") },
            .{ .name = .cancel, .do = .back },
        } },
    },
    .operations = &.{.{ .name = .@"Op.Delete", .then = .home, .params = NoteId, .effects = &.{.@"Note.Delete"} }},
    .effects = &.{.{ .name = .@"Note.Delete" }},
};

pub const conditions = struct {
    /// A note is named and not pinned, and no sync runs.
    pub fn canDelete(id: ?[]const u8, pinned: ?bool, syncing: bool) uim.Holds(DeleteWithheld) {
        if (id == null) return .{ .no = .noneSelected };
        if (pinned == true) return .{ .no = .pinned };
        if (syncing) return .{ .no = .syncing };
        return .yes;
    }

    /// No sync runs: it holds with no note named too.
    pub fn canCopy(_: ?[]const u8, syncing: bool) bool {
        return !syncing;
    }

    /// A note is named, and a title is set: a string beside it, which is not tried.
    pub fn titled(id: ?[]const u8, title: []const u8) bool {
        return id != null and title.len != 0;
    }
};

pub const M = uim.Compiled(machine);

// ---- the table the format would hold: what each place is given ----

/// A place an action stands, and the type of what the app core gives it there.
fn Place(comptime G: type) type {
    return struct { view: G.View, action: G.Action, type: type };
}

const places = [_]Place(M){.{ .view = .Notes, .action = .@"note.delete", .type = Selected }};

/// The type of what the app core gives `action` in `view` among `table`, `void` for nothing:
/// looked up in a table of every view and action, a declaration of a type made once per
/// machine and table. A search of the places for each place, or a table made anew by a
/// function at each place, is the square of the places, which exceeds the limit of branches
/// at a few hundred.
fn GivenOf(comptime G: type, comptime table: []const Place(G), comptime view: G.View, comptime action: G.Action) type {
    return Gives(G, table).types[@as(usize, @backingInt(view)) * Gives(G, table).actions + @backingInt(action)];
}

/// The type each view and action is given among `table`, by `view * actions + action`.
fn Gives(comptime G: type, comptime table: []const Place(G)) type {
    return struct {
        const actions = @typeInfo(G.Action).@"enum".field_names.len;
        const types = blk: {
            @setEvalBranchQuota(100_000);
            const views = @typeInfo(G.View).@"enum".field_names.len;
            var out: [views * actions]type = @splat(void);
            for (table) |p| out[@as(usize, @backingInt(p.view)) * actions + @backingInt(p.action)] = p.type;
            break :blk out;
        };
    };
}

/// `base` with what the app core gives `action` in `view` over it, by the names of its fields;
/// null for a place that is given nothing. The loop is over the places alone, and the hook is
/// called with the place's view and action at compile time, typed by them.
fn givenContext(
    comptime G: type,
    comptime table: []const Place(G),
    app: anytype,
    view: G.View,
    action: G.Action,
    base: G.Context,
) ?G.Context {
    @setEvalBranchQuota(100_000);
    inline for (table) |p| if (view == p.view and action == p.action) {
        const value: GivenOf(G, table, p.view, p.action) = app.given(p.view, p.action);
        var cx = base;
        inline for (@typeInfo(p.type).@"struct".field_names) |name| {
            // The checks would refuse a name the context doesn't have, or another type for it.
            comptime std.debug.assert(@hasField(G.Context, name));
            @field(cx, name) = @field(value, name);
        }
        return cx;
    };
    return null;
}

/// The app core of the notes: the note selected, which notes are pinned, whether a sync runs.
const Notes = struct {
    selected: ?[]const u8 = null,
    pinned: []const []const u8 = &.{},
    state: State = .{},

    pub fn given(
        app: *const Notes,
        comptime view: M.View,
        comptime action: M.Action,
    ) GivenOf(M, &places, view, action) {
        return switch (action) {
            .@"note.delete" => .{ .id = app.selected },
            else => comptime unreachable,
        };
    }

    pub fn project(app: *const Notes, comptime p: M.Projection, argument: M.ArgumentOf(p)) M.AnswerOf(p) {
        return switch (p) {
            .pinned => for (app.pinned) |id| {
                if (std.mem.eql(u8, id, argument)) break true;
            } else false,
        };
    }
};

/// What the condition `c` says where its params are those of `cx`: each variable read as the
/// library reads it, a param from the context, a projection of it as the app core answers for
/// it, null where the param is, and a value of the state from the state.
fn verdict(comptime c: M.Condition, app: *const Notes, cx: M.Context) ReturnOf(c) {
    const vars = comptime M.conditions.reads(c);
    const f = @field(conditions, @tagName(c));
    var args: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
    inline for (vars, 0..) |v, i| switch (comptime M.conditions.kindOf(v)) {
        .param => args[i] = @field(cx, paramName(v)),
        .projection => {
            const p = comptime M.conditions.projectionRead(v);
            args[i] = if (@field(cx, argumentName(p))) |argument| app.project(p, argument) else null;
        },
        .state => args[i] = M.conditions.valueOf(v, &app.state),
        else => comptime unreachable,
    };
    return @call(.auto, f, args);
}

fn ReturnOf(comptime c: M.Condition) type {
    return @typeInfo(@TypeOf(@field(conditions, @tagName(c)))).@"fn".return_type.?;
}

/// The name of the param a variable `param.<name>` reads.
fn paramName(comptime v: M.Variable) []const u8 {
    return @tagName(v)["param.".len..];
}

/// The name of the param the projection `p` takes, as the machine declares it.
fn argumentName(comptime p: M.Projection) []const u8 {
    return @tagName(machine.projections[@backingInt(p)].of.name.?);
}

test "a place is given a value of the hook typed by it, which fills the context by its names" {
    var notes: Notes = .{ .selected = "n1" };
    const cx = givenContext(M, &places, &notes, .Notes, .@"note.delete", .{}).?;
    try expectEqualStrings("n1", cx.id.?);
    // A place the table names not is given nothing, and its context stays as it was.
    try expectEqual(null, givenContext(M, &places, &notes, .NoteMenu, .@"note.delete", .{}));
    // The dialog takes its required param by its name from the context, as the runtime does.
    const params: NoteId = .{ .id = cx.id orelse return error.TestExpectedParam };
    try expectEqualStrings("n1", params.id);
    // Nothing selected: the context has no id, and the dialog could not be opened from it.
    notes.selected = null;
    try expectEqual(null, givenContext(M, &places, &notes, .Notes, .@"note.delete", .{}).?.id);
}

test "a condition reads a param from what the action is given, and a projection of it" {
    var notes: Notes = .{ .selected = "n1", .pinned = &.{"n2"} };
    const at = struct {
        fn at(app: *const Notes) uim.Holds(DeleteWithheld) {
            return verdict(.canDelete, app, givenContext(M, &places, app, .Notes, .@"note.delete", .{}).?);
        }
    }.at;
    try expectEqual(.yes, at(&notes));
    notes.selected = "n2";
    try expectEqual(uim.Holds(DeleteWithheld){ .no = .pinned }, at(&notes));
    notes.selected = null;
    try expectEqual(uim.Holds(DeleteWithheld){ .no = .noneSelected }, at(&notes));
    notes.selected = "n1";
    notes.state.syncing = true;
    try expectEqual(uim.Holds(DeleteWithheld){ .no = .syncing }, at(&notes));
    // The menu reads its own param through the same function: one condition for both places.
    notes.state.syncing = false;
    try expectEqual(.yes, verdict(.canDelete, &notes, .{ .id = "n1" }));
}

// ---- the trial that proves a param there wherever a condition holds ----

/// Whether the condition `c` holds for no value of what it reads with the param `param` null,
/// tried at compile time over every value of its other variables, each few-valued: a
/// projection of the param is null with it. Null where another variable has many values.
fn presentWhereHolds(comptime c: M.Condition, comptime param: []const u8) ?bool {
    comptime {
        const vars = M.conditions.reads(c);
        const f = @field(conditions, @tagName(c));
        const types = @typeInfo(@TypeOf(f)).@"fn".param_types;
        var counts: [vars.len]usize = undefined;
        var total: usize = 1;
        for (vars, types, &counts) |v, P, *n| {
            n.* = if (tiedTo(v, param)) 1 else valueCount(P.?) orelse return null;
            total *= n.*;
        }
        for (0..total) |combination| {
            var args: std.meta.ArgsTuple(@TypeOf(f)) = undefined;
            var rest = combination;
            for (vars, types, counts, 0..) |v, P, n, i| {
                args[i] = if (tiedTo(v, param)) null else uim.compile.valueAt(P.?, rest % n);
                rest /= n;
            }
            const said = @call(.auto, f, args);
            const holds = if (@TypeOf(said) == bool) said else said == .yes;
            if (holds) return false;
        }
        return true;
    }
}

/// Is `v` the param `param`, or a projection of it, which is null where the param is?
fn tiedTo(comptime v: M.Variable, comptime param: []const u8) bool {
    return switch (M.conditions.kindOf(v)) {
        .param => std.mem.eql(u8, paramName(v), param),
        .projection => std.mem.eql(u8, argumentName(M.conditions.projectionRead(v)), param),
        else => false,
    };
}

/// How many values a few-valued type has, or null for one of many.
fn valueCount(comptime T: type) ?usize {
    return switch (@typeInfo(T)) {
        .bool => 2,
        .@"enum" => |e| if (e.mode == .exhaustive) e.field_names.len else null,
        .optional => |o| if (valueCount(o.child)) |n| n + 1 else null,
        else => null,
    };
}

test "a condition that holds for no value with its param null proves the param there where it holds" {
    // Delete gives noneSelected for a null id, whatever the sync: the id is there where it holds.
    try expectEqual(true, comptime presentWhereHolds(.canDelete, "id"));
    // Copy holds with no note named: it proves nothing of the id.
    try expectEqual(false, comptime presentWhereHolds(.canCopy, "id"));
    // A string beside the param has many values: the condition is not tried.
    try expectEqual(null, comptime presentWhereHolds(.titled, "id"));
}

// ---- a view of 1101 actions, each given a value ----

const many = @import("many_actions_machine.zig");
const Many = many.M;

/// Every action of the main view of the machine of 1100 actions, given a number.
const many_places = blk: {
    @setEvalBranchQuota(100_000);
    const names = @typeInfo(Many.Action).@"enum".field_names;
    var out: [names.len]Place(Many) = undefined;
    for (&out, names) |*p, name| p.* = .{ .view = .Home, .action = @field(Many.Action, name), .type = many.Number };
    break :blk out;
};

const Numbers = struct {
    pub fn given(_: *const Numbers, comptime view: Many.View, comptime action: Many.Action) many.Number {
        _ = view;
        return .{ .n = @backingInt(action) };
    }
};

test "a hook typed per place is found among 1101 places from the ids an action is sent with" {
    const numbers: Numbers = .{};
    // The action as the runtime holds it, by its id, known at run time only.
    var id: u16 = 1097;
    _ = &id;
    const action: Many.Action = @fromBackingInt(id);
    const cx = givenContext(Many, &many_places, &numbers, .Home, action, .{}).?;
    try expectEqual(1097, cx.n.?);
    try expectEqual(null, givenContext(Many, &many_places, &numbers, .Item, action, .{}));
}
