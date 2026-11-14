//! The checks that need the whole machine (uim/docs/ui-machine-format.md, section 9).
//! `load` runs them on the tables it built:
//!
//! 1. Every variable of a condition is in the state's type or available where
//!    the condition stands, and an action only drops params its view declares.
//! 2. Every view, route and operation can be reached from `start` or a task.
//! 3. A detached operation doesn't continue with a blocking or detached one,
//!    and its error routes don't close a view.
//! 4. Every required param is supplied on every way to a view or operation,
//!    and every param and payload field of the same name has the same type.
//!
//! Each step after the first only runs on a machine without problems so far.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const m = @import("uim").machine;
const load = @import("load.zig");
const types_file = @import("types.zig");

/// Checks `machine`, the tables `load` built from the machine's JSON form `doc`.
/// `first` is the number of diagnostics there were before loading began.
pub fn run(
    arena: Allocator,
    doc: Value,
    machine: m.Machine,
    source_name: []const u8,
    diags: *load.Diagnostics,
    first: usize,
) Allocator.Error!void {
    var c: Checker = .{ .arena = arena, .doc = doc, .machine = machine, .source_name = source_name, .diags = diags };
    try c.scopes();
    if (diags.messages.items.len != first) return;
    try c.reachability();
    if (diags.messages.items.len != first) return;
    try c.detached();
    if (diags.messages.items.len != first) return;
    try c.params();
}

/// What a condition may read besides the live state and `$.view`.
const Roots = struct {
    params: bool = false,
    /// `$.payload` and `$.error`.
    outcome: bool = false,
};

const Node = union(enum) { view: m.View, route: m.Route, operation: m.Operation };

/// An action as one view accepts it.
const Sent = struct { action: m.Action, global: bool };

const Names = std.array_hash_map.String(void);
/// The constants an action gives its context, by param.
const Constants = std.array_hash_map.String(Value);

const exclusive = "a detached operation can't continue with a blocking or detached one";

const Checker = struct {
    arena: Allocator,
    doc: Value,
    machine: m.Machine,
    source_name: []const u8,
    diags: *load.Diagnostics,

    fn fail(c: *Checker, comptime fmt: []const u8, args: anytype, at: []const u8) Allocator.Error!void {
        const message = try c.arena.print(fmt, args);
        try c.diags.add("{s}: {s}: {s}", .{ c.source_name, at, message });
    }

    fn print(c: *Checker, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
        return c.arena.print(fmt, args);
    }

    fn actionName(c: *Checker, a: m.Action) []const u8 {
        return c.machine.action_names[a.action];
    }

    /// The names of the fields of the struct `schema` names: all of them, or
    /// those that aren't `?T`.
    fn fieldNames(
        c: *Checker,
        schema: ?m.Schema,
        which: enum { all, required },
    ) Allocator.Error![]const []const u8 {
        const s = schema orelse return &.{};
        var names: std.ArrayList([]const u8) = .empty;
        switch (c.machine.types[s.type].body) {
            .@"enum" => {},
            .@"struct" => |fields| for (fields) |f| {
                if (which == .all or f.type != .optional) try names.append(c.arena, f.name);
            },
        }
        return names.items;
    }

    // ---- 1. variables and dropped params ----

    fn scopes(c: *Checker) Allocator.Error!void {
        const mc = c.machine;
        // A global action may read and drop what at least one global view declares.
        var global_params: std.ArrayList([]const u8) = .empty;
        for (mc.views) |v| if (v.global) try global_params.appendSlice(c.arena, try c.fieldNames(v.params, .all));
        for (mc.global) |a| try c.actionScope(try c.print("$.global.{s}", .{c.actionName(a)}), a, global_params.items);

        for (mc.views) |v| {
            const declared = try c.fieldNames(v.params, .all);
            for (v.actions) |a|
                try c.actionScope(try c.print("$.views.{s}.actions.{s}", .{ v.name, c.actionName(a) }), a, declared);
            if (v.requires) |r|
                try c.condition(
                    try c.print("$.views.{s}.requires.holds", .{v.name}),
                    r.holds,
                    .{ .params = true },
                    declared,
                );
        }
        for (mc.routes) |r| for (r.cases, 0..) |case, i| try c.condition(
            try c.print("$.routes.{s}.cases[{d}].when", .{ r.name, i }),
            case.when,
            .{ .params = true, .outcome = true },
            null,
        );
        for (mc.tasks) |t| if (t.when) |w| try c.condition(try c.print("$.tasks.{s}.when", .{t.name}), w, .{}, null);
        for (mc.invariants) |i| try c.condition(try c.print("$.invariants.{s}.holds", .{i.name}), i.holds, .{}, null);
    }

    fn actionScope(c: *Checker, at: []const u8, a: m.Action, declared: []const []const u8) Allocator.Error!void {
        if (a.when) |w| try c.condition(try c.print("{s}.when", .{at}), w, .{ .params = true }, declared);
        for (a.drop) |name| if (name.len != 0 and !contains(declared, name))
            try c.fail("drops \"{s}\", which is not a declared param of the view", .{name}, at);
    }

    /// `declared` are the params of the view the condition belongs to, or null where any may be read.
    fn condition(
        c: *Checker,
        at: []const u8,
        cond: m.Condition,
        roots: Roots,
        declared: ?[]const []const u8,
    ) Allocator.Error!void {
        switch (cond) {
            .all, .any => |list| for (list) |item| try c.condition(at, item, roots, declared),
            .not => |inner| try c.condition(at, inner.*, roots, declared),
            .compare => |cmp| {
                const path = cmp.path;
                if (path.len == 0) return;
                const variable = try c.print("$.{s}", .{try std.mem.join(c.arena, ".", path)});
                const root = path[0];
                const eql = std.mem.eql;
                if (eql(u8, root, "view")) return;
                if (eql(u8, root, "params")) {
                    if (!roots.params) {
                        try c.fail("{s} is not available here", .{variable}, at);
                    } else if (declared) |names| if (path.len > 1 and !contains(names, path[1])) {
                        try c.fail("{s} is not a declared param of the view", .{variable}, at);
                    };
                } else if (eql(u8, root, "payload") or eql(u8, root, "error")) {
                    if (!roots.outcome) try c.fail("{s} is not available here", .{variable}, at);
                } else if (!statePathExists(c.machine.types, c.machine.state.type, path)) {
                    try c.fail("{s} is not in the state's type", .{variable}, at);
                }
            },
        }
    }

    // ---- the graph ----

    fn nodeCount(c: *Checker) usize {
        return c.machine.views.len + c.machine.routes.len + c.machine.operations.len;
    }

    /// The node a target leads to; null for `back`, `home`, `stay` and `quit`.
    fn id(c: *Checker, t: m.Target) ?usize {
        return switch (t) {
            .view => |i| i,
            .route => |i| c.machine.views.len + i,
            .operation => |i| c.machine.views.len + c.machine.routes.len + i,
            .replace => |inner| c.id(inner.*),
            .back, .home, .stay, .quit => null,
        };
    }

    fn node(c: *Checker, n: usize) Node {
        const views = c.machine.views.len;
        const routes = c.machine.routes.len;
        if (n < views) return .{ .view = c.machine.views[n] };
        if (n < views + routes) return .{ .route = c.machine.routes[n - views] };
        return .{ .operation = c.machine.operations[n - views - routes] };
    }

    /// The actions a view accepts: its own, and the global ones it doesn't define itself.
    fn actionsOf(c: *Checker, v: m.View) Allocator.Error![]const Sent {
        var list: std.ArrayList(Sent) = .empty;
        if (v.global) outer: for (c.machine.global) |g| {
            for (v.actions) |own| if (own.action == g.action) continue :outer;
            try list.append(c.arena, .{ .action = g, .global = true });
        };
        for (v.actions) |a| try list.append(c.arena, .{ .action = a, .global = false });
        return list.items;
    }

    /// Adds where `n` can lead to.
    fn successors(c: *Checker, n: usize, out: *std.ArrayList(m.Target)) Allocator.Error!void {
        switch (c.node(n)) {
            .view => |v| {
                for (try c.actionsOf(v)) |sent| {
                    try out.append(c.arena, sent.action.do);
                    if (sent.action.then) |t| try out.append(c.arena, t);
                }
                if (v.requires) |r| try out.append(c.arena, r.otherwise);
            },
            .route => |r| {
                for (r.cases) |case| try out.append(c.arena, case.do);
                try out.append(c.arena, r.otherwise);
            },
            .operation => |op| {
                try out.append(c.arena, op.then);
                for (op.errors) |e| try out.append(c.arena, e.target);
                for (c.machine.errors) |e| try out.append(c.arena, e.target);
            },
        }
    }

    // ---- 2. reachability ----

    fn reachability(c: *Checker) Allocator.Error!void {
        const mc = c.machine;
        const seen = try c.arena.alloc(bool, c.nodeCount());
        @memset(seen, false);
        var todo: std.ArrayList(m.Target) = .empty;
        try todo.append(c.arena, mc.start);
        for (mc.tasks) |t| try todo.append(c.arena, .{ .operation = t.operation });
        while (todo.pop()) |t| {
            const n = c.id(t) orelse continue;
            if (seen[n]) continue;
            seen[n] = true;
            try c.successors(n, &todo);
        }
        for (seen, 0..) |reached, n| if (!reached) {
            const at = switch (c.node(n)) {
                .view => |v| try c.print("$.views.{s}", .{v.name}),
                .route => |r| try c.print("$.routes.{s}", .{r.name}),
                .operation => |op| try c.print("$.operations.{s}", .{op.name}),
            };
            try c.fail("can't be reached from \"start\" or a task", .{}, at);
        };
    }

    // ---- 3. detached operations ----

    /// Can resolving `t` start a blocking or detached operation before it shows a view?
    /// A route may take any case, and a concurrent operation continues with its `then` at once.
    fn reachesExclusive(c: *Checker, t: m.Target, then_override: ?m.Target, seen: []bool) bool {
        const n = c.id(t) orelse return false;
        if (seen[n]) return false;
        seen[n] = true;
        switch (c.node(n)) {
            .view => return false,
            .route => |r| {
                for (r.cases) |case| if (c.reachesExclusive(case.do, then_override, seen)) return true;
                return c.reachesExclusive(r.otherwise, then_override, seen);
            },
            .operation => |op| {
                if (op.mode != .concurrent) return true;
                return c.reachesExclusive(then_override orelse op.then, null, seen);
            },
        }
    }

    fn startsExclusive(c: *Checker, t: m.Target) Allocator.Error!bool {
        const seen = try c.arena.alloc(bool, c.nodeCount());
        @memset(seen, false);
        return c.reachesExclusive(t, null, seen);
    }

    /// A detached operation holds the slot, and the view it started in may be
    /// gone when it ends.
    fn detached(c: *Checker) Allocator.Error!void {
        const mc = c.machine;
        var any = false;
        for (mc.operations) |op| {
            if (op.mode != .detached) continue;
            any = true;
            if (try c.startsExclusive(op.then))
                try c.fail(exclusive, .{}, try c.print("$.operations.{s}.then", .{op.name}));
            for (op.errors) |e| if (closes(e.target)) try c.fail(
                "the error route of a detached operation can't close a view",
                .{},
                try c.print("$.operations.{s}.errors.{s}", .{ op.name, e.error_name orelse "*" }),
            );
        }
        if (!any) return;
        for (mc.errors) |e| if (closes(e.target)) try c.fail(
            "detached operations use this route, so it can't close a view",
            .{},
            try c.print("$.errors.{s}", .{e.error_name orelse "*"}),
        );
        for (mc.global) |a| try c.detachedThen(try c.print("$.global.{s}.then", .{c.actionName(a)}), a);
        for (mc.views) |v| for (v.actions) |a|
            try c.detachedThen(try c.print("$.views.{s}.actions.{s}.then", .{ v.name, c.actionName(a) }), a);
    }

    fn detachedThen(c: *Checker, at: []const u8, a: m.Action) Allocator.Error!void {
        const then = a.then orelse return;
        if (a.do != .operation or c.machine.operations[a.do.operation].mode != .detached) return;
        if (try c.startsExclusive(then)) try c.fail(exclusive, .{}, at);
    }

    // ---- 4. params ----

    fn params(c: *Checker) Allocator.Error!void {
        try c.oneTypePerName();
        const mc = c.machine;
        const views = child(c.doc, "views");
        const none: Names = .empty;

        for (mc.views) |v| {
            const view_value: Value = views.object.get(v.name) orelse .null;
            const view_required = try c.fieldNames(v.params, .required);
            for (try c.actionsOf(v)) |sent| {
                const a = sent.action;
                const name = c.actionName(a);
                const spec: Value = if (sent.global)
                    child(c.doc, "global").object.get(name) orelse .null
                else
                    child(view_value, "actions").object.get(name) orelse .null;
                const always = try c.fieldNames(a.payload, .required);
                const constants = child(spec, "params").object;

                var supplied: Names = .empty;
                for (always) |r| try supplied.put(c.arena, r, {});
                for (view_required) |r| if (!contains(a.drop, r)) try supplied.put(c.arena, r, {});
                for (constants.keys()) |k| try supplied.put(c.arena, k, {});

                // A payload field that is always there overrides a constant.
                var given: Constants = .empty;
                for (constants.keys(), constants.values()) |param, value| {
                    if (contains(always, param)) continue;
                    try given.put(c.arena, param, value);
                }

                const where = if (sent.global)
                    try c.print("$.global.{s} (sent in {s})", .{ name, v.name })
                else
                    try c.print("$.views.{s}.actions.{s}", .{ v.name, name });
                const start: []const m.Target = if (a.then) |t| &.{ a.do, t } else &.{a.do};
                try c.walk(where, start, &supplied, &given);
            }
        }
        try c.walk("$.start", &.{mc.start}, &none, null);
        for (mc.views) |v| if (v.requires) |r|
            try c.walk(try c.print("$.views.{s}.requires.otherwise", .{v.name}), &.{r.otherwise}, &none, null);
        for (mc.tasks) |t|
            try c.walk(try c.print("$.tasks.{s}", .{t.name}), &.{.{ .operation = t.operation }}, &none, null);
    }

    /// Every param and payload field of the same name has the same type, up to
    /// `?`, in the whole machine: they are one field of an action's context.
    /// Every list of the same name has the same item type.
    fn oneTypePerName(c: *Checker) Allocator.Error!void {
        const mc = c.machine;
        var seen: std.array_hash_map.String(Declared) = .empty;
        for (mc.views) |v| {
            try c.declare(&seen, v.params, try c.print("$.views.{s}.params", .{v.name}));
            for (v.actions) |a| try c.declare(
                &seen,
                a.payload,
                try c.print("$.views.{s}.actions.{s}.payload", .{ v.name, c.actionName(a) }),
            );
        }
        for (mc.global) |a|
            try c.declare(&seen, a.payload, try c.print("$.global.{s}.payload", .{c.actionName(a)}));
        for (mc.operations) |op|
            try c.declare(&seen, op.params, try c.print("$.operations.{s}.params", .{op.name}));

        // A list has one item type too: the items of `slice` are one union over the list names.
        var lists: std.array_hash_map.String(Declared) = .empty;
        for (mc.views) |v| for (v.lists) |l| {
            const t: m.Type = .{ .named = l.item.type };
            const at = try c.print("$.views.{s}.lists.{s}", .{ v.name, l.name });
            const entry = try lists.getOrPut(c.arena, l.name);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .type = t, .at = at };
                continue;
            }
            const first = entry.value_ptr.*;
            if (types_file.eql(first.type, t)) continue;
            try c.fail("the list \"{s}\" holds {s}, but {s} in {s}; a list has one item type in the whole machine", .{
                l.name,
                c.machine.types[l.item.type].name,
                try types_file.print(c.arena, c.machine.types, first.type),
                first.at,
            }, at);
        };
    }

    fn declare(
        c: *Checker,
        seen: *std.array_hash_map.String(Declared),
        schema: ?m.Schema,
        at: []const u8,
    ) Allocator.Error!void {
        const s = schema orelse return;
        const fields = switch (c.machine.types[s.type].body) {
            .@"struct" => |fields| fields,
            .@"enum" => return,
        };
        for (fields) |f| {
            const t = withoutOptional(f.type);
            const entry = try seen.getOrPut(c.arena, f.name);
            if (!entry.found_existing) {
                entry.value_ptr.* = .{ .type = t, .at = at };
                continue;
            }
            const first = entry.value_ptr.*;
            if (types_file.eql(first.type, t)) continue;
            try c.fail("\"{s}\" is {s}, but {s} in {s}; a param or payload field has one type in the whole machine", .{
                f.name,
                try types_file.print(c.arena, c.machine.types, t),
                try types_file.print(c.arena, c.machine.types, first.type),
                first.at,
            }, at);
        }
    }

    /// Follows every way from `start` and checks each view and operation on it
    /// against what the sender supplies: its required params, and the
    /// constants the action gives.
    fn walk(
        c: *Checker,
        where: []const u8,
        start: []const m.Target,
        supplied: *const Names,
        constants: ?*const Constants,
    ) Allocator.Error!void {
        const seen = try c.arena.alloc(bool, c.nodeCount());
        @memset(seen, false);
        var todo: std.ArrayList(m.Target) = .empty;
        try todo.appendSlice(c.arena, start);
        while (todo.pop()) |t| {
            const n = c.id(t) orelse continue;
            if (seen[n]) continue;
            seen[n] = true;
            const name, const receiver = switch (c.node(n)) {
                .route => {
                    try c.successors(n, &todo);
                    continue;
                },
                .view => |v| .{ v.name, v.params },
                .operation => |op| .{ op.name, op.params },
            };

            if (receiver) |schema| {
                var missing: std.ArrayList([]const u8) = .empty;
                for (try c.fieldNames(schema, .required)) |r|
                    if (!supplied.contains(r)) try missing.append(c.arena, r);
                if (missing.items.len != 0) try c.fail("reaches {s} without its required params: {s}", .{
                    name, try std.mem.join(c.arena, ", ", missing.items),
                }, where);

                if (constants) |given| switch (c.machine.types[schema.type].body) {
                    .@"struct" => |fields| for (fields) |f| {
                        const value = given.get(f.name) orelse continue;
                        if (try c.misfit(f.type, value)) |problem| try c.fail(
                            "the constant {f} doesn't fit the param \"{s}\" of {s} ({s})",
                            .{ std.json.fmt(value, .{}), f.name, name, problem },
                            where,
                        );
                    },
                    .@"enum" => {},
                };
            }
            if (c.node(n) == .operation) try c.successors(n, &todo);
        }
    }

    /// Why the constant `v` isn't a value of type `t`, or null.
    fn misfit(c: *Checker, t: m.Type, v: Value) Allocator.Error!?[]const u8 {
        switch (t) {
            .optional => |inner| return if (v == .null) null else c.misfit(inner.*, v),
            .bytes => if (v == .string) return null,
            .bool => if (v == .bool) return null,
            .int => if (isInteger(v)) return null,
            .float => if (v == .integer or v == .float or v == .number_string) return null,
            .array => |item| if (v == .array) {
                for (v.array.items) |x| if (try c.misfit(item.*, x)) |problem| return problem;
                return null;
            },
            .dict => |value| if (v == .object) {
                for (v.object.values()) |x| if (try c.misfit(value.*, x)) |problem| return problem;
                return null;
            },
            .named => |i| switch (c.machine.types[i].body) {
                .@"enum" => |cases| if (v == .string and contains(cases, v.string)) return null,
                .@"struct" => |fields| if (v == .object) {
                    for (fields) |f| if (try c.misfit(f.type, v.object.get(f.name) orelse .null)) |problem|
                        return try c.print("\"{s}\": {s}", .{ f.name, problem });
                    for (v.object.keys()) |k| if (!hasField(fields, k))
                        return try c.print("{s} has no field \"{s}\"", .{ c.machine.types[i].name, k });
                    return null;
                },
            },
        }
        return try c.print("expected {s}, got {f}", .{
            try types_file.print(c.arena, c.machine.types, t), std.json.fmt(v, .{}),
        });
    }
};

/// Where a param or payload field was first declared, and its type without `?`.
const Declared = struct { type: m.Type, at: []const u8 };

fn withoutOptional(t: m.Type) m.Type {
    var cur = t;
    while (cur == .optional) cur = cur.optional.*;
    return cur;
}

fn hasField(fields: []const m.Field, name: []const u8) bool {
    for (fields) |f| if (std.mem.eql(u8, f.name, name)) return true;
    return false;
}

/// A number without a fractional part is an integer, however it is written.
fn isInteger(v: Value) bool {
    return switch (v) {
        .integer => true,
        .float => |x| std.math.isFinite(x) and @floor(x) == x,
        .number_string => |text| if (std.fmt.parseFloat(f64, text)) |x|
            std.math.isFinite(x) and @floor(x) == x
        else |_|
            false,
        else => false,
    };
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Does a target close the view an operation started in?
fn closes(t: m.Target) bool {
    return t == .replace or t == .back or t == .home;
}

fn field(v: Value, key: []const u8) ?Value {
    return if (v == .object) v.object.get(key) else null;
}

/// The object at `key`, or an empty one.
fn child(v: Value, key: []const u8) Value {
    const found = field(v, key) orelse return .{ .object = .empty };
    return if (found == .object) found else .{ .object = .empty };
}

/// Is the variable at `path` declared in the type `state`, the live state's?
/// A dictionary has every key.
fn statePathExists(types: []const m.TypeDef, state: m.Index, path: []const []const u8) bool {
    var cur: m.Type = .{ .named = state };
    for (path) |key| {
        while (cur == .optional) cur = cur.optional.*;
        switch (cur) {
            .dict => |value| cur = value.*,
            .named => |i| switch (types[i].body) {
                .@"struct" => |fields| cur = for (fields) |f| {
                    if (std.mem.eql(u8, f.name, key)) break f.type;
                } else return false,
                .@"enum" => return false,
            },
            else => return false,
        }
    }
    return true;
}

test statePathExists {
    const bytes: m.Type = .bytes;
    const repo: m.Type = .{ .named = 1 };
    const types = [_]m.TypeDef{
        .{ .name = "State", .body = .{ .@"struct" = &.{
            .{ .name = "repo", .type = .{ .optional = &repo } },
            .{ .name = "dict", .type = .{ .dict = &repo } },
            .{ .name = "n", .type = .int },
        } } },
        .{ .name = "Repo", .body = .{ .@"struct" = &.{.{ .name = "path", .type = bytes }} } },
    };
    const expect = std.testing.expect;
    try expect(statePathExists(&types, 0, &.{ "repo", "path" }));
    try expect(!statePathExists(&types, 0, &.{ "repo", "name" }));
    try expect(statePathExists(&types, 0, &.{ "dict", "thing", "path" }));
    try expect(!statePathExists(&types, 0, &.{ "dict", "thing", "deeper" }));
    try expect(!statePathExists(&types, 0, &.{ "n", "x" }));
    try expect(!statePathExists(&types, 0, &.{"missing"}));
}
