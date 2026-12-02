//! Recording the messages of a session and replaying them: a fresh core that
//! is handed the log of a session reaches the state of the recorded one and
//! shows the same view, whatever drove the session, and a replay that takes
//! another course says at which message, and in what.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("sim_machines.zig");
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const must = uim.must;
const One = @import("one_window.zig").OneWindow;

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
    /// The simulator's session ends without destroying it: the test reads it afterwards, and
    /// frees it (`free`).
    kept: bool = false,

    fn create() *Busy {
        const c = must(gpa.create(Busy));
        c.* = .{ .runtime = undefined, .world = .of(c) };
        c.runtime = Rt.create(gpa, .of(c));
        return c;
    }

    pub fn destroy(c: *Busy) void {
        if (!c.kept) c.free();
    }

    fn free(c: *Busy) void {
        c.trail.deinit(gpa);
        c.forms.deinit();
        c.runtime.destroy();
        gpa.destroy(c);
    }

    /// Makes the one core of a session, kept past its end in `core`, its runtime recording into
    /// `log`, which the session passes what its runtime tells it on to.
    const Keep = struct {
        core: *?*Busy,
        log: *Recorded(M),

        pub fn make(k: *const Keep, _: Allocator) !*Busy {
            const c = create();
            c.kept = true;
            c.runtime.recorder = k.log.log.recorder();
            k.core.* = c;
            return c;
        }
    };

    fn note(c: *Busy, comptime format: []const u8, args: anytype) void {
        must(c.trail.print(gpa, format ++ ";", args));
    }

    // ---- the app core ----

    pub fn state(c: *const Busy, _: Allocator, _: []const Rt.Running) M.State {
        return .{ .ok = c.ok };
    }

    /// The lines of the machine, and an interval of a second.
    pub fn sources(
        c: *const Busy,
        _: Allocator,
        comptime source: M.Source,
        _: ?M.WindowRef,
    ) M.SourceRequestsOf(source) {
        return switch (source) {
            .Lines => machines.busy.lines(c.ok),
            .Beat => .{ .milliseconds = 1000 },
        };
    }

    pub fn onSourceEnded(
        c: *Busy,
        comptime source: M.Source,
        _: ?M.WindowRef,
        _: M.SourceRequestOf(source),
        err: ?Rt.OpError,
    ) void {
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

    pub fn edit(c: *Busy, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        c.note("edit {s}", .{fields.title orelse "-"});
        c.forms.edit(form, fields);
    }

    pub fn onExternal(c: *Busy, comptime kind: M.NotificationKind, _: ?M.WindowRef, _: M.NotificationOf(kind)) void {
        c.note("{t}", .{kind});
    }

    pub fn onOpen(
        c: *Busy,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Busy, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view) != null) c.forms.close(.F);
    }

    pub fn validate(c: *const Busy, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const title = fields.title orelse "";
        return .{ .fields = fields, .errors = .{ .title = if (title.len == 0) "Required" else null } };
    }

    // ---- the world ----

    pub fn fail(_: *Busy, _: Allocator, comptime _: M.DataError, _: *const Rt.Request) !?M.DataOf(.@"E.Slow") {
        return .{ .why = "slow", .again = &.{ .why = "still" } };
    }

    pub fn disturb(_: *Busy, _: Allocator, _: std.Random) !S.Disturbed {
        return .{ .notified = .{ .watcher = .{} } };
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

/// A log written into memory, as a driver that wants it there records one:
/// its first line is written as it is made, and a line for each message.
fn Recorded(comptime M: type) type {
    return struct {
        const Self = @This();
        out: std.Io.Writer.Allocating,
        log: uim.MessageLog(M),

        /// A log for `rt`, set as its recorder.
        fn create(rt: *uim.Runtime(M)) *Self {
            const r = unset();
            rt.recorder = r.log.recorder();
            return r;
        }

        /// A log no runtime records into yet.
        fn unset() *Self {
            const r = must(gpa.create(Self));
            r.out = .init(gpa);
            r.log = .init(&r.out.writer, {}, null);
            return r;
        }

        fn destroy(r: *Self) void {
            r.out.deinit();
            gpa.destroy(r);
        }

        /// The text so far, valid until the next message.
        fn text(r: *Self) []const u8 {
            return r.out.written();
        }
    };
}

/// The text of a log, read back and replayed on a fresh core that records
/// again: every check holds, and it writes the same log, so it receives the
/// same messages and they lead to the same. Returns the fresh core.
fn replayed(text: []const u8) !*Busy {
    var read = try Busy.Log.Reader.init(gpa, text);
    defer read.deinit();
    const copy = Busy.create();
    errdefer copy.destroy();
    const again = Recorded(Busy.M).create(copy.runtime);
    defer again.destroy();
    var replay = try read.replaying(copy.runtime);
    while (try replay.next()) |r| if (r.differs) |part| {
        std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
        return error.TestUnexpectedDifference;
    };
    copy.runtime.recorder = null;
    try expectEqualStrings(text, again.text());
    return copy;
}

/// Do the two cores agree on what their hooks were handed, their state, the
/// edits they counted and the view they show?
fn expectSame(a: *Busy, b: *Busy) !void {
    try expectEqualStrings(a.trail.items, b.trail.items);
    try expectEqual(a.ok, b.ok);
    try expect(uim.typed.eql(a.runtime.state().*, b.runtime.state().*));
    const shown_a = a.runtime.refresh();
    const shown_b = b.runtime.refresh();
    try expectEqual(std.meta.activeTag(shown_a), std.meta.activeTag(shown_b));
    switch (shown_a) {
        .shown => |s| try expect(uim.typed.eql(s.*, shown_b.shown.*)),
        else => {},
    }
}

/// Does `text` hold `line`?
fn expectHolds(text: []const u8, line: []const u8) !void {
    if (std.mem.indexOf(u8, text, line) == null) {
        std.debug.print("{s}\ndoes not hold\n{s}\n", .{ text, line });
        return error.TestExpectedLine;
    }
}

/// The line of a message as a log writes it, up to its check.
fn message(comptime input: []const u8) []const u8 {
    return "{\"message\":" ++ input ++ ",\"check\":{\"event\":\"";
}

/// A session of `busy` driven by hand, with a message of each kind a driver
/// sends by hand, refused ones among them, and the log it wrote.
const Session = struct {
    original: *Busy,
    recorded: *Recorded(Busy.M),

    fn run() Session {
        const original = Busy.create();
        const recorded = Recorded(Busy.M).create(original.runtime);
        const rt = One(Busy.M).of(original.runtime);
        // Before the session starts: refused, and recorded.
        _ = rt.send(.open, {}, null);
        const home = rt.start().shown.revision;
        _ = rt.send(.slow, {}, home);
        const slow = rt.takeStarted()[0].call.id;
        _ = rt.cancel(slow);
        const why: machines.Why = .{ .why = "slow", .again = &.{ .why = "still" } };
        _ = rt.resolve(slow, 1, .{ .failure = .of(Busy.M.Failure{ .@"E.Slow" = why }, "timed out") });
        const ask = rt.send(.ask, {}, rt.refresh().shown.revision).shown.revision;
        _ = rt.refuse(.{ .message = .{ .edit = .F }, .reason = .unreadable, .detail = "F.title is NULL" });
        _ = rt.edit(.{ .F = .{ .title = "x" } }, ask);
        // Stale: refused, and recorded.
        _ = rt.send(.submit, {}, home);
        _ = rt.send(.submit, {}, ask);
        _ = rt.resolve(rt.takeStarted()[0].call.id, 1, .{ .result = .Run });
        _ = rt.notify(.{ .watcher = .{} });
        _ = rt.startTask(.Tick);
        _ = rt.resolve(rt.takeStarted()[0].call.id, 1, .{ .failure = .of(.Sometimes, "") });
        const last = rt.refresh().shown.revision;
        _ = rt.send(.pick, .{ .path = "a.txt", .figure = .{ .around = &.{ .mark = .b } } }, last);
        rt.inner.recorder = null;
        return .{ .original = original, .recorded = recorded };
    }

    fn deinit(s: Session) void {
        s.recorded.destroy();
        s.original.destroy();
    }
};

test "a replayed session of every kind of message reaches the state and the view of the recorded one" {
    const Kind = std.meta.Tag(Busy.Log.Input);
    var kinds: std.EnumSet(Kind) = .empty;
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    // A report of progress comes from the shell for an effect it runs, of an operation few
    // sessions send: the 26th seed is the first to send one.
    for (0..26) |seed| {
        const recorded = Recorded(Busy.M).unset();
        defer recorded.destroy();
        var kept: ?*Busy = null;
        const keep: Busy.Keep = .{ .core = &kept, .log = recorded };
        // The maker keeps the one core it makes, whose log the test replays itself: the session
        // is not replayed through its log, which makes a core of the maker again.
        const course = try Busy.S.courseScheduledWith(gpa, &keep, seed, 300, .{ .replay_log = false });
        try expect(course.violation() == null);
        const original = kept.?;
        defer original.free();
        // What the session set in its runtime ended with it.
        original.runtime.recorder = null;
        original.runtime.probe = null;
        var read = try Busy.Log.Reader.init(gpa, recorded.text());
        defer read.deinit();
        while (try read.next()) |line| kinds.insert(std.meta.activeTag(line.input));

        const copy = try replayed(recorded.text());
        defer copy.destroy();
        try expectSame(original, copy);
    }
    // The simulator sends every kind of message but a refusal, which a driver
    // sends for a message it could not read, the end of a run, which a runner
    // tells of (below), and a refresh: a session reads what the events show.
    var all: std.EnumSet(Kind) = .full;
    all.remove(.refuse);
    all.remove(.end_run);
    all.remove(.refresh);
    try expect(kinds.supersetOf(all));
}

test "the first line of a log names the machine and holds the settings, and each message has a check" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    var lines = std.mem.splitScalar(u8, text, '\n');
    const first = std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"settings\":{{}}}}", .{Busy.M.digest});
    try expectEqualStrings(first, lines.next().?);
    var count: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0) break;
        count += 1;
        try expect(std.mem.startsWith(u8, line, "{\"message\":"));
        // The check: a hash of each of its three parts, 16 hex digits each.
        const at = std.mem.indexOf(u8, line, ",\"check\":{\"event\":\"").?;
        const check = line[at + ",\"check\":".len ..];
        try expectEqual(
            "{\"event\":\"\",\"effects\":\"\",\"sources\":\"\"}}".len + 3 * 16,
            check.len,
        );
    }
    // Every line ends with its newline: the log ends with one.
    try expectEqual(0, lines.rest().len);
    try expectEqual(17, count);
}

test "a log holds the messages refused, and the data of each, as JSON" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    for ([_][]const u8{
        message("{\"send\":{\"window\":1,\"action\":\"open\",\"payload\":{\"none\":{}},\"revision\":null}}"),
        message("{\"start\":{}}"),
        message("{\"cancel\":1}"),
        message("{\"resolve\":{\"id\":1,\"step\":1,\"outcome\":{\"failure\":{\"name\":\"E.Slow\"," ++
            "\"cause\":\"timed out\",\"data\":{\"E.Slow\":{\"why\":\"slow\"," ++
            "\"again\":{\"why\":\"still\",\"again\":null}}}}}}}"),
        message("{\"refuse\":{\"window\":1,\"message\":{\"edit\":\"F\"},\"reason\":\"unreadable\"," ++
            "\"detail\":\"F.title is NULL\"}}"),
        message("{\"edit\":{\"window\":1,\"fields\":{\"F\":{\"title\":\"x\",\"draft\":null}},\"revision\":2}}"),
        message("{\"send\":{\"window\":1,\"action\":\"submit\",\"payload\":{\"none\":{}},\"revision\":1}}"),
        message("{\"resolve\":{\"id\":2,\"step\":1,\"outcome\":{\"result\":{\"Run\":{}}}}}"),
        message("{\"send\":{\"window\":1,\"action\":\"pick\"," ++
            "\"payload\":{\"Pick\":{\"path\":\"a.txt\",\"deep\":null," ++
            "\"depth\":null,\"tags\":null,\"figure\":{\"around\":{\"mark\":\"b\"}}}},\"revision\":3}}"),
        message("{\"notify\":{\"watcher\":{}}}"),
        message("{\"start_task\":{\"window\":1,\"task\":\"Tick\"}}"),
    }) |line| try expectHolds(text, line);

    const copy = try replayed(text);
    defer copy.destroy();
    try expectSame(session.original, copy);
    try expect(copy.trail.items.len != 0);

    // Replayed one message at a time, each says how it ended: the three refused, refused again.
    var read = try Busy.Log.Reader.init(gpa, text);
    defer read.deinit();
    var lines = try Busy.Log.Reader.init(gpa, text);
    defer lines.deinit();
    const each = Busy.create();
    defer each.destroy();
    var replay = try read.replaying(each.runtime);
    var refused: std.ArrayList(usize) = .empty;
    defer refused.deinit(gpa);
    var count: usize = 0;
    while (try replay.next()) |r| : (count += 1) {
        try expectEqual(count, r.index);
        const line = (try lines.next()).?;
        try expect(uim.typed.eql(line.input, r.input));
        try expectEqualStrings(line.text, r.text);
        try expectEqual(null, r.differs);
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
        try expectEqual(r.index != 0, each.runtime.depth(uim.runtime.main_window) != 0);
    }
    try expectEqual(null, try replay.next());
    try expectEqual(17, count);
    try std.testing.expectEqualSlices(usize, &.{ 0, 7, 9 }, refused.items);
    try expectSame(session.original, each);
}

test "a log cut off in a line reads up to the last whole one" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    // As a log a crash cut off in the middle of its last line.
    const cut = text[0 .. text.len - 20];
    var read = try Busy.Log.Reader.init(gpa, cut);
    defer read.deinit();
    const last_line = std.mem.lastIndexOfScalar(u8, cut, '\n').? + 1;
    try expectEqualStrings(cut[last_line..], read.cutOff());
    const copy = Busy.create();
    defer copy.destroy();
    const last = (try read.replay(copy.runtime)).?;
    try expectEqual(15, last.index);
    try expectEqual(null, last.differs);
    // A log that ends with its newline has nothing cut off.
    var whole = try Busy.Log.Reader.init(gpa, text);
    defer whole.deinit();
    try expectEqualStrings("", whole.cutOff());
    // Without a whole first line there is no log.
    try std.testing.expectError(error.NoFirstLine, Busy.Log.Reader.init(gpa, text[0..10]));
    try std.testing.expectError(error.NoFirstLine, Busy.Log.Reader.init(gpa, ""));
}

test "a log of another machine is refused before any message, and its settings are not read" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    const first_end = std.mem.indexOfScalar(u8, text, '\n').?;
    // Recorded on another machine, whose settings this one has none of.
    const other = try std.mem.concat(gpa, u8, &.{
        "{\"machine\":\"0123456789abcdef\",\"settings\":{\"dir\":\"/tmp\"}}",
        text[first_end..],
    });
    defer gpa.free(other);
    var read = try Busy.Log.Reader.init(gpa, other);
    defer read.deinit();
    try expectEqual(0x0123456789abcdef, read.machine);
    try expect(!read.ofThisMachine());
    try expectEqual(null, read.settings);
    const copy = Busy.create();
    defer copy.destroy();
    try std.testing.expectError(error.OtherMachine, read.replaying(copy.runtime));
    try std.testing.expectError(error.OtherMachine, read.replay(copy.runtime));
    try expectEqual(null, try read.next());
    // No message reached the runtime.
    try expectEqual(.rejected, std.meta.activeTag(copy.runtime.refresh()));
    try expectEqual(0, copy.trail.items.len);
}

test "the first line names the build where the project names one, and a log of another build replays" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    // A log whose project's build names one, which this test's does not.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    _ = Busy.Log.init(&out.writer, {}, "69a82c9d");
    const first = std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"build\":\"69a82c9d\",\"settings\":{{}}}}\n", .{
        Busy.M.digest,
    });
    try expectEqualStrings(first, out.written());
    const first_end = std.mem.indexOfScalar(u8, text, '\n').? + 1;
    const built = try std.mem.concat(gpa, u8, &.{ out.written(), text[first_end..] });
    defer gpa.free(built);
    var read = try Busy.Log.Reader.init(gpa, built);
    defer read.deinit();
    try expectEqualStrings("69a82c9d", read.build.?);
    // It replays as the log of the same build does, every check holding.
    const copy = Busy.create();
    defer copy.destroy();
    var replay = try read.replaying(copy.runtime);
    while (try replay.next()) |r| try expectEqual(null, r.differs);
    try expectSame(session.original, copy);
    // A log that names none reads as none.
    var none = try Busy.Log.Reader.init(gpa, text);
    defer none.deinit();
    try expectEqual(null, none.build);
    // A build that is no text is no log.
    const odd = try std.mem.concat(gpa, u8, &.{
        std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"build\":7,\"settings\":{{}}}}", .{Busy.M.digest}),
        text[first_end - 1 ..],
    });
    defer gpa.free(odd);
    try std.testing.expectError(error.UnexpectedToken, Busy.Log.Reader.init(gpa, odd));
}

test "the check of a refused message holds its reason, not its words" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    // The refusal of an edit no driver could read, worded otherwise: its check still holds.
    const said = "\"detail\":\"F.title is NULL\"";
    try expect(std.mem.indexOf(u8, text, said) != null);
    const worded = try std.mem.replaceOwned(u8, gpa, text, said, "\"detail\":\"no title was given\"");
    defer gpa.free(worded);
    const copy = try replayed(worded);
    defer copy.destroy();
    try expectSame(session.original, copy);
}

test "a replay stops at the first message whose check differs, and says which part differs" {
    const session = Session.run();
    defer session.deinit();
    const text = session.recorded.text();
    // Each part of the check of the message at 4 changed in turn.
    inline for (comptime std.enums.values(uim.message_log.Part)) |part| {
        const changed = try gpa.dupe(u8, text);
        defer gpa.free(changed);
        // The first line, then the messages at 0 to 3.
        var at: usize = 0;
        for (0..5) |_| at = std.mem.indexOfScalarPos(u8, changed, at, '\n').? + 1;
        const name = "\"" ++ @tagName(part) ++ "\":\"";
        const hash = std.mem.indexOfPos(u8, changed, at, name).? + name.len;
        changed[hash] = if (changed[hash] == '0') '1' else '0';

        var read = try Busy.Log.Reader.init(gpa, changed);
        defer read.deinit();
        const copy = Busy.create();
        defer copy.destroy();
        var replay = try read.replaying(copy.runtime);
        var count: usize = 0;
        while (try replay.next()) |r| : (count += 1) {
            try expectEqual(if (r.index == 4) part else null, r.differs);
        }
        // It stops after the message that differs.
        try expectEqual(5, count);
        try expectEqual(4, replay.differed.?.index);
        try expectEqual(part, replay.differed.?.part);
        try expectEqual(null, try replay.next());
    }

    // A core made otherwise than the recorded one takes another course from the start: it
    // turns on the runs of other lines.
    var read = try Busy.Log.Reader.init(gpa, text);
    defer read.deinit();
    const otherwise = Busy.create();
    defer otherwise.destroy();
    otherwise.ok = false;
    const last = (try read.replay(otherwise.runtime)).?;
    try expectEqual(1, last.index);
    try expect(last.differs != null);
}

test "a log holds what each run posted, under its id, and how it ended, and a replay runs no source" {
    const original = Busy.create();
    defer original.destroy();
    const recorded = Recorded(Busy.M).create(original.runtime);
    defer recorded.destroy();
    const rt = One(Busy.M).of(original.runtime);
    _ = rt.start();
    // The two lines, then the interval: `ok` holds.
    const on = rt.takeSources();
    try expectEqual(3, on.len);
    const one = on[0].on.id;
    const two = on[1].on.id;
    const beat = on[2].on.id;
    _ = rt.post(one, .{ .seen = .{ .line = 1 } });
    _ = rt.postTask(beat, .Pulse);
    _ = rt.resolve(rt.takeStarted()[0].call.id, 1, .{ .result = .Bg });
    _ = rt.endRun(two, .{ .name = .Sometimes, .cause = "gone" });
    // Off: refused, and recorded.
    try expectEqual(.run_off, rt.post(two, .{ .seen = .{ .line = 2 } }).rejected.reason);
    rt.inner.recorder = null;

    const text = recorded.text();
    for ([_][]const u8{
        message("{\"post\":{\"run\":1,\"notification\":{\"seen\":{\"line\":1}}}}"),
        message("{\"post_task\":{\"run\":3,\"task\":\"Pulse\"}}"),
        message("{\"end_run\":{\"run\":2,\"error\":{\"name\":\"Sometimes\",\"cause\":\"gone\",\"data\":null}}}"),
        message("{\"post\":{\"run\":2,\"notification\":{\"seen\":{\"line\":2}}}}"),
    }) |line| try expectHolds(text, line);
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

test "a log records what a host hands its runtime, a line as each message is done on its core thread" {
    const original = Busy.create();
    defer original.destroy();
    const recorded = Recorded(Busy.M).create(original.runtime);
    defer recorded.destroy();
    const Host = uim.Host(Busy.M);
    const host = try Host.create(gpa, std.testing.io, original.runtime, .{ .onEvent = struct {
        fn onEvent(_: ?*anyopaque, _: Host.Event, _: Host.Answers) void {}
    }.onEvent });
    _ = host.start();
    const main = uim.runtime.main_window;
    _ = host.send(main, .open, {}, null);
    // A shell effect without a shell: the host fails it as `Internal`.
    _ = host.send(main, .run, {}, null);
    _ = host.send(main, .close, {}, null);
    _ = host.send(main, .flip, {}, null);
    _ = host.notify(.{ .watcher = .{} });
    // Handles what is queued, then stops the core thread.
    host.destroy();
    original.runtime.recorder = null;
    const text = recorded.text();
    try expect(std.mem.count(u8, text, "\n") >= 1 + 6);
    try expectHolds(text, "}\n" ++ comptime message("{\"start\":{}}"));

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
        pub fn edit(c: *@This(), comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
            c.forms.edit(form, fields);
        }
        pub fn onOpen(
            c: *@This(),
            comptime view: M.View,
            _: M.WindowRef,
            params: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
        ) void {
            c.forms.openFor(view, params);
        }
        pub fn onClose(c: *@This(), comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
            if (comptime M.formOf(view)) |form| c.forms.close(form);
        }
        pub fn validate(c: *const @This(), _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
            return .{ .fields = c.forms.get(form).? };
        }
    };

    var core: Core = .{};
    defer core.forms.deinit();
    const rt = One(M).create(gpa, .of(&core));
    defer rt.destroy();
    const recorded = Recorded(M).create(rt.inner);
    defer recorded.destroy();
    const home = rt.start().shown.revision;
    const sign = rt.send(.sign, {}, home).shown.revision;
    _ = rt.edit(.{ .Member = .{ .name = "Ada", .city = "London" } }, sign);
    const last = rt.edit(.{ .Member = .{ .mail = "ada@example.com" } }, sign).shown;
    rt.inner.recorder = null;

    var read = try uim.MessageLog(M).Reader.init(gpa, recorded.text());
    defer read.deinit();
    var fresh: Core = .{};
    defer fresh.forms.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    const replayed_last = (try read.replay(again)).?;
    try expectEqual(null, replayed_last.differs);
    const shown_again = again.oneEvent(replayed_last.event).shown;
    try expect(uim.typed.eql(last.*, shown_again.*));
    try expectEqualStrings("Ada", shown_again.form.?.checked.Member.fields.name.?);
    try expectEqualStrings("ada@example.com", shown_again.form.?.checked.Member.fields.mail.?);
}

test "a log holds the step of each result and progress report, a replay is handed it, and one without is refused" {
    const original = Busy.create();
    defer original.destroy();
    const recorded = Recorded(Busy.M).create(original.runtime);
    defer recorded.destroy();
    const rt = One(Busy.M).of(original.runtime);
    const home = rt.start().shown.revision;
    _ = rt.send(.slow, {}, home);
    const slow = rt.takeStarted()[0];
    try expectEqual(1, slow.step);
    const id = slow.call.id;
    // A step the call has not reached is refused, and a replay is refused it again.
    try expectEqual(.unknown_request, rt.resolve(id, 2, .{ .result = .Slow }).rejected.reason);
    _ = rt.resolve(id, 1, .{ .result = .Slow });
    rt.inner.recorder = null;
    const text = recorded.text();
    try expectHolds(text, message("{\"resolve\":{\"id\":1,\"step\":2,\"outcome\":{\"result\":{\"Slow\":{}}}}}"));
    try expectHolds(text, message("{\"resolve\":{\"id\":1,\"step\":1,\"outcome\":{\"result\":{\"Slow\":{}}}}}"));
    const copy = try replayed(text);
    defer copy.destroy();
    try expectSame(original, copy);

    // Without its step, the line of a result is not one of a log.
    const stepless = try std.mem.replaceOwned(u8, gpa, text, "\"step\":1,", "");
    defer gpa.free(stepless);
    var read = try Busy.Log.Reader.init(gpa, stepless);
    defer read.deinit();
    const fresh = Busy.create();
    defer fresh.destroy();
    try std.testing.expectError(error.MissingField, read.replay(fresh.runtime));
}

test "the check of a message hashes every open view: one that differs only under the top one differs" {
    const M = machines.plain.M;
    const Rt = uim.Runtime(M);
    const Log = uim.MessageLog(M);
    const dialog: Rt.OpenView = .{
        .view = .Dlg,
        .kind = .dialog,
        .params = .{ .Dlg = {} },
        .view_model = .{ .Dlg = {} },
    };
    var shown: [2]Rt.Shown = undefined;
    var windows: [2]Rt.OpenWindow = undefined;
    var stacks: [2][2]Rt.OpenView = undefined;
    var checks: [2]Log.Check = undefined;
    for (&shown, &windows, &stacks, &checks, [_]bool{ true, false }) |*s, *w, *stack, *check, ok| {
        stack.* = .{
            .{ .view = .Home, .kind = .main, .params = .{ .Home = {} }, .view_model = .{ .Home = .{ .ok = ok } } },
            dialog,
        };
        w.* = .{
            .id = 1,
            .kind = .main,
            .params = .{ .main = {} },
            .stack = stack,
            .@"error" = null,
            .actions = &.{ .run, .close },
            .revision = 2,
            .closing = false,
            .front = 1,
        };
        s.* = .{
            .windows = w[0..1],
            .app_actions = &.{},
            .@"error" = null,
            .running = &.{},
            .quit = .none,
            .withdrawn = 0,
        };
        check.* = .of(.{ .event = .{ .shown = s }, .started = &.{}, .switched = &.{} });
    }
    try expectEqual(uim.message_log.Part.event, Log.Check.differs(checks[0], checks[1]).?);
    try expectEqual(checks[0].effects, checks[1].effects);
}

test "text that is no log of the machine is not read" {
    const first = std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"settings\":{{}}}}\n", .{Busy.M.digest});
    const check = ",\"check\":{\"event\":\"0000000000000000\",\"effects\":\"0000000000000000\"," ++
        "\"sources\":\"0000000000000000\"}}\n";
    try std.testing.expectError(error.SyntaxError, Busy.Log.Reader.init(gpa, "not json\n"));
    try std.testing.expectError(error.UnknownField, Busy.Log.Reader.init(gpa, "{\"inputs\":[]}\n"));
    try std.testing.expectError(error.MissingField, Busy.Log.Reader.init(gpa, "{\"settings\":{}}\n"));
    try std.testing.expectError(error.InvalidNumber, Busy.Log.Reader.init(gpa, "{\"machine\":\"12\"}\n"));
    inline for ([_]struct { []const u8, anyerror }{
        .{ "{\"message\":{\"stop\":{}}" ++ check, error.UnknownField },
        .{ "{\"message\":{\"progress\":{\"id\":1}}" ++ check, error.MissingField },
        .{ "{\"message\":{\"start_task\":{\"window\":1,\"task\":\"Nope\"}}" ++ check, error.InvalidEnumTag },
        .{ "{\"message\":{\"start\":{}}}\n", error.MissingField },
        .{ "{\"message\":{\"start\":{}},\"check\":{\"event\":\"0\"}}\n", error.InvalidNumber },
    }) |case| {
        var read = try Busy.Log.Reader.init(gpa, first ++ case[0]);
        defer read.deinit();
        try std.testing.expectError(case[1], read.next());
    }
    var empty = try Busy.Log.Reader.init(gpa, first);
    defer empty.deinit();
    const core = Busy.create();
    defer core.destroy();
    try expectEqual(null, try empty.replay(core.runtime));
}

/// An app core of the machine of two kinds of windows, whose document's view has a form: the
/// start restores the documents a and b, each in a window of its own, and a note is always valid.
const Windowed = struct {
    const windows = @import("windows_machine.zig");
    const M = windows.M;
    const Rt = uim.Runtime(M);
    const Log = uim.MessageLog(M);

    pub fn state(_: *const Windowed, _: Allocator, _: []const Rt.Running) windows.State {
        return .{ .leavable = true };
    }

    pub fn windowState(
        _: *const Windowed,
        _: Allocator,
        comptime kind: M.WindowKind,
        _: M.WindowRef,
        _: []const Rt.Running,
    ) M.WindowStateOf(kind) {
        return switch (kind) {
            .Doc => .{ .dirty = false },
            .Library => {},
        };
    }

    pub fn opens(_: *const Windowed, a: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind) {
        if (kind != .Doc) return &.{};
        return must(a.dupe(windows.DocRef, &.{ .{ .doc = .a }, .{ .doc = .b } }));
    }

    pub fn subject(_: *const Windowed, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .shelf = 0 };
    }

    pub fn reopens(_: *const Windowed, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        return windows.copyOf(call.params.doc);
    }

    pub fn appErrorModel(_: *const Windowed, _: Allocator, err: M.AppError) windows.AppErrorModel {
        return windows.appErrorModel(err);
    }

    /// A call asks for one effect, a write or a read, and is done when it ends.
    pub fn step(
        _: *Windowed,
        _: Allocator,
        comptime op: M.Operation,
        _: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        if (last != null) return .done;
        if (comptime @hasField(M.Next(op), "Write")) return .{ .Write = {} };
        if (comptime @hasField(M.Next(op), "Read")) return .{ .Read = {} };
        unreachable;
    }

    pub fn validate(_: *const Windowed, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        return .{ .fields = .{} };
    }

    /// The edits of the note of the window `id` in `event`, a `shown` one.
    fn edits(event: Rt.Event, id: u64) u64 {
        return event.shown.window(id).?.top().?.form.?.edits;
    }

    /// The windows of a and b, each at its view, b in front: their ids, 1 and 2.
    fn open(rt: *Rt) void {
        _ = rt.start();
        _ = rt.resolve(rt.takeStarted()[0].call.id, 1, .{ .result = .Read });
        // The loads, taken before either is resolved: a message frees what `takeStarted` handed out.
        const loads = rt.takeStarted();
        const ids = [2]u64{ loads[0].call.id, loads[1].call.id };
        for (ids) |id| _ = rt.resolve(id, 1, .{ .result = .Read });
    }
};

test "an edit no driver could read counts in the window it was sent to, and a replay counts it there" {
    const Rt = Windowed.Rt;
    var core: Windowed = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const recorded = Recorded(Windowed.M).create(rt);
    defer recorded.destroy();
    Windowed.open(rt);
    const unreadable: Rt.Rejected = .{ .message = .{ .edit = .Note }, .reason = .unreadable };
    // To a, which is not in front; and to a window that is not open, which counts nowhere.
    _ = rt.refuse(1, unreadable);
    _ = rt.refuse(9, unreadable);
    const last = rt.edit(1, .{ .Note = .{ .text = "x" } }, null);
    rt.recorder = null;
    try expectEqual(.{ 2, 0 }, .{ Windowed.edits(last, 1), Windowed.edits(last, 2) });
    const text = recorded.text();
    try expectHolds(text, message("{\"refuse\":{\"window\":1,\"message\":{\"edit\":\"Note\"}," ++
        "\"reason\":\"unreadable\",\"detail\":\"\"}}"));

    // Read back, it replays to the same events.
    var read = try Windowed.Log.Reader.init(gpa, text);
    defer read.deinit();
    var fresh: Windowed = .{};
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    const replayed_last = (try read.replay(again)).?;
    try expectEqual(null, replayed_last.differs);
    try expect(uim.typed.eql(last.shown.*, replayed_last.event.shown.*));
}

test "a line of a refused message without its window reads, and counts in the window in front" {
    const Rt = Windowed.Rt;
    var core: Windowed = .{};
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const recorded = Recorded(Windowed.M).create(rt);
    defer recorded.destroy();
    Windowed.open(rt);
    _ = rt.refuse(1, .{ .message = .{ .edit = .Note }, .reason = .unreadable });
    _ = rt.edit(1, .{ .Note = .{ .text = "x" } }, null);
    rt.recorder = null;

    // The line as a log without the window holds it: it reads as null.
    const windowless = try std.mem.replaceOwned(u8, gpa, recorded.text(), "\"refuse\":{\"window\":1,", "\"refuse\":{");
    defer gpa.free(windowless);
    try expect(!std.mem.eql(u8, windowless, recorded.text()));
    var read = try Windowed.Log.Reader.init(gpa, windowless);
    defer read.deinit();
    var fresh: Windowed = .{};
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    var replay = try read.replaying(again);
    var last: ?Windowed.Log.Replayed = null;
    while (try replay.next()) |r| {
        if (r.input == .refuse) try expectEqual(null, r.input.refuse.window);
        last = r;
    }
    // It counted in b, in front, and the edit after it, in a, shows a count the session did not.
    try expectEqual(.event, last.?.differs);
    try expectEqual(.{ 1, 1 }, .{ Windowed.edits(last.?.event, 1), Windowed.edits(last.?.event, 2) });
}

/// Where a project's files are, which its settings write as one text, "dir/name", and read back.
const Place = struct {
    dir: []const u8,
    name: []const u8,

    pub fn jsonStringify(p: Place, jw: anytype) !void {
        try jw.print("\"{s}/{s}\"", .{ p.dir, p.name });
    }

    pub fn jsonParseFromValue(
        a: Allocator,
        source: std.json.Value,
        _: std.json.ParseOptions,
    ) std.json.ParseFromValueError!Place {
        const text = switch (source) {
            .string => |s| s,
            else => return error.UnexpectedToken,
        };
        const slash = std.mem.lastIndexOfScalar(u8, text, '/') orelse return error.UnexpectedToken;
        return .{ .dir = try a.dupe(u8, text[0..slash]), .name = try a.dupe(u8, text[slash + 1 ..]) };
    }
};

/// Settings that leave their token out of a log, which reads back as its default.
const Prefs = struct {
    place: Place,
    token: []const u8 = "",

    pub fn jsonStringify(p: Prefs, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("place");
        try jw.write(p.place);
        try jw.endObject();
    }
};

const Prefsed = uim.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .settings = Prefs,
    .views = &.{.{ .name = .Home, .kind = .main }},
});

test "settings written by their jsonStringify leave a field out, which reads back as its default" {
    const Log = uim.MessageLog(Prefsed);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    _ = Log.init(&out.writer, .{ .place = .{ .dir = "/tmp", .name = "notes" }, .token = "s3cret" }, null);
    const first = std.fmt.comptimePrint("{{\"machine\":\"{x:0>16}\",\"settings\":", .{Prefsed.digest});
    try expectEqualStrings(first ++ "{\"place\":\"/tmp/notes\"}}\n", out.written());
    // A type that declares jsonParseFromValue reads back by it, as std.json reads it.
    var read = try Log.Reader.init(gpa, out.written());
    defer read.deinit();
    const settings = read.settings.?;
    try expectEqualStrings("/tmp", settings.place.dir);
    try expectEqualStrings("notes", settings.place.name);
    try expectEqualStrings("", settings.token);
}
