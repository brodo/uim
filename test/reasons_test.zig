//! An action that is not offered says why, by a reason of its condition
//! (ADR 0178), on the machine in reasons_machine.zig: the reasons of the
//! compiled machine and those each view can give, the `withheld` of a shown
//! event and its words, what stays absent, the rest of the machine reading a
//! reason as a condition that doesn't hold, the rejection of a withheld
//! action, the simulator's invariant and points, and the check of a log.

const std = @import("std");
const uim = @import("uim");
const r = @import("reasons_machine.zig");
const M = r.M;
const Rt = r.Rt;
const One = @import("one_window.zig").OneWindow(M);
const sim = uim.sim;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

// ---- what the compiled machine says of the reasons ----

test "the reasons are a union of the conditions that name them, each its enum, with a flat id each" {
    const cases = @typeInfo(M.Reason).@"union".field_names;
    try expectEqual(3, cases.len);
    try expectEqualStrings("canEnter", cases[0]);
    try expectEqualStrings("hasPath", cases[2]);
    try expectEqual(r.EnterWithheld, M.ReasonOf(.canEnter));
    try expectEqual(r.SaveWithheld, @FieldType(M.Reason, "canSave"));
    try expect(M.has_reasons);
    const names = [_][]const u8{
        "canEnter.shut", "canEnter.locked", "canSave.unnamed", "canSave.locked", "hasPath.none",
    };
    try expectEqual(names.len, M.reason_names.len);
    for (names, M.reason_names, M.reasons, 0..) |want, name, reason, id| {
        try expectEqualStrings(want, name);
        try expectEqual(id, M.reasonId(reason));
    }
    const locked = M.reasonOf(.canSave, .locked);
    try expectEqual(3, M.reasonId(locked));
    try expectEqual(M.Condition.canSave, M.conditionOfReason(locked));
    // A machine whose conditions name none has no reason.
    const home: uim.def.View = .{ .name = .Home, .kind = .main };
    const bare: uim.Machine = .{ .start = .to(.Home), .state = struct {}, .views = &.{home} };
    const Bare = uim.Compiled(bare);
    try expect(!Bare.has_reasons);
    try expectEqual(0, Bare.reason_names.len);
}

/// The reasons the `when` of `action` can give where `view` accepts it.
fn reasonsIn(comptime view: M.View, comptime action: M.Action) []const M.Reason {
    comptime {
        for (M.machine.views[@backingInt(view)].accepts) |*info| if (info.def.action == @backingInt(action)) {
            return M.conditions.reasonsIn(view, .of(info), info.place);
        };
        unreachable;
    }
}

test "a view gives the reasons its condition is tried with, each where it is not tried, none where it can't hold" {
    // Tried with each door.
    const enter = comptime reasonsIn(.Home, .enter);
    try expectEqual(2, enter.len);
    try expectEqual(M.reasonOf(.canEnter, .shut), enter[0]);
    try expectEqual(M.reasonOf(.canEnter, .locked), enter[1]);
    try expectEqual(2, comptime reasonsIn(.Edit, .submit).len);
    // The live state is not tried: every reason.
    try expectEqual(2, comptime reasonsIn(.Home, .save).len);
    // A param of many values is not tried either; where the view doesn't hold it, it can't hold.
    try expectEqual(1, comptime reasonsIn(.Picked, .reveal).len);
    try expectEqual(0, comptime reasonsIn(.Home, .reveal).len);
    try expect(!M.conditions.canHold(.Home, .global, 0));
    // A condition without reasons, and an action without a condition, give none.
    try expectEqual(0, comptime reasonsIn(.Home, .plain).len);
    try expectEqual(0, comptime reasonsIn(.Home, .wait).len);
}

/// A condition with reasons at the most combinations the trial tries, 1024, in three views.
const Wide = struct {
    const Value = enum {
        v0,
        v1,
        v2,
        v3,
        v4,
        v5,
        v6,
        v7,
        v8,
        v9,
        v10,
        v11,
        v12,
        v13,
        v14,
        v15,
        v16,
        v17,
        v18,
        v19,
        v20,
        v21,
        v22,
        v23,
        v24,
        v25,
        v26,
        v27,
        v28,
        v29,
        v30,
        v31,
    };
    const State = struct { a: Value = .v0, b: Value = .v0 };
    const Why = enum { same, below, above };

    pub fn apart(view: anytype, a: Value, b: Value) uim.Holds(Why) {
        if (view == .One and a == .v1 and b == .v2) return .yes;
        if (a == b) return .{ .no = .same };
        return .{ .no = if (@backingInt(a) < @backingInt(b)) .below else .above };
    }

    const go: uim.def.Action = .{ .name = .go, .do = .stay, .when = .apart };
    const machine: uim.Machine = .{
        .start = .to(.One),
        .state = State,
        .conditions = &.{.{ .name = .apart, .reads = &.{ .view, .state(.a), .state(.b) }, .why = Why }},
        .holds = Wide,
        .global = &.{go},
        .views = &.{
            .{ .name = .One, .kind = .main, .global = true, .actions = &.{.{ .name = .two, .do = .to(.Two) }} },
            .{ .name = .Two, .kind = .main, .global = true, .actions = &.{.{ .name = .three, .do = .to(.Three) }} },
            .{ .name = .Three, .kind = .main, .global = true, .actions = &.{.{ .name = .one, .do = .to(.One) }} },
        },
    };
    const C = uim.Compiled(machine);
};

test "a condition with reasons is tried with each of 1024 combinations in each view, and its reasons gathered there" {
    try expectEqual(null, Wide.C.problem);
    // It holds only in One, so only there are its reasons given; in the others the action is never there.
    try expect(Wide.C.conditions.canHold(.One, .global, 0));
    try expect(!Wide.C.conditions.canHold(.Two, .global, 0));
    try expectEqual(3, comptime Wide.C.conditions.reasonsIn(.One, .global, 0).len);
    try expectEqual(0, comptime Wide.C.conditions.reasonsIn(.Three, .global, 0).len);
}

// ---- a session ----

const Session = struct {
    core: r.Core,
    rt: One,
    asked: usize = 0,

    fn create() !*Session {
        const s = try gpa.create(Session);
        s.* = .{ .core = .init(gpa), .rt = undefined };
        s.core.asked = &s.asked;
        s.rt = .create(gpa, .of(&s.core));
        return s;
    }

    fn destroy(s: *Session) void {
        s.rt.destroy();
        s.core.deinit();
        gpa.destroy(s);
    }

    fn shown(ev: One.Event) !*const One.Shown {
        if (ev != .shown) {
            std.debug.print("not shown: {any}\n", .{ev});
            return error.NotShown;
        }
        return ev.shown;
    }

    fn door(s: *Session, to: r.Door) !*const One.Shown {
        return shown(s.rt.notify(.{ .door = .{ .door = to } }));
    }
};

fn has(actions: []const M.Action, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, actions, action) != null;
}

fn entryOf(sh: *const One.Shown, action: M.Action) ?Rt.Withheld {
    for (sh.withheld) |w| if (w.action == action) return w;
    return null;
}

test "a shown event lists the actions withheld for a reason, each with its words, and no action is in both lists" {
    const s = try Session.create();
    defer s.destroy();
    var sh = try Session.shown(s.rt.start());
    // Nothing is named yet: save is withheld; reveal can't hold in Home, plain has no reasons.
    try expectEqual(1, sh.withheld.len);
    try expectEqual(M.Action.save, sh.withheld[0].action);
    try expectEqual(M.reasonOf(.canSave, .unnamed), sh.withheld[0].reason);
    try expectEqualStrings("Name it first", sh.withheld[0].why);
    try expect(!has(sh.actions, .save) and !has(sh.actions, .reveal) and has(sh.actions, .enter));

    sh = try Session.shown(s.rt.notify(.{ .named = .{ .name = "notes" } }));
    try expectEqual(0, sh.withheld.len);
    try expect(has(sh.actions, .save));

    // The door shuts: enter is withheld, its words name the action.
    s.core.ready = false;
    s.asked = 0;
    sh = try s.door(.shut);
    try expectEqual(1, sh.withheld.len);
    const enter = entryOf(sh, .enter).?;
    try expectEqual(M.reasonOf(.canEnter, .shut), enter.reason);
    try expectEqualStrings("The door is shut: no enter", enter.why);
    try expectEqual(1, s.asked); // once for each entry
    // A condition without reasons that doesn't hold leaves its action out of both.
    try expect(!has(sh.actions, .plain) and entryOf(sh, .plain) == null);
    // The query lists the same.
    const now = s.rt.withheld();
    try expectEqual(1, now.len);
    try expectEqual(M.Action.enter, now[0].action);

    sh = try s.door(.locked);
    try expectEqual(2, sh.withheld.len);
    try expectEqual(M.reasonOf(.canEnter, .locked), entryOf(sh, .enter).?.reason);
    try expectEqualStrings("Locked: nothing is saved", entryOf(sh, .save).?.why);
    for (sh.withheld) |w| try expect(!has(sh.actions, w.action));
}

test "a withheld action sent is rejected as not available, with the condition and the reason in its detail" {
    const s = try Session.create();
    defer s.destroy();
    _ = try Session.shown(s.rt.start());
    _ = try s.door(.shut);
    const ev = s.rt.send(.enter, {}, null);
    try expect(ev == .rejected);
    try expectEqual(uim.runtime.RejectedReason.not_available, ev.rejected.reason);
    try expectEqualStrings("withheld: the condition canEnter gives shut", ev.rejected.detail);
    // One whose condition names no reasons says nothing more.
    s.core.ready = false;
    _ = try Session.shown(s.rt.refresh());
    const plain = s.rt.send(.plain, {}, null);
    try expectEqualStrings("not available in the current state", plain.rejected.detail);
}

test "a call that keeps actions out and a form that is not valid leave them out of both lists" {
    const s = try Session.create();
    defer s.destroy();
    _ = try Session.shown(s.rt.start());
    _ = try s.door(.shut);
    // A blocking call keeps every action out: nothing is withheld for a reason while it runs.
    var sh = try Session.shown(s.rt.send(.wait, {}, null));
    try expect(sh.blocking() != null);
    try expectEqual(0, sh.withheld.len);
    try expectEqual(0, s.rt.withheld().len);
    const started = s.rt.takeStarted();
    try expectEqual(1, started.len);
    sh = try Session.shown(s.rt.resolve(started[0].call.id, 1, .{ .result = .{ .Wait = {} } }));
    try expect(entryOf(sh, .enter) != null);

    // A submit whose form is not valid is in neither list while its condition holds, and
    // withheld for its reason while it doesn't.
    _ = try s.door(.open);
    sh = try Session.shown(s.rt.send(.edit, {}, null));
    try expectEqual(M.View.Edit, sh.top().view);
    try expect(!has(sh.actions, .submit) and entryOf(sh, .submit) == null);
    sh = try s.door(.shut);
    try expectEqual(M.reasonOf(.canEnter, .shut), entryOf(sh, .submit).?.reason);
}

test "a global action is withheld in a view that holds its param, and absent in one that doesn't" {
    const s = try Session.create();
    defer s.destroy();
    _ = try Session.shown(s.rt.start());
    var sh = try Session.shown(s.rt.send(.file, .{}, null));
    try expectEqual(M.View.Picked, sh.top().view);
    try expectEqual(M.reasonOf(.hasPath, .none), entryOf(sh, .reveal).?.reason);
    try expectEqualStrings("No file to reveal", entryOf(sh, .reveal).?.why);
    _ = try Session.shown(s.rt.send(.close, {}, null));
    sh = try Session.shown(s.rt.send(.file, .{ .path = "a.txt" }, null));
    try expect(has(sh.actions, .reveal) and entryOf(sh, .reveal) == null);
}

test "a requires, a case of a route, a task and a source read a reason as a condition that doesn't hold" {
    const s = try Session.create();
    defer s.destroy();
    _ = try Session.shown(s.rt.start());
    // The source is on while the door is open.
    const on = s.rt.takeSources();
    try expectEqual(1, on.len);
    try expect(on[0] == .on);
    var sh = try Session.shown(s.rt.send(.file, .{ .path = "a.txt" }, null));
    try expectEqual(M.View.Picked, sh.top().view);
    // The door shuts: the dialog's `requires` doesn't hold, and it closes; the source goes off.
    sh = try s.door(.shut);
    try expectEqual(M.View.Home, sh.top().view);
    const off = s.rt.takeSources();
    try expectEqual(1, off.len);
    try expect(off[0] == .off);
    // The route takes its `otherwise`, and the task doesn't start.
    sh = try Session.shown(s.rt.send(.go, {}, null));
    try expectEqual(M.View.Home, sh.top().view);
    const task = s.rt.startTask(.Tick);
    try expect(task == .rejected);
    try expectEqual(uim.runtime.RejectedReason.not_available, task.rejected.reason);
    _ = try s.door(.open);
    sh = try Session.shown(s.rt.send(.go, {}, null));
    try expectEqual(M.View.Inside, sh.top().view);
}

// ---- the simulator ----

const S = sim.Simulation(M);

/// A world that opens, shuts and locks the door and names the notes, and
/// counts the events with an action withheld.
const World = struct {
    gpa: std.mem.Allocator,
    core: r.Core,
    runtime: *Rt,
    world: S.World,
    withheld: *usize,

    pub fn disturb(_: *World, _: std.mem.Allocator, random: std.Random) !S.Disturbed {
        return switch (random.uintLessThan(u8, 4)) {
            0 => .{ .notified = .{ .door = .{ .door = random.enumValue(r.Door) } } },
            1 => .{ .notified = .{ .named = .{ .name = if (random.boolean()) "notes" else "" } } },
            else => .unchanged,
        };
    }

    pub fn check(w: *World, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        for (shown.windows) |*open| if (open.withheld.len != 0) {
            w.withheld.* += 1;
        };
    }

    pub fn destroy(w: *World) void {
        w.runtime.destroy();
        w.core.deinit();
        w.gpa.destroy(w);
    }

    const Make = struct {
        withheld: *usize,

        pub fn make(mk: *const Make, a: std.mem.Allocator) !*World {
            const w = try a.create(World);
            w.* = .{ .gpa = a, .core = .init(a), .runtime = undefined, .world = .of(w), .withheld = mk.withheld };
            w.runtime = Rt.create(a, .of(&w.core));
            return w;
        }
    };
};

test "a reason a view can give is a point, and an exploration reaches each while the invariant holds" {
    var count: usize = 0;
    for (S.points) |p| count += @intFromBool(p == .reason);
    // Home: canEnter shut and locked, canSave unnamed and locked; Edit: canEnter shut and
    // locked; Picked: hasPath none.
    try expectEqual(7, count);
    const point: S.Point = .{ .reason = .{ .view = .Edit, .reason = M.reasonOf(.canEnter, .locked) } };
    const text = try std.fmt.allocPrint(gpa, "{f}", .{point});
    defer gpa.free(text);
    try expectEqualStrings(".{ .reason = .{ .view = .Edit, .reason = .{ .canEnter = .locked } } }", text);

    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var withheld: usize = 0;
    const mk: World.Make = .{ .withheld = &withheld };
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{3}, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.Violation;
    }
    try expect(withheld != 0);
    for (S.points) |p| if (p == .reason) {
        if (!found.coverage.has(p)) std.debug.print("not reached: {f}\n", .{p});
        try expect(found.coverage.has(p));
    };
    try expect(try S.simulateScheduled(gpa, &mk, 5, 200) == null);
}

// ---- the log ----

test "the check of a log's line hashes what is withheld and its words" {
    const Log = uim.MessageLog(M);
    const home: Rt.OpenView = .{
        .view = .Home,
        .kind = .main,
        .params = .{ .Home = {} },
        .view_model = .{ .Home = {} },
    };
    var events: [3]Rt.Shown = undefined;
    var windows: [3]Rt.OpenWindow = undefined;
    const withheld = [_][]const Rt.Withheld{
        &.{.{ .action = .enter, .reason = M.reasonOf(.canEnter, .shut), .why = "shut" }},
        &.{.{ .action = .enter, .reason = M.reasonOf(.canEnter, .locked), .why = "shut" }},
        &.{.{ .action = .enter, .reason = M.reasonOf(.canEnter, .shut), .why = "closed" }},
    };
    var checks: [3]Log.Check = undefined;
    for (&events, &windows, &checks, withheld) |*e, *w, *check, held| {
        w.* = .{
            .id = 1,
            .kind = .main,
            .params = .{ .main = {} },
            .stack = &.{home},
            .@"error" = null,
            .form = null,
            .actions = &.{.save},
            .withheld = held,
            .revision = 1,
            .closing = false,
            .front = 1,
        };
        e.* = .{
            .windows = w[0..1],
            .app_actions = &.{},
            .@"error" = null,
            .running = &.{},
            .quit = .none,
            .withdrawn = 0,
        };
        check.* = .of(.{ .event = .{ .shown = e }, .started = &.{}, .switched = &.{} });
    }
    try expectEqual(uim.message_log.Part.event, Log.Check.differs(checks[0], checks[1]).?);
    try expectEqual(uim.message_log.Part.event, Log.Check.differs(checks[0], checks[2]).?);
}

test "a session that withheld actions replays, and one whose words differ does not" {
    const Log = uim.MessageLog(M);
    const s = try Session.create();
    defer s.destroy();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: Log = .init(&out.writer, {});
    s.rt.inner.recorder = log.recorder();
    _ = try Session.shown(s.rt.start());
    _ = try s.door(.shut);
    _ = s.rt.send(.enter, {}, null);
    _ = try Session.shown(s.rt.notify(.{ .named = .{ .name = "notes" } }));
    _ = try s.door(.open);
    _ = try Session.shown(s.rt.send(.enter, {}, null));
    const text = out.written();

    inline for (.{ false, true }) |terse| {
        var read = try Log.Reader.init(gpa, text);
        defer read.deinit();
        const again = try Session.create();
        defer again.destroy();
        again.core.terse = terse;
        var replay = try read.replaying(again.rt.inner);
        var differs: ?usize = null;
        while (try replay.next()) |line| if (line.differs) |part| {
            try expectEqual(uim.message_log.Part.event, part);
            differs = line.index;
            break;
        };
        // The words of the first event, which withholds save, are another core's.
        try expectEqual(if (terse) @as(?usize, 0) else null, differs);
    }
}

test "the digest of a machine takes its reasons in" {
    const Other = uim.Compiled(blk: {
        var d = r.machine;
        d.conditions = &.{
            .{ .name = .canEnter, .reads = &.{.state(.door)}, .why = r.EnterWithheld },
            .{ .name = .canSave, .reads = &.{.live}, .why = r.SaveWithheld },
            .{ .name = .hasPath, .reads = &.{.param(.path)}, .why = Other2 },
            .{ .name = .ready, .reads = &.{.state(.ready)} },
        };
        d.holds = OtherHolds;
        break :blk d;
    });
    try expect(Other.digest != M.digest);
}

/// The reasons of `hasPath` by another name.
const Other2 = enum { nothing };

const OtherHolds = struct {
    pub const canEnter = r.conditions.canEnter;
    pub const canSave = r.conditions.canSave;
    pub const ready = r.conditions.ready;

    pub fn hasPath(path: ?[]const u8) uim.Holds(Other2) {
        return if (path != null) .yes else .{ .no = .nothing };
    }
};
