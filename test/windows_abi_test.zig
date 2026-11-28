//! A session through the C header of a machine of two kinds of windows (windows_machine.zig),
//! the shell running every effect: a start that waits with no window, the windows it restores,
//! each with a call of its own before its first view, an app's action sent with no window, a
//! blocking call in one window while another takes actions, a close that waits for its call, the
//! params of a window as their struct, which window came to the front last, messages to a window
//! that closed and with an old revision, and a quit sent with no window.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const windows = @import("windows_machine.zig");
const M = windows.M;
const Rt = uim.Runtime(M);
/// windowed.h, as a C compiler reads it.
const h = @import("windowed_h");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The app core: a save makes its document's window dirty until the next save.
const Core = struct {
    dirty: std.EnumSet(windows.Doc) = .empty,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) windows.State {
        return .{ .leavable = true };
    }

    pub fn windowState(
        c: *const Core,
        _: Allocator,
        comptime kind: M.WindowKind,
        window: M.WindowRef,
        _: []const Rt.Running,
    ) M.WindowStateOf(kind) {
        return switch (kind) {
            .Doc => .{ .dirty = c.dirty.contains(window.window.Doc.doc) },
            .Library => {},
        };
    }

    /// The documents the start restores: a and b.
    pub fn opens(_: *const Core, a: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind) {
        if (kind != .Doc) return &.{};
        return uim.must(a.dupe(windows.DocRef, &.{ .{ .doc = .a }, .{ .doc = .b } }));
    }

    /// A note is always valid, and the core keeps none.
    pub fn validate(_: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        return .{ .fields = .{} };
    }

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
        return .{ .shelf = 0 };
    }

    pub fn reopens(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op) {
        return windows.copyOf(call.params.doc);
    }

    pub fn appErrorModel(_: *const Core, _: Allocator, err: M.AppError) windows.AppErrorModel {
        return windows.appErrorModel(err);
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| {
                if (how == .failure) return .{ .fail = how.failure };
                if (comptime op == .@"Op.Save") c.dirty.toggle(call.params.doc);
                return .done;
            },
        };
        return switch (op) {
            .@"Op.Save", .@"Op.Keep" => if (comptime @hasField(M.Next(op), "Write")) .{ .Write = {} } else unreachable,
            else => if (comptime @hasField(M.Next(op), "Read")) .{ .Read = {} } else unreachable,
        };
    }
};

const Project = struct {
    core: Core = .{},

    pub const machine = M;

    pub fn create(gpa: Allocator, _: Io, _: M.Settings) !*Project {
        const p = try gpa.create(Project);
        p.* = .{};
        return p;
    }

    pub fn destroy(p: *Project) void {
        std.testing.allocator.destroy(p);
    }

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn app(p: *Project) Rt.App {
        return .of(&p.core);
    }
};

comptime {
    uim.abi.exportAll(Project, "w");
}

/// A shell effect, by its call, its step and the window its call was made in.
const Effect = struct { request: u64, step: u32, window: u64, effect: h.w_effect_id };

/// What the callbacks were handed, for the test thread: each event as a line, and each effect.
const Log = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    /// Each event, kept until the end, and its line.
    lines: std.ArrayList(Line) = .empty,
    cursor: usize = 0,
    effects: std.ArrayList(Effect) = .empty,
    /// The event of the line `next` returned last. Test thread only.
    current: ?*const h.w_event = null,

    const Line = struct { text: []const u8, event: *const h.w_event };

    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    fn deinit(log: *Log) void {
        for (log.lines.items) |line| {
            log.gpa.free(line.text);
            h.w_release_event(line.event);
        }
        log.lines.deinit(log.gpa);
        log.effects.deinit(log.gpa);
        log.* = undefined;
    }

    fn onEvent(ctx: ?*anyopaque, event: [*c]const h.w_event) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        var out: Io.Writer.Allocating = .init(log.gpa);
        describe(&out.writer, event) catch @panic("out of memory");
        const text = out.toOwnedSlice() catch @panic("out of memory");
        log.mutex.lockUncancelable(log.io);
        log.lines.append(log.gpa, .{ .text = text, .event = event }) catch @panic("out of memory");
        log.mutex.unlock(log.io);
        log.changed.broadcast(log.io);
    }

    fn onEffect(ctx: ?*anyopaque, handed: [*c]const h.w_effect) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        defer h.w_release_effect(handed);
        log.mutex.lockUncancelable(log.io);
        log.effects.append(log.gpa, .{
            .request = handed.*.request_id,
            .step = handed.*.step,
            .window = handed.*.window,
            .effect = handed.*.effect_id,
        }) catch @panic("out of memory");
        log.mutex.unlock(log.io);
        log.changed.broadcast(log.io);
    }

    /// The next line that contains `needle`; the lines before it are passed over.
    fn next(log: *Log, needle: []const u8) ![]const u8 {
        log.mutex.lockUncancelable(log.io);
        defer log.mutex.unlock(log.io);
        while (true) {
            while (log.cursor < log.lines.items.len) {
                const line = log.lines.items[log.cursor];
                log.cursor += 1;
                if (std.mem.indexOf(u8, line.text, needle) != null) {
                    log.current = line.event;
                    return line.text;
                }
            }
            log.changed.waitTimeout(log.io, &log.mutex, timeout) catch |e| {
                const lines = log.lines.items;
                std.debug.print("no event with {s}; the last was {s}\n", .{
                    needle,
                    if (lines.len == 0) "" else lines[lines.len - 1].text,
                });
                return e;
            };
        }
    }

    /// The effect number `index`, once the shell was handed it.
    fn effect(log: *Log, index: usize) !Effect {
        log.mutex.lockUncancelable(log.io);
        defer log.mutex.unlock(log.io);
        while (log.effects.items.len <= index) try log.changed.waitTimeout(log.io, &log.mutex, timeout);
        return log.effects.items[index];
    }

    /// The window `id` of the event `next` returned last, and that event's blocking call of it.
    fn window(log: *Log, id: h.w_window_id) !struct { *const h.w_window, ?*const h.w_running } {
        const event = log.current orelse return error.NoEvent;
        const found: ?*const h.w_window = h.w_find_window(event, id);
        return .{ found orelse return error.NotOpen, h.w_blocking(event, id) };
    }
};

/// An event as a line: `shown`, then each window as `<Kind>#<id>`, its document, its views from
/// the bottom (`-` for none), `+` where it waits for a blocking call, `closing` and its `front`;
/// the app's blocking call; or `rejected <reason>`, `finished` or `failed`.
fn describe(w: *Io.Writer, event: *const h.w_event) Io.Writer.Error!void {
    switch (event.type) {
        h.W_EVENT_SHOWN => {
            const shown = event.shown.*;
            try w.writeAll("shown");
            for (shown.windows[0..shown.windows_len]) |*window| {
                try w.print(" {s}#{d}", .{ h.w_window_kind_name(window.kind), window.id });
                if (@as(?*const h.w_DocRef, h.w_window_params_Doc(window))) |ref| {
                    try w.print("({s})", .{@tagName(@as(windows.Doc, @fromBackingInt(@intCast(ref.doc))))});
                }
                try w.writeAll(":");
                if (window.stack_len == 0) try w.writeAll("-");
                for (window.stack[0..window.stack_len], 0..) |open, i| {
                    try w.print("{s}{s}", .{ if (i == 0) "" else "/", h.w_view_name(open.view_id) });
                }
                if (h.w_blocking(event, window.id) != null) try w.writeAll("+");
                if (window.closing != 0) try w.writeAll(" closing");
                try w.print(" front={d}", .{window.front});
            }
            if (h.w_blocking(event, 0) != null) try w.writeAll(" app+");
            if (shown.quit == h.W_QUIT_WAITING) try w.writeAll(" quitting");
        },
        h.W_EVENT_REJECTED => {
            const reason: uim.runtime.RejectedReason = @fromBackingInt(event.rejected.*.reason);
            try w.print("rejected {t}", .{reason});
        },
        h.W_EVENT_FINISHED => try w.writeAll("finished"),
        else => try w.print("failed {s}", .{event.failed.*.cause}),
    }
}

/// Whether `window` offers `action`.
fn offers(window: *const h.w_window, action: h.w_action_id) bool {
    for (window.actions[0..window.actions_len]) |a| if (a == action) return true;
    return false;
}

test "the C header reads every window of an event, and a message names its window" {
    const gpa = std.testing.allocator;
    var log: Log = .{ .gpa = gpa, .io = std.testing.io };
    defer log.deinit();
    const core = h.w_create(null).?;
    defer h.w_destroy(core);
    _ = h.w_start(core, Log.onEvent, Log.onEffect, null, null, &log);

    // The start runs in no window: the event lists none, and the app waits for its call.
    try expectEqualStrings("shown app+", try log.next("shown"));
    const restore = try log.effect(0);
    try expectEqual(.{ 0, @as(c_uint, h.W_EFFECT_Read) }, .{ restore.window, restore.effect });
    _ = h.w_resolve_Read(core, restore.request, restore.step);
    // It restores a and b, each in a window of its own that waits for its load before its first view.
    try expectEqualStrings(
        "shown Doc#1(a):-+ front=1 Doc#2(b):-+ front=2",
        try log.next("Doc#2(b):-+"),
    );
    const load_a = try log.effect(1);
    const load_b = try log.effect(2);
    try expectEqual(.{ 1, 2 }, .{ load_a.window, load_b.window });
    _ = h.w_resolve_Read(core, load_a.request, load_a.step);
    _ = h.w_resolve_Read(core, load_b.request, load_b.step);
    _ = try log.next("Doc#1(a):DocView front=1 Doc#2(b):DocView front=2");
    {
        const a, const blocking = try log.window(1);
        try expectEqual(null, blocking);
        try expectEqual(@as(c_uint, h.W_WINDOW_Doc), a.kind);
        try expectEqual(@as(c_uint, h.W_Doc_a), h.w_window_params_Doc(a).*.doc);
        try expectEqual(@as(c_uint, h.W_VIEW_DocView), h.w_top(a).*.view_id);
        // A window offers its view's actions, the one that closes and the app's.
        try expect(offers(a, h.W_ACTION_save) and offers(a, h.W_ACTION_close) and offers(a, h.W_ACTION_library));
    }

    // An item of the menu bar with no window: the app's action, which opens the library.
    _ = h.w_send_library(core, 0, 0);
    _ = try log.next("Library#3:LibraryView front=3");
    {
        const library, _ = try log.window(3);
        // A kind without params reads none.
        try expectEqual(null, library.params);
        try expect(h.w_find_view(library, h.W_VIEW_LibraryView) != null);
    }

    // A save blocks the window of a, and no other: b still takes its actions.
    const a_revision = (try log.window(1))[0].revision;
    _ = h.w_send_save(core, 1, a_revision);
    _ = try log.next("Doc#1(a):DocView+");
    const save = try log.effect(3);
    try expectEqual(.{ 1, @as(c_uint, h.W_EFFECT_Write) }, .{ save.window, save.effect });
    {
        const a, const blocking = try log.window(1);
        try expect(blocking != null and blocking.?.window == 1);
        try expect(!offers(a, h.W_ACTION_save) and offers(a, h.W_ACTION_close));
        const b, const b_blocking = try log.window(2);
        try expectEqual(null, b_blocking);
        try expect(offers(b, h.W_ACTION_share));
    }
    // A close waits for the save of its window, which goes on.
    _ = h.w_send_close(core, 1, a_revision);
    _ = try log.next("Doc#1(a):DocView+ closing");
    _ = h.w_resolve_Write(core, save.request, save.step);
    const closed = try log.next("shown Doc#2(b)");
    try expect(std.mem.indexOf(u8, closed, "Doc#1") == null);
    const b_revision = (try log.window(2))[0].revision;

    // A message to the window that closed, and one of an old revision, are refused as stale.
    _ = h.w_send_save(core, 1, a_revision);
    try expectEqualStrings("rejected stale", try log.next("rejected"));
    _ = h.w_send_share(core, 2, b_revision + 1);
    try expectEqualStrings("rejected stale", try log.next("rejected"));

    // The params of a new window, as their struct; it comes to the front.
    _ = h.w_send_new(core, 0, 0, &h.w_DocRef{ .doc = h.W_Doc_c });
    _ = try log.next("Doc#4(c):-+ front=4");
    const load_c = try log.effect(4);
    try expectEqual(4, load_c.window);
    _ = h.w_resolve_Read(core, load_c.request, load_c.step);
    _ = try log.next("Doc#4(c):DocView front=4");

    // The quit, sent with no window.
    _ = h.w_send_quit(core, 0, 0);
    try expectEqualStrings("finished", try log.next("finished"));
}

test "the C header reads the model of the app's error, which no window shows" {
    const gpa = std.testing.allocator;
    var log: Log = .{ .gpa = gpa, .io = std.testing.io };
    defer log.deinit();
    const core = h.w_create(null).?;
    defer h.w_destroy(core);
    _ = h.w_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    _ = try log.next("shown app+");
    try expectEqual(null, h.w_app_error_model(log.current.?.*.shown));
    // The start fails in no window, and its route stays there: the error is the app's.
    const restore = try log.effect(0);
    _ = h.w_fail(core, restore.request, restore.step, h.W_ERROR_Internal, "the shelf is gone");
    try expectEqualStrings("shown", try log.next("shown"));
    const event = log.current.?;
    try expectEqual(@as(c_uint, h.W_ERROR_Internal), event.*.shown.*.@"error".*.error_id);
    const model: *const h.w_AppErrorModel = h.w_app_error_model(event.*.shown);
    try expectEqualStrings("Couldn't Restore the Documents", std.mem.span(model.title));
    try expectEqualStrings("the shelf is gone", std.mem.span(model.message));
    try expectEqual(null, h.w_app_error_model(null));
    _ = h.w_send_quit(core, 0, 0);
    _ = try log.next("finished");
}

/// The edits of the form of the window `id` in the event `next` returned last.
fn edits(log: *Log, id: h.w_window_id) !u64 {
    const window, _ = try log.window(id);
    return window.form.*.edits;
}

test "an edit the C ABI can't read counts in the form of its window, and not in the one in front" {
    const gpa = std.testing.allocator;
    var log: Log = .{ .gpa = gpa, .io = std.testing.io };
    defer log.deinit();
    const core = h.w_create(null).?;
    defer h.w_destroy(core);
    _ = h.w_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    _ = try log.next("shown app+");
    const restore = try log.effect(0);
    _ = h.w_resolve_Read(core, restore.request, restore.step);
    _ = try log.next("Doc#2(b):-+");
    for (1..3) |i| {
        const load = try log.effect(i);
        _ = h.w_resolve_Read(core, load.request, load.step);
    }
    // Both windows show the note; b came to the front last.
    _ = try log.next("Doc#1(a):DocView front=1 Doc#2(b):DocView front=2");
    const a_revision = (try log.window(1))[0].revision;
    const b_revision = (try log.window(2))[0].revision;

    // An edit of a's note the core can't read is refused, and counts in a.
    _ = h.w_edit(core, 1, a_revision, h.W_FORM_Note, null);
    try expectEqualStrings("rejected unreadable", try log.next("rejected"));
    _ = h.w_edit_Note_text(core, 1, a_revision, "x");
    _ = try log.next("shown");
    try expectEqual(.{ 2, 0 }, .{ try edits(&log, 1), try edits(&log, 2) });

    // One to a window that is not open counts nowhere, as a readable one does.
    _ = h.w_edit(core, 9, a_revision, h.W_FORM_Note, null);
    try expectEqualStrings("rejected unreadable", try log.next("rejected"));
    _ = h.w_edit_Note_text(core, 2, b_revision, "y");
    _ = try log.next("shown");
    try expectEqual(.{ 2, 1 }, .{ try edits(&log, 1), try edits(&log, 2) });
}
