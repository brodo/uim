//! Simulation: random sessions on small machines, and planted bugs that the
//! simulator must find. Ported from prototype/uim/test_simulation.py.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const uim = @import("uim");
const m = uim.machine;
const rt_mod = uim.runtime;
const sim = uim.sim;
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const head =
    \\.format = "ui-machine/1", .start = "Home",
    \\.state = {"type": "object", "properties": {
    \\  "ok": {"type": "boolean"},
    \\  "forms": {"type": "object", "properties": {"F": {"type": "object"}}}}},
    \\.forms = {"F": {"properties": {"title": {"type": "string"}, "amend": {"type": "boolean"}}}},
    \\.notifications = {"watcher": {"type": "null"}},
;

/// A main view, a dialog that runs a blocking operation, and a concurrent
/// operation without a request. `close_when` guards the dialog's way out.
fn planted(comptime close_when: []const u8, comptime more: []const u8) []const u8 {
    return head ++
        \\.views = {
        \\  "Home": .{ .kind = "main", .actions = {"open": .{ .do = "Dlg" }, "flip": .{ .do = "Op.Flip" }} },
        \\  "Dlg": .{ .kind = "dialog", .actions = {"run": .{ .do = "Op.Run" }, "close": .{ .do = "back"
    ++ close_when ++
        \\ }} },
        \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
        \\.operations = {"Op.Run": .{ .then = "back" }, "Op.Flip": .{ .mode = "concurrent", .then = "stay" }},
        \\.errors = {"*": "Err"}
    ++ more;
}

const plain = planted("", "");
const with_invariant = planted("",
    \\, .invariants = {"AlwaysOk": .{ .holds = {"Variable": "$.ok", "BooleanEquals": true} }}
);
const no_way_out = planted(", .when = {\"Variable\": \"$.ok\", \"BooleanEquals\": false}", "");

/// Every kind of message has something to do here: a form, payloads with
/// values to pick, all three operation modes, cancelling and a task.
const busy = head ++
    \\.views = {
    \\  "Home": .{ .kind = "main", .actions = {
    \\    "open": .{ .do = "Dlg" }, "ask": .{ .do = "Ask" }, "flip": .{ .do = "Op.Flip" },
    \\    "pick": .{ .do = "Op.Pick", .payload = {"required": ["path"], "properties": {
    \\       "path": {"type": "string"}, "deep": {"type": "boolean"}, "depth": {"type": "integer", "minimum": 1},
    \\       "tags": {"type": "array", "items": {"enum": ["a", "b"]}}}} },
    \\    "slow": .{ .do = "Op.Slow" }, "push": .{ .do = "Op.Push" }, "q": .{ .do = "quit" }} },
    \\  "Dlg": .{ .kind = "dialog", .actions = {"run": .{ .do = "Op.Run" }, "close": .{ .do = "back" }} },
    \\  "Ask": .{ .kind = "dialog", .form = "F", .actions = {
    \\    "submit": .{ .do = "Op.Run", .validForm = true }, "cancel": .{ .do = "back" }} },
    \\  "Err": .{ .kind = "dialog", .actions = {"close": .{ .do = "back" }} }},
    \\.operations = {
    \\  "Op.Run": .{ .then = "back" },
    \\  "Op.Flip": .{ .mode = "concurrent", .then = "stay" },
    \\  "Op.Pick": .{ .mode = "concurrent", .then = "stay" },
    \\  "Op.Slow": .{ .then = "stay", .cancellable = true, .errors = {"E.Slow": "stay"} },
    \\  "Op.Push": .{ .mode = "detached", .then = "stay", .cancellable = true },
    \\  "Op.Bg": .{ .mode = "concurrent", .then = "stay" }},
    \\.tasks = {"Tick": .{ .op = "Op.Bg" }},
    \\.errors = {"*": "Err"},
    \\.invariants = {"Sane": .{ .holds = {"Variable": "$.ok", "IsBoolean": true} }}
;

const Bug = enum {
    none,
    /// `prepare` fails for Op.Run.
    crashes,
    /// Op.Flip turns `$.ok` off.
    flips,
    /// `prepare` fails now and then, from a generator the runs share.
    dice,
};

/// Shared by every core, so two runs of one seed draw different numbers.
var dice: std.Random.DefaultPrng = .init(1);

/// The app core, the executor and the world of the tests.
const Core = struct {
    arena: std.heap.ArenaAllocator,
    machine: m.Machine,
    runtime: *uim.Runtime,
    world: sim.World,
    bug: Bug,
    never_in_dialog: bool,
    ok: bool = true,
    title: []const u8 = "",
    amend: bool = false,
    has_files: bool = true,
    picked: usize = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.arena.deinit();
        gpa.destroy(c);
    }

    // ---- the app core ----

    pub fn state(c: *Core, a: Allocator) !Value {
        var values: ObjectMap = .empty;
        try values.put(a, "title", .{ .string = c.title });
        try values.put(a, "amend", .{ .bool = c.amend });
        var form: ObjectMap = .empty;
        try form.put(a, "values", .{ .object = values });
        try form.put(a, "valid", .{ .bool = c.title.len != 0 });
        var forms: ObjectMap = .empty;
        try forms.put(a, "F", .{ .object = form });
        var live: ObjectMap = .empty;
        try live.put(a, "ok", .{ .bool = c.ok });
        try live.put(a, "forms", .{ .object = forms });
        return .{ .object = live };
    }

    pub fn prepare(c: *Core, a: Allocator, call: *const rt_mod.OpCall) !rt_mod.Prepared {
        if (c.bug == .crashes and std.mem.eql(u8, call.op_name, "Op.Run")) return error.MissingPath;
        if (c.bug == .dice and dice.random().boolean()) return .{ .fail = .{ .name = "Sometimes" } };
        if (std.mem.eql(u8, call.op_name, "Op.Flip")) return .none;
        var request: ObjectMap = .empty;
        try request.put(a, "op", .{ .string = call.op_name });
        return .{ .request = .{ .object = request } };
    }

    pub fn apply(c: *Core, call: *const rt_mod.OpCall, _: Value) !void {
        if (c.bug == .flips and std.mem.eql(u8, call.op_name, "Op.Flip")) c.ok = false;
        if (std.mem.eql(u8, call.op_name, "Op.Pick")) c.picked += 1;
    }

    pub fn edit(c: *Core, _: []const u8, fields: Value) !void {
        if (fields.object.get("title")) |v| c.title = if (v.string.len == 0) "" else "set";
        if (fields.object.get("amend")) |v| c.amend = v.bool;
    }

    // ---- the world ----

    pub fn execute(_: *Core, a: Allocator, request: *const rt_mod.Request) !rt_mod.Outcome {
        var result: ObjectMap = .empty;
        try result.put(a, "done", .{ .string = request.call.op_name });
        return .{ .result = .{ .object = result } };
    }

    pub fn candidates(c: *Core, _: Allocator, name: []const u8, _: *const rt_mod.Shown) !?[]const Value {
        if (!std.mem.eql(u8, name, "path")) return null;
        return if (c.has_files) &.{ .{ .string = "a.txt" }, .{ .string = "b.txt" } } else &.{};
    }

    pub fn disturb(c: *Core, _: Allocator, random: std.Random) !?sim.Change {
        c.has_files = random.boolean();
        return .{ .kind = "watcher" };
    }

    pub fn check(c: *Core, _: *const sim.Simulator, shown: *const rt_mod.Shown, problems: *sim.Problems) !void {
        if (c.never_in_dialog and std.mem.eql(u8, shown.view, "Dlg")) try problems.add("a dialog is open", .{});
    }
};

const Maker = struct {
    machine: []const u8,
    bug: Bug = .none,
    never_in_dialog: bool = false,

    pub fn make(mk: *const Maker) !*Core {
        const c = try gpa.create(Core);
        errdefer gpa.destroy(c);
        c.* = .{
            .arena = .init(gpa),
            .machine = undefined,
            .runtime = undefined,
            .world = sim.World.of(c),
            .bug = mk.bug,
            .never_in_dialog = mk.never_in_dialog,
        };
        errdefer c.arena.deinit();
        var diags: uim.load.Diagnostics = .init(gpa);
        defer diags.deinit();
        c.machine = uim.load.load(c.arena.allocator(), mk.machine, "test.ziggy", &diags) catch |e| {
            for (diags.messages.items) |msg| std.debug.print("{s}\n", .{msg});
            return e;
        };
        c.runtime = try uim.Runtime.create(gpa, &c.machine, uim.App.of(c), .{ .check_app = true });
        return c;
    }
};

/// The first violation among `seeds` seeds.
fn find(mk: *const Maker, seeds: u64, steps: usize) !sim.Violation {
    for (0..seeds) |seed| if (try sim.simulate(gpa, mk, seed, steps)) |v| return v;
    return error.TestExpectedViolation;
}

fn expectFine(mk: *const Maker, seeds: u64, steps: usize) !void {
    for (0..seeds) |seed| if (try sim.simulate(gpa, mk, seed, steps)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

fn last(v: sim.Violation) []const u8 {
    return v.log[v.log.len - 1];
}

test "the planted machine is fine without a bug" {
    try expectFine(&.{ .machine = plain }, 30, 60);
}

test "invariants hold on a machine that uses every kind of message" {
    try expectFine(&.{ .machine = busy }, 40, 150);
}

test "every kind of message is sent" {
    const mk: Maker = .{ .machine = busy };
    const core = try mk.make();
    defer core.destroy();
    var s: sim.Simulator = try .init(gpa, core.runtime, core.world, 1, .{});
    defer s.deinit();
    try expect(try s.run(600) == null);
    var seen: std.EnumSet(std.meta.Tag(sim.Step)) = .empty;
    for (s.steps.items) |recorded| seen.insert(recorded.step);
    try expectEqual(@typeInfo(sim.Step).@"union".field_names.len, seen.count());
    try expect(core.picked != 0);
}

test "an operation that crashes in the app core" {
    const v = try find(&.{ .machine = plain, .bug = .crashes }, 30, 60);
    defer v.deinit();
    try expectContains(v.problem, "ended in Internal");
    try expectContains(last(v), "send run");
}

test "a broken invariant of the machine file" {
    const v = try find(&.{ .machine = with_invariant, .bug = .flips }, 30, 60);
    defer v.deinit();
    try expectEqualStrings("invariant AlwaysOk does not hold", v.problem);
}

test "a dialog that cannot be left" {
    const v = try find(&.{ .machine = no_way_out }, 30, 60);
    defer v.deinit();
    try expectContains(v.problem, "Dlg cannot be left");
}

test "a core that is not deterministic" {
    const v = try find(&.{ .machine = plain, .bug = .dice }, 30, 60);
    defer v.deinit();
    try expectContains(v.problem, "two runs of the same seed differ");
}

test "a project invariant" {
    const v = try find(&.{ .machine = plain, .never_in_dialog = true }, 30, 60);
    defer v.deinit();
    try expectEqualStrings("a dialog is open", v.problem);
    try expectEqualStrings("send open {}", last(v));
}

test "a violation shrinks to the messages that matter" {
    const mk: Maker = .{ .machine = with_invariant, .bug = .flips };
    const short = try sim.shrink(gpa, &mk, try find(&mk, 30, 200), 400);
    defer short.deinit();
    try expectEqualStrings("invariant AlwaysOk does not hold", short.problem);
    try expectEqual(2, short.log.len);
    try expectEqualStrings("start", short.log[0]);
    try expectEqualStrings("send flip {}", short.log[1]);

    // The shrunk steps reproduce it.
    const again = (try sim.replay(gpa, &mk, short.steps, 0)).?;
    defer again.deinit();
    try expectEqual(short.log.len, again.log.len);
    for (short.log, again.log) |a, b| try expectEqualStrings(a, b);
}

test "a violation is printed with its seed and its last messages" {
    const v = try find(&.{ .machine = plain, .never_in_dialog = true }, 30, 60);
    defer v.deinit();
    const text = try gpa.print("{f}", .{v});
    defer gpa.free(text);
    try expectContains(text, "a dialog is open\n  last messages:\n  ");
    try expect(std.mem.endsWith(u8, text, "\n  send open {}"));
}

test "steps replay the course of a run" {
    const mk: Maker = .{ .machine = busy };
    const first_core = try mk.make();
    defer first_core.destroy();
    var first: sim.Simulator = try .init(gpa, first_core.runtime, first_core.world, 3, .{});
    defer first.deinit();
    try expect(try first.run(80) == null);

    const second_core = try mk.make();
    defer second_core.destroy();
    var second: sim.Simulator = try .init(gpa, second_core.runtime, second_core.world, 0, .{});
    defer second.deinit();
    try expect(try second.replay(first.steps.items) == null);
    try expectEqual(first.log.items.len, second.log.items.len);
    for (first.log.items, second.log.items) |a, b| try expectEqualStrings(a, b);
}

test "a world without hooks" {
    const mk: Maker = .{ .machine = plain };
    const core = try mk.make();
    defer core.destroy();
    var nothing: struct {} = .{};
    var s: sim.Simulator = try .init(gpa, core.runtime, sim.World.of(&nothing), 5, .{});
    defer s.deinit();
    try expect(try s.run(60) == null);
}
