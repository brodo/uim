//! The calls that wait for their subject, once the session has failed (ui-machine-format.md,
//! section 5): a call that begins as another ends, and fails at its first step with an error
//! that has no route, fails the machine, and the calls that waited behind it stay as they are:
//! none is handed a step, and none asks for an effect.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expectEqual = std.testing.expectEqual;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const Doc = enum { a };
/// What a call writes: one document.
pub const Folder = struct { doc: Doc };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .subject = Folder,
    .views = &.{.{
        .name = .Home,
        .kind = .main,
        .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .note, .do = .to(.@"Op.Note") },
        },
    }},
    .operations = &.{
        .{ .name = .@"Op.Save", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.Write} },
        // It fails at its first step, with an error no route takes.
        .{ .name = .@"Op.Sync", .then = .stay, .mode = .detached, .subject = true, .effects = &.{.Write} },
        .{ .name = .@"Op.Note", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.Write} },
    },
    .effects = &.{.{ .name = .Write }},
    .other_errors = &.{.@"Disk.Full"},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    /// The steps handed to a note.
    note_steps: u32 = 0,

    fn create(a: Allocator) *Core {
        const c = must(a.create(Core));
        c.* = .{ .gpa = a, .runtime = undefined };
        c.runtime = Rt.create(a, .of(c));
        return c;
    }

    fn one(c: *Core) One {
        return .of(c.runtime);
    }

    fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn subject(_: *const Core, _: Allocator, comptime _: M.Operation, _: anytype) M.Subject {
        return .{ .doc = .a };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (op == .@"Op.Note") c.note_steps += 1;
        if (op == .@"Op.Sync") return .{ .fail = .{ .name = .@"Disk.Full", .cause = "the disk is full" } };
        return if (last == null) .Write else .done;
    }
};

test "a call that waited is handed no step once another has failed the machine" {
    const c = Core.create(gpa);
    defer c.destroy();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = c.one().start();

    // A save writes the document; a sync and then a note of it wait for the save.
    try expectEqual(.shown, std.meta.activeTag(c.one().send(.save, {}, null)));
    const started = c.runtime.takeStarted();
    try expectEqual(1, started.len);
    const save = started[0].call.id;
    const write = started[0].step;
    try expectEqual(.shown, std.meta.activeTag(c.one().send(.sync, {}, null)));
    try expectEqual(.shown, std.meta.activeTag(c.one().send(.note, {}, null)));
    try expectEqual(0, c.runtime.takeStarted().len);

    // The save ends: the sync begins, and fails the machine at its first step.
    const ended = c.one().resolve(save, write, .{ .result = .{ .Write = {} } });
    try expectEqual(.failed, std.meta.activeTag(ended));
    try expectEqual(.no_error_route, ended.failed.reason);

    // The note waits as it did.
    try expectEqual(0, c.note_steps);
    try expectEqual(0, c.runtime.takeStarted().len);
    const calls = c.runtime.calls(arena.allocator());
    try expectEqual(1, calls.len);
    try expectEqual(Rt.Turn.waiting, calls[0].turn);
}
