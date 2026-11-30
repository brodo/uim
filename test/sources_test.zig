//! The sources of a machine on the runtime: a source is on once per request
//! the app core gives while its condition holds, each request a run with an
//! id, which the driver hears of; a message of a source names its run; a run
//! that ends by itself is off until its request is given anew
//! (ui-machine-format.md, section 7.3).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct { open: bool };
pub const Folder = struct { path: []const u8 };
pub const Nothing = struct {};

pub const conditions = struct {
    pub fn isOpen(open: bool) bool {
        return open;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .conditions = &.{.{ .name = .isOpen, .reads = &.{.state(.open)} }},
    .holds = conditions,
    .other_errors = &.{.Gone},
    .notifications = &.{
        .{ .name = .changed, .type = Folder },
        .{ .name = .rang, .type = Nothing },
        .{ .name = .activated, .type = Nothing },
    },
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .quit, .do = .quit }} }},
    .operations = &.{.{ .name = .@"Op.Fetch", .then = .stay, .mode = .concurrent, .effects = &.{.Fetch} }},
    .effects = &.{.{ .name = .Fetch }},
    .tasks = &.{
        .{ .name = .AutoFetch, .op = .@"Op.Fetch", .when = .isOpen },
        .{ .name = .Sweep, .op = .@"Op.Fetch" },
    },
    .sources = &.{
        // A folder per request, while open.
        .{ .name = .Watch, .posts = &.{.changed}, .when = .isOpen, .request = Folder, .runs = .many },
        // An interval, while open.
        .{ .name = .Due, .starts = &.{.AutoFetch}, .when = .isOpen, .request = uim.Every },
        // Without a type of request or a condition: on while a view is open.
        .{ .name = .Bell, .posts = &.{.rang} },
    },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);

/// How many times the runtime asked an app core of this file for the requests of a source.
var sources_asked: usize = 0;

/// The app core: the folders it watches while open, and what its hooks heard.
const App = struct {
    arena: std.heap.ArenaAllocator = .init(gpa),
    open: bool = false,
    folders: []const Folder = &.{},
    /// The interval of `Due`, a source of one run, or none.
    due: ?uim.Every = .{ .milliseconds = 300_000 },
    heard: std.ArrayList(u8) = .empty,

    fn note(app: *App, comptime format: []const u8, args: anytype) void {
        must(app.heard.print(app.arena.allocator(), format ++ ";", args));
    }

    pub fn state(app: *const App, _: Allocator, _: []const Rt.Running) State {
        return .{ .open = app.open };
    }

    pub fn sources(
        app: *const App,
        _: Allocator,
        comptime source: M.Source,
        _: ?M.WindowRef,
    ) M.SourceRequestsOf(source) {
        sources_asked += 1;
        return switch (source) {
            .Watch => app.folders,
            .Due => app.due,
            .Bell => unreachable, // without a type of request
        };
    }

    pub fn step(app: *App, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last == null) return .{ .Fetch = {} };
        app.note("fetched", .{});
        return .done;
    }

    pub fn onExternal(
        app: *App,
        comptime kind: M.NotificationKind,
        _: ?M.WindowRef,
        data: M.NotificationOf(kind),
    ) void {
        if (kind == .changed) app.note("changed {s}", .{data.path}) else app.note("{t}", .{kind});
    }

    pub fn onSourceEnded(
        app: *App,
        comptime source: M.Source,
        _: ?M.WindowRef,
        request: M.SourceRequestOf(source),
        err: ?Rt.OpError,
    ) void {
        const name = if (err) |e| @tagName(e.name) else "-";
        if (source == .Watch) {
            app.note("ended {s} {s}", .{ request.path, name });
        } else app.note("ended {t} {s}", .{ source, name });
    }
};

/// A session: the runtime, its app core, and what the runtime turned on and off, as text.
const Session = struct {
    app: App = .{},
    rt: @import("one_window.zig").OneWindow(M) = undefined,

    fn create() *Session {
        const s = must(gpa.create(Session));
        s.* = .{};
        s.rt = .create(gpa, .of(&s.app));
        return s;
    }

    fn destroy(s: *Session) void {
        s.rt.destroy();
        s.app.heard.deinit(s.app.arena.allocator());
        s.app.arena.deinit();
        gpa.destroy(s);
    }

    /// What the runtime turned on and off since it was last asked, as `+Watch 2 a` and `-Due 4`.
    fn switched(s: *Session) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        const a = s.app.arena.allocator();
        for (s.rt.takeSources()) |sw| {
            const sign: u8, const r = switch (sw) {
                .on => |r| .{ '+', r },
                .off => |r| .{ '-', r },
            };
            if (out.items.len != 0) try out.append(a, ' ');
            try out.print(a, "{c}{t} {d}", .{ sign, r.source, r.id });
            switch (r.request) {
                .Watch => |folder| try out.print(a, " {s}", .{folder.path}),
                .Due => |every| try out.print(a, " {d}", .{every.milliseconds}),
                .Bell => {},
            }
        }
        return out.items;
    }

    /// The id of the run of `source` that is on, of the folder `path` for Watch.
    fn idOf(s: *Session, source: M.Source, path: ?[]const u8) u64 {
        for (s.rt.runsOn(s.app.arena.allocator())) |r| {
            if (r.source != source) continue;
            if (path) |p| if (!std.mem.eql(u8, r.request.Watch.path, p)) continue;
            return r.id;
        }
        unreachable;
    }
};

test "the compiled machine names its sources, what each posts and starts, and the type of its request" {
    const ids = .{ @backingInt(M.Source.Watch), @backingInt(M.Source.Due), @backingInt(M.Source.Bell) };
    try expectEqual(.{ 0, 1, 2 }, ids);
    try expectEqual(Folder, M.SourceRequestOf(.Watch));
    try expectEqual(uim.Every, M.SourceRequestOf(.Due));
    try expectEqual(void, M.SourceRequestOf(.Bell));
    const tables = M.machine.sources;
    try expectEqualStrings("Due", tables[1].name);
    try std.testing.expectEqualSlices(uim.machine.Index, &.{@backingInt(M.NotificationKind.changed)}, tables[0].posts);
    try std.testing.expectEqualSlices(uim.machine.Index, &.{@backingInt(M.Task.AutoFetch)}, tables[1].starts);
    try expect(tables[0].requested and !tables[2].requested);
    try expectEqual(.Watch, M.sourceOfKind(.changed).?);
    try expectEqual(null, M.sourceOfKind(.activated));
    try expectEqual(.Due, M.sourceOfTask(.AutoFetch).?);
    try expectEqual(null, M.sourceOfTask(.Sweep));
    try expectEqual(.isOpen, comptime M.conditions.sourceWhenOf(.Watch).?);
    try expectEqual(null, comptime M.conditions.sourceWhenOf(.Bell));
    const open: State = .{ .open = true };
    try expect(M.conditions.sourceWhen(.Watch, .{ .state = &open, .view = @as(?M.View, .Home) }));
    try expect(M.conditions.sourceWhen(.Bell, .{ .state = &State{ .open = false }, .view = @as(?M.View, .Home) }));
    // The request of a source crosses the C ABI, named by its place.
    const every_at = comptime for (M.crossing) |c| {
        if (c.T == uim.Every) break c.at;
    } else unreachable;
    try expectEqualStrings("sources.Due.request", every_at);
}

test "a simulation has a point for each source turned on and off, on twice for one of many runs, and ended" {
    const S = uim.sim.Simulation(M);
    var on: usize = 0;
    var off: usize = 0;
    var twice: usize = 0;
    var ended: usize = 0;
    for (S.points) |p| switch (p) {
        .source_on => on += 1,
        .source_off => off += 1,
        .source_twice => |source| {
            try expectEqual(.Watch, source);
            twice += 1;
        },
        // A run ends by itself but one `uim.host.every` runs, which the simulator never ends.
        .source_ended => |source| {
            try expect(source != .Due);
            ended += 1;
        },
        else => {},
    };
    try expectEqual(.{ 3, 3, 1, 2 }, .{ on, off, twice, ended });
    try expectEqual(.many, M.machine.sources[@backingInt(M.Source.Watch)].runs);
    try expectEqual(.one, M.machine.sources[@backingInt(M.Source.Due)].runs);
    try expectEqual(?uim.Every, M.SourceRequestsOf(.Due));
    try expectEqual([]const Folder, M.SourceRequestsOf(.Watch));
}

test "a source of one run whose request changes is never on twice, and none is no run" {
    const Twice = struct {
        on: usize = 0,
        twice: usize = 0,
        fn took(ptr: *anyopaque, way: Rt.Way) void {
            const w: *@This() = @ptrCast(@alignCast(ptr));
            switch (way) {
                .source_on => |source| w.on += @intFromBool(source == .Due),
                .source_twice => w.twice += 1,
                else => {},
            }
        }
    };
    const s = Session.create();
    defer s.destroy();
    var ways: Twice = .{};
    s.rt.inner.probe = .{ .ptr = &ways, .took = Twice.took };
    _ = s.rt.start();
    s.app.open = true;
    _ = s.rt.refresh();
    try expectEqualStrings("+Bell 1 +Due 2 300000", try s.switched());
    // The interval changes: the run of the old one is turned off before that of the new one is on.
    s.app.due = .{ .milliseconds = 60_000 };
    _ = s.rt.refresh();
    try expectEqualStrings("-Due 2 300000 +Due 3 60000", try s.switched());
    s.app.due = null;
    _ = s.rt.refresh();
    try expectEqualStrings("-Due 3 60000", try s.switched());
    try expectEqual(.{ 2, 0 }, .{ ways.on, ways.twice });
}

const rejected = @import("queries.zig").rejected;

test "a source without a request or a condition is on once while a view is open, and off after quit" {
    const s = Session.create();
    defer s.destroy();
    try expectEqualStrings("", try s.switched());
    _ = s.rt.start();
    try expectEqualStrings("+Bell 1", try s.switched());
    _ = s.rt.refresh();
    try expectEqualStrings("", try s.switched());
    try expect(s.rt.send(.quit, {}, null) == .finished);
    try expectEqualStrings("-Bell 1", try s.switched());
    try expectEqual(0, s.rt.runsOn(s.app.arena.allocator()).len);
}

test "a source is on once per request while its condition holds, and its runs are compared by their request" {
    const s = Session.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = try s.switched();
    // Closed: the condition doesn't hold, and no request is asked for.
    s.app.folders = &.{.{ .path = "a" }};
    _ = s.rt.refresh();
    try expectEqualStrings("", try s.switched());
    // Open: a run per request, a request given twice one run; the interval's one.
    s.app.open = true;
    s.app.folders = &.{ .{ .path = "a" }, .{ .path = "b" }, .{ .path = "a" } };
    _ = s.rt.refresh();
    try expectEqualStrings("+Watch 2 a +Watch 3 b +Due 4 300000", try s.switched());
    // A request no longer given is off, a new one on, one given again runs on under its id.
    s.app.folders = &.{ .{ .path = "c" }, .{ .path = "b" } };
    _ = s.rt.refresh();
    try expectEqualStrings("-Watch 2 a +Watch 5 c", try s.switched());
    s.app.folders = &.{ .{ .path = "b" }, .{ .path = "c" } };
    _ = s.rt.refresh();
    try expectEqualStrings("", try s.switched());
    // Closed: every run of a source with the condition is off.
    s.app.open = false;
    _ = s.rt.refresh();
    try expectEqualStrings("-Watch 3 b -Watch 5 c -Due 4 300000", try s.switched());
}

test "a message of a source names its run, and one of a run that is off or of another source is refused" {
    const s = Session.create();
    defer s.destroy();
    _ = s.rt.start();
    s.app.open = true;
    s.app.folders = &.{.{ .path = "a" }};
    _ = s.rt.refresh();
    const watch = s.idOf(.Watch, "a");
    const due = s.idOf(.Due, null);
    const bell = s.idOf(.Bell, null);
    try expect(s.rt.post(watch, .{ .changed = .{ .path = "a/x" } }) == .shown);
    try expect(s.rt.post(bell, .{ .rang = .{} }) == .shown);
    // A kind its source doesn't post, and a run the runtime never turned on.
    try expectEqual(.wrong_source, try rejected(s.rt.post(watch, .{ .rang = .{} })));
    try expectEqual(.post, std.meta.activeTag(s.rt.post(watch, .{ .rang = .{} }).rejected.message));
    try expectEqual(.unknown_request, try rejected(s.rt.post(99, .{ .rang = .{} })));
    // A kind a source posts doesn't come with `notify`; one no source posts does.
    try expectEqual(.wrong_source, try rejected(s.rt.notify(.{ .changed = .{ .path = "a" } })));
    try expect(s.rt.notify(.{ .activated = .{} }) == .shown);
    // A task a source starts comes with a run of it; one no source starts with `start_task`.
    try expectEqual(.wrong_source, try rejected(s.rt.startTask(.AutoFetch)));
    try expectEqual(.wrong_source, try rejected(s.rt.postTask(watch, .AutoFetch)));
    try expectEqual(.wrong_source, try rejected(s.rt.postTask(due, .Sweep)));
    try expect(s.rt.postTask(due, .AutoFetch) == .shown);
    const fetch = s.rt.takeStarted()[0];
    try expectEqual(.AutoFetch, fetch.call.task.?);
    try expectEqual(.already_running, try rejected(s.rt.postTask(due, .AutoFetch)));
    _ = s.rt.resolve(fetch.call.id, fetch.step, .{ .result = .Fetch });
    try expect(s.rt.startTask(.Sweep) == .shown);
    // Off, its messages are refused.
    s.app.folders = &.{};
    _ = s.rt.refresh();
    try expectEqual(.run_off, try rejected(s.rt.post(watch, .{ .changed = .{ .path = "a/y" } })));
    try expectEqualStrings("changed a/x;rang;activated;fetched;", s.app.heard.items);
}

test "a message refused before it began asks the app core for no source" {
    const s = Session.create();
    defer s.destroy();
    _ = s.rt.start();
    s.app.open = true;
    s.app.folders = &.{.{ .path = "a" }};
    _ = s.rt.refresh();
    const asked = sources_asked;
    try expect(asked != 0);
    // A call the runtime never handed out, and a message its driver could not read.
    try expectEqual(.unknown_request, try rejected(s.rt.resolve(99, 1, .{ .result = .Fetch })));
    try expectEqual(.unreadable, try rejected(s.rt.refuse(.{ .message = .{ .send = null }, .reason = .unreadable })));
    try expectEqual(asked, sources_asked);
}

test "a run that ends by itself is off, and on again once its request is given anew or its condition holds anew" {
    const s = Session.create();
    defer s.destroy();
    _ = s.rt.start();
    s.app.open = true;
    s.app.folders = &.{ .{ .path = "a" }, .{ .path = "b" } };
    _ = s.rt.refresh();
    _ = try s.switched();
    const a = s.idOf(.Watch, "a");
    const b = s.idOf(.Watch, "b");
    // The driver tells of the end: the hook hears of it with its error, and nothing is turned off.
    try expect(s.rt.endRun(a, .{ .name = .Gone, .cause = "deleted" }) == .shown);
    try expectEqualStrings("ended a Gone;", s.app.heard.items);
    try expectEqualStrings("", try s.switched());
    try expectEqual(.run_off, try rejected(s.rt.post(a, .{ .changed = .{ .path = "a" } })));
    // Given again, it stays off; given after a message without it, it is on, under a new id.
    _ = s.rt.refresh();
    try expectEqualStrings("", try s.switched());
    s.app.folders = &.{.{ .path = "b" }};
    _ = s.rt.refresh();
    s.app.folders = &.{ .{ .path = "a" }, .{ .path = "b" } };
    _ = s.rt.refresh();
    try expectEqualStrings("+Watch 5 a", try s.switched());
    // One whose condition holds anew is on again too.
    try expect(s.rt.endRun(b, null) == .shown);
    s.app.open = false;
    _ = s.rt.refresh();
    s.app.open = true;
    _ = s.rt.refresh();
    try expectEqualStrings("-Watch 5 a -Due 4 300000 +Watch 6 a +Watch 7 b +Due 8 300000", try s.switched());
    // The end of a run that is off is a race: nothing hears of it.
    try expect(s.rt.endRun(b, null) == .shown);
    try expectEqualStrings("ended a Gone;ended b -;", s.app.heard.items);
    try expectEqual(.unknown_request, try rejected(s.rt.endRun(42, null)));
}

test "the probe hears of a run turned on and off, and of a source on twice" {
    const Ways = struct {
        on: usize = 0,
        off: usize = 0,
        twice: usize = 0,
        fn took(ptr: *anyopaque, way: Rt.Way) void {
            const w: *@This() = @ptrCast(@alignCast(ptr));
            switch (way) {
                .source_on => w.on += 1,
                .source_off => w.off += 1,
                .source_twice => |source| {
                    std.debug.assert(source == .Watch);
                    w.twice += 1;
                },
                else => {},
            }
        }
    };
    const s = Session.create();
    defer s.destroy();
    var ways: Ways = .{};
    s.rt.inner.probe = .{ .ptr = &ways, .took = Ways.took };
    _ = s.rt.start();
    s.app.open = true;
    s.app.folders = &.{ .{ .path = "a" }, .{ .path = "b" } };
    _ = s.rt.refresh();
    s.app.open = false;
    _ = s.rt.refresh();
    try expectEqual(4, ways.on);
    try expectEqual(3, ways.off);
    try expectEqual(1, ways.twice);
}
