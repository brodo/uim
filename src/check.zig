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
//!    A relation is named once, a condition the machine declares without
//!    reasons, that reads no context, payload, error or params, and stands in
//!    some view (`relations`, `standsIn`).
//! 1. The parts fit: names are defined once, an action has one payload type,
//!    what an action is given is a struct of params beside its payload and constants,
//!    the conditions the machine names exist and read only what their place
//!    has, as their functions take it there, one that names its reasons takes
//!    as a `?T` a param the view of its action holds as one, and as a `?A`
//!    the answer of a projection of one, the fields of a form may each be
//!    left out, `then` follows an operation, a view can be left, a window's
//!    stack holds a view (`max_depth`), a
//!    `requires` leads to a view, what a call keeps is a struct whose every
//!    field has a default, a turn is named once and an effect takes one the
//!    machine names, an operation lists only effects the machine has,
//!    some operation lists every effect, and a source posts kinds the machine
//!    declares and starts tasks it has, none of them another source's too,
//!    and has many runs only with a type of request.
//!    The questions fit (`asking`): an operation that asks names views the
//!    machine has, once each, is blocking or detached and cancellable, and lists no
//!    effect called `ask` or `asked`; a view it asks with is a dialog without `requires`
//!    or global actions, with an action that answers and one that cancels, whose other
//!    actions stay, quit or close; no target opens it; `.answer` and `.cancel` are the
//!    `do` of an action of such a view alone.
//!    The quit fits (`quits`): the operation a quit runs first (`at_quit`)
//!    goes on to `.quit`, has no error routes, takes no params, names no mode, and no
//!    action, route, `then`, error route or task reaches it.
//!    The actions that cancel fit (`cancelling`): `.cancelOf` is the `do` of an action
//!    alone, and goes on at no `.answer`, `.cancel` or `.cancelOf`; the operation it names is
//!    cancellable and made where the action is taken; and where a call of it holds the slot,
//!    the target after it starts no blocking or detached operation.
//!    The tasks a way starts and stops fit (`beside`): each name in an action's or an
//!    operation's `starts` and `stops` is a task, once in its list; a task of a kind is named by
//!    an action of a view of that kind alone, and by an operation every call of which is made
//!    in a window of that kind, the app's from anywhere; a task stopped runs a cancellable
//!    operation; and the operation of a task and the one a quit runs first name none.
//!    The dialogs the model opens fit (`modelOpens`): a view that names `opens` is a dialog
//!    without `requires` that no operation asks with, whose condition reads no param, params,
//!    projection or error; `in` names its kinds where the machine names windows; no target
//!    opens it, and no action it takes goes `.back`, `.home` or `.replace`s.
//! 2. Every view, route and operation can be reached from `start`, an app
//!    action or a task, a task reaching its operation and not what that leads
//!    to, as its call follows no target (`places`); some operation leaves an
//!    error to each fallback route, a kind's or the machine's, where its call
//!    follows its routes (`fallbacksOf`, `routedPlaces`), and some
//!    target opens each kind of window. The
//!    windows fit: what runs in no window goes on to no view and closes or
//!    reopens none, a `.reopen` follows an action or an operation, a
//!    `.reopenWith` and an `.openWith` are the `then` of a blocking operation
//!    alone, and name one kind per operation, an
//!    `.openAt` opens a kind whose `start` takes no slot before a view, one
//!    global action closes a window at most, and a condition reads of a
//!    window what its place has, a relation what each kind of each view it
//!    stands in has (`places`, `windowReadsOf`). What an `.over` goes on at
//!    keeps the view it shows: it reaches no `.back`, `.home`, `.replace`,
//!    `.quit`, `.close`, target of the windows, main view or view whose kind
//!    closes the first, through its routes and its operations' `then`
//!    (`overs`).
//! 3. A detached operation doesn't continue with a blocking or detached one,
//!    and its error routes, and the fallbacks it takes where its call follows
//!    its routes, don't close a view.
//! 4. Every required param is supplied on every way to a view or operation:
//!    by the sender, by what the action is given, by a `?T` that its `when`
//!    proves there (`conditions.proven`), or by a constant of a case or the
//!    `otherwise` of a route on the way.
//! 5. The texts are text (`texts`): each declaration of the machine's `texts`
//!    is a constant `[]const u8` or string literal, and the `text` of an enum
//!    among the types that cross is `fn (E) []const u8`; every text is UTF-8
//!    without a zero byte.
//! 6. The words of a form's fields are text (`fieldWords`): the `label` a
//!    fields type declares is `fn (std.meta.FieldEnum(F)) []const u8`, and
//!    it labels every field with a text that is not empty; every other word
//!    (`fieldWordsOf`) is a text for every field.
//!
//! `reaching` finds, by following targets the same way, which actions can
//! lead to each operation, and `errorsInto` which operations' error routes open
//! each view, and whether another way opens it too, and `failedInTheApp` which operations' error
//! can stay the app's. `appCore` says which hook an app core lacks for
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
/// `viewModel` if a view has a view model type; `appErrorModel` if the
/// machine names an `app_error_model`; `validate` if it has forms;
/// `subject` if an operation has a subject; `sources` if a source has a
/// type of request; `whyNot` if a condition names its reasons; `project`
/// if the machine declares projections; `given` if an action is given
/// something; `windowState` if a kind of window has a state; `opens` if a
/// target is an `.openEach`; and `reopens` if a `then` is a `.reopenWith` or
/// an `.openWith`.
/// A reading hook (`reading_hooks`) whose first parameter is a pointer it can
/// write through is refused too.
pub fn appCore(comptime T: type, comptime M: type) ?[]const u8 {
    @setEvalBranchQuota(100_000_000);
    const name = @typeName(T);
    if (!@hasDecl(T, "state")) return name ++ " has no `state` hook";
    if (!@hasDecl(T, "prepare") and !allVoid(M.OpRequest))
        return name ++ " has no `prepare` hook for the requests of the machine's operations";
    if (!@hasDecl(T, "step") and M.definition.effects.len != 0)
        return name ++ " has no `step` hook for the machine's effects";
    if (!@hasDecl(T, "viewModel") and !allVoid(M.ViewModel))
        return name ++ " has no `viewModel` hook for the machine's view models";
    if (!@hasDecl(T, "appErrorModel") and M.AppErrorModel != void)
        return name ++ " has no `appErrorModel` hook for the machine's app_error_model";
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
    if (!@hasDecl(T, "given") and M.has_given)
        return name ++ " has no `given` hook for what the machine's actions are given";
    if (!@hasDecl(T, "windowState")) for (M.definition.windows) |k| {
        if (k.state != null) return name ++ " has no `windowState` hook for the state of " ++ @tagName(k.name);
    };
    if (!@hasDecl(T, "opens")) for (m.withHeld(m.targetsOf(&M.machine))) |x| if (x.target == .open_each)
        return name ++ " has no `opens` hook for the windows of " ++ M.machine.windows[x.target.open_each].name;
    if (!@hasDecl(T, "reopens")) for (M.machine.operations, reopenWithKinds(&M.machine)) |o, kind| if (kind) |k|
        return name ++ " has no `reopens` hook for the params of " ++ M.machine.windows[k].name ++
            " a call of " ++ o.name ++ " reopens its window with";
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
    "state", "windowState", "opens",   "reopens", "prepare", "viewModel", "appErrorModel", "validate",
    "doing", "slice",       "subject", "sources", "whyNot",  "project",   "given",
};

/// The kind the `.reopenWith` or the `.openWith` of each operation of `t`
/// names, in its own `then` or in that of an action that sends to it; null
/// where none does. The checks refuse an operation whose `.reopenWith`s and
/// `.openWith`s name two kinds.
pub fn reopenWithKinds(comptime t: *const m.Tables) []const ?m.Index {
    @setEvalBranchQuota(100_000_000);
    var out: [t.operations.len]?m.Index = @splat(null);
    for (t.operations, &out) |op, *k| if (foundKind(op.then)) |kind| {
        k.* = kind;
    };
    var actions: []const m.Action = t.global;
    for (t.app) |info| actions = actions ++ .{info.def.*};
    for (t.views) |v| actions = actions ++ v.actions;
    for (actions) |a| if (a.then) |then| if (operationOf(a.do)) |oi| if (foundKind(then)) |kind| {
        if (out[oi] == null) out[oi] = kind;
    };
    const done = out;
    return &done;
}

/// The kind of window `target` gives the params a call found, by `reopens`: that of a
/// `.reopenWith` and of an `.openWith`; null for any other target.
pub fn foundKind(comptime target: m.Target) ?m.Index {
    return switch (target) {
        .reopen_with => |k| k,
        .open_with => |o| o.kind,
        else => null,
    };
}

/// The operation `target` runs, itself or after the `.replace` that closes the top view: the one
/// whose `then` the `then` of an action whose `do` is `target` replaces. Null for another target.
fn operationOf(comptime target: m.Target) ?m.Index {
    return switch (target) {
        .operation => |oi| oi,
        .replace => |inner| operationOf(inner.*),
        else => null,
    };
}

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

/// What keeps `uim.host.wait` from running the effect `name` of `d`, or null: its request is a
/// `uim.Wait`, and it has no result and no progress.
pub fn waitEffect(comptime d: def.Machine, comptime name: []const u8) ?[]const u8 {
    const e = for (d.effects) |e| {
        if (std.mem.eql(u8, @tagName(e.name), name)) break e;
    } else return say("effects", "the machine has no effect {s}", .{name});
    const at = "effects." ++ name;
    const wait = "uim.host.wait runs an effect ";
    if (e.request != def.Wait) return say(at, wait ++ "whose request is uim.Wait, not {s}", .{
        if (e.request) |R| @typeName(R) else "none",
    });
    if (e.result) |R| return say(at, wait ++ "that has no result, not {s}", .{@typeName(R)});
    if (e.progress) |P| return say(at, wait ++ "that reports no progress, not {s}", .{@typeName(P)});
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
    /// The compiled machine's `conditions`, whose `proven` says which params an action's
    /// `when` proves where it stands.
    conditions: type,
    /// The namespace of the functions of the conditions: the machine's `holds`, or what its
    /// `holds_of` gives for the compiled machine.
    holds: type,
    /// What a call of each operation keeps, in their order: its `keeps`, or what its `keeps_of`
    /// gives for the compiled machine; null for one that keeps nothing.
    kept: []const ?type,
};

/// The namespace of the conditions' functions of a machine that gives no `holds`.
const no_holds = (def.Machine{ .start = .stay, .state = struct {}, .views = &.{} }).holds;

/// How a check names the namespace of the conditions' functions: by the field its author wrote.
fn holdsField(comptime d: def.Machine) []const u8 {
    return if (d.holds_of != null) "holds_of(M)" else "holds";
}

/// The first problem of the machine `d`, whose tables are `tables` and whose
/// compiled types are `types`; null if it has none.
pub fn problem(comptime types: Types, comptime d: def.Machine, comptime tables: *const m.Tables) ?[]const u8 {
    const c: Checker(types) = .{ .d = d, .t = tables };
    if (c.declarations()) |p| return p;
    if (c.parts()) |p| return p;
    if (c.asking()) |p| return p;
    if (c.quits()) |p| return p;
    if (c.cancelling()) |p| return p;
    if (c.beside()) |p| return p;
    if (c.modelOpens()) |p| return p;
    if (c.reachability()) |p| return p;
    if (c.windows()) |p| return p;
    if (c.overs()) |p| return p;
    if (c.appError()) |p| return p;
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

        /// The machine gives `holds` or `holds_of`, not both; each condition is
        /// declared once, its function is in that namespace, returns `bool`
        /// and takes a parameter per variable it reads, of the variable's type
        /// or `?` of it, and each variable is one the machine has. What depends
        /// on where it stands is checked there (`condition`).
        fn declarations(comptime c: Self) ?[]const u8 {
            const d = c.d;
            if (d.holds_of != null and d.holds != no_holds)
                return say("holds_of", "the machine gives holds too: it gives one of them", .{});
            if (c.projections()) |p| return p;
            const field = holdsField(d);
            var names: []const []const u8 = &.{};
            for (d.conditions) |cond| {
                const name = @tagName(cond.name);
                const at = "conditions." ++ name;
                if (contains(names, name)) return say(at, "the name is already defined", .{});
                names = names ++ .{name};
                if (!@hasDecl(compiled.holds, name)) return say(at, "{s} has no function \"{s}\"", .{ field, name });
                const F = @TypeOf(@field(compiled.holds, name));
                const info = switch (@typeInfo(F)) {
                    .@"fn" => |info| info,
                    else => return say(at, "{s}.{s} is a {s}, not a function", .{ field, name, @typeName(F) }),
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
            return c.relations();
        }

        /// Each relation is named once, and is a condition the machine declares, without
        /// reasons, that reads what holds of every open view: no context, payload, error or
        /// params; and it stands in some view (`standsIn`). Where it reads a window's state,
        /// the kinds it stands in have it (`windowReads`).
        fn relations(comptime c: Self) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (c.d.relations) |rel| {
                const name = @tagName(rel.always);
                const at = "relations." ++ name;
                if (contains(names, name)) return say(at, "the relation is already named", .{});
                names = names ++ .{name};
                const cond = for (c.d.conditions) |cond| {
                    if (std.mem.eql(u8, @tagName(cond.name), name)) break cond;
                } else return say(at, "the conditions have no \"{s}\"", .{name});
                if (cond.why) |Why| return say(
                    at,
                    "the condition names its reasons, {s}; a relation is a condition without reasons, " ++
                        "which always holds",
                    .{@typeName(Why)},
                );
                for (cond.reads) |r| switch (r.of) {
                    .context, .payload, .@"error", .params => return say(
                        at,
                        "the condition \"{s}\" reads {s}, which a relation doesn't have; it reads what holds " ++
                            "in every open view: the state, a window's, the view, a param and a projection",
                        .{ name, describe(r) },
                    ),
                    else => {},
                };
                for (c.d.views) |v| {
                    if (standsIn(c.d, cond, v)) break;
                } else return say(at, "it stands in no view: none holds each param it reads", .{});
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
                .window => return null, // its type is that of the kinds it stands in (`windowReads`)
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
                .window => "the window's " ++ @tagName(r.name.?),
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
            if (d.max_depth == 0) return say("max_depth", "a window's stack holds its main view: at least 1", .{});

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
                if (c.kindNamed("tasks." ++ @tagName(task.name) ++ ".window", task.window)) |p| return p;
                if (c.condition("tasks." ++ @tagName(task.name), task.when, .task, null, void)) |p| return p;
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

            if (c.actions("global", d.global, false, null, .global)) |p| return p;
            if (c.actions("app", d.app, false, null, .app)) |p| return p;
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
                if (c.actions(at, v.actions, v.form != null, view_params, .own)) |p| return p;
                if (c.onEdits(at, v)) |p| return p;
                // A view takes the global actions that quit and close whether it takes the others or not.
                for (d.global) |a| {
                    if (!v.global and a.do.where != .quit and a.do.where != .close) continue;
                    const name = a.when orelse continue;
                    const cond = for (d.conditions) |cond| {
                        if (std.mem.eql(u8, @tagName(cond.name), @tagName(name))) break cond;
                    } else continue;
                    const here = "global.actions." ++ @tagName(a.name) ++ " in " ++ at;
                    if (c.nullParam(here, cond, view_params.?, a.given orelse void)) |p| return p;
                }
                if (v.requires) |r| {
                    if (c.condition(at ++ ".requires", r.holds, .requires, view_params, void)) |p| return p;
                    const leads_to_view = r.otherwise.where == .name and !r.otherwise.replaces and
                        contains(namesOf(d.views), @tagName(r.otherwise.name.?));
                    const leaves = r.otherwise.where == .back or r.otherwise.where == .home;
                    if (!leads_to_view and !(leaves and v.kind != .main)) return say(
                        at ++ ".requires",
                        "\"otherwise\" must be a view{s}",
                        .{if (v.kind == .main) "" else ", .back or .home"},
                    );
                    // The view a main view's `otherwise` names takes its place at the bottom,
                    // under the views over it.
                    if (v.kind == .main and leads_to_view) for (d.views) |named| {
                        const name = @tagName(named.name);
                        if (!std.mem.eql(u8, name, @tagName(r.otherwise.name.?)) or named.kind == .main) continue;
                        return say(
                            at ++ ".requires",
                            "\"otherwise\" of a main view must be a main view, which takes its place " ++
                                "under the views over it, but {s} is a {s}",
                            .{ name, @tagName(named.kind) },
                        );
                    };
                }
            }
            for (d.routes) |r| {
                for (r.cases, 0..) |case, i| {
                    const at = std.fmt.comptimePrint("routes.{s}.cases[{d}]", .{ @tagName(r.name), i });
                    if (c.condition(at, case.when, .route, null, void)) |p| return p;
                    if (case.params) |constants| if (nullConstant(at, constants)) |p| return p;
                }
                const at = "routes." ++ @tagName(r.name) ++ ".otherwise";
                if (r.otherwise_params) |constants| if (nullConstant(at, constants)) |p| return p;
            }
            for (d.operations, 0..) |o, oi| {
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
                if (o.keeps != null and o.keeps_of != null) return say(
                    "operations." ++ @tagName(o.name) ++ ".keeps_of",
                    "the operation gives keeps too: it gives one of them",
                    .{},
                );
                if (compiled.kept[oi]) |K| {
                    const at = "operations." ++ @tagName(o.name) ++ if (o.keeps_of != null) ".keeps_of" else ".keeps";
                    if (@typeInfo(K) != .@"struct") return say(at, "what a call keeps is a struct", .{});
                    const s = @typeInfo(K).@"struct";
                    for (s.field_names, s.field_attrs) |name, attr| if (attr.default_value_ptr == null) return say(
                        at ++ "." ++ name,
                        "a field of what a call keeps needs a default: a call starts with .{{}}",
                        .{},
                    );
                }
            }
            if (effects(d)) |p| return p;
            return sometimes(d);
        }

        /// What the app core states is sometimes so is named once.
        fn sometimes(comptime d: def.Machine) ?[]const u8 {
            var names: []const []const u8 = &.{};
            for (d.sometimes) |s| {
                if (contains(names, @tagName(s)))
                    return say("sometimes." ++ @tagName(s), "the name is already named", .{});
                names = names ++ .{@tagName(s)};
            }
            return null;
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
                if (c.kindNamed(at ++ ".window", s.window)) |p| return p;
                if (c.condition(at, s.when, .source, null, void)) |p| return p;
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
                    const started = for (d.tasks) |t| {
                        if (std.mem.eql(u8, @tagName(t.name), @tagName(task))) break t;
                    } else return say(here, "the machine has no such task", .{});
                    // A run of the app's has no window to start a task of a kind in.
                    if (d.windows.len != 0 and s.window == null and started.window != null) return say(
                        here,
                        "the source is the app's, and the task is of {s}: a run of the app's starts the app's tasks",
                        .{@tagName(started.window.?)},
                    );
                    if (d.windows.len != 0 and s.window != null and started.window != null and
                        !std.mem.eql(u8, @tagName(s.window.?), @tagName(started.window.?))) return say(
                        here,
                        "the source is of {s}, and the task of {s}: a run starts a task of its kind or of the app",
                        .{ @tagName(s.window.?), @tagName(started.window.?) },
                    );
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

        /// The problem of `name`, at `at`, as a kind of window: one the machine names, or
        /// `main` in a machine that names none.
        fn kindNamed(comptime c: Self, comptime at: []const u8, comptime name: ?def.Name) ?[]const u8 {
            const n = @tagName(name orelse return null);
            for (c.t.windows) |k| if (std.mem.eql(u8, k.name, n)) return null;
            return say(at, "the machine names no kind of window \"{s}\"", .{n});
        }

        fn actions(
            comptime c: Self,
            comptime at: []const u8,
            comptime list: []const def.Action,
            comptime has_form: bool,
            /// The params type of the view, `void` for none; null for the global and the app's actions.
            comptime Params: ?type,
            comptime place: Place,
        ) ?[]const u8 {
            const global = Params == null;
            var names: NameTable(void) = .{};
            for (list) |a| {
                const here = at ++ ".actions." ++ @tagName(a.name);
                if (names.get(@tagName(a.name)) != null) return say(here, "the action is already defined", .{});
                names.put(@tagName(a.name), {});
                if (a.given) |G| if (givenProblem(here, a, G)) |p| return p;
                if (c.condition(here, a.when, place, Params, a.given orelse void)) |p| return p;
                if (place == .app and a.do.where == .close) return say(
                    here,
                    "an app action acts in no window, so it closes none: the action that closes is a global one",
                    .{},
                );
                if (a.payload) |P| if (@typeInfo(P) != .@"struct") return say(here, "a payload is a struct", .{});
                if (a.params) |constants| if (nullConstant(here, constants)) |p| return p;
                if (a.valid_form and global) return say(here, "\"valid_form\" is used on a {t} action", .{place});
                if (a.on_edit != null and global)
                    return say(here, "\"on_edit\" is used on a {t} action, which has no form", .{place});
                if (a.valid_form and !has_form)
                    return say(here, "\"valid_form\" is used on a view without a form", .{});
                const runs_operation = a.do.where == .name and contains(namesOf(c.d.operations), @tagName(a.do.name.?));
                if (a.then != null and !runs_operation)
                    return say(here, "\"then\" needs a \"do\" that is an operation", .{});
            }
            return null;
        }

        /// What is wrong with an action of the view `v`, at `at`, that an edit of a field sends
        /// (`on_edit`), or null: the view has a form, the form has the field, which is no
        /// secret, the payload is a struct of one field of the field's name and of the type it
        /// holds, the action submits nothing, no other action of the view names the field, and
        /// its `do` leads to no view.
        fn onEdits(comptime c: Self, comptime at: []const u8, comptime v: def.View) ?[]const u8 {
            var sending: []const []const u8 = &.{};
            for (v.actions, 0..) |a, k| {
                const field = @tagName(a.on_edit orelse continue);
                const here = at ++ ".actions." ++ @tagName(a.name) ++ ".on_edit";
                const form = v.form orelse return say(here, "the view has no form, whose edit would send it", .{});
                const F = for (c.d.forms) |f| {
                    if (std.mem.eql(u8, @tagName(f.name), @tagName(form))) break f.type;
                } else return null; // the views' forms are checked where the tables are built
                if (!@hasField(F, field)) return say(here, "the form {s} has no field {s}", .{ @tagName(form), field });
                const T = @typeInfo(@FieldType(F, field)).optional.child;
                if (T == def.Secret) return say(
                    here,
                    "{s} is a secret field: a log holds \"•\" for it, and a replay would hand the call that",
                    .{field},
                );
                if (a.valid_form) return say(here, "an action an edit sends submits nothing: no \"valid_form\"", .{});
                if (contains(sending, field)) return say(here, "another action of the view is sent by {s}", .{field});
                sending = sending ++ .{field};
                const wanted = "struct { " ++ field ++ ": " ++ nameOf(T) ++ " }";
                const P = a.payload orelse return say(here, "it takes no payload; an edit hands it {s}", .{wanted});
                const s = @typeInfo(P).@"struct";
                if (s.field_names.len != 1 or !std.mem.eql(u8, s.field_names[0], field))
                    return say(here, "its payload {s} is no {s}", .{ @typeName(P), wanted });
                if (s.field_types[0] != T) return say(
                    here,
                    "its payload's {s} is {s}, the field holds {s}",
                    .{ field, nameOf(s.field_types[0]), nameOf(T) },
                );
                const view = for (c.t.views) |*tv| {
                    if (std.mem.eql(u8, tv.name, @tagName(v.name))) break tv;
                } else unreachable;
                const taken = view.actions[k];
                if (!staysIn(c.t, taken.do, taken.then)) return say(
                    here,
                    "an edit leaves the view in front: its \"do\" is .stay, a concurrent operation whose " ++
                        "\"then\" stays, or a route whose ways do",
                    .{},
                );
            }
            return null;
        }

        /// What is wrong with `G`, what the action `a` at `here` is given, or null: it is a
        /// struct, each field a param some view, operation or payload declares, of its type
        /// up to `?`, and none has the name of a field of the action's payload or of one of
        /// its constants, which fill the same context.
        fn givenProblem(comptime here: []const u8, comptime a: def.Action, comptime G: type) ?[]const u8 {
            const at = here ++ ".given";
            if (@typeInfo(G) != .@"struct") return say(at, "what an action is given is a struct", .{});
            const s = @typeInfo(G).@"struct";
            for (s.field_names, s.field_types) |name, F| {
                const field = at ++ "." ++ name;
                if (!@hasField(Context, name)) return say(
                    field,
                    "no view, operation or payload declares the param; what an action is given fills " ++
                        "the params of its context",
                    .{},
                );
                const V = Bare(@FieldType(Context, name));
                if (F != V and F != ?V) return say(
                    field,
                    "it is a {s}, but the param of its name is a {s}; a param has one type up to ?",
                    .{ nameOf(F), nameOf(V) },
                );
                if (a.payload) |P| if (@hasField(P, name)) return say(
                    field,
                    "the payload has a field of its name too; a send has one value of a name",
                    .{},
                );
                if (a.params) |k| if (@hasField(k.Literal, name)) return say(
                    field,
                    "a constant of the action sets it too; a send has one value of a name",
                    .{},
                );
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
            var lists: []const []const def.Action = &.{ d.global, d.app };
            var ats: []const []const u8 = &.{ "global", "app" };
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

        /// Where a condition stands (`conditions.Place` of the compiled machine).
        const Place = compiled.conditions.Place;

        /// The problem of the condition `name` at `place`, where the params
        /// of the top view are `Params` for a view's own action and its
        /// `requires`, and the action is given `G` (`void` for nothing): a
        /// condition the machine declares, which reads only what the place
        /// has, each as its function takes it there. An app action reads
        /// the params it is given, and the projections of them.
        fn condition(
            comptime c: Self,
            comptime at: []const u8,
            comptime name: ?def.Name,
            comptime place: Place,
            comptime Params: ?type,
            comptime G: type,
        ) ?[]const u8 {
            const n = @tagName(name orelse return null);
            const cond = for (c.d.conditions) |cond| {
                if (std.mem.eql(u8, @tagName(cond.name), n)) break cond;
            } else return say(at, "the conditions have no \"{s}\"", .{n});
            const types_of = @typeInfo(@TypeOf(@field(compiled.holds, n))).@"fn".param_types;
            for (cond.reads, types_of) |r, P| {
                const what = describe(r);
                const given = if (c.paramRead(r)) |param| G != void and @hasField(G, param) else false;
                switch (r.of) {
                    .context, .payload => if (place != .route)
                        return say(at, "the condition \"{s}\" reads {s}, which only a route has", .{ n, what }),
                    .@"error" => if (place != .route and place != .own and place != .requires) return say(
                        at,
                        "the condition \"{s}\" reads {s}, which only a route, a view's own action and its " ++
                            "`requires` have",
                        .{ n, what },
                    ),
                    .param, .params, .projection => if (place == .task or place == .source or
                        place == .opens or (place == .app and !given)) return say(
                        at,
                        "the condition \"{s}\" reads {s}, which {s} doesn't have",
                        .{ n, what, placeName(place) },
                    ),
                    .view, .window => if (place == .app) return say(
                        at,
                        "the condition \"{s}\" reads {s}, which {s} doesn't have",
                        .{ n, what, placeName(place) },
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
            if (place == .own) return c.nullParam(at, cond, Params.?, G);
            if (place == .app) return c.nullParam(at, cond, void, G);
            return null;
        }

        /// The param whose value `r` reads: a param's own, a projection's argument; null for
        /// the other variables and for a projection the machine doesn't declare.
        fn paramRead(comptime c: Self, comptime r: def.Read) ?[]const u8 {
            return switch (r.of) {
                .param => @tagName(r.name.?),
                .projection => if (c.projectionNamed(r.name.?)) |p| @tagName(p.of.name.?) else null,
                else => null,
            };
        }

        fn placeName(comptime place: Place) []const u8 {
            return switch (place) {
                .app => "an app action, which acts in no window,",
                .opens => "a dialog the model opens, over any view,",
                else => "a " ++ @tagName(place),
            };
        }

        /// The problem of the condition `cond`, which stands at `at` in an
        /// action of a view whose params are `Params`, given `G` (`void` for
        /// none of either), if it names its reasons and takes as a `T` a
        /// param the action is given as a `?T`, or the view holds as one:
        /// the function is not called for a null one, so no reason would say
        /// why the action is not offered.
        fn nullParam(
            comptime c: Self,
            comptime at: []const u8,
            comptime cond: def.Condition,
            comptime Params: type,
            comptime G: type,
        ) ?[]const u8 {
            if (cond.why == null or (Params == void and G == void)) return null;
            const types_of = @typeInfo(@TypeOf(@field(compiled.holds, @tagName(cond.name)))).@"fn".param_types;
            for (cond.reads, types_of) |r, P| {
                const T = P orelse continue;
                switch (r.of) {
                    .param => {
                        const Held = heldBy(G, Params, @tagName(r.name.?)) orelse continue;
                        const V = @FieldType(Held, @tagName(r.name.?));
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
                        const Held = heldBy(G, Params, param) orelse continue;
                        if (@typeInfo(@FieldType(Held, param)) != .optional or T == ?p.type) continue;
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

        /// The struct a condition reads the param `name` from, in an action given `G` of a
        /// view whose params are `Params`: `G` where it has it, `Params` where it has it, and
        /// null for neither.
        fn heldBy(comptime G: type, comptime Params: type, comptime name: []const u8) ?type {
            if (G != void and @hasField(G, name)) return G;
            if (Params != void and @hasField(Params, name)) return Params;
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

        // ---- 1a. the questions ----

        /// Is the view `v` named in the `asks` of an operation?
        fn asked(comptime c: Self, comptime v: usize) bool {
            for (c.t.operations) |op| for (op.asks) |a| if (a == v) return true;
            return false;
        }

        /// An operation's `asks` names views the machine has, each once; an operation that
        /// asks is blocking or detached, and cancellable, and lists no effect called `ask` or
        /// `asked`, the names of its question in `step`. A view it asks with is a dialog with
        /// no `requires` and no global actions, has an action that answers and one that
        /// cancels, and its other actions stay, quit or close the window. No target opens it,
        /// so its params are those `step` gives with `ask` alone. `.answer` and `.cancel` are
        /// the `do` of an action of such a view, and nothing else.
        fn asking(comptime c: Self) ?[]const u8 {
            const d = c.d;
            const t = c.t;
            for (d.operations, t.operations) |o, op| {
                const at = "operations." ++ @tagName(o.name) ++ ".asks";
                var named: []const []const u8 = &.{};
                for (o.asks) |v| {
                    const here = at ++ "." ++ @tagName(v);
                    if (indexOfName(namesOf(d.views), @tagName(v)) == null)
                        return say(here, "the machine has no such view", .{});
                    if (contains(named, @tagName(v))) return say(here, "the view is already listed", .{});
                    named = named ++ .{@tagName(v)};
                }
                if (op.asks.len == 0) continue;
                if (op.mode == .concurrent) return say(at, "a concurrent operation never navigates, so it asks " ++
                    "nothing: a call that asks is blocking or detached", .{});
                if (!op.cancellable)
                    return say(at, "a question can be cancelled, so an operation that asks is cancellable", .{});
                for (o.effects) |e| if (contains(&.{ "ask", "asked" }, @tagName(e))) return say(
                    "operations." ++ @tagName(o.name) ++ ".effects." ++ @tagName(e),
                    "an operation that asks lists no effect called \"{s}\": its question is called so in `step`",
                    .{@tagName(e)},
                );
            }
            for (d.views, 0..) |v, vi| {
                const at = "views." ++ @tagName(v.name);
                if (!c.asked(vi)) {
                    for (v.actions) |a| if (endsQuestion(a.do)) return say(
                        at ++ ".actions." ++ @tagName(a.name),
                        "it answers or cancels a question, but no operation asks with the view",
                        .{},
                    );
                    continue;
                }
                if (v.kind != .dialog) return say(at, "a view an operation asks with is a dialog", .{});
                if (v.requires != null) return say(at, "a view an operation asks with has no requires: it " ++
                    "stays while its call asks", .{});
                if (v.global) return say(at, "a view an operation asks with takes no global actions but the " ++
                    "ones that quit and close", .{});
                var answers = false;
                var cancels = false;
                for (v.actions) |a| {
                    answers = answers or a.do.where == .answer;
                    cancels = cancels or a.do.where == .cancel;
                    switch (a.do.where) {
                        .answer, .cancel, .stay, .quit, .close => {},
                        else => return say(at ++ ".actions." ++ @tagName(a.name), "an action of a view an " ++
                            "operation asks with answers, cancels, stays, quits or closes the window: it is " ++
                            "left by the end of its question alone", .{}),
                    }
                }
                if (!answers) return say(at, "a view an operation asks with needs an action that answers", .{});
                if (!cancels) return say(at, "a view an operation asks with needs an action that cancels", .{});
            }
            // Anywhere but the `do` of an action of a view, `.answer` and `.cancel` compile to `.stay`.
            for (c.definedTargets()) |x| if (endsQuestion(x.target)) return say(
                x.at,
                ".answer and .cancel are the do of an action of a view an operation asks with",
                .{},
            );
            for (c.allTargets()) |x| switch (x.target) {
                .view => |v| if (c.asked(v)) return say(x.at, "it opens {s}, which an operation asks with: " ++
                    "only its call opens it", .{t.views[v].name}),
                else => {},
            };
            return null;
        }

        // ---- 1b. the quit ----

        /// The operation a quit runs first (`at_quit`) quits after it: its `then` is `.quit`. It
        /// runs at a quit and nowhere else, so no action, route, `then`, error route or task
        /// reaches it; it runs in the window the quit is in, beside every call, so it takes no
        /// params and names no mode; and however its call ends, the quit goes on or is
        /// withdrawn, so it has no error routes.
        fn quits(comptime c: Self) ?[]const u8 {
            const d = c.d;
            const q = c.t.at_quit orelse return null;
            const o = d.operations[q];
            const at = "operations." ++ @tagName(o.name);
            const first = "a quit runs it first";
            if (o.then.where != .quit) return say(at, first ++ ", and quits after it: its `then` is .quit", .{});
            if (o.errors.len != 0) return say(at ++ ".errors", first ++ ": however its call ends, the quit goes " ++
                "on, or is withdrawn where it ends Cancelled, so it has no error routes", .{});
            if (o.params != null) return say(at, first ++ " in the window the quit is in: it takes no params", .{});
            if (o.mode != .blocking) return say(at, first ++ ", beside every call, holding no slot: it names " ++
                "no mode", .{});
            for (c.allTargets()) |x| switch (x.target) {
                .operation => |op| if (op == q) return say(x.at, "it reaches {s}, which a quit runs first, at " ++
                    "the quit and nowhere else", .{@tagName(o.name)}),
                else => {},
            };
            for (d.tasks) |task| if (std.mem.eql(u8, @tagName(task.op), @tagName(o.name))) return say(
                "tasks." ++ @tagName(task.name),
                "it runs {s}, which a quit runs first, at the quit and nowhere else",
                .{@tagName(o.name)},
            );
            return null;
        }

        // ---- 1c. the actions that cancel ----

        /// `.cancelOf` is the `do` of an action, of a view, global or the app's, and nothing
        /// else, and the target after it is none of `.answer`, `.cancel` and `.cancelOf`. The
        /// operation it names can be cancelled, and a call of it is made where the action is
        /// taken: in a kind of window a view that takes it is shown in, or in no window for an
        /// app action, which acts in none. Where a call of it holds the slot, a blocking or
        /// detached one, the target after it starts no blocking or detached operation and
        /// reopens no window: the call that ends holds the slot until it has ended. In a view an
        /// operation asks with, it is refused with the other targets (`asking`).
        fn cancelling(comptime c: Self) ?[]const u8 {
            const t = c.t;
            for (m.targetsOf(t)) |x| {
                // The start of the one window of a machine that names none is `start`.
                const target = c.defined(x.place) orelse switch (x.place) {
                    .action => |a| c.viewDo(a),
                    else => continue,
                };
                const is_do = x.place == .action and !x.place.action.then;
                const after = if (is_do and target.where == .cancel_of) target.at.?.* else target;
                if (holdsCancel(after)) return say(c.targetName(x.place), "a .cancelOf is the do of an action " ++
                    "alone, and holds no other", .{});
                if (target.where == .cancel_of and endsQuestion(after)) return say(
                    c.targetName(x.place),
                    ".cancelOf goes on at a target that ends no question: .answer and .cancel are those of a " ++
                        "view an operation asks with",
                    .{},
                );
            }
            const reached = places(t);
            for (m.targetsOf(t)) |x| {
                const a = switch (x.place) {
                    .action => |a| if (a.then) continue else a,
                    else => continue,
                };
                const x_do = actionAt(t, a).do;
                const op_index = x_do.cancels() orelse continue;
                const op = t.operations[op_index];
                const at = c.targetName(x.place);
                if (!op.cancellable) return say(at, "a call of {s} can't be cancelled, so no action cancels it", .{
                    op.name,
                });
                const made = reached[t.views.len + t.routes.len + op_index];
                // The kinds of windows the action is taken in: those of the views that take it.
                var kinds: Places = .{};
                switch (a.of) {
                    .app => {},
                    .view => |v| for (t.views[v].kinds) |k| {
                        kinds.kinds |= Places.of(k).kinds;
                    },
                    .global => for (t.views) |v| if (inherits(v, t.global[a.place])) for (v.kinds) |k| {
                        kinds.kinds |= Places.of(k).kinds;
                    },
                }
                if (a.of == .app and !made.none) return say(at, "a call of {s} is made in a window alone, and an " ++
                    "app action cancels those made in none", .{op.name});
                if (a.of != .app and made.kinds & kinds.kinds == 0) return say(at, "no call of {s} is made in a " ++
                    "window the action is taken in, so it has none to cancel", .{op.name});
                if (op.mode != .concurrent and startsExclusive(t, x_do.goes(), null)) return say(
                    at,
                    "it goes on to start a blocking or detached operation, or to reopen the window, where a call " ++
                        "of {s} holds the window's slot until it ends",
                    .{op.name},
                );
            }
            return null;
        }

        // ---- 1c. the tasks a way starts and stops ----

        /// Each name in the `starts` and the `stops` of an action or an operation is a task, once
        /// in its list. A task of a kind is started and stopped by an action of a view of that
        /// kind, and by an operation every call of which is made in a window of that kind
        /// (`places`); the app's tasks from anywhere. A task in `stops` runs a cancellable
        /// operation. The operation a task runs, and the one a quit runs first, name neither
        /// list: no task starts or stops a task, and a quit stops every call.
        fn beside(comptime c: Self) ?[]const u8 {
            const d = c.d;
            const t = c.t;
            for (t.tasks) |task| {
                const o = t.operations[task.operation];
                if (o.starts.len + o.stops.len != 0) return say(
                    "operations." ++ o.name ++ if (o.starts.len != 0) ".starts" else ".stops",
                    "the task {s} runs it, and a task's call starts and stops no task",
                    .{task.name},
                );
            }
            if (t.at_quit) |q| {
                const o = t.operations[q];
                if (o.starts.len + o.stops.len != 0) return say(
                    "operations." ++ o.name ++ if (o.starts.len != 0) ".starts" else ".stops",
                    "a quit runs it first, and stops every call: it starts and stops no task",
                    .{},
                );
            }
            const reached = places(t);
            for (d.operations, 0..) |o, oi| {
                const made = reached[t.views.len + t.routes.len + oi];
                const at = "operations." ++ @tagName(o.name);
                const lists: Beside = .{ .at = at, .starts = o.starts, .stops = o.stops };
                if (c.besideOf(lists, made, made_in, made_rule)) |p| return p;
            }
            for (d.views, t.views) |v, tv| for (v.actions) |a| {
                const lists: Beside = .{
                    .at = "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name),
                    .starts = a.starts,
                    .stops = a.stops,
                };
                if (c.besideOf(lists, kindsOf(tv.kinds), taken_in, taken_rule)) |p| return p;
            };
            for (d.global, t.global) |a, g| {
                var kinds: Places = .{};
                for (t.views) |v| if (inherits(v, g)) for (v.kinds) |k| {
                    kinds.kinds |= Places.of(k).kinds;
                };
                const at = "global.actions." ++ @tagName(a.name);
                const lists: Beside = .{ .at = at, .starts = a.starts, .stops = a.stops };
                if (c.besideOf(lists, kinds, taken_in, taken_rule)) |p| return p;
            }
            for (d.app) |a| {
                const at = "app.actions." ++ @tagName(a.name);
                const lists: Beside = .{ .at = at, .starts = a.starts, .stops = a.stops };
                if (c.besideOf(lists, .of(null), taken_in, taken_rule)) |p| return p;
            }
            return null;
        }

        const made_in = "a call of the operation is made in";
        const made_rule = "an operation starts and stops the tasks of the kind every call of it is made in";
        const taken_in = "the action is taken in";
        const taken_rule = "an action starts and stops the tasks of the kind of window it is taken in";

        /// The lists of the tasks a way starts and stops, and where they stand.
        const Beside = struct { at: []const u8, starts: []const def.Name, stops: []const def.Name };

        /// The problem of the lists of a way that runs in the places `in`, null for none: `where`
        /// says where it runs, and `rule` what it starts and stops.
        fn besideOf(
            comptime c: Self,
            comptime lists: Beside,
            comptime in: Places,
            comptime where: []const u8,
            comptime rule: []const u8,
        ) ?[]const u8 {
            const t = c.t;
            for ([_][]const def.Name{ lists.starts, lists.stops }, [_][]const u8{ "starts", "stops" }) |list, field| {
                var named: []const []const u8 = &.{};
                for (list) |name| {
                    const here = lists.at ++ "." ++ field ++ "." ++ @tagName(name);
                    const ti = indexOfName(namesOf(c.d.tasks), @tagName(name)) orelse
                        return say(here, "the machine has no such task", .{});
                    if (contains(named, @tagName(name))) return say(here, "the task is already listed", .{});
                    named = named ++ .{@tagName(name)};
                    const task = t.tasks[ti];
                    if (task.window) |k| {
                        const other: ?[]const u8 = if (in.none)
                            "no window"
                        else for (0..t.windows.len) |o| {
                            if (o != k and in.has(o)) break "a window of " ++ t.windows[o].name;
                        } else null;
                        if (other) |place| return say(
                            here,
                            "{s} is a task of {s}, and {s} {s}: {s}, and the app's",
                            .{ task.name, t.windows[k].name, where, place, rule },
                        );
                    }
                    const op = t.operations[task.operation];
                    if (std.mem.eql(u8, field, "stops") and !op.cancellable)
                        return say(here, "a call of {s} can't be cancelled, so nothing stops it", .{op.name});
                }
            }
            return null;
        }

        /// The places of a view shown in the kinds `kinds`.
        fn kindsOf(comptime kinds: []const m.Index) Places {
            var out: Places = .{};
            for (kinds) |k| out.kinds |= Places.of(k).kinds;
            return out;
        }

        // ---- 1d. the dialogs the model opens ----

        /// A view that names `opens` is a dialog without `requires`, and no view an operation
        /// asks with. Its condition is one the machine declares, and reads no param, params,
        /// projection or error: it opens over any view. `in` names each kind once; it is named
        /// where the machine names windows, and left out where it names none. No target opens
        /// the view, and no action it takes goes `.back`, `.home` or `.replace`s: it is left
        /// when its condition stops holding, and would open again at once.
        fn modelOpens(comptime c: Self) ?[]const u8 {
            const d = c.d;
            const t = c.t;
            for (d.views, t.views, 0..) |v, tv, vi| {
                const o = v.opens orelse continue;
                const at = "views." ++ @tagName(v.name);
                if (v.kind != .dialog) return say(at, "a view the model opens is a dialog", .{});
                if (v.requires != null)
                    return say(at, "a view the model opens has no requires: its condition is that", .{});
                if (c.asked(vi)) return say(at, "a view an operation asks with is opened by its call alone", .{});
                if (c.condition(at ++ ".opens", o.when, .opens, null, void)) |p| return p;
                if (d.windows.len == 0 and o.in.len != 0) return say(
                    at ++ ".opens.in",
                    "the machine names no windows: the view opens in its one window, and `in` is left out",
                    .{},
                );
                if (d.windows.len != 0 and o.in.len == 0)
                    return say(at ++ ".opens.in", "the machine names windows: `in` names the kinds it opens in", .{});
                var named: []const []const u8 = &.{};
                for (o.in) |k| {
                    if (contains(named, @tagName(k)))
                        return say(at ++ ".opens.in." ++ @tagName(k), "the kind is already listed", .{});
                    named = named ++ .{@tagName(k)};
                }
                for (tv.accepts) |info| {
                    if (info.app) continue;
                    switch (info.def.do.goes()) {
                        .back, .home, .replace => {},
                        else => continue,
                    }
                    const action = if (info.source != null)
                        at ++ ".actions." ++ @tagName(v.actions[info.place].name)
                    else
                        "global.actions." ++ @tagName(d.global[info.place].name) ++ " (taken in " ++
                            @tagName(v.name) ++ ")";
                    return say(action, "a view the model opens is left when its condition stops holding", .{});
                }
            }
            for (c.allTargets()) |x| switch (x.target) {
                .view => |v| if (m.openedOf(t, v) != null) return say(
                    x.at,
                    "it opens {s}, which the model opens: only its condition opens it",
                    .{t.views[v].name},
                ),
                else => {},
            };
            return null;
        }

        /// The `do` of the action of a view at `a`, as the author wrote it.
        fn viewDo(comptime c: Self, comptime a: m.Place.ActionPlace) def.Target {
            return c.d.views[a.of.view].actions[a.place].do;
        }

        /// Is `target`, or one it holds, a `.cancelOf`?
        fn holdsCancel(comptime target: def.Target) bool {
            if (target.where == .cancel_of) return true;
            const inner = target.at orelse return false;
            return holdsCancel(inner.*);
        }

        fn endsQuestion(comptime target: def.Target) bool {
            return target.where == .answer or target.where == .cancel;
        }

        /// A target as the author wrote it, with where it stands.
        const Defined = struct { at: []const u8, target: def.Target };

        /// Every target of `d` but the `do` of an action of a view, and the targets they hold.
        fn definedTargets(comptime c: Self) []const Defined {
            var out: []const Defined = &.{};
            for (m.targetsOf(c.t)) |x| if (c.defined(x.place)) |target| {
                out = out ++ .{Defined{ .at = c.targetName(x.place), .target = target }};
            };
            var i = 0;
            while (i < out.len) : (i += 1) if (out[i].target.at) |inner| {
                out = out ++ .{Defined{ .at = out[i].at, .target = inner.* }};
            };
            return out;
        }

        /// The target at `place` as the author wrote it, null for the `do` of an action of a
        /// view and for the start of the kind `main` of a machine that names no windows.
        fn defined(comptime c: Self, comptime place: m.Place) ?def.Target {
            const d = c.d;
            return switch (place) {
                .start => d.start,
                .window_start => |k| if (d.windows.len == 0) null else d.windows[k].start,
                .action => |a| {
                    const action = switch (a.of) {
                        .global => d.global[a.place],
                        .app => d.app[a.place],
                        .view => |v| if (a.then) d.views[v].actions[a.place] else return null,
                    };
                    return if (a.then) action.then.? else action.do;
                },
                // A dialog the model opens goes back where its condition stops holding.
                .requires => |v| if (d.views[v].requires) |r| r.otherwise else .back,
                .route => |r| if (r.case) |i| d.routes[r.route].cases[i].do else d.routes[r.route].otherwise,
                .then => |o| d.operations[o].then,
                .operation_error => |e| d.operations[e.of].errors[e.place].do,
                .kind_error => |e| d.windows[e.of].errors[e.place].do,
                .machine_error => |e| d.errors[e].do,
            };
        }

        /// The name of `place` in a problem: the field of the machine that holds it.
        fn targetName(comptime c: Self, comptime place: m.Place) []const u8 {
            const d = c.d;
            const t = c.t;
            return switch (place) {
                .start => "start",
                .window_start => |k| "windows." ++ t.windows[k].name ++ ".start",
                .action => |a| switch (a.of) {
                    .global => "global.actions." ++ @tagName(d.global[a.place].name),
                    .app => "app.actions." ++ @tagName(d.app[a.place].name),
                    .view => |v| "views." ++ @tagName(d.views[v].name) ++ ".actions." ++
                        @tagName(d.views[v].actions[a.place].name),
                },
                .requires => |v| "views." ++ @tagName(d.views[v].name) ++
                    if (d.views[v].requires != null) ".requires" else ".opens",
                .route => |r| "routes." ++ t.routes[r.route].name,
                .then => |o| "operations." ++ t.operations[o].name,
                .operation_error => |e| "operations." ++ t.operations[e.of].name ++ ".errors." ++
                    @tagName(d.operations[e.of].errors[e.place].name),
                .kind_error => |e| c.fallbackName(e.of, .{ .of = .kind, .place = e.place }),
                .machine_error => |e| c.fallbackName(null, .{ .of = .machine, .place = e }),
            };
        }

        // ---- 2. reachability ----

        fn reachability(comptime c: Self) ?[]const u8 {
            const reached = places(c.t);
            for (reached, 0..) |p, n| if (p.kinds == 0 and !p.none)
                return say(c.nodeName(n), "can't be reached from \"start\", an app action or a task", .{});
            if (c.unusedFallback(routedPlaces(c.t))) |p| return p;
            var opened: [c.t.windows.len]bool = @splat(false);
            for (c.allTargets()) |x| if (kindOpened(x.target)) |k| {
                opened[k] = true;
            };
            for (opened, c.t.windows) |yes, k| if (!yes)
                return say("windows." ++ k.name, "no target opens a window of the kind", .{});
            return null;
        }

        /// A fallback route is a way on only from an operation that leaves an error to it, in a
        /// place its call follows its routes in (`fallbacksOf`, `routedPlaces`): one of a kind
        /// from an operation reached in a window of the kind, one of the machine's from one
        /// reached anywhere. One that none leaves an error to is reached by nothing, as a view is
        /// that nothing reaches; a task's call follows no route.
        fn unusedFallback(comptime c: Self, comptime reached: []const Places) ?[]const u8 {
            const t = c.t;
            const before = t.views.len + t.routes.len;
            for (c.d.windows, 0..) |k, ki| for (k.errors, 0..) |e, i| {
                const used = for (0..t.operations.len) |oi| {
                    if (reached[before + oi].has(ki) and takes(fallbacksOf(t, oi, ki), .kind, i)) break true;
                } else false;
                if (!used) return say(
                    "windows." ++ @tagName(k.name) ++ ".errors." ++ @tagName(e.name),
                    "no operation of a window of {s} leaves an error to it",
                    .{@tagName(k.name)},
                );
            };
            for (c.d.errors, 0..) |e, i| {
                const used = for (0..t.operations.len) |oi| {
                    const in = for (reached[before + oi].each()) |kind| {
                        if (takes(fallbacksOf(t, oi, kind), .machine, i)) break true;
                    } else false;
                    if (in) break true;
                } else false;
                if (!used) return say("errors." ++ @tagName(e.name), "no operation leaves an error to it", .{});
            }
            return null;
        }

        /// Is the route at `place` of the list `of` among `taken`?
        fn takes(comptime taken: []const m.RouteTaken, comptime of: m.RouteOf, comptime place: usize) bool {
            for (taken) |x| if (x.of == of and x.place == place) return true;
            return false;
        }

        // ---- 2a. the windows ----

        /// A target of the tables, with where it stands.
        const Found = struct { at: []const u8, target: m.Target };

        /// Every target of the tables, each with where it stands, and the targets it holds:
        /// the inner one of a `replace` and of an `.openAt`.
        fn allTargets(comptime c: Self) []const Found {
            return c.foundAt(m.withHeld(m.targetsOf(c.t)));
        }

        /// The targets `placed`, each with the name of where it stands.
        fn foundAt(comptime c: Self, comptime placed: []const m.Placed) []const Found {
            var out: []const Found = &.{};
            for (placed) |x| out = out ++ found(c.targetName(x.place), x.target);
            return out;
        }

        fn found(comptime at: []const u8, comptime target: m.Target) []const Found {
            return &.{.{ .at = at, .target = target }};
        }

        /// The action at `a` among the actions of the tables.
        fn actionAt(comptime t: *const m.Tables, comptime a: m.Place.ActionPlace) m.Action {
            return switch (a.of) {
                .global => t.global[a.place],
                .app => t.app[a.place].def.*,
                .view => |v| t.views[v].actions[a.place],
            };
        }

        /// The kinds, the targets of the windows and the places reached in no window: a kind
        /// is named once, with params and a state that are structs; a machine that names no
        /// windows closes none; one global action closes a window at most; a `.reopen` is
        /// reached from an action or an operation, and an `.openAt` opens a kind whose
        /// `start` can't take the slot before a view; and what runs in no window goes on
        /// to no view, nor to `.back`, `.home`, `.replace`, `.reopen` or `.close`.
        fn windows(comptime c: Self) ?[]const u8 {
            const d = c.d;
            const t = c.t;
            if (d.windows.len > max_kinds)
                return say("windows", "a machine names {d} kinds of windows at most", .{max_kinds});
            var names: []const []const u8 = &.{};
            for (d.windows) |k| {
                const at = "windows." ++ @tagName(k.name);
                if (contains(names, @tagName(k.name))) return say(at, "the name is already defined", .{});
                names = names ++ .{@tagName(k.name)};
                for (.{ k.params, k.state }) |T| if (T) |S| {
                    if (@typeInfo(S) != .@"struct") return say(at, "{s} must be a struct", .{@typeName(S)});
                };
            }
            var closers = 0;
            for (d.global) |a| closers += @intFromBool(a.do.where == .close);
            if (closers > 1) return say("global", "one global action closes a window at most", .{});
            if (c.reopensWith()) |p| return p;
            const all = c.allTargets();
            if (d.windows.len == 0) for (all) |x| if (x.target == .close) return say(
                x.at,
                "the machine names no windows: its one window is never closed",
                .{},
            );
            // A `.reopen` needs the window an action or an operation is in.
            var starts: []const Found = &.{};
            for (m.targetsOf(t)) |x| if (x.place == .start or x.place == .window_start) {
                starts = starts ++ found(c.targetName(x.place), x.target);
            };
            for (all) |x| switch (x.target) {
                .open_at, .open_with => |o| starts = starts ++ found(x.at, o.target.*),
                else => {},
            };
            for (starts) |s| if (reachesReopen(t, s.target, &.{})) return say(
                s.at,
                "it reaches a .reopen with no action or operation on the way, which has no window to reopen",
                .{},
            );
            for (all) |x| if (x.target == .open_at) {
                const k = x.target.open_at.kind;
                if (startsExclusive(t, t.windows[k].start, null)) return say(
                    x.at,
                    "it opens {s} at a target, but the kind's start can take the window's slot before a view",
                    .{t.windows[k].name},
                );
            };
            // What runs in no window goes on to no target that needs one: a task's call goes on
            // to none.
            const reached = routedPlaces(t);
            const operations = t.views.len + t.routes.len;
            var none: []const Found = &.{};
            for (m.targetsOf(t)) |x| if (switch (x.place) {
                .start => true,
                .action => |a| a.of == .app,
                .route => |r| reached[t.views.len + r.route].none,
                .then => |oi| reached[operations + oi].none,
                .operation_error => |e| reached[operations + e.of].none,
                else => false,
            }) {
                none = none ++ found(c.targetName(x.place), x.target);
            };
            // Of the machine's routes, those an operation that runs in no window leaves an error to.
            for (t.operations, 0..) |op, oi| if (reached[operations + oi].none) {
                for (fallbacksOf(t, oi, null)) |f| none = none ++ found(
                    c.fallbackName(null, f) ++ " (from operations." ++ op.name ++ ")",
                    t.errors[f.place].target,
                );
            };
            for (none) |x| {
                // A `.cancelOf` goes on at its target.
                const goes = x.target.goes();
                const needs: ?[]const u8 = switch (goes) {
                    .view => |v| "the view " ++ t.views[v].name,
                    .over => |o| "an .over of the view " ++ t.views[o.view].name,
                    .back, .home, .replace, .reopen, .close => "." ++ @tagName(goes),
                    .reopen_with => ".reopenWith",
                    else => null,
                };
                if (needs) |what| return say(
                    x.at,
                    "it goes on to {s} where it runs in no window: from the start, an app action or an app task",
                    .{what},
                );
            }
            return c.windowReads(reached);
        }

        /// What an `.over` goes on at keeps the view it shows: it reaches no `.back`, `.home`,
        /// `.replace`, `.quit`, `.close`, target of the windows or main view, nor a view whose
        /// kind closes the first as it opens, through the cases and the `otherwise` of its routes
        /// and the `then` of its operations of every mode. The error routes of those operations
        /// are not followed: one may undo the view. An action whose `do` is an `.over` has no
        /// `then` of its own, which needs a `do` that is an operation.
        fn overs(comptime c: Self) ?[]const u8 {
            const t = c.t;
            for (c.allTargets()) |x| if (x.target == .over) {
                const o = x.target.over;
                if (overUndoes(t, o.view, o.target.*, &.{})) |what| return say(
                    x.at,
                    "the target it goes on at over {s} reaches {s}, which undoes the view it shows",
                    .{ t.views[o.view].name, what },
                );
            };
            return null;
        }

        /// What `target`, followed over the view `first`, reaches that undoes it, by its name;
        /// null where it reaches none. `seen` are the routes and the operations on the way, by node.
        fn overUndoes(
            comptime t: *const m.Tables,
            comptime first: m.Index,
            comptime target: m.Target,
            comptime seen: []const usize,
        ) ?[]const u8 {
            const rank = t.views[first].kind.rank();
            return switch (target) {
                .stay => null,
                .back, .home, .quit, .close => "." ++ @tagName(target),
                .replace => ".replace",
                .open, .open_at, .open_each, .open_with, .reopen, .reopen_with => "a target of the windows",
                .cancel_of => ".cancelOf",
                .view => |v| viewUndoes(t, rank, v),
                .over => |o| viewUndoes(t, rank, o.view) orelse overUndoes(t, o.view, o.target.*, seen),
                .route => |r| blk: {
                    const n = t.views.len + r;
                    if (std.mem.indexOfScalar(usize, seen, n) != null) break :blk null;
                    for (t.routes[r].cases ++ .{t.routes[r].otherwise}) |to| {
                        if (overUndoes(t, first, to, seen ++ .{n})) |what| break :blk what;
                    }
                    break :blk null;
                },
                .operation => |i| blk: {
                    const n = t.views.len + t.routes.len + i;
                    if (std.mem.indexOfScalar(usize, seen, n) != null) break :blk null;
                    break :blk overUndoes(t, first, t.operations[i].then, seen ++ .{n});
                },
            };
        }

        /// The name of the view `v` where it closes a view of `rank` as it opens over it: a main
        /// view, a dialog over a transient view, a transient view over one of its rank or higher.
        fn viewUndoes(comptime t: *const m.Tables, comptime rank: u2, comptime v: m.Index) ?[]const u8 {
            const kind = t.views[v].kind;
            const closed = switch (kind) {
                .main => true,
                .dialog => rank != 0,
                .foldout, .popover, .menu => rank != 0 and kind.rank() <= rank,
            };
            return if (closed) "the " ++ @tagName(kind) ++ " view " ++ t.views[v].name else null;
        }

        /// A `.reopenWith` is the `then` of a blocking operation, its own or that of an action
        /// that sends to it, and nowhere else: what it reopens the window with is read from the
        /// call that ended, which a detached or a concurrent operation has not when it follows
        /// its `then`. The `.reopenWith`s of one operation name one kind.
        fn reopensWith(comptime c: Self) ?[]const u8 {
            const t = c.t;
            // A `then`, with the operation it follows, null for an action's whose `do` is none.
            const Then = struct { at: []const u8, target: m.Target, op: ?m.Index };
            var thens: []const Then = &.{};
            var others: []const m.Placed = &.{};
            for (m.targetsOf(t)) |x| {
                const op: ?m.Index = switch (x.place) {
                    .then => |oi| oi,
                    .action => |a| if (a.then) operationOf(actionAt(t, a).do) else {
                        others = others ++ .{x};
                        continue;
                    },
                    else => {
                        others = others ++ .{x};
                        continue;
                    },
                };
                thens = thens ++ .{Then{ .at = c.targetName(x.place), .target = x.target, .op = op }};
                // What a `.replace`, an `.openAt` and an `.openWith` go on to is no `then`.
                switch (x.target) {
                    .replace => |inner| others = others ++ .{m.Placed{ .place = x.place, .target = inner.* }},
                    .open_at, .open_with => |o| others = others ++ .{
                        m.Placed{ .place = x.place, .target = o.target.* },
                    },
                    .over => |o| others = others ++ .{m.Placed{ .place = x.place, .target = o.target.* }},
                    else => {},
                }
            }
            for (c.foundAt(m.withHeld(others))) |x| if (foundKind(x.target) != null) return say(
                x.at,
                "a {s} is the then of an operation alone: it {s} with what the call that ended found",
                .{
                    foundName(x.target),
                    if (x.target == .open_with) "opens a window" else "reopens the window",
                },
            );
            for (thens) |x| if (foundKind(x.target)) |named| if (x.op) |oi| {
                if (t.operations[oi].mode != .blocking) return say(
                    x.at,
                    "a {s} follows a blocking operation alone: a {t} one follows its then when its call is " ++
                        "made, before the call found anything",
                    .{ foundName(x.target), t.operations[oi].mode },
                );
                const kind = reopenWithKinds(t)[oi].?;
                if (named != kind) return say(
                    x.at,
                    "a {s} of {s} where another then of {s} reopens {s}: the params of a call reopen one kind",
                    .{ foundName(x.target), t.windows[named].name, t.operations[oi].name, t.windows[kind].name },
                );
            };
            return null;
        }

        /// The name of a target `foundKind` gives a kind of.
        fn foundName(comptime target: m.Target) []const u8 {
            return if (target == .open_with) ".openWith" else ".reopenWith";
        }

        /// Does `target` reach a `.reopen` through routes alone?
        fn reachesReopen(comptime t: *const m.Tables, comptime target: m.Target, comptime seen: []const usize) bool {
            return switch (target) {
                .reopen => true,
                .replace => |inner| reachesReopen(t, inner.*, seen),
                .over => |o| reachesReopen(t, o.target.*, seen),
                .cancel_of => |x| reachesReopen(t, x.target.*, seen),
                .route => |ri| {
                    if (std.mem.indexOfScalar(usize, seen, ri) != null) return false;
                    for (t.routes[ri].cases ++ .{t.routes[ri].otherwise}) |to| {
                        if (reachesReopen(t, to, seen ++ .{ri})) return true;
                    }
                    return false;
                },
                else => false,
            };
        }

        /// What the conditions read of a window, where they stand: what stands in no window,
        /// an app action, a task or a source of the app and a route reached there, reads
        /// nothing of one; and a variable `.window` has one type in every kind it is read in.
        fn windowReads(comptime c: Self, comptime reached: []const Places) ?[]const u8 {
            const reads = windowReadsOf(c.d, c.t, reached);
            for (reads) |read| if (read.problem) |p| return p;
            for (reads) |read| {
                const path = read.path;
                // Every kind the variable is read in, wherever it is read.
                var all: u64 = 0;
                for (reads) |other| if (std.mem.eql(u8, other.path, path)) {
                    all |= other.kinds;
                };
                const T = windowFieldType(c.d, all, path) orelse return say(
                    read.at,
                    "it reads the window's {s}, which the state of no kind it stands in has",
                    .{path},
                );
                for (c.t.windows, 0..) |k, ki| if (read.kinds >> ki & 1 != 0) {
                    const F = fieldAt(kindState(c.d, ki), path) orelse return say(
                        read.at,
                        "it reads the window's {s}, which the state of {s} doesn't have",
                        .{ path, k.name },
                    );
                    if (F != T) return say(read.at, "it reads the window's {s}, a {s} in {s} but a {s} elsewhere; " ++
                        "a value of a window's state has one type in every kind it is read in", .{
                        path,
                        @typeName(F),
                        k.name,
                        @typeName(T),
                    });
                };
            }
            return null;
        }

        // ---- 2b. the app's error ----

        /// The model of the app's error is a struct, and of a machine where an operation's error
        /// can stay the app's (`failedInTheApp`): elsewhere no model would be built.
        fn appError(comptime c: Self) ?[]const u8 {
            const T = c.d.app_error_model orelse return null;
            if (@typeInfo(T) != .@"struct")
                return say("app_error_model", "the model of the app's error is a struct, not {s}", .{@typeName(T)});
            if (failedInTheApp(c.t).len == 0) return "app_error_model: no operation's error stays the app's";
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
            const reached = routedPlaces(c.t);
            for (c.d.operations, c.t.operations, 0..) |o, op, oi| {
                if (op.mode != .detached) continue;
                any = true;
                if (startsExclusive(c.t, op.then, null)) return say("operations." ++ op.name, exclusive, .{});
                for (o.errors, op.errors) |e, route| if (closes(route.target)) return say(
                    "operations." ++ op.name ++ ".errors." ++ @tagName(e.name),
                    "the error route of a detached operation can't close a view",
                    .{},
                );
                // The fallback routes it takes where its call follows its routes.
                const at = reached[c.t.views.len + c.t.routes.len + oi];
                for (at.each()) |kind| for (fallbacksOf(c.t, oi, kind)) |f| {
                    if (closes(m.routeOf(c.t, oi, kind, f).target)) return say(
                        c.fallbackName(kind, f),
                        "the detached operation {s} leaves an error to it, so it can't close a view",
                        .{op.name},
                    );
                };
            }
            if (!any) return null;
            for (c.d.global, c.t.global) |a, action| {
                if (c.detachedThen("global.actions." ++ @tagName(a.name), action)) |p| return p;
            }
            for (c.d.app, c.t.app) |a, info| {
                if (c.detachedThen("app.actions." ++ @tagName(a.name), info.def.*)) |p| return p;
            }
            for (c.d.views, c.t.views) |v, view| for (v.actions, view.actions) |a, action| {
                if (c.detachedThen("views." ++ view.name ++ ".actions." ++ @tagName(a.name), action)) |p| return p;
            };
            return null;
        }

        /// Where the fallback route `f` of a call in a window of `kind`, or in none, stands.
        fn fallbackName(comptime c: Self, comptime kind: ?usize, comptime f: m.RouteTaken) []const u8 {
            return switch (f.of) {
                .kind => "windows." ++ @tagName(c.d.windows[kind.?].name) ++ ".errors." ++
                    @tagName(c.d.windows[kind.?].errors[f.place].name),
                .machine => "errors." ++ @tagName(c.d.errors[f.place].name),
                .operation => unreachable, // not a fallback
            };
        }

        fn detachedThen(comptime c: Self, comptime at: []const u8, comptime a: m.Action) ?[]const u8 {
            const then = a.then orelse return null;
            const oi = operationOf(a.do) orelse return null;
            if (c.t.operations[oi].mode != .detached) return null;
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
            // A window's params are the bottom of every context in it.
            var kind_required: [c.t.windows.len]Names = undefined;
            for (&kind_required, 0..) |*r, k| {
                r.* = if (d.windows.len == 0) 0 else fields(d.windows[k].params, .required);
            }
            const reached = places(c.t);

            for (d.views, c.t.views, 0..) |v, tv, vi| {
                // What every kind the view is shown in supplies.
                var window: Names = ~@as(Names, 0);
                for (kind_required, 0..) |r, k| if (reached[vi].has(k)) {
                    window &= r;
                };
                const own = view_required[vi] | window;
                for (d.global, c.t.global) |a, ta| if (inherits(tv, ta)) {
                    const at = "global.actions." ++ @tagName(a.name) ++ " (sent in " ++ @tagName(v.name) ++ ")";
                    const sent = supplied(a, own) | proven(vi, .global, a);
                    if (c.walk(at, ta, sent, &required, &kind_required)) |p| return p;
                };
                for (v.actions, tv.actions) |a, ta| {
                    const at = "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name);
                    const sent = supplied(a, own) | proven(vi, .own, a);
                    if (c.walk(at, ta, sent, &required, &kind_required)) |p| return p;
                }
                if (tv.requires) |otherwise| {
                    const at = "views." ++ @tagName(v.name) ++ ".requires";
                    if (c.follow(at, &.{otherwise}, window, &required, &kind_required)) |p| return p;
                }
                // A dialog the model opens holds no params but its window's.
                if (v.opens) |_| {
                    const at = "views." ++ @tagName(v.name) ++ ".opens";
                    const opens: m.Target = .{ .view = vi };
                    if (c.follow(at, &.{opens}, window, &required, &kind_required)) |p| return p;
                }
            }
            for (d.app, c.t.app) |a, info| {
                const at = "app.actions." ++ @tagName(a.name);
                const sent = supplied(a, 0) | proven(null, .app, a);
                if (c.walk(at, info.def.*, sent, &required, &kind_required)) |p| return p;
            }
            if (c.follow("start", &.{c.t.start}, 0, &required, &kind_required)) |p| return p;
            for (c.t.windows, kind_required) |k, r| {
                if (c.follow("windows." ++ k.name ++ ".start", &.{k.start}, r, &required, &kind_required)) |p| return p;
            }
            // A task's call follows no target: its operation alone gets what the task supplies.
            for (c.t.tasks) |task| {
                const given: Names = if (task.window) |k| kind_required[k] else 0;
                const missing = required[c.t.views.len + c.t.routes.len + task.operation] & ~given;
                if (missing != 0) return say("tasks." ++ task.name, "reaches {s} without its required params: {s}", .{
                    c.t.operations[task.operation].name,
                    listOf(missing),
                });
            }
            return null;
        }

        /// What the action `a` supplies when it is sent in a view that
        /// requires `view_required`: those, its constants, the fields its
        /// payload always has, and those it is always given.
        fn supplied(comptime a: def.Action, comptime view_required: Names) Names {
            return view_required | constantNames(a.params) | fields(a.payload, .required) | fields(a.given, .required);
        }

        /// The params the `when` of `a` proves where the view at `view` takes it, null for
        /// an app action, at `place`: each it is given, or the view holds, as a `?T`, that its
        /// condition holds for no value with null (`conditions.proven`).
        fn proven(comptime view: ?usize, comptime place: Place, comptime a: def.Action) Names {
            if (a.when == null) return 0;
            const at: ?compiled.View = if (view) |i| @fromBackingInt(i) else null;
            var out: Names = 0;
            for (compiled.conditions.proven(at, place, a)) |name| out |= bit(name);
            return out;
        }

        fn walk(
            comptime c: Self,
            comptime at: []const u8,
            comptime a: m.Action,
            comptime given: Names,
            comptime required: []const Names,
            comptime kind_required: []const Names,
        ) ?[]const u8 {
            const first: []const m.Target = if (a.then) |then| &.{ a.do, then } else &.{a.do};
            return c.follow(at, first, given, required, kind_required);
        }

        /// Follows every way from `first` and checks each view and operation
        /// on it against what the sender supplies, and the constants of each
        /// case or `otherwise` of a route the way takes, and each window
        /// opened or reopened against the params of its kind. A way ends at
        /// a view or a window opened, and goes on in the window at the target
        /// of an `.openAt`, with the params of its kind.
        fn follow(
            comptime c: Self,
            comptime at: []const u8,
            comptime first: []const m.Target,
            comptime sent: Names,
            comptime required: []const Names,
            comptime kind_required: []const Names,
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
                // A `.cancelOf` goes on at its target with what it was given.
                if (next.target == .cancel_of) {
                    todo = todo ++ .{Way{ .target = next.target.cancel_of.target.*, .given = given }};
                    continue;
                }
                // `.over` shows its view and goes on at its target, each with the one context.
                if (next.target == .over) {
                    const o = next.target.over;
                    todo = todo ++ .{
                        Way{ .target = .{ .view = o.view }, .given = given },
                        Way{ .target = o.target.*, .given = given },
                    };
                    continue;
                }
                // `.openWith` takes its params from the app core's `reopens`, and goes on in the
                // window with those of its kind.
                if (next.target == .open_with) {
                    const o = next.target.open_with;
                    todo = todo ++ .{Way{ .target = o.target.*, .given = given | kind_required[o.kind] }};
                    continue;
                }
                // `.openEach` takes its params from the app core's `opens`.
                const params_from: ?m.Index = switch (next.target) {
                    .open, .reopen => |k| k,
                    .open_at => |o| o.kind,
                    else => null,
                };
                if (params_from) |k| {
                    const missing = kind_required[k] & ~given;
                    if (missing != 0) return say(at, "reaches the window {s} without its required params: {s}", .{
                        c.t.windows[k].name,
                        listOf(missing),
                    });
                    // In the window it opens, with the params of its kind.
                    const in_window = given | kind_required[k];
                    if (next.target == .open_at)
                        todo = todo ++ .{Way{ .target = next.target.open_at.target.*, .given = in_window }};
                    continue;
                }
                const n = c.id(next.target) orelse continue;
                if (seen[n]) |before| if (given & before == before) continue;
                seen[n] = if (seen[n]) |before| before & given else given;
                const missing = required[n] & ~given;
                if (missing != 0) {
                    const name = c.nodeName(n);
                    return say(at, "reaches {s} without its required params: {s}", .{
                        name[std.mem.indexOfScalar(u8, name, '.').? + 1 ..], listOf(missing),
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
                // An operation's fallback routes, those it takes where its call follows its routes.
                for (successorsOf(c.t, n, routedPlaces(c.t)[n])) |to| {
                    todo = todo ++ .{Way{ .target = to, .given = given }};
                }
            }
            return null;
        }

        /// The names of the params of `names`, in a list.
        fn listOf(comptime names: Names) []const u8 {
            var list: []const u8 = "";
            for (context_names, 0..) |name, i| if (names >> i & 1 != 0) {
                list = list ++ (if (list.len == 0) "" else ", ") ++ name;
            };
            return list;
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

/// The first problem of the texts of `d` and of the words of each enum and
/// union among `types` and the types they hold (`wordsOf`), or null.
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
        if (wordProblem(Enum)) |p| return p;
    };
    return null;
}

/// The words of the enum or the tagged union `E`, by name: each public
/// function of `E` that takes a case alone and returns a `[]const u8`,
/// `fn (E) []const u8`, and for a union, whose words are those of its case,
/// `fn (std.meta.Tag(E)) []const u8`. `text` is one where it is declared.
pub fn wordsOf(comptime E: type) []const []const u8 {
    const Tag, const decls = switch (@typeInfo(E)) {
        .@"enum" => |info| .{ E, info.decl_names },
        .@"union" => |info| if (info.tag_type) |Tag| .{ Tag, info.decl_names } else return &.{},
        else => return &.{},
    };
    var out: []const []const u8 = &.{};
    for (decls) |name| if (@TypeOf(@field(E, name)) == fn (Tag) []const u8) {
        out = out ++ .{name};
    };
    return out;
}

/// The first problem of the words of `Enum`, or null: its `text` is a
/// word, and every word is a text for every case.
fn wordProblem(comptime Enum: type) ?[]const u8 {
    if (@hasDecl(Enum, "text")) {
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
    }
    const Tag = if (@typeInfo(Enum) == .@"union") std.meta.Tag(Enum) else Enum;
    for (wordsOf(Enum)) |word| for (@typeInfo(Tag).@"enum".field_names) |case| {
        if (textProblem(@field(Enum, word)(@field(Tag, case)))) |p|
            return say(@typeName(Enum) ++ "." ++ word, "of {s}: {s}", .{ case, p });
    };
    return null;
}

/// The words of a field of the form whose fields type is `F`, by name: each
/// public function of `F` that takes a field alone and returns a
/// `[]const u8`, `fn (std.meta.FieldEnum(F)) []const u8`, in the order `F`
/// declares them. `label` is one where it is declared.
pub fn fieldWordsOf(comptime F: type) []const []const u8 {
    const info = switch (@typeInfo(F)) {
        .@"struct" => |info| info,
        else => return &.{},
    };
    const Field = std.meta.FieldEnum(F);
    var out: []const []const u8 = &.{};
    for (info.decl_names) |name| if (@TypeOf(@field(F, name)) == fn (Field) []const u8) {
        out = out ++ .{name};
    };
    return out;
}

/// The first problem of the words of the fields of the forms of `d`
/// (`fieldWordsOf`), or null. A form whose fields type declares `label`
/// labels every field: each label is a text that is not empty, and a form
/// whose type declares none has no labels. Every other word is a text for
/// every field, which may be empty.
pub fn fieldWords(comptime d: def.Machine) ?[]const u8 {
    for (d.forms) |f| {
        const F = f.type;
        if (@typeInfo(F) != .@"struct") continue;
        const Field = std.meta.FieldEnum(F);
        if (@hasDecl(F, "label") and @TypeOf(F.label) != fn (Field) []const u8) return say(
            "forms." ++ @tagName(f.name) ++ ".label",
            "the label of a field is `pub fn label(field: std.meta.FieldEnum(@This())) []const u8`, not a {s}",
            .{@typeName(@TypeOf(F.label))},
        );
        for (fieldWordsOf(F)) |word| {
            const at = "forms." ++ @tagName(f.name) ++ "." ++ word;
            for (@typeInfo(F).@"struct".field_names) |field| {
                const text = @field(F, word)(@field(Field, field));
                if (std.mem.eql(u8, word, "label") and text.len == 0) return say(
                    at,
                    "of {s}: the label is empty; a form that declares labels labels every field",
                    .{field},
                );
                if (textProblem(text)) |p| return say(at, "of {s}: {s}", .{ field, p });
            }
        }
    }
    return null;
}

/// The first type of the machine named `Secret` among `T`, found at `at`, and the types it
/// holds, or null; `def.Secret` is the library's own. The header names that one
/// `<prefix>_Secret`, by which a shell knows a secret field, so no type of the machine has its
/// name.
pub fn ownSecret(comptime at: []const u8, comptime T: type, comptime seen: *[]const type) ?[]const u8 {
    if (T == def.Secret or std.mem.indexOfScalar(type, seen.*, T) != null) return null;
    seen.* = seen.* ++ .{T};
    switch (@typeInfo(T)) {
        .optional => |o| return ownSecret(at, o.child, seen),
        .pointer => |p| return ownSecret(at, p.child, seen),
        .@"struct", .@"union", .@"enum" => {
            const name = @typeName(T);
            if (std.mem.eql(u8, shortName(T), "Secret")) return say(
                at,
                "the type {s} is named as uim.Secret, whose C name <prefix>_Secret tells a shell that a " ++
                    "field is secret; a type of the machine is named otherwise",
                .{name},
            );
            const types = switch (@typeInfo(T)) {
                .@"struct" => |s| s.field_types,
                .@"union" => |u| u.field_types,
                else => &.{},
            };
            for (types) |F| if (ownSecret(at, F, seen)) |p| return p;
            return null;
        },
        else => return null,
    }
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
/// operations; null for `back`, `home`, `stay`, `quit` and the targets of
/// the windows.
fn nodeOf(comptime t: *const m.Tables, comptime target: m.Target) ?usize {
    return switch (target) {
        .view => |i| i,
        .route => |i| t.views.len + i,
        .operation => |i| t.views.len + t.routes.len + i,
        .replace => |inner| nodeOf(t, inner.*),
        .cancel_of => |x| nodeOf(t, x.target.*),
        // An `.over`'s view and what it goes on at are followed apart.
        .over => null,
        .back, .home, .stay, .quit, .open, .open_at, .open_each, .open_with, .reopen, .reopen_with, .close => null,
    };
}

/// The kind of window a target of the windows opens or reopens, null for
/// any other target.
pub fn kindOpened(comptime target: m.Target) ?m.Index {
    return switch (target) {
        .open, .open_each, .reopen, .reopen_with => |k| k,
        .open_at, .open_with => |o| o.kind,
        else => null,
    };
}

/// The places a node is reached in: the kinds of windows, a bit each, and
/// no window, where the machine's `start`, the app's actions and tasks and
/// what they lead to run.
pub const Places = struct {
    kinds: u64 = 0,
    none: bool = false,

    pub fn has(p: Places, kind: usize) bool {
        return p.kinds >> @intCast(kind) & 1 != 0;
    }

    /// The one place of a window of `kind`, or no window for null.
    pub fn of(kind: ?usize) Places {
        return if (kind) |k| .{ .kinds = @as(u64, 1) << @intCast(k) } else .{ .none = true };
    }

    /// Each place of `p`, a kind or null for no window, no window first.
    pub fn each(comptime p: Places) []const ?usize {
        var out: []const ?usize = if (p.none) &.{null} else &.{};
        for (0..max_kinds) |k| if (p.has(k)) {
            out = out ++ .{@as(?usize, k)};
        };
        return out;
    }
};

/// The fallback routes a call of the operation `op` of `t` takes in a window of the kind `kind`,
/// or in no window for null: the routes of the kind and of the machine that an error of the
/// machine, a closed set, reaches past the operation's own (`m.routeTaken`), each once, the
/// kind's first and each list in its order. None for an operation that routes every error itself,
/// and none for the one a quit runs first.
pub fn fallbacksOf(comptime t: *const m.Tables, comptime op: usize, comptime kind: ?usize) []const m.RouteTaken {
    @setEvalBranchQuota(100_000_000);
    const of_kind_len = if (kind) |k| t.windows[k].errors.len else 0;
    var of_kind: [of_kind_len]bool = @splat(false);
    var of_machine: [t.errors.len]bool = @splat(false);
    for (0..t.error_count) |e| if (m.routeTaken(t, op, kind, e)) |taken| switch (taken.of) {
        .operation => {},
        .kind => of_kind[taken.place] = true,
        .machine => of_machine[taken.place] = true,
    };
    var out: []const m.RouteTaken = &.{};
    for (of_kind, 0..) |yes, i| if (yes) {
        out = out ++ .{m.RouteTaken{ .of = .kind, .place = i }};
    };
    for (of_machine, 0..) |yes, i| if (yes) {
        out = out ++ .{m.RouteTaken{ .of = .machine, .place = i }};
    };
    return out;
}

/// The most kinds of windows a machine names.
pub const max_kinds = 64;

/// Is the global action `g` one that `view` takes and doesn't define itself? A view takes
/// the one that quits and the one that closes whether it takes the others or not.
pub fn inherits(comptime view: m.View, comptime g: m.Action) bool {
    if (!view.global and g.do != .quit and g.do != .close) return false;
    for (view.actions) |own| if (own.action == g.action) return false;
    return true;
}

/// Where the node `n` of `t` leads to, in the places `at` it is reached in: a
/// view's own actions and the global ones it takes, with their `then`, and
/// its `requires`; a route's cases and its `otherwise`; an operation's
/// `then`, its error routes and the fallback routes it takes in each place
/// (`fallbacksOf`). The app's actions a view takes act in no window: they are
/// not among them.
pub fn successorsOf(comptime t: *const m.Tables, comptime n: usize, comptime at: Places) []const m.Target {
    const views = t.views.len;
    const routes = t.routes.len;
    var out: []const m.Target = &.{};
    if (n < views) {
        const v = t.views[n];
        for (t.global) |g| if (inherits(v, g)) {
            out = out ++ .{g.do};
            if (g.then) |then| out = out ++ .{then};
        };
        for (v.actions) |a| {
            out = out ++ .{a.do};
            if (a.then) |then| out = out ++ .{then};
        }
        if (v.requires) |otherwise| out = out ++ .{otherwise};
    } else if (n < views + routes) {
        const r = t.routes[n - views];
        out = out ++ r.cases ++ .{r.otherwise};
    } else {
        const oi = n - views - routes;
        const op = t.operations[oi];
        out = out ++ .{op.then};
        for (op.errors) |e| out = out ++ .{e.target};
        for (at.each()) |kind| for (fallbacksOf(t, oi, kind)) |f| {
            out = out ++ .{m.routeOf(t, oi, kind, f).target};
        };
    }
    return out;
}

/// The places each node of `t` is reached in, the views first, then the
/// routes, then the operations: following targets from the machine's
/// `start`, the app's actions and the app's tasks in no window, from each
/// kind's `start` and the target of an `.openAt` in the window they open,
/// from a task of a kind in a window of it, and from a dialog the model opens
/// in each kind it opens in. What a node leads to is
/// reached where the node is: of an operation's fallback routes, those it
/// takes there. A task's call follows no target (the runtime's `beginTask`): its
/// operation is reached where the task runs, and the views it asks with, but
/// not its `then`, its error routes or its fallbacks.
pub fn places(comptime t: *const m.Tables) []const Places {
    return placesWalked(t).reached;
}

/// The places each node of `t` is reached in as `places` finds them, but of an operation, the
/// places its call follows its routes in: not where only a task runs it.
pub fn routedPlaces(comptime t: *const m.Tables) []const Places {
    return placesWalked(t).routed;
}

/// The places of each node of `t`, where it is reached and where it goes on.
const Walked = struct { reached: []const Places, routed: []const Places };

/// The walk of `places` and `routedPlaces`.
fn placesWalked(comptime t: *const m.Tables) Walked {
    @setEvalBranchQuota(100_000_000);
    // A hop that doesn't go on reaches its node and the views a call asks with, and nothing else.
    const Hop = struct { target: m.Target, kind: ?usize, goes_on: bool = true };
    // The places a node is reached in by a hop that goes on, and by any.
    var out: [t.views.len + t.routes.len + t.operations.len]Places = @splat(.{});
    var seen: [t.views.len + t.routes.len + t.operations.len]Places = @splat(.{});
    var todo: []const Hop = &.{.{ .target = t.start, .kind = null }};
    for (t.app) |info| {
        todo = todo ++ .{Hop{ .target = info.def.do, .kind = null }};
        if (info.def.then) |then| todo = todo ++ .{Hop{ .target = then, .kind = null }};
    }
    for (t.tasks) |task| {
        const kind: ?usize = if (task.window) |k| k else null;
        todo = todo ++ .{Hop{ .target = .{ .operation = task.operation }, .kind = kind, .goes_on = false }};
    }
    // A dialog the model opens is shown in each kind it opens in.
    for (t.opened) |o| for (o.kinds) |k| {
        todo = todo ++ .{Hop{ .target = .{ .view = o.view }, .kind = k }};
    };
    // The operation a quit runs first runs where the quit is: the action that quits is taken in
    // every window, and with none where it is the app's.
    if (t.at_quit) |q| if (t.quit_action) |action| {
        for (0..t.windows.len) |k| todo = todo ++ .{Hop{ .target = .{ .operation = q }, .kind = k }};
        for (t.app) |info| if (info.def.action == action) {
            todo = todo ++ .{Hop{ .target = .{ .operation = q }, .kind = null }};
        };
    };
    while (todo.len != 0) {
        const hop = todo[todo.len - 1];
        todo = todo[0 .. todo.len - 1];
        switch (hop.target) {
            .replace => |inner| todo = todo ++ .{Hop{ .target = inner.*, .kind = hop.kind }},
            .cancel_of => |x| todo = todo ++ .{Hop{ .target = x.target.*, .kind = hop.kind }},
            .open, .open_each, .reopen, .reopen_with => |k| {
                todo = todo ++ .{Hop{ .target = t.windows[k].start, .kind = k }};
            },
            .open_at, .open_with => |o| todo = todo ++ .{
                Hop{ .target = t.windows[o.kind].start, .kind = o.kind },
                Hop{ .target = o.target.*, .kind = o.kind },
            },
            .over => |o| todo = todo ++ .{
                Hop{ .target = .{ .view = o.view }, .kind = hop.kind },
                Hop{ .target = o.target.*, .kind = hop.kind },
            },
            .quit => if (t.at_quit) |q| {
                todo = todo ++ .{Hop{ .target = .{ .operation = q }, .kind = hop.kind }};
            },
            .back, .home, .stay, .close => {},
            .view, .route, .operation => {
                const n = nodeOf(t, hop.target).?;
                const first = mark(&seen[n], hop.kind);
                if (hop.goes_on) {
                    if (!mark(&out[n], hop.kind)) continue;
                    for (successorsOf(t, n, .of(hop.kind))) |to| {
                        todo = todo ++ .{Hop{ .target = to, .kind = hop.kind }};
                    }
                }
                if (!first) continue;
                // A call asks in its window: in no window, its question fails it.
                if (hop.target == .operation) if (hop.kind) |k| for (t.operations[hop.target.operation].asks) |v| {
                    todo = todo ++ .{Hop{ .target = .{ .view = v }, .kind = k }};
                };
            },
        }
    }
    const routed = out;
    const reached = seen;
    return .{ .reached = &reached, .routed = &routed };
}

/// Adds the place `kind`, or no window for null, to `p`: is it new there?
fn mark(comptime p: *Places, comptime kind: ?usize) bool {
    if (kind) |k| {
        if (p.has(k)) return false;
        p.kinds |= @as(u64, 1) << @intCast(k);
    } else {
        if (p.none) return false;
        p.none = true;
    }
    return true;
}

/// The type of the live state of the kind `k` of `d`: none for a kind without
/// one, and for the kind `main` of a machine that names no windows.
pub fn kindState(comptime d: def.Machine, comptime k: usize) type {
    if (d.windows.len == 0) return void;
    return d.windows[k].state orelse void;
}

/// A variable `.window` a condition reads where it stands, with the kinds it
/// stands in; or what is wrong with what a condition reads of a window there.
pub const WindowRead = struct {
    at: []const u8,
    path: []const u8 = "",
    kinds: u64 = 0,
    problem: ?[]const u8 = null,
};

/// What the conditions of `d` read of a window, where each stands: in the
/// `when` of an action of a view, its `requires` and a relation that stands in
/// it (`standsIn`), in the kinds the view is shown in; in a case of a route, in the kinds it is reached in, and in no
/// window; in a task or a source of a kind, in that kind. What stands in no
/// window reads no `.window`, and what is the app's, an app action, task or
/// source, no `.view`, param or params either, but for a param an app action
/// is given. A projection is read wherever its param is in the context.
pub fn windowReadsOf(
    comptime d: def.Machine,
    comptime t: *const m.Tables,
    comptime reached: []const Places,
) []const WindowRead {
    @setEvalBranchQuota(100_000_000);
    var stands: []const Stand = &.{};
    for (d.views, t.views, 0..) |v, tv, vi| {
        const kinds = reached[vi].kinds;
        const at = "views." ++ @tagName(v.name);
        for (v.actions) |a| if (a.when) |w| {
            stands = stands ++ .{Stand{ .at = at ++ ".actions." ++ @tagName(a.name), .name = w, .kinds = kinds }};
        };
        for (d.global, t.global) |a, ta| if (inherits(tv, ta)) if (a.when) |w| {
            const in_view = "global.actions." ++ @tagName(a.name) ++ " in " ++ at;
            stands = stands ++ .{Stand{ .at = in_view, .name = w, .kinds = kinds }};
        };
        if (v.requires) |r| stands = stands ++ .{Stand{ .at = at ++ ".requires", .name = r.holds, .kinds = kinds }};
        if (v.opens) |o| stands = stands ++ .{Stand{ .at = at ++ ".opens", .name = o.when, .kinds = kinds }};
        for (d.relations) |rel| {
            const cond = for (d.conditions) |cond| {
                if (std.mem.eql(u8, @tagName(cond.name), @tagName(rel.always))) break cond;
            } else continue; // `relations` refuses one the machine doesn't declare
            if (!standsIn(d, cond, v)) continue;
            const here = "relations." ++ @tagName(rel.always) ++ " in " ++ at;
            stands = stands ++ .{Stand{ .at = here, .name = rel.always, .kinds = kinds }};
        }
    }
    for (d.app) |a| if (a.when) |w| {
        const at = "app.actions." ++ @tagName(a.name);
        stands = stands ++ .{Stand{ .at = at, .name = w, .none = true, .app = true, .given = a.given orelse void }};
    };
    for (d.routes, 0..) |r, ri| {
        const p = reached[t.views.len + ri];
        for (r.cases, 0..) |case, i| stands = stands ++ .{Stand{
            .at = std.fmt.comptimePrint("routes.{s}.cases[{d}]", .{ @tagName(r.name), i }),
            .name = case.when,
            .kinds = p.kinds,
            .none = p.none,
        }};
    }
    for (d.tasks, t.tasks) |task, tt| if (task.when) |w| {
        stands = stands ++ .{ofKind("tasks." ++ @tagName(task.name), w, tt.window)};
    };
    for (d.sources, t.sources) |s, ts| if (s.when) |w| {
        stands = stands ++ .{ofKind("sources." ++ @tagName(s.name), w, ts.window)};
    };
    var out: []const WindowRead = &.{};
    for (stands) |s| {
        const cond = for (d.conditions) |cond| {
            if (std.mem.eql(u8, @tagName(cond.name), @tagName(s.name))) break cond;
        } else continue; // `condition` refuses one the machine doesn't declare
        for (cond.reads) |r| {
            const of_window = switch (r.of) {
                .view, .params => s.app,
                // An app action reads the params it is given.
                .param => s.app and !(s.given != void and @hasField(s.given, @tagName(r.name.?))),
                .window => s.none,
                else => false,
            };
            if (of_window) {
                out = out ++ .{WindowRead{ .at = s.at, .problem = say(s.at, "the condition \"{s}\" reads the {s}, " ++
                    "which it doesn't have where it stands in no window: {s}", .{
                    @tagName(s.name),
                    @tagName(r.of),
                    if (s.app) "it is the app's" else "a route reached from the start, an app action or an app task",
                }) }};
                continue;
            }
            if (r.of == .window) out = out ++ .{WindowRead{ .at = s.at, .path = @tagName(r.name.?), .kinds = s.kinds }};
        }
    }
    return out;
}

/// Does the condition `cond` stand in the view `v` as a relation stands, and as a `requires` is
/// a fact of the trial in it: does the view hold each param it reads, by itself or by a
/// projection?
pub fn standsIn(comptime d: def.Machine, comptime cond: def.Condition, comptime v: def.View) bool {
    const P = v.params orelse void;
    for (cond.reads) |r| {
        const param = switch (r.of) {
            .param => @tagName(r.name.?),
            .projection => for (d.projections) |p| {
                if (std.mem.eql(u8, @tagName(p.name), @tagName(r.name.?))) break @tagName(p.of.name.?);
            } else return false,
            else => continue,
        };
        if (P == void or !@hasField(P, param)) return false;
    }
    return true;
}

/// Where a condition stands: the kinds of windows, no window, whether it is
/// the app's, and what an app action is given there, `void` for nothing.
const Stand = struct {
    at: []const u8,
    name: def.Name,
    kinds: u64 = 0,
    none: bool = false,
    app: bool = false,
    given: type = void,
};

/// Where a condition of a task or a source of the kind `window` stands, the
/// app's for none.
fn ofKind(comptime at: []const u8, comptime name: def.Name, comptime window: ?m.Index) Stand {
    if (window) |k| return .{ .at = at, .name = name, .kinds = @as(u64, 1) << @intCast(k) };
    return .{ .at = at, .name = name, .none = true, .app = true };
}

/// The type of the value at `path` of the state of a window, among the kinds
/// of `kinds`: that of the first that has it, or of the first kind of the
/// machine that has it where `kinds` is empty; null where none has it.
pub fn windowFieldType(comptime d: def.Machine, comptime kinds: u64, comptime path: []const u8) ?type {
    const count = @max(d.windows.len, 1);
    for (0..count) |k| if (kinds >> k & 1 != 0) {
        if (fieldAt(kindState(d, k), path)) |T| return T;
    };
    if (kinds != 0) return null;
    for (0..count) |k| if (fieldAt(kindState(d, k), path)) |T| return T;
    return null;
}

/// Can resolving `target` start a blocking or detached operation before it
/// shows a view, or reopen the window? A route may take any case, and a
/// concurrent operation continues at once with `then`, or with its own
/// `then` if that is null. A target that opens a window stops there: what
/// begins in it takes that window's slot. Reads the views, the routes and
/// the operations of `t`, not what its views accept.
pub fn startsExclusive(comptime t: *const m.Tables, comptime target: m.Target, comptime then: ?m.Target) bool {
    var seen: [t.views.len + t.routes.len + t.operations.len]bool = @splat(false);
    return reachesExclusive(t, target, then, &seen);
}

/// Does `target`, with `then` in place of the `then` of an operation it reaches, lead to no view:
/// `.stay`, a concurrent operation whose `then` stays, or a route whose every way does? The
/// `do` of an action an edit sends is such a target.
pub fn staysIn(comptime t: *const m.Tables, comptime target: m.Target, comptime then: ?m.Target) bool {
    var seen: [t.routes.len]bool = @splat(false);
    return stays(t, target, then, &seen);
}

fn stays(comptime t: *const m.Tables, comptime target: m.Target, comptime then: ?m.Target, comptime seen: []bool) bool {
    switch (target) {
        .stay => return true,
        .route => |i| {
            // A route met again on its own way leads nowhere new.
            if (seen[i]) return true;
            seen[i] = true;
            const r = t.routes[i];
            for (r.cases) |case| if (!stays(t, case, then, seen)) return false;
            return stays(t, r.otherwise, then, seen);
        },
        .operation => |i| {
            const op = t.operations[i];
            return op.mode == .concurrent and stays(t, then orelse op.then, null, seen);
        },
        else => return false,
    }
}

fn reachesExclusive(
    comptime t: *const m.Tables,
    comptime target: m.Target,
    comptime then_override: ?m.Target,
    comptime seen: []bool,
) bool {
    if (target == .cancel_of) return reachesExclusive(t, target.cancel_of.target.*, then_override, seen);
    // The view is shown, but what goes on over it in the same message may take the slot.
    if (target == .over) return reachesExclusive(t, target.over.target.*, then_override, seen);
    if (target == .reopen or target == .reopen_with) return true;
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
/// the fallbacks it takes where it runs (`fallbacksOf`): an app action in no
/// window, another in each kind its view is shown in; through the target of
/// an `.openAt`, in the window it opens; up to a view or a
/// window opened. A kind's `start` begins with no action, as the machine's
/// does, and a task runs its operation and goes no further.
pub fn reaching(comptime t: *const m.Tables) []const Reach {
    @setEvalBranchQuota(100_000_000);
    const ops = t.operations.len;
    var actions = 0;
    for (t.global) |a| actions = @max(actions, a.action + 1);
    for (t.app) |info| actions = @max(actions, info.def.action + 1);
    for (t.views) |v| for (v.actions) |a| {
        actions = @max(actions, a.action + 1);
    };
    var by: [ops][actions]bool = @splat(@splat(false));
    var without: [ops]bool = @splat(false);
    // An action with where it is sent: an app action in no window, another in each kind its
    // view is shown in.
    const Sent = struct { info: m.Accepted, at: Places };
    var sent: []const Sent = &.{};
    for (t.app) |info| sent = sent ++ .{Sent{ .info = info, .at = .of(null) }};
    for (t.views) |v| {
        var shown: Places = .{};
        for (v.kinds) |k| shown.kinds |= @as(u64, 1) << @intCast(k);
        for (v.accepts) |info| sent = sent ++ .{Sent{ .info = info, .at = if (info.app) .of(null) else shown }};
    }
    for (sent) |s| for (s.at.each()) |kind| {
        const reached = operationsReached(t, s.info.def.do, s.info.def.then, kind);
        for (reached, 0..) |yes, op| if (yes) {
            by[op][s.info.def.action] = true;
        };
    };
    const Start = struct { target: m.Target, kind: ?usize };
    var starts: []const Start = &.{.{ .target = t.start, .kind = null }};
    for (t.windows, 0..) |k, ki| starts = starts ++ .{Start{ .target = k.start, .kind = ki }};
    for (starts) |start| for (operationsReached(t, start.target, null, start.kind), 0..) |yes, op| if (yes) {
        without[op] = true;
    };
    for (t.tasks) |task| without[task.operation] = true;
    // The operation a quit runs first runs at a quit, with no action behind it.
    if (t.at_quit) |q| without[q] = true;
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

/// The operations resolving `first` in a window of `kind`, or in no window for null, can run,
/// with `then` in place of the `then` of the first one.
fn operationsReached(
    comptime t: *const m.Tables,
    comptime first: m.Target,
    comptime then: ?m.Target,
    comptime kind: ?usize,
) [t.operations.len]bool {
    const views = t.views.len;
    const routes = t.routes.len;
    const Step = struct { target: m.Target, then: ?m.Target, kind: ?usize };
    var out: [t.operations.len]bool = @splat(false);
    // A node is seen once per place with the action's `then` still to replace one, and once
    // without; the last place is no window.
    var seen: [2][t.windows.len + 1][views + routes + t.operations.len]bool = @splat(@splat(@splat(false)));
    var todo: []const Step = &.{.{ .target = first, .then = then, .kind = kind }};
    while (todo.len != 0) {
        const step = todo[todo.len - 1];
        todo = todo[0 .. todo.len - 1];
        // The target of an `.openAt` goes on with the action, in the window it opens; a kind's
        // `start` begins without it.
        switch (step.target) {
            .open_at, .open_with => |o| {
                todo = todo ++ .{Step{ .target = o.target.*, .then = step.then, .kind = o.kind }};
                continue;
            },
            .over => |o| {
                todo = todo ++ .{Step{ .target = o.target.*, .then = step.then, .kind = step.kind }};
                continue;
            },
            else => {},
        }
        const n = nodeOf(t, step.target) orelse continue;
        const replacing = @intFromBool(step.then != null);
        const place = step.kind orelse t.windows.len;
        if (seen[replacing][place][n]) continue;
        seen[replacing][place][n] = true;
        if (n < views) continue;
        if (n < views + routes) {
            const r = t.routes[n - views];
            for (r.cases) |case| todo = todo ++ .{Step{ .target = case, .then = step.then, .kind = step.kind }};
            todo = todo ++ .{Step{ .target = r.otherwise, .then = step.then, .kind = step.kind }};
            continue;
        }
        const oi = n - views - routes;
        const op = t.operations[oi];
        out[oi] = true;
        todo = todo ++ .{Step{ .target = step.then orelse op.then, .then = null, .kind = step.kind }};
        for (op.errors) |e| todo = todo ++ .{Step{ .target = e.target, .then = null, .kind = step.kind }};
        for (fallbacksOf(t, oi, step.kind)) |f| {
            todo = todo ++ .{Step{ .target = m.routeOf(t, oi, step.kind, f).target, .then = null, .kind = step.kind }};
        }
    }
    return out;
}

/// How the error routes reach a view: the operations whose error routes open it where they run,
/// and whether a way that is no error route opens it too.
pub const ErrorsInto = struct {
    /// The indices of the operations, each once, in their order.
    ops: []const m.Index = &.{},
    /// The start, a kind's `start`, an action, its `then`, an operation's `then` or a `requires`
    /// opens it.
    otherwise: bool = false,
};

/// How the error routes reach each view of `t` (`ErrorsInto`), in the order of the views. An
/// operation opens a view by an error route it takes where its call follows its routes
/// (`routedPlaces`), which a task's call does nowhere: its own, and the fallbacks it takes there
/// (`fallbacksOf`), each in every mode, as an error `prepare` returns follows the route of a
/// concurrent call too. A route opens the views it shows before it reaches an operation: through
/// the cases and the `otherwise` of a route, a `.replace` and the target of an `.openAt`.
pub fn errorsInto(comptime t: *const m.Tables) []const ErrorsInto {
    @setEvalBranchQuota(100_000_000);
    const reached = routedPlaces(t);
    var out: [t.views.len]ErrorsInto = @splat(.{});
    for (t.operations, 0..) |o, oi| {
        const at = reached[t.views.len + t.routes.len + oi];
        if (at.kinds == 0 and !at.none) continue;
        var taken: []const m.Target = &.{};
        for (0..t.error_count) |e| if (m.routeIn(o.errors, e)) |p| {
            taken = taken ++ .{o.errors[p].target};
        };
        for (at.each()) |kind| for (fallbacksOf(t, oi, kind)) |f| {
            taken = taken ++ .{m.routeOf(t, oi, kind, f).target};
        };
        var opens: [t.views.len]bool = @splat(false);
        for (taken) |target| for (viewsOpened(t, target, &.{})) |v| {
            opens[v] = true;
        };
        for (&out, opens) |*into, yes| if (yes) {
            into.ops = into.ops ++ .{@as(m.Index, oi)};
        };
    }
    var actions: []const m.Action = t.global;
    for (t.app) |info| actions = actions ++ .{info.def.*};
    for (t.views) |v| actions = actions ++ v.actions;
    var ways: []const m.Target = &.{t.start};
    for (t.windows) |k| ways = ways ++ .{k.start};
    for (actions) |a| {
        ways = ways ++ .{a.do};
        if (a.then) |then| ways = ways ++ .{then};
    }
    for (t.views) |v| if (v.requires) |r| {
        ways = ways ++ .{r};
    };
    for (t.operations) |o| ways = ways ++ .{o.then};
    for (ways) |way| for (viewsOpened(t, way, &.{})) |v| {
        out[v].otherwise = true;
    };
    const done = out;
    return &done;
}

/// The indices of the operations of `t` whose error can stay the app's, each once, in their
/// order: their call follows its routes in no window (`routedPlaces`), which a task's call does
/// nowhere, with a route they take there, their own or the machine's, in every mode, as an error
/// `prepare` returns follows the route of a concurrent call too, that is not quiet and goes on in
/// no window (`goesOnInNoWindow`). The one a quit runs first takes none. Their error is the one an
/// event holds beside the app's actions.
pub fn failedInTheApp(comptime t: *const m.Tables) []const m.Index {
    @setEvalBranchQuota(100_000_000);
    const reached = routedPlaces(t);
    var out: []const m.Index = &.{};
    for (t.operations, 0..) |_, oi| {
        if (!reached[t.views.len + t.routes.len + oi].none) continue;
        for (0..t.error_count) |e| {
            const taken = m.routeTaken(t, oi, null, e) orelse continue;
            const route = m.routeOf(t, oi, null, taken);
            if (route.quiet or !goesOnInNoWindow(t, route.target, &.{})) continue;
            out = out ++ .{@as(m.Index, oi)};
            break;
        }
    }
    return out;
}

/// Can `target` of `t`, followed in no window, leave an error routed there to no window: a
/// `.stay` or a `.quit`, an operation, whose call the app waits for or whose `then` goes on, an
/// `.openEach`, which may open none, and a route with a way that can. A target that opens a
/// window or brings one forward takes the error there. `seen` are the routes on the way.
fn goesOnInNoWindow(comptime t: *const m.Tables, comptime target: m.Target, comptime seen: []const m.Index) bool {
    return switch (target) {
        .stay, .quit, .operation, .open_each => true,
        .route => |r| for (seen) |s| {
            if (s == r) break false;
        } else for (t.routes[r].cases ++ .{t.routes[r].otherwise}) |to| {
            if (goesOnInNoWindow(t, to, seen ++ .{r})) break true;
        } else false,
        else => false,
    };
}

/// The views `target` of `t` shows before it reaches an operation: a view, the views of each case
/// and the `otherwise` of a route, of what a `.replace` shows and of the target of an `.openAt`
/// and of a `.cancelOf`. `seen` are the routes on the way.
fn viewsOpened(comptime t: *const m.Tables, comptime target: m.Target, comptime seen: []const m.Index) []const usize {
    return switch (target) {
        .view => |v| &.{v},
        .replace => |inner| viewsOpened(t, inner.*, seen),
        .open_at, .open_with => |o| viewsOpened(t, o.target.*, seen),
        .cancel_of => |x| viewsOpened(t, x.target.*, seen),
        .over => |o| &[_]usize{o.view} ++ viewsOpened(t, o.target.*, seen),
        .route => |r| blk: {
            for (seen) |s| if (s == r) break :blk &.{};
            var out: []const usize = &.{};
            for (t.routes[r].cases ++ .{t.routes[r].otherwise}) |to| out = out ++ viewsOpened(t, to, seen ++ .{r});
            break :blk out;
        },
        else => &.{},
    };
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
pub fn Bare(comptime F: type) type {
    return if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
}

/// The name of `T` without its namespace.
pub fn shortName(comptime T: type) []const u8 {
    const name = @typeName(T);
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return name;
    return name[dot + 1 ..];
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

/// The `name` of each of `items`.
pub fn namesOf(comptime items: anytype) []const []const u8 {
    var out: [items.len][]const u8 = undefined;
    for (&out, items) |*name, item| name.* = @tagName(item.name);
    const done = out;
    return &done;
}
