//! A call that asks the person and waits for the answer (ADR 0251). The operations `Op.Fetch`,
//! blocking, and `Op.Sync`, detached, name the dialog `Ask` in their `asks`; so do `Op.Solo`, the
//! app's, and `Op.Early`, which runs before the first view `Lone` of a window of `Bare`, whose
//! questions can't be asked. The effects `Work` and `Give` end with a result that may carry a question;
//! `step` answers it with `ask`, and the runtime opens `Ask` over the window. Its `submit` and
//! `remember` (`.answer`) hand `step` the answer, by view and action with the action's payload,
//! and the effect after it, `Give`, carries the secret typed into its form; its `refuse`
//! (`.cancel`) hands `step` `Cancelled`, and `Drop` gives up what the effect before left waiting.
//!
//! - A blocking call that asks lets the dialog's actions through, and blocks again once answered;
//!   its entry says `asking`, and `doing` is told of it; a late report of the step that asked is
//!   stale.
//! - A detached call asks over a dialog that is open on top; a second question follows a first.
//! - `.cancel`, the driver's `cancel`, the close of the window and a quit end the question with
//!   `Cancelled`, and close the dialog; `step` may ask for one more effect before the call ends.
//! - A question that can't be asked fails the call with `Internal`: of a task's call, of a call
//!   of no window, of one that stops, at the first step, after an effect that ends its call,
//!   right after a cancelled question, and in a window that shows no view yet.
//! - The stacks count the dialog over every stack its call is in flight under; a simulated
//!   session asks, answers and cancels, and reaches the points of each; a session records and
//!   replays, its log holding no part of the secret. The checks are in check_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const Secret = uim.Secret;

/// What `Work`, `Give` and `End` end with: the question asked of the person, if one is.
pub const Done = struct { question: ?[]const u8 = null };
/// What `Give` hands the effect that asked: the secret typed.
pub const Carry = struct { secret: ?Secret = null };
/// The params of the dialog: the question.
pub const Question = struct { text: []const u8 };
/// The payload of `remember`: how long the secret is kept.
pub const Remember = struct { minutes: u32 };
pub const ReplyForm = struct { secret: ?Secret = null };
pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .open(.Main),
    .state = State,
    .windows = &.{
        .{ .name = .Main, .start = .to(.Home) },
        .{ .name = .Bare, .start = .to(.@"Op.Early") },
    },
    .app = &.{
        .{ .name = .quit, .do = .quit },
        .{ .name = .bare, .do = .open(.Bare) },
        .{ .name = .solo, .do = .to(.@"Op.Solo") },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .forms = &.{.{ .name = .Reply, .type = ReplyForm }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .other, .do = .to(.Other) },
        } },
        // The view of a window of `Bare`, which asks nothing: the app core's forms are of one window.
        .{ .name = .Lone, .kind = .main },
        .{ .name = .Other, .kind = .dialog, .actions = &.{.{ .name = .leave, .do = .back }} },
        .{ .name = .Fetched, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
        .{ .name = .Ask, .kind = .dialog, .form = .Reply, .params = Question, .actions = &.{
            .{ .name = .submit, .do = .answer, .valid_form = true },
            .{ .name = .remember, .do = .answer, .valid_form = true, .payload = Remember },
            .{ .name = .refuse, .do = .cancel },
        } },
    },
    .operations = &.{
        .{
            .name = .@"Op.Fetch",
            .then = .to(.Fetched),
            .cancellable = true,
            .effects = &.{ .Work, .Give, .Drop, .End },
            .asks = &.{.Ask},
        },
        .{
            .name = .@"Op.Sync",
            .mode = .detached,
            .then = .stay,
            .cancellable = true,
            .effects = &.{ .Work, .Give, .Drop },
            .asks = &.{.Ask},
        },
        .{ .name = .@"Op.Solo", .then = .stay, .cancellable = true, .effects = &.{.Work}, .asks = &.{.Ask} },
        .{
            .name = .@"Op.Early",
            .then = .to(.Lone),
            .cancellable = true,
            .effects = &.{.Work},
            .asks = &.{.Ask},
            .errors = &.{.{ .name = .any, .do = .to(.Lone) }},
        },
    },
    .effects = &.{
        .{ .name = .Work, .result = Done },
        .{ .name = .Give, .request = Carry, .result = Done },
        .{ .name = .Drop },
        .{ .name = .End, .result = Done, .ends_call = true },
    },
    .tasks = &.{.{ .name = .Background, .op = .@"Op.Sync", .window = .Main }},
    .other_errors = &.{.Unanswered},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const Log = uim.MessageLog(M);

/// What the app core saw, which a simulation counts across its sessions.
const Seen = struct {
    questions: usize = 0,
    answers: usize = 0,
    cancels: usize = 0,
    /// Questions that ended as their window closed or the app quit.
    stopped: usize = 0,
    drops: usize = 0,
};

/// Where the app core asks a question that can't be asked, beside where it may.
const Misstep = enum {
    none,
    /// Wherever a result carries a question: in a call of a task or of no window, in one that
    /// stops, and before the first view of a window.
    anywhere,
    /// At the first step.
    first,
    /// After `End`, which ends its call.
    after_end,
    /// Right after a question that was cancelled.
    after_cancel,
};

const Core = struct {
    arena: std.heap.ArenaAllocator,
    forms: uim.FormStore(M),
    /// After a question is cancelled, ask for `Drop`; or end at once.
    give_up: bool = true,
    misstep: Misstep = .none,
    /// How the last call ended: "done" or the error's name.
    ended: []const u8 = "",
    /// The action that gave the last answer, and the minutes it said to remember the secret for.
    answered_by: ?std.meta.Tag(M.AnsweredIn(.Ask)) = null,
    minutes: ?u32 = null,
    seen: *Seen,

    fn init(a: Allocator, seen: *Seen) Core {
        return .{ .arena = .init(a), .forms = .init(a), .seen = seen };
    }

    fn deinit(c: *Core) void {
        c.forms.deinit();
        c.arena.deinit();
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    /// A call that asks says so.
    pub fn doing(_: *const Core, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) []const u8 {
        const view = call.asking orelse return "working";
        return std.fmt.allocPrint(a, "asking with {t}", .{view}) catch "asking";
    }

    /// Can a question be asked in `call`? Not in a call of a task or of no window, in one that
    /// stops, nor before the first view of its window.
    fn canAsk(comptime op: M.Operation, call: Rt.StepCall(op)) bool {
        return call.task == null and call.window != null and !call.stopping and op != .@"Op.Early";
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse {
            if (comptime M.asks(op)) if (c.misstep == .first) return .{ .ask = .{ .Ask = .{ .text = "first" } } };
            if (comptime op == .@"Op.Fetch") if (c.misstep == .after_end) return .{ .End = {} };
            return .{ .Work = {} };
        };
        switch (l) {
            .asked => |how| switch (how) {
                // The answer: its form is still open, and the effect after it carries the secret.
                .result => |answer| {
                    c.seen.answers += 1;
                    switch (answer) {
                        .Ask => |in| {
                            c.answered_by = std.meta.activeTag(in);
                            c.minutes = switch (in) {
                                .submit => null,
                                .remember => |r| r.minutes,
                            };
                        },
                    }
                    const typed = c.forms.get(.Reply).?.secret.?;
                    if (comptime @hasField(M.StepOf(op), "Give")) return .{ .Give = .{ .secret = typed } };
                    unreachable;
                },
                .failure => |e| {
                    c.seen.cancels += 1;
                    if (call.stopping) c.seen.stopped += 1;
                    if (c.misstep == .after_cancel) return .{ .ask = .{ .Ask = .{ .text = "again" } } };
                    if (comptime @hasField(M.StepOf(op), "Drop")) if (c.give_up) return .{ .Drop = {} };
                    c.ended = @tagName(e.name);
                    return .{ .fail = e };
                },
            },
            inline else => |how, effect| switch (how) {
                .failure => |e| {
                    c.ended = @tagName(e.name);
                    return .{ .fail = e };
                },
                .result => |done| {
                    const name = @tagName(effect);
                    if (comptime std.mem.eql(u8, name, "Drop")) {
                        c.seen.drops += 1;
                        c.ended = "Cancelled";
                        return .{ .fail = .{ .name = .Cancelled, .cause = "given up" } };
                    } else {
                        const text = done.question orelse {
                            c.ended = "done";
                            return .done;
                        };
                        const ends = comptime std.mem.eql(u8, name, "End");
                        if (!canAsk(op, call) and c.misstep != .anywhere and !ends) {
                            c.ended = "Unanswered";
                            return .{ .fail = .{ .name = .Unanswered, .cause = "no question can be asked here" } };
                        }
                        c.seen.questions += 1;
                        return .{ .ask = .{ .Ask = .{ .text = text } } };
                    }
                },
            },
        }
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        c.forms.edit(form, fields);
    }

    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view)) |form| c.forms.close(form);
    }

    pub fn validate(c: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const typed = if (fields.secret) |s| s.text else "";
        return .{ .fields = fields, .errors = .{ .secret = if (typed.len == 0) "Enter the answer" else null } };
    }
};

const question = "Passphrase for key '/home/ada/.ssh/id_ed25519': ";
const secret = "Qx!9vZ%kW#yP";
const second = "Lm3$Rt8&Bn2*";

/// An effect handed out, read before the next message.
const Held = struct {
    id: u64,
    step: u32,
    task: ?M.Task,
    stopping: bool,
    secret: ?[]const u8 = null,
};

/// A runtime of a core, its one window open.
const Driven = struct {
    seen: Seen = .{},
    core: Core,
    rt: *Rt,
    w: u64,

    fn init(d: *Driven) !void {
        return d.initRecorded(null);
    }

    /// Started, each message told to `recorder`.
    fn initRecorded(d: *Driven, recorder: ?Rt.Recorder) !void {
        d.seen = .{};
        d.core = .init(gpa, &d.seen);
        d.rt = Rt.create(gpa, .of(&d.core));
        d.rt.recorder = recorder;
        try expect(d.rt.start() == .shown);
        d.w = d.rt.windows(d.rt.scratch.allocator())[0].id;
    }

    fn deinit(d: *Driven) void {
        d.rt.destroy();
        d.core.deinit();
    }

    fn send(d: *Driven, comptime action: M.Action) Rt.Event {
        return d.rt.send(d.w, action, {}, null);
    }

    fn top(d: *Driven) M.View {
        return d.rt.top(d.w).?.view;
    }

    fn views(d: *Driven) []const M.View {
        const out = d.rt.scratch.allocator().alloc(M.View, d.rt.depth(d.w)) catch unreachable;
        for (out, 0..) |*v, i| v.* = d.rt.frameAt(d.w, i).view;
        return out;
    }

    fn available(d: *Driven, action: M.Action) bool {
        return d.rt.isAvailable(d.w, action);
    }

    /// The one effect handed out, of `effect`.
    fn handed(d: *Driven, effect: M.Effect) !Held {
        const started = d.rt.takeStarted();
        try expectEqual(1, started.len);
        const r = started[0];
        try expectEqual(effect, r.waitsFor().?);
        var out: Held = .{ .id = r.call.id, .step = r.step, .task = r.call.task, .stopping = r.stopping };
        if (effect == .Give) if (r.effect.?.Give.secret) |s| {
            out.secret = try d.core.arena.allocator().dupe(u8, s.text);
        };
        return out;
    }

    fn nothingHanded(d: *Driven) !void {
        try expectEqual(0, d.rt.takeStarted().len);
    }

    fn asked(d: *Driven, h: Held, comptime effect: M.Effect) Rt.Event {
        const result = @unionInit(M.Result, @tagName(effect), .{ .question = question });
        return d.rt.resolve(h.id, h.step, .{ .result = result });
    }

    fn done(d: *Driven, h: Held, comptime effect: M.Effect) Rt.Event {
        const result = if (effect == .Drop) {} else Done{};
        return d.rt.resolve(h.id, h.step, .{ .result = @unionInit(M.Result, @tagName(effect), result) });
    }

    fn answer(d: *Driven, typed: []const u8) !void {
        try expect(!d.available(.submit));
        _ = d.rt.edit(d.w, .{ .Reply = .{ .secret = .{ .text = typed } } }, null);
        try expect(d.available(.submit));
        try expect(d.send(.submit) == .shown);
    }

    /// The entry of the one call in flight.
    fn entry(d: *Driven) !Rt.Entry {
        const shown = d.rt.refresh().shown;
        try expectEqual(1, shown.running.len);
        return shown.running[0];
    }

    /// The error the window shows, which must be `Internal`, with its cause.
    fn internal(d: *Driven, shown: *const Rt.Shown, window: ?u64) ![]const u8 {
        const shows = if (window) |w| shown.window(w).?.@"error" else shown.@"error";
        const e = shows orelse return error.TestExpectedInternal;
        try expectEqual(.Internal, e.name);
        _ = d;
        return e.cause;
    }
};

fn expectEqualSlices(expected: []const M.View, actual: []const M.View) !void {
    return std.testing.expectEqualSlices(M.View, expected, actual);
}

test "1. a blocking call asks: the dialog's actions get through, the answer goes on, then is followed" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    _ = d.send(.fetch);
    const work = try d.handed(.Work);
    // It blocks: nothing is taken but the close and the quit.
    try expect(!d.available(.other));
    try expect(d.available(.close));
    try expectEqualStrings("working", (try d.entry()).doing);

    _ = d.asked(work, .Work);
    try d.nothingHanded();
    try expectEqualSlices(&.{ .Home, .Ask }, d.views());
    try expectEqualStrings(question, d.rt.top(d.w).?.params.Ask.text);
    // Its entry says it asks, with no effect, and `doing` is told of it; the window waits for the person.
    const asking = try d.entry();
    try expectEqual(.Ask, asking.asking.?);
    try expectEqual(null, asking.effect);
    try expectEqual(.blocking, asking.mode);
    try expectEqualStrings("asking with Ask", asking.doing);
    try expectEqual(null, d.rt.refresh().shown.blocking(d.w));
    // Its actions are taken though the call blocks: the cancel now, the answer once its form is valid.
    try expect(d.available(.refuse));
    try expect(!d.available(.submit));
    try expect(d.available(.close));
    // The view under it is not on top, and a report of the step that asked comes late.
    try expectEqual(.no_such_action, d.send(.fetch).rejected.reason);
    try expectEqual(.stale, d.done(work, .Work).rejected.reason);
    try expect(!d.rt.awaits(work.id));
    try expect(d.rt.isInFlight(work.id));

    try d.answer(secret);
    const give = try d.handed(.Give);
    try expectEqual(work.step + 1, give.step);
    try expectEqualStrings(secret, give.secret.?);
    try expectEqual(.submit, d.core.answered_by.?);
    try expectEqual(null, d.core.minutes);
    try expectEqualSlices(&.{.Home}, d.views());
    // Answered, it blocks again.
    try expectEqual(null, (try d.entry()).asking);
    try expectEqual(.@"Op.Fetch", d.rt.refresh().shown.blocking(d.w).?.op);
    try expect(!d.available(.other));

    _ = d.done(give, .Give);
    try expectEqualStrings("done", d.core.ended);
    try expectEqualSlices(&.{ .Home, .Fetched }, d.views());
    try expectEqual(0, d.rt.refresh().shown.running.len);
}

test "2. a detached call asks over a dialog open on top; the answer names its action, with its payload" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    _ = d.send(.sync);
    const work = try d.handed(.Work);
    // A detached call lets the view's actions through.
    try expect(d.send(.other) == .shown);
    _ = d.asked(work, .Work);
    try expectEqualSlices(&.{ .Home, .Other, .Ask }, d.views());
    try expectEqual(.detached, (try d.entry()).mode);
    // The action with a payload answers in its own type.
    _ = d.rt.edit(d.w, .{ .Reply = .{ .secret = .{ .text = secret } } }, null);
    try expect(d.rt.send(d.w, .remember, Remember{ .minutes = 15 }, null) == .shown);
    try expectEqual(.remember, d.core.answered_by.?);
    try expectEqual(15, d.core.minutes.?);
    const give = try d.handed(.Give);
    try expectEqualStrings(secret, give.secret.?);
    try expectEqualSlices(&.{ .Home, .Other }, d.views());
    _ = d.done(give, .Give);
    try expectEqualStrings("done", d.core.ended);
    try expectEqualSlices(&.{ .Home, .Other }, d.views());
}

test "3. a second question after a first answer" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    _ = d.send(.fetch);
    const work = try d.handed(.Work);
    _ = d.asked(work, .Work);
    try d.answer(secret);
    const give = try d.handed(.Give);
    // The effect that carried the answer asks again: the dialog opens anew, its form empty.
    _ = d.asked(give, .Give);
    try expectEqualSlices(&.{ .Home, .Ask }, d.views());
    try d.answer(second);
    const again = try d.handed(.Give);
    try expectEqual(give.step + 1, again.step);
    try expectEqualStrings(second, again.secret.?);
    _ = d.done(again, .Give);
    try expectEqual(2, d.seen.answers);
    try expectEqualSlices(&.{ .Home, .Fetched }, d.views());
}

test "4. the dialog's cancel: step is handed Cancelled, asks for one more effect, and ends quietly" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    _ = d.send(.fetch);
    _ = d.asked(try d.handed(.Work), .Work);
    try expect(d.send(.refuse) == .shown);
    const drop = try d.handed(.Drop);
    try expect(!drop.stopping);
    try expectEqualSlices(&.{.Home}, d.views());
    try expectEqual(null, (try d.entry()).asking);
    const ended = d.done(drop, .Drop).shown;
    try expectEqualStrings("Cancelled", d.core.ended);
    // The quiet route of `Cancelled`: no error is shown, and the `then` is not followed.
    try expectEqual(null, ended.window(d.w).?.@"error");
    try expectEqualSlices(&.{.Home}, d.views());
    try expectEqual(0, ended.running.len);

    // An app core that asks for none ends the call at once.
    d.core.give_up = false;
    _ = d.send(.sync);
    _ = d.asked(try d.handed(.Work), .Work);
    const at_once = d.send(.refuse).shown;
    try d.nothingHanded();
    try expectEqualStrings("Cancelled", d.core.ended);
    try expectEqual(0, at_once.running.len);
    try expectEqual(null, at_once.window(d.w).?.@"error");
    try expectEqualSlices(&.{.Home}, d.views());
}

test "5. the driver's cancel, the close of the window and a quit reach a call that asks" {
    {
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        _ = d.send(.fetch);
        const work = try d.handed(.Work);
        _ = d.asked(work, .Work);
        try expect(d.rt.cancel(work.id) == .shown);
        const drop = try d.handed(.Drop);
        try expect(!drop.stopping);
        try expectEqualSlices(&.{.Home}, d.views());
        _ = d.done(drop, .Drop);
        try expectEqualStrings("Cancelled", d.core.ended);
    }
    {
        // The close: the question ends stopping, the window waits for the one effect more.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        _ = d.send(.sync);
        _ = d.asked(try d.handed(.Work), .Work);
        const closing = d.send(.close).shown;
        try expect(closing.window(d.w).?.closing);
        const drop = try d.handed(.Drop);
        try expect(drop.stopping);
        try expectEqualSlices(&.{.Home}, d.views());
        const closed = d.done(drop, .Drop).shown;
        try expectEqual(0, closed.windows.len);
        try expectEqual(1, d.seen.cancels);
    }
    {
        // The quit: the same, and the session finishes after it.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        _ = d.send(.fetch);
        _ = d.asked(try d.handed(.Work), .Work);
        try expect(d.rt.send(null, .quit, {}, null) == .shown);
        try expect(d.rt.quitPhase() == .waiting);
        const drop = try d.handed(.Drop);
        try expect(drop.stopping);
        try expect(d.done(drop, .Drop) == .finished);
    }
}

test "6. a call of a task asks nothing; one that asks all the same fails with Internal" {
    var d: Driven = undefined;
    try d.init();
    defer d.deinit();
    _ = d.rt.startTask(d.w, .Background);
    var work = try d.handed(.Work);
    try expectEqual(.Background, work.task.?);
    _ = d.asked(work, .Work);
    try expectEqualStrings("Unanswered", d.core.ended);
    try expectEqualSlices(&.{.Home}, d.views());

    // A call of a task is the app core's: it ends, and nothing opens.
    d.core.misstep = .anywhere;
    d.core.ended = "";
    _ = d.rt.startTask(d.w, .Background);
    work = try d.handed(.Work);
    const shown = d.asked(work, .Work).shown;
    try expectEqual(1, d.seen.questions);
    try expect(!d.rt.isInFlight(work.id));
    try expectEqual(0, shown.running.len);
    try expectEqualSlices(&.{.Home}, d.views());
}

test "7. a question fails its call with Internal at the first step, after an effect that ends it, after a cancel" {
    {
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .first;
        const shown = d.send(.fetch).shown;
        try d.nothingHanded();
        const cause = try d.internal(shown, d.w);
        try expectEqualStrings("Op.Fetch asked with Ask: a call asks where it is handed how an effect ended", cause);
        try expectEqualSlices(&.{.Home}, d.views());
    }
    {
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .after_end;
        _ = d.send(.fetch);
        const shown = d.asked(try d.handed(.End), .End).shown;
        try expectEqualStrings("Op.Fetch asked with Ask: its effect ended its call", try d.internal(shown, d.w));
        try expectEqualSlices(&.{.Home}, d.views());
        try expectEqual(0, shown.running.len);
    }
    {
        // Cancelled, the app core asks again: the call fails, and the dialog is closed.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .after_cancel;
        _ = d.send(.fetch);
        _ = d.asked(try d.handed(.Work), .Work);
        const shown = d.send(.refuse).shown;
        try d.nothingHanded();
        const cause = try d.internal(shown, d.w);
        try expectEqualStrings("Op.Fetch asked with Ask: its question before was cancelled", cause);
        try expectEqualSlices(&.{.Home}, d.views());
        try expectEqual(0, shown.running.len);
    }
}

test "8. a question fails its call with Internal in a call that stops, of no window, and before a first view" {
    {
        // The close reaches the call while its effect is in flight, which then ends with a question.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .anywhere;
        _ = d.send(.sync);
        const work = try d.handed(.Work);
        try expect(d.send(.close).shown.window(d.w).?.closing);
        const closed = d.asked(work, .Work).shown;
        try expectEqual(1, d.seen.questions);
        try d.nothingHanded();
        try expectEqual(0, closed.windows.len);
        try expectEqual(0, closed.running.len);
    }
    {
        // A call of the app's: the app shows the error.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .anywhere;
        _ = d.rt.send(null, .solo, {}, null);
        const shown = d.asked(try d.handed(.Work), .Work).shown;
        const cause = try d.internal(shown, null);
        try expectEqualStrings("Op.Solo asked with Ask: a call of no window has no window to ask in", cause);
        try expectEqual(0, shown.running.len);
        try expectEqualSlices(&.{.Home}, d.views());
    }
    {
        // The call a window of `Bare` starts with, before its first view: it goes on to its error route.
        var d: Driven = undefined;
        try d.init();
        defer d.deinit();
        d.core.misstep = .anywhere;
        _ = d.rt.send(null, .bare, {}, null);
        const windows = d.rt.windows(d.rt.scratch.allocator());
        try expectEqual(2, windows.len);
        const bare = windows[1].id;
        try expectEqual(0, d.rt.depth(bare));
        const shown = d.asked(try d.handed(.Work), .Work).shown;
        const cause = try d.internal(shown, bare);
        try expectEqualStrings("Op.Early asked with Ask: no view is open in its window to ask over", cause);
        try expectEqual(.Lone, d.rt.top(bare).?.view);
        try expectEqual(1, d.rt.depth(bare));
    }
}

test "9. the stacks count the dialog over every stack its call is in flight under" {
    try uim.stacks.expectBounded(M);
    const listing = uim.stacks.listing(M, .{});
    const deepest = listing.deepest(0);
    var names: [8]M.View = undefined;
    for (deepest, 0..) |v, i| names[i] = @fromBackingInt(@intCast(v));
    try expectEqualSlices(&.{ .Home, .Other, .Ask }, names[0..deepest.len]);
    // With a stack of two views at most, the dialog over another is one too many.
    comptime var shallow = machine;
    shallow.max_depth = 2;
    try expectEqualStrings(
        "a window of Main can hold a stack of 3 views, and the machine's max_depth is 2: Home, Other, Ask",
        uim.stacks.problem(uim.Compiled(shallow)).?,
    );
}

const S = uim.sim.Simulation(M);

/// A session the simulator drives: its world ends `Work` and `Give` with a question or without,
/// by its seed, and gives the empty text and the secret for the field `secret`.
const Simulated = struct {
    gpa: Allocator,
    core: Core,
    runtime: *S.Rt,
    world: S.World,
    random: std.Random.DefaultPrng = .init(0),

    pub fn destroy(s: *Simulated) void {
        s.runtime.destroy();
        s.core.deinit();
        s.gpa.destroy(s);
    }

    pub fn begin(s: *Simulated, seed: u64) !void {
        s.random = .init(seed);
    }

    pub fn execute(s: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        if (comptime effect == .Drop) return {};
        return .{ .question = if (s.random.random().boolean()) question else null };
    }

    pub fn candidates(
        _: *Simulated,
        _: Allocator,
        _: S.Place,
        field: []const u8,
        _: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        if (!std.mem.eql(u8, field, "secret")) return null;
        return .{ .bytes = &.{ "", secret } };
    }

    const Make = struct {
        seen: *Seen,

        pub fn make(mk: *const Make, a: Allocator) !*Simulated {
            const s = try a.create(Simulated);
            s.* = .{ .gpa = a, .core = .init(a, mk.seen), .runtime = undefined, .world = .of(s) };
            s.runtime = S.Rt.create(a, .of(&s.core));
            return s;
        }
    };
};

test "10. a simulated session asks, answers and cancels, and every invariant holds" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var seen: Seen = .{};
    const mk: Simulated.Make = .{ .seen = &seen };
    for (0..64) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 80);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
    }
    try expect(seen.questions > 0);
    try expect(seen.answers > 0);
    try expect(seen.cancels > seen.stopped);
    try expect(seen.stopped > 0);
    try expect(seen.drops > 0);

    // An exploration, which prefers an action it never sent, answers more often: the answer waits
    // for an edit that makes the form valid. Its one seed runs on one thread.
    var explored: Seen = .{};
    const one: Simulated.Make = .{ .seen = &explored };
    const found = try S.exploreScheduled(gpa, std.testing.io, &one, &.{1}, .{ .rounds = 200, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    try expect(explored.answers > 10);
    try expect(explored.stopped > 10);
    for ([_]S.Point{
        .{ .action = .{ .view = .Ask, .action = .submit } },
        .{ .action = .{ .view = .Ask, .action = .remember } },
        .{ .action = .{ .view = .Ask, .action = .refuse } },
        .{ .action = .{ .view = .Ask, .action = .close } },
        .{ .closing = .Main },
        .{ .question = .{ .op = .@"Op.Fetch", .view = .Ask } },
        .{ .question = .{ .op = .@"Op.Sync", .view = .Ask } },
        .{ .answered = .{ .op = .@"Op.Fetch", .view = .Ask } },
        .{ .answered = .{ .op = .@"Op.Sync", .view = .Ask } },
        .{ .question_cancelled = .{ .op = .@"Op.Fetch", .view = .Ask } },
        .{ .question_cancelled = .{ .op = .@"Op.Sync", .view = .Ask } },
    }) |p| {
        if (!found.coverage.has(p)) std.debug.print("missed: {f}\n", .{p});
        try expect(found.coverage.has(p));
    }
    // The questions that can't be asked are points all the same, which no session reaches here.
    try expect(!found.coverage.has(.{ .question = .{ .op = .@"Op.Solo", .view = .Ask } }));
    try expect(!found.coverage.has(.{ .question = .{ .op = .@"Op.Early", .view = .Ask } }));

    // Through a host on threads, the same.
    var hosted: Seen = .{};
    const through_host: Simulated.Make = .{ .seen = &hosted };
    for (0..8) |seed| if (try S.simulateHosted(gpa, std.testing.io, &through_host, seed, 200)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    try expect(hosted.questions > 0);
}

/// A session whose world ends `Work` with a question only where the session aims it there: its
/// `Aim` names the question, for `Work` alone.
const Aimed = struct {
    gpa: Allocator,
    core: Core,
    runtime: *S.Rt,
    world: S.World,
    /// How many times `Work` was aimed at the question.
    aimed: *usize,

    pub const Aim = enum { asks };

    pub fn aims(comptime effect: M.Effect) []const Aim {
        return if (effect == .Work) &.{.asks} else &.{};
    }

    pub fn destroy(s: *Aimed) void {
        s.runtime.destroy();
        s.core.deinit();
        s.gpa.destroy(s);
    }

    pub fn execute(s: *Aimed, _: Allocator, comptime effect: M.Effect, job: *S.Job) !M.ResultOf(effect) {
        if (comptime effect == .Drop) return {};
        if (job.aimedAt(Aim)) |aim| {
            s.aimed.* += 1;
            job.endAs(aim);
            return .{ .question = question };
        }
        return .{};
    }

    pub fn candidates(
        _: *Aimed,
        _: Allocator,
        _: S.Place,
        field: []const u8,
        _: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        if (!std.mem.eql(u8, field, "secret")) return null;
        return .{ .bytes = &.{ "", secret } };
    }

    const Make = struct {
        seen: *Seen,
        aimed: *usize,

        pub fn make(mk: *const Make, a: Allocator) !*Aimed {
            const s = try a.create(Aimed);
            s.* = .{ .gpa = a, .core = .init(a, mk.seen), .runtime = undefined, .world = .of(s), .aimed = mk.aimed };
            s.runtime = S.Rt.create(a, .of(&s.core));
            return s;
        }
    };
};

test "10a. an exploration aims an effect at an end its world names, and ends each question both ways" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    // `Work` asks only where it is aimed, and `Give` never: each seed reaches the question of
    // each operation that can ask, and its answer and its cancel, by aiming once per operation.
    for ([_]u64{ 1, 2, 3, 4 }) |seed| {
        var seen: Seen = .{};
        var aimed: usize = 0;
        const mk: Aimed.Make = .{ .seen = &seen, .aimed = &aimed };
        const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{seed}, .{ .rounds = 100, .messages = 30 });
        defer found.deinit();
        if (found.violation) |v| {
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        for ([_]M.Operation{ .@"Op.Fetch", .@"Op.Sync" }) |op| for ([_]S.Point{
            .{ .question = .{ .op = op, .view = .Ask } },
            .{ .answered = .{ .op = op, .view = .Ask } },
            .{ .question_cancelled = .{ .op = op, .view = .Ask } },
        }) |p| {
            if (!found.coverage.has(p)) std.debug.print("seed {d} missed: {f}\n", .{ seed, p });
            try expect(found.coverage.has(p));
        };
        try expect(aimed > 0);
    }

    // A session that is no round of an exploration aims nothing: its world never asks.
    var seen: Seen = .{};
    var aimed: usize = 0;
    const mk: Aimed.Make = .{ .seen = &seen, .aimed = &aimed };
    for (0..8) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 80);
        defer course.deinit();
        try expect(course.problem == null);
    }
    try expectEqual(0, aimed);
    try expectEqual(0, seen.questions);
}

test "11. the points of a question are one per view an operation asks with" {
    var count: usize = 0;
    for (S.points) |p| switch (p) {
        .question, .answered, .question_cancelled => |x| {
            try expectEqual(.Ask, x.view);
            count += 1;
        },
        else => {},
    };
    // Four operations ask with `Ask`.
    try expectEqual(3 * 4, count);
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try text.writer.print("{f}", .{S.Point{ .answered = .{ .op = .@"Op.Fetch", .view = .Ask } }});
    try expectEqualStrings(".{ .answered = .{ .op = .@\"Op.Fetch\", .view = .Ask } }", text.written());
}

/// Does `text` hold no part of the secret two bytes or longer?
fn expectNoPartOfSecret(text: []const u8) !void {
    for (0..secret.len) |from| for (from + 2..secret.len + 1) |to| {
        if (std.mem.indexOf(u8, text, secret[from..to]) != null) {
            std.debug.print("the log holds \"{s}\":\n{s}\n", .{ secret[from..to], text });
            return error.TestSecretInLog;
        }
    };
}

test "12. a session with a question answered records, holds no part of the secret, and replays" {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    {
        var log: Log = .init(&out.writer, {});
        var d: Driven = undefined;
        try d.initRecorded(log.recorder());
        defer d.deinit();
        _ = d.send(.fetch);
        _ = d.asked(try d.handed(.Work), .Work);
        try d.answer(secret);
        const give = try d.handed(.Give);
        try expectEqualStrings(secret, give.secret.?);
        _ = d.done(give, .Give);
        d.rt.recorder = null;
        try expect(!log.failed);
    }
    const text = out.written();
    try expectNoPartOfSecret(text);
    try expect(std.mem.indexOf(u8, text, question) != null);

    var read = try Log.Reader.init(gpa, text);
    defer read.deinit();
    var seen: Seen = .{};
    var fresh: Core = .init(gpa, &seen);
    defer fresh.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    var replay = try read.replaying(again);
    var count: usize = 0;
    var asked = false;
    while (try replay.next()) |r| : (count += 1) {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        if (again.windows(again.scratch.allocator()).len != 0) if (again.top(1)) |top| if (top.view == .Ask) {
            asked = true;
        };
    }
    // start, fetch, the result that asked, the edit, the submit, the result of `Give`
    try expectEqual(6, count);
    try expect(asked);
    try expectEqual(1, seen.answers);
    try expectEqualStrings("done", fresh.ended);
    try expectEqual(.Fetched, again.top(1).?.view);
}
