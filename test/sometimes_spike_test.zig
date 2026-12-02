//! A spike: how a pure app core states that something is sometimes so, which a simulation counts
//! as a point that some seed must reach, and which costs nothing outside a test, with no variable
//! of its process that it reads. Three ways, each on the same machine and the same app core:
//!
//! - **Handed**: the app core is handed a value it states through, which every function between a
//!   hook and the one that states takes as a parameter. Here the maker hands it; in the library
//!   the runtime would, beside the arena of each hook.
//! - **Table**: a table made at compile time from the names, kept in a variable of the thread,
//!   which a function anywhere writes, and the simulation takes after each message.
//! - **Installed**: the same call as the table's, but the record is the runtime's: the runtime puts
//!   a pointer to it in a variable of the thread for the time of each hook, and back after. Here
//!   the hooks do it themselves, as the runtime would around every hook it calls.
//!
//! The app core shows the pages of its rows, four to a page, and three rows come each time the
//! detail opens. It states, three calls down from `viewModel`, that the rows are sometimes on more
//! than one page (`many_pages`) and on more than a thousand (`thousand_pages`), which no session of
//! sixty messages reaches; and in `onOpen` that the detail sometimes opens again (`opened_again`).
//! The world's `check`, run after each event, takes what was stated as the simulator would, and
//! the core adds what its session reached to what every seed reached as it is destroyed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// What the app core states is sometimes so, by name. In the library the machine would declare
/// them, so that the simulation lists them at compile time as it lists its points.
pub const Sometimes = enum { many_pages, opened_again, thousand_pages };
const Hits = std.EnumSet(Sometimes);

/// The value an app core states through, handed down to each function that states.
fn Handed(comptime Names: type, comptime on: bool) type {
    return struct {
        const H = @This();
        hits: if (on) ?*std.EnumSet(Names) else void = if (on) null else {},

        pub inline fn sometimes(h: H, comptime name: Names, so: bool) void {
            if (comptime !on) return;
            if (so) if (h.hits) |hits| hits.insert(name);
        }
    };
}

/// A table of the names, made at compile time, in a variable of the thread.
fn Table(comptime Names: type, comptime on: bool) type {
    return struct {
        threadlocal var hits: std.EnumSet(Names) = .empty;

        pub inline fn sometimes(comptime name: Names, so: bool) void {
            if (comptime !on) return;
            if (so) hits.insert(name);
        }

        /// What was stated on this thread since the last time it was taken.
        pub fn take() std.EnumSet(Names) {
            defer hits = .empty;
            return hits;
        }
    };
}

/// The record of a runtime, which it installs in a variable of the thread for the time of a hook.
fn Installed(comptime Names: type, comptime on: bool) type {
    return struct {
        threadlocal var current: ?*std.EnumSet(Names) = null;

        pub inline fn sometimes(comptime name: Names, so: bool) void {
            if (comptime !on) return;
            if (so) if (current) |hits| hits.insert(name);
        }

        /// Installs `hits`, and returns what was installed before, which `leave` puts back.
        pub fn enter(hits: *std.EnumSet(Names)) ?*std.EnumSet(Names) {
            defer current = hits;
            return current;
        }

        pub fn leave(before: ?*std.EnumSet(Names)) void {
            current = before;
        }
    };
}

pub const HomeModel = struct { pages: u32 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .view_model = HomeModel,
            .actions = &.{.{ .name = .look, .do = .to(.Detail) }},
        },
        .{ .name = .Detail, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;
const One = @import("one_window.zig").OneWindow(M);
const Params = M.ViewParamsOf;

const per_page = 4;

/// What every app core below holds beside its way: its rows, what its session reached, and what
/// every seed reached, which it adds to as it is destroyed.
const Rows = struct {
    rows: u32 = 0,
    opened: u32 = 0,
    reached: Hits = .empty,
    every_seed: *Hits,
};

const HandedCore = struct {
    const Reach = Handed(Sometimes, true);

    gpa: Allocator,
    rows: Rows,
    /// What the hooks stated since the last event.
    stated: *Hits,
    reach: Reach,

    const Make = struct {
        every_seed: *Hits,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, HandedCore) {
            const stated = try a.create(Hits);
            stated.* = .empty;
            return .create(a, .{
                .gpa = a,
                .rows = .{ .every_seed = mk.every_seed },
                .stated = stated,
                .reach = .{ .hits = stated },
            });
        }
    };

    pub fn deinit(c: *HandedCore) void {
        c.rows.every_seed.setUnion(c.rows.reached);
        c.gpa.destroy(c.stated);
    }

    pub fn state(_: *const HandedCore, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(c: *HandedCore, comptime view: M.View, _: M.WindowRef, _: Params(view), _: M.ErrorHeld(view)) void {
        if (view != .Detail) return;
        c.rows.opened += 1;
        c.rows.rows += 3;
        c.reach.sometimes(.opened_again, c.rows.opened > 1);
    }

    pub fn viewModel(
        c: *const HandedCore,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime view != .Home) return {};
        return homeModel(c.rows.rows, c.reach);
    }

    fn homeModel(rows: u32, reach: Reach) HomeModel {
        return .{ .pages = pageCount(rows, reach) };
    }

    fn pageCount(rows: u32, reach: Reach) u32 {
        return pagesOf(rows, per_page, reach);
    }

    fn pagesOf(rows: u32, per: u32, reach: Reach) u32 {
        const pages = std.math.divCeil(u32, rows, per) catch unreachable;
        reach.sometimes(.many_pages, pages > 1);
        reach.sometimes(.thousand_pages, pages > 1000);
        return pages;
    }

    pub fn check(c: *HandedCore, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {
        c.rows.reached.setUnion(c.stated.*);
        c.stated.* = .empty;
    }
};

const TableCore = struct {
    const Reach = Table(Sometimes, true);

    rows: Rows,

    const Make = struct {
        every_seed: *Hits,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, TableCore) {
            // What a session before left on the thread is not this one's.
            _ = Reach.take();
            return .create(a, .{ .rows = .{ .every_seed = mk.every_seed } });
        }
    };

    pub fn deinit(c: *TableCore) void {
        c.rows.every_seed.setUnion(c.rows.reached);
    }

    pub fn state(_: *const TableCore, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(c: *TableCore, comptime view: M.View, _: M.WindowRef, _: Params(view), _: M.ErrorHeld(view)) void {
        if (view != .Detail) return;
        c.rows.opened += 1;
        c.rows.rows += 3;
        Reach.sometimes(.opened_again, c.rows.opened > 1);
    }

    pub fn viewModel(
        c: *const TableCore,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime view != .Home) return {};
        return homeModel(c.rows.rows);
    }

    fn homeModel(rows: u32) HomeModel {
        return .{ .pages = pageCount(rows) };
    }

    fn pageCount(rows: u32) u32 {
        return pagesOf(rows, per_page);
    }

    fn pagesOf(rows: u32, per: u32) u32 {
        const pages = std.math.divCeil(u32, rows, per) catch unreachable;
        Reach.sometimes(.many_pages, pages > 1);
        Reach.sometimes(.thousand_pages, pages > 1000);
        return pages;
    }

    pub fn check(c: *TableCore, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {
        c.rows.reached.setUnion(Reach.take());
    }
};

const InstalledCore = struct {
    const Reach = Installed(Sometimes, true);

    gpa: Allocator,
    rows: Rows,
    /// The runtime's record: what its hooks stated since the last event.
    stated: *Hits,

    const Make = struct {
        every_seed: *Hits,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, InstalledCore) {
            return .create(a, try .init(a, mk.every_seed));
        }
    };

    fn init(a: Allocator, every_seed: *Hits) !InstalledCore {
        const stated = try a.create(Hits);
        stated.* = .empty;
        return .{ .gpa = a, .rows = .{ .every_seed = every_seed }, .stated = stated };
    }

    pub fn deinit(c: *InstalledCore) void {
        c.rows.every_seed.setUnion(c.rows.reached);
        c.gpa.destroy(c.stated);
    }

    pub fn state(_: *const InstalledCore, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(
        c: *InstalledCore,
        comptime view: M.View,
        _: M.WindowRef,
        _: Params(view),
        _: M.ErrorHeld(view),
    ) void {
        // What the runtime does around each hook.
        const before = Reach.enter(c.stated);
        defer Reach.leave(before);

        if (view != .Detail) return;
        c.rows.opened += 1;
        c.rows.rows += 3;
        Reach.sometimes(.opened_again, c.rows.opened > 1);
    }

    pub fn viewModel(
        c: *const InstalledCore,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        const before = Reach.enter(c.stated);
        defer Reach.leave(before);

        if (comptime view != .Home) return {};
        return homeModel(c.rows.rows);
    }

    fn homeModel(rows: u32) HomeModel {
        return .{ .pages = pageCount(rows) };
    }

    fn pageCount(rows: u32) u32 {
        return pagesOf(rows, per_page);
    }

    fn pagesOf(rows: u32, per: u32) u32 {
        const pages = std.math.divCeil(u32, rows, per) catch unreachable;
        Reach.sometimes(.many_pages, pages > 1);
        Reach.sometimes(.thousand_pages, pages > 1000);
        return pages;
    }

    pub fn check(c: *InstalledCore, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {
        c.rows.reached.setUnion(c.stated.*);
        c.stated.* = .empty;
    }
};

/// Runs a session of each of eight seeds, on a scheduler or through a host on real threads, where
/// the hooks and `check` run on the host's core thread, and returns what some seed reached.
fn reachedBySeeds(comptime Core: type, threads: bool) !Hits {
    var every_seed: Hits = .empty;
    const mk: Core.Make = .{ .every_seed = &every_seed };
    for (0..8) |seed| {
        const found = if (threads)
            try S.simulateHosted(gpa, std.testing.io, &mk, seed, 60)
        else
            try S.simulateScheduled(gpa, &mk, seed, 60);
        if (found) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
    }
    return every_seed;
}

/// Writes what no seed reached, a line each, as a simulation fails with it.
fn writeMissed(w: *std.Io.Writer, reached: Hits) !void {
    var missed = reached.complement().iterator();
    while (missed.next()) |name| try w.print("sometimes {s}: no seed reached it\n", .{@tagName(name)});
}

fn expectOnlyThousandMissed(reached: Hits) !void {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeMissed(&out.writer, reached);
    try expectEqualStrings("sometimes thousand_pages: no seed reached it\n", out.written());
}

fn expectEachWay(comptime Core: type) !void {
    try expectOnlyThousandMissed(try reachedBySeeds(Core, true));
    if (uim.sim.Scheduled.supported) try expectOnlyThousandMissed(try reachedBySeeds(Core, false));
}

test "handed: what a helper three calls down states is counted, and what no seed reaches is named" {
    try expectEachWay(HandedCore);
}

test "table: what a helper three calls down states is counted, and what no seed reaches is named" {
    try expectEachWay(TableCore);
}

test "installed: what a helper three calls down states is counted, and what no seed reaches is named" {
    try expectEachWay(InstalledCore);
}

// Two runtimes on one thread, as a test that drives two cores has them: each record holds what
// its own hooks stated, whichever ran last. The table holds both in one, for whoever takes it.
test "installed: two runtimes on one thread each keep what their own hooks stated" {
    var every_seed: Hits = .empty;
    var first = try InstalledCore.init(gpa, &every_seed);
    defer first.deinit();
    var second = try InstalledCore.init(gpa, &every_seed);
    defer second.deinit();
    const one: One = .create(gpa, .of(&first));
    defer one.destroy();
    const two: One = .create(gpa, .of(&second));
    defer two.destroy();

    _ = one.start();
    _ = two.start();
    _ = one.send(.look, {}, null);
    _ = two.send(.look, {}, null);
    _ = one.send(.done, {}, null);
    _ = two.send(.done, {}, null);
    _ = one.send(.look, {}, null);
    try expectEqual(Hits.initMany(&.{ .many_pages, .opened_again }), first.stated.*);
    try expectEqual(Hits.empty, second.stated.*);
}

// Off, each way is nothing: a call of each runs at compile time, which a store to a variable of
// the thread or through a pointer can't, and the value handed down has no size. The condition is
// an argument, which the call site works out; one without side effects is left out by the
// optimizer where nothing reads it.
test "off, each way is nothing" {
    const handed: Handed(Sometimes, false) = .{};
    comptime {
        handed.sometimes(.many_pages, true);
        Table(Sometimes, false).sometimes(.many_pages, true);
        Installed(Sometimes, false).sometimes(.many_pages, true);
    }
    try expectEqual(0, @sizeOf(Handed(Sometimes, false)));
}
