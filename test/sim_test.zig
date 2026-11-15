//! Simulation: random sessions on small machines, and planted bugs that the
//! simulator must find. The
//! machines are in sim_machines.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("sim_machines.zig");
const sim = uim.sim;
const plain = machines.plain.M;
const no_way_out = machines.no_way_out.M;
const busy = machines.busy.M;
const gpa = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const Bug = enum {
    none,
    /// `prepare` builds the request of another operation for Op.Run.
    crashes,
    /// Op.Flip turns `$.ok` off.
    flips,
    /// `prepare` fails now and then, from a generator the runs share.
    dice,
};

/// Shared by every core, so two runs of one seed draw different numbers.
var dice: std.Random.DefaultPrng = .init(1);

/// The app core, the executor and the world of the tests, for the machine in `M`.
fn Core(comptime M: type) type {
    return struct {
        const Self = @This();
        const S = sim.Simulation(M);
        const Rt = S.Rt;

        runtime: *Rt,
        world: S.World,
        bug: Bug,
        never_in_dialog: bool,
        always_ok: bool,
        ok: bool = true,
        title: []const u8 = "",
        amend: bool = false,
        has_files: bool = true,
        picked: usize = 0,
        progress: i64 = 0,

        pub fn destroy(c: *Self) void {
            c.runtime.destroy();
            gpa.destroy(c);
        }

        // ---- the app core ----

        pub fn state(c: *Self, _: Allocator, _: []const Rt.Running) M.State {
            return .{ .ok = c.ok };
        }

        pub fn prepare(c: *Self, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) Rt.Prepared(op) {
            if (c.bug == .crashes and op == .@"Op.Run") return .{ .fail = .{ .name = .Internal, .cause = "crashed" } };
            if (c.bug == .dice and dice.random().boolean()) return .{ .fail = .{ .name = .Sometimes } };
            if (op == .@"Op.Flip") return .none;
            return .{ .request = {} };
        }

        pub fn apply(c: *Self, comptime op: M.Operation, _: Rt.Call(op), _: ?M.ResultOf(op)) void {
            if (c.bug == .flips and op == .@"Op.Flip") c.ok = false;
            if (comptime is(op, "Op.Pick")) c.picked += 1;
        }

        pub fn onProgress(c: *Self, comptime op: M.Operation, _: Rt.Call(op), data: M.ProgressOf(op)) void {
            if (comptime is(op, "Op.Push")) c.progress += 1 + data.percent;
        }

        pub fn edit(c: *Self, comptime form: M.Form, fields: M.FieldsOf(form)) void {
            if (fields.title) |title| c.title = if (title.len == 0) "" else "set";
            if (fields.amend) |amend| c.amend = amend;
        }

        pub fn validate(c: *Self, _: Allocator, comptime form: M.Form) Rt.Checked(form) {
            return .{
                .fields = .{ .title = c.title, .amend = c.amend },
                .errors = .{ .title = if (c.title.len == 0) "Required" else null },
            };
        }

        /// Is `op` the operation called `name`? Not every machine here has it.
        fn is(comptime op: M.Operation, comptime name: []const u8) bool {
            return std.mem.eql(u8, @tagName(op), name);
        }

        // ---- the world ----

        pub fn candidates(c: *Self, _: Allocator, name: []const u8, _: *const Rt.Shown) !?sim.Candidates {
            if (!std.mem.eql(u8, name, "path")) return null;
            return .{ .bytes = if (c.has_files) &.{ "a.txt", "b.txt" } else &.{} };
        }

        pub fn disturb(c: *Self, _: Allocator, random: std.Random) !?M.Notification {
            c.has_files = random.boolean();
            return .{ .watcher = .{} };
        }

        pub fn check(c: *Self, _: *const S.Simulator, shown: *const Rt.Shown, problems: *sim.Problems) !void {
            if (c.never_in_dialog and shown.view == .Dlg) try problems.add("a dialog is open", .{});
            if (c.always_ok and !c.ok) try problems.add("ok is off", .{});
        }
    };
}

fn Maker(comptime M: type) type {
    return struct {
        const Self = @This();
        const S = sim.Simulation(M);

        bug: Bug = .none,
        never_in_dialog: bool = false,
        always_ok: bool = false,

        pub fn make(mk: *const Self) !*Core(M) {
            const c = try gpa.create(Core(M));
            errdefer gpa.destroy(c);
            c.* = .{
                .runtime = undefined,
                .world = .of(c),
                .bug = mk.bug,
                .never_in_dialog = mk.never_in_dialog,
                .always_ok = mk.always_ok,
            };
            c.runtime = S.Rt.create(gpa, .of(c));
            return c;
        }

        /// The first violation among `seeds` seeds.
        fn find(mk: *const Self, seeds: u64, steps: usize) !S.Violation {
            for (0..seeds) |seed| if (try S.simulate(gpa, mk, seed, steps)) |v| return v;
            return error.TestExpectedViolation;
        }

        fn expectFine(mk: *const Self, seeds: u64, steps: usize) !void {
            for (0..seeds) |seed| if (try S.simulate(gpa, mk, seed, steps)) |v| {
                defer v.deinit();
                std.debug.print("{f}\n", .{v});
                return error.TestUnexpectedViolation;
            };
        }
    };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

fn last(v: anytype) []const u8 {
    return v.log[v.log.len - 1];
}

const Plain = sim.Simulation(plain);
const Busy = sim.Simulation(busy);

test "the planted machine is fine without a bug" {
    const mk: Maker(plain) = .{};
    try mk.expectFine(30, 60);
}

test "invariants hold on a machine that uses every kind of message" {
    const mk: Maker(busy) = .{};
    try mk.expectFine(40, 150);
}

test "every kind of message is sent" {
    const mk: Maker(busy) = .{};
    const core = try mk.make();
    defer core.destroy();
    var s: Busy.Simulator = .init(gpa, core.runtime, core.world, 1, .{});
    defer s.deinit();
    try expect(try s.run(600) == null);
    var seen: std.EnumSet(std.meta.Tag(Busy.Step)) = .empty;
    for (s.steps.items) |recorded| seen.insert(recorded.step);
    try expectEqual(@typeInfo(Busy.Step).@"union".field_names.len, seen.count());
    try expect(core.picked != 0);
    try expect(core.progress != 0);
}

test "an operation that crashes in the app core" {
    const mk: Maker(plain) = .{ .bug = .crashes };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectContains(v.problem, "ended in Internal");
    try expectContains(last(v), "send run");
}

test "a project invariant about the live state" {
    const mk: Maker(plain) = .{ .bug = .flips, .always_ok = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectEqualStrings("ok is off", v.problem);
}

test "a dialog that cannot be left" {
    const mk: Maker(no_way_out) = .{};
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectContains(v.problem, "Dlg cannot be left");
}

test "a core that is not deterministic" {
    const mk: Maker(plain) = .{ .bug = .dice };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectContains(v.problem, "two runs of the same seed differ");
}

test "a project invariant about the view" {
    const mk: Maker(plain) = .{ .never_in_dialog = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectEqualStrings("a dialog is open", v.problem);
    try expectEqualStrings("send open {}", last(v));
}

test "a violation shrinks to the messages that matter" {
    const S = sim.Simulation(plain);
    const mk: Maker(plain) = .{ .bug = .flips, .always_ok = true };
    const short = try S.shrink(gpa, &mk, try mk.find(30, 200), 400);
    defer short.deinit();
    try expectEqualStrings("ok is off", short.problem);
    try expectEqual(2, short.log.len);
    try expectEqualStrings("start", short.log[0]);
    try expectEqualStrings("send flip {}", short.log[1]);

    // The shrunk steps reproduce it.
    const again = (try S.replay(gpa, &mk, short.steps, 0)).?;
    defer again.deinit();
    try expectEqual(short.log.len, again.log.len);
    for (short.log, again.log) |a, b| try expectEqualStrings(a, b);
}

test "a violation is printed with its seed and its last messages" {
    const mk: Maker(plain) = .{ .never_in_dialog = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    const text = try gpa.print("{f}", .{v});
    defer gpa.free(text);
    try expectContains(text, "a dialog is open\n  last messages:\n  ");
    try expect(std.mem.endsWith(u8, text, "\n  send open {}"));
}

test "steps replay the course of a run" {
    const mk: Maker(busy) = .{};
    const first_core = try mk.make();
    defer first_core.destroy();
    var first: Busy.Simulator = .init(gpa, first_core.runtime, first_core.world, 3, .{});
    defer first.deinit();
    try expect(try first.run(80) == null);

    const second_core = try mk.make();
    defer second_core.destroy();
    var second: Busy.Simulator = .init(gpa, second_core.runtime, second_core.world, 0, .{});
    defer second.deinit();
    try expect(try second.replay(first.steps.items) == null);
    try expectEqual(first.log.items.len, second.log.items.len);
    for (first.log.items, second.log.items) |a, b| try expectEqualStrings(a, b);
}

test "a world without hooks" {
    const mk: Maker(busy) = .{};
    const core = try mk.make();
    defer core.destroy();
    var nothing: struct {} = .{};
    var s: Busy.Simulator = .init(gpa, core.runtime, .of(&nothing), 5, .{});
    defer s.deinit();
    try expect(try s.run(200) == null);
}

/// The app core of `machines.unlaid`: it adds up the counts its results bring.
const Tallies = struct {
    const U = machines.unlaid;
    const Rt = uim.Runtime(U.M);

    count: i128 = 0,

    pub fn state(_: *Tallies, _: Allocator, _: []const Rt.Running) U.M.State {
        return .{ .ok = true };
    }

    pub fn viewModel(t: *Tallies, _: Allocator, comptime _: U.M.View, _: void, _: []const Rt.Running) U.Tally {
        return .{ .count = t.count };
    }

    pub fn apply(t: *Tallies, comptime _: U.M.Operation, _: Rt.Call(.@"Op.Bump"), result: ?U.Tally) void {
        if (result) |r| t.count += r.count;
    }
};

test "a type without a C layout runs on the runtime and in the simulator" {
    // An `i128` has no C layout, so `uim.abi.Abi` and `uim.header.write` refuse the machine with
    // a compile error, which a test can't catch. The runtime and the simulator take it.
    const U = machines.unlaid;
    var tallies: Tallies = .{};
    const rt = Tallies.Rt.create(gpa, .of(&tallies));
    defer rt.destroy();
    try expectEqual(0, rt.start().shown.view_model.Home.count);
    try expect(rt.send(.bump, {}, null) == .shown);
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    const big: i128 = 1 << 100;
    const shown = rt.resolve(started[0].call.id, .{ .result = .{ .@"Op.Bump" = .{ .count = big } } });
    try expectEqual(big, shown.shown.view_model.Home.count);

    var again: Tallies = .{};
    const core = Tallies.Rt.create(gpa, .of(&again));
    defer core.destroy();
    var nothing: struct {} = .{};
    var s: sim.Simulation(U.M).Simulator = .init(gpa, core, .of(&nothing), 3, .{});
    defer s.deinit();
    try expect(try s.run(100) == null);
}
