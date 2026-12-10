//! `.over(.View, target)`: a target that shows a view and then goes on at a second target in the
//! same window and message, the view on top. A small eBook reader with three main views,
//! `LibraryView`, `BookView` and `ShelfView`, which holds the shelf it shows; a popover
//! `SearchPopover`, which `Search.Route` opens over the library where it holds a book and which
//! `requires` the library to be indexed; a popover `ShelfSearch` of the shelf; a foldout
//! `SortFoldout`; and operations that go on at an `.over` as their `then` and as an error route.
//!
//! - The second target compiles held by a pointer in an action's `do`, a route's case, an
//!   operation's `then` and an error route.
//! - The runtime shows the view, then places the second target with that view on top: one
//!   message, one shown event; a foldout opened over a main view the same action shows stays.
//! - Both views take their params from the one context.
//! - A route as the second target reads the view now on top, and `.stay`s where no case holds.
//! - As the `then` of a concurrent operation it is placed when the call is made; of a blocking
//!   one, when the call ends, and not where it fails; as an error route, with the error shown.
//! - The checks refuse a second target that undoes the first, through routes and operations, and
//!   a way that leaves a param of either view unsupplied.
//! - The listing of the stacks holds those an `.over` makes; a simulation reaches what the second
//!   target shows and finds nothing broken.
//! - A log of a session replays to the same events.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct { books: u8 = 0, indexed: bool = true };
pub const Shelf = struct { shelf: u8 };

pub const holds = struct {
    pub fn hasBooks(books: u8) bool {
        return books > 0;
    }
    /// Reads the view on top: the library, which the `.over` showed, not the view the action
    /// was sent in.
    pub fn searchable(books: u8, top: anytype) bool {
        return books > 0 and top == .LibraryView;
    }
    pub fn indexed(is: bool) bool {
        return is;
    }
};

const conditions: []const uim.def.Condition = &.{
    .{ .name = .hasBooks, .reads = &.{.state(.books)} },
    .{ .name = .searchable, .reads = &.{ .state(.books), .view } },
    .{ .name = .indexed, .reads = &.{.state(.indexed)} },
};

/// Search, given anywhere: the library, with the search over it where it holds a book.
const search_over_library: uim.def.Target = .over(.LibraryView, .to(.@"Search.Route"));

pub const machine: uim.Machine = .{
    .start = .to(.BookView),
    .state = State,
    .conditions = conditions,
    .holds = holds,
    .views = &.{
        .{
            .name = .BookView,
            .kind = .main,
            .actions = &.{
                // An action's `do`.
                .{ .name = .@"library.search", .do = search_over_library },
                // A route's case.
                .{ .name = .@"library.go", .do = .to(.@"Go.Route") },
                // An operation's `then`: concurrent and blocking.
                .{ .name = .@"library.open", .do = .to(.@"Op.OpenLibrary") },
                .{ .name = .@"library.load", .do = .to(.@"Op.LoadLibrary") },
                // An error route.
                .{ .name = .@"library.fail", .do = .to(.@"Op.FailLibrary") },
                // A foldout over the main view the same action shows.
                .{ .name = .@"library.sort", .do = .over(.LibraryView, .to(.SortFoldout)) },
                // Two views with params, each taking its own from the one context.
                .{ .name = .@"shelf.search", .do = .over(.ShelfView, .to(.ShelfSearch)), .payload = Shelf },
                // The route an `.over` goes on at, reached over the book: the listing of the stacks
                // tells the two stacks of one depth apart.
                .{ .name = .find, .do = .to(.@"Search.Route") },
            },
        },
        .{ .name = .LibraryView, .kind = .main, .actions = &.{
            .{ .name = .read, .do = .to(.BookView) },
            .{ .name = .search, .do = .to(.@"Search.Route") },
        } },
        .{
            .name = .ShelfView,
            .kind = .main,
            .params = Shelf,
            .actions = &.{.{ .name = .read, .do = .to(.BookView) }},
        },
        .{
            .name = .ShelfSearch,
            .kind = .popover,
            .params = Shelf,
            .actions = &.{.{ .name = .dismiss, .do = .back }},
        },
        .{
            .name = .SearchPopover,
            .kind = .popover,
            .requires = .{ .holds = .indexed, .otherwise = .back },
            .actions = &.{.{ .name = .dismiss, .do = .back }},
        },
        .{ .name = .SortFoldout, .kind = .foldout, .actions = &.{.{ .name = .dismiss, .do = .back }} },
    },
    .routes = &.{
        .{ .name = .@"Search.Route", .cases = &.{
            .{ .when = .searchable, .do = .to(.SearchPopover) },
        }, .otherwise = .stay },
        .{ .name = .@"Go.Route", .cases = &.{
            .{ .when = .hasBooks, .do = search_over_library },
        }, .otherwise = .stay },
    },
    .operations = &.{
        .{ .name = .@"Op.OpenLibrary", .mode = .concurrent, .then = search_over_library, .effects = &.{.Work} },
        .{
            .name = .@"Op.LoadLibrary",
            .then = search_over_library,
            .effects = &.{.Work},
            .errors = &.{.{ .name = .any, .do = .stay }},
        },
        .{
            .name = .@"Op.FailLibrary",
            .then = .stay,
            .effects = &.{.Work},
            .errors = &.{.{ .name = .any, .do = search_over_library }},
        },
    },
    .effects = &.{.{ .name = .Work }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const Log = uim.MessageLog(M);
const queries = @import("queries.zig");
const shownOf = queries.shown;
const Q = queries.Of(M);

/// What the app core heard of the views, in order: a view opened or closed.
const Heard = union(enum) { open: M.View, close: M.View };

const Core = struct {
    books: u8 = 0,
    indexed: bool = true,
    heard: [16]Heard = undefined,
    heard_len: usize = 0,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .books = c.books, .indexed = c.indexed };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .Work;
        return switch (l.Work) {
            .result => .done,
            .failure => |e| .{ .fail = e },
        };
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        c.hear(.{ .open = view });
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        c.hear(.{ .close = view });
    }

    fn hear(c: *Core, h: Heard) void {
        if (c.heard_len < c.heard.len) c.heard[c.heard_len] = h;
        c.heard_len += 1;
    }

    fn forget(c: *Core) void {
        c.heard_len = 0;
    }

    fn expectHeard(c: *const Core, expected: []const Heard) !void {
        try expectEqual(expected.len, c.heard_len);
        for (expected, c.heard[0..expected.len]) |e, h| try expectEqual(e, h);
    }
};

fn expectStack(shown: *const One.Shown, views: []const M.View) !void {
    try expectEqual(views.len, shown.stack.len);
    for (views, shown.stack) |v, entry| try expectEqual(v, entry.view);
}

fn started(core: *Core) !One {
    const rt = One.create(gpa, .of(core));
    try expectStack(try shownOf(rt.start()), &.{.BookView});
    core.forget();
    return rt;
}

// ---- the second target at compile time ----

test "the second target is held by a pointer in an action's do, a route's case, a then and an error route" {
    const t = M.machine;
    const book = t.views[@backingInt(M.View.BookView)];
    const search_route: uim.machine.Target = .{ .route = @backingInt(M.Route.@"Search.Route") };
    const library = @backingInt(M.View.LibraryView);
    const over_of = struct {
        fn expectOver(target: uim.machine.Target, view: uim.machine.Index, inner: uim.machine.Target) !void {
            try expect(target == .over);
            try expectEqual(view, target.over.view);
            try expectEqual(inner, target.over.target.*);
        }
    };
    try over_of.expectOver(book.actions[0].do, library, search_route);
    try over_of.expectOver(t.routes[@backingInt(M.Route.@"Go.Route")].cases[0], library, search_route);
    try over_of.expectOver(t.operations[@backingInt(M.Operation.@"Op.OpenLibrary")].then, library, search_route);
    try over_of.expectOver(t.operations[@backingInt(M.Operation.@"Op.LoadLibrary")].then, library, search_route);
    const fail = t.operations[@backingInt(M.Operation.@"Op.FailLibrary")];
    try over_of.expectOver(fail.errors[0].target, library, search_route);
    try over_of.expectOver(book.actions[5].do, library, .{ .view = @backingInt(M.View.SortFoldout) });
    try expectEqual(null, M.problem);
}

test "the compile step walks the second target, with the view of the .over on top" {
    // The case of `Search.Route` reads the view on top: reached from `BookView` through the
    // `.over`, it is taken with `LibraryView` on top, which `BookView` alone would never take.
    const R = M.conditions;
    const from_book = comptime R.actionArrival(.BookView, 0);
    try expectEqual(M.View.BookView, from_book.view.?);
    const case_taken = comptime blk: {
        const ways = R.waysFrom(M.machine.views[@backingInt(M.View.BookView)].actions[0].do, from_book);
        for (ways) |w| if (w.route == .@"Search.Route" and w.case == 0) break :blk true;
        break :blk false;
    };
    try expect(case_taken);
    try expect(R.ways_taken[@backingInt(M.Route.@"Search.Route")][0]);
}

// ---- the runtime's order of placing ----

test "from the book, the action shows the library and opens the search over it in one message" {
    var core: Core = .{ .books = 2 };
    const rt = try started(&core);
    defer rt.destroy();
    const shown = try shownOf(rt.send(.@"library.search", {}, null));
    try expectStack(shown, &.{ .LibraryView, .SearchPopover });
    // The book's view closes before the library opens, and the search opens over it.
    try core.expectHeard(&.{ .{ .close = .BookView }, .{ .open = .LibraryView }, .{ .open = .SearchPopover } });
}

test "a foldout opened over a main view the same action shows stays open" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    const shown = try shownOf(rt.send(.@"library.sort", {}, null));
    try expectStack(shown, &.{ .LibraryView, .SortFoldout });
    try expect(rt.isAvailable(.dismiss));
}

test "a view opened over the first whose requires fails is left before the shown event" {
    var core: Core = .{ .books = 2, .indexed = false };
    const rt = try started(&core);
    defer rt.destroy();
    const shown = try shownOf(rt.send(.@"library.search", {}, null));
    try expectStack(shown, &.{.LibraryView});
    try core.expectHeard(&.{
        .{ .close = .BookView },
        .{ .open = .LibraryView },
        .{ .open = .SearchPopover },
        .{ .close = .SearchPopover },
    });
}

test "each view takes its params from the one context" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    const shown = try shownOf(rt.send(.@"shelf.search", .{ .shelf = 3 }, null));
    try expectStack(shown, &.{ .ShelfView, .ShelfSearch });
    try expectEqual(Shelf{ .shelf = 3 }, shown.stack[0].paramsOf(.ShelfView).?);
    try expectEqual(Shelf{ .shelf = 3 }, shown.stack[1].paramsOf(.ShelfSearch).?);
}

// ---- a route as the second target ----

test "the route reads the view now on top, and stays where no case holds" {
    var core: Core = .{};
    const rt = try started(&core);
    defer rt.destroy();
    // The library is empty: the route stays, and the library shows alone.
    try expectStack(try shownOf(rt.send(.@"library.search", {}, null)), &.{.LibraryView});
    _ = rt.send(.read, {}, null);
    // A route's case that is an `.over`.
    core.books = 1;
    try expectStack(try shownOf(rt.send(.@"library.go", {}, null)), &.{ .LibraryView, .SearchPopover });
}

// ---- through a call ----

test "as the then of a concurrent operation, both views show when the call is made" {
    var core: Core = .{ .books = 1 };
    const rt = try started(&core);
    defer rt.destroy();
    const shown = try shownOf(rt.send(.@"library.open", {}, null));
    try expectStack(shown, &.{ .LibraryView, .SearchPopover });
    const call = try Q.startedOf(rt.inner, .@"Op.OpenLibrary");
    try expect(rt.isInFlight(call.call.id));
    // The call ends later and changes no view.
    try expectStack(try shownOf(Q.done(rt, call)), &.{ .LibraryView, .SearchPopover });
}

test "as the then of a blocking operation, when the call ends, and not where it fails" {
    var core: Core = .{ .books = 1 };
    const rt = try started(&core);
    defer rt.destroy();
    try expectStack(try shownOf(rt.send(.@"library.load", {}, null)), &.{.BookView});
    const call = try Q.startedOf(rt.inner, .@"Op.LoadLibrary");
    try expectStack(try shownOf(Q.done(rt, call)), &.{ .LibraryView, .SearchPopover });

    _ = rt.send(.dismiss, {}, null);
    _ = rt.send(.read, {}, null);
    _ = rt.send(.@"library.load", {}, null);
    const failing = try Q.startedOf(rt.inner, .@"Op.LoadLibrary");
    const failed = try shownOf(rt.resolve(failing.call.id, failing.step, .{
        .failure = .{ .name = .Internal, .cause = "the library can't be read" },
    }));
    try expectStack(failed, &.{.BookView});
    try expect(failed.@"error" != null);
}

test "as an error route, the library shows with the search over it and the error shown" {
    var core: Core = .{ .books = 1 };
    const rt = try started(&core);
    defer rt.destroy();
    _ = rt.send(.@"library.fail", {}, null);
    const call = try Q.startedOf(rt.inner, .@"Op.FailLibrary");
    const failed = try shownOf(rt.resolve(call.call.id, call.step, .{
        .failure = .{ .name = .Internal, .cause = "the library can't be read" },
    }));
    try expectStack(failed, &.{ .LibraryView, .SearchPopover });
    // The error is shown with what the route showed.
    try expectEqual(.Internal, failed.@"error".?.name);
    try expectEqualStrings("the library can't be read", failed.@"error".?.cause);
}

// ---- the log and the replay ----

test "a log of a session with .over replays to the same events" {
    var core: Core = .{ .books = 1 };
    var written: std.Io.Writer.Allocating = .init(gpa);
    defer written.deinit();
    var log: Log = .init(&written.writer, {}, null);
    const inner = Rt.create(gpa, .of(&core));
    defer inner.destroy();
    inner.recorder = log.recorder();
    const rt: One = .of(inner);
    _ = rt.start();
    _ = rt.send(.@"library.search", {}, null);
    _ = rt.send(.dismiss, {}, null);
    _ = rt.send(.read, {}, null);
    _ = rt.send(.@"library.load", {}, null);
    _ = Q.done(rt, try Q.startedOf(inner, .@"Op.LoadLibrary"));
    _ = rt.send(.dismiss, {}, null);
    _ = rt.send(.read, {}, null);
    _ = rt.send(.@"library.open", {}, null);
    _ = Q.done(rt, try Q.startedOf(inner, .@"Op.OpenLibrary"));

    var reader = try Log.Reader.init(gpa, written.written());
    defer reader.deinit();
    var again: Core = .{ .books = 1 };
    const copy = Rt.create(gpa, .of(&again));
    defer copy.destroy();
    var replaying = try reader.replaying(copy);
    var count: usize = 0;
    while (try replaying.next()) |x| {
        count += 1;
        if (x.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ x.index, part, x.text });
            return error.ReplayDiffers;
        }
    }
    // The start and the nine messages after it.
    try expectEqual(10, count);
}

// ---- the checks ----

/// A machine whose `Home` sends `go` to `.over(.Library, second)`, with a window kind so that
/// the targets of the windows compile. Every view and route is reached from `Home`.
fn checked(comptime second: uim.def.Target, comptime then: ?uim.def.Target) ?[]const u8 {
    const close: uim.def.Action = .{ .name = .dismiss, .do = .back };
    const m: uim.Machine = .{
        .start = .open(.Reader),
        .state = State,
        .conditions = conditions,
        .holds = holds,
        .windows = &.{.{ .name = .Reader, .start = .to(.Home) }},
        .global = &.{.{ .name = .close, .do = .close }},
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{
                .{ .name = .go, .do = .over(.Library, second), .then = then },
                .{ .name = .sort, .do = .to(.Sort) },
                .{ .name = .ask, .do = .to(.Ask) },
                .{ .name = .route, .do = .to(.@"Home.Route") },
                .{ .name = .run, .do = .to(.@"Op.Run") },
                .{ .name = .load, .do = .to(.@"Op.Load") },
            } },
            .{ .name = .Library, .kind = .main, .actions = &.{.{ .name = .home, .do = .to(.Home) }} },
            .{ .name = .Sort, .kind = .foldout, .actions = &.{close} },
            .{ .name = .Ask, .kind = .dialog, .actions = &.{close} },
        },
        .routes = &.{.{ .name = .@"Home.Route", .cases = &.{
            .{ .when = .hasBooks, .do = .to(.Sort) },
        }, .otherwise = .home }},
        .operations = &.{
            .{ .name = .@"Op.Run", .mode = .concurrent, .then = .back },
            .{ .name = .@"Op.Load", .then = .home, .effects = &.{.Work} },
        },
        .effects = &.{.{ .name = .Work }},
        .errors = &.{.{ .name = .any, .do = .stay }},
    };
    return uim.Compiled(m).problem;
}

fn expectRefused(comptime second: uim.def.Target, comptime reaches: []const u8) !void {
    const problem = comptime checked(second, null);
    const expected = "views.Home.actions.go: the target it goes on at over Library reaches " ++ reaches ++
        ", which undoes the view it shows";
    try expectEqualStrings(expected, problem orelse "no problem");
}

test "the checks take a second target that keeps the first" {
    try expectEqual(null, comptime checked(.stay, null));
    try expectEqual(null, comptime checked(.to(.Sort), null));
    try expectEqual(null, comptime checked(.to(.Ask), null));
}

test "the checks refuse a second target that undoes the first, by its own form" {
    try expectRefused(.back, ".back");
    try expectRefused(.home, ".home");
    try expectRefused(.quit, ".quit");
    try expectRefused(.close, ".close");
    try expectRefused(.replace(.Sort), ".replace");
    try expectRefused(.to(.Home), "the main view Home");
    try expectRefused(.open(.Reader), "a target of the windows");
    try expectRefused(.openAt(.Reader, .to(.Home)), "a target of the windows");
    try expectRefused(.reopen(.Reader), "a target of the windows");
}

test "the checks refuse a second target that undoes the first through a route or an operation" {
    // A route whose otherwise goes home.
    try expectRefused(.to(.@"Home.Route"), ".home");
    // A concurrent operation whose then goes back, in the same message.
    try expectRefused(.to(.@"Op.Run"), ".back");
    // A blocking operation whose then goes home, once its call ends.
    try expectRefused(.to(.@"Op.Load"), ".home");
    // An action whose `do` is an `.over` takes no `then`, which would replace that of the
    // operation it goes on at: the check that a `then` needs a `do` that is an operation holds.
    try expectEqualStrings(
        "views.Home.actions.go: \"then\" needs a \"do\" that is an operation",
        comptime checked(.to(.@"Op.Run"), .stay).?,
    );
}

test "the checks refuse a view over the first that its kind closes" {
    // A dialog over the foldout closes it: an `.over` of the foldout `Sort`, nested.
    try expectRefused(.over(.Sort, .to(.Ask)), "the dialog view Ask");
}

/// The problem of a machine whose `Home` sends `go`, with no payload, to `do`: the main view
/// `Shelf` and the popover `ShelfPop` each require the param `shelf`, the main view `Library` none.
fn paramsChecked(comptime do: uim.def.Target) ?[]const u8 {
    const close: uim.def.Action = .{ .name = .dismiss, .do = .back };
    const m: uim.Machine = .{
        .start = .to(.Home),
        .state = State,
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{
                .{ .name = .go, .do = do },
                .{ .name = .shelf, .do = .over(.Shelf, .to(.ShelfPop)), .payload = Shelf },
                .{ .name = .library, .do = .to(.Library) },
            } },
            .{ .name = .Library, .kind = .main, .actions = &.{.{ .name = .home, .do = .to(.Home) }} },
            .{ .name = .Shelf, .kind = .main, .params = Shelf, .actions = &.{.{ .name = .home, .do = .to(.Home) }} },
            .{ .name = .ShelfPop, .kind = .popover, .params = Shelf, .actions = &.{close} },
        },
    };
    return uim.Compiled(m).problem;
}

test "the checks hold each view of an .over to the params it requires" {
    try expectEqualStrings(
        "views.Home.actions.go: reaches Shelf without its required params: shelf",
        comptime paramsChecked(.over(.Shelf, .stay)).?,
    );
    try expectEqualStrings(
        "views.Home.actions.go: reaches ShelfPop without its required params: shelf",
        comptime paramsChecked(.over(.Library, .to(.ShelfPop))).?,
    );
    try expectEqual(null, comptime paramsChecked(.over(.Library, .stay)));
}

// ---- the stacks and the simulation ----

test "the listing of the stacks holds those an .over makes, and they are bounded" {
    try uim.stacks.expectBounded(M);
    const listed = uim.stacks.listing(M, .{});
    const v = struct {
        fn of(comptime view: M.View) u16 {
            return @backingInt(view);
        }
    };
    try expect(listed.holds(0, &.{ v.of(.LibraryView), v.of(.SearchPopover) }));
    try expect(listed.holds(0, &.{ v.of(.LibraryView), v.of(.SortFoldout) }));
    try expect(listed.holds(0, &.{ v.of(.ShelfView), v.of(.ShelfSearch) }));
    // The route an `.over` goes on at over the library, reached over the book too, from the same
    // state with a stack of the same depth.
    try expect(listed.holds(0, &.{ v.of(.BookView), v.of(.SearchPopover) }));
}

const S = uim.sim.Simulation(M);
const Made = @import("made.zig").Made;

/// The app core as the simulator's world: each call done adds a book, of three at most, and
/// indexes the library or leaves it to be indexed, in turn.
const Simulated = struct {
    core: Core = .{},

    pub const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Simulated) {
            return .create(a, .{});
        }
    };

    pub fn execute(_: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {}

    pub fn state(s: *const Simulated, a: Allocator, running: []const Rt.Running) State {
        return s.core.state(a, running);
    }

    pub fn step(
        s: *Simulated,
        a: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        const next = s.core.step(a, op, call, last);
        if (next == .done) {
            s.core.books = (s.core.books + 1) % 3;
            s.core.indexed = !s.core.indexed;
        }
        return next;
    }
};

test "a simulation reaches what the second target shows, and every session keeps every invariant" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Simulated.Make = .{};
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    const wanted = [_]S.Point{
        .{ .view = .SortFoldout },
        .{ .view = .ShelfSearch },
        .{ .case = .{ .route = .@"Search.Route", .case = 0 } },
        .{ .otherwise = .@"Search.Route" },
    };
    for (wanted) |w| {
        for (found.coverage.reached) |r| {
            if (uim.typed.eql(r.point, w)) break;
        } else {
            std.debug.print("not reached: {any}\n", .{w});
            return error.TestExpectedReached;
        }
    }
}
