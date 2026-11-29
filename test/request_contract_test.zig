//! What a call reads of the model it was made from (ui-machine-format.md, section 5): the runtime
//! copies a call's subject into the call's arena, so two calls compare as the subjects were when
//! each was made, whatever the model the `subject` hook read them from does after.
//!
//! The machine is a title in a form, and saves of it. The app core holds the form's title in a
//! buffer of its own, which an edit writes over, and names the subject of a save by a slice of
//! that buffer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const Title = struct { title: ?[]const u8 = null };
/// What a save writes: a title.
pub const Folder = struct { name: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .subject = Folder,
    .forms = &.{.{ .name = .Title, .type = Title }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{ .name = .Home, .kind = .main, .global = true, .form = .Title, .actions = &.{
        .{ .name = .save, .do = .to(.@"Op.Save") },
    } }},
    .operations = &.{
        .{ .name = .@"Op.Save", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.Write} },
    },
    .effects = &.{.{ .name = .Write }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator, which runs every effect as done.
const Core = struct {
    /// The title the form holds, written over in place by each edit.
    title: [16]u8 = undefined,
    len: usize = 0,

    fn titled(c: *const Core) []const u8 {
        return c.title[0..c.len];
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    /// A slice of the form's title, which the next edit writes over.
    pub fn subject(c: *const Core, _: Allocator, comptime _: M.Operation, _: anytype) M.Subject {
        return .{ .name = c.titled() };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        return if (last == null) .Write else .done;
    }

    pub fn edit(c: *Core, comptime _: M.Form, _: M.WindowRef, fields: Title) void {
        const title = fields.title orelse "";
        c.len = @min(title.len, c.title.len);
        @memcpy(c.title[0..c.len], title[0..c.len]);
    }

    pub fn validate(c: *const Core, _: Allocator, comptime _: M.Form, _: M.WindowRef) Rt.Checked(.Title) {
        return .{ .fields = .{ .title = c.titled() } };
    }
};

test "a call's subject is the runtime's copy, which an edit of what the hook read it from leaves as it was" {
    const made = try Made(M, Core).create(gpa, .{});
    defer made.destroy();
    const rt = made.runtime;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    _ = made.one().start();
    _ = made.one().edit(.{ .Title = .{ .title = "a" } }, null);
    _ = made.one().send(.save, {}, null);
    const first = rt.takeStarted();
    try expectEqual(1, first.len);
    const saving = first[0].call.id;

    // The form now holds "b", in the memory the first save's subject was read from.
    _ = made.one().edit(.{ .Title = .{ .title = "b" } }, null);
    try expectEqualStrings("b", made.core.titled());
    const calls = rt.calls(arena.allocator());
    try expectEqual(1, calls.len);
    try expectEqualStrings("a", calls[0].request.subject.?.name);

    // A save of "b" is of another subject than the first, and begins beside it.
    _ = made.one().send(.save, {}, null);
    const second = rt.takeStarted();
    try expectEqual(1, second.len);
    try expectEqual(saving + 1, second[0].call.id);
    try expectEqual(Rt.Turn.begun, rt.calls(arena.allocator())[1].turn);
}
