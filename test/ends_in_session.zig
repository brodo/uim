//! A program that ends in a session of the simulator, for the build to run (build.zig): its app
//! core asserts what the third put breaks, so a session that puts three times ends the process
//! at the assertion, on the thread that handles the result. The build expects it to end by the
//! signal of an abort, with the panic line that names the assertion (`uim.Always`) and with the
//! session named on its standard error
//! (`uim.sim.sessions`,architecture.md section 5.1): its kind, its seed, the call that runs it
//! again and its messages or its history so far.
//!
//!     ends_in_session explored|scheduled|threads|replay <seed> <budget> [<dir>]
//!     ends_in_session kept|kept_turns <dir> <file>
//!
//! `explored` runs an exploration of sessions through a host on a scheduler (`exploreScheduled`).
//! `overflow` runs a session on a scheduler whose world's third put needs more than its task's
//! stack, in frames smaller than a page, with the assertion off: it faults at the page that
//! guards the stack's end, and the process ends by the abort that follows Zig's message of the
//! fault.
//! With `<dir>`, `explored` and `threads` keep the history of their session in a file there as
//! it goes (`Keep`), which the assertion leaves.
//!
//! `replay` runs the history of the seed's session on a scheduler with the assertion off,
//! turns it on, and replays the history. Run by hand with the arguments a session printed, it
//! is that session again. `kept` reads a history a session kept in `<file>` of `<dir>` and
//! replays it (`readKept`, `replayHosted`); `kept_turns` runs the session of its turns again, with
//! what each knew (`courseTurns`): each reaches the assertion the session that kept it reached.
//! `ends_in_session_panic.zig` is the same program with the simulator's panic handler in its root.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");

pub const State = struct {};

/// What a put made: how many puts the world made with it.
pub const N = struct { n: i64 };

/// How many puts the core has seen.
pub const Shows = struct { seen: i64 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .errors = &.{.{ .name = .any, .do = .to(.Err) }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .global = true,
            .view_model = Shows,
            .actions = &.{
                .{ .name = .put, .do = .to(.@"Op.Put") },
                .{ .name = .open, .do = .to(.Dialog) },
            },
        },
        .{
            .name = .Dialog,
            .kind = .dialog,
            .actions = &.{
                .{ .name = .close, .do = .back },
                .{ .name = .put, .do = .to(.@"Op.Put") },
            },
        },
        .{
            .name = .Err,
            .kind = .dialog,
            .actions = &.{.{ .name = .close, .do = .back }},
        },
    },
    .operations = &.{.{ .name = .@"Op.Put", .then = .stay, .effects = &.{.Put} }},
    .effects = &.{.{ .name = .Put, .result = N }},
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The most puts the app core takes for possible: the fault.
const most_puts = 2;

/// The app core, and the world.
const Core = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    /// Whether the app core asserts.
    asserts: *const bool,
    /// Whether the world's third put needs more stack than there is.
    overflows: bool,
    /// The app core: how many puts it has seen.
    seen: i64 = 0,
    /// The world: how many puts it made.
    made: i64 = 0,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse return .{ .Put = {} };
        switch (l.Put) {
            .failure => |err| return .{ .fail = err },
            .result => |result| {
                // What the third put breaks.
                if (c.asserts.*) uim.Always.at(.puts_within_most, result.n <= most_puts);
                c.seen = @max(c.seen, result.n);
                return .done;
            },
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
        return .{ .seen = c.seen };
    }

    pub fn execute(c: *Core, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        c.made += 1;
        if (c.overflows and c.made > most_puts) _ = deeper(0);
        return .{ .n = c.made };
    }

    /// Calls itself until the stack ends, in frames of half the smallest page: each frame begins
    /// within a page of the one before, so the first that passes the stack's end writes into the
    /// page that guards it, and nothing below it. A frame larger than the page begins below the
    /// page, and a safe build fills it from there up: it writes whatever lies below the stack
    /// before it faults, where the naming of the session may read.
    fn deeper(depth: usize) usize {
        var frame: [std.heap.page_size_min / 2]u8 = undefined;
        const lowest: *volatile u8 = &frame[0];
        lowest.* = @truncate(depth);
        return deeper(depth + 1) +% lowest.*;
    }

    pub fn check(_: *Core, _: *const S.Simulator, _: *const Rt.Shown, _: *uim.sim.Problems) !void {}

    const Make = struct {
        asserts: *const bool,
        overflows: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{
                .gpa = a,
                .runtime = undefined,
                .world = .of(c),
                .asserts = mk.asserts,
                .overflows = mk.overflows,
            };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

const Kind = enum { explored, scheduled, threads, replay, overflow, kept, kept_turns };

const usage = "usage: ends_in_session explored|scheduled|threads|replay|overflow <seed> <budget> [<dir>]\n" ++
    "       ends_in_session kept|kept_turns <dir> <file>\n";

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const kind = if (args.len >= 2) std.meta.stringToEnum(Kind, args[1]) else null;
    const reads = kind == .kept or kind == .kept_turns;
    if (kind == null or args.len < 4 or args.len > 5 or (reads and args.len != 4)) {
        std.debug.print(usage, .{});
        return 2;
    }
    if (!uim.sim.Scheduled.supported and kind != .threads and kind != .kept) {
        std.debug.print("this target has no scheduler\n", .{});
        return 3;
    }

    var asserts = kind != .overflow;
    const maker: Core.Make = .{ .asserts = &asserts, .overflows = kind == .overflow };
    if (reads) {
        var dir = try std.Io.Dir.cwd().openDir(io, args[2], .{});
        defer dir.close(io);
        const text = try dir.readFileAlloc(io, args[3], gpa, .unlimited);
        defer gpa.free(text);
        const kept = try S.readKept(gpa, text);
        defer kept.deinit();
        if (kind == .kept) {
            if (try S.replayHosted(gpa, &maker, kept.history)) |v| v.deinit();
        } else if (comptime uim.sim.Scheduled.supported) {
            const h = kept.head;
            const course = try S.courseTurns(gpa, &maker, h.turns, h.budget, h.options);
            course.deinit();
        }
        std.debug.print("the session ended, and no assertion failed\n", .{});
        return 0;
    }
    const seed = try std.fmt.parseInt(u64, args[2], 10);
    const budget = try std.fmt.parseInt(usize, args[3], 10);
    var dir: ?std.Io.Dir = if (args.len == 5) try std.Io.Dir.cwd().openDir(io, args[4], .{}) else null;
    defer if (dir) |*d| d.close(io);
    const keep: ?S.Keep = if (dir) |d| .{ .io = io, .dir = d } else null;
    switch (kind.?) {
        .explored => if (comptime uim.sim.Scheduled.supported) {
            const found = try S.exploreScheduled(gpa, io, &maker, &.{seed}, .{
                .rounds = 50,
                .messages = budget,
                .keep = keep,
            });
            found.deinit();
        },
        .scheduled, .overflow => if (comptime uim.sim.Scheduled.supported) {
            if (try S.simulateScheduled(gpa, &maker, seed, budget)) |v| v.deinit();
        },
        .threads => if (keep) |k| {
            var reached: S.PointSet = .{};
            if (try S.simulateHostedKeeping(gpa, io, &maker, seed, budget, .{}, k, &reached)) |v| v.deinit();
        } else if (try S.simulateHosted(gpa, io, &maker, seed, budget)) |v| v.deinit(),
        .kept, .kept_turns => unreachable,
        .replay => if (comptime uim.sim.Scheduled.supported) {
            asserts = false;
            const course = try S.courseScheduled(gpa, &maker, seed, budget);
            defer course.deinit();
            asserts = true;
            if (try S.replayHosted(gpa, &maker, course.history)) |v| v.deinit();
        },
    }
    std.debug.print("the session ended, and no assertion failed\n", .{});
    return 0;
}
