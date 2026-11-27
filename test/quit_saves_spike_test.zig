//! What an app that saves at its quit meets (spike for
//! docs/adr/proposed/a-quit-runs-the-machines-quit-operation-whatever-blocks.md). The machine
//! `Saves` quits two ways: `save.quit`, whose `do` is an operation that saves and then quits, as
//! an app that saves at its quit writes it today, and `quit`, whose `do` is `.quit`. Its start is a
//! blocking call in no window, and `Op.Work` a blocking call of a window.
//!
//! - While the start runs, `quit` is taken and `save.quit` is kept out as `busy`: a shell that asks
//!   for the one the app writes has nothing to send, and ends the app itself.
//! - While the save runs, the runtime is not quitting: a second `save.quit` is refused as `busy`,
//!   and the event says nothing of a quit, so a shell can't tell a quit that waits from no quit.
//! - A call that holds no slot runs beside a blocking call of the app's: a task of the app starts
//!   while the start runs, follows no target, and the quit waits for it. A call of the quit made
//!   as a task's call is made needs no slot of its own.
//! - Whether a machine quits can be told from its app and global actions alone, within the
//!   compiler's default limit of branches, on a machine whose views accept 1240 actions and none
//!   quits (`Bulk`); the simulator's search of every view's actions exceeds it there
//!   (test/refused/quit_searched_in_every_view.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = State,
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{
        // As an app that saves at its quit writes it: an operation, which then quits.
        .{ .name = .@"save.quit", .do = .to(.@"Op.Save") },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .actions = &.{.{ .name = .work, .do = .to(.@"Op.Work") }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Load", .then = .open(.Doc), .effects = &.{.Read} },
        .{ .name = .@"Op.Save", .then = .quit, .errors = &.{.{ .name = .any, .do = .quit }}, .effects = &.{.Write} },
        .{ .name = .@"Op.Work", .then = .stay, .effects = &.{.Write} },
        .{ .name = .@"Op.Peek", .mode = .concurrent, .then = .stay, .effects = &.{.Read} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Write } },
    .tasks = &.{.{ .name = .Peek, .op = .@"Op.Peek" }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

/// Each call asks for the one effect of its operation, and is done after it.
const Core = struct {
    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last != null) return .done;
        return switch (op) {
            .@"Op.Load", .@"Op.Peek" => .{ .Read = {} },
            .@"Op.Save", .@"Op.Work" => .{ .Write = {} },
        };
    }
};

fn shown(ev: Rt.Event) !*const Rt.Shown {
    if (ev != .shown) return error.TestExpectedShown;
    return ev.shown;
}

fn rejected(ev: Rt.Event) !uim.runtime.RejectedReason {
    if (ev != .rejected) return error.TestExpectedRejected;
    return ev.rejected.reason;
}

/// The one effect the last message asked for.
fn started(rt: *Rt) !*const Rt.Request {
    const list = rt.takeStarted();
    if (list.len != 1) return error.TestExpectedOneEffect;
    return list[0];
}

fn done(rt: *Rt, r: *const Rt.Request) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = switch (r.waitsFor().?) {
        inline else => |effect| @unionInit(M.Result, @tagName(effect), {}),
    } });
}

test "while the start runs, the action that quits is taken and the one that saves first is busy" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const waits = try shown(rt.start());
    try expectEqual(0, waits.windows.len);
    try expect(waits.blocking(null) != null);
    const load = try started(rt);

    try expect(!rt.isAvailable(null, .@"save.quit"));
    try expectEqual(.busy, try rejected(rt.send(null, .@"save.quit", {}, null)));
    // A task's call runs beside the start: it holds no slot, and follows no target.
    const beside = try shown(rt.startTask(null, .Peek));
    try expectEqual(2, beside.running.len);
    const peek = try started(rt);
    try expectEqual(.@"Op.Peek", peek.call.op);

    try expect(rt.isAvailable(null, .quit));
    const quitting = try shown(rt.send(null, .quit, {}, null));
    try expect(quitting.quitting);
    _ = try shown(done(rt, peek));
    try expect(done(rt, load) == .finished);
}

test "while the save runs, a second quit is busy, and the event says nothing of a quit" {
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    const opened = try shown(done(rt, try started(rt)));
    const doc = opened.windows[0].id;

    // A blocking call of the window keeps out none of the app's actions.
    _ = try shown(rt.send(doc, .work, {}, opened.windows[0].revision));
    const work = try started(rt);
    try expect(rt.isAvailable(doc, .@"save.quit"));
    const saving = try shown(rt.send(doc, .@"save.quit", {}, null));
    const save = try started(rt);
    try expect(!saving.quitting);
    try expect(!rt.quitting());
    try expectEqual(2, saving.running.len);

    // The save is a blocking call of the app: it keeps out the action that saves first, a second
    // ⌘Q, in every window and with none, and not the one that quits.
    try expect(!rt.isAvailable(null, .@"save.quit"));
    try expect(!rt.isAvailable(doc, .@"save.quit"));
    try expectEqual(.busy, try rejected(rt.send(null, .@"save.quit", {}, null)));
    try expect(rt.isAvailable(null, .quit));

    // Its write done, the save quits, and the quit waits for the work of the window.
    const quitting = try shown(done(rt, save));
    try expect(quitting.quitting);
    try expect(done(rt, work) == .finished);
}

/// Whether a machine has an action that quits, read from its app and global actions alone: the
/// action that quits is one of them (ui-machine-format.md, section 3.5).
fn quitsByItsActions(comptime T: type) bool {
    for (T.machine.app) |a| if (a.def.do == .quit) return true;
    for (T.machine.global) |g| if (g.do == .quit) return true;
    return false;
}

test "whether a machine quits is read from its app and global actions, within the default limit of branches" {
    comptime {
        std.debug.assert(quitsByItsActions(M));
        std.debug.assert(!quitsByItsActions(Bulk));
    }
    // What the simulator searches, which takes a higher limit than the default to count.
    const accepted = comptime blk: {
        @setEvalBranchQuota(10_000);
        var n: usize = 0;
        for (Bulk.machine.views) |v| n += v.accepts.len;
        break :blk n;
    };
    try expectEqual(1240, accepted);
}

/// A machine of 41 views whose views accept 1240 actions, none of which quits, and an effect.
const Bulk = uim.Compiled(.{
    .start = .to(.Home),
    .state = State,
    .views = &[_]uim.def.View{.{ .name = .Home, .kind = .main, .actions = opens }} ++ bulk_views,
    .operations = &.{.{ .name = .@"Op.Read", .then = .stay, .effects = &.{.Read} }},
    .effects = &.{.{ .name = .Read }},
});

const Action = uim.def.Action;

fn view(name: uim.def.Name) uim.def.View {
    return .{ .name = name, .kind = .main, .actions = stays };
}

fn to(name: uim.def.Name, target: uim.def.Name) Action {
    return .{ .name = name, .do = .to(target) };
}

fn stay(name: uim.def.Name) Action {
    return .{ .name = name, .do = .stay };
}

/// The main view opens each of the others, and reads.
const opens: []const Action = &.{
    to(.o0, .V0),   to(.o1, .V1),   to(.o2, .V2),   to(.o3, .V3),   to(.o4, .V4),   to(.o5, .V5),
    to(.o6, .V6),   to(.o7, .V7),   to(.o8, .V8),   to(.o9, .V9),   to(.o10, .V10), to(.o11, .V11),
    to(.o12, .V12), to(.o13, .V13), to(.o14, .V14), to(.o15, .V15), to(.o16, .V16), to(.o17, .V17),
    to(.o18, .V18), to(.o19, .V19), to(.o20, .V20), to(.o21, .V21), to(.o22, .V22), to(.o23, .V23),
    to(.o24, .V24), to(.o25, .V25), to(.o26, .V26), to(.o27, .V27), to(.o28, .V28), to(.o29, .V29),
    to(.o30, .V30), to(.o31, .V31), to(.o32, .V32), to(.o33, .V33), to(.o34, .V34), to(.o35, .V35),
    to(.o36, .V36), to(.o37, .V37), to(.o38, .V38), to(.o39, .V39),
};

/// The 30 actions each of the other views takes, the first of which reads.
const stays: []const Action = &.{
    to(.read, .@"Op.Read"), stay(.s1),  stay(.s2),  stay(.s3),  stay(.s4),  stay(.s5),
    stay(.s6),              stay(.s7),  stay(.s8),  stay(.s9),  stay(.s10), stay(.s11),
    stay(.s12),             stay(.s13), stay(.s14), stay(.s15), stay(.s16), stay(.s17),
    stay(.s18),             stay(.s19), stay(.s20), stay(.s21), stay(.s22), stay(.s23),
    stay(.s24),             stay(.s25), stay(.s26), stay(.s27), stay(.s28), stay(.s29),
};

const bulk_views = [_]uim.def.View{
    view(.V0),  view(.V1),  view(.V2),  view(.V3),  view(.V4),  view(.V5),  view(.V6),  view(.V7),
    view(.V8),  view(.V9),  view(.V10), view(.V11), view(.V12), view(.V13), view(.V14), view(.V15),
    view(.V16), view(.V17), view(.V18), view(.V19), view(.V20), view(.V21), view(.V22), view(.V23),
    view(.V24), view(.V25), view(.V26), view(.V27), view(.V28), view(.V29), view(.V30), view(.V31),
    view(.V32), view(.V33), view(.V34), view(.V35), view(.V36), view(.V37), view(.V38), view(.V39),
};
