//! A dialog the model opens (`opens`, ui-machine-format.md, section 3). `Alert` opens where
//! something is due, and `Notice` where a reminder is, but over `Settings`; `Alert` comes first in
//! the machine's order. An operation or a notification makes either hold, and `Alert`'s `reload`
//! and `Notice`'s `ok` settle them. `Home` opens a menu, `Detail` and `Settings`, runs a blocking
//! fetch and a detached call that asks with `Sure`.
//!
//! - After a message that makes its condition hold, the dialog opens over whatever is shown: a
//!   menu closes, a dialog stays under it. It closes once its condition stops holding, wherever
//!   it is, and a view it opened over itself stays.
//! - One at a time, in the machine's order; a condition that reads the view on top waits for
//!   another view.
//! - Under a blocking call and under a question it waits, and opens once they end; beside a
//!   detached call that asks nothing it opens, and the call's question opens over it.
//! - In a machine that names windows, it opens in the kinds it names, in each window where its
//!   condition holds.
//! - The stacks count it over every stack it opens over, and a simulation reaches it and keeps
//!   every invariant. The checks are in check_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { due: bool = false, reminded: bool = false };
pub const Nothing = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .due, .reads = &.{.state(.due)} },
        .{ .name = .reminded, .reads = &.{ .state(.reminded), .view } },
    },
    .holds = struct {
        pub fn due(is: bool) bool {
            return is;
        }
        pub fn reminded(is: bool, top: anytype) bool {
            return is and top != .Settings;
        }
    },
    .notifications = &.{
        .{ .name = .changed, .type = Nothing },
        .{ .name = .remind, .type = Nothing },
        .{ .name = .both, .type = Nothing },
    },
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .menu, .do = .to(.Menu) },
            .{ .name = .detail, .do = .to(.Detail) },
            .{ .name = .settings, .do = .to(.Settings) },
            .{ .name = .touch, .do = .to(.@"Op.Touch") },
            .{ .name = .nudge, .do = .to(.@"Op.Nudge") },
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .ask, .do = .to(.@"Op.Ask") },
        } },
        .{ .name = .Menu, .kind = .menu, .actions = &.{.{ .name = .dismiss, .do = .back }} },
        .{ .name = .Detail, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Tip, .kind = .popover, .actions = &.{.{ .name = .dismiss, .do = .back }} },
        .{ .name = .Settings, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Alert, .kind = .dialog, .opens = .{ .when = .due }, .actions = &.{
            .{ .name = .reload, .do = .to(.@"Op.Settle") },
            .{ .name = .more, .do = .to(.Tip) },
        } },
        .{ .name = .Notice, .kind = .dialog, .opens = .{ .when = .reminded }, .actions = &.{
            .{ .name = .ok, .do = .to(.@"Op.Clear") },
        } },
        .{ .name = .Sure, .kind = .dialog, .actions = &.{
            .{ .name = .yes, .do = .answer },
            .{ .name = .no, .do = .cancel },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Touch", .mode = .concurrent, .then = .stay },
        .{ .name = .@"Op.Nudge", .mode = .concurrent, .then = .stay },
        .{ .name = .@"Op.Settle", .mode = .concurrent, .then = .stay },
        .{ .name = .@"Op.Clear", .mode = .concurrent, .then = .stay },
        .{ .name = .@"Op.Fetch", .then = .stay, .effects = &.{.Work} },
        .{
            .name = .@"Op.Ask",
            .mode = .detached,
            .then = .stay,
            .cancellable = true,
            .effects = &.{.Work},
            .asks = &.{.Sure},
        },
    },
    .effects = &.{.{ .name = .Work }},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator, whose `Work` ends as it is asked for.
const Core = struct {
    due: bool = false,
    reminded: bool = false,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .due = c.due, .reminded = c.reminded };
    }

    pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {
        switch (kind) {
            .changed => c.due = true,
            .remind => c.reminded = true,
            .both => {
                c.due = true;
                c.reminded = true;
            },
        }
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Touch" => c.due = true,
            .@"Op.Nudge" => c.reminded = true,
            .@"Op.Settle" => c.due = false,
            .@"Op.Clear" => c.reminded = false,
            .@"Op.Fetch" => return if (last == null) .{ .Work = {} } else .done,
            .@"Op.Ask" => {
                const l = last orelse return .{ .Work = {} };
                return switch (l) {
                    .Work => |how| switch (how) {
                        .result => .{ .ask = .{ .Sure = {} } },
                        .failure => |e| .{ .fail = e },
                    },
                    .asked => |how| switch (how) {
                        .result => .done,
                        .failure => |e| .{ .fail = e },
                    },
                };
            },
        }
        return .done;
    }

    pub fn execute(_: *Core, _: Allocator, comptime _: M.Effect, job: *S.Job) !void {
        if (job.told_to_stop) return job.fail(.Cancelled, "told to stop");
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{});
        }
    };
};

fn started(core: *Core) One {
    const rt = One.create(gpa, .of(core));
    _ = rt.start();
    return rt;
}

/// The views of the stack, the bottom one first.
fn expectStack(rt: One, views: []const M.View) !void {
    try expectEqual(views.len, rt.depth());
    for (views, 0..) |v, i| try expectEqual(v, rt.frameAt(i).view);
}

/// The one call the last message made, handed out.
fn handed(rt: One) !struct { id: u64, step: u32 } {
    const made = rt.takeStarted();
    try expectEqual(1, made.len);
    return .{ .id = made[0].call.id, .step = made[0].step };
}

test "it opens over the main view in the message that makes its condition hold" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.touch, {}, null);
    try expectStack(rt, &.{ .Home, .Alert });
    _ = rt.notify(.{ .remind = .{} });
    // One at a time: the reminder waits for the alert.
    try expectStack(rt, &.{ .Home, .Alert });
}

test "it opens over a menu, which closes, and over a dialog, which stays under it" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.menu, {}, null);
    _ = rt.notify(.{ .changed = .{} });
    try expectStack(rt, &.{ .Home, .Alert });
    _ = rt.send(.reload, {}, null);
    try expectStack(rt, &.{.Home});

    _ = rt.send(.detail, {}, null);
    _ = rt.notify(.{ .changed = .{} });
    try expectStack(rt, &.{ .Home, .Detail, .Alert });
    _ = rt.send(.reload, {}, null);
    try expectStack(rt, &.{ .Home, .Detail });
}

test "it closes once its condition stops holding, wherever it is, and a view it opened over itself stays" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.notify(.{ .changed = .{} });
    _ = rt.send(.more, {}, null);
    try expectStack(rt, &.{ .Home, .Alert, .Tip });
    // Settled while it is under another view, it closes under it.
    core.due = false;
    _ = rt.refresh();
    try expectStack(rt, &.{ .Home, .Tip });
}

test "one at a time, in the machine's order" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.notify(.{ .both = .{} });
    try expectStack(rt, &.{ .Home, .Alert });
    // The alert settled, the reminder opens in the same message.
    _ = rt.send(.reload, {}, null);
    try expectStack(rt, &.{ .Home, .Notice });
    _ = rt.send(.ok, {}, null);
    try expectStack(rt, &.{.Home});
}

test "a condition that reads the view on top waits for another view" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.settings, {}, null);
    _ = rt.notify(.{ .remind = .{} });
    try expectStack(rt, &.{ .Home, .Settings });
    _ = rt.send(.done, {}, null);
    try expectStack(rt, &.{ .Home, .Notice });
}

test "under a blocking call it waits, and opens once the call ends" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    _ = rt.send(.fetch, {}, null);
    const work = try handed(rt);
    _ = rt.notify(.{ .changed = .{} });
    try expectStack(rt, &.{.Home});
    _ = rt.resolve(work.id, work.step, .{ .result = .Work });
    try expectStack(rt, &.{ .Home, .Alert });
}

test "beside a detached call it opens; under the call's question it waits" {
    var core: Core = .{};
    const rt = started(&core);
    defer rt.destroy();
    // Beside a detached call that asks nothing, it opens, and the question opens over it.
    _ = rt.send(.ask, {}, null);
    const work = try handed(rt);
    _ = rt.notify(.{ .changed = .{} });
    try expectStack(rt, &.{ .Home, .Alert });
    _ = rt.resolve(work.id, work.step, .{ .result = .Work });
    try expectStack(rt, &.{ .Home, .Alert, .Sure });
    _ = rt.send(.yes, {}, null);
    try expectStack(rt, &.{ .Home, .Alert });
    _ = rt.send(.reload, {}, null);

    // A question on top keeps it out until it ends.
    _ = rt.send(.ask, {}, null);
    const again = try handed(rt);
    _ = rt.resolve(again.id, again.step, .{ .result = .Work });
    try expectStack(rt, &.{ .Home, .Sure });
    _ = rt.notify(.{ .changed = .{} });
    try expectStack(rt, &.{ .Home, .Sure });
    _ = rt.send(.no, {}, null);
    try expectStack(rt, &.{ .Home, .Alert });
}

test "the stacks count it over every stack it opens over" {
    comptime var deep = machine;
    deep.max_depth = 3;
    // Home, Detail, Alert, Tip: the alert over a dialog, and the popover it opens over itself.
    try expectEqualStrings(
        "a window of main can hold a stack of 4 views, and the machine's max_depth is 3: Home, Detail, Alert, Tip",
        uim.stacks.problem(uim.Compiled(deep)).?,
    );
    try expectEqual(null, uim.stacks.problem(M));
}

test "an exploration reaches it and keeps every invariant" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    for ([_]S.Point{
        .{ .view = .Alert },
        .{ .view = .Notice },
        .{ .action = .{ .view = .Alert, .action = .more } },
    }) |p| for (found.coverage.reached) |r| {
        if (uim.typed.eql(r.point, p)) break;
    } else {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try found.coverage.writeMissed(&out.writer);
        std.debug.print("{s}", .{out.written()});
        return error.TestExpectedReached;
    };
}

test "a report late for the step that asked reaches the call while it asks, and is refused as stale" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    // `Work` is the only step of `Op.Fetch`; `Op.Ask` leaves its step for nothing but its
    // question, so a report late for `Work` comes while the call asks.
    const mk: Core.Make = .{};
    var stale = false;
    for (0..24) |seed| {
        const course = try S.courseScheduledWith(gpa, &mk, seed, 40, .{ .swarm = .off, .shell_chance = 1 });
        defer course.deinit();
        if (course.problem) |p| {
            std.debug.print("{s}\n", .{p});
            return error.TestUnexpectedViolation;
        }
        stale = stale or course.reached.has(.{ .stale = .Work });
    }
    try expect(stale);
}

// ---- windows ----

pub const DocRef = struct { name: []const u8 };
pub const DocState = struct { changed: bool };

/// `Doc` windows and a `Prefs` window: `Changed` opens in a `Doc` whose file changed on disk.
pub const windowed: uim.Machine = .{
    .start = .stay,
    .state = struct {},
    .conditions = &.{.{ .name = .changed, .reads = &.{.window(.changed)} }},
    .holds = struct {
        pub fn changed(is: bool) bool {
            return is;
        }
    },
    .windows = &.{
        .{ .name = .Doc, .params = DocRef, .state = DocState, .start = .to(.DocView) },
        .{ .name = .Prefs, .start = .to(.PrefsView) },
    },
    .app = &.{
        .{ .name = .open, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .prefs, .do = .open(.Prefs) },
        .{ .name = .quit, .do = .quit },
    },
    .notifications = &.{.{ .name = .changedOnDisk, .type = DocRef }},
    .views = &.{
        .{ .name = .DocView, .kind = .main },
        .{ .name = .PrefsView, .kind = .main },
        .{
            .name = .Changed,
            .kind = .dialog,
            .params = DocRef,
            .opens = .{ .when = .changed, .in = &.{.Doc} },
            .actions = &.{.{ .name = .revert, .do = .to(.@"Op.Revert") }},
        },
    },
    .operations = &.{.{ .name = .@"Op.Revert", .mode = .concurrent, .then = .stay, .params = DocRef }},
};

const W = uim.Compiled(windowed);
const WRt = uim.Runtime(W);

const Docs = struct {
    changed: std.StringHashMapUnmanaged(void) = .empty,

    pub fn state(_: *const Docs, _: Allocator, _: []const WRt.Running) W.State {
        return .{};
    }

    pub fn windowState(
        d: *const Docs,
        _: Allocator,
        comptime kind: W.WindowKind,
        window: W.WindowRef,
        _: []const WRt.Running,
    ) W.WindowStateOf(kind) {
        return switch (kind) {
            .Doc => .{ .changed = d.changed.contains(window.window.Doc.name) },
            .Prefs => {},
        };
    }

    pub fn onExternal(d: *Docs, comptime kind: W.NotificationKind, _: ?W.WindowRef, n: W.NotificationOf(kind)) void {
        d.changed.put(gpa, n.name, {}) catch unreachable;
    }

    pub fn step(d: *Docs, _: Allocator, comptime op: W.Operation, call: WRt.StepCall(op), _: ?W.Last(op)) W.Next(op) {
        _ = d.changed.remove(call.params.name);
        return .done;
    }
};

test "in a machine that names windows, it opens in each window of its kinds where its condition holds" {
    var docs: Docs = .{};
    defer docs.changed.deinit(gpa);
    const rt = WRt.create(gpa, .of(&docs));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(null, .open, .{ .name = "a" }, null);
    _ = rt.send(null, .open, .{ .name = "b" }, null);
    _ = rt.send(null, .prefs, {}, null);
    const open = rt.windows(gpa);
    defer gpa.free(open);
    try expectEqual(3, open.len);
    const a, const b, const prefs = .{ open[0].id, open[1].id, open[2].id };

    _ = rt.notify(.{ .changedOnDisk = .{ .name = "b" } });
    try expectEqual(.DocView, rt.top(a).?.view);
    try expectEqual(.Changed, rt.top(b).?.view);
    try expectEqualStrings("b", rt.top(b).?.params.Changed.name);
    try expectEqual(.PrefsView, rt.top(prefs).?.view);

    _ = rt.send(b, .revert, {}, null);
    try expectEqual(.DocView, rt.top(b).?.view);
}
