//! The C structs of a machine's types, on the machine in typed.ziggy:
//! values as structs and back, the memory a struct is written into, and a
//! session with a core through the C header that `uim-gen` writes for it,
//! whose operations the shell or an executor runs, and that session running
//! out of memory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const abi = uim.abi;
const cstruct = uim.cstruct;
const rt_mod = uim.runtime;
const g = @import("typed_machine");
/// typed.h, as a C compiler reads it.
const h = @import("typed_h");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const pick_layout = g.machine.operations[@backingInt(g.Operation.@"Op.Pick")].request.?.layout.?;
const result_layout = g.machine.operations[@backingInt(g.Operation.@"Op.Pick")].result.?.layout.?;
const path_layout = g.machine.views[@backingInt(g.View.Detail)].params.?.layout.?;

fn parse(arena: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

// ---- which schemas become structs ----

test "a schema becomes a struct, JSON text or nothing" {
    const machine = &g.machine;
    const home = @backingInt(g.View.Home);
    const detail = @backingInt(g.View.Detail);
    try expectEqual(abi.Slot.none, abi.Slot.params(machine, home));
    try expectEqual(path_layout, abi.Slot.params(machine, detail).@"struct");
    try expectEqual(path_layout, abi.Slot.payload(machine, home, "open").@"struct");
    try expectEqual(pick_layout, abi.Slot.payload(machine, home, "pick").@"struct");
    // The same action has another payload in another view.
    try expect(abi.Slot.payload(machine, detail, "pick").@"struct" != pick_layout);
    try expectEqual(abi.Slot.json, abi.Slot.payload(machine, home, "loose"));
    try expectEqual(abi.Slot.none, abi.Slot.payload(machine, home, "plain"));
    try expectEqual(abi.Slot.none, abi.Slot.payload(machine, home, "close"));
    try expectEqual(abi.Slot.none, abi.Slot.payload(machine, 99, "open"));
    try expectEqual(pick_layout, abi.Slot.request(machine, 0).@"struct");
    try expectEqual(result_layout, abi.Slot.result(machine, 0).@"struct");
    try expectEqual(.{ abi.Slot.json, abi.Slot.json }, .{ abi.Slot.request(machine, 1), abi.Slot.result(machine, 1) });
    try expectEqual(.{ abi.Slot.json, abi.Slot.json }, .{ abi.Slot.request(machine, 2), abi.Slot.result(machine, 2) });
    try expectEqual(pick_layout, abi.Slot.payload(machine, home, "run").@"struct");
}

test "a struct is named as its type" {
    try expectEqual(g.c.Path, @TypeOf(@as(g.c.Path, undefined)));
    try expect(!@hasDecl(g.c, "Tree")); // holds itself
    try expect(!@hasDecl(g.c, "Loose")); // holds a map
    try expect(!@hasDecl(g.c, "State")); // the state never crosses
}

// ---- a value as a struct, and back ----

/// Writes `text` as the struct of `layout`, reads the struct, and returns that as JSON text.
fn thereAndBack(arena: Allocator, layout: *const cstruct.Struct, text: []const u8) ![]const u8 {
    var buffer: cstruct.Buffer = .init(std.testing.allocator);
    defer buffer.deinit();
    const at = try buffer.write(layout, try parse(arena, text));
    buffer.finish();
    return std.json.Stringify.valueAlloc(arena, try cstruct.read(arena, layout, buffer.at(at)), .{});
}

test "values survive the way through a struct" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const same = [_][]const u8{
        // Every property, in the order of the schema.
        "{\"count\":3,\"ratio\":0.5,\"flag\":true,\"mode\":\"very_slow\"," ++
            "\"note\":\"hi \\\"there\\\" \u{00e4}\u{20ac}\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"\",\"tags\":[]}]," ++
            "\"where\":{\"x\":-4,\"label\":\"here\"},\"sizes\":[1,-2,9007199254740993],\"modes\":[\"b\",\"a\"]}",
        // Only what is required.
        "{\"count\":1}",
        // What is present but empty stays present.
        "{\"count\":1,\"flag\":false,\"note\":\"\",\"items\":[],\"where\":{\"x\":0},\"sizes\":[],\"modes\":[]}",
    };
    for (same) |text| try expectEqualStrings(text, try thereAndBack(a, pick_layout, text));

    const result = "{\"items\":[{\"name\":\"a\",\"tags\":[\"x\"]}],\"total\":2,\"mode\":\"slow\"}";
    try expectEqualStrings(result, try thereAndBack(a, result_layout, result));
    try expectEqualStrings("{\"path\":\"a/b\"}", try thereAndBack(a, path_layout, "{\"path\":\"a/b\"}"));
}

test "what a struct can't tell apart or hold" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cases = [_][2][]const u8{
        // A property that is not required and null is left out.
        .{
            "{\"items\":[{\"name\":\"a\",\"tags\":[],\"size\":null}],\"total\":0,\"mode\":null}",
            "{\"items\":[{\"name\":\"a\",\"tags\":[]}],\"total\":0}",
        },
        // A property the schema doesn't name is dropped.
        .{ "{\"items\":[],\"total\":1,\"more\":true}", "{\"items\":[],\"total\":1}" },
        // A number without a fraction is an integer.
        .{ "{\"items\":[],\"total\":3.0}", "{\"items\":[],\"total\":3}" },
        // What doesn't match its schema, which the runtime refuses before, is zero or empty.
        .{ "{\"items\":\"x\",\"mode\":\"fast\"}", "{\"items\":[],\"total\":0,\"mode\":\"fast\"}" },
        .{ "7", "{\"items\":[],\"total\":0}" },
    };
    for (cases) |case| try expectEqualStrings(case[1], try thereAndBack(a, result_layout, case[0]));
    try expectEqualStrings("{\"path\":\"\"}", try thereAndBack(a, path_layout, "{}"));
}

test "a written struct is the extern struct of the schema" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var buffer: cstruct.Buffer = .init(std.testing.allocator);
    defer buffer.deinit();
    const text =
        \\{"count": 3, "ratio": 0.5, "mode": "slow", "note": "hi",
        \\ "items": [{"name": "a", "tags": ["x", "y"], "size": 7}, {"name": "b", "tags": []}],
        \\ "where": {"x": 4}, "modes": ["b", "a"]}
    ;
    // Two values in one buffer: the second moves the memory of the first.
    const first = try buffer.write(path_layout, try parse(arena_state.allocator(), "{\"path\": \"a/b\"}"));
    const second = try buffer.write(pick_layout, try parse(arena_state.allocator(), text));
    buffer.finish();

    const path: *const g.c.Path = @ptrCast(@alignCast(buffer.at(first)));
    try expectEqualStrings("a/b", std.mem.span(path.path));

    const pick: *const g.c.Pick = @ptrCast(@alignCast(buffer.at(second)));
    try expectEqual(3, pick.count);
    try expectEqual(.{ 1, 0.5 }, .{ pick.has_ratio, pick.ratio });
    try expectEqual(0, pick.has_flag);
    try expectEqual(.{ 1, g.c.Speed.slow }, .{ pick.has_mode, pick.mode });
    try expectEqual(1, pick.has_note);
    try expectEqualStrings("hi", std.mem.span(pick.note.?));
    try expectEqual(.{ 1, 2 }, .{ pick.has_items, pick.items_len });
    const items = pick.items.?[0..2];
    try expectEqualStrings("a", std.mem.span(items[0].name));
    try expectEqual(2, items[0].tags_len);
    try expectEqualStrings("x", std.mem.span(items[0].tags.?[0]));
    try expectEqualStrings("y", std.mem.span(items[0].tags.?[1]));
    try expectEqual(.{ 1, 7 }, .{ items[0].has_size, items[0].size });
    try expectEqualStrings("b", std.mem.span(items[1].name));
    try expectEqual(.{ 0, 0 }, .{ items[1].tags_len, items[1].has_size });
    try expectEqual(.{ 1, 4, 0 }, .{ pick.has_where, pick.where.x, pick.where.has_label });
    try expectEqual(.{ 0, 0 }, .{ pick.has_sizes, pick.sizes_len });
    try expectEqual(.{ 1, 2 }, .{ pick.has_modes, pick.modes_len });
    try expectEqual(.{ g.c.Letter.b, g.c.Letter.a }, .{ pick.modes.?[0], pick.modes.?[1] });
}

test "a struct built in Zig is read as its value" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const tags = [_][*:0]const u8{ "x", "y" };
    const items = [_]g.c.Item{
        .{ .name = "a", .tags = &tags, .tags_len = 2, .has_size = 1, .size = 7 },
        .{ .name = "b", .tags = null, .tags_len = 0 },
    };
    const pick: g.c.Pick = .{
        .count = 3,
        .has_mode = 1,
        .mode = .very_slow,
        .has_items = 1,
        .items = &items,
        .items_len = items.len,
    };
    try expectEqualStrings(
        "{\"count\":3,\"mode\":\"very_slow\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]}",
        try std.json.Stringify.valueAlloc(a, try cstruct.read(a, pick_layout, &pick), .{}),
    );

    // What the struct can hold but the type can't, for the type to refuse:
    // an enum out of range stays a number, a NULL string is null.
    var broken: h.t_Pick = std.mem.zeroes(h.t_Pick);
    broken.has_mode = 1;
    broken.mode = 9;
    broken.has_note = 1;
    try expectEqualStrings(
        "{\"count\":0,\"mode\":9,\"note\":null}",
        try std.json.Stringify.valueAlloc(a, try cstruct.read(a, pick_layout, &broken), .{}),
    );
}

// ---- the memory structs are written into ----

const sample =
    \\{"count": 3, "ratio": 0.5, "note": "a note that is longer than the other strings",
    \\ "items": [{"name": "a", "tags": ["x", "y"], "size": 7}, {"name": "b", "tags": ["z"]}],
    \\ "where": {"x": 4, "label": "here"}, "sizes": [1, 2, 3], "modes": ["b"]}
;

test "writing a struct allocates nothing once the buffer has grown" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const value = try parse(arena_state.allocator(), sample);
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var buffer: cstruct.Buffer = .init(counting.allocator());
    defer buffer.deinit();
    _ = try buffer.write(pick_layout, value);
    buffer.finish();
    try expect(counting.allocations > 0);
    const grown = .{ counting.alloc_index, counting.resize_index, counting.deallocations };
    for (0..3) |_| {
        buffer.clear();
        const at = try buffer.write(pick_layout, value);
        buffer.finish();
        const pick: *const g.c.Pick = @ptrCast(@alignCast(buffer.at(at)));
        try expectEqualStrings("here", std.mem.span(pick.where.label.?));
    }
    try expectEqual(grown, .{ counting.alloc_index, counting.resize_index, counting.deallocations });
}

test "writing a struct reports every failed allocation, and the buffer stays usable" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const value = try parse(arena_state.allocator(), sample);
    const small = try parse(arena_state.allocator(), "{\"path\": \"p\"}");
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_index });
        var buffer: cstruct.Buffer = .init(failing.allocator());
        defer buffer.deinit();
        const done = if (buffer.write(pick_layout, value)) |_| true else |e| blk: {
            try expectEqual(error.OutOfMemory, e);
            break :blk false;
        };
        // What the failed write left behind is cleared, pointers included.
        failing.fail_index = std.math.maxInt(usize);
        buffer.clear();
        const at = try buffer.write(path_layout, small);
        buffer.finish();
        const path: *const g.c.Path = @ptrCast(@alignCast(buffer.at(at)));
        try expectEqualStrings("p", std.mem.span(path.path));
        if (done) break;
    }
    try expect(fail_index > 0);
}

fn shownWith(params: Value) rt_mod.Shown {
    return .{
        .view = "Detail",
        .kind = .dialog,
        .params = params,
        .stack = &.{ "Home", "Detail" },
        .@"error" = null,
        .view_model = .null,
        .actions = &.{"close"},
        .busy = null,
        .running = &.{},
        .revision = 2,
    };
}

test "an event with params as a struct: no allocation once grown, and every failed one reported" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const shown = shownWith(try parse(arena_state.allocator(), "{\"path\": \"some/long/path/to/a/file\"}"));
    const view: abi.EventBuffer.View = .{ .id = 1, .params = .{ .@"struct" = path_layout } };

    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var buffer: abi.EventBuffer = .init(counting.allocator());
    defer buffer.deinit();
    _ = try buffer.fill(.{ .shown = &shown }, view);
    const grown = .{ counting.alloc_index, counting.resize_index, counting.deallocations };
    for (0..3) |_| {
        const event = try buffer.fill(.{ .shown = &shown }, view);
        try expectEqual(1, event.shown.?.view_id);
        const params: *const g.c.Path = @ptrCast(@alignCast(event.shown.?.params.?));
        try expectEqualStrings("some/long/path/to/a/file", std.mem.span(params.path));
    }
    try expectEqual(grown, .{ counting.alloc_index, counting.resize_index, counting.deallocations });

    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_index });
        var scarce: abi.EventBuffer = .init(failing.allocator());
        defer scarce.deinit();
        if (scarce.fill(.{ .shown = &shown }, view)) |event| {
            const params: *const g.c.Path = @ptrCast(@alignCast(event.shown.?.params.?));
            try expectEqualStrings("some/long/path/to/a/file", std.mem.span(params.path));
            break;
        } else |e| try expectEqual(error.OutOfMemory, e);
        try expectEqual(abi.EventType.finished, (try scarce.fill(.finished, .{})).type);
    }
    try expect(fail_index > 1);
}

// ---- the header ----

fn expectSameLayout(comptime Zig: type, comptime C: type) !void {
    try expectEqual(@sizeOf(Zig), @sizeOf(C));
    try expectEqual(@alignOf(Zig), @alignOf(C));
    const fields = @typeInfo(Zig).@"struct".field_names;
    try expectEqual(fields.len, @typeInfo(C).@"struct".field_names.len);
    inline for (fields) |field| try expectEqual(@offsetOf(Zig, field), @offsetOf(C, field));
}

test "the header lays out every struct as Zig does" {
    inline for (comptime std.meta.declarations(g.c)) |name| {
        const declared = @field(g.c, name);
        if (@typeInfo(declared) == .@"struct") try expectSameLayout(declared, @field(h, "t_" ++ name));
    }
    try expectSameLayout(abi.Event, h.t_event);
    try expectSameLayout(abi.Shown, h.t_shown);
    try expectSameLayout(abi.ErrorInfo, h.t_error_info);
    try expectSameLayout(abi.Running, h.t_running);
    try expectSameLayout(abi.Rejected, h.t_rejected);
    try expectSameLayout(abi.Failed, h.t_failed);
    try expectSameLayout(abi.Outcome, h.t_outcome);
    try expectSameLayout(abi.OpError, h.t_op_error);
}

test "the header numbers views, operations and enums as the machine does" {
    try expectEqual(@backingInt(g.View.Home), h.T_VIEW_Home);
    try expectEqual(@backingInt(g.View.Detail), h.T_VIEW_Detail);
    try expectEqual(@backingInt(g.View.Err), h.T_VIEW_Err);
    try expectEqual(@backingInt(g.Operation.@"Op.Pick"), h.T_OP_Op_Pick);
    try expectEqual(@backingInt(g.Operation.@"Op.Loose"), h.T_OP_Op_Loose);
    try expectEqual(@backingInt(g.Operation.@"Op.Plain"), h.T_OP_Op_Plain);
    try expectEqual(@backingInt(g.Operation.@"Op.Run"), h.T_OP_Op_Run);
    try expectEqual(@backingInt(g.c.Speed.very_slow), h.T_Speed_very_slow);
    try expectEqual(@backingInt(g.c.Pace.slow), h.T_Pace_slow);
    try expectEqual(@backingInt(abi.EventType.failed), h.T_EVENT_FAILED);
    try expectEqual(@backingInt(abi.Kind.menu), h.T_KIND_MENU);
    try expectEqual(@backingInt(abi.Mode.concurrent), h.T_MODE_CONCURRENT);
    try expectEqual(abi.error_undeclared, h.T_ERROR_UNDECLARED);
    try expectEqualStrings("Pick.Conflict", g.machine.error_data[h.T_ERROR_Pick_Conflict - 1].name);
    try expectEqualStrings("Pick.Odd", g.machine.error_data[h.T_ERROR_Pick_Odd - 1].name);
    inline for (abi.function_names) |name| try expect(@hasDecl(h, "t_" ++ name));
}

// ---- a session through the header ----

/// The app core: an operation requests what its action was sent with, and
/// the view model is the last outcome.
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

    /// The items `item<n>` from `offset` on, each with the tag `t`.
    pub fn slice(_: *Core, a: Allocator, _: rt_mod.Frame, _: []const u8, offset: usize, limit: usize) !Value {
        var items: std.json.Array = .init(a);
        for (offset..offset + limit) |n| {
            var tags: std.json.Array = .init(a);
            try tags.append(.{ .string = "t" });
            var item: ObjectMap = .empty;
            try item.put(a, "name", .{ .string = try a.print("item{d}", .{n}) });
            try item.put(a, "tags", .{ .array = tags });
            if (n % 2 == 0) try item.put(a, "size", .{ .integer = @intCast(n) });
            try items.append(.{ .object = item });
        }
        return .{ .array = items };
    }

    pub fn onExternal(c: *Core, _: []const u8, data: Value) !void {
        c.last = try uim.json.clone(c.arena, data);
    }

    pub fn edit(c: *Core, _: []const u8, fields: Value) !void {
        c.last = try uim.json.clone(c.arena, fields);
    }
};

/// Runs `Op.Run`: its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, job: *uim.host.Job) !rt_mod.Outcome {
        return .{ .result = try uim.json.clone(job.arena, job.payload) };
    }
};

const Project = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    echo: Echo,
    table: [1]uim.host.Route,

    pub const machine = &g.machine;

    pub fn allocator() Allocator {
        return core_memory.allocator();
    }

    pub fn create(gpa: Allocator, _: Io) !*Project {
        const p = try gpa.create(Project);
        p.arena = .init(gpa);
        p.core = .{ .arena = p.arena.allocator() };
        p.echo = .{};
        p.table = .{.{ .op = "Op.Run", .executor = .of(&p.echo) }};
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

comptime {
    abi.exportAll(Project, "t");
}

/// The allocator of every core: the testing allocator, which fails from an
/// allocation on once `failAfter` says so. The core thread and the caller's
/// allocate at once, so a mutex guards it.
var core_memory: Scarce = .{};

const Scarce = struct {
    mutex: Io.Mutex = .init,
    failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{}),

    fn allocator(s: *Scarce) Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    /// Allocations fail from the `count`th one from now on; null: none fails.
    fn failAfter(s: *Scarce, count: ?usize) void {
        s.mutex.lockUncancelable(std.testing.io);
        defer s.mutex.unlock(std.testing.io);
        s.failing.fail_index = if (count) |n| s.failing.alloc_index + n else std.math.maxInt(usize);
        s.failing.has_induced_failure = false;
    }

    fn failed(s: *Scarce) bool {
        s.mutex.lockUncancelable(std.testing.io);
        defer s.mutex.unlock(std.testing.io);
        return s.failing.has_induced_failure;
    }

    fn locked(p: *anyopaque) Allocator {
        const s: *Scarce = @ptrCast(@alignCast(p));
        s.mutex.lockUncancelable(std.testing.io);
        return s.failing.allocator();
    }

    fn unlock(p: *anyopaque) void {
        const s: *Scarce = @ptrCast(@alignCast(p));
        s.mutex.unlock(std.testing.io);
    }

    fn alloc(p: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        defer unlock(p);
        return locked(p).rawAlloc(len, alignment, ret);
    }

    fn resize(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        defer unlock(p);
        return locked(p).rawResize(memory, alignment, len, ret);
    }

    fn remap(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        defer unlock(p);
        return locked(p).rawRemap(memory, alignment, len, ret);
    }

    fn free(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        defer unlock(p);
        locked(p).rawFree(memory, alignment, ret);
    }
};

/// What the callbacks were handed, as lines of text, for the test thread.
const Log = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    lines: std.ArrayList([]const u8) = .empty,
    /// Lines before this one were returned by `next`.
    cursor: usize = 0,
    /// The id of the last effect.
    request: u64 = 0,

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    fn deinit(log: *Log) void {
        for (log.lines.items) |line| log.gpa.free(line);
        log.lines.deinit(log.gpa);
        log.* = undefined;
    }

    fn add(log: *Log, out: *Io.Writer.Allocating, request: ?u64) void {
        const line = out.toOwnedSlice() catch @panic("out of memory");
        log.mutex.lockUncancelable(log.io);
        log.lines.append(log.gpa, line) catch @panic("out of memory");
        if (request) |id| log.request = id;
        log.mutex.unlock(log.io);
        log.changed.broadcast(log.io);
    }

    /// The next line, once the callbacks have written it.
    fn next(log: *Log) ![]const u8 {
        log.mutex.lockUncancelable(log.io);
        defer log.mutex.unlock(log.io);
        while (log.cursor == log.lines.items.len) try log.changed.waitTimeout(log.io, &log.mutex, timeout);
        log.cursor += 1;
        return log.lines.items[log.cursor - 1];
    }

    fn onEvent(ctx: ?*anyopaque, event: [*c]const h.t_event) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        var out: Io.Writer.Allocating = .init(log.gpa);
        describeEvent(&out.writer, event) catch @panic("out of memory");
        log.add(&out, null);
    }

    fn onEffect(
        ctx: ?*anyopaque,
        request_id: u64,
        op_id: u32,
        op: [*c]const u8,
        payload: ?*const anyopaque,
        subject: ?*const anyopaque,
    ) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        var out: Io.Writer.Allocating = .init(log.gpa);
        const w = &out.writer;
        (blk: {
            w.print("effect {s} subject=", .{op}) catch |e| break :blk e;
            if (op_id == h.T_OP_Op_Pick) {
                const path: *const h.t_Path = @ptrCast(@alignCast(subject.?));
                w.print("(path={s}) ", .{path.path}) catch |e| break :blk e;
            } else w.writeAll(if (subject == null) "NULL " else "? ") catch |e| break :blk e;
            switch (op_id) {
                h.T_OP_Op_Pick => describePick(w, @ptrCast(@alignCast(payload.?))) catch |e| break :blk e,
                h.T_OP_Op_Loose, h.T_OP_Op_Plain => {
                    const text: [*:0]const u8 = @ptrCast(payload.?);
                    w.print("json={s}", .{text}) catch |e| break :blk e;
                },
                else => @panic("an operation the machine doesn't have"),
            }
        }) catch @panic("out of memory");
        log.add(&out, request_id);
    }
};

fn describeEvent(w: *Io.Writer, event: *const h.t_event) Io.Writer.Error!void {
    switch (event.type) {
        h.T_EVENT_SHOWN => {
            const shown: *const h.t_shown = event.shown;
            try w.print("shown {s} revision={d} busy={s} params=", .{
                shown.view, shown.revision, if (shown.busy) |op| std.mem.span(op) else "-",
            });
            switch (shown.view_id) {
                h.T_VIEW_Detail => {
                    const params: *const h.t_Path = @ptrCast(@alignCast(shown.params.?));
                    try w.print("(path={s})", .{params.path});
                },
                h.T_VIEW_Home, h.T_VIEW_Err => try w.writeAll(if (shown.params == null) "NULL" else "?"),
                else => @panic("a view the machine doesn't have"),
            }
            if (shown.@"error") |e| try w.print(" error={s}:{s}", .{ e.*.name, e.*.cause });
            // Every view's view model is a Model.
            const model: *const h.t_Model = @ptrCast(@alignCast(shown.view_model.?));
            try w.print(" model={s}", .{if (model.has_last != 0) std.mem.span(model.last) else "null"});
        },
        h.T_EVENT_REJECTED => try w.print("rejected {s}: {s}", .{ event.rejected.*.action, event.rejected.*.reason }),
        h.T_EVENT_FINISHED => try w.writeAll("finished"),
        h.T_EVENT_FAILED => try w.print("failed {s}: {s}", .{ event.failed.*.@"error", event.failed.*.cause }),
        else => @panic("an event the ABI doesn't have"),
    }
}

fn describePick(w: *Io.Writer, pick: *const h.t_Pick) Io.Writer.Error!void {
    try w.print("count={d}", .{pick.count});
    if (pick.has_ratio != 0) try w.print(" ratio={d}", .{pick.ratio});
    if (pick.has_flag != 0) try w.print(" flag={d}", .{pick.flag});
    if (pick.has_mode != 0) try w.print(" mode={d}", .{pick.mode});
    if (pick.has_note != 0) try w.print(" note={s}", .{pick.note});
    if (pick.has_items != 0) {
        try w.writeAll(" items=");
        for (0..pick.items_len) |i| {
            const item = pick.items[i];
            try w.print("[{s}", .{item.name});
            for (0..item.tags_len) |t| try w.print(" #{s}", .{item.tags[t]});
            if (item.has_size != 0) try w.print(" size={d}", .{item.size});
            try w.writeAll("]");
        }
    }
    if (pick.has_where != 0) {
        try w.print(" where={d}", .{pick.where.x});
        if (pick.where.has_label != 0) try w.print(",{s}", .{pick.where.label});
    }
    if (pick.has_sizes != 0) {
        try w.writeAll(" sizes=");
        for (0..pick.sizes_len) |i| try w.print("{d},", .{pick.sizes[i]});
    }
    if (pick.has_modes != 0) {
        try w.writeAll(" modes=");
        for (0..pick.modes_len) |i| try w.print("{d},", .{pick.modes[i]});
    }
}

test "a session through the C header: structs in, structs out" {
    const gpa = std.testing.allocator;
    var log: Log = .{ .gpa = gpa, .io = std.testing.io };
    defer log.deinit();
    const core = h.t_create(Log.onEvent, Log.onEffect, &log).?;
    defer h.t_destroy(core);

    h.t_start(core);
    try expectEqualStrings("shown Home revision=1 busy=- params=NULL model=null", try log.next());

    // A payload as a struct becomes the params of the view, as a struct. It
    // is copied before the call returns.
    const text = try gpa.dupeSentinel(u8, "docs/a b.md", 0);
    var open: h.t_Path = .{ .path = text.ptr };
    h.t_send(core, 1, h.T_VIEW_Home, "open", &open);
    @memset(text, 'x');
    gpa.free(text);
    open.path = null;
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=docs/a b.md) model=null", try log.next());

    // The same action has another payload in this view.
    h.t_send(core, 2, h.T_VIEW_Detail, "pick", &h.t_Sure{ .sure = 1 });
    try expectEqualStrings("shown Home revision=3 busy=- params=NULL model=null", try log.next());

    // Every kind of field, on its way to the shell as the payload of an effect.
    const tags = [_][*c]const u8{ "x", "y" };
    const items = [_]h.t_Item{
        .{ .name = "a", .tags = &tags, .tags_len = 2, .has_size = 1, .size = 7 },
        .{ .name = "b", .tags = null, .tags_len = 0, .has_size = 0, .size = 0 },
    };
    const sizes = [_]i64{ 1, -2 };
    const modes = [_]h.t_Letter{ h.T_Letter_b, h.T_Letter_a };
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 3;
    pick.has_ratio = 1;
    pick.ratio = 0.5;
    pick.has_flag = 1;
    pick.flag = 1;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_very_slow;
    pick.has_note = 1;
    pick.note = "hi";
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    pick.has_where = 1;
    pick.where = .{ .x = 4, .has_label = 1, .label = "here" };
    pick.has_sizes = 1;
    pick.sizes = &sizes;
    pick.sizes_len = sizes.len;
    pick.has_modes = 1;
    pick.modes = &modes;
    pick.modes_len = modes.len;
    h.t_send(core, 3, h.T_VIEW_Home, "pick", &pick);
    try expectEqualStrings(
        "effect Op.Pick subject=(path=here) count=3 ratio=0.5 flag=1 mode=2 note=hi items=[a #x #y size=7][b] " ++
            "where=4,here sizes=1,-2, modes=1,0,",
        try log.next(),
    );
    try expectEqualStrings("shown Home revision=3 busy=Op.Pick params=NULL model=null", try log.next());

    // The result as a struct.
    const found = [_]h.t_Item{.{ .name = "c", .tags = &tags, .tags_len = 1, .has_size = 0, .size = 0 }};
    const result: h.t_Found = .{
        .items = &found,
        .items_len = 1,
        .total = 12,
        .has_mode = 1,
        .mode = h.T_Pace_slow,
    };
    h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = null, .result = &result });
    try expectEqualStrings(
        "shown Home revision=3 busy=- params=NULL " ++
            "model={\"items\":[{\"name\":\"c\",\"tags\":[\"x\"]}],\"total\":12,\"mode\":\"slow\"}",
        try log.next(),
    );

    // A struct is checked against its type like JSON text: a NULL string is no string.
    const nameless = [_]h.t_Item{.{ .name = null, .tags = null, .tags_len = 0, .has_size = 0, .size = 0 }};
    pick.items = &nameless;
    pick.items_len = nameless.len;
    h.t_send(core, 3, h.T_VIEW_Home, "pick", &pick);
    const nameless_pick = "rejected pick: invalid payload: payload.items[0].name: expected";
    try expect(std.mem.startsWith(u8, try log.next(), nameless_pick));
    pick.items = &items;
    pick.items_len = items.len;
    pick.count = 1;
    pick.mode = 3;
    h.t_send(core, 3, h.T_VIEW_Home, "pick", &pick);
    const out_of_range = "payload.mode: must be one of [\"fast\",\"slow\",\"very_slow\"]";
    try expect(std.mem.indexOf(u8, try log.next(), out_of_range) != null);
    h.t_send(core, 3, h.T_VIEW_Home, "open", null);
    try expectEqualStrings("rejected open: invalid payload: payload: missing \"path\"", try log.next());
    h.t_send(core, 3, h.T_VIEW_Detail, "pick", &h.t_Sure{ .sure = 1 });
    try expectEqualStrings("rejected pick: sent for another view than the one shown", try log.next());

    // A result that doesn't match its schema fails the effect; so does an error.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    h.t_send(core, 3, h.T_VIEW_Home, "pick", &pick);
    try expectEqualStrings("effect Op.Pick subject=(path=here) count=1", try log.next());
    _ = try log.next();
    h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = null, .result = null });
    try expect(std.mem.startsWith(
        u8,
        try log.next(),
        "shown Err revision=4 busy=- params=NULL error=Internal:Op.Pick result does not match its schema",
    ));
    h.t_send(core, 4, h.T_VIEW_Err, "close", null);
    _ = try log.next();
    h.t_send(core, 5, h.T_VIEW_Home, "pick", &pick);
    _ = try log.next();
    _ = try log.next();
    const failure: h.t_op_error = .{ .name = "Pick.Failed", .cause = "no luck", .data = "{\"tried\": 2}" };
    h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = &failure, .result = null });
    try expectEqualStrings(
        "shown Err revision=6 busy=- params=NULL error=Pick.Failed:no luck model={\"tried\":2}",
        try log.next(),
    );
    h.t_send(core, 6, h.T_VIEW_Err, "close", null);
    _ = try log.next();

    // A schema without a struct: JSON text, in and out.
    h.t_send(core, 7, h.T_VIEW_Home, "loose", "{\"value\": \"thing\"}");
    try expectEqualStrings("effect Op.Loose subject=NULL json={\"value\":\"thing\"}", try log.next());
    _ = try log.next();
    h.t_resolve(core, log.request, h.T_OP_Op_Loose, &h.t_outcome{ .@"error" = null, .result = "{\"children\": [{}]}" });
    try expectEqualStrings("shown Home revision=7 busy=- params=NULL model={\"children\":[{}]}", try log.next());

    // No schema: no payload to send, and JSON text for the effect.
    h.t_send(core, 7, h.T_VIEW_Home, "plain", null);
    try expectEqualStrings("effect Op.Plain subject=NULL json={}", try log.next());
    _ = try log.next();
    h.t_resolve(core, log.request, h.T_OP_Op_Plain, &h.t_outcome{ .@"error" = null, .result = null });
    try expectEqualStrings("shown Home revision=7 busy=- params=NULL model=null", try log.next());

    // A payload as a struct, for an operation an executor runs: the executor
    // gets it as a value, and no effect reaches the shell.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 2;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_slow;
    pick.has_note = 1;
    pick.note = "run";
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    pick.has_where = 1;
    pick.where = .{ .x = -1, .has_label = 0, .label = null };
    pick.has_modes = 1;
    pick.modes = &modes;
    pick.modes_len = modes.len;
    h.t_send(core, 7, h.T_VIEW_Home, "run", &pick);
    try expectEqualStrings("shown Home revision=7 busy=Op.Run params=NULL model=null", try log.next());
    try expectEqualStrings(
        "shown Home revision=7 busy=- params=NULL model={\"count\":2,\"mode\":\"slow\",\"note\":\"run\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]," ++
            "\"where\":{\"x\":-1},\"modes\":[\"b\",\"a\"]}",
        try log.next(),
    );
    // It is checked against its type before the executor runs.
    pick.has_items = 1;
    pick.items = &nameless;
    pick.items_len = nameless.len;
    h.t_send(core, 7, h.T_VIEW_Home, "run", &pick);
    const nameless_run = "rejected run: invalid payload: payload.items[0].name: expected";
    try expect(std.mem.startsWith(u8, try log.next(), nameless_run));

    // The data of an error whose name the machine declares crosses as its
    // struct, or as JSON text if its type has none. The error id says which.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    var revision: u64 = 7;
    const conflict: h.t_Path = .{ .path = "a.txt" };
    const empty: h.t_Path = .{ .path = null };
    const cases = [_]struct { failure: h.t_op_error, shown: []const u8 }{
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_Pick_Conflict, .data = &conflict },
            .shown = "error=Pick.Conflict: model={\"path\":\"a.txt\"}",
        },
        .{
            .failure = .{ .name = "Pick.Odd", .error_id = h.T_ERROR_Pick_Odd, .data = "\"odder\"" },
            .shown = "error=Pick.Odd: model=\"odder\"",
        },
        // It is checked against its type like a result.
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_Pick_Conflict, .data = &empty },
            .shown = "error=Internal:Op.Pick Pick.Conflict: its data does not match its schema",
        },
        // An error id that isn't the one of the name fails the effect.
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_UNDECLARED, .data = "{}" },
            .shown = "error=Internal:resolved with an error id that isn't its name's",
        },
        .{
            .failure = .{ .name = "Pick.Failed", .error_id = h.T_ERROR_Pick_Odd, .data = "\"odd\"" },
            .shown = "error=Internal:resolved with an error id that isn't its name's",
        },
    };
    for (cases) |case| {
        h.t_send(core, revision, h.T_VIEW_Home, "pick", &pick);
        try expectEqualStrings("effect Op.Pick subject=(path=here) count=1", try log.next());
        _ = try log.next();
        h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = &case.failure, .result = null });
        const err_shown = try log.next();
        const prefix = try log.gpa.print("shown Err revision={d} busy=- params=NULL ", .{revision + 1});
        defer log.gpa.free(prefix);
        try expect(std.mem.startsWith(u8, err_shown, prefix));
        try expect(std.mem.startsWith(u8, err_shown[prefix.len..], case.shown));
        h.t_send(core, revision + 1, h.T_VIEW_Err, "close", null);
        _ = try log.next();
        revision += 2;
    }

    h.t_send(core, revision, h.T_VIEW_Home, "quit", null);
    try expectEqualStrings("finished", try log.next());
}

test "a view model, the items of a list, a notification and the fields of a form as structs" {
    const gpa = std.testing.allocator;
    var log: Log = .{ .gpa = gpa, .io = std.testing.io };
    defer log.deinit();
    const core = h.t_create(Log.onEvent, Log.onEffect, &log).?;
    defer h.t_destroy(core);
    h.t_start(core);
    try expectEqualStrings("shown Home revision=1 busy=- params=NULL model=null", try log.next());

    // A window of items, as structs one after another.
    const window: *h.t_window = h.t_slice(core, 1, "items", 3, 2);
    defer h.t_free(core, window);
    try expectEqual(2, window.items_len);
    const items: [*]const h.t_Item = @ptrCast(@alignCast(window.items.?));
    try expectEqualStrings("item3", std.mem.span(items[0].name));
    try expectEqual(0, items[0].has_size);
    try expectEqualStrings("t", std.mem.span(items[0].tags[0]));
    try expectEqualStrings("item4", std.mem.span(items[1].name));
    try expectEqual(.{ 1, 4 }, .{ items[1].has_size, items[1].size });
    const empty: *h.t_window = h.t_slice(core, 1, "items", 0, 0);
    try expectEqual(.{ 0, null }, .{ empty.items_len, empty.items });
    h.t_free(core, empty);
    try expect(h.t_slice(core, 1, "nope", 0, 1) == null);
    try expect(h.t_slice(core, 9, "items", 0, 1) == null); // stale

    // The data of a notification, as the struct of its kind.
    h.t_notify(core, "moved", &h.t_Path{ .path = "b.txt" });
    try expectEqualStrings("shown Home revision=1 busy=- params=NULL model={\"path\":\"b.txt\"}", try log.next());
    h.t_notify(core, "moved", &h.t_Path{ .path = null });
    try expect(std.mem.startsWith(u8, try log.next(), "rejected notify:moved: invalid data: data.path"));
    h.t_notify(core, "nobody", null);
    try expectEqualStrings("rejected notify:nobody: the machine declares no such notification", try log.next());

    // The fields of an edit, as the struct of the form.
    h.t_send(core, 1, h.T_VIEW_Home, "open", &h.t_Path{ .path = "a" });
    _ = try log.next();
    h.t_edit(core, 2, "Rename", &h.t_RenameFields{ .has_name = 1, .name = "c.txt", .has_keep = 0, .keep = 0 });
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=a) model={\"name\":\"c.txt\"}", try log.next());
    h.t_edit(core, 2, "Rename", &h.t_RenameFields{ .has_name = 0, .name = null, .has_keep = 1, .keep = 1 });
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=a) model={\"keep\":true}", try log.next());
    h.t_edit(core, 2, "Other", null);
    try expectEqualStrings("rejected edit:Other: no open view has the form Other", try log.next());
}

/// Marks the event for running out of memory that needs no memory.
fn onEventMarkingStatic(ctx: ?*anyopaque, event: [*c]const h.t_event) callconv(.c) void {
    const log: *Log = @ptrCast(@alignCast(ctx.?));
    if (@intFromPtr(event) == @intFromPtr(&abi.out_of_memory_event)) {
        var out: Io.Writer.Allocating = .init(log.gpa);
        out.writer.writeAll("static ") catch @panic("out of memory");
        describeEvent(&out.writer, event) catch @panic("out of memory");
        log.add(&out, null);
    } else Log.onEvent(ctx, event);
}

test "a session that runs out of memory ends in one failed event, built or static" {
    const gpa = std.testing.allocator;
    const full = [_][]const u8{
        "shown Home revision=1 busy=- params=NULL model=null",
        "shown Detail revision=2 busy=- params=(path=a/b) model=null",
        "shown Home revision=3 busy=- params=NULL model=null",
        "finished",
    };
    const out_of_memory = "failed OutOfMemory: the host ran out of memory";
    var built: usize = 0;
    var static: usize = 0;
    var after: usize = 0;
    while (true) : (after += 1) {
        var log: Log = .{ .gpa = gpa, .io = std.testing.io };
        defer log.deinit();
        const core = h.t_create(onEventMarkingStatic, Log.onEffect, &log).?;
        core_memory.failAfter(after);
        defer core_memory.failAfter(null);
        // Queued at once: the revisions are those the session shows.
        h.t_start(core);
        h.t_send(core, 1, h.T_VIEW_Home, "open", &h.t_Path{ .path = "a/b" });
        h.t_send(core, 2, h.T_VIEW_Detail, "close", null);
        h.t_send(core, 3, h.T_VIEW_Home, "quit", null);
        // A core that lost a message says so before it stops; `destroy` would
        // drop what is queued after it.
        while (true) {
            const line = try log.next();
            if (std.mem.endsWith(u8, line, out_of_memory)) break;
            if (std.mem.eql(u8, line, "finished") and !core_memory.failed()) break;
        }
        h.t_destroy(core);

        const lines = log.lines.items;
        if (!core_memory.failed()) {
            try expectEqual(full.len, lines.len);
            for (full, lines) |want, line| try expectEqualStrings(want, line);
            break;
        }
        // Events may be lost on the way, but those that come are in order,
        // and the last says the core ran out of memory.
        try expect(lines.len > 0);
        const last = lines[lines.len - 1];
        if (std.mem.eql(u8, last, "static " ++ out_of_memory)) {
            static += 1;
        } else {
            try expectEqualStrings(out_of_memory, last);
            built += 1;
        }
        var next: usize = 0;
        for (lines[0 .. lines.len - 1]) |line| {
            while (next < full.len and !std.mem.eql(u8, full[next], line)) next += 1;
            try expect(next < full.len);
            next += 1;
        }
    }
    try expect(built > 0);
    try expect(static > 0);
}
