//! The simulator with windows (ADR 0216, its steps 5 and 6), on the machine of two kinds of
//! windows_machine.zig. An exploration reaches the points of each kind, a session has two windows
//! of one kind and of two kinds at once and sends the app's actions to no window, an invariant
//! that fails names its window, a quit leaves a window whose close waited as it is, and a session
//! through a host sends to every window and to the app.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const sim = uim.sim;
const windows = @import("windows_machine.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

const State = windows.State;
const Doc = windows.Doc;
const DocRef = windows.DocRef;
const M = windows.M;
const S = sim.Simulation(M);
const Rt = S.Rt;

/// The app core and the world. A save makes its document's window dirty until the next save. A
/// stuck core's `Stuck` dialog can't be left. `seen` counts what the world's check saw.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    stuck: bool,
    dirty: std.EnumSet(Doc) = .empty,
    seen: *Seen,

    /// The seeds of an exploration, each on a thread of its own, set them at once.
    const Seen = struct {
        /// Two windows of one kind were open at once, and windows of two kinds.
        two_docs: std.atomic.Value(bool) = .init(false),
        two_kinds: std.atomic.Value(bool) = .init(false),
        /// A window of the library showed its find dialog.
        found: std.atomic.Value(bool) = .init(false),

        fn all(s: *const Seen) bool {
            return s.kinds() and s.found.load(.monotonic);
        }

        fn kinds(s: *const Seen) bool {
            return s.two_docs.load(.monotonic) and s.two_kinds.load(.monotonic);
        }
    };

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .leavable = !c.stuck };
    }

    pub fn windowState(
        c: *const Core,
        _: Allocator,
        comptime kind: M.WindowKind,
        window: M.WindowRef,
        _: []const Rt.Running,
    ) M.WindowStateOf(kind) {
        return switch (kind) {
            .Doc => .{ .dirty = c.dirty.contains(window.window.Doc.doc) },
            .Library => {},
        };
    }

    pub fn opens(_: *const Core, a: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind) {
        if (kind != .Doc) return &.{};
        const out = a.alloc(DocRef, 2) catch @panic("out of memory");
        out[0] = .{ .doc = .a };
        out[1] = .{ .doc = .b };
        return out;
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .shelf = 0 };
    }

    pub fn reopens(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        return windows.copyOf(call.params.doc);
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| {
                if (how == .failure) return .{ .fail = how.failure };
                if (comptime op == .@"Op.Save") c.dirty.toggle(call.params.doc);
                return .done;
            },
        };
        return switch (op) {
            .@"Op.Save", .@"Op.Keep" => if (comptime @hasField(M.Next(op), "Write")) .{ .Write = {} } else unreachable,
            else => if (comptime @hasField(M.Next(op), "Read")) .{ .Read = {} } else unreachable,
        };
    }

    /// A note is always valid, and the core keeps none.
    pub fn validate(_: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        return .{ .fields = .{} };
    }

    pub fn check(c: *Core, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        var docs: usize = 0;
        var libraries: usize = 0;
        for (shown.windows) |*w| switch (w.kind) {
            .Doc => docs += 1,
            .Library => {
                libraries += 1;
                if (w.find(.FindDialog) != null) c.seen.found.store(true, .monotonic);
            },
        };
        if (docs >= 2) c.seen.two_docs.store(true, .monotonic);
        if (docs != 0 and libraries != 0) c.seen.two_kinds.store(true, .monotonic);
    }

    const Make = struct {
        seen: *Seen,
        stuck: bool = false,

        /// No effect fails but by a cancel, which a save can't be; each call asks for one effect,
        /// so none is late for a step a call has left; and the world never changes.
        pub const never = [_]S.Point{
            .{ .failed = .Write }, .{ .stale = .Read }, .{ .stale = .Write }, .changed,
        };

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .stuck = mk.stuck, .seen = mk.seen };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

test "a point of the windows is one per kind, where a target opens, closes or reopens a window of it" {
    const expected = [_]S.Point{
        .{ .window_opened = .Library }, .{ .window_opened = .Doc },
        .{ .window_closed = .Library }, .{ .window_closed = .Doc },
        .{ .window_reopened = .Doc },   .{ .closing = .Library },
        .{ .closing = .Doc },
    };
    var found: usize = 0;
    for (S.points) |p| switch (p) {
        .window_opened, .window_closed, .window_reopened, .closing => {
            const named = for (expected) |e| {
                if (std.meta.eql(e, p)) break true;
            } else false;
            if (!named) std.debug.print("not a point the test expects: {f}\n", .{p});
            try expect(named);
            found += 1;
        },
        else => {},
    };
    try expectEqual(expected.len, found);
    // A view is a point of the view, whichever window shows it.
    var views: usize = 0;
    for (S.points) |p| views += @intFromBool(p == .view and p.view == .Shared);
    try expectEqual(1, views);
}

test "an exploration of a machine of two kinds reaches every point of each kind" {
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    const found = try S.explore(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 400, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for (found.coverage.missed) |p| std.debug.print("missed: {f}\n", .{p});
    try expectEqual(0, found.coverage.missed.len);
    for ([_]S.Point{
        .{ .window_opened = .Doc },                           .{ .window_closed = .Doc },
        .{ .window_reopened = .Doc },                         .{ .closing = .Doc },
        .{ .window_opened = .Library },                       .{ .closing = .Library },
        .{ .view = .FindDialog },                             .{ .action = .{ .view = .FindDialog, .action = .close } },
        .{ .action = .{ .view = .DocView, .action = .new } },
    }) |p| try expect(found.coverage.has(p));
    try expect(seen.all());
}

test "a session sends to each window and to the app, and runs the same course twice" {
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    for (0..20) |seed| if (try S.simulate(gpa, &mk, seed, 200)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    // The log names where each action went.
    const c = try mk.make(gpa);
    defer c.destroy();
    var s: S.Simulator = .init(gpa, c.runtime, c.world, 5, .{});
    defer s.deinit();
    try expect(try s.run(300) == null);
    var to_app = false;
    var to_doc = false;
    var to_library = false;
    for (s.log.items) |line| {
        to_app = to_app or std.mem.endsWith(u8, line, " to the app");
        to_doc = to_doc or std.mem.indexOf(u8, line, " to Doc #") != null;
        to_library = to_library or std.mem.indexOf(u8, line, " to Library #") != null;
    }
    try expect(to_app and to_doc and to_library);
    // A step names a window by its kind and its place among those of the kind.
    var named = false;
    for (s.steps.items) |recorded| switch (recorded.step) {
        .send => |x| if (x.window) |at| {
            named = named or (at.kind == .Doc and at.k == 1);
        },
        else => {},
    };
    try expect(named);
}

test "a session through a host sends to each window and to the app, every invariant holding" {
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    for (0..12) |seed| if (try S.simulateHosted(gpa, std.testing.io, &mk, seed, 150)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    // The world's check saw what the events of the host held: windows of one kind and of two at once.
    try expect(seen.kinds());
}

test "sessions through a host reach the points of the windows and of a form, on threads and on a scheduler" {
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    // On threads a session takes a course of its own each time: every one opens the documents
    // the start restores.
    var on_threads: S.PointSet = .{};
    for (0..12) |seed| {
        if (try S.simulateHostedCounting(gpa, std.testing.io, &mk, seed, 150, &on_threads)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
    }
    try expect(on_threads.has(.{ .window_opened = .Doc }) and on_threads.has(.{ .view = .DocView }));
    if (!sim.Scheduled.supported) return;
    // On a scheduler the seeds give the courses.
    const expected = [_]S.Point{
        .{ .window_opened = .Doc },
        .{ .window_closed = .Doc },
        .{ .window_reopened = .Doc },
        .{ .closing = .Doc },
        .{ .window_opened = .Library },
        .{ .window_closed = .Library },
        .{ .valid = .Note },
        .{ .view = .FindDialog },
        .{ .action = .{ .view = .FindDialog, .action = .close } },
        .{ .action = .{ .view = .DocView, .action = .new } },
        .{ .action = .{ .view = .LibraryView, .action = .open } },
    };
    var on_scheduler: S.PointSet = .{};
    for (0..24) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 150);
        defer course.deinit();
        try expect(course.problem == null);
        // The replay of its history counts the same, the points of the windows among them.
        var replayed: S.PointSet = .{};
        if (try S.replayHostedCounting(gpa, &mk, course.history, &replayed)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        try expect(replayed.eql(&course.reached));
        on_scheduler.add(&course.reached);
    }
    for (expected) |p| {
        if (!on_scheduler.has(p)) std.debug.print("no session on a scheduler reached {f}\n", .{p});
        try expect(on_scheduler.has(p));
    }
}

test "a window whose close waited stays while a quit waits, after its last call ended" {
    // The order a host's threads took now and then: each document loads, one of them closes
    // while its load runs, the app quits, and that load ends before the other.
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen };
    const doc_a: S.WindowAt = .{ .kind = .Doc, .k = 0 };
    const load_a: S.Ref = .{ .op = .@"Op.Load", .k = 0 };
    const steps = [_]S.Recorded{
        // The restore ends at once, and both loads stay in flight.
        .{ .step = .{ .start = 0 }, .defers = &.{ false, true, true } },
        .{ .step = .{ .send = .{ .window = doc_a, .action = .close, .payload = .none } } },
        .{ .step = .{ .send = .{ .window = null, .action = .quit, .payload = .none } } },
        .{ .step = .{ .finish = load_a } },
    };
    if (try S.replay(gpa, &mk, &steps, 0)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    // The same course by hand: the window stays closing, with no call of its own, as the quit
    // left it, and the session finishes with the other load.
    const c = try mk.make(gpa);
    defer c.destroy();
    const rt = c.runtime;
    _ = rt.start();
    const restore = rt.takeStarted()[0];
    _ = rt.resolve(restore.call.id, restore.step, .{ .result = .{ .Read = {} } });
    const loads = rt.takeStarted();
    try expectEqual(2, loads.len);
    const a_id = loads[0].call.id;
    const a_step = loads[0].step;
    const b_id = loads[1].call.id;
    const b_step = loads[1].step;
    const doc = rt.windows(gpa);
    defer gpa.free(doc);
    try expect(rt.send(doc[0].id, .close, {}, null) == .shown);
    try expect(rt.send(null, .quit, {}, null) == .shown);
    const after = rt.resolve(a_id, a_step, .{ .result = .{ .Read = {} } });
    try expect(after == .shown and after.shown.quitting);
    const closing = after.shown.window(doc[0].id).?;
    try expect(closing.closing and closing.stack.len == 0);
    try expectEqual(1, after.shown.running.len);
    try expect(after.shown.running[0].window.? != doc[0].id);
    try expect(rt.resolve(b_id, b_step, .{ .result = .{ .Read = {} } }) == .finished);
}

test "an invariant that fails names its window, and a shorter session still fails it" {
    var seen: Core.Seen = .{};
    const mk: Core.Make = .{ .seen = &seen, .stuck = true };
    const found = for (0..20) |seed| {
        if (try S.simulate(gpa, &mk, seed, 200)) |v| break v;
    } else return error.TestExpectedViolation;
    const short = try S.shrink(gpa, &mk, found, 300);
    defer short.deinit();
    try expect(std.mem.startsWith(u8, short.problem, "in the window Doc #"));
    try expect(std.mem.indexOf(u8, short.problem, "Stuck cannot be left") != null);
    const again = (try S.replay(gpa, &mk, short.steps, short.seed)).?;
    defer again.deinit();
    try std.testing.expectEqualStrings(short.problem, again.problem);
}
