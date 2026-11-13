//! The checks that need the whole machine (uim/docs/ui-machine-format.md, section 9).
//! `load` runs them on the tables it built:
//!
//! 1. Every variable of a condition is in the state's type or available where
//!    the condition stands, and an action only drops params its view declares.
//! 2. Every view, route and operation can be reached from `start` or a task.
//! 3. A detached operation doesn't continue with a blocking or detached one,
//!    and its error routes don't close a view.
//! 4. Every required param is supplied on every way to a view or operation,
//!    with a type the receiver declares.
//!
//! Each step after the first only runs on a machine without problems so far.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const m = @import("machine.zig");
const json = @import("json.zig");
const load = @import("load.zig");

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

/// An object schema's properties and required names.
const Object = struct {
    properties: ObjectMap = .empty,
    required: []const []const u8 = &.{},
};

/// Something that may supply a param: a schema (of a payload field or of a
/// param of the sending view) or a constant.
const Source = struct {
    what: []const u8,
    kind: enum { schema, constant },
    value: Value,
};

const Names = std.array_hash_map.String(void);
const Sources = std.array_hash_map.String(std.ArrayList(Source));

/// JSON types as bits, in the order of `type_names`.
const Types = u8;
const type_names = [_][]const u8{ "null", "boolean", "integer", "number", "string", "array", "object" };
const exclusive = "a detached operation can't continue with a blocking or detached one";

const integer_bit: Types = 1 << 2;
const number_bit: Types = 1 << 3;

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

    // ---- 1. variables and dropped params ----

    fn scopes(c: *Checker) Allocator.Error!void {
        const mc = c.machine;
        // A global action may read and drop what at least one global view declares.
        var global_params: std.ArrayList([]const u8) = .empty;
        for (mc.views) |v| if (v.global) if (v.params) |p| try global_params.appendSlice(c.arena, p.properties);
        for (mc.global) |a| try c.actionScope(try c.print("$.global.{s}", .{c.actionName(a)}), a, global_params.items);

        for (mc.views) |v| {
            const declared: []const []const u8 = if (v.params) |p| p.properties else &.{};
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
        const mc = c.machine;
        const views = child(c.doc, "views");
        const none: Names = .empty;

        for (mc.views) |v| {
            const view_value: Value = views.object.get(v.name) orelse .null;
            const view_params = c.object(field(view_value, "params"));
            for (try c.actionsOf(v)) |sent| {
                const a = sent.action;
                const name = c.actionName(a);
                const spec: Value = if (sent.global)
                    child(c.doc, "global").object.get(name) orelse .null
                else
                    child(view_value, "actions").object.get(name) orelse .null;
                const payload = c.object(field(spec, "payload"));
                const constants = child(spec, "params").object;

                var always: Names = .empty;
                for (payload.required) |r| try always.put(c.arena, r, {});
                var supplied: Names = try always.clone(c.arena);
                for (view_params.required) |r| if (!contains(a.drop, r)) try supplied.put(c.arena, r, {});
                for (constants.keys()) |k| try supplied.put(c.arena, k, {});

                // A payload field overrides a constant, which overrides a param of the view.
                var sources: Sources = .empty;
                for (view_params.properties.keys(), view_params.properties.values()) |param, schema| {
                    if (contains(a.drop, param) or constants.contains(param) or always.contains(param)) continue;
                    try c.addSource(&sources, param, .{
                        .what = try c.print("the param \"{s}\" of {s}", .{ param, v.name }),
                        .kind = .schema,
                        .value = schema,
                    });
                }
                for (constants.keys(), constants.values()) |param, value| {
                    if (always.contains(param)) continue;
                    try c.addSource(&sources, param, .{
                        .what = try c.print("the constant {f}", .{std.json.fmt(value, .{})}),
                        .kind = .constant,
                        .value = value,
                    });
                }
                for (payload.properties.keys(), payload.properties.values()) |param, schema| {
                    try c.addSource(&sources, param, .{
                        .what = try c.print("the payload field \"{s}\"", .{param}),
                        .kind = .schema,
                        .value = schema,
                    });
                }

                const where = if (sent.global)
                    try c.print("$.global.{s} (sent in {s})", .{ name, v.name })
                else
                    try c.print("$.views.{s}.actions.{s}", .{ v.name, name });
                const start: []const m.Target = if (a.then) |t| &.{ a.do, t } else &.{a.do};
                try c.walk(where, start, &supplied, &sources);
            }
        }
        try c.walk("$.start", &.{mc.start}, &none, null);
        for (mc.views) |v| if (v.requires) |r|
            try c.walk(try c.print("$.views.{s}.requires.otherwise", .{v.name}), &.{r.otherwise}, &none, null);
        for (mc.tasks) |t|
            try c.walk(try c.print("$.tasks.{s}", .{t.name}), &.{.{ .operation = t.operation }}, &none, null);
    }

    fn addSource(c: *Checker, sources: *Sources, param: []const u8, source: Source) Allocator.Error!void {
        const entry = try sources.getOrPut(c.arena, param);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(c.arena, source);
    }

    /// Follows every way from `start` and checks each view and operation on it
    /// against what the sender supplies.
    fn walk(
        c: *Checker,
        where: []const u8,
        start: []const m.Target,
        supplied: *const Names,
        sources: ?*const Sources,
    ) Allocator.Error!void {
        const seen = try c.arena.alloc(bool, c.nodeCount());
        @memset(seen, false);
        var todo: std.ArrayList(m.Target) = .empty;
        try todo.appendSlice(c.arena, start);
        while (todo.pop()) |t| {
            const n = c.id(t) orelse continue;
            if (seen[n]) continue;
            seen[n] = true;
            const name, const section = switch (c.node(n)) {
                .route => {
                    try c.successors(n, &todo);
                    continue;
                },
                .view => |v| .{ v.name, "views" },
                .operation => |op| .{ op.name, "operations" },
            };
            const receiver = c.object(field(child(c.doc, section).object.get(name) orelse .null, "params"));

            var missing: std.ArrayList([]const u8) = .empty;
            for (receiver.required) |r| if (!supplied.contains(r)) try missing.append(c.arena, r);
            if (missing.items.len != 0) try c.fail("reaches {s} without its required params: {s}", .{
                name, try std.mem.join(c.arena, ", ", missing.items),
            }, where);

            if (sources) |all| for (receiver.properties.keys(), receiver.properties.values()) |param, schema| {
                const list = all.get(param) orelse continue;
                for (list.items) |source| if (try c.mismatch(source, schema)) |problem|
                    try c.fail(
                        "{s} doesn't fit the param \"{s}\" of {s} ({s})",
                        .{ source.what, param, name, problem },
                        where,
                    );
            };
            if (c.node(n) == .operation) try c.successors(n, &todo);
        }
    }

    /// Why a source doesn't fit the receiver's schema, or null. A constant
    /// must match the schema; a schema must not admit a type the receiver
    /// refuses. Where either schema doesn't name its types, only the runtime
    /// can tell.
    fn mismatch(c: *Checker, source: Source, schema: Value) Allocator.Error!?[]const u8 {
        switch (source.kind) {
            .constant => {
                var problems: json.Problems = .{ .arena = c.arena };
                try json.validate(&problems, schema, source.value, c.doc, "param");
                if (problems.ok()) return null;
                const first = problems.list.items[0];
                const colon = std.mem.indexOf(u8, first, ": ") orelse return first;
                return first[colon + 2 ..];
            },
            .schema => {
                const accepts = c.types(schema) orelse return null;
                const offers = c.types(source.value) orelse return null;
                if (offers & ~accepts == 0) return null;
                return try c.print("expected {s}, may be {s}", .{
                    try c.typeList(accepts), try c.typeList(offers & ~accepts),
                });
            },
        }
    }

    /// The JSON types a schema accepts, or null if it doesn't say (no `type`,
    /// `const` or `enum`, or an `anyOf` with a schema that doesn't).
    fn types(c: *Checker, schema: Value) ?Types {
        if (schema != .object) return null;
        if (c.keyword(schema, "anyOf")) |list| if (list == .array) {
            var set: Types = 0;
            for (list.array.items) |s| set |= c.types(s) orelse return null;
            return set;
        };
        if (c.keyword(schema, "const")) |v| return typeOf(v);
        if (c.keyword(schema, "enum")) |e| if (e == .array) {
            var set: Types = 0;
            for (e.array.items) |item| set |= typeOf(item);
            return set;
        };
        const t = c.keyword(schema, "type") orelse return null;
        var set: Types = 0;
        switch (t) {
            .string => |s| set |= typeNamed(s),
            .array => |list| for (list.items) |item| {
                if (item == .string) set |= typeNamed(item.string);
            },
            else => return null,
        }
        if (set & number_bit != 0) set |= integer_bit;
        return set;
    }

    /// "integer" isn't named next to "number", which includes it.
    fn typeList(c: *Checker, set: Types) Allocator.Error![]const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        for (type_names, 0..) |name, i| {
            const bit = @as(Types, 1) << @intCast(i);
            if (set & bit == 0) continue;
            if (bit == integer_bit and set & number_bit != 0) continue;
            try names.append(c.arena, name);
        }
        return std.mem.join(c.arena, " or ", names.items);
    }

    /// A keyword of `schema`, or of the schema its `$ref` points at.
    fn keyword(c: *Checker, schema: Value, key: []const u8) ?Value {
        var cur = schema;
        for (0..32) |_| {
            if (cur != .object) return null;
            if (cur.object.get(key)) |v| return v;
            const ref = cur.object.get("$ref") orelse return null;
            if (ref != .string) return null;
            cur = load.lookupRef(c.doc, ref.string) orelse return null;
        }
        return null;
    }

    /// The properties and required names of a `params` or `payload` schema; none if there is no schema.
    fn object(c: *Checker, schema: ?Value) Object {
        const s = schema orelse return .{};
        var result: Object = .{};
        if (c.keyword(s, "properties")) |p| if (p == .object) {
            result.properties = p.object;
        };
        if (c.keyword(s, "required")) |r| if (r == .array) {
            // Loading already made the list in the tables; this one keeps the checker independent of them.
            var names: std.ArrayList([]const u8) = .empty;
            for (r.array.items) |item| if (item == .string) {
                names.append(c.arena, item.string) catch return result;
            };
            result.required = names.items;
        };
        return result;
    }
};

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

fn typeNamed(name: []const u8) Types {
    for (type_names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @as(Types, 1) << @intCast(i);
    return 0;
}

fn typeOf(v: Value) Types {
    return switch (v) {
        .null => 1 << 0,
        .bool => 1 << 1,
        .integer => integer_bit,
        // A number without a fractional part is an integer, however it is written.
        .float, .number_string => if (json.number(v)) |x|
            (if (std.math.isFinite(x) and @floor(x) == x) integer_bit else number_bit)
        else
            number_bit,
        .string => 1 << 4,
        .array => 1 << 5,
        .object => 1 << 6,
    };
}

/// Is the variable at `path` declared in the type `state`, the live state's?
/// A dictionary has every key, and `any` every path.
fn statePathExists(types: []const m.TypeDef, state: m.Index, path: []const []const u8) bool {
    var cur: m.Type = .{ .named = state };
    for (path) |key| {
        while (cur == .optional) cur = cur.optional.*;
        switch (cur) {
            .any => return true,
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
    const any: m.Type = .any;
    const repo: m.Type = .{ .named = 1 };
    const types = [_]m.TypeDef{
        .{ .name = "State", .body = .{ .@"struct" = &.{
            .{ .name = "repo", .type = .{ .optional = &repo } },
            .{ .name = "any", .type = .any },
            .{ .name = "dict", .type = .{ .dict = &any } },
            .{ .name = "n", .type = .int },
        } } },
        .{ .name = "Repo", .body = .{ .@"struct" = &.{.{ .name = "path", .type = bytes }} } },
    };
    const expect = std.testing.expect;
    try expect(statePathExists(&types, 0, &.{ "repo", "path" }));
    try expect(!statePathExists(&types, 0, &.{ "repo", "name" }));
    try expect(statePathExists(&types, 0, &.{ "any", "thing", "deeper" }));
    try expect(statePathExists(&types, 0, &.{ "dict", "thing", "deeper" }));
    try expect(!statePathExists(&types, 0, &.{ "n", "x" }));
    try expect(!statePathExists(&types, 0, &.{"missing"}));
}
