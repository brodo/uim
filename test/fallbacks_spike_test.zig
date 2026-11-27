//! The spike of error routes that fall back by where a call runs
//! (docs/adr/proposed/an-error-falls-back-to-the-routes-of-where-its-call-runs.md): an error an
//! operation routes itself takes its own route, and only an error it leaves to others takes the
//! routes of its window's kind, then the machine's. Followed so, the places a view is reached in,
//! the check that what runs in no window opens no view, and the points of the fallback routes are
//! worked out from the tables at compile time, allocating nothing.
//!
//! The machine compiles with the library as it is: its window's routes are copied into the
//! operation of a window that has none of its own, and the operation that runs in a window and in
//! none routes every error itself, to `.stay`, in a window too. The spike then reads the same tables
//! with the routes as the proposal has them, own routes alone on each operation, and the fallbacks
//! beside them, and holds what the library's `check.places` and a precise reading make of them.

const std = @import("std");
const uim = @import("uim");
const m = uim.machine;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The routes of a window an operation of one takes for want of its own, copied into it.
const window_errors: []const uim.def.ErrorRoute = &.{
    .{ .name = .Cancelled, .do = .stay, .quiet = true },
    .{ .name = .any, .do = .to(.ErrorDialog) },
};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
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
        // Of the app and of a window: in no window its error stays the app's, so it routes every
        // error to `.stay`, in a window too.
        .{
            .name = .@"Op.OpenPage",
            .then = .stay,
            .errors = &.{.{ .name = .any, .do = .stay }},
            .effects = &.{.Page},
        },
        // Of a window: its own route, then the window's.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .cancellable = true,
            .errors = &[_]uim.def.ErrorRoute{
                .{ .name = .@"Save.Conflict", .do = .to(.ConflictDialog) },
            } ++ window_errors,
            .effects = &.{.Write},
        },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Page }, .{ .name = .Write } },
};

pub const M = uim.Compiled(machine);
const t = M.machine;

const view_count = t.views.len;
const route_count = t.routes.len;
const error_count = @typeInfo(M.Error).@"enum".field_names.len;
const doc: usize = @backingInt(M.WindowKind.Doc);

fn opIndex(comptime op: M.Operation) usize {
    return @backingInt(op);
}

fn node(comptime v: M.View) usize {
    return @backingInt(v);
}

fn route(comptime err: ?M.Error, comptime target: m.Target, comptime quiet: bool) m.ErrorRoute {
    return .{ .@"error" = if (err) |e| @backingInt(e) else null, .target = target, .quiet = quiet };
}

const to_error_dialog: m.Target = .{ .view = @backingInt(M.View.ErrorDialog) };

/// The window's routes, as the proposal has them: of the kind, beside its `start`.
const doc_errors: []const m.ErrorRoute = &.{ route(.Cancelled, .stay, true), route(null, to_error_dialog, false) };

/// Where the routes of each place stand: each operation's own, the kinds', and the machine's.
const Routes = struct {
    own: [t.operations.len][]const m.ErrorRoute,
    kinds: [t.windows.len][]const m.ErrorRoute,
    machine: []const m.ErrorRoute,
};

/// The routes of the machine as it compiles, its copies of the window's routes taken off.
fn ownRoutes() [t.operations.len][]const m.ErrorRoute {
    var own: [t.operations.len][]const m.ErrorRoute = undefined;
    for (t.operations, &own) |o, *out| out.* = o.errors;
    own[opIndex(.@"Op.Save")] = t.operations[opIndex(.@"Op.Save")].errors[0..1];
    return own;
}

/// The tables with `routes` as the library reads them: the operations' own and the machine's.
fn tablesWith(comptime routes: Routes) m.Tables {
    var out = t;
    var ops = t.operations[0..t.operations.len].*;
    for (&ops, routes.own) |*o, own| o.errors = own;
    const done = ops;
    out.operations = &done;
    out.errors = routes.machine;
    return out;
}

/// Which route of which list takes the error `e` of `op` where its call runs: the first that names
/// it or is `.any`, of its own, then those of the kind (`kind`, null for no window), then the
/// machine's. The list is 0 for its own, 1 for the kind's and 2 for the machine's.
const Taken = struct { list: u2, place: usize };

fn takes(comptime routes: Routes, comptime op: usize, comptime kind: ?usize, comptime e: usize) ?Taken {
    const lists = [3][]const m.ErrorRoute{
        routes.own[op],
        if (kind) |k| routes.kinds[k] else &.{},
        routes.machine,
    };
    for (lists, 0..) |list, li| for (list, 0..) |r, ri| {
        if (r.@"error" == null or r.@"error".? == e) return .{ .list = li, .place = ri };
    };
    return null;
}

/// The error routes `op` takes where its call runs, each once: those some error of the machine
/// reaches, as `takes` picks them.
fn taken(comptime routes: Routes, comptime op: usize, comptime kind: ?usize) []const Taken {
    var out: []const Taken = &.{};
    for (0..error_count) |e| if (takes(routes, op, kind, e)) |x| {
        const seen = for (out) |y| {
            if (y.list == x.list and y.place == x.place) break true;
        } else false;
        if (!seen) out = out ++ .{x};
    };
    return out;
}

fn targetOf(comptime routes: Routes, comptime op: usize, comptime kind: ?usize, comptime x: Taken) m.Target {
    return switch (x.list) {
        0 => routes.own[op][x.place].target,
        1 => routes.kinds[kind.?][x.place].target,
        else => routes.machine[x.place].target,
    };
}

fn nodeOf(comptime target: m.Target) ?usize {
    return switch (target) {
        .view => |i| i,
        .route => |i| view_count + i,
        .operation => |i| view_count + route_count + i,
        .replace => |inner| nodeOf(inner.*),
        else => null,
    };
}

/// `check.places`, with an operation's error routes followed only where it takes them.
fn precisePlaces(comptime routes: Routes) [view_count + route_count + t.operations.len]uim.check.Places {
    @setEvalBranchQuota(10_000_000);
    const Hop = struct { target: m.Target, kind: ?usize };
    var out: [view_count + route_count + t.operations.len]uim.check.Places = @splat(.{});
    var todo: []const Hop = &.{.{ .target = t.start, .kind = null }};
    for (t.app) |info| todo = todo ++ .{Hop{ .target = info.def.do, .kind = null }};
    while (todo.len != 0) {
        const hop = todo[todo.len - 1];
        todo = todo[0 .. todo.len - 1];
        switch (hop.target) {
            .replace => |inner| todo = todo ++ .{Hop{ .target = inner.*, .kind = hop.kind }},
            .open, .open_each, .reopen, .reopen_with => |k| {
                todo = todo ++ .{Hop{ .target = t.windows[k].start, .kind = k }};
            },
            .open_at => |o| todo = todo ++ .{
                Hop{ .target = t.windows[o.kind].start, .kind = o.kind },
                Hop{ .target = o.target.*, .kind = o.kind },
            },
            .back, .home, .stay, .quit, .close => {},
            .view, .route, .operation => {
                const n = nodeOf(hop.target).?;
                const p = &out[n];
                if (hop.kind) |k| {
                    if (p.has(k)) continue;
                    p.kinds |= @as(u64, 1) << @intCast(k);
                } else {
                    if (p.none) continue;
                    p.none = true;
                }
                var next: []const m.Target = &.{};
                switch (hop.target) {
                    .view => |v| {
                        for (t.global) |g| if (uim.check.inherits(t.views[v], g)) {
                            next = next ++ .{g.do};
                        };
                        for (t.views[v].actions) |a| next = next ++ .{a.do};
                    },
                    .route => |r| next = next ++ t.routes[r].cases ++ .{t.routes[r].otherwise},
                    .operation => |op| {
                        next = next ++ .{t.operations[op].then};
                        for (taken(routes, op, hop.kind)) |x| next = next ++ .{targetOf(routes, op, hop.kind, x)};
                    },
                    else => unreachable,
                }
                for (next) |to| todo = todo ++ .{Hop{ .target = to, .kind = hop.kind }};
            },
        }
    }
    return out;
}

/// The first operation that, in no window, takes an error route to a view: what the checks
/// refuse, read where the operation takes the route. Null for none.
fn opensAViewInNoWindow(comptime routes: Routes) ?[]const u8 {
    const reached = precisePlaces(routes);
    for (t.operations, 0..) |o, op| if (reached[view_count + route_count + op].none) {
        for (taken(routes, op, null)) |x| switch (targetOf(routes, op, null, x)) {
            .view, .back, .home, .replace, .reopen, .reopen_with, .close => return o.name,
            else => {},
        };
    };
    return null;
}

/// The points of the routes a call falls back to: a route of a kind or of the machine, once per
/// place some operation reached there takes it.
fn fallbackPoints(comptime routes: Routes) usize {
    const reached = precisePlaces(routes);
    const Point = struct { kind: ?usize, x: Taken };
    var out: []const Point = &.{};
    for (0..t.operations.len) |op| {
        const at = reached[view_count + route_count + op];
        var places: []const ?usize = &.{};
        if (at.none) places = places ++ .{@as(?usize, null)};
        for (0..t.windows.len) |k| if (at.has(k)) {
            places = places ++ .{@as(?usize, k)};
        };
        for (places) |kind| for (taken(routes, op, kind)) |x| if (x.list != 0) {
            const point: Point = .{ .kind = if (x.list == 1) kind else null, .x = x };
            const seen = for (out) |y| {
                if (y.kind == point.kind and y.x.list == x.list and y.x.place == x.place) break true;
            } else false;
            if (!seen) out = out ++ .{point};
        };
    }
    return out.len;
}

/// The routes GitDesk's machine would write with the library as it is: the window's as the
/// machine's, and the start and the page routing every error themselves.
const as_machine: Routes = blk: {
    var own = ownRoutes();
    _ = &own;
    break :blk .{ .own = own, .kinds = .{&.{}}, .machine = doc_errors };
};

/// The routes as the proposal has them: the window's as the kind's, the app's as the machine's,
/// and the page routing nothing itself.
const by_place: Routes = blk: {
    var own = ownRoutes();
    own[opIndex(.@"Op.OpenPage")] = &.{};
    break :blk .{ .own = own, .kinds = .{doc_errors}, .machine = &.{route(null, .stay, false)} };
};

test "the library follows the machine's routes from an operation that routes every error itself" {
    // The start routes every error to its window; the library reaches the error dialog in no
    // window all the same, from the start and from the page, so the checks refuse the machine.
    const library = comptime uim.check.places(&tablesWith(as_machine));
    try expect(library[node(.ErrorDialog)].none);
}

test "followed only where an operation leaves an error to them, the machine's routes open no view in no window" {
    const precise = comptime precisePlaces(as_machine);
    try expect(!precise[node(.ErrorDialog)].none);
    try expect(precise[node(.ErrorDialog)].has(doc));
    try expectEqual(null, comptime opensAViewInNoWindow(as_machine));
    // The start takes its own route alone; the save its own, then the machine's two.
    try expectEqual(1, comptime taken(as_machine, opIndex(.@"Op.Load"), null).len);
    try expectEqual(3, comptime taken(as_machine, opIndex(.@"Op.Save"), doc).len);
}

test "an operation of a window and of the app falls back to the routes of where its call runs" {
    const precise = comptime precisePlaces(by_place);
    const page = comptime opIndex(.@"Op.OpenPage");
    // In no window the page's error stays the app's; in a window it opens the error dialog.
    const in_none = comptime taken(by_place, page, null);
    try expectEqual(1, in_none.len);
    try expectEqual(2, in_none[0].list);
    try expect(comptime targetOf(by_place, page, null, in_none[0]) == .stay);
    const in_doc = comptime taken(by_place, page, doc);
    try expectEqual(2, in_doc.len);
    inline for (in_doc) |x| try expectEqual(1, x.list);
    try expect(comptime targetOf(by_place, page, doc, .{ .list = 1, .place = 1 }) == .view);
    try expect(!precise[node(.ErrorDialog)].none);
    try expectEqual(null, comptime opensAViewInNoWindow(by_place));
    // Without the kind's routes, the page's error goes to the machine's, which open the dialog in no
    // window: refused, by the operation and where it runs.
    const no_kinds: Routes = comptime .{ .own = by_place.own, .kinds = .{&.{}}, .machine = doc_errors };
    try expectEqualStrings("Op.OpenPage", comptime opensAViewInNoWindow(no_kinds).?);
}

test "an error an operation names is never its fallback's, and its own .any leaves none" {
    const save = comptime opIndex(.@"Op.Save");
    const conflict: usize = comptime @backingInt(M.Error.@"Save.Conflict");
    const cancelled: usize = comptime @backingInt(M.Error.Cancelled);
    const internal: usize = comptime @backingInt(M.Error.Internal);
    try expectEqual(Taken{ .list = 0, .place = 0 }, comptime takes(by_place, save, doc, conflict).?);
    try expectEqual(Taken{ .list = 1, .place = 0 }, comptime takes(by_place, save, doc, cancelled).?);
    try expectEqual(Taken{ .list = 1, .place = 1 }, comptime takes(by_place, save, doc, internal).?);
    const load = comptime opIndex(.@"Op.Load");
    inline for (0..error_count) |e| try expectEqual(0, (comptime takes(by_place, load, null, e)).?.list);
}

test "a fallback route is a point once per place, not once per operation that copies it" {
    // The machine as it compiles: each copy is a route of its operation, a point of its own.
    var copies: usize = 0;
    for (t.operations) |o| copies += o.errors.len;
    try expectEqual(5, copies);
    // By place: the window's two routes and the app's one, each once.
    try expectEqual(3, comptime fallbackPoints(by_place));
    try expectEqual(2, comptime fallbackPoints(as_machine));
}
