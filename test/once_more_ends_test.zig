//! A call of a task that runs once more ends without a report of its effect: it waited for its
//! subject and ended at its first step in the message of a newer call, its step waited for the
//! turn of its effect and a cancel ended it, or a quit stopped it. A start of the task while it
//! waits is taken and marks it; the task runs once more where the call ended so, but cancelled or
//! stopped. The simulator holds the marks against the runtime after every message, not only
//! after a report of an effect (ui-machine-format.md, section 5.1).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const Doc = enum { a, b };
/// What a call writes: one document.
pub const Folder = struct { doc: Doc };
/// The document an action is about.
pub const Pick = struct { doc: Doc };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .turns = &.{.Library},
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save"), .payload = Pick },
            .{ .name = .note, .do = .to(.@"Op.Note"), .payload = Pick },
            .{ .name = .quit, .do = .quit },
        },
    }},
    .operations = &.{
        // A store of its document into the library.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .effects = &.{.Store},
        },
        // The same, of another operation, so that a newer save replaces no note.
        .{
            .name = .@"Op.Note",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .params = Pick,
            .effects = &.{.Store},
        },
        // A scan of the document `a`: it stores, or it ends at its first step.
        .{
            .name = .@"Op.Scan",
            .then = .stay,
            .mode = .concurrent,
            .cancellable = true,
            .subject = true,
            .effects = &.{.Store},
        },
    },
    .effects = &.{.{ .name = .Store, .turn = .Library }},
    .tasks = &.{.{ .name = .Scan, .op = .@"Op.Scan", .while_running = .once_more }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);

/// The app core, and the world of the simulator. A scan stores where `scans_store` says so, and
/// ends at its first step where it doesn't. `scans` counts the scans that ended.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    scans_store: bool = false,
    scans: usize = 0,

    fn create(a: Allocator) *Core {
        const c = must(a.create(Core));
        c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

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

    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.Subject {
        if (comptime op == .@"Op.Scan") return .{ .doc = .a };
        return .{ .doc = call.params.doc };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse {
            if (op != .@"Op.Scan" or c.scans_store) return .{ .Store = {} };
            c.scans += 1;
            return .done;
        };
        if (op == .@"Op.Scan") c.scans += 1;
        return switch (l) {
            .Store => |ended| switch (ended) {
                .result => .done,
                .failure => |err| .{ .fail = err },
            },
        };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            return create(a);
        }
    };

    /// The call of the one effect the last message handed out.
    fn started(c: *Core) !*const Rt.Request {
        const list = c.runtime.takeStarted();
        if (list.len != 1) return error.TestExpectedOneEffect;
        return list[0];
    }

    fn store(c: *Core, r: *const Rt.Request) One.Event {
        return c.one().resolve(r.call.id, r.step, .{ .result = .{ .Store = {} } });
    }
};

/// A note of `b` stores, holding the library, and a save of `a` waits for the library, holding `a`:
/// the note's store.
fn saveWaits(c: *Core) !*const Rt.Request {
    try expect(c.one().send(.note, .{ .doc = .b }, null) == .shown);
    const note = try c.started();
    try expect(c.one().send(.save, .{ .doc = .a }, null) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    return note;
}

/// The id of the call of `Scan` that runs, if one does.
fn scanCall(c: *Core) ?u64 {
    for (c.runtime.background.values()) |b| if (b.request.call.task == .Scan) return b.request.call.id;
    return null;
}

test "a start while the call waits for its subject is taken, and the task runs once more where a newer call ends it" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    const note = try saveWaits(c);
    // The scan waits for `a`, which the save holds; a start while it waits marks it.
    try expect(c.one().startTask(.Scan) == .shown);
    const waiting = scanCall(c).?;
    try expect(c.one().startTask(.Scan) == .shown);
    try expectEqual(waiting, scanCall(c).?);
    // A newer save ends the one that waits for the library, and with it its hold on `a`: the scan
    // begins and ends at its first step, and the scan run once more does too.
    try expect(c.one().send(.save, .{ .doc = .a }, null) == .shown);
    try expectEqual(2, c.scans);
    try expectEqual(null, scanCall(c));
    try expect(c.store(note) == .shown);
}

test "a start while the call's step waits for its turn is taken, and a cancel there ends the mark" {
    const c = Core.create(gpa);
    defer c.destroy();
    c.scans_store = true;
    _ = c.one().start();
    try expect(c.one().send(.note, .{ .doc = .b }, null) == .shown);
    const note = try c.started();
    // The scan's store waits for the library, which the note's store holds.
    try expect(c.one().startTask(.Scan) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    const waiting = scanCall(c).?;
    try expect(c.one().startTask(.Scan) == .shown);
    // The cancel ends its step with `Cancelled`: no scan begins in its place.
    try expect(c.one().cancel(waiting) == .shown);
    try expectEqual(null, scanCall(c));
    try expect(c.store(note) == .shown);
    try expectEqual(0, c.runtime.takeStarted().len);
    try expectEqual(null, scanCall(c));
}

test "a quit ends a marked call that waits for its subject, and the task runs no more" {
    const c = Core.create(gpa);
    defer c.destroy();
    _ = c.one().start();
    const note = try saveWaits(c);
    _ = c.one().startTask(.Scan);
    _ = c.one().startTask(.Scan);
    try expect(c.one().send(.quit, {}, null) == .shown);
    try expectEqual(null, scanCall(c));
    try expectEqual(0, c.scans);
    // The save's step that waited for its turn ended at the quit; the note ends the session.
    try expect(c.store(note) == .finished);
}

test "a simulation holds a mark against the runtime where a newer call ended the marked call" {
    const mk: Core.Make = .{};
    const main: S.WindowAt = .{ .kind = .main, .k = 0 };
    const steps = [_]S.Recorded{
        .{ .step = .{ .start = 0 } },
        // The note's store stays in flight, holding the library.
        .{
            .step = .{ .send = .{ .window = main, .action = .note, .payload = M.payloadOf(.note, .{ .doc = .b }) } },
            .defers = &.{true},
        },
        .{ .step = .{ .send = .{ .window = main, .action = .save, .payload = M.payloadOf(.save, .{ .doc = .a }) } } },
        .{ .step = .{ .task = .{ .window = main, .task = .Scan } } },
        .{ .step = .{ .task = .{ .window = main, .task = .Scan } } },
        // The scan ends in this message, and runs once more: the simulator sees it here, and keeps
        // no mark for the report of the note's store to find.
        .{ .step = .{ .send = .{ .window = main, .action = .save, .payload = M.payloadOf(.save, .{ .doc = .a }) } } },
        .{ .step = .{ .finish = .{ .op = .@"Op.Note", .k = 0 } } },
    };
    if (try S.replay(gpa, &mk, &steps, 0)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
}

test "an exploration of calls of a task that end without a report holds every check" {
    const mk: Core.Make = .{};
    const found = try S.explore(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| std.debug.print("{s}\n", .{v.problem});
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .while_running = .Scan }));
    try expect(found.coverage.has(.{ .once_more = .Scan }));
}
