//! What a call reads of the model it was made from (ui-machine-format.md, section 5). What a
//! call's request points at lives, unchanged, until the call ends; the simulator holds the
//! request to a copy it took as the call was made, before each step and as the call ends, where
//! the library can copy and compare its type, and reports a request that changed. The runtime
//! copies a call's subject into the call's arena, so two calls compare as the subjects were when
//! each was made, whatever the model the `subject` hook read them from does after.
//!
//! The machine is a title in a form, and three operations on it. The app core holds the form's
//! title in a buffer of its own, which an edit writes over: an add's request is the title, which
//! `prepare` copies into the call's arena or points at in the buffer; a save names its subject by
//! a slice of the buffer; and a tally's request is a list over the count of edits, a
//! `std.ArrayList`, which `typed.clone` copies wrongly, so it is not held to a copy.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;

pub const Title = struct { title: ?[]const u8 = null };
/// What a save writes: a title.
pub const Folder = struct { name: []const u8 };
/// What an add writes.
pub const Adding = struct { title: []const u8 };
/// What a tally counts: a list, which the library can't copy rightly.
pub const Tally = struct { edits: std.ArrayList(u32) };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .subject = Folder,
    .forms = &.{.{ .name = .Title, .type = Title }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{.{ .name = .Home, .kind = .main, .global = true, .form = .Title, .actions = &.{
        .{ .name = .add, .do = .to(.@"Op.Add") },
        .{ .name = .save, .do = .to(.@"Op.Save") },
        .{ .name = .tally, .do = .to(.@"Op.Tally") },
    } }},
    .operations = &.{
        .{ .name = .@"Op.Add", .then = .stay, .mode = .concurrent, .request = Adding, .effects = &.{.Write} },
        .{ .name = .@"Op.Save", .then = .stay, .mode = .concurrent, .subject = true, .effects = &.{.Write} },
        .{ .name = .@"Op.Tally", .then = .stay, .mode = .concurrent, .request = Tally, .effects = &.{.Write} },
    },
    .effects = &.{.{ .name = .Write }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// The app core, and the world of the simulator, which runs every effect as done.
const Core = struct {
    /// Does `prepare` copy the title into the call's arena, or point at it in `title`?
    copies: bool = true,
    /// The title the form holds, written over in place by each edit.
    title: [16]u8 = undefined,
    len: usize = 0,
    /// How many edits the form took.
    edits: [1]u32 = .{0},

    fn titled(c: *const Core) []const u8 {
        return c.title[0..c.len];
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn prepare(c: *const Core, a: Allocator, comptime op: M.Operation, _: Rt.Call(op)) Rt.Prepared(op) {
        return .{
            .request = switch (op) {
                .@"Op.Add" => .{ .title = if (c.copies) must(a.dupe(u8, c.titled())) else c.titled() },
                .@"Op.Save" => {},
                // A list over the count, which the next edit changes.
                .@"Op.Tally" => blk: {
                    var edits: std.ArrayList(u32) = .initBuffer(@constCast(&c.edits));
                    edits.items.len = 1;
                    break :blk .{ .edits = edits };
                },
            },
        };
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
        c.edits[0] += 1;
    }

    pub fn validate(c: *const Core, _: Allocator, comptime _: M.Form, _: M.WindowRef) Rt.Checked(.Title) {
        return .{ .fields = .{ .title = c.titled() } };
    }

    const Make = struct {
        copies: bool,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            return .create(a, .{ .copies = mk.copies });
        }
    };
};

const copying: Core.Make = .{ .copies = true };
const pointing: Core.Make = .{ .copies = false };

/// A title written, the call of `action` made, and the title written over while its write runs.
fn editedWhile(comptime action: M.Action) S.Script {
    return .{ .name = "the title written over while " ++ @tagName(action) ++ " runs", .steps = &.{
        .{ .edit = .{ .fields = .{ .Title = .{ .title = "one" } } } },
        .{ .send = .{ .action = action } },
        .{ .hold = .Write },
        .{ .edit = .{ .fields = .{ .Title = .{ .title = "two" } } } },
        .{ .effect = .{ .effect = .Write } },
    } };
}

const changed = "the request of Op.Add #1 changed while its call ran: what a request points at lives, " ++
    "unchanged, until its call ends";

fn unexpected(problem: []const u8) error{TestUnexpectedViolation} {
    std.debug.print("{s}\n", .{problem});
    return error.TestUnexpectedViolation;
}

test "a request that points at what changes while its call runs is a violation, one in the call's arena none" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const script = comptime editedWhile(.add);
    const found = try S.courseScript(gpa, &pointing, &script, 0, .{});
    defer found.deinit();
    try expectEqualStrings(changed, found.problem orelse return error.TestExpectedViolation);
    // Its history replays to it.
    const replayed = (try S.replayHosted(gpa, &pointing, found.history)) orelse return error.TestExpectedViolation;
    defer replayed.deinit();
    try expectEqualStrings(changed, replayed.problem);

    const kept = try S.courseScript(gpa, &copying, &script, 0, .{});
    defer kept.deinit();
    if (kept.problem) |p| return unexpected(p);
    try expect(kept.reached.has(.{ .ended = .@"Op.Add" }));
}

test "random sessions and an exploration find a request that points at what changes" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const budget: S.Budget = .{ .rounds = 40, .messages = 12 };
    const found = try S.exploreScheduled(gpa, io, &pointing, &.{1}, budget);
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, v.problem, "changed while its call ran") != null);
    const clean = try S.exploreScheduled(gpa, io, &copying, &.{1}, budget);
    defer clean.deinit();
    if (clean.violation) |c| return unexpected(c.problem);

    var any = false;
    for (0..16) |seed| if (try S.simulateScheduled(gpa, &pointing, seed, 40)) |random| {
        defer random.deinit();
        try expect(std.mem.indexOf(u8, random.problem, "changed while its call ran") != null);
        any = true;
    };
    try expect(any);
}

test "a request of a type the library can't copy runs, and is not held to a copy" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    comptime std.debug.assert(!uim.typed.copyable(M.OpRequestOf(.@"Op.Tally")));
    const script = comptime editedWhile(.tally);
    const course = try S.courseScript(gpa, &pointing, &script, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    try expect(course.reached.has(.{ .ended = .@"Op.Tally" }));
}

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
