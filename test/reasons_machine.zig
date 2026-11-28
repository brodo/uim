//! A machine whose conditions name their reasons, for reasons_test.zig: one
//! that reads a value of the state with few values, tried in each view, in a
//! view's own action, in a submit, in a `requires`, in a case of a route, in
//! a task and in a source; one that reads the live state, which is not tried;
//! one that reads a param, in a global action of a view that holds it and one
//! that doesn't; and one without reasons.

const std = @import("std");
const uim = @import("uim");

pub const Door = enum { open, shut, locked };

pub const State = struct {
    door: Door = .open,
    name: []const u8 = "",
    ready: bool = true,
};

pub const EnterWithheld = enum { shut, locked };
pub const SaveWithheld = enum { unnamed, locked };
pub const PathWithheld = enum { none };

pub const conditions = struct {
    pub fn canEnter(door: Door) uim.Holds(EnterWithheld) {
        return switch (door) {
            .open => .yes,
            .shut => .{ .no = .shut },
            .locked => .{ .no = .locked },
        };
    }

    pub fn canSave(state: *const State) uim.Holds(SaveWithheld) {
        if (state.door == .locked) return .{ .no = .locked };
        if (state.name.len == 0) return .{ .no = .unnamed };
        return .yes;
    }

    pub fn hasPath(path: ?[]const u8) uim.Holds(PathWithheld) {
        return if (path != null) .yes else .{ .no = .none };
    }

    pub fn ready(value: bool) bool {
        return value;
    }
};

/// The file a dialog is opened on, if any.
pub const File = struct { path: ?[]const u8 = null };
/// A change of the door.
pub const DoorNote = struct { door: Door };
/// A change of the name.
pub const NameNote = struct { name: []const u8 };
pub const NameFields = struct { name: ?[]const u8 = null };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .canEnter, .reads = &.{.state(.door)}, .why = EnterWithheld },
        .{ .name = .canSave, .reads = &.{.live}, .why = SaveWithheld },
        .{ .name = .hasPath, .reads = &.{.param(.path)}, .why = PathWithheld },
        .{ .name = .ready, .reads = &.{.state(.ready)} },
    },
    .holds = conditions,
    .notifications = &.{
        .{ .name = .door, .type = DoorNote },
        .{ .name = .named, .type = NameNote },
        .{ .name = .seen, .type = void },
    },
    .sources = &.{.{ .name = .Watch, .posts = &.{.seen}, .when = .canEnter }},
    .tasks = &.{.{ .name = .Tick, .op = .@"Op.Tick", .when = .canEnter }},
    .forms = &.{.{ .name = .Name, .type = NameFields }},
    .global = &.{
        .{ .name = .reveal, .do = .stay, .when = .hasPath },
    },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .actions = &.{
                .{ .name = .enter, .do = .to(.Inside), .when = .canEnter },
                .{ .name = .save, .do = .stay, .when = .canSave },
                .{ .name = .plain, .do = .stay, .when = .ready },
                .{ .name = .wait, .do = .to(.@"Op.Wait") },
                .{ .name = .go, .do = .to(.Go) },
                .{ .name = .file, .do = .to(.Picked), .payload = File },
                .{ .name = .edit, .do = .to(.Edit) },
            },
        },
        .{ .name = .Inside, .kind = .main, .actions = &.{.{ .name = .out, .do = .to(.Home) }} },
        .{
            .name = .Picked,
            .kind = .dialog,
            .global = true,
            .params = File,
            .requires = .{ .holds = .canEnter, .otherwise = .back },
            .actions = &.{.{ .name = .close, .do = .back }},
        },
        .{
            .name = .Edit,
            .kind = .dialog,
            .form = .Name,
            .actions = &.{
                .{ .name = .submit, .do = .back, .valid_form = true, .when = .canEnter },
                .{ .name = .close, .do = .back },
            },
        },
    },
    .routes = &.{.{ .name = .Go, .cases = &.{.{ .when = .canEnter, .do = .to(.Inside) }}, .otherwise = .stay }},
    .operations = &.{
        .{ .name = .@"Op.Wait", .then = .stay, .effects = &.{.Wait} },
        .{ .name = .@"Op.Tick", .then = .stay, .mode = .concurrent },
    },
    .effects = &.{.{ .name = .Wait }},
};

pub const M = uim.Compiled(machine);
pub const Rt = uim.Runtime(M);

/// The app core: the door and the name, which notifications change, and the
/// form of the dialog Edit, whose name is valid when it is not empty.
pub const Core = struct {
    door: Door = .open,
    name: []const u8 = "",
    ready: bool = true,
    forms: uim.FormStore(M),
    /// Counts how often `whyNot` was asked, if set.
    asked: ?*usize = null,
    /// Words an unnamed note otherwise, as another build of the app core would.
    terse: bool = false,

    pub fn init(gpa: std.mem.Allocator) Core {
        return .{ .forms = .init(gpa) };
    }

    pub fn deinit(c: *Core) void {
        c.forms.deinit();
    }

    pub fn state(c: *const Core, _: std.mem.Allocator, _: []const Rt.Running) State {
        return .{ .door = c.door, .name = c.name, .ready = c.ready };
    }

    /// The reason in the words of the action, with the door it is about.
    pub fn whyNot(
        c: *const Core,
        a: std.mem.Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        reason: M.ReasonOf(condition),
        action: M.Action,
    ) []const u8 {
        if (c.asked) |n| n.* += 1;
        return switch (condition) {
            .canEnter => switch (reason) {
                .shut => uim.must(a.print("The door is shut: no {t}", .{action})),
                .locked => uim.must(a.print("The door is locked: no {t}", .{action})),
            },
            .canSave => switch (reason) {
                .unnamed => if (c.terse) "Unnamed" else "Name it first",
                .locked => "Locked: nothing is saved",
            },
            .hasPath => switch (reason) {
                .none => "No file to reveal",
            },
            // Asked only for a condition that names its reasons.
            .ready => comptime unreachable,
        };
    }

    pub fn step(
        _: *Core,
        _: std.mem.Allocator,
        comptime op: M.Operation,
        _: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        if (op == .@"Op.Wait" and last == null) return .Wait;
        return .done;
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (kind) {
            .door => c.door = data.door,
            .named => c.name = data.name,
            .seen => {},
        }
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        c.forms.edit(form, fields);
    }

    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view)) |form| c.forms.close(form);
    }

    pub fn validate(c: *const Core, _: std.mem.Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const name: []const u8 = fields.name orelse "";
        return .{ .fields = fields, .errors = .{ .name = if (name.len == 0) "Required" else null } };
    }
};
