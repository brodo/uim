//! The typed runtime's behaviour on small machines (ui-machine-format.md).
//! The machines are in runtime_machines.zig; build.zig generates each one.
//! The test acts as the host: it runs requests through a scripted executor
//! and resolves them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const rt_bare = @import("rt_bare");
const rt_navigation = @import("rt_navigation");
const rt_actions = @import("rt_actions");
const rt_requires = @import("rt_requires");
const rt_unrouted = @import("rt_unrouted");
const rt_loop = @import("rt_loop");
const rt_error_loop = @import("rt_error_loop");
const rt_no_ground = @import("rt_no_ground");
const rt_hooks = @import("rt_hooks");
const rt_lists = @import("rt_lists");
const rt_view_models = @import("rt_view_models");
const rt_subjects = @import("rt_subjects");
const rt_quit = @import("rt_quit");
const rt_form = @import("rt_form");
const rt_requests = @import("rt_requests");
const rt_tasks = @import("rt_tasks");
const rt_revisions = @import("rt_revisions");
const rt_modes = @import("rt_modes");
const rt_error_data = @import("rt_error_data");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What a hook returns instead of the case it was asked for.
const Wrong = enum { nothing, request, subject, view_model, item };

/// The app core and the executor for tests on the machine `M`: every
/// operation becomes one request.
fn World(comptime M: type) type {
    return struct {
        const Self = @This();
        const R = uim.Runtime(M);
        const Failure = union(enum) { op_error: R.OpError, crash };

        a: Allocator,
        live: M.types.State = .{ .ok = true, .forms = .{} },
        pure: []const M.Operation = &.{},
        /// "Op.A {json}" for a result, "Op.A null" for none, "Op.A Name" for an error.
        applied: std.ArrayList([]const u8) = .empty,
        opened: std.ArrayList(M.View) = .empty,
        closed: std.ArrayList(M.View) = .empty,
        /// "F {json}" for the fields of each edit.
        edits: std.ArrayList([]const u8) = .empty,
        /// What `onProgress` got, as JSON text.
        progress: std.ArrayList([]const u8) = .empty,
        /// Operations the executor ran, with the params of their call.
        calls: std.ArrayList(struct { op: M.Operation, params: M.OpParams }) = .empty,
        /// The next request for an operation fails like this.
        fail: std.AutoHashMapUnmanaged(M.Operation, Failure) = .empty,
        /// The hook with this name fails with error.Boom.
        boom: []const u8 = "",
        prepare_fails: ?R.OpError = null,
        /// The data of the last error `applyError` got, as JSON text.
        error_data: []const u8 = "",
        /// Views whose view model names the view.
        named_views: []const M.View = &.{},
        /// The `n` of the rows `slice` returns.
        rows: []const ?i64 = &.{},
        /// The `repo` of the subject of an operation that has one.
        subject_repo: []const u8 = "",
        /// The `n` of a result that has one.
        n: ?i64 = null,
        wrong: Wrong = .nothing,

        fn check(w: *Self, comptime hook: []const u8) !void {
            if (std.mem.eql(u8, w.boom, hook)) return error.Boom;
        }

        pub fn state(w: *Self, _: Allocator) !M.types.State {
            try w.check("state");
            return w.live;
        }

        pub fn prepare(w: *Self, _: Allocator, call: *const R.OpCall) !R.Prepared {
            if (comptime M.machine.operations.len == 0) unreachable;
            try w.check("prepare");
            if (w.prepare_fails) |e| return .{ .fail = e };
            for (w.pure) |p| if (p == call.op) return .none;
            if (w.wrong == .request) return .{ .request = other(M.Request, call.op) };
            switch (call.op) {
                inline else => |op| {
                    const Case = @FieldType(M.Request, @tagName(op));
                    const request: Case = if (Case == void) {} else .{ .op = @tagName(op) };
                    return .{ .request = @unionInit(M.Request, @tagName(op), request) };
                },
            }
        }

        pub fn apply(w: *Self, call: *const R.OpCall, result: ?M.Result) !void {
            try w.check("apply");
            const text = if (result) |r| try caseJson(w.a, r) else "null";
            try w.applied.append(w.a, try w.a.print("{t} {s}", .{ call.op, text }));
        }

        pub fn applyError(w: *Self, call: *const R.OpCall, err: R.OpError) !void {
            try w.check("applyError");
            try w.applied.append(w.a, try w.a.print("{t} {s}", .{ call.op, err.name }));
            w.error_data = if (err.data) |d| try caseJson(w.a, d) else "";
        }

        pub fn onProgress(w: *Self, _: *const R.OpCall, data: M.Progress) !void {
            try w.check("onProgress");
            try w.progress.append(w.a, try caseJson(w.a, data));
        }

        pub fn subject(w: *Self, _: Allocator, call: *const R.OpCall) !M.Subject {
            if (w.wrong == .subject) return other(M.Subject, call.op);
            switch (call.op) {
                inline else => |op| {
                    const Case = @FieldType(M.Subject, @tagName(op));
                    const value: Case = if (Case == void) {} else .{ .repo = w.subject_repo };
                    return @unionInit(M.Subject, @tagName(op), value);
                },
            }
        }

        pub fn viewModel(w: *Self, _: Allocator, frame: R.Frame) !M.ViewModel {
            try w.check("viewModel");
            if (w.wrong == .view_model) return other(M.ViewModel, frame.view);
            const named = std.mem.indexOfScalar(M.View, w.named_views, frame.view) != null;
            switch (frame.view) {
                inline else => |view| {
                    const Case = @FieldType(M.ViewModel, @tagName(view));
                    const model: Case = if (Case == void) {} else .{ .view = if (named) @tagName(view) else null };
                    return @unionInit(M.ViewModel, @tagName(view), model);
                },
            }
        }

        pub fn slice(w: *Self, a: Allocator, _: R.Frame, list: M.List, _: usize, _: usize) ![]const M.Item {
            try w.check("slice");
            if (comptime !@hasField(M.Item, "rows")) return error.NoSuchList;
            if (list != .rows) return error.NoSuchList;
            const items = try a.alloc(M.Item, w.rows.len);
            for (items, w.rows) |*item, n| {
                item.* = if (comptime @hasField(M.Item, "cols"))
                    if (w.wrong == .item) .{ .cols = .{ .n = n } } else .{ .rows = .{ .n = n } }
                else
                    .{ .rows = .{ .n = n } };
            }
            return items;
        }

        pub fn edit(w: *Self, fields: M.Fields) !void {
            try w.check("edit");
            const text = try caseJson(w.a, fields);
            try w.edits.append(w.a, try w.a.print("{t} {s}", .{ std.meta.activeTag(fields), text }));
        }

        pub fn onOpen(w: *Self, frame: R.Frame) !void {
            try w.check("onOpen");
            try w.opened.append(w.a, frame.view);
        }

        pub fn onClose(w: *Self, frame: R.Frame) !void {
            try w.check("onClose");
            try w.closed.append(w.a, frame.view);
        }

        pub fn onExternal(w: *Self, notification: M.Notification) !void {
            try w.check("onExternal");
            if (notification.watcher.ok) |ok| w.live.ok = ok;
            if (notification.watcher.x) |x| w.live.x = x;
        }

        /// The result an executor returns for `op`.
        fn resultOf(w: *Self, op: M.Operation) M.Result {
            switch (op) {
                inline else => |o| {
                    const Case = @FieldType(M.Result, @tagName(o));
                    const result: Case = if (Case == void) {} else if (@hasField(Case, "done"))
                        .{ .done = @tagName(o) }
                    else
                        .{ .n = w.n };
                    return @unionInit(M.Result, @tagName(o), result);
                },
            }
        }

        /// The executor: fails as scripted, otherwise the operation's result.
        fn execute(w: *Self, op: M.Operation, params: M.OpParams) !R.Outcome {
            try w.calls.append(w.a, .{ .op = op, .params = try uim.typed.clone(w.a, params) });
            if (w.fail.fetchRemove(op)) |entry| return switch (entry.value) {
                .op_error => |e| .{ .failure = e },
                .crash => .{ .failure = .{ .name = "Internal", .cause = "crash" } },
            };
            return .{ .result = w.resultOf(op) };
        }
    };
}

/// A case of `U` that isn't `tag`'s and holds nothing.
fn other(comptime U: type, tag: std.meta.Tag(U)) U {
    inline for (@typeInfo(U).@"union".field_names, @typeInfo(U).@"union".field_types) |name, Case| {
        if (Case == void and !std.mem.eql(u8, name, @tagName(tag))) return @unionInit(U, name, {});
    }
    unreachable;
}

/// The active case of a tagged union as JSON text, `{}` for a case without a type.
fn caseJson(a: Allocator, value: anytype) ![]const u8 {
    switch (value) {
        inline else => |case| {
            if (@TypeOf(case) == void) return "{}";
            return a.print("{f}", .{std.json.fmt(case, .{ .emit_null_optional_fields = false })});
        },
    }
}

fn Session(comptime M: type) type {
    return struct {
        const Self = @This();
        pub const R = uim.Runtime(M);

        arena: std.heap.ArenaAllocator,
        world: World(M),
        rt: *R,

        fn create() !*Self {
            const gpa = std.testing.allocator;
            const s = try gpa.create(Self);
            errdefer gpa.destroy(s);
            s.arena = .init(gpa);
            errdefer s.arena.deinit();
            s.world = .{ .a = s.arena.allocator() };
            s.rt = try R.create(gpa, R.App.of(&s.world), .{});
            return s;
        }

        fn destroy(s: *Self) void {
            s.rt.destroy();
            s.arena.deinit();
            std.testing.allocator.destroy(s);
        }

        // ---- straight to the runtime ----

        fn send(s: *Self, action: M.Action, payload: M.Payload) !R.Event {
            return s.rt.send(action, payload, null);
        }

        fn sendAt(s: *Self, action: M.Action, revision: u64) !R.Event {
            return s.rt.send(action, .none, revision);
        }

        /// Resolves the request with the result an executor returns for `op`.
        fn resolveOk(s: *Self, id: u64, op: M.Operation) !R.Event {
            return s.rt.resolve(id, .{ .result = s.world.resultOf(op) });
        }

        fn resolveErr(s: *Self, id: u64, name: []const u8) !R.Event {
            return s.rt.resolve(id, .{ .failure = .{ .name = name } });
        }

        fn notify(s: *Self, data: M.types.Watcher) !R.Event {
            return s.rt.notify(.{ .watcher = data });
        }

        // ---- through the host: requests run through the executor at once ----

        fn hstart(s: *Self) !R.Event {
            return s.drive(try s.rt.start());
        }

        fn hsend(s: *Self, action: M.Action, payload: M.Payload) !R.Event {
            return s.drive(try s.send(action, payload));
        }

        fn hnotify(s: *Self, data: M.types.Watcher) !R.Event {
            return s.drive(try s.notify(data));
        }

        fn run(s: *Self, id: u64, op: M.Operation, params: M.OpParams) !R.Event {
            return s.rt.resolve(id, try s.world.execute(op, params));
        }

        fn drive(s: *Self, first: R.Event) !R.Event {
            const a = s.arena.allocator();
            var ev = first;
            while (true) {
                // Resolving a request invalidates the list, so it is copied first.
                const Started = struct { id: u64, op: M.Operation, params: M.OpParams };
                var started: std.ArrayList(Started) = .empty;
                for (try s.rt.takeStarted()) |r|
                    try started.append(a, .{
                        .id = r.call.id,
                        .op = r.call.op,
                        .params = try uim.typed.clone(a, r.call.params),
                    });
                if (started.items.len == 0) return ev;
                for (started.items) |r| ev = try s.run(r.id, r.op, r.params);
            }
        }

        fn stackIs(s: *Self, views: []const M.View) !void {
            try expectEqual(views.len, s.rt.depth());
            for (views, 0..) |v, i| try expectEqual(v, s.rt.frameAt(i).view);
        }

        fn shown(ev: R.Event) !*const R.Shown {
            if (ev != .shown) {
                std.debug.print("expected shown, got {t}", .{ev});
                switch (ev) {
                    .rejected => |r| std.debug.print(": {s}\n", .{r.reason}),
                    .failed => |f| std.debug.print(": {s}: {s}\n", .{ f.name, f.cause }),
                    else => std.debug.print("\n", .{}),
                }
                return error.TestUnexpectedEvent;
            }
            return ev.shown;
        }

        fn rejected(ev: R.Event) !R.Rejected {
            if (ev != .rejected) {
                std.debug.print("expected rejected, got {t}\n", .{ev});
                return error.TestUnexpectedEvent;
            }
            return ev.rejected;
        }

        /// The one request the message behind `ev` started.
        fn requested(s: *Self, ev: R.Event) !*const R.Request {
            if (ev != .shown and ev != .waiting) {
                std.debug.print("expected a request, got {t}\n", .{ev});
                return error.TestUnexpectedEvent;
            }
            const started = try s.rt.takeStarted();
            try expectEqual(1, started.len);
            return started[0];
        }

        fn failed(ev: R.Event) !uim.runtime.Failed {
            if (ev != .failed) {
                std.debug.print("expected failed, got {t}\n", .{ev});
                return error.TestUnexpectedEvent;
            }
            return ev.failed;
        }
    };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

fn expectStrings(expected: []const []const u8, actual: []const []const u8) !void {
    try expectEqual(expected.len, actual.len);
    for (expected, actual) |e, x| try expectEqualStrings(e, x);
}

fn count(list: anytype, item: std.meta.Elem(@TypeOf(list))) usize {
    return std.mem.count(std.meta.Elem(@TypeOf(list)), list, &.{item});
}

// ---- navigation ----

const Nav = Session(rt_navigation);

test "dialogs stack and back pops one" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    _ = try s.hsend(.inner, .none);
    try s.stackIs(&.{ .Home, .Dlg, .Dlg2 });
    try expectEqual(.Dlg, (try Nav.shown(try s.hsend(.close, .none))).view);
    _ = try s.hsend(.inner, .none);
    try expectEqual(.Home, (try Nav.shown(try s.hsend(.home, .none))).view);
    try s.stackIs(&.{.Home});
}

test "a main view replaces the stack" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    _ = try s.hsend(.close, .none);
    _ = try s.hsend(.other, .none);
    try s.stackIs(&.{.Other});
    try expectEqual(1, count(s.world.closed.items, .Home));
}

test "transients close for dialogs, and higher ranks nest" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.fold, .none);
    _ = try s.hsend(.menu, .none);
    try s.stackIs(&.{ .Home, .Fold, .Menu }); // a menu opens over a foldout
    _ = try s.hsend(.fold, .none);
    try s.stackIs(&.{ .Home, .Fold }); // a foldout closes menus and foldouts
    _ = try s.hsend(.dlg, .none);
    try s.stackIs(&.{ .Home, .Dlg }); // a dialog closes transients
}

test "back never pops the main view" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    _ = try s.hsend(.run, .none);
    try s.stackIs(&.{.Home});
}

test "error routes, and the error is cleared on the next action" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = "E.Other", .cause = "boom" } });
    const ev = try Nav.shown(try s.hsend(.fail, .none));
    try expectEqual(.Err, ev.view);
    try expectEqualSlices(ev.stack, &.{ .Home, .Dlg, .Err });
    try expectEqualStrings("E.Other", ev.@"error".?.name);
    try expectEqualStrings("boom", ev.@"error".?.cause);
    try expect((try Nav.shown(try s.hsend(.close, .none))).@"error" == null);
}

test "replace and stay" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = "E.Swap" } });
    try expectEqualSlices((try Nav.shown(try s.hsend(.fail, .none))).stack, &.{ .Home, .Swap });
    _ = try s.hsend(.close, .none);
    _ = try s.hsend(.open, .none);
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = "E.Stay", .cause = "try again" } });
    const ev = try Nav.shown(try s.hsend(.fail, .none));
    try expectEqual(.Dlg, ev.view);
    try expectEqualStrings("E.Stay", ev.@"error".?.name);
    try expectEqual(2, count(s.world.opened.items, .Dlg)); // stay does not reopen the dialog
}

test "an executor crash becomes the error Internal" {
    const s = try Nav.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    try s.world.fail.put(s.world.a, .@"Op.Fails", .crash);
    const ev = try Nav.shown(try s.hsend(.fail, .none));
    try expectEqual(.Err, ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
}

/// Compares two slices of the same type, such as a stack of views with the expected one.
fn expectEqualSlices(actual: anytype, expected: @TypeOf(actual)) !void {
    try std.testing.expectEqualSlices(std.meta.Elem(@TypeOf(actual)), expected, actual);
}

// ---- actions ----

const Act = Session(rt_actions);

test "when follows the live state and the view" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    try expect(try s.rt.isAvailable(.guarded));
    s.world.live.ok = false;
    _ = try Act.rejected(try s.hsend(.guarded, .none));
    try expectEqual(.Home, (try Act.shown(try s.rt.refresh())).view);
    try expectEqual(0, s.world.calls.items.len);
    try expect(!try s.rt.isAvailable(.notHere));
}

test "view actions override global ones" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    s.world.live.ok = false;
    try expect(!try s.rt.isAvailable(.guarded)); // the view's guarded version wins
    try expect(try s.rt.isAvailable(.g));
    try expectEqualSlices(
        try s.rt.availableActions(),
        &.{ .g, .typed, .withParams, .constant, .byMode, .override },
    );
}

test "an action of another view is rejected" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    try expectContains((try Act.rejected(try s.hsend(.submit, .none))).reason, "no action");
}

test "the payload is the case of the action's type, and routes can read it" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    const takes_n = "invalid payload: typed takes N, not ";
    try expectEqualStrings(takes_n ++ "none", (try Act.rejected(try s.hsend(.typed, .none))).reason);
    try expectEqualStrings(takes_n ++ "X", (try Act.rejected(try s.hsend(.typed, .{ .X = .{ .x = "1" } }))).reason);
    const guarded = try Act.rejected(try s.hsend(.guarded, .{ .N = .{ .n = 7 } }));
    try expectEqualStrings("invalid payload: guarded takes none, not N", guarded.reason);
    try expectEqual(0, s.world.calls.items.len);
    try expectEqual(.Small, (try Act.shown(try s.hsend(.typed, .{ .N = .{ .n = 7 } }))).view);
    const s2 = try Act.create();
    defer s2.destroy();
    _ = try s2.hstart();
    try expectEqual(.Big, (try Act.shown(try s2.hsend(.typed, .{ .N = .{ .n = 70 } }))).view);
}

test "a route reads the payload, not the action's constants" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    try expectEqual(.Small, (try Act.shown(try s.hsend(.constant, .none))).view);
    const s2 = try Act.create();
    defer s2.destroy();
    _ = try s2.hstart();
    try expectEqual(.Big, (try Act.shown(try s2.hsend(.byMode, .{ .Mode = .{ .mode = "x" } }))).view);
}

test "params reach the opened view and operations" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    const ev = try Act.shown(try s.hsend(.withParams, .{ .X = .{ .x = "1" } }));
    try expectEqualStrings("squash", ev.params.D.mode.?);
    try expectEqualStrings("1", ev.params.D.x.?);
    s.world.live.forms.F = .{ .valid = true };
    _ = try s.hsend(.submit, .none);
    // the operation takes only what it declares
    const call = s.world.calls.items[s.world.calls.items.len - 1];
    try expectEqualStrings("squash", call.params.@"Op.A".mode.?);
}

test "a view holds only the params it declares" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.withParams, .{ .X = .{ .x = "1" } });
    try expect(try s.rt.isAvailable(.onX)); // when may read the top view's params
    try expectEqual({}, (try Act.shown(try s.hsend(.onX, .none))).params.Home); // Home declares none
    _ = try s.hsend(.withParams, .{ .X = .{} });
    try expectEqualStrings("squash", s.rt.top().?.params.D.mode.?);
    try expectEqual(null, s.rt.top().?.params.D.x);
    try expect(!try s.rt.isAvailable(.onX));
}

test "an action can drop params of its view" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.withParams, .{ .X = .{ .x = "1" } });
    const again = (try Act.shown(try s.hsend(.again, .none))).params.D;
    try expectEqualStrings("squash", again.mode.?);
    try expectEqualStrings("1", again.x.?);
    const fresh = (try Act.shown(try s.hsend(.fresh, .none))).params.D;
    try expectEqualStrings("squash", fresh.mode.?);
    try expectEqual(null, fresh.x);
}

test "Shown points at the open view's params, and a closed view's last until the next message" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.withParams, .{ .X = .{ .x = "1" } });
    const closed = s.rt.top().?.params.D.x.?;
    const again = try Act.shown(try s.hsend(.again, .none)); // closes D and opens it from its own params
    try expectEqual(s.rt.top().?.params.D.x.?.ptr, again.params.D.x.?.ptr);
    try expect(closed.ptr != again.params.D.x.?.ptr);
    try expectEqualStrings("1", closed);
}

test "the validForm gate" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.withParams, .{ .X = .{} });
    // a form the state doesn't publish counts as invalid
    try expectContains((try Act.rejected(try s.hsend(.submit, .none))).reason, "form F is not valid");
    s.world.live.forms.F = .{ .valid = false };
    try expect(!try s.rt.isAvailable(.submit));
    s.world.live.forms.F = .{ .valid = true };
    try expectEqual(.Home, (try Act.shown(try s.hsend(.submit, .none))).view);
}

test "an action's then overrides the operation's" {
    const s = try Act.create();
    defer s.destroy();
    _ = try s.hstart();
    try expectEqual(.D, (try Act.shown(try s.hsend(.override, .none))).view);
}

// ---- requires ----

const Req = Session(rt_requires);

test "a view is left when its ground is gone" {
    const s = try Req.create();
    defer s.destroy();
    _ = try s.hstart();
    try expectEqual(.Extra, (try Req.shown(try s.hsend(.extra, .none))).view);
    const revision = s.rt.revision;
    const ev = try Req.shown(try s.hnotify(.{ .ok = false }));
    try expectEqualSlices(ev.stack, &.{.Home});
    try expectEqualSlices(@as([]const @TypeOf(ev.view), s.world.closed.items), &.{ .Home, .Extra });
    try expect(ev.revision > revision); // what the shell sent for Extra is now stale
}

test "a view that may not open is passed over" {
    const s = try Req.create();
    defer s.destroy();
    _ = try s.hstart();
    s.world.live.ok = false;
    try expectEqualSlices((try Req.shown(try s.hsend(.extra, .none))).stack, &.{.Home});
    try expectEqualSlices((try Req.shown(try s.hsend(.ask, .none))).stack, &.{.Home}); // the dialog went back at once
}

test "requires goes back or home" {
    const s = try Req.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.ask, .none);
    try expectEqualSlices((try Req.shown(try s.hsend(.more, .none))).stack, &.{ .Home, .Ask, .More });
    // home closes every dialog
    try expectEqualSlices((try Req.shown(try s.hnotify(.{ .ok = false }))).stack, &.{.Home});
    s.world.live.ok = true;
    _ = try s.hsend(.ask, .none);
    try expectEqualSlices((try Req.shown(try s.hnotify(.{ .ok = false }))).stack, &.{.Home});
}

test "only the top view is checked, then the next one on top" {
    const s = try Req.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.extra, .none);
    _ = try s.hsend(.ask, .none);
    s.world.live.ok = false;
    // Ask goes back, then Extra is on top and leaves too
    try expectEqualSlices((try Req.shown(try s.rt.refresh())).stack, &.{.Home});
}

test "nothing moves while a blocking request is awaited" {
    const s = try Req.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.extra, .none);
    const id = (try s.requested(try s.send(.run, .none))).call.id;
    try expectEqualSlices((try Req.shown(try s.notify(.{ .ok = false }))).stack, &.{.Extra});
    try expectEqualSlices((try Req.shown(try s.resolveOk(id, .@"Op.Slow"))).stack, &.{.Home});
}

// ---- failures ----

test "an unrouted error and a loop fail the machine" {
    const Unrouted = Session(rt_unrouted);
    const s = try Unrouted.create();
    defer s.destroy();
    _ = try s.hstart();
    try s.world.fail.put(s.world.a, .@"Op.X", .{ .op_error = .{ .name = "Unrouted" } });
    try expectEqualStrings("Unrouted", (try Unrouted.failed(try s.hsend(.a, .none))).name);

    const Loop = Session(rt_loop);
    const s2 = try Loop.create();
    defer s2.destroy();
    _ = try s2.hstart();
    try expectEqualStrings("Machine.Loop", (try Loop.failed(try s2.hsend(.loop, .none))).name);
}

test "an error route that leads back to the failing operation fails the machine" {
    const ErrorLoop = Session(rt_error_loop);
    const s = try ErrorLoop.create();
    defer s.destroy();
    _ = try s.hstart();
    s.world.prepare_fails = .{ .name = "E.X" };
    try expectEqualStrings("Machine.Loop", (try ErrorLoop.failed(try s.send(.go, .none))).name);
}

test "a view that loses its ground with nothing below it fails the machine" {
    const NoGround = Session(rt_no_ground);
    const s = try NoGround.create();
    defer s.destroy();
    s.world.live.ok = false;
    const f = try NoGround.failed(try s.rt.start());
    try expectEqualStrings("Internal", f.name);
    try expectContains(f.cause, "no view is below it");
}

test "an error in a hook fails the machine" {
    const Hooks = Session(rt_hooks);
    const hooks = [_][]const u8{
        "onExternal", "onProgress", "edit", "onOpen", "onClose", "viewModel", "state", "slice",
    };
    for (hooks) |hook| {
        const s = try Hooks.create();
        defer s.destroy();
        _ = try s.rt.start();
        var ev: Hooks.R.Event = undefined;
        if (std.mem.eql(u8, hook, "onProgress")) {
            const id = (try s.requested(try s.rt.startTask(.Tick))).call.id;
            s.world.boom = hook;
            ev = try s.rt.progress(id, .{ .@"Op.Bg" = {} });
        } else if (std.mem.eql(u8, hook, "edit")) {
            _ = try s.send(.open, .none);
            s.world.boom = hook;
            ev = try s.rt.edit(.{ .F = .{} }, null);
        } else if (std.mem.eql(u8, hook, "onClose")) {
            _ = try s.send(.open, .none);
            s.world.boom = hook;
            ev = try s.send(.close, .none);
        } else if (std.mem.eql(u8, hook, "slice")) {
            s.world.boom = hook;
            try expect(try s.rt.slice(s.arena.allocator(), .rows, 0, 1, null) == null);
            ev = try s.rt.refresh();
        } else {
            s.world.boom = hook;
            ev = if (std.mem.eql(u8, hook, "onExternal"))
                try s.notify(.{})
            else if (std.mem.eql(u8, hook, "onOpen"))
                try s.send(.open, .none)
            else
                try s.rt.refresh();
        }
        const f = Hooks.failed(ev) catch |e| {
            std.debug.print("hook {s}\n", .{hook});
            return e;
        };
        try expectEqualStrings("Internal", f.name);
        try expectContains(f.cause, hook);
        try expectEqualStrings(f.cause, (try Hooks.failed(try s.notify(.{}))).cause); // a failed machine stays failed
        try expectEqual(0, (try s.rt.availableActions()).len);
        try expect(try s.rt.slice(s.arena.allocator(), .rows, 0, 1, null) == null);
    }
}

// ---- what the types can't hold: the case of another view, operation or list ----

const Lists = Session(rt_lists);

test "a slice for a list the view doesn't have is refused for that call only" {
    const s = try Lists.create();
    defer s.destroy();
    _ = try s.rt.start();
    try std.testing.expectError(error.NoSuchList, s.rt.slice(s.arena.allocator(), .others, 0, 1, null)); // a list of another view
    try std.testing.expectError(error.NoSuchList, s.rt.slice(s.arena.allocator(), .cols, 0, 1, null)); // the app core has none
    try expect(try s.rt.slice(s.arena.allocator(), .rows, 0, 1, null) != null);
    _ = try Lists.shown(try s.rt.refresh()); // the machine runs on
}

test "slice returns the items of the list, and an item of another list fails the machine" {
    const s = try Lists.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.rows = &.{ 1, null };
    const items = (try s.rt.slice(s.arena.allocator(), .rows, 0, 2, null)).?;
    try expectEqual(2, items.len);
    try expectEqual(1, items[0].rows.n.?);
    try expectEqual(null, items[1].rows.n);
    try expect(try s.rt.slice(s.arena.allocator(), .rows, 0, 2, 99) == null); // stale
    s.world.wrong = .item;
    try expect(try s.rt.slice(s.arena.allocator(), .rows, 0, 2, null) == null);
    try expectContains((try Lists.failed(try s.rt.refresh())).cause, "an item of rows in Home is an item of cols");
}

test "a view model of another view fails the machine" {
    const Models = Session(rt_view_models);
    const s = try Models.create();
    defer s.destroy();
    s.world.named_views = &.{.Home};
    try expectEqualStrings("Home", (try Models.shown(try s.rt.start())).view_model.Home.view.?);
    try expectEqual({}, (try Models.shown(try s.send(.open, .none))).view_model.Bare); // no type: nothing to render
    s.world.wrong = .view_model;
    _ = try s.send(.close, .none);
    const cause = (try Models.failed(try s.rt.refresh())).cause;
    try expectContains(cause, "the view model of Home is that of Bare");
}

test "a request carries its subject, and the subject of another operation fails the machine" {
    const Subjects = Session(rt_subjects);
    const s = try Subjects.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.subject_repo = "a";
    try expectEqualStrings("a", (try s.requested(try s.send(.named, .none))).subject.@"Op.Named".repo);
    _ = try s.resolveOk(1, .@"Op.Named");
    try expectEqual({}, (try s.requested(try s.send(.bare, .none))).subject.@"Op.Bare");
    _ = try s.resolveOk(2, .@"Op.Bare");
    s.world.wrong = .subject;
    const cause = (try Subjects.failed(try s.send(.named, .none))).cause;
    try expectContains(cause, "the subject of Op.Named is that of Op.Bare");
}

// ---- sessions ----

const Quit = Session(rt_quit);

test "a notification reaches the app core" {
    const s = try Quit.create();
    defer s.destroy();
    _ = try s.rt.start();
    try expectEqual(null, s.world.live.x);
    _ = try Quit.shown(try s.notify(.{ .x = 1 }));
    try expectEqual(1, s.world.live.x.?);
}

test "quit" {
    const s = try Quit.create();
    defer s.destroy();
    _ = try s.hstart();
    try expect(try s.hsend(.q, .none) == .finished);
    try std.testing.expectError(error.NotRunning, s.send(.q, .none));
    try std.testing.expectError(error.AlreadyStarted, s.rt.start());
}

test "nothing happens before start or after quit" {
    const Form = Session(rt_form);
    const s = try Form.create();
    defer s.destroy();
    try std.testing.expectError(error.NotRunning, s.rt.refresh());
    try std.testing.expectError(error.NotRunning, s.notify(.{ .ok = false }));
    try std.testing.expectError(error.NotRunning, s.rt.edit(.{ .F = .{} }, null));
    try expectEqual(.Home, (try Form.shown(try s.hstart())).view); // the session can still start
    try expect(try s.hsend(.q, .none) == .finished);
    try expect(try s.notify(.{ .ok = false }) == .finished);
    try expect(try s.rt.edit(.{ .F = .{} }, null) == .finished);
    try expect(try s.rt.refresh() == .finished);
    try expect(s.world.live.ok); // the hooks weren't called
    try expectEqual(0, s.world.edits.items.len);
}

// ---- requests and resolve ----

const Requests = Session(rt_requests);

test "an operation becomes one request, and resolve continues" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    const r = try s.requested(try s.send(.run, .none));
    try expectEqual(1, r.call.id);
    try expectEqual(.@"Op.A", r.call.op);
    try expectEqual({}, r.payload.@"Op.A");
    try expectEqual(.run, r.call.action.?);
    try expectEqual(0, s.world.applied.items.len); // nothing applied before the result arrives
    try expectEqual(.Done, (try Requests.shown(try s.resolveOk(1, .@"Op.A"))).view);
    try expectStrings(&.{"Op.A {}"}, s.world.applied.items);
}

test "a blocking request is shown as busy, and comes out of takeStarted once" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    const ev = try Requests.shown(try s.send(.run, .none));
    try expectEqual(.@"Op.A", ev.busy.?);
    try expectEqual(.blocking, ev.running[0].mode);
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len);
    try expectEqual(ev.running[0].id, started[0].call.id);
    try expectEqual(0, (try s.rt.takeStarted()).len);
    _ = try s.rt.refresh();
    try expectEqual(0, (try s.rt.takeStarted()).len);
}

test "busy while a request is pending" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.run, .none);
    try expectEqual(0, (try s.rt.availableActions()).len);
    const r = try Requests.rejected(try s.send(.run, .none));
    try expectContains(r.reason, "busy: waiting for Op.A");
    try std.testing.expectError(error.UnknownRequest, s.resolveOk(99, .@"Op.A"));
}

test "an error outcome reaches applyError and routes" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.run, .none);
    const ev = try Requests.shown(try s.rt.resolve(1, .{ .failure = .{ .name = "Git.Boom", .cause = "bad" } }));
    try expectEqual(.Err, ev.view);
    try expectEqualStrings("Git.Boom", ev.@"error".?.name);
    try expectEqualStrings("bad", ev.@"error".?.cause);
    try expectStrings(&.{"Op.A Git.Boom"}, s.world.applied.items);
}

test "a pure operation runs without a request" {
    const s = try Requests.create();
    defer s.destroy();
    s.world.pure = &.{.@"Op.P"};
    _ = try s.rt.start();
    try expectEqual(.Done, (try Requests.shown(try s.send(.pure, .none))).view);
    try expectStrings(&.{"Op.P null"}, s.world.applied.items);
}

test "prepare can fail early, without a request" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.prepare_fails = .{ .name = "Form.Invalid", .cause = "name taken" };
    const ev = try Requests.shown(try s.send(.check, .none));
    try expectEqual(.Home, ev.view);
    try expectEqualStrings("Form.Invalid", ev.@"error".?.name);
}

test "the request and the result of another operation are the error Internal" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.wrong = .request;
    var ev = try Requests.shown(try s.send(.run, .none));
    try expectEqual(.Err, ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Op.A request is that of Op.P");
    s.world.wrong = .nothing;
    _ = try s.send(.close, .none);
    const id = (try s.requested(try s.send(.run, .none))).call.id;
    ev = try Requests.shown(try s.resolveOk(id, .@"Op.P"));
    try expectEqual(.Err, ev.view);
    try expectContains(ev.@"error".?.cause, "Op.A result is that of Op.P");
    try expectEqualStrings("Op.A Internal", s.world.applied.items[s.world.applied.items.len - 1]);
}

test "Shown carries the view model and the available actions" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.live.ok = false;
    s.world.named_views = &.{.Home};
    const ev = try Requests.shown(try s.rt.refresh());
    try expectEqualStrings("Home", ev.view_model.Home.view.?);
    try expectEqualSlices(ev.actions, &.{ .run, .pure, .check });
}

test "notify updates the app and shows the view again" {
    const s = try Requests.create();
    defer s.destroy();
    _ = try s.rt.start();
    const first = try Requests.shown(try s.notify(.{ .ok = false }));
    try expectEqual(0, count(first.actions, .guarded));
    _ = try s.send(.run, .none);
    const ev = try Requests.shown(try s.notify(.{ .ok = true }));
    try expectEqual(.@"Op.A", ev.busy.?); // shown again while busy, but nothing is clickable
    try expectEqual(0, ev.actions.len);
}

// ---- tasks, progress, cancel, typed requests ----

const Tasks = Session(rt_tasks);

test "a task never navigates and runs beside a blocking request" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    const fg = try s.requested(try s.send(.slow, .none));
    const fg_id = fg.call.id;
    const bg = try s.requested(try s.rt.startTask(.Tick));
    try expect(bg.background() and !fg.background());
    try expectEqual(.Tick, bg.call.task.?);
    const ev = try Tasks.shown(try s.resolveOk(bg.call.id, .@"Op.Bg"));
    try expectEqual(.Home, ev.view);
    try expectEqual(.@"Op.Slow", ev.busy.?);
    try expectEqual(1, ev.running.len);
    try expectEqual(.@"Op.Slow", ev.running[0].op);
    try expectEqual(.Elsewhere, (try Tasks.shown(try s.resolveOk(fg_id, .@"Op.Slow"))).view);
}

test "app core bugs in a task become Internal errors" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    // a reducer bug
    const id = (try s.requested(try s.rt.startTask(.Tick))).call.id;
    s.world.boom = "apply";
    const ev = try Tasks.shown(try s.resolveOk(id, .@"Op.Bg"));
    try expectEqual(.Home, ev.view);
    try expect(ev.@"error" == null);
    try expectStrings(&.{"Op.Bg Internal"}, s.world.applied.items);
    // a bug while building the request
    s.world.boom = "prepare";
    try expectEqual(.Home, (try Tasks.shown(try s.rt.startTask(.Tick))).view);
    try expectEqualStrings("Op.Bg Internal", s.world.applied.items[1]);
    // a task without a request
    s.world.pure = &.{.@"Op.Bg"};
    s.world.boom = "apply";
    try expectEqual(.Home, (try Tasks.shown(try s.rt.startTask(.Tick))).view);
    try expectEqual(3, s.world.applied.items.len);
    // only a bug in applyError fails the machine
    s.world.pure = &.{};
    s.world.boom = "applyError";
    const id2 = (try s.requested(try s.rt.startTask(.Tick))).call.id;
    try expectEqualStrings("Internal", (try Tasks.failed(try s.resolveErr(id2, "Offline"))).name);
}

test "a task's when, and one at a time" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.requested(try s.rt.startTask(.Tick));
    try expectEqualStrings("already running", (try Tasks.rejected(try s.rt.startTask(.Tick))).reason);
    const s2 = try Tasks.create();
    defer s2.destroy();
    _ = try s2.rt.start();
    s2.world.live.ok = false;
    const r = try Tasks.rejected(try s2.rt.startTask(.Tick));
    try expectEqualStrings("task:Tick", r.action);
    try expectEqualStrings("not available in the current state", r.reason);
}

test "progress and cancel" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    const req = try s.requested(try s.send(.slow, .none));
    const id = req.call.id;
    try expect((try Tasks.shown(try s.rt.progress(id, .{ .@"Op.Slow" = .{ .percent = 5 } }))).running[0].cancellable);
    try expectStrings(&.{"{\"percent\":5}"}, s.world.progress.items);
    // The data of another operation never reaches the app core.
    const r = try Tasks.rejected(try s.rt.progress(id, .{ .@"Op.Bg" = {} }));
    try expectEqualStrings("progress:Op.Slow", r.action);
    try expectEqual(1, s.world.progress.items.len);
    try expectEqual(req, (try s.rt.cancel(id)).?);
    try expect((try Tasks.shown(try s.rt.refresh())).running[0].cancelling);
    const ev = try Tasks.shown(try s.resolveErr(id, "Cancelled"));
    try expectEqual(.Home, ev.view);
    try expectEqualStrings("Cancelled", ev.@"error".?.name);
    const run = (try s.requested(try s.send(.run, .none))).call.id;
    try std.testing.expectError(error.NotCancellable, s.rt.cancel(run));
}

test "late messages about a finished request are ignored" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    const id = (try s.requested(try s.send(.slow, .none))).call.id;
    _ = try s.resolveOk(id, .@"Op.Slow");
    try expectEqual(.Elsewhere, (try Tasks.shown(try s.rt.progress(id, .{ .@"Op.Slow" = .{ .percent = 1 } }))).view);
    try expect(try s.rt.cancel(id) == null);
    try expectEqual(.Elsewhere, (try Tasks.shown(try s.resolveOk(id, .@"Op.Slow"))).view);
    try expectStrings(&.{"Op.Slow {}"}, s.world.applied.items); // applied once
    try expectEqual(0, s.world.progress.items.len);
    try std.testing.expectError(error.UnknownRequest, s.rt.progress(99, .{ .@"Op.Bg" = {} })); // never made
}

test "typed request and result" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = try s.rt.start();
    const r = try s.requested(try s.send(.run, .none));
    try expectEqualStrings("Op.A", r.payload.@"Op.A".op);
    try expectEqual(.Elsewhere, (try Tasks.shown(try s.resolveOk(r.call.id, .@"Op.A"))).view);
    try expectStrings(&.{"Op.A {\"done\":\"Op.A\"}"}, s.world.applied.items);
}

// ---- revisions ----

const Revisions = Session(rt_revisions);

test "the revision changes with the view stack only" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(try s.rt.start())).revision;
    const ask = (try Revisions.shown(try s.send(.open, .none))).revision;
    try expect(ask != home);
    try expectEqual(ask, (try Revisions.shown(try s.notify(.{ .ok = false }))).revision); // new data, same views
    try expectEqual(ask, (try Revisions.shown(try s.rt.refresh())).revision);
    try expect((try Revisions.shown(try s.send(.cancel, .none))).revision != ask);
}

test "a second click does not confirm the next dialog" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(try s.rt.start())).revision;
    const ask = (try Revisions.shown(try s.sendAt(.open, home))).revision;
    const first = (try s.requested(try s.sendAt(.submit, ask))).call.id;
    const sure = try Revisions.shown(try s.resolveOk(first, .@"Op.A"));
    try expectEqual(.Sure, sure.view);
    const sure_revision = sure.revision;
    const late = try Revisions.rejected(try s.sendAt(.submit, ask)); // the double click, meant for Ask
    try expectContains(late.reason, "stale");
    try expect(s.rt.pending == null); // Op.B did not start
    try expectEqual(.Sure, s.rt.top().?.view);
    try expectEqual(.@"Op.B", (try s.requested(try s.sendAt(.submit, sure_revision))).call.op);
}

test "edits reach the app core unless stale or the form is gone" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(try s.rt.start())).revision;
    const ask = (try Revisions.shown(try s.send(.open, .none))).revision;
    try expectEqual(.Ask, (try Revisions.shown(try s.rt.edit(.{ .F = .{ .name = "x" } }, ask))).view);
    try expectContains((try Revisions.rejected(try s.rt.edit(.{ .F = .{ .name = "y" } }, home))).reason, "stale");
    _ = try s.send(.cancel, .none);
    const gone = try Revisions.rejected(try s.rt.edit(.{ .F = .{ .name = "z" } }, null));
    try expectEqualStrings("edit:F", gone.action);
    try expectContains(gone.reason, "no open view has the form F");
    try expectStrings(&.{"F {\"name\":\"x\"}"}, s.world.edits.items);
}

// ---- modes ----

const Modes = Session(rt_modes);

test "a detached operation continues at once and keeps other operations out" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.open, .none);
    const ev = try Modes.shown(try s.send(.push, .none));
    try expectEqual(.Home, ev.view); // its `then` (back) ran at once
    try expect(ev.busy == null);
    try expectEqual(1, ev.running.len);
    try expectEqual(.detached, ev.running[0].mode);
    // what could start a blocking operation is disabled
    try expectEqualSlices(ev.actions, &.{ .load, .open, .quit });
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len);
    const push = started[0].call.id;
    try expectEqualStrings("busy: waiting for Op.Push", (try Modes.rejected(try s.send(.save, .none))).reason);
    // even if its route would not
    try expectEqualStrings("busy: waiting for Op.Push", (try Modes.rejected(try s.send(.maybeSave, .none))).reason);
    try expectEqual(.Dlg, (try Modes.shown(try s.send(.open, .none))).view); // navigation goes on
    const done = try Modes.shown(try s.resolveOk(push, .@"Op.Push"));
    try expectEqual(.Dlg, done.view); // success never navigates
    try expectEqual(0, done.running.len);
    try expectStrings(&.{"Op.Push {}"}, s.world.applied.items);
    try expectEqual(1, count(done.actions, .push));
}

test "a detached failure follows its error route when it arrives" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.open, .none);
    _ = try s.send(.push, .none);
    const push = (try s.rt.takeStarted())[0].call.id;
    _ = try s.send(.open, .none);
    const ev = try Modes.shown(try s.resolveErr(push, "Rejected"));
    try expectEqualSlices(ev.stack, &.{ .Home, .Dlg, .Err });
    try expectEqualStrings("Rejected", ev.@"error".?.name);
}

test "the latest concurrent request wins, and its outcome never navigates" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.load, .{ .MaybeN = .{ .n = 1 } });
    const ev = try Modes.shown(try s.send(.load, .{ .MaybeN = .{ .n = 2 } }));
    try expectEqual(1, ev.running.len);
    try expect(ev.busy == null);
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len); // the replaced one no longer needs to run
    try expectEqual(2, started[0].call.payload.MaybeN.n.?);
    const second = started[0].call.id;
    try expectEqual(second, ev.running[0].id);
    s.world.n = 1;
    try expectEqual(.Home, (try Modes.shown(try s.resolveOk(1, .@"Op.Load"))).view); // late: ignored
    try expectStrings(&.{"Op.Load Superseded"}, s.world.applied.items); // the app core was told
    s.world.n = 2;
    _ = try s.resolveOk(second, .@"Op.Load");
    try expectEqualStrings("Op.Load {\"n\":2}", s.world.applied.items[1]);
    _ = try s.send(.load, .{ .MaybeN = .{} });
    const third = (try s.rt.takeStarted())[0].call.id;
    const failed_ev = try Modes.shown(try s.resolveErr(third, "Boom"));
    try expectEqual(.Home, failed_ev.view);
    try expect(failed_ev.@"error" == null);
    try expectEqualStrings("Op.Load Boom", s.world.applied.items[2]);
}

test "a held request outlives its place in the runtime" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.load, .{ .MaybeN = .{ .n = 1 } });
    const first = (try s.rt.takeStarted())[0];
    s.rt.retain(first);
    _ = try s.send(.load, .{ .MaybeN = .{ .n = 2 } }); // replaces it
    try expect(!s.rt.isInFlight(first.call.id));
    try expectEqual(.@"Op.Load", first.call.op);
    try expectEqual(1, first.call.payload.MaybeN.n.?);
    s.rt.release(first);
}

test "a concurrent operation runs beside a blocking one, but not the other way round" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send(.load, .{ .MaybeN = .{} });
    const load = (try s.rt.takeStarted())[0].call.id;
    const save = (try s.requested(try s.send(.save, .none))).call.id;
    // blocking stops every action
    try expectEqualStrings("busy: waiting for Op.Save", (try Modes.rejected(try s.send(.load, .{ .MaybeN = .{} }))).reason);
    try expectEqual(.@"Op.Save", (try Modes.shown(try s.resolveOk(load, .@"Op.Load"))).busy.?);
    try expectEqual(.Other, (try Modes.shown(try s.resolveOk(save, .@"Op.Save"))).view);
}

test "a concurrent operation can continue with a blocking one" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    try expectEqual(.@"Op.Save", (try Modes.shown(try s.send(.loadThenSave, .none))).busy.?);
    const started = try s.rt.takeStarted(); // both, in the order they started
    try expectEqual(2, started.len);
    try expectEqual(.@"Op.Load", started[0].call.op);
    try expectEqual(.@"Op.Save", started[1].call.op);
}

test "quit gets through a blocking request" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.rt.start();
    const save = (try s.requested(try s.send(.save, .none))).call.id;
    try expectEqualSlices(try s.rt.availableActions(), &.{.quit});
    try expect(try s.send(.quit, .none) == .finished);
    try expect(try s.resolveOk(save, .@"Op.Save") == .finished); // its outcome no longer matters
    try expectEqual(0, s.world.applied.items.len);
}

test "the host runs requests the machine doesn't wait for" {
    const s = try Modes.create();
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend(.open, .none);
    try s.world.fail.put(s.world.a, .@"Op.Push", .{ .op_error = .{ .name = "Rejected" } });
    const ev = try Modes.shown(try s.hsend(.push, .none));
    try expectEqualSlices(ev.stack, &.{ .Home, .Err });
    try expectEqualStrings("Rejected", ev.@"error".?.name);
    try expectEqual(1, s.world.calls.items.len);
    try expectEqual(.@"Op.Push", s.world.calls.items[0].op);
}

// ---- error data ----

const ErrorData = Session(rt_error_data);

test "an error with declared data carries the data of its name" {
    const s = try ErrorData.create();
    defer s.destroy();
    _ = try s.rt.start();
    var id = (try s.requested(try s.send(.go, .none))).call.id;
    const conflict: ErrorData.R.OpError = .{
        .name = "E.Conflict",
        .data = .{ .@"E.Conflict" = .{ .files = &.{"a.txt"} } },
    };
    var ev = try ErrorData.shown(try s.rt.resolve(id, .{ .failure = conflict }));
    try expectEqual(.Conflicts, ev.view);
    try expectEqualStrings("{\"files\":[\"a.txt\"]}", s.world.error_data);
    _ = try s.send(.close, .none);

    // The data of another error is an executor bug.
    id = (try s.requested(try s.send(.go, .none))).call.id;
    const wrong: ErrorData.R.OpError = .{ .name = "E.Conflict", .data = .{ .@"E.Lost" = .{ .done = "x" } } };
    ev = try ErrorData.shown(try s.rt.resolve(id, .{ .failure = wrong }));
    try expectEqual(.Err, ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Op.Go E.Conflict: its data is that of E.Lost");
    try expectEqualStrings("Op.Go Internal", s.world.applied.items[1]);
    _ = try s.send(.close, .none);

    // So is no data.
    id = (try s.requested(try s.send(.go, .none))).call.id;
    ev = try ErrorData.shown(try s.resolveErr(id, "E.Conflict"));
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Op.Go E.Conflict: it has no data");
    _ = try s.send(.close, .none);

    // An error without declared data carries none.
    id = (try s.requested(try s.send(.go, .none))).call.id;
    ev = try ErrorData.shown(try s.resolveErr(id, "E.Other"));
    try expectEqualStrings("E.Other", ev.@"error".?.name);
    try expectEqualStrings("", s.world.error_data);
}

test "the data of an error from prepare or from a task is checked too" {
    const s = try ErrorData.create();
    defer s.destroy();
    _ = try s.rt.start();
    s.world.prepare_fails = .{ .name = "E.Conflict" };
    const ev = try ErrorData.shown(try s.send(.go, .none));
    try expectEqual(.Err, ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    _ = try s.send(.close, .none);

    s.world.prepare_fails = null;
    const id = (try s.requested(try s.rt.startTask(.Tick))).call.id;
    _ = try ErrorData.shown(try s.resolveErr(id, "E.Conflict"));
    try expectEqualStrings("Op.Bg Internal", s.world.applied.items[s.world.applied.items.len - 1]);
}

// ---- a machine with nothing but views ----

/// The app core of the machine `bare`, which is also its project for the C ABI.
const BareProject = struct {
    pub const machine = rt_bare;
    const R = uim.Runtime(rt_bare);

    pub fn state(_: *BareProject, _: Allocator) !rt_bare.types.Bare {
        return .{};
    }

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, _: std.Io) !*BareProject {
        return gpa.create(BareProject);
    }

    pub fn destroy(p: *BareProject) void {
        std.testing.allocator.destroy(p);
    }

    pub fn app(p: *BareProject) R.App {
        return .of(p);
    }
};

/// Counts the events of a core, for the test thread.
const Seen = struct {
    io: std.Io,
    shown: std.atomic.Value(u32) = .init(0),
    finished: std.Io.Event = .unset,

    fn onEvent(ctx: ?*anyopaque, event: *const uim.abi.Event) callconv(.c) void {
        const seen: *Seen = @ptrCast(@alignCast(ctx.?));
        if (event.type == .shown) _ = seen.shown.fetchAdd(1, .monotonic);
        if (event.type == .finished) seen.finished.set(seen.io);
    }
};

test "the host, the C ABI and the simulator run a machine with nothing but views" {
    const C = uim.abi.Abi(BareProject);
    inline for (uim.abi.function_names) |name| _ = &@field(C, name);
    var seen: Seen = .{ .io = std.testing.io };
    const core = C.create(Seen.onEvent, null, &seen).?;
    C.start(core);
    C.send(core, 1, @backingInt(rt_bare.View.Home), @backingInt(rt_bare.Action.open), null);
    C.send(core, 2, @backingInt(rt_bare.View.Dlg), @backingInt(rt_bare.Action.close), null);
    C.edit(core, 3, 0, null); // it has no form, no notification and no list: each id is out of range
    C.notify(core, 0, null);
    C.resolve(core, 1, 0, null);
    try std.testing.expectEqual(null, C.slice(core, 3, 0, 0, 1));
    C.send(core, 3, @backingInt(rt_bare.View.Home), @backingInt(rt_bare.Action.quit), null);
    try seen.finished.waitTimeout(seen.io, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    C.destroy(core);
    try std.testing.expectEqual(3, seen.shown.load(.monotonic));

    const S = uim.sim.Simulation(rt_bare);
    var project: BareProject = undefined;
    var nothing: struct {} = .{};
    for (0..5) |seed| {
        const rt = try BareProject.R.create(std.testing.allocator, project.app(), .{});
        defer rt.destroy();
        var s: S.Simulator = .init(std.testing.allocator, rt, .of(&nothing), seed, .{});
        defer s.deinit();
        try std.testing.expectEqual(null, try s.run(40));
    }
}
