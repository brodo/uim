//! Recording the messages of a session and replaying them: a fresh core that
//! is handed the log of a session reaches the state of the recorded one and
//! shows the same view, whatever drove the session.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("sim_machines.zig");
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const must = uim.must;

/// An app core for the machine `busy`, which takes every kind of message,
/// and a world for the simulator. The core writes down what each hook was
/// handed in `trail`, so two cores that were handed the same agree on it.
const Busy = struct {
    const M = machines.busy.M;
    const S = uim.sim.Simulation(M);
    const Rt = S.Rt;
    const Log = uim.MessageLog(M);

    runtime: *Rt,
    world: S.World,
    forms: uim.FormStore(M) = .init(gpa),
    ok: bool = true,
    trail: std.ArrayList(u8) = .empty,

    fn create() *Busy {
        const c = must(gpa.create(Busy));
        c.* = .{ .runtime = undefined, .world = .of(c) };
        c.runtime = Rt.create(gpa, .of(c));
        return c;
    }

    fn destroy(c: *Busy) void {
        c.trail.deinit(gpa);
        c.forms.deinit();
        c.runtime.destroy();
        gpa.destroy(c);
    }

    fn note(c: *Busy, comptime format: []const u8, args: anytype) void {
        must(c.trail.print(gpa, format ++ ";", args));
    }

    // ---- the app core ----

    pub fn state(c: *const Busy, _: Allocator, _: []const Rt.Running) M.State {
        return .{ .ok = c.ok };
    }

    /// The lines of the machine, and an interval of a second.
    pub fn sources(c: *const Busy, _: Allocator, comptime source: M.Source) []const M.SourceRequestOf(source) {
        return switch (source) {
            .Lines => machines.busy.lines(c.ok),
            .Beat => &.{.{ .milliseconds = 1000 }},
        };
    }

    pub fn onSourceEnded(c: *Busy, comptime source: M.Source, _: M.SourceRequestOf(source), err: ?Rt.OpError) void {
        c.note("{t} ended {s}", .{ source, if (err) |e| @tagName(e.name) else "-" });
    }

    pub fn step(c: *Busy, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const effects = comptime uim.compile.tagNames(M.EffectOf(op));
        const l = last orelse {
            if (comptime std.mem.eql(u8, @tagName(op), "Op.Pick")) c.note("pick {s}", .{call.action.pick.path});
            if (comptime effects.len != 0) return @unionInit(M.Next(op), effects[0], {});
            if (op == .@"Op.Flip") c.ok = !c.ok;
            return .done;
        };
        if (comptime effects.len == 0) unreachable;
        switch (l) {
            inline else => |ended| switch (ended) {
                .result => {
                    c.note("{t} {d} done", .{ op, call.id });
                    return .done;
                },
                .failure => |err| {
                    c.note("{t} {d} {t}", .{ op, call.id, err.name });
                    return .{ .fail = err };
                },
            },
        }
    }

    pub fn onProgress(c: *Busy, comptime op: M.Operation, call: Rt.Call(op), data: M.StepProgress(op)) void {
        if (comptime std.mem.eql(u8, @tagName(op), "Op.Push")) c.note("push {d} {d}%", .{ call.id, data.Push.percent });
    }

    pub fn edit(c: *Busy, comptime form: M.Form, fields: M.FieldsOf(form)) void {
        c.note("edit {s}", .{fields.title orelse "-"});
        c.forms.edit(form, fields);
    }

    pub fn onExternal(c: *Busy, comptime kind: M.NotificationKind, _: M.NotificationOf(kind)) void {
        c.note("{t}", .{kind});
    }

    pub fn onOpen(c: *Busy, comptime view: M.View, params: M.ViewParamsOf(view)) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Busy, comptime view: M.View, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view) != null) c.forms.close(.F);
    }

    pub fn validate(c: *const Busy, _: Allocator, comptime form: M.Form) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const title = fields.title orelse "";
        return .{ .fields = fields, .errors = .{ .title = if (title.len == 0) "Required" else null } };
    }

    // ---- the world ----

    pub fn fail(_: *Busy, _: Allocator, comptime _: M.DataError, _: *const Rt.Request) !?M.DataOf(.@"E.Slow") {
        return .{ .why = "slow", .again = &.{ .why = "still" } };
    }

    pub fn disturb(_: *Busy, _: Allocator, _: std.Random) !?M.Notification {
        return .{ .watcher = .{} };
    }

    /// A run of a line sees its line.
    pub fn post(
        _: *Busy,
        _: Allocator,
        comptime source: M.Source,
        request: M.SourceRequestOf(source),
        _: std.Random,
    ) !?S.Posted {
        return switch (source) {
            .Lines => .{ .notification = .{ .seen = request } },
            .Beat => null,
        };
    }
};

/// The log as its text, in `gpa`.
fn textOf(log: anytype) []const u8 {
    return must(std.fmt.allocPrint(gpa, "{f}", .{log}));
}

/// The text of the log of `original`, read back and replayed on a fresh core
/// that records again: it receives the same messages, and reaches the same
/// state and view. Returns the fresh core.
fn replayed(text: []const u8) !*Busy {
    var read = try Busy.Log.read(gpa, text);
    defer read.deinit();
    const copy = Busy.create();
    errdefer copy.destroy();
    var again: Busy.Log = .init(gpa);
    defer again.deinit();
    copy.runtime.recorder = again.recorder();
    _ = read.replay(copy.runtime);
    copy.runtime.recorder = null;
    const text_again = textOf(again);
    defer gpa.free(text_again);
    try expectEqualStrings(text, text_again);
    return copy;
}

/// Do the two cores agree on what their hooks were handed, their state, the
/// edits they counted and the view they show?
fn expectSame(a: *Busy, b: *Busy) !void {
    try expectEqualStrings(a.trail.items, b.trail.items);
    try expectEqual(a.ok, b.ok);
    try expectEqual(a.runtime.edits, b.runtime.edits);
    try expect(uim.typed.eql(a.runtime.state().*, b.runtime.state().*));
    const shown_a = a.runtime.refresh();
    const shown_b = b.runtime.refresh();
    try expectEqual(std.meta.activeTag(shown_a), std.meta.activeTag(shown_b));
    switch (shown_a) {
        .shown => |s| try expect(uim.typed.eql(s.*, shown_b.shown.*)),
        else => {},
    }
}

test "a replayed session of every kind of message reaches the state and the view of the recorded one" {
    const Kind = std.meta.Tag(Busy.Log.Input);
    var kinds: std.EnumSet(Kind) = .empty;
    for (0..8) |seed| {
        const original = Busy.create();
        defer original.destroy();
        var log: Busy.Log = .init(gpa);
        defer log.deinit();
        original.runtime.recorder = log.recorder();
        var s: Busy.S.Simulator = .init(gpa, original.runtime, original.world, seed, .{});
        defer s.deinit();
        try expect(try s.run(300) == null);
        original.runtime.recorder = null;
        for (log.inputs.items) |input| kinds.insert(std.meta.activeTag(input));

        const text = textOf(log);
        defer gpa.free(text);
        const copy = try replayed(text);
        defer copy.destroy();
        try expectSame(original, copy);
    }
    // The simulator sends every kind of message but a refusal, which a driver
    // sends for a message it could not read, and the end of a run, which a
    // runner tells of (below).
    var all: std.EnumSet(Kind) = .full;
    all.remove(.refuse);
    all.remove(.end_run);
    try expect(kinds.supersetOf(all));
}

test "a log holds the messages refused, and the data of each, as JSON" {
    const original = Busy.create();
    defer original.destroy();
    var log: Busy.Log = .init(gpa);
    defer log.deinit();
    const rt = original.runtime;
    rt.recorder = log.recorder();

    // Before the session starts: refused, and recorded.
    try expect(rt.send(.open, {}, null) == .rejected);
    const home = rt.start().shown.revision;
    _ = rt.send(.slow, {}, home);
    const slow = rt.takeStarted()[0].call.id;
    _ = rt.cancel(slow);
    const why: machines.Why = .{ .why = "slow", .again = &.{ .why = "still" } };
    _ = rt.resolve(slow, .{ .failure = .of(Busy.M.Failure{ .@"E.Slow" = why }, "timed out") });
    const ask = rt.send(.ask, {}, rt.refresh().shown.revision).shown.revision;
    _ = rt.refuse(.{ .message = .{ .edit = .F }, .reason = .unreadable, .detail = "F.title is NULL" });
    _ = rt.edit(.{ .F = .{ .title = "x" } }, ask);
    // Stale: refused, and recorded.
    try expect(rt.send(.submit, {}, home) == .rejected);
    _ = rt.send(.submit, {}, ask);
    _ = rt.resolve(rt.takeStarted()[0].call.id, .{ .result = .Run });
    _ = rt.notify(.{ .watcher = .{} });
    _ = rt.startTask(.Tick);
    _ = rt.resolve(rt.takeStarted()[0].call.id, .{ .failure = .of(.Sometimes, "") });
    _ = rt.send(.pick, .{ .path = "a.txt", .figure = .{ .around = &.{ .mark = .b } } }, rt.refresh().shown.revision);
    rt.recorder = null;

    const text = textOf(log);
    defer gpa.free(text);
    const lines = [_][]const u8{
        "{\"inputs\":[",
        "{\"send\":{\"action\":\"open\",\"payload\":{\"none\":{}},\"revision\":null}},",
        "{\"start\":{}},",
        "{\"cancel\":1},",
        "{\"resolve\":{\"id\":1,\"outcome\":{\"failure\":{\"name\":\"E.Slow\",\"cause\":\"timed out\"," ++
            "\"data\":{\"E.Slow\":{\"why\":\"slow\",\"again\":{\"why\":\"still\",\"again\":null}}}}}}},",
        "{\"refuse\":{\"message\":{\"edit\":\"F\"},\"reason\":\"unreadable\",\"detail\":\"F.title is NULL\"}},",
        "{\"edit\":{\"fields\":{\"F\":{\"title\":\"x\",\"amend\":null}},\"revision\":2}},",
        "{\"send\":{\"action\":\"submit\",\"payload\":{\"none\":{}},\"revision\":1}},",
        "{\"resolve\":{\"id\":2,\"outcome\":{\"result\":{\"Run\":{}}}}},",
        "{\"send\":{\"action\":\"pick\",\"payload\":{\"Pick\":{\"path\":\"a.txt\",\"deep\":null,\"depth\":null," ++
            "\"tags\":null,\"figure\":{\"around\":{\"mark\":\"b\"}}}},\"revision\":3}}",
        "{\"notify\":{\"watcher\":{}}},",
        "{\"start_task\":\"Tick\"},",
        "]}",
    };
    for (lines) |line| {
        if (std.mem.indexOf(u8, text, line) == null) {
            std.debug.print("{s}\ndoes not hold\n{s}\n", .{ text, line });
            return error.TestExpectedLine;
        }
    }
    try expectEqual(@as(usize, 17), log.inputs.items.len);

    const copy = try replayed(text);
    defer copy.destroy();
    try expectSame(original, copy);
    try expect(copy.trail.items.len != 0);

    // Replayed one message at a time, each says how it ended: the three refused, refused again.
    var read = try Busy.Log.read(gpa, text);
    defer read.deinit();
    const each = Busy.create();
    defer each.destroy();
    var replay = read.replaying(each.runtime);
    var refused: std.ArrayList(usize) = .empty;
    defer refused.deinit(gpa);
    var count: usize = 0;
    while (replay.next()) |r| : (count += 1) {
        try expectEqual(count, r.index);
        try expect(uim.typed.eql(read.inputs.items[count], r.input));
        switch (r.event) {
            .rejected => |rejected| {
                const reason: uim.runtime.RejectedReason = switch (refused.items.len) {
                    0 => .not_running,
                    1 => .unreadable,
                    else => .stale,
                };
                try expectEqual(reason, rejected.reason);
                try refused.append(gpa, r.index);
            },
            .failed => return error.TestUnexpectedFailure,
            else => {},
        }
        // The runtime is read between two messages.
        try expectEqual(r.index != 0, each.runtime.depth() != 0);
    }
    try expectEqual(null, replay.next());
    try expectEqual(log.inputs.items.len, count);
    try std.testing.expectEqualSlices(usize, &.{ 0, 7, 9 }, refused.items);
    try expectSame(original, each);
}

test "a log holds what each run posted, under its id, and how it ended, and a replay runs no source" {
    const original = Busy.create();
    defer original.destroy();
    var log: Busy.Log = .init(gpa);
    defer log.deinit();
    const rt = original.runtime;
    rt.recorder = log.recorder();
    _ = rt.start();
    // The two lines, then the interval: `ok` holds.
    const on = rt.takeSources();
    try expectEqual(3, on.len);
    const one = on[0].on.id;
    const two = on[1].on.id;
    const beat = on[2].on.id;
    _ = rt.post(one, .{ .seen = .{ .line = 1 } });
    _ = rt.postTask(beat, .Pulse);
    _ = rt.resolve(rt.takeStarted()[0].call.id, .{ .result = .Bg });
    _ = rt.endRun(two, .{ .name = .Sometimes, .cause = "gone" });
    // Off: refused, and recorded.
    try expectEqual(.run_off, rt.post(two, .{ .seen = .{ .line = 2 } }).rejected.reason);
    rt.recorder = null;

    const text = textOf(log);
    defer gpa.free(text);
    for ([_][]const u8{
        "{\"post\":{\"run\":1,\"notification\":{\"seen\":{\"line\":1}}}},",
        "{\"post_task\":{\"run\":3,\"task\":\"Pulse\"}},",
        "{\"end_run\":{\"run\":2,\"error\":{\"name\":\"Sometimes\",\"cause\":\"gone\",\"data\":null}}},",
        "{\"post\":{\"run\":2,\"notification\":{\"seen\":{\"line\":2}}}}",
    }) |line| if (std.mem.indexOf(u8, text, line) == null) {
        std.debug.print("{s}\ndoes not hold\n{s}\n", .{ text, line });
        return error.TestExpectedLine;
    };
    // The replay turns the same runs on and off, under the same ids, and runs none.
    const copy = try replayed(text);
    defer copy.destroy();
    try expectSame(original, copy);
    try expectEqualStrings("seen;Op.Bg 1 done;Lines ended Sometimes;", copy.trail.items);
    const a = std.testing.allocator;
    const runs = copy.runtime.runsOn(a);
    defer a.free(runs);
    const runs_original = rt.runsOn(a);
    defer a.free(runs_original);
    try expect(uim.typed.eql(runs_original, runs));
    try expectEqual(2, runs.len);
}

test "the runtime and the log name what a failed and a rejected event hold" {
    const M = machines.busy.M;
    const Rt = uim.Runtime(M);
    // The name of what a `failed` event holds, on the runtime and on the log.
    try expect(Rt.Failed == uim.runtime.Failed);
    try expect(uim.MessageLog(M).Failed == uim.runtime.Failed);
    try expect(@FieldType(Rt.Event, "failed") == Rt.Failed);
    try expect(uim.MessageLog(M).Rejected == Rt.Rejected);
}

test "a log records what a host hands its runtime, and is read once the host is gone" {
    const original = Busy.create();
    defer original.destroy();
    var log: Busy.Log = .init(gpa);
    defer log.deinit();
    original.runtime.recorder = log.recorder();
    const Host = uim.Host(Busy.M);
    const host = try Host.create(gpa, std.testing.io, original.runtime, .{ .onEvent = struct {
        fn onEvent(_: ?*anyopaque, _: Busy.Rt.Event) void {}
    }.onEvent });
    host.start();
    host.send(.open, {}, null);
    // A shell effect without a shell: the host fails it as `Internal`.
    host.send(.run, {}, null);
    host.send(.close, {}, null);
    host.send(.flip, {}, null);
    host.notify(.{ .watcher = .{} });
    // Handles what is queued, then stops the core thread.
    host.destroy();
    original.runtime.recorder = null;
    try expect(log.inputs.items.len >= 6);
    try expect(log.inputs.items[0] == .start);

    const text = textOf(log);
    defer gpa.free(text);
    const copy = try replayed(text);
    defer copy.destroy();
    try expectSame(original, copy);
}

test "a log of a machine without operations, notifications or tasks" {
    const M = machines.signup.M;
    const Rt = uim.Runtime(M);
    const Core = struct {
        forms: uim.FormStore(M) = .init(gpa),
        pub fn state(_: *const @This(), _: Allocator, _: []const Rt.Running) M.State {
            return .{ .ok = true };
        }
        pub fn edit(c: *@This(), comptime form: M.Form, fields: M.FieldsOf(form)) void {
            c.forms.edit(form, fields);
        }
        pub fn onOpen(c: *@This(), comptime view: M.View, params: M.ViewParamsOf(view)) void {
            c.forms.openFor(view, params);
        }
        pub fn onClose(c: *@This(), comptime view: M.View, _: M.ViewParamsOf(view)) void {
            if (comptime M.formOf(view)) |form| c.forms.close(form);
        }
        pub fn validate(c: *const @This(), _: Allocator, comptime form: M.Form) Rt.Checked(form) {
            return .{ .fields = c.forms.get(form).? };
        }
    };

    var core: Core = .{};
    defer core.forms.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    var log: uim.MessageLog(M) = .init(gpa);
    defer log.deinit();
    rt.recorder = log.recorder();
    const home = rt.start().shown.revision;
    const sign = rt.send(.sign, {}, home).shown.revision;
    _ = rt.edit(.{ .Member = .{ .name = "Ada", .city = "London" } }, sign);
    const last = rt.edit(.{ .Member = .{ .mail = "ada@example.com" } }, sign).shown;
    rt.recorder = null;

    const text = textOf(log);
    defer gpa.free(text);
    var read = try uim.MessageLog(M).read(gpa, text);
    defer read.deinit();

    var fresh: Core = .{};
    defer fresh.forms.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    const replayed_last = read.replay(again).?.shown;
    try expect(uim.typed.eql(last.*, replayed_last.*));
    try expectEqualStrings("Ada", replayed_last.form.?.checked.Member.fields.name.?);
    try expectEqualStrings("ada@example.com", replayed_last.form.?.checked.Member.fields.mail.?);
}

test "text that is no log of the machine is not read" {
    try std.testing.expectError(error.SyntaxError, Busy.Log.read(gpa, "not json"));
    try std.testing.expectError(error.UnknownField, Busy.Log.read(gpa, "{\"inputs\":[{\"stop\":{}}]}"));
    try std.testing.expectError(error.MissingField, Busy.Log.read(gpa, "{\"inputs\":[{\"progress\":{\"id\":1}}]}"));
    try std.testing.expectError(error.InvalidEnumTag, Busy.Log.read(gpa, "{\"inputs\":[{\"start_task\":\"Nope\"}]}"));
    var empty = try Busy.Log.read(gpa, "{\"inputs\":[]}");
    defer empty.deinit();
    const core = Busy.create();
    defer core.destroy();
    try expect(empty.replay(core.runtime) == null);
}
