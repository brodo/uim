//! A machine says how values of its state go together (`relations`): the trial of an action's
//! condition in a view tries only the values the view's `requires` and the relations leave, a
//! reason they rule out is no point and is named so, and the simulator holds each relation of
//! every view it shows.
//!
//! The machine: a reader is a member, a guest or signed out, and a sync may run; a draft is only
//! ever a member's. Sync is withheld from a guest, from one signed out and while a sync runs.
//! DraftView requires a draft. Without a relation, each reason of sync is a point in DraftView,
//! and a project names the two that no session reaches by hand; with the relation "a draft is a
//! member's", they are no points, and a core that keeps a draft as the reader signs out fails a
//! session at the state that breaks the relation. The same machine with the reader in a window's
//! state leaves out the same points, and its relation is read from the window. A condition that
//! reads more combinations than the trial counts is tried where the facts leave fewer, and the
//! relation rules out its reasons too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const Made = @import("made.zig").Made;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const Account = enum { member, guest, signedOut };
pub const Reader = struct { account: Account = .member, syncing: bool = false, hasDraft: bool = false };
pub const State = struct { reader: Reader = .{} };
pub const SyncWithheld = enum { guest, signedOut, syncing };
/// What a switch of the account leaves.
pub const Signed = struct { account: Account, syncing: bool };

pub const conditions = struct {
    pub fn canSync(account: Account, syncing: bool) uim.Holds(SyncWithheld) {
        if (syncing) return .{ .no = .syncing };
        return switch (account) {
            .member => .yes,
            .guest => .{ .no = .guest },
            .signedOut => .{ .no = .signedOut },
        };
    }

    pub fn hasDraft(draft: bool) bool {
        return draft;
    }

    /// A draft is a member's.
    pub fn draftOfMember(draft: bool, account: Account) bool {
        return !draft or account == .member;
    }
};

/// Where the reader is: in the live state, or in the state of each window of the kind `Reading`.
const Where = enum { state, window };

/// What a condition reads at `path` of the reader where it is.
fn at(comptime where: Where, comptime path: @EnumLiteral()) uim.def.Read {
    return switch (where) {
        .state => .state(path),
        .window => .window(path),
    };
}

fn machineWith(comptime where: Where, comptime relations: []const uim.def.Relation) uim.Machine {
    return .{
        .start = if (where == .window) .open(.Reading) else .to(.Home),
        .state = if (where == .window) struct {} else State,
        .windows = if (where == .window) &.{.{ .name = .Reading, .state = State, .start = .to(.Home) }} else &.{},
        .other_errors = &.{.Failed},
        .errors = &.{.{ .name = .any, .do = .to(.Err) }},
        .global = &.{
            .{ .name = .sync, .do = .to(.@"Op.Sync"), .when = .canSync },
            .{ .name = .switchAccount, .do = .to(.@"Op.Switch") },
            .{ .name = .draft, .do = .to(.@"Op.Draft") },
            .{ .name = .quit, .do = .quit },
        },
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .global = true,
                .actions = &.{.{ .name = .showDraft, .do = .to(.DraftView), .when = .hasDraft }},
            },
            .{
                .name = .DraftView,
                .kind = .main,
                .global = true,
                .requires = .{ .holds = .hasDraft, .otherwise = .to(.Home) },
                .actions = &.{.{ .name = .home, .do = .to(.Home) }},
            },
            .{ .name = .Err, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
        },
        .conditions = &.{
            .{
                .name = .canSync,
                .reads = &.{ at(where, .@"reader.account"), at(where, .@"reader.syncing") },
                .why = SyncWithheld,
            },
            .{ .name = .hasDraft, .reads = &.{at(where, .@"reader.hasDraft")} },
            .{ .name = .draftOfMember, .reads = &.{ at(where, .@"reader.hasDraft"), at(where, .@"reader.account") } },
        },
        .holds = conditions,
        .relations = relations,
        .operations = &.{
            .{ .name = .@"Op.Sync", .then = .stay, .effects = &.{.Sync} },
            .{ .name = .@"Op.Switch", .then = .stay, .effects = &.{.Switch} },
            .{ .name = .@"Op.Draft", .then = .stay, .effects = &.{.Draft} },
        },
        .effects = &.{
            .{ .name = .Sync, .ends_call = true },
            .{ .name = .Switch, .result = Signed, .ends_call = true },
            .{ .name = .Draft, .ends_call = true },
        },
    };
}

const of_member = [_]uim.def.Relation{.{ .always = .draftOfMember }};

/// No relation.
const Plain = uim.Compiled(machineWith(.state, &.{}));
/// A draft is a member's.
const Related = uim.Compiled(machineWith(.state, &of_member));
/// A draft is a member's, of the reader of a window.
const Windowed = uim.Compiled(machineWith(.window, &of_member));

/// A menu of a note whose row shows it edited, which requires it so: a relation between the app
/// core's answer for the menu's note and the state.
pub const Entry = struct { note: []const u8 };
pub const SaveWithheld = enum { noChanges, notMember };

pub const menu_conditions = struct {
    pub fn canSave(changes: bool, account: Account) uim.Holds(SaveWithheld) {
        if (!changes) return .{ .no = .noChanges };
        if (account != .member) return .{ .no = .notMember };
        return .yes;
    }

    pub fn noteEdited(edited: bool) bool {
        return edited;
    }

    /// A note that is edited is a change of the reader's.
    pub fn editedNoteIsChange(edited: ?bool, changes: bool) bool {
        return edited != true or changes;
    }
};

const Menus = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct { reader: struct { account: Account = .member, hasChanges: bool = false } = .{} },
    .projections = &.{.{ .name = .noteIsEdited, .of = .param(.note), .type = bool }},
    .global = &.{.{ .name = .saveAll, .do = .stay, .when = .canSave }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .actions = &.{.{ .name = .noteMenu, .do = .to(.NoteMenu), .payload = Entry }},
        },
        .{
            .name = .NoteMenu,
            .kind = .menu,
            .global = true,
            .params = Entry,
            .requires = .{ .holds = .noteEdited, .otherwise = .back },
            .actions = &.{.{ .name = .close, .do = .back }},
        },
    },
    .conditions = &.{
        .{
            .name = .canSave,
            .reads = &.{ .state(.@"reader.hasChanges"), .state(.@"reader.account") },
            .why = SaveWithheld,
        },
        .{ .name = .noteEdited, .reads = &.{.projection(.noteIsEdited)} },
        .{
            .name = .editedNoteIsChange,
            .reads = &.{ .projection(.noteIsEdited), .state(.@"reader.hasChanges") },
        },
    },
    .holds = menu_conditions,
    .relations = &.{.{ .always = .editedNoteIsChange }},
});

/// A machine whose condition reads more values than the trial counts: three shelves of eight
/// places each and the account, 1536 combinations. Publish is withheld from a guest, from one
/// signed out, and where every shelf is at its first place. PublishView requires a draft, and
/// with the relation "a draft is a member's" the facts leave 512 combinations there.
pub const Place = enum { first, second, third, fourth, fifth, sixth, seventh, eighth };
pub const PublishWithheld = enum { guest, signedOut, emptyShelves };

pub const wide_conditions = struct {
    pub fn canPublish(account: Account, top: Place, middle: Place, bottom: Place) uim.Holds(PublishWithheld) {
        switch (account) {
            .member => {},
            .guest => return .{ .no = .guest },
            .signedOut => return .{ .no = .signedOut },
        }
        if (top == .first and middle == .first and bottom == .first) return .{ .no = .emptyShelves };
        return .yes;
    }

    pub const hasDraft = conditions.hasDraft;
    pub const draftOfMember = conditions.draftOfMember;
};

fn wideMachine(comptime relations: []const uim.def.Relation) uim.Machine {
    return .{
        .start = .to(.Home),
        .state = struct {
            reader: struct { account: Account = .member, hasDraft: bool = false } = .{},
            shelves: struct { top: Place = .first, middle: Place = .first, bottom: Place = .first } = .{},
        },
        .global = &.{.{ .name = .publish, .do = .stay, .when = .canPublish }},
        .views = &.{
            .{
                .name = .Home,
                .kind = .main,
                .global = true,
                .actions = &.{.{ .name = .showDraft, .do = .to(.PublishView), .when = .hasDraft }},
            },
            .{
                .name = .PublishView,
                .kind = .main,
                .global = true,
                .requires = .{ .holds = .hasDraft, .otherwise = .to(.Home) },
                .actions = &.{.{ .name = .home, .do = .to(.Home) }},
            },
        },
        .conditions = &.{
            .{
                .name = .canPublish,
                .reads = &.{
                    .state(.@"reader.account"),
                    .state(.@"shelves.top"),
                    .state(.@"shelves.middle"),
                    .state(.@"shelves.bottom"),
                },
                .why = PublishWithheld,
            },
            .{ .name = .hasDraft, .reads = &.{.state(.@"reader.hasDraft")} },
            .{ .name = .draftOfMember, .reads = &.{ .state(.@"reader.hasDraft"), .state(.@"reader.account") } },
        },
        .holds = wide_conditions,
        .relations = relations,
    };
}

const WidePlain = uim.Compiled(wideMachine(&.{}));
const WideRelated = uim.Compiled(wideMachine(&of_member));

/// The app core and the world of the machine `M`, whose reader is in the live state. The world
/// switches the account through every value in turn. A core that keeps its draft as the reader
/// stops being a member breaks the relation.
fn CoreOf(comptime M: type) type {
    return struct {
        const Core = @This();
        const S = uim.sim.Simulation(M);
        const Rt = S.Rt;

        reader: Reader = .{},
        /// The world: how many switches it made.
        switches: usize = 0,
        keeps_draft: bool,

        pub const Make = struct {
            keeps_draft: bool = false,

            pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
                return .create(a, .{ .keeps_draft = mk.keeps_draft });
            }
        };

        pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) M.State {
            return .{ .reader = c.reader };
        }

        pub fn step(
            c: *Core,
            _: Allocator,
            comptime op: M.Operation,
            _: Rt.StepCall(op),
            last: ?M.Last(op),
        ) M.Next(op) {
            switch (op) {
                .@"Op.Sync" => {
                    const l = last orelse return .{ .Sync = {} };
                    return switch (l.Sync) {
                        .failure => |err| .{ .fail = err },
                        .result => .done,
                    };
                },
                .@"Op.Switch" => {
                    const l = last orelse return .{ .Switch = {} };
                    switch (l.Switch) {
                        .failure => |err| return .{ .fail = err },
                        .result => |signed| {
                            c.reader.account = signed.account;
                            c.reader.syncing = signed.syncing;
                            if (signed.account != .member and !c.keeps_draft) c.reader.hasDraft = false;
                            return .done;
                        },
                    }
                },
                .@"Op.Draft" => {
                    const l = last orelse return .{ .Draft = {} };
                    switch (l.Draft) {
                        .failure => |err| return .{ .fail = err },
                        .result => {
                            if (c.reader.account == .member) c.reader.hasDraft = true;
                            return .done;
                        },
                    }
                },
            }
        }

        pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
            if (comptime effect != .Switch) return {};
            const each = [_]Signed{
                .{ .account = .signedOut, .syncing = false },
                .{ .account = .member, .syncing = false },
                .{ .account = .guest, .syncing = false },
                .{ .account = .member, .syncing = true },
                .{ .account = .signedOut, .syncing = true },
                .{ .account = .member, .syncing = false },
            };
            defer c.switches += 1;
            return each[c.switches % each.len];
        }

        pub fn whyNot(
            _: *const Core,
            _: Allocator,
            comptime condition: M.Condition,
            _: M.WindowRef,
            reason: M.ReasonOf(condition),
            _: M.Action,
        ) []const u8 {
            return @tagName(reason);
        }

        pub fn check(_: *Core, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {}
    };
}

/// Is the reason `reason` of sync in `view` a point of the simulation of `M`?
fn isPoint(comptime M: type, view: M.View, reason: SyncWithheld) bool {
    const S = uim.sim.Simulation(M);
    const point: S.Point = .{ .reason = .{ .view = view, .reason = .{ .canSync = reason } } };
    for (S.points) |p| if (std.meta.eql(p, point)) return true;
    return false;
}

test "without a relation, each reason of sync is a point in DraftView" {
    for (std.enums.values(SyncWithheld)) |reason| {
        try expect(isPoint(Plain, .Home, reason));
        try expect(isPoint(Plain, .DraftView, reason));
    }
}

test "the relation leaves out the reasons DraftView's requires rules out with it, of the state or a window's" {
    inline for (.{ Related, Windowed }) |M| {
        for (std.enums.values(SyncWithheld)) |reason| try expect(isPoint(M, .Home, reason));
        try expect(isPoint(M, .DraftView, .syncing));
        try expect(!isPoint(M, .DraftView, .guest));
        try expect(!isPoint(M, .DraftView, .signedOut));
    }
}

test "a relation of a projection and the state leaves out a reason the menu's requires rules out with it" {
    const S = uim.sim.Simulation(Menus);
    const no_changes: S.Point = .{ .reason = .{ .view = .NoteMenu, .reason = .{ .canSave = .noChanges } } };
    const not_member: S.Point = .{ .reason = .{ .view = .NoteMenu, .reason = .{ .canSave = .notMember } } };
    var found: [2]bool = .{ false, false };
    for (S.points) |p| {
        if (std.meta.eql(p, no_changes)) found[0] = true;
        if (std.meta.eql(p, not_member)) found[1] = true;
    }
    try expectEqual([2]bool{ false, true }, found);
    try expectEqualStrings(
        "the relation editedNoteIsChange, with the requires of NoteMenu",
        comptime S.whyNoPoint(no_changes).?,
    );
}

/// Is the reason `reason` of publish in `view` a point of the simulation of `M`?
fn isPublishPoint(comptime M: type, view: M.View, reason: PublishWithheld) bool {
    const S = uim.sim.Simulation(M);
    const point: S.Point = .{ .reason = .{ .view = view, .reason = .{ .canPublish = reason } } };
    for (S.points) |p| if (std.meta.eql(p, point)) return true;
    return false;
}

test "a relation rules out a reason of a condition that reads more combinations than the trial counts" {
    try expect(3 * 8 * 8 * 8 > uim.compile.tried_values);
    for (std.enums.values(PublishWithheld)) |reason| {
        try expect(isPublishPoint(WidePlain, .Home, reason));
        try expect(isPublishPoint(WidePlain, .PublishView, reason));
        try expect(isPublishPoint(WideRelated, .Home, reason));
    }
    try expect(isPublishPoint(WideRelated, .PublishView, .emptyShelves));
    try expect(!isPublishPoint(WideRelated, .PublishView, .guest));
    try expect(!isPublishPoint(WideRelated, .PublishView, .signedOut));
    const why = comptime WideRelated.conditions.ruledOut(.PublishView, .global, 0, .{ .canPublish = .guest });
    try expectEqualStrings("the relation draftOfMember, with the requires of PublishView", why.?);
}

test "a reason that is no point is named with what rules it out" {
    const by_relation = comptime Related.conditions.ruledOut(.DraftView, .global, 0, .{ .canSync = .guest });
    try expectEqualStrings("the relation draftOfMember, with the requires of DraftView", by_relation.?);
    const S = uim.sim.Simulation(Windowed);
    const point: S.Point = .{ .reason = .{ .view = .DraftView, .reason = .{ .canSync = .signedOut } } };
    const by_window = comptime S.whyNoPoint(point);
    try expectEqualStrings("the relation draftOfMember, with the requires of DraftView", by_window.?);
    // A reason the view gives, one no fact rules out, and any in a machine without relations
    // are named by nothing.
    try expect(comptime Related.conditions.ruledOut(.DraftView, .global, 0, .{ .canSync = .syncing }) == null);
    try expect(comptime Related.conditions.ruledOut(.Home, .global, 0, .{ .canSync = .guest }) == null);
    try expect(comptime Plain.conditions.ruledOut(.DraftView, .global, 0, .{ .canSync = .guest }) == null);
}

test "the relations are conditions, in the machine's digest" {
    try expectEqual(1, Related.conditions.relations.len);
    try expectEqual(Related.Condition.draftOfMember, Related.conditions.relations[0]);
    try expectEqual(0, Plain.conditions.relations.len);
    try expect(Plain.digest != Related.digest);
}

/// What a relation reads in an open view of a window: the window's state, through `state()`.
const WindowOf = struct {
    shown: *const Windowed.WindowState,

    pub fn state(w: WindowOf) *const Windowed.WindowState {
        return w.shown;
    }
};

test "a relation that reads a window's state is read from the window of the open view" {
    var shown: Windowed.WindowState = .{ .Reading = .{ .reader = .{ .account = .guest, .hasDraft = false } } };
    const cx = .{
        .state = &Windowed.State{},
        .params = Windowed.ViewParams{ .DraftView = {} },
        .@"error" = @as(?Windowed.ErrorInfo, null),
        .answers = {},
        .window = @as(?WindowOf, .{ .shown = &shown }),
    };
    try expectEqual(null, Windowed.conditions.brokenRelation(.DraftView, cx));
    shown.Reading.reader.hasDraft = true;
    try expectEqual(.draftOfMember, Windowed.conditions.brokenRelation(.DraftView, cx).?);
    shown.Reading.reader.account = .member;
    try expectEqual(null, Windowed.conditions.brokenRelation(.DraftView, cx));
}

// The world changes nothing from outside (`.changed`). Without the relation, a project names the
// reasons of sync of a reader who is no member in DraftView in its maker's `never`.
test "an exploration of a core that keeps the relation reaches every point, and names none by hand" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const changed = "    .changed,\n";
    const plain_missed = changed ++
        "    .{ .reason = .{ .view = .DraftView, .reason = .{ .canSync = .guest } } },\n" ++
        "    .{ .reason = .{ .view = .DraftView, .reason = .{ .canSync = .signedOut } } },\n";
    inline for (.{ Plain, Related }, .{ plain_missed, changed }) |M, missed| {
        const S = uim.sim.Simulation(M);
        const mk: CoreOf(M).Make = .{};
        const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 40, .messages = 40 });
        defer found.deinit();
        if (found.violation) |v| {
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedResult;
        }
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try found.coverage.writeMissed(&out.writer);
        try expectEqualStrings(missed, out.written());
    }
}

test "a core that keeps a draft of a reader who is no member fails a session where it breaks the relation" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const S = uim.sim.Simulation(Related);
    const mk: CoreOf(Related).Make = .{ .keeps_draft = true };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 40, .messages = 40 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, v.problem, "the relation draftOfMember doesn't hold in ") != null);
}
