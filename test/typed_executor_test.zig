//! Executors written on the types of the machine in typed_machine.zig, run
//! through a `Host`: a job's request is the struct of its effect, and so are
//! its result and the data of a typed error, with a list of labels, a type
//! that holds itself, effects without a type, and an operation of two steps.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const m = uim.machine;
const types = @import("typed_machine.zig");
const g = types.M;
const t = types;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
const Job = Host.Job;
/// The one window of the machine, which names none.
const main = uim.runtime.main_window;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

// ---- the types ----

test "a request, a result and error data are the types the machine names, or void" {
    try expectEqual(t.Pick, @FieldType(g.Request, "Fs.Pick"));
    try expectEqual(t.Found, @FieldType(g.Result, "Fs.Pick"));
    try expectEqual(t.Pick, @FieldType(g.Result, "Fs.Run"));
    try expectEqual(t.Loose, @FieldType(g.Request, "Fs.Loose"));
    try expectEqual(t.Tree, @FieldType(g.Result, "Fs.Loose"));
    try expectEqual(void, @FieldType(g.Request, "Fs.Plain"));
    try expectEqual(void, @FieldType(g.Result, "Fs.Plain"));
    try expectEqual(t.Pick, @FieldType(g.OpRequest, "Op.Pick"));
    try expectEqual(t.Path, @FieldType(g.Failure, "Pick.Conflict"));
    try expectEqual(t.Oddity, @FieldType(g.Failure, "Pick.Odd"));
}

// ---- executors through a host ----

/// Runs `Fs.Pick` on the machine's types.
const Picker = struct {
    pub fn run(_: *Picker, job: *Job, request: t.Pick) !t.Found {
        if (request.where) |where| if (where.x < 0)
            return job.fail(g.Failure{ .@"Pick.Conflict" = .{ .path = where.label orelse "?" } }, "it moved");
        if (request.flag orelse false) return job.fail(.@"Pick.Gone", "nothing to pick");
        const items = request.items orelse &.{};
        return .{
            .items = items,
            .total = @as(u64, @intCast(request.count)) * items.len,
            .mode = if (request.mode) |mode| switch (mode) {
                .fast => .fast,
                .slow, .very_slow => .slow,
            } else null,
        };
    }
};

/// Runs `Fs.Run`: its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, _: *Job, request: t.Pick) !t.Pick {
        return request;
    }
};

/// Runs `Fs.Plain`, which has no types, and counts how often.
const Counter = struct {
    runs: std.atomic.Value(usize) = .init(0),

    pub fn run(c: *Counter, _: *Job, _: void) !void {
        _ = c.runs.fetchAdd(1, .monotonic);
    }
};

/// Runs `Fs.Loose`, whose request holds a map and whose result holds itself:
/// a tree with a child for the value and one for each label.
const Grower = struct {
    pub fn run(_: *Grower, job: *Job, request: t.Loose) !t.Tree {
        const labels = request.labels orelse &.{};
        const children = try job.arena.alloc(t.Tree, 1 + labels.len);
        for (children, 0..) |*child, i| child.* = if (i == 0 or !std.mem.eql(u8, labels[i - 1].value, "deep"))
            .{}
        else
            .{ .children = &.{.{}} };
        return .{ .children = children };
    }
};

/// The app core: an operation requests what its action was sent with, and
/// keeps the last result, or the data of the last error.
const Core = struct {
    arena: Allocator,
    last: ?g.Result = null,
    data: ?g.Failure = null,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) t.State {
        return .{};
    }

    /// Nothing is ever withheld: the lock stays open.
    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime c: g.Condition,
        _: g.WindowRef,
        _: g.ReasonOf(c),
        _: g.Action,
    ) []const u8 {
        return "";
    }

    /// No source is on: these tests are of executors.
    pub fn sources(
        _: *const Core,
        _: Allocator,
        comptime source: g.Source,
        _: ?g.WindowRef,
    ) g.SourceRequestsOf(source) {
        return null;
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: g.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        // The fields of the action's payload, by name.
        var fields: g.Context = .{};
        uim.typed.merge(&fields, call.action);
        return .{ .request = uim.typed.pick(g.OpRequestOf(op), fields).? };
    }

    /// Asks for the effects of the operation in their order, with the call's request where one
    /// takes it. The test reads the result of the last, of any effect, so it is kept as the runtime
    /// stores it.
    pub fn step(c: *Core, _: Allocator, comptime op: g.Operation, call: Rt.StepCall(op), last: ?g.Last(op)) g.Next(op) {
        const effects = comptime uim.compile.tagNames(g.EffectOf(op));
        const l = last orelse return ask(op, call, effects[0]);
        switch (l) {
            inline else => |ended, effect| switch (ended) {
                .result => |result| {
                    const at = comptime uim.compile.indexOf(effects, @tagName(effect)).?;
                    if (at + 1 < effects.len) return ask(op, call, effects[at + 1]);
                    c.last = @unionInit(g.Result, @tagName(effect), uim.typed.clone(c.arena, result));
                    c.data = null;
                    return .done;
                },
                .failure => |err| {
                    c.last = null;
                    c.data = uim.typed.clone(c.arena, err.data);
                    return .{ .fail = err };
                },
            },
        }
    }

    fn ask(comptime op: g.Operation, call: Rt.StepCall(op), comptime name: []const u8) g.Next(op) {
        const R = g.RequestOf(@field(g.Effect, name));
        return @unionInit(g.Next(op), name, if (R == void) {} else call.request);
    }

    /// Op.Pick acts on a path; the other operations have no subject.
    pub fn subject(_: *const Core, _: Allocator, comptime op: g.Operation, _: Rt.Call(op)) g.Subject {
        return .{ .path = "here" };
    }

    pub fn viewModel(
        _: *const Core,
        _: Allocator,
        comptime view: g.View,
        _: g.WindowRef,
        _: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
        _: []const Rt.Running,
    ) g.ViewModelOf(view) {
        return .{};
    }

    pub fn validate(_: *const Core, _: Allocator, comptime form: g.Form, _: g.WindowRef) Rt.Checked(form) {
        return .{ .fields = .{} };
    }
};

/// The views shown, as text, for the test thread: `<view>`, or
/// `<view>: <error>, <cause>` for one an error led to.
const Recorder = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    shown: std.ArrayList([]const u8) = .empty,
    cursor: usize = 0,

    fn deinit(r: *Recorder) void {
        for (r.shown.items) |s| r.gpa.free(s);
        r.shown.deinit(r.gpa);
        r.* = undefined;
    }

    fn onEvent(ctx: ?*anyopaque, event: Host.Event, _: Host.Answers) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const shown = switch (event) {
            .shown => |s| s,
            .rejected => |rejected| {
                std.debug.print("rejected {t}: {t} ({s})\n", .{
                    std.meta.activeTag(rejected.message), rejected.reason, rejected.detail,
                });
                return;
            },
            else => return,
        };
        // The core is busy: the view comes again when the operation is done.
        if (shown.blocking(main) != null) return;
        const one = shown.window(main).?;
        const top = one.top() orelse return;
        const text = if (one.@"error") |e|
            r.gpa.print("{t}: {t}, {s}", .{ top.view, e.name, e.cause })
        else
            r.gpa.print("{t}", .{top.view});
        r.mutex.lockUncancelable(r.io);
        r.shown.append(r.gpa, text catch @panic("out of memory")) catch @panic("out of memory");
        r.mutex.unlock(r.io);
        r.changed.broadcast(r.io);
    }

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    /// The next view shown that the core isn't busy in.
    fn next(r: *Recorder) ![]const u8 {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        while (r.cursor == r.shown.items.len) try r.changed.waitTimeout(r.io, &r.mutex, timeout);
        r.cursor += 1;
        return r.shown.items[r.cursor - 1];
    }
};

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    picker: Picker = .{},
    echo: Echo = .{},
    grower: Grower = .{},
    counter: Counter = .{},
    recorder: Recorder,
    rt: *Rt,
    host: *Host,

    fn create() !*Fixture {
        const gpa = std.testing.allocator;
        const io = std.testing.io;
        const f = try gpa.create(Fixture);
        errdefer gpa.destroy(f);
        f.* = .{
            .arena = .init(gpa),
            .core = undefined,
            .recorder = .{ .gpa = gpa, .io = io },
            .rt = undefined,
            .host = undefined,
        };
        f.core = .{ .arena = f.arena.allocator() };
        errdefer f.arena.deinit();
        f.rt = Rt.create(gpa, .of(&f.core));
        errdefer f.rt.destroy();
        f.host = try Host.create(gpa, io, f.rt, .{
            .routes = &.{
                .{ .effect = .@"Fs.Pick", .executor = .typed(.@"Fs.Pick", &f.picker) },
                .{ .effect = .@"Fs.Run", .executor = .typed(.@"Fs.Run", &f.echo) },
                .{ .effect = .@"Fs.Loose", .executor = .typed(.@"Fs.Loose", &f.grower) },
                .{ .effect = .@"Fs.Plain", .executor = .typed(.@"Fs.Plain", &f.counter) },
            },
            .ctx = &f.recorder,
            .onEvent = Recorder.onEvent,
        });
        errdefer f.host.destroy();
        _ = f.host.start();
        _ = try f.recorder.next();
        return f;
    }

    fn destroy(f: *Fixture) void {
        f.host.destroy();
        f.rt.destroy();
        f.recorder.deinit();
        f.arena.deinit();
        std.testing.allocator.destroy(f);
    }

    /// Sends `action` with `payload` and returns the view shown once the operation is done.
    fn run(f: *Fixture, comptime action: g.Action, payload: g.PayloadOf(action)) ![]const u8 {
        _ = f.host.send(main, action, payload, null);
        return f.recorder.next();
    }
};

test "a typed executor gets its request as a struct and returns a struct" {
    const f = try Fixture.create();
    defer f.destroy();
    const items: []const t.Item = &.{ .{ .name = "a", .tags = &.{"x"} }, .{ .name = "b", .tags = &.{}, .size = 2 } };
    try expectEqualStrings("Home", try f.run(.pick, .{ .count = 3, .mode = .very_slow, .items = items }));
    const found = f.core.last.?.@"Fs.Pick";
    try expectEqual(6, found.total);
    try expectEqual(.slow, found.mode.?);
    try expectEqualStrings("x", found.items[0].tags[0]);
    try expectEqual(2, found.items[1].size.?);

    try expectEqualStrings("Home", try f.run(.pick, .{ .count = 1, .note = "n" }));
    const empty = f.core.last.?.@"Fs.Pick";
    try expectEqual(.{ 0, 0, null }, .{ empty.items.len, empty.total, empty.mode });
}

test "a struct goes through a typed executor unchanged" {
    const f = try Fixture.create();
    defer f.destroy();
    const pick: t.Pick = .{
        .count = 2,
        .ratio = 0.5,
        .flag = false,
        .mode = .fast,
        .items = &.{.{ .name = "a", .tags = &.{} }},
        .where = .{ .x = 1, .label = "l" },
        .sizes = &.{ 1, 2 },
        .modes = &.{.b},
    };
    try expectEqualStrings("Home", try f.run(.run, pick));
    const back = f.core.last.?.@"Fs.Run";
    try expectEqual(.{ 2, 0.5, false, .fast }, .{ back.count, back.ratio.?, back.flag.?, back.mode.? });
    try expectEqual(null, back.note);
    try expectEqualStrings("a", back.items.?[0].name);
    try expectEqualStrings("l", back.where.?.label.?);
    try expectEqual(.{ 1, 2 }, .{ back.sizes.?[0], back.sizes.?[1] });
    try expectEqual(.b, back.modes.?[0]);
}

test "a typed error carries its data struct; an error without declared data has none" {
    const f = try Fixture.create();
    defer f.destroy();
    try expectEqualStrings(
        "Err: Pick.Conflict, it moved",
        try f.run(.pick, .{ .count = 1, .where = .{ .x = -1, .label = "there" } }),
    );
    try expectEqualStrings("there", f.core.data.?.@"Pick.Conflict".path);
    try expectEqualStrings("Home", try f.run(.close, {}));
    try expectEqualStrings("Err: Pick.Gone, nothing to pick", try f.run(.pick, .{ .count = 1, .flag = true }));
    try expectEqual(null, f.core.data);
}

test "the steps of a call run one after the other on their executors, and a map and a type that holds itself" {
    const f = try Fixture.create();
    defer f.destroy();
    const labels: []const t.Label = &.{
        .{ .key = "a", .value = "flat" },
        .{ .key = "b", .value = "deep" },
    };
    // Op.Loose asks for Fs.Plain, then for Fs.Loose.
    try expectEqualStrings("Home", try f.run(.loose, .{ .value = "x", .labels = labels }));
    try expectEqual(1, f.counter.runs.load(.monotonic));
    const tree = f.core.last.?.@"Fs.Loose";
    try expectEqual(3, tree.children.?.len);
    try expectEqual(null, tree.children.?[1].children);
    try expectEqual(1, tree.children.?[2].children.?.len);
}

test "a typed executor routed to another effect fails it as Internal" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var echo: Echo = .{};
    const job = Host.TestJob(.@"Fs.Plain").create(arena_state.allocator(), std.testing.io, {}, null);
    try std.testing.expectError(error.OpFailed, job.run(.typed(.@"Fs.Run", &echo)));
    try expectEqual(.Internal, job.job.failure.?.name);
    try expectEqualStrings("the executor of Fs.Run was routed to another effect", job.job.failure.?.cause);
}
