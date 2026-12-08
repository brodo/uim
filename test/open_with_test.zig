//! `.openWith`: a call made in no window finds a document, and the window of that document
//! comes to the front or opens, and goes on at the target there with the call's context. A
//! window that was open, its slot free, goes on at once; one that opens goes on once its start,
//! which waits for a call, shows a view; one whose slot a call holds comes to the front and goes
//! on nowhere, and so does one whose start fails, or that closes before its start ended. A call
//! done at its first step opens the window the same way. A log of each replays to the same events
//! on a core whose `reopens` answers otherwise: the line of the message that ended the call holds
//! the params. An `.openWith` that is no `then` of a blocking operation doesn't compile
//! (`test/refused/open_with_not_a_then.zig`, `test/refused/open_with_of_concurrent.zig`).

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
/// What the person asks for, which a call looks for.
pub const Pick = struct { pick: Doc };
/// What a call of `Op.Find` found.
pub const Found = struct { found: ?Doc = null };
/// The dialog the window goes on at holds what the person asked for, of the call's context.
pub const Asked = struct { pick: ?Doc = null };

pub const machine: uim.Machine = .{
    .start = .stay,
    .state = State,
    .windows = &.{.{ .name = .Doc, .params = DocRef, .start = .to(.@"Op.Load") }},
    .app = &.{
        .{ .name = .find, .do = .to(.@"Op.Find"), .payload = Pick },
        .{ .name = .now, .do = .to(.@"Op.Now"), .payload = Pick },
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .wait, .do = .to(.@"Op.Wait") },
        } },
        .{ .name = .Failed, .kind = .main, .global = true },
        .{ .name = .Details, .kind = .dialog, .params = Asked, .actions = &.{.{ .name = .done, .do = .back }} },
    },
    .operations = &.{
        // In no window: the document a call finds, whose window shows the details of what was asked.
        .{
            .name = .@"Op.Find",
            .then = .openWith(.Doc, .to(.Details)),
            .request = Pick,
            .keeps = Found,
            .effects = &.{.Find},
        },
        // Done at its first step: the document asked for.
        .{ .name = .@"Op.Now", .then = .openWith(.Doc, .to(.Details)), .request = Pick },
        // The start of a window: it waits for a call, and fails to a view of its own.
        .{
            .name = .@"Op.Load",
            .then = .to(.DocView),
            .effects = &.{.Load},
            .errors = &.{.{ .name = .any, .do = .to(.Failed) }},
        },
        .{ .name = .@"Op.Wait", .then = .stay, .effects = &.{.Load} },
    },
    .effects = &.{
        .{ .name = .Find, .request = Pick, .result = Doc },
        .{ .name = .Load },
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.runtime.Runtime(M);
const Log = uim.MessageLog(M);

const Core = struct {
    /// `reopens` answers the document `a` whatever the call found: a core whose hook disagrees.
    lies: bool = false,
    asked: u32 = 0,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        if (comptime M.OpRequestOf(op) != Pick) return .{ .request = {} };
        return switch (call.action) {
            inline else => |picked| if (comptime @TypeOf(picked) == Pick) .{ .request = picked } else unreachable,
        };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Find" => {
                const l = last orelse return .{ .Find = call.request };
                switch (l.Find) {
                    .result => |doc| if (!call.stopping) {
                        call.kept.found = doc;
                    },
                    .failure => |err| return .{ .fail = err },
                }
                return .done;
            },
            .@"Op.Load", .@"Op.Wait" => {
                const l = last orelse return .Load;
                switch (l.Load) {
                    .result => {},
                    .failure => |err| return .{ .fail = err },
                }
                return .done;
            },
            .@"Op.Now" => return .done,
        }
    }

    pub fn reopens(c: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        @constCast(c).asked += 1;
        if (c.lies) return .{ .doc = .a };
        return switch (op) {
            .@"Op.Find" => .{ .doc = call.kept.?.found },
            .@"Op.Now" => .{ .doc = call.request.?.pick },
            else => comptime unreachable,
        };
    }
};

const queries = @import("queries.zig");
const shownOf = queries.shown;
const Q = queries.Of(M);

fn found(rt: *Rt, r: *const Rt.Request, doc: Doc) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = .{ .Find = doc } });
}

fn loaded(rt: *Rt, r: *const Rt.Request) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = .{ .Load = {} } });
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

/// Opens the window of `doc` by `new`, and ends its start.
fn opened(rt: *Rt, doc: Doc) !u64 {
    const before = try shownOf(rt.send(null, .new, .{ .doc = doc }, null));
    const id = before.windows[before.windows.len - 1].id;
    const after = try shownOf(loaded(rt, try Q.startedOf(rt, .@"Op.Load")));
    try expectEqual(.DocView, after.window(id).?.top().?.view);
    return id;
}

test "a window that opens goes on at the target once its start shows a view" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    const none = try shownOf(rt.start());
    try expectEqual(0, none.windows.len);
    _ = try shownOf(rt.send(null, .find, .{ .pick = .b }, null));
    // The call finds another document than the one asked for: its window opens.
    const opening = try shownOf(found(rt, try Q.startedOf(rt, .@"Op.Find"), .c));
    try expectEqual(1, opening.windows.len);
    const w = opening.windows[0];
    try expectEqual(M.Window{ .Doc = .{ .doc = .c } }, w.params);
    // Its start waits for its call: no view yet, and the target waits.
    try expectEqual(0, w.stack.len);
    const after = try shownOf(loaded(rt, try Q.startedOf(rt, .@"Op.Load")));
    const top = after.window(w.id).?.top().?;
    try expectEqual(.Details, top.view);
    try expectEqual(Asked{ .pick = .b }, top.params.Details);
    try expectEqual(2, after.window(w.id).?.stack.len);
    try expectEqual(1, r.core.asked);
    try expect(std.mem.indexOf(u8, r.written.written(), "\"reopened\":[{\"Doc\":{\"doc\":\"c\"}}]") != null);
    try r.replays();
}

test "a window that is open, its slot free, comes to the front and goes on at once" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    _ = try shownOf(rt.start());
    const b = try opened(rt, .b);
    const c = try opened(rt, .c);
    _ = try shownOf(rt.send(null, .find, .{ .pick = .a }, null));
    const after = try shownOf(found(rt, try Q.startedOf(rt, .@"Op.Find"), .b));
    try expectEqual(2, after.windows.len);
    try expect(after.window(b).?.front > after.window(c).?.front);
    try expectEqual(.Details, after.window(b).?.top().?.view);
    try expectEqual(Asked{ .pick = .a }, after.window(b).?.top().?.params.Details);
    try expectEqual(.DocView, after.window(c).?.top().?.view);
    try r.replays();
}

test "a window whose slot a call holds comes to the front and goes on nowhere" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    _ = try shownOf(rt.start());
    const b = try opened(rt, .b);
    const c = try opened(rt, .c);
    _ = try shownOf(rt.send(b, .wait, {}, null));
    const waiting = try Q.startedOf(rt, .@"Op.Wait");
    _ = try shownOf(rt.send(null, .find, .{ .pick = .a }, null));
    const after = try shownOf(found(rt, try Q.startedOf(rt, .@"Op.Find"), .b));
    try expect(after.window(b).?.front > after.window(c).?.front);
    try expectEqual(.DocView, after.window(b).?.top().?.view);
    // Nor once the call ends.
    const ended = try shownOf(loaded(rt, waiting));
    try expectEqual(.DocView, ended.window(b).?.top().?.view);
    try expectEqual(1, ended.window(b).?.stack.len);
    try r.replays();
}

test "a window whose start fails goes on nowhere" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    _ = try shownOf(rt.start());
    _ = try shownOf(rt.send(null, .find, .{ .pick = .a }, null));
    const opening = try shownOf(found(rt, try Q.startedOf(rt, .@"Op.Find"), .a));
    const id = opening.windows[0].id;
    const load = try Q.startedOf(rt, .@"Op.Load");
    const failed = try shownOf(rt.resolve(
        load.call.id,
        load.step,
        .{ .failure = .{ .name = .Internal, .cause = "x" } },
    ));
    try expectEqual(.Failed, failed.window(id).?.top().?.view);
    try expectEqual(1, failed.window(id).?.stack.len);
    try r.replays();
}

test "a window that closes before its start ended goes on nowhere" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    _ = try shownOf(rt.start());
    _ = try shownOf(rt.send(null, .find, .{ .pick = .a }, null));
    const opening = try shownOf(found(rt, try Q.startedOf(rt, .@"Op.Find"), .a));
    const id = opening.windows[0].id;
    const load = try Q.startedOf(rt, .@"Op.Load");
    const closing = try shownOf(rt.send(id, .close, {}, null));
    try expect(closing.window(id).?.closing);
    const after = try shownOf(loaded(rt, load));
    try expectEqual(null, after.window(id));
    try r.replays();
}

test "a call done at its first step opens the window it found, and goes on there" {
    var r: Recorded = undefined;
    r.init();
    defer r.deinit();
    const rt = r.rt;
    _ = try shownOf(rt.start());
    const opening = try shownOf(rt.send(null, .now, .{ .pick = .b }, null));
    const id = opening.windows[0].id;
    try expectEqual(M.Window{ .Doc = .{ .doc = .b } }, opening.windows[0].params);
    const after = try shownOf(loaded(rt, try Q.startedOf(rt, .@"Op.Load")));
    try expectEqual(.Details, after.window(id).?.top().?.view);
    // Asked again, the window is open: it goes on at once.
    _ = try shownOf(rt.send(id, .done, {}, null));
    const again = try shownOf(rt.send(null, .now, .{ .pick = .b }, null));
    try expectEqual(.Details, again.window(id).?.top().?.view);
    try expectEqual(2, r.core.asked);
    try r.replays();
}

test "the stacks a window of the machine holds are bounded" {
    try uim.stacks.expectBounded(M);
}

const S = uim.sim.Simulation(M);
const Made = @import("made.zig").Made;

/// The core of a simulation: it counts the seeds whose sessions showed the details a call went
/// on at.
const Simulated = struct {
    core: Core = .{},
    finds: u8 = 0,
    went_on: *std.atomic.Value(u32),

    pub fn state(s: *const Simulated, a: Allocator, running: []const Rt.Running) State {
        return s.core.state(a, running);
    }

    pub fn prepare(s: *const Simulated, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        return s.core.prepare(a, op, call);
    }

    pub fn step(
        s: *Simulated,
        a: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        return s.core.step(a, op, call, last);
    }

    pub fn reopens(s: *const Simulated, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        return s.core.reopens(a, op, call);
    }

    /// A find finds each document in turn, whatever was asked for.
    pub fn execute(s: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect != .Find) return;
        s.finds +%= 1;
        return @fromBackingInt(@intCast(s.finds % 3));
    }

    pub fn check(s: *Simulated, _: *const S.Simulator, shown: *const Rt.Shown, _: *uim.sim.Problems) !void {
        for (shown.windows) |*w| if (w.find(.Details) != null) {
            _ = s.went_on.fetchAdd(1, .monotonic);
        };
    }

    const Make = struct {
        went_on: *std.atomic.Value(u32),

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Simulated) {
            return .create(a, .{ .went_on = mk.went_on });
        }
    };
};

test "the simulator opens and brings forward the windows calls found, and finds nothing broken" {
    if (!uim.sim.Scheduled.supported) return;
    var went_on: std.atomic.Value(u32) = .init(0);
    const mk: Simulated.Make = .{ .went_on = &went_on };
    for (0..6) |seed| if (try S.simulateScheduled(gpa, &mk, seed, 120)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    try expect(went_on.load(.monotonic) > 0);
}
