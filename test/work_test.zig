//! The work of an event (`uim.sim.Work`), held to what it changed by a measure with a bound
//! (`uim.sim.Bound`): an app core whose view model holds every row of a long list builds them
//! all again for each event, though one row changed or none, and fails a session as a violation
//! that names the measure, the check and both numbers; the same app core whose view model holds
//! the ten rows that came last, and leaves the list to `slice`, builds as many rows as came, and
//! passes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const gpa = std.testing.allocator;

pub const Row = struct { n: u64 };

/// The view model of the list: every row, or the count and the ten that came last.
pub const Model = struct {
    count: u64 = 0,
    rows: []const Row = &.{},
};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .view_model = Model,
            .lists = &.{.{ .name = .rows, .type = Row }},
            .actions = &.{
                .{ .name = .touch, .do = .to(.Touched) },
                .{ .name = .add, .do = .to(.Added) },
            },
        },
        .{ .name = .Touched, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Added, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// What the view model of the list holds.
const Holds = enum {
    /// Every row: each event builds them all.
    every,
    /// The count and the ten rows that came last: the rest is the shell's to `slice`.
    latest,
};

/// The app core and its world. A touch changes the first row, an add adds ten.
const Core = struct {
    gpa: Allocator,
    holds: Holds,
    rows: std.ArrayList(Row) = .empty,

    const Make = struct {
        holds: Holds,

        pub fn make(mk: *const Make, a: Allocator) !*Made(M, Core) {
            var c: Core = .{ .gpa = a, .holds = mk.holds };
            for (0..50) |n| try c.rows.append(a, .{ .n = n });
            return .create(a, c);
        }
    };

    pub fn deinit(c: *Core) void {
        c.rows.deinit(c.gpa);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        switch (view) {
            .Touched => c.rows.items[0].n += 1000,
            .Added => for (0..10) |_| c.rows.append(c.gpa, .{ .n = c.rows.items.len }) catch @panic("out of memory"),
            .Home => {},
        }
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        if (comptime M.ViewModelOf(view) == void) return {};
        const rows = c.rows.items;
        return switch (c.holds) {
            .every => .{ .count = rows.len, .rows = rows },
            .latest => .{ .count = rows.len, .rows = rows[rows.len - 10 ..] },
        };
    }

    pub fn slice(
        c: *const Core,
        _: Allocator,
        comptime view: M.View,
        comptime _: M.List,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
        offset: usize,
        limit: usize,
    ) ?[]const Row {
        const rows = c.rows.items;
        const from = @min(offset, rows.len);
        return rows[from..@min(rows.len, from + limit)];
    }

    fn rowsBuilt(_: *Core, work: *const uim.sim.Work) u64 {
        return work.all().rows;
    }

    fn rowsChanged(_: *Core, work: *const uim.sim.Work) u64 {
        return work.all().changed_rows;
    }

    /// The rows an event builds may be those that changed and ten more: a page the view model
    /// holds of its own.
    pub const measures = [_]uim.sim.Measure(Core){.{
        .name = "the rows the views built",
        .read = rowsBuilt,
        .against = "the rows that changed",
        .shown = rowsChanged,
        .bound = .{ .by = 10 },
    }};
};

test "an event that builds every row again, beside those that changed, is a violation" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .holds = .every };
    const v = (try S.simulateScheduled(gpa, &mk, 1, 100)) orelse return error.TestExpectedViolation;
    defer v.deinit();
    try std.testing.expectStringStartsWith(v.problem, "the rows the views built was ");
    const held = ", more than 100 percent of the rows that changed, ";
    try std.testing.expect(std.mem.indexOf(u8, v.problem, held) != null);
    try std.testing.expectStringEndsWith(v.problem, ", and 10");
    // The history replays to the same violation.
    const again = (try S.replayHosted(gpa, &mk, v.history)) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try std.testing.expectEqualStrings(v.problem, again.problem);
    // Its first add builds the fifty rows again beside the ten that came: the start and the add.
    try std.testing.expectEqualStrings("the rows the views built was 60 at the check 2, more than 100 percent of " ++
        "the rows that changed, 10, and 10", v.problem);
    const shrunk = (try S.shrinkHosted(gpa, &mk, &v, .{})) orelse return error.TestExpectedShorter;
    defer shrunk.deinit();
    try std.testing.expectEqualStrings(v.problem, shrunk.violation.problem);
}

test "an event that builds the rows that came, and a page besides, is none" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{ .holds = .latest };
    for (0..4) |seed| {
        if (try S.simulateScheduled(gpa, &mk, seed, 100)) |v| {
            defer v.deinit();
            std.debug.print("{s}\n", .{v.problem});
            return error.TestUnexpectedViolation;
        }
    }
}
