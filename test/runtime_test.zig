//! The runtime's behaviour on small machines (ui-machine-format.md), which
//! are in runtime_machines.zig.
//! The test acts as the host: it runs requests through a scripted executor
//! and resolves them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("runtime_machines.zig");
const uim_one = @import("one_window.zig");
const rt_bare = machines.bare.M;
const rt_navigation = machines.navigation.M;
const rt_actions = machines.actions.M;
const rt_requires = machines.requires.M;
const rt_unrouted = machines.unrouted.M;
const rt_loop = machines.loop.M;
const rt_error_loop = machines.error_loop.M;
const rt_no_ground = machines.no_ground.M;
const rt_lists = machines.lists.M;
const rt_view_models = machines.view_models.M;
const rt_subjects = machines.subjects.M;
const rt_quit = machines.quit.M;
const rt_form = machines.form.M;
const rt_requests = machines.requests.M;
const rt_tasks = machines.tasks.M;
const rt_revisions = machines.revisions.M;
const rt_modes = machines.modes.M;
const rt_error_data = machines.error_data.M;
const rt_reducers = machines.reducers.M;
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The app core and the executor for tests on the machine `M`: every
/// operation becomes one request.
fn World(comptime M: type) type {
    return struct {
        const Self = @This();
        const R = uim.Runtime(M);
        const Failure = union(enum) { op_error: R.OpError, crash };

        a: Allocator,
        live: M.State = .{ .ok = true },
        pure: []const M.Operation = &.{},
        /// "Op.A {json}" for a result, "Op.A null" for none, "Op.A Name" for an error.
        applied: std.ArrayList([]const u8) = .empty,
        opened: std.ArrayList(M.View) = .empty,
        closed: std.ArrayList(M.View) = .empty,
        /// "F {json}" for the fields of each edit.
        edits: std.ArrayList([]const u8) = .empty,
        /// The values of the forms of the open views, as the edits left them.
        forms: uim.FormStore(M) = .init(std.testing.allocator),
        /// What `validate` says of the field `name`.
        form_error: ?[]const u8 = null,
        form_hint: ?[]const u8 = null,
        /// `name` says nothing of its error until a submit was refused.
        quiet_until_refused: bool = false,
        /// The forms whose submit was refused, as `onRefused` heard them.
        refused: std.ArrayList(M.Form) = .empty,
        /// What the hooks saw, the reading hooks included, which write it
        /// through this pointer.
        seen: *Spy,
        /// What `onProgress` got, as JSON text.
        progress: std.ArrayList([]const u8) = .empty,
        /// Operations the executor ran, with the params of their call.
        calls: std.ArrayList(struct { op: M.Operation, params: M.OpParams }) = .empty,
        /// The next request for an operation fails like this.
        fail: std.AutoHashMapUnmanaged(M.Operation, Failure) = .empty,
        prepare_fails: ?R.OpError = null,
        /// `step` refuses the next result with this error.
        refuse: ?R.OpError = null,
        /// The data of the last error `applyError` got, as JSON text.
        error_data: []const u8 = "",
        /// The id of the call of the last error `applyError` got.
        error_call: u64 = 0,
        /// Views whose view model names the view.
        named_views: []const M.View = &.{},
        /// The `n` of the rows `slice` returns.
        rows: []const ?i64 = &.{},
        /// The `item` of the subject of an operation that has one.
        subject_item: []const u8 = "",
        /// The `n` of a result that has one.
        n: ?i64 = null,
        pub const Spy = struct {
            /// "Op.A F" for each call `prepare` got, "Op.A -" for one that submits no form.
            submitted: std.ArrayList([]const u8) = .empty,
            /// "action {payload}" of the last call `prepare` got, "-" for one without an action.
            action: []const u8 = "",
            /// How often the live state was built.
            states: usize = 0,
            /// How often `validate` was asked.
            validated: usize = 0,
            /// The requests in flight as `state` and `viewModel` saw them last: "id Op.A {progress}".
            state_running: []const []const u8 = &.{},
            view_model_running: []const []const u8 = &.{},
            /// The views `viewModel` was asked for, in order.
            modeled: std.ArrayList(M.View) = .empty,
            /// How often the `doing` hook was asked.
            doings: usize = 0,
            /// "hook Op.A {json}" for the request each call that a hook got had, "null" for none.
            requests: std.ArrayList([]const u8) = .empty,
        };

        pub fn state(w: *const Self, _: Allocator, running: []const R.Running) M.State {
            w.seen.states += 1;
            w.seen.state_running = w.runningText(running);
            return w.live;
        }

        fn runningText(w: *const Self, running: []const R.Running) []const []const u8 {
            const out = must(w.a.alloc([]const u8, running.len));
            for (out, running) |*text, r| {
                const progress = if (r.progress) |data| caseJson(w.a, data) else "-";
                text.* = must(w.a.print("{d} {t} {s}", .{ r.id, r.op, progress }));
            }
            return out;
        }

        pub fn prepare(w: *const Self, _: Allocator, comptime op: M.Operation, call: R.Call(op)) R.Prepared(op) {
            const form = if (call.form) |f| @tagName(f) else "-";
            must(w.seen.submitted.append(w.a, must(w.a.print("{t} {s}", .{ op, form }))));
            w.seen.action = actionText(w.a, call.action);
            if (w.prepare_fails) |e| return .{ .fail = e };
            return .{ .request = if (M.OpRequestOf(op) == void) {} else .{ .op = @tagName(op) } };
        }

        /// One step: the operation's one effect, with the call's request,
        /// then done with its result, unless `refuse` fails it; a failed
        /// effect fails the operation. One that is pure, or lists no
        /// effect, is done at once, unless `refuse` fails it.
        pub fn step(
            w: *Self,
            _: Allocator,
            comptime op: M.Operation,
            call: R.StepCall(op),
            last: ?M.Last(op),
        ) M.Next(op) {
            const effects = comptime uim.compile.tagNames(M.EffectOf(op));
            const l = last orelse {
                const pure = std.mem.indexOfScalar(M.Operation, w.pure, op) != null;
                if (effects.len == 0 or pure) {
                    must(w.applied.append(w.a, must(w.a.print("{t} null", .{op}))));
                    w.saw("step", op, call.read());
                    defer w.refuse = null;
                    return if (w.refuse) |e| .{ .fail = e } else .done;
                }
                const effect = @field(M.Effect, effects[0]);
                const request: M.RequestOf(effect) = if (M.RequestOf(effect) == void) {} else call.request;
                return @unionInit(M.Next(op), effects[0], request);
            };
            if (comptime effects.len == 0) unreachable;
            w.saw("step", op, call.read());
            switch (l) {
                inline else => |ended| switch (ended) {
                    .result => |result| {
                        must(w.applied.append(w.a, must(w.a.print("{t} {s}", .{ op, json(w.a, result) }))));
                        defer w.refuse = null;
                        return if (w.refuse) |e| .{ .fail = e } else .done;
                    },
                    .failure => |err| {
                        must(w.applied.append(w.a, must(w.a.print("{t} {t}", .{ op, err.name }))));
                        w.error_data = if (err.data) |d| caseJson(w.a, d) else "";
                        return .{ .fail = err };
                    },
                },
            }
        }

        pub fn applyError(w: *Self, comptime op: M.Operation, call: R.Call(op), err: R.OpError) void {
            must(w.applied.append(w.a, must(w.a.print("{t} {t}", .{ op, err.name }))));
            w.error_data = if (err.data) |d| caseJson(w.a, d) else "";
            w.error_call = call.id;
            w.saw("applyError", op, call);
        }

        pub fn onProgress(w: *Self, comptime op: M.Operation, call: R.Call(op), data: M.StepProgress(op)) void {
            must(w.progress.append(w.a, caseJson(w.a, data)));
            w.saw("onProgress", op, call);
        }

        pub fn subject(w: *const Self, _: Allocator, comptime op: M.Operation, call: R.Call(op)) M.Subject {
            w.saw("subject", op, call);
            return .{ .item = w.subject_item };
        }

        /// What a request is doing: its operation, its id and its request, as text.
        pub fn doing(w: *const Self, a: Allocator, comptime op: M.Operation, call: R.Call(op)) []const u8 {
            w.seen.doings += 1;
            return must(a.print("doing {t} {d} {s}", .{ op, call.id, json(a, call.request.?) }));
        }

        /// The action of a call and its payload, as text.
        fn actionText(a: Allocator, action: anytype) []const u8 {
            const A = @TypeOf(action);
            if (@typeInfo(A) == .optional) return if (action) |known| actionText(a, known) else "-";
            if (@typeInfo(A).@"union".field_names.len == 0) unreachable;
            return switch (action) {
                inline else => |payload, tag| if (@TypeOf(payload) == void)
                    @tagName(tag)
                else
                    must(a.print("{t} {s}", .{ tag, json(a, payload) })),
            };
        }

        fn saw(w: *const Self, hook: []const u8, comptime op: M.Operation, call: R.Call(op)) void {
            const text = if (call.request) |r| json(w.a, r) else "null";
            must(w.seen.requests.append(w.a, must(w.a.print("{s} {t} {s}", .{ hook, op, text }))));
        }

        pub fn viewModel(
            w: *const Self,
            _: Allocator,
            comptime view: M.View,
            _: M.WindowRef,
            _: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
            running: []const R.Running,
        ) M.ViewModelOf(view) {
            w.seen.view_model_running = w.runningText(running);
            must(w.seen.modeled.append(w.a, view));
            if (M.ViewModelOf(view) == void) return {};
            if (std.mem.indexOfScalar(M.View, w.named_views, view) == null) return .{};
            // The model says what the live state holds, so a message that changes it changes the model.
            const x = w.live.x orelse return .{ .view = @tagName(view) };
            return .{ .view = must(w.a.print("{t} x={d}", .{ view, x })) };
        }

        pub fn slice(
            w: *const Self,
            a: Allocator,
            comptime view: M.View,
            comptime list: M.List,
            _: M.WindowRef,
            _: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
            _: usize,
            _: usize,
        ) ?[]const M.ItemOf(list) {
            if (comptime !std.mem.eql(u8, @tagName(list), "rows")) return null;
            const items = must(a.alloc(M.ItemOf(list), w.rows.len));
            for (items, w.rows) |*item, n| item.* = .{ .n = n };
            return items;
        }

        pub fn edit(w: *Self, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
            must(w.edits.append(w.a, must(w.a.print("{t} {s}", .{ form, json(w.a, fields) }))));
            w.forms.edit(form, fields);
        }

        pub fn validate(w: *const Self, _: Allocator, comptime form: M.Form, _: M.WindowRef) R.Checked(form) {
            w.seen.validated += 1;
            var out: R.Checked(form) = .{
                .fields = w.forms.get(form) orelse uim.FormStore(M).initial(form),
                .errors = .{ .name = w.form_error },
                .hints = .{ .name = w.form_hint },
            };
            const heard = std.mem.indexOfScalar(M.Form, w.refused.items, form) != null;
            if (w.quiet_until_refused and !heard) out.quieten(.name);
            return out;
        }

        pub fn onRefused(w: *Self, comptime form: M.Form, _: M.WindowRef) void {
            must(w.refused.append(w.a, form));
        }

        pub fn onOpen(
            w: *Self,
            comptime view: M.View,
            _: M.WindowRef,
            params: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
        ) void {
            must(w.opened.append(w.a, view));
            w.forms.openFor(view, params);
        }

        pub fn onClose(w: *Self, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
            must(w.closed.append(w.a, view));
            if (comptime M.formOf(view)) |form| w.forms.close(form);
        }

        pub fn onExternal(
            w: *Self,
            comptime kind: M.NotificationKind,
            _: ?M.WindowRef,
            data: M.NotificationOf(kind),
        ) void {
            if (data.ok) |ok| w.live.ok = ok;
            if (data.x) |x| w.live.x = x;
        }

        /// The result an executor returns for the effect of `op`.
        fn resultOf(w: *Self, op: M.Operation) M.Result {
            switch (op) {
                inline else => |o| {
                    const effects = comptime uim.compile.tagNames(M.EffectOf(o));
                    if (comptime effects.len == 0) unreachable;
                    const Case = @FieldType(M.Result, effects[0]);
                    const result: Case = if (Case == void) {} else if (@hasField(Case, "done"))
                        .{ .done = @tagName(o) }
                    else
                        .{ .n = w.n };
                    return @unionInit(M.Result, effects[0], result);
                },
            }
        }

        /// The executor: fails as scripted, otherwise the operation's result.
        fn execute(w: *Self, op: M.Operation, params: M.OpParams) R.Outcome {
            must(w.calls.append(w.a, .{ .op = op, .params = uim.typed.clone(w.a, params) }));
            if (w.fail.fetchRemove(op)) |entry| return switch (entry.value) {
                .op_error => |e| .{ .failure = e },
                .crash => .{ .failure = .{ .name = .Internal, .cause = "crash" } },
            };
            return .{ .result = w.resultOf(op) };
        }
    };
}

/// The active case of a tagged union as JSON text.
fn caseJson(a: Allocator, value: anytype) []const u8 {
    if (comptime @typeInfo(@TypeOf(value)).@"union".field_names.len == 0) unreachable;
    switch (value) {
        inline else => |case| return json(a, case),
    }
}

/// `value` as JSON text, `{}` for one without a type.
fn json(a: Allocator, value: anytype) []const u8 {
    if (@TypeOf(value) == void) return "{}";
    return must(a.print("{f}", .{std.json.fmt(value, .{ .emit_null_optional_fields = false })}));
}

fn Session(comptime M: type) type {
    return struct {
        const Self = @This();
        pub const R = uim.Runtime(M);

        arena: std.heap.ArenaAllocator,
        world: World(M),
        seen: World(M).Spy,
        rt: uim_one.OneWindow(M),

        fn create() !*Self {
            const gpa = std.testing.allocator;
            const s = try gpa.create(Self);
            errdefer gpa.destroy(s);
            s.arena = .init(gpa);
            errdefer s.arena.deinit();
            s.seen = .{};
            s.world = .{ .a = s.arena.allocator(), .seen = &s.seen };
            s.rt = .create(gpa, R.App.of(&s.world));
            return s;
        }

        fn destroy(s: *Self) void {
            s.rt.destroy();
            s.world.forms.deinit();
            s.arena.deinit();
            std.testing.allocator.destroy(s);
        }

        // ---- straight to the runtime ----

        fn send(s: *Self, comptime action: M.Action, payload: M.PayloadOf(action)) R.One.Event {
            return s.rt.send(action, payload, null);
        }

        /// Sends a payload of any type, as the C ABI can.
        fn sendAny(s: *Self, action: M.Action, payload: M.Payload) R.One.Event {
            return s.rt.sendAny(action, payload, null);
        }

        fn sendAt(s: *Self, comptime action: M.Action, revision: u64) R.One.Event {
            return s.rt.send(action, {}, revision);
        }

        /// The step the call `id` waits at, as the runtime handed it out; the first for a call the
        /// runtime no longer holds, or never made.
        fn at(s: *Self, id: u64) u32 {
            return s.rt.stepAt(id) orelse 1;
        }

        /// Resolves the request with the result an executor returns for `op`.
        fn resolveOk(s: *Self, id: u64, op: M.Operation) R.One.Event {
            return s.rt.resolve(id, s.at(id), .{ .result = s.world.resultOf(op) });
        }

        fn resolveErr(s: *Self, id: u64, name: M.Error) R.One.Event {
            return s.rt.resolve(id, s.at(id), .{ .failure = .{ .name = name } });
        }

        fn notify(s: *Self, data: machines.Watcher) R.One.Event {
            return s.rt.notify(.{ .watcher = data });
        }

        // ---- through the host: requests run through the executor at once ----

        fn hstart(s: *Self) R.One.Event {
            return s.drive(s.rt.start());
        }

        fn hsend(s: *Self, comptime action: M.Action, payload: M.PayloadOf(action)) R.One.Event {
            return s.drive(s.send(action, payload));
        }

        fn hsendAny(s: *Self, action: M.Action, payload: M.Payload) R.One.Event {
            return s.drive(s.sendAny(action, payload));
        }

        fn hnotify(s: *Self, data: machines.Watcher) R.One.Event {
            return s.drive(s.notify(data));
        }

        fn run(s: *Self, id: u64, step: u32, op: M.Operation, params: M.OpParams) R.One.Event {
            return s.rt.resolve(id, step, s.world.execute(op, params));
        }

        fn drive(s: *Self, first: R.One.Event) R.One.Event {
            const a = s.arena.allocator();
            var ev = first;
            while (true) {
                // Resolving a request invalidates the list, so it is copied first.
                const Started = struct { id: u64, step: u32, op: M.Operation, params: M.OpParams };
                var started: std.ArrayList(Started) = .empty;
                for (s.rt.takeStarted()) |r|
                    must(started.append(a, .{
                        .id = r.call.id,
                        .step = r.step,
                        .op = r.call.op,
                        .params = uim.typed.clone(a, r.call.params),
                    }));
                if (started.items.len == 0) return ev;
                for (started.items) |r| ev = s.run(r.id, r.step, r.op, r.params);
            }
        }

        fn stackIs(s: *Self, views: []const M.View) !void {
            try expectEqual(views.len, s.rt.depth());
            for (views, 0..) |v, i| try expectEqual(v, s.rt.frameAt(i).view);
        }

        const shown = @import("queries.zig").shown;

        fn rejected(ev: R.One.Event) !R.Rejected {
            if (ev != .rejected) {
                std.debug.print("expected rejected, got {t}\n", .{ev});
                return error.TestUnexpectedEvent;
            }
            return ev.rejected;
        }

        /// The one request the message behind `ev` started.
        fn requested(s: *Self, ev: R.One.Event) !*const R.Request {
            if (ev != .shown and ev != .waiting) {
                std.debug.print("expected a request, got {t}\n", .{ev});
                return error.TestUnexpectedEvent;
            }
            const started = s.rt.takeStarted();
            try expectEqual(1, started.len);
            return started[0];
        }

        fn failed(ev: R.One.Event) !uim.runtime.Failed {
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
    _ = s.hstart();
    _ = s.hsend(.open, {});
    _ = s.hsend(.inner, {});
    try s.stackIs(&.{ .Home, .Dlg, .Dlg2 });
    try expectEqual(.Dlg, (try Nav.shown(s.hsend(.close, {}))).top().view);
    _ = s.hsend(.inner, {});
    try expectEqual(.Home, (try Nav.shown(s.hsend(.home, {}))).top().view);
    try s.stackIs(&.{.Home});
}

test "a main view replaces the stack" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    _ = s.hsend(.close, {});
    _ = s.hsend(.other, {});
    try s.stackIs(&.{.Other});
    try expectEqual(1, count(s.world.closed.items, .Home));
}

test "transients close for dialogs, and higher ranks nest" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.fold, {});
    _ = s.hsend(.menu, {});
    try s.stackIs(&.{ .Home, .Fold, .Menu }); // a menu opens over a foldout
    _ = s.hsend(.fold, {});
    try s.stackIs(&.{ .Home, .Fold }); // a foldout closes menus and foldouts
    _ = s.hsend(.dlg, {});
    try s.stackIs(&.{ .Home, .Dlg }); // a dialog closes transients
}

test "back never pops the main view" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    _ = s.hsend(.run, {});
    try s.stackIs(&.{.Home});
    // The same back, from the main view alone: it stays open.
    _ = s.hsend(.done, {});
    try s.stackIs(&.{.Home});
    try expectEqual(0, count(s.world.closed.items, .Home));
}

test "error routes, and the error is cleared on the next action" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = .@"E.Other", .cause = "boom" } });
    const ev = try Nav.shown(s.hsend(.fail, {}));
    try expectEqual(.Err, ev.top().view);
    try expectStack(ev, &.{ .Home, .Dlg, .Err });
    try expectEqual(.@"E.Other", ev.@"error".?.name);
    try expectEqualStrings("boom", ev.@"error".?.cause);
    try expect((try Nav.shown(s.hsend(.close, {}))).@"error" == null);
}

test "replace and stay" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = .@"E.Swap" } });
    try expectStack((try Nav.shown(s.hsend(.fail, {}))), &.{ .Home, .Swap });
    _ = s.hsend(.close, {});
    _ = s.hsend(.open, {});
    try s.world.fail.put(s.world.a, .@"Op.Fails", .{ .op_error = .{ .name = .@"E.Stay", .cause = "try again" } });
    const ev = try Nav.shown(s.hsend(.fail, {}));
    try expectEqual(.Dlg, ev.top().view);
    try expectEqual(.@"E.Stay", ev.@"error".?.name);
    try expectEqual(2, count(s.world.opened.items, .Dlg)); // stay does not reopen the dialog
}

test "an executor crash becomes the error Internal" {
    const s = try Nav.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    try s.world.fail.put(s.world.a, .@"Op.Fails", .crash);
    const ev = try Nav.shown(s.hsend(.fail, {}));
    try expectEqual(.Err, ev.top().view);
    try expectEqual(.Internal, ev.@"error".?.name);
}

/// Compares two slices of the same type, such as a stack of views with the expected one.
fn expectEqualSlices(actual: anytype, expected: @TypeOf(actual)) !void {
    try std.testing.expectEqualSlices(std.meta.Elem(@TypeOf(actual)), expected, actual);
}

/// Expects the views of the stack of `shown`, the bottom one first.
fn expectStack(shown: anytype, expected: []const @TypeOf(shown.top().view)) !void {
    const View = @TypeOf(shown.top().view);
    const gpa = std.testing.allocator;
    var views: std.ArrayList(View) = .empty;
    defer views.deinit(gpa);
    for (shown.stack) |open| try views.append(gpa, open.view);
    try std.testing.expectEqualSlices(View, expected, views.items);
}

// ---- actions ----

const Act = Session(rt_actions);

test "when follows the live state and the view" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    try expect(s.rt.isAvailable(.guarded));
    s.world.live.ok = false;
    try expectEqual(.not_available, (try Act.rejected(s.hsend(.guarded, {}))).reason);
    try expectEqual(.Home, (try Act.shown(s.rt.refresh())).top().view);
    try expectEqual(0, s.world.calls.items.len);
    try expect(!s.rt.isAvailable(.notHere));
}

test "view actions override global ones" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.live.ok = false;
    try expect(!s.rt.isAvailable(.guarded)); // the view's guarded version wins
    try expect(s.rt.isAvailable(.g));
    try expectEqualSlices(
        s.rt.availableActions(),
        &.{ .g, .typed, .withParams, .constant, .byMode, .override, .pace, .moded },
    );
}

test "an action of another view is rejected" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    const r = try Act.rejected(s.hsend(.submit, {}));
    try expectEqual(.no_such_action, r.reason);
    try expectEqual(.submit, r.message.send.?);
}

test "the payload is the case of the action's type, and routes can read it" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    try expectEqual(.wrong_payload, (try Act.rejected(s.hsendAny(.typed, .none))).reason);
    const other_type = try Act.rejected(s.hsendAny(.typed, .{ .X = .{ .x = "1" } }));
    try expectEqual(.wrong_payload, other_type.reason);
    try expectEqualStrings("typed takes N, not X", other_type.detail); // the text is for logs
    try expectEqual(.wrong_payload, (try Act.rejected(s.hsendAny(.guarded, .{ .N = .{ .n = 7 } }))).reason);
    try expectEqual(0, s.world.calls.items.len);
    try expectEqual(.Small, (try Act.shown(s.hsend(.typed, .{ .n = 7 }))).top().view);
    const s2 = try Act.create();
    defer s2.destroy();
    _ = s2.hstart();
    try expectEqual(.Big, (try Act.shown(s2.hsend(.typed, .{ .n = 70 }))).top().view);
}

test "a route reads the payload, not the action's constants" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    try expectEqual(.Small, (try Act.shown(s.hsend(.constant, {}))).top().view);
    const s2 = try Act.create();
    defer s2.destroy();
    _ = s2.hstart();
    try expectEqual(.Big, (try Act.shown(s2.hsend(.byMode, .{ .mode = "x" }))).top().view);
}

test "the way a route takes adds its constants to the context, for the view or operation it leads to" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    // A case, then the otherwise, each with the param its view requires.
    try expectEqualStrings("fast", (try Act.shown(s.hsend(.pace, {}))).top().params.Paced.pace);
    _ = s.hsend(.close, {});
    _ = s.hnotify(.{ .ok = false });
    try expectEqualStrings("slow", (try Act.shown(s.hsend(.pace, {}))).top().params.Paced.pace);
    _ = s.hsend(.close, {});
    // A case's constant wins over the action's; a way without constants leaves the action's.
    _ = s.hsend(.moded, {});
    try expectEqualStrings("squash", s.world.calls.items[s.world.calls.items.len - 1].params.@"Op.A".mode.?);
    _ = s.hnotify(.{ .ok = true });
    _ = s.hsend(.moded, {});
    try expectEqualStrings("fast", s.world.calls.items[s.world.calls.items.len - 1].params.@"Op.A".mode.?);
    try expectEqualStrings("fast", rt_actions.routeConstants(.ModeOf, 0).mode.?);
    try expectEqual(null, rt_actions.routeConstants(.ModeOf, null).mode);
}

test "params reach the opened view and operations" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    const ev = try Act.shown(s.hsend(.withParams, .{ .x = "1" }));
    try expectEqualStrings("squash", ev.top().params.D.mode.?);
    try expectEqualStrings("1", ev.top().params.D.x.?);
    _ = s.hsend(.submit, {});
    // the operation takes only what it declares
    const call = s.world.calls.items[s.world.calls.items.len - 1];
    try expectEqualStrings("squash", call.params.@"Op.A".mode.?);
}

test "a view holds only the params it declares" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.withParams, .{ .x = "1" });
    try expect(s.rt.isAvailable(.onX)); // when may read the top view's params
    try expectEqual({}, (try Act.shown(s.hsend(.onX, {}))).top().params.Home); // Home declares none
    _ = s.hsend(.withParams, .{});
    try expectEqualStrings("squash", s.rt.top().?.params.D.mode.?);
    try expectEqual(null, s.rt.top().?.params.D.x);
    try expect(!s.rt.isAvailable(.onX));
}

test "an action hands its view's params on, and its constants win over them" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.withParams, .{ .x = "1" });
    const again = (try Act.shown(s.hsend(.again, {}))).top().params.D;
    try expectEqualStrings("squash", again.mode.?);
    try expectEqualStrings("1", again.x.?);
    const fixup = (try Act.shown(s.hsend(.fixup, {}))).top().params.D;
    try expectEqualStrings("fixup", fixup.mode.?);
    try expectEqualStrings("1", fixup.x.?);
}

test "Shown points at the open view's params, and a closed view's last until the next message" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.withParams, .{ .x = "1" });
    const closed = s.rt.top().?.params.D.x.?;
    const again = try Act.shown(s.hsend(.again, {})); // closes D and opens it from its own params
    try expectEqual(s.rt.top().?.params.D.x.?.ptr, again.top().params.D.x.?.ptr);
    try expect(closed.ptr != again.top().params.D.x.?.ptr);
    try expectEqualStrings("1", closed);
}

test "the validForm gate" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.form_error = "Required";
    const ev = try Act.shown(s.hsend(.withParams, .{}));
    try expect(!ev.form.?.valid);
    try expectEqual(null, std.mem.findScalar(rt_actions.Action, ev.actions, .submit));
    // A submit sent all the same is the form's to refuse: nothing runs, and the form counts it.
    const view, const revision, const prepared = .{ ev.top().view, ev.revision, s.seen.submitted.items.len };
    const refused = try Act.shown(s.hsend(.submit, {}));
    const after = .{ refused.top().view, refused.revision, refused.form.?.refused };
    try expectEqual(.{ view, revision, @as(u64, 1) }, after);
    try expectEqual(prepared, s.seen.submitted.items.len);
    try std.testing.expectEqualSlices(rt_actions.Form, &.{.F}, s.world.refused.items);
    // A hint doesn't make a form invalid.
    s.world.form_error = null;
    s.world.form_hint = "Will be trimmed";
    try expect(s.rt.isAvailable(.submit));
    try expectEqual(.Home, (try Act.shown(s.hsend(.submit, {}))).top().view);
}

test "a quiet field keeps its form from being valid and shows nothing, until the app core shows it" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.form_error = "Required";
    s.world.quiet_until_refused = true;
    const opened = (try Act.shown(s.hsend(.withParams, .{}))).form.?;
    try expect(!opened.valid);
    try expectEqual(null, opened.checked.F.errors.name);
    try expectEqual(.quiet, opened.state(.F, .name).?);
    try expect(!s.rt.isAvailable(.submit));
    // The submit is refused, the app core hears of it and shows the error from now on.
    const refused = (try Act.shown(s.hsend(.submit, {}))).form.?;
    try expectEqual(.@"error", refused.state(.F, .name).?);
    try expectEqualStrings("Required", refused.checked.F.errors.name.?);
    try expectEqual(1, refused.refused);
    // A field with nothing wrong is valid, quiet or not; one with an error shows it, quiet or not.
    const R = Act.R;
    var checked: R.Checked(.F) = .{ .fields = .{}, .quiet = .{ .name = true } };
    try expectEqual(.quiet, checked.state(.name));
    checked.quiet.name = false;
    checked.quieten(.name); // it has no error to say nothing of
    try expectEqual(.valid, checked.state(.name));
    try expect(checked.valid());
    checked.errors.name = "Taken";
    checked.quiet.name = true;
    try expectEqual(.@"error", checked.state(.name));
}

test "a submit is checked for being stale, available and of its payload before its form refuses it" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.form_error = "Required";
    const revision = (try Act.shown(s.hsend(.withParams, .{}))).revision;
    try expectEqual(.stale, (try Act.rejected(s.rt.send(.submit, {}, revision - 1))).reason);
    try expectEqual(.wrong_payload, (try Act.rejected(s.sendAny(.submit, .{ .X = .{} }))).reason);
    try expectEqual(0, s.world.refused.items.len);
    try expectEqual(1, (try Act.shown(s.rt.send(.submit, {}, revision))).form.?.refused);
}

test "applyError hears of the error prepare failed a call with" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.prepare_fails = .{ .name = .@"Form.Invalid", .cause = "name: Required" };
    _ = try Requests.shown(s.send(.check, {}));
    try expectStrings(&.{"Op.Check Form.Invalid"}, s.world.applied.items);
    try expectStrings(&.{"applyError Op.Check null"}, s.seen.requests.items);
}

test "a call that failed in prepare keeps its id: the next call has one of its own" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.prepare_fails = .{ .name = .@"Form.Invalid", .cause = "name: Required" };
    _ = try Requests.shown(s.send(.check, {}));
    const failed = s.world.error_call;
    try expectEqual(1, failed);
    s.world.prepare_fails = null;
    const r = try s.requested(s.send(.run, {}));
    try expectEqual(2, r.call.id);
}

test "the form of the top view comes with the event: its fields, its notes, whether it is valid and its edits" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = try Revisions.shown(s.rt.start());
    try expectEqual(null, home.form); // Home has no form
    const home_revision = home.revision;
    s.world.form_hint = "a hint";
    const ask = try Revisions.shown(s.send(.open, {}));
    const ask_revision = ask.revision;
    const opened = ask.form.?;
    try expectEqual(.F, opened.form());
    try expect(opened.valid);
    try expectEqual(0, opened.edits);
    try expectEqual(null, opened.checked.F.fields.name);
    try expectEqualStrings("a hint", opened.checked.F.hints.name.?);
    s.world.form_error = "Taken";
    const edited = (try Revisions.shown(s.rt.edit(.{ .F = .{ .name = "x" } }, ask_revision))).form.?;
    try expectEqual(1, edited.edits);
    try expectEqualStrings("x", edited.checked.F.fields.name.?);
    try expectEqualStrings("Taken", edited.checked.F.errors.name.?);
    try expect(!edited.valid);
    // A refused edit is counted too: the count is of the edits the runtime received.
    _ = try Revisions.rejected(s.rt.edit(.{ .F = .{ .name = "y" } }, home_revision));
    try expectEqual(3, (try Revisions.shown(s.rt.edit(.{ .F = .{} }, ask_revision))).form.?.edits);
    // So is one the driver could not read, of a form the machine has.
    _ = try Revisions.rejected(s.rt.refuse(.{ .message = .{ .edit = .F }, .reason = .unreadable }));
    _ = try Revisions.rejected(s.rt.refuse(.{ .message = .{ .edit = null }, .reason = .unreadable }));
    try expectEqual(5, (try Revisions.shown(s.rt.edit(.{ .F = .{} }, ask_revision))).form.?.edits);
}

test "validate is asked when a form opens, after an edit and when the model may have changed, once each" {
    const s = try Revisions.create();
    defer s.destroy();
    _ = s.rt.start();
    try expectEqual(0, s.seen.validated); // no form is open
    const ask = try Revisions.shown(s.send(.open, {}));
    try expectEqual(1, s.seen.validated);
    _ = s.rt.availableActions(); // the model didn't change
    try expectEqual(1, s.seen.validated);
    _ = s.rt.edit(.{ .F = .{ .name = "x" } }, ask.revision);
    try expectEqual(2, s.seen.validated);
    _ = s.notify(.{ .ok = false }); // the facts the rules read may have changed
    try expectEqual(3, s.seen.validated);
}

test "the call of a submit carries the form of its view, and no other call does" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.g, {}); // sent in a view without a form
    _ = s.hsend(.withParams, .{});
    _ = s.hsend(.submit, {});
    try expectStrings(&.{ "Op.A -", "Op.A F" }, s.seen.submitted.items);
}

test "an action's then overrides the operation's" {
    const s = try Act.create();
    defer s.destroy();
    _ = s.hstart();
    try expectEqual(.D, (try Act.shown(s.hsend(.override, {}))).top().view);
}

test "the tables hold what each view accepts, complete at compile time" {
    const home = rt_actions.machine.views[@backingInt(rt_actions.View.Home)];
    // The global actions first, the view's own in place of one of the same name, then the rest.
    const names = [_]rt_actions.Action{
        .g, .guarded, .notHere, .typed, .withParams, .constant, .byMode, .override, .pace, .moded,
    };
    try expectEqual(names.len, home.accepts.len);
    for (names, home.accepts) |name, accepted| try expectEqual(@backingInt(name), accepted.def.action);
    try expectEqual(.{ null, 0 }, .{ home.accepts[0].source, home.accepts[0].place }); // the global `g`
    const guarded = home.accepts[1]; // Home's own, which has a `when`
    try expectEqual(.{ @backingInt(rt_actions.View.Home), 0 }, .{ guarded.source.?, guarded.place });
    try expectEqual(&home.actions[0], guarded.def);
    try expectEqual(3, home.accepts[4].place);
    // A view that doesn't take the global actions accepts its own only.
    try expectEqual(5, rt_actions.machine.views[@backingInt(rt_actions.View.D)].accepts.len);

    // Whether an action could start a blocking or detached operation before a view is shown.
    const exclusive = [_]struct { rt_modes.Action, bool }{
        .{ .load, false }, // concurrent
        .{ .save, true }, // blocking
        .{ .maybeSave, true }, // a route that may lead to one
        .{ .loadThenSave, true }, // a concurrent one that continues with one
        .{ .open, false },
        .{ .quit, false },
    };
    const accepts = rt_modes.machine.views[@backingInt(rt_modes.View.Home)].accepts;
    for (exclusive, accepts) |want, accepted| {
        try expectEqual(@backingInt(want[0]), accepted.def.action);
        try expectEqual(want[1], accepted.exclusive);
    }
}

// ---- requires ----

const Req = Session(rt_requires);

test "a view is left when its ground is gone" {
    const s = try Req.create();
    defer s.destroy();
    _ = s.hstart();
    const extra = try Req.shown(s.hsend(.extra, {}));
    try expectEqual(.Extra, extra.top().view);
    const revision = extra.revision;
    const ev = try Req.shown(s.hnotify(.{ .ok = false }));
    try expectStack(ev, &.{.Home});
    try expectEqualSlices(@as([]const @TypeOf(ev.top().view), s.world.closed.items), &.{ .Home, .Extra });
    try expect(ev.revision > revision); // what the shell sent for Extra is now stale
}

test "a view that may not open is passed over" {
    const s = try Req.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.live.ok = false;
    try expectStack((try Req.shown(s.hsend(.extra, {}))), &.{.Home});
    try expectStack((try Req.shown(s.hsend(.ask, {}))), &.{.Home}); // the dialog went back at once
}

test "requires goes back or home" {
    const s = try Req.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.ask, {});
    try expectStack((try Req.shown(s.hsend(.more, {}))), &.{ .Home, .Ask, .More });
    // home closes every dialog
    try expectStack((try Req.shown(s.hnotify(.{ .ok = false }))), &.{.Home});
    s.world.live.ok = true;
    _ = s.hsend(.ask, {});
    try expectStack((try Req.shown(s.hnotify(.{ .ok = false }))), &.{.Home});
}

test "only the top view is checked, then the next one on top" {
    const s = try Req.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.extra, {});
    _ = s.hsend(.ask, {});
    s.world.live.ok = false;
    // Ask goes back, then Extra is on top and leaves too
    try expectStack((try Req.shown(s.rt.refresh())), &.{.Home});
}

test "nothing moves while a blocking request is awaited" {
    const s = try Req.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.extra, {});
    const id = (try s.requested(s.send(.run, {}))).call.id;
    try expectStack((try Req.shown(s.notify(.{ .ok = false }))), &.{.Extra});
    try expectStack((try Req.shown(s.resolveOk(id, .@"Op.Slow"))), &.{.Home});
}

// ---- failures ----

test "an unrouted error and a loop fail the machine" {
    const Unrouted = Session(rt_unrouted);
    const s = try Unrouted.create();
    defer s.destroy();
    _ = s.hstart();
    try s.world.fail.put(s.world.a, .@"Op.X", .{ .op_error = .{ .name = .Unrouted } });
    const unrouted = try Unrouted.failed(s.hsend(.a, {}));
    try expectEqual(.no_error_route, unrouted.reason);
    try expectContains(unrouted.cause, "Unrouted has no error route");

    const Loop = Session(rt_loop);
    const s2 = try Loop.create();
    defer s2.destroy();
    _ = s2.hstart();
    try expectEqual(.loop, (try Loop.failed(s2.hsend(.loop, {}))).reason);
}

test "once the machine failed, every later message returns the same event, a start and a refused one too" {
    const Unrouted = Session(rt_unrouted);
    const s = try Unrouted.create();
    defer s.destroy();
    _ = s.hstart();
    try s.world.fail.put(s.world.a, .@"Op.X", .{ .op_error = .{ .name = .Unrouted } });
    const first = try Unrouted.failed(s.hsend(.a, {}));
    const unreadable: Unrouted.R.Rejected = .{ .message = .{ .send = null }, .reason = .unreadable };
    for ([_]Unrouted.R.One.Event{ s.rt.start(), s.rt.refuse(unreadable), s.rt.refresh() }) |ev| {
        const again = try Unrouted.failed(ev);
        try expectEqual(first.reason, again.reason);
        try expectEqualStrings(first.cause, again.cause);
    }
}

test "an error route that leads back to the failing operation fails the machine" {
    const ErrorLoop = Session(rt_error_loop);
    const s = try ErrorLoop.create();
    defer s.destroy();
    _ = s.hstart();
    s.world.prepare_fails = .{ .name = .@"E.X" };
    try expectEqual(.loop, (try ErrorLoop.failed(s.send(.go, {}))).reason);
}

test "a view that loses its ground with nothing below it fails the machine" {
    const NoGround = Session(rt_no_ground);
    const s = try NoGround.create();
    defer s.destroy();
    s.world.live.ok = false;
    const f = try NoGround.failed(s.rt.start());
    try expectEqual(.internal, f.reason);
    try expectContains(f.cause, "no view is below it");
}

const Lists = Session(rt_lists);

test "a slice for a list the view doesn't have is null, for that call only" {
    const s = try Lists.create();
    defer s.destroy();
    _ = s.rt.start();
    try expect(s.rt.slice(s.arena.allocator(), .others, 0, 1, null) == null); // a list of another view
    try expect(s.rt.slice(s.arena.allocator(), .cols, 0, 1, null) == null); // the app core has none
    try expect(s.rt.slice(s.arena.allocator(), .rows, 0, 1, null) != null);
    _ = try Lists.shown(s.rt.refresh()); // the machine runs on
}

test "slice returns the items of the list" {
    const s = try Lists.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.rows = &.{ 1, null };
    const items = (s.rt.slice(s.arena.allocator(), .rows, 0, 2, null)).?;
    try expectEqual(2, items.len);
    try expectEqual(1, items[0].rows.n.?);
    try expectEqual(null, items[1].rows.n);
    try expect(s.rt.slice(s.arena.allocator(), .rows, 0, 2, 99) == null); // stale
}

test "slice reads a list of a view under the top one, which a shell draws from its entry" {
    const s = try Lists.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.rows = &.{ 1, 2 };
    const dialog = try Lists.shown(s.send(.open, {}));
    try expectStack(dialog, &.{ .Home, .Dlg });
    const revision = dialog.revision;
    const under = (s.rt.slice(s.arena.allocator(), .rows, 0, 2, revision)).?; // Home's, under Dlg
    try expectEqual(2, under[1].rows.n.?);
    try expect(s.rt.slice(s.arena.allocator(), .others, 0, 1, revision) == null); // Dlg's: the app core has none
    _ = s.send(.close, {});
    try expect(s.rt.slice(s.arena.allocator(), .rows, 0, 2, revision) == null); // stale
}

test "a view model is that of its view, and nothing for a view without a type" {
    const Models = Session(rt_view_models);
    const s = try Models.create();
    defer s.destroy();
    s.world.named_views = &.{.Home};
    try expectEqualStrings("Home", (try Models.shown(s.rt.start())).top().view_model.Home.view.?);
    try expectEqual({}, (try Models.shown(s.send(.open, {}))).top().view_model.Bare); // no type: nothing to render
}

test "a shown event has an entry with the view model of each open view, which follows the model under the top" {
    const Models = Session(rt_view_models);
    const s = try Models.create();
    defer s.destroy();
    s.world.named_views = &.{ .Home, .Pop };
    _ = s.rt.start();
    const popped = try Models.shown(s.send(.pop, {}));
    try expectStack(popped, &.{ .Home, .Pop });
    try expectEqual(.{ .main, .popover }, .{ popped.stack[0].kind, popped.stack[1].kind });
    try expectEqual(&popped.stack[1], popped.top());
    try expectEqualStrings("Home", popped.modelOf(.Home).?.view.?);

    // The model changes while the popover is open: the main view under it shows what it says now.
    s.seen.modeled.clearRetainingCapacity();
    const changed = try Models.shown(s.notify(.{ .x = 3 }));
    try expectEqualStrings("Home x=3", changed.stack[0].view_model.Home.view.?);
    try expectEqualStrings("Home x=3", changed.modelOf(.Home).?.view.?);
    try expectEqualStrings("Pop x=3", changed.top().view_model.Pop.view.?);
    try expectEqual(null, changed.modelOf(.Bare)); // not open
    try expectEqual(null, changed.stack[0].modelOf(.Pop));
    // A message costs a view model for each open view, the bottom one first.
    try std.testing.expectEqualSlices(rt_view_models.View, &.{ .Home, .Pop }, s.seen.modeled.items);
    // The window takes the top view's actions, and those of the main view only the popover
    // covers, which each entry says of its view.
    try expectEqualSlices(changed.stack[1].actions, &.{.close});
    try expectEqualSlices(changed.stack[0].actions, &.{ .open, .pop });
    try expectEqualSlices(changed.actions, &.{ .close, .open, .pop });

    // Under a dialog without a model, as under the popover.
    _ = s.send(.close, {});
    try expectStack(try Models.shown(s.send(.open, {})), &.{ .Home, .Bare });
    const under_dialog = try Models.shown(s.notify(.{ .x = 4 }));
    try expectStack(under_dialog, &.{ .Home, .Bare });
    try expectEqualStrings("Home x=4", under_dialog.stack[0].view_model.Home.view.?);
}

test "a request carries its subject if its operation has one" {
    const Subjects = Session(rt_subjects);
    const s = try Subjects.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.subject_item = "a";
    try expectEqualStrings("a", (try s.requested(s.send(.named, {}))).subject.?.item);
    _ = s.resolveOk(1, .@"Op.Named");
    try expectEqual(null, (try s.requested(s.send(.bare, {}))).subject);
    _ = s.resolveOk(2, .@"Op.Bare");
}

// ---- sessions ----

const Quit = Session(rt_quit);

test "a notification reaches the app core" {
    const s = try Quit.create();
    defer s.destroy();
    _ = s.rt.start();
    try expectEqual(null, s.world.live.x);
    _ = try Quit.shown(s.notify(.{ .x = 1 }));
    try expectEqual(1, s.world.live.x.?);
}

test "quit" {
    const s = try Quit.create();
    defer s.destroy();
    _ = s.hstart();
    try expect(s.hsend(.q, {}) == .finished);
    const late = try Quit.rejected(s.send(.q, {}));
    try expectEqual(.not_running, late.reason);
    try expectEqual(.q, late.message.send.?);
    const again = try Quit.rejected(s.rt.start());
    try expectEqual(.already_started, again.reason);
    try expect(again.message == .start);
}

test "nothing happens before start or after quit" {
    const Form = Session(rt_form);
    const s = try Form.create();
    defer s.destroy();
    try expectEqual(.not_running, (try Form.rejected(s.rt.refresh())).reason);
    try expectEqual(.not_running, (try Form.rejected(s.notify(.{ .ok = false }))).reason);
    try expectEqual(.not_running, (try Form.rejected(s.rt.edit(.{ .F = .{} }, null))).reason);
    try expectEqual(.Home, (try Form.shown(s.hstart())).top().view); // the session can still start
    try expect(s.hsend(.q, {}) == .finished);
    try expect(s.notify(.{ .ok = false }) == .finished);
    try expect(s.rt.edit(.{ .F = .{} }, null) == .finished);
    try expect(s.rt.refresh() == .finished);
    try expect(s.world.live.ok); // the hooks weren't called
    try expectEqual(0, s.world.edits.items.len);
}

// ---- requests and resolve ----

const Requests = Session(rt_requests);

test "an operation of one effect asks for it, and resolve continues" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const r = try s.requested(s.send(.run, {}));
    try expectEqual(1, r.call.id);
    try expectEqual(.@"Op.A", r.call.op);
    try expectEqual({}, r.effect.?.A);
    try expectEqual(.run, r.call.action.?);
    try expectEqual(0, s.world.applied.items.len); // nothing applied before the result arrives
    try expectEqual(.Done, (try Requests.shown(s.resolveOk(1, .@"Op.A"))).top().view);
    try expectStrings(&.{"Op.A {}"}, s.world.applied.items);
}

test "a blocking request is shown as busy, and comes out of takeStarted once" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const ev = try Requests.shown(s.send(.run, {}));
    try expectEqual(.@"Op.A", ev.blocking().?.op);
    try expectEqual(.blocking, ev.running[0].mode);
    const started = s.rt.takeStarted();
    try expectEqual(1, started.len);
    try expectEqual(ev.running[0].id, started[0].call.id);
    try expectEqual(0, (s.rt.takeStarted()).len);
    _ = s.rt.refresh();
    try expectEqual(0, (s.rt.takeStarted()).len);
}

test "a request in flight says what it is doing, in the words of the app core's hook" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const ev = try Requests.shown(s.send(.run, {}));
    // The hook is called for the operation of the request, with its call, once for the event.
    try expectEqualStrings("doing Op.A 1 {}", ev.blocking().?.doing);
    try expectEqual(1, s.seen.doings);
    try expect(s.seen.states != 0); // the live state was built, and asked for no words
    const again = try Requests.shown(s.rt.refresh());
    try expectEqualStrings("doing Op.A 1 {}", again.running[0].doing);
    try expectEqual(2, s.seen.doings);
    const done = try Requests.shown(s.resolveOk(1, .@"Op.A"));
    try expectEqual(0, done.running.len);
    try expectEqual(2, s.seen.doings);
}

test "the reading hooks get the calls in flight as data, without words" {
    // `state` and `viewModel` take a `Running`, which has no field for words; the event's entry has.
    try expect(!@hasField(Requests.R.Running, "doing"));
    try expect(@hasField(Requests.R.Entry, "doing"));
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const ev = try Requests.shown(s.send(.run, {}));
    try expectStrings(&.{"1 Op.A -"}, s.seen.view_model_running);
    try expectStrings(&.{"1 Op.A -"}, s.seen.state_running);
    // The entries of the event hold the same data as the calls the runtime hands a driver.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const calls = s.rt.running(arena.allocator());
    try expectEqual(ev.running[0].id, calls[0].id);
    try expectEqual(ev.running[0].op, calls[0].op);
}

test "busy while a request is pending" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.run, {});
    try expectEqual(0, (s.rt.availableActions()).len);
    const r = try Requests.rejected(s.send(.run, {}));
    try expectEqual(.busy, r.reason);
    try expectEqualStrings("waiting for Op.A", r.detail);
    const unknown = try Requests.rejected(s.resolveOk(99, .@"Op.A")); // never made
    try expectEqual(.unknown_request, unknown.reason);
    try expectEqual(99, unknown.message.resolve);
}

test "an error outcome reaches applyError and routes" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.run, {});
    const ev = try Requests.shown(s.rt.resolve(1, 1, .{ .failure = .{ .name = .@"Store.Boom", .cause = "bad" } }));
    try expectEqual(.Err, ev.top().view);
    try expectEqual(.@"Store.Boom", ev.@"error".?.name);
    try expectEqualStrings("bad", ev.@"error".?.cause);
    try expectStrings(&.{"Op.A Store.Boom"}, s.world.applied.items);
}

test "a pure operation runs without a request" {
    const s = try Requests.create();
    defer s.destroy();
    s.world.pure = &.{.@"Op.P"};
    _ = s.rt.start();
    try expectEqual(.Done, (try Requests.shown(s.send(.pure, {}))).top().view);
    try expectStrings(&.{"Op.P null"}, s.world.applied.items);
}

test "prepare can fail early, without a request" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.prepare_fails = .{ .name = .@"Form.Invalid", .cause = "name taken" };
    const ev = try Requests.shown(s.send(.check, {}));
    try expectEqual(.Home, ev.top().view);
    try expectEqual(.@"Form.Invalid", ev.@"error".?.name);
}

test "a request resolved with an error only the core raises is the error Internal" {
    inline for (.{ .@"Form.Invalid", .Busy, .Superseded }) |raised| {
        const s = try Requests.create();
        defer s.destroy();
        _ = s.rt.start();
        const id = (try s.requested(s.send(.run, {}))).call.id;
        const ev = try Requests.shown(s.rt.resolve(id, 1, .{ .failure = .{ .name = raised, .cause = "reported" } }));
        try expectEqual(.Err, ev.top().view);
        try expectEqual(.Internal, ev.@"error".?.name);
        const cause = "A ended with " ++ @tagName(raised) ++ ", which only the core raises";
        try expectContains(ev.@"error".?.cause, cause);
    }
    try expect(!rt_requests.reportable(.@"Form.Invalid"));
    try expect(rt_requests.reportable(.Cancelled));
    try expect(rt_requests.reportable(.Internal));
    try expect(rt_requests.reportable(.@"Store.Boom"));
}

test "an effect resolved with the result of another effect is the error Internal" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const id = (try s.requested(s.send(.run, {}))).call.id;
    const ev = try Requests.shown(s.resolveOk(id, .@"Op.Check"));
    try expectEqual(.Err, ev.top().view);
    try expectEqual(.Internal, ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "A result is that of Check");
    try expectEqualStrings("Op.A Internal", s.world.applied.items[s.world.applied.items.len - 1]);
}

test "Shown carries the view model and the available actions" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.live.ok = false;
    s.world.named_views = &.{.Home};
    const ev = try Requests.shown(s.rt.refresh());
    try expectEqualStrings("Home", ev.top().view_model.Home.view.?);
    try expectEqualSlices(ev.actions, &.{ .run, .pure, .check });
}

test "the live state is built once per message, and again when a hook may have changed the model" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    // The actions of a view are checked against one live state.
    var before = s.seen.states;
    _ = try Requests.shown(s.rt.refresh());
    try expectEqual(1, s.seen.states - before);
    // The `when` of an action reads it too.
    s.world.live.ok = false;
    before = s.seen.states;
    _ = try Requests.rejected(s.send(.guarded, {}));
    try expectEqual(1, s.seen.states - before);
    // A call made changes what is in flight; `step` may change the model.
    before = s.seen.states;
    const id = (try s.requested(s.send(.run, {}))).call.id;
    try expectEqual(2, s.seen.states - before); // for the action, and after `prepare` and `step`
    before = s.seen.states;
    _ = try Requests.shown(s.resolveOk(id, .@"Op.A"));
    try expectEqual(1, s.seen.states - before); // after `step`
}

test "notify updates the app and shows the view again" {
    const s = try Requests.create();
    defer s.destroy();
    _ = s.rt.start();
    const first = try Requests.shown(s.notify(.{ .ok = false }));
    try expectEqual(0, count(first.actions, .guarded));
    _ = s.send(.run, {});
    const ev = try Requests.shown(s.notify(.{ .ok = true }));
    try expectEqual(.@"Op.A", ev.blocking().?.op); // shown again while busy, but nothing is clickable
    try expectEqual(0, ev.actions.len);
}

// ---- tasks, progress, cancel, typed requests ----

const Tasks = Session(rt_tasks);

test "a task never navigates and runs beside a blocking request" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = s.rt.start();
    const fg = try s.requested(s.send(.slow, {}));
    const fg_id = fg.call.id;
    const bg = try s.requested(s.rt.startTask(.Tick));
    try expect(bg.background() and !fg.background());
    try expectEqual(.Tick, bg.call.task.?);
    const ev = try Tasks.shown(s.resolveOk(bg.call.id, .@"Op.Bg"));
    try expectEqual(.Home, ev.top().view);
    try expectEqual(.@"Op.Slow", ev.blocking().?.op);
    try expectEqual(1, ev.running.len);
    try expectEqual(.@"Op.Slow", ev.running[0].op);
    try expectEqual(.Elsewhere, (try Tasks.shown(s.resolveOk(fg_id, .@"Op.Slow"))).top().view);
}

test "a task's when, and one at a time" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = try s.requested(s.rt.startTask(.Tick));
    try expectEqual(.already_running, (try Tasks.rejected(s.rt.startTask(.Tick))).reason);
    const s2 = try Tasks.create();
    defer s2.destroy();
    _ = s2.rt.start();
    s2.world.live.ok = false;
    const r = try Tasks.rejected(s2.rt.startTask(.Tick));
    try expectEqual(.Tick, r.message.start_task);
    try expectEqual(.not_available, r.reason);
}

test "progress and cancel" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = s.rt.start();
    const req = try s.requested(s.send(.slow, {}));
    const id = req.call.id;
    try expectStrings(&.{"1 Op.Slow -"}, s.seen.state_running);
    try expectStrings(&.{"1 Op.Slow -"}, s.seen.view_model_running);
    try expect((try Tasks.shown(s.rt.progress(id, req.step, .{ .Slow = .{ .percent = 5 } }))).running[0].cancellable);
    try expectStrings(&.{"{\"percent\":5}"}, s.world.progress.items);
    // The live state and the view model see the request in flight, with its latest progress.
    try expectStrings(&.{"1 Op.Slow {\"percent\":5}"}, s.seen.state_running);
    try expectStrings(&.{"1 Op.Slow {\"percent\":5}"}, s.seen.view_model_running);
    // The data of another effect never reaches the app core.
    const r = try Tasks.rejected(s.rt.progress(id, 1, .{ .Bg = {} }));
    try expectEqual(id, r.message.progress);
    try expectEqual(.wrong_payload, r.reason);
    try expectEqual(1, s.world.progress.items.len);
    try expect((try Tasks.shown(s.rt.cancel(id))).running[0].cancelling);
    try expect((try Tasks.shown(s.rt.refresh())).running[0].cancelling);
    const ev = try Tasks.shown(s.resolveErr(id, .Cancelled));
    try expectEqual(.Home, ev.top().view);
    try expectEqual(.Cancelled, ev.@"error".?.name);
    const run = (try s.requested(s.send(.run, {}))).call.id;
    const refused = try Tasks.rejected(s.rt.cancel(run));
    try expectEqual(.not_cancellable, refused.reason);
    try expectEqual(run, refused.message.cancel);
    try expect(!(try Tasks.shown(s.rt.refresh())).running[0].cancelling);
    try expectEqual(.unknown_request, (try Tasks.rejected(s.rt.cancel(99))).reason);
}

test "late messages about a finished request are ignored" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = s.rt.start();
    const id = (try s.requested(s.send(.slow, {}))).call.id;
    _ = s.resolveOk(id, .@"Op.Slow");
    try expectEqual(.Elsewhere, (try Tasks.shown(s.rt.progress(id, 1, .{ .Slow = .{ .percent = 1 } }))).top().view);
    try expectEqual(0, (try Tasks.shown(s.rt.cancel(id))).running.len);
    try expectEqual(.Elsewhere, (try Tasks.shown(s.resolveOk(id, .@"Op.Slow"))).top().view);
    try expectStrings(&.{"Op.Slow {}"}, s.world.applied.items); // applied once
    try expectEqual(0, s.world.progress.items.len);
    // never made
    try expectEqual(.unknown_request, (try Tasks.rejected(s.rt.progress(99, 1, .{ .Bg = {} }))).reason);
}

test "typed request and result" {
    const s = try Tasks.create();
    defer s.destroy();
    _ = s.rt.start();
    const r = try s.requested(s.send(.run, {}));
    try expectEqualStrings("Op.A", r.effect.?.A.op);
    try expectEqual(.Elsewhere, (try Tasks.shown(s.resolveOk(r.call.id, .@"Op.A"))).top().view);
    try expectStrings(&.{"Op.A {\"done\":\"Op.A\"}"}, s.world.applied.items);
}

// ---- revisions ----

const Revisions = Session(rt_revisions);

test "the revision changes with the view stack only" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(s.rt.start())).revision;
    const ask = (try Revisions.shown(s.send(.open, {}))).revision;
    try expect(ask != home);
    try expectEqual(ask, (try Revisions.shown(s.notify(.{ .ok = false }))).revision); // new data, same views
    try expectEqual(ask, (try Revisions.shown(s.rt.refresh())).revision);
    try expect((try Revisions.shown(s.send(.cancel, {}))).revision != ask);
}

test "a second click does not confirm the next dialog" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(s.rt.start())).revision;
    const ask = (try Revisions.shown(s.sendAt(.open, home))).revision;
    const first = (try s.requested(s.sendAt(.submit, ask))).call.id;
    const sure = try Revisions.shown(s.resolveOk(first, .@"Op.A"));
    try expectEqual(.Sure, sure.top().view);
    const sure_revision = sure.revision;
    const late = try Revisions.rejected(s.sendAt(.submit, ask)); // the double click, meant for Ask
    try expectEqual(.stale, late.reason);
    try expect(s.rt.waiting() == null); // Op.B did not start
    try expectEqual(.Sure, s.rt.top().?.view);
    try expectEqual(.@"Op.B", (try s.requested(s.sendAt(.submit, sure_revision))).call.op);
}

test "edits reach the app core unless stale or the form is gone" {
    const s = try Revisions.create();
    defer s.destroy();
    const home = (try Revisions.shown(s.rt.start())).revision;
    const ask = (try Revisions.shown(s.send(.open, {}))).revision;
    try expectEqual(.Ask, (try Revisions.shown(s.rt.edit(.{ .F = .{ .name = "x" } }, ask))).top().view);
    try expectEqual(.stale, (try Revisions.rejected(s.rt.edit(.{ .F = .{ .name = "y" } }, home))).reason);
    _ = s.send(.cancel, {});
    const gone = try Revisions.rejected(s.rt.edit(.{ .F = .{ .name = "z" } }, null));
    try expectEqual(.F, gone.message.edit.?);
    try expectEqual(.no_form, gone.reason);
    try expectStrings(&.{"F {\"name\":\"x\"}"}, s.world.edits.items);
    // Every edit the runtime received counts, also those of a form that was not open.
    try expectEqual(3, (try Revisions.shown(s.send(.open, {}))).form.?.edits);
}

// ---- modes ----

const Modes = Session(rt_modes);

test "a detached operation continues at once and keeps other operations out" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.open, {});
    const ev = try Modes.shown(s.send(.push, {}));
    try expectEqual(.Home, ev.top().view); // its `then` (back) ran at once
    try expect(ev.blocking() == null);
    try expectEqual(1, ev.running.len);
    try expectEqual(.detached, ev.running[0].mode);
    // what could start a blocking operation is disabled
    try expectEqualSlices(ev.actions, &.{ .load, .open, .quit });
    const started = s.rt.takeStarted();
    try expectEqual(1, started.len);
    const push = started[0].call.id;
    try expectEqual(.busy, (try Modes.rejected(s.send(.save, {}))).reason);
    // even if its route would not
    const maybe = try Modes.rejected(s.send(.maybeSave, {}));
    try expectEqual(.busy, maybe.reason);
    try expectEqualStrings("waiting for Op.Push", maybe.detail);
    try expectEqual(.Dlg, (try Modes.shown(s.send(.open, {}))).top().view); // navigation goes on
    const done = try Modes.shown(s.resolveOk(push, .@"Op.Push"));
    try expectEqual(.Dlg, done.top().view); // success never navigates
    try expectEqual(0, done.running.len);
    try expectStrings(&.{"Op.Push {}"}, s.world.applied.items);
    try expectEqual(1, count(done.actions, .push));
}

test "the doing hook is asked once per call in flight for each event" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.open, {});
    _ = s.send(.push, {});
    const asked = s.seen.doings;
    const ev = try Modes.shown(s.send(.load, .{ .n = 1 }));
    try expectEqual(2, ev.running.len);
    try expectEqual(asked + 2, s.seen.doings);
    _ = try Modes.shown(s.rt.refresh());
    try expectEqual(asked + 4, s.seen.doings);
}

test "a detached failure follows its error route when it arrives" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.open, {});
    _ = s.send(.push, {});
    const push = (s.rt.takeStarted())[0].call.id;
    _ = s.send(.open, {});
    const ev = try Modes.shown(s.resolveErr(push, .Rejected));
    try expectStack(ev, &.{ .Home, .Dlg, .Err });
    try expectEqual(.Rejected, ev.@"error".?.name);
}

test "the latest concurrent request of an operation without a subject wins, and its outcome never navigates" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.load, .{ .n = 1 });
    const ev = try Modes.shown(s.send(.load, .{ .n = 2 }));
    try expectEqual(1, ev.running.len);
    try expect(ev.blocking() == null);
    const started = s.rt.takeStarted();
    try expectEqual(1, started.len); // the replaced one no longer needs to run
    try expectEqual(2, started[0].call.payload.MaybeN.n.?);
    const second = started[0].call.id;
    try expectEqual(second, ev.running[0].id);
    s.world.n = 1;
    try expectEqual(.Home, (try Modes.shown(s.resolveOk(1, .@"Op.Load"))).top().view); // late: ignored
    try expectStrings(&.{"Op.Load Superseded"}, s.world.applied.items); // the app core was told
    s.world.n = 2;
    _ = s.resolveOk(second, .@"Op.Load");
    try expectEqualStrings("Op.Load {\"n\":2}", s.world.applied.items[1]);
    _ = s.send(.load, .{});
    const third = (s.rt.takeStarted())[0].call.id;
    const failed_ev = try Modes.shown(s.resolveErr(third, .Boom));
    try expectEqual(.Home, failed_ev.top().view);
    try expect(failed_ev.@"error" == null);
    try expectEqualStrings("Op.Load Boom", s.world.applied.items[2]);
}

test "a concurrent operation runs beside a blocking one, but not the other way round" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.send(.load, .{});
    const load = (s.rt.takeStarted())[0].call.id;
    const save = (try s.requested(s.send(.save, {}))).call.id;
    // blocking stops every action
    try expectEqual(.busy, (try Modes.rejected(s.send(.load, .{}))).reason);
    try expectEqual(.@"Op.Save", (try Modes.shown(s.resolveOk(load, .@"Op.Load"))).blocking().?.op);
    try expectEqual(.Other, (try Modes.shown(s.resolveOk(save, .@"Op.Save"))).top().view);
}

test "a concurrent operation can continue with a blocking one" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    try expectEqual(.@"Op.Save", (try Modes.shown(s.send(.loadThenSave, {}))).blocking().?.op);
    const started = s.rt.takeStarted(); // both, in the order they started
    try expectEqual(2, started.len);
    try expectEqual(.@"Op.Load", started[0].call.op);
    try expectEqual(.@"Op.Save", started[1].call.op);
}

test "quit gets through a blocking request" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.rt.start();
    const save = (try s.requested(s.send(.save, {}))).call.id;
    try expectEqualSlices(s.rt.availableActions(), &.{.quit});
    // The quit waits for the call, whose `step` hears its report and ends it; no `then` follows.
    const quitting = try Modes.shown(s.send(.quit, {}));
    try expect(quitting.quit == .waiting);
    try expectEqual(save, quitting.blocking().?.id);
    try expectEqual(0, quitting.actions.len);
    try expect(s.resolveOk(save, .@"Op.Save") == .finished);
    try expectEqual(1, s.world.applied.items.len);
    try expect(std.mem.startsWith(u8, s.world.applied.items[0], "Op.Save "));
}

test "the host runs requests the machine doesn't wait for" {
    const s = try Modes.create();
    defer s.destroy();
    _ = s.hstart();
    _ = s.hsend(.open, {});
    try s.world.fail.put(s.world.a, .@"Op.Push", .{ .op_error = .{ .name = .Rejected } });
    const ev = try Modes.shown(s.hsend(.push, {}));
    try expectStack(ev, &.{ .Home, .Err });
    try expectEqual(.Rejected, ev.@"error".?.name);
    try expectEqual(1, s.world.calls.items.len);
    try expectEqual(.@"Op.Push", s.world.calls.items[0].op);
}

// ---- error data ----

const ErrorData = Session(rt_error_data);

test "an error with declared data carries the data of its name" {
    const s = try ErrorData.create();
    defer s.destroy();
    _ = s.rt.start();
    var id = (try s.requested(s.send(.go, {}))).call.id;
    const conflict: ErrorData.R.OpError = .{
        .name = .@"E.Conflict",
        .data = .{ .@"E.Conflict" = .{ .files = &.{"a.txt"} } },
    };
    var ev = try ErrorData.shown(s.rt.resolve(id, 1, .{ .failure = conflict }));
    try expectEqual(.Conflicts, ev.top().view);
    try expectEqualStrings("{\"files\":[\"a.txt\"]}", s.world.error_data);
    _ = s.send(.close, {});

    // The data of another error is an executor bug.
    id = (try s.requested(s.send(.go, {}))).call.id;
    const wrong: ErrorData.R.OpError = .{ .name = .@"E.Conflict", .data = .{ .@"E.Lost" = .{ .done = "x" } } };
    ev = try ErrorData.shown(s.rt.resolve(id, 1, .{ .failure = wrong }));
    try expectEqual(.Err, ev.top().view);
    try expectEqual(.Internal, ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Go E.Conflict: its data is that of E.Lost");
    try expectEqualStrings("Op.Go Internal", s.world.applied.items[1]);
    _ = s.send(.close, {});

    // So is no data.
    id = (try s.requested(s.send(.go, {}))).call.id;
    ev = try ErrorData.shown(s.resolveErr(id, .@"E.Conflict"));
    try expectEqual(.Internal, ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Go E.Conflict: it has no data");
    _ = s.send(.close, {});

    // An error without declared data carries none.
    id = (try s.requested(s.send(.go, {}))).call.id;
    ev = try ErrorData.shown(s.resolveErr(id, .@"E.Other"));
    try expectEqual(.@"E.Other", ev.@"error".?.name);
    try expectEqualStrings("", s.world.error_data);
}

test "OpError.of builds a failure from an error or from a case of Failure" {
    const plain: ErrorData.R.OpError = .of(.@"E.Other", "gone");
    try expectEqual(.@"E.Other", plain.name);
    try expectEqualStrings("gone", plain.cause);
    try expectEqual(null, plain.data);
    const named: ErrorData.R.OpError = .of(rt_error_data.Error.@"E.Other", "");
    try expectEqual(.@"E.Other", named.name);
    const failure: rt_error_data.Failure = .{ .@"E.Lost" = .{ .done = "x" } };
    const lost: ErrorData.R.OpError = .of(failure, "late");
    try expectEqual(.@"E.Lost", lost.name);
    try expectEqualStrings("late", lost.cause);
    try expectEqualStrings("x", lost.data.?.@"E.Lost".done);
}

test "formOf says the form of a view, at compile time and at run time" {
    try comptime expectEqual(rt_actions.Form.F, rt_actions.formOf(.D).?);
    try comptime expectEqual(null, rt_actions.formOf(.Home));
    var view: rt_actions.View = .Home;
    try expectEqual(null, rt_actions.formOf(view));
    view = .D;
    try expectEqual(.F, rt_actions.formOf(view).?);
    var bare: rt_bare.View = .Dlg;
    _ = &bare;
    try expectEqual(null, rt_bare.formOf(bare));
}

test "the data of an error from prepare or from a task is checked too" {
    const s = try ErrorData.create();
    defer s.destroy();
    _ = s.rt.start();
    s.world.prepare_fails = .{ .name = .@"E.Conflict" };
    const ev = try ErrorData.shown(s.send(.go, {}));
    try expectEqual(.Err, ev.top().view);
    try expectEqual(.Internal, ev.@"error".?.name);
    _ = s.send(.close, {});

    s.world.prepare_fails = null;
    const id = (try s.requested(s.rt.startTask(.Tick))).call.id;
    _ = try ErrorData.shown(s.resolveErr(id, .@"E.Conflict"));
    try expectEqualStrings("Op.Bg Internal", s.world.applied.items[s.world.applied.items.len - 1]);
}

// ---- a machine with nothing but views ----

/// The app core of the machine `bare`, which is also its project for the C ABI.
const BareProject = struct {
    pub const machine = rt_bare;
    const R = uim.Runtime(rt_bare);

    pub fn state(_: *const BareProject, _: Allocator, _: []const R.Running) machines.Bare {
        return .{};
    }

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, _: std.Io, _: void) !*BareProject {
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
        defer uim.abi.releaseEvent(event);
        if (event.type == .shown) _ = seen.shown.fetchAdd(1, .monotonic);
        if (event.type == .finished) seen.finished.set(seen.io);
    }
};

test "the host, the C ABI and the simulator run a machine with nothing but views" {
    const C = uim.abi.Abi(BareProject);
    inline for (uim.abi.function_names) |name| _ = &@field(C, name);
    var seen: Seen = .{ .io = std.testing.io };
    const core = C.create(null, null).?;
    try std.testing.expectEqual(1, C.start(core, Seen.onEvent, null, null, null, &seen));
    const main = uim.runtime.main_window;
    _ = C.send(core, main, 1, @backingInt(rt_bare.Action.open), null);
    _ = C.send(core, main, 2, @backingInt(rt_bare.Action.close), null);
    _ = C.edit(core, main, 3, 0, null); // it has no form, no notification and no list: each id is out of range
    _ = C.notify(core, 0, null);
    // Nor an effect: a resolve is dropped where it is sent, and has no number.
    try std.testing.expectEqual(0, C.resolve(core, 1, 1, 0, null));
    try std.testing.expectEqual(null, C.slice(core, main, 3, 0, 0, 1));
    try std.testing.expectEqual(6, C.send(core, main, 3, @backingInt(rt_bare.Action.quit), null));
    try seen.finished.waitTimeout(seen.io, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    C.destroy(core);
    try std.testing.expectEqual(3, seen.shown.load(.monotonic));

    if (!uim.sim.Scheduled.supported) return;
    const S = uim.sim.Simulation(rt_bare);
    const Core = struct {
        const Self = @This();

        gpa: Allocator,
        project: BareProject = .{},
        runtime: *S.Rt,
        world: S.World,

        pub fn destroy(c: *Self) void {
            c.runtime.destroy();
            c.gpa.destroy(c);
        }

        const Make = struct {
            pub fn make(_: *const Make, a: Allocator) !*Self {
                const c = try a.create(Self);
                c.* = .{ .gpa = a, .runtime = undefined, .world = .of(&c.project) };
                c.runtime = S.Rt.create(a, c.project.app());
                return c;
            }
        };
    };
    const mk: Core.Make = .{};
    for (0..5) |seed| try std.testing.expect(try S.simulateScheduled(std.testing.allocator, &mk, seed, 40) == null);
}

// ---- reducers: the request of a call, its action, a refused result ----

const Reducers = Session(rt_reducers);

/// The names of the cases of the union `U`.
fn expectNames(comptime U: type, expected: []const []const u8) !void {
    try expectStrings(expected, @typeInfo(U).@"union".field_names);
}

test "a call names only the actions that can reach its operation" {
    const R = uim.Runtime(rt_reducers);
    // Through `then`, an error route and a route.
    try expectNames(rt_reducers.ActionOf(.@"Op.Save"), &.{ "save", "retry", "check", "pick" });
    try expectNames(rt_reducers.ActionOf(.@"Op.Load"), &.{ "load", "reload", "retry" });
    try expectNames(rt_reducers.ActionOf(.@"Op.Init"), &.{});
    // Without an action: as the operation of a task, or on the way from `start`.
    try expectEqual(?rt_reducers.ActionOf(.@"Op.Load"), @FieldType(R.Call(.@"Op.Load"), "action"));
    try expectEqual(?rt_reducers.ActionOf(.@"Op.Init"), @FieldType(R.Call(.@"Op.Init"), "action"));
    try expectEqual(rt_reducers.ActionOf(.@"Op.Push"), @FieldType(R.Call(.@"Op.Push"), "action"));
    try expectEqual(rt_reducers.CallAction(.@"Op.Save"), @FieldType(R.Call(.@"Op.Save"), "action"));
}

test "an action has one payload type, and a call holds the payload in the case of its action" {
    try expectEqual(void, rt_reducers.PayloadOf(.save));
    try expectEqual(machines.MaybeN, rt_reducers.PayloadOf(.load));
    try expectEqual(machines.MaybeN, rt_reducers.PayloadOf(.pick));
    try expectEqual(machines.MaybeN, @FieldType(rt_reducers.ActionOf(.@"Op.Save"), "pick"));
    try expectEqual(void, @FieldType(rt_reducers.ActionOf(.@"Op.Save"), "save"));

    const s = try Reducers.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.rt.takeStarted();
    try expectEqual(.Pick, (try Reducers.shown(s.send(.choose, {}))).top().view);
    // A payload that arrives at run time is checked against its action.
    try expectEqual(.wrong_payload, (try Reducers.rejected(s.sendAny(.pick, .none))).reason);
    const save = try s.requested(s.send(.pick, .{ .n = 3 }));
    try expectEqual(.@"Op.Save", save.call.op);
    try expectEqual(3, save.call.payload.MaybeN.n.?);
    try expectEqualStrings("pick {\"n\":3}", s.seen.action);
    _ = s.resolveOk(save.call.id, .@"Op.Save");
    _ = s.send(.home, {});
    _ = try s.requested(s.send(.save, {}));
    try expectEqualStrings("save", s.seen.action);
}

test "the hooks after prepare get the request of their call, and a driver reads it by its id" {
    const s = try Reducers.create();
    defer s.destroy();
    s.world.live = .{ .ok = true };
    _ = s.rt.start();
    _ = s.rt.takeStarted();
    const id = (try s.requested(s.send(.reload, {}))).call.id;
    try expectEqualStrings("Op.Load", s.rt.request(id).?.request.@"Op.Load".op);
    try expectEqualStrings("Op.Load", s.rt.request(id).?.effect.?.Load.op);
    _ = s.rt.progress(id, 1, .{ .Load = .{ .percent = 50 } });
    _ = s.resolveOk(id, .@"Op.Load");
    try expectEqual(null, s.rt.request(id)); // no longer in flight
    try expectStrings(&.{
        "subject Op.Load {\"op\":\"Op.Load\"}",
        "onProgress Op.Load {\"op\":\"Op.Load\"}",
        "step Op.Load {\"op\":\"Op.Load\"}",
    }, s.seen.requests.items);
    // A call that needs no IO has its request too, and is done at its first step.
    s.world.pure = &.{.@"Op.Save"};
    _ = s.send(.save, {});
    try expectEqualStrings("step Op.Save {\"op\":\"Op.Save\"}", s.seen.requests.items[3]);
}

test "a refused result goes the way of a failure: the error route, and applyError isn't told" {
    const s = try Reducers.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.rt.takeStarted();
    const save = (try s.requested(s.send(.save, {}))).call.id;
    s.world.refuse = .{ .name = .Refused, .cause = "not a result" };
    const ev = try Reducers.shown(s.resolveOk(save, .@"Op.Save"));
    try expectStack(ev, &.{ .Home, .Err }); // not its `then`
    try expectEqual(.Refused, ev.@"error".?.name);
    try expectEqualStrings("not a result", ev.@"error".?.cause);
    try expectStrings(&.{"Op.Save {}"}, s.world.applied.items);
    try expectStrings(&.{"step Op.Save {\"op\":\"Op.Save\"}"}, s.seen.requests.items);

    // A concurrent call: nothing navigates.
    _ = s.send(.close, {});
    const load = (try s.requested(s.send(.load, .{}))).call.id;
    s.world.refuse = .{ .name = .Refused };
    const after = try Reducers.shown(s.resolveOk(load, .@"Op.Load"));
    try expectStack(after, &.{.Home});
    try expectEqual(null, after.@"error");
    try expectStrings(&.{"Op.Load {}"}, s.world.applied.items[1..]);

    // A call that needs no IO fails at its first step.
    s.world.pure = &.{.@"Op.Save"};
    s.world.refuse = .{ .name = .Refused };
    try expectStack((try Reducers.shown(s.send(.save, {}))), &.{ .Home, .Err });
    try expectStrings(&.{"Op.Save null"}, s.world.applied.items[2..]);
    try expectEqual(0, s.rt.takeStarted().len);
}

test "an operation that would wait for a taken slot fails with Busy before it is prepared" {
    const s = try Reducers.create();
    defer s.destroy();
    _ = s.rt.start();
    _ = s.rt.takeStarted();
    _ = try s.requested(s.send(.push, {})); // holds the slot
    s.seen.submitted.clearRetainingCapacity();
    // Op.Check fails before its request, and its error route leads to the blocking Op.Save.
    s.world.prepare_fails = .{ .name = .Boom };
    const ev = try Reducers.shown(s.send(.retry, {}));
    try expectStrings(&.{"Op.Check -"}, s.seen.submitted.items); // Op.Save was not prepared
    try expectStack(ev, &.{ .Home, .Err });
    try expectEqual(.Busy, ev.@"error".?.name);
    // Each is told: Op.Check of the error its `prepare` failed with, Op.Save of `Busy`.
    try expectStrings(&.{ "Op.Check Boom", "Op.Save Busy" }, s.world.applied.items);
    try expectStrings(&.{ "applyError Op.Check null", "applyError Op.Save null" }, s.seen.requests.items);
    try expectEqual(0, s.rt.takeStarted().len);
}
