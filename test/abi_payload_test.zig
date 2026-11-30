//! What the C ABI reads of a payload: nothing for a struct without fields, which a shell passes
//! as NULL, as it passes nothing for an action without a payload.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

/// A payload with nothing in it: the action says all there is to say.
const Nothing = struct {};
/// A payload with a field, which the shell can't leave out.
const Named = struct { name: []const u8 };

const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .actions = &.{
                .{ .name = .open, .do = .to(.Dlg), .payload = Nothing },
                .{ .name = .quit, .do = .quit },
            },
        },
        .{
            .name = .Dlg,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .name, .do = .back, .payload = Named },
            },
        },
    },
};

const M = uim.Compiled(machine);

/// The app core of the machine, which is also its project for the C ABI.
const Project = struct {
    pub const machine = M;
    const R = uim.Runtime(M);

    pub fn state(_: *const Project, _: Allocator, _: []const R.Running) M.State {
        return .{};
    }

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, _: std.Io, _: void) !*Project {
        return gpa.create(Project);
    }

    pub fn destroy(p: *Project) void {
        std.testing.allocator.destroy(p);
    }

    pub fn app(p: *Project) R.App {
        return .of(p);
    }
};

/// The events of a core, as the test thread reads them: the top view of each shown one, or the
/// detail of a refusal.
const Seen = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    lines: [8][64]u8 = undefined,
    lens: [8]usize = @splat(0),
    count: usize = 0,
    finished: std.Io.Event = .unset,

    fn onEvent(ctx: ?*anyopaque, event: *const uim.abi.Event) callconv(.c) void {
        const seen: *Seen = @ptrCast(@alignCast(ctx.?));
        defer uim.abi.releaseEvent(event);
        if (event.type == .finished) return seen.finished.set(seen.io);
        seen.mutex.lockUncancelable(seen.io);
        defer seen.mutex.unlock(seen.io);
        if (seen.count == seen.lines.len) return;
        const line = &seen.lines[seen.count];
        const text = switch (event.type) {
            .shown => std.fmt.bufPrint(line, "shown {d}", .{event.shown.?.windows[0].top().?.view_id}),
            .rejected => std.fmt.bufPrint(line, "rejected {s}", .{event.rejected.?.detail}),
            else => std.fmt.bufPrint(line, "failed", .{}),
        } catch unreachable;
        seen.lens[seen.count] = text.len;
        seen.count += 1;
    }
};

test "a payload without fields is passed as NULL; one with fields is not" {
    const C = uim.abi.Abi(Project);
    var seen: Seen = .{ .io = std.testing.io };
    const core = C.create(null, null).?;
    _ = C.start(core, Seen.onEvent, null, null, null, &seen);
    const main = uim.runtime.main_window;
    _ = C.send(core, main, 1, @backingInt(M.Action.open), null);
    _ = C.send(core, main, 2, @backingInt(M.Action.name), null);
    _ = C.send(core, main, 2, @backingInt(M.Action.close), null);
    _ = C.send(core, main, 3, @backingInt(M.Action.quit), null);
    // Where the open is refused, no revision after the first is shown, and the quit never comes.
    seen.finished.waitTimeout(seen.io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }) catch {};
    C.destroy(core);
    var lines: [8][]const u8 = undefined;
    for (lines[0..seen.count], seen.lines[0..seen.count], seen.lens[0..seen.count]) |*line, *buffer, len|
        line.* = buffer[0..len];
    errdefer for (lines[0..seen.count]) |line| std.debug.print("{s}\n", .{line});
    const dlg = std.fmt.comptimePrint("shown {d}", .{@backingInt(M.View.Dlg)});
    const home = std.fmt.comptimePrint("shown {d}", .{@backingInt(M.View.Home)});
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{
        home,
        dlg,
        "rejected the payload is NULL",
        home,
    }), lines[0..seen.count]);
}
