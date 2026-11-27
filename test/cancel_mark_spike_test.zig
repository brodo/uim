//! A cancel pressed while the effect of a call that asks is in flight, and the effect ends with a
//! question all the same (spike for docs/adr/proposed/a-question-of-a-call-that-is-cancelling-is-cancelled.md).
//! The operations `Op.Sync`, detached, and `Op.Fetch`, blocking, ask with `Ask` (ADR 0251); the
//! effect `Work` ends with a result that may carry a question, and `Drop` gives up what it left
//! waiting.
//!
//! - The call is marked as cancelling, and the effect ends with a question: `step` is handed the
//!   result with no word of the mark, asks, and the dialog opens over the window while the call's
//!   entry says both `asking` and `cancelling`. Cancel has to be pressed a second time.
//! - Neither `StepCall(op)` nor `Call(op)` has the mark; `Running` has it.
//! - An effect asked for while the mark holds is asked for with the mark held, which a host starts
//!   cancelled: the rule a question asked while it holds would follow.
//! - The runtime's `cancel` of a call that asks, sent at once after the question, ends it as the
//!   one Cancel the person pressed should: `step` is handed `Cancelled`, asks for `Drop`, and the
//!   call ends by its quiet route, the views as they were. Only the dialog opened and closed
//!   between, which a question cancelled in the message that asked it never would.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// What `Work` ends with: the question asked of the person, if one is, and whether there is
/// more to work on, which another `Work` does.
pub const Done = struct { question: ?[]const u8 = null, more: bool = false };
/// The params of the dialog: the question.
pub const Question = struct { text: []const u8 };
pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
        } },
        .{ .name = .Ask, .kind = .dialog, .params = Question, .actions = &.{
            .{ .name = .submit, .do = .answer },
            .{ .name = .refuse, .do = .cancel },
        } },
    },
    .operations = &.{
        .{
            .name = .@"Op.Sync",
            .mode = .detached,
            .then = .stay,
            .cancellable = true,
            .effects = &.{ .Work, .Drop },
            .asks = &.{.Ask},
        },
        .{
            .name = .@"Op.Fetch",
            .then = .stay,
            .cancellable = true,
            .effects = &.{ .Work, .Drop },
            .asks = &.{.Ask},
        },
    },
    .effects = &.{
        .{ .name = .Work, .result = Done },
        .{ .name = .Drop },
    },
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

comptime {
    // What `step` and the other hooks of a call are handed says nothing of a cancel; the entry of
    // a call in flight does.
    std.debug.assert(!@hasField(Rt.StepCall(.@"Op.Sync"), "cancelling"));
    std.debug.assert(!@hasField(Rt.Call(.@"Op.Sync"), "cancelling"));
    std.debug.assert(@hasField(Rt.Running, "cancelling"));
}

const Core = struct {
    /// Questions asked, and dialogs opened.
    questions: usize = 0,
    opened: usize = 0,
    /// How the last call ended: "done" or the error's name.
    ended: []const u8 = "",

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Work = {} };
        switch (l) {
            .Work => |how| switch (how) {
                .result => |done| {
                    // The result carries a question: nothing here says that Cancel was pressed.
                    const text = done.question orelse {
                        if (done.more) return .{ .Work = {} };
                        c.ended = "done";
                        return .done;
                    };
                    c.questions += 1;
                    return .{ .ask = .{ .Ask = .{ .text = text } } };
                },
                .failure => |e| {
                    c.ended = @tagName(e.name);
                    return .{ .fail = e };
                },
            },
            .asked => |how| switch (how) {
                .result => {
                    c.ended = "done";
                    return .done;
                },
                // Cancelled: what `Work` left waiting is given up.
                .failure => return .{ .Drop = {} },
            },
            .Drop => {
                c.ended = "Cancelled";
                return .{ .fail = .{ .name = .Cancelled, .cause = "given up" } };
            },
        }
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (view == .Ask) c.opened += 1;
    }
};

const question = "Password for 'https://ada@example.com': ";

/// An effect handed out: its call and its step.
const Held = struct { id: u64, step: u32 };

/// The one effect handed out, of `effect`, and whether its call was marked as cancelling as it
/// was handed out, which a host starts cancelled.
fn handed(rt: One, effect: M.Effect) !struct { Held, bool } {
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    try expectEqual(effect, started[0].waitsFor().?);
    const id = started[0].call.id;
    return .{ .{ .id = id, .step = started[0].step }, rt.isCancelling(id) };
}

/// The one call in flight.
fn entry(rt: One) !Rt.Running {
    const running = rt.running(rt.inner.scratch.allocator());
    try expectEqual(1, running.len);
    return running[0];
}

test "a cancel pressed as the effect ends with a question: the dialog opens, and Cancel is pressed again" {
    inline for (.{ .sync, .fetch }) |action| {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        _ = rt.send(action, {}, null);
        const work, _ = try handed(rt, .Work);

        // Cancel: the call is marked, and the executor is told; git had asked already.
        try expect(rt.cancel(work.id) == .shown);
        try expect((try entry(rt)).cancelling);
        _ = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .question = question } } });

        // The question is asked: the dialog is over the window, and the call is still marked.
        try expectEqual(1, core.questions);
        try expectEqual(.Ask, rt.top().?.view);
        const asking = try entry(rt);
        try expectEqual(.Ask, asking.asking.?);
        try expect(asking.cancelling);

        // The second Cancel ends it, as the first should have.
        _ = rt.send(.refuse, {}, null);
        const drop, const drop_cancelled = try handed(rt, .Drop);
        try expect(!drop_cancelled);
        const ended = rt.resolve(drop.id, drop.step, .{ .result = .Drop });
        try expectEqualStrings("Cancelled", core.ended);
        try expectEqual(.Home, rt.top().?.view);
        try expectEqual(null, ended.shown.@"error");
        try expectEqual(0, ended.shown.running.len);
    }
}

test "an effect asked for while the mark holds is asked for cancelled" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.sync, {}, null);
    const work, _ = try handed(rt, .Work);
    _ = rt.cancel(work.id);
    // Too late: the effect ended with a result, and `step` asks for the next, which is handed out
    // with the mark held, for the host to start it cancelled.
    _ = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .more = true } } });
    const next, const next_cancelled = try handed(rt, .Work);
    try expect(next_cancelled);
    // The mark holds until a step ends with `Cancelled`.
    const ended = rt.resolve(next.id, next.step, .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } });
    try expect(!rt.isCancelling(next.id));
    try expectEqualStrings("Cancelled", core.ended);
    try expectEqual(null, ended.shown.@"error");
}

test "the driver's cancel at once after the question ends it as one Cancel should" {
    inline for (.{ .sync, .fetch }) |action| {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        _ = rt.send(action, {}, null);
        const work, _ = try handed(rt, .Work);
        _ = rt.cancel(work.id);
        _ = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .question = question } } });

        // What the runtime would do in the message that asked, done in the next by the driver.
        try expect(rt.isCancelling(work.id));
        _ = rt.cancel(work.id);
        try expectEqual(.Home, rt.top().?.view);
        const drop, const drop_cancelled = try handed(rt, .Drop);
        try expect(!drop_cancelled);
        const ended = rt.resolve(drop.id, drop.step, .{ .result = .Drop });
        try expectEqualStrings("Cancelled", core.ended);
        try expectEqual(null, ended.shown.@"error");
        try expectEqual(0, ended.shown.running.len);
        // The dialog opened and closed between the two messages.
        try expectEqual(1, core.opened);
    }
}
