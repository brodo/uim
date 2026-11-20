//! A condition reads a projection of the model that takes a param (ADR 0196):
//! what the compiled machine says of a projection, an action gated by the
//! answer for the param of the top view, in a view's own action, a global
//! one, a `requires` and a case of a route, of a param held as a `T` and as a
//! `?T`; the trial over the answers; a view without the param, where the
//! hook is not asked; the answers kept while the live state stands; and an
//! exploration that reaches every point, keeps a prefix by an answer and
//! replays its log.

const std = @import("std");
const uim = @import("uim");
const sim = uim.sim;
const Allocator = std.mem.Allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { comparing: bool = false };

/// The item a menu or a dialog is opened on.
pub const Item = struct { id: []const u8 };
/// A dialog that may be opened on an item.
pub const Maybe = struct { id: ?[]const u8 = null };
pub const Kind = enum { file, folder };
pub const Compare = struct { on: bool };
/// The item "a" is fixed in place, or freed.
pub const Fix = struct { fixed: bool };

pub const conditions = struct {
    /// The item can be moved, and no comparison is shown.
    pub fn canMove(movable: bool, comparing: bool) bool {
        return movable and !comparing;
    }

    /// The item can be moved, in its own menu only.
    pub fn canPin(movable: bool, view: M.View) bool {
        return movable and view == .ItemMenu;
    }

    pub fn isMovable(movable: bool) bool {
        return movable;
    }

    pub fn isFolder(kind: Kind) bool {
        return kind == .folder;
    }

    /// No item, or one that can be moved.
    pub fn noneOrMovable(movable: ?bool) bool {
        return movable orelse true;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.List),
    .state = State,
    .projections = &.{
        .{ .name = .movable, .of = .param(.id), .type = bool },
        .{ .name = .kind, .of = .param(.id), .type = Kind },
    },
    .conditions = &.{
        .{ .name = .canMove, .reads = &.{ .projection(.movable), .state(.comparing) } },
        .{ .name = .canPin, .reads = &.{ .projection(.movable), .view } },
        .{ .name = .isMovable, .reads = &.{.projection(.movable)} },
        .{ .name = .isFolder, .reads = &.{.projection(.kind)} },
        .{ .name = .noneOrMovable, .reads = &.{.projection(.movable)} },
    },
    .holds = conditions,
    .notifications = &.{
        .{ .name = .compare, .type = Compare },
        .{ .name = .fix, .type = Fix },
    },
    .global = &.{
        .{ .name = .@"item.move", .do = .stay, .when = .canMove },
        .{ .name = .@"item.pin", .do = .stay, .when = .canPin },
    },
    .views = &.{
        .{
            .name = .List,
            .kind = .main,
            .global = true,
            .actions = &.{
                .{ .name = .open, .do = .to(.ItemMenu), .payload = Item },
                .{ .name = .other, .do = .to(.OtherMenu), .payload = Item },
                .{ .name = .ask, .do = .to(.Ask), .payload = Maybe },
            },
        },
        .{
            .name = .ItemMenu,
            .kind = .menu,
            .global = true,
            .params = Item,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .check, .do = .to(.Check) },
                .{ .name = .move, .do = .to(.MoveDialog) },
                .{ .name = .browse, .do = .stay, .when = .isFolder },
            },
        },
        .{ .name = .OtherMenu, .kind = .menu, .global = true, .params = Item, .actions = &.{
            .{ .name = .close, .do = .back },
        } },
        .{ .name = .Ask, .kind = .dialog, .global = true, .params = Maybe, .actions = &.{
            .{ .name = .close, .do = .back },
            .{ .name = .confirm, .do = .back, .when = .noneOrMovable },
        } },
        // Shown while its item can be moved.
        .{
            .name = .MoveDialog,
            .kind = .dialog,
            .params = Item,
            .requires = .{ .holds = .isMovable, .otherwise = .back },
            .actions = &.{.{ .name = .close, .do = .back }},
        },
        .{ .name = .Checked, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    // A route's condition takes the argument from the context.
    .routes = &.{.{
        .name = .Check,
        .cases = &.{.{ .when = .isMovable, .do = .replace(.Checked) }},
        .otherwise = .back,
    }},
};

pub const M = uim.Compiled(machine);
pub const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const S = sim.Simulation(M);

/// How often the app core was asked for each projection.
const Asked = [2]usize;

/// The app core: whether the item "a" is fixed in place, which "b" never
/// is, and whether a comparison is shown. "a" is a folder, any other a file,
/// unless `kinds` makes every item one.
pub const Core = struct {
    comparing: bool = false,
    a_fixed: bool = false,
    kinds: enum { by_name, files, folders } = .by_name,
    /// Counted through a pointer the core doesn't own: the hook only reads the model.
    asked: *Asked,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .comparing = c.comparing };
    }

    pub fn project(
        c: *const Core,
        _: Allocator,
        comptime p: M.Projection,
        _: ?M.WindowRef,
        id: M.ArgumentOf(p),
        _: []const Rt.Running,
    ) M.AnswerOf(p) {
        c.asked[@backingInt(p)] += 1;
        const a = std.mem.eql(u8, id, "a");
        return switch (p) {
            .movable => !(c.a_fixed and a),
            .kind => switch (c.kinds) {
                .by_name => if (a) .folder else .file,
                .files => .file,
                .folders => .folder,
            },
        };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
        switch (kind) {
            .compare => c.comparing = data.on,
            .fix => c.a_fixed = data.fixed,
        }
    }
};

fn has(actions: []const M.Action, action: M.Action) bool {
    return std.mem.indexOfScalar(M.Action, actions, action) != null;
}

fn shown(ev: One.Event) !*const One.Shown {
    if (ev != .shown) return error.NotShown;
    return ev.shown;
}

// ---- what the compiled machine says of a projection ----

test "the compiled machine names a projection, its argument, its answer and the variable that reads it" {
    try expectEqual(2, @typeInfo(M.Projection).@"enum".field_names.len);
    try expectEqual([]const u8, M.ArgumentOf(.movable));
    try expectEqual(bool, M.AnswerOf(.movable));
    try expectEqual(Kind, M.AnswerOf(.kind));
    try expectEqual([]const u8, @FieldType(M.Argument, "kind"));
    try expectEqual(Kind, @FieldType(M.Answer, "kind"));
    // The answer, null where the top view holds no argument.
    try expectEqual(?bool, M.ValueOf(.@"projection.movable"));
    try expectEqual(?Kind, M.ValueOf(.@"projection.kind"));
    try expectEqual(uim.def.Read.Of.projection, M.conditions.kindOf(.@"projection.movable"));
    try expectEqual(M.Projection.kind, comptime M.conditions.projectionRead(.@"projection.kind"));
    const reads = comptime M.conditions.reads(.canMove);
    try expectEqual(M.Variable.@"projection.movable", reads[0]);
    try expectEqual(M.Variable.@"state.comparing", reads[1]);
    // The argument the params of a view hold: none for a view without the param, or with a null one.
    try expectEqualStrings("a", M.conditions.argumentOf(.movable, .{ .ItemMenu = .{ .id = "a" } }).?);
    try expectEqualStrings("b", M.conditions.argumentOf(.kind, .{ .Ask = .{ .id = "b" } }).?);
    try expectEqual(null, M.conditions.argumentOf(.movable, .{ .Ask = .{} }));
    try expectEqual(null, M.conditions.argumentOf(.movable, .{ .List = {} }));
}

/// A machine whose menu holds two params, with a projection of `param`
/// answered by an `Answer`, and `more` projections beside it.
fn little(comptime Answer: type, comptime param: uim.def.Name, comptime more: []const uim.def.Projection) u64 {
    const Pair = struct { id: []const u8, key: []const u8 };
    const holds = struct {
        pub fn some(_: anytype) bool {
            return true;
        }
    };
    const one: uim.def.Projection = .{ .name = .p, .of = .param(param), .type = Answer };
    return uim.Compiled(.{
        .start = .to(.Home),
        .state = struct {},
        .projections = &[_]uim.def.Projection{one} ++ more,
        .conditions = &.{.{ .name = .some, .reads = &.{.projection(.p)} }},
        .holds = holds,
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Menu), .payload = Pair }} },
            .{ .name = .Menu, .kind = .menu, .params = Pair, .actions = &.{
                .{ .name = .close, .do = .back, .when = .some },
            } },
        },
    }).digest;
}

test "a machine's digest takes in its projections, each with its param and the type of its answer" {
    const Other = enum { file, folder, link };
    const digests = comptime [_]u64{
        little(bool, .id, &.{}),
        little(?bool, .id, &.{}),
        little(Kind, .id, &.{}),
        little(Other, .id, &.{}),
        little(bool, .key, &.{}),
        little(bool, .id, &.{.{ .name = .q, .of = .param(.id), .type = bool }}),
    };
    for (digests, 0..) |a, i| for (digests[i + 1 ..]) |b| try expect(a != b);
    try expectEqual(digests[0], comptime little(bool, .id, &.{}));
}

// ---- the runtime ----

test "an action is gated by the answer for the param of the top view, in its own actions, global ones and a route" {
    var asked: Asked = @splat(0);
    var core: Core = .{ .asked = &asked };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shown(rt.start());
    var sh = try shown(rt.send(.open, .{ .id = "a" }, null));
    try expect(has(sh.actions, .@"item.move") and has(sh.actions, .@"item.pin") and has(sh.actions, .browse));
    sh = try shown(rt.notify(.{ .fix = .{ .fixed = true } }));
    try expect(!has(sh.actions, .@"item.move") and !has(sh.actions, .@"item.pin"));
    try expect(has(sh.actions, .browse));
    // Another item of the same menu is not fixed, and is a file.
    _ = try shown(rt.send(.close, {}, null));
    sh = try shown(rt.send(.open, .{ .id = "b" }, null));
    try expect(has(sh.actions, .@"item.move") and !has(sh.actions, .browse));
    // The state the condition reads beside it.
    sh = try shown(rt.notify(.{ .compare = .{ .on = true } }));
    try expect(!has(sh.actions, .@"item.move") and has(sh.actions, .@"item.pin"));
    _ = try shown(rt.notify(.{ .compare = .{ .on = false } }));
    // In a route, the argument is the context's.
    sh = try shown(rt.send(.check, {}, null));
    try expectEqual(M.View.Checked, sh.top().view);
    _ = try shown(rt.send(.close, {}, null));
    _ = try shown(rt.send(.open, .{ .id = "a" }, null));
    sh = try shown(rt.send(.check, {}, null));
    try expectEqual(M.View.List, sh.top().view);
    // A view whose `requires` reads it is shown while the answer holds, and left when it doesn't.
    _ = try shown(rt.notify(.{ .fix = .{ .fixed = false } }));
    _ = try shown(rt.send(.open, .{ .id = "a" }, null));
    sh = try shown(rt.send(.move, {}, null));
    try expectEqual(M.View.MoveDialog, sh.top().view);
    sh = try shown(rt.notify(.{ .fix = .{ .fixed = true } }));
    try expectEqual(M.View.List, sh.top().view);
    // A param held as a `?T`: the condition that takes the answer as an `A` holds for an item that is not fixed.
    sh = try shown(rt.send(.ask, .{ .id = "b" }, null));
    try expect(has(sh.actions, .@"item.move") and has(sh.actions, .confirm));
    _ = try shown(rt.send(.close, {}, null));
    sh = try shown(rt.send(.ask, .{ .id = "a" }, null));
    try expect(!has(sh.actions, .@"item.move") and !has(sh.actions, .confirm));
    try expectEqual(uim.runtime.RejectedReason.not_available, rt.send(.confirm, {}, null).rejected.reason);
}

test "a condition over a projection that holds for no answer in a view that holds the param has no point there" {
    // global[1] is item.pin: it reads the projection and the view.
    try expect(M.conditions.canHold(.ItemMenu, .global, 1));
    try expect(!M.conditions.canHold(.OtherMenu, .global, 1));
    try expect(!M.conditions.canHold(.Ask, .global, 1));
    // global[0] is item.move: tried over the answer and the flag, it can hold where the param is.
    try expect(M.conditions.canHold(.OtherMenu, .global, 0));
    try expect(M.conditions.canHold(.Ask, .global, 0));
    for (S.points) |p| if (p == .action) {
        try expect(!(p.action.view == .OtherMenu and p.action.action == .@"item.pin"));
        try expect(!(p.action.view == .Ask and p.action.action == .@"item.pin"));
    };
    try expect(contains(S.points[0..], .{ .action = .{ .view = .ItemMenu, .action = .@"item.pin" } }));
    // The runtime never makes it available there.
    var asked: Asked = @splat(0);
    var core: Core = .{ .asked = &asked };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shown(rt.start());
    const sh = try shown(rt.send(.other, .{ .id = "b" }, null));
    try expect(has(sh.actions, .@"item.move") and !has(sh.actions, .@"item.pin"));
}

fn contains(points: []const S.Point, point: S.Point) bool {
    for (points) |p| if (uim.typed.eql(p, point)) return true;
    return false;
}

test "a view without the param, or with a null one, doesn't hold the condition, and the hook is not asked" {
    // List holds no id: item.move and item.pin can't hold there, at compile time.
    try expect(!M.conditions.canHold(.List, .global, 0));
    try expect(!M.conditions.canHold(.List, .global, 1));
    var asked: Asked = @splat(0);
    var core: Core = .{ .asked = &asked };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    var sh = try shown(rt.start());
    try expect(!has(sh.actions, .@"item.move"));
    try expectEqual(Asked{ 0, 0 }, asked);
    // Ask holds its id as a `?[]const u8`: a null one is no argument. The condition that takes the
    // answer as a `bool` doesn't hold, the one that takes a `?bool` gets null.
    sh = try shown(rt.send(.ask, .{}, null));
    try expectEqual(M.View.Ask, sh.top().view);
    try expect(!has(sh.actions, .@"item.move") and has(sh.actions, .confirm));
    try expectEqual(Asked{ 0, 0 }, asked);
    _ = try shown(rt.send(.close, {}, null));
    sh = try shown(rt.send(.ask, .{ .id = "b" }, null));
    try expect(has(sh.actions, .@"item.move"));
    try expect(asked[0] != 0);
}

test "the app core is asked once per argument while the live state stands, and again after a change" {
    var asked: Asked = @splat(0);
    var core: Core = .{ .asked = &asked };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shown(rt.start());
    // Three conditions over `movable` and one over `kind`, as the event is built: one answer each.
    _ = try shown(rt.send(.open, .{ .id = "a" }, null));
    try expectEqual(Asked{ 1, 1 }, asked);
    // A query sees the answer kept; another argument is asked for.
    try expect(rt.answer(.movable, "a"));
    try expectEqual(Asked{ 1, 1 }, asked);
    try expectEqual(Kind.file, rt.answer(.kind, "b"));
    try expectEqual(Asked{ 1, 2 }, asked);
    try expectEqual(Kind.file, rt.answer(.kind, "b"));
    try expectEqual(Asked{ 1, 2 }, asked);
    // A message that changes the model asks again.
    _ = try shown(rt.notify(.{ .fix = .{ .fixed = true } }));
    try expectEqual(Asked{ 2, 3 }, asked);
    try expect(!rt.answer(.movable, "a"));
    try expectEqual(Asked{ 2, 3 }, asked);
    // The live state, asked for by a driver, is built anew, and the answers with it.
    _ = rt.state();
    try expect(!rt.answer(.movable, "a"));
    try expectEqual(Asked{ 3, 3 }, asked);
}

// ---- the simulator ----

/// A world that fixes and frees the item "a", unless `fixes` is off, and
/// turns the comparison on and off.
const World = struct {
    gpa: Allocator,
    asked: Asked = @splat(0),
    core: Core,
    runtime: *Rt,
    world: S.World,
    fixes: bool = true,

    pub fn disturb(w: *World, _: Allocator, random: std.Random) !S.Disturbed {
        return switch (random.uintLessThan(u8, 5)) {
            0 => if (w.fixes) .{ .notified = .{ .fix = .{ .fixed = random.boolean() } } } else .unchanged,
            1 => .{ .notified = .{ .compare = .{ .on = random.boolean() } } },
            // The world changes in nothing the core reads.
            2 => .changed,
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
        if (place == .payload and std.mem.eql(u8, field, "id")) return .{ .bytes = &.{ "a", "b" } };
        return null;
    }

    pub fn destroy(w: *World) void {
        w.runtime.destroy();
        w.gpa.destroy(w);
    }

    const Make = struct {
        /// Counts the cores made, where it is set: every core after the
        /// first answers that every item is a folder, and no world fixes
        /// "a", so the route's `otherwise` is never taken.
        made: ?*usize = null,

        pub fn make(mk: *const Make, a: Allocator) !*World {
            const kinds: @FieldType(Core, "kinds") = if (mk.made) |n| blk: {
                n.* += 1;
                break :blk if (n.* == 1) .by_name else .folders;
            } else .by_name;
            const w = try a.create(World);
            w.* = .{
                .gpa = a,
                .core = .{ .asked = &w.asked, .kinds = kinds },
                .runtime = undefined,
                .world = .of(w),
                .fixes = mk.made == null,
            };
            w.runtime = Rt.create(a, .of(&w.core));
            return w;
        }
    };
};

test "an exploration reaches every point of a machine whose conditions read a projection" {
    const mk: World.Make = .{};
    const found = try S.explore(gpa, io, &mk, &.{3}, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for (found.coverage.missed) |p| std.debug.print("not reached: {f}\n", .{p});
    try expectEqual(0, found.coverage.missed.len);
    try expect(try S.simulate(gpa, &mk, 5, 200) == null);
}

test "an exploration keeps a prefix by an answer: a core that answers it otherwise the second time" {
    var made: usize = 0;
    const mk: World.Make = .{ .made = &made };
    // Only the first core answers that "b" is a file: the first message that ends with a menu on it,
    // after one on "a", reaches nothing new but ends with a value of `projection.kind` no later
    // core gives, and its prefix is kept. A later core offers what the first did and more, so the
    // prefixes of the points apply, and that one ends otherwise. The `otherwise` of the route is
    // never taken, so the rounds go on.
    const found = try S.explore(gpa, io, &mk, &.{1}, .{ .rounds = 100, .messages = 40 });
    const v = found.violation orelse {
        found.deinit();
        return error.TestExpectedViolation;
    };
    found.coverage.deinit();
    defer v.deinit();
    var buf: [200]u8 = undefined;
    const expected = try std.fmt.bufPrint(
        &buf,
        "two runs of the same seed differ at message {d}: " ++
            "replayed, it did not end with the values of projection.kind it first ended with",
        .{v.steps.len},
    );
    try expectEqualStrings(expected, v.problem);
    try expect(made > 1);
}

/// A log written into memory.
const Log = uim.MessageLog(M);

test "a simulated session's log replays on a fresh core with every check holding" {
    const mk: World.Make = .{};
    for (0..4) |seed| {
        const original = try mk.make(gpa);
        defer original.destroy();
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        var log: Log = .init(&out.writer, {});
        original.runtime.recorder = log.recorder();
        var s: S.Simulator = .init(gpa, original.runtime, original.world, seed, .{});
        defer s.deinit();
        try expect(try s.run(200) == null);
        original.runtime.recorder = null;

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
        try expect(uim.typed.eql(original.runtime.state().*, copy.runtime.state().*));
        try expectEqual(original.core.a_fixed, copy.core.a_fixed);
    }
}
