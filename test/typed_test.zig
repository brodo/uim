//! The C structs of a machine's types, on the machine in typed.ziggy: a
//! value as its struct and back, and a session with a core through the C
//! header that `uim-gen` writes for it, whose operations the shell or an
//! executor runs, and that session running out of memory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const abi = uim.abi;
const cabi = uim.cabi;
const g = @import("typed_machine");
const t = g.types;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
/// typed.h, as a C compiler reads it.
const h = @import("typed_h");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

// ---- a value as a struct, and back ----

test "every struct of the types file has a C struct of its name" {
    try expectEqual(g.c.Path, t.Path.C);
    try expectEqual(g.c.Tree, t.Tree.C); // holds itself in a list
    try expectEqual(g.c.Chain, t.Chain.C); // holds itself
    try expectEqual(g.c.Loose, t.Loose.C); // holds a map
    try expectEqual(g.c.State, t.State.C); // never crosses, so the header leaves it out
    try expect(!@hasDecl(h, "t_State"));
    try expectEqual(?*const g.c.Chain, @FieldType(g.c.Chain, "next"));
    try expectEqual(?[*]const cabi.Entry(?[*:0]const u8), @FieldType(g.c.Loose, "labels"));
}

const sample: t.Pick = .{
    .count = 3,
    .ratio = 0.5,
    .mode = .slow,
    .note = "hi \"there\" \u{00e4}\u{20ac}",
    .items = &.{ .{ .name = "a", .tags = &.{ "x", "y" }, .size = 7 }, .{ .name = "b", .tags = &.{} } },
    .where = .{ .x = 4 },
    .modes = &.{ .b, .a },
};

test "a written struct is the extern struct of the type" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const pick = try cabi.write(arena_state.allocator(), sample);
    try expectEqual(g.c.Pick, @TypeOf(pick));
    try expectEqual(3, pick.count);
    try expectEqual(.{ 1, 0.5 }, .{ pick.has_ratio, pick.ratio });
    try expectEqual(0, pick.has_flag);
    try expectEqual(.{ 1, @as(u32, h.T_Speed_slow) }, .{ pick.has_mode, pick.mode });
    try expectEqual(1, pick.has_note);
    try expectEqualStrings(sample.note.?, std.mem.span(pick.note.?));
    try expectEqual(.{ 1, 2 }, .{ pick.has_items, pick.items_len });
    const items = pick.items.?[0..2];
    try expectEqualStrings("a", std.mem.span(items[0].name.?));
    try expectEqual(2, items[0].tags_len);
    try expectEqualStrings("x", std.mem.span(items[0].tags.?[0].?));
    try expectEqualStrings("y", std.mem.span(items[0].tags.?[1].?));
    try expectEqual(.{ 1, 7 }, .{ items[0].has_size, items[0].size });
    try expectEqualStrings("b", std.mem.span(items[1].name.?));
    try expectEqual(.{ 0, null, 0 }, .{ items[1].tags_len, items[1].tags, items[1].has_size });
    try expectEqual(.{ 1, 4, 0 }, .{ pick.has_where, pick.where.x, pick.where.has_label });
    try expectEqual(.{ 0, 0 }, .{ pick.has_sizes, pick.sizes_len });
    try expectEqual(.{ 1, 2 }, .{ pick.has_modes, pick.modes_len });
    try expectEqual(.{ @as(u32, h.T_Letter_b), @as(u32, h.T_Letter_a) }, .{ pick.modes.?[0], pick.modes.?[1] });
}

/// `x` as JSON text, without what is absent.
fn text(a: Allocator, x: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, x, .{ .emit_null_optional_fields = false });
}

test "values survive the way through a struct" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const picks = [_]t.Pick{
        sample,
        // Only what is required.
        .{ .count = 1 },
        // What is present but empty stays present.
        .{ .count = 1, .flag = false, .note = "", .items = &.{}, .where = .{ .x = 0 }, .sizes = &.{}, .modes = &.{} },
        .{ .count = 1, .sizes = &.{ 1, -2, 9007199254740993 } },
    };
    for (picks) |pick| {
        const back = try cabi.read(t.Pick, a, &try cabi.write(a, pick), &why);
        try expectEqualStrings(try text(a, pick), try text(a, back));
    }
    const labels: []const uim.machine.Entry([]const u8) = &.{
        .{ .key = "a", .value = "1" },
        .{ .key = "b", .value = "" },
    };
    const loose: t.Loose = .{ .value = "v", .labels = labels };
    try expectEqualStrings(try text(a, loose), try text(a, try cabi.read(t.Loose, a, &try cabi.write(a, loose), &why)));
    const tree: t.Tree = .{ .children = &.{ .{}, .{ .children = &.{.{}} } } };
    try expectEqualStrings(try text(a, tree), try text(a, try cabi.read(t.Tree, a, &try cabi.write(a, tree), &why)));
    const chain: t.Chain = .{ .name = "a", .next = &.{ .name = "b", .next = &.{ .name = "c" } } };
    const held = try cabi.write(a, chain);
    try expectEqualStrings("c", std.mem.span(held.next.?.next.?.name.?));
    try expectEqualStrings(
        "{\"name\":\"a\",\"next\":{\"name\":\"b\",\"next\":{\"name\":\"c\"}}}",
        try text(a, try cabi.read(t.Chain, a, &held, &why)),
    );
}

test "a struct built in C is read as its value, or refused" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const tags = [_][*c]const u8{ "x", "y" };
    const items = [_]h.t_Item{
        .{ .name = "a", .tags = &tags, .tags_len = 2, .has_size = 1, .size = 7 },
        .{ .name = "b", .tags = null, .tags_len = 0, .has_size = 0, .size = 0 },
    };
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 3;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_very_slow;
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    try expectEqualStrings(
        "{\"count\":3,\"mode\":\"very_slow\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]}",
        try text(a, try cabi.read(t.Pick, a, @ptrCast(&pick), &why)),
    );

    // What the struct can hold but the type can't.
    pick.mode = 9;
    try expectEqual(error.Invalid, cabi.read(t.Pick, a, @ptrCast(&pick), &why));
    try expectEqualStrings("Pick.mode is not a case of Speed", why);
    pick.has_mode = 0;
    pick.has_note = 1;
    try expectEqual(error.Invalid, cabi.read(t.Pick, a, @ptrCast(&pick), &why));
    try expectEqualStrings("Pick.note is NULL", why);
}

fn shownWith(path: []const u8) Rt.Shown {
    return .{
        .view = .Detail,
        .kind = .dialog,
        .params = .{ .Detail = .{ .path = path } },
        .stack = &.{ .Home, .Detail },
        .@"error" = null,
        .view_model = .{ .Detail = .{} },
        .actions = &.{.close},
        .busy = null,
        .running = &.{},
        .revision = 2,
    };
}

test "an event with params as a struct: no allocation once grown, and every failed one reported" {
    const shown = shownWith("some/long/path/to/a/file");
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var buffer: abi.EventBuffer(g) = .init(counting.allocator());
    defer buffer.deinit();
    // The buffer's memory becomes one piece on the fill after it grew.
    for (0..2) |_| _ = try buffer.fill(.{ .shown = &shown });
    const grown = .{ counting.alloc_index, counting.resize_index, counting.deallocations };
    for (0..3) |_| {
        const event = try buffer.fill(.{ .shown = &shown });
        try expectEqual(1, event.shown.?.view_id);
        const params: *const g.c.Path = @ptrCast(@alignCast(event.shown.?.params.?));
        try expectEqualStrings("some/long/path/to/a/file", std.mem.span(params.path.?));
    }
    try expectEqual(grown, .{ counting.alloc_index, counting.resize_index, counting.deallocations });

    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{ .fail_index = fail_index });
        var scarce: abi.EventBuffer(g) = .init(failing.allocator());
        defer scarce.deinit();
        if (scarce.fill(.{ .shown = &shown })) |event| {
            const params: *const g.c.Path = @ptrCast(@alignCast(event.shown.?.params.?));
            try expectEqualStrings("some/long/path/to/a/file", std.mem.span(params.path.?));
            break;
        } else |e| try expectEqual(error.OutOfMemory, e);
        try expectEqual(abi.EventType.finished, (try scarce.fill(.finished)).type);
    }
    try expect(fail_index > 0);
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
    comptime var declared = 0;
    inline for (comptime std.meta.declarations(g.c)) |name| {
        // The header leaves out what no value of the ABI uses.
        if (@hasDecl(h, "t_" ++ name)) {
            try expectSameLayout(@field(g.c, name), @field(h, "t_" ++ name));
            declared += 1;
        }
    }
    try expectEqual(11, declared);
    try expectSameLayout(cabi.Entry(?[*:0]const u8), h.t_bytes_entry);
    try expectSameLayout(abi.Event, h.t_event);
    try expectSameLayout(abi.Shown, h.t_shown);
    try expectSameLayout(abi.ErrorInfo, h.t_error_info);
    try expectSameLayout(abi.Running, h.t_running);
    try expectSameLayout(abi.Rejected, h.t_rejected);
    try expectSameLayout(abi.Failed, h.t_failed);
    try expectSameLayout(abi.Outcome, h.t_outcome);
    try expectSameLayout(abi.OpError, h.t_op_error);
}

test "the header numbers actions, forms, notification kinds and lists as the machine does" {
    inline for (@typeInfo(g.Action).@"enum".field_names) |name|
        try expectEqual(@backingInt(@field(g.Action, name)), @field(h, "T_ACTION_" ++ name));
    try expectEqualStrings("pick", g.machine.action_names[h.T_ACTION_pick]);
    try expectEqual(@backingInt(g.Form.Rename), h.T_FORM_Rename);
    try expectEqual(@backingInt(g.NotificationKind.moved), h.T_NOTIFICATION_moved);
    try expectEqual(@backingInt(g.NotificationKind.linked), h.T_NOTIFICATION_linked);
    try expectEqual(@backingInt(g.List.items), h.T_LIST_items);
}

test "the header numbers views, operations and enums as the machine does" {
    try expectEqual(@backingInt(g.View.Home), h.T_VIEW_Home);
    try expectEqual(@backingInt(g.View.Detail), h.T_VIEW_Detail);
    try expectEqual(@backingInt(g.View.Err), h.T_VIEW_Err);
    try expectEqual(@backingInt(g.Operation.@"Op.Pick"), h.T_OP_Op_Pick);
    try expectEqual(@backingInt(g.Operation.@"Op.Loose"), h.T_OP_Op_Loose);
    try expectEqual(@backingInt(g.Operation.@"Op.Plain"), h.T_OP_Op_Plain);
    try expectEqual(@backingInt(g.Operation.@"Op.Run"), h.T_OP_Op_Run);
    try expectEqual(@backingInt(t.Speed.very_slow), h.T_Speed_very_slow);
    try expectEqual(@backingInt(t.Pace.slow), h.T_Pace_slow);
    try expectEqual(@backingInt(t.Oddity.odder), h.T_Oddity_odder);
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
/// the view model is the last outcome, as JSON text.
const Core = struct {
    arena: Allocator,
    last: ?[]const u8 = null,

    pub fn state(_: *Core, _: Allocator) !t.State {
        return .{};
    }

    /// Keeps the value of `u`'s case as text, or nothing for a case without a type.
    fn keep(c: *Core, u: anytype) !void {
        switch (u) {
            inline else => |x| c.last = if (@TypeOf(x) == void) null else try text(c.arena, x),
        }
    }

    pub fn prepare(_: *Core, _: Allocator, call: *const Rt.OpCall) !Rt.Prepared {
        // The fields of the payload's case, by name.
        var fields: g.Context = .{};
        uim.typed.merge(&fields, call.payload, uim.typed.keep_none);
        return .{ .request = uim.typed.pickCase(g.Request, call.op, fields) orelse return error.MissingField };
    }

    pub fn apply(c: *Core, _: *const Rt.OpCall, result: ?g.Result) !void {
        try c.keep(result.?);
    }

    pub fn applyError(c: *Core, _: *const Rt.OpCall, err: Rt.OpError) !void {
        if (err.data) |data| try c.keep(data) else c.last = null;
    }

    /// Op.Pick acts on a path; the other operations name no subject.
    pub fn subject(_: *Core, _: Allocator, call: *const Rt.OpCall) !g.Subject {
        switch (call.op) {
            .@"Op.Pick" => return .{ .@"Op.Pick" = .{ .path = "here" } },
            inline else => |op| return @unionInit(g.Subject, @tagName(op), {}),
        }
    }

    pub fn viewModel(c: *Core, _: Allocator, frame: Rt.Frame) !g.ViewModel {
        switch (frame.view) {
            inline else => |view| return @unionInit(g.ViewModel, @tagName(view), .{ .last = c.last }),
        }
    }

    /// The items `item<n>` from `offset` on, each with the tag `t`.
    pub fn slice(_: *Core, a: Allocator, _: Rt.Frame, _: g.List, offset: usize, limit: usize) ![]const g.Item {
        const items = try a.alloc(g.Item, limit);
        for (items, offset..) |*item, number| item.* = .{ .items = .{
            .name = try a.print("item{d}", .{number}),
            .tags = &.{"t"},
            .size = if (number % 2 == 0) @intCast(number) else null,
        } };
        return items;
    }

    pub fn onExternal(c: *Core, notification: g.Notification) !void {
        try c.keep(notification);
    }

    pub fn edit(c: *Core, fields: g.Fields) !void {
        try c.keep(fields);
    }
};

/// Runs `Op.Run`: its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, _: *Host.Job, request: t.Pick) !t.Pick {
        return request;
    }
};

const Project = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    echo: Echo,
    table: [1]Host.Route,

    pub const machine = g;

    pub fn allocator() Allocator {
        return core_memory.allocator();
    }

    pub fn create(gpa: Allocator, _: Io) !*Project {
        const p = try gpa.create(Project);
        p.arena = .init(gpa);
        p.core = .{ .arena = p.arena.allocator() };
        p.echo = .{};
        p.table = .{.{ .op = .@"Op.Run", .executor = .typed(.@"Op.Run", &p.echo) }};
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
                h.T_OP_Op_Loose => {
                    const loose: *const h.t_Loose = @ptrCast(@alignCast(payload.?));
                    w.print("value={s}", .{loose.value}) catch |e| break :blk e;
                    if (loose.has_labels != 0) for (loose.labels[0..loose.labels_len]) |label| {
                        w.print(" {s}:{s}", .{ label.key, label.value }) catch |e| break :blk e;
                    };
                },
                h.T_OP_Op_Plain => w.writeAll(if (payload == null) "NULL" else "?") catch |e| break :blk e,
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
            for (0..item.tags_len) |tag| try w.print(" #{s}", .{item.tags[tag]});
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
    const path = try gpa.dupeSentinel(u8, "docs/a b.md", 0);
    var open: h.t_Path = .{ .path = path.ptr };
    h.t_send(core, 1, h.T_VIEW_Home, h.T_ACTION_open, &open);
    @memset(path, 'x');
    gpa.free(path);
    open.path = null;
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=docs/a b.md) model=null", try log.next());

    // The same action has another payload in this view.
    h.t_send(core, 2, h.T_VIEW_Detail, h.T_ACTION_pick, &h.t_Sure{ .sure = 1 });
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
    h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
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

    // What a struct can hold but its type can't refuses the message.
    const nameless = [_]h.t_Item{.{ .name = null, .tags = null, .tags_len = 0, .has_size = 0, .size = 0 }};
    pick.items = &nameless;
    pick.items_len = nameless.len;
    h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
    try expectEqualStrings("rejected pick: Item.name is NULL", try log.next());
    pick.items = &items;
    pick.items_len = items.len;
    pick.count = 1;
    pick.mode = 3;
    h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
    try expectEqualStrings("rejected pick: Pick.mode is not a case of Speed", try log.next());
    h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_open, null);
    try expectEqualStrings("rejected open: the payload is NULL", try log.next());
    // The view only says what the payload points to: here a `Sure`, which `pick` doesn't take in Home.
    h.t_send(core, 3, h.T_VIEW_Detail, h.T_ACTION_pick, &h.t_Sure{ .sure = 1 });
    try expectEqualStrings("rejected pick: invalid payload: pick takes Pick, not Sure", try log.next());
    h.t_send(core, 3, 99, h.T_ACTION_pick, &pick);
    try expectEqualStrings("rejected pick: the machine has no such view", try log.next());
    h.t_send(core, 3, h.T_VIEW_Home, 99, &pick);
    try expectEqualStrings("rejected send: the machine has no such action", try log.next());

    // A result that can't be read fails the effect; an error is routed.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
    try expectEqualStrings("effect Op.Pick subject=(path=here) count=1", try log.next());
    _ = try log.next();
    h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = null, .result = null });
    try expectEqualStrings(
        "shown Err revision=4 busy=- params=NULL error=Internal:the Found is NULL model=null",
        try log.next(),
    );
    h.t_send(core, 4, h.T_VIEW_Err, h.T_ACTION_close, null);
    _ = try log.next();
    h.t_send(core, 5, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
    _ = try log.next();
    _ = try log.next();
    const failure: h.t_op_error = .{ .name = "Pick.Failed", .cause = "no luck", .error_id = 0, .data = null };
    h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = &failure, .result = null });
    try expectEqualStrings(
        "shown Err revision=6 busy=- params=NULL error=Pick.Failed:no luck model=null",
        try log.next(),
    );
    h.t_send(core, 6, h.T_VIEW_Err, h.T_ACTION_close, null);
    _ = try log.next();

    // A map, and a result that holds itself.
    const labels = [_]h.t_bytes_entry{ .{ .key = "a", .value = "1" }, .{ .key = "b", .value = "2" } };
    const loose: h.t_Loose = .{ .value = "thing", .has_labels = 1, .labels = &labels, .labels_len = labels.len };
    h.t_send(core, 7, h.T_VIEW_Home, h.T_ACTION_loose, &loose);
    try expectEqualStrings("effect Op.Loose subject=NULL value=thing a:1 b:2", try log.next());
    _ = try log.next();
    const leaves = [_]h.t_Tree{std.mem.zeroes(h.t_Tree)};
    const tree: h.t_Tree = .{ .has_children = 1, .children = &leaves, .children_len = leaves.len };
    h.t_resolve(core, log.request, h.T_OP_Op_Loose, &h.t_outcome{ .@"error" = null, .result = &tree });
    try expectEqualStrings("shown Home revision=7 busy=- params=NULL model={\"children\":[{}]}", try log.next());

    // No type: nothing to send, and nothing to resolve with.
    h.t_send(core, 7, h.T_VIEW_Home, h.T_ACTION_plain, null);
    try expectEqualStrings("effect Op.Plain subject=NULL NULL", try log.next());
    _ = try log.next();
    h.t_resolve(core, log.request, h.T_OP_Op_Plain, &h.t_outcome{ .@"error" = null, .result = null });
    try expectEqualStrings("shown Home revision=7 busy=- params=NULL model=null", try log.next());

    // A payload as a struct, for an operation an executor runs: the executor
    // gets it as its Zig struct, and no effect reaches the shell.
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
    h.t_send(core, 7, h.T_VIEW_Home, h.T_ACTION_run, &pick);
    try expectEqualStrings("shown Home revision=7 busy=Op.Run params=NULL model=null", try log.next());
    try expectEqualStrings(
        "shown Home revision=7 busy=- params=NULL model={\"count\":2,\"mode\":\"slow\",\"note\":\"run\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]," ++
            "\"where\":{\"x\":-1},\"modes\":[\"b\",\"a\"]}",
        try log.next(),
    );
    // It is read before the executor runs.
    pick.has_items = 1;
    pick.items = &nameless;
    pick.items_len = nameless.len;
    h.t_send(core, 7, h.T_VIEW_Home, h.T_ACTION_run, &pick);
    try expectEqualStrings("rejected run: Item.name is NULL", try log.next());

    // The data of an error whose name the machine declares crosses as its
    // struct, or as the number of its case for a union. The error id says which.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    var revision: u64 = 7;
    const conflict: h.t_Path = .{ .path = "a.txt" };
    const empty: h.t_Path = .{ .path = null };
    const odder: h.t_Oddity = h.T_Oddity_odder;
    const beyond: h.t_Oddity = 2;
    const cases = [_]struct { failure: h.t_op_error, shown: []const u8 }{
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_Pick_Conflict, .data = &conflict },
            .shown = "error=Pick.Conflict: model={\"path\":\"a.txt\"}",
        },
        .{
            .failure = .{ .name = "Pick.Odd", .error_id = h.T_ERROR_Pick_Odd, .data = &odder },
            .shown = "error=Pick.Odd: model=\"odder\"",
        },
        // It is read like a result.
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_Pick_Conflict, .data = &empty },
            .shown = "error=Internal:Path.path is NULL",
        },
        .{
            .failure = .{ .name = "Pick.Odd", .error_id = h.T_ERROR_Pick_Odd, .data = &beyond },
            .shown = "error=Internal:Oddity is not a case of Oddity",
        },
        .{
            .failure = .{ .name = "Pick.Odd", .error_id = h.T_ERROR_Pick_Odd, .data = null },
            .shown = "error=Internal:the Oddity is NULL",
        },
        // An error id that isn't the one of the name fails the effect.
        .{
            .failure = .{ .name = "Pick.Conflict", .error_id = h.T_ERROR_UNDECLARED, .data = null },
            .shown = "error=Internal:resolved with an error id that isn't its name's",
        },
        .{
            .failure = .{ .name = "Pick.Failed", .error_id = h.T_ERROR_Pick_Odd, .data = &odder },
            .shown = "error=Internal:resolved with an error id that isn't its name's",
        },
    };
    for (cases) |case| {
        h.t_send(core, revision, h.T_VIEW_Home, h.T_ACTION_pick, &pick);
        try expectEqualStrings("effect Op.Pick subject=(path=here) count=1", try log.next());
        _ = try log.next();
        h.t_resolve(core, log.request, h.T_OP_Op_Pick, &h.t_outcome{ .@"error" = &case.failure, .result = null });
        const err_shown = try log.next();
        const prefix = try log.gpa.print("shown Err revision={d} busy=- params=NULL ", .{revision + 1});
        defer log.gpa.free(prefix);
        try expect(std.mem.startsWith(u8, err_shown, prefix));
        const rest = err_shown[prefix.len..];
        try expectEqualStrings(case.shown, rest[0..@min(case.shown.len, rest.len)]);
        h.t_send(core, revision + 1, h.T_VIEW_Err, h.T_ACTION_close, null);
        _ = try log.next();
        revision += 2;
    }

    h.t_send(core, revision, h.T_VIEW_Home, h.T_ACTION_quit, null);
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
    const window: *h.t_window = h.t_slice(core, 1, h.T_LIST_items, 3, 2);
    defer h.t_free(core, window);
    try expectEqual(2, window.items_len);
    const items: [*]const h.t_Item = @ptrCast(@alignCast(window.items.?));
    try expectEqualStrings("item3", std.mem.span(items[0].name));
    try expectEqual(0, items[0].has_size);
    try expectEqualStrings("t", std.mem.span(items[0].tags[0]));
    try expectEqualStrings("item4", std.mem.span(items[1].name));
    try expectEqual(.{ 1, 4 }, .{ items[1].has_size, items[1].size });
    const empty: *h.t_window = h.t_slice(core, 1, h.T_LIST_items, 0, 0);
    try expectEqual(.{ 0, null }, .{ empty.items_len, empty.items });
    h.t_free(core, empty);
    try expect(h.t_slice(core, 1, 99, 0, 1) == null);
    try expect(h.t_slice(core, 9, h.T_LIST_items, 0, 1) == null); // stale

    // The data of a notification, as the struct of its kind.
    h.t_notify(core, h.T_NOTIFICATION_moved, &h.t_Path{ .path = "b.txt" });
    try expectEqualStrings("shown Home revision=1 busy=- params=NULL model={\"path\":\"b.txt\"}", try log.next());
    h.t_notify(core, h.T_NOTIFICATION_moved, &h.t_Path{ .path = null });
    try expectEqualStrings("rejected notify:moved: Path.path is NULL", try log.next());
    h.t_notify(core, h.T_NOTIFICATION_moved, null);
    try expectEqualStrings("rejected notify:moved: the Path is NULL", try log.next());
    h.t_notify(core, 99, null);
    try expectEqualStrings("rejected notify: the machine declares no such notification", try log.next());

    // A struct that holds itself points to the next one, or to nothing.
    const tail: h.t_Chain = .{ .name = "b", .next = null };
    h.t_notify(core, h.T_NOTIFICATION_linked, &h.t_Chain{ .name = "a", .next = &tail });
    try expectEqualStrings(
        "shown Home revision=1 busy=- params=NULL model={\"name\":\"a\",\"next\":{\"name\":\"b\"}}",
        try log.next(),
    );

    // The fields of an edit, as the struct of the form.
    h.t_send(core, 1, h.T_VIEW_Home, h.T_ACTION_open, &h.t_Path{ .path = "a" });
    _ = try log.next();
    h.t_edit(core, 2, h.T_FORM_Rename, &h.t_RenameFields{ .has_name = 1, .name = "c.txt", .has_keep = 0, .keep = 0 });
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=a) model={\"name\":\"c.txt\"}", try log.next());
    h.t_edit(core, 2, h.T_FORM_Rename, &h.t_RenameFields{ .has_name = 0, .name = null, .has_keep = 1, .keep = 1 });
    try expectEqualStrings("shown Detail revision=2 busy=- params=(path=a) model={\"keep\":true}", try log.next());
    h.t_edit(core, 2, 99, null);
    try expectEqualStrings("rejected edit: the machine has no such form", try log.next());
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
        h.t_send(core, 1, h.T_VIEW_Home, h.T_ACTION_open, &h.t_Path{ .path = "a/b" });
        h.t_send(core, 2, h.T_VIEW_Detail, h.T_ACTION_close, null);
        h.t_send(core, 3, h.T_VIEW_Home, h.T_ACTION_quit, null);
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
