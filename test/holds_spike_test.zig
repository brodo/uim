//! The spike of ADR 0178: a condition that returns `Holds(Why)`, a union of
//! `yes` and `no` with a reason, is tried at compile time as `canHold` tries
//! one that returns a `bool`, with every combination of the values of what it
//! reads beside the view, and the reasons it gives in each view are gathered
//! there. The trial below is that of `conditions.possible` in compile.zig,
//! for both kinds of function, on `uim.compile.tried_values` combinations,
//! the most it tries, under the quota compile.zig sets for it.

const std = @import("std");
const uim = @import("uim");
const compile = uim.compile;

/// The quota compile.zig sets where it tries a condition.
const quota = 100_000_000;

fn Holds(comptime Reason: type) type {
    return union(enum) { yes, no: Reason };
}

const View = enum { Home, Stop, Conflicts };
/// 32 values: two of them make 1024 combinations, `tried_values`.
const Wide = enum {
    v0,
    v1,
    v2,
    v3,
    v4,
    v5,
    v6,
    v7,
    v8,
    v9,
    v10,
    v11,
    v12,
    v13,
    v14,
    v15,
    v16,
    v17,
    v18,
    v19,
    v20,
    v21,
    v22,
    v23,
    v24,
    v25,
    v26,
    v27,
    v28,
    v29,
    v30,
    v31,
};
const Why = enum { nothingWaits, conflicted, editStop, notApplied, neverGiven };

const conditions = struct {
    /// A `bool` that holds for no combination: every one is tried.
    pub fn never(view: View, a: Wide, b: Wide) bool {
        _ = view;
        _ = a;
        _ = b;
        return false;
    }

    /// Its reasons by the values and the view; it holds for no combination
    /// in `Conflicts`, so each is tried there.
    pub fn canContinue(view: View, a: Wide, b: ?bool) Holds(Why) {
        if (b == null) return .{ .no = .nothingWaits };
        if (view == .Home and @backingInt(a) < 4) return .{ .no = .conflicted };
        if (view == .Stop) return if (b.?) .yes else .{ .no = .editStop };
        if (view == .Conflicts) return .{ .no = if (@backingInt(a) % 2 == 0) .conflicted else .notApplied };
        return .yes;
    }

    /// The widest: 1024 combinations, which give `.no` with a reason each.
    pub fn wide(view: View, a: Wide, b: Wide) Holds(Why) {
        _ = view;
        if (a == b) return .{ .no = .conflicted };
        return .{ .no = if (@backingInt(a) < @backingInt(b)) .editStop else .notApplied };
    }
};

/// What trying a condition in a view says: whether it can hold there, and
/// the reasons it gives there, a flag per reason.
const Tried = struct { can_hold: bool, given: [@typeInfo(Why).@"enum".field_names.len]bool };

/// `possible` of compile.zig for a condition of `name` that reads the view
/// and then the variables of the types `Reads`, tried in `view`: for a
/// `bool`, whether one combination holds; for a `Holds(Why)`, that and every
/// reason a combination gives.
fn trial(comptime name: []const u8, comptime Reads: []const type, comptime view: View) Tried {
    @setEvalBranchQuota(quota);
    const function = @field(conditions, name);
    const R = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
    var counts: [Reads.len]usize = undefined;
    var total: usize = 1;
    for (Reads, &counts) |T, *n| {
        n.* = compile.valueCount(T).?;
        total *= n.*;
    }
    std.debug.assert(total <= compile.tried_values);
    var out: Tried = .{ .can_hold = false, .given = @splat(false) };
    var types: [Reads.len + 1]type = undefined;
    types[0] = View;
    for (types[1..], Reads) |*T, Read| T.* = Read;
    for (0..total) |combination| {
        var args: @Tuple(&types) = undefined;
        args[0] = view;
        var rest = combination;
        inline for (Reads, counts, 0..) |T, n, i| {
            args[i + 1] = compile.valueAt(T, rest % n);
            rest /= n;
        }
        const said = @call(.auto, function, args);
        if (R == bool) {
            if (said) return .{ .can_hold = true, .given = out.given };
        } else switch (said) {
            .yes => out.can_hold = true,
            .no => |why| out.given[@backingInt(why)] = true,
        }
    }
    return out;
}

/// The reasons `name` gives in any of `views`, gathered at compile time.
fn gathered(comptime name: []const u8, comptime Reads: []const type, comptime views: []const View) Tried {
    var out: Tried = .{ .can_hold = false, .given = @splat(false) };
    for (views) |v| {
        const one = trial(name, Reads, v);
        out.can_hold = out.can_hold or one.can_hold;
        for (&out.given, one.given) |*all, here| all.* = all.* or here;
    }
    return out;
}

test "a bool that holds for no combination is tried with each, as canHold does" {
    const tried = comptime trial("never", &.{ Wide, Wide }, .Home);
    try std.testing.expect(!tried.can_hold);
}

test "a condition with reasons is tried with each combination, and its reasons are gathered per view" {
    const home = comptime trial("canContinue", &.{ Wide, ?bool }, .Home);
    try std.testing.expect(home.can_hold);
    try std.testing.expectEqual([_]bool{ true, true, false, false, false }, home.given);
    const stop = comptime trial("canContinue", &.{ Wide, ?bool }, .Stop);
    try std.testing.expect(stop.can_hold);
    try std.testing.expectEqual([_]bool{ true, false, true, false, false }, stop.given);
    const conflicts = comptime trial("canContinue", &.{ Wide, ?bool }, .Conflicts);
    try std.testing.expect(!conflicts.can_hold);
    try std.testing.expectEqual([_]bool{ true, true, false, true, false }, conflicts.given);
    // Over every view where it stands: a reason it gives in none is the compile error to make.
    const all = comptime gathered("canContinue", &.{ Wide, ?bool }, &.{ .Home, .Stop, .Conflicts });
    try std.testing.expectEqual([_]bool{ true, true, true, true, false }, all.given);
}

test "the widest condition with reasons, 1024 combinations, in every view" {
    const all = comptime gathered("wide", &.{ Wide, Wide }, &.{ .Home, .Stop, .Conflicts });
    try std.testing.expect(!all.can_hold);
    try std.testing.expectEqual([_]bool{ false, true, true, true, false }, all.given);
}
