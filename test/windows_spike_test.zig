//! The spike of the windows: a machine of three kinds of windows and some sixty views compiles,
//! with its reach from each kind and the check of `.window(…)` against each kind's state, within
//! the compiler's default limit of branches in this file; a window's params are the bottom of the
//! context, and `typed.eql` of an `M.Window` tells two apart; the subject's turn holds across
//! windows, and a close that waits hands a waiting writer of another window its turn; a source
//! of a kind turns a window's runs off at its close and its `.reopen`; a replay hands out the
//! same window ids; `front` survives events a shell drops; a window whose start is concurrent, or
//! fails to `.stay`, fails the machine with `no_view`; a close is taken while its window blocks,
//! and in a window with no view; an `.openAt` to a window that blocks, or that is closing, brings
//! it to the front and follows no target; a close with a replaced call in flight and a writer waiting in another
//! window; a message to a closed window is `stale`, to an id never handed out `unknown_request`.
//! Of what a place with no window reads, and what a reopen leaves: a projection read in a route
//! reached in no window, `project` handed no window and the answer kept for the app; a `Busy` of
//! a `.reopen` met while an error is routed ends the routing; the app's error that no window
//! shows is in the event; a cancel of a call of a closing window is refused. `Runtime.windowOf`
//! names an open window by its kind and params, as `windows` lists it, and none once it closed or
//! for an id never handed out.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct {};
pub const Doc = enum { a, b, c };
/// Which document a window of the kind `Doc` shows.
pub const DocRef = struct { doc: Doc };
/// What a call writes: one shelf, which every document is on.
pub const Shelf = struct { shelf: u8 };
pub const DocState = struct { dirty: bool, unsaved: u8 };
pub const LibState = struct { dirty: bool };

const holds = struct {
    pub fn clean(dirty: bool) bool {
        return !dirty;
    }
};

const dialogs = [_]uim.def.View{
    dialog(.d1, .d2),   dialog(.d2, .d3),   dialog(.d3, .d4),      dialog(.d4, .d5),   dialog(.d5, .d6),
    dialog(.d6, .d7),   dialog(.d7, .d8),   dialog(.d8, .d9),      dialog(.d9, .d10),  dialog(.d10, .d11),
    dialog(.d11, .d12), dialog(.d12, .d13), dialog(.d13, .d14),    dialog(.d14, .d15), dialog(.d15, .d16),
    dialog(.d16, .d17), dialog(.d17, .d18), dialog(.d18, .d19),    dialog(.d19, .d20), dialog(.d20, .d21),
    dialog(.d21, .d22), dialog(.d22, .d23), dialog(.d23, .d24),    dialog(.d24, .d25), dialog(.d25, .d26),
    dialog(.d26, .d27), dialog(.d27, .d28), dialog(.d28, .d29),    dialog(.d29, .d30), dialog(.d30, .d31),
    dialog(.d31, .d32), dialog(.d32, .d33), dialog(.d33, .d34),    dialog(.d34, .d35), dialog(.d35, .d36),
    dialog(.d36, .d37), dialog(.d37, .d38), dialog(.d38, .d39),    dialog(.d39, .d40), dialog(.d40, .d41),
    dialog(.d41, .d42), dialog(.d42, .d43), dialog(.d43, .d44),    dialog(.d44, .d45), dialog(.d45, .d46),
    dialog(.d46, .d47), dialog(.d47, .d48), dialog(.d48, .d49),    dialog(.d49, .d50), dialog(.d50, .d51),
    dialog(.d51, .d52), dialog(.d52, .d53), dialog(.d53, .Shared),
};

/// A popover of the chain from `Shared`, whose `next` reads the window's state.
fn dialog(comptime name: uim.def.Name, comptime next: uim.def.Name) uim.def.View {
    return .{ .name = name, .kind = .popover, .actions = &.{
        .{ .name = .next, .do = .to(next), .when = .clean },
        .{ .name = .done, .do = .back },
    } };
}

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Restore"),
    .state = State,
    .subject = Shelf,
    .conditions = &.{.{ .name = .clean, .reads = &.{.window(.dirty)} }},
    .holds = holds,
    .windows = &.{
        .{ .name = .Library, .state = LibState, .start = .to(.LibraryView) },
        .{ .name = .Doc, .params = DocRef, .state = DocState, .start = .to(.@"Op.Load") },
        .{ .name = .Prefs, .start = .to(.PrefsView) },
    },
    .app = &.{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .library, .do = .open(.Library) },
        .{ .name = .find, .do = .openAt(.Library, .to(.FindDialog)) },
        .{ .name = .reindex, .do = .openAt(.Library, .to(.@"Op.Index")) },
        .{ .name = .prefs, .do = .open(.Prefs) },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &([_]uim.def.View{
        .{ .name = .LibraryView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .scan, .do = .to(.@"Op.Scan") },
            .{ .name = .index, .do = .to(.@"Op.Index") },
            .{ .name = .open, .do = .open(.Doc), .payload = DocRef },
            .{ .name = .share, .do = .to(.Shared) },
        } },
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .keep, .do = .to(.@"Op.Keep") },
            .{ .name = .rename, .do = .reopen(.Doc), .payload = DocRef },
            .{ .name = .share, .do = .to(.Shared) },
        } },
        .{ .name = .FindDialog, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .PrefsView, .kind = .main, .global = true },
        .{ .name = .Shared, .kind = .dialog, .actions = &.{
            .{ .name = .next, .do = .to(.d1), .when = .clean },
            .{ .name = .done, .do = .back },
        } },
    } ++ dialogs),
    .operations = &.{
        .{ .name = .@"Op.Restore", .then = .openEach(.Doc), .effects = &.{.Read} },
        .{ .name = .@"Op.Load", .then = .to(.DocView), .params = DocRef, .effects = &.{.Read} },
        .{ .name = .@"Op.Scan", .then = .stay, .cancellable = true, .effects = &.{.Read} },
        .{ .name = .@"Op.Index", .then = .stay, .mode = .concurrent, .effects = &.{.Read} },
        .{ .name = .@"Op.Save", .then = .stay, .params = DocRef, .subject = true, .effects = &.{.Write} },
        .{
            .name = .@"Op.Keep",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{.Write},
        },
        .{ .name = .@"Op.Refresh", .then = .stay, .mode = .concurrent, .params = DocRef, .effects = &.{.Read} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Write } },
    .tasks = &.{.{ .name = .Refresh, .op = .@"Op.Refresh", .window = .Doc }},
    .sources = &.{.{ .name = .Watch, .window = .Doc, .request = Doc, .starts = &.{.Refresh} }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.runtime.Runtime(M);

const Core = struct {
    restored: []const Doc = &.{ .a, .b },
    dirty: bool = false,
    opened: u32 = 0,
    closed: u32 = 0,
    /// The steps that heard their outcome while their call stopped.
    heard_stopping: u32 = 0,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn windowState(
        c: *const Core,
        _: Allocator,
        comptime kind: M.WindowKind,
        _: M.WindowRef,
        _: []const Rt.Running,
    ) M.WindowStateOf(kind) {
        return switch (kind) {
            .Doc => .{ .dirty = c.dirty, .unsaved = 0 },
            .Library => .{ .dirty = c.dirty },
            .Prefs => {},
        };
    }

    pub fn opens(c: *const Core, a: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind) {
        if (kind != .Doc) return &.{};
        const out = a.alloc(DocRef, c.restored.len) catch @panic("out of memory");
        for (out, c.restored) |*o, d| o.* = .{ .doc = d };
        return out;
    }

    pub fn sources(_: *const Core, _: Allocator, comptime source: M.Source, window: ?M.WindowRef) ?Doc {
        _ = source;
        return window.?.window.Doc.doc;
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .shelf = 0 };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| {
                if (call.stopping) c.heard_stopping += 1;
                return if (how == .failure) .{ .fail = how.failure } else .done;
            },
        };
        return switch (op) {
            .@"Op.Save", .@"Op.Keep" => if (comptime @hasField(M.Next(op), "Write")) .{ .Write = {} } else unreachable,
            else => if (comptime @hasField(M.Next(op), "Read")) .{ .Read = {} } else unreachable,
        };
    }

    pub fn onOpenWindow(c: *Core, _: M.WindowRef) void {
        c.opened += 1;
    }

    pub fn onCloseWindow(c: *Core, _: M.WindowRef) void {
        c.closed += 1;
    }
};

/// The one effect handed out for the call of `op`, if any.
fn effectOf(asked: []const *const Rt.Request, op: M.Operation) ?*const Rt.Request {
    for (asked) |r| if (r.call.op == op) return r;
    return null;
}

const queries = @import("queries.zig");
const q = queries.Of(M);
const done = q.done;
/// The shown event of a runtime of any of the machines here.
const shownOf = queries.shown;

/// Ends every effect handed out, with a result.
fn doneAll(rt: *Rt) void {
    const Asked = struct { id: u64, step: u32, effect: M.Effect };
    var asked: [16]Asked = undefined;
    var n: usize = 0;
    for (rt.takeStarted()) |r| {
        asked[n] = .{ .id = r.call.id, .step = r.step, .effect = r.waitsFor().? };
        n += 1;
    }
    for (asked[0..n]) |x| _ = rt.resolve(x.id, x.step, q.ok(x.effect));
}

/// Starts a session: the start waits in no window, then restores the documents a and b.
fn started(rt: *Rt) ![2]u64 {
    const first = try shownOf(rt.start());
    try expectEqual(0, first.windows.len);
    try expectEqual(null, first.running[0].window);
    const restore = effectOf(rt.takeStarted(), .@"Op.Restore").?;
    const after = try shownOf(done(rt, restore));
    try expectEqual(2, after.windows.len);
    // Each window waits for its own load, with no view.
    for (after.windows) |w| try expectEqual(0, w.stack.len);
    doneAll(rt);
    const shown = try shownOf(rt.refresh());
    try expectEqual(.DocView, shown.windows[0].top().?.view);
    try expectEqual(.DocView, shown.windows[1].top().?.view);
    return .{ shown.windows[0].id, shown.windows[1].id };
}

test "a machine of three kinds and some sixty views compiles, and each view knows its kinds" {
    try expectEqual(3, @typeInfo(M.WindowKind).@"enum".field_names.len);
    try expect(machine.views.len >= 58);
    try expectEqual(2, M.kindsOf(.Shared).len);
    try expectEqual(2, M.kindsOf(.d30).len);
    try expectEqual(1, M.kindsOf(.FindDialog).len);
    try expectEqual(M.WindowKind.Library, M.kindsOf(.FindDialog)[0]);
    try expectEqual(bool, M.WindowValue("dirty"));
}

test "a window's params are the bottom of the context, and equal params are one window" {
    const a: M.Window = .{ .Doc = .{ .doc = .a } };
    try expect(uim.typed.eql(a, M.Window{ .Doc = .{ .doc = .a } }));
    try expect(!uim.typed.eql(a, M.Window{ .Doc = .{ .doc = .b } }));
    try expect(!uim.typed.eql(M.Window{ .Library = {} }, M.Window{ .Prefs = {} }));
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    // The load of each window was asked with the window's params, and nothing else gave them.
    const again = try shownOf(rt.send(null, .new, .{ .doc = .a }, null));
    try expectEqual(2, again.windows.len);
    // Opening one that is open brings it to the front.
    try expect(again.window(ids[0]).?.front > again.window(ids[1]).?.front);
    try expectEqual(@as(?u64, ids[0]), (try shownOf(rt.refresh())).windows[0].id);
}

test "the subject's turn holds across windows, and a close that waits hands the waiting writer its turn" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    _ = try shownOf(rt.send(ids[0], .save, {}, null));
    const first = effectOf(rt.takeStarted(), .@"Op.Save").?;
    // The writer of the other window waits for the same shelf, its own slot blocking.
    const both = try shownOf(rt.send(ids[1], .save, {}, null));
    try expectEqual(0, rt.takeStarted().len);
    try expect(both.blocking(ids[0]) != null and both.blocking(ids[1]) != null);
    // The first window closes while its writer runs: it waits, closing, and takes the quit alone.
    const closing = try shownOf(rt.send(ids[0], .close, {}, null));
    try expect(closing.window(ids[0]).?.closing);
    try std.testing.expectEqualSlices(M.Action, &.{.quit}, closing.window(ids[0]).?.actions);
    try expect(rt.isClosing(first.call.id) and rt.isStopping(first.call.id));
    // Its `step` hears how the write ended, stopping, and ends it: the window closes.
    const closed = try shownOf(done(rt, first));
    try expectEqual(1, core.heard_stopping);
    try expectEqual(null, closed.window(ids[0]));
    try expectEqual(1, core.closed);
    // The waiting writer of the other window has its turn.
    try expect(effectOf(rt.takeStarted(), .@"Op.Save") != null);
}

test "a close with a replaced call in flight waits for it, and a writer of another window waits behind it" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    _ = try shownOf(rt.send(ids[0], .keep, {}, null));
    const old = effectOf(rt.takeStarted(), .@"Op.Keep").?;
    const old_id = old.call.id;
    const old_step = old.step;
    // A newer keep replaces it; its effect is still in flight, so the newer one waits.
    _ = try shownOf(rt.send(ids[0], .keep, {}, null));
    try expectEqual(0, rt.takeStarted().len);
    _ = try shownOf(rt.send(ids[1], .save, {}, null));
    try expectEqual(0, rt.takeStarted().len);
    const closing = try shownOf(rt.send(ids[0], .close, {}, null));
    try expect(closing.window(ids[0]).?.closing);
    // The replaced call's effect ends, and its outcome goes to nobody: the window closes, and the
    // writer of the other has its turn.
    const closed = try shownOf(rt.resolve(old_id, old_step, .{ .result = .{ .Write = {} } }));
    try expectEqual(0, core.heard_stopping);
    try expectEqual(null, closed.window(ids[0]));
    try expect(effectOf(rt.takeStarted(), .@"Op.Save") != null);
}

test "a source of a kind is on per window, and off at its close and its reopen" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    var on: std.ArrayList(Rt.Run) = .empty;
    defer on.deinit(gpa);
    const runs = rt.runsOn(gpa);
    defer gpa.free(runs);
    try expectEqual(2, runs.len);
    for (rt.takeSources()) |s| if (s == .on) try on.append(gpa, s.on);
    try expectEqual(2, on.items.len);
    try expect(on.items[0].window.? != on.items[1].window.?);
    // A reopen turns the window's run off; the new params' run is on after it.
    const renamed = try shownOf(rt.send(ids[1], .rename, .{ .doc = .c }, null));
    try expectEqual(ids[1], renamed.windows[1].id);
    try expectEqual(Doc.c, renamed.windows[1].params.Doc.doc);
    var off: usize = 0;
    for (rt.takeSources()) |s| off += @intFromBool(s == .off);
    try expectEqual(1, off);
    doneAll(rt);
    _ = rt.refresh();
    var turned_on: usize = 0;
    for (rt.takeSources()) |s| turned_on += @intFromBool(s == .on and s.on.request.Watch == .c);
    try expectEqual(1, turned_on);
    // A close turns the run of the window off.
    _ = try shownOf(rt.send(ids[0], .close, {}, null));
    var closed_off: usize = 0;
    for (rt.takeSources()) |s| closed_off += @intFromBool(s == .off and s.off.window == ids[0]);
    try expectEqual(1, closed_off);
}

test "a message to a closed window is stale, to an id never handed out unknown_request" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    _ = try shownOf(rt.send(ids[0], .close, {}, null));
    const stale = rt.send(ids[0], .save, {}, null);
    try expectEqual(.stale, stale.rejected.reason);
    const unknown = rt.send(99, .save, {}, null);
    try expectEqual(.unknown_request, unknown.rejected.reason);
    try expectEqual(.stale, rt.send(ids[0], .close, {}, null).rejected.reason);
    // An app action needs no window, and is checked against no revision.
    _ = try shownOf(rt.send(ids[1], .prefs, {}, 12345));
}

test "an openAt to a window that blocks brings it to the front and follows no target" {
    var core: Core = .{ .restored = &.{} };
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    doneAll(rt);
    const opened = try shownOf(rt.send(null, .find, {}, null));
    try expectEqual(1, opened.windows.len);
    try expectEqual(.FindDialog, opened.windows[0].top().?.view);
    const library = opened.windows[0].id;
    _ = try shownOf(rt.send(library, .done, {}, null));
    _ = try shownOf(rt.send(null, .prefs, {}, null));
    const scanning = try shownOf(rt.send(library, .scan, {}, null));
    try expect(scanning.blocking(library) != null);
    const before = scanning.window(library).?.front;
    const found = try shownOf(rt.send(null, .find, {}, null));
    try expectEqual(.LibraryView, found.window(library).?.top().?.view);
    try expect(found.window(library).?.front > before);
    // A close is taken while the window blocks.
    const closing = try shownOf(rt.send(library, .close, {}, null));
    try expect(closing.window(library).?.closing);
}

test "an openAt to a closing window brings it to the front and follows no target, so it closes" {
    var core: Core = .{ .restored = &.{} };
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    doneAll(rt);
    const library = (try shownOf(rt.send(null, .library, {}, null))).windows[0].id;
    // Only a concurrent call runs in the window, which keeps its slot free.
    _ = try shownOf(rt.send(library, .index, {}, null));
    const index = (try q.startedOf(rt, .@"Op.Index")).*;
    const closing = try shownOf(rt.send(library, .close, {}, null));
    try expect(closing.window(library).?.closing);
    const before = closing.window(library).?.front;
    // A view is not shown in it: it comes to the front, offering the quit alone.
    const found = try shownOf(rt.send(null, .find, {}, null));
    const w = found.window(library).?;
    try expect(w.closing);
    try expectEqual(.LibraryView, w.top().?.view);
    try std.testing.expectEqualSlices(M.Action, &.{.quit}, w.actions);
    try expect(w.front > before);
    // No call is made in it.
    _ = try shownOf(rt.send(null, .reindex, {}, null));
    try expectEqual(0, rt.takeStarted().len);
    // Its one call stops and ends, and the window closes.
    const closed = try shownOf(rt.resolve(index.call.id, index.step, q.ok(index.waitsFor().?)));
    try expectEqual(null, closed.window(library));
}

test "a replay hands out the same window ids, and its log holds the window of each message" {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var log: uim.MessageLog(M) = .init(&out.writer, {}, null);
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    rt.recorder = log.recorder();
    const ids = try started(rt);
    _ = try shownOf(rt.send(ids[0], .close, {}, null));
    _ = try shownOf(rt.send(null, .new, .{ .doc = .c }, null));
    doneAll(rt);
    const last = try shownOf(rt.send(null, .prefs, {}, null));
    var before: [3]u64 = undefined;
    for (&before, last.windows) |*id, w| id.* = w.id;
    try std.testing.expect(std.mem.indexOf(u8, out.written(), "\"send\":{\"window\":null,\"action\":\"new\"") != null);

    var read = try uim.MessageLog(M).Reader.init(gpa, out.written());
    defer read.deinit();
    var fresh: Core = .{};
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    const replayed = (try read.replay(again)).?;
    try expectEqual(null, replayed.differs);
    const shown = replayed.event.shown;
    try expectEqual(3, shown.windows.len);
    for (before, shown.windows) |id, w| try expectEqual(id, w.id);
}

test "front grows for each window brought forward, so a shell that drops events loses nothing" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const ids = try started(rt);
    _ = rt.send(null, .new, .{ .doc = .a }, null); // dropped by the shell
    const last = try shownOf(rt.send(null, .prefs, {}, null));
    const a = last.window(ids[0]).?.front;
    const b = last.window(ids[1]).?.front;
    const prefs = last.windows[2].front;
    try expect(a > b and prefs > a);
}

test "a close of a window with no view, while its blocking start runs" {
    var core: Core = .{ .restored = &.{.a} };
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    doneAll(rt);
    const waiting = try shownOf(rt.refresh());
    const w = waiting.windows[0];
    try expectEqual(0, w.stack.len);
    try expect(std.mem.indexOfScalar(M.Action, w.actions, .close) != null);
    try expect(std.mem.indexOfScalar(M.Action, w.actions, .new) != null);
    const load = effectOf(rt.takeStarted(), .@"Op.Load");
    _ = load;
    const closing = try shownOf(rt.send(w.id, .close, {}, null));
    try expect(closing.window(w.id).?.closing);
}

pub const Quick = struct {
    pub const machine_b: uim.Machine = .{
        .start = .stay,
        .state = State,
        .windows = &.{
            .{ .name = .Quick, .start = .to(.@"Op.Quick") },
            .{ .name = .Failing, .start = .to(.@"Op.Fail") },
        },
        .app = &.{
            .{ .name = .quick, .do = .open(.Quick) },
            .{ .name = .failing, .do = .open(.Failing) },
        },
        .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .again, .do = .to(.Home) }} }},
        .operations = &.{
            .{ .name = .@"Op.Quick", .then = .stay, .mode = .concurrent, .effects = &.{.Read} },
            .{ .name = .@"Op.Fail", .then = .to(.Home), .effects = &.{.Read} },
        },
        .effects = &.{.{ .name = .Read }},
        .errors = &.{.{ .name = .any, .do = .stay }},
        .other_errors = &.{.Broken},
    };
};

const B = uim.Compiled(Quick.machine_b);
const RtB = uim.runtime.Runtime(B);

const CoreB = struct {
    pub fn state(_: *const CoreB, _: Allocator, _: []const RtB.Running) State {
        return .{};
    }
    pub fn step(_: *CoreB, _: Allocator, comptime op: B.Operation, _: RtB.StepCall(op), last: ?B.Last(op)) B.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
        };
        return .{ .Read = {} };
    }
};

test "a window whose start is concurrent, or fails to .stay, fails the machine with no_view" {
    {
        var core: CoreB = .{};
        const rt = RtB.create(gpa, .of(&core));
        defer rt.destroy();
        _ = try shownOf(rt.start());
        // The start's call runs beside the window, which shows no view and waits for nothing.
        try expectEqual(.no_view, rt.send(null, .quick, {}, null).failed.reason);
    }
    {
        var core: CoreB = .{};
        const rt = RtB.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        _ = try shownOf(rt.send(null, .failing, {}, null));
        const call = rt.takeStarted()[0];
        const failed = rt.resolve(call.call.id, call.step, .{ .failure = .{ .name = .Broken } });
        try expectEqual(.no_view, failed.failed.reason);
    }
}

// ---- what a place with no window reads, and what a reopen leaves ----

pub const Cases = struct {
    pub const holds_c = struct {
        pub fn known(is_known: bool) bool {
            return is_known;
        }
    };

    /// A document window, opened by `open` where the app knows the document: a projection read in
    /// a route reached in no window. In it, `hold` takes the slot and can be cancelled; `keep`
    /// takes it detached, and `try` runs beside it, failing at its first step, its error going
    /// back to the window's start with `.reopen`. `fetch` is the app's, made in no window, its
    /// error shown by no window.
    pub const machine_c: uim.Machine = .{
        .start = .stay,
        .state = State,
        .projections = &.{.{ .name = .known, .of = .param(.doc), .type = bool }},
        .conditions = &.{.{ .name = .known, .reads = &.{.projection(.known)} }},
        .holds = holds_c,
        .windows = &.{.{ .name = .Doc, .params = DocRef, .start = .to(.DocView) }},
        .app = &.{
            .{ .name = .open, .do = .to(.OpenKnown), .payload = DocRef },
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .about, .do = .stay },
        },
        .global = &.{.{ .name = .close, .do = .close }},
        .views = &.{.{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .hold, .do = .to(.@"Op.Hold") },
            .{ .name = .keep, .do = .to(.@"Op.Keep") },
            .{ .name = .@"try", .do = .to(.@"Op.Try") },
        } }},
        .routes = &.{.{ .name = .OpenKnown, .cases = &.{.{ .when = .known, .do = .open(.Doc) }}, .otherwise = .stay }},
        .operations = &.{
            .{ .name = .@"Op.Hold", .then = .stay, .cancellable = true, .effects = &.{.Read} },
            .{ .name = .@"Op.Keep", .then = .stay, .mode = .detached, .effects = &.{.Read} },
            .{
                .name = .@"Op.Try",
                .then = .stay,
                .mode = .concurrent,
                .params = DocRef,
                .effects = &.{.Read},
                .errors = &.{.{ .name = .any, .do = .reopen(.Doc) }},
            },
            .{ .name = .@"Op.Fetch", .then = .stay, .effects = &.{.Read} },
        },
        .effects = &.{.{ .name = .Read }},
        .errors = &.{.{ .name = .any, .do = .stay }},
        .other_errors = &.{.Broken},
    };
};

const C = uim.Compiled(Cases.machine_c);
const RtC = uim.runtime.Runtime(C);

const CoreC = struct {
    /// The documents the app knows.
    known: []const Doc = &.{.a},
    /// The windows `project` was handed, null for none.
    asked: *Asked,

    const Asked = struct {
        in: [8]?u64 = undefined,
        count: usize = 0,

        fn last(x: *const Asked) ?u64 {
            return x.in[x.count - 1];
        }
    };

    pub fn state(_: *const CoreC, _: Allocator, _: []const RtC.Running) State {
        return .{};
    }
    pub fn project(
        c: *const CoreC,
        _: Allocator,
        comptime p: C.Projection,
        window: ?C.WindowRef,
        doc: C.ArgumentOf(p),
        _: []const RtC.Running,
    ) C.AnswerOf(p) {
        c.asked.in[c.asked.count] = if (window) |w| w.id else null;
        c.asked.count += 1;
        return std.mem.indexOfScalar(Doc, c.known, doc) != null;
    }
    pub fn step(_: *CoreC, _: Allocator, comptime op: C.Operation, _: RtC.StepCall(op), last: ?C.Last(op)) C.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
        };
        if (op == .@"Op.Try") return .{ .fail = .{ .name = .Broken, .cause = "tried" } };
        return .{ .Read = {} };
    }
};

test "a projection is read in no window, its answer kept for the app, and project is handed no window" {
    var asked: CoreC.Asked = .{};
    var core: CoreC = .{ .asked = &asked };
    const rt = RtC.create(gpa, .of(&core));
    defer rt.destroy();
    _ = try shownOf(rt.start());
    // An unknown document opens no window: the route read the projection in no window.
    const none = try shownOf(rt.send(null, .open, .{ .doc = .b }, null));
    try expectEqual(0, none.windows.len);
    try expectEqual(1, asked.count);
    try expectEqual(null, asked.in[0]);
    // The answer is kept for the app while the live state stands, and a window's is its own.
    try expect(rt.answer(null, .known, .b) == false);
    try expectEqual(1, asked.count);
    const opened = try shownOf(rt.send(null, .open, .{ .doc = .a }, null));
    try expectEqual(1, opened.windows.len);
    const id = opened.windows[0].id;
    try expect(rt.answer(id, .known, .a));
    try expectEqual(@as(?u64, id), asked.last());
}

test "a Busy of a .reopen met while an error is routed ends the routing, the window keeping the error" {
    var asked: CoreC.Asked = .{};
    var core: CoreC = .{ .asked = &asked };
    const rt = RtC.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    const id = (try shownOf(rt.send(null, .open, .{ .doc = .a }, null))).windows[0].id;
    _ = try shownOf(rt.send(id, .keep, {}, null));
    try expectEqual(1, rt.takeStarted().len);
    // The try fails at its first step while the keep takes the slot: its error route reaches the
    // .reopen, which can't begin the window again; the routing ends there.
    const failed = try shownOf(rt.send(id, .@"try", {}, null));
    const w = failed.window(id).?;
    try expectEqual(.DocView, w.top().?.view);
    try expectEqual(C.Error.Broken, w.@"error".?.name);
    try expectEqual(1, failed.running.len);
}

test "an error of the app's that no window shows is in the event, until an action of the app" {
    var asked: CoreC.Asked = .{};
    var core: CoreC = .{ .asked = &asked };
    const rt = RtC.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = try shownOf(rt.send(null, .fetch, {}, null));
    const fetch = rt.takeStarted()[0].*;
    const failed = try shownOf(rt.resolve(fetch.call.id, fetch.step, .{ .failure = .{ .name = .Broken } }));
    try expectEqual(0, failed.windows.len);
    try expectEqual(C.Error.Broken, failed.@"error".?.name);
    const cleared = try shownOf(rt.send(null, .about, {}, null));
    try expectEqual(null, cleared.@"error");
}

test "a cancel of a call of a closing window is refused" {
    var asked: CoreC.Asked = .{};
    var core: CoreC = .{ .asked = &asked };
    const rt = RtC.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    const id = (try shownOf(rt.send(null, .open, .{ .doc = .a }, null))).windows[0].id;
    const holding = try shownOf(rt.send(id, .hold, {}, null));
    try expect(holding.blocking(id).?.cancellable);
    const hold = rt.takeStarted()[0].*;
    const closing = try shownOf(rt.send(id, .close, {}, null));
    try expect(!closing.blocking(id).?.cancellable);
    try expectEqual(.not_cancellable, rt.cancel(hold.call.id).rejected.reason);
    const closed = try shownOf(rt.resolve(hold.call.id, hold.step, .{ .result = .{ .Read = {} } }));
    try expectEqual(null, closed.window(id));
}

test "windowOf names an open window by its kind and params, and none once it closed or for an id never given" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    // Before the start no window is open.
    try expectEqual(null, rt.windowOf(uim.runtime.main_window));
    const ids = try started(rt);
    const a = rt.windowOf(ids[0]).?;
    try expectEqual(ids[0], a.id);
    try expect(uim.typed.eql(a.window, M.Window{ .Doc = .{ .doc = .a } }));
    try expect(uim.typed.eql(rt.windowOf(ids[1]).?.window, M.Window{ .Doc = .{ .doc = .b } }));
    // It is the window `windows` lists by that id.
    const listed = rt.windows(gpa);
    defer gpa.free(listed);
    for (listed) |w| try expect(uim.typed.eql(w, rt.windowOf(w.id).?));
    const shown = try shownOf(rt.send(null, .library, {}, null));
    const library = for (shown.windows) |w| {
        if (w.id != ids[0] and w.id != ids[1]) break w.id;
    } else return error.NoLibrary;
    try expectEqual(M.WindowKind.Library, rt.windowOf(library).?.kind());
    _ = try shownOf(rt.send(ids[0], .close, {}, null));
    try expectEqual(null, rt.windowOf(ids[0]));
    try expectEqual(ids[1], rt.windowOf(ids[1]).?.id);
    try expectEqual(null, rt.windowOf(99));
}
