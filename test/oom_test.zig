//! Running out of memory: every allocation of the loader, the generator and a
//! runtime session is made to fail once. Each must report `error.OutOfMemory`
//! and leak nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const m = uim.machine;
const rt_mod = uim.runtime;
const Event = rt_mod.Event;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// A machine that uses every part of the format.
const machine_text =
    \\.format = "ui-machine/1", .start = "Op.Init", .state = "State",
    \\.errors = {"*": "Err"},
    \\.notifications = {"watcher": "Watched"},
    \\.forms = {"F": "FFields"},
    \\.invariants = {"Sane": .{ .holds = {"Variable": "$.ok", "IsBoolean": true} }},
    \\.global = {"quit": .{ .do = "quit" }},
    \\.views = {
    \\  "Home": .{ .kind = "main", .global = true, .lists = {"rows": "Row"},
    \\    .viewModel = "Title", .actions = {
    \\    "open": .{ .do = "Dlg", .payload = "Id" },
    \\    "load": .{ .do = "Op.Load" }, "sync": .{ .do = "Op.Sync" },
    \\    "pure": .{ .do = "Op.Pure" }, "bad": .{ .do = "Op.Bad" }} },
    \\  "Dlg": .{ .kind = "dialog", .form = "F", .params = "Id",
    \\    .viewModel = "Title",
    \\    .requires = .{ .holds = {"Variable": "$.ok", "BooleanEquals": true}, .otherwise = "back" },
    \\    .actions = {"submit": .{ .do = "Pick", .validForm = true }, "close": .{ .do = "back" }} },
    \\  "Err": .{ .kind = "dialog", .viewModel = "Title", .actions = {"close": .{ .do = "back" }} }},
    \\.routes = {"Pick": .{
    \\  .cases = [.{ .when = {"Variable": "$.params.id", "StringMatches": "x*"}, .do = "Op.Save" }],
    \\  .otherwise = "back" }},
    \\.operations = {
    \\  "Op.Init": .{ .then = "Home", .subject = "Subject" },
    \\  "Op.Save": .{ .then = "back", .cancellable = true, .params = "Id",
    \\              .subject = "Subject",
    \\              .result = "Done" },
    \\  "Op.Load": .{ .then = "stay", .mode = "concurrent", .subject = "Subject" },
    \\  "Op.Sync": .{ .then = "stay", .mode = "detached", .subject = "Subject" },
    \\  "Op.Pure": .{ .then = "stay" },
    \\  "Op.Bad": .{ .then = "stay" },
    \\  "Op.Tick": .{ .then = "stay", .subject = "Subject" }},
    \\.tasks = {"Tick": .{ .op = "Op.Tick", .when = {"Variable": "$.ok", "BooleanEquals": true} }}
;

/// The types of both machines.
const types =
    \\$ = any
    \\
    \\struct State {
    \\    ok: bool,
    \\    forms: Forms,
    \\}
    \\
    \\struct Forms {
    \\    F: ?FormState,
    \\}
    \\
    \\struct FormState {
    \\    valid: ?bool,
    \\}
    \\
    \\struct Id {
    \\    /// constraint: minLength 1
    \\    id: bytes,
    \\}
    \\
    \\struct Title {
    \\    title: ?bytes,
    \\    params: ?{:}bytes,
    \\}
    \\
    \\struct Subject {
    \\    op: bytes,
    \\}
    \\
    \\struct Watched {
    \\    ok: bool,
    \\}
    \\
    \\struct FFields {
    \\    name: ?bytes,
    \\}
    \\
    \\struct Row {
    \\    name: bytes,
    \\}
    \\
    \\struct Done {}
    \\
    \\struct Broken {
    \\    error: bool,
    \\}
;

/// The same machine with mistakes, so that the loader also writes diagnostics.
const broken_text =
    \\.format = "ui-machine/1", .start = "Nowhere", .state = "Broken",
    \\.views = {"home": .{ .kind = "window", .form = "G", .params = {"maxLength": 1},
    \\  .actions = {"Go": .{ .do = .{ .replace = "back" }, .when = {"Variable": "x"} }} }},
    \\.operations = {"Op.A": .{ .mode = "slow" }}
;

fn loadOnce(gpa: Allocator, text: []const u8, valid: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diags: uim.load.Diagnostics = .init(gpa);
    defer diags.deinit();
    if (uim.load.load(arena.allocator(), text, types, "test.ziggy", &diags)) |_| {
        try expect(valid);
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidMachine => try expect(!valid and diags.messages.items.len > 5),
    }
}

test "the loader" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadOnce, .{ machine_text, true });
    try std.testing.checkAllAllocationFailures(std.testing.allocator, loadOnce, .{ broken_text, false });
}

fn generateOnce(gpa: Allocator) !void {
    var diags: uim.gen.Diagnostics = .init(gpa);
    defer diags.deinit();
    // The caller's writer is not under test: it has memory.
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try uim.gen.generate(gpa, .{ .machine = machine_text, .types = types, .name = "test.ziggy" }, &out.writer, &diags);
    try expect(std.mem.indexOf(u8, out.written(), "pub const machine: m.Machine") != null);
}

test "the generator" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, generateOnce, .{});
}

/// An app core that allocates in every hook that is given an allocator. Its
/// own state lives in `arena`, which is not under test.
const App = struct {
    arena: Allocator,
    live: Value,

    pub fn state(app: *App, a: Allocator) !Value {
        return uim.json.clone(a, app.live);
    }

    pub fn prepare(_: *App, a: Allocator, call: *const rt_mod.OpCall) !rt_mod.Prepared {
        if (std.mem.eql(u8, call.op_name, "Op.Pure")) return .none;
        if (std.mem.eql(u8, call.op_name, "Op.Bad"))
            return .{ .fail = .{ .name = "E.Bad", .cause = try a.dupe(u8, "prepare said no") } };
        var obj: ObjectMap = .empty;
        try obj.put(a, "op", .{ .string = try a.dupe(u8, call.op_name) });
        return .{ .request = .{ .object = obj } };
    }

    pub fn subject(_: *App, a: Allocator, call: *const rt_mod.OpCall) !Value {
        var obj: ObjectMap = .empty;
        try obj.put(a, "op", .{ .string = try a.dupe(u8, call.op_name) });
        return .{ .object = obj };
    }

    pub fn viewModel(_: *App, a: Allocator, frame: rt_mod.Frame) !Value {
        var obj: ObjectMap = .empty;
        try obj.put(a, "title", .{ .string = try a.dupe(u8, frame.name) });
        try obj.put(a, "params", try uim.json.clone(a, frame.params));
        return .{ .object = obj };
    }

    pub fn slice(_: *App, a: Allocator, _: rt_mod.Frame, list: []const u8, _: usize, limit: usize) !Value {
        var rows: std.json.Array = try .initCapacity(a, limit);
        for (0..limit) |_| {
            var row: ObjectMap = .empty;
            try row.put(a, "name", .{ .string = try a.dupe(u8, list) });
            rows.appendAssumeCapacity(.{ .object = row });
        }
        return .{ .array = rows };
    }

    pub fn onExternal(app: *App, _: []const u8, data: Value) !void {
        try app.live.object.put(app.arena, "ok", data.object.get("ok").?);
    }
};

fn parse(a: Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{});
}

fn expectEvent(tag: std.meta.Tag(Event), ev: Event) !void {
    if (ev == .failed) std.debug.print("failed: {s}: {s}\n", .{ ev.failed.name, ev.failed.cause });
    if (ev == .rejected and tag != .rejected) std.debug.print("rejected: {s}\n", .{ev.rejected.reason});
    try expectEqual(tag, std.meta.activeTag(ev));
}

fn expectView(name: []const u8, ev: Event) !void {
    try expectEvent(.shown, ev);
    try std.testing.expectEqualStrings(name, ev.shown.view);
}

/// A session that goes through every kind of message. `gpa` is the runtime's allocator.
fn session(gpa: Allocator, machine: *const m.Machine) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var app: App = .{
        .arena = arena,
        .live = try parse(arena, "{\"ok\": true, \"forms\": {\"F\": {\"valid\": true}}}"),
    };
    const empty = try parse(arena, "{}");
    const id = try parse(arena, "{\"id\": \"x1\"}");

    const rt = try uim.Runtime.create(gpa, machine, uim.App.of(&app), .{ .check_app = true });
    defer rt.destroy();
    // Whatever ran out of memory, the runtime can still be asked and destroyed.
    errdefer {
        _ = rt.refresh() catch {};
        _ = rt.availableActions() catch {};
        _ = rt.violatedInvariants() catch {};
    }

    // A blocking start, then a dialog with params and a form.
    var ev = try rt.start();
    try expectEvent(.requested, ev);
    try expectView("Home", try rt.resolve(ev.requested.call.id, .{ .result = empty }));
    try expectView("Dlg", try rt.send("open", id, null));
    try expectView("Dlg", try rt.edit("F", try parse(arena, "{\"name\": \"a\"}"), null));
    try expect(try rt.isAvailable("submit"));
    try expectEqual(0, (try rt.violatedInvariants()).len);

    // A route to a blocking, cancellable operation with params and a result schema.
    ev = try rt.send("submit", null, null);
    try expectEvent(.requested, ev);
    const save = ev.requested.call.id;
    try expectView("Dlg", try rt.progress(save, .null));
    try expect(try rt.cancel(save) != null);
    try expectEvent(.rejected, try rt.send("close", null, null)); // busy
    try expectView("Home", try rt.resolve(save, .{ .result = empty }));

    // A concurrent operation, replaced by a newer request for it.
    try expectView("Home", try rt.send("load", null, null));
    try expectView("Home", try rt.send("load", null, null));
    var started = try rt.takeStarted();
    try expectEqual(1, started.len);
    try expectView("Home", try rt.resolve(started[0].call.id, .{ .result = empty }));

    // A detached operation that fails and follows the error route.
    try expectView("Home", try rt.send("sync", null, null));
    started = try rt.takeStarted();
    try expectEqual(1, started.len);
    const failure: rt_mod.Outcome = .{ .failure = .{ .name = "E.Net", .cause = "offline" } };
    try expectView("Err", try rt.resolve(started[0].call.id, failure));
    try expectView("Home", try rt.send("close", null, null));

    // A task, an operation without a request, and one that fails in `prepare`.
    ev = try rt.startTask(0);
    try expectEvent(.requested, ev);
    try expectView("Home", try rt.resolve(ev.requested.call.id, .{ .result = empty }));
    try expectView("Home", try rt.send("pure", null, null));
    try expectView("Err", try rt.send("bad", null, null));
    try expectView("Err", try rt.refresh());
    try expectView("Home", try rt.send("close", null, null));

    // A view that loses its ground, a slice, rejections, and the end.
    try expectView("Dlg", try rt.send("open", id, null));
    try expectView("Home", try rt.notify("watcher", try parse(arena, "{\"ok\": false}")));
    try expectEqual(3, (try rt.slice("rows", 0, 3, null)).?.array.items.len);
    try expectEvent(.rejected, try rt.send("nope", null, null));
    try expectEvent(.rejected, try rt.send("load", null, 0));
    try expectEvent(.rejected, try rt.send("open", empty, null)); // the payload lacks "id"
    try expectEvent(.rejected, try rt.startTask(0)); // its `when` no longer holds
    try expectEvent(.finished, try rt.send("quit", null, null));
}

test "a runtime session" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var diags: uim.load.Diagnostics = .init(std.testing.allocator);
    defer diags.deinit();
    const machine = try uim.load.load(arena.allocator(), machine_text, types, "test.ziggy", &diags);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, session, .{&machine});
}
