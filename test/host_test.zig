//! The host and the C ABI on a small machine: messages from many threads,
//! events through the callback, executors on worker threads, shell effects,
//! cancelling, the runs of sources and queries.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const recording = @import("recorder.zig");
const types = @import("host_machine.zig");
const g = types.M;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
/// The one window of the machine, which names none: what every message to a window names.
const main = uim.runtime.main_window;
const Job = Host.Job;
const abi = uim.abi;
const Held = uim.cabi.Held;
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The app core. Only the core thread touches it; tests read it through view models.
const Core = struct {
    a: Allocator,
    /// "Op.A ok", "Op.A ok 3" with the result's `n`, or "Op.A Name" for an error.
    applied: std.ArrayList([]const u8) = .empty,
    progress: i64 = 0,
    external: i64 = 0,
    /// What the sources are asked to do: the notification `want` sets it.
    wanted: struct { shell: bool = false, tick: u64 = 0, pulse: u64 = 0, folders: []const types.Subject = &.{} } = .{},

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) types.State {
        return .{ .shell = c.wanted.shell };
    }

    /// An interval while one is wanted, and a run per folder.
    pub fn sources(
        c: *const Core,
        _: Allocator,
        comptime source: g.Source,
        _: ?g.WindowRef,
    ) g.SourceRequestsOf(source) {
        return switch (source) {
            .Ticking, .Pulse => {
                const ms = if (source == .Ticking) c.wanted.tick else c.wanted.pulse;
                if (ms == 0) return null;
                return .{ .milliseconds = ms };
            },
            .Folder => c.wanted.folders,
            .Shell => unreachable, // without a type of request
        };
    }

    pub fn onSourceEnded(
        c: *Core,
        comptime source: g.Source,
        _: ?g.WindowRef,
        request: g.SourceRequestOf(source),
        err: ?Rt.OpError,
    ) void {
        const name = if (err) |e| @tagName(e.name) else "nothing";
        const at = if (@TypeOf(request) == types.Subject) request.item else "";
        must(c.applied.append(c.a, must(c.a.print("ended {t} {s} {s}", .{ source, at, name }))));
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: g.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        var fields: g.Context = .{};
        uim.typed.merge(&fields, call.action);
        const n = fields.n;
        return .{ .request = .{ .n = n } };
    }

    /// An item of its own for each operation, so that the calls of one operation run one at a time
    /// and those of two run beside each other.
    pub fn subject(_: *const Core, _: Allocator, comptime op: g.Operation, _: Rt.Call(op)) g.Subject {
        return .{ .item = "/item/" ++ @tagName(op) };
    }

    /// The one effect of the operation, with the call's request, then done with its result, or
    /// failed with its error; asked again after `Store.Failed`.
    pub fn step(c: *Core, _: Allocator, comptime op: g.Operation, call: Rt.StepCall(op), last: ?g.Last(op)) g.Next(op) {
        // A paste copies, the shell's effect, and then saves, an executor's.
        if (comptime op == .@"Op.Paste") {
            const l = last orelse return .{ .Copy = call.request };
            return switch (l) {
                .Copy => .{ .Save = call.request },
                .Save => {
                    must(c.applied.append(c.a, "Op.Paste ok"));
                    return .done;
                },
            };
        }
        const effect = comptime uim.compile.tagNames(g.EffectOf(op))[0];
        const l = last orelse return @unionInit(g.Next(op), effect, call.request);
        switch (@field(l, effect)) {
            .result => |result| {
                const text = if (result.n) |v| c.a.print("{t} ok {d}", .{ op, v }) else c.a.print("{t} ok", .{op});
                must(c.applied.append(c.a, must(text)));
                return .done;
            },
            .failure => |err| {
                if (err.name == .@"Store.Failed") return @unionInit(g.Next(op), effect, call.request);
                must(c.applied.append(c.a, must(c.a.print("{t} {t}", .{ op, err.name }))));
                return .{ .fail = err };
            },
        }
    }

    pub fn applyError(c: *Core, comptime op: g.Operation, _: Rt.Call(op), err: Rt.OpError) void {
        must(c.applied.append(c.a, must(c.a.print("{t} {t}", .{ op, err.name }))));
    }

    pub fn onProgress(c: *Core, comptime op: g.Operation, _: Rt.Call(op), data: g.StepProgress(op)) void {
        switch (data) {
            inline else => |of_effect| if (@TypeOf(of_effect) != void) {
                c.progress += of_effect.n;
            },
        }
    }

    pub fn onExternal(c: *Core, comptime kind: g.NotificationKind, _: ?g.WindowRef, data: g.NotificationOf(kind)) void {
        c.external += 1;
        switch (kind) {
            .want => {
                if (data.shell) |on| c.wanted.shell = on;
                if (data.tick) |ms| c.wanted.tick = ms;
                if (data.pulse) |ms| c.wanted.pulse = ms;
                if (data.folders) |folders| c.wanted.folders = uim.typed.clone(c.a, folders);
            },
            .changed, .seen => must(c.applied.append(c.a, must(c.a.print("{t} {d}", .{ kind, data.n })))),
            else => {},
        }
    }

    /// No view has the form, so it is never asked for.
    pub fn validate(_: *const Core, _: Allocator, comptime form: g.Form, _: g.WindowRef) Rt.Checked(form) {
        unreachable;
    }

    /// The last three outcomes, and how many there were.
    pub fn viewModel(
        c: *const Core,
        a: Allocator,
        comptime view: g.View,
        _: g.WindowRef,
        _: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
        _: []const Rt.Running,
    ) g.ViewModelOf(view) {
        const items = c.applied.items;
        return .{
            .last = must(a.dupe([]const u8, items[items.len -| 3..])),
            .settled = @intCast(items.len),
            .progress = c.progress,
            .external = c.external,
        };
    }

    pub fn slice(
        _: *const Core,
        a: Allocator,
        comptime view: g.View,
        comptime list: g.List,
        _: g.WindowRef,
        _: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
        offset: usize,
        limit: usize,
    ) ?[]const g.ItemOf(list) {
        if (view == .Err) return null;
        const rows = must(a.alloc(g.ItemOf(list), limit));
        for (rows, offset..) |*row, i| row.* = .{ .n = @intCast(i) };
        return rows;
    }
};

/// The executor: answers with the payload's `n`. While `held`, a request
/// stays in flight until it is cancelled.
const Gate = struct {
    io: Io,
    held: std.atomic.Value(bool) = .init(false),
    runs: std.atomic.Value(usize) = .init(0),
    stopped: Count = .{},
    told: std.atomic.Value(usize) = .init(0),

    pub fn run(gate: *Gate, comptime effect: g.Effect, job: *Job, request: g.RequestOf(effect)) !g.ResultOf(effect) {
        _ = gate.runs.fetchAdd(1, .monotonic);
        try expect(std.mem.startsWith(u8, job.subject.?.item, "/item/"));
        while (gate.held.load(.acquire)) {
            if (job.isCancelled()) {
                gate.stopped.add();
                return error.Canceled;
            }
            try gate.io.sleep(.fromMilliseconds(1), .awake);
        }
        if (effect == .Push) job.progress(.{ .Push = .{ .n = 5 } });
        // An error only the app core raises, which no executor may report.
        if ((request.n orelse 0) == 13) return job.fail(.@"Input.Invalid", "thirteen");
        return .{ .n = request.n };
    }

    pub fn cancel(gate: *Gate, _: *Job) void {
        _ = gate.told.fetchAdd(1, .monotonic);
    }
};

/// The runner of the folders: a run posts one change of its folder, then waits until it is off.
/// The run of "/gone" ends at once with an error.
const Watcher = struct {
    io: Io,
    /// How many runs began, were told they are off, and returned.
    began: Count = .{},
    told: Count = .{},
    returned: Count = .{},

    pub fn run(w: *Watcher, run_of: *Host.Run, folder: types.Subject) !void {
        w.began.add();
        defer w.returned.add();
        if (std.mem.eql(u8, folder.item, "/gone")) return run_of.fail(.@"Store.Failed", "the folder is gone");
        _ = run_of.post(.changed, .{ .n = @intCast(folder.item.len) });
        while (!run_of.isOff()) try w.io.sleep(.fromMilliseconds(1), .awake);
    }

    pub fn off(w: *Watcher, _: *Host.Run) void {
        w.told.add();
    }
};

/// A count kept on the host's threads, which a test waits for.
const Count = struct {
    n: recording.Recorder(usize) = .{ .io = std.testing.io, .seen = 0 },

    fn add(c: *Count) void {
        c.n.lock().* += 1;
        c.n.unlock();
    }

    fn load(c: *Count) usize {
        defer c.n.unlock();
        return c.n.lock().*;
    }

    /// Waits until the count is `n`, for at most 20 s.
    fn reaches(c: *Count, n: usize) !void {
        return c.n.wait(n, is);
    }

    fn is(count: *usize, n: usize) ?void {
        return if (count.* == n) {} else null;
    }
};

/// Writes an event of the ABI as one JSON object with a `type`, for the tests to search,
/// with the names of the ids it carries:
/// - `shown`: `view`, `kind`, `params`, `stack`, `error` (null or `name` and `cause`),
///   `viewModel`, `actions`, `blocking` (null or the operation of the blocking request),
///   `running` (each with `id`, `op`, `mode`, `task`, `cancellable`, `cancelling`) and `revision`
/// - `rejected`: `action`, a label of the message, `reason` and `detail`
/// - `finished`
/// - `failed`: `reason` and `cause`
fn describe(w: *Io.Writer, event: *const abi.Event) Io.Writer.Error!void {
    var s: std.json.Stringify = .{ .writer = w };
    try s.beginObject();
    try s.objectField("type");
    try s.write(@tagName(event.type));
    switch (event.type) {
        .shown => {
            const shown = event.shown.?;
            // The machine names no windows: its one window is open from the start to the end.
            const one = shown.window(main).?;
            const top = one.top() orelse {
                try s.objectField("view");
                try s.write(null);
                return s.endObject();
            };
            try s.objectField("view");
            try s.write(g.machine.views[top.view_id].name);
            try s.objectField("kind");
            try s.write(@tagName(top.kind));
            try s.objectField("params");
            try s.write(top.params != null);
            try s.objectField("stack");
            try s.beginArray();
            for (one.stack[0..one.stack_len]) |open| try s.write(g.machine.views[open.view_id].name);
            try s.endArray();
            try s.objectField("error");
            if (one.@"error") |e| {
                try s.beginObject();
                try s.objectField("name");
                try s.write(@tagName(@as(g.Error, @fromBackingInt(@intCast(e.error_id)))));
                try s.objectField("cause");
                try s.write(std.mem.span(e.cause));
                try s.endObject();
            } else try s.write(null);
            try s.objectField("viewModel");
            const model: *const Held(types.Model) = @ptrCast(@alignCast(top.view_model.?));
            try s.beginObject();
            try s.objectField("last");
            try s.beginArray();
            for (uim.cabi.itemsOf(types.Model, "last", model)) |line| try s.write(std.mem.span(line.?));
            try s.endArray();
            try s.objectField("settled");
            try s.write(model.settled);
            try s.objectField("progress");
            try s.write(model.progress);
            try s.objectField("external");
            try s.write(model.external);
            try s.endObject();
            try s.objectField("actions");
            try s.beginArray();
            for (one.actions[0..one.actions_len]) |id| try s.write(nameOf(g.Action, id));
            try s.endArray();
            try s.objectField("blocking");
            try s.write(if (shown.blocking(main)) |r| g.machine.operations[r.op].name else null);
            try s.objectField("running");
            try s.beginArray();
            for (shown.running[0..shown.running_len]) |r| {
                try s.beginObject();
                try s.objectField("id");
                try s.write(r.id);
                try s.objectField("op");
                try s.write(g.machine.operations[r.op].name);
                try s.objectField("mode");
                try s.write(@tagName(r.mode));
                try s.objectField("task");
                try s.write(if (r.has_task != 0) g.machine.tasks[r.task].name else null);
                try s.objectField("effect");
                const effect: ?g.Effect = if (r.has_effect != 0) @fromBackingInt(@intCast(r.effect)) else null;
                try s.write(if (effect) |e| @tagName(e) else null);
                try s.objectField("cancellable");
                try s.write(r.cancellable == 1);
                try s.objectField("cancelling");
                try s.write(r.cancelling == 1);
                try s.objectField("doing");
                try s.write(std.mem.span(r.doing));
                try s.endObject();
            }
            try s.endArray();
            try s.objectField("revision");
            try s.write(one.revision);
            try s.objectField("quitting");
            try s.write(shown.quit == .waiting);
        },
        .rejected => {
            try s.objectField("action");
            const r = event.rejected.?;
            // What a refusal says of its message is in `answers`, as for every event.
            const m = event.answers;
            var buf: [64]u8 = undefined;
            const known = m.has_id != 0;
            try s.write(switch (m.message) {
                .send => if (known) nameOf(g.Action, m.id) else "send",
                .edit => if (known)
                    std.fmt.bufPrint(&buf, "edit:{s}", .{nameOf(g.Form, m.id)}) catch unreachable
                else
                    "edit",
                .notify => if (known)
                    std.fmt.bufPrint(&buf, "notify:{s}", .{nameOf(g.NotificationKind, m.id)}) catch unreachable
                else
                    "notify",
                .progress, .resolve, .cancel, .post, .post_task, .end_run => std.fmt.bufPrint(
                    &buf,
                    "{t}:{d}",
                    .{ m.message, m.id },
                ) catch unreachable,
                .start, .start_task => @tagName(m.message),
            });
            try s.objectField("reason");
            try s.write(@tagName(r.reason));
            try s.objectField("detail");
            try s.write(std.mem.span(r.detail));
        },
        .finished => {},
        .failed => {
            try s.objectField("error");
            try s.write(@tagName(event.failed.?.reason));
            try s.objectField("cause");
            try s.write(std.mem.span(event.failed.?.cause));
        },
    }
    try s.endObject();
}

/// The name of the value `id` of the enum `E` of the machine.
fn nameOf(comptime E: type, id: u64) []const u8 {
    return @tagName(@as(E, @fromBackingInt(@intCast(id))));
}

/// The `n` of a payload or a result, as text: `{"n":7}` or `{}`.
fn nText(gpa: Allocator, n: ?i64) []const u8 {
    const text = if (n) |v| gpa.print("{{\"n\":{d}}}", .{v}) else gpa.dupe(u8, "{}");
    return text catch @panic("out of memory");
}

/// Collects what the callbacks are handed, as text, for the test thread.
/// Events of the host go through the ABI's structs on the way.
const Recorder = struct {
    gpa: Allocator,
    log: recording.Recorder(Seen),
    /// When set, the shell posts for each run it is told is off, from inside the callback.
    post_at_off: ?*Host = null,
    /// When set, the next event asks for a slice from inside the callback.
    slice_from_callback: ?*Host = null,
    slice_error: ?Host.SliceError = null,
    /// When set, the next event waits for the host to settle from inside the callback.
    wait_from_callback: ?*Host = null,
    wait_error: ?Host.WaitError = null,
    /// When set, the next event waits with the driver from inside the callback.
    drive_from_callback: ?*Host.Driver = null,
    /// When set, the next event holds the core thread in the callback until it is let go.
    hold: ?*Hold = null,

    /// The core thread held in the callback: `entered` once it is, until `release` is set.
    const Hold = struct {
        entered: Io.Event = .unset,
        release: Io.Event = .unset,
    };

    /// A shell effect: the id of its call, its step, the effect's name and its payload.
    const Effect = struct { id: u64, step: u32, effect: []const u8, payload: []const u8 };

    /// A shell effect told to stop, by the id of its call and its step, with how many events and
    /// effects came before it.
    const Stop = struct { id: u64, step: u32, events_before: usize, effects_before: usize };

    /// An event and the message it answers.
    const Answered = struct { text: []const u8, answers: abi.Answers };

    /// What the callbacks were handed, under the lock of `log`.
    const Seen = struct {
        events: std.ArrayList([]const u8) = .empty,
        /// The message each event of `events` answers.
        answered: std.ArrayList(abi.Answers) = .empty,
        /// Events before this one were returned by `next`.
        cursor: usize = 0,
        effects: std.ArrayList(Effect) = .empty,
        /// The runs of the shell's source turned on and off, in order.
        runs: std.ArrayList(Rt.Switched) = .empty,
        /// How many events came before each of `runs`.
        events_before_run: std.ArrayList(usize) = .empty,
        /// The shell effects told to stop, in order.
        stops: std.ArrayList(Stop) = .empty,
        /// When set, the shell resolves each effect it is told to stop as `Cancelled`, from inside
        /// the callback. The test sets it while the core thread may read it.
        resolve_at_stop: ?*Host = null,

        fn stopAt(s: *Seen, index: usize) ?Stop {
            return if (index < s.stops.items.len) s.stops.items[index] else null;
        }

        fn numberAt(s: *Seen, index: usize) ?u64 {
            return if (index < s.answered.items.len) s.answered.items[index].number else null;
        }

        fn runAt(s: *Seen, index: usize) ?Rt.Switched {
            return if (index < s.runs.items.len) s.runs.items[index] else null;
        }

        fn effectAt(s: *Seen, index: usize) ?Effect {
            return if (index < s.effects.items.len) s.effects.items[index] else null;
        }

        fn answering(s: *Seen, number: u64) ?Answered {
            for (s.events.items, s.answered.items) |text, of_event|
                if (of_event.number == number) return .{ .text = text, .answers = of_event };
            return null;
        }

        fn nextWith(s: *Seen, needle: []const u8) ?[]const u8 {
            while (s.cursor < s.events.items.len) {
                const event = s.events.items[s.cursor];
                s.cursor += 1;
                if (std.mem.indexOf(u8, event, needle) != null) return event;
            }
            return null;
        }
    };

    fn init(gpa: Allocator, io: Io) Recorder {
        return .{ .gpa = gpa, .log = .{ .io = io, .seen = .{} } };
    }

    /// What was recorded, for a test to read once the host is destroyed.
    fn seen(r: *Recorder) *Seen {
        return &r.log.seen;
    }

    fn deinit(r: *Recorder) void {
        const s = r.seen();
        for (s.events.items) |e| r.gpa.free(e);
        s.events.deinit(r.gpa);
        s.answered.deinit(r.gpa);
        for (s.effects.items) |e| {
            r.gpa.free(e.effect);
            r.gpa.free(e.payload);
        }
        s.effects.deinit(r.gpa);
        s.runs.deinit(r.gpa);
        s.events_before_run.deinit(r.gpa);
        s.stops.deinit(r.gpa);
        r.* = undefined;
    }

    fn onEffectStop(ctx: ?*anyopaque, request_id: u64, step: u32) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const s = r.log.lock();
        s.stops.append(r.gpa, .{
            .id = request_id,
            .step = step,
            .events_before = s.events.items.len,
            .effects_before = s.effects.items.len,
        }) catch @panic("out of memory");
        const resolve_at_stop = s.resolve_at_stop;
        r.log.unlock();
        if (resolve_at_stop) |host| {
            _ = host.resolve(request_id, step, .{ .failure = .{ .name = .Cancelled } });
        }
    }

    /// The stop number `index`, once the shell was told it.
    fn stop(r: *Recorder, index: usize) !Stop {
        return r.log.wait(index, Seen.stopAt);
    }

    /// How many stops the shell was told so far.
    fn stopCount(r: *Recorder) usize {
        defer r.log.unlock();
        return r.log.lock().stops.items.len;
    }

    /// The number of the message the event at `index` answers, once it came.
    fn numberAt(r: *Recorder, index: usize) !u64 {
        return r.log.wait(index, Seen.numberAt);
    }

    /// A run of the shell's source: it has no request, so the switch holds nothing to copy.
    fn onRun(ctx: ?*anyopaque, switched: Rt.Switched) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const s = r.log.lock();
        s.runs.append(r.gpa, switched) catch @panic("out of memory");
        s.events_before_run.append(r.gpa, s.events.items.len) catch @panic("out of memory");
        r.log.unlock();
        if (r.post_at_off) |host| if (switched == .off) {
            _ = host.post(switched.off.id, .{ .seen = .{ .n = 7 } });
        };
    }

    /// The run number `index` of the shell's source, once it was turned on or off.
    fn run(r: *Recorder, index: usize) !Rt.Switched {
        return r.log.wait(index, Seen.runAt);
    }

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event, answered: Host.Answers) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        if (r.slice_from_callback) |host| {
            r.slice_from_callback = null;
            if (host.slice(r.gpa, main, .rows, 0, 1, null)) |_| {} else |e| r.slice_error = e;
        }
        if (r.wait_from_callback) |host| {
            r.wait_from_callback = null;
            if (host.waitUntil(.settled, recording.timeout)) |_| {} else |e| r.wait_error = e;
        }
        if (r.drive_from_callback) |d| {
            r.drive_from_callback = null;
            if (d.notify(.{ .watcher = .{} })) |_| {} else |e| r.wait_error = e;
        }
        if (r.hold) |h| {
            r.hold = null;
            h.entered.set(r.log.io);
            h.release.waitUncancelable(r.log.io);
        }
        const written = abi.writeEvent(g, r.gpa, event, answered) catch @panic("out of memory");
        defer abi.releaseEvent(written);
        r.addEvent(written);
    }

    fn addEvent(r: *Recorder, event: *const abi.Event) void {
        var out: Io.Writer.Allocating = .init(r.gpa);
        describe(&out.writer, event) catch @panic("out of memory");
        const text = out.toOwnedSlice() catch @panic("out of memory");
        const s = r.log.lock();
        defer r.log.unlock();
        s.events.append(r.gpa, text) catch @panic("out of memory");
        s.answered.append(r.gpa, event.answers) catch @panic("out of memory");
    }

    /// The event that answers the message `number`, once it came, wherever it is among the events.
    fn answering(r: *Recorder, number: u64) !Answered {
        return r.log.wait(number, Seen.answering) catch |e| {
            std.debug.print("no event answers message {d}\n", .{number});
            return e;
        };
    }

    /// The messages the events so far answer, in order.
    fn answers(r: *Recorder, a: Allocator) ![]const abi.Answers {
        defer r.log.unlock();
        return a.dupe(abi.Answers, r.log.lock().answered.items);
    }

    fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const n = switch (request.effect.?) {
            inline else => |payload| payload.n,
        };
        r.addEffect(request.call.id, request.step, @tagName(request.waitsFor().?), nText(r.gpa, n));
    }

    fn addEffect(r: *Recorder, id: u64, step: u32, effect_name: []const u8, payload: []const u8) void {
        defer r.log.unlock();
        r.log.lock().effects.append(r.gpa, .{
            .id = id,
            .step = step,
            .effect = r.gpa.dupe(u8, effect_name) catch @panic("out of memory"),
            .payload = payload,
        }) catch @panic("out of memory");
    }

    /// The next event that contains `needle`; events before it are skipped.
    fn next(r: *Recorder, needle: []const u8) ![]const u8 {
        return r.log.wait(needle, Seen.nextWith) catch |e| {
            const events = r.log.lock().events.items;
            defer r.log.unlock();
            std.debug.print("no event with {s}; the last of {d} was {s}\n", .{
                needle,
                events.len,
                if (events.len == 0) "" else events[events.len - 1],
            });
            return e;
        };
    }

    /// The effect number `index`, once the shell was asked to run it.
    fn effect(r: *Recorder, index: usize) !Effect {
        return r.log.wait(index, Seen.effectAt);
    }

    fn count(r: *Recorder) usize {
        defer r.log.unlock();
        return r.log.lock().events.items.len;
    }

    /// Whether an event so far contains `needle`, without waiting for one.
    fn has(r: *Recorder, needle: []const u8) bool {
        defer r.log.unlock();
        for (r.log.lock().events.items) |event| if (std.mem.indexOf(u8, event, needle) != null) return true;
        return false;
    }
};

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    gate: Gate,
    recorder: Recorder,
    routes: [4]Host.Route,
    watcher: Watcher,
    /// Two intervals of `uim.host.every`, and the folders of `watcher`. Shell is the shell's.
    source_routes: [3]Host.SourceRoute,
    rt: *Rt,
    host: *Host,

    const Config = struct {
        shell: bool = true,
        /// The shell runs Push, which has no route then.
        shell_push: bool = false,
        /// The shell runs Load, which has no route then.
        shell_load: bool = false,
        /// The host's threads, and what the test waits through.
        io: Io = std.testing.io,
    };

    fn create(config: Config) !*Fixture {
        const gpa = std.testing.allocator;
        const io = config.io;
        const f = try gpa.create(Fixture);
        errdefer gpa.destroy(f);
        f.arena = .init(gpa);
        errdefer f.arena.deinit();
        f.core = .{ .a = f.arena.allocator() };
        f.gate = .{ .io = io };
        f.recorder = .init(gpa, io);
        f.rt = Rt.create(gpa, .of(&f.core));
        errdefer f.rt.destroy();
        // One gate runs four effects, less those the config gives the shell; Copy is the shell's.
        var routed: usize = 0;
        for (Host.routesOf(&.{ .Save, .Load, .Bg, .Push }, &f.gate)) |route| {
            if (config.shell_push and route.effect == .Push) continue;
            if (config.shell_load and route.effect == .Load) continue;
            f.routes[routed] = route;
            routed += 1;
        }
        f.watcher = .{ .io = io };
        f.source_routes = .{
            Host.sourceRoute(.Ticking, uim.host.every),
            Host.sourceRoute(.Pulse, uim.host.every),
            Host.sourceRoute(.Folder, &f.watcher),
        };
        f.host = try Host.create(gpa, io, f.rt, .{
            .routes = f.routes[0..routed],
            .sources = &f.source_routes,
            .ctx = &f.recorder,
            .onEvent = Recorder.onEvent,
            .onEffect = if (config.shell) Recorder.onEffect else null,
            .onEffectStop = if (config.shell) Recorder.onEffectStop else null,
            .onRun = Recorder.onRun,
        });
        return f;
    }

    fn destroy(f: *Fixture) void {
        f.host.destroy();
        f.free();
    }

    /// Frees what is left once the host is destroyed.
    fn free(f: *Fixture) void {
        f.rt.destroy();
        f.recorder.deinit();
        f.arena.deinit();
        std.testing.allocator.destroy(f);
    }

    fn started(config: Config) !*Fixture {
        const f = try create(config);
        errdefer f.destroy();
        _ = f.host.start();
        _ = try f.recorder.next("\"view\":\"Home\"");
        return f;
    }
};

/// The id of an action on the C ABI.
fn act(action: g.Action) u32 {
    return @backingInt(action);
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

/// The id of the first request an event lists as running.
fn runningId(event: []const u8) !u64 {
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, event, .{});
    defer parsed.deinit();
    return @intCast(parsed.value.object.get("running").?.array.items[0].object.get("id").?.integer);
}

// ---- the message cycle ----

test "a blocking request is shown as busy, run by its executor and followed" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.send(main, .save, {}, 1);
    const busy = try f.recorder.next("\"type\":\"shown\"");
    try expectContains(busy, "\"view\":\"Home\"");
    try expectContains(busy, "\"blocking\":\"Op.Save\"");
    try expectContains(busy, "\"actions\":[\"quit\"]");
    const done = try f.recorder.next("\"type\":\"shown\"");
    try expectContains(done, "\"view\":\"Saved\"");
    try expectContains(done, "\"blocking\":null");
    try expectContains(done, "\"last\":[\"Op.Save ok\"]");
    try expectContains(done, "\"running\":[]");
    try expectEqual(1, f.gate.runs.load(.monotonic));
}

test "a concurrent request runs beside the user; its payload reaches the executor" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .load, .{ .n = 7 }, null);
    const running = try f.recorder.next("\"op\":\"Op.Load\"");
    try expectContains(running, "\"blocking\":null");
    try expectContains(running, "\"mode\":\"concurrent\"");
    f.gate.held.store(false, .release);
    _ = try f.recorder.next("\"last\":[\"Op.Load ok 7\"]");
}

test "an executor that fails with an error only the app core raises ends its request with Internal" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.send(main, .load, .{ .n = 13 }, null);
    _ = try f.recorder.next("\"last\":[\"Op.Load Internal\"]");
}

test "a request that a newer one replaced is told to stop, and its outcome is dropped" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .load, .{}, null);
    _ = f.host.send(main, .load, .{ .n = 2 }, null);
    try f.gate.stopped.reaches(1);
    try expectEqual(1, f.gate.told.load(.monotonic));
    f.gate.held.store(false, .release);
    const done = try f.recorder.next("Op.Load ok 2");
    try expectContains(done, "\"last\":[\"Op.Load Superseded\",\"Op.Load ok 2\"]");
    try expectContains(done, "\"settled\":2");
}

test "cancelling tells the executor, and the error Cancelled is routed" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .push, {}, null);
    const running = try f.recorder.next("\"op\":\"Op.Push\"");
    try expectContains(running, "\"cancellable\":true,\"cancelling\":false");
    const id = try runningId(running);
    _ = f.host.cancel(id);
    _ = try f.recorder.next("\"cancelling\":true");
    const done = try f.recorder.next("\"running\":[]");
    try expectContains(done, "\"view\":\"Home\"");
    try expectContains(done, "\"last\":[\"Op.Push Cancelled\"]");
    try expectEqual(1, f.gate.told.load(.monotonic));
    // Late: the request is gone, so nothing is reported.
    const before = f.recorder.count();
    _ = f.host.cancel(id);
    _ = f.host.send(main, .quit, {}, null);
    _ = try f.recorder.next("\"type\":\"finished\"");
    try expectEqual(before + 1, f.recorder.count());
}

test "progress from an executor reaches the app core" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.send(main, .push, {}, null);
    _ = try f.recorder.next("\"progress\":5");
    _ = try f.recorder.next("\"last\":[\"Op.Push ok\"]");
}

test "notify and edit are handled in order" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.notify(.{ .watcher = .{} });
    _ = f.host.notify(.{ .watcher = .{} });
    _ = f.host.edit(main, .{ .Rename = .{} }, null);
    _ = try f.recorder.next("\"external\":1");
    _ = try f.recorder.next("\"external\":2");
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    try expectContains(rejected, "\"action\":\"edit:Rename\",\"reason\":\"no_form\"");
}

// ---- shell effects ----

test "an operation without a route is a shell effect, resolved by the shell" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.send(main, .copy, {}, null);
    const effect = try f.recorder.effect(0);
    try expectEqualStrings("Copy", effect.effect);
    try expectEqualStrings("{}", effect.payload);
    try expectEqual(1, effect.step);
    _ = try f.recorder.next("\"blocking\":\"Op.Copy\"");
    _ = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Copy = .{ .n = 4 } } });
    const done = try f.recorder.next("\"blocking\":null");
    try expectContains(done, "\"last\":[\"Op.Copy ok 4\"]");
    // Late: the effect was resolved already.
    _ = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Copy = .{} } });

    _ = f.host.send(main, .copy, {}, null);
    const second = try f.recorder.effect(1);
    _ = f.host.resolve(second.id, second.step, .{ .failure = .{ .name = .@"Clipboard.Denied", .cause = "no" } });
    const failed = try f.recorder.next("\"view\":\"Err\"");
    try expectContains(failed, "\"error\":{\"name\":\"Clipboard.Denied\",\"cause\":\"no\"}");
    try expectContains(failed, "\"stack\":[\"Home\",\"Err\"]");
}

test "an outcome of another effect, or data of another error, fails the effect as Internal" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const outcomes = [_]Host.Outcome{
        .{ .result = .{ .Save = .{} } },
        .{ .failure = .{ .name = .@"Clipboard.Denied", .data = .{ .@"Clipboard.Busy" = .{ .item = "/r" } } } },
    };
    for (outcomes, 0..) |outcome, i| {
        _ = f.host.send(main, .copy, {}, null);
        const effect = try f.recorder.effect(i);
        _ = f.host.resolve(effect.id, effect.step, outcome);
        const failed = try f.recorder.next("\"view\":\"Err\"");
        try expectContains(failed, "\"error\":{\"name\":\"Internal\"");
        _ = f.host.send(main, .close, {}, null);
    }
}

test "without a shell, an effect without a route fails as Internal" {
    const f = try Fixture.started(.{ .shell = false });
    defer f.destroy();
    _ = f.host.send(main, .copy, {}, null);
    const failed = try f.recorder.next("\"view\":\"Err\"");
    try expectContains(failed, "no executor and no shell runs this effect");
}

test "the shell can't resolve an effect an executor runs" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .push, {}, null);
    const id = try runningId(try f.recorder.next("\"op\":\"Op.Push\""));
    _ = f.host.resolve(id, 1, .{ .result = .{ .Push = .{} } });
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    try expectContains(rejected, "\"reason\":\"not_available\"");
    try expectContains(rejected, "\"detail\":\"an executor runs the effect of this call\"");
}

test "a shell's late report of its own step, once an executor runs the next, is a race the host drops" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .paste, {}, null);
    const copy = try f.recorder.effect(0);
    try expectEqualStrings("Copy", copy.effect);
    _ = try f.recorder.next("\"op\":\"Op.Paste\"");
    // The shell's copy ends: the save, step 2, goes to an executor, which is held.
    _ = f.host.resolve(copy.id, copy.step, .{ .result = .{ .Copy = .{} } });
    try f.host.waitUntil(.settled, recording.timeout);
    try expectEqual(1, f.gate.runs.load(.monotonic));
    // The shell resolves its step 1 a second time: nothing is heard of it.
    const before = f.recorder.count();
    _ = f.host.resolve(copy.id, copy.step, .{ .result = .{ .Copy = .{} } });
    // A step the call has not reached is a bug of the shell's; one the executor runs is not the shell's.
    _ = f.host.resolve(copy.id, 3, .{ .result = .{ .Copy = .{} } });
    try expectContains(try f.recorder.next("\"type\":\"rejected\""), "\"reason\":\"unknown_request\"");
    _ = f.host.resolve(copy.id, 2, .{ .result = .{ .Save = .{} } });
    try expectContains(try f.recorder.next("\"type\":\"rejected\""), "\"reason\":\"not_available\"");
    try expectEqual(before + 2, f.recorder.count());
    f.gate.held.store(false, .release);
    _ = try f.recorder.next("\"last\":[\"Op.Paste ok\"]");
}

test "the shell reports the progress of its effect, which reaches the app core" {
    const f = try Fixture.started(.{ .shell_push = true });
    defer f.destroy();
    _ = f.host.send(main, .push, {}, null);
    const effect = try f.recorder.effect(0);
    try expectEqualStrings("Push", effect.effect);
    _ = try f.recorder.next("\"op\":\"Op.Push\"");
    _ = f.host.progress(effect.id, effect.step, .{ .Push = .{ .n = 3 } });
    _ = try f.recorder.next("\"progress\":3");
    _ = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Push = .{} } });
    _ = try f.recorder.next("\"last\":[\"Op.Push ok\"]");
    try expectEqual(0, f.gate.runs.load(.monotonic));
}

test "the host drops a result and progress of a step the call has left, without an event" {
    const f = try Fixture.started(.{ .shell_push = true });
    defer f.destroy();
    _ = f.host.send(main, .push, {}, null);
    const first = try f.recorder.effect(0);
    _ = try f.recorder.next("\"op\":\"Op.Push\"");
    _ = f.host.progress(first.id, first.step, .{ .Push = .{ .n = 3 } });
    _ = try f.recorder.next("\"progress\":3");
    // The failure asks for the effect again, as the call's next step.
    _ = f.host.resolve(first.id, first.step, .{ .failure = .{ .name = .@"Store.Failed", .cause = "again" } });
    _ = try f.recorder.next("\"op\":\"Op.Push\"");
    const second = try f.recorder.effect(1);
    try expectEqual(.{ first.id, @as(u32, 2) }, .{ second.id, second.step });
    try expectEqualStrings("Push", second.effect);
    // The first step's result and progress come late: the host drops them, and nothing is heard.
    const before = f.recorder.count();
    _ = f.host.resolve(first.id, first.step, .{ .result = .{ .Push = .{ .n = 1 } } });
    _ = f.host.progress(first.id, first.step, .{ .Push = .{ .n = 4 } });
    // A step the call has not reached is a bug of the shell's.
    _ = f.host.progress(first.id, 3, .{ .Push = .{ .n = 4 } });
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    try expectContains(rejected, "\"reason\":\"unknown_request\"");
    try expectEqual(before + 1, f.recorder.count());
    _ = f.host.resolve(second.id, second.step, .{ .result = .{ .Push = .{ .n = 2 } } });
    const done = try f.recorder.next("\"Op.Push ok 2\"");
    // The second step reported no progress of its own: the first's 3 is all the app core heard.
    try expectContains(done, "\"progress\":3");
}

test "the shell can't report progress of an effect an executor runs; the executor's own arrives" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .push, {}, null);
    const id = try runningId(try f.recorder.next("\"op\":\"Op.Push\""));
    _ = f.host.progress(id, 1, .{ .Push = .{ .n = 3 } });
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    var buf: [64]u8 = undefined;
    try expectContains(rejected, try std.fmt.bufPrint(&buf, "\"action\":\"progress:{d}\"", .{id}));
    try expectContains(rejected, "\"reason\":\"not_available\"");
    try expectContains(rejected, "\"detail\":\"an executor runs the effect of this call\"");
    f.gate.held.store(false, .release);
    // Only the executor's 5 counts.
    _ = try f.recorder.next("\"progress\":5");
    const done = try f.recorder.next("\"last\":[\"Op.Push ok\"]");
    try expectContains(done, "\"progress\":5");
}

// ---- stopping a shell's effect ----

test "a shell effect is told to stop once at the cancel of its call, before the event; Cancelled ends it" {
    const f = try Fixture.started(.{ .shell_push = true });
    defer f.destroy();
    const r = &f.recorder;
    _ = f.host.send(main, .push, {}, null);
    const effect = try r.effect(0);
    const id = try runningId(try r.next("\"op\":\"Op.Push\""));
    _ = f.host.cancel(id);
    _ = try r.next("\"cancelling\":true");
    const stop = try r.stop(0);
    try expectEqual(.{ effect.id, effect.step }, .{ stop.id, stop.step });
    // The event that says the call is cancelling comes after the stop.
    try expectEqual(r.seen().cursor - 1, stop.events_before);
    // A second cancel tells the shell nothing more.
    _ = f.host.cancel(id);
    _ = f.host.resolve(effect.id, effect.step, .{ .failure = .{ .name = .Cancelled } });
    const done = try r.next("\"running\":[]");
    try expectContains(done, "\"last\":[\"Op.Push Cancelled\"]");
    try expectEqual(1, r.stopCount());
}

test "a shell effect asked for in a call marked as cancelling is handed, then told to stop at once" {
    const f = try Fixture.started(.{ .shell_push = true });
    defer f.destroy();
    const r = &f.recorder;
    _ = f.host.send(main, .push, {}, null);
    const first = try r.effect(0);
    _ = f.host.cancel(first.id);
    _ = try r.stop(0);
    // The failure asks for the effect again, as the next step of the call marked as cancelling.
    _ = f.host.resolve(first.id, first.step, .{ .failure = .{ .name = .@"Store.Failed", .cause = "again" } });
    const second = try r.effect(1);
    try expectEqual(.{ first.id, @as(u32, 2) }, .{ second.id, second.step });
    const stop = try r.stop(1);
    try expectEqual(.{ second.id, second.step }, .{ stop.id, stop.step });
    try expectEqual(2, stop.effects_before);
    _ = f.host.resolve(second.id, second.step, .{ .failure = .{ .name = .Cancelled } });
    _ = try r.next("\"last\":[\"Op.Push Cancelled\"]");
    try expectEqual(2, r.stopCount());
}

test "a shell effect of a replaced call is told to stop before the event, and its outcome is passed on" {
    const f = try Fixture.started(.{ .shell_load = true });
    defer f.destroy();
    const r = &f.recorder;
    _ = f.host.send(main, .load, .{}, null);
    const replaced = try r.effect(0);
    _ = try r.next("\"op\":\"Op.Load\"");
    const newer = f.host.send(main, .load, .{ .n = 2 }, null);
    const stop = try r.stop(0);
    try expectEqual(.{ replaced.id, replaced.step }, .{ stop.id, stop.step });
    try expectEqual(newer, try r.numberAt(stop.events_before));
    // Its outcome ends its hold on the subject: then the newer call's effect is handed.
    _ = f.host.resolve(replaced.id, replaced.step, .{ .result = .{ .Load = .{ .n = 1 } } });
    const effect = try r.effect(1);
    try expect(effect.id != replaced.id);
    _ = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Load = .{ .n = 2 } } });
    const done = try r.next("Op.Load ok 2");
    try expectContains(done, "\"last\":[\"Op.Load Superseded\",\"Op.Load ok 2\"]");
    try expectEqual(1, r.stopCount());
}

test "at a quit that waits, a shell effect is told to stop before the event, and the session ends at its resolve" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const r = &f.recorder;
    _ = f.host.send(main, .copy, {}, null);
    const effect = try r.effect(0);
    _ = try r.next("\"blocking\":\"Op.Copy\"");
    _ = f.host.send(main, .quit, {}, null);
    _ = try r.next("\"quitting\":true");
    const stop = try r.stop(0);
    try expectEqual(.{ effect.id, effect.step }, .{ stop.id, stop.step });
    try expectEqual(r.seen().cursor - 1, stop.events_before);
    // It could not be stopped: the shell resolves it with its result.
    _ = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Copy = .{} } });
    _ = try r.next("\"type\":\"finished\"");
    try expectEqual(1, r.stopCount());
}

test "at a failure of the session, a shell effect is told to stop before the event" {
    const f = try Fixture.started(.{ .shell_push = true });
    const r = &f.recorder;
    _ = f.host.send(main, .push, {}, null);
    const effect = try r.effect(0);
    _ = try r.next("\"op\":\"Op.Push\"");
    _ = f.host.notify(.{ .want = .{ .shell = true } });
    _ = try r.next("\"external\":1");
    _ = f.host.send(main, .spin, {}, null);
    _ = try r.next("\"type\":\"failed\"");
    const stop = try r.stop(0);
    try expectEqual(.{ effect.id, effect.step }, .{ stop.id, stop.step });
    try expectEqual(r.seen().cursor - 1, stop.events_before);
    // Its outcome is late, and destroy tells it nothing more.
    _ = f.host.resolve(effect.id, effect.step, .{ .failure = .{ .name = .Cancelled } });
    f.host.destroy();
    defer f.free();
    try expectEqual(1, r.seen().stops.items.len);
}

test "destroy tells each shell effect not resolved to stop after the last event, once, and drops what it sends" {
    const f = try Fixture.started(.{ .shell_push = true, .shell_load = true });
    const r = &f.recorder;
    // Resolved: never told.
    _ = f.host.send(main, .load, .{ .n = 1 }, null);
    const resolved = try r.effect(0);
    _ = f.host.resolve(resolved.id, resolved.step, .{ .result = .{ .Load = .{ .n = 1 } } });
    _ = try r.next("Op.Load ok 1");
    // Told as a newer call replaced it, and not resolved: the newer one waits for its subject.
    _ = f.host.send(main, .load, .{ .n = 2 }, null);
    const replaced = try r.effect(1);
    _ = f.host.send(main, .load, .{ .n = 3 }, null);
    _ = try r.stop(0);
    // Handed during destroy: asked for by a message queued before it.
    const last = f.host.send(main, .push, {}, null);
    // What the shell sends from a stop at destroy is dropped.
    r.log.lock().resolve_at_stop = f.host;
    r.log.unlock();
    f.host.destroy();
    defer f.free();
    const s = r.seen();
    try expectEqual(3, s.effects.items.len);
    const handed = s.effects.items[2];
    try expectEqualStrings("Push", handed.effect);
    try expectEqual(2, s.stops.items.len);
    try expectEqual(.{ replaced.id, replaced.step }, .{ s.stops.items[0].id, s.stops.items[0].step });
    const at_destroy = s.stops.items[1];
    try expectEqual(.{ handed.id, handed.step }, .{ at_destroy.id, at_destroy.step });
    try expectEqual(s.events.items.len, at_destroy.events_before);
    try expectEqual(last, s.answered.items[s.answered.items.len - 1].number);
}

// ---- what a correct caller doesn't send ----

test "the host passes on what the runtime refuses" {
    const f = try Fixture.create(.{});
    defer f.destroy();
    _ = f.host.send(main, .save, {}, null);
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"save\",\"reason\":\"not_running\"");
    _ = f.host.cancel(1);
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"cancel:1\",\"reason\":\"not_running\"");
    _ = f.host.start();
    _ = f.host.start();
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"start\",\"reason\":\"already_started\"");
    _ = f.host.send(main, .save, {}, 99);
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"stale\"");
    // A request the runtime never made is a bug of the caller, unlike a late one.
    _ = f.host.cancel(99);
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"cancel:99\",\"reason\":\"unknown_request\"");
    _ = f.host.resolve(99, 1, .{ .result = .{ .Copy = .{} } });
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"resolve:99\",\"reason\":\"unknown_request\"");
    _ = f.host.progress(99, 1, .{ .Push = .{ .n = 1 } });
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"progress:99\",\"reason\":\"unknown_request\"");

    f.gate.held.store(true, .release);
    _ = f.host.send(main, .save, {}, null);
    const id = try runningId(try f.recorder.next("\"blocking\":\"Op.Save\""));
    _ = f.host.cancel(id);
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"not_cancellable\"");
    try expectEqual(0, f.gate.told.load(.monotonic)); // the executor was not told
}

test "a quit tells every job to stop and waits for its report; after it, actions are rejected" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .load, .{}, null);
    _ = try f.recorder.next("\"op\":\"Op.Load\"");
    _ = f.host.send(main, .quit, {}, null);
    const quitting = try f.recorder.next("\"quitting\":true");
    try expectContains(quitting, "\"actions\":[]");
    try expectContains(quitting, "\"cancellable\":false");
    // The executor is told to stop, ends with `Cancelled`, and the session finishes with its report.
    _ = try f.recorder.next("\"type\":\"finished\"");
    try f.gate.stopped.reaches(1);
    try expectEqual(1, f.gate.told.load(.monotonic));
    _ = f.host.send(main, .save, {}, null);
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"not_running\"");
}

// ---- queries ----

test "slice answers from the core thread, and refuses to wait for itself" {
    const gpa = std.testing.allocator;
    const f = try Fixture.started(.{});
    defer f.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const range = (try f.host.slice(arena.allocator(), main, .rows, 3, 2, 1)).?;
    try expectEqual(.Home, range.view);
    try expectEqual(2, range.items.len);
    try expectEqual(3, range.items[0].rows.n);
    try expectEqual(4, range.items[1].rows.n);
    try expect(try f.host.slice(arena.allocator(), main, .rows, 0, 1, 99) == null); // stale

    f.recorder.slice_from_callback = f.host;
    _ = f.host.notify(.{ .watcher = .{} });
    _ = try f.recorder.next("\"external\":1");
    try expectEqual(error.WouldDeadlock, f.recorder.slice_error.?);
}

test "on a scheduler, slice answers every task but the core thread's, and refuses that one" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const scheduled = try uim.sim.Scheduled.create(gpa, 7, .{});
    defer scheduled.destroy();
    const io = scheduled.io();
    const f = try Fixture.started(.{ .io = io });
    defer f.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();

    // The task of the thread that made the scheduler, which runs the test.
    const range = (try f.host.slice(arena.allocator(), main, .rows, 3, 2, 1)).?;
    try expectEqual(3, range.items[0].rows.n);

    // A task the test starts, which the scheduler runs beside the core thread's.
    const Other = struct {
        fn ask(host: *Host, a: Allocator) Host.SliceError!?Host.Range {
            return host.slice(a, main, .rows, 4, 1, null);
        }
    };
    var other = try io.concurrent(Other.ask, .{ f.host, arena.allocator() });
    const asked = (try other.await(io)).?;
    try expectEqual(4, asked.items[0].rows.n);

    // The core thread's task, in a callback, would wait for itself.
    f.recorder.slice_from_callback = f.host;
    _ = f.host.notify(.{ .watcher = .{} });
    _ = try f.recorder.next("\"external\":1");
    try expectEqual(error.WouldDeadlock, f.recorder.slice_error.?);
}

test "a host tells a test once it settled, and once it is idle, with no job and no runner to return" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const timeout = recording.timeout;
    // Settled with its job held: the event of the load came, and the host is not idle.
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .load, .{ .n = 7 }, null);
    try f.host.waitUntil(.settled, timeout);
    try expect(f.recorder.has("\"op\":\"Op.Load\""));
    const briefly: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(20), .clock = .awake } };
    try std.testing.expectError(error.Timeout, f.host.waitUntil(.idle, briefly));
    // The job ends: idle once its outcome is handled.
    f.gate.held.store(false, .release);
    try f.host.waitUntil(.idle, timeout);
    try expect(f.recorder.has("Op.Load ok 7"));

    // A run that is on leaves the host idle; one turned off keeps it busy until its runner returned.
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/a" }} } });
    try f.watcher.began.reaches(1);
    try f.host.waitUntil(.idle, timeout);
    _ = f.host.notify(.{ .want = .{ .folders = &.{} } });
    try f.host.waitUntil(.idle, timeout);
    try expectEqual(1, f.watcher.returned.load());

    // From inside a callback, the core thread would wait for itself.
    f.recorder.wait_from_callback = f.host;
    _ = f.host.notify(.{ .watcher = .{} });
    try f.host.waitUntil(.settled, timeout);
    try expectEqual(error.WouldDeadlock, f.recorder.wait_error.?);
}

// ---- drivers ----

/// The model of the Home or the Saved view of the one window of a shown event.
fn modelIn(event: Host.Event) types.Model {
    const window = &event.shown.windows[0];
    return window.modelOf(.Home) orelse window.modelOf(.Saved).?;
}

test "a driver gets the event of its message, and what the call led to once the host is idle" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const driver = f.host.driver(recording.timeout);
    defer driver.destroy();
    // The action is answered at once, with its call in flight.
    const busy = (try driver.send(main, .save, {}, null)).?;
    try expectEqual(1, busy.shown.running.len);
    try expectEqual(.@"Op.Save", busy.shown.running[0].op);
    const id = busy.shown.running[0].id;
    // What the call led to comes once its job ended, and is handed once.
    const saved = (try driver.waitUntil(.idle)).?;
    try expectEqual(0, saved.shown.running.len);
    try expectEqual(.Saved, saved.shown.windows[0].top().?.view);
    try expect(try driver.waitUntil(.idle) == null);
    // The callback heard of both, as it does without a driver.
    try expect(f.recorder.has("\"blocking\":\"Op.Save\""));
    _ = try f.recorder.next("\"view\":\"Saved\"");
    // A report for the call that ended is a race the host drops: it led to no event.
    try expect(try driver.resolve(id, 1, .{ .result = .{ .Save = .{} } }) == null);
}

test "a driver gets a refusal with its reason, and hands no picture for it" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    // The callback hears of the start's event before the drivers do: the driver comes after it.
    try f.host.waitUntil(.settled, recording.timeout);
    const driver = f.host.driver(recording.timeout);
    defer driver.destroy();
    const stale = (try driver.send(main, .save, {}, 99)).?;
    try expectEqual(.stale, stale.rejected.reason);
    const no_form = (try driver.edit(main, .{ .Rename = .{} }, null)).?;
    try expectEqual(.no_form, no_form.rejected.reason);
    // The driver came after the last picture, and a refusal is none.
    try expect(try driver.waitUntil(.settled) == null);
    // A notification is answered by its own event, which is a picture.
    const shown = (try driver.notify(.{ .watcher = .{ .a = &.{ 1, 2 } } })).?;
    try expectEqual(1, modelIn(shown).external);
    try expect(try driver.waitUntil(.settled) == null);
}

test "a driver waits for the end of a call, up to its timeout or its cancel; one that ended has at once" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const driver = f.host.driver(recording.timeout);
    defer driver.destroy();
    f.gate.held.store(true, .release);
    const running = (try driver.send(main, .load, .{ .n = 7 }, null)).?;
    const id = running.shown.running[0].id;
    // While its job is held, the call does not end, and the wait ends in its timeout.
    driver.timeout = .{ .duration = .{ .raw = .fromMilliseconds(20), .clock = .awake } };
    try std.testing.expectError(error.Timeout, driver.waitForEnd(id));
    driver.timeout = recording.timeout;
    // A wait whose task is cancelled ends with `error.Canceled`.
    var waiting = try std.testing.io.concurrent(Host.Driver.waitForEnd, .{ driver, id });
    try std.testing.expectError(error.Canceled, waiting.cancel(std.testing.io));
    f.gate.held.store(false, .release);
    const ended = (try driver.waitForEnd(id)).?;
    try expectEqual(0, ended.shown.running.len);
    try expectEqualStrings("Op.Load ok 7", modelIn(ended).last[0]);
    // Ended, and its picture handed: at once, with nothing new; so too a call never handed out.
    try expect(try driver.waitForEnd(id) == null);
    try expect(try driver.waitForEnd(1000) == null);
}

/// Lets the core thread held by `hold` go after two seconds, unless cancelled before: whether it did.
fn letGoLater(hold: *Recorder.Hold) bool {
    std.testing.io.sleep(.fromSeconds(2), .awake) catch return false;
    hold.release.set(std.testing.io);
    return true;
}

test "a driver's wait for the end of a call keeps its timeout and its cancel while the core thread is held" {
    const io = std.testing.io;
    const f = try Fixture.started(.{});
    defer f.destroy();
    const driver = f.host.driver(recording.timeout);
    defer driver.destroy();
    f.gate.held.store(true, .release);
    const id = (try driver.send(main, .load, .{ .n = 7 }, null)).?.shown.running[0].id;
    // The core thread is held in the callback, and takes no message.
    var hold: Recorder.Hold = .{};
    f.recorder.hold = &hold;
    _ = f.host.notify(.{ .watcher = .{} });
    try hold.entered.waitTimeout(io, recording.timeout);
    // So that a wait that doesn't keep its timeout ends too, the core thread is let go later.
    var later = try io.concurrent(letGoLater, .{&hold});
    errdefer _ = later.cancel(io);
    // Each wait ends in its timeout while the core thread is still held, the second one too,
    // whose driver's query the first left queued.
    driver.timeout = .{ .duration = .{ .raw = .fromMilliseconds(20), .clock = .awake } };
    try std.testing.expectError(error.Timeout, driver.waitForEnd(id));
    try expect(!hold.release.isSet());
    try std.testing.expectError(error.Timeout, driver.waitForEnd(id));
    try expect(!hold.release.isSet());
    // A wait whose task is cancelled ends with `error.Canceled`, the core thread still held.
    driver.timeout = recording.timeout;
    var waiting = try io.concurrent(Host.Driver.waitForEnd, .{ driver, id });
    try std.testing.expectError(error.Canceled, waiting.cancel(io));
    try expect(!hold.release.isSet());
    hold.release.set(io);
    try expect(!later.cancel(io));
    // Let go, the core thread takes the query, and the call ends as its job does.
    f.gate.held.store(false, .release);
    const ended = (try driver.waitForEnd(id)).?;
    try expectEqual(0, ended.shown.running.len);
    try expectEqualStrings("Op.Load ok 7", modelIn(ended).last[0]);
}

/// Lets the core thread held by `hold` go once the query of `driver`'s wait is the last in the
/// mailbox of `host`.
fn letGoOnceQueued(host: *Host, driver: *Host.Driver, hold: *Recorder.Hold) void {
    const io = std.testing.io;
    const mb = &host.mailbox;
    mb.mutex.lockUncancelable(io);
    while (mb.tail != &driver.query) mb.filled.waitUncancelable(io, &mb.mutex);
    mb.mutex.unlock(io);
    hold.release.set(io);
}

test "a driver's wait for the end of a call is not answered by an event from before its query" {
    const io = std.testing.io;
    const f = try Fixture.started(.{});
    defer f.destroy();
    const driver = f.host.driver(recording.timeout);
    defer driver.destroy();
    f.gate.held.store(true, .release);
    // The core thread is held in the callback of a notification's event, before the drivers hear
    // of it, while the action that begins the first call and then the driver's query are queued.
    var hold: Recorder.Hold = .{};
    f.recorder.hold = &hold;
    _ = f.host.notify(.{ .watcher = .{} });
    try hold.entered.waitTimeout(io, recording.timeout);
    _ = f.host.send(main, .load, .{ .n = 7 }, null);
    const id: u64 = 1;
    var later = try io.concurrent(letGoOnceQueued, .{ f.host, driver, &hold });
    defer later.await(io);
    // The notification's event came before the call began: it does not end the wait, which
    // ends in its timeout while the job is held.
    driver.timeout = .{ .duration = .{ .raw = .fromMilliseconds(200), .clock = .awake } };
    try std.testing.expectError(error.Timeout, driver.waitForEnd(id));
    driver.timeout = recording.timeout;
    f.gate.held.store(false, .release);
    const ended = (try driver.waitForEnd(id)).?;
    try expectEqual(0, ended.shown.running.len);
    try expectEqualStrings("Op.Load ok 7", modelIn(ended).last[0]);
}

test "two drivers each get the event of their own message, and none waits from a callback" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const one = f.host.driver(recording.timeout);
    defer one.destroy();
    const two = f.host.driver(recording.timeout);
    defer two.destroy();
    try expectEqual(1, modelIn((try one.notify(.{ .watcher = .{} })).?).external);
    try expectEqual(2, modelIn((try two.notify(.{ .watcher = .{} })).?).external);
    // The first driver did not get the second's event, which is its newest picture now.
    try expectEqual(2, modelIn((try one.waitUntil(.settled)).?).external);

    f.recorder.drive_from_callback = one;
    _ = f.host.notify(.{ .watcher = .{} });
    try f.host.waitUntil(.settled, recording.timeout);
    try expectEqual(error.WouldDeadlock, f.recorder.wait_error.?);
}

// ---- sources ----

test "an interval starts its source's task again and again, until it is off" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.notify(.{ .want = .{ .tick = 1 } });
    _ = try f.recorder.next("\"settled\":3");
    try expect(f.gate.runs.load(.monotonic) >= 3);
    // Off, it starts nothing more: once idle, its runner returned and the calls in flight ended, and
    // the count stays past a message more.
    _ = f.host.notify(.{ .want = .{ .tick = 0 } });
    try f.host.waitUntil(.idle, recording.timeout);
    const settled = f.gate.runs.load(.monotonic);
    _ = f.host.notify(.{ .watcher = .{} });
    try f.host.waitUntil(.idle, recording.timeout);
    try expectEqual(settled, f.gate.runs.load(.monotonic));
}

test "a run of `uim.host.every` with an interval of 0 ends at once with Internal, posting nothing" {
    const Never = struct {
        fn post(_: ?*anyopaque, _: *Host.Run, _: Host.Run.Posted) u64 {
            @panic("a run with an interval of 0 posted");
        }
    };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var run: Host.Run = .{
        .id = 1,
        .source = .Pulse,
        .request = .{ .Pulse = .{ .milliseconds = 0, .at_once = true } },
        .arena = arena.allocator(),
        .io = std.testing.io,
        .poster = .{ .ptr = null, .post = Never.post },
    };
    const runner = Host.sourceRoute(.Pulse, uim.host.every).runner;
    const ended = runner.vtable.run(runner.ptr, &run) orelse return error.TestExpectedFailure;
    try expectEqual(.Internal, ended.name);
}

/// An `Io` that says which clock a wait was timed by, and ends the wait as cancelled.
const ClockOfWait = struct {
    var clock: ?Io.Clock = null;

    fn now(_: ?*anyopaque, c: Io.Clock) Io.Timestamp {
        clock = c;
        return .zero;
    }

    fn futexWait(_: ?*anyopaque, _: *const u32, _: u32, timeout: Io.Timeout) Io.Cancelable!void {
        if (timeout == .duration) clock = timeout.duration.clock;
        return error.Canceled;
    }

    const vtable: Io.VTable = v: {
        var v = Io.failing.vtable.*;
        v.now = now;
        v.futexWait = futexWait;
        break :v v;
    };
};

test "a run sleeps by the clock that goes on while the computer sleeps, so an interval is not late after it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var run: Host.Run = .{
        .id = 1,
        .source = .Pulse,
        .request = .{ .Pulse = .{ .milliseconds = 1000 } },
        .arena = arena.allocator(),
        .io = .{ .userdata = null, .vtable = &ClockOfWait.vtable },
        .poster = .{ .ptr = null, .post = undefined },
    };
    try std.testing.expectError(error.Off, run.sleep(.fromSeconds(1)));
    try expectEqual(Io.Clock.boot, ClockOfWait.clock.?);
}

test "an effect or a source routed twice is refused as the host is created, and named" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var core: Core = .{ .a = gpa };
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    var gate: Gate = .{ .io = io };
    // Two lists, each of which routes Save once.
    const first = Host.routesOf(&.{ .Save, .Load }, &gate);
    const second = Host.routesOf(&.{.Save}, &gate);
    const routes = first ++ second;
    const effects: Host.Options = .{ .routes = &routes };
    try expectEqual(Host.Options.Twice{ .effect = .Save }, effects.twice().?);
    try std.testing.expectError(error.EffectRoutedTwice, Host.create(gpa, io, rt, effects));
    const sources_twice = [_]Host.SourceRoute{
        Host.sourceRoute(.Pulse, uim.host.every),
        Host.sourceRoute(.Ticking, uim.host.every),
        Host.sourceRoute(.Pulse, uim.host.every),
    };
    const sources: Host.Options = .{ .routes = &first, .sources = &sources_twice };
    try expectEqual(Host.Options.Twice{ .source = .Pulse }, sources.twice().?);
    try std.testing.expectError(error.SourceRoutedTwice, Host.create(gpa, io, rt, sources));
    const once: Host.Options = .{ .routes = &first, .sources = sources_twice[0..2] };
    try expectEqual(null, once.twice());
}

test "an interval posts its source's kind without data" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.notify(.{ .want = .{ .pulse = 1 } });
    // The notification that turned it on, then three pulses.
    _ = try f.recorder.next("\"external\":4");
}

test "a runner runs each run on a thread of its own, from on to off" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const w = &f.watcher;
    _ = f.host.notify(.{ .want = .{ .folders = &.{ .{ .item = "/a" }, .{ .item = "/bb" } } } });
    _ = try f.recorder.next("changed 2");
    try w.began.reaches(2);
    // A folder no longer given is off: its runner is told, and returns. The other runs on.
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/bb" }} } });
    try w.told.reaches(1);
    try w.returned.reaches(1);
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/bb" }} } });
    _ = try f.recorder.next("\"external\":5");
    try expectEqual(2, w.began.load());
}

test "a run that ends by itself is off, and on again once its request is given anew" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const w = &f.watcher;
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/gone" }} } });
    _ = try f.recorder.next("ended Folder /gone Store.Failed");
    // Given again, it stays off.
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/gone" }} } });
    _ = try f.recorder.next("\"external\":2");
    try expectEqual(1, w.began.load());
    try expectEqual(0, w.told.load());
    // After a message without it, it is on again.
    _ = f.host.notify(.{ .want = .{ .folders = &.{} } });
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/gone" }} } });
    try w.began.reaches(2);
}

test "destroy turns every run off and waits for its runner" {
    const f = try Fixture.started(.{});
    const w = &f.watcher;
    _ = f.host.notify(.{ .want = .{ .folders = &.{ .{ .item = "/a" }, .{ .item = "/b" } }, .pulse = 1 } });
    try w.began.reaches(2);
    f.host.destroy();
    defer f.free();
    try expectEqual(2, w.returned.load());
    try expectEqual(2, w.told.load());
}

test "destroy passes each run of the shell's to onRun as off before it returns, after the last event" {
    const f = try Fixture.started(.{});
    const r = &f.recorder;
    _ = f.host.notify(.{ .want = .{ .shell = true } });
    const on = try r.run(0);
    try expect(on == .on);
    const last = f.host.notify(.{ .appActivated = .{} });
    // What the shell posts for a run turned off at destroy is dropped, with no event.
    r.post_at_off = f.host;
    f.host.destroy();
    defer f.free();
    const s = r.seen();
    try expectEqual(2, s.runs.items.len);
    try expectEqual(on.on.id, s.runs.items[1].off.id);
    // The off comes after the event of the last message, and no event after it.
    try expectEqual(s.events.items.len, s.events_before_run.items[1]);
    try expectEqual(last, s.answered.items[s.answered.items.len - 1].number);
}

test "a run turned on by a message queued before destroy is turned on and off" {
    const f = try Fixture.started(.{});
    const r = &f.recorder;
    const w = &f.watcher;
    const turned_on = f.host.notify(.{ .want = .{ .shell = true, .folders = &.{.{ .item = "/a" }} } });
    f.host.destroy();
    defer f.free();
    const s = r.seen();
    try expectEqual(2, s.runs.items.len);
    try expect(s.runs.items[0] == .on);
    try expectEqual(s.runs.items[0].on.id, s.runs.items[1].off.id);
    try expectEqual(s.events.items.len, s.events_before_run.items[1]);
    // The last message answered is the one that turned the runs on, or the change the runner posted
    // where it began before the stop was queued.
    const last = s.answered.items[s.answered.items.len - 1].number;
    try expect(last == turned_on or last == turned_on + 1);
    // The runner's run is turned off as the shell's is, whether its runner began or not.
    try expectEqual(1, w.told.load());
    try expectEqual(w.began.load(), w.returned.load());
}

test "destroy tells the shell of no run that a message turned off or that ended by itself" {
    const f = try Fixture.started(.{});
    const r = &f.recorder;
    const w = &f.watcher;
    _ = f.host.notify(.{ .want = .{ .shell = true, .folders = &.{.{ .item = "/gone" }} } });
    _ = try r.next("ended Folder /gone Store.Failed");
    _ = f.host.notify(.{ .want = .{ .shell = false } });
    _ = try r.run(1);
    f.host.destroy();
    defer f.free();
    try expectEqual(2, r.seen().runs.items.len);
    try expectEqual(0, w.told.load());
}

test "the shell hears of a run of its source and posts for it" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.notify(.{ .want = .{ .shell = true } });
    const on = try f.recorder.run(0);
    try expect(on == .on);
    try expectEqual(.Shell, on.on.source);
    _ = f.host.post(on.on.id, .{ .seen = .{ .n = 4 } });
    _ = try f.recorder.next("seen 4");
    // A kind its source doesn't post is refused.
    _ = f.host.post(on.on.id, .{ .changed = .{ .n = 1 } });
    _ = try f.recorder.next("\"reason\":\"wrong_source\"");
    // Off, the shell is told, and what it posts for the run is dropped.
    _ = f.host.notify(.{ .want = .{ .shell = false } });
    const off = try f.recorder.run(1);
    try expectEqual(on.on.id, off.off.id);
    _ = f.host.post(on.on.id, .{ .seen = .{ .n = 5 } });
    _ = f.host.notify(.{ .appActivated = .{} });
    const last = try f.recorder.next("\"external\":4");
    try expect(std.mem.indexOf(u8, last, "seen 5") == null);
}

test "a shell's message about a run of a runner is refused, and so is a source's kind without a run" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/a" }} } });
    _ = try f.recorder.next("changed 2");
    // The run of the folder has the id 1: the first the runtime turned on.
    const refused = f.host.post(1, .{ .changed = .{ .n = 9 } });
    _ = try f.recorder.next("a runner of the core runs this run");
    try expectContains(try shells(&f.recorder, refused, .post, 1), "\"reason\":\"not_available\"");
    _ = f.host.notify(.{ .changed = .{ .n = 9 } });
    _ = try f.recorder.next("\"action\":\"notify:changed\",\"reason\":\"wrong_source\"");
    _ = f.host.startTask(main, .Tick);
    _ = try f.recorder.next("\"action\":\"start_task\",\"reason\":\"wrong_source\"");
}

// ---- shutting down ----

test "destroy stops requests in flight and frees what is queued" {
    const f = try Fixture.started(.{});
    f.gate.held.store(true, .release);
    _ = f.host.send(main, .push, {}, null);
    _ = f.host.send(main, .load, .{ .n = 1 }, null);
    _ = try f.recorder.next("\"op\":\"Op.Load\"");
    for (0..50) |_| _ = f.host.notify(.{ .watcher = .{ .a = &.{ 1, 2, 3 } } });
    f.destroy();
}

// ---- many threads ----

const senders = 8;
const sends_each = 150;

fn sender(host: *Host, index: usize) void {
    for (0..sends_each) |i| {
        _ = if (i % 3 == index % 3)
            host.notify(.{ .watcher = .{} })
        else
            host.send(main, .load, .{ .n = 1 }, null);
    }
}

test "messages from many threads are each handled once, one at a time" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    var threads: [senders]std.Thread = undefined;
    for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, sender, .{ f.host, i });
    for (threads) |t| t.join();
    // Every load ends in exactly one result or one Superseded; every notify is counted.
    const notifies = senders * sends_each / 3;
    const loads = senders * sends_each - notifies;
    const done = try f.recorder.next(std.fmt.comptimePrint("\"settled\":{d},", .{loads}));
    try expectContains(done, std.fmt.comptimePrint("\"external\":{d}", .{notifies}));
    try expectContains(done, "\"running\":[]");
    // The loads of one item run one at a time: one replaced before its turn came never ran.
    const runs = f.gate.runs.load(.monotonic);
    try expect(runs >= 1 and runs <= loads);
}

/// Sends `sends_each` notifications, keeping the number each was returned.
fn numberedSender(host: *Host, numbers: *[sends_each]u64) void {
    for (numbers) |*number| number.* = host.notify(.{ .watcher = .{} });
}

test "messages sent from many threads are numbered in the order their events answer them" {
    const gpa = std.testing.allocator;
    const f = try Fixture.started(.{});
    defer f.destroy();
    var numbers: [senders][sends_each]u64 = undefined;
    var threads: [senders]std.Thread = undefined;
    for (&threads, &numbers) |*t, *of_thread| t.* = try std.Thread.spawn(.{}, numberedSender, .{ f.host, of_thread });
    for (threads) |t| t.join();
    const all = senders * sends_each;
    _ = try f.recorder.next(std.fmt.comptimePrint("\"external\":{d}}}", .{all}));

    // Each thread's numbers rise, and together they are every number after the start's, once.
    var seen: [all + 2]bool = @splat(false);
    for (numbers) |of_thread| {
        for (of_thread[1..], of_thread[0 .. of_thread.len - 1]) |later, earlier| try expect(later > earlier);
        for (of_thread) |number| {
            try expect(number >= 2 and number <= all + 1 and !seen[number]);
            seen[number] = true;
        }
    }
    // A notification leads to one event: the events answer the start, then each number in turn.
    const answered = try f.recorder.answers(gpa);
    defer gpa.free(answered);
    try expectEqual(1 + all, answered.len);
    try expectEqual(abi.MessageKind.start, answered[0].message);
    for (answered, 1..) |a, number| try expectEqual(number, a.number);
    for (answered[1..]) |a| try expectEqual(abi.Answers{
        .number = a.number,
        .message = .notify,
        .sender = .shell,
        .has_id = 1,
        .id = @backingInt(g.NotificationKind.watcher),
    }, a);
}

// ---- what an event answers ----

/// An event so far that answers a message `message` that `by` sent.
fn answerOf(r: *Recorder, message: abi.MessageKind, by: abi.Sender) !abi.Answers {
    const all = try r.answers(std.testing.allocator);
    defer std.testing.allocator.free(all);
    for (all) |a| if (a.message == message and a.sender == by) return a;
    std.debug.print("no event answers a {t} of the {t}\n", .{ message, by });
    return error.TestNoAnswer;
}

/// The event that answers the shell's message `number`, a `message` about `id`, once it came.
fn shells(r: *Recorder, number: u64, message: abi.MessageKind, id: ?u64) ![]const u8 {
    const got = try r.answering(number);
    try expectEqual(abi.Answers{
        .number = number,
        .message = message,
        .sender = .shell,
        .has_id = @intFromBool(id != null),
        .id = id orelse 0,
    }, got.answers);
    return got.text;
}

test "an event names the message it answers: its number, its function, its sender and its id" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const r = &f.recorder;
    // The first event answers the first message, the start, which is about nothing.
    _ = try shells(r, 1, .start, null);

    // An action that begins a call holds it in `running`; the executor's outcome names the call.
    const save = f.host.send(main, .save, {}, null);
    const call = try runningId(try shells(r, save, .send, @backingInt(g.Action.save)));
    _ = try r.next("\"view\":\"Saved\"");
    const saved = try answerOf(r, .resolve, .executor);
    try expect(saved.number > save);
    try expectEqual(.{ @as(u8, 1), call }, .{ saved.has_id, saved.id });

    // A notification, an edit and a start of a task, each answered while a view is open.
    _ = try shells(r, f.host.send(main, .home, {}, null), .send, @backingInt(g.Action.home));
    _ = try shells(r, f.host.notify(.{ .appActivated = .{} }), .notify, @backingInt(g.NotificationKind.appActivated));
    const edit = try shells(r, f.host.edit(main, .{ .Rename = .{} }, null), .edit, @backingInt(g.Form.Rename));
    try expectContains(edit, "\"reason\":\"no_form\"");
    const task = try shells(r, f.host.startTask(main, .Tick), .start_task, @backingInt(g.Task.Tick));
    try expectContains(task, "\"reason\":\"wrong_source\"");

    // The shell's effect: a cancel and a resolve of its call name it.
    _ = try shells(r, f.host.send(main, .copy, {}, null), .send, @backingInt(g.Action.copy));
    const effect = try r.effect(0);
    try expectContains(try shells(r, f.host.cancel(effect.id), .cancel, effect.id), "\"reason\":\"not_cancellable\"");
    const outcome: Host.Outcome = .{ .result = .{ .Copy = .{ .n = 4 } } };
    const resolved = f.host.resolve(effect.id, effect.step, outcome);
    try expectContains(try shells(r, resolved, .resolve, effect.id), "Op.Copy ok 4");

    // An executor's progress names its call.
    const push = f.host.send(main, .push, {}, null);
    const pushed = try runningId(try shells(r, push, .send, @backingInt(g.Action.push)));
    _ = try r.next("Op.Push ok");
    const reported = try answerOf(r, .progress, .executor);
    try expect(reported.number > push);
    try expectEqual(.{ @as(u8, 1), pushed }, .{ reported.has_id, reported.id });

    // A runner's post, and a runner that returned, name their runs.
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/a" }} } });
    _ = try r.next("changed 2");
    const posted = try answerOf(r, .post, .runner);
    try expectEqual(1, posted.has_id);
    _ = f.host.notify(.{ .want = .{ .folders = &.{.{ .item = "/gone" }} } });
    _ = try r.next("ended Folder /gone Store.Failed");
    const ended = try answerOf(r, .end_run, .runner);
    try expect(ended.number > posted.number and ended.id != posted.id);

    // A task a runner started names its run.
    _ = f.host.notify(.{ .want = .{ .tick = 1 } });
    _ = try r.next("Op.Bg ok");
    _ = f.host.notify(.{ .want = .{ .tick = 0 } });
    const ticked = try answerOf(r, .post_task, .runner);
    try expect(ticked.has_id == 1 and ticked.id != posted.id and ticked.id != ended.id);

    // The shell's run: what it posts for it, and that it ended.
    _ = f.host.notify(.{ .want = .{ .shell = true } });
    const run = (try r.run(0)).on.id;
    try expectContains(try shells(r, f.host.post(run, .{ .seen = .{ .n = 4 } }), .post, run), "seen 4");
    try expectContains(try shells(r, f.host.postTask(run, .Tick), .post_task, run), "\"reason\":\"wrong_source\"");
    try expectContains(try shells(r, f.host.endRun(run, null), .end_run, run), "ended Shell  nothing");

    // Whatever sent them, the events answer rising numbers.
    const all = try r.answers(std.testing.allocator);
    defer std.testing.allocator.free(all);
    for (all[1..], all[0 .. all.len - 1]) |later, earlier| try expect(later.number > earlier.number);
}

test "a message handled without an event is passed over: the next event answers a later number" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const r = &f.recorder;
    _ = f.host.send(main, .copy, {}, null);
    const effect = try r.effect(0);
    _ = try r.answering(f.host.resolve(effect.id, effect.step, .{ .result = .{ .Copy = .{} } }));
    // A result and a cancel of a call that ended are races the host drops.
    const late = f.host.resolve(effect.id, effect.step, .{ .result = .{ .Copy = .{} } });
    const cancelled = f.host.cancel(effect.id);
    const after = f.host.notify(.{ .appActivated = .{} });
    try expectEqual(.{ late + 1, late + 2 }, .{ cancelled, after });
    _ = try shells(r, after, .notify, @backingInt(g.NotificationKind.appActivated));
    const all = try r.answers(std.testing.allocator);
    defer std.testing.allocator.free(all);
    for (all) |a| try expect(a.number != late and a.number != cancelled);
    try expectEqual(after, all[all.len - 1].number);
}

// ---- an executor without a host ----

test "an executor runs on a test job, which records its progress" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var gate: Gate = .{ .io = std.testing.io };
    const routes = Host.routesOf(&.{ .Save, .Push }, &gate);

    const push = Host.TestJob(.Push).create(arena, std.testing.io, .{ .n = 3 }, .{ .item = "/item/a" });
    try expectEqual(3, (try push.run(routes[1].executor)).n);
    try expectEqual(1, push.reported.items.len);
    try expectEqual(5, push.reported.items[0].n);

    // Routed to another effect, the executor fails the job.
    const save = Host.TestJob(.Push).create(arena, std.testing.io, .{ .n = 1 }, .{ .item = "/item/a" });
    try std.testing.expectError(error.OpFailed, save.run(routes[0].executor));
    try expectEqual(.Internal, save.job.failure.?.name);

    // A job that is cancelled: the executor is told, and stops.
    gate.held.store(true, .release);
    const held = Host.TestJob(.Save).create(arena, std.testing.io, .{ .n = 2 }, .{ .item = "/item/a" });
    held.cancel(routes[0].executor);
    try std.testing.expectError(error.OpFailed, held.run(routes[0].executor));
    try expectEqual(.Cancelled, held.job.failure.?.name);
    try expectEqual(1, gate.told.load(.monotonic));
    try expectEqual(1, gate.stopped.load());
    try expectEqual(0, held.reported.items.len);
}

// ---- the C ABI ----

const Project = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    gate: Gate,
    table: [1]Host.Route,

    pub const machine = g;

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, io: Io, _: void) !*Project {
        const p = try gpa.create(Project);
        p.arena = .init(gpa);
        p.core = .{ .a = p.arena.allocator() };
        p.gate = .{ .io = io };
        p.table = Host.routesOf(&.{.Save}, &p.gate);
        return p;
    }

    pub fn destroy(p: *Project) void {
        const gpa = p.arena.child_allocator;
        p.arena.deinit();
        gpa.destroy(p);
    }

    pub fn app(p: *Project) Rt.App {
        return .of(&p.core);
    }

    pub fn routes(p: *Project) []const Host.Route {
        return &p.table;
    }
};

const C = abi.Abi(Project);

/// Describes the event and gives it back.
fn cEvent(ctx: ?*anyopaque, event: *const abi.Event) callconv(.c) void {
    const r: *Recorder = @ptrCast(@alignCast(ctx.?));
    defer C.release_event(event);
    r.addEvent(event);
}

fn cEffect(ctx: ?*anyopaque, effect: *const abi.Effect) callconv(.c) void {
    const r: *Recorder = @ptrCast(@alignCast(ctx.?));
    defer C.release_effect(effect);
    const about: *const Held(types.Subject) = @ptrCast(@alignCast(effect.subject.?));
    if (!std.mem.startsWith(u8, std.mem.span(about.item.?), "/item/")) @panic("wrong subject");
    // Every call is made in the one window.
    if (effect.window != main) @panic("wrong window");
    const request: *const Held(types.N) = @ptrCast(@alignCast(effect.payload.?));
    const n: ?i64 = if (request.has_n != 0) request.n else null;
    const named: g.Effect = @fromBackingInt(@intCast(effect.effect_id));
    r.addEffect(effect.request_id, effect.step, @tagName(named), nText(r.gpa, n));
}

/// The index of an operation of the machine.
fn opId(name: []const u8) u32 {
    return @backingInt(std.meta.stringToEnum(g.Operation, name).?);
}

/// The index of an effect of the machine.
fn effectId(name: []const u8) u32 {
    return @backingInt(std.meta.stringToEnum(g.Effect, name).?);
}

fn numbered(value: i64) Held(types.N) {
    return .{ .has_n = 1, .n = value };
}

const home = @backingInt(g.View.Home);
const err_view = @backingInt(g.View.Err);

test "the C ABI: a session through the exported functions" {
    const gpa = std.testing.allocator;
    var recorder: Recorder = .init(gpa, std.testing.io);
    defer recorder.deinit();
    const core = C.create(null, null).?;
    defer C.destroy(core);

    // Before the start a message is dropped where it is sent: its number is 0, which no message gets.
    try expectEqual(0, C.send(core, main, 1, act(.save), null));
    try expectEqual(0, C.notify(core, @backingInt(g.NotificationKind.appActivated), null));
    try expectEqual(1, C.start(core, cEvent, cEffect, null, null, &recorder));
    try expectEqualStrings(
        "{\"type\":\"shown\",\"view\":\"Home\",\"kind\":\"main\",\"params\":false,\"stack\":[\"Home\"]," ++
            "\"error\":null," ++
            "\"viewModel\":{\"last\":[],\"settled\":0,\"progress\":0,\"external\":0}," ++
            "\"actions\":[\"save\",\"load\",\"push\",\"copy\",\"paste\",\"quit\",\"spin\"]," ++
            "\"blocking\":null,\"running\":[],\"revision\":1,\"quitting\":false}",
        try recorder.next("shown"),
    );

    _ = C.send(core, main, 0, act(.save), null);
    try expectEqualStrings(
        "{\"type\":\"rejected\",\"action\":\"save\",\"reason\":\"stale\",\"detail\":\"sent for revision 0, now at 1\"}",
        try recorder.next("rejected"),
    );
    _ = C.send(core, main, 1, act(.save), null);
    try expectContains(
        try recorder.next("\"blocking\":\"Op.Save\""),
        // The app core has no `doing` hook: the text is empty.
        "{\"id\":1,\"op\":\"Op.Save\",\"mode\":\"blocking\",\"task\":null,\"effect\":\"Save\"," ++
            "\"cancellable\":false,\"cancelling\":false,\"doing\":\"\"}",
    );
    try expectContains(try recorder.next("\"view\":\"Saved\""), "\"revision\":3"); // one main view closed, one opened

    const rows = C.slice(core, main, 3, @backingInt(g.List.rows), 1, 3).?;
    try expectEqual(3, rows.items_len);
    const items: [*]const Held(types.Row) = @ptrCast(@alignCast(rows.items.?));
    try expectEqual(.{ 1, 2, 3 }, .{ items[0].n, items[1].n, items[2].n });
    try expectEqual(@backingInt(g.List.rows), rows.list);
    C.release_range(rows);
    try expectEqual(null, C.slice(core, main, 1, @backingInt(g.List.rows), 1, 3));
    try expectEqual(null, C.slice(core, main, 3, 99, 1, 3));
    const none = C.slice(core, main, 3, @backingInt(g.List.rows), 1, 0).?;
    try expectEqual(.{ null, 0 }, .{ none.items, none.items_len });
    C.release_range(none);
    C.release_range(null);

    _ = C.send(core, main, 3, act(.home), null);
    _ = C.notify(core, @backingInt(g.NotificationKind.appActivated), null);
    try expectContains(try recorder.next("\"external\":1"), "\"revision\":5");
    _ = C.notify(core, 99, null);
    try expectContains(
        try recorder.next("rejected"),
        "\"action\":\"notify\",\"reason\":\"unreadable\",\"detail\":\"the machine declares no such notification\"",
    );
    _ = C.edit(core, main, 5, @backingInt(g.Form.Rename), null);
    try expectContains(try recorder.next("rejected"), "\"action\":\"edit:Rename\",\"reason\":\"no_form\"");
    _ = C.edit(core, main, 5, 99, null);
    try expectContains(
        try recorder.next("rejected"),
        "\"edit\",\"reason\":\"unreadable\",\"detail\":\"the machine has no such form\"",
    );

    _ = C.send(core, main, 5, act(.copy), null);
    const effect = try recorder.effect(0);
    try expectEqualStrings("Copy", effect.effect);
    try expectEqualStrings("{}", effect.payload);
    _ = C.cancel(core, effect.id);
    try expectContains(try recorder.next("rejected"), "\"reason\":\"not_cancellable\"");
    _ = C.resolve(core, effect.id, effect.step, effectId("Copy"), &.{ .result = &numbered(9) });
    _ = try recorder.next("\"last\":[\"Op.Save ok\",\"Op.Copy ok 9\"]");

    // The action says what the payload points to.
    _ = C.send(core, main, 5, act(.load), &numbered(2));
    const load = try recorder.effect(1);
    try expectEqualStrings("{\"n\":2}", load.payload);
    _ = C.resolve(core, load.id, load.step, effectId("Load"), &.{ .result = &numbered(2) });
    _ = try recorder.next("\"last\":[\"Op.Save ok\",\"Op.Copy ok 9\",\"Op.Load ok 2\"]");
    // A message the core can't read is refused under a number of its own.
    const unread = C.send(core, main, 5, 99, null);
    try expectContains(
        try recorder.next("rejected"),
        "\"send\",\"reason\":\"unreadable\",\"detail\":\"the machine has no such action\"",
    );
    const refusal = try recorder.answering(unread);
    const named: abi.Answers = .{ .number = unread, .message = .send, .sender = .shell, .has_id = 0, .id = 0 };
    try expectEqual(named, refusal.answers);
    try expectContains(refusal.text, "\"reason\":\"unreadable\"");
    _ = C.send(core, main, 5, act(.load), null);
    try expectContains(
        try recorder.next("rejected"),
        "\"action\":\"load\",\"reason\":\"unreadable\",\"detail\":\"the payload is NULL\"",
    );

    _ = C.send(core, main, 5, act(.copy), null);
    const failing = try recorder.effect(2);
    const denied: abi.OpError = .{ .error_id = @backingInt(g.Error.@"Clipboard.Denied"), .cause = "no" };
    _ = C.resolve(core, failing.id, failing.step, effectId("Copy"), &.{ .@"error" = &denied });
    const refused = try recorder.next("\"view\":\"Err\"");
    try expectContains(refused, "\"error\":{\"name\":\"Clipboard.Denied\",\"cause\":\"no\"}");
    _ = C.send(core, main, 6, act(.close), null);
    try expectContains(try recorder.next("\"view\":\"Home\""), "\"revision\":7");

    // An outcome the core can't read fails the effect.
    var revision: u64 = 7;
    const busy: abi.OpError = .{
        .error_id = @backingInt(g.Error.@"Clipboard.Busy"),
        .data = &Held(types.Subject){ .item = "\xff" },
    };
    const unreadable = [_]struct { u32, ?*const abi.Outcome, []const u8 }{
        .{ effectId("Copy"), null, "resolved without an outcome" },
        .{ 99, &.{}, "resolved with an unknown effect id" },
        .{ effectId("Copy"), &.{}, "the N is NULL" },
        .{ effectId("Copy"), &.{ .@"error" = &.{ .error_id = 99 } }, "resolved with an unknown error id" },
        .{ effectId("Copy"), &.{ .@"error" = &busy }, "Subject.item is not UTF-8" },
    };
    for (unreadable, 3..) |case, index| {
        _ = C.send(core, main, revision, act(.copy), null);
        const effect_at = try recorder.effect(index);
        _ = C.resolve(core, effect_at.id, effect_at.step, case[0], case[1]);
        try expectContains(try recorder.next("\"view\":\"Err\""), case[2]);
        _ = C.send(core, main, revision + 1, act(.close), null);
        revision += 2;
    }

    _ = C.send(core, main, revision, act(.quit), null);
    try expectEqualStrings("{\"type\":\"finished\"}", try recorder.next("finished"));
}

test "the C ABI: a shell reports the progress of its effect, which reaches the app core" {
    const gpa = std.testing.allocator;
    var recorder: Recorder = .init(gpa, std.testing.io);
    defer recorder.deinit();
    const core = C.create(null, null).?;
    defer C.destroy(core);
    _ = C.start(core, cEvent, cEffect, null, null, &recorder);
    _ = try recorder.next("shown");

    // Push has no route in this project: the shell runs it.
    _ = C.send(core, main, 1, act(.push), null);
    const push = try recorder.effect(0);
    try expectEqualStrings("Push", push.effect);
    _ = try recorder.next("\"op\":\"Op.Push\"");
    try expectEqual(1, push.step);
    _ = C.progress(core, push.id, push.step, effectId("Push"), &Held(types.Step){ .n = 5 });
    _ = try recorder.next("\"progress\":5");
    _ = C.progress(core, push.id, push.step, effectId("Push"), &Held(types.Step){ .n = 2 });
    _ = try recorder.next("\"progress\":7");

    const refused = [_]struct { u32, abi.Shaped, []const u8 }{
        .{ 99, null, "\"reason\":\"unreadable\",\"detail\":\"the machine has no such effect\"" },
        .{ effectId("Push"), null, "\"reason\":\"unreadable\",\"detail\":\"the Step is NULL\"" },
        // Copy has no progress type: its case is of another effect all the same.
        .{
            effectId("Copy"),
            null,
            "\"reason\":\"wrong_payload\",\"detail\":\"the data is that of Copy, not of Push\"",
        },
    };
    for (refused) |case| {
        const number = C.progress(core, push.id, push.step, case[0], case[1]);
        const rejected = try recorder.next("rejected");
        try expectEqual(
            abi.Answers{ .number = number, .message = .progress, .sender = .shell, .has_id = 1, .id = push.id },
            (try recorder.answering(number)).answers,
        );
        var buf: [64]u8 = undefined;
        try expectContains(rejected, try std.fmt.bufPrint(&buf, "\"action\":\"progress:{d}\"", .{push.id}));
        try expectContains(rejected, case[2]);
    }

    _ = C.resolve(core, push.id, push.step, effectId("Push"), &.{ .result = &numbered(1) });
    _ = try recorder.next("\"last\":[\"Op.Push ok 1\"]");
    // Late: the call ended, so its progress is dropped.
    const before = recorder.count();
    const late = C.progress(core, push.id, push.step, effectId("Push"), &Held(types.Step){ .n = 1 });
    const quit = C.send(core, main, 1, act(.quit), null);
    _ = try recorder.next("finished");
    try expectEqual(before + 1, recorder.count());
    // The event after the late one answers the next number: the late one was handled without one.
    try expectEqual(late + 1, quit);
    try expectEqual(quit, (try recorder.answering(quit)).answers.number);
}

/// Where a shell that records appends its log: each line it is handed, and
/// a newline. The core thread appends, and a test reads it, under `mutex`.
const Lines = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    text: std.ArrayList(u8) = .empty,
    /// How many lines were handed out, and how many of them ended with a zero byte.
    count: usize = 0,
    zero_ended: usize = 0,

    fn deinit(l: *Lines) void {
        l.text.deinit(l.gpa);
        l.* = undefined;
    }

    fn onLine(ctx: ?*anyopaque, line: [*:0]const u8, len: usize) callconv(.c) void {
        const l: *Lines = @ptrCast(@alignCast(ctx.?));
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        l.text.appendSlice(l.gpa, line[0..len]) catch @panic("out of memory");
        l.text.append(l.gpa, '\n') catch @panic("out of memory");
        l.count += 1;
        if (std.mem.len(line) == len) l.zero_ended += 1;
    }

    /// The log so far, in `gpa`.
    fn copy(l: *Lines) ![]u8 {
        l.mutex.lockUncancelable(l.io);
        defer l.mutex.unlock(l.io);
        return l.gpa.dupe(u8, l.text.items);
    }
};

test "the C ABI: a session it records, read back and replayed on a fresh runtime, reaches the same state" {
    const gpa = std.testing.allocator;
    var r: Recorder = .init(gpa, std.testing.io);
    defer r.deinit();
    var lines: Lines = .{ .gpa = gpa, .io = std.testing.io };
    defer lines.deinit();
    const core = C.create(null, null).?;
    defer C.destroy(core);
    C.record(core, Lines.onLine, &lines);
    _ = C.start(core, cEvent, cEffect, null, null, &r);
    _ = try r.next("shown");
    // The first line, which names the machine, and the line of `start`, before its event.
    const first = try lines.copy();
    defer gpa.free(first);
    const machine = try std.fmt.allocPrint(gpa, "{{\"machine\":\"{x:0>16}\",\"settings\":{{}}}}\n", .{g.digest});
    defer gpa.free(machine);
    try expect(std.mem.startsWith(u8, first, machine));
    try expect(std.mem.startsWith(u8, first[machine.len..], "{\"message\":{\"start\":{}},\"check\":{\"event\":\""));
    try expectEqual(2, std.mem.count(u8, first, "\n"));

    // An executor runs Save; the shell runs Copy and Load.
    _ = C.send(core, main, 1, act(.save), null);
    _ = try r.next("\"view\":\"Saved\"");
    _ = C.send(core, main, 3, act(.home), null);
    _ = C.notify(core, @backingInt(g.NotificationKind.appActivated), null);
    _ = try r.next("\"external\":1");
    _ = C.send(core, main, 5, 99, null);
    _ = try r.next("rejected");
    _ = C.send(core, main, 5, act(.copy), null);
    const copy = try r.effect(0);
    _ = C.resolve(core, copy.id, copy.step, effectId("Copy"), &.{ .result = &numbered(9) });
    _ = try r.next("\"Op.Copy ok 9\"");
    _ = C.send(core, main, 5, act(.load), &numbered(2));
    const load = try r.effect(1);
    _ = C.fail(core, load.id, load.step, @backingInt(g.Error.@"Clipboard.Denied"), "no");
    _ = try r.next("\"Op.Load Clipboard.Denied\"");
    _ = C.send(core, main, 5, act(.quit), null);
    _ = try r.next("finished");

    // Every line came as its message was done, before its event, each ended with a zero byte.
    const text = try lines.copy();
    defer gpa.free(text);
    try expect(std.mem.startsWith(u8, text, first));
    try expectEqual(lines.count, lines.zero_ended);
    try expectEqual(lines.count, std.mem.count(u8, text, "\n"));
    try expectContains(
        text,
        "{\"message\":{\"refuse\":{\"window\":1,\"message\":{\"send\":null},\"reason\":\"unreadable\"",
    );
    try expectContains(
        text,
        "{\"message\":{\"send\":{\"window\":1,\"action\":\"quit\",\"payload\":{\"none\":{}},\"revision\":5}}",
    );

    var read = try uim.MessageLog(g).Reader.init(gpa, text);
    defer read.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fresh: Core = .{ .a = arena.allocator() };
    const rt = Rt.create(gpa, .of(&fresh));
    defer rt.destroy();
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    var again: uim.MessageLog(g) = .init(&out.writer, read.settings.?, null);
    rt.recorder = again.recorder();
    const last = (try read.replay(rt)).?;
    try expect(last.event == .finished);
    try expectEqual(null, last.differs);
    try expectEqual(lines.count - 2, last.index);

    const original = &core.project.core;
    try expectEqual(original.applied.items.len, fresh.applied.items.len);
    for (original.applied.items, fresh.applied.items) |a, b| try expectEqualStrings(a, b);
    try expectEqual(.{ original.external, original.progress }, .{ fresh.external, fresh.progress });
    try expectEqual(core.runtime.depth(main), rt.depth(main));
    try expectEqual(core.runtime.top(main).?.view, rt.top(main).?.view);
    try expectEqualStrings(text, out.written());
}

test "the C ABI: recording is turned on before the session starts, or not at all" {
    var seen: Recorder = .init(std.testing.allocator, std.testing.io);
    defer seen.deinit();
    var lines: Lines = .{ .gpa = std.testing.allocator, .io = std.testing.io };
    defer lines.deinit();
    const core = C.create(null, null).?;
    _ = C.start(core, cEvent, cEffect, null, null, &seen);
    C.record(core, Lines.onLine, &lines);
    _ = try seen.next("shown");
    C.destroy(core);
    try expectEqual(0, lines.count);
}

test "the C ABI: destroying a null core does nothing" {
    C.destroy(null);
}

/// A project that makes no core as `how` says: its `create` fails, it routes an effect or a
/// source twice, or its allocator has no memory.
fn Unmade(comptime how: enum { project, effect_twice, source_twice, memory }) type {
    return struct {
        inner: *Project,
        effects: [2]Host.Route,
        sources: [2]Host.SourceRoute,

        const Self = @This();
        pub const machine = g;

        pub fn allocator() Allocator {
            return if (how == .memory) std.testing.failing_allocator else std.testing.allocator;
        }

        pub fn create(gpa: Allocator, io: Io, _: void) !*Self {
            if (how == .project) return error.NoShelf;
            const self = try gpa.create(Self);
            errdefer gpa.destroy(self);
            const inner = try Project.create(gpa, io, {});
            self.* = .{
                .inner = inner,
                .effects = inner.table ++ inner.table,
                .sources = @splat(Host.sourceRoute(.Pulse, uim.host.every)),
            };
            return self;
        }

        pub fn destroy(self: *Self) void {
            const gpa = self.inner.arena.child_allocator;
            self.inner.destroy();
            gpa.destroy(self);
        }

        pub fn app(self: *Self) Rt.App {
            return self.inner.app();
        }

        pub fn routes(self: *Self) []const Host.Route {
            return if (how == .effect_twice) &self.effects else self.inner.routes();
        }

        pub fn sourceRoutes(self: *Self) []const Host.SourceRoute {
            return if (how == .source_twice) &self.sources else self.sources[0..1];
        }
    };
}

/// The kind and the sentence `create` gives for `P`, with a `why` it fills.
fn unmade(comptime P: type) !struct { abi.CreateFailureKind, []const u8 } {
    const U = abi.Abi(P);
    // A shell that asks no reason gets none, and no core.
    try expectEqual(null, U.create(null, null));
    const S = struct {
        var why: abi.CreateFailure = undefined;
    };
    try expectEqual(null, U.create(null, &S.why));
    return .{ S.why.kind, std.mem.sliceTo(&S.why.text, 0) };
}

test "the C ABI: a core not made says why: its project failed, or routes twice, or there was no memory" {
    const project = try unmade(Unmade(.project));
    try expectEqual(.project, project[0]);
    try expectEqualStrings("NoShelf", project[1]);

    const effect = try unmade(Unmade(.effect_twice));
    try expectEqual(.routes, effect[0]);
    try expectEqualStrings("the effect Save is routed twice", effect[1]);

    const source = try unmade(Unmade(.source_twice));
    try expectEqual(.routes, source[0]);
    try expectEqualStrings("the source Pulse is routed twice", source[1]);

    const memory = try unmade(Unmade(.memory));
    try expectEqual(.memory, memory[0]);
    try expectEqualStrings("the core ran out of memory", memory[1]);
}

// ---- the events of the C ABI ----

test "the event structs are laid out as C lays them out" {
    const word = @sizeOf(usize);
    try expectEqual(4, @sizeOf(abi.EventType));
    try expectEqual(4, @sizeOf(abi.Kind));
    try expectEqual(4, @sizeOf(abi.Mode));
    try expectEqual(.{ 1, 2, 3, 4 }, .{
        @backingInt(abi.EventType.shown),    @backingInt(abi.EventType.rejected),
        @backingInt(abi.EventType.finished), @backingInt(abi.EventType.failed),
    });
    try expectEqual(.{ 0, 1, 2, 3, 4 }, .{
        @backingInt(abi.Kind.main),    @backingInt(abi.Kind.dialog), @backingInt(abi.Kind.foldout),
        @backingInt(abi.Kind.popover), @backingInt(abi.Kind.menu),
    });
    try expectEqual(.{ 0, 1, 2 }, .{
        @backingInt(abi.Mode.blocking), @backingInt(abi.Mode.detached), @backingInt(abi.Mode.concurrent),
    });
    try expectEqual(.{ 4, 0, 1, 2, 3, 4 }, .{
        @sizeOf(abi.CreateFailureKind),             @backingInt(abi.CreateFailureKind.settings),
        @backingInt(abi.CreateFailureKind.memory),  @backingInt(abi.CreateFailureKind.threads),
        @backingInt(abi.CreateFailureKind.project), @backingInt(abi.CreateFailureKind.routes),
    });
    try expectEqual(.{ 0, 4, 260 }, .{
        @offsetOf(abi.CreateFailure, "kind"), @offsetOf(abi.CreateFailure, "text"), @sizeOf(abi.CreateFailure),
    });
    try expectEqual(.{ 4, 0, 1, 2 }, .{
        @sizeOf(abi.Sender),              @backingInt(abi.Sender.shell),
        @backingInt(abi.Sender.executor), @backingInt(abi.Sender.runner),
    });
    try expectEqual(.{ 0, 8, 12, 16, 24, 32 }, .{
        @offsetOf(abi.Answers, "number"), @offsetOf(abi.Answers, "message"), @offsetOf(abi.Answers, "sender"),
        @offsetOf(abi.Answers, "has_id"), @offsetOf(abi.Answers, "id"),      @sizeOf(abi.Answers),
    });
    try expectEqual(0, @offsetOf(abi.Event, "type"));
    try expectEqual(8, @offsetOf(abi.Event, "answers"));
    try expectEqual(40, @offsetOf(abi.Event, "shown"));
    try expectEqual(40 + word, @offsetOf(abi.Event, "rejected"));
    try expectEqual(40 + 2 * word, @offsetOf(abi.Event, "failed"));
    try expectEqual(std.mem.alignForward(usize, 40 + 3 * word, 8), @sizeOf(abi.Event));

    try expectEqual(0, @offsetOf(abi.Shown, "windows"));
    try expectEqual(word, @offsetOf(abi.Shown, "windows_len"));
    try expectEqual(2 * word, @offsetOf(abi.Shown, "app_actions"));
    try expectEqual(3 * word, @offsetOf(abi.Shown, "app_actions_len"));
    try expectEqual(4 * word, @offsetOf(abi.Shown, "error"));
    try expectEqual(5 * word, @offsetOf(abi.Shown, "error_model"));
    try expectEqual(6 * word, @offsetOf(abi.Shown, "running"));
    try expectEqual(7 * word, @offsetOf(abi.Shown, "running_len"));
    try expectEqual(8 * word, @offsetOf(abi.Shown, "quit"));
    try expectEqual(8 * word + 4, @offsetOf(abi.Shown, "withdrawn"));
    try expectEqual(9 * word, @sizeOf(abi.Shown));

    try expectEqual(.{ 0, 8 }, .{ @offsetOf(abi.Window, "id"), @offsetOf(abi.Window, "kind") });
    const params = std.mem.alignForward(usize, 12, word);
    try expectEqual(params, @offsetOf(abi.Window, "params"));
    try expectEqual(params + word, @offsetOf(abi.Window, "stack"));
    try expectEqual(params + 2 * word, @offsetOf(abi.Window, "stack_len"));
    try expectEqual(params + 3 * word, @offsetOf(abi.Window, "error"));
    try expectEqual(params + 4 * word, @offsetOf(abi.Window, "actions"));
    try expectEqual(params + 5 * word, @offsetOf(abi.Window, "actions_len"));
    const revision = std.mem.alignForward(usize, params + 6 * word, 8);
    try expectEqual(revision, @offsetOf(abi.Window, "revision"));
    try expectEqual(revision + 8, @offsetOf(abi.Window, "front"));
    try expectEqual(revision + 16, @offsetOf(abi.Window, "closing"));
    try expectEqual(std.mem.alignForward(usize, revision + 17, 8), @sizeOf(abi.Window));
    try expectEqual(
        .{ 0, 4, 8, 8 + word },
        .{
            @offsetOf(abi.Withheld, "action_id"), @offsetOf(abi.Withheld, "reason_id"),
            @offsetOf(abi.Withheld, "why"),       @sizeOf(abi.Withheld),
        },
    );

    try expectEqual(
        .{ 0, 4, 8, 8 + word, 8 + 2 * word },
        .{
            @offsetOf(abi.OpenView, "view_id"),
            @offsetOf(abi.OpenView, "kind"),
            @offsetOf(abi.OpenView, "params"),
            @offsetOf(abi.OpenView, "view_model"),
            @offsetOf(abi.OpenView, "actions"),
        },
    );
    // What the view offers, its form and what covers it.
    try expectEqual(
        .{ 8 + 3 * word, 8 + 4 * word, 8 + 5 * word, 8 + 6 * word, 8 + 7 * word, 8 + 8 * word },
        .{
            @offsetOf(abi.OpenView, "actions_len"),  @offsetOf(abi.OpenView, "withheld"),
            @offsetOf(abi.OpenView, "withheld_len"), @offsetOf(abi.OpenView, "form"),
            @offsetOf(abi.OpenView, "covered"),      @sizeOf(abi.OpenView),
        },
    );

    try expectEqual(
        .{ 0, 4, 8, 16, 24, 24 + word, 24 + 2 * word, 24 + 3 * word, 24 + 4 * word },
        .{
            @offsetOf(abi.Form, "form_id"), @offsetOf(abi.Form, "valid"),      @offsetOf(abi.Form, "edits"),
            @offsetOf(abi.Form, "refused"), @offsetOf(abi.Form, "fields"),     @offsetOf(abi.Form, "errors"),
            @offsetOf(abi.Form, "hints"),   @offsetOf(abi.Form, "fields_len"), @sizeOf(abi.Form),
        },
    );
    try expectEqual(
        .{ 0, 8, 16, 20, 24, 24 + word, 24 + 2 * word },
        .{
            @offsetOf(abi.Effect, "request_id"), @offsetOf(abi.Effect, "window"),  @offsetOf(abi.Effect, "step"),
            @offsetOf(abi.Effect, "effect_id"),  @offsetOf(abi.Effect, "payload"), @offsetOf(abi.Effect, "subject"),
            @sizeOf(abi.Effect),
        },
    );
    const request = std.mem.alignForward(usize, 21, word);
    try expectEqual(
        .{ 0, 8, 16, 20, request, std.mem.alignForward(usize, request + word, 8) },
        .{
            @offsetOf(abi.Run, "run_id"), @offsetOf(abi.Run, "window"),  @offsetOf(abi.Run, "source_id"),
            @offsetOf(abi.Run, "on"),     @offsetOf(abi.Run, "request"), @sizeOf(abi.Run),
        },
    );
    try expectEqual(
        .{ 0, word, 2 * word, 3 * word },
        .{
            @offsetOf(abi.Range, "list"),      @offsetOf(abi.Range, "items"),
            @offsetOf(abi.Range, "items_len"), @sizeOf(abi.Range),
        },
    );

    try expectEqual(0, @offsetOf(abi.Running, "id"));
    try expectEqual(8, @offsetOf(abi.Running, "window"));
    try expectEqual(16, @offsetOf(abi.Running, "op"));
    try expectEqual(20, @offsetOf(abi.Running, "has_task"));
    try expectEqual(24, @offsetOf(abi.Running, "task"));
    try expectEqual(28, @offsetOf(abi.Running, "has_effect"));
    try expectEqual(32, @offsetOf(abi.Running, "effect"));
    try expectEqual(36, @offsetOf(abi.Running, "mode"));
    try expectEqual(40, @offsetOf(abi.Running, "cancellable"));
    try expectEqual(41, @offsetOf(abi.Running, "cancelling"));
    const doing = std.mem.alignForward(usize, 42, word);
    try expectEqual(doing, @offsetOf(abi.Running, "doing"));
    try expectEqual(doing + word, @offsetOf(abi.Running, "has_progress"));
    const progress = std.mem.alignForward(usize, doing + word + 1, word);
    try expectEqual(progress, @offsetOf(abi.Running, "progress"));
    try expectEqual(progress + word, @offsetOf(abi.Running, "has_asking"));
    try expectEqual(progress + word + 4, @offsetOf(abi.Running, "asking"));
    try expectEqual(std.mem.alignForward(usize, progress + word + 8, 8), @sizeOf(abi.Running));

    try expectEqual(.{ word, 2 * word }, .{ @offsetOf(abi.ErrorInfo, "cause"), @sizeOf(abi.ErrorInfo) });
    try expectEqual(.{ word, 2 * word }, .{ @offsetOf(abi.Rejected, "detail"), @sizeOf(abi.Rejected) });
    try expectEqual(.{ word, 2 * word }, .{ @offsetOf(abi.Failed, "cause"), @sizeOf(abi.Failed) });
    try expectEqual(.{ word, 2 * word }, .{ @offsetOf(abi.Outcome, "result"), @sizeOf(abi.Outcome) });
    try expectEqual(
        .{ word, 2 * word, 3 * word },
        .{ @offsetOf(abi.OpError, "cause"), @offsetOf(abi.OpError, "data"), @sizeOf(abi.OpError) },
    );
}

fn inFlight(
    id: u64,
    op: g.Operation,
    mode: uim.machine.Mode,
    task: ?g.Task,
    cancellable: bool,
    cancelling: bool,
    doing: []const u8,
    progress: ?g.Progress,
) Rt.Entry {
    // A call of a task waits for a call of its subject here; the others for their effect.
    const effect: ?g.Effect = if (task != null) null else std.meta.stringToEnum(g.Effect, @tagName(op)[3..]).?;
    return .{
        .id = id,
        .op = op,
        .mode = mode,
        .window = uim.runtime.main_window,
        .task = task,
        .cancellable = cancellable,
        .cancelling = cancelling,
        .subject = null,
        .effect = effect,
        .progress = progress,
        .doing = doing,
    };
}

/// The view model of the top view of the one window.
fn modelOf(shown: *const abi.Shown) *const Held(types.Model) {
    return @ptrCast(@alignCast(shown.window(main).?.top().?.view_model.?));
}

/// The one window of the machine, showing `stack`, with the rest of it.
fn oneWindow(
    stack: []const Rt.OpenView,
    err: ?Rt.ErrorInfo,
    actions: []const g.Action,
    revision: u64,
) Rt.OpenWindow {
    return .{
        .id = main,
        .kind = .main,
        .params = .{ .main = {} },
        .stack = stack,
        .@"error" = err,
        .actions = actions,
        .revision = revision,
        .closing = false,
        .front = 1,
    };
}

test "a shown event as a struct: strings, arrays, and what can be absent" {
    const gpa = std.testing.allocator;

    const full: Rt.Shown = .{
        .windows = &.{oneWindow(&.{
            .{
                .view = .Home,
                .kind = .main,
                .params = .{ .Home = {} },
                .view_model = .{ .Home = .{ .last = &.{"under"}, .settled = 1, .progress = 0, .external = 0 } },
            },
            .{
                .view = .Err,
                .kind = .dialog,
                .params = .{ .Err = {} },
                .view_model = .{ .Err = .{ .last = &.{"a\"b"}, .settled = 3, .progress = 0, .external = 0 } },
            },
        }, .{ .name = .@"Store.Failed", .cause = "exit 1" }, &.{ .close, .save, .quit }, 12)},
        .app_actions = &.{},
        // The app's error, which no window shows.
        .@"error" = .{ .name = .@"Clipboard.Denied", .cause = "at the start" },
        .running = &.{
            inFlight(7, .@"Op.Save", .blocking, null, false, false, "Saving\u{2026}", null),
            inFlight(8, .@"Op.Bg", .concurrent, .Tick, true, true, "", null),
            inFlight(9, .@"Op.Push", .detached, null, true, false, "Pushing 2 of 3", .{ .Push = .{ .n = 2 } }),
        },
        .quit = .none,
        .withdrawn = 0,
    };
    const event = try abi.writeEvent(g, gpa, .{ .shown = &full }, sent_first);
    defer abi.releaseEvent(event);
    try expectEqual(abi.EventType.shown, event.type);
    try expectEqual(null, event.rejected);
    try expectEqual(null, event.failed);
    const shown = event.shown.?;
    try expectEqual(1, shown.windows_len);
    const window = shown.window(main).?;
    try expectEqual(&shown.windows[0], window);
    try expectEqual(null, shown.window(main + 1));
    try expectEqual(.{ main, 0, null, 12, 1, 0 }, .{
        window.id, window.kind, window.params, window.revision, window.front, window.closing,
    });
    try expectEqual(2, window.stack_len);
    try expectEqual(&window.stack[1], window.top().?);
    try expectEqual(abi.Kind.dialog, window.top().?.kind);
    try expectEqual(err_view, window.top().?.view_id);
    try expectEqual(null, window.top().?.params); // a view without a params type
    try expectEqualStrings("a\"b", std.mem.span(uim.cabi.itemsOf(types.Model, "last", modelOf(shown))[0].?));
    try expectEqual(3, modelOf(shown).settled);
    // The view under it, with its own model.
    const under = window.find(home).?;
    try expectEqual(&window.stack[0], under);
    try expectEqual(abi.Kind.main, under.kind);
    const under_model: *const Held(types.Model) = @ptrCast(@alignCast(under.view_model.?));
    try expectEqualStrings("under", std.mem.span(uim.cabi.itemsOf(types.Model, "last", under_model)[0].?));
    try expectEqual(1, under_model.settled);
    try expectEqual(@backingInt(g.Error.@"Store.Failed"), window.@"error".?.error_id);
    try expectEqualStrings("exit 1", std.mem.span(window.@"error".?.cause));
    try expectEqual(@backingInt(g.Error.@"Clipboard.Denied"), shown.@"error".?.error_id);
    try expectEqualStrings("at the start", std.mem.span(shown.@"error".?.cause));
    try expectEqual(3, window.actions_len);
    try expectEqual(act(.close), window.actions[0]);
    try expectEqual(act(.save), window.actions[1]);
    try expectEqual(act(.quit), window.actions[2]);
    try expectEqual(0, shown.app_actions_len);
    try expectEqual(&shown.running[0], shown.blocking(main).?);
    try expectEqual(null, shown.blocking(0)); // the app waits for none
    try expectEqual(3, shown.running_len);
    const first = shown.running[0];
    try expectEqual(7, first.id);
    try expectEqual(main, first.window);
    try expectEqual(opId("Op.Save"), first.op);
    try expectEqual(1, first.has_effect);
    try expectEqual(effectId("Save"), first.effect);
    try expectEqual(0, first.has_task);
    try expectEqual(abi.Mode.blocking, first.mode);
    try expectEqual(.{ 0, 0 }, .{ first.cancellable, first.cancelling });
    try expectEqualStrings("Saving\u{2026}", std.mem.span(first.doing));
    try expectEqual(.{ 0, null }, .{ first.has_progress, first.progress }); // it reported none
    const second = shown.running[1];
    try expectEqual(8, second.id);
    try expectEqual(opId("Op.Bg"), second.op);
    try expectEqual(1, second.has_task);
    try expectEqual(@backingInt(g.Task.Tick), second.task);
    try expectEqual(0, second.has_effect); // it waits for a call of its subject
    try expectEqual(abi.Mode.concurrent, second.mode);
    try expectEqual(.{ 1, 1 }, .{ second.cancellable, second.cancelling });
    try expectEqualStrings("", std.mem.span(second.doing)); // empty, never null
    const third = shown.running[2];
    try expectEqual(opId("Op.Push"), third.op);
    try expectEqual(abi.Mode.detached, third.mode);
    try expectEqual(.{ 1, 0 }, .{ third.cancellable, third.cancelling });
    try expectEqualStrings("Pushing 2 of 3", std.mem.span(third.doing));
    // The data of its latest progress report, as the struct of its effect's progress type.
    try expectEqual(1, third.has_progress);
    const step: *const Held(types.Step) = @ptrCast(@alignCast(third.progress.?));
    try expectEqual(2, step.n);

    // Now with everything absent or empty.
    const bare: Rt.Shown = .{
        .windows = &.{oneWindow(&.{.{
            .view = .Home,
            .kind = .menu,
            .params = .{ .Home = {} },
            .view_model = .{ .Home = .{ .last = &.{}, .settled = 0, .progress = 0, .external = 0 } },
        }}, null, &.{}, 13)},
        .app_actions = &.{},
        .@"error" = null,
        .running = &.{},
        .quit = .none,
        .withdrawn = 0,
    };
    const again = try abi.writeEvent(g, gpa, .{ .shown = &bare }, sent_first);
    defer abi.releaseEvent(again);
    try expect(event != again);
    const bare_window = again.shown.?.window(main).?;
    try expectEqual(null, bare_window.top().?.form);
    try expectEqual(home, bare_window.top().?.view_id);
    try expectEqual(abi.Kind.menu, bare_window.top().?.kind);
    try expectEqual(null, bare_window.find(err_view));
    try expectEqual(.{ null, 0 }, .{ modelOf(again.shown.?).last, modelOf(again.shown.?).last_len });
    try expectEqual(null, bare_window.@"error");
    try expectEqual(null, again.shown.?.@"error");
    try expectEqual(null, again.shown.?.blocking(main));
    try expectEqual(.{ 1, 0, 0 }, .{ bare_window.stack_len, bare_window.actions_len, again.shown.?.running_len });

    // No window at all, while the start waits for a call made in no window: a normal state.
    var in_none = inFlight(3, .@"Op.Save", .blocking, null, false, false, "Starting", null);
    in_none.window = null;
    const none: Rt.Shown = .{
        .windows = &.{},
        .app_actions = &.{},
        .@"error" = null,
        .running = &.{in_none},
        .quit = .none,
        .withdrawn = 0,
    };
    const empty = try abi.writeEvent(g, gpa, .{ .shown = &none }, sent_first);
    defer abi.releaseEvent(empty);
    try expectEqual(.{ 0, null }, .{ empty.shown.?.windows_len, empty.shown.?.window(main) });
    try expectEqual(0, empty.shown.?.running[0].window);
    try expectEqual(&empty.shown.?.running[0], empty.shown.?.blocking(0).?);
    try expectEqual(null, empty.shown.?.blocking(main));
}

test "rejected, finished and failed events as structs" {
    const gpa = std.testing.allocator;
    const refused: Rt.Rejected = .{ .message = .{ .send = .save }, .reason = .stale, .detail = "sent for revision 1" };
    const send: Host.Answers = .{ .number = 4, .message = .{ .send = .save }, .sender = .shell };
    const rejected = try abi.writeEvent(g, gpa, .{ .rejected = refused }, send);
    defer abi.releaseEvent(rejected);
    try expectEqual(abi.EventType.rejected, rejected.type);
    // What the refusal says of its message is in `answers`.
    try expectEqual(abi.Answers{
        .number = 4,
        .message = .send,
        .sender = .shell,
        .has_id = 1,
        .id = @backingInt(g.Action.save),
    }, rejected.answers);
    try expectEqual(.stale, rejected.rejected.?.reason);
    try expectEqual(2, @backingInt(rejected.rejected.?.reason));
    try expectEqualStrings("sent for revision 1", std.mem.span(rejected.rejected.?.detail));
    try expectEqual(.{ null, null }, .{ rejected.shown, rejected.failed });

    // A message about an id the machine doesn't have, and a start, which is about nothing.
    const unknown: Host.Answers = .{ .number = 5, .message = .{ .notify = null }, .sender = .shell };
    const unreadable: Rt.Rejected = .{ .message = .{ .notify = null }, .reason = .unreadable };
    const unread = try abi.writeEvent(g, gpa, .{ .rejected = unreadable }, unknown);
    defer abi.releaseEvent(unread);
    const unknown_kind: abi.Answers = .{ .number = 5, .message = .notify, .sender = .shell, .has_id = 0, .id = 0 };
    try expectEqual(unknown_kind, unread.answers);

    const finished = try abi.writeEvent(g, gpa, .finished, .{
        .number = 9,
        .message = .{ .resolve = 3 },
        .sender = .executor,
    });
    defer abi.releaseEvent(finished);
    try expectEqual(abi.EventType.finished, finished.type);
    try expectEqual(.{ null, null, null }, .{ finished.shown, finished.rejected, finished.failed });
    const executors: abi.Answers = .{ .number = 9, .message = .resolve, .sender = .executor, .has_id = 1, .id = 3 };
    try expectEqual(executors, finished.answers);

    const failed = try abi.writeEvent(g, gpa, .{ .failed = .{ .reason = .no_view, .cause = "no view is open" } }, .{
        .number = 1,
        .message = .start,
        .sender = .shell,
    });
    defer abi.releaseEvent(failed);
    try expectEqual(abi.EventType.failed, failed.type);
    try expectEqual(.no_view, failed.failed.?.reason);
    try expectEqualStrings("no view is open", std.mem.span(failed.failed.?.cause));
    try expectEqual(.{ null, null }, .{ failed.shown, failed.rejected });
    const start: abi.Answers = .{ .number = 1, .message = .start, .sender = .shell, .has_id = 0, .id = 0 };
    try expectEqual(start, failed.answers);
}

/// What a hand-made event answers: the first message, a start.
const sent_first: Host.Answers = .{ .number = 1, .message = .start, .sender = .shell };

const sample_open: Rt.OpenView = .{
    .view = .Home,
    .kind = .main,
    .params = .{ .Home = {} },
    .view_model = .{ .Home = .{
        .last = &.{ "a line that is longer than the other strings", "another" },
        .settled = 2,
        .progress = 0,
        .external = 0,
    } },
};

const sample_shown: Rt.Shown = .{
    .windows = &.{oneWindow(
        &.{ sample_open, sample_open, sample_open },
        .{ .name = .@"Store.Failed", .cause = "because" },
        &.{ .save, .load },
        1,
    )},
    .app_actions = &.{},
    .@"error" = null,
    .running = &.{
        inFlight(1, .@"Op.Save", .blocking, .Tick, false, false, "Saving", null),
    },
    .quit = .none,
    .withdrawn = 0,
};

/// Gives back the events it is handed, on its own thread.
fn releaseAll(events: []const *const abi.Event) void {
    for (events) |event| abi.releaseEvent(event);
}

test "every event is an allocation of its own, which its release frees whole, on any thread" {
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    const gpa = counting.allocator();
    const kinds = [_]Rt.Event{
        .{ .shown = &sample_shown },
        .{ .rejected = .{ .message = .{ .send = .save }, .reason = .stale, .detail = "sent for revision 1" } },
        .finished,
        .{ .failed = .{ .reason = .no_view, .cause = "no view is open" } },
    };
    var events: [2 * kinds.len]*const abi.Event = undefined;
    for (&events, 0..) |*event, i| event.* = try abi.writeEvent(g, gpa, kinds[i % kinds.len], sent_first);
    // Each event keeps what it was written with while the others are written.
    try expectEqualStrings("because", std.mem.span(events[0].shown.?.windows[0].@"error".?.cause));
    try expect(events[0] != events[kinds.len]);
    try expect(counting.allocated_bytes > counting.freed_bytes);
    // The first half goes back on another thread, the rest here, in another order.
    const other = try std.Thread.spawn(.{}, releaseAll, .{events[0..kinds.len]});
    other.join();
    var i: usize = events.len;
    while (i > kinds.len) {
        i -= 1;
        abi.releaseEvent(events[i]);
    }
    try expectEqual(counting.allocated_bytes, counting.freed_bytes);
    try expectEqual(counting.allocations, counting.deallocations);
    abi.releaseEvent(null); // nothing to give back
}
