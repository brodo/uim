//! The spike of the error a view an error route opens holds
//! (docs/adr/proposed/a-view-an-error-opens-holds-the-error.md): the type of that error is worked
//! out per view from the compiled tables, as `call.action` is per operation. It names only the
//! operations whose error routes lead to the view, through routes and a `.replace`, before another
//! operation is reached: a concurrent operation follows no error route, so it is none of them. It is
//! `void` for a view no error route opens, optional for one that other ways open too, and neither for
//! one that only an error opens. An app core's view model switches over the operations without an
//! `else`, and the runtime makes the narrowed operation from the machine's own.

const std = @import("std");
const uim = @import("uim");
const m = uim.machine;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// The data of a rejected push: the remote's branch that is ahead.
pub const Rejected = struct { branch: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .push, .do = .to(.@"Op.Push") },
            .{ .name = .pull, .do = .to(.@"Op.Pull") },
            .{ .name = .peek, .do = .to(.@"Op.Peek") },
            .{ .name = .stash, .do = .to(.@"Op.Stash") },
            .{ .name = .conflicts, .do = .to(.ConflictsDialog) },
            .{ .name = .about, .do = .to(.AboutDialog) },
            .{ .name = .quit, .do = .quit },
        } },
        .{ .name = .ErrorDialog, .kind = .dialog, .actions = &.{
            .{ .name = .ok, .do = .back },
            .{ .name = .again, .do = .to(.@"Op.Push"), .then = .back },
        } },
        .{ .name = .RejectedDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
        .{ .name = .ConflictsDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
        .{ .name = .AboutDialog, .kind = .dialog, .actions = &.{.{ .name = .ok, .do = .back }} },
    },
    .routes = &.{.{
        .name = .@"Rejected.Route",
        .cases = &.{.{ .when = .isRejected, .do = .replace(.RejectedDialog) }},
        .otherwise = .to(.ErrorDialog),
    }},
    .conditions = &.{.{ .name = .isRejected, .reads = &.{.@"error"} }},
    .holds = conditions,
    .operations = &.{
        .{
            .name = .@"Op.Push",
            .then = .stay,
            .errors = &.{.{ .name = .@"Push.Rejected", .do = .to(.@"Rejected.Route") }},
            .effects = &.{.Push},
        },
        .{
            .name = .@"Op.Pull",
            .then = .stay,
            .mode = .detached,
            .errors = &.{.{ .name = .@"Pull.Conflict", .do = .to(.ConflictsDialog) }},
            .effects = &.{.Pull},
        },
        // Its failure is the app core's to show: it follows no error route.
        .{ .name = .@"Op.Peek", .then = .stay, .mode = .concurrent, .effects = &.{.Pull} },
        // Its own `.any` stays: the error dialog is no way on from it.
        .{ .name = .@"Op.Stash", .then = .stay, .errors = &.{.{ .name = .any, .do = .stay }}, .effects = &.{.Push} },
    },
    .effects = &.{ .{ .name = .Push }, .{ .name = .Pull } },
    .error_data = &.{.{ .name = .@"Push.Rejected", .type = Rejected }},
    .errors = &.{
        .{ .name = .Cancelled, .do = .stay, .quiet = true },
        .{ .name = .any, .do = .to(.ErrorDialog) },
    },
};

pub const conditions = struct {
    pub fn isRejected(err: ?M.ErrorInfo) bool {
        return if (err) |e| e.name == .@"Push.Rejected" else false;
    }
};

pub const M = uim.Compiled(machine);
const t = M.machine;
const error_count = @typeInfo(M.Error).@"enum".field_names.len;

/// The error routes `op` takes, each once: its own, then the machine's, where some error of the
/// machine reaches them (the fallbacks of uim/test/fallbacks_spike_test.zig, in no window).
fn takenRoutes(comptime op: usize) []const m.ErrorRoute {
    comptime {
        const lists = [2][]const m.ErrorRoute{ t.operations[op].errors, t.errors };
        var taken: [2][16]bool = @splat(@splat(false));
        for (0..error_count) |e| if (routeFor(op, e)) |x| {
            taken[x[0]][x[1]] = true;
        };
        var out: []const m.ErrorRoute = &.{};
        for (lists, taken) |list, of_list| for (list, 0..) |r, i| if (of_list[i]) {
            out = out ++ .{r};
        };
        return out;
    }
}

/// The route the error `e` of `op` takes: the first of its own, then of the machine's, that names
/// it or is `.any`, by its list and its place there.
fn routeFor(comptime op: usize, comptime e: usize) ?[2]usize {
    comptime {
        for ([2][]const m.ErrorRoute{ t.operations[op].errors, t.errors }, 0..) |list, li| for (list, 0..) |r, ri| {
            if (r.@"error" == null or r.@"error".? == e) return .{ li, ri };
        };
        return null;
    }
}

/// The views `target` opens before it reaches an operation: through the cases and the otherwise
/// of a route, and a `.replace`.
fn viewsOpened(comptime target: m.Target, comptime seen: []const usize) []const usize {
    comptime {
        return switch (target) {
            .view => |v| &.{v},
            .replace => |inner| viewsOpened(inner.*, seen),
            .route => |r| blk: {
                for (seen) |s| if (s == r) break :blk &.{};
                var out: []const usize = &.{};
                for (t.routes[r].cases ++ .{t.routes[r].otherwise}) |to| out = out ++ viewsOpened(to, seen ++ .{r});
                break :blk out;
            },
            else => &.{},
        };
    }
}

fn opens(comptime target: m.Target, comptime view: M.View) bool {
    comptime {
        for (viewsOpened(target, &.{})) |v| if (v == @backingInt(view)) return true;
        return false;
    }
}

/// The operations whose error routes open `view`: a blocking or a detached one, by a route it takes.
fn operationsInto(comptime view: M.View) []const []const u8 {
    comptime {
        var out: []const []const u8 = &.{};
        for (t.operations, 0..) |o, op| {
            if (o.mode == .concurrent) continue;
            for (takenRoutes(op)) |r| if (opens(r.target, view)) {
                out = out ++ .{o.name};
                break;
            };
        }
        return out;
    }
}

/// Whether a way that is no error route opens `view`: the start, an action, a `then`, a
/// `requires`.
fn openedOtherwise(comptime view: M.View) bool {
    comptime {
        var ways: []const m.Target = &.{t.start};
        for (t.views) |v| {
            for (v.actions) |a| {
                ways = ways ++ .{a.do};
                if (a.then) |then| ways = ways ++ .{then};
            }
            if (v.requires) |r| ways = ways ++ .{r};
        }
        for (t.global) |a| ways = ways ++ .{a.do};
        for (t.operations) |o| ways = ways ++ .{o.then};
        for (ways) |w| if (opens(w, view)) return true;
        return false;
    }
}

/// The error a view an error route opens holds: the operation that failed, of those that can open
/// it, and the error with its cause and its data.
fn ErrorOf(comptime view: M.View) type {
    return struct {
        op: uim.compile.EnumOf(operationsInto(view)),
        name: M.Error,
        cause: []const u8,
        data: ?M.Failure = null,

        /// The operation `op` of the machine as one of those that open the view, null for another.
        fn opOf(op: M.Operation) ?@FieldType(@This(), "op") {
            const Op = @FieldType(@This(), "op");
            inline for (@typeInfo(Op).@"enum".field_names) |name| {
                if (op == @field(M.Operation, name)) return @field(Op, name);
            }
            return null;
        }
    };
}

/// What a view model is handed of the error its view holds: nothing for a view no error route
/// opens, the error for one that only an error opens, and `?` of it for one opened otherwise too.
fn HeldOf(comptime view: M.View) type {
    if (operationsInto(view).len == 0) return void;
    return if (openedOtherwise(view)) ?ErrorOf(view) else ErrorOf(view);
}

/// An app core's view model of each view, worded by what failed: the error dialog's title.
fn title(comptime view: M.View, held: HeldOf(view)) []const u8 {
    return switch (view) {
        .ErrorDialog => switch (held.op) {
            .@"Op.Push" => "Couldn't Push",
            .@"Op.Pull" => "Couldn't Pull",
        },
        .RejectedDialog => switch (held.op) {
            .@"Op.Push" => if (held.data) |d| d.@"Push.Rejected".branch else "Rejected",
        },
        .ConflictsDialog => if (held) |e| switch (e.op) {
            .@"Op.Pull" => "The Pull Stopped at Conflicts",
        } else "Conflicts",
        .Home, .AboutDialog => "",
    };
}

test "the error of a view names the operations whose error routes open it" {
    const names = @typeInfo(@FieldType(ErrorOf(.ErrorDialog), "op")).@"enum".field_names;
    try expectEqual(2, names.len);
    try expectEqualStrings("Op.Push", names[0]);
    try expectEqualStrings("Op.Pull", names[1]);
    // Through a route, by its case that replaces and its otherwise.
    try expectEqual(1, comptime operationsInto(.RejectedDialog).len);
    try expectEqual(1, comptime operationsInto(.ConflictsDialog).len);
}

test "a view no error opens holds none, and one only an error opens holds one" {
    try expect(HeldOf(.AboutDialog) == void);
    try expect(HeldOf(.Home) == void);
    try expect(HeldOf(.ErrorDialog) == ErrorOf(.ErrorDialog));
    try expect(HeldOf(.RejectedDialog) == ErrorOf(.RejectedDialog));
    try expect(HeldOf(.ConflictsDialog) == ?ErrorOf(.ConflictsDialog));
}

test "a view model words its view by the operation that failed, with no else" {
    const E = ErrorOf(.ErrorDialog);
    const pull = E.opOf(.@"Op.Pull").?;
    try expectEqualStrings("Couldn't Pull", title(.ErrorDialog, .{ .op = pull, .name = .Internal, .cause = "" }));
    // The concurrent call and the one that stays open no error dialog.
    try expectEqual(null, E.opOf(.@"Op.Peek"));
    try expectEqual(null, E.opOf(.@"Op.Stash"));
    const R = ErrorOf(.RejectedDialog);
    const rejected: R = .{
        .op = R.opOf(.@"Op.Push").?,
        .name = .@"Push.Rejected",
        .cause = "the remote is ahead",
        .data = .{ .@"Push.Rejected" = .{ .branch = "origin/main" } },
    };
    try expectEqualStrings("origin/main", title(.RejectedDialog, rejected));
    try expectEqualStrings("Conflicts", title(.ConflictsDialog, null));
    try expectEqualStrings("", title(.AboutDialog, {}));
}
