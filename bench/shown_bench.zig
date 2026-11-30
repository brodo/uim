//! What a `Shown` event costs to build when the main view's model holds a long list: per
//! message, with the main view alone and with a menu over it, whose event builds the main
//! view's model as well. `zig build bench` runs it in Debug, and `-Doptimize=` in the mode it
//! names: the cost in an app is that of the mode the app is built in, `ReleaseSafe` with the
//! library's assertions and Zig's safety checks, `ReleaseFast` without them.
//!
//! Each message is a `notify` that changes nothing the list shows. The main view's model holds
//! every row of the list, or the first range of it and the count (`range`), as the rows of
//! a long list a log of changes lists: a few strings each, one of them worded by the hook.
//! Apart from the whole message, it times and counts:
//! - hook: the app core's `viewModel`, for every open view, and the bytes it allocates;
//! - runtime: the rest of the message, the runtime's own work around the hooks;
//! - C ABI: `abi.writeEvent`, which turns the event into the C structs a shell reads, and frees
//!   them, with the bytes it allocates;
//! - check: the hash of the event that a recorded log's check holds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const must = uim.must;

pub const State = struct { n: i64 = 0 };
pub const Changed = struct { n: i64 };

/// A row as the list's view model has it.
pub const Row = struct {
    id: []const u8,
    short_id: []const u8,
    summary: []const u8,
    author: []const u8,
    /// Worded by the hook for each event: who wrote it how long ago.
    byline: []const u8,
    selected: bool,
};

pub const Rows = struct { total: u32, items: []const Row };
pub const ListModel = struct { title: []const u8, rows: Rows };
pub const Item = struct { title: []const u8, enabled: bool };
pub const MenuModel = struct { items: []const Item };

pub const machine: uim.Machine = .{
    .start = .to(.List),
    .state = State,
    .notifications = &.{.{ .name = .changed, .type = Changed }},
    .views = &.{
        .{
            .name = .List,
            .kind = .main,
            .view_model = ListModel,
            .lists = &.{.{ .name = .rows, .type = Row }},
            .actions = &.{.{ .name = .menu, .do = .to(.Menu) }},
        },
        .{
            .name = .Menu,
            .kind = .menu,
            .view_model = MenuModel,
            .actions = &.{.{ .name = .close, .do = .back }},
        },
    },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const Log = uim.MessageLog(M);

/// A row as the app core holds it.
const Entry = struct {
    id: []const u8,
    summary: []const u8,
    author: []const u8,
    time: i64,
};

/// An allocator that counts the bytes asked of it.
const Counting = struct {
    child: Allocator,
    bytes: usize = 0,

    fn allocator(c: *Counting) Allocator {
        return .{ .ptr = c, .vtable = &vtable };
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

    fn of(p: *anyopaque) *Counting {
        return @ptrCast(@alignCast(p));
    }

    fn alloc(p: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const c = of(p);
        c.bytes += len;
        return c.child.rawAlloc(len, alignment, ra);
    }

    fn resize(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const c = of(p);
        if (!c.child.rawResize(memory, alignment, new_len, ra)) return false;
        if (new_len > memory.len) c.bytes += new_len - memory.len;
        return true;
    }

    fn remap(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const c = of(p);
        const out = c.child.rawRemap(memory, alignment, new_len, ra) orelse return null;
        if (new_len > memory.len) c.bytes += new_len - memory.len;
        return out;
    }

    fn free(p: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        of(p).child.rawFree(memory, alignment, ra);
    }
};

/// What the hooks took, summed over the messages measured.
const Spent = struct {
    ns: i96 = 0,
    /// Of `ns`, the menu's: an event with the menu on top built that alone without the list's.
    menu_ns: i96 = 0,
    bytes: usize = 0,
};

const Core = struct {
    io: Io,
    entries: []const Entry,
    /// The rows the list's model holds: all of them if null.
    range: ?usize,
    n: i64 = 0,
    spent: *Spent,

    pub fn state(core: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .n = core.n };
    }

    pub fn onExternal(core: *Core, comptime _: M.NotificationKind, _: ?M.WindowRef, data: Changed) void {
        core.n = data.n;
    }

    pub fn viewModel(
        core: *const Core,
        arena: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        const began = Io.Timestamp.now(core.io, .awake);
        var counting: Counting = .{ .child = arena };
        const a = counting.allocator();
        const model: M.ViewModelOf(view) = switch (view) {
            .List => .{
                .title = must(a.print("{d} rows", .{core.entries.len})),
                .rows = .{ .total = @intCast(core.entries.len), .items = core.rows(a) },
            },
            .Menu => .{ .items = must(a.dupe(Item, &.{
                .{ .title = "Copy", .enabled = true },
                .{ .title = "Revert", .enabled = core.n >= 0 },
                .{ .title = "Delete", .enabled = false },
            })) },
        };
        const took = began.durationTo(Io.Timestamp.now(core.io, .awake)).nanoseconds;
        core.spent.ns += took;
        if (view == .Menu) core.spent.menu_ns += took;
        core.spent.bytes += counting.bytes;
        return model;
    }

    fn rows(core: *const Core, a: Allocator) []const Row {
        const shown = core.entries[0..@min(core.entries.len, core.range orelse core.entries.len)];
        const out = must(a.alloc(Row, shown.len));
        for (out, shown) |*row, entry| row.* = .{
            .id = entry.id,
            .short_id = entry.id[0..7],
            .summary = entry.summary,
            .author = entry.author,
            .byline = must(a.print("{s}, {d} minutes ago", .{ entry.author, @divTrunc(1_000_000 - entry.time, 60) })),
            .selected = entry.time == core.n,
        };
        return out;
    }
};

/// What a message cost on average: nanoseconds and bytes.
const Cost = struct {
    message_ns: f64,
    hook_ns: f64,
    menu_ns: f64,
    hook_bytes: usize,
    abi_ns: f64,
    abi_bytes: usize,
    check_ns: f64,
    /// What the runtime's arena of the event holds once the messages ran.
    arena_bytes: usize,
    /// What the runtime asked of its allocator per message, beyond the hooks' arena.
    runtime_bytes: usize,
};

fn measure(io: Io, gpa: Allocator, entries: []const Entry, range: ?usize, under_menu: bool, messages: usize) Cost {
    var spent: Spent = .{};
    var core: Core = .{ .io = io, .entries = entries, .range = range, .spent = &spent };
    var rt_gpa: Counting = .{ .child = gpa };
    const rt = Rt.create(rt_gpa.allocator(), Rt.App.of(&core));
    defer rt.destroy();
    _ = rt.start();
    if (under_menu) _ = rt.send(uim.runtime.main_window, .menu, {}, null);
    const stack: usize = if (under_menu) 2 else 1;
    // Warm up: the arenas grow to what a message takes.
    for (0..3) |i| _ = rt.notify(.{ .changed = .{ .n = @intCast(i) } });

    spent = .{};
    rt_gpa.bytes = 0;
    var message_ns: i96 = 0;
    var abi_ns: i96 = 0;
    var check_ns: i96 = 0;
    var abi_gpa: Counting = .{ .child = gpa };
    for (0..messages) |i| {
        const began = Io.Timestamp.now(io, .awake);
        const event = rt.notify(.{ .changed = .{ .n = @intCast(i) } });
        const shown = Io.Timestamp.now(io, .awake);
        message_ns += began.durationTo(shown).nanoseconds;
        std.debug.assert(event.shown.window(uim.runtime.main_window).?.stack.len == stack);

        const c_began = Io.Timestamp.now(io, .awake);
        // The host would number the notification after the start, one per message.
        const answers: uim.Host(M).Answers = .{ .number = i + 2, .message = .{ .notify = .changed }, .sender = .shell };
        const c_event = uim.abi.writeEvent(M, abi_gpa.allocator(), event, answers) catch @panic("out of memory");
        uim.abi.releaseEvent(c_event);
        abi_ns += c_began.durationTo(Io.Timestamp.now(io, .awake)).nanoseconds;

        const h_began = Io.Timestamp.now(io, .awake);
        const check = Log.Check.of(.{ .event = event, .started = &.{}, .switched = &.{} });
        std.mem.doNotOptimizeAway(check);
        check_ns += h_began.durationTo(Io.Timestamp.now(io, .awake)).nanoseconds;
    }
    const per: f64 = @floatFromInt(messages);
    return .{
        .message_ns = @as(f64, @floatFromInt(message_ns)) / per,
        .hook_ns = @as(f64, @floatFromInt(spent.ns)) / per,
        .menu_ns = @as(f64, @floatFromInt(spent.menu_ns)) / per,
        .hook_bytes = spent.bytes / messages,
        .abi_ns = @as(f64, @floatFromInt(abi_ns)) / per,
        .abi_bytes = abi_gpa.bytes / messages,
        .check_ns = @as(f64, @floatFromInt(check_ns)) / per,
        .arena_bytes = rt.shown_arena.queryCapacity(),
        .runtime_bytes = rt_gpa.bytes / messages,
    };
}

/// `count` rows, as a log of changes would list them.
fn entriesOf(a: Allocator, count: usize) []const Entry {
    const out = must(a.alloc(Entry, count));
    for (out, 0..) |*entry, i| entry.* = .{
        .id = must(a.print("{x:0>40}", .{i *% 0x9e3779b97f4a7c15})),
        .summary = must(a.print("Change {d}: make the thing that was asked for work as it should", .{i})),
        .author = if (i % 3 == 0) "Ada Lovelace" else if (i % 3 == 1) "Grace Hopper" else "Alan Turing",
        .time = 1_000_000 - @as(i64, @intCast(i)) * 37,
    };
    return out;
}

fn us(ns: f64) f64 {
    return ns / 1000.0;
}

fn kib(bytes: usize) f64 {
    return @as(f64, @floatFromInt(bytes)) / 1024.0;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    var buffer: [4096]u8 = undefined;
    var file_writer = Io.File.stdout().writer(io, &buffer);
    const out = &file_writer.interface;

    try out.print(
        \\A Shown event per message ({t}). Times in µs per message, sizes in KiB per message.
        \\message: the whole message; hook: every viewModel, of which menu: the menu's;
        \\runtime: message - hook; hook KiB: what the hooks asked of the event's arena;
        \\C ABI: abi.writeEvent and releaseEvent, with what they asked of the heap; check: a log's hash;
        \\arena: what the event's arena holds; rt KiB: what the runtime asked of the heap.
        \\
    , .{@import("builtin").mode});
    try out.print(
        "{s:>7} {s:>6} {s:>5} | {s:>9} {s:>9} {s:>6} {s:>8} {s:>9} | {s:>9} {s:>9} | {s:>9} | {s:>9} {s:>6}\n",
        .{
            "rows",     "range", "stack",   "message", "hook",  "menu",   "runtime",
            "hook KiB", "C ABI", "ABI KiB", "check",   "arena", "rt KiB",
        },
    );
    for ([_]usize{ 100, 1_000, 10_000, 100_000 }) |count| {
        var data: std.heap.ArenaAllocator = .init(gpa);
        defer data.deinit();
        const entries = entriesOf(data.allocator(), count);
        // About two million rows built in each measurement, and at least 20 messages.
        const messages = @max(20, 2_000_000 / count);
        for ([_]?usize{ null, 50 }) |range| {
            if (range != null and count <= range.?) continue;
            for ([_]bool{ false, true }) |under_menu| {
                const cost = measure(io, gpa, entries, range, under_menu, messages);
                var range_text: [16]u8 = undefined;
                try out.print(
                    "{d:>7} {s:>6} {s:>5} | {d:>9.1} {d:>9.1} {d:>6.1} {d:>8.1} {d:>9.1} | {d:>9.1} {d:>9.1} | " ++
                        "{d:>9.1} | {d:>9.1} {d:>6.1}\n",
                    .{
                        count,
                        if (range) |r| try std.fmt.bufPrint(&range_text, "{d}", .{r}) else "all",
                        if (under_menu) "menu" else "main",
                        us(cost.message_ns),
                        us(cost.hook_ns),
                        us(cost.menu_ns),
                        us(cost.message_ns - cost.hook_ns),
                        kib(cost.hook_bytes),
                        us(cost.abi_ns),
                        kib(cost.abi_bytes),
                        us(cost.check_ns),
                        kib(cost.arena_bytes),
                        kib(cost.runtime_bytes),
                    },
                );
                try out.flush();
            }
        }
    }
}
