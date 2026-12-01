//! The bound on a window's stack of views (ui-machine-format.md, sections 3 and 9): a machine
//! declares `max_depth`, `uim.stacks` lists the stacks a window can hold from the tables and
//! refuses a machine where one is deeper, naming it; the runtime keeps a stack in an array of
//! `max_depth` and fails the machine at a view that would be one more, and the simulator
//! reports that as a violation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const Machine = uim.Machine;
const View = uim.def.View;
const Action = uim.def.Action;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const State = struct {};

const close: Action = .{ .name = .close, .do = .back };

fn dialog(comptime name: uim.def.Name, comptime actions: []const Action) View {
    return .{ .name = name, .kind = .dialog, .actions = actions };
}

fn home(comptime actions: []const Action) View {
    return .{ .name = .Home, .kind = .main, .actions = actions };
}

fn machineOf(comptime views: []const View) Machine {
    return .{ .start = .to(.Home), .state = State, .views = views };
}

/// `machine` with the bound `depth`.
fn within(comptime machine: Machine, comptime depth: usize) type {
    comptime var bounded = machine;
    bounded.max_depth = depth;
    return uim.Compiled(bounded);
}

fn expectProblem(comptime M: type, expected: []const u8) !void {
    try expectEqualStrings(expected, uim.stacks.problem(M) orelse "no problem");
}

fn expectFine(comptime M: type) !void {
    try expectEqual(null, uim.stacks.problem(M));
    try uim.stacks.expectBounded(M);
}

/// The names of the views of the deepest stack of the one kind of `M`, joined.
fn deepest(comptime M: type, buffer: []u8) ![]const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    for (uim.stacks.listing(M, .{}).deepest(0), 0..) |view, i| {
        try w.print("{s}{s}", .{ if (i == 0) "" else ", ", M.machine.views[view].name });
    }
    return w.buffered();
}

/// Two dialogs that each open the other.
const looped = machineOf(&.{
    home(&.{.{ .name = .open, .do = .to(.A) }}),
    dialog(.A, &.{ .{ .name = .next, .do = .to(.B) }, close }),
    dialog(.B, &.{ .{ .name = .next, .do = .to(.A) }, close }),
});

/// The two dialogs, each taking the place of the other.
const replaced = machineOf(&.{
    home(&.{.{ .name = .open, .do = .to(.A) }}),
    dialog(.A, &.{ .{ .name = .next, .do = .replace(.B) }, close }),
    dialog(.B, &.{ .{ .name = .next, .do = .replace(.A) }, close }),
});

/// A main view with three dialogs, each opened by the one before.
const chain = machineOf(&.{
    home(&.{.{ .name = .open, .do = .to(.A) }}),
    dialog(.A, &.{ .{ .name = .next, .do = .to(.B) }, close }),
    dialog(.B, &.{ .{ .name = .next, .do = .to(.C) }, close }),
    dialog(.C, &.{close}),
});

test "a machine declares max_depth, 8 where it names none, which the digest holds where it names another" {
    const M = uim.Compiled(looped);
    try expectEqual(8, M.max_depth);
    try expectEqual(3, within(looped, 3).max_depth);
    try expectEqual(M.digest, within(looped, 8).digest);
    try std.testing.expect(M.digest != within(looped, 3).digest);
    // A stack holds its main view.
    comptime var none = looped;
    none.max_depth = 0;
    try expectEqualStrings(
        "max_depth: a window's stack holds its main view: at least 1",
        comptime uim.Compiled(none).problem.?,
    );
}

test "two dialogs that open each other are refused, the stack named" {
    try expectProblem(
        uim.Compiled(looped),
        "a window of main can hold a stack of 9 views, and the machine's max_depth is 8: " ++
            "Home, A, B, A, B, A, B, A, B",
    );
    try expectProblem(
        within(looped, 3),
        "a window of main can hold a stack of 4 views, and the machine's max_depth is 3: Home, A, B, A",
    );
}

test "a chain of dialogs is held at max_depth and refused one over it" {
    var names: [64]u8 = undefined;
    try expectFine(within(chain, 4));
    try expectEqualStrings("Home, A, B, C", try deepest(within(chain, 4), &names));
    try expectFine(uim.Compiled(chain));
    try expectProblem(
        within(chain, 3),
        "a window of main can hold a stack of 4 views, and the machine's max_depth is 3: Home, A, B, C",
    );
}

test "a dialog that takes the place of the one that led to it makes the stack no deeper" {
    var names: [64]u8 = undefined;
    try expectFine(within(replaced, 2));
    try expectEqualStrings("Home, A", try deepest(within(replaced, 2), &names));
    try expectProblem(
        within(replaced, 1),
        "a window of main can hold a stack of 2 views, and the machine's max_depth is 1: Home, A",
    );
}

test "a main view replaces the stack, and a transient view those of its rank and above" {
    const M = within(machineOf(&.{
        home(&.{ .{ .name = .open, .do = .to(.A) }, .{ .name = .menu, .do = .to(.Menu) } }),
        dialog(.A, &.{ .{ .name = .menu, .do = .to(.Menu) }, .{ .name = .tip, .do = .to(.Tip) }, close }),
        .{ .name = .Tip, .kind = .popover, .actions = &.{ .{ .name = .menu, .do = .to(.Menu) }, close } },
        .{ .name = .Menu, .kind = .menu, .actions = &.{
            .{ .name = .tip, .do = .to(.Tip) },
            .{ .name = .home, .do = .to(.Home) },
            .{ .name = .again, .do = .to(.Menu) },
            close,
        } },
    }), 4);
    var names: [64]u8 = undefined;
    try expectFine(M);
    try expectEqualStrings("Home, A, Tip, Menu", try deepest(M, &names));
}

/// Two detached operations, each with a dialog for its error, and a dialog that opens beside
/// one in flight. They share the slot of their window, so one is in flight at a time: the
/// error of one never finds the dialog of the other.
const detached: Machine = .{
    .start = .to(.Home),
    .state = State,
    .views = &.{
        home(&.{
            .{ .name = .sync, .do = .to(.@"Op.Sync") },
            .{ .name = .push, .do = .to(.@"Op.Push") },
            .{ .name = .about, .do = .to(.About) },
        }),
        dialog(.About, &.{close}),
        dialog(.SyncFailed, &.{close}),
        dialog(.PushFailed, &.{close}),
    },
    .operations = &.{
        .{
            .name = .@"Op.Sync",
            .then = .stay,
            .mode = .detached,
            .effects = &.{.Sync},
            .errors = &.{.{ .name = .any, .do = .to(.SyncFailed) }},
        },
        .{
            .name = .@"Op.Push",
            .then = .stay,
            .mode = .detached,
            .effects = &.{.Push},
            .errors = &.{.{ .name = .any, .do = .to(.PushFailed) }},
        },
    },
    .effects = &.{ .{ .name = .Sync }, .{ .name = .Push } },
};

test "the error route of a detached operation opens over what is shown by then, with the slot followed" {
    var names: [64]u8 = undefined;
    try expectFine(within(detached, 3));
    try expectEqualStrings("Home, About, SyncFailed", try deepest(within(detached, 3), &names));
    try expectProblem(
        within(detached, 2),
        "a window of main can hold a stack of 3 views, and the machine's max_depth is 2: Home, About, SyncFailed",
    );
}

test "a blocking operation ends with its then, an action's in place of it, and with its error routes" {
    const M = within(.{
        .start = .to(.Home),
        .state = State,
        .errors = &.{.{ .name = .any, .do = .to(.Failed) }},
        .views = &.{
            home(&.{
                .{ .name = .save, .do = .to(.@"Op.Save") },
                .{ .name = .saveAs, .do = .to(.@"Op.Save"), .then = .to(.Named) },
            }),
            dialog(.Saved, &.{close}),
            dialog(.Named, &.{ .{ .name = .save, .do = .to(.@"Op.Save") }, close }),
            dialog(.Failed, &.{ .{ .name = .retry, .do = .to(.@"Op.Save") }, close }),
        },
        .operations = &.{.{ .name = .@"Op.Save", .then = .to(.Saved), .effects = &.{.Save} }},
        .effects = &.{.{ .name = .Save }},
    }, 4);
    var names: [64]u8 = undefined;
    try expectFine(M);
    // The dialog an action's `then` names, the error's over it, and the operation's own once
    // it is sent again there; sent again in the error's dialog, a failure leaves that on top.
    try expectEqualStrings("Home, Named, Failed, Saved", try deepest(M, &names));
}

/// A kind of window, and an app action that opens a dialog in the window of it.
fn docs(comptime find: []const Action) Machine {
    return .{
        .start = .open(.Doc),
        .state = State,
        .windows = &.{.{ .name = .Doc, .start = .to(.Page) }},
        .app = &.{.{ .name = .find, .do = .openAt(.Doc, .to(.Find)) }},
        .views = &.{
            .{ .name = .Page, .kind = .main, .actions = &.{.{ .name = .info, .do = .to(.Info) }} },
            dialog(.Info, &.{close}),
            dialog(.Find, find),
        },
    };
}

test "the target of an .openAt is followed from every stack of its kind" {
    var names: [64]u8 = undefined;
    const found = docs(&.{close});
    try expectFine(within(found, 3));
    try expectEqualStrings("Page, Info, Find", try deepest(within(found, 3), &names));
    try expectProblem(
        within(found, 2),
        "a window of Doc can hold a stack of 3 views, and the machine's max_depth is 2: Page, Info, Find",
    );
    // A dialog it opens over which the other opens: the app's action opens it again over that.
    try expectProblem(
        within(docs(&.{ close, .{ .name = .info, .do = .to(.Info) } }), 3),
        "a window of Doc can hold a stack of 4 views, and the machine's max_depth is 3: Page, Info, Find, Info",
    );
}

test "the listing runs when a machine is compiled, and a machine too large for it is refused" {
    const small: uim.stacks.Sizes = .{ .states = 64, .followed = 64, .thens = 4, .open_ats = 4, .resumes = 1 };
    try expectEqual(null, comptime uim.stacks.problemAtComptime(within(chain, 4), small));
    try expectEqualStrings(
        "a window of main can hold a stack of 4 views, and the machine's max_depth is 3: Home, A, B, C",
        comptime uim.stacks.problemAtComptime(within(chain, 3), small).?,
    );
    try expectEqualStrings(
        "the machine is too large for the listing of its stacks: more than 3 states; " ++
            "a listing with a greater `states` in its uim.stacks.Sizes holds it",
        uim.stacks.problemWith(within(chain, 4), .{ .states = 3 }).?,
    );
    try expectEqualStrings(
        "the machine is too large for the listing of its stacks: more than 1 routes and operations " ++
            "followed from one state; a listing with a greater `followed` in its uim.stacks.Sizes holds it",
        uim.stacks.problemWith(within(detached, 3), .{ .followed = 1 }).?,
    );
}

// ---- a call that waited for its turn ends inside the message of another ----

const Shelf = struct { shelf: u8 };

/// A sync, detached, writes the shelf, and a mark, concurrent, writes it too and stamps it, an
/// effect of a turn. A mark that replaces one whose stamp waited for the turn frees the shelf:
/// the sync that waited begins, and where it fails, its dialog opens before the mark goes on to
/// its popover. Sent one message after another, the dialog closes the popover.
const waited = struct {
    pub const machine: Machine = .{
        .start = .to(.Home),
        .state = State,
        .subject = Shelf,
        .turns = &.{.Ink},
        .other_errors = &.{.Clash},
        .errors = &.{.{ .name = .any, .do = .to(.Failed) }},
        .views = &.{
            home(&.{
                .{ .name = .hold, .do = .to(.@"Op.Hold") },
                .{ .name = .mark, .do = .to(.@"Op.Mark") },
                .{ .name = .sync, .do = .to(.@"Op.Sync") },
            }),
            .{ .name = .Tip, .kind = .popover, .actions = &.{close} },
            dialog(.Failed, &.{close}),
        },
        .operations = &.{
            .{ .name = .@"Op.Hold", .then = .stay, .mode = .concurrent, .effects = &.{.Dip} },
            .{ .name = .@"Op.Mark", .then = .to(.Tip), .mode = .concurrent, .subject = true, .effects = &.{.Stamp} },
            .{ .name = .@"Op.Sync", .then = .stay, .mode = .detached, .subject = true, .effects = &.{.Sync} },
        },
        .effects = &.{
            .{ .name = .Dip, .turn = .Ink },
            .{ .name = .Stamp, .turn = .Ink },
            .{ .name = .Sync },
        },
    };
};

test "what a call that waited for its turn leads to comes before the rest of the message that freed it" {
    var names: [64]u8 = undefined;
    const M = within(waited.machine, 3);
    try expectFine(M);
    try expectEqualStrings("Home, Failed, Tip", try deepest(M, &names));
    try expectProblem(
        within(waited.machine, 2),
        "a window of main can hold a stack of 3 views, and the machine's max_depth is 2: Home, Failed, Tip",
    );
}

/// An app core of `M`, a machine of `waited`: a sync fails at its first step, and the others
/// ask for their effect.
fn Core(comptime M: type) type {
    return struct {
        const Self = @This();
        const Rt = uim.Runtime(M);
        const One = @import("one_window.zig").OneWindow(M);

        runtime: One,

        fn create() *Self {
            const c = must(gpa.create(Self));
            c.* = .{ .runtime = undefined };
            c.runtime = .create(gpa, .of(c));
            _ = c.runtime.start();
            return c;
        }

        fn destroy(c: *Self) void {
            c.runtime.destroy();
            gpa.destroy(c);
        }

        pub fn state(_: *const Self, _: Allocator, _: []const Rt.Running) State {
            return .{};
        }

        pub fn subject(_: *const Self, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) M.Subject {
            return .{ .shelf = 0 };
        }

        pub fn step(
            _: *Self,
            _: Allocator,
            comptime op: M.Operation,
            _: Rt.StepCall(op),
            last: ?M.Last(op),
        ) M.Next(op) {
            if (last != null) return .done;
            return switch (op) {
                .@"Op.Hold" => .{ .Dip = {} },
                .@"Op.Mark" => .{ .Stamp = {} },
                .@"Op.Sync" => .{ .fail = .{ .name = .Clash, .cause = "" } },
            };
        }

        /// The views of the stack an event shows.
        fn views(ev: One.Event, buffer: []M.View) ![]const M.View {
            if (ev != .shown) return error.TestExpectedShown;
            for (ev.shown.stack, 0..) |open, i| buffer[i] = open.view;
            return buffer[0..ev.shown.stack.len];
        }
    };
}

test "the runtime reaches the stack a call that waited leaves between two steps of a message" {
    const M = within(waited.machine, 3);
    const c = Core(M).create();
    defer c.destroy();
    var buffer: [4]M.View = undefined;
    // A call holds the turn of the ink, so the stamp of the mark waits for it, holding the shelf.
    _ = c.runtime.send(.hold, {}, null);
    _ = c.runtime.send(.mark, {}, null);
    _ = c.runtime.send(.close, {}, null);
    // The sync waits for the shelf.
    try std.testing.expectEqualSlices(M.View, &.{.Home}, try Core(M).views(c.runtime.send(.sync, {}, null), &buffer));
    // A second mark replaces the first: the sync begins and fails, then the mark shows its popover.
    const ev = c.runtime.send(.mark, {}, null);
    try std.testing.expectEqualSlices(M.View, &.{ .Home, .Failed, .Tip }, try Core(M).views(ev, &buffer));
}

test "the runtime fails the machine at a view that would be one more than max_depth" {
    const M = within(waited.machine, 2);
    const c = Core(M).create();
    defer c.destroy();
    _ = c.runtime.send(.hold, {}, null);
    _ = c.runtime.send(.mark, {}, null);
    _ = c.runtime.send(.close, {}, null);
    _ = c.runtime.send(.sync, {}, null);
    const ev = c.runtime.send(.mark, {}, null);
    try expect(ev == .failed);
    try expectEqual(.internal, ev.failed.reason);
    try expectEqualStrings(
        "a window's stack holds 2 views at most (max_depth), and Tip would be one more: Home, Failed, Tip",
        ev.failed.cause,
    );
    // Every later message returns it again.
    try expect(c.runtime.refresh() == .failed);
}

/// An app core of a machine without operations.
const Plain = struct {
    pub fn state(_: *const Plain, _: Allocator, _: []const uim.Runtime(Looped).Running) State {
        return .{};
    }
};

/// The two dialogs that open each other, with a bound a few messages reach.
const Looped = within(looped, 3);

test "a machine driven past its bound fails where the check refuses it" {
    const One = @import("one_window.zig").OneWindow(Looped);
    var core: Plain = .{};
    const rt: One = .create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    try expect(rt.send(.open, {}, null) == .shown);
    const full = rt.send(.next, {}, null);
    try expectEqual(3, full.shown.stack.len);
    // The stack the check names.
    const ev = rt.send(.next, {}, null);
    try expect(ev == .failed);
    try expectEqual(.internal, ev.failed.reason);
    try expectEqualStrings(
        "a window's stack holds 3 views at most (max_depth), and A would be one more: Home, A, B, A",
        ev.failed.cause,
    );
}

/// A core of `Looped` for the simulator, with a world of no hooks.
const LoopedCore = struct {
    const S = uim.sim.Simulation(Looped);

    gpa: Allocator,
    core: Plain = .{},
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(c: *LoopedCore) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*LoopedCore {
            const c = try a.create(LoopedCore);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(&c.core) };
            c.runtime = S.Rt.create(a, .of(&c.core));
            return c;
        }
    };
};

test "the simulator reports a stack past the bound as a violation, with the seed that runs to it again" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const S = LoopedCore.S;
    const mk: LoopedCore.Make = .{};
    var found = false;
    for (0..20) |seed| {
        const violation = try S.simulateScheduled(gpa, &mk, seed, 200) orelse continue;
        defer violation.deinit();
        try expectEqual(seed, violation.seed);
        try expectEqualStrings(
            "the machine failed: internal — a window's stack holds 3 views at most (max_depth), " ++
                "and A would be one more: Home, A, B, A",
            violation.problem,
        );
        found = true;
    }
    try expect(found);
}
