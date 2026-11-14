//! The Zig types `uim-gen` writes for the machine in typed.ziggy, and
//! executors written on them that run through a `Host`: a job's request is
//! the struct of its operation, and so are its result and the data of a
//! typed error, with maps, a type that holds itself and operations without
//! a type.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const m = uim.machine;
const g = @import("typed_machine");
const t = g.types;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
const Job = Host.Job;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

// ---- the types ----

fn hasDefault(comptime T: type, comptime field: []const u8) bool {
    const s = @typeInfo(T).@"struct";
    inline for (s.field_names, s.field_attrs) |name, attrs| {
        if (comptime std.mem.eql(u8, name, field)) return attrs.default_value_ptr != null;
    }
    @compileError("no field " ++ field);
}

test "a request, a result and error data are Zig structs, named as the C structs are" {
    try expectEqual(t.Pick, @FieldType(g.Request, "Op.Pick"));
    try expectEqual(t.Found, @FieldType(g.Result, "Op.Pick"));
    try expectEqual(t.Pick, @FieldType(g.Result, "Op.Run"));
    try expectEqual(t.Path, @FieldType(g.Failure, "Pick.Conflict"));
    inline for (.{ "Pick", "Item", "Path", "Found" }) |name| {
        const c_struct = @field(g.c, name);
        const zig_struct = @field(t, name);
        try expectEqual(c_struct, zig_struct.C);
        inline for (@typeInfo(zig_struct).@"struct".field_names) |field| try expect(@hasField(c_struct, field));
    }

    // `T`, and `?T`, which may be left out.
    try expectEqual(i64, @FieldType(t.Pick, "count"));
    try expect(!hasDefault(t.Pick, "count"));
    try expectEqual(?f64, @FieldType(t.Pick, "ratio"));
    try expect(hasDefault(t.Pick, "ratio"));
    try expectEqual(?[]const u8, @FieldType(t.Pick, "note"));
    try expectEqual(?t.Speed, @FieldType(t.Pick, "mode"));
    try expect(@hasField(t.Speed, "very_slow"));
    try expectEqual(?[]const t.Item, @FieldType(t.Pick, "items"));
    try expectEqual([]const []const u8, @FieldType(t.Item, "tags"));
    try expectEqual(?t.Where, @FieldType(t.Pick, "where"));
    try expectEqual([]const t.Item, @FieldType(t.Found, "items"));

    // Every type, also those only views and actions use.
    try expect(@hasDecl(t, "Sure"));
    try expect(@hasDecl(t, "Model"));
}

test "maps, types that hold themselves, unions and no type" {
    try expectEqual(t.Loose, @FieldType(g.Request, "Op.Loose"));
    try expectEqual(?[]const m.Entry([]const u8), @FieldType(t.Loose, "labels"));
    try expectEqual(t.Tree, @FieldType(g.Result, "Op.Loose"));
    try expectEqual(?[]const t.Tree, @FieldType(t.Tree, "children"));
    try expectEqual(?*const t.Chain, @FieldType(t.Chain, "next"));
    try expectEqual(void, @FieldType(g.Request, "Op.Plain"));
    try expectEqual(void, @FieldType(g.Result, "Op.Plain"));
    try expectEqual(t.Oddity, @FieldType(g.Failure, "Pick.Odd"));
}

// ---- executors through a host ----

/// Runs `Op.Pick` on the generated types.
const Picker = struct {
    pub fn run(_: *Picker, job: *Job, request: t.Pick) !t.Found {
        if (request.where) |where| if (where.x < 0)
            return job.fail(g.Failure{ .@"Pick.Conflict" = .{ .path = where.label orelse "?" } }, "it moved");
        if (request.flag orelse false) return job.fail("Pick.Gone", "nothing to pick");
        const items = request.items orelse &.{};
        return .{
            .items = items,
            .total = request.count * @as(i64, @intCast(items.len)),
            .mode = if (request.mode) |mode| switch (mode) {
                .fast => .fast,
                .slow, .very_slow => .slow,
            } else null,
        };
    }
};

/// Runs `Op.Run`: its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, _: *Job, request: t.Pick) !t.Pick {
        return request;
    }
};

/// Runs `Op.Loose`, whose request holds a map and whose result holds itself:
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

    pub fn state(_: *Core, _: Allocator) !t.State {
        return .{};
    }

    pub fn prepare(_: *Core, _: Allocator, call: *const Rt.OpCall) !Rt.Prepared {
        // The fields of the payload's case, by name.
        var fields: g.Context = .{};
        uim.typed.merge(&fields, call.payload, uim.typed.keep_none);
        return .{ .request = uim.typed.pickCase(g.Request, call.op, fields) orelse return error.MissingField };
    }

    pub fn apply(c: *Core, _: *const Rt.OpCall, result: ?g.Result) !void {
        c.last = try uim.typed.clone(c.arena, result);
    }

    pub fn applyError(c: *Core, _: *const Rt.OpCall, err: Rt.OpError) !void {
        c.last = null;
        c.data = try uim.typed.clone(c.arena, err.data);
    }

    /// Op.Pick acts on a path; the other operations name no subject.
    pub fn subject(_: *Core, _: Allocator, call: *const Rt.OpCall) !g.Subject {
        switch (call.op) {
            .@"Op.Pick" => return .{ .@"Op.Pick" = .{ .path = "here" } },
            inline else => |op| return @unionInit(g.Subject, @tagName(op), {}),
        }
    }

    pub fn viewModel(_: *Core, _: Allocator, frame: Rt.Frame) !g.ViewModel {
        switch (frame.view) {
            inline else => |view| return @unionInit(g.ViewModel, @tagName(view), .{}),
        }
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

    fn onEvent(ctx: ?*anyopaque, event: Rt.Event) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const shown = switch (event) {
            .shown => |s| s,
            .rejected => |rejected| {
                std.debug.print("rejected {s}: {s}\n", .{ rejected.action, rejected.reason });
                return;
            },
            else => return,
        };
        // The core is busy: the view comes again when the operation is done.
        if (shown.busy != null) return;
        const text = if (shown.@"error") |e|
            r.gpa.print("{t}: {s}, {s}", .{ shown.view, e.name, e.cause })
        else
            r.gpa.print("{t}", .{shown.view});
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
        f.rt = try Rt.create(gpa, .of(&f.core), .{});
        errdefer f.rt.destroy();
        f.host = try Host.create(gpa, io, f.rt, .{
            .routes = &.{
                .{ .op = .@"Op.Pick", .executor = .typed(.@"Op.Pick", &f.picker) },
                .{ .op = .@"Op.Run", .executor = .typed(.@"Op.Run", &f.echo) },
                .{ .op = .@"Op.Loose", .executor = .typed(.@"Op.Loose", &f.grower) },
                // Routed to the wrong operation.
                .{ .op = .@"Op.Plain", .executor = .typed(.@"Op.Run", &f.echo) },
            },
            .ctx = &f.recorder,
            .onEvent = Recorder.onEvent,
        });
        errdefer f.host.destroy();
        try f.host.start();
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
    fn run(f: *Fixture, action: g.Action, payload: g.Payload) ![]const u8 {
        try f.host.send(action, payload, null);
        return f.recorder.next();
    }
};

test "a typed executor gets its request as a struct and returns a struct" {
    const f = try Fixture.create();
    defer f.destroy();
    const items: []const t.Item = &.{ .{ .name = "a", .tags = &.{"x"} }, .{ .name = "b", .tags = &.{}, .size = 2 } };
    try expectEqualStrings("Home", try f.run(.pick, .{ .Pick = .{ .count = 3, .mode = .very_slow, .items = items } }));
    const found = f.core.last.?.@"Op.Pick";
    try expectEqual(6, found.total);
    try expectEqual(.slow, found.mode.?);
    try expectEqualStrings("x", found.items[0].tags[0]);
    try expectEqual(2, found.items[1].size.?);

    try expectEqualStrings("Home", try f.run(.pick, .{ .Pick = .{ .count = 1, .note = "n" } }));
    const empty = f.core.last.?.@"Op.Pick";
    try expectEqual(.{ 0, 0, null }, .{ empty.items.len, empty.total, empty.mode });
}

test "a struct goes through a typed executor unchanged" {
    const f = try Fixture.create();
    defer f.destroy();
    const pick: g.Payload = .{ .Pick = .{
        .count = 2,
        .ratio = 0.5,
        .flag = false,
        .mode = .fast,
        .items = &.{.{ .name = "a", .tags = &.{} }},
        .where = .{ .x = 1, .label = "l" },
        .sizes = &.{ 1, 2 },
        .modes = &.{.b},
    } };
    try expectEqualStrings("Home", try f.run(.run, pick));
    const back = f.core.last.?.@"Op.Run";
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
        try f.run(.pick, .{ .Pick = .{ .count = 1, .where = .{ .x = -1, .label = "there" } } }),
    );
    try expectEqualStrings("there", f.core.data.?.@"Pick.Conflict".path);
    try expectEqualStrings("Home", try f.run(.close, .none));
    try expectEqualStrings("Err: Pick.Gone, nothing to pick", try f.run(.pick, .{ .Pick = .{ .count = 1, .flag = true } }));
    try expectEqual(null, f.core.data);
}

test "a typed executor takes a map and returns a type that holds itself" {
    const f = try Fixture.create();
    defer f.destroy();
    const labels: []const m.Entry([]const u8) = &.{
        .{ .key = "a", .value = "flat" },
        .{ .key = "b", .value = "deep" },
    };
    try expectEqualStrings("Home", try f.run(.loose, .{ .Loose = .{ .value = "x", .labels = labels } }));
    const tree = f.core.last.?.@"Op.Loose";
    try expectEqual(3, tree.children.?.len);
    try expectEqual(null, tree.children.?[1].children);
    try expectEqual(1, tree.children.?[2].children.?.len);
}

test "a typed executor routed to another operation fails the request as Internal" {
    const f = try Fixture.create();
    defer f.destroy();
    try expectEqualStrings(
        "Err: Internal, the executor of Op.Run was routed to another operation",
        try f.run(.plain, .none),
    );
}
