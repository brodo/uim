//! The spike of the proposal "a refused message is held to what is shown": what a session through
//! a host would hold of every message the runtime refuses, a report late for a step its call has
//! left among them, which the host hands the shell no event of. The session reads the picture as
//! the runtime holds it where the runtime tells its recorder what the message led to, and holds
//! it to the last picture an event showed.
//!
//! - On the runtime alone, a picture made right after a refused message (`refresh`), an action
//!   not offered, a stale revision, a payload of another type and a report late for a step its
//!   call left, is the last picture, value for value; a picture made with nothing between is too.
//! - Through a host, a recorder reads the runtime's queries and the app core where the runtime
//!   tells it what each refused message led to, on the core thread: what it reads is what the
//!   last shown event showed, a report late for the shell's step 1 while an executor runs step 2
//!   among them, which the host drops; and a change of the app core that no message made is seen
//!   there, at the refusal after it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct { armed: bool = false };

pub const Pick = struct { n: i64 };

/// What the view shows: how many pastes ended, and a number the executor of the save may change
/// behind the runtime's back (`Saver`).
pub const Shows = struct { pasted: i64, sneaked: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .armed, .reads = &.{.state(.armed)} }},
    .holds = struct {
        pub fn armed(on: bool) bool {
            return on;
        }
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .view_model = Shows,
        .actions = &.{
            .{ .name = .paste, .do = .to(.@"Op.Paste") },
            .{ .name = .pick, .do = .to(.@"Op.Paste"), .payload = Pick },
            .{ .name = .hidden, .do = .to(.@"Op.Paste"), .when = .armed },
            .{ .name = .quit, .do = .quit },
        },
    }},
    // A paste copies, the shell's effect, and then saves, an executor's.
    .operations = &.{.{ .name = .@"Op.Paste", .then = .stay, .effects = &.{ .Copy, .Save } }},
    .effects = &.{ .{ .name = .Copy }, .{ .name = .Save } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const Host = uim.Host(M);
const main = uim.runtime.main_window;

const Core = struct {
    pasted: i64 = 0,
    /// Read by the view model; the executor of the save sets it where the test says, a change of
    /// what is shown that no message of the runtime made.
    sneaked: std.atomic.Value(i64) = .init(0),

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Copy = {} };
        return switch (l) {
            .Copy => |ended| switch (ended) {
                .result => .{ .Save = {} },
                .failure => |err| .{ .fail = err },
            },
            .Save => |ended| switch (ended) {
                .result => {
                    c.pasted += 1;
                    return .done;
                },
                .failure => |err| .{ .fail = err },
            },
        };
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        return .{ .pasted = c.pasted, .sneaked = c.sneaked.load(.acquire) };
    }
};

/// A copy of the picture of `event`, in `arena`.
fn pictureOf(arena: Allocator, event: Rt.Event) !Rt.Shown {
    if (event != .shown) return error.TestExpectedShown;
    return uim.typed.clone(arena, event.shown.*);
}

fn expectSame(before: Rt.Shown, event: Rt.Event) !void {
    if (event != .shown) return error.TestExpectedShown;
    try expect(uim.typed.eql(before, event.shown.*));
}

fn expectRefused(reason: uim.runtime.RejectedReason, event: ?Rt.Event) !void {
    const ev = event orelse return error.TestExpectedRefusal;
    if (ev != .rejected) return error.TestExpectedRefusal;
    try expectEqual(reason, ev.rejected.reason);
}

test "on the runtime, a picture made right after a refused message is the last one" {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var core: Core = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const first = try pictureOf(a, rt.start());
    const revision = first.windows[0].revision;
    // A picture made with nothing between shows no change of its own.
    try expectSame(first, rt.refresh());
    // An action not offered, a stale revision and a payload of another type.
    try expectRefused(.not_available, rt.send(main, .hidden, {}, revision));
    try expectSame(first, rt.refresh());
    try expectRefused(.stale, rt.send(main, .paste, {}, revision - 1));
    try expectSame(first, rt.refresh());
    try expectRefused(.wrong_payload, rt.sendAny(main, .pick, .none, revision));
    try expectSame(first, rt.refresh());
    // A report late for the step the call has left: the copy ended, and the call waits for the save.
    _ = try pictureOf(a, rt.send(main, .paste, {}, revision));
    const copy = rt.takeStarted()[0];
    try expectEqual(.Copy, copy.waitsFor().?);
    const id = copy.call.id;
    const saving = try pictureOf(a, rt.resolve(id, 1, .{ .result = .Copy }));
    try expectEqual(2, rt.takeStarted()[0].step);
    try expectRefused(.stale, rt.resolve(id, 1, .{ .result = .Copy }));
    try expectSame(saving, rt.refresh());
    // What a picture shows changes with what the runtime holds: the save ends the paste.
    const done = rt.resolve(id, 2, .{ .result = .Save });
    try expect(!uim.typed.eql(saving, done.shown.*));
    try expectEqual(1, done.shown.windows[0].modelOf(.Home).?.pasted);
}

/// The executor of the save: once the test says so (`sneak`), it sets the number the view shows,
/// a change no message of the runtime made, and it ends once the test lets it (`go`).
const Saver = struct {
    core: *Core,
    sneak: std.Io.Event = .unset,
    sneaked: std.Io.Event = .unset,
    go: std.Io.Event = .unset,

    pub fn run(s: *Saver, job: *Host.Job, _: void) !void {
        s.sneak.waitUncancelable(job.io);
        if (!s.go.isSet()) {
            s.core.sneaked.store(7, .release);
            s.sneaked.set(job.io);
        }
        s.go.waitUncancelable(job.io);
    }
};

/// What the picture of the one window shows, as far as the spike reads it: its stack, its
/// revision, the actions it offers, the calls in flight with the effect each waits for, the
/// part of a quit and the view model.
const Seen = struct {
    views: []const M.View,
    revision: u64,
    actions: []const M.Action,
    calls: []const struct { id: u64, effect: ?M.Effect },
    quit: uim.runtime.Quit,
    model: Shows,

    /// What a shown event shows.
    fn ofShown(a: Allocator, shown: *const Rt.Shown) Seen {
        const w = &shown.windows[0];
        const views = uim.must(a.alloc(M.View, w.stack.len));
        for (views, w.stack) |*v, open| v.* = open.view;
        const calls = uim.must(a.alloc(@typeInfo(@FieldType(Seen, "calls")).pointer.child, shown.running.len));
        for (calls, shown.running) |*c, r| c.* = .{ .id = r.id, .effect = r.effect };
        return .{
            .views = views,
            .revision = w.revision,
            .actions = uim.typed.clone(a, w.actions),
            .calls = calls,
            .quit = shown.quit,
            .model = w.modelOf(.Home).?,
        };
    }

    /// What the runtime holds now, read through its queries and the app core.
    fn ofRuntime(a: Allocator, rt: *Rt, core: *const Core) Seen {
        const views = uim.must(a.alloc(M.View, rt.depth(main)));
        for (views, 0..) |*v, i| v.* = rt.frameAt(main, i).view;
        const running = rt.running(a);
        const calls = uim.must(a.alloc(@typeInfo(@FieldType(Seen, "calls")).pointer.child, running.len));
        for (calls, running) |*c, r| c.* = .{ .id = r.id, .effect = r.effect };
        return .{
            .views = views,
            .revision = rt.revisionOf(main).?,
            .actions = uim.typed.clone(a, rt.availableActions(main)),
            .calls = calls,
            .quit = rt.quitPhase(),
            .model = .{ .pasted = core.pasted, .sneaked = core.sneaked.load(.acquire) },
        };
    }
};

/// The shell, and a recorder of the runtime's: on the core thread it keeps the last picture an
/// event showed, and where the runtime tells it that a message was refused it reads the picture
/// as the runtime holds it, and counts whether it is the last one.
const Shell = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    rt: *Rt,
    core: *const Core,
    copy_id: std.atomic.Value(u64) = .init(0),
    last: ?Seen = null,
    /// Refusals at which the runtime holds the last picture, and those at which it does not.
    same: u32 = 0,
    differs: u32 = 0,
    /// Reports the runtime refused as stale, whose refusal the host drops.
    stale: u32 = 0,

    fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
        const shell: *Shell = @ptrCast(@alignCast(ctx.?));
        shell.copy_id.store(request.call.id, .release);
    }

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event, _: Host.Answers) void {
        const shell: *Shell = @ptrCast(@alignCast(ctx.?));
        if (event == .shown) shell.last = Seen.ofShown(shell.arena.allocator(), event.shown);
    }

    fn heard(_: *anyopaque, _: Rt.Input) void {}

    fn led(ptr: *anyopaque, what: Rt.Led) void {
        const shell: *Shell = @ptrCast(@alignCast(ptr));
        const refused = switch (what.event) {
            .rejected => |r| r,
            else => return,
        };
        if (refused.message == .resolve and refused.reason == .stale) shell.stale += 1;
        const now = Seen.ofRuntime(shell.arena.allocator(), shell.rt, shell.core);
        if (uim.typed.eql(shell.last.?, now)) shell.same += 1 else shell.differs += 1;
    }
};

/// The misuses through a host, then a paste: the shell's copy ends, the executor's save is held,
/// where `sneaks` says it changes what the view shows, and the shell reports its copy again.
fn throughHost(sneaks: bool) !struct { same: u32, differs: u32, stale: u32 } {
    var core: Core = .{};
    var saver: Saver = .{ .core = &core };
    const rt = Rt.create(gpa, .of(&core));
    var shell: Shell = .{ .rt = rt, .core = &core };
    defer shell.arena.deinit();
    rt.recorder = .{ .ptr = &shell, .heard = Shell.heard, .led = Shell.led };
    const routes = [_]Host.Route{.{ .effect = .Save, .executor = Host.Executor.typed(.Save, &saver) }};
    const host = try Host.create(gpa, io, rt, .{
        .routes = &routes,
        .ctx = &shell,
        .onEvent = Shell.onEvent,
        .onEffect = Shell.onEffect,
    });
    defer {
        host.destroy();
        rt.destroy();
    }
    const d = host.driver(.{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    defer d.destroy();
    const first = (try d.start()).?.shown.windows[0].revision;
    try expectRefused(.not_available, try d.send(main, .hidden, {}, first));
    try expectRefused(.stale, try d.send(main, .paste, {}, first - 1));
    try expectRefused(.wrong_payload, try d.sendAny(main, .pick, .none, first));
    // The copy is the shell's; once it ends, the save is the executor's, held.
    _ = try d.send(main, .paste, {}, first);
    const id = shell.copy_id.load(.acquire);
    try expect(id != 0);
    _ = (try d.resolve(id, 1, .{ .result = .Copy })).?;
    if (sneaks) {
        saver.sneak.set(io);
        saver.sneaked.waitUncancelable(io);
    }
    // The late report reaches the runtime, which refuses it as stale; the host hands no event.
    try expect(try d.resolve(id, 1, .{ .result = .Copy }) == null);
    saver.go.set(io);
    saver.sneak.set(io);
    _ = try d.waitForEnd(id);
    _ = try d.send(main, .quit, {}, null);
    try host.waitUntil(.idle, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    return .{ .same = shell.same, .differs = shell.differs, .stale = shell.stale };
}

test "through a host, the runtime holds the last picture where it tells its recorder of a refusal" {
    const seen = try throughHost(false);
    try expectEqual(1, seen.stale);
    try expectEqual(4, seen.same);
    try expectEqual(0, seen.differs);
}

test "through a host, a change no message made is seen at the refusal after it" {
    const seen = try throughHost(true);
    try expectEqual(1, seen.stale);
    try expectEqual(3, seen.same);
    try expectEqual(1, seen.differs);
}
