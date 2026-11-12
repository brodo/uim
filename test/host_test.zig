//! The host and the C ABI on a small machine: messages from many threads,
//! events through the callback, executors on worker threads, shell effects,
//! cancelling, timers and queries.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const m = uim.machine;
const rt_mod = uim.runtime;
const Runtime = uim.Runtime;
const Host = uim.Host;
const Job = uim.host.Job;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;

const machine_json =
    \\{"format": "ui-machine/1", "start": "Home",
    \\ "state": {"type": "object", "properties": {"forms": {"type": "object"}}},
    \\ "views": {
    \\   "Home": {"kind": "main", "actions": {
    \\     "save": {"do": "Op.Save"},
    \\     "load": {"do": "Op.Load", "payload": {"properties": {"n": {"type": "integer"}}}},
    \\     "push": {"do": "Op.Push"},
    \\     "copy": {"do": "Op.Copy"},
    \\     "quit": {"do": "quit"}}},
    \\   "Saved": {"kind": "main", "actions": {"home": {"do": "Home"}}},
    \\   "Err": {"kind": "dialog", "actions": {"close": {"do": "back"}}}},
    \\ "operations": {
    \\   "Op.Save": {"then": "Saved"},
    \\   "Op.Load": {"mode": "concurrent", "then": "stay"},
    \\   "Op.Push": {"mode": "detached", "then": "stay", "cancellable": true},
    \\   "Op.Copy": {"then": "stay"},
    \\   "Op.Bg": {"mode": "concurrent", "then": "stay"}},
    \\ "errors": {"Cancelled": "stay", "*": "Err"},
    \\ "tasks": {"Tick": {"op": "Op.Bg"}}}
;

/// The app core. Only the core thread touches it; tests read it through view models.
const Core = struct {
    a: Allocator,
    /// "Op.A ok", "Op.A ok 3" with the result's `n`, or "Op.A Name" for an error.
    applied: std.ArrayList([]const u8) = .empty,
    progress: i64 = 0,
    external: i64 = 0,

    pub fn prepare(_: *Core, a: Allocator, call: *const rt_mod.OpCall) !rt_mod.Prepared {
        var obj: ObjectMap = .empty;
        if (call.payload == .object) if (call.payload.object.get("n")) |n| try obj.put(a, "n", n);
        return .{ .request = .{ .object = obj } };
    }

    pub fn subject(_: *Core, _: Allocator, _: *const rt_mod.OpCall) !Value {
        return .{ .string = "/repo" };
    }

    pub fn apply(c: *Core, call: *const rt_mod.OpCall, result: Value) !void {
        const n = if (result == .object) result.object.get("n") else null;
        try c.applied.append(c.a, if (n) |v|
            try c.a.print("{s} ok {d}", .{ call.op_name, v.integer })
        else
            try c.a.print("{s} ok", .{call.op_name}));
    }

    pub fn applyError(c: *Core, call: *const rt_mod.OpCall, err: rt_mod.OpError) !void {
        try c.applied.append(c.a, try c.a.print("{s} {s}", .{ call.op_name, err.name }));
    }

    pub fn onProgress(c: *Core, _: *const rt_mod.OpCall, data: Value) !void {
        c.progress += data.integer;
    }

    pub fn onExternal(c: *Core, _: []const u8, _: Value) !void {
        c.external += 1;
    }

    /// The last three outcomes, and how many there were.
    pub fn viewModel(c: *Core, a: Allocator, _: rt_mod.Frame) !Value {
        var last: std.json.Array = .init(a);
        const items = c.applied.items;
        for (items[items.len -| 3..]) |s| try last.append(.{ .string = s });
        var obj: ObjectMap = .empty;
        try obj.put(a, "last", .{ .array = last });
        try obj.put(a, "settled", .{ .integer = @intCast(items.len) });
        try obj.put(a, "progress", .{ .integer = c.progress });
        try obj.put(a, "external", .{ .integer = c.external });
        return .{ .object = obj };
    }

    pub fn slice(_: *Core, a: Allocator, _: rt_mod.Frame, list: []const u8, offset: usize, limit: usize) !Value {
        if (!std.mem.eql(u8, list, "rows")) return error.NoSuchList;
        var rows: std.json.Array = .init(a);
        for (offset..offset + limit) |i| try rows.append(.{ .integer = @intCast(i) });
        return .{ .array = rows };
    }
};

/// The executor: answers `{"n": …}` from the payload. While `held`, a request
/// stays in flight until it is cancelled.
const Gate = struct {
    io: Io,
    held: std.atomic.Value(bool) = .init(false),
    runs: std.atomic.Value(usize) = .init(0),
    stopped: std.atomic.Value(usize) = .init(0),
    told: std.atomic.Value(usize) = .init(0),

    pub fn run(g: *Gate, job: *Job) !rt_mod.Outcome {
        _ = g.runs.fetchAdd(1, .monotonic);
        try expectEqualStrings("/repo", job.subject.string);
        while (g.held.load(.acquire)) {
            if (job.isCancelled()) {
                _ = g.stopped.fetchAdd(1, .monotonic);
                return .{ .failure = .{ .name = "Cancelled" } };
            }
            try g.io.sleep(.fromMilliseconds(1), .awake);
        }
        if (std.mem.eql(u8, job.op, "Op.Push")) job.progress(.{ .integer = 5 });
        var obj: ObjectMap = .empty;
        if (job.payload.object.get("n")) |n| try obj.put(job.arena, "n", n);
        return .{ .result = .{ .object = obj } };
    }

    pub fn cancel(g: *Gate, _: *Job) void {
        _ = g.told.fetchAdd(1, .monotonic);
    }
};

/// Collects what the callbacks are handed, as text, for the test thread.
const Recorder = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    events: std.ArrayList([]const u8) = .empty,
    /// Events before this one were returned by `next`.
    cursor: usize = 0,
    effects: std.ArrayList(Effect) = .empty,
    /// When set, the next event asks for a slice from inside the callback.
    slice_from_callback: ?*Host = null,
    slice_error: ?Host.SliceError = null,

    const Effect = struct { id: u64, op: []const u8, payload: []const u8 };

    fn deinit(r: *Recorder) void {
        for (r.events.items) |e| r.gpa.free(e);
        r.events.deinit(r.gpa);
        for (r.effects.items) |e| {
            r.gpa.free(e.op);
            r.gpa.free(e.payload);
        }
        r.effects.deinit(r.gpa);
        r.* = undefined;
    }

    fn onEvent(ctx: ?*anyopaque, event: rt_mod.Event) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        if (r.slice_from_callback) |host| {
            r.slice_from_callback = null;
            if (host.slice(r.gpa, "rows", 0, 1, null)) |_| {} else |e| r.slice_error = e;
        }
        var out: Io.Writer.Allocating = .init(r.gpa);
        uim.abi.writeEvent(&out.writer, event) catch @panic("out of memory");
        r.add(out.toOwnedSlice() catch @panic("out of memory"));
    }

    fn add(r: *Recorder, text: []const u8) void {
        r.mutex.lockUncancelable(r.io);
        r.events.append(r.gpa, text) catch @panic("out of memory");
        r.mutex.unlock(r.io);
        r.changed.broadcast(r.io);
    }

    fn onEffect(ctx: ?*anyopaque, request: *const rt_mod.Request) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const payload = std.json.Stringify.valueAlloc(r.gpa, request.payload, .{}) catch @panic("out of memory");
        r.addEffect(request.call.id, request.call.op_name, payload);
    }

    fn addEffect(r: *Recorder, id: u64, op: []const u8, payload: []const u8) void {
        r.mutex.lockUncancelable(r.io);
        r.effects.append(r.gpa, .{
            .id = id,
            .op = r.gpa.dupe(u8, op) catch @panic("out of memory"),
            .payload = payload,
        }) catch @panic("out of memory");
        r.mutex.unlock(r.io);
        r.changed.broadcast(r.io);
    }

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    /// The next event that contains `needle`; events before it are skipped.
    fn next(r: *Recorder, needle: []const u8) ![]const u8 {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        while (true) {
            while (r.cursor < r.events.items.len) {
                const event = r.events.items[r.cursor];
                r.cursor += 1;
                if (std.mem.indexOf(u8, event, needle) != null) return event;
            }
            r.changed.waitTimeout(r.io, &r.mutex, timeout) catch |e| {
                std.debug.print("no event with {s}; the last of {d} was {s}\n", .{
                    needle,
                    r.events.items.len,
                    if (r.events.items.len == 0) "" else r.events.items[r.events.items.len - 1],
                });
                return e;
            };
        }
    }

    /// The effect number `index`, once the shell was asked to run it.
    fn effect(r: *Recorder, index: usize) !Effect {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        while (r.effects.items.len <= index) try r.changed.waitTimeout(r.io, &r.mutex, timeout);
        return r.effects.items[index];
    }

    fn count(r: *Recorder) usize {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        return r.events.items.len;
    }
};

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    machine: m.Machine,
    core: Core,
    gate: Gate,
    recorder: Recorder,
    rt: *Runtime,
    host: *Host,

    const Config = struct {
        shell: bool = true,
        timers: []const uim.host.Timer = &.{},
    };

    fn create(config: Config) !*Fixture {
        const gpa = std.testing.allocator;
        const io = std.testing.io;
        const f = try gpa.create(Fixture);
        errdefer gpa.destroy(f);
        f.arena = .init(gpa);
        errdefer f.arena.deinit();
        const a = f.arena.allocator();
        var diags: uim.load.Diagnostics = .init(gpa);
        defer diags.deinit();
        f.machine = uim.load.load(a, machine_json, "test.json", &diags) catch |e| {
            for (diags.messages.items) |msg| std.debug.print("{s}\n", .{msg});
            return e;
        };
        f.core = .{ .a = a };
        f.gate = .{ .io = io };
        f.recorder = .{ .gpa = gpa, .io = io };
        f.rt = try Runtime.create(gpa, &f.machine, uim.App.of(&f.core), .{ .check_state = true });
        errdefer f.rt.destroy();
        const executor: uim.host.Executor = .of(&f.gate);
        f.host = try Host.create(gpa, io, f.rt, .{
            .routes = &.{
                .{ .op = "Op.Save", .executor = executor },
                .{ .op = "Op.Load", .executor = executor },
                .{ .op = "Op.Push", .executor = executor },
                .{ .op = "Op.Bg", .executor = executor },
            },
            .timers = config.timers,
            .ctx = &f.recorder,
            .onEvent = Recorder.onEvent,
            .onEffect = if (config.shell) Recorder.onEffect else null,
        });
        return f;
    }

    fn destroy(f: *Fixture) void {
        f.host.destroy();
        f.rt.destroy();
        f.recorder.deinit();
        f.arena.deinit();
        std.testing.allocator.destroy(f);
    }

    fn started(config: Config) !*Fixture {
        const f = try create(config);
        errdefer f.destroy();
        try f.host.start();
        _ = try f.recorder.next("\"view\":\"Home\"");
        return f;
    }

    /// Waits until the gate has seen `n` cancelled requests.
    fn stopped(f: *Fixture, n: usize) !void {
        for (0..20_000) |_| {
            if (f.gate.stopped.load(.monotonic) == n) return;
            try std.testing.io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }
};

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

/// The id of the first request an event lists as running.
fn runningId(event: []const u8) !u64 {
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, event, .{});
    defer parsed.deinit();
    return @intCast(parsed.value.object.get("running").?.array.items[0].object.get("id").?.integer);
}

// ---- the message cycle ----

test "a blocking request is shown as busy, run by its executor and followed" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    try f.host.send("save", .none, 1);
    const busy = try f.recorder.next("\"type\":\"shown\"");
    try expectContains(busy, "\"view\":\"Home\"");
    try expectContains(busy, "\"busy\":\"Op.Save\"");
    try expectContains(busy, "\"actions\":[\"quit\"]");
    const done = try f.recorder.next("\"type\":\"shown\"");
    try expectContains(done, "\"view\":\"Saved\"");
    try expectContains(done, "\"busy\":null");
    try expectContains(done, "\"last\":[\"Op.Save ok\"]");
    try expectContains(done, "\"running\":[]");
    try expectEqual(1, f.gate.runs.load(.monotonic));
}

test "a concurrent request runs beside the user; its payload reaches the executor" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    try f.host.send("load", .{ .text = "{\"n\": 7}" }, null);
    const running = try f.recorder.next("\"op\":\"Op.Load\"");
    try expectContains(running, "\"busy\":null");
    try expectContains(running, "\"mode\":\"concurrent\"");
    f.gate.held.store(false, .release);
    _ = try f.recorder.next("\"last\":[\"Op.Load ok 7\"]");
}

test "a request that a newer one replaced is told to stop, and its outcome is dropped" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    try f.host.send("load", .{ .value = .{ .object = .empty } }, null);
    try f.host.send("load", .{ .text = "{\"n\": 2}" }, null);
    try f.stopped(1);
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
    try f.host.send("push", .none, null);
    const running = try f.recorder.next("\"op\":\"Op.Push\"");
    try expectContains(running, "\"cancellable\":true,\"cancelling\":false");
    const id = try runningId(running);
    try f.host.cancel(id);
    _ = try f.recorder.next("\"cancelling\":true");
    const done = try f.recorder.next("\"running\":[]");
    try expectContains(done, "\"view\":\"Home\"");
    try expectContains(done, "\"last\":[\"Op.Push Cancelled\"]");
    try expectEqual(1, f.gate.told.load(.monotonic));
    // Late: the request is gone, so nothing is reported.
    const before = f.recorder.count();
    try f.host.cancel(id);
    try f.host.send("quit", .none, null);
    _ = try f.recorder.next("\"type\":\"finished\"");
    try expectEqual(before + 1, f.recorder.count());
}

test "progress from an executor reaches the app core" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    try f.host.send("push", .none, null);
    _ = try f.recorder.next("\"progress\":5");
    _ = try f.recorder.next("\"last\":[\"Op.Push ok\"]");
}

test "notify and edit are handled in order" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    try f.host.notify("watcher", .none);
    try f.host.notify("watcher", .{ .text = "{}" });
    try f.host.edit("F", .none, null);
    _ = try f.recorder.next("\"external\":1");
    _ = try f.recorder.next("\"external\":2");
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    try expectContains(rejected, "\"action\":\"edit:F\"");
}

// ---- shell effects ----

test "an operation without a route is a shell effect, resolved by the shell" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    try f.host.send("copy", .none, null);
    const effect = try f.recorder.effect(0);
    try expectEqualStrings("Op.Copy", effect.op);
    try expectEqualStrings("{}", effect.payload);
    _ = try f.recorder.next("\"busy\":\"Op.Copy\"");
    try f.host.resolve(effect.id, .{ .text = "{\"result\": {\"n\": 4}}" });
    const done = try f.recorder.next("\"busy\":null");
    try expectContains(done, "\"last\":[\"Op.Copy ok 4\"]");
    // Late: the effect was resolved already.
    try f.host.resolve(effect.id, .{ .text = "{\"result\": null}" });

    try f.host.send("copy", .none, null);
    const second = try f.recorder.effect(1);
    try f.host.resolve(second.id, .{ .text = "{\"error\": {\"name\": \"Clipboard.Denied\", \"cause\": \"no\"}}" });
    const failed = try f.recorder.next("\"view\":\"Err\"");
    try expectContains(failed, "\"error\":{\"name\":\"Clipboard.Denied\",\"cause\":\"no\"}");
    try expectContains(failed, "\"stack\":[\"Home\",\"Err\"]");
}

test "an outcome that is neither a result nor an error fails the effect as Internal" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    const outcomes = [_][]const u8{ "{\"result\": 1, \"error\": {\"name\": \"X\"}}", "{\"error\": 3}", "[1]", "{nope" };
    for (outcomes, 0..) |outcome, i| {
        try f.host.send("copy", .none, null);
        const effect = try f.recorder.effect(i);
        try f.host.resolve(effect.id, .{ .text = outcome });
        const failed = try f.recorder.next("\"view\":\"Err\"");
        try expectContains(failed, "\"error\":{\"name\":\"Internal\"");
        try f.host.send("close", .none, null);
    }
}

test "without a shell, an operation without a route fails as Internal" {
    const f = try Fixture.started(.{ .shell = false });
    defer f.destroy();
    try f.host.send("copy", .none, null);
    const failed = try f.recorder.next("\"view\":\"Err\"");
    try expectContains(failed, "no executor and no shell runs this operation");
}

test "the shell can't resolve a request an executor runs" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    try f.host.send("push", .none, null);
    const id = try runningId(try f.recorder.next("\"op\":\"Op.Push\""));
    try f.host.resolve(id, .{ .text = "{\"result\": null}" });
    const rejected = try f.recorder.next("\"type\":\"rejected\"");
    try expectContains(rejected, "an executor runs this request");
}

// ---- what a correct caller doesn't send ----

test "a call that breaks the runtime's contract is rejected" {
    const f = try Fixture.create(.{});
    defer f.destroy();
    try f.host.send("save", .none, null);
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"save\",\"reason\":\"no session is running\"");
    try f.host.start();
    try f.host.start();
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"the session has already started\"");
    try f.host.send("save", .{ .text = "{\"n\": " }, null);
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"invalid JSON\"");
    try f.host.send("save", .none, 99);
    try expectContains(try f.recorder.next("rejected"), "\"reason\":\"stale");
    try f.host.cancel(99);
    try expectContains(try f.recorder.next("rejected"), "\"action\":\"cancel:99\",\"reason\":\"no such request\"");

    f.gate.held.store(true, .release);
    try f.host.send("save", .none, null);
    const id = try runningId(try f.recorder.next("\"busy\":\"Op.Save\""));
    try f.host.cancel(id);
    try expectContains(try f.recorder.next("rejected"), "the operation can't be cancelled");
    try expectError(error.UnknownTask, f.host.startTask("Nope"));
}

test "after quit, actions are rejected and results are dropped" {
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.gate.held.store(true, .release);
    try f.host.send("load", .none, null);
    _ = try f.recorder.next("\"op\":\"Op.Load\"");
    try f.host.send("quit", .none, null);
    _ = try f.recorder.next("\"type\":\"finished\"");
    try f.stopped(1); // work nobody waits for is told to stop
    try f.host.send("save", .none, null);
    try expectContains(try f.recorder.next("rejected"), "no session is running");
}

// ---- queries ----

test "slice answers from the core thread, and refuses to wait for itself" {
    const gpa = std.testing.allocator;
    const f = try Fixture.started(.{});
    defer f.destroy();
    const rows = (try f.host.slice(gpa, "rows", 3, 2, 1)).?;
    defer gpa.free(rows);
    try expectEqualStrings("[3,4]", rows);
    try expectEqual(null, try f.host.slice(gpa, "rows", 0, 1, 99)); // stale
    try expectEqual(null, try f.host.slice(gpa, "nope", 0, 1, null));

    f.recorder.slice_from_callback = f.host;
    try f.host.notify("watcher", .none);
    _ = try f.recorder.next("\"external\":1");
    try expectEqual(error.WouldDeadlock, f.recorder.slice_error.?);
}

// ---- timers ----

test "a timer starts its task again and again" {
    const f = try Fixture.started(.{ .timers = &.{.{ .task = "Tick", .every = .fromMilliseconds(1) }} });
    defer f.destroy();
    _ = try f.recorder.next("\"settled\":3");
    try expect(f.gate.runs.load(.monotonic) >= 3);
}

test "create refuses a route or a timer the machine doesn't know" {
    const f = try Fixture.create(.{});
    defer f.destroy();
    var gate: Gate = .{ .io = std.testing.io };
    const rt = try Runtime.create(std.testing.allocator, &f.machine, uim.App.of(&f.core), .{});
    defer rt.destroy();
    try expectError(error.UnknownOperation, Host.create(std.testing.allocator, std.testing.io, rt, .{
        .routes = &.{.{ .op = "Op.Nope", .executor = .of(&gate) }},
        .onEvent = Recorder.onEvent,
    }));
    try expectError(error.UnknownTask, Host.create(std.testing.allocator, std.testing.io, rt, .{
        .timers = &.{.{ .task = "Nope", .every = .fromSeconds(1) }},
        .onEvent = Recorder.onEvent,
    }));
}

// ---- shutting down and running out of memory ----

test "destroy stops requests in flight and frees what is queued" {
    const f = try Fixture.started(.{});
    f.gate.held.store(true, .release);
    try f.host.send("push", .none, null);
    try f.host.send("load", .{ .text = "{\"n\": 1}" }, null);
    _ = try f.recorder.next("\"op\":\"Op.Load\"");
    for (0..50) |_| try f.host.notify("watcher", .{ .text = "{\"a\": [1, 2, 3]}" });
    f.destroy();
}

test "a lost message fails the host once; later messages are dropped" {
    const gpa = std.testing.allocator;
    const f = try Fixture.started(.{});
    defer f.destroy();
    f.host.reportOutOfMemory();
    f.host.reportOutOfMemory();
    const failed = try f.recorder.next("\"type\":\"failed\"");
    try expectContains(failed, "\"error\":\"OutOfMemory\"");
    const before = f.recorder.count();
    try f.host.send("save", .none, null);
    try expectEqual(null, try f.host.slice(gpa, "rows", 0, 1, null)); // also waits for the send
    try expectEqual(before, f.recorder.count());
}

// ---- many threads ----

const senders = 8;
const sends_each = 150;

fn sender(host: *Host, index: usize) void {
    for (0..sends_each) |i| {
        if (i % 3 == index % 3)
            host.notify("watcher", .none) catch @panic("out of memory")
        else
            host.send("load", .{ .text = "{\"n\": 1}" }, null) catch @panic("out of memory");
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
    try expectEqual(loads, f.gate.runs.load(.monotonic));
}

// ---- the C ABI ----

const Project = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    gate: Gate,
    table: [1]uim.host.Route,

    pub var machine: *const m.Machine = undefined;

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, io: Io) !*Project {
        const p = try gpa.create(Project);
        p.arena = .init(gpa);
        p.core = .{ .a = p.arena.allocator() };
        p.gate = .{ .io = io };
        p.table = .{.{ .op = "Op.Save", .executor = .of(&p.gate) }};
        return p;
    }

    pub fn destroy(p: *Project) void {
        const gpa = p.arena.child_allocator;
        p.arena.deinit();
        gpa.destroy(p);
    }

    pub fn app(p: *Project) uim.App {
        return .of(&p.core);
    }

    pub fn routes(p: *Project) []const uim.host.Route {
        return &p.table;
    }
};

const C = uim.abi.Abi(Project);

fn cEvent(ctx: ?*anyopaque, text: [*:0]const u8) callconv(.c) void {
    const r: *Recorder = @ptrCast(@alignCast(ctx.?));
    r.add(r.gpa.dupe(u8, std.mem.span(text)) catch @panic("out of memory"));
}

fn cEffect(
    ctx: ?*anyopaque,
    id: u64,
    op: [*:0]const u8,
    payload: [*:0]const u8,
    subject: [*:0]const u8,
) callconv(.c) void {
    const r: *Recorder = @ptrCast(@alignCast(ctx.?));
    expectEqualStrings("\"/repo\"", std.mem.span(subject)) catch @panic("wrong subject");
    r.addEffect(id, std.mem.span(op), r.gpa.dupe(u8, std.mem.span(payload)) catch @panic("out of memory"));
}

test "the C ABI: a session through the exported functions" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diags: uim.load.Diagnostics = .init(gpa);
    defer diags.deinit();
    const machine = try uim.load.load(arena.allocator(), machine_json, "test.json", &diags);
    Project.machine = &machine;

    var recorder: Recorder = .{ .gpa = gpa, .io = std.testing.io };
    defer recorder.deinit();
    const core = C.create(cEvent, cEffect, &recorder).?;
    defer C.destroy(core);

    C.start(core);
    try expectEqualStrings(
        "{\"type\":\"shown\",\"view\":\"Home\",\"kind\":\"main\",\"params\":{},\"stack\":[\"Home\"],\"error\":null," ++
            "\"viewModel\":{\"last\":[],\"settled\":0,\"progress\":0,\"external\":0}," ++
            "\"actions\":[\"save\",\"load\",\"push\",\"copy\",\"quit\"],\"busy\":null,\"running\":[],\"revision\":1}",
        try recorder.next("shown"),
    );

    C.send(core, 0, "save", null);
    try expectEqualStrings(
        "{\"type\":\"rejected\",\"action\":\"save\",\"reason\":\"stale: sent for revision 0, now at 1\"}",
        try recorder.next("rejected"),
    );
    C.send(core, 1, "save", "{}");
    try expectContains(
        try recorder.next("\"busy\":\"Op.Save\""),
        "{\"id\":1,\"op\":\"Op.Save\",\"mode\":\"blocking\",\"task\":null,\"cancellable\":false,\"cancelling\":false}",
    );
    try expectContains(try recorder.next("\"view\":\"Saved\""), "\"revision\":3"); // one main view closed, one opened

    const rows = C.slice(core, 3, "rows", 1, 3).?;
    try expectEqualStrings("[1,2,3]", std.mem.span(rows));
    C.free(core, rows);
    try expectEqual(null, C.slice(core, 1, "rows", 1, 3));
    C.free(core, null);

    C.send(core, 3, "home", null);
    C.notify(core, "appActivated", null);
    try expectContains(try recorder.next("\"external\":1"), "\"revision\":5");
    C.edit(core, 5, "F", "{\"name\": \"x\"}");
    try expectContains(try recorder.next("rejected"), "\"action\":\"edit:F\"");

    C.send(core, 5, "copy", null);
    const effect = try recorder.effect(0);
    try expectEqualStrings("Op.Copy", effect.op);
    try expectEqualStrings("{}", effect.payload);
    C.cancel(core, effect.id);
    try expectContains(try recorder.next("rejected"), "the operation can't be cancelled");
    C.resolve(core, effect.id, "{\"result\": {\"n\": 9}}");
    _ = try recorder.next("\"last\":[\"Op.Save ok\",\"Op.Copy ok 9\"]");

    C.send(core, 5, "quit", null);
    try expectEqualStrings("{\"type\":\"finished\"}", try recorder.next("finished"));
}

test "the C ABI: destroying a null core does nothing" {
    C.destroy(null);
}
