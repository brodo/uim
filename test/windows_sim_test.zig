//! The simulator with windows (ADR 0216, its step 6): on a machine of two kinds, a library and a
//! document per window, the start restores two documents with `.openEach`, the app's actions open
//! a document and the library, and bring the library forward at its find dialog with `.openAt`; a
//! document's `rename` takes new params with `.reopen`, and every window closes, a close while a
//! save or a scan runs waiting for it. An exploration reaches the points of each kind, a session
//! has two windows of one kind and of two kinds at once and sends the app's actions to no window,
//! and an invariant that fails names its window.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const sim = uim.sim;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct { leavable: bool };
pub const Doc = enum { a, b, c };
/// Which document a window of the kind `Doc` shows.
pub const DocRef = struct { doc: Doc };
/// What a save writes: one shelf, which every document is on.
pub const Shelf = struct { shelf: u8 };
pub const DocState = struct { dirty: bool };

const holds = struct {
    pub fn clean(dirty: bool) bool {
        return !dirty;
    }
    pub fn leavable(can: bool) bool {
        return can;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Restore"),
    .state = State,
    .subject = Shelf,
    .conditions = &.{
        .{ .name = .clean, .reads = &.{.window(.dirty)} },
        .{ .name = .leavable, .reads = &.{.state(.leavable)} },
    },
    .holds = holds,
    .windows = &.{
        .{ .name = .Library, .start = .to(.LibraryView) },
        .{ .name = .Doc, .params = DocRef, .state = DocState, .start = .to(.@"Op.Load") },
    },
    .app = &.{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .library, .do = .open(.Library) },
        .{ .name = .find, .do = .openAt(.Library, .to(.FindDialog)) },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .LibraryView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .scan, .do = .to(.@"Op.Scan") },
            .{ .name = .open, .do = .open(.Doc), .payload = DocRef },
        } },
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .keep, .do = .to(.@"Op.Keep") },
            .{ .name = .rename, .do = .reopen(.Doc), .payload = DocRef },
            .{ .name = .share, .do = .to(.Shared), .when = .clean },
            .{ .name = .trap, .do = .to(.Stuck) },
        } },
        .{ .name = .FindDialog, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Shared, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Stuck, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back, .when = .leavable }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Restore", .then = .openEach(.Doc), .effects = &.{.Read} },
        .{ .name = .@"Op.Load", .then = .to(.DocView), .params = DocRef, .effects = &.{.Read} },
        .{ .name = .@"Op.Scan", .then = .stay, .cancellable = true, .effects = &.{.Read} },
        .{ .name = .@"Op.Save", .then = .stay, .params = DocRef, .subject = true, .effects = &.{.Write} },
        .{
            .name = .@"Op.Keep",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{.Write},
        },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Write } },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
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

    const Seen = struct {
        /// Two windows of one kind were open at once, and windows of two kinds.
        two_docs: bool = false,
        two_kinds: bool = false,
        /// A window of the library showed its find dialog.
        found: bool = false,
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

    pub fn check(c: *Core, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        var docs: usize = 0;
        var libraries: usize = 0;
        for (shown.windows) |*w| switch (w.kind) {
            .Doc => docs += 1,
            .Library => {
                libraries += 1;
                if (w.find(.FindDialog) != null) c.seen.found = true;
            },
        };
        if (docs >= 2) c.seen.two_docs = true;
        if (docs != 0 and libraries != 0) c.seen.two_kinds = true;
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
    try expect(seen.two_docs and seen.two_kinds and seen.found);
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
