//! What each open view offers, and an action of a view under transient views
//! (ui-machine-format.md, section 3.1). `Home` offers Save while there are changes, and Rename
//! where the item the app core gives it is not locked; `Options`, a popover, toggles the changes
//! and has a Toggle of its own beside Home's; `Detail` is a dialog of an item that offers Rename
//! where that item is not locked; `Note` is a dialog with a form, whose submit needs it valid.
//! Each opens `Options` over itself.
//!
//! - Each entry of the event carries what its view offers by its own rules, read with its own
//!   params, error and what the app core gives an action of it, its withheld actions, its form
//!   and what covers it: under a popover it follows a change made in the popover.
//! - An action of a view that only transient views cover is taken: the runtime closes them and
//!   takes it in the same message, under the revision the shell drew. The top view's action wins
//!   where both take one name, and a view under a dialog takes nothing.
//! - A submit under a popover whose form is not valid closes the popover, and the form refuses it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const gpa = std.testing.allocator;

pub const State = struct { dirty: bool = false };
pub const Item = struct { id: u32 };
pub const Selected = struct { id: ?u32 = null };
pub const NoteFields = struct { text: ?[]const u8 = null };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .projections = &.{.{ .name = .locked, .of = .param(.id), .type = bool }},
    .conditions = &.{
        .{ .name = .dirty, .reads = &.{.state(.dirty)} },
        .{ .name = .canRename, .reads = &.{ .param(.id), .projection(.locked) } },
    },
    .holds = struct {
        pub fn dirty(is: bool) bool {
            return is;
        }
        pub fn canRename(id: ?u32, locked: ?bool) bool {
            return id != null and locked != true;
        }
    },
    .notifications = &.{
        .{ .name = .select, .type = Selected },
        .{ .name = .lock, .type = Item },
    },
    .forms = &.{.{ .name = .Note, .type = NoteFields }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .actions = &.{
                .{ .name = .save, .do = .to(.@"Op.Save"), .when = .dirty },
                .{ .name = .options, .do = .to(.Options) },
                .{ .name = .detail, .do = .to(.Detail), .payload = Item },
                .{ .name = .note, .do = .to(.Note) },
                .{ .name = .rename, .do = .stay, .when = .canRename, .given = Selected },
                .{ .name = .toggle, .do = .stay },
            },
        },
        .{
            .name = .Options,
            .kind = .popover,
            .actions = &.{
                .{ .name = .toggle, .do = .to(.@"Op.Toggle") },
                .{ .name = .dismiss, .do = .back },
            },
        },
        .{
            .name = .Detail,
            .kind = .dialog,
            .params = Item,
            .actions = &.{
                .{ .name = .rename, .do = .stay, .when = .canRename },
                .{ .name = .options, .do = .to(.Options) },
                .{ .name = .done, .do = .back },
            },
        },
        .{
            .name = .Note,
            .kind = .dialog,
            .form = .Note,
            .actions = &.{
                .{ .name = .submit, .do = .to(.@"Op.Note"), .valid_form = true },
                .{ .name = .options, .do = .to(.Options) },
                .{ .name = .done, .do = .back },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Toggle", .then = .stay },
        .{ .name = .@"Op.Save", .then = .stay },
        .{ .name = .@"Op.Note", .then = .back },
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const S = uim.sim.Simulation(M);
const One = @import("one_window.zig").OneWindow(M);
const Made = @import("made.zig").Made;
const io = std.testing.io;

const Core = struct {
    forms: uim.FormStore(M),
    dirty: bool = false,
    selected: ?u32 = null,
    locked: ?u32 = null,
    saved: usize = 0,
    noted: usize = 0,
    refused: usize = 0,

    fn init() Core {
        return .{ .forms = .init(gpa) };
    }

    pub fn deinit(c: *Core) void {
        c.forms.deinit();
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .init());
        }
    };

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .dirty = c.dirty };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (kind) {
            .select => c.selected = data.id,
            .lock => c.locked = data.id,
        }
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), _: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Toggle" => c.dirty = !c.dirty,
            .@"Op.Save" => {
                c.dirty = false;
                c.saved += 1;
            },
            .@"Op.Note" => c.noted += 1,
        }
        return .done;
    }

    pub fn given(
        c: *const Core,
        _: Allocator,
        comptime view: ?M.View,
        comptime action: M.Action,
        _: ?M.WindowRef,
        _: M.GivenParamsOf(view),
        _: []const Rt.Running,
    ) M.GivenOf(view, action) {
        return switch (action) {
            .rename => .{ .id = c.selected },
            else => comptime unreachable,
        };
    }

    pub fn project(
        c: *const Core,
        _: Allocator,
        comptime p: M.Projection,
        _: ?M.WindowRef,
        id: M.ArgumentOf(p),
        _: []const Rt.Running,
    ) M.AnswerOf(p) {
        return switch (p) {
            .locked => c.locked == id,
        };
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        c.forms.edit(form, fields);
    }

    pub fn onRefused(c: *Core, comptime _: M.Form, _: M.WindowRef) void {
        c.refused += 1;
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

    pub fn validate(c: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const text = fields.text orelse "";
        return .{ .fields = fields, .errors = .{ .text = if (text.len == 0) "Enter a text" else null } };
    }
};

fn started(core: *Core) !One {
    const rt = One.create(gpa, .of(core));
    try expect(rt.start() == .shown);
    return rt;
}

fn shown(ev: One.Event) !*const One.Shown {
    try expect(ev == .shown);
    return ev.shown;
}

fn has(actions: []const M.Action, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, actions, action) != null;
}

test "the entry of a view under a popover offers what its view offers, and follows a change made in the popover" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();
    var s = try shown(rt.send(.options, {}, null));
    try expectEqual(.transient, s.stack[0].covered);
    try expectEqual(.none, s.stack[1].covered);
    try expect(!has(s.stack[0].actions, .save));
    s = try shown(rt.send(.toggle, {}, null));
    // The popover's Toggle wins where Home has one of the name too: the popover stays.
    try expectEqual(.Options, s.top().view);
    try expect(has(s.stack[0].actions, .save));
    try expect(!has(s.stack[1].actions, .save));
    // A send to the window takes Home's Save; the popover's own are among what it takes.
    try expect(has(s.actions, .save) and has(s.actions, .dismiss) and has(s.actions, .detail));
    try expect(rt.isAvailable(.save));
    try expectEqualSlices(M.Action, s.stack[0].actions, rt.inner.offeredAt(One.R.One.window, 0));
}

test "what the app core gives an action of a view under a popover is asked with that view's params" {
    var core: Core = .init();
    defer core.deinit();
    core.locked = 3;
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.detail, .{ .id = 2 }, null);
    var s = try shown(rt.send(.options, {}, null));
    // Detail renames its own item, the one its params hold.
    try expect(has(s.stack[1].actions, .rename));
    try expectEqual(.transient, s.stack[1].covered);
    // Home, under the dialog, offers Rename by what the app core gives it, with Home's params.
    try expectEqual(.dialog, s.stack[0].covered);
    try expect(!has(s.stack[0].actions, .rename));
    s = try shown(rt.notify(.{ .select = .{ .id = 4 } }));
    try expect(has(s.stack[0].actions, .rename));
    s = try shown(rt.notify(.{ .lock = .{ .id = 4 } }));
    try expect(!has(s.stack[0].actions, .rename));
    _ = rt.send(.dismiss, {}, null);
    _ = rt.send(.done, {}, null);
    _ = rt.notify(.{ .lock = .{ .id = 3 } });
    _ = rt.send(.detail, .{ .id = 3 }, null);
    s = try shown(rt.send(.options, {}, null));
    try expect(!has(s.stack[1].actions, .rename));
}

test "an action of a view under a popover is taken: the popover closes in the same message" {
    var core: Core = .init();
    defer core.deinit();
    core.dirty = true;
    const rt = try started(&core);
    defer rt.destroy();
    const s = try shown(rt.send(.options, {}, null));
    const taken = try shown(rt.send(.save, {}, s.revision));
    try expectEqual(1, taken.stack.len);
    try expectEqual(.Home, taken.top().view);
    try expectEqual(1, core.saved);
    // One the view under it doesn't offer is refused, and the popover stays.
    _ = rt.send(.options, {}, null);
    const refused = rt.send(.save, {}, null);
    try expect(refused == .rejected);
    try expectEqual(.not_available, refused.rejected.reason);
    try expectEqual(2, rt.depth());
}

test "a view under a dialog takes nothing, and its entry still says what it offers" {
    var core: Core = .init();
    defer core.deinit();
    core.dirty = true;
    const rt = try started(&core);
    defer rt.destroy();
    const s = try shown(rt.send(.detail, .{ .id = 1 }, null));
    try expectEqual(.dialog, s.stack[0].covered);
    try expect(has(s.stack[0].actions, .save));
    try expect(!has(s.actions, .save));
    const refused = rt.send(.save, {}, null);
    try expect(refused == .rejected);
    try expectEqual(.no_such_action, refused.rejected.reason);
    try expectEqual(0, core.saved);
}

test "the form is its view's entry's, and a submit under a popover whose form is not valid closes it, refused" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.note, {}, null);
    var s = try shown(rt.send(.options, {}, null));
    try expect(s.stack[1].form != null and !s.stack[1].form.?.valid);
    try expect(s.stack[0].form == null and s.stack[2].form == null);
    // The window's form is its top view's: the popover has none.
    try expect(s.form == null);
    // Not offered while the form is not valid; sent, the popover closes and the form refuses it.
    try expect(!has(s.stack[1].actions, .submit));
    s = try shown(rt.send(.submit, {}, null));
    try expectEqual(.Note, s.top().view);
    try expectEqual(1, core.refused);
    try expectEqual(1, s.form.?.refused);
    // Typed into under the popover, its form is valid, and the submit is taken there.
    _ = rt.send(.options, {}, null);
    s = try shown(rt.edit(.{ .Note = .{ .text = "hello" } }, null));
    try expect(s.stack[1].form.?.valid and has(s.stack[1].actions, .submit));
    s = try shown(rt.send(.submit, {}, null));
    try expectEqual(1, core.noted);
    try expectEqual(.Home, s.top().view);
}

test "an exploration sends the actions of views under transient views, and keeps every invariant" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{
        .{ .action = .{ .view = .Home, .action = .save } },
        .{ .action = .{ .view = .Note, .action = .submit } },
        .{ .action = .{ .view = .Detail, .action = .rename } },
    }) |p| for (found.coverage.reached) |r| {
        if (uim.typed.eql(r.point, p)) break;
    } else {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try found.coverage.writeMissed(&out.writer);
        std.debug.print("{s}", .{out.written()});
        return error.TestExpectedReached;
    };
}
