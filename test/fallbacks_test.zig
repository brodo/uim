//! Error routes that fall back by where a call runs
//! (docs/adr/0268-an-error-falls-back-to-the-routes-of-where-its-call-runs.md): an error an
//! operation routes itself takes its own route, and only an error it leaves to others takes the
//! routes of the kind of the window its call was made in, then the machine's; a call made in no
//! window falls back to the machine's alone. The checks, the listing of the stacks and the
//! simulator follow a fallback only where an operation leaves an error to it, the simulator counts
//! a fallback once per place, and a fallback no operation leaves an error to is refused.
//!
//! The machine is a document window and the app: the start and the save route an error of their
//! own, the page routes none, so its error opens the window's error dialog where it runs in a
//! window and stays the app's where it runs in none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const m = uim.machine;
const sim = uim.sim;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// The routes of a document window: a cancel stays quietly, and any other error opens the dialog.
const doc_errors: []const uim.def.ErrorRoute = &.{
    .{ .name = .Cancelled, .do = .stay, .quiet = true },
    .{ .name = .any, .do = .to(.ErrorDialog) },
};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView), .errors = doc_errors }},
    .app = &.{
        .{ .name = .page, .do = .to(.@"Op.OpenPage") },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .help, .do = .to(.@"Op.OpenPage") },
        } },
        .{ .name = .ConflictDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
        .{ .name = .ErrorDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
    },
    .operations = &.{
        // The start: in no window, it routes every error itself.
        .{
            .name = .@"Op.Load",
            .then = .open(.Doc),
            .errors = &.{.{ .name = .any, .do = .open(.Doc) }},
            .effects = &.{.Read},
        },
        // Of the app and of a window: it routes nothing itself.
        .{ .name = .@"Op.OpenPage", .then = .stay, .effects = &.{.Page} },
        // Of a window: its own route, then the window's.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .cancellable = true,
            .errors = &.{.{ .name = .@"Save.Conflict", .do = .to(.ConflictDialog) }},
            .effects = &.{.Write},
        },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Page }, .{ .name = .Write } },
    // In no window an error stays the app's.
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const t = M.machine;
const S = sim.Simulation(M);
const Rt = S.Rt;

const doc: usize = @backingInt(M.WindowKind.Doc);

fn opIndex(comptime op: M.Operation) usize {
    return @backingInt(op);
}

fn node(comptime v: M.View) usize {
    return @backingInt(v);
}

fn problemOf(comptime d: uim.Machine) []const u8 {
    return comptime uim.Compiled(d).problem orelse "no problem";
}

test "an operation of a window and of the app falls back to the routes of where its call runs" {
    const page = comptime opIndex(.@"Op.OpenPage");
    // In no window the page's error stays the app's; in a window, the kind's two routes take it.
    const in_none = comptime uim.check.fallbacksOf(&t, page, null);
    try expectEqual(1, in_none.len);
    try expectEqual(m.RouteOf.machine, in_none[0].of);
    try expect(comptime m.routeOf(&t, page, null, in_none[0]).target == .stay);
    const in_doc = comptime uim.check.fallbacksOf(&t, page, doc);
    try expectEqual(2, in_doc.len);
    inline for (in_doc) |f| try expectEqual(m.RouteOf.kind, f.of);
    try expect(comptime m.routeOf(&t, page, doc, in_doc[1]).target == .view);
    // The error dialog is reached in the window alone.
    const reached = comptime uim.check.places(&t);
    try expect(!reached[node(.ErrorDialog)].none);
    try expect(reached[node(.ErrorDialog)].has(doc));
}

test "an error an operation names is never its fallback's, and its own .any leaves none" {
    const save = comptime opIndex(.@"Op.Save");
    const conflict: m.Index = comptime @backingInt(M.Error.@"Save.Conflict");
    const cancelled: m.Index = comptime @backingInt(M.Error.Cancelled);
    const internal: m.Index = comptime @backingInt(M.Error.Internal);
    try expectEqual(m.RouteTaken{ .of = .operation, .place = 0 }, m.routeTaken(&t, save, doc, conflict).?);
    try expectEqual(m.RouteTaken{ .of = .kind, .place = 0 }, m.routeTaken(&t, save, doc, cancelled).?);
    try expectEqual(m.RouteTaken{ .of = .kind, .place = 1 }, m.routeTaken(&t, save, doc, internal).?);
    // The start routes every error itself: it leaves none to the machine's.
    try expectEqual(0, comptime uim.check.fallbacksOf(&t, opIndex(.@"Op.Load"), null).len);
}

test "the checks follow a fallback only from an operation that leaves an error to it" {
    // The machine's routes open the dialog: refused where the page runs in no window, as it
    // leaves its error to them there.
    comptime var no_kinds = machine;
    no_kinds.windows = &.{.{ .name = .Doc, .start = .to(.DocView) }};
    no_kinds.errors = doc_errors;
    try expectEqualStrings(
        "errors.any (from operations.Op.OpenPage): it goes on to the view ErrorDialog where it runs in no window: " ++
            "from the start, an app action or an app task",
        problemOf(no_kinds),
    );
    // Where the operations that run in no window route every error themselves, it compiles.
    comptime var own_routes = no_kinds;
    own_routes.operations = &.{
        machine.operations[0],
        .{ .name = .@"Op.OpenPage", .then = .stay, .errors = &.{.{ .name = .any, .do = .stay }}, .effects = &.{.Page} },
        machine.operations[2],
    };
    try expectEqualStrings("no problem", problemOf(own_routes));
}

test "a fallback route no operation leaves an error to is refused" {
    // Every operation of a window routes every error itself.
    comptime var routed = machine;
    routed.operations = &.{
        machine.operations[0],
        .{ .name = .@"Op.OpenPage", .then = .stay, .errors = &.{.{ .name = .any, .do = .stay }}, .effects = &.{.Page} },
        .{ .name = .@"Op.Save", .then = .stay, .effects = &.{.Write}, .errors = &.{
            .{ .name = .@"Save.Conflict", .do = .to(.ConflictDialog) },
            .{ .name = .any, .do = .to(.ErrorDialog) },
        } },
    };
    try expectEqualStrings(
        "windows.Doc.errors.Cancelled: no operation of a window of Doc leaves an error to it",
        problemOf(routed),
    );
    // A route of an error named before it is never taken.
    comptime var twice = machine;
    twice.windows = &.{.{
        .name = .Doc,
        .start = .to(.DocView),
        .errors = doc_errors ++ &[_]uim.def.ErrorRoute{.{ .name = .Cancelled, .do = .stay }},
    }};
    try expectEqualStrings(
        "windows.Doc.errors.Cancelled: no operation of a window of Doc leaves an error to it",
        problemOf(twice),
    );
    // The machine's, where every operation reached in no window routes every error itself, and
    // the kind's take what those of a window leave.
    comptime var app_routed = routed;
    app_routed.operations = &.{
        machine.operations[0],
        .{ .name = .@"Op.OpenPage", .then = .stay, .errors = &.{.{ .name = .any, .do = .stay }}, .effects = &.{.Page} },
        machine.operations[2],
    };
    try expectEqualStrings("errors.any: no operation leaves an error to it", problemOf(app_routed));
}

test "a detached operation takes no fallback route that closes a view where it runs" {
    comptime var closing = machine;
    closing.windows = &.{.{ .name = .Doc, .start = .to(.DocView), .errors = &.{
        .{ .name = .Cancelled, .do = .back },
        .{ .name = .any, .do = .to(.ErrorDialog) },
    } }};
    closing.operations = &.{
        machine.operations[0],
        .{ .name = .@"Op.OpenPage", .then = .stay, .mode = .detached, .effects = &.{.Page} },
        machine.operations[2],
    };
    try expectEqualStrings(
        "windows.Doc.errors.Cancelled: the detached operation Op.OpenPage leaves an error to it, " ++
            "so it can't close a view",
        problemOf(closing),
    );
}

test "the stacks of a window take the fallbacks of its kind" {
    try uim.stacks.expectBounded(M);
    const listing = uim.stacks.listing(M, .{});
    try expectEqual(2, listing.deepest(doc).len);
}

test "a fallback route is a point once per place, not once per operation" {
    var kind_points: usize = 0;
    var machine_points: usize = 0;
    var own_points: usize = 0;
    for (S.points) |p| switch (p) {
        .kind_error => kind_points += 1,
        .machine_error => machine_points += 1,
        .op_error => own_points += 1,
        else => {},
    };
    // The window's two routes, the app's one, and the start's and the save's own.
    try expectEqual(2, kind_points);
    try expectEqual(1, machine_points);
    try expectEqual(2, own_points);
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try text.writer.print("{f}", .{S.Point{ .kind_error = .{ .kind = .Doc, .@"error" = .Cancelled } }});
    try expectEqualStrings(".{ .kind_error = .{ .kind = .Doc, .@\"error\" = .Cancelled } }", text.written());
}

/// The app core: each call asks for one effect, and fails with the error it ended with.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
        };
        return switch (op) {
            .@"Op.Load" => .{ .Read = {} },
            .@"Op.OpenPage" => .{ .Page = {} },
            .@"Op.Save" => .{ .Write = {} },
        };
    }

    const Make = struct {
        /// Each call asks for one effect, so none is late for a step a call has left; and the
        /// world never changes.
        pub const never = [_]S.Point{ .{ .stale = .Read }, .{ .stale = .Page }, .{ .stale = .Write }, .changed };

        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

test "an exploration reaches each fallback where a call runs, and the dialog in a window alone" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    for (found.coverage.missed) |p| std.debug.print("missed: {f}\n", .{p});
    try expectEqual(0, found.coverage.missed.len);
    for ([_]S.Point{
        .{ .kind_error = .{ .kind = .Doc, .@"error" = .Cancelled } },
        .{ .kind_error = .{ .kind = .Doc, .@"error" = null } },
        .{ .machine_error = null },
        .{ .view = .ErrorDialog },
    }) |p| try expect(found.coverage.has(p));
}
