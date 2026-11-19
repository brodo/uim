//! The checks of a machine that Zig's compiler doesn't make
//! (uim/docs/ui-machine-format.md, section 9). They run at compile time on
//! the machine as its author wrote it and on its tables. `problem` returns
//! the first one, with where it is and what is wrong; `Compiled` makes it a
//! compile error:
//!
//! 0. The projections are declared once, each of a param the machine
//!    declares, with an answer of few values. The conditions are declared
//!    once, each with a function in `holds` that returns `bool`, or
//!    `def.Holds(why)` for one that names its reasons in an exhaustive enum
//!    with a value, and takes a parameter per variable it reads, of the
//!    variable's type or `?` of it, and each variable is one the machine has.
//! 1. The parts fit: names are defined once, an action has one payload type,
//!    the conditions the machine names exist and read only what their place
//!    has, as their functions take it there, one that names its reasons takes
//!    as a `?T` a param the view of its action holds as one, and as a `?A`
//!    the answer of a projection of one, the fields of a form may each be
//!    left out, `then` follows an operation, a view can be left, a
//!    `requires` leads to a view, what a call keeps is a struct whose every
//!    field has a default, a turn is named once and an effect takes one the
//!    machine names, an operation lists only effects the machine has,
//!    some operation lists every effect, and a source posts kinds the machine
//!    declares and starts tasks it has, none of them another source's too,
//!    and has many runs only with a type of request.
//! 2. Every view, route and operation can be reached from `start` or a task.
//! 3. A detached operation doesn't continue with a blocking or detached one,
//!    and its error routes don't close a view.
//! 4. Every required param is supplied on every way to a view or operation:
//!    by the sender, or by a constant of a case or the `otherwise` of a route
//!    on the way.
//! 5. The texts are text (`texts`): each declaration of the machine's `texts`
//!    is a constant `[]const u8` or string literal, and the `text` of an enum
//!    among the types that cross is `fn (E) []const u8`; every text is UTF-8
//!    without a zero byte.
//! 6. The labels of a form are text (`labels`): the `label` a fields type
//!    declares is `fn (std.meta.FieldEnum(F)) []const u8`, and it labels
//!    every field with a text that is not empty.
//!
//! `reaching` finds, by following targets the same way, which actions can
//! lead to each operation. `appCore` says which hook an app core lacks for
//! a machine, such as `step` for a machine with effects, and which reading
//! hook takes a pointer it can write through. `everySource` says what keeps
//! `uim.host.every` from running a source.

const std = @import("std");
const def = @import("def.zig");
const m = @import("machine.zig");

/// The errors the runtime and the host raise themselves. They carry no data.
pub const own_errors = [_][]const u8{ "Internal", "Busy", "Superseded", "Cancelled" };

/// What the app core's `step` answers with beside the request of an effect.
const step_answers = [_][]const u8{ "done", "fail" };

/// What an app core of the type `T` lacks for the compiled machine `M`, or
/// null: the hooks `Runtime(M).App.of` needs. `state` always; `prepare` if an
/// operation has a request type; `step` if the machine has effects;
/// `viewModel` if a view has a view model type; `validate` if it has forms;
/// `subject` if an operation has a subject; `sources` if a source has a
/// type of request; `whyNot` if a condition names its reasons; and `project`
/// if the machine declares projections. A reading hook
/// (`reading_hooks`) whose first parameter is a pointer it can write through
/// is refused too.
pub fn appCore(comptime T: type, comptime M: type) ?[]const u8 {
    const name = @typeName(T);
    if (!@hasDecl(T, "state")) return name ++ " has no `state` hook";
    if (!@hasDecl(T, "prepare") and !allVoid(M.OpRequest))
        return name ++ " has no `prepare` hook for the requests of the machine's operations";
    if (!@hasDecl(T, "step") and M.definition.effects.len != 0)
        return name ++ " has no `step` hook for the machine's effects";
    if (!@hasDecl(T, "viewModel") and !allVoid(M.ViewModel))
        return name ++ " has no `viewModel` hook for the machine's view models";
    if (!@hasDecl(T, "validate") and @typeInfo(M.Fields).@"union".field_names.len != 0)
        return name ++ " has no `validate` hook for the machine's forms";
    if (!@hasDecl(T, "subject")) for (M.definition.operations) |o| {
        if (o.subject) return name ++ " has no `subject` hook for " ++ @tagName(o.name);
    };
    if (!@hasDecl(T, "sources")) for (M.definition.sources) |s| {
        if (s.request != null) return name ++ " has no `sources` hook for the requests of " ++ @tagName(s.name);
    };
    if (!@hasDecl(T, "whyNot")) for (M.definition.conditions) |c| {
        if (c.why != null) return name ++ " has no `whyNot` hook for the reasons of " ++ @tagName(c.name);
    };
    if (!@hasDecl(T, "project") and M.definition.projections.len != 0)
        return name ++ " has no `project` hook for the machine's projections";
    for (reading_hooks) |hook| {
        if (!@hasDecl(T, hook)) continue;
        const info = @typeInfo(@TypeOf(@field(T, hook)));
        if (info != .@"fn" or info.@"fn".param_types.len == 0) continue;
        const First = info.@"fn".param_types[0] orelse continue;
        const writes = switch (@typeInfo(First)) {
            .pointer => |p| !p.attrs.@"const",
            else => false,
        };
        if (writes) return name ++ "." ++ hook ++ " must take *const " ++ name ++ ": it only reads";
    }
    return null;
}

/// The hooks that only read the model. The runtime calls them on a
/// `*const` app core, so they take `*const T` or `T` by value.
const reading_hooks = [_][]const u8{
    "state", "prepare", "viewModel", "validate", "doing", "slice", "subject", "sources", "whyNot", "project",
};

/// What keeps `uim.host.every` from running the source `name` of the
/// machine `d`, or null: its request is `def.Every`, and it posts one kind,
/// whose data is nothing or a `def.Instant`, or starts one task, and names
/// nothing else.
pub fn everySource(comptime d: def.Machine, comptime name: []const u8) ?[]const u8 {
    const s = for (d.sources) |s| {
        if (std.mem.eql(u8, @tagName(s.name), name)) break s;
    } else return say("sources", "the machine has no source {s}", .{name});
    const at = "sources." ++ name;
    const every = "uim.host.every runs a source ";
    if (s.request != def.Every) return say(at, every ++ "whose request is uim.Every, not {s}", .{
        if (s.request) |R| @typeName(R) else "none",
    });
    if (s.posts.len + s.starts.len != 1) return say(
        at,
        every ++ "that posts one kind or starts one task, but it posts {d} and starts {d}",
        .{ s.posts.len, s.starts.len },
    );
    if (s.posts.len == 1) {
        const kind = @tagName(s.posts[0]);
        const T = for (d.notifications) |n| {
            if (std.mem.eql(u8, @tagName(n.name), kind)) break n.type;
        } else return null; // `problem` refuses the kind
        const nothing = T == void or (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".field_names.len == 0);
        if (!nothing and T != def.Instant) return say(at, every ++ "that posts a kind that carries nothing or a " ++
            "uim.Instant, but {s} carries a {s}", .{
            kind,
            @typeName(T),
        });
    }
    return null;
}

/// Whether `R` is a union `def.Holds` makes: what the function of a
/// condition that names its reasons returns.
fn isHolds(comptime R: type) bool {
    if (@typeInfo(R) != .@"union" or !@hasDecl(R, "Reason")) return false;
    return @TypeOf(R.Reason) == type and R == def.Holds(R.Reason);
}

/// How many values `T` has, if it has few enough to try each: a `bool`, an
/// exhaustive enum, or an optional of one of them. Null for any other type.
pub fn valueCount(comptime T: type) ?usize {
    return switch (@typeInfo(T)) {
        .bool => 2,
        .@"enum" => |e| if (e.mode == .exhaustive) e.field_names.len else null,
        .optional => |o| if (valueCount(o.child)) |n| n + 1 else null,
        else => null,
    };
}

/// Whether every case of the tagged union `U` is `void`.
fn allVoid(comptime U: type) bool {
    for (@typeInfo(U).@"union".field_types) |Case| if (Case != void) return false;
    return true;
}

/// The types of the compiled machine a condition's variables have.
pub const Types = struct {
    View: type,
    ViewParams: type,
    Context: type,
    Payload: type,
    ErrorInfo: type,
};

/// The first problem of the machine `d`, whose tables are `tables` and whose
/// compiled types are `types`; null if it has none.
pub fn problem(comptime types: Types, comptime d: def.Machine, comptime tables: *const m.Tables) ?[]const u8 {
    const c: Checker(types) = .{ .d = d, .t = tables };
    if (c.declarations()) |p| return p;
    if (c.parts()) |p| return p;
    if (c.reachability()) |p| return p;
    if (c.detached()) |p| return p;
    return c.params();
}

fn say(comptime at: []const u8, comptime fmt: []const u8, comptime args: anytype) []const u8 {
    return at ++ ": " ++ std.fmt.comptimePrint(fmt, args);
}

fn Checker(comptime compiled: Types) type {
    return struct {
        const Self = @This();
        const Context = compiled.Context;
        const context_names = @typeInfo(Context).@"struct".field_names;
        /// A set of the names of `Context`: bit `i` is its field `i`.
        const Names = @Int(.unsigned, @max(1, context_names.len));

        d: def.Machine,
        t: *const m.Tables,

        // ---- 0. the conditions ----

        /// Each condition is declared once, its function is in `holds`,
        /// returns `bool` and takes a parameter per variable it reads, of
        /// the variable's type or `?` of it, and each variable is one the
        /// machine has. What depends on where it stands is checked there
        /// (`condition`).
        fn declarations(comptime c: Self) ?[]const u8 {
            const d = c.d;
            if (c.projections()) |p| return p;
            var names: []const []const u8 = &.{};
            for (d.conditions) |cond| {
                const name = @tagName(cond.name);
                const at = "conditions." ++ name;
                if (contains(names, name)) return say(at, "the name is already defined", .{});
                names = names ++ .{name};
                if (!@hasDecl(d.holds, name)) return say(at, "holds has no function \"{s}\"", .{name});
                const F = @TypeOf(@field(d.holds, name));
                const info = switch (@typeInfo(F)) {
                    .@"fn" => |info| info,
                    else => return say(at, "holds.{s} is a {s}, not a function", .{ name, @typeName(F) }),
                };
                const R = info.return_type orelse void;
                if (cond.why) |Why| {
                    if (reasonsProblem(Why)) |p| return say(at, "its reasons, {s}, {s}", .{ @typeName(Why), p });
                    if (R != def.Holds(Why)) return say(
                        at,
                        "it names its reasons, so its function returns a uim.Holds({s}), not a {s}",
                        .{ @typeName(Why), holdsName(R) },
                    );
                } else if (R != bool) return say(at, "its function returns a {s}, not a bool{s}", .{
                    holdsName(R),
                    if (isHolds(R)) "; a condition whose function says why names its reasons in `why`" else "",
                });
                if (info.param_types.len != cond.reads.len) return say(
                    at,
                    "it reads {d} variable{s}, but its function takes {d} parameter{s}",
                    .{ cond.reads.len, plural(cond.reads.len), info.param_types.len, plural(info.param_types.len) },
                );
                for (cond.reads, info.param_types) |r, P| {
                    if (c.variable(at, r, P)) |p| return p;
                }
            }
            return null;
        }

        /// Each projection is declared once, takes a param the machine
        /// declares, and answers with a type of few values: a `bool`, an
        /// exhaustive enum or an optional of one.
        fn projections(comptime c: Self) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (c.d.projections) |p| {
                const name = @tagName(p.name);
                const at = "projections." ++ name;
                if (contains(names, name)) return say(at, "the name is already defined", .{});
                names = names ++ .{name};
                if (p.of.of != .param) return say(
                    at,
                    "it takes {s}, but a projection takes a param, `.param(.name)`; " ++
                        "one that takes nothing is the live state",
                    .{describe(p.of)},
                );
                if (!@hasField(Context, @tagName(p.of.name.?))) return say(
                    at,
                    "it takes the param \"{s}\", which no view, operation or payload declares",
                    .{@tagName(p.of.name.?)},
                );
                if (valueCount(p.type) == null) return say(
                    at,
                    "its answer, a {s}, has too many values to try; " ++
                        "a projection answers a bool, an exhaustive enum or an optional of one",
                    .{@typeName(p.type)},
                );
            }
            return null;
        }

        /// The projection `name` declares, or null.
        fn projectionNamed(comptime c: Self, comptime name: def.Name) ?def.Projection {
            for (c.d.projections) |p| if (std.mem.eql(u8, @tagName(p.name), @tagName(name))) return p;
            return null;
        }

        /// The problem of the variable `r` a condition reads into a
        /// parameter of the type `P`, null for `anytype`, wherever it stands.
        fn variable(comptime c: Self, comptime at: []const u8, comptime r: def.Read, comptime P: ?type) ?[]const u8 {
            const State = c.d.state;
            const V: type = switch (r.of) {
                .live => {
                    const T = P orelse return null;
                    if (T == State or T == *const State) return null;
                    return say(at, "it reads the live state, but its function takes a {s} there; " ++
                        "it takes a {s} or a *const {s}", .{ nameOf(T), @typeName(State), @typeName(State) });
                },
                .state => fieldAt(State, @tagName(r.name.?)) orelse
                    return say(at, "the live state has no {s}", .{@tagName(r.name.?)}),
                .view => compiled.View,
                .param => if (@hasField(Context, @tagName(r.name.?)))
                    Bare(@FieldType(Context, @tagName(r.name.?)))
                else
                    return say(at, "it reads the param \"{s}\", which no view, operation or payload declares", .{
                        @tagName(r.name.?),
                    }),
                .params => return null, // its type depends on where it stands
                .context => Context,
                .payload => compiled.Payload,
                .@"error" => ?compiled.ErrorInfo,
                .projection => (c.projectionNamed(r.name.?) orelse return say(
                    at,
                    "it reads the projection \"{s}\", which the machine doesn't declare",
                    .{@tagName(r.name.?)},
                )).type,
            };
            const T = P orelse return null;
            if (T == V or (@typeInfo(V) != .optional and T == ?V)) return null;
            return say(at, "it reads {s}, a {s}, but its function takes a {s} there", .{
                describe(r),
                nameOf(V),
                nameOf(T),
            });
        }

        /// What is wrong with `Why` as the reasons of a condition, or null:
        /// they are an exhaustive enum with a value.
        fn reasonsProblem(comptime Why: type) ?[]const u8 {
            const e = switch (@typeInfo(Why)) {
                .@"enum" => |e| e,
                else => return "are not an enum",
            };
            if (e.mode != .exhaustive) return "are not an exhaustive enum: every way it fails is a value";
            if (e.field_names.len == 0) return "have no value: a condition that can fail fails for a reason";
            return null;
        }

        /// The name of a return type in a message: `uim.Holds(Why)` for a
        /// union `def.Holds` makes.
        fn holdsName(comptime R: type) []const u8 {
            return if (isHolds(R)) "uim.Holds(" ++ @typeName(R.Reason) ++ ")" else @typeName(R);
        }

        /// The variable `r` in a message.
        fn describe(comptime r: def.Read) []const u8 {
            return switch (r.of) {
                .live => "the live state",
                .state => "the state " ++ @tagName(r.name.?),
                .param => "the param " ++ @tagName(r.name.?),
                .projection => "the projection " ++ @tagName(r.name.?),
                else => "the " ++ @tagName(r.of),
            };
        }

        /// The name of `T` in a message: the compiled machine's types by
        /// the names a condition knows them by.
        fn nameOf(comptime T: type) []const u8 {
            if (@typeInfo(T) == .optional) return "?" ++ nameOf(@typeInfo(T).optional.child);
            if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) {
                const p = @typeInfo(T).pointer;
                return (if (p.attrs.@"const") "*const " else "*") ++ nameOf(p.child);
            }
            inline for (.{ "View", "ViewParams", "Context", "Payload", "ErrorInfo" }) |name| {
                if (T == @field(compiled, name)) return name;
            }
            return @typeName(T);
        }

        fn plural(n: usize) []const u8 {
            return if (n == 1) "" else "s";
        }

        // ---- 1. the parts ----

        fn parts(comptime c: Self) ?[]const u8 {
            const d = c.d;
            if (d.views.len == 0) return say("views", "a machine needs a view", .{});
            if (@typeInfo(d.state) != .@"struct") return say("state", "the live state must be a struct", .{});
            if (d.settings) |S| if (@typeInfo(S) != .@"struct")
                return say("settings", "the settings are a struct", .{});

            var names: []const []const u8 = &.{};
            for (.{ "views", "routes", "operations" }) |kind| for (@field(d, kind)) |item| {
                if (contains(names, @tagName(item.name)))
                    return say(kind ++ "." ++ @tagName(item.name), "the name is already defined", .{});
                names = names ++ .{@tagName(item.name)};
            };
            var tasks: []const []const u8 = &.{};
            for (d.tasks) |task| {
                if (contains(names, @tagName(task.name)) or contains(tasks, @tagName(task.name)))
                    return say("tasks." ++ @tagName(task.name), "the name is already defined", .{});
                tasks = tasks ++ .{@tagName(task.name)};
                if (c.condition("tasks." ++ @tagName(task.name), task.when, .task, null)) |p| return p;
            }
            if (unique("error_data", d.error_data)) |p| return p;
            if (unique("notifications", d.notifications)) |p| return p;
            if (c.sources()) |p| return p;
            if (unique("forms", d.forms)) |p| return p;
            for (d.error_data) |e| if (contains(&own_errors, @tagName(e.name)))
                return say(
                    "error_data." ++ @tagName(e.name),
                    "the runtime raises this error itself, without data",
                    .{},
                );
            var core: []const []const u8 = &.{};
            for (d.core_errors) |name| {
                const at = "core_errors." ++ @tagName(name);
                if (contains(&own_errors, @tagName(name))) return say(at, "the runtime raises this error itself", .{});
                if (contains(core, @tagName(name))) return say(at, "the error is already listed", .{});
                for (d.other_errors) |other| if (std.mem.eql(u8, @tagName(other), @tagName(name)))
                    return say(at, "the error is also one of other_errors; a core error is declared here alone", .{});
                core = core ++ .{@tagName(name)};
            }
            for (d.forms) |f| {
                const at = "forms." ++ @tagName(f.name);
                if (@typeInfo(f.type) != .@"struct") return say(at, "the fields of a form are a struct", .{});
                const s = @typeInfo(f.type).@"struct";
                for (s.field_names, s.field_types) |name, F| if (@typeInfo(F) != .optional)
                    return say(at ++ "." ++ name, "a field of a form is ?T, so that an edit can leave it out", .{});
            }

            if (c.actions("global", d.global, false, null)) |p| return p;
            if (payloads(d)) |p| return p;
            for (d.views) |v| {
                const at = "views." ++ @tagName(v.name);
                if (v.kind != .main and v.actions.len == 0 and !(v.global and d.global.len != 0))
                    return say(at, "a view that is not a main view needs an action, so it can be left", .{});
                for (.{ v.params, v.view_model }) |T| if (T) |S| {
                    if (@typeInfo(S) != .@"struct") return say(at, "{s} must be a struct", .{@typeName(S)});
                };
                if (unique(at ++ ".lists", v.lists)) |p| return p;
                const view_params: ?type = v.params orelse void;
                if (c.actions(at, v.actions, v.form != null, view_params)) |p| return p;
                // A view takes a global action that quits whether it takes the others or not.
                for (d.global) |a| {
                    if (!v.global and a.do.where != .quit) continue;
                    const name = a.when orelse continue;
                    const cond = for (d.conditions) |cond| {
                        if (std.mem.eql(u8, @tagName(cond.name), @tagName(name))) break cond;
                    } else continue;
                    const here = "global.actions." ++ @tagName(a.name) ++ " in " ++ at;
                    if (c.nullParam(here, cond, view_params.?)) |p| return p;
                }
                if (v.requires) |r| {
                    if (c.condition(at ++ ".requires", r.holds, .requires, view_params)) |p| return p;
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
            for (d.routes) |r| {
                for (r.cases, 0..) |case, i| {
                    const at = std.fmt.comptimePrint("routes.{s}.cases[{d}]", .{ @tagName(r.name), i });
                    if (c.condition(at, case.when, .route, null)) |p| return p;
                    if (case.params) |constants| if (nullConstant(at, constants)) |p| return p;
                }
                const at = "routes." ++ @tagName(r.name) ++ ".otherwise";
                if (r.otherwise_params) |constants| if (nullConstant(at, constants)) |p| return p;
            }
            for (d.operations) |o| {
                if (o.params) |P| if (@typeInfo(P) != .@"struct")
                    return say("operations." ++ @tagName(o.name), "{s} must be a struct", .{@typeName(P)});
                if (o.subject and d.subject == null)
                    return say(
                        "operations." ++ @tagName(o.name),
                        "it has a subject, but the machine names no subject type",
                        .{},
                    );
                if (o.reads and !o.subject)
                    return say(
                        "operations." ++ @tagName(o.name),
                        "it reads its subject, but has none: set \"subject\", or leave out \"reads\"",
                        .{},
                    );
                if (o.keeps) |K| {
                    const at = "operations." ++ @tagName(o.name) ++ ".keeps";
                    if (@typeInfo(K) != .@"struct") return say(at, "what a call keeps is a struct", .{});
                    const s = @typeInfo(K).@"struct";
                    for (s.field_names, s.field_attrs) |name, attr| if (attr.default_value_ptr == null) return say(
                        at ++ "." ++ name,
                        "a field of what a call keeps needs a default: a call starts with .{{}}",
                        .{},
                    );
                }
            }
            return effects(d);
        }

        /// A source is defined once, its condition reads only what a source
        /// has, it has many runs only with a type of request, it posts kinds
        /// the machine declares and starts tasks it has, each once, and no
        /// kind or task is another source's too.
        fn sources(comptime c: Self) ?[]const u8 {
            const d = c.d;
            var names: []const []const u8 = &.{};
            // What the sources before posted and started, and which source each is of.
            var kinds: []const []const u8 = &.{};
            var kinds_of: []const []const u8 = &.{};
            var tasks: []const []const u8 = &.{};
            var tasks_of: []const []const u8 = &.{};
            for (d.sources) |s| {
                const name = @tagName(s.name);
                const at = "sources." ++ name;
                if (contains(names, name)) return say(at, "the name is already defined", .{});
                names = names ++ .{name};
                if (c.condition(at, s.when, .source, null)) |p| return p;
                if (s.runs == .many and s.request == null) return say(
                    at,
                    "it has many runs, but no type of request: set \"request\", or leave out \"runs\"",
                    .{},
                );
                for (s.posts) |kind| {
                    const here = at ++ ".posts." ++ @tagName(kind);
                    if (!contains(namesOf(d.notifications), @tagName(kind)))
                        return say(here, "the machine declares no such notification", .{});
                    if (indexOfName(kinds, @tagName(kind))) |i| return if (std.mem.eql(u8, kinds_of[i], name))
                        say(here, "the kind is already listed", .{})
                    else
                        say(here, "the source {s} posts it too; a kind comes from one source", .{kinds_of[i]});
                    kinds = kinds ++ .{@tagName(kind)};
                    kinds_of = kinds_of ++ .{name};
                }
                for (s.starts) |task| {
                    const here = at ++ ".starts." ++ @tagName(task);
                    if (!contains(namesOf(d.tasks), @tagName(task)))
                        return say(here, "the machine has no such task", .{});
                    if (indexOfName(tasks, @tagName(task))) |i| return if (std.mem.eql(u8, tasks_of[i], name))
                        say(here, "the task is already listed", .{})
                    else
                        say(here, "the source {s} starts it too; a task is started by one source", .{tasks_of[i]});
                    tasks = tasks ++ .{@tagName(task)};
                    tasks_of = tasks_of ++ .{name};
                }
            }
            return null;
        }

        /// A turn is named once; an effect is defined once, under a name
        /// `step` doesn't answer with, and takes a turn the machine names; an
        /// operation lists effects the machine has, each once, and some
        /// operation lists every effect.
        fn effects(comptime d: def.Machine) ?[]const u8 {
            var turns: []const []const u8 = &.{};
            for (d.turns) |t| {
                if (contains(turns, @tagName(t))) return say("turns." ++ @tagName(t), "the turn is already named", .{});
                turns = turns ++ .{@tagName(t)};
            }
            var names: []const []const u8 = &.{};
            for (d.effects) |e| {
                const at = "effects." ++ @tagName(e.name);
                if (contains(names, @tagName(e.name))) return say(at, "the name is already defined", .{});
                if (contains(&step_answers, @tagName(e.name)))
                    return say(at, "an effect can't be called \"{s}\": `step` answers with it", .{@tagName(e.name)});
                if (e.turn) |t| if (!contains(turns, @tagName(t)))
                    return say(at ++ ".turn", "the machine names no turn {s} in `turns`", .{@tagName(t)});
                names = names ++ .{@tagName(e.name)};
            }
            var listed: []const []const u8 = &.{};
            for (d.operations) |o| {
                var own: []const []const u8 = &.{};
                for (o.effects) |e| {
                    const at = "operations." ++ @tagName(o.name) ++ ".effects." ++ @tagName(e);
                    if (!contains(names, @tagName(e))) return say(at, "the machine has no such effect", .{});
                    if (contains(own, @tagName(e))) return say(at, "the effect is already listed", .{});
                    own = own ++ .{@tagName(e)};
                }
                listed = listed ++ own;
            }
            for (names) |name| if (!contains(listed, name))
                return say("effects." ++ name, "no operation lists the effect", .{});
            return null;
        }

        fn actions(
            comptime c: Self,
            comptime at: []const u8,
            comptime list: []const def.Action,
            comptime has_form: bool,
            /// The params type of the view, `void` for none; null for the global actions.
            comptime Params: ?type,
        ) ?[]const u8 {
            const global = Params == null;
            var names: NameTable(void) = .{};
            for (list) |a| {
                const here = at ++ ".actions." ++ @tagName(a.name);
                if (names.get(@tagName(a.name)) != null) return say(here, "the action is already defined", .{});
                names.put(@tagName(a.name), {});
                if (c.condition(here, a.when, if (global) .global else .own, Params)) |p| return p;
                if (a.payload) |P| if (@typeInfo(P) != .@"struct") return say(here, "a payload is a struct", .{});
                if (a.params) |constants| if (nullConstant(here, constants)) |p| return p;
                if (a.valid_form and global) return say(here, "\"valid_form\" is used on a global action", .{});
                if (a.valid_form and !has_form)
                    return say(here, "\"valid_form\" is used on a view without a form", .{});
                const runs_operation = a.do.where == .name and contains(namesOf(c.d.operations), @tagName(a.do.name.?));
                if (a.then != null and !runs_operation)
                    return say(here, "\"then\" needs a \"do\" that is an operation", .{});
            }
            return null;
        }

        /// A constant of `constants`, at `at`, that is null: a constant sets a value.
        fn nullConstant(comptime at: []const u8, comptime constants: def.Constants) ?[]const u8 {
            for (constants.names()) |name| if (@FieldType(constants.Literal, name) == @TypeOf(null))
                return say(at, "the constant \"{s}\" is null; a constant sets a value", .{name});
            return null;
        }

        /// An action of one name takes one payload type, or none, wherever
        /// it is declared.
        fn payloads(comptime d: def.Machine) ?[]const u8 {
            // The payload type of each action name found so far, and where it was first found.
            const First = struct { T: ?type, at: []const u8 };
            var first: NameTable(First) = .{};
            var lists: []const []const def.Action = &.{d.global};
            var ats: []const []const u8 = &.{"global"};
            for (d.views) |v| {
                lists = lists ++ .{v.actions};
                ats = ats ++ .{"views." ++ @tagName(v.name)};
            }
            for (lists, ats) |list, at| for (list) |a| {
                const here = at ++ ".actions." ++ @tagName(a.name);
                if (first.get(@tagName(a.name))) |there| {
                    if (there.T != a.payload) return say(
                        here,
                        "the action takes {s}, but {s} in {s}; an action has one payload type in the whole machine",
                        .{ payloadName(a.payload), payloadName(there.T), there.at },
                    );
                } else first.put(@tagName(a.name), .{ .T = a.payload, .at = here });
            };
            return null;
        }

        fn payloadName(comptime T: ?type) []const u8 {
            return if (T) |P| @typeName(P) else "no payload";
        }

        /// Where a condition stands: the `when` of a view's own action, of
        /// a global action, a `requires`, a case of a route, a task's or a
        /// source's `when`.
        const Place = enum { own, global, requires, route, task, source };

        /// The problem of the condition `name` at `place`, where the params
        /// of the top view are `Params` for a view's own action and its
        /// `requires`: a condition the machine declares, which reads only
        /// what the place has, each as its function takes it there.
        fn condition(
            comptime c: Self,
            comptime at: []const u8,
            comptime name: ?def.Name,
            comptime place: Place,
            comptime Params: ?type,
        ) ?[]const u8 {
            const n = @tagName(name orelse return null);
            const cond = for (c.d.conditions) |cond| {
                if (std.mem.eql(u8, @tagName(cond.name), n)) break cond;
            } else return say(at, "the conditions have no \"{s}\"", .{n});
            const types_of = @typeInfo(@TypeOf(@field(c.d.holds, n))).@"fn".param_types;
            for (cond.reads, types_of) |r, P| {
                const what = describe(r);
                switch (r.of) {
                    .context, .payload, .@"error" => if (place != .route)
                        return say(at, "the condition \"{s}\" reads {s}, which only a route has", .{ n, what }),
                    .param, .params, .projection => if (place == .task or place == .source) return say(
                        at,
                        "the condition \"{s}\" reads {s}, which a {t} doesn't have",
                        .{ n, what, place },
                    ),
                    else => {},
                }
                const T = P orelse continue;
                if (r.of == .params) {
                    if (place == .route) return say(
                        at,
                        "the condition \"{s}\" reads the params, which a route doesn't have: it reads the context",
                        .{n},
                    );
                    const V = if (place == .global) compiled.ViewParams else Params orelse void;
                    if (T != V and T != ?V) return say(
                        at,
                        "the condition \"{s}\" reads the params, a {s} here, but its function takes a {s}",
                        .{ n, nameOf(V), nameOf(T) },
                    );
                }
                if (r.of == .view and place == .route and T != ?compiled.View) return say(
                    at,
                    "the condition \"{s}\" reads the view, a ?View in a route, where no view may be open yet, " ++
                        "but its function takes a {s}",
                    .{ n, nameOf(T) },
                );
            }
            if (place == .own) return c.nullParam(at, cond, Params.?);
            return null;
        }

        /// The problem of the condition `cond`, which stands at `at` in an
        /// action of a view whose params are `Params`, if it names its
        /// reasons and takes as a `T` a param the view holds as a `?T`: the
        /// function is not called for a null one, so no reason would say
        /// why the action is not offered.
        fn nullParam(
            comptime c: Self,
            comptime at: []const u8,
            comptime cond: def.Condition,
            comptime Params: type,
        ) ?[]const u8 {
            if (cond.why == null or Params == void) return null;
            const types_of = @typeInfo(@TypeOf(@field(c.d.holds, @tagName(cond.name)))).@"fn".param_types;
            for (cond.reads, types_of) |r, P| {
                const T = P orelse continue;
                switch (r.of) {
                    .param => {
                        if (!@hasField(Params, @tagName(r.name.?))) continue;
                        const V = @FieldType(Params, @tagName(r.name.?));
                        if (@typeInfo(V) != .optional or @typeInfo(T) == .optional) continue;
                        return say(
                            at,
                            "the condition \"{s}\" names its reasons, but its function takes the param {s} " ++
                                "as a {s}, which is not called while the param is null here: it takes a {s}",
                            .{ @tagName(cond.name), @tagName(r.name.?), nameOf(T), nameOf(V) },
                        );
                    },
                    .projection => {
                        const p = c.projectionNamed(r.name.?).?;
                        const param = @tagName(p.of.name.?);
                        if (!@hasField(Params, param)) continue;
                        if (@typeInfo(@FieldType(Params, param)) != .optional or T == ?p.type) continue;
                        return say(
                            at,
                            "the condition \"{s}\" names its reasons, but its function takes the projection {s} " ++
                                "as a {s}, which is not called while the param {s} is null here: it takes a {s}",
                            .{ @tagName(cond.name), @tagName(r.name.?), nameOf(T), param, nameOf(?p.type) },
                        );
                    },
                    else => {},
                }
            }
            return null;
        }

        fn unique(comptime at: []const u8, comptime items: []const def.Typed) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (items) |item| {
                if (contains(names, @tagName(item.name)))
                    return say(at ++ "." ++ @tagName(item.name), "the name is already defined", .{});
                names = names ++ .{@tagName(item.name)};
            }
            return null;
        }

        // ---- nodes: the views, then the routes, then the operations ----

        fn nodeCount(comptime c: Self) usize {
            return c.t.views.len + c.t.routes.len + c.t.operations.len;
        }

        fn id(comptime c: Self, comptime target: m.Target) ?usize {
            return nodeOf(c.t, target);
        }

        fn nodeName(comptime c: Self, comptime n: usize) []const u8 {
            const views = c.t.views.len;
            const routes = c.t.routes.len;
            if (n < views) return "views." ++ c.t.views[n].name;
            if (n < views + routes) return "routes." ++ c.t.routes[n - views].name;
            return "operations." ++ c.t.operations[n - views - routes].name;
        }

        /// Is the global action `g` one that `view` takes and doesn't define itself? A view takes
        /// one that quits whether it takes the others or not.
        fn inherits(comptime view: m.View, comptime g: m.Action) bool {
            if (!view.global and g.do != .quit) return false;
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

        fn closes(comptime target: m.Target) bool {
            return target == .back or target == .home or target == .replace;
        }

        const exclusive = "the \"then\" of a detached operation can't start a blocking or detached one";

        /// A detached operation holds the slot, and the view it started in
        /// may be gone when it ends.
        fn detached(comptime c: Self) ?[]const u8 {
            var any = false;
            for (c.d.operations, c.t.operations) |o, op| {
                if (op.mode != .detached) continue;
                any = true;
                if (startsExclusive(c.t, op.then, null)) return say("operations." ++ op.name, exclusive, .{});
                for (o.errors, op.errors) |e, route| if (closes(route.target)) return say(
                    "operations." ++ op.name ++ ".errors." ++ @tagName(e.name),
                    "the error route of a detached operation can't close a view",
                    .{},
                );
            }
            if (!any) return null;
            for (c.d.errors, c.t.errors) |e, route| if (closes(route.target)) return say(
                "errors." ++ @tagName(e.name),
                "detached operations use this route, so it can't close a view",
                .{},
            );
            for (c.d.global, c.t.global) |a, action| {
                if (c.detachedThen("global.actions." ++ @tagName(a.name), action)) |p| return p;
            }
            for (c.d.views, c.t.views) |v, view| for (v.actions, view.actions) |a, action| {
                if (c.detachedThen("views." ++ view.name ++ ".actions." ++ @tagName(a.name), action)) |p| return p;
            };
            return null;
        }

        fn detachedThen(comptime c: Self, comptime at: []const u8, comptime a: m.Action) ?[]const u8 {
            const then = a.then orelse return null;
            if (a.do != .operation or c.t.operations[a.do.operation].mode != .detached) return null;
            if (startsExclusive(c.t, then, null)) return say(at, exclusive, .{});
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

            for (d.views, c.t.views, 0..) |v, tv, vi| {
                for (d.global, c.t.global) |a, ta| if (inherits(tv, ta)) {
                    const at = "global.actions." ++ @tagName(a.name) ++ " (sent in " ++ @tagName(v.name) ++ ")";
                    if (c.walk(at, ta, supplied(a, view_required[vi]), &required)) |p| return p;
                };
                for (v.actions, tv.actions) |a, ta| {
                    const at = "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name);
                    if (c.walk(at, ta, supplied(a, view_required[vi]), &required)) |p| return p;
                }
                if (tv.requires) |otherwise| {
                    const at = "views." ++ @tagName(v.name) ++ ".requires";
                    if (c.follow(at, &.{otherwise}, 0, &required)) |p| return p;
                }
            }
            if (c.follow("start", &.{c.t.start}, 0, &required)) |p| return p;
            for (c.t.tasks) |task| {
                const first: []const m.Target = &.{.{ .operation = task.operation }};
                if (c.follow("tasks." ++ task.name, first, 0, &required)) |p| return p;
            }
            return null;
        }

        /// What the action `a` supplies when it is sent in a view that
        /// requires `view_required`: those, its constants, and the fields its
        /// payload always has.
        fn supplied(comptime a: def.Action, comptime view_required: Names) Names {
            return view_required | constantNames(a.params) | fields(a.payload, .required);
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
        /// on it against what the sender supplies, and the constants of each
        /// case or `otherwise` of a route the way takes. A way ends at a view.
        fn follow(
            comptime c: Self,
            comptime at: []const u8,
            comptime first: []const m.Target,
            comptime sent: Names,
            comptime required: []const Names,
        ) ?[]const u8 {
            const Way = struct { target: m.Target, given: Names };
            // What every way that reached a node so far supplies: a way that supplies as much
            // finds nothing new there.
            var seen: [c.nodeCount()]?Names = @splat(null);
            var todo: []const Way = &.{};
            for (first) |t| todo = todo ++ .{Way{ .target = t, .given = sent }};
            while (todo.len != 0) {
                const next = todo[todo.len - 1];
                todo = todo[0 .. todo.len - 1];
                const given = next.given;
                const n = c.id(next.target) orelse continue;
                if (seen[n]) |before| if (given & before == before) continue;
                seen[n] = if (seen[n]) |before| before & given else given;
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
                if (n < c.t.views.len) continue;
                const routes = c.t.routes.len;
                if (n < c.t.views.len + routes) {
                    // Each way out of a route supplies the constants it sets.
                    const r = c.d.routes[n - c.t.views.len];
                    const t = c.t.routes[n - c.t.views.len];
                    for (r.cases, t.cases) |case, to| todo = todo ++ .{Way{
                        .target = to,
                        .given = given | constantNames(case.params),
                    }};
                    todo = todo ++ .{Way{ .target = t.otherwise, .given = given | constantNames(r.otherwise_params) }};
                    continue;
                }
                for (c.successors(n)) |to| todo = todo ++ .{Way{ .target = to, .given = given }};
            }
            return null;
        }

        /// The params that `constants` set, none for null.
        fn constantNames(comptime constants: ?def.Constants) Names {
            var out: Names = 0;
            if (constants) |set| for (set.names()) |name| {
                out |= bit(name);
            };
            return out;
        }
    };
}

/// The first problem of the texts of `d` and of the `text` of each enum
/// among `types` and the types they hold, or null.
pub fn texts(comptime d: def.Machine, comptime types: []const type) ?[]const u8 {
    const T = d.texts;
    const info = switch (@typeInfo(T)) {
        .@"struct" => |info| info,
        else => return say("texts", "the texts are a namespace: a struct of constants", .{}),
    };
    if (info.field_names.len != 0)
        return say("texts." ++ info.field_names[0], "a text is a pub const, not a field", .{});
    for (info.decl_names) |name| {
        const at = "texts." ++ name;
        const V = @TypeOf(@field(T, name));
        if (!isText(V)) return say(at, "a text is a []const u8 or a string literal, not a {s}", .{@typeName(V)});
        if (!@typeInfo(@TypeOf(&@field(T, name))).pointer.attrs.@"const")
            return say(at, "a text is a pub const, not a var", .{});
        if (textProblem(@field(T, name))) |p| return say(at, "{s}", .{p});
    }
    var seen: []const type = &.{};
    for (types) |E| for (enumsIn(E, &seen)) |Enum| {
        if (!@hasDecl(Enum, "text")) continue;
        const at = @typeName(Enum) ++ ".text";
        // A union's text is the text of its case, so it takes the tag, as the header's does.
        const union_ = @typeInfo(Enum) == .@"union";
        const Tag = if (union_) std.meta.Tag(Enum) else Enum;
        const Want = fn (Tag) []const u8;
        if (@TypeOf(Enum.text) != Want) return say(
            at,
            if (union_)
                "the text of a union is `pub fn text(tag: std.meta.Tag(@This())) []const u8`, not a {s}"
            else
                "the text of an enum is `pub fn text(value: @This()) []const u8`, not a {s}",
            .{@typeName(@TypeOf(Enum.text))},
        );
        for (@typeInfo(Tag).@"enum".field_names) |case| {
            if (textProblem(Enum.text(@field(Tag, case)))) |p| return say(at, "of {s}: {s}", .{ case, p });
        }
    };
    return null;
}

/// The first problem of the labels of the forms of `d`, or null. A form
/// whose fields type declares `label` labels every field: each label is a
/// text that is not empty. A form whose type declares none has no labels.
pub fn labels(comptime d: def.Machine) ?[]const u8 {
    for (d.forms) |f| {
        const F = f.type;
        if (@typeInfo(F) != .@"struct" or !@hasDecl(F, "label")) continue;
        const at = "forms." ++ @tagName(f.name) ++ ".label";
        const Field = std.meta.FieldEnum(F);
        if (@TypeOf(F.label) != fn (Field) []const u8) return say(
            at,
            "the label of a field is `pub fn label(field: std.meta.FieldEnum(@This())) []const u8`, not a {s}",
            .{@typeName(@TypeOf(F.label))},
        );
        for (@typeInfo(F).@"struct".field_names) |field| {
            const label = F.label(@field(Field, field));
            if (label.len == 0)
                return say(at, "of {s}: the label is empty; a form that declares labels labels every field", .{field});
            if (textProblem(label)) |p| return say(at, "of {s}: {s}", .{ field, p });
        }
    }
    return null;
}

/// Is a value of `V` a text: a slice of bytes, or a pointer to an array of them?
fn isText(comptime V: type) bool {
    const p = switch (@typeInfo(V)) {
        .pointer => |p| p,
        else => return false,
    };
    if (!p.attrs.@"const") return false;
    return switch (p.size) {
        .slice => p.child == u8,
        .one => switch (@typeInfo(p.child)) {
            .array => |a| a.child == u8,
            else => false,
        },
        else => false,
    };
}

/// What C can't hold of `text` as a string, or null.
fn textProblem(comptime text: []const u8) ?[]const u8 {
    if (!std.unicode.utf8ValidateSlice(text)) return "the text is not UTF-8";
    if (std.mem.indexOfScalar(u8, text, 0) != null) return "the text holds a zero byte, which ends a C string";
    return null;
}

/// The enums and the tagged unions among `T` and the types it holds that
/// aren't in `seen`, which gets every type visited.
fn enumsIn(comptime T: type, comptime seen: *[]const type) []const type {
    if (std.mem.indexOfScalar(type, seen.*, T) != null) return &.{};
    seen.* = seen.* ++ .{T};
    return switch (@typeInfo(T)) {
        .optional => |o| enumsIn(o.child, seen),
        .pointer => |p| enumsIn(p.child, seen),
        .@"enum" => &.{T},
        .@"struct" => |s| blk: {
            var out: []const type = &.{};
            for (s.field_types) |F| out = out ++ enumsIn(F, seen);
            break :blk out;
        },
        .@"union" => |u| blk: {
            var out: []const type = if (u.tag_type != null) &.{T} else &.{};
            for (u.field_types) |F| out = out ++ enumsIn(F, seen);
            break :blk out;
        },
        else => &.{},
    };
}

/// The node a target leads to, the views first, then the routes, then the
/// operations; null for `back`, `home`, `stay` and `quit`.
fn nodeOf(comptime t: *const m.Tables, comptime target: m.Target) ?usize {
    return switch (target) {
        .view => |i| i,
        .route => |i| t.views.len + i,
        .operation => |i| t.views.len + t.routes.len + i,
        .replace => |inner| nodeOf(t, inner.*),
        .back, .home, .stay, .quit => null,
    };
}

/// Can resolving `target` start a blocking or detached operation before it
/// shows a view? A route may take any case, and a concurrent operation
/// continues at once with `then`, or with its own `then` if that is null.
/// Reads the views, the routes and the operations of `t`, not what its
/// views accept.
pub fn startsExclusive(comptime t: *const m.Tables, comptime target: m.Target, comptime then: ?m.Target) bool {
    var seen: [t.views.len + t.routes.len + t.operations.len]bool = @splat(false);
    return reachesExclusive(t, target, then, &seen);
}

fn reachesExclusive(
    comptime t: *const m.Tables,
    comptime target: m.Target,
    comptime then_override: ?m.Target,
    comptime seen: []bool,
) bool {
    const n = nodeOf(t, target) orelse return false;
    if (seen[n]) return false;
    seen[n] = true;
    const views = t.views.len;
    const routes = t.routes.len;
    if (n < views) return false;
    if (n < views + routes) {
        const r = t.routes[n - views];
        for (r.cases) |case| if (reachesExclusive(t, case, then_override, seen)) return true;
        return reachesExclusive(t, r.otherwise, then_override, seen);
    }
    const op = t.operations[n - views - routes];
    if (op.mode != .concurrent) return true;
    return reachesExclusive(t, then_override orelse op.then, null, seen);
}

/// What can lead to an operation: the actions whose targets reach it, and
/// whether it can run without one.
pub const Reach = struct {
    /// The indices of the actions, each once, in the order of the machine's actions.
    actions: []const m.Index = &.{},
    /// It is on the way from `start`, or the operation of a task.
    without_action: bool = false,
};

/// What can lead to each operation of `t`, whose views know what they
/// accept. The targets are followed as the runtime follows them, with the
/// action behind them: from an action's `do`, with its `then` in place of
/// the `then` of the first operation on the way; through every case of a
/// route; from an operation to its `then` and its error routes, its own and
/// the machine's; up to a view. A task runs its operation and goes no
/// further.
pub fn reaching(comptime t: *const m.Tables) []const Reach {
    @setEvalBranchQuota(100_000_000);
    const ops = t.operations.len;
    var actions = 0;
    for (t.global) |a| actions = @max(actions, a.action + 1);
    for (t.views) |v| for (v.actions) |a| {
        actions = @max(actions, a.action + 1);
    };
    var by: [ops][actions]bool = @splat(@splat(false));
    var without: [ops]bool = @splat(false);
    for (t.views) |v| for (v.accepts) |info| {
        const reached = operationsReached(t, info.def.do, info.def.then);
        for (reached, 0..) |yes, op| if (yes) {
            by[op][info.def.action] = true;
        };
    };
    for (operationsReached(t, t.start, null), 0..) |yes, op| if (yes) {
        without[op] = true;
    };
    for (t.tasks) |task| without[task.operation] = true;
    var out: [ops]Reach = undefined;
    for (&out, by, without) |*r, of_op, none| {
        var list: []const m.Index = &.{};
        for (of_op, 0..) |yes, action| if (yes) {
            list = list ++ .{action};
        };
        r.* = .{ .actions = list, .without_action = none };
    }
    const done = out;
    return &done;
}

/// The operations resolving `first` can run, with `then` in place of the
/// `then` of the first one.
fn operationsReached(
    comptime t: *const m.Tables,
    comptime first: m.Target,
    comptime then: ?m.Target,
) [t.operations.len]bool {
    const views = t.views.len;
    const routes = t.routes.len;
    const Step = struct { target: m.Target, then: ?m.Target };
    var out: [t.operations.len]bool = @splat(false);
    // A node is seen once with the action's `then` still to replace one, and once without.
    var seen: [2][views + routes + t.operations.len]bool = @splat(@splat(false));
    var todo: []const Step = &.{.{ .target = first, .then = then }};
    while (todo.len != 0) {
        const step = todo[todo.len - 1];
        todo = todo[0 .. todo.len - 1];
        const n = nodeOf(t, step.target) orelse continue;
        const replacing = @intFromBool(step.then != null);
        if (seen[replacing][n]) continue;
        seen[replacing][n] = true;
        if (n < views) continue;
        if (n < views + routes) {
            const r = t.routes[n - views];
            for (r.cases) |case| todo = todo ++ .{Step{ .target = case, .then = step.then }};
            todo = todo ++ .{Step{ .target = r.otherwise, .then = step.then }};
            continue;
        }
        const op = t.operations[n - views - routes];
        out[n - views - routes] = true;
        todo = todo ++ .{Step{ .target = step.then orelse op.then, .then = null }};
        for (op.errors) |e| todo = todo ++ .{Step{ .target = e.target, .then = null }};
        for (t.errors) |e| todo = todo ++ .{Step{ .target = e.target, .then = null }};
    }
    return out;
}

/// The type of the field at the dotted `path` through the structs from `S`,
/// such as `sync.status`; null if there is none.
pub fn fieldAt(comptime S: type, comptime path: []const u8) ?type {
    if (@typeInfo(S) != .@"struct") return null;
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse path.len;
    if (!@hasField(S, path[0..dot])) return null;
    const F = @FieldType(S, path[0..dot]);
    return if (dot == path.len) F else fieldAt(F, path[dot + 1 ..]);
}

/// `F` without its `?`.
fn Bare(comptime F: type) type {
    return if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
}

/// Names with a value each, found at compile time by a hash of their bytes: a name looked up
/// is compared with the names of its bucket alone, not with every name put before it. A
/// bucket holds its names in the order they were put, so `get` gives the value of the first
/// put of a name, as a search of the names in their order finds it.
pub fn NameTable(comptime V: type) type {
    return struct {
        const Self = @This();
        const bucket_count = 1024;
        const Entry = struct { name: []const u8, value: V };

        buckets: [bucket_count][]const Entry = @splat(&.{}),

        /// The table of `names`, each with its place among them.
        pub fn of(comptime names: []const []const u8) Self {
            var t: Self = .{};
            for (names, 0..) |name, i| t.put(name, i);
            return t;
        }

        /// Puts `name` with `value`, after any put before.
        pub fn put(comptime t: *Self, comptime name: []const u8, comptime value: V) void {
            const b = bucketOf(name);
            t.buckets[b] = t.buckets[b] ++ .{Entry{ .name = name, .value = value }};
        }

        /// The value of the first put of `name`, or null.
        pub fn get(comptime t: *const Self, comptime name: []const u8) ?V {
            for (t.buckets[bucketOf(name)]) |e| if (std.mem.eql(u8, e.name, name)) return e.value;
            return null;
        }

        fn bucketOf(comptime name: []const u8) usize {
            var h: u32 = 0x811c9dc5;
            for (name) |b| h = (h ^ b) *% 0x01000193;
            return h % bucket_count;
        }
    };
}

fn contains(comptime names: []const []const u8, comptime name: []const u8) bool {
    return indexOfName(names, name) != null;
}

fn indexOfName(comptime names: []const []const u8, comptime name: []const u8) ?usize {
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

fn namesOf(comptime items: anytype) []const []const u8 {
    var out: []const []const u8 = &.{};
    for (items) |item| out = out ++ .{@tagName(item.name)};
    return out;
}
