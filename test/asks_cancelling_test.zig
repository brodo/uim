//! A question asked while its call is being cancelled is cancelled at once, and every hook of a
//! call says whether it is being cancelled (docs/adr/0266-a-question-of-a-call-that-is-cancelling-is-cancelled.md).
//! The operations `Op.Sync`, detached, and `Op.Fetch`, blocking, ask with `Ask` (ADR 0251); the
//! effect `Work` ends with a result that may carry a question, and `Drop` gives up what it left
//! waiting.
//!
//! - A cancel pressed while the effect is in flight, and the effect ends with a question all the
//!   same: no dialog opens, `step` is handed the question cancelled in the same message, asks for
//!   `Drop`, unmarked, and the call ends by its quiet route, the views as they were.
//! - `StepCall(op)` and `Call(op)` carry the mark, as `Running` does: `step` handed the result
//!   that came too late sees it, and `doing` says so.
//! - An effect asked for while the mark holds is asked for with the mark held, which a host starts
//!   cancelled, and the mark holds until a step ends with `Cancelled`.
//! - A question asked after the question cancelled at once fails the call with `Internal`.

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

const Core = struct {
    /// Questions asked, and dialogs opened and closed.
    questions: usize = 0,
    opened: usize = 0,
    closed: usize = 0,
    /// Whether the call was marked as cancelling at the step handed the result of `Work`, and at
    /// the step handed the end of its question.
    marked_at_result: ?bool = null,
    marked_at_asked: ?bool = null,
    /// Asks again where its question was cancelled, in place of giving up.
    ask_again: bool = false,
    /// How the last call ended: "done" or the error's name.
    ended: []const u8 = "",

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn doing(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) []const u8 {
        return if (call.cancelling) "Cancelling" else "Working";
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Work = {} };
        switch (l) {
            .Work => |how| switch (how) {
                .result => |done| {
                    c.marked_at_result = call.cancelling;
                    // `read()` copies the mark.
                    std.debug.assert(call.read().cancelling == call.cancelling);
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
            .asked => |how| {
                c.marked_at_asked = call.cancelling;
                // A step handed the end of its question waits for no effect.
                std.debug.assert(call.step == null and call.effect == null and call.asking == null);
                switch (how) {
                    .result => {
                        c.ended = "done";
                        return .done;
                    },
                    // Cancelled: what `Work` left waiting is given up.
                    .failure => |e| {
                        std.debug.assert(e.name == .Cancelled);
                        if (c.ask_again) return .{ .ask = .{ .Ask = .{ .text = question } } };
                        return .{ .Drop = {} };
                    },
                }
            },
            .Drop => {
                c.ended = "Cancelled";
                return .{ .fail = .{ .name = .Cancelled, .cause = "given up" } };
            },
        }
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        if (view == .Ask) c.opened += 1;
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (view == .Ask) c.closed += 1;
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

test "a cancel pressed as the effect ends with a question: no dialog opens, and one Cancel ends the call" {
    inline for (.{ .sync, .fetch }) |action| {
        var core: Core = .{};
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        _ = rt.start();
        _ = rt.send(action, {}, null);
        const work, _ = try handed(rt, .Work);

        // Cancel: the call is marked, and its hooks see it; the effect had asked already.
        const cancelled = rt.cancel(work.id);
        try expectEqual(1, cancelled.shown.running.len);
        try expect(cancelled.shown.running[0].cancelling);
        try expectEqualStrings("Cancelling", cancelled.shown.running[0].doing);
        const asked = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .question = question } } });

        // The question is asked and cancelled at once: no dialog, and `step` gives up.
        try expectEqual(1, core.questions);
        try expectEqual(true, core.marked_at_result.?);
        try expectEqual(false, core.marked_at_asked.?);
        try expectEqual(0, core.opened);
        try expectEqual(0, core.closed);
        try expectEqual(.Home, rt.top().?.view);
        try expectEqual(1, asked.shown.running.len);
        try expectEqual(null, asked.shown.running[0].asking);
        try expect(!asked.shown.running[0].cancelling);

        // What `Work` left waiting is given up, unmarked, and the call ends by its quiet route.
        const drop, const drop_cancelled = try handed(rt, .Drop);
        try expect(!drop_cancelled);
        const ended = rt.resolve(drop.id, drop.step, .{ .result = .Drop });
        try expectEqualStrings("Cancelled", core.ended);
        try expectEqual(.Home, rt.top().?.view);
        try expectEqual(null, ended.shown.@"error");
        try expectEqual(0, ended.shown.running.len);
    }
}

test "a question of a call not being cancelled opens its dialog" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.fetch, {}, null);
    const work, _ = try handed(rt, .Work);
    _ = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .question = question } } });
    try expectEqual(false, core.marked_at_result.?);
    try expectEqual(.Ask, rt.top().?.view);
    try expectEqual(1, core.opened);
}

test "an effect asked for while the mark holds is asked for cancelled" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.sync, {}, null);
    const work, _ = try handed(rt, .Work);
    _ = rt.cancel(work.id);
    // Too late: the effect ended with a result, which `step` sees marked, and it asks for the
    // next, which is handed out with the mark held, for the host to start it cancelled.
    _ = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .more = true } } });
    try expectEqual(true, core.marked_at_result.?);
    const next, const next_cancelled = try handed(rt, .Work);
    try expect(next_cancelled);
    // The mark holds until a step ends with `Cancelled`.
    const ended = rt.resolve(next.id, next.step, .{ .failure = .{ .name = .Cancelled, .cause = "stopped" } });
    try expect(!rt.isCancelling(next.id));
    try expectEqualStrings("Cancelled", core.ended);
    try expectEqual(null, ended.shown.@"error");
}

test "a question asked after one cancelled at once fails the call with Internal" {
    var core: Core = .{ .ask_again = true };
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.fetch, {}, null);
    const work, _ = try handed(rt, .Work);
    _ = rt.cancel(work.id);
    const ended = rt.resolve(work.id, work.step, .{ .result = .{ .Work = .{ .question = question } } });
    try expectEqual(0, core.opened);
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(0, ended.shown.running.len);
    try expectEqual(.Internal, ended.shown.@"error".?.name);
}
