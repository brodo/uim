//! Running out of memory in the runtime: every allocation of a session on
//! the machine in oom.ziggy is made to fail once. Each must report
//! `error.OutOfMemory` and leak nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const g = @import("oom_machine");
const Rt = uim.Runtime(g);
const Event = Rt.Event;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// An app core that allocates in every hook that is given an allocator.
const App = struct {
    ok: bool = true,

    pub fn state(app: *App, _: Allocator) !g.types.State {
        return .{ .ok = app.ok, .forms = .{ .F = .{ .valid = true } } };
    }

    pub fn prepare(_: *App, a: Allocator, call: *const Rt.OpCall) !Rt.Prepared {
        switch (call.op) {
            .@"Op.Pure" => return .none,
            .@"Op.Bad" => return .{ .fail = .{ .name = "E.Bad", .cause = try a.dupe(u8, "prepare said no") } },
            inline else => |op| {
                const request: g.types.Subject = .{ .op = try a.dupe(u8, @tagName(op)) };
                return .{ .request = @unionInit(g.Request, @tagName(op), request) };
            },
        }
    }

    pub fn subject(_: *App, a: Allocator, call: *const Rt.OpCall) !g.Subject {
        switch (call.op) {
            inline .@"Op.Pure", .@"Op.Bad" => |op| return @unionInit(g.Subject, @tagName(op), {}),
            inline else => |op| return @unionInit(g.Subject, @tagName(op), .{ .op = try a.dupe(u8, @tagName(op)) }),
        }
    }

    pub fn viewModel(_: *App, a: Allocator, frame: Rt.Frame) !g.ViewModel {
        var title: g.types.Title = .{ .title = try a.dupe(u8, @tagName(frame.view)) };
        if (frame.params == .Dlg) {
            const entries = try a.alloc(uim.machine.Entry([]const u8), 1);
            entries[0] = .{ .key = "id", .value = try a.dupe(u8, frame.params.Dlg.id) };
            title.params = entries;
        }
        switch (frame.view) {
            inline else => |view| return @unionInit(g.ViewModel, @tagName(view), title),
        }
    }

    pub fn slice(_: *App, a: Allocator, _: Rt.Frame, list: g.List, _: usize, limit: usize) ![]const g.Item {
        const rows = try a.alloc(g.Item, limit);
        for (rows) |*row| row.* = .{ .rows = .{ .name = try a.dupe(u8, @tagName(list)) } };
        return rows;
    }

    pub fn onExternal(app: *App, notification: g.Notification) !void {
        app.ok = notification.watcher.ok;
    }
};

fn expectEvent(tag: std.meta.Tag(Event), ev: Event) !void {
    if (ev == .failed) std.debug.print("failed: {s}: {s}\n", .{ ev.failed.name, ev.failed.cause });
    if (ev == .rejected and tag != .rejected) std.debug.print("rejected: {s}\n", .{ev.rejected.reason});
    try expectEqual(tag, std.meta.activeTag(ev));
}

fn expectView(view: g.View, ev: Event) !void {
    try expectEvent(.shown, ev);
    try expectEqual(view, ev.shown.view);
}

/// The id of the one request started since the last call that is still in flight.
fn started(rt: *Rt) !u64 {
    const requests = try rt.takeStarted();
    try expectEqual(1, requests.len);
    return requests[0].call.id;
}

/// A session that goes through every kind of message. `gpa` is the runtime's allocator.
fn session(gpa: Allocator) !void {
    var app: App = .{};
    const rt = try Rt.create(gpa, .of(&app), .{});
    defer rt.destroy();
    // Whatever ran out of memory, the runtime can still be asked and destroyed.
    errdefer {
        _ = rt.refresh() catch {};
        _ = rt.availableActions() catch {};
        _ = rt.violatedInvariants() catch {};
    }

    // A blocking start, then a dialog with params and a form.
    try expectEvent(.waiting, try rt.start());
    try expectView(.Home, try rt.resolve(try started(rt), .{ .result = .{ .@"Op.Init" = {} } }));
    try expectView(.Dlg, try rt.send(.open, .{ .Id = .{ .id = "x1" } }, null));
    try expectView(.Dlg, try rt.edit(.{ .F = .{ .name = "a" } }, null));
    try expect(try rt.isAvailable(.submit));
    try expectEqual(0, (try rt.violatedInvariants()).len);

    // A route to a blocking, cancellable operation with params, progress and a result.
    try expectView(.Dlg, try rt.send(.submit, .none, null));
    const save = try started(rt);
    try expectView(.Dlg, try rt.progress(save, .{ .@"Op.Save" = .{ .percent = 50 } }));
    try expect(try rt.cancel(save) != null);
    try expectEvent(.rejected, try rt.send(.close, .none, null)); // busy
    try expectView(.Home, try rt.resolve(save, .{ .result = .{ .@"Op.Save" = .{ .tags = &.{ "a", "b" } } } }));

    // A concurrent operation, replaced by a newer request for it.
    try expectView(.Home, try rt.send(.load, .none, null));
    try expectView(.Home, try rt.send(.load, .none, null));
    try expectView(.Home, try rt.resolve(try started(rt), .{ .result = .{ .@"Op.Load" = {} } }));

    // A detached operation that fails with data and follows the error route.
    try expectView(.Home, try rt.send(.sync, .none, null));
    const sync = try started(rt);
    const failure: Rt.Outcome = .{ .failure = .{
        .name = "E.Net",
        .cause = "offline",
        .data = .{ .@"E.Net" = .{ .op = "sync" } },
    } };
    try expectView(.Err, try rt.resolve(sync, failure));
    try expectView(.Home, try rt.send(.close, .none, null));

    // A task, an operation without a request, and one that fails in `prepare`.
    try expectView(.Home, try rt.startTask(.Tick));
    try expectView(.Home, try rt.resolve(try started(rt), .{ .result = .{ .@"Op.Tick" = {} } }));
    try expectView(.Home, try rt.send(.pure, .none, null));
    try expectView(.Err, try rt.send(.bad, .none, null));
    try expectView(.Err, try rt.refresh());
    try expectView(.Home, try rt.send(.close, .none, null));

    // A view that loses its ground, a slice, rejections, and the end.
    try expectView(.Dlg, try rt.send(.open, .{ .Id = .{ .id = "x1" } }, null));
    try expectView(.Home, try rt.notify(.{ .watcher = .{ .ok = false } }));
    var window: std.heap.ArenaAllocator = .init(gpa);
    defer window.deinit();
    try expectEqual(3, (try rt.slice(window.allocator(), .rows, 0, 3, null)).?.len);
    try expectEvent(.rejected, try rt.send(.load, .none, 0));
    try expectEvent(.rejected, try rt.send(.open, .none, null)); // the payload lacks "id"
    try expectEvent(.rejected, try rt.send(.submit, .none, null)); // Home has no such action
    try expectEvent(.rejected, try rt.startTask(.Tick)); // its `when` no longer holds
    try expectEvent(.finished, try rt.send(.quit, .none, null));
}

test "a runtime session" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, session, .{});
}
