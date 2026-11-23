//! An effect that ends its call (`ends_call`) and a source of one run (`runs = .one`): after
//! such an effect `step` answers `done` or an error, and the runtime fails a call that asks for
//! another with `Internal`, which a simulation reports; an exploration of the machine has no
//! point of a report late for that effect, nor of the source on twice
//! (ui-machine-format.md, sections 5 and 7.3).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .views = &.{.{ .name = .Home, .kind = .main, .actions = &.{
        .{ .name = .save, .do = .to(.@"Op.Save") },
        .{ .name = .quit, .do = .quit },
    } }},
    .operations = &.{
        // Reads, then saves what it read: the save is its last step.
        .{ .name = .@"Op.Save", .then = .stay, .effects = &.{ .Read, .Save } },
        .{ .name = .@"Op.Read", .then = .stay, .mode = .concurrent, .effects = &.{.Read} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Save, .ends_call = true } },
    .errors = &.{.{ .name = .any, .do = .stay }},
    .tasks = &.{.{ .name = .Refresh, .op = .@"Op.Read" }},
    // An interval, of one run.
    .sources = &.{.{ .name = .Tick, .starts = &.{.Refresh}, .request = uim.Every }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);

/// The app core, and the world of the simulator. With `asks_after`, a save asks for a read after
/// its save, which it may not.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    asks_after: bool = false,

    fn create(a: Allocator, asks_after: bool) *Core {
        const c = must(a.create(Core));
        c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c), .asks_after = asks_after };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

    /// The runtime, driven as the host drives its one window.
    fn one(c: *Core) One {
        return .of(c.runtime);
    }

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn sources(
        _: *const Core,
        _: Allocator,
        comptime source: M.Source,
        _: ?M.WindowRef,
    ) M.SourceRequestsOf(source) {
        return .{ .milliseconds = 1000 };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Read = {} };
        return switch (op) {
            .@"Op.Read" => .done,
            .@"Op.Save" => switch (l) {
                .Read => .{ .Save = {} },
                .Save => if (c.asks_after) .{ .Read = {} } else .done,
            },
        };
    }

    const Make = struct {
        asks_after: bool = false,

        pub fn make(m: *const Make, a: Allocator) !*Core {
            return create(a, m.asks_after);
        }
    };

    /// The call of the one effect the last message asked for.
    fn started(c: *Core) !*const Rt.Request {
        const list = c.runtime.takeStarted();
        if (list.len != 1) return error.TestExpectedOneEffect;
        return list[0];
    }

    fn done(c: *Core, r: *const Rt.Request, effect: M.Effect) One.Event {
        const result: M.Result = switch (effect) {
            .Read => .Read,
            .Save => .Save,
        };
        return c.one().resolve(r.call.id, r.step, .{ .result = result });
    }
};

test "an effect and a source say whether it ends its call and how many runs it has" {
    try expect(M.machine.effects[@backingInt(M.Effect.Save)].ends_call);
    try expect(!M.machine.effects[@backingInt(M.Effect.Read)].ends_call);
    try expectEqual(.one, M.machine.sources[@backingInt(M.Source.Tick)].runs);
    try expectEqual(?uim.Every, M.SourceRequestsOf(.Tick));
    // The tables hold both, and so the digest does.
    comptime var plain = machine;
    plain.effects = comptime &.{ .{ .name = .Read }, .{ .name = .Save } };
    try expect(uim.Compiled(plain).digest != M.digest);
    comptime var many = machine;
    many.sources = comptime &.{.{ .name = .Tick, .starts = &.{.Refresh}, .request = uim.Every, .runs = .many }};
    try expect(uim.Compiled(many).digest != M.digest);
}

test "a call that ends after its last effect ends as `step` says" {
    const c = Core.create(gpa, false);
    defer c.destroy();
    _ = c.one().start();
    _ = c.one().send(.save, {}, null);
    _ = c.done(try c.started(), .Read);
    const ev = c.done(try c.started(), .Save);
    try expect(ev == .shown);
    try expectEqual(null, ev.shown.@"error");
    try expectEqual(0, c.runtime.takeStarted().len);
}

test "an effect asked for after one that ends its call is not: the call fails with Internal" {
    const c = Core.create(gpa, true);
    defer c.destroy();
    _ = c.one().start();
    _ = c.one().send(.save, {}, null);
    _ = c.done(try c.started(), .Read);
    const ev = c.done(try c.started(), .Save);
    try expect(ev == .shown);
    try expectEqual(.Internal, ev.shown.@"error".?.name);
    try expectEqual(0, c.runtime.takeStarted().len);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try expectEqual(0, c.runtime.calls(arena.allocator()).len);
}

test "a simulation reports a call that asks for an effect after one that ends it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .asks_after = true };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 20, .messages = 20 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, v.problem, "Internal") != null);
}

test "an exploration has no point of a late report for an effect that ends its call, nor of one run on twice" {
    for (S.points) |p| switch (p) {
        .stale => |e| try expectEqual(.Read, e),
        .source_twice => return error.TestUnexpectedPoint,
        else => {},
    };
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    try expect(!found.coverage.has(.{ .stale = .Save }));
    try expect(!found.coverage.has(.{ .source_twice = .Tick }));
    // A report late for a read of a save, which the save follows, is a point a round reaches.
    try expect(found.coverage.has(.{ .stale = .Read }));
}
