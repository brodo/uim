//! Runtime behaviour, independent of the GitDesk machine (ui-machine-format.md).
//! Ported from prototype/uim/test_uim.py. The test acts as the host: it runs
//! requests through a scripted executor and resolves them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const m = uim.machine;
const rt_mod = uim.runtime;
const Runtime = uim.Runtime;
const Event = rt_mod.Event;
pub const OpError = rt_mod.OpError;
const OpCall = rt_mod.OpCall;
pub const Frame = rt_mod.Frame;
const Request = rt_mod.Request;
const Shown = rt_mod.Shown;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// A machine file with the standard live state, the notification `watcher`,
/// the form `F` with the field `name` and `start: Home`; `body` adds the rest.
fn doc(comptime body: []const u8) []const u8 {
    return
    \\.format = "ui-machine/1", .start = "Home",
    \\.state = {"type": "object", "properties": {
    \\  "ok": {"type": "boolean"},
    \\  "forms": {"type": "object", "properties": {"F": {"type": "object"}}}}},
    \\.notifications = {"watcher": {"type": "object"}},
    \\.forms = {"F": {"properties": {"name": {"type": "string"}}}},
    ++ body;
}

const Failure = union(enum) { op_error: OpError, crash };

/// The app core and the executor for tests: state is plain JSON; every operation becomes one request.
const World = struct {
    a: Allocator,
    live: Value,
    pure: []const []const u8 = &.{},
    /// "Op.A {json}" for a result, "Op.A Name" for an error.
    applied: std.ArrayList([]const u8) = .empty,
    opened: std.ArrayList([]const u8) = .empty,
    closed: std.ArrayList([]const u8) = .empty,
    edits: std.ArrayList([]const u8) = .empty,
    /// Operations the executor ran, with the params of their call.
    calls: std.ArrayList(struct { op: []const u8, params: Value }) = .empty,
    /// The next request for an operation fails like this.
    fail: std.StringHashMapUnmanaged(Failure) = .empty,
    /// The hook with this name fails with error.Boom.
    boom: []const u8 = "",
    prepare_fails: ?OpError = null,
    /// The data of the last error `applyError` got, as JSON text.
    error_data: []const u8 = "",
    /// Views whose view model names the view; every other view model is `{}`.
    named_views: []const []const u8 = &.{},
    /// What `slice` returns, as JSON text.
    rows: []const u8 = "[]",
    /// What `subject` returns, as JSON text.
    subject_json: []const u8 = "null",

    fn init(a: Allocator) !World {
        return .{ .a = a, .live = try parse(a, "{\"ok\": true, \"forms\": {}}") };
    }

    fn set(w: *World, path: []const []const u8, value_json: []const u8) !void {
        var obj = &w.live.object;
        for (path[0 .. path.len - 1]) |key| {
            const entry = try obj.getOrPut(w.a, key);
            if (!entry.found_existing) entry.value_ptr.* = .{ .object = .empty };
            obj = &entry.value_ptr.object;
        }
        try obj.put(w.a, path[path.len - 1], try parse(w.a, value_json));
    }

    fn check(w: *World, comptime hook: []const u8) !void {
        if (std.mem.eql(u8, w.boom, hook)) return error.Boom;
    }

    pub fn state(w: *World, _: Allocator) !Value {
        try w.check("state");
        return w.live;
    }

    pub fn prepare(w: *World, a: Allocator, call: *const OpCall) !rt_mod.Prepared {
        try w.check("prepare");
        if (w.prepare_fails) |e| return .{ .fail = e };
        for (w.pure) |p| if (std.mem.eql(u8, p, call.op_name)) return .none;
        var obj: ObjectMap = .empty;
        try obj.put(a, "op", .{ .string = call.op_name });
        return .{ .request = .{ .object = obj } };
    }

    pub fn apply(w: *World, call: *const OpCall, result: Value) !void {
        try w.check("apply");
        try w.applied.append(w.a, try w.a.print("{s} {f}", .{ call.op_name, std.json.fmt(result, .{}) }));
    }

    pub fn applyError(w: *World, call: *const OpCall, err: OpError) !void {
        try w.check("applyError");
        try w.applied.append(w.a, try w.a.print("{s} {s}", .{ call.op_name, err.name }));
        w.error_data = try w.a.print("{f}", .{std.json.fmt(err.data, .{})});
    }

    pub fn onProgress(w: *World, _: *const OpCall, _: Value) !void {
        try w.check("onProgress");
    }

    pub fn subject(w: *World, a: Allocator, _: *const OpCall) !Value {
        return parse(a, w.subject_json);
    }

    pub fn viewModel(w: *World, a: Allocator, frame: Frame) !Value {
        try w.check("viewModel");
        var obj: ObjectMap = .empty;
        for (w.named_views) |name| if (std.mem.eql(u8, name, frame.name))
            try obj.put(a, "view", .{ .string = frame.name });
        return .{ .object = obj };
    }

    pub fn slice(w: *World, a: Allocator, _: Frame, list: []const u8, _: usize, _: usize) !Value {
        try w.check("slice");
        if (!std.mem.eql(u8, list, "rows")) return error.NoSuchList;
        return parse(a, w.rows);
    }

    pub fn edit(w: *World, form: []const u8, fields: Value) !void {
        try w.check("edit");
        try w.edits.append(w.a, try w.a.print("{s} {f}", .{ form, std.json.fmt(fields, .{}) }));
    }

    pub fn onOpen(w: *World, frame: Frame) !void {
        try w.check("onOpen");
        try w.opened.append(w.a, frame.name);
    }

    pub fn onClose(w: *World, frame: Frame) !void {
        try w.check("onClose");
        try w.closed.append(w.a, frame.name);
    }

    pub fn onExternal(w: *World, _: []const u8, data: Value) !void {
        try w.check("onExternal");
        if (data == .object) for (data.object.keys(), data.object.values()) |k, v|
            try w.live.object.put(w.a, try w.a.dupe(u8, k), try uim.json.clone(w.a, v));
    }

    /// The executor: fails as scripted, otherwise `{"done": op}`.
    fn execute(w: *World, op: []const u8, params: Value) !rt_mod.Outcome {
        try w.calls.append(w.a, .{ .op = op, .params = try uim.json.clone(w.a, params) });
        if (w.fail.fetchRemove(op)) |entry| return switch (entry.value) {
            .op_error => |e| .{ .failure = e },
            .crash => .{ .failure = .{ .name = "Internal", .cause = "crash" } },
        };
        var obj: ObjectMap = .empty;
        try obj.put(w.a, "done", .{ .string = op });
        return .{ .result = .{ .object = obj } };
    }
};

const Session = struct {
    arena: std.heap.ArenaAllocator,
    machine: m.Machine,
    world: World,
    rt: *Runtime,

    fn create(comptime machine_text: []const u8) !*Session {
        const gpa = std.testing.allocator;
        const s = try gpa.create(Session);
        errdefer gpa.destroy(s);
        s.arena = .init(gpa);
        errdefer s.arena.deinit();
        const a = s.arena.allocator();
        var diags: uim.load.Diagnostics = .init(gpa);
        defer diags.deinit();
        s.machine = uim.load.load(a, machine_text, "test.ziggy", &diags) catch |e| {
            for (diags.messages.items) |msg| std.debug.print("{s}\n", .{msg});
            return e;
        };
        s.world = try .init(a);
        s.rt = try Runtime.create(gpa, &s.machine, uim.App.of(&s.world), .{ .check_app = true });
        return s;
    }

    fn destroy(s: *Session) void {
        s.rt.destroy();
        s.arena.deinit();
        std.testing.allocator.destroy(s);
    }

    fn json(s: *Session, text: ?[]const u8) !?Value {
        return if (text) |t| try parse(s.arena.allocator(), t) else null;
    }

    // ---- straight to the runtime ----

    fn send(s: *Session, action: []const u8, payload: ?[]const u8) !Event {
        return s.rt.send(action, try s.json(payload), null);
    }

    fn sendAt(s: *Session, action: []const u8, revision: u64) !Event {
        return s.rt.send(action, null, revision);
    }

    fn resolveOk(s: *Session, id: u64, result: []const u8) !Event {
        return s.rt.resolve(id, .{ .result = (try s.json(result)).? });
    }

    fn resolveErr(s: *Session, id: u64, name: []const u8) !Event {
        return s.rt.resolve(id, .{ .failure = .{ .name = name } });
    }

    fn notify(s: *Session, data: []const u8) !Event {
        return s.rt.notify("watcher", (try s.json(data)).?);
    }

    fn task(s: *Session, name: []const u8) !Event {
        for (s.machine.tasks, 0..) |t, i| if (std.mem.eql(u8, t.name, name)) return s.rt.startTask(@intCast(i));
        return error.UnknownTask;
    }

    // ---- through the host: requests run through the executor at once ----

    fn hstart(s: *Session) !Event {
        return s.drive(try s.rt.start());
    }

    fn hsend(s: *Session, action: []const u8, payload: ?[]const u8) !Event {
        return s.drive(try s.send(action, payload));
    }

    fn hnotify(s: *Session, data: []const u8) !Event {
        return s.drive(try s.notify(data));
    }

    fn run(s: *Session, id: u64, op: []const u8, params: Value) !Event {
        return s.rt.resolve(id, try s.world.execute(op, params));
    }

    fn drive(s: *Session, first: Event) !Event {
        const a = s.arena.allocator();
        var ev = first;
        while (true) {
            const Started = struct { id: u64, op: []const u8, params: Value };
            var started: std.ArrayList(Started) = .empty;
            for (try s.rt.takeStarted()) |r|
                try started.append(a, .{
                    .id = r.call.id,
                    .op = r.call.op_name,
                    .params = try uim.json.clone(a, r.call.params),
                });
            for (started.items) |r| {
                const out = try s.run(r.id, r.op, r.params);
                if (ev != .requested) ev = out;
            }
            if (ev == .requested) {
                const r = ev.requested;
                ev = try s.run(r.call.id, r.call.op_name, try uim.json.clone(a, r.call.params));
            } else if (started.items.len == 0) return ev;
        }
    }

    fn stackIs(s: *Session, names: []const []const u8) !void {
        try expectEqual(names.len, s.rt.depth());
        for (names, 0..) |n, i| try expectEqualStrings(n, s.rt.frameAt(i).name);
    }

    fn available(s: *Session, name: []const u8) !bool {
        return s.rt.isAvailable(name);
    }
};

fn parse(a: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{});
}

fn shown(ev: Event) !*const Shown {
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

fn rejected(ev: Event) !rt_mod.Rejected {
    if (ev != .rejected) {
        std.debug.print("expected rejected, got {t}\n", .{ev});
        return error.TestUnexpectedEvent;
    }
    return ev.rejected;
}

fn requested(ev: Event) !*const Request {
    if (ev != .requested) {
        std.debug.print("expected requested, got {t}\n", .{ev});
        return error.TestUnexpectedEvent;
    }
    return ev.requested;
}

fn failed(ev: Event) !rt_mod.Failed {
    if (ev != .failed) {
        std.debug.print("expected failed, got {t}\n", .{ev});
        return error.TestUnexpectedEvent;
    }
    return ev.failed;
}

fn expectStack(sh: *const Shown, names: []const []const u8) !void {
    try expectEqual(names.len, sh.stack.len);
    for (names, sh.stack) |n, v| try expectEqualStrings(n, v);
}

fn expectJson(expected: []const u8, actual: Value) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    if (!uim.json.eql(try parse(arena.allocator(), expected), actual)) {
        std.debug.print("expected {s}, got {f}\n", .{ expected, std.json.fmt(actual, .{}) });
        return error.TestExpectedEqual;
    }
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

fn count(list: []const []const u8, item: []const u8) usize {
    var n: usize = 0;
    for (list) |x| n += @intFromBool(std.mem.eql(u8, x, item));
    return n;
}

// ---- navigation ----

const navigation = doc(
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }, "menu": .{ .do = "Menu" },
    \\           "fold": .{ .do = "Fold" }, "other": .{ .do = "Other" }} },
    \\  "Other": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} },
    \\  "Dlg": .{ .kind = "dialog", .actions = {"inner": .{ .do = "Dlg2" }, "close": .{ .do = "back" },
    \\      "run": .{ .do = "Op.Done" },
    \\          "fail": .{ .do = "Op.Fails" }} },
    \\  "Dlg2": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }, "home": .{ .do = "home" }} },
    \\  "Fold": .{ .kind = "foldout", .actions = {"menu": .{ .do = "Menu" }, "dlg": .{ .do = "Dlg" },
    \\           "close": .{ .do = "back" }} },
    \\  "Menu": .{ .kind = "menu", .actions = {"close": .{ .do = "back" }, "fold": .{ .do = "Fold" }} },
    \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
    \\  "Swap": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
    \\},
    \\.operations = {
    \\  "Op.Done": .{ .then = "back" },
    \\  "Op.Fails": .{ .then = "stay", .errors = {"E.Swap": .{ .replace = "Swap" }, "E.Stay": "stay"} }
    \\},
    \\.errors = {"*": "Err"}
);

test "dialogs stack and back pops one" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    _ = try s.hsend("inner", null);
    try s.stackIs(&.{ "Home", "Dlg", "Dlg2" });
    try expectEqualStrings("Dlg", (try shown(try s.hsend("close", null))).view);
    _ = try s.hsend("inner", null);
    try expectEqualStrings("Home", (try shown(try s.hsend("home", null))).view);
    try s.stackIs(&.{"Home"});
}

test "a main view replaces the stack" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    _ = try s.hsend("close", null);
    _ = try s.hsend("other", null);
    try s.stackIs(&.{"Other"});
    try expect(count(s.world.closed.items, "Home") == 1);
}

test "transients close for dialogs, and higher ranks nest" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("fold", null);
    _ = try s.hsend("menu", null);
    try s.stackIs(&.{ "Home", "Fold", "Menu" }); // a menu opens over a foldout
    _ = try s.hsend("fold", null);
    try s.stackIs(&.{ "Home", "Fold" }); // a foldout closes menus and foldouts
    _ = try s.hsend("dlg", null);
    try s.stackIs(&.{ "Home", "Dlg" }); // a dialog closes transients
}

test "back never pops the main view" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    _ = try s.hsend("run", null);
    try s.stackIs(&.{"Home"});
}

test "error routes, and the error is cleared on the next action" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    try s.world.fail.put(s.world.a, "Op.Fails", .{ .op_error = .{ .name = "E.Other", .cause = "boom" } });
    const ev = try shown(try s.hsend("fail", null));
    try expectEqualStrings("Err", ev.view);
    try expectStack(ev, &.{ "Home", "Dlg", "Err" });
    try expectEqualStrings("E.Other", ev.@"error".?.name);
    try expectEqualStrings("boom", ev.@"error".?.cause);
    try expect((try shown(try s.hsend("close", null))).@"error" == null);
}

test "replace and stay" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    try s.world.fail.put(s.world.a, "Op.Fails", .{ .op_error = .{ .name = "E.Swap" } });
    try expectStack(try shown(try s.hsend("fail", null)), &.{ "Home", "Swap" });
    _ = try s.hsend("close", null);
    _ = try s.hsend("open", null);
    try s.world.fail.put(s.world.a, "Op.Fails", .{ .op_error = .{ .name = "E.Stay", .cause = "try again" } });
    const ev = try shown(try s.hsend("fail", null));
    try expectEqualStrings("Dlg", ev.view);
    try expectEqualStrings("E.Stay", ev.@"error".?.name);
    try expectEqual(2, count(s.world.opened.items, "Dlg")); // stay does not reopen the dialog
}

test "an executor crash becomes the error Internal" {
    const s = try Session.create(navigation);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    try s.world.fail.put(s.world.a, "Op.Fails", .crash);
    const ev = try shown(try s.hsend("fail", null));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
}

// ---- actions ----

const actions = doc(
    \\.views = {
    \\  "Home": .{ .kind = "main", .global = true, .actions = {
    \\    "guarded": .{ .do = "Op.A", .when = {"Variable": "$.ok", "BooleanEquals": true} },
    \\    "notHere": .{ .do = "Op.A", .when = {"Not": {"Variable": "$.view", "StringEquals": "Home"}} },
    \\    "typed": .{ .do = "R", .payload = {"required": ["n"], "properties": {"n": {"type": "integer"}}} },
    \\    "withParams": .{ .do = "D", .params = {"mode": "squash"},
    \\                    .payload = {"properties": {"x": {"type": "string"}}} },
    \\    "override": .{ .do = "Op.A", .then = "D" }} },
    \\  "D": .{ .kind = "dialog", .form = "F",
    \\        .params = {"properties": {"mode": {"type": "string"}, "x": {"type": "string"}}}, .actions = {
    \\    "submit": .{ .do = "Op.A", .validForm = true }, "close": .{ .do = "back" },
    \\    "onX": .{ .do = "Home", .when = {"Variable": "$.params.x", "IsPresent": true} },
    \\    "again": .{ .do = .{ .replace = "D" } }, "fresh": .{ .do = .{ .replace = "D" }, .drop = ["x"] }} },
    \\  "Big": .{ .kind = "main", .actions = {} },
    \\  "Small": .{ .kind = "main", .actions = {} }
    \\},
    \\.operations = {"Op.A": .{ .then = "back", .params = {"properties": {"mode": {"type": "string"}}} }},
    \\.routes = {"R": .{ .cases = [.{ .when = {"Variable": "$.payload.n", "NumericGreaterThan": 10},
    \\    .do = "Big" }], .otherwise = "Small" }},
    \\.global = {"g": .{ .do = "Op.A" }, "guarded": .{ .do = "Op.A" }}
);

test "when follows the live state and the view" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    try expect(try s.available("guarded"));
    try s.world.set(&.{"ok"}, "false");
    const r = try rejected(try s.hsend("guarded", null));
    try expectEqualStrings("Home", r.shown.?.view);
    try expectEqual(0, s.world.calls.items.len);
    try expect(!try s.available("notHere"));
}

test "view actions override global ones" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    try s.world.set(&.{"ok"}, "false");
    try expect(!try s.available("guarded")); // the view's guarded version wins
    try expect(try s.available("g"));
    try expectStrings(&.{ "g", "typed", "withParams", "override" }, try s.rt.availableActions());
}

test "an unknown action is rejected" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    try expectContains((try rejected(try s.hsend("nope", null))).reason, "no action");
}

test "the payload is validated and routes can read it" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    try expectContains((try rejected(try s.hsend("typed", null))).reason, "missing \"n\"");
    try expectContains((try rejected(try s.hsend("typed", "{\"n\": \"7\"}"))).reason, "expected \"integer\"");
    try expectContains((try rejected(try s.hsend("typed", "{\"n\": 7, \"m\": 1}"))).reason, "unexpected property");
    try expectEqualStrings("Big", (try shown(try s.hsend("typed", "{\"n\": 70}"))).view);
}

test "params reach the opened view and operations" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    const ev = try shown(try s.hsend("withParams", "{\"x\": \"1\"}"));
    try expectJson("{\"mode\": \"squash\", \"x\": \"1\"}", ev.params);
    try s.world.set(&.{ "forms", "F" }, "{\"valid\": true}");
    _ = try s.hsend("submit", null);
    // the operation takes only what it declares
    try expectJson("{\"mode\": \"squash\"}", s.world.calls.items[s.world.calls.items.len - 1].params);
}

test "a view holds only the params it declares" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("withParams", "{\"x\": \"1\"}");
    try expect(try s.available("onX")); // when may read the top view's params
    try expectJson("{}", (try shown(try s.hsend("onX", null))).params); // Home declares none
    _ = try s.hsend("withParams", null);
    try expectJson("{\"mode\": \"squash\"}", s.rt.top().?.params);
    try expect(!try s.available("onX"));
}

test "an action can drop params of its view" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("withParams", "{\"x\": \"1\"}");
    try expectJson("{\"mode\": \"squash\", \"x\": \"1\"}", (try shown(try s.hsend("again", null))).params);
    try expectJson("{\"mode\": \"squash\"}", (try shown(try s.hsend("fresh", null))).params);
}

test "the validForm gate" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("withParams", null);
    // a missing form counts as invalid
    try expectContains((try rejected(try s.hsend("submit", null))).reason, "form F is not valid");
    try s.world.set(&.{ "forms", "F" }, "{\"valid\": false}");
    try expect(!try s.available("submit"));
    try s.world.set(&.{ "forms", "F" }, "{\"valid\": true}");
    try expectEqualStrings("Home", (try shown(try s.hsend("submit", null))).view);
}

test "an action's then overrides the operation's" {
    const s = try Session.create(actions);
    defer s.destroy();
    _ = try s.hstart();
    try expectEqualStrings("D", (try shown(try s.hsend("override", null))).view);
}

// ---- requires ----

const requires = doc(
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {"extra": .{ .do = "Extra" }, "ask": .{ .do = "Ask" }} },
    \\  "Extra": .{ .kind = "main", .actions = {"ask": .{ .do = "Ask" }, "run": .{ .do = "Op.Slow" }},
    \\            .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "Home" } },
    \\  "Ask": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }, "more": .{ .do = "More" }},
    \\          .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" } },
    \\  "More": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }},
    \\           .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "home" } }
    \\},
    \\.operations = {"Op.Slow": .{ .then = "stay" }}
);

test "a view is left when its ground is gone" {
    const s = try Session.create(requires);
    defer s.destroy();
    _ = try s.hstart();
    try expectEqualStrings("Extra", (try shown(try s.hsend("extra", null))).view);
    const revision = s.rt.revision;
    const ev = try shown(try s.hnotify("{\"ok\": false}"));
    try expectStack(ev, &.{"Home"});
    try expectStrings(&.{ "Home", "Extra" }, s.world.closed.items);
    try expect(ev.revision > revision); // what the shell sent for Extra is now stale
}

test "a view that may not open is passed over" {
    const s = try Session.create(requires);
    defer s.destroy();
    _ = try s.hstart();
    try s.world.set(&.{"ok"}, "false");
    try expectStack(try shown(try s.hsend("extra", null)), &.{"Home"});
    try expectStack(try shown(try s.hsend("ask", null)), &.{"Home"}); // the dialog went back at once
}

test "requires goes back or home" {
    const s = try Session.create(requires);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("ask", null);
    try expectStack(try shown(try s.hsend("more", null)), &.{ "Home", "Ask", "More" });
    try expectStack(try shown(try s.hnotify("{\"ok\": false}")), &.{"Home"}); // home closes every dialog
    try s.world.set(&.{"ok"}, "true");
    _ = try s.hsend("ask", null);
    try expectStack(try shown(try s.hnotify("{\"ok\": false}")), &.{"Home"});
}

test "only the top view is checked, then the next one on top" {
    const s = try Session.create(requires);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("extra", null);
    _ = try s.hsend("ask", null);
    try s.world.set(&.{"ok"}, "false");
    // Ask goes back, then Extra is on top and leaves too
    try expectStack(try shown(try s.rt.refresh()), &.{"Home"});
}

test "nothing moves while a blocking request is awaited" {
    const s = try Session.create(requires);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("extra", null);
    const id = (try requested(try s.send("run", null))).call.id;
    try expectStack(try shown(try s.notify("{\"ok\": false}")), &.{"Extra"});
    try expectStack(try shown(try s.resolveOk(id, "{}")), &.{"Home"});
}

// ---- failures ----

test "a param of the wrong type is a machine bug" {
    // The payload says nothing about the type of `id`, so only the runtime can tell.
    const s = try Session.create(doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {
        \\    "open": .{ .do = "Item", .payload = {"properties": {"id": {}}} },
        \\    "run": .{ .do = "Op.X", .payload = {"properties": {"id": {}}} }} },
        \\  "Item": .{ .kind = "dialog", .params = {"properties": {"id": {"type": "integer"}}},
        \\      .actions = {"close": .{ .do = "back" }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
        \\},
        \\.operations = {"Op.X": .{ .then = "back", .params = {"properties": {"id": {"type": "integer"}}} }},
        \\.errors = {"*": "Err"}
    ));
    defer s.destroy();
    _ = try s.hstart();
    const ev = try shown(try s.hsend("run", "{\"id\": \"7\"}"));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectEqual(0, s.world.calls.items.len); // the operation never ran
    _ = try s.hsend("close", null);
    try expectEqualStrings("Machine.Params", (try failed(try s.hsend("open", "{\"id\": \"7\"}"))).name);
}

test "an unrouted error and a loop fail the machine" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"a": .{ .do = "Op.X" }} }},
        \\.operations = {"Op.X": .{ .then = "back" }}
    ));
    defer s.destroy();
    _ = try s.hstart();
    try s.world.fail.put(s.world.a, "Op.X", .{ .op_error = .{ .name = "Unrouted" } });
    try expectEqualStrings("Unrouted", (try failed(try s.hsend("a", null))).name);

    const s2 = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"loop": .{ .do = "R" }} }},
        \\.operations = {},
        \\.routes = {"R": .{ .cases = [.{ .when = {"Variable": "$.ok", "BooleanEquals": true}, .do = "R" }],
        \\    .otherwise = "Home" }}
    ));
    defer s2.destroy();
    _ = try s2.hstart();
    try expectEqualStrings("Machine.Loop", (try failed(try s2.hsend("loop", null))).name);
}

test "an error route that leads back to the failing operation fails the machine" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"go": .{ .do = "Op.A" }} }},
        \\.operations = {"Op.A": .{ .then = "stay" }},
        \\.errors = {"*": "Op.A"}
    ));
    defer s.destroy();
    _ = try s.hstart();
    s.world.prepare_fails = .{ .name = "E.X" };
    try expectEqualStrings("Machine.Loop", (try failed(try s.send("go", null))).name);
}

test "a view that loses its ground with nothing below it fails the machine" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "dialog", .actions = {"x": .{ .do = "stay" }},
        \\  .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" } }},
        \\.operations = {}
    ));
    defer s.destroy();
    try s.world.set(&.{"ok"}, "false");
    const f = try failed(try s.rt.start());
    try expectEqualStrings("Internal", f.name);
    try expectContains(f.cause, "no view is below it");
}

test "a `requires` that leads to a view that can't open fails the machine" {
    const s = try Session.create(doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }} },
        \\  "Dlg": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }},
        \\    .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "Item" } },
        \\  "Item": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }},
        \\    .params = {"properties": {"id": {"type": "string"}}, "minProperties": 1} }
        \\},
        \\.operations = {}
    ));
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    const f = try failed(try s.notify("{\"ok\": false}"));
    try expectEqualStrings("Internal", f.name);
    try expectContains(f.cause, "the `requires` of Dlg leads to a view that can't open: Item");
}

test "the live state is checked against the state schema" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"a": .{ .do = "back", .when = {"Variable": "$.ok",
        \\    "BooleanEquals": true} }} }},
        \\.operations = {}
    ));
    defer s.destroy();
    try s.world.set(&.{"ok"}, "\"yes\""); // wrong type: the state schema says boolean
    const f = try failed(try s.hstart()); // the first Shown reads the state for the available actions
    try expectEqualStrings("Internal", f.name);
    try expectContains(f.cause, "$.ok: expected \"boolean\"");
}

test "an error in a hook fails the machine" {
    const hooks = [_][]const u8{
        "onExternal", "onProgress", "edit", "onOpen", "onClose", "viewModel", "state", "slice",
    };
    for (hooks) |hook| {
        const s = try Session.create(doc(
            \\.views = {"Home": .{ .kind = "main", .lists = {"rows": {}}, .actions = {"open": .{ .do = "Dlg" }} },
            \\          "Dlg": .{ .kind = "dialog", .form = "F", .actions = {"close": .{ .do = "back" }} }},
            \\.operations = {"Op.Bg": .{ .then = "stay" }},
            \\.tasks = {"Tick": .{ .op = "Op.Bg" }}
        ));
        defer s.destroy();
        _ = try s.rt.start();
        var ev: Event = undefined;
        if (std.mem.eql(u8, hook, "onProgress")) {
            const id = (try requested(try s.task("Tick"))).call.id;
            s.world.boom = hook;
            ev = try s.rt.progress(id, .null);
        } else if (std.mem.eql(u8, hook, "edit")) {
            _ = try s.send("open", null);
            s.world.boom = hook;
            ev = try s.rt.edit("F", uim.json.emptyObject(), null);
        } else if (std.mem.eql(u8, hook, "onClose")) {
            _ = try s.send("open", null);
            s.world.boom = hook;
            ev = try s.send("close", null);
        } else if (std.mem.eql(u8, hook, "slice")) {
            s.world.boom = hook;
            try expect(try s.rt.slice("rows", 0, 1, null) == null);
            ev = try s.rt.refresh();
        } else {
            s.world.boom = hook;
            ev = if (std.mem.eql(u8, hook, "onExternal"))
                try s.notify("{}")
            else if (std.mem.eql(u8, hook, "onOpen"))
                try s.send("open", null)
            else
                try s.rt.refresh();
        }
        const f = failed(ev) catch |e| {
            std.debug.print("hook {s}\n", .{hook});
            return e;
        };
        try expectEqualStrings("Internal", f.name);
        try expectContains(f.cause, hook);
        try expectEqualStrings(f.cause, (try failed(try s.notify("{}"))).cause); // a failed machine stays failed
        try expectEqual(0, (try s.rt.availableActions()).len);
        try expect(try s.rt.slice("rows", 0, 1, null) == null);
    }
}

test "a slice for a list the view doesn't have is refused for that call only" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .lists = {"rows": {}, "cols": {}},
        \\  .actions = {"q": .{ .do = "quit" }} }},
        \\.operations = {}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    try std.testing.expectError(error.NoSuchList, s.rt.slice("nope", 0, 1, null)); // the view declares none
    try std.testing.expectError(error.NoSuchList, s.rt.slice("cols", 0, 1, null)); // the app core has none
    try expect(try s.rt.slice("rows", 0, 1, null) != null);
    _ = try shown(try s.rt.refresh()); // the machine runs on
}

test "what slice returns is an array of items that match the list's schema" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .lists = {"rows": {"type": "object", "required": ["n"]}},
        \\  .actions = {"q": .{ .do = "quit" }} }},
        \\.operations = {}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    s.world.rows = "[{\"n\": 1}, {\"n\": 2}]";
    try expectEqual(2, (try s.rt.slice("rows", 0, 2, null)).?.array.items.len);
    s.world.rows = "[{\"n\": 1}, {}]";
    try expect(try s.rt.slice("rows", 0, 2, null) == null);
    try expectContains((try failed(try s.rt.refresh())).cause, "an item of rows in Home does not match its schema");
}

test "slice returns an array" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .lists = {"rows": {}}, .actions = {"q": .{ .do = "quit" }} }},
        \\.operations = {}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    s.world.rows = "{\"rows\": []}";
    try expect(try s.rt.slice("rows", 0, 2, null) == null);
    try expectContains((try failed(try s.rt.refresh())).cause, "slice: rows is not an array");
}

test "a view model that doesn't match its schema fails the machine" {
    const s = try Session.create(doc(
        \\.views = {
        \\  "Home": .{ .kind = "main", .viewModel = {"properties": {"view": {"type": "string"}}},
        \\    .actions = {"open": .{ .do = "Bare" }} },
        \\  "Bare": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {}
    ));
    defer s.destroy();
    s.world.named_views = &.{ "Home", "Bare" };
    try expectJson("{\"view\": \"Home\"}", (try shown(try s.rt.start())).view_model);
    // Without `viewModel` the view model is `{}`.
    const cause = (try failed(try s.send("open", null))).cause;
    try expectContains(cause, "the view model of Bare does not match its schema");
}

test "without check_app a view model is not checked" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diags: uim.load.Diagnostics = .init(gpa);
    defer diags.deinit();
    const machine = try uim.load.load(arena.allocator(), doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ), "test.ziggy", &diags);
    var world: World = try .init(arena.allocator());
    world.named_views = &.{"Home"};
    const rt = try Runtime.create(gpa, &machine, uim.App.of(&world), .{ .check_app = false });
    defer rt.destroy();
    try expectJson("{\"view\": \"Home\"}", (try shown(try rt.start())).view_model);
}

test "a subject matches the operation's schema, and is null without one" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main",
        \\  .actions = {"named": .{ .do = "Op.Named" }, "bare": .{ .do = "Op.Bare" }} }},
        \\.operations = {
        \\  "Op.Named": .{ .then = "stay", .subject = {"type": "object", "required": ["repo"]} },
        \\  "Op.Bare": .{ .then = "stay" }}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    s.world.subject_json = "{\"repo\": \"a\"}";
    try expectJson("{\"repo\": \"a\"}", (try requested(try s.send("named", null))).subject);
    _ = try s.rt.resolve(1, .{ .result = .null });
    const cause = (try failed(try s.send("bare", null))).cause;
    try expectContains(cause, "the subject of Op.Bare does not match its schema");
}

test "a notification of a kind the machine doesn't declare, or with data that doesn't match, is rejected" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    const unknown = try rejected(try s.rt.notify("nobody", .null));
    try expectEqualStrings("notify:nobody", unknown.action);
    try expectContains(unknown.reason, "the machine declares no such notification");
    try expectContains((try rejected(try s.rt.notify("watcher", .{ .bool = true }))).reason, "invalid data");
    try expect(!s.world.live.object.contains("x"));
    _ = try shown(try s.notify("{\"x\": 1}"));
    try expect(s.world.live.object.contains("x"));
}

test "an edit whose fields don't match the form's schema is rejected" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .form = "F", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ));
    defer s.destroy();
    _ = try s.rt.start();
    const a = s.arena.allocator();
    for ([_][]const u8{ "{\"name\": 1}", "{\"other\": \"x\"}" }) |fields|
        try expectContains((try rejected(try s.rt.edit("F", try parse(a, fields), null))).reason, "invalid fields");
    try expectEqual(0, s.world.edits.items.len);
    _ = try shown(try s.rt.edit("F", try parse(a, "{\"name\": \"x\"}"), null));
    try expectEqual(1, s.world.edits.items.len);
}

test "quit" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ));
    defer s.destroy();
    _ = try s.hstart();
    try expect(try s.hsend("q", null) == .finished);
    try std.testing.expectError(error.NotRunning, s.send("q", null));
}

test "nothing happens before start or after quit" {
    const s = try Session.create(doc(
        \\.views = {"Home": .{ .kind = "main", .form = "F", .actions = {"q": .{ .do = "quit" }} }}, .operations = {}
    ));
    defer s.destroy();
    try std.testing.expectError(error.NotRunning, s.rt.refresh());
    try std.testing.expectError(error.NotRunning, s.notify("{\"ok\": false}"));
    try std.testing.expectError(error.NotRunning, s.rt.edit("F", uim.json.emptyObject(), null));
    try std.testing.expectError(error.NotRunning, s.rt.progress(1, .null));
    try expectEqualStrings("Home", (try shown(try s.hstart())).view); // the session can still start
    try expect(try s.hsend("q", null) == .finished);
    try expect(try s.notify("{\"ok\": false}") == .finished);
    try expect(try s.rt.edit("F", uim.json.emptyObject(), null) == .finished);
    try expect(try s.rt.refresh() == .finished);
    try expectJson("true", s.world.live.object.get("ok").?); // the hooks weren't called
    try expectEqual(0, s.world.edits.items.len);
}

// ---- requests and resolve ----

const requests = doc(
    \\.views = {
    \\  "Home": .{ .kind = "main", .viewModel = {"properties": {"view": {"type": "string"}}},
    \\           .actions = {"run": .{ .do = "Op.A" }, "pure": .{ .do = "Op.P" },
    \\           "check": .{ .do = "Op.Check" },
    \\           "guarded": .{ .do = "Op.A", .when = {"Variable": "$.ok", "BooleanEquals": true} }} },
    \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
    \\  "Done": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} }
    \\},
    \\.operations = {"Op.A": .{ .then = "Done" }, "Op.P": .{ .then = "Done" }, "Op.Check": .{ .then = "Done",
    \\    .errors = {"Form.Invalid": "stay"} }},
    \\.errors = {"*": "Err"}
);

test "an operation becomes one request, and resolve continues" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    const r = try requested(try s.send("run", null));
    try expectEqual(1, r.call.id);
    try expectEqualStrings("Op.A", r.call.op_name);
    try expectJson("{\"op\": \"Op.A\"}", r.payload);
    try expectEqualStrings("run", r.call.action.?);
    try expectEqual(0, s.world.applied.items.len); // nothing applied before the result arrives
    try expectEqualStrings("Done", (try shown(try s.resolveOk(1, "{\"x\": 1}"))).view);
    try expectStrings(&.{"Op.A {\"x\":1}"}, s.world.applied.items);
}

test "busy while a request is pending" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("run", null);
    try expectEqual(0, (try s.rt.availableActions()).len);
    const r = try rejected(try s.send("run", null));
    try expectContains(r.reason, "busy: waiting for Op.A");
    try expectEqualStrings("Home", r.shown.?.view); // the last view shown
    try std.testing.expectError(error.UnknownRequest, s.resolveOk(99, "{}"));
}

test "an error outcome reaches applyError and routes" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("run", null);
    const ev = try shown(try s.rt.resolve(1, .{ .failure = .{ .name = "Git.Boom", .cause = "bad" } }));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Git.Boom", ev.@"error".?.name);
    try expectEqualStrings("bad", ev.@"error".?.cause);
    try expectStrings(&.{"Op.A Git.Boom"}, s.world.applied.items);
}

test "a pure operation runs without a request" {
    const s = try Session.create(requests);
    defer s.destroy();
    s.world.pure = &.{"Op.P"};
    _ = try s.rt.start();
    try expectEqualStrings("Done", (try shown(try s.send("pure", null))).view);
    try expectStrings(&.{"Op.P null"}, s.world.applied.items);
}

test "prepare can fail early, without a request" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    s.world.prepare_fails = .{ .name = "Form.Invalid", .cause = "name taken" };
    const ev = try shown(try s.send("check", null));
    try expectEqualStrings("Home", ev.view);
    try expectEqualStrings("Form.Invalid", ev.@"error".?.name);
}

test "Shown carries the view model and the available actions" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    try s.world.set(&.{"ok"}, "false");
    s.world.named_views = &.{"Home"};
    const ev = try shown(try s.rt.refresh());
    try expectJson("{\"view\": \"Home\"}", ev.view_model);
    try expectStrings(&.{ "run", "pure", "check" }, ev.actions);
}

test "notify updates the app and shows the view again" {
    const s = try Session.create(requests);
    defer s.destroy();
    _ = try s.rt.start();
    try expect(count((try shown(try s.notify("{\"ok\": false}"))).actions, "guarded") == 0);
    _ = try s.send("run", null);
    const ev = try shown(try s.notify("{\"ok\": true}"));
    try expectEqualStrings("Op.A", ev.busy.?); // shown again while busy, but nothing is clickable
    try expectEqual(0, ev.actions.len);
}

// ---- tasks, progress, cancel, typed requests ----

const tasks = doc(
    \\.views = {"Home": .{ .kind = "main", .actions = {"run": .{ .do = "Op.A" }, "slow": .{ .do = "Op.Slow" }} },
    \\          "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }, "Elsewhere": .{ .kind = "main",
    \\              .actions = {} }},
    \\.operations = {
    \\  "Op.A": .{ .then = "Elsewhere", .request = {"type": "object", "required": ["op"]},
    \\      .result = {"type": "object", "required": ["done"]} },
    \\  "Op.Slow": .{ .then = "Elsewhere", .cancellable = true },
    \\  "Op.Bg": .{ .then = "Elsewhere" }
    \\},
    \\.errors = {"Cancelled": "stay", "*": "Err"},
    \\.tasks = {"Tick": .{ .op = "Op.Bg", .when = {"Variable": "$.ok", "BooleanEquals": true} }}
);

test "a task never navigates and runs beside a blocking request" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    const fg = try requested(try s.send("slow", null));
    const fg_id = fg.call.id;
    const bg = try requested(try s.task("Tick"));
    try expect(bg.background() and !fg.background());
    const ev = try shown(try s.resolveOk(bg.call.id, "{}"));
    try expectEqualStrings("Home", ev.view);
    try expectEqualStrings("Op.Slow", ev.busy.?);
    try expectEqual(1, ev.running.len);
    try expectEqualStrings("Op.Slow", ev.running[0].op_name);
    try expectEqualStrings("Elsewhere", (try shown(try s.resolveOk(fg_id, "{}"))).view);
}

test "app core bugs in a task become Internal errors" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    // a reducer bug
    const id = (try requested(try s.task("Tick"))).call.id;
    s.world.boom = "apply";
    const ev = try shown(try s.resolveOk(id, "{}"));
    try expectEqualStrings("Home", ev.view);
    try expect(ev.@"error" == null);
    try expectStrings(&.{"Op.Bg Internal"}, s.world.applied.items);
    // a bug while building the request
    s.world.boom = "prepare";
    try expectEqualStrings("Home", (try shown(try s.task("Tick"))).view);
    try expectEqualStrings("Op.Bg Internal", s.world.applied.items[1]);
    // a task without a request
    s.world.pure = &.{"Op.Bg"};
    s.world.boom = "apply";
    try expectEqualStrings("Home", (try shown(try s.task("Tick"))).view);
    try expectEqual(3, s.world.applied.items.len);
    // only a bug in applyError fails the machine
    s.world.pure = &.{};
    s.world.boom = "applyError";
    const id2 = (try requested(try s.task("Tick"))).call.id;
    try expectEqualStrings("Internal", (try failed(try s.resolveErr(id2, "Offline"))).name);
}

test "a task's when, and one at a time" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try requested(try s.task("Tick"));
    try expectEqualStrings("already running", (try rejected(try s.task("Tick"))).reason);
    const s2 = try Session.create(tasks);
    defer s2.destroy();
    _ = try s2.rt.start();
    try s2.world.set(&.{"ok"}, "false");
    try expectEqualStrings("not available in the current state", (try rejected(try s2.task("Tick"))).reason);
}

test "progress and cancel" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    const req = try requested(try s.send("slow", null));
    try expect((try shown(try s.rt.progress(req.call.id, .null))).running[0].cancellable);
    try expectEqual(req, (try s.rt.cancel(req.call.id)).?);
    try expect((try shown(try s.rt.refresh())).running[0].cancelling);
    const ev = try shown(try s.resolveErr(req.call.id, "Cancelled"));
    try expectEqualStrings("Home", ev.view);
    try expectEqualStrings("Cancelled", ev.@"error".?.name);
}

test "late messages about a finished request are ignored" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    const id = (try requested(try s.send("slow", null))).call.id;
    _ = try s.resolveOk(id, "{}");
    try expectEqualStrings("Elsewhere", (try shown(try s.rt.progress(id, .null))).view);
    try expect(try s.rt.cancel(id) == null);
    try expectEqualStrings("Elsewhere", (try shown(try s.resolveOk(id, "{}"))).view);
    try expectStrings(&.{"Op.Slow {}"}, s.world.applied.items); // applied once
    try std.testing.expectError(error.UnknownRequest, s.rt.progress(99, .null)); // never made
}

test "typed request and result" {
    const s = try Session.create(tasks);
    defer s.destroy();
    _ = try s.rt.start();
    const id = (try requested(try s.send("run", null))).call.id; // the request {"op": …} matches
    const ev = try shown(try s.resolveOk(id, "{\"nope\": 1}"));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "result does not match");
}

// ---- revisions ----

const revisions = doc(
    \\.views = {"Home": .{ .kind = "main", .actions = {"open": .{ .do = "Ask" }} },
    \\          "Ask": .{ .kind = "dialog", .form = "F",
    \\                    .actions = {"submit": .{ .do = "Op.A" }, "cancel": .{ .do = "back" }} },
    \\          "Sure": .{ .kind = "dialog", .actions = {"submit": .{ .do = "Op.B" }, "cancel": .{ .do = "back" }} }},
    \\.operations = {"Op.A": .{ .then = "Sure" }, "Op.B": .{ .then = "home" }}
);

test "the revision changes with the view stack only" {
    const s = try Session.create(revisions);
    defer s.destroy();
    const home = (try shown(try s.rt.start())).revision;
    const ask = (try shown(try s.send("open", null))).revision;
    try expect(ask != home);
    try expectEqual(ask, (try shown(try s.notify("{\"ok\": false}"))).revision); // new data, same views
    try expectEqual(ask, (try shown(try s.rt.refresh())).revision);
    try expect((try shown(try s.send("cancel", null))).revision != ask);
}

test "a second click does not confirm the next dialog" {
    const s = try Session.create(revisions);
    defer s.destroy();
    const home = (try shown(try s.rt.start())).revision;
    const ask = (try shown(try s.sendAt("open", home))).revision;
    const first = (try requested(try s.sendAt("submit", ask))).call.id;
    const sure = try shown(try s.resolveOk(first, "{}"));
    try expectEqualStrings("Sure", sure.view);
    const sure_revision = sure.revision;
    const late = try rejected(try s.sendAt("submit", ask)); // the double click, meant for Ask
    try expectContains(late.reason, "stale");
    try expect(s.rt.pending == null); // Op.B did not start
    try expectEqualStrings("Sure", s.rt.top().?.name);
    try expectEqualStrings("Op.B", (try requested(try s.sendAt("submit", sure_revision))).call.op_name);
}

test "edits reach the app core unless stale or the form is gone" {
    const s = try Session.create(revisions);
    defer s.destroy();
    const home = (try shown(try s.rt.start())).revision;
    const ask = (try shown(try s.send("open", null))).revision;
    const a = s.arena.allocator();
    try expectEqualStrings("Ask", (try shown(try s.rt.edit("F", try parse(a, "{\"name\": \"x\"}"), ask))).view);
    try expectContains((try rejected(try s.rt.edit("F", try parse(a, "{\"name\": \"y\"}"), home))).reason, "stale");
    _ = try s.send("cancel", null);
    const gone = try rejected(try s.rt.edit("F", try parse(a, "{\"name\": \"z\"}"), null));
    try expectContains(gone.reason, "no open view has the form F");
    try expectStrings(&.{"F {\"name\":\"x\"}"}, s.world.edits.items);
}

// ---- modes ----

const modes = doc(
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {"load": .{ .do = "Op.Load",
    \\      .payload = {"properties": {"n": {"type": "integer"}}} },
    \\           "save": .{ .do = "Op.Save" }, "maybeSave": .{ .do = "R" }, "loadThenSave": .{ .do = "Op.Load",
    \\               .then = "Op.Save" },
    \\           "open": .{ .do = "Dlg" }, "quit": .{ .do = "quit" }} },
    \\  "Dlg": .{ .kind = "dialog", .actions = {"push": .{ .do = "Op.Push" }, "close": .{ .do = "back" }} },
    \\  "Other": .{ .kind = "main", .actions = {"home": .{ .do = "Home" }} },
    \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }
    \\},
    \\.operations = {"Op.Load": .{ .mode = "concurrent", .then = "stay" },
    \\               "Op.Push": .{ .mode = "detached", .then = "back", .cancellable = true },
    \\               "Op.Save": .{ .then = "Other" }},
    \\.routes = {"R": .{ .cases = [.{ .when = {"Variable": "$.ok", "BooleanEquals": true}, .do = "Other" }],
    \\    .otherwise = "Op.Save" }},
    \\.errors = {"*": "Err"}
);

test "a detached operation continues at once and keeps other operations out" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("open", null);
    const ev = try shown(try s.send("push", null));
    try expectEqualStrings("Home", ev.view); // its `then` (back) ran at once
    try expect(ev.busy == null);
    try expectEqual(1, ev.running.len);
    try expectEqual(.detached, ev.running[0].mode);
    // what could start a blocking operation is disabled
    try expectStrings(&.{ "load", "open", "quit" }, ev.actions);
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len);
    const push = started[0].call.id;
    try expectEqualStrings("busy: waiting for Op.Push", (try rejected(try s.send("save", null))).reason);
    // even if its route would not
    try expectEqualStrings("busy: waiting for Op.Push", (try rejected(try s.send("maybeSave", null))).reason);
    try expectEqualStrings("Dlg", (try shown(try s.send("open", null))).view); // navigation goes on
    const done = try shown(try s.resolveOk(push, "{}"));
    try expectEqualStrings("Dlg", done.view); // success never navigates
    try expectEqual(0, done.running.len);
    try expectStrings(&.{"Op.Push {}"}, s.world.applied.items);
    try expect(count(done.actions, "push") == 1);
}

test "a detached failure follows its error route when it arrives" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("open", null);
    _ = try s.send("push", null);
    const push = (try s.rt.takeStarted())[0].call.id;
    _ = try s.send("open", null);
    const ev = try shown(try s.resolveErr(push, "Rejected"));
    try expectStack(ev, &.{ "Home", "Dlg", "Err" });
    try expectEqualStrings("Rejected", ev.@"error".?.name);
}

test "the latest concurrent request wins, and its outcome never navigates" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("load", "{\"n\": 1}");
    const ev = try shown(try s.send("load", "{\"n\": 2}"));
    try expectEqual(1, ev.running.len);
    try expect(ev.busy == null);
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len); // the replaced one no longer needs to run
    const second = started[0].call.id;
    try expectEqual(second, ev.running[0].id);
    try expectEqualStrings("Home", (try shown(try s.resolveOk(1, "{\"n\": 1}"))).view); // late: ignored
    try expectStrings(&.{"Op.Load Superseded"}, s.world.applied.items); // the app core was told
    _ = try s.resolveOk(second, "{\"n\": 2}");
    try expectEqualStrings("Op.Load {\"n\":2}", s.world.applied.items[1]);
    _ = try s.send("load", null);
    const third = (try s.rt.takeStarted())[0].call.id;
    const failed_ev = try shown(try s.resolveErr(third, "Boom"));
    try expectEqualStrings("Home", failed_ev.view);
    try expect(failed_ev.@"error" == null);
    try expectEqualStrings("Op.Load Boom", s.world.applied.items[2]);
}

test "a concurrent operation runs beside a blocking one, but not the other way round" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    _ = try s.send("load", null);
    const load = (try s.rt.takeStarted())[0].call.id;
    const save = (try requested(try s.send("save", null))).call.id;
    // blocking stops every action
    try expectEqualStrings("busy: waiting for Op.Save", (try rejected(try s.send("load", null))).reason);
    try expectEqualStrings("Op.Save", (try shown(try s.resolveOk(load, "{}"))).busy.?);
    try expectEqualStrings("Other", (try shown(try s.resolveOk(save, "{}"))).view);
}

test "a concurrent operation can continue with a blocking one" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    try expectEqualStrings("Op.Save", (try requested(try s.send("loadThenSave", null))).call.op_name);
    const started = try s.rt.takeStarted();
    try expectEqual(1, started.len);
    try expectEqualStrings("Op.Load", started[0].call.op_name);
}

test "quit gets through a blocking request" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.rt.start();
    const save = (try requested(try s.send("save", null))).call.id;
    try expectStrings(&.{"quit"}, try s.rt.availableActions());
    try expect(try s.send("quit", null) == .finished);
    try expect(try s.resolveOk(save, "{}") == .finished); // its outcome no longer matters
    try expectEqual(0, s.world.applied.items.len);
}

test "the host runs requests the machine doesn't wait for" {
    const s = try Session.create(modes);
    defer s.destroy();
    _ = try s.hstart();
    _ = try s.hsend("open", null);
    try s.world.fail.put(s.world.a, "Op.Push", .{ .op_error = .{ .name = "Rejected" } });
    const ev = try shown(try s.hsend("push", null));
    try expectStack(ev, &.{ "Home", "Err" });
    try expectEqualStrings("Rejected", ev.@"error".?.name);
    try expectEqual(1, s.world.calls.items.len);
    try expectEqualStrings("Op.Push", s.world.calls.items[0].op);
}

// ---- error data ----

const error_data = doc(
    \\.defs = {"Conflict": {"type": "object", "required": ["files"],
    \\    "properties": {"files": {"type": "array", "items": {"type": "string"}}}}},
    \\.errorData = {"E.Conflict": {"$ref": "#/$defs/Conflict"}},
    \\.views = {"Home": .{ .kind = "main", .actions = {"go": .{ .do = "Op.Go" }} },
    \\          "Conflicts": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} },
    \\          "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
    \\.operations = {"Op.Go": .{ .then = "stay", .errors = {"E.Conflict": "Conflicts"} }, "Op.Bg": .{ .then = "stay" }},
    \\.errors = {"*": "Err"},
    \\.tasks = {"Tick": .{ .op = "Op.Bg" }}
);

test "the data of an error is checked against the schema of its name" {
    const s = try Session.create(error_data);
    defer s.destroy();
    _ = try s.rt.start();
    var id = (try requested(try s.send("go", null))).call.id;
    const conflict = (try s.json("{\"files\": [\"a.txt\"]}")).?;
    var ev = try shown(try s.rt.resolve(id, .{ .failure = .{ .name = "E.Conflict", .data = conflict } }));
    try expectEqualStrings("Conflicts", ev.view);
    try expectEqualStrings("{\"files\":[\"a.txt\"]}", s.world.error_data);
    _ = try s.send("close", null);

    // Data that doesn't match is an executor bug.
    id = (try requested(try s.send("go", null))).call.id;
    const wrong = (try s.json("{\"files\": 3}")).?;
    ev = try shown(try s.rt.resolve(id, .{ .failure = .{ .name = "E.Conflict", .data = wrong } }));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    try expectContains(ev.@"error".?.cause, "Op.Go E.Conflict: its data does not match its schema");
    try expectEqualStrings("Op.Go Internal", s.world.applied.items[1]);
    _ = try s.send("close", null);

    // So is no data.
    id = (try requested(try s.send("go", null))).call.id;
    try expectEqualStrings("Internal", (try shown(try s.resolveErr(id, "E.Conflict"))).@"error".?.name);
    _ = try s.send("close", null);

    // An error without declared data may carry any.
    id = (try requested(try s.send("go", null))).call.id;
    ev = try shown(try s.rt.resolve(id, .{ .failure = .{ .name = "E.Other", .data = .{ .integer = 42 } } }));
    try expectEqualStrings("E.Other", ev.@"error".?.name);
    try expectEqualStrings("42", s.world.error_data);
}

test "the data of an error from prepare or from a task is checked too" {
    const s = try Session.create(error_data);
    defer s.destroy();
    _ = try s.rt.start();
    s.world.prepare_fails = .{ .name = "E.Conflict", .data = .{ .integer = 1 } };
    const ev = try shown(try s.send("go", null));
    try expectEqualStrings("Err", ev.view);
    try expectEqualStrings("Internal", ev.@"error".?.name);
    _ = try s.send("close", null);

    s.world.prepare_fails = null;
    const id = (try requested(try s.task("Tick"))).call.id;
    _ = try shown(try s.rt.resolve(id, .{ .failure = .{ .name = "E.Conflict", .data = .{ .integer = 1 } } }));
    try expectEqualStrings("Op.Bg Internal", s.world.applied.items[s.world.applied.items.len - 1]);
}
