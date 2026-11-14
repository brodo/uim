//! The checks of a machine that Zig's compiler doesn't make
//! (uim/docs/ui-machine-format.md, section 9). They run at compile time on
//! the machine as its author wrote it and on its tables. `problem` returns
//! the first one, with where it is and what is wrong; `Compiled` makes it a
//! compile error:
//!
//! 1. The parts fit: names are defined once, the conditions the machine
//!    names exist, forms are those of the state, `then` follows an
//!    operation, a view can be left, and a `requires` leads to a view.
//! 2. Every view, route and operation can be reached from `start` or a task.
//! 3. A detached operation doesn't continue with a blocking or detached one,
//!    and its error routes don't close a view.
//! 4. Every required param is supplied on every way to a view or operation,
//!    and an action only clears params its view declares.

const std = @import("std");
const def = @import("def.zig");
const m = @import("machine.zig");

/// The errors the runtime and the host raise themselves. They carry no data.
pub const own_errors = [_][]const u8{ "Internal", "Busy", "Superseded", "Cancelled" };

/// The first problem of the machine `d`, whose tables are `tables`, whose
/// context is the struct `Context` and whose forms are `form_names`; null if
/// it has none.
pub fn problem(
    comptime d: def.Machine,
    comptime tables: *const m.Tables,
    comptime Context: type,
    comptime form_names: []const []const u8,
) ?[]const u8 {
    const c: Checker(Context) = .{ .d = d, .t = tables };
    if (c.parts(form_names)) |p| return p;
    if (c.reachability()) |p| return p;
    if (c.detached()) |p| return p;
    return c.params();
}

fn say(comptime at: []const u8, comptime fmt: []const u8, comptime args: anytype) []const u8 {
    return at ++ ": " ++ std.fmt.comptimePrint(fmt, args);
}

fn Checker(comptime Context: type) type {
    return struct {
        const Self = @This();
        const context_names = @typeInfo(Context).@"struct".field_names;
        /// A set of the names of `Context`: bit `i` is its field `i`.
        const Names = @Int(.unsigned, @max(1, context_names.len));

        d: def.Machine,
        t: *const m.Tables,

        // ---- 1. the parts ----

        fn parts(comptime c: Self, comptime form_names: []const []const u8) ?[]const u8 {
            const d = c.d;
            if (d.views.len == 0) return say("views", "a machine needs a view", .{});
            if (@typeInfo(d.state) != .@"struct") return say("state", "the live state must be a struct", .{});

            var names: []const []const u8 = &.{};
            for (.{ "views", "routes", "operations" }) |kind| for (@field(d, kind)) |item| {
                if (contains(names, @tagName(item.name))) return say(kind ++ "." ++ @tagName(item.name), "the name is already defined", .{});
                names = names ++ .{@tagName(item.name)};
            };
            var tasks: []const []const u8 = &.{};
            for (d.tasks) |task| {
                if (contains(names, @tagName(task.name)) or contains(tasks, @tagName(task.name)))
                    return say("tasks." ++ @tagName(task.name), "the name is already defined", .{});
                tasks = tasks ++ .{@tagName(task.name)};
                if (c.condition("tasks." ++ @tagName(task.name), task.when)) |p| return p;
            }
            if (unique("error_data", d.error_data)) |p| return p;
            if (unique("notifications", d.notifications)) |p| return p;
            if (unique("forms", d.forms)) |p| return p;
            for (d.error_data) |e| if (contains(&own_errors, @tagName(e.name)))
                return say("error_data." ++ @tagName(e.name), "the runtime raises this error itself, without data", .{});
            for (d.forms) |f| {
                if (!contains(form_names, @tagName(f.name)))
                    return say("forms." ++ @tagName(f.name), "the form is not a field of the state's forms", .{});
                if (@typeInfo(f.type) != .@"struct") return say("forms." ++ @tagName(f.name), "the fields of a form are a struct", .{});
            }

            if (c.actions("global", d.global, false, true)) |p| return p;
            for (d.views) |v| {
                const at = "views." ++ @tagName(v.name);
                if (v.kind != .main and v.actions.len == 0 and !(v.global and d.global.len != 0))
                    return say(at, "a view that is not a main view needs an action, so it can be left", .{});
                for (.{ v.params, v.view_model }) |T| if (T) |S| {
                    if (@typeInfo(S) != .@"struct") return say(at, "{s} must be a struct", .{@typeName(S)});
                };
                if (unique(at ++ ".lists", v.lists)) |p| return p;
                if (c.actions(at, v.actions, v.form != null, false)) |p| return p;
                if (v.requires) |r| {
                    if (c.condition(at ++ ".requires", r.holds)) |p| return p;
                    const leads_to_view = r.otherwise.where == .name and !r.otherwise.replaces and
                        contains(namesOf(d.views), @tagName(r.otherwise.name.?));
                    const leaves = r.otherwise.where == .back or r.otherwise.where == .home;
                    if (!leads_to_view and !(leaves and v.kind != .main)) return say(
                        at ++ ".requires",
                        "\"otherwise\" must be a view{s}",
                        .{if (v.kind == .main) "" else ", .back or .home"},
                    );
                }
            }
            for (d.routes) |r| for (r.cases, 0..) |case, i| {
                if (c.condition(std.fmt.comptimePrint("routes.{s}.cases[{d}]", .{ @tagName(r.name), i }), case.when)) |p| return p;
            };
            for (d.operations) |o| {
                if (o.params) |P| if (@typeInfo(P) != .@"struct")
                    return say("operations." ++ @tagName(o.name), "{s} must be a struct", .{@typeName(P)});
            }
            return null;
        }

        fn actions(
            comptime c: Self,
            comptime at: []const u8,
            comptime list: []const def.Action,
            comptime has_form: bool,
            comptime global: bool,
        ) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (list) |a| {
                const here = at ++ ".actions." ++ @tagName(a.name);
                if (contains(names, @tagName(a.name))) return say(here, "the action is already defined", .{});
                names = names ++ .{@tagName(a.name)};
                if (c.condition(here, a.when)) |p| return p;
                if (a.payload) |P| if (@typeInfo(P) != .@"struct") return say(here, "a payload is a struct", .{});
                if (a.valid_form and global) return say(here, "\"valid_form\" is used on a global action", .{});
                if (a.valid_form and !has_form) return say(here, "\"valid_form\" is used on a view without a form", .{});
                const runs_operation = a.do.where == .name and contains(namesOf(c.d.operations), @tagName(a.do.name.?));
                if (a.then != null and !runs_operation)
                    return say(here, "\"then\" needs a \"do\" that is an operation", .{});
            }
            return null;
        }

        fn condition(comptime c: Self, comptime at: []const u8, comptime name: ?def.Name) ?[]const u8 {
            const n = @tagName(name orelse return null);
            if (!@hasDecl(c.d.conditions, n)) return say(at, "the conditions have no \"{s}\"", .{n});
            return null;
        }

        fn unique(comptime at: []const u8, comptime items: []const def.Typed) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (items) |item| {
                if (contains(names, @tagName(item.name))) return say(at ++ "." ++ @tagName(item.name), "the name is already defined", .{});
                names = names ++ .{@tagName(item.name)};
            }
            return null;
        }

        // ---- nodes: the views, then the routes, then the operations ----

        fn nodeCount(comptime c: Self) usize {
            return c.t.views.len + c.t.routes.len + c.t.operations.len;
        }

        /// The node a target leads to; null for `back`, `home`, `stay` and `quit`.
        fn id(comptime c: Self, comptime target: m.Target) ?usize {
            return switch (target) {
                .view => |i| i,
                .route => |i| c.t.views.len + i,
                .operation => |i| c.t.views.len + c.t.routes.len + i,
                .replace => |inner| c.id(inner.*),
                .back, .home, .stay, .quit => null,
            };
        }

        fn nodeName(comptime c: Self, comptime n: usize) []const u8 {
            const views = c.t.views.len;
            const routes = c.t.routes.len;
            if (n < views) return "views." ++ c.t.views[n].name;
            if (n < views + routes) return "routes." ++ c.t.routes[n - views].name;
            return "operations." ++ c.t.operations[n - views - routes].name;
        }

        /// Is the global action `g` one that `view` doesn't define itself?
        fn inherits(comptime view: m.View, comptime g: m.Action) bool {
            if (!view.global) return false;
            for (view.actions) |own| if (own.action == g.action) return false;
            return true;
        }

        /// Where the node `n` can lead to.
        fn successors(comptime c: Self, comptime n: usize) []const m.Target {
            const views = c.t.views.len;
            const routes = c.t.routes.len;
            var out: []const m.Target = &.{};
            if (n < views) {
                const v = c.t.views[n];
                for (c.t.global) |g| if (inherits(v, g)) {
                    out = out ++ .{g.do};
                    if (g.then) |then| out = out ++ .{then};
                };
                for (v.actions) |a| {
                    out = out ++ .{a.do};
                    if (a.then) |then| out = out ++ .{then};
                }
                if (v.requires) |otherwise| out = out ++ .{otherwise};
            } else if (n < views + routes) {
                const r = c.t.routes[n - views];
                out = out ++ r.cases ++ .{r.otherwise};
            } else {
                const op = c.t.operations[n - views - routes];
                out = out ++ .{op.then};
                for (op.errors) |e| out = out ++ .{e.target};
                for (c.t.errors) |e| out = out ++ .{e.target};
            }
            return out;
        }

        // ---- 2. reachability ----

        fn reachability(comptime c: Self) ?[]const u8 {
            var seen: [c.nodeCount()]bool = @splat(false);
            var todo: []const m.Target = &.{c.t.start};
            for (c.t.tasks) |task| todo = todo ++ .{m.Target{ .operation = task.operation }};
            while (todo.len != 0) {
                const next = todo[todo.len - 1];
                todo = todo[0 .. todo.len - 1];
                const n = c.id(next) orelse continue;
                if (seen[n]) continue;
                seen[n] = true;
                todo = todo ++ c.successors(n);
            }
            for (seen, 0..) |reached, n| if (!reached)
                return say(c.nodeName(n), "can't be reached from \"start\" or a task", .{});
            return null;
        }

        // ---- 3. detached operations ----

        /// Can resolving `target` start a blocking or detached operation
        /// before it shows a view? A route may take any case, and a
        /// concurrent operation continues with its `then` at once.
        fn reachesExclusive(
            comptime c: Self,
            comptime target: m.Target,
            comptime then_override: ?m.Target,
            comptime seen: []bool,
        ) bool {
            const n = c.id(target) orelse return false;
            if (seen[n]) return false;
            seen[n] = true;
            const views = c.t.views.len;
            const routes = c.t.routes.len;
            if (n < views) return false;
            if (n < views + routes) {
                const r = c.t.routes[n - views];
                for (r.cases) |case| if (c.reachesExclusive(case, then_override, seen)) return true;
                return c.reachesExclusive(r.otherwise, then_override, seen);
            }
            const op = c.t.operations[n - views - routes];
            if (op.mode != .concurrent) return true;
            return c.reachesExclusive(then_override orelse op.then, null, seen);
        }

        fn startsExclusive(comptime c: Self, comptime target: m.Target) bool {
            var seen: [c.nodeCount()]bool = @splat(false);
            return c.reachesExclusive(target, null, &seen);
        }

        fn closes(comptime target: m.Target) bool {
            return target == .back or target == .home or target == .replace;
        }

        const exclusive = "the \"then\" of a detached operation can't start a blocking or detached one";

        /// A detached operation holds the slot, and the view it started in
        /// may be gone when it ends.
        fn detached(comptime c: Self) ?[]const u8 {
            var any = false;
            for (c.t.operations) |op| {
                if (op.mode != .detached) continue;
                any = true;
                if (c.startsExclusive(op.then)) return say("operations." ++ op.name, exclusive, .{});
                for (op.errors) |e| if (closes(e.target)) return say(
                    "operations." ++ op.name ++ ".errors." ++ (if (e.@"error") |i| c.t.error_names[i] else "any"),
                    "the error route of a detached operation can't close a view",
                    .{},
                );
            }
            if (!any) return null;
            for (c.t.errors) |e| if (closes(e.target)) return say(
                "errors." ++ (if (e.@"error") |i| c.t.error_names[i] else "any"),
                "detached operations use this route, so it can't close a view",
                .{},
            );
            for (c.t.global) |a| {
                if (c.detachedThen("global.actions." ++ c.t.action_names[a.action], a)) |p| return p;
            }
            for (c.t.views) |v| for (v.actions) |a| {
                if (c.detachedThen("views." ++ v.name ++ ".actions." ++ c.t.action_names[a.action], a)) |p| return p;
            };
            return null;
        }

        fn detachedThen(comptime c: Self, comptime at: []const u8, comptime a: m.Action) ?[]const u8 {
            const then = a.then orelse return null;
            if (a.do != .operation or c.t.operations[a.do.operation].mode != .detached) return null;
            if (c.startsExclusive(then)) return say(at, exclusive, .{});
            return null;
        }

        // ---- 4. params ----

        fn bit(comptime name: []const u8) Names {
            for (context_names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return @as(Names, 1) << i;
            unreachable; // the context has every param and payload field
        }

        /// The fields of the struct `T`: all of them, or those that aren't `?T`.
        fn fields(comptime T: ?type, comptime which: enum { all, required }) Names {
            var out: Names = 0;
            const S = T orelse return out;
            const s = @typeInfo(S).@"struct";
            for (s.field_names, s.field_types) |name, F| {
                if (which == .all or @typeInfo(F) != .optional) out |= bit(name);
            }
            return out;
        }

        fn params(comptime c: Self) ?[]const u8 {
            const d = c.d;
            var view_required: [d.views.len]Names = undefined;
            for (&view_required, d.views) |*r, v| r.* = fields(v.params, .required);
            var op_required: [d.operations.len]Names = undefined;
            for (&op_required, d.operations) |*r, o| r.* = fields(o.params, .required);
            const required = view_required ++ @as([d.routes.len]Names, @splat(0)) ++ op_required;

            // A global action may clear what at least one global view declares.
            var global_declared: Names = 0;
            for (d.views) |v| if (v.global) {
                global_declared |= fields(v.params, .all);
            };
            for (d.global) |a| {
                if (clearsDeclared("global.actions." ++ @tagName(a.name), a, global_declared)) |p| return p;
            }

            for (d.views, c.t.views, 0..) |v, tv, vi| {
                for (d.global, c.t.global) |a, ta| if (inherits(tv, ta)) {
                    const at = "global.actions." ++ @tagName(a.name) ++ " (sent in " ++ @tagName(v.name) ++ ")";
                    if (c.walk(at, ta, supplied(a, view_required[vi]), &required)) |p| return p;
                };
                for (v.actions, tv.actions) |a, ta| {
                    const at = "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name);
                    if (clearsDeclared(at, a, fields(v.params, .all))) |p| return p;
                    if (c.walk(at, ta, supplied(a, view_required[vi]), &required)) |p| return p;
                }
                if (tv.requires) |otherwise| {
                    if (c.follow("views." ++ @tagName(v.name) ++ ".requires", &.{otherwise}, 0, &required)) |p| return p;
                }
            }
            if (c.follow("start", &.{c.t.start}, 0, &required)) |p| return p;
            for (c.t.tasks) |task| {
                const first: []const m.Target = &.{.{ .operation = task.operation }};
                if (c.follow("tasks." ++ task.name, first, 0, &required)) |p| return p;
            }
            return null;
        }

        fn clearsDeclared(comptime at: []const u8, comptime a: def.Action, comptime declared: Names) ?[]const u8 {
            const constants = a.params orelse return null;
            for (constants.names()) |name| if (constants.clears(name) and declared & bit(name) == 0)
                return say(at, "clears \"{s}\", which is not a declared param of the view", .{name});
            return null;
        }

        /// What the action `a` supplies when it is sent in a view that
        /// requires `view_required`: those without the ones it clears, its
        /// constants, and the fields its payload always has.
        fn supplied(comptime a: def.Action, comptime view_required: Names) Names {
            var out = view_required;
            if (a.params) |constants| for (constants.names()) |name| {
                if (constants.clears(name)) out &= ~bit(name) else out |= bit(name);
            };
            return out | fields(a.payload, .required);
        }

        fn walk(
            comptime c: Self,
            comptime at: []const u8,
            comptime a: m.Action,
            comptime given: Names,
            comptime required: []const Names,
        ) ?[]const u8 {
            const first: []const m.Target = if (a.then) |then| &.{ a.do, then } else &.{a.do};
            return c.follow(at, first, given, required);
        }

        /// Follows every way from `first` and checks each view and operation
        /// on it against what the sender supplies. A way ends at a view.
        fn follow(
            comptime c: Self,
            comptime at: []const u8,
            comptime first: []const m.Target,
            comptime given: Names,
            comptime required: []const Names,
        ) ?[]const u8 {
            var seen: [c.nodeCount()]bool = @splat(false);
            var todo = first;
            while (todo.len != 0) {
                const next = todo[todo.len - 1];
                todo = todo[0 .. todo.len - 1];
                const n = c.id(next) orelse continue;
                if (seen[n]) continue;
                seen[n] = true;
                const missing = required[n] & ~given;
                if (missing != 0) {
                    var list: []const u8 = "";
                    for (context_names, 0..) |name, i| if (missing >> i & 1 != 0) {
                        list = list ++ (if (list.len == 0) "" else ", ") ++ name;
                    };
                    const name = c.nodeName(n);
                    return say(at, "reaches {s} without its required params: {s}", .{
                        name[std.mem.indexOfScalar(u8, name, '.').? + 1 ..], list,
                    });
                }
                if (n >= c.t.views.len) todo = todo ++ c.successors(n);
            }
            return null;
        }
    };
}

fn contains(comptime names: []const []const u8, comptime name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn namesOf(comptime items: anytype) []const []const u8 {
    var out: []const []const u8 = &.{};
    for (items) |item| out = out ++ .{@tagName(item.name)};
    return out;
}
