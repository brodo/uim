//! A question in the progress of a call that runs, answered in a dialog while the call goes on
//! (spike for docs/adr/proposed/git-asks-for-credentials-in-a-dialog.md). The effect `Work` of a
//! detached, cancellable operation reports progress that carries a question; the app core keeps
//! it from `onProgress`, and a view that requires that nothing is asked leaves to the dialog `Ask`,
//! whose form has a secret field. The dialog's submit asks, from a concurrent operation, for the
//! effect `Reply`, which names the call that asked and carries the secret, while that call runs.
//!
//! - The dialog opens from the progress, over the window, and its answer reaches the app core
//!   while the first call runs, as an effect that names it.
//! - The first call's result closes the dialog it opened, by the dialog's own `requires`. The
//!   dialog's Cancel asks for `Reply` without a secret; the runtime's `cancel` of the first call
//!   ends it too, and closes the dialog.
//! - A call a task started is told by its `task`, and opens no dialog.
//! - The dialog opens only where the view on top requires that nothing is asked: over another
//!   dialog with no such `requires` it waits until that one closes. No view opens over whatever is
//!   on top from a fact that is no action, and no action cancels a call, but for a question of a
//!   call: that is `asks` (ADR 0251, asks_test.zig), which this machine doesn't use.
//! - The session records and replays, its log holding no part of the secret.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const Secret = uim.Secret;

/// The progress of `Work`: a question for the person.
pub const Question = struct { text: []const u8 };

/// What `Reply` hands the effect that asked: the call, and the secret, or none for a refusal.
pub const Answer = struct { call: u64, secret: ?Secret = null };

pub const ReplyForm = struct { secret: ?Secret = null };

/// What the dialog shows.
pub const Asked = struct { question: []const u8 };

pub const State = struct { asking: bool = false };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{
        .{ .name = .nothingAsked, .reads = &.{.state(.asking)} },
        .{ .name = .asked, .reads = &.{.state(.asking)} },
    },
    .holds = struct {
        pub fn nothingAsked(waits: bool) bool {
            return !waits;
        }
        pub fn asked(waits: bool) bool {
            return waits;
        }
    },
    .forms = &.{.{ .name = .Reply, .type = ReplyForm }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .requires = .{ .holds = .nothingAsked, .otherwise = .to(.Ask) },
            .actions = &.{
                .{ .name = .work, .do = .to(.@"Op.Work") },
                .{ .name = .other, .do = .to(.Other) },
            },
        },
        .{ .name = .Other, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
        .{
            .name = .Ask,
            .kind = .dialog,
            .form = .Reply,
            .view_model = Asked,
            .requires = .{ .holds = .asked, .otherwise = .back },
            .actions = &.{
                .{ .name = .submit, .do = .to(.@"Op.Reply"), .valid_form = true },
                .{ .name = .refuse, .do = .to(.@"Op.Refuse") },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Work", .mode = .detached, .cancellable = true, .then = .stay, .effects = &.{.Work} },
        .{ .name = .@"Op.Reply", .mode = .concurrent, .then = .back, .effects = &.{.Reply} },
        .{ .name = .@"Op.Refuse", .mode = .concurrent, .then = .back, .effects = &.{.Reply} },
    },
    .effects = &.{
        .{ .name = .Work, .progress = Question },
        .{ .name = .Reply, .request = Answer },
    },
    .tasks = &.{.{ .name = .Background, .op = .@"Op.Work" }},
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const Log = uim.MessageLog(M);
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    forms: uim.FormStore(M) = .init(gpa),
    /// The question a call the person started asked, and that call.
    question: ?[]const u8 = null,
    asker: ?u64 = null,
    /// How the last call of `Op.Work` ended: "done" or the error's name.
    ended: []const u8 = "",

    fn deinit(c: *Core) void {
        c.forms.deinit();
        c.arena.deinit();
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .asking = c.question != null };
    }

    /// A question of a call the person started is kept, with the call; one of a task's is not.
    pub fn onProgress(c: *Core, comptime op: M.Operation, call: Rt.Call(op), data: M.StepProgress(op)) void {
        if (comptime op != .@"Op.Work") return;
        if (call.task != null) return;
        c.question = must(c.arena.allocator().dupe(u8, data.Work.text));
        c.asker = call.id;
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        switch (op) {
            .@"Op.Work" => {
                const l = last orelse return .{ .Work = {} };
                // Whatever ended the call, what it asked is no longer asked.
                if (c.asker == call.id) {
                    c.question = null;
                    c.asker = null;
                }
                switch (l.Work) {
                    .result => {
                        c.ended = "done";
                        return .done;
                    },
                    .failure => |e| {
                        c.ended = @tagName(e.name);
                        return .{ .fail = e };
                    },
                }
            },
            .@"Op.Reply", .@"Op.Refuse" => {
                if (last != null) return .done;
                const asker = c.asker.?;
                const typed = if (op == .@"Op.Reply") c.forms.get(.Reply).?.secret.? else null;
                c.question = null;
                c.asker = null;
                return .{ .Reply = .{ .call = asker, .secret = typed } };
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

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime view != .Ask) return {};
        return .{ .question = c.question orelse "" };
    }
};

const question = "Password for 'https://ada@example.com': ";
const secret = "Qx!9vZ%kW#yP";

/// An effect handed out, as an executor keeps it: the call, its step, and the request, valid until
/// the next message.
const Handed = struct {
    call: struct { id: u64, task: ?M.Task },
    step: u32,
    effect: ?M.Request,
};

/// The one effect handed out, of `effect`.
fn handedOut(rt: One, effect: M.Effect) !Handed {
    const started = rt.inner.takeStarted();
    try expectEqual(1, started.len);
    try expectEqual(effect, std.meta.activeTag(started[0].effect.?));
    const r = started[0];
    return .{ .call = .{ .id = r.call.id, .task = r.call.task }, .step = r.step, .effect = r.effect };
}

/// Starts `Op.Work` and reports the question in its progress; returns its effect.
fn asking(rt: One) !Handed {
    _ = rt.start();
    _ = rt.send(.work, {}, null);
    const work = try handedOut(rt, .Work);
    _ = rt.progress(work.call.id, work.step, .{ .Work = .{ .text = question } });
    return work;
}

test "the progress of a detached call opens a dialog, whose answer names the call while it runs" {
    var core: Core = .{};
    defer core.deinit();
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    const work = try asking(rt);

    // The dialog is over the window, with the question and a form with a secret field.
    const shown = rt.refresh().shown;
    try expectEqual(.Ask, rt.top().?.view);
    try expectEqual(2, shown.stack.len);
    try expectEqualStrings(question, shown.stack[1].view_model.Ask.question);
    try expect(!shown.form.?.checked.Reply.valid());
    try expectEqual(1, shown.running.len);

    // Typed and submitted while the call runs: an effect that names the call, with the secret.
    _ = rt.edit(.{ .Reply = .{ .secret = .{ .text = secret } } }, null);
    _ = rt.send(.submit, {}, null);
    const reply = try handedOut(rt, .Reply);
    try expectEqual(work.call.id, reply.effect.?.Reply.call);
    try expectEqualStrings(secret, reply.effect.?.Reply.secret.?.text);
    try expectEqual(.Home, rt.top().?.view);
    _ = rt.resolve(reply.call.id, reply.step, .{ .result = .Reply });

    // The first call goes on, and ends.
    try expectEqual(1, rt.refresh().shown.running.len);
    _ = rt.resolve(work.call.id, work.step, .{ .result = .Work });
    try expectEqualStrings("done", core.ended);
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(0, rt.refresh().shown.running.len);
}

test "the call's result closes the dialog it opened" {
    var core: Core = .{};
    defer core.deinit();
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    const work = try asking(rt);
    try expectEqual(.Ask, rt.top().?.view);
    _ = rt.edit(.{ .Reply = .{ .secret = .{ .text = "half" } } }, null);
    const failed = rt.resolve(work.call.id, work.step, .{ .failure = .{ .name = .Internal, .cause = "gone" } });
    try expectEqual(.Home, rt.top().?.view);
    try expectEqualStrings("gone", failed.shown.@"error".?.cause);
    try expectEqual(null, core.forms.get(.Reply));
}

test "Cancel of the dialog refuses the question, and the runtime's cancel ends the call that asked" {
    var core: Core = .{};
    defer core.deinit();
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();

    // The dialog's Cancel: the effect, without a secret, for the executor to refuse the question.
    var work = try asking(rt);
    _ = rt.send(.refuse, {}, null);
    const refusal = try handedOut(rt, .Reply);
    try expectEqual(work.call.id, refusal.effect.?.Reply.call);
    try expectEqual(null, refusal.effect.?.Reply.secret);
    try expectEqual(.Home, rt.top().?.view);
    _ = rt.resolve(refusal.call.id, refusal.step, .{ .result = .Reply });
    _ = rt.resolve(work.call.id, work.step, .{ .failure = .{ .name = .Internal, .cause = "refused" } });

    // The runtime's cancel of the call, while the dialog is open: a shell's, not an action's.
    _ = rt.send(.work, {}, null);
    work = try handedOut(rt, .Work);
    _ = rt.progress(work.call.id, work.step, .{ .Work = .{ .text = question } });
    try expectEqual(.Ask, rt.top().?.view);
    const marked = rt.cancel(work.call.id).shown;
    try expect(marked.running[0].cancelling);
    try expectEqual(.Ask, rt.top().?.view);
    const ended = rt.resolve(work.call.id, work.step, .{ .failure = .{ .name = .Cancelled } });
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(null, ended.shown.@"error");
    try expectEqualStrings("Cancelled", core.ended);
}

test "a call a task started asks nothing" {
    var core: Core = .{};
    defer core.deinit();
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.startTask(.Background);
    const work = try handedOut(rt, .Work);
    try expectEqual(.Background, work.call.task.?);
    _ = rt.progress(work.call.id, work.step, .{ .Work = .{ .text = question } });
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(null, core.question);
    _ = rt.resolve(work.call.id, work.step, .{ .failure = .{ .name = .Internal, .cause = "no answer" } });
    try expectEqual(.Home, rt.top().?.view);
}

test "over a dialog that doesn't require that nothing is asked, the question waits until it closes" {
    var core: Core = .{};
    defer core.deinit();
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.work, {}, null);
    const work = try handedOut(rt, .Work);
    _ = rt.send(.other, {}, null);
    _ = rt.progress(work.call.id, work.step, .{ .Work = .{ .text = question } });
    try expectEqual(.Other, rt.top().?.view);
    _ = rt.send(.close, {}, null);
    try expectEqual(.Ask, rt.top().?.view);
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

test "a session with a question answered records, holds no part of the secret, and replays" {
    var core: Core = .{};
    defer core.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    {
        const rt = One.create(gpa, .of(&core));
        defer rt.destroy();
        var log: Log = .init(&out.writer, {});
        rt.inner.recorder = log.recorder();
        const work = try asking(rt);
        _ = rt.edit(.{ .Reply = .{ .secret = .{ .text = secret } } }, null);
        _ = rt.send(.submit, {}, null);
        const reply = try handedOut(rt, .Reply);
        _ = rt.resolve(reply.call.id, reply.step, .{ .result = .Reply });
        _ = rt.resolve(work.call.id, work.step, .{ .result = .Work });
        rt.inner.recorder = null;
        try expect(!log.failed);
    }
    const text = out.written();
    try expectNoPartOfSecret(text);
    try expect(std.mem.indexOf(u8, text, question) != null);

    var read = try Log.Reader.init(gpa, text);
    defer read.deinit();
    var fresh: Core = .{};
    defer fresh.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    var replay = try read.replaying(again);
    var count: usize = 0;
    var opened_dialog = false;
    while (try replay.next()) |r| : (count += 1) {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
        if (again.top(One.R.One.window)) |top| if (top.view == .Ask) {
            opened_dialog = true;
        };
    }
    // start, work, its progress, the edit, submit, the reply's result, the work's result
    try expectEqual(7, count);
    try expect(opened_dialog);
    try expectEqualStrings("done", fresh.ended);
    try expectEqual(.Home, again.top(One.R.One.window).?.view);
}
