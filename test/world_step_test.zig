//! A world's property of a step (`World.of`, `checkStep`): a reader whose page turned is the one
//! before, one more or one less. An app core that turns two pages at once fails a session as a
//! violation that names the property; its history replays to it, and so does the history made
//! shorter. The same app core passes with a world that declares no `checkStep`, and one that
//! turns a page at a time passes with one that does, in the course it takes without it; the hook
//! is not run at the first check.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const Page = struct { page: i64 = 0 };

pub const machine: uim.Machine = .{
    .start = .to(.Book),
    .state = struct {},
    .views = &.{
        .{
            .name = .Book,
            .kind = .main,
            .view_model = Page,
            .actions = &.{
                .{ .name = .forward, .do = .to(.Forward) },
                .{ .name = .backward, .do = .to(.Backward) },
            },
        },
        .{ .name = .Forward, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Backward, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
    },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const Made = @import("made.zig").Made;

/// How many pages the app core turns forward at once.
const Turns = enum { one, two };

/// The app core: a page turns as its dialog opens.
const Core = struct {
    turns: Turns,
    page: i64 = 0,

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn onOpen(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view), _: M.ErrorHeld(view)) void {
        switch (view) {
            .Forward => c.page += if (c.turns == .two) 2 else 1,
            .Backward => c.page -= 1,
            .Book => {},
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
        return .{ .page = c.page };
    }
};

/// The page the book shows in `shown`, under a dialog too.
fn pageOf(shown: *const Rt.Shown) ?i64 {
    if (shown.windows.len == 0) return null;
    const model = shown.windows[0].modelOf(.Book) orelse return null;
    return model.page;
}

/// The app core, and a world that holds the property of a step.
const Stepped = struct {
    core: Core,
    /// How often a check, and the step, ran.
    checks: u64 = 0,
    steps: u64 = 0,

    pub fn state(w: *const Stepped, a: Allocator, running: []const Rt.Running) M.State {
        return w.core.state(a, running);
    }

    pub fn onOpen(
        w: *Stepped,
        comptime view: M.View,
        at: M.WindowRef,
        p: M.ViewParamsOf(view),
        e: M.ErrorHeld(view),
    ) void {
        w.core.onOpen(view, at, p, e);
    }

    pub fn viewModel(
        w: *const Stepped,
        a: Allocator,
        comptime view: M.View,
        at: M.WindowRef,
        p: M.ViewParamsOf(view),
        e: M.ErrorHeld(view),
        running: []const Rt.Running,
    ) M.ViewModelOf(view) {
        return w.core.viewModel(a, view, at, p, e, running);
    }

    pub fn check(w: *Stepped, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {
        w.checks += 1;
    }

    /// The page shown is the one shown before, one more or one less.
    pub fn checkStep(
        w: *Stepped,
        _: *const S.Simulator,
        before: *const Rt.Shown,
        after: *const Rt.Shown,
        problems: *uim.sim.Problems,
    ) !void {
        w.steps += 1;
        if (w.steps >= w.checks) try problems.add("the step ran at the first check", .{});
        const was = pageOf(before) orelse return;
        const is = pageOf(after) orelse return;
        if (@abs(is - was) > 1) try problems.add("the book shows page {d}, and showed {d} before", .{ is, was });
    }
};

const Make = struct {
    turns: Turns,

    pub fn make(mk: *const Make, a: Allocator) !*Made(M, Stepped) {
        return .create(a, .{ .core = .{ .turns = mk.turns } });
    }
};

/// The same app core with a world that declares no `checkStep`.
const MakePlain = struct {
    turns: Turns,

    pub fn make(mk: *const MakePlain, a: Allocator) !*Made(M, Core) {
        return .create(a, .{ .turns = mk.turns });
    }
};

const named = "the book shows page ";

test "a page turned two at once breaks the property of a step, and the history replays to it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Make = .{ .turns = .two };
    // A session that leaves out the action forward (`Swarm`) turns no page forward.
    const v = for (0..8) |seed| {
        if (try S.simulateScheduled(gpa, &mk, seed, 60)) |found| break found;
    } else return error.TestExpectedViolation;
    defer v.deinit();
    try std.testing.expectStringStartsWith(v.problem, named);
    try expect(std.mem.endsWith(u8, v.problem, " before"));
    const again = (try S.replayHosted(gpa, &mk, v.history)) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(v.problem, again.problem);
    // The history made shorter fails the same way.
    const shrunk = try S.shrinkHosted(gpa, &mk, &v, .{}) orelse return error.TestExpectedShorter;
    defer shrunk.deinit();
    try std.testing.expectStringStartsWith(shrunk.violation.problem, named);
    const short = (try S.replayHosted(gpa, &mk, shrunk.violation.history)) orelse return error.TestExpectedViolation;
    defer short.deinit();
    try expectEqualStrings(shrunk.violation.problem, short.problem);
}

test "a page turned one at a time keeps the property, and a world without `checkStep` holds none" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    for (0..8) |seed| {
        const one: Make = .{ .turns = .one };
        if (try S.simulateScheduled(gpa, &one, seed, 60)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
        const plain: MakePlain = .{ .turns = .two };
        if (try S.simulateScheduled(gpa, &plain, seed, 60)) |v| {
            defer v.deinit();
            std.debug.print("{f}\n", .{v});
            return error.TestUnexpectedViolation;
        }
    }
}

test "a world's checkStep takes the course of one without it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    for (0..4) |seed| {
        const stepped: Make = .{ .turns = .one };
        const with = try S.courseScheduled(gpa, &stepped, seed, 60);
        defer with.deinit();
        const plain: MakePlain = .{ .turns = .one };
        const without = try S.courseScheduled(gpa, &plain, seed, 60);
        defer without.deinit();
        try expect(with.problem == null and without.problem == null);
        try std.testing.expectEqual(without.order, with.order);
        try std.testing.expectEqual(S.messagesOf(without.history), S.messagesOf(with.history));
    }
}
