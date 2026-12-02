//! The spike of `.reopenWith`: a machine of two windows of a kind, where a call of
//! one ends at `.reopenWith` and its window takes the params the app core's `reopens` reads from
//! what the call found. With params of its own, the window keeps its id and begins again at its
//! kind's `start`; with params a window elsewhere has, that window comes to the front and this
//! one stays as it is, as at a `.reopen`. A call done at its first step reopens the same way, and
//! so does one whose action's `then` is the `.reopenWith`, one a dialog takes its place with by
//! `.replace` among them. A call whose window closes follows no
//! target, so nothing reopens. A log of each replays to the same events on a core whose
//! `reopens` answers otherwise: the line of the message that ended the call holds the params.
//! In no window, a `.reopenWith` doesn't compile, as a `.reopen` there doesn't
//! (`test/refused/reopen_with_in_no_window.zig`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct {};
pub const Doc = enum { a, b, c };
/// Which document a window shows, none for the window of none.
pub const DocRef = struct { doc: ?Doc = null };
/// The document a call makes, which the user picks.
pub const Pick = struct { pick: Doc };
/// What a call of `Op.Make` found: the document the effect made.
pub const Made = struct { made: ?Doc = null };

pub const machine: uim.Machine = .{
    .start = .open(.Doc),
    .state = State,
    .windows = &.{.{ .name = .Doc, .params = DocRef, .start = .to(.DocView) }},
    .app = &.{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .make, .do = .to(.@"Op.Make"), .payload = Pick },
            .{ .name = .now, .do = .to(.@"Op.Now"), .payload = Pick, .then = .reopenWith(.Doc) },
            .{ .name = .stay, .do = .to(.@"Op.Now"), .payload = Pick },
            .{ .name = .details, .do = .to(.Details) },
        } },
        .{
            .name = .Details,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .done, .do = .back },
                // The dialog takes its place with the call, which reopens the window by the action's `then`.
                .{ .name = .later, .do = .replace(.@"Op.Later"), .payload = Pick, .then = .reopenWith(.Doc) },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Make", .then = .reopenWith(.Doc), .request = Pick, .keeps = Made, .effects = &.{.Make} },
        // Done at their first step: their own `then` stays, an action's is a `.reopenWith`.
        .{ .name = .@"Op.Now", .then = .stay, .request = Pick },
        .{ .name = .@"Op.Later", .then = .stay, .request = Pick },
    },
    .effects = &.{.{ .name = .Make, .request = Pick, .result = Doc }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.runtime.Runtime(M);
const Log = uim.MessageLog(M);

const Core = struct {
    /// `reopens` answers the document `a` whatever the call found: a core whose hook disagrees.
    lies: bool = false,
    asked: u32 = 0,
    opened: u32 = 0,
    closed: u32 = 0,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        return switch (call.action) {
            inline else => |picked| .{ .request = picked },
        };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (comptime op != .@"Op.Make") return .done;
        const l = last orelse return .{ .Make = call.request };
        switch (l.Make) {
            .result => |doc| if (!call.stopping) {
                call.kept.made = doc;
            },
            .failure => |err| return .{ .fail = err },
        }
        return .done;
    }

    pub fn reopens(c: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        @constCast(c).asked += 1;
        if (c.lies) return .{ .doc = .a };
        return switch (op) {
            .@"Op.Make" => .{ .doc = call.kept.?.made },
            .@"Op.Now", .@"Op.Later" => .{ .doc = call.request.?.pick },
        };
    }

    pub fn onOpenWindow(c: *Core, _: M.WindowRef) void {
        c.opened += 1;
    }

    pub fn onCloseWindow(c: *Core, _: M.WindowRef) void {
        c.closed += 1;
    }
};

const queries = @import("queries.zig");
const shownOf = queries.shown;
/// The one effect the message handed out.
const handed = queries.Of(M).started;

fn made(rt: *Rt, r: *const Rt.Request, doc: Doc) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = .{ .Make = doc } });
}

/// A session recorded in a log, on a core of its own.
const Recorded = struct {
    core: Core = .{},
    rt: *Rt,
    written: std.Io.Writer.Allocating,
    log: Log,

    fn init(r: *Recorded) void {
        r.* = .{ .rt = undefined, .written = .init(gpa), .log = undefined };
        r.log = .init(&r.written.writer, {}, null);
        r.rt = Rt.create(gpa, .of(&r.core));
        r.rt.recorder = r.log.recorder();
    }

    fn deinit(r: *Recorded) void {
        r.rt.destroy();
        r.written.deinit();
    }

    /// Replays the log on a fresh core whose `reopens` answers otherwise: every check holds,
    /// and the hook is never asked.
    fn replays(r: *Recorded) !void {
        var reader = try Log.Reader.init(gpa, r.written.written());
        defer reader.deinit();
        var core: Core = .{ .lies = true };
        const copy = Rt.create(gpa, .of(&core));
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
        try expect(count > 1);
        try expectEqual(0, core.asked);
    }
};

test "a call ends at .reopenWith, and its window takes the params the call found" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const first = try shownOf(rt.start());
    const id = first.windows[0].id;
    try expectEqual(M.Window{ .Doc = .{} }, first.windows[0].params);
    _ = try shownOf(rt.send(id, .details, {}, null));
    _ = try shownOf(rt.send(id, .done, {}, null));
    _ = try shownOf(rt.send(id, .make, .{ .pick = .b }, null));
    const asked = try handed(rt);
    // The effect makes another document than the one picked: the window takes what it found.
    const after = try shownOf(made(rt, asked, .c));
    try expectEqual(1, after.windows.len);
    const w = after.windows[0];
    try expectEqual(id, w.id);
    try expectEqual(M.Window{ .Doc = .{ .doc = .c } }, w.params);
    try expectEqual(.DocView, w.top().?.view);
    try expectEqual(1, w.stack.len);
    try expectEqual(1, r.core.asked);
    // A close and an open of the same id.
    try expectEqual(2, r.core.opened);
    try expectEqual(1, r.core.closed);
    // The line of the result holds the params.
    try expect(std.mem.indexOf(u8, r.written.written(), "\"reopened\":[{\"Doc\":{\"doc\":\"c\"}}]") != null);
    try r.replays();
}

test "with params a window elsewhere has, that window comes to the front and this one stays" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const first = (try shownOf(rt.start())).windows[0].id;
    const both = try shownOf(rt.send(null, .new, .{ .doc = .b }, null));
    try expectEqual(2, both.windows.len);
    const other = both.windows[1].id;
    try expect(both.window(other).?.front > both.window(first).?.front);
    const asking = try shownOf(rt.send(first, .make, .{ .pick = .b }, null));
    const revision = asking.window(first).?.revision;
    const after = try shownOf(made(rt, try handed(rt), .b));
    try expectEqual(2, after.windows.len);
    // The window of b comes to the front; the first keeps its params and its views.
    try expect(after.window(other).?.front > after.window(first).?.front);
    try expectEqual(M.Window{ .Doc = .{} }, after.window(first).?.params);
    try expectEqual(.DocView, after.window(first).?.top().?.view);
    try expectEqual(revision, after.window(first).?.revision);
    try expectEqual(2, r.core.opened);
    try expectEqual(0, r.core.closed);
    try r.replays();
}

test "a call done at its first step reopens through its action's then, and its own then stays" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const id = (try shownOf(rt.start())).windows[0].id;
    // Without the action's `then`, the operation's own `.stay` shows the view again.
    const stayed = try shownOf(rt.send(id, .stay, .{ .pick = .a }, null));
    try expectEqual(M.Window{ .Doc = .{} }, stayed.windows[0].params);
    try expectEqual(0, r.core.asked);
    // The action's `.reopenWith` gives the window the document picked.
    const after = try shownOf(rt.send(id, .now, .{ .pick = .a }, null));
    try expectEqual(id, after.windows[0].id);
    try expectEqual(M.Window{ .Doc = .{ .doc = .a } }, after.windows[0].params);
    try expectEqual(1, r.core.asked);
    try r.replays();
}

test "a call a dialog takes its place with reopens through its action's then" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const id = (try shownOf(rt.start())).windows[0].id;
    _ = try shownOf(rt.send(id, .details, {}, null));
    const after = try shownOf(rt.send(id, .later, .{ .pick = .b }, null));
    try expectEqual(id, after.windows[0].id);
    try expectEqual(M.Window{ .Doc = .{ .doc = .b } }, after.windows[0].params);
    try expectEqual(.DocView, after.windows[0].top().?.view);
    try expectEqual(1, after.windows[0].stack.len);
    try expectEqual(1, r.core.asked);
    try r.replays();
}

test "a call whose window closes follows no target, and nothing reopens" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const first = (try shownOf(rt.start())).windows[0].id;
    const other = (try shownOf(rt.send(null, .new, .{ .doc = .b }, null))).windows[1].id;
    _ = try shownOf(rt.send(first, .make, .{ .pick = .c }, null));
    const asked = try handed(rt);
    const closing = try shownOf(rt.send(first, .close, {}, null));
    try expect(closing.window(first).?.closing);
    const after = try shownOf(made(rt, asked, .c));
    try expectEqual(null, after.window(first));
    try expectEqual(M.Window{ .Doc = .{ .doc = .b } }, after.window(other).?.params);
    try expectEqual(0, r.core.asked);
    try expect(std.mem.indexOf(u8, r.written.written(), "\"reopened\"") == null);
    try r.replays();
}

test "a line without `reopened` met no .reopenWith, and one that names no window of the machine is refused" {
    // A line without `reopened` met no `.reopenWith`.
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    _ = try shownOf(r.rt.start());
    var reader = try Log.Reader.init(gpa, r.written.written());
    defer reader.deinit();
    const line = (try reader.next()).?;
    try expectEqual(0, line.reopened.len);
    // A line whose `reopened` holds no window of the machine is refused.
    const text = try std.mem.concat(gpa, u8, &.{
        r.written.written()[0 .. std.mem.indexOfScalar(u8, r.written.written(), '\n').? + 1],
        "{\"message\":{\"refresh\":{}},\"check\":{\"event\":\"0000000000000000\",\"effects\":\"0000000000000000\"," ++
            "\"sources\":\"0000000000000000\"},\"reopened\":[{\"Shelf\":{}}]}\n",
    });
    defer gpa.free(text);
    var other = try Log.Reader.init(gpa, text);
    defer other.deinit();
    try std.testing.expectError(error.UnknownField, other.next());
}
