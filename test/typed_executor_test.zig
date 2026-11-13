//! The Zig types `uim-gen --zig` writes for the machine in typed.ziggy, and
//! executors written on them that run through a `Host`: the payload of a job
//! parsed into the request struct, the result and the data of a typed error
//! turned back into values, and the schemas without a Zig type left as
//! `std.json.Value`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const rt_mod = uim.runtime;
const Host = uim.Host;
const Job = uim.host.Job;
const Executor = uim.host.Executor;
const g = @import("typed_machine");
const t = @import("typed_types");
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

test "a request, a result and error data are the C structs, in Zig types" {
    const pick = t.Op.@"Op.Pick";
    try expectEqualStrings("Op.Pick", pick.name);
    try expectEqual(t.Pick, pick.Request);
    try expectEqual(t.Op_Pick_result, pick.Result);
    try expectEqual(t.Pick, t.Op.@"Op.Run".Result);
    try expectEqual(t.Path, @FieldType(t.Failure, "Pick.Conflict"));
    // Named as the C structs are, field by field.
    inline for (.{ "Pick", "Item", "Path", "Op_Pick_result" }) |name| {
        const c_struct = @field(g.c, name);
        const zig_struct = @field(t, name);
        inline for (@typeInfo(zig_struct).@"struct".field_names) |field| try expect(@hasField(c_struct, field));
    }

    // Required and never null; not required; required and maybe null.
    try expectEqual(i64, @FieldType(t.Pick, "count"));
    try expectEqual(?f64, @FieldType(t.Pick, "ratio"));
    try expect(hasDefault(t.Pick, "ratio"));
    try expectEqual(?[]const u8, @FieldType(t.Pick, "note"));
    try expect(!hasDefault(t.Pick, "note"));
    try expectEqual(?t.Pick_mode, @FieldType(t.Pick, "mode"));
    try expect(@hasField(t.Pick_mode, "very-slow"));
    try expectEqual(?[]const t.Item, @FieldType(t.Pick, "items"));
    try expectEqual([]const []const u8, @FieldType(t.Item, "tags"));
    try expectEqual(?t.Pick_where, @FieldType(t.Pick, "where"));
    try expectEqual([]const t.Item, @FieldType(t.Op_Pick_result, "items"));

    // The params of views and the payloads of actions are no executor's.
    try expect(!@hasDecl(t, "Detail_params"));
    try expect(!@hasDecl(t, "Home_pick_payload"));
}

test "a schema outside the struct subset stays std.json.Value" {
    try expectEqual(Value, t.Op.@"Op.Loose".Request); // additionalProperties as a schema
    try expectEqual(Value, t.Op.@"Op.Loose".Result); // $defs.Tree refers to itself
    try expectEqual(Value, t.Op.@"Op.Plain".Request); // no schema
    try expectEqual(Value, t.Op.@"Op.Plain".Result);
    try expectEqual(Value, @FieldType(t.Failure, "Pick.Odd")); // not an object
    try expect(!@hasDecl(t, "Tree"));
}

// ---- executors through a host ----

/// Runs `Op.Pick` on the generated types.
const Picker = struct {
    pub fn run(_: *Picker, job: *Job, request: t.Op.@"Op.Pick".Request) !t.Op.@"Op.Pick".Result {
        if (request.where) |where| if (where.x < 0)
            return job.fail(t.Failure{ .@"Pick.Conflict" = .{ .path = where.label orelse "?" } }, "it moved");
        if (request.flag orelse false) return job.fail("Pick.Gone", "nothing to pick");
        const items = request.items orelse &.{};
        return .{
            .items = items,
            // Below the schema's minimum of 0, which no type holds, for a negative ratio.
            .total = if ((request.ratio orelse 0) < 0) -1 else request.count * @as(i64, @intCast(items.len)),
            .mode = if (request.mode) |mode| switch (mode) {
                .fast => .fast,
                .slow, .@"very-slow" => .slow,
            } else null,
        };
    }
};

/// Runs `Op.Run`: its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, _: *Job, request: t.Op.@"Op.Run".Request) !t.Op.@"Op.Run".Result {
        return request;
    }
};

/// Runs `Op.Loose`, whose request and result have no Zig type: a tree with a
/// child for each property of the request.
const Grower = struct {
    pub fn run(_: *Grower, job: *Job, request: t.Op.@"Op.Loose".Request) !t.Op.@"Op.Loose".Result {
        var children: std.json.Array = .init(job.arena);
        for (request.object.keys()) |_| try children.append(.{ .object = .empty });
        var tree: std.json.ObjectMap = .empty;
        try tree.put(job.arena, "children", .{ .array = children });
        return .{ .object = tree };
    }
};

/// The app core: an operation requests what its action was sent with, and
/// the view model is the last result, or the data of the last error.
const Core = struct {
    arena: Allocator,
    last: Value = .null,

    pub fn prepare(_: *Core, a: Allocator, call: *const rt_mod.OpCall) !rt_mod.Prepared {
        return .{ .request = try uim.json.clone(a, call.payload) };
    }

    pub fn apply(c: *Core, _: *const rt_mod.OpCall, result: Value) !void {
        c.last = try uim.json.clone(c.arena, result);
    }

    pub fn applyError(c: *Core, _: *const rt_mod.OpCall, err: rt_mod.OpError) !void {
        c.last = try uim.json.clone(c.arena, err.data);
    }

    /// Op.Pick acts on a path; the other operations name no subject.
    pub fn subject(_: *Core, a: Allocator, call: *const rt_mod.OpCall) !Value {
        if (!std.mem.eql(u8, call.op_name, "Op.Pick")) return .null;
        var obj: ObjectMap = .empty;
        try obj.put(a, "path", .{ .string = "here" });
        return .{ .object = obj };
    }

    /// The last outcome as JSON text, or nothing before the first.
    pub fn viewModel(c: *Core, a: Allocator, _: rt_mod.Frame) !Value {
        var obj: ObjectMap = .empty;
        if (c.last != .null) try obj.put(a, "last", .{ .string = try std.json.Stringify.valueAlloc(a, c.last, .{}) });
        return .{ .object = obj };
    }
};

/// The views shown, as JSON text, for the test thread.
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

    fn onEvent(ctx: ?*anyopaque, event: rt_mod.Event) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        const shown = switch (event) {
            .shown => |s| s,
            .rejected => |rejected| {
                std.debug.print("rejected {s}: {s}\n", .{ rejected.action, rejected.reason });
                return;
            },
            else => return,
        };
        // The view model holds the last outcome as text.
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const last = shown.view_model.object.get("last");
        const model: Value = if (last) |l|
            std.json.parseFromSliceLeaky(Value, arena.allocator(), l.string, .{}) catch @panic("not JSON")
        else
            .null;
        const text = std.json.Stringify.valueAlloc(r.gpa, .{
            .view = shown.view,
            .busy = shown.busy,
            .@"error" = if (shown.@"error") |e| e.name else null,
            .cause = if (shown.@"error") |e| e.cause else null,
            .model = model,
        }, .{}) catch @panic("out of memory");
        r.mutex.lockUncancelable(r.io);
        r.shown.append(r.gpa, text) catch @panic("out of memory");
        r.mutex.unlock(r.io);
        r.changed.broadcast(r.io);
    }

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    /// The next view shown that the core isn't busy in; views before it are skipped.
    fn next(r: *Recorder) ![]const u8 {
        r.mutex.lockUncancelable(r.io);
        defer r.mutex.unlock(r.io);
        while (true) {
            while (r.cursor < r.shown.items.len) {
                const text = r.shown.items[r.cursor];
                r.cursor += 1;
                if (std.mem.indexOf(u8, text, "\"busy\":null") != null) return text;
            }
            try r.changed.waitTimeout(r.io, &r.mutex, timeout);
        }
    }
};

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    picker: Picker = .{},
    echo: Echo = .{},
    grower: Grower = .{},
    recorder: Recorder,
    rt: *uim.Runtime,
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
        f.rt = try uim.Runtime.create(gpa, &g.machine, uim.App.of(&f.core), .{ .check_app = true });
        errdefer f.rt.destroy();
        f.host = try Host.create(gpa, io, f.rt, .{
            .routes = &.{
                .{ .op = t.Op.@"Op.Pick".name, .executor = .typed(t.Op.@"Op.Pick", &f.picker) },
                .{ .op = t.Op.@"Op.Run".name, .executor = .typed(t.Op.@"Op.Run", &f.echo) },
                .{ .op = t.Op.@"Op.Loose".name, .executor = .typed(t.Op.@"Op.Loose", &f.grower) },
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
    fn run(f: *Fixture, action: []const u8, payload: []const u8) ![]const u8 {
        try f.host.send(action, .{ .text = payload }, null);
        return f.recorder.next();
    }
};

test "a typed executor gets its request as a struct and returns a struct" {
    const f = try Fixture.create();
    defer f.destroy();
    try expectEqualStrings(
        "{\"view\":\"Home\",\"busy\":null,\"error\":null,\"cause\":null,\"model\":" ++
            "{\"items\":[{\"name\":\"a\",\"tags\":[\"x\"]},{\"name\":\"b\",\"tags\":[],\"size\":2}]," ++
            "\"total\":6,\"mode\":\"slow\"}}",
        try f.run("pick", "{\"count\":3,\"note\":null,\"mode\":\"very-slow\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\"]},{\"name\":\"b\",\"tags\":[],\"size\":2}]}"),
    );
    // A property that is absent is left out of the result.
    try expectEqualStrings(
        "{\"view\":\"Home\",\"busy\":null,\"error\":null,\"cause\":null,\"model\":{\"items\":[],\"total\":0}}",
        try f.run("pick", "{\"count\":1,\"note\":\"n\"}"),
    );
}

test "a struct goes through a typed executor unchanged" {
    const f = try Fixture.create();
    defer f.destroy();
    const pick = "{\"count\":2,\"ratio\":0.5,\"flag\":false,\"mode\":\"fast\",\"note\":null," ++
        "\"items\":[{\"name\":\"a\",\"tags\":[]}],\"where\":{\"x\":1,\"label\":\"l\"}," ++
        "\"sizes\":[1,2],\"modes\":[\"b\"]}";
    try expectEqualStrings(
        "{\"view\":\"Home\",\"busy\":null,\"error\":null,\"cause\":null,\"model\":" ++ pick ++ "}",
        try f.run("run", pick),
    );
}

test "a typed error carries its data struct; an error without declared data has none" {
    const f = try Fixture.create();
    defer f.destroy();
    try expectEqualStrings(
        "{\"view\":\"Err\",\"busy\":null,\"error\":\"Pick.Conflict\",\"cause\":\"it moved\"," ++
            "\"model\":{\"path\":\"there\"}}",
        try f.run("pick", "{\"count\":1,\"note\":null,\"where\":{\"x\":-1,\"label\":\"there\"}}"),
    );
    try f.host.send("close", .none, null);
    _ = try f.recorder.next();
    try expectEqualStrings(
        "{\"view\":\"Err\",\"busy\":null,\"error\":\"Pick.Gone\",\"cause\":\"nothing to pick\",\"model\":null}",
        try f.run("pick", "{\"count\":1,\"note\":null,\"flag\":true}"),
    );
}

test "the runtime still checks what a type can't hold" {
    const f = try Fixture.create();
    defer f.destroy();
    const shown = try f.run("pick", "{\"count\":1,\"note\":null,\"ratio\":-1}");
    try expect(std.mem.startsWith(u8, shown, "{\"view\":\"Err\",\"busy\":null,\"error\":\"Internal\""));
}

test "a typed executor of a schema without a Zig type works on std.json.Value" {
    const f = try Fixture.create();
    defer f.destroy();
    try expectEqualStrings(
        "{\"view\":\"Home\",\"busy\":null,\"error\":null,\"cause\":null,\"model\":{\"children\":[{}]}}",
        try f.run("loose", "{\"any\":\"x\"}"),
    );
}
