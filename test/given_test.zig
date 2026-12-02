//! An action takes what the app core gives it: the type of what each place is given,
//! a lookup in a table made once per machine; the main view's Delete, which reads the note
//! selected with the condition of the note's menu and gives its reasons; the context of a send,
//! which takes what its availability read and opens a dialog with it; the hook asked once per
//! action while the live state stands; the trial that proves a required param where a condition
//! holds for no value with it null, where it proves it, where it doesn't and where it is not
//! tried, of a field given and of the top view's; the digest; a view of 1101 actions, each given
//! a value; and an exploration of the machine that replays its log.

const std = @import("std");
const uim = @import("uim");
const sim = uim.sim;
const Allocator = std.mem.Allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { syncing: bool = false, title: []const u8 = "" };

/// A note, by its id.
pub const NoteId = struct { id: []const u8 };
/// A note that may be named: what the main view's actions are given, the note selected, null
/// while none is; and the params of a dialog that peeks at one.
pub const Selected = struct { id: ?[]const u8 = null };
pub const Peeked = struct { id: ?[]const u8 = null };
/// The folder a new note is made in: given as a `T`.
pub const Folder = struct { folder: []const u8 };
/// A change from outside: the note selected, the note pinned, a sync.
pub const Select = struct { id: ?[]const u8 };
pub const Pin = struct { id: ?[]const u8 };
pub const Sync = struct { on: bool };

pub const DeleteWithheld = enum { noneSelected, pinned, syncing };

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
        .{ .name = .named, .reads = &.{ .param(.id), .state(.syncing) } },
    },
    .holds = conditions,
    .notifications = &.{
        .{ .name = .select, .type = Select },
        .{ .name = .pin, .type = Pin },
        .{ .name = .sync, .type = Sync },
    },
    .views = &.{
        .{
            .name = .Notes,
            .kind = .main,
            .actions = &.{
                .{ .name = .@"note.contextMenu", .do = .to(.NoteMenu), .payload = NoteId },
                .{ .name = .@"note.peek", .do = .to(.Peek), .payload = Peeked },
                // The menu bar's: what the note's menu has, for the note selected.
                .{ .name = .@"note.delete", .do = .to(.ConfirmDelete), .when = .canDelete, .given = Selected },
                .{ .name = .@"note.copy", .do = .stay, .when = .canCopy, .given = Selected },
                .{ .name = .@"note.share", .do = .stay, .when = .titled, .given = Selected },
                .{ .name = .@"note.rename", .do = .to(.RenameDialog), .when = .named, .given = Selected },
                .{ .name = .@"note.create", .do = .to(.CreateDialog), .given = Folder },
            },
        },
        .{ .name = .NoteMenu, .kind = .menu, .params = NoteId, .actions = &.{
            .{ .name = .@"note.delete", .do = .to(.ConfirmDelete), .when = .canDelete },
            .{ .name = .@"note.copy", .do = .stay, .when = .canCopy },
            .{ .name = .dismiss, .do = .back },
        } },
        // It holds the note as a `?T`, which Delete's condition proves where it holds.
        .{ .name = .Peek, .kind = .dialog, .params = Peeked, .actions = &.{
            .{ .name = .@"note.delete", .do = .to(.ConfirmDelete), .when = .canDelete },
            .{ .name = .close, .do = .back },
        } },
        .{ .name = .ConfirmDelete, .kind = .dialog, .params = NoteId, .actions = &.{
            .{ .name = .confirm, .do = .home },
            .{ .name = .cancel, .do = .back },
        } },
        .{ .name = .RenameDialog, .kind = .dialog, .params = NoteId, .actions = &.{
            .{ .name = .cancel, .do = .back },
        } },
        .{ .name = .CreateDialog, .kind = .dialog, .params = Folder, .actions = &.{
            .{ .name = .cancel, .do = .back },
        } },
    },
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

    /// A note is named, and no sync runs: it takes the note as a `T`, so it is not called
    /// without one.
    pub fn named(_: []const u8, syncing: bool) bool {
        return !syncing;
    }
};

pub const M = uim.Compiled(machine);
pub const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const S = sim.Simulation(M);

/// The app core of the notes: the note selected, the note pinned, whether a sync runs, and the
/// folder new notes go to.
pub const Core = struct {
    selected: ?[]const u8 = null,
    pinned: ?[]const u8 = null,
    syncing: bool = false,
    folder: []const u8 = "Inbox",
    /// How often `given` was asked, counted through a pointer the core doesn't own: the hook
    /// only reads the model.
    asked: *usize,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .syncing = c.syncing, .title = "Notes" };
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
        c.asked.* += 1;
        return switch (action) {
            .@"note.delete", .@"note.copy", .@"note.share", .@"note.rename" => .{ .id = c.selected },
            .@"note.create" => .{ .folder = c.folder },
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
            .pinned => if (c.pinned) |pinned| std.mem.eql(u8, pinned, id) else false,
        };
    }

    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        reason: M.ReasonOf(condition),
        _: M.Action,
    ) []const u8 {
        return switch (condition) {
            .canDelete => switch (reason) {
                .noneSelected => "Select a note",
                .pinned => "The note is pinned",
                .syncing => "A sync runs",
            },
            else => comptime unreachable,
        };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (kind) {
            .select => c.selected = kept(data.id),
            .pin => c.pinned = kept(data.id),
            .sync => c.syncing = data.on,
        }
    }

    /// The note `id` as the model keeps it, past the message whose data named it.
    fn kept(id: ?[]const u8) ?[]const u8 {
        const name = id orelse return null;
        for ([_][]const u8{ "n1", "n2" }) |note| if (std.mem.eql(u8, note, name)) return note;
        unreachable; // the tests and the world name no other
    }
};

fn has(actions: []const M.Action, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, actions, action) != null;
}

const shown = @import("queries.zig").shown;

fn withheldFor(sh: *const One.Shown, action: M.Action) ?Rt.Withheld {
    for (sh.withheld) |w| if (w.action == action) return w;
    return null;
}

// ---- the places and their types ----

test "what a place is given is a type looked up by its view and action, void where it is given nothing" {
    try expectEqual(Selected, M.GivenOf(.Notes, .@"note.delete"));
    try expectEqual(Folder, M.GivenOf(.Notes, .@"note.create"));
    // The menu's Delete holds the note: it is given nothing.
    try expectEqual(void, M.GivenOf(.NoteMenu, .@"note.delete"));
    try expectEqual(void, M.GivenOf(.Notes, .@"note.contextMenu"));
    try expectEqual(void, M.GivenOf(null, .@"note.delete"));
    try expectEqual(void, M.GivenParamsOf(.Notes));
    try expectEqual(NoteId, M.GivenParamsOf(.NoteMenu));
    try expectEqual(void, M.GivenParamsOf(null));
    try expectEqual(5, M.given_places.len);
    try expect(M.has_given);
}

test "the main view's Delete can hold where the note is given, and gives each of its reasons there" {
    // Delete is the third action Notes takes; Notes holds no id, the note selected gives it.
    try expect(M.conditions.canHold(.Notes, .{ .view = .Notes }, 2));
    try expectEqual(3, comptime M.conditions.reasonsIn(.Notes, .{ .view = .Notes }, 2).len);
}

// ---- the runtime ----

test "the main view's Delete reads the note selected with the menu's condition, and says why it is dimmed" {
    var asked: usize = 0;
    var core: Core = .{ .asked = &asked };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    var sh = try shown(rt.start());
    var held = withheldFor(sh, .@"note.delete").?;
    try expectEqual(M.reasonOf(.canDelete, .noneSelected), held.reason);
    try expectEqualStrings("Select a note", held.why);
    // Copy holds with no note selected; Rename takes the note as a `T`, and is absent without one.
    try expect(has(sh.actions, .@"note.copy") and !has(sh.actions, .@"note.rename"));
    try expect(withheldFor(sh, .@"note.rename") == null);
    try expectEqual(uim.runtime.RejectedReason.not_available, rt.send(.@"note.delete", {}, null).rejected.reason);

    sh = try shown(rt.notify(.{ .select = .{ .id = "n1" } }));
    try expect(has(sh.actions, .@"note.delete") and has(sh.actions, .@"note.rename"));
    try expect(withheldFor(sh, .@"note.delete") == null);
    // The projection reads the note given.
    sh = try shown(rt.notify(.{ .pin = .{ .id = "n1" } }));
    held = withheldFor(sh, .@"note.delete").?;
    try expectEqualStrings("The note is pinned", held.why);
    sh = try shown(rt.notify(.{ .pin = .{ .id = null } }));
    sh = try shown(rt.notify(.{ .sync = .{ .on = true } }));
    try expectEqualStrings("A sync runs", withheldFor(sh, .@"note.delete").?.why);
    sh = try shown(rt.notify(.{ .sync = .{ .on = false } }));

    // The menu's Delete reads its own param through the same condition.
    sh = try shown(rt.send(.@"note.contextMenu", .{ .id = "n2" }, null));
    try expect(has(sh.actions, .@"note.delete"));
    _ = try shown(rt.notify(.{ .pin = .{ .id = "n2" } }));
    sh = try shown(rt.refresh());
    try expectEqualStrings("The note is pinned", withheldFor(sh, .@"note.delete").?.why);
}

test "a send takes what its condition read: Delete opens its dialog on the note selected" {
    var asked: usize = 0;
    var core: Core = .{ .asked = &asked, .selected = "n1" };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shown(rt.start());
    var sh = try shown(rt.send(.@"note.delete", {}, null));
    try expectEqual(M.View.ConfirmDelete, sh.top().view);
    try expectEqualStrings("n1", rt.top().?.params.ConfirmDelete.id);
    _ = try shown(rt.send(.cancel, {}, null));
    // A field given as a `T` fills the dialog's required param.
    core.folder = "Work";
    sh = try shown(rt.send(.@"note.create", {}, null));
    try expectEqual(M.View.CreateDialog, sh.top().view);
    try expectEqualStrings("Work", rt.top().?.params.CreateDialog.folder);
    _ = try shown(rt.send(.cancel, {}, null));
    // The note's own menu sends its own note.
    _ = try shown(rt.send(.@"note.contextMenu", .{ .id = "n2" }, null));
    _ = try shown(rt.send(.@"note.delete", {}, null));
    try expectEqualStrings("n2", rt.top().?.params.ConfirmDelete.id);
}

test "the app core is asked once per action while the live state stands, and again after a change" {
    var asked: usize = 0;
    var core: Core = .{ .asked = &asked, .selected = "n1" };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    // Delete, Copy, Share and Rename read the note as the event is built; Create has no `when`.
    _ = try shown(rt.start());
    try expectEqual(4, asked);
    // A query sees what is kept.
    try expectEqualStrings("n1", rt.givenOf(.Notes, .@"note.delete").id.?);
    try expectEqual(4, asked);
    // A message that changes the model asks again.
    _ = try shown(rt.notify(.{ .select = .{ .id = "n2" } }));
    try expectEqual(8, asked);
    try expectEqualStrings("n2", rt.givenOf(.Notes, .@"note.delete").id.?);
    try expectEqual(8, asked);
    // A send of Create, whose `when` reads nothing, asks for it once, as its context takes it;
    // the dialog it opens changes the model, and the event asks again for the four of Notes,
    // whose entry says what it offers under the dialog, with its params.
    asked = 0;
    _ = try shown(rt.send(.@"note.create", {}, null));
    try expectEqual(5, asked);
}

// ---- the trial that proves a param there ----

fn notesAction(comptime name: []const u8) uim.def.Action {
    for (machine.views[0].actions) |a| if (std.mem.eql(u8, @tagName(a.name), name)) return a;
    unreachable;
}

fn provenBy(comptime view: M.View, comptime action: uim.def.Action) []const []const u8 {
    return comptime M.conditions.proven(view, .own, action);
}

test "a condition that holds for no value with the param null proves it there; one that holds with none doesn't" {
    // Delete gives noneSelected for a null note, whatever the sync and the pin.
    const delete = comptime provenBy(.Notes, notesAction("note.delete"));
    try expectEqual(1, delete.len);
    try expectEqualStrings("id", delete[0]);
    // Copy holds with no note selected: it proves nothing.
    try expectEqual(0, comptime provenBy(.Notes, notesAction("note.copy")).len);
    // Share reads a string beside it, which has too many values to try: it is not tried.
    try expectEqual(0, comptime provenBy(.Notes, notesAction("note.share")).len);
    // Rename takes the note as a `T`: it is never called without one.
    try expectEqual(1, comptime provenBy(.Notes, notesAction("note.rename")).len);
    // A param the top view holds as a `?T` is proven as one that is given.
    const peek = comptime provenBy(.Peek, machine.views[2].actions[0]);
    try expectEqual(1, peek.len);
    try expectEqualStrings("id", peek[0]);
    // Create has no `when`, and is given its folder as a `T`, which needs no proof.
    try expectEqual(0, comptime provenBy(.Notes, notesAction("note.create")).len);
}

// ---- the digest ----

/// A machine whose main view's action is given `G`, or nothing.
fn little(comptime G: ?type) u64 {
    const Id = struct { id: ?[]const u8 = null };
    return uim.Compiled(.{
        .start = .to(.Home),
        .state = struct {},
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Item), .given = G }} },
            .{ .name = .Item, .kind = .dialog, .params = Id, .actions = &.{.{ .name = .close, .do = .back }} },
        },
    }).digest;
}

test "a machine's digest takes in what its places are given" {
    const Required = struct { id: []const u8 };
    const Optional = struct { id: ?[]const u8 };
    const digests = comptime [_]u64{ little(null), little(Required), little(Optional) };
    for (digests, 0..) |a, i| for (digests[i + 1 ..]) |b| try expect(a != b);
    try expectEqual(digests[1], comptime little(Required));
}

// ---- a view of 1101 actions, each given a value ----

const many = @import("many_actions_machine.zig");

/// The machine of 1100 actions in one view, whose actions that stay are each given a number.
const many_given: uim.Machine = blk: {
    @setEvalBranchQuota(100_000);
    var home = many.machine.views[0];
    var actions = home.actions[0..home.actions.len].*;
    for (&actions) |*a| if (a.do.where == .stay) {
        a.given = many.Number;
    };
    const done = actions;
    home.actions = &done;
    var out = many.machine;
    out.views = &[_]uim.def.View{ home, many.machine.views[1] };
    break :blk out;
};

const Many = uim.Compiled(many_given);
const ManyRt = uim.Runtime(Many);

const Numbers = struct {
    pub fn state(_: *const Numbers, _: Allocator, _: []const ManyRt.Running) many.State {
        return .{};
    }

    pub fn given(
        _: *const Numbers,
        _: Allocator,
        comptime view: ?Many.View,
        comptime action: Many.Action,
        _: ?Many.WindowRef,
        _: Many.GivenParamsOf(view),
        _: []const ManyRt.Running,
    ) Many.GivenOf(view, action) {
        return .{ .n = @backingInt(action) };
    }
};

test "a hook typed per place is found among 1098 places from the ids an action is sent with" {
    try expectEqual(1098, Many.given_places.len);
    var numbers: Numbers = .{};
    const rt = ManyRt.create(gpa, .of(&numbers));
    defer rt.destroy();
    const main = uim.runtime.main_window;
    const sh = rt.start().shown.windows[0];
    _ = rt.send(main, .a1097, {}, sh.revision);
    try expectEqual(@backingInt(Many.Action.a1097), rt.givenOf(main, .Home, .a1097).n);
}

// ---- the simulator ----

/// A world that selects, pins and syncs.
const World = struct {
    gpa: Allocator,
    asked: usize = 0,
    core: Core,
    runtime: *Rt,
    world: S.World,

    const notes = [_]?[]const u8{ null, "n1", "n2" };

    pub fn disturb(w: *World, _: Allocator, random: std.Random) !S.Disturbed {
        _ = w;
        const note = notes[random.uintLessThan(usize, notes.len)];
        return switch (random.uintLessThan(u8, 5)) {
            0 => .{ .notified = .{ .select = .{ .id = note } } },
            1 => .{ .notified = .{ .pin = .{ .id = note } } },
            2 => .{ .notified = .{ .sync = .{ .on = random.boolean() } } },
            // The world changes in nothing the core reads.
            3 => .changed,
            else => .unchanged,
        };
    }

    pub fn candidates(
        _: *World,
        _: Allocator,
        place: S.Place,
        field: []const u8,
        _: ?*const Rt.OpenWindow,
    ) !?sim.Candidates {
        if (place == .payload and std.mem.eql(u8, field, "id")) return .{ .bytes = &.{ "n1", "n2" } };
        return null;
    }

    pub fn destroy(w: *World) void {
        w.runtime.destroy();
        w.gpa.destroy(w);
    }

    const Make = struct {
        log: ?*Log = null,

        /// The menu holds its note as a `T`, which the trial doesn't try, so it counts each of
        /// Delete's reasons there; it never gives the one for no note.
        pub const never = [_]S.Point{
            .{ .reason = .{ .view = .NoteMenu, .reason = M.reasonOf(.canDelete, .noneSelected) } },
        };

        pub fn make(mk: *const Make, a: Allocator) !*World {
            const w = try a.create(World);
            w.* = .{ .gpa = a, .core = .{ .asked = &w.asked }, .runtime = undefined, .world = .of(w) };
            w.runtime = Rt.create(a, .of(&w.core));
            if (mk.log) |log| w.runtime.recorder = log.recorder();
            return w;
        }
    };
};

const Log = uim.MessageLog(M);

test "an exploration reaches every point of a machine whose actions are given the note selected" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: World.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{3}, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for (found.coverage.missed) |p| std.debug.print("not reached: {f}\n", .{p});
    try expectEqual(0, found.coverage.missed.len);
}

test "a simulated session's log replays on a fresh core, which is asked again for what is given" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    for (0..4) |seed| {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        var log: Log = .init(&out.writer, {}, null);
        const recording: World.Make = .{ .log = &log };
        try expect(try S.simulateScheduled(gpa, &recording, seed, 200) == null);

        const mk: World.Make = .{};
        const copy = try mk.make(gpa);
        defer copy.destroy();
        var read = try Log.Reader.init(gpa, out.written());
        defer read.deinit();
        var replay = try read.replaying(copy.runtime);
        var lines: usize = 0;
        while (try replay.next()) |r| : (lines += 1) if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        };
        try expect(lines > 1);
    }
}
