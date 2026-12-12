//! `Compiled(machine)`: what the runtime, the host, the C ABI and the
//! simulator run a machine on, built at compile time from the machine as its
//! author writes it (def.zig):
//!
//! - `State`, and the enums `View`, `Route`, `Operation`, `Effect`, `Turn`,
//!   `WindowKind`, `Task`, `Source`, `Action`, `Form`, `NotificationKind` and
//!   `List`, whose values are the indices of the tables; `turnOf(effect)`, the
//!   turn an effect takes; `Sometimes`, the names of what the app core states
//!   is sometimes so, which no table holds
//! - the windows: `Window`, a window's kind with its params, `WindowRef`, one
//!   with its id, `WindowState`, its live state, `kindsOf(view)`, the kinds a
//!   view is shown in, `kindOfTask` and `kindOfSource`, the kind a task or a
//!   source is of, `isApp(action)`, and `WindowValue(path)` and
//!   `windowValue`, what `.window(…)` reads
//! - `SourceRequest`, the request of a run of each source,
//!   `SourceRequestsOf(source)`, what the app core's `sources` gives for one, and
//!   `sourceOfKind` and `sourceOfTask`, the source whose runs post a kind or
//!   start a task, and `wayStarts`, whether an action or an operation starts
//!   a task
//! - `Context`, with a `?T` field for every param and payload field name
//! - `Payload`, a union with a case for every type an action names as its
//!   payload, and `none`; a case is named as its type without its namespace,
//!   or with it where two payload types share that name
//! - the unions the runtime and the host hold values in, one case per view,
//!   operation, effect, form, notification kind, list or error name with
//!   data; `void` for a case without a type
//! - the type of one case of each, such as `RequestOf(effect)`: what a hook
//!   of the app core and an executor take and return
//! - the types of a step of an operation: `EffectOf(op)`, the effects it
//!   lists, `StepOf(op)`, one of them with its request, `Last(op)`, the one
//!   that ended with its result or its error, and `Next(op)`, what the app
//!   core's `step` answers; `effectOf(op, e)`, a case of `EffectOf(op)` as
//!   the `Effect` it is; `requestOf(op, step)`, a `StepOf(op)` as the
//!   `Request` it is; and `KeptOf(op)`, what a call keeps between its steps
//! - `OpError`, a failed operation or effect
//! - the error a view an error route opens holds: `ViewError`, as a frame of
//!   the runtime holds it, `FailedInto(view)`, the operations whose error
//!   routes open a view, `ErrorOf(view)`, the error with one of them, and
//!   `ErrorHeld(view)`, what the hooks of a view are handed of it
//! - the app's error, which no window shows: `FailedInTheApp`, the operations
//!   whose error can stay the app's, `AppError`, the error with one of them,
//!   and `AppErrorModel`, the type of its model
//! - `ActionOf(op)`, the actions that can reach an operation, each with its
//!   payload, and `PayloadOf(action)`, the one payload type of an action
//! - `Subject`, the machine's one type of what a call acts on
//! - `FieldOf(form)`, the fields of a form as an enum, and
//!   `labelOf(form, field)`, the label its fields type declares for a field,
//!   one of the words of a field (`check.fieldWordsOf`);
//!   `NotesOf(form)`, a text per field, and `FlagsOf(form)`, a flag per field
//! - `machine`, the tables (machine.zig), with the actions each view accepts
//! - `digest`, a hash of the machine's names, types and tables (digest.zig)
//! - `Condition`, the conditions, `Variable`, the variables they read, and
//!   `ValueOf(variable)`, the type of a variable's value
//! - `Reason`, the reasons of the conditions that name them, a case per
//!   condition that holds its enum (`ReasonOf(condition)`), each reason
//!   with a flat id (`reason_names`, `reasons`, `reasonId`); and `Verdict`,
//!   what the `when` of an action gives: `.yes`, or `.no` with its reason
//! - `conditions`, which calls the condition a place names with the
//!   variables it reads, says which condition stands where, what it reads
//!   and what kind each variable is, whether an action's can hold in a
//!   view and which reasons it can give there, tried at compile time with
//!   the values of what it reads that the facts of the view leave, its
//!   `requires` and the machine's `relations` (`ruledOut` names them), which
//!   relation doesn't hold in an open view, and which ways of a route each place it is
//!   reached from takes; `actionConstants`, the constant params of an action as a
//!   `Context`; and `routeConstants`, those of a case or the `otherwise` of a
//!   route
//!
//! Beside `Compiled`: `valueCount`, `valueAt` and `valueIndex` count and
//! enumerate the values of a type with few (a `bool`, an exhaustive enum, an
//! optional of one), which a condition is tried with in a view, up to
//! `tried_values` combinations.
//!
//! A machine with a mistake doesn't compile: check.zig says what is wrong,
//! and `unsaid_problem` which reason of a condition no view can give. Each
//! check runs under `quota`, which grows with the machine.
//!
//! What Zig asks of types built at compile time: an enum without names is
//! written out, since `@Enum` can't build one, and a function the machine
//! names can only name a built type because the machine holds its name, not
//! the function.

const std = @import("std");
const def = @import("def.zig");
const m = @import("machine.zig");
const check = @import("check.zig");

/// The compiled form of `d`.
pub fn Compiled(comptime d: def.Machine) type {
    return struct {
        /// The machine as its author wrote it.
        pub const definition = d;

        /// The live state the conditions read.
        pub const State = d.state;
        /// The machine's texts (`def.Machine.texts`): a namespace of
        /// constants a view model, a test and the app core read, and the
        /// header exports as `<P>_TEXT_<name>`.
        pub const texts = d.texts;

        pub const View = EnumOf(namesOf(d.views));
        pub const Route = EnumOf(namesOf(d.routes));
        pub const Operation = EnumOf(namesOf(d.operations));
        /// The pieces of IO the operations ask for.
        pub const Effect = EnumOf(effect_names);
        /// The turns of effects (`def.Machine.turns`): of the effects that
        /// take one, one is in flight at a time.
        pub const Turn = EnumOf(turn_names);

        /// What the app core states is sometimes so (`def.Machine.sometimes`),
        /// which `uim.Sometimes(M).at` takes.
        pub const Sometimes = EnumOf(sometimes_names);

        /// The turn `effect` takes, if it names one.
        pub fn turnOf(effect: Effect) ?Turn {
            if (comptime turn_names.len == 0) return null;
            const index = machine.effects[@backingInt(effect)].turn orelse return null;
            return @fromBackingInt(index);
        }
        /// The kinds of windows: those `windows` names, or `main` alone for a
        /// machine that names none.
        pub const WindowKind = EnumOf(kind_names);
        /// Does the machine name its kinds of windows? One that doesn't has
        /// the kind `main`, whose one window opens at the start and never closes.
        pub const names_windows = d.windows.len != 0;
        /// The most views the stack of one window holds, its main view
        /// counted (`def.Machine.max_depth`): the runtime keeps a stack in an
        /// array of it, and `stacks.zig` lists the stacks a window can hold
        /// against it. It is no part of the tables, nor of the digest.
        pub const max_depth: usize = d.max_depth;
        /// A window as its kind and its params: the case of its kind, which
        /// holds the params (`void` for a kind without).
        pub const Window = UnionOf(WindowKind, kind_names, kind_params);
        /// A window as the runtime knows it: its id, which grows and is never
        /// given again, and its kind with its params.
        pub const WindowRef = struct {
            id: u64,
            window: Window,

            /// Its kind.
            pub fn kind(ref: WindowRef) WindowKind {
                return std.meta.activeTag(ref.window);
            }
        };
        /// The live state of a window, the case of its kind (`void` for a
        /// kind without one): what the app core's `windowState` gives.
        pub const WindowState = UnionOf(WindowKind, kind_names, kind_states);
        pub fn WindowParamsOf(comptime kind: WindowKind) type {
            return @FieldType(Window, @tagName(kind));
        }
        pub fn WindowStateOf(comptime kind: WindowKind) type {
            return @FieldType(WindowState, @tagName(kind));
        }
        /// The kinds of windows `view` is shown in, as the checks follow
        /// targets from each kind's `start`.
        pub fn kindsOf(view: View) []const WindowKind {
            switch (view) {
                inline else => |v| return comptime blk: {
                    const indices = machine.views[@backingInt(v)].kinds;
                    var out: [indices.len]WindowKind = undefined;
                    for (&out, indices) |*k, i| k.* = @fromBackingInt(i);
                    const done = out;
                    break :blk &done;
                },
            }
        }
        /// The kind of window `task` runs in, null for a task of the app.
        pub fn kindOfTask(task: Task) ?WindowKind {
            if (comptime d.tasks.len == 0) unreachable;
            const k = machine.tasks[@backingInt(task)].window orelse return null;
            return @fromBackingInt(k);
        }
        /// The kind of window `source` is on in, null for a source of the app.
        pub fn kindOfSource(source: Source) ?WindowKind {
            if (comptime d.sources.len == 0) unreachable;
            const k = machine.sources[@backingInt(source)].window orelse return null;
            return @fromBackingInt(k);
        }
        /// Is `action` one of the app's actions?
        pub fn isApp(action: Action) bool {
            for (machine.app) |info| if (info.def.action == @backingInt(action)) return true;
            return false;
        }
        /// The type of the value at `path` of the live state of a window,
        /// where a condition reads it: one in every kind it is read in.
        pub fn WindowValue(comptime path: []const u8) type {
            return window_value_types.get(path) orelse
                @compileError("no kind of window has " ++ path ++ " in its state");
        }
        /// The value at `path` of `state`, the live state of a window of a kind
        /// a condition reads it in, whose state has it.
        pub fn windowValue(comptime path: []const u8, state: *const WindowState) WindowValue(path) {
            switch (state.*) {
                inline else => |*of_kind| if (comptime check.fieldAt(@TypeOf(of_kind.*), path) == null)
                    unreachable
                else
                    return stateValue(path, of_kind),
            }
        }

        /// The type of each value of a window's state a condition reads, by its path.
        const window_value_types: check.NameTable(type) = blk: {
            @setEvalBranchQuota(quota);
            var out: check.NameTable(type) = .{};
            const reads = check.windowReadsOf(d, &tables, check.places(&tables));
            for (variables) |r| if (r.of == .window) {
                const path = @tagName(r.name.?);
                var kinds: u64 = 0;
                for (reads) |read| if (read.problem == null and std.mem.eql(u8, read.path, path)) {
                    kinds |= read.kinds;
                };
                if (check.windowFieldType(d, kinds, path)) |T| out.put(path, T);
            };
            break :blk out;
        };

        /// Background tasks: a source starts one, or a driver with `start_task`.
        pub const Task = EnumOf(namesOf(d.tasks));
        /// Where the messages come from that arrive without being asked for.
        pub const Source = EnumOf(namesOf(d.sources));
        /// Every action name used in the machine: the global ones first.
        pub const Action = EnumOf(action_names);
        /// The action that quits, an app action or a global one, which a shell sends for every
        /// quit (`m.Tables.quit_action`); null where none quits.
        pub const quit_action: ?Action = if (machine.quit_action) |i| @fromBackingInt(i) else null;
        /// The operation a quit runs first (`def.Machine.at_quit`), null for none.
        pub const at_quit: ?Operation = if (machine.at_quit) |i| @fromBackingInt(i) else null;
        /// The forms `forms` declares.
        pub const Form = EnumOf(form_names);
        /// The kinds of `notify`.
        pub const NotificationKind = EnumOf(namesOf(d.notifications));
        /// The lists `slice` reads.
        pub const List = EnumOf(list_names);

        /// The errors of the machine: those the runtime raises itself, those
        /// `error_data` declares, those an error route names, the
        /// `other_errors` and the `core_errors`.
        pub const Error = EnumOf(error_names);
        /// The error that led to a view.
        pub const ErrorInfo = struct { name: Error, cause: []const u8 };

        /// The errors the machine declares data for, each with its data: what
        /// `Job.fail` of a host takes. An error without declared data is
        /// failed by name.
        pub const Failure = UnionOf(DataError, namesOf(d.error_data), typesOf(d.error_data));
        /// The errors that carry data: those of `error_data`.
        pub const DataError = EnumOf(namesOf(d.error_data));
        /// The data of the error `err`.
        pub fn DataOf(comptime err: DataError) type {
            return @FieldType(Failure, @tagName(err));
        }
        /// The error of `error_data` that `err` is, null for one that carries no data.
        pub fn dataError(err: Error) ?DataError {
            if (comptime d.error_data.len == 0) return null;
            return data_errors[@backingInt(err)];
        }
        const data_errors: [m.count(Error)]?DataError = blk: {
            var out: [m.count(Error)]?DataError = @splat(null);
            for (std.enums.values(DataError)) |e| out[@backingInt(@field(Error, @tagName(e)))] = e;
            break :blk out;
        };

        /// A failed operation or effect. `name` selects the error route,
        /// e.g. `Sync.Conflict`. An error whose name the machine declares
        /// in `error_data` carries the data of that name in `data`; one from
        /// an executor or from the app core that doesn't becomes `Internal`.
        pub const OpError = struct {
            name: Error,
            cause: []const u8 = "",
            data: ?Failure = null,

            /// The failure `err` and `cause` say: `err` is an `Error` (or
            /// its enum literal), or a value of `Failure`, whose case is the
            /// error and carries the data.
            pub fn of(err: anytype, cause: []const u8) OpError {
                const T = @TypeOf(err);
                if (T == Error or T == @TypeOf(.enum_literal)) return .{ .name = err, .cause = cause };
                const failure: Failure = err;
                const name = switch (failure) {
                    inline else => |_, tag| @field(Error, @tagName(tag)),
                };
                return .{ .name = name, .cause = cause, .data = failure };
            }
        };

        /// The error a view an error route opens holds, of any operation: the operation whose call
        /// failed, and the error's name, its cause and its data. A runtime's frame holds it.
        pub const ViewError = struct {
            op: Operation,
            name: Error,
            cause: []const u8,
            data: ?Failure = null,
        };

        /// The operations whose error routes open `view` where their call follows them
        /// (`check.errorsInto`), which a task's call does nowhere, in their order: as
        /// `ActionOf(op)` names the actions that reach an operation.
        pub fn FailedInto(comptime view: View) type {
            @setEvalBranchQuota(quota);
            const ops = errors_into[@backingInt(view)].ops;
            var names: [ops.len][]const u8 = undefined;
            for (ops, &names) |o, *name| name.* = machine.operations[o].name;
            const done = names;
            return EnumOf(&done);
        }

        /// `op` as one of the operations whose error routes open `view`, null for another.
        pub fn failedInto(comptime view: View, op: Operation) ?FailedInto(view) {
            @setEvalBranchQuota(quota);
            switch (op) {
                inline else => |o| {
                    if (comptime !@hasField(FailedInto(view), @tagName(o))) return null;
                    return @field(FailedInto(view), @tagName(o));
                },
            }
        }

        /// The error `view` holds, as the app core's hooks of the view are handed it: the
        /// operation that failed, of those whose error routes open it (`FailedInto(view)`), and
        /// the error's name, its cause and its data.
        pub fn ErrorOf(comptime view: View) type {
            return struct {
                op: FailedInto(view),
                name: Error,
                cause: []const u8,
                data: ?Failure = null,
            };
        }

        /// What the hooks of `view` are handed of the error it holds: `void` for a view no error
        /// route opens, `ErrorOf(view)` for one that only error routes open, and `?ErrorOf(view)`
        /// for one that another way opens too.
        pub fn ErrorHeld(comptime view: View) type {
            const into = errors_into[@backingInt(view)];
            if (into.ops.len == 0) return void;
            return if (into.otherwise) ?ErrorOf(view) else ErrorOf(view);
        }

        /// `held`, the error the frame of `view` holds, as `ErrorHeld(view)`. The runtime gives a
        /// view only the error of an operation whose error routes open it, and gives one each view
        /// that only error routes open.
        pub fn errorHeld(comptime view: View, held: ?ViewError) ErrorHeld(view) {
            const H = ErrorHeld(view);
            if (comptime H == void) {
                if (held) |e|
                    std.debug.panic("{t} holds the error of {t}, and no error route opens it", .{ view, e.op });
                return {};
            }
            const e = held orelse {
                if (comptime @typeInfo(H) == .optional) return null;
                std.debug.panic("{t} holds no error, and only error routes open it", .{view});
            };
            const op = failedInto(view, e.op) orelse
                std.debug.panic("{t} holds the error of {t}, whose error routes don't open it", .{ view, e.op });
            return ErrorOf(view){ .op = op, .name = e.name, .cause = e.cause, .data = e.data };
        }

        /// How the error routes reach each view (check.zig).
        const errors_into = blk: {
            @setEvalBranchQuota(quota);
            break :blk check.errorsInto(&tables);
        };

        /// The operations whose error can stay the app's (`check.failedInTheApp`), in their order:
        /// their call follows its routes in no window, which a task's call does nowhere, with a
        /// route they take there, not quiet, that goes on in no window. The app core's
        /// `appErrorModel` words each.
        pub const FailedInTheApp = blk: {
            @setEvalBranchQuota(quota);
            const ops = check.failedInTheApp(&tables);
            var names: [ops.len][]const u8 = undefined;
            for (ops, &names) |o, *name| name.* = machine.operations[o].name;
            const done = names;
            break :blk EnumOf(&done);
        };

        /// `op` as one of the operations whose error can stay the app's, null for another.
        pub fn failedInTheApp(op: Operation) ?FailedInTheApp {
            @setEvalBranchQuota(quota);
            switch (op) {
                inline else => |o| {
                    if (comptime !@hasField(FailedInTheApp, @tagName(o))) return null;
                    return @field(FailedInTheApp, @tagName(o));
                },
            }
        }

        /// The app's error as the app core's `appErrorModel` is handed it: the operation whose
        /// call failed, of those whose error can stay the app's (`FailedInTheApp`), and the
        /// error's name, its cause and its data, as a view an error route opens holds them.
        pub const AppError = struct {
            op: FailedInTheApp,
            name: Error,
            cause: []const u8,
            data: ?Failure = null,
        };

        /// `held`, the app's error the runtime holds, as `AppError`. The runtime holds no error of
        /// an operation whose error can't stay the app's where an event carries it.
        pub fn appError(held: ViewError) AppError {
            const op = failedInTheApp(held.op) orelse
                std.debug.panic("the app holds the error of {t}, whose error can't stay the app's", .{held.op});
            return .{ .op = op, .name = held.name, .cause = held.cause, .data = held.data };
        }

        /// The type of the model of the app's error, which the app core's `appErrorModel` builds:
        /// `void` where the machine names none.
        pub const AppErrorModel = d.app_error_model orelse void;

        /// Can an effect end with the error `err`? Not with `Busy` or
        /// `Superseded`, which only the runtime raises, nor with one of the
        /// `core_errors`, which only the app core raises.
        pub fn reportable(err: Error) bool {
            if (err == .Busy or err == .Superseded) return false;
            inline for (d.core_errors) |name| if (err == @field(Error, @tagName(name))) return false;
            return true;
        }

        /// An action's context: every param and payload field name of the
        /// machine, each with its one type. A view or an operation takes the
        /// fields it declares from it.
        pub const Context = ContextOf(context_sources.types, context_sources.ats);

        /// An action's payload, as the runtime holds it: the case of the type
        /// the action names as its payload, or `none` for an action without
        /// one.
        pub const Payload = UnionOf(EnumOf(payload_names), payload_names, payload_cases);

        /// The params an open view holds.
        pub const ViewParams = UnionOf(View, namesOf(d.views), fieldTypes("params", d.views));
        /// What the shell renders for a view.
        pub const ViewModel = UnionOf(View, namesOf(d.views), fieldTypes("view_model", d.views));
        /// The params of an operation's call.
        pub const OpParams = UnionOf(Operation, namesOf(d.operations), fieldTypes("params", d.operations));
        /// What a call of an operation is to do: its request, which
        /// `prepare` makes and every step reads.
        pub const OpRequest = UnionOf(Operation, namesOf(d.operations), fieldTypes("request", d.operations));
        /// What a step asks of an effect: the case of the effect.
        pub const Request = UnionOf(Effect, effect_names, fieldTypes("request", d.effects));
        /// The result of an effect.
        pub const Result = UnionOf(Effect, effect_names, fieldTypes("result", d.effects));
        /// What an effect reports progress with.
        pub const Progress = UnionOf(Effect, effect_names, fieldTypes("progress", d.effects));
        /// What a call acts on, for an operation with a subject: one type
        /// for the whole machine, `void` for a machine that names none.
        pub const Subject = d.subject orelse void;
        /// What a shell creates a core with, `void` for a machine that names none.
        pub const Settings = d.settings orelse void;
        /// The fields of a form: what an edit sends, and what the app core holds.
        pub const Fields = UnionOf(Form, form_names, typesOf(d.forms));
        /// A change from outside, with its data.
        pub const Notification = UnionOf(NotificationKind, namesOf(d.notifications), typesOf(d.notifications));
        /// The request of a run of a source: `void` for a source without a type of request.
        pub const SourceRequest = UnionOf(Source, namesOf(d.sources), fieldTypes("request", d.sources));
        /// An item of a list.
        pub const Item = UnionOf(List, list_names, list_items);

        // The type of one case of each union: what a hook of the app core
        // and a typed executor take and return for the view, the operation,
        // the form, the notification kind or the list they are called for.

        pub fn ViewParamsOf(comptime view: View) type {
            return @FieldType(ViewParams, @tagName(view));
        }
        pub fn ViewModelOf(comptime view: View) type {
            return @FieldType(ViewModel, @tagName(view));
        }
        pub fn OpParamsOf(comptime op: Operation) type {
            return @FieldType(OpParams, @tagName(op));
        }
        pub fn OpRequestOf(comptime op: Operation) type {
            return @FieldType(OpRequest, @tagName(op));
        }
        pub fn RequestOf(comptime effect: Effect) type {
            return @FieldType(Request, @tagName(effect));
        }
        pub fn ResultOf(comptime effect: Effect) type {
            return @FieldType(Result, @tagName(effect));
        }
        pub fn ProgressOf(comptime effect: Effect) type {
            return @FieldType(Progress, @tagName(effect));
        }

        // The types of a step of an operation, built from the effects it lists.

        /// The effects `op` lists, in its order.
        pub fn EffectOf(comptime op: Operation) type {
            return EnumOf(listed(op));
        }

        /// `effect`, one of the effects `op` lists, as the `Effect` it is.
        pub fn effectOf(comptime op: Operation, effect: EffectOf(op)) Effect {
            if (comptime listed(op).len == 0) unreachable;
            return switch (effect) {
                inline else => |tag| @field(Effect, @tagName(tag)),
            };
        }

        /// `step`, a step of `op`, as the request of one of all effects. It
        /// copies nothing the step points to.
        pub fn requestOf(comptime op: Operation, step: StepOf(op)) Request {
            if (comptime listed(op).len == 0) unreachable;
            return switch (step) {
                inline else => |request, tag| @unionInit(Request, @tagName(tag), request),
            };
        }

        /// What a call of `op` keeps between its steps: the type it names in
        /// `keeps`, or what its `keeps_of` gives for this machine; `void` for one without.
        pub fn KeptOf(comptime op: Operation) type {
            return kept[@backingInt(op)] orelse void;
        }

        /// What a call of each operation keeps, in their order (`KeptOf`).
        const kept: []const ?type = blk: {
            var out: [d.operations.len]?type = undefined;
            for (&out, d.operations) |*k, o| k.* = if (o.keeps_of) |of| of(@This()) else o.keeps;
            const done = out;
            break :blk &done;
        };

        /// The namespace of the functions of the conditions: the machine's `holds`, or what its
        /// `holds_of` gives for this machine.
        const condition_functions = if (d.holds_of) |of| of(@This()) else d.holds;

        /// The kind of window a call of `op` that is done reopens its window as, by a
        /// `.reopenWith` in its `then` or in that of an action that sends to it, or opens by an
        /// `.openWith` there; null for none.
        pub fn reopenKindOf(comptime op: Operation) ?WindowKind {
            const k = comptime reopen_kinds[@backingInt(op)] orelse return null;
            return @fromBackingInt(k);
        }

        const reopen_kinds = check.reopenWithKinds(&machine);

        /// The params the app core's `reopens` gives for a call of `op` that is done, those of
        /// the kind `reopenKindOf(op)`; `void` for an operation that reopens no window so.
        pub fn ReopensOf(comptime op: Operation) type {
            const kind = comptime reopenKindOf(op) orelse return void;
            return WindowParamsOf(kind);
        }

        /// How the effect `effect` ended: its result, or its error.
        pub fn Ended(comptime effect: Effect) type {
            return union(enum) {
                result: ResultOf(effect),
                failure: OpError,
            };
        }

        /// A step of `op`: one of the effects it lists, with its request.
        pub fn StepOf(comptime op: Operation) type {
            return UnionOf(EffectOf(op), listed(op), listedTypes(op, RequestOf));
        }

        /// The effect of `op` that ended, with its result or its error; for an operation that
        /// asks (`asks`), or the question it asked: `asked`, answered or cancelled
        /// (`Asked(op)`).
        pub fn Last(comptime op: Operation) type {
            if (comptime !asks(op)) return UnionOf(EffectOf(op), listed(op), listedTypes(op, Ended));
            const names = listed(op) ++ .{"asked"};
            return UnionOf(EnumOf(names), names, listedTypes(op, Ended) ++ .{Asked(op)});
        }

        /// How a question of `op` ended: its answer, or the error `Cancelled`, where the
        /// person cancelled it, the driver cancelled the call, or its window closed or the app
        /// quit.
        pub fn Asked(comptime op: Operation) type {
            return union(enum) {
                result: AnsweredOf(op),
                failure: OpError,
            };
        }

        /// The answer to a question of `op`, as `step` is handed it: a case per view `op`
        /// asks with, which holds the answer in that view (`AnsweredIn(view)`). The view's
        /// form, if it has one, is still open while `step` reads it.
        pub fn AnsweredOf(comptime op: Operation) type {
            const o = d.operations[@backingInt(op)];
            var names: [o.asks.len][]const u8 = undefined;
            var types: [o.asks.len]type = undefined;
            for (o.asks, &names, &types) |v, *name, *T| {
                name.* = @tagName(v);
                T.* = AnsweredIn(@field(View, @tagName(v)));
            }
            const done_names = names;
            const done_types = types;
            return UnionOf(EnumOf(&done_names), &done_names, &done_types);
        }

        /// An answer in `view`: a case per action of it that answers (`.answer`), which holds
        /// the action's payload (`PayloadOf(action)`, `void` for none).
        pub fn AnsweredIn(comptime view: View) type {
            const names = answering(view);
            var types: [names.len]type = undefined;
            for (names, &types) |name, *T| T.* = PayloadOf(@field(Action, name));
            const done = types;
            return UnionOf(EnumOf(names), names, &done);
        }

        /// The actions of `view` that answer a question, in their order.
        fn answering(comptime view: View) []const []const u8 {
            var names: []const []const u8 = &.{};
            for (d.views[@backingInt(view)].actions) |a| {
                if (a.do.where == .answer) names = names ++ .{@tagName(a.name)};
            }
            return names;
        }

        /// The answer of `action`, with `payload`, in `view`, a view `op` asks with, as
        /// `AnsweredOf(op)`. The runtime takes an answer only from an action of the view that
        /// answers, with the payload of the action's type.
        pub fn answeredOf(comptime op: Operation, view: View, action: Action, payload: Payload) AnsweredOf(op) {
            inline for (d.operations[@backingInt(op)].asks) |v| {
                const asked = @field(View, @tagName(v));
                if (view == asked) {
                    inline for (comptime answering(asked)) |name| {
                        const by = @field(Action, name);
                        if (action == by) {
                            const value = @field(payload, payload_names[payload_case[@backingInt(by)]]);
                            const in = @unionInit(AnsweredIn(asked), name, value);
                            return @unionInit(AnsweredOf(op), @tagName(v), in);
                        }
                    }
                    std.debug.panic("{t} was answered by {t}, which answers no question in it", .{ view, action });
                }
            }
            std.debug.panic("{t} was answered in {t}, which it doesn't ask with", .{ op, view });
        }

        /// Does a call of `op` ask the person?
        pub fn asks(comptime op: Operation) bool {
            return d.operations[@backingInt(op)].asks.len != 0;
        }

        /// A question of `op`: one of the views it asks with, with its params, which only
        /// `step` gives: no target opens such a view.
        pub fn AskOf(comptime op: Operation) type {
            const o = d.operations[@backingInt(op)];
            var names: [o.asks.len][]const u8 = undefined;
            var types: [o.asks.len]type = undefined;
            for (o.asks, &names, &types) |v, *name, *T| {
                name.* = @tagName(v);
                T.* = ViewParamsOf(@field(View, @tagName(v)));
            }
            const done_names = names;
            const done_types = types;
            return UnionOf(EnumOf(&done_names), &done_names, &done_types);
        }

        /// The progress of a step of `op`: the data of the effect it reports for.
        pub fn StepProgress(comptime op: Operation) type {
            return UnionOf(EffectOf(op), listed(op), listedTypes(op, ProgressOf));
        }

        /// What the app core's `step` answers for `op`: the request of one of
        /// the effects it lists, `done`, or `fail` with the error that fails
        /// the operation; for an operation that asks, also `ask`, a question
        /// (`AskOf(op)`).
        pub fn Next(comptime op: Operation) type {
            const names = listed(op);
            const all = names ++ .{ "done", "fail" };
            const types = listedTypes(op, RequestOf) ++ .{ void, OpError };
            if (comptime asks(op)) return UnionOf(EnumOf(all ++ .{"ask"}), all ++ .{"ask"}, types ++ .{AskOf(op)});
            return UnionOf(EnumOf(all), all, types);
        }

        /// The names of the effects `op` lists. The checks refuse one the
        /// machine doesn't have.
        fn listed(comptime op: Operation) []const []const u8 {
            const o = d.operations[@backingInt(op)];
            var names: [o.effects.len][]const u8 = undefined;
            for (o.effects, &names) |e, *name| name.* = @tagName(e);
            const done = names;
            return &done;
        }

        /// `Of(effect)` of each effect `op` lists.
        fn listedTypes(comptime op: Operation, comptime Of: fn (comptime Effect) type) []const type {
            const names = listed(op);
            var types: [names.len]type = undefined;
            for (names, &types) |name, *T| T.* = Of(@field(Effect, name));
            const done = types;
            return &done;
        }
        /// The form of `view`, or null for a view without one; at compile
        /// time and at run time.
        pub fn formOf(view: View) ?Form {
            if (form_names.len == 0) return null;
            const index = machine.views[@backingInt(view)].form orelse return null;
            return @fromBackingInt(index);
        }
        pub fn FieldsOf(comptime form: Form) type {
            return @FieldType(Fields, @tagName(form));
        }
        /// An action an edit of a field sends (`on_edit`): the view that declares it, the
        /// view's form, the field by its name, and the action.
        pub const EditAction = struct { view: View, form: Form, field: [:0]const u8, action: Action };
        /// Every action an edit of a field sends, in the order of the views and of their actions.
        pub const edit_actions: []const EditAction = blk: {
            @setEvalBranchQuota(quota);
            var out: []const EditAction = &.{};
            for (machine.views, 0..) |v, i| for (v.actions) |a| {
                const field = a.on_edit orelse continue;
                const form: Form = @fromBackingInt(v.form.?);
                out = out ++ .{EditAction{
                    .view = @fromBackingInt(i),
                    .form = form,
                    .field = @typeInfo(FieldsOf(form)).@"struct".field_names[field],
                    .action = @fromBackingInt(a.action),
                }};
            };
            break :blk out;
        };
        /// Is `action` sent by edits alone: every view that declares it takes it `on_edit`, and it
        /// is no global action and no app's? A shell never sends it, and the header has no send
        /// of it.
        pub fn sentByEditsAlone(comptime action: Action) bool {
            @setEvalBranchQuota(quota);
            const i = @backingInt(action);
            for (machine.global) |a| if (a.action == i) return false;
            for (machine.app) |info| if (info.def.action == i) return false;
            var edited = false;
            for (machine.views) |v| for (v.actions) |a| if (a.action == i) {
                if (a.on_edit == null) return false;
                edited = true;
            };
            return edited;
        }
        /// The payload of the action `e` an edit of its field sends, from the fields of the
        /// edit: the value edited, or null where the edit leaves the field alone.
        pub fn editPayload(comptime e: EditAction, fields: FieldsOf(e.form)) ?Payload {
            var payload: PayloadOf(e.action) = undefined;
            @field(payload, e.field) = @field(fields, e.field) orelse return null;
            return payloadOf(e.action, payload);
        }
        /// A text or none for each field of `form`, by the field's name: the
        /// errors or the hints the app core's `validate` says of them.
        pub fn NotesOf(comptime form: Form) type {
            return Notes(FieldsOf(form));
        }
        /// A flag for each field of `form`, by the field's name: the fields
        /// the app core's `validate` says are quiet, not valid with nothing
        /// to show yet.
        pub fn FlagsOf(comptime form: Form) type {
            return Flags(FieldsOf(form));
        }
        /// The fields of `form` as an enum, in their order: what `labelOf`
        /// takes, and the header's `<prefix>_<Form>_field`.
        pub fn FieldOf(comptime form: Form) type {
            @setEvalBranchQuota(quota);
            return std.meta.FieldEnum(FieldsOf(form));
        }
        /// The label of `field` of `form`: the `label` its fields type
        /// declares, or null for a form whose type declares none.
        pub fn labelOf(comptime form: Form, field: FieldOf(form)) ?[]const u8 {
            const F = FieldsOf(form);
            return if (@hasDecl(F, "label")) F.label(field) else null;
        }
        pub fn NotificationOf(comptime kind: NotificationKind) type {
            return @FieldType(Notification, @tagName(kind));
        }
        pub fn SourceRequestOf(comptime source: Source) type {
            return @FieldType(SourceRequest, @tagName(source));
        }
        /// What the app core's `sources` hook answers for `source`, whose type of request is
        /// `R`: `?R` for a source of one run, `[]const R` for one of many.
        pub fn SourceRequestsOf(comptime source: Source) type {
            const R = SourceRequestOf(source);
            return switch (d.sources[@backingInt(source)].runs) {
                .one => ?R,
                .many => []const R,
            };
        }

        /// The source whose runs post the kind `kind`, null for a kind that
        /// arrives with `notify`.
        pub fn sourceOfKind(kind: NotificationKind) ?Source {
            if (comptime d.sources.len == 0 or d.notifications.len == 0) return null;
            return sourceOf("posts", @backingInt(kind));
        }

        /// The source whose runs start the task `task`, null for a task that
        /// starts with `start_task`.
        pub fn sourceOfTask(task: Task) ?Source {
            if (comptime d.sources.len == 0 or d.tasks.len == 0) return null;
            return sourceOf("starts", @backingInt(task));
        }

        /// Does an action or an operation name `task` among those it starts (`def.Action.starts`,
        /// `def.Operation.starts`)? Such a task is the machine's: `start_task` refuses it.
        pub fn wayStarts(task: Task) bool {
            if (comptime d.tasks.len == 0) return false;
            return way_started[@backingInt(task)];
        }

        /// Whether an action or an operation starts each task, by its place.
        const way_started: [d.tasks.len]bool = blk: {
            var out: [d.tasks.len]bool = @splat(false);
            for (machine.operations) |o| for (o.starts) |i| {
                out[i] = true;
            };
            for (machine.global) |a| for (a.starts) |i| {
                out[i] = true;
            };
            for (machine.app) |info| for (info.def.starts) |i| {
                out[i] = true;
            };
            for (machine.views) |v| for (v.actions) |a| for (a.starts) |i| {
                out[i] = true;
            };
            break :blk out;
        };

        /// Does `source` name the kind `kind` among those it posts?
        pub fn sourcePosts(source: Source, kind: NotificationKind) bool {
            const of = sourceOfKind(kind) orelse return false;
            return of == source;
        }

        /// Does `source` name the task `task` among those it starts?
        pub fn sourceStarts(source: Source, task: Task) bool {
            const of = sourceOfTask(task) orelse return false;
            return of == source;
        }

        fn sourceOf(comptime field: []const u8, index: m.Index) ?Source {
            for (machine.sources, 0..) |s, i| {
                for (@field(s, field)) |named| if (named == index) return @fromBackingInt(@intCast(i));
            }
            return null;
        }
        pub fn ItemOf(comptime list: List) type {
            return @FieldType(Item, @tagName(list));
        }

        /// The actions that can lead to `op`, as the checks follow targets
        /// (check.zig, `reaching`), in the order of `Action`: a union with a
        /// case per action, which holds the action's payload
        /// (`PayloadOf(action)`, `void` for none).
        pub fn ActionOf(comptime op: Operation) type {
            @setEvalBranchQuota(quota);
            const actions = reach[@backingInt(op)].actions;
            var names: [actions.len][]const u8 = undefined;
            var types: [actions.len]type = undefined;
            for (actions, &names, &types) |a, *name, *T| {
                name.* = action_names[a];
                T.* = payload_cases[payload_case[a]];
            }
            const done_names = names;
            return UnionOf(EnumOf(&done_names), &done_names, &types);
        }

        /// What a call of `op` holds of the action behind it: `ActionOf(op)`,
        /// or `?ActionOf(op)` if `op` can also run without an action, on the
        /// way from `start` or as the operation of a task.
        pub fn CallAction(comptime op: Operation) type {
            return if (reach[@backingInt(op)].without_action) ?ActionOf(op) else ActionOf(op);
        }

        /// The action behind a call of `op` with its payload, as
        /// `CallAction(op)`. The runtime reaches `op` only from the actions
        /// `ActionOf(op)` names, with the payload of the action's type.
        pub fn callAction(comptime op: Operation, action: ?Action, payload: Payload) CallAction(op) {
            const Of = ActionOf(op);
            const of_op = reach[@backingInt(op)];
            const a = action orelse {
                if (comptime of_op.without_action) return null;
                std.debug.panic("{t} ran without an action, which the checks rule out", .{op});
            };
            inline for (of_op.actions) |index| {
                if (@backingInt(a) == index) {
                    const name = payload_names[payload_case[index]];
                    if (!std.mem.eql(u8, @tagName(std.meta.activeTag(payload)), name))
                        std.debug.panic("{t} ran with a payload of the case {t}", .{ a, std.meta.activeTag(payload) });
                    return @unionInit(Of, action_names[index], @field(payload, name));
                }
            }
            std.debug.panic("{t} ran for the action {t}, which the checks say can't reach it", .{ op, a });
        }

        /// The payload `send` takes for `action`: the type it names, `void`
        /// for none. An action has one payload type in the whole machine.
        pub fn PayloadOf(comptime action: Action) type {
            return payload_cases[payload_case[@backingInt(action)]];
        }

        /// `payload` as the case of `Payload` it is.
        pub fn payloadOf(comptime action: Action, payload: PayloadOf(action)) Payload {
            return @unionInit(Payload, payload_names[payload_case[@backingInt(action)]], payload);
        }

        /// The case of `Payload` of each action, by its index: that of the
        /// type the action names wherever it is declared, `none` for none.
        /// The checks refuse an action declared with two payload types.
        pub const payload_case: []const usize = blk: {
            @setEvalBranchQuota(quota);
            if (problem) |p| @compileError(p);
            var out: [action_names.len]usize = @splat(0);
            var lists: []const []const def.Action = &.{ d.global, d.app };
            for (d.views) |v| lists = lists ++ .{v.actions};
            for (lists) |list| for (list) |a| {
                const i = action_index.get(@tagName(a.name)).?;
                out[i] = if (a.payload) |P| std.mem.indexOfScalar(type, payload_cases, P).? else 0;
            };
            const done = out;
            break :blk &done;
        };

        /// A place an action is given something by the app core: the view that accepts it,
        /// null for an app action, which acts in no window, the action, and the type of what
        /// it is given there, the `given` of the action that view takes (`def.Action.given`).
        pub const GivenPlace = struct { view: ?View, action: Action, type: type };

        /// Every place an action is given something: the actions each view takes, its own and
        /// the global ones, in the order of the views and of what each accepts, then the app's.
        /// The app core's `given` hook answers for each.
        pub const given_places: []const GivenPlace = blk: {
            @setEvalBranchQuota(quota);
            var out: []const GivenPlace = &.{};
            for (tables.views, 0..) |v, vi| for (v.accepts) |*info| {
                if (info.app) continue;
                const G = actionDef(Owner.of(info), info.place).given orelse continue;
                const view: View = @fromBackingInt(vi);
                out = out ++ .{GivenPlace{ .view = view, .action = @fromBackingInt(info.def.action), .type = G }};
            };
            for (tables.app) |*info| if (d.app[info.place].given) |G| {
                out = out ++ .{GivenPlace{ .view = null, .action = @fromBackingInt(info.def.action), .type = G }};
            };
            break :blk out;
        };

        /// Is an action given something somewhere?
        pub const has_given = given_places.len != 0;

        /// The type of what the app core gives `action` where `view` accepts it, or the app's
        /// action for a null view; `void` where it is given nothing. A lookup in a table by view
        /// and action, made once per machine.
        pub fn GivenOf(comptime view: ?View, comptime action: Action) type {
            const row: usize = if (view) |v| @backingInt(v) else d.views.len;
            return given_types[row * action_names.len + @backingInt(action)];
        }

        /// What the app core's `given` hook is handed of the top view: its params where `view`
        /// accepts the action, nothing for an app action.
        pub fn GivenParamsOf(comptime view: ?View) type {
            return if (view) |v| ViewParamsOf(v) else void;
        }

        /// The type of what each place is given, by `view * actions + action`, the app's
        /// actions in the row after the views'.
        const given_types: [(d.views.len + 1) * action_names.len]type = blk: {
            @setEvalBranchQuota(quota);
            var out: [(d.views.len + 1) * action_names.len]type = @splat(void);
            for (given_places) |p| {
                const row: usize = if (p.view) |v| @backingInt(v) else d.views.len;
                out[row * action_names.len + @backingInt(p.action)] = p.type;
            }
            break :blk out;
        };

        /// What can lead to each operation (check.zig).
        const reach: []const check.Reach = blk: {
            @setEvalBranchQuota(quota);
            break :blk check.reaching(&machine);
        };

        /// The tables. A machine with a problem has none: it doesn't compile.
        pub const machine: m.Tables = if (problem) |p| @compileError(p) else tables;

        /// A hash of the machine's names, types and tables, made when it is
        /// compiled (digest.zig): a log names the machine it was recorded on by it.
        pub const digest: u64 = @import("digest.zig").of(@This());

        /// What is wrong with the machine (check.zig), or null. Each check is a declaration
        /// of its own, so that each runs under its own `quota`; one runs where those before
        /// it found nothing.
        pub const problem: ?[]const u8 = blk: {
            if (shape_problem) |p| break :blk p;
            if (texts_problem) |p| break :blk p;
            if (words_problem) |p| break :blk p;
            if (secret_problem) |p| break :blk p;
            break :blk unsaid_problem;
        };

        const shape_problem: ?[]const u8 = blk: {
            @setEvalBranchQuota(quota);
            const types: check.Types = .{
                .View = View,
                .ViewParams = ViewParams,
                .Context = Context,
                .Payload = Payload,
                .ErrorInfo = ErrorInfo,
                .conditions = conditions,
                .holds = condition_functions,
                .kept = kept,
            };
            break :blk check.problem(types, d, &tables);
        };

        const texts_problem: ?[]const u8 = blk: {
            @setEvalBranchQuota(quota);
            break :blk check.texts(d, crossings.types());
        };

        const words_problem: ?[]const u8 = blk: {
            @setEvalBranchQuota(quota);
            break :blk check.fieldWords(d);
        };

        const secret_problem: ?[]const u8 = blk: {
            @setEvalBranchQuota(quota);
            var seen: []const type = &.{};
            for (crossings.list) |c| if (check.ownSecret(c.at, c.T, &seen)) |p| break :blk p;
            break :blk null;
        };

        /// A reason of a condition that no action is ever withheld for, or
        /// null: one it gives for no value of what it reads in any view
        /// where an action's `when` names it and can hold (`reasonsIn`).
        /// One pass over the actions: each `when` that names reasons is tried once, and
        /// adds the reasons it gives to its condition's.
        const unsaid_problem: ?[]const u8 = blk: {
            @setEvalBranchQuota(quota);
            var stands: [d.conditions.len]bool = @splat(false);
            var given: [d.conditions.len][]const bool = undefined;
            for (d.conditions, &given) |cond, *g| {
                const count = if (cond.why) |W| @typeInfo(W).@"enum".field_names.len else 0;
                const none: [count]bool = @splat(false);
                g.* = &none;
            }
            for (tables.views, 0..) |v, vi| for (v.accepts) |*info| {
                const owner = Owner.of(info);
                const a = actionDef(owner, info.place);
                const name = a.when orelse continue;
                const ci = @backingInt(conditions.conditionOf(name));
                if (d.conditions[ci].why == null) continue;
                stands[ci] = true;
                if (allTrue(given[ci])) continue;
                const view: ?View = if (owner == .app) null else @fromBackingInt(vi);
                const tried = conditions.trial(name, conditions.placeOf(owner), view, a.given orelse void);
                given[ci] = either(given[ci], tried.given);
            };
            for (tables.app) |*info| {
                const a = d.app[info.place];
                const name = a.when orelse continue;
                const ci = @backingInt(conditions.conditionOf(name));
                if (d.conditions[ci].why == null) continue;
                stands[ci] = true;
                if (allTrue(given[ci])) continue;
                given[ci] = either(given[ci], conditions.trial(name, .app, null, a.given orelse void).given);
            }
            for (d.conditions, stands, given) |cond, stood, g| if (cond.why) |W| {
                const at = "conditions." ++ @tagName(cond.name);
                if (!stood) break :blk at ++ ": it names its reasons, but no action's `when` names it, " ++
                    "so no action is withheld for one";
                for (g, @typeInfo(W).@"enum".field_names) |yes, why| if (!yes) break :blk at ++
                    ": it gives the reason " ++ why ++
                    " for no value of what it reads, in any view where an action's `when` names it and can hold";
            };
            break :blk null;
        };

        fn allTrue(comptime flags: []const bool) bool {
            for (flags) |f| if (!f) return false;
            return true;
        }

        /// Each flag of `a` or of `b`, at its place.
        fn either(comptime a: []const bool, comptime b: []const bool) []const bool {
            var out: [a.len]bool = undefined;
            for (&out, a, b) |*o, x, y| o.* = x or y;
            const done = out;
            return &done;
        }

        const tables: m.Tables = blk: {
            @setEvalBranchQuota(quota);
            break :blk tablesOf();
        };

        /// The types of the values that cross the C ABI, each once: the
        /// params and the view model of a view, the items of its lists, the
        /// payload of an action, the request, the result and the progress
        /// data of an effect, the subject, the data of an error and of a notification, the
        /// fields of a form, the request of a source, the settings and the model of the app's
        /// error. The C ABI and the header ask each
        /// for a C layout (`cabi.requireLayouts`); the runtime and the
        /// simulator don't. The request of an operation stays in the core.
        ///
        /// Each has where in the machine it is first found, named as the
        /// machine's other errors name a place: `views.Home.params`,
        /// `views.Home.view_model`, `views.Home.lists.files`,
        /// `views.Home.actions.pick.payload`, `global.actions.pick.payload`,
        /// `effects.Load.request`, `.result` and `.progress`, `subject`,
        /// `error_data.Failed`, `notifications.Saved`, `forms.Note`,
        /// `sources.Tick.request`, `settings` and `app_error_model`. The errors of
        /// `cabi.requireLayouts` start with it.
        pub const crossing: []const Crossing = crossings.list;

        /// Whether a value of `T` crosses the C ABI as one of `crossing`.
        pub fn crosses(comptime T: type) bool {
            return crossings.has(T);
        }

        const crossings: Crossings = blk: {
            @setEvalBranchQuota(quota);
            var c: Crossings = .{};
            for (d.views) |v| {
                const at = "views." ++ @tagName(v.name);
                c = c.with(v.params, at ++ ".params");
                c = c.with(v.view_model, at ++ ".view_model");
                for (v.lists) |l| c = c.with(l.type, at ++ ".lists." ++ @tagName(l.name));
            }
            // The payloads in the order of `payload_types`.
            for (d.views) |v| for (v.actions) |a| {
                c = c.with(a.payload, "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name) ++ ".payload");
            };
            for (d.global) |a| c = c.with(a.payload, "global.actions." ++ @tagName(a.name) ++ ".payload");
            for (d.app) |a| c = c.with(a.payload, "app.actions." ++ @tagName(a.name) ++ ".payload");
            for (d.windows) |k| c = c.with(k.params, "windows." ++ @tagName(k.name) ++ ".params");
            for (d.effects) |e| {
                const at = "effects." ++ @tagName(e.name);
                c = c.with(e.request, at ++ ".request");
                c = c.with(e.result, at ++ ".result");
                c = c.with(e.progress, at ++ ".progress");
            }
            c = c.with(d.subject, "subject");
            for (d.error_data) |e| c = c.with(e.type, "error_data." ++ @tagName(e.name));
            for (d.notifications) |n| c = c.with(n.type, "notifications." ++ @tagName(n.name));
            for (d.forms) |f| c = c.with(f.type, "forms." ++ @tagName(f.name));
            for (d.sources) |s| c = c.with(s.request, "sources." ++ @tagName(s.name) ++ ".request");
            c = c.with(d.settings, "settings");
            c = c.with(d.app_error_model, "app_error_model");
            break :blk c;
        };

        /// Who declares an action a view accepts: the view, the machine's
        /// global actions or the app's.
        pub const Owner = union(enum) {
            view: View,
            global,
            app,

            /// The owner of `info`, an action a view accepts or the app's.
            pub fn of(info: *const m.Accepted) Owner {
                if (info.app) return .app;
                if (info.source) |s| return .{ .view = @fromBackingInt(s) };
                return .global;
            }
        };

        /// The action at `place` among the actions of `owner`, as its author wrote it.
        pub fn actionDef(comptime owner: Owner, comptime place: usize) def.Action {
            return switch (owner) {
                .view => |v| d.views[@backingInt(v)].actions[place],
                .global => d.global[place],
                .app => d.app[place],
            };
        }

        /// The constant `params` of the action at `action` among the actions
        /// of `owner`.
        pub fn actionConstants(owner: Owner, action: usize) Context {
            @setEvalBranchQuota(quota);
            switch (owner) {
                .view => |v| switch (v) {
                    inline else => |view| inline for (d.views[@backingInt(view)].actions, 0..) |a, ai| {
                        if (a.params) |c| if (ai == action) return comptime constantsOf(c);
                    },
                },
                .global => inline for (d.global, 0..) |a, ai| if (a.params) |c| {
                    if (ai == action) return comptime constantsOf(c);
                },
                .app => inline for (d.app, 0..) |a, ai| if (a.params) |c| {
                    if (ai == action) return comptime constantsOf(c);
                },
            }
            return .{};
        }

        /// The constant `params` of the case at `case` of `route`, or of its `otherwise` if
        /// `case` is null: what the context gains when the runtime takes that way.
        pub fn routeConstants(route: Route, case: ?usize) Context {
            @setEvalBranchQuota(quota);
            if (d.routes.len == 0) {
                return .{};
            } else {
                switch (route) {
                    inline else => |at| {
                        const r = comptime d.routes[@backingInt(at)];
                        if (case) |taken| {
                            inline for (r.cases, 0..) |c, ci| if (c.params) |p| {
                                if (ci == taken) return comptime constantsOf(p);
                            };
                        } else if (r.otherwise_params) |p| return comptime constantsOf(p);
                    },
                }
                return .{};
            }
        }

        /// The machine's conditions, in the order of `conditions`.
        pub const Condition = EnumOf(namesOf(d.conditions));

        /// Why an action is withheld: a case for each condition that names
        /// its reasons, in the order of `conditions`, which holds the value
        /// of its enum (`ReasonOf`).
        pub const Reason = UnionOf(EnumOf(reasoned_names), reasoned_names, reasoned_types);

        /// Does a condition of the machine name its reasons?
        pub const has_reasons = reasoned_names.len != 0;

        /// The machine's projections of the model that take a param, in
        /// the order of `projections`.
        pub const Projection = EnumOf(namesOf(d.projections));

        /// The type of the argument of the projection `p`: that of the
        /// param it takes, without `?`.
        pub fn ArgumentOf(comptime p: Projection) type {
            return Bare(@FieldType(Context, argumentName(p)));
        }

        /// The type of the answer of the projection `p`.
        pub fn AnswerOf(comptime p: Projection) type {
            return d.projections[@backingInt(p)].type;
        }

        /// A projection with its argument: what the runtime asks the app
        /// core's `project` hook.
        pub const Argument = UnionOf(Projection, namesOf(d.projections), blk: {
            var out: [d.projections.len]type = undefined;
            for (&out, 0..) |*T, i| T.* = ArgumentOf(@fromBackingInt(i));
            const done = out;
            break :blk &done;
        });

        /// A projection with its answer: what the `project` hook answers.
        pub const Answer = UnionOf(Projection, namesOf(d.projections), blk: {
            var out: [d.projections.len]type = undefined;
            for (&out, d.projections) |*T, p| T.* = p.type;
            const done = out;
            break :blk &done;
        });

        /// The name of the param the projection `p` takes.
        fn argumentName(comptime p: Projection) []const u8 {
            return @tagName(d.projections[@backingInt(p)].of.name.?);
        }

        /// The projection called `name`.
        fn projectionOf(comptime name: def.Name) Projection {
            return @field(Projection, @tagName(name));
        }

        /// The reasons of the condition `c`: the enum its `why` names.
        pub fn ReasonOf(comptime c: Condition) type {
            return d.conditions[@backingInt(c)].why orelse
                @compileError("the condition " ++ @tagName(c) ++ " names no reasons");
        }

        /// `why`, a reason of the condition `c`, as a `Reason`.
        pub fn reasonOf(comptime c: Condition, why: ReasonOf(c)) Reason {
            return @unionInit(Reason, @tagName(c), why);
        }

        /// The condition whose reason `reason` is.
        pub fn conditionOfReason(reason: Reason) Condition {
            switch (reason) {
                inline else => |_, tag| return @field(Condition, @tagName(tag)),
            }
        }

        /// Every reason of every condition, each named `condition.reason`,
        /// in the order of the conditions and of each one's enum: the flat
        /// ids of the C ABI (`reasonId`).
        pub const reason_names: []const []const u8 = blk: {
            @setEvalBranchQuota(quota);
            var out: []const []const u8 = &.{};
            for (reasoned_names, reasoned_types) |name, W| for (@typeInfo(W).@"enum".field_names) |why| {
                out = out ++ .{name ++ "." ++ why};
            };
            break :blk out;
        };

        /// Every reason of every condition, in the order of `reason_names`.
        pub const reasons: []const Reason = blk: {
            @setEvalBranchQuota(quota);
            var out: []const Reason = &.{};
            for (reasoned_names, reasoned_types) |name, W| for (0..@typeInfo(W).@"enum".field_names.len) |i| {
                out = out ++ .{@unionInit(Reason, name, valueAt(W, i))};
            };
            break :blk out;
        };

        /// The flat id of `reason`, its place in `reason_names`.
        pub fn reasonId(reason: Reason) u32 {
            switch (reason) {
                inline else => |why, tag| {
                    return @intCast(reason_offsets[@backingInt(tag)] + valueIndex(@TypeOf(why), why));
                },
            }
        }

        /// The names of the conditions that name their reasons.
        const reasoned_names: []const []const u8 = blk: {
            var out: []const []const u8 = &.{};
            for (d.conditions) |c| if (c.why != null) {
                out = out ++ .{@tagName(c.name)};
            };
            break :blk out;
        };

        /// Their enums, in the order of `reasoned_names`.
        const reasoned_types: []const type = blk: {
            var out: []const type = &.{};
            for (d.conditions) |c| if (c.why) |W| {
                out = out ++ .{W};
            };
            break :blk out;
        };

        /// Where the reasons of each condition of `reasoned_names` begin among `reason_names`.
        const reason_offsets: [reasoned_types.len]usize = blk: {
            var out: [reasoned_types.len]usize = undefined;
            var at: usize = 0;
            for (&out, reasoned_types) |*o, W| {
                o.* = at;
                at += @typeInfo(W).@"enum".field_names.len;
            }
            break :blk out;
        };

        /// What a condition says where it stands: it holds, or it doesn't,
        /// with its reason if it names its reasons and can hold there.
        pub const Verdict = union(enum) {
            yes,
            no: ?Reason,

            pub fn holds(v: Verdict) bool {
                return v == .yes;
            }
        };

        /// Every variable a condition reads, each once, in the order the
        /// conditions read them: `live`, `view`, `params`, `context`,
        /// `payload` and `error` by those names, a value of the state as
        /// `state.` and its path, such as `state.sync.status`, a param as
        /// `param.` and its name, and a projection as `projection.` and its
        /// name.
        pub const Variable = EnumOf(variable_names);

        /// The type of the value of the variable `v`: the type of the field
        /// of the state at its path; `State` for `live`; `View` for `view`,
        /// which a route holds as a `?View`; the type of the param's field of
        /// `Context`, a `?T`, for a param, which a view may hold as a `T`;
        /// `?AnswerOf(p)` for the projection `p`, null where the top view
        /// holds no argument; `ViewParams`, `Context`, `Payload` and
        /// `?ErrorInfo` for the others.
        pub fn ValueOf(comptime v: Variable) type {
            const r = variables[@backingInt(v)];
            return switch (r.of) {
                .live => State,
                .state => check.fieldAt(State, @tagName(r.name.?)).?,
                .view => View,
                .param => @FieldType(Context, @tagName(r.name.?)),
                .params => ViewParams,
                .context => Context,
                .payload => Payload,
                .@"error" => ?ErrorInfo,
                .projection => ?AnswerOf(projectionOf(r.name.?)),
                .window => WindowValue(@tagName(r.name.?)),
            };
        }

        /// The machine's conditions, by where they stand, and what they read.
        ///
        /// `when`, `requires`, `opens`, `routeCase`, `taskWhen` and `sourceWhen` say whether
        /// the condition of a place holds, and `verdict` what the `when` of an
        /// action gives, with its reason, from `cx`, which has the fields the
        /// place may read: `state` (a `*const State`) and `view` (a `?View`)
        /// always; `params` (`ViewParams`) in a `when` and a `requires`;
        /// `context`, `payload` and `error` in a route, and `error` in a
        /// `when` of a view's own action and a `requires`, the one the top
        /// view holds (`?ErrorInfo`); and `answers` in a
        /// `when`, a `requires` and a route, whose `answer(p, argument)`
        /// gives the app core's answer to the projection `p`. A place
        /// without a condition holds. A condition that reads a param the top
        /// view doesn't hold, or a projection of one, doesn't hold, and
        /// neither its function nor the app core is asked; nor are they for
        /// a param that is null where the function takes a `T`, not a `?T`,
        /// or the answer `A` of a projection of it, not a `?A`. One that
        /// reads nothing but the top view is worked out at compile time
        /// wherever the view is known then, and so is one that holds there
        /// for no values of the few-valued variables it reads. A condition
        /// that names its reasons holds where it gives `.yes`.
        ///
        /// `reads`, `whenOf`, `requiresOf`, `caseOf`, `taskWhenOf` and `sourceWhenOf` say
        /// which condition stands where and which variables it reads,
        /// `canHold` whether an action's condition can hold in a view at
        /// all, `reasonsIn` which reasons it can give there, `valueOf`
        /// the value of a variable of the state, and `argumentOf` the
        /// argument of a projection the params of a view hold. `waysOf`,
        /// `waysFrom` and `ways_taken` say which ways of a route a place
        /// takes, tried at compile time as `canHold` tries a condition.
        pub const conditions = struct {
            /// The `when` of the action at `action` among the actions of
            /// `owner`. `cx.params` is the `ViewParams` of the top view, which
            /// is the owner for one of its own actions; an app action reads
            /// the live state of the app alone.
            pub fn when(owner: Owner, action: usize, cx: anytype) bool {
                return verdict(owner, action, cx) == .yes;
            }

            /// What the `when` of the action at `action` among the actions of
            /// `owner` says, as `when` reads it: it holds, or it doesn't, with
            /// the reason of a condition that names its reasons where it can
            /// hold.
            pub fn verdict(owner: Owner, action: usize, cx: anytype) Verdict {
                @setEvalBranchQuota(quota);
                switch (owner) {
                    .view => |v| switch (v) {
                        inline else => |view| {
                            const dv = comptime d.views[@backingInt(view)];
                            inline for (dv.actions, 0..) |a, ai| if (a.when) |name| {
                                if (ai == action) return holds(name, .own, view, actionNamed(a.name), .{
                                    .state = cx.state,
                                    .params = paramsOf(@tagName(dv.name), cx.params),
                                    .@"error" = cx.@"error",
                                    .answers = cx.answers,
                                    .window = cx.window,
                                    .given = givenOf(cx),
                                });
                            };
                        },
                    },
                    .global => inline for (d.global, 0..) |a, ai| if (a.when) |name| {
                        if (ai == action) switch (cx.view.?) {
                            inline else => |top| return holds(name, .global, top, actionNamed(a.name), .{
                                .state = cx.state,
                                .params = paramsOf(@tagName(top), cx.params),
                                .all = cx.params,
                                .answers = cx.answers,
                                .window = cx.window,
                                .given = givenOf(cx),
                            }),
                        };
                    },
                    .app => return appVerdict(action, cx),
                }
                return .yes;
            }

            /// What the `when` of the app's action at `action` says, from
            /// `cx.state`, the live state of the app, and what the action is
            /// given, `cx.given`, with the answers of the projections of it in
            /// no window, `cx.answers`, for an action given something.
            pub fn appVerdict(action: usize, cx: anytype) Verdict {
                @setEvalBranchQuota(quota);
                inline for (d.app, 0..) |a, ai| if (a.when) |name| {
                    if (ai == action) return holds(name, .app, null, actionNamed(a.name), .{
                        .state = cx.state,
                        .given = givenOf(cx),
                        .answers = answersOf(cx),
                    });
                };
                return .yes;
            }

            /// What the app core gives the action whose `when` is asked, `cx.given`, where `cx`
            /// has it: its `of(view, action)` answers `GivenOf(view, action)`, asked where the
            /// condition reads a param of it.
            fn givenOf(cx: anytype) FieldOr(@TypeOf(cx), "given") {
                return if (comptime @hasField(@TypeOf(cx), "given")) cx.given else {};
            }

            /// The answers of the projections `cx` has, where it has them.
            fn answersOf(cx: anytype) FieldOr(@TypeOf(cx), "answers") {
                return if (comptime @hasField(@TypeOf(cx), "answers")) cx.answers else {};
            }

            fn FieldOr(comptime Cx: type, comptime name: []const u8) type {
                return if (@hasField(Cx, name)) @FieldType(Cx, name) else void;
            }

            fn actionNamed(comptime name: def.Name) Action {
                return @field(Action, @tagName(name));
            }

            /// The `requires` of `view`, which is on top. A condition that
            /// names its reasons holds where it gives `.yes`.
            pub fn requires(view: View, cx: anytype) bool {
                @setEvalBranchQuota(quota);
                switch (view) {
                    inline else => |at| {
                        const dv = comptime d.views[@backingInt(at)];
                        // A dialog the model opens rests on its condition, read with it on top.
                        if (dv.opens != null) return opens(at, .{
                            .state = cx.state,
                            .view = @as(?View, at),
                            .window = cx.window,
                        });
                        const r = dv.requires orelse return true;
                        return holds(r.holds, .requires, at, null, .{
                            .state = cx.state,
                            .params = paramsOf(@tagName(dv.name), cx.params),
                            .@"error" = cx.@"error",
                            .answers = cx.answers,
                            .window = cx.window,
                        }) == .yes;
                    },
                }
            }

            /// The condition `view`, a dialog the model opens, opens on (`def.View.opens`), from
            /// `cx`: `state`, `view`, the view on top (a `?View`, which is set), and `window`.
            /// False for a view no condition opens.
            pub fn opens(view: View, cx: anytype) bool {
                @setEvalBranchQuota(quota);
                switch (view) {
                    inline else => |at| {
                        const o = comptime d.views[@backingInt(at)].opens;
                        if (comptime o == null) return false;
                        return holds(o.?.when, .opens, null, null, cx) == .yes;
                    },
                }
            }

            /// The `when` of the case at `case` in `route`.
            pub fn routeCase(route: Route, case: usize, cx: anytype) bool {
                @setEvalBranchQuota(quota);
                if (d.routes.len == 0) {
                    return true;
                } else {
                    switch (route) {
                        inline else => |at| inline for (d.routes[@backingInt(at)].cases, 0..) |c, ci| {
                            if (ci == case) return holds(c.when, .route, null, null, cx) == .yes;
                        },
                    }
                    return true;
                }
            }

            /// The `when` of `task`.
            pub fn taskWhen(task: Task, cx: anytype) bool {
                @setEvalBranchQuota(quota);
                if (d.tasks.len == 0) {
                    return true;
                } else {
                    switch (task) {
                        inline else => |at| {
                            const t = comptime d.tasks[@backingInt(at)];
                            const name = t.when orelse return true;
                            return holds(name, .task, null, null, cx) == .yes;
                        },
                    }
                }
            }

            /// The `when` of `source`.
            pub fn sourceWhen(source: Source, cx: anytype) bool {
                @setEvalBranchQuota(quota);
                if (d.sources.len == 0) {
                    return true;
                } else {
                    switch (source) {
                        inline else => |at| {
                            const s = comptime d.sources[@backingInt(at)];
                            const name = s.when orelse return true;
                            return holds(name, .source, null, null, cx) == .yes;
                        },
                    }
                }
            }

            /// Can the `when` of the action at `place` among the actions of
            /// `owner` hold where `view` accepts the action? Not if it reads a
            /// param neither `view` holds nor the action is given, nor if it
            /// holds in `view` for no values of what it reads beside the view,
            /// where those have few values each (`valueCount`) and at most
            /// `tried_values` combinations, or at most that many the facts of
            /// the view leave (`related`). The runtime never makes such an
            /// action available there, and the simulator has no point for it.
            pub fn canHold(comptime view: View, comptime owner: Owner, comptime place: usize) bool {
                const a = actionDef(owner, place);
                const name = a.when orelse return true;
                return comptime possible(name, placeOf(owner), if (owner == .app) null else view, a.given orelse void);
            }

            /// Can the `when` of the app's action at `place` hold, offered with no window?
            pub fn canHoldApp(comptime place: usize) bool {
                const name = d.app[place].when orelse return true;
                return comptime possible(name, .app, null, d.app[place].given orelse void);
            }

            /// The reasons the `when` of the action at `place` among the
            /// actions of `owner` can give where `view` accepts the action, in
            /// the order of its enum: none for a condition that names no
            /// reasons or can't hold there; those the values it is tried with
            /// give there (`canHold`); and every one where it is not tried, as
            /// where it reads a variable of many values.
            pub fn reasonsIn(comptime view: View, comptime owner: Owner, comptime place: usize) []const Reason {
                comptime {
                    const a = actionDef(owner, place);
                    const name = a.when orelse return &.{};
                    const W = declOf(name).why orelse return &.{};
                    const view_at: ?View = if (owner == .app) null else view;
                    const given = trial(name, placeOf(owner), view_at, a.given orelse void).given;
                    var out: []const Reason = &.{};
                    for (given, 0..) |g, i| if (g) {
                        out = out ++ .{@unionInit(Reason, @tagName(name), valueAt(W, i))};
                    };
                    return out;
                }
            }

            /// The relations of the machine, the conditions it names as always holding, in their
            /// order (`def.Machine.relations`).
            pub const relations: [d.relations.len]Condition = blk: {
                var out: [d.relations.len]Condition = undefined;
                for (&out, d.relations) |*c, rel| c.* = conditionOf(rel.always);
                break :blk out;
            };

            /// The first relation that doesn't hold in the open view `view`, of those that stand
            /// in it (`standsIn`), or null: each read from `cx` as the view's `requires` is,
            /// with the view's params, its error and its window.
            pub fn brokenRelation(view: View, cx: anytype) ?Condition {
                @setEvalBranchQuota(quota);
                if (d.relations.len == 0) return null;
                switch (view) {
                    inline else => |at| {
                        const vcx = .{
                            .state = cx.state,
                            .params = paramsOf(@tagName(at), cx.params),
                            .@"error" = cx.@"error",
                            .answers = cx.answers,
                            .window = cx.window,
                        };
                        inline for (d.relations, 0..) |rel, i| {
                            if (comptime !standsIn(i, at)) continue;
                            if (holds(rel.always, .requires, at, null, vcx) != .yes) return relations[i];
                        }
                    },
                }
                return null;
            }

            /// Why the `when` of the action at `place` among the actions of `owner` can't give
            /// `reason` where `view` accepts the action, though it could by what it reads alone:
            /// the facts of the view that rule it out, in words, such as `the relation
            /// stashOnBranch, with the requires of StashView`. Null where they don't, as where
            /// it gives the reason there, or can't by what it reads; and in a machine without
            /// relations, whose trial reads no fact.
            pub fn ruledOut(
                comptime view: View,
                comptime owner: Owner,
                comptime place: usize,
                comptime reason: Reason,
            ) ?[]const u8 {
                comptime {
                    if (owner == .app or d.relations.len == 0) return null;
                    const a = actionDef(owner, place);
                    const name = a.when orelse return null;
                    if (!std.mem.eql(u8, @tagName(reason), @tagName(name))) return null;
                    const W = declOf(name).why.?;
                    const k = valueIndex(W, @field(reason, @tagName(name)));
                    const G = a.given orelse void;
                    const p = placeOf(owner);
                    if (!trialUnder(name, p, view, G, null).given[k]) return null;
                    const all: [d.relations.len]bool = @splat(true);
                    if (trialUnder(name, p, view, G, &all).given[k]) return null;
                    const none: [d.relations.len]bool = @splat(false);
                    const has_requires = d.views[@backingInt(view)].requires != null;
                    const ground = "the requires of " ++ @tagName(view);
                    if (has_requires and !trialUnder(name, p, view, G, &none).given[k]) return ground;
                    var out: []const u8 = "";
                    for (d.relations, 0..) |rel, i| {
                        var one = none;
                        one[i] = true;
                        if (trialUnder(name, p, view, G, &one).given[k]) continue;
                        out = out ++ (if (out.len == 0) "" else ", or ") ++ "the relation " ++ @tagName(rel.always);
                    }
                    const by = if (out.len == 0) "the relations together" else out;
                    return if (has_requires) by ++ ", with " ++ ground else by;
                }
            }

            /// The variables the condition `c` reads, in the order its function takes them.
            pub fn reads(comptime c: Condition) []const Variable {
                const list = d.conditions[@backingInt(c)].reads;
                var out: [list.len]Variable = undefined;
                for (&out, list) |*v, r| v.* = @fromBackingInt(indexOfRead(variables, r).?);
                const done = out;
                return &done;
            }

            /// The condition of the `when` of `action` where `view` accepts
            /// it, its own or a global one; null for an action without one,
            /// or one `view` doesn't accept.
            pub fn whenOf(comptime view: View, comptime action: Action) ?Condition {
                for (machine.views[@backingInt(view)].accepts) |*info| if (info.def.action == @backingInt(action)) {
                    const a = actionDef(Owner.of(info), info.place);
                    return if (a.when) |name| conditionOf(name) else null;
                };
                return null;
            }

            /// The condition of the `when` of the app's `action`, null for an
            /// action without one, or one that is not the app's: an action of
            /// a view, or a global one, is named by `whenOf` in a view that
            /// accepts it, and an app's action by this alone, as no view
            /// accepts it.
            pub fn appWhenOf(comptime action: Action) ?Condition {
                for (machine.app) |info| if (info.def.action == @backingInt(action)) {
                    const a = d.app[info.place];
                    return if (a.when) |name| conditionOf(name) else null;
                };
                return null;
            }

            /// The condition of the `requires` of `view`, null for a view without one.
            pub fn requiresOf(comptime view: View) ?Condition {
                const r = d.views[@backingInt(view)].requires orelse return null;
                return conditionOf(r.holds);
            }

            /// The condition of the case at `case` in `route`.
            pub fn caseOf(comptime route: Route, comptime case: usize) Condition {
                return conditionOf(d.routes[@backingInt(route)].cases[case].when);
            }

            /// The condition of the `when` of `task`, null for a task without one.
            pub fn taskWhenOf(comptime task: Task) ?Condition {
                return conditionOf(d.tasks[@backingInt(task)].when orelse return null);
            }

            /// The condition of the `when` of `source`, null for a source without one.
            pub fn sourceWhenOf(comptime source: Source) ?Condition {
                return conditionOf(d.sources[@backingInt(source)].when orelse return null);
            }

            /// What kind of variable `v` is: a value of the state, the view, a param, …
            pub fn kindOf(comptime v: Variable) def.Read.Of {
                return variables[@backingInt(v)].of;
            }

            /// The value of the variable `v` in `state`: a variable of the
            /// state, `live` or a value at a path. The others are read where
            /// a condition stands.
            pub fn valueOf(comptime v: Variable, state: *const State) ValueOf(v) {
                const r = variables[@backingInt(v)];
                return switch (r.of) {
                    .live => state.*,
                    .state => stateValue(@tagName(r.name.?), state),
                    else => @compileError("the variable " ++ @tagName(v) ++ " is not a value of the state"),
                };
            }

            /// The projection the variable `v` reads, one of `kindOf` `.projection`.
            pub fn projectionRead(comptime v: Variable) Projection {
                const r = variables[@backingInt(v)];
                if (r.of != .projection) @compileError("the variable " ++ @tagName(v) ++ " is not a projection");
                return projectionOf(r.name.?);
            }

            /// The argument of the projection `p` that `params`, the params of
            /// the top view, hold: the value of its param, null where the view
            /// holds no such param or holds it null.
            pub fn argumentOf(comptime p: Projection, params: ViewParams) ?ArgumentOf(p) {
                const param = comptime argumentName(p);
                switch (params) {
                    inline else => |held| {
                        const H = @TypeOf(held);
                        if (comptime H == void or !@hasField(H, param)) return null;
                        return @field(held, param);
                    },
                }
            }

            /// The params of the view `name`, which is on top.
            fn paramsOf(comptime name: []const u8, params: ViewParams) @FieldType(ViewParams, name) {
                return @field(params, name);
            }

            /// Where a condition stands: the `when` of a view's own action, of
            /// a global one or of an app action, a `requires`, a case of a
            /// route, the `when` of a task or of a source, and the condition a
            /// dialog the model opens on (`opens`).
            pub const Place = enum { own, global, app, requires, route, task, source, opens };

            fn placeOf(comptime owner: Owner) Place {
                return switch (owner) {
                    .view => .own,
                    .global => .global,
                    .app => .app,
                };
            }

            fn conditionOf(comptime name: def.Name) Condition {
                return @field(Condition, @tagName(name));
            }

            fn declOf(comptime name: def.Name) def.Condition {
                return d.conditions[@backingInt(conditionOf(name))];
            }

            fn function(comptime name: def.Name) @TypeOf(@field(condition_functions, @tagName(name))) {
                return @field(condition_functions, @tagName(name));
            }

            /// The type of the value of `r` at `place`, in `view` where it is known, for an
            /// action given `G` (`void` for nothing): a param of `G` from it, another from
            /// the view's params.
            fn Value(comptime r: def.Read, comptime place: Place, comptime view: ?View, comptime G: type) type {
                return switch (r.of) {
                    .live => *const State,
                    .state => check.fieldAt(State, @tagName(r.name.?)).?,
                    .view => if (place == .route) ?View else View,
                    .param => if (has(G, @tagName(r.name.?)))
                        @FieldType(G, @tagName(r.name.?))
                    else if (view) |v|
                        @FieldType(ViewParamsOf(v), @tagName(r.name.?))
                    else
                        @FieldType(Context, @tagName(r.name.?)),
                    .params => if (place == .global) ViewParams else ViewParamsOf(view.?),
                    .context => Context,
                    .payload => Payload,
                    .@"error" => ?ErrorInfo,
                    // The answer where the view holds the param as a `T`, or the action is
                    // given it as one; `?` of it where it may be null, as in a route.
                    .projection => blk: {
                        const p = projectionOf(r.name.?);
                        const A = AnswerOf(p);
                        const param = argumentName(p);
                        const held = if (has(G, param)) G else if (view) |v| ViewParamsOf(v) else void;
                        if (has(held, param) and @typeInfo(@FieldType(held, param)) != .optional) break :blk A;
                        break :blk ?A;
                    },
                    .window => WindowValue(@tagName(r.name.?)),
                };
            }

            /// Does `c` read a param of `G`, what its action is given, or a projection of one?
            fn readsGiven(comptime c: def.Condition, comptime G: type) bool {
                for (c.reads) |r| if (paramOfRead(r)) |param| if (has(G, param)) return true;
                return false;
            }

            /// The param whose value the variable `r` takes from the top
            /// view: a param's own, a projection's argument; null for the
            /// others.
            fn paramOfRead(comptime r: def.Read) ?[]const u8 {
                return switch (r.of) {
                    .param => @tagName(r.name.?),
                    .projection => argumentName(projectionOf(r.name.?)),
                    else => null,
                };
            }

            /// Does a function that takes `r` as `P`, null for `anytype`,
            /// take the null of a param that is null: a `?T` of a param, a
            /// `?A` of a projection whose answer is `A`?
            fn takesNull(comptime r: def.Read, comptime P: ?type) bool {
                const T = P orelse return true;
                return switch (r.of) {
                    .projection => T == ?AnswerOf(projectionOf(r.name.?)),
                    else => @typeInfo(T) == .optional,
                };
            }

            /// The arguments of the function of `name` at `place`: the type
            /// of each parameter, or that of the value of its variable for
            /// one of `anytype`.
            fn Args(comptime name: def.Name, comptime place: Place, comptime view: ?View, comptime G: type) type {
                const c = declOf(name);
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                var out: [c.reads.len]type = undefined;
                for (&out, c.reads, types) |*T, r, P| T.* = P orelse Value(r, place, view, G);
                return @Tuple(&out);
            }

            /// Does `c` read nothing but the top view?
            fn onlyView(comptime c: def.Condition) bool {
                for (c.reads) |r| if (r.of != .view) return false;
                return true;
            }

            /// Can the condition `name` hold at `place` in `view`, for an action given `G`, by
            /// what it reads? Not if it reads a param neither the view holds nor the action is
            /// given; nor if it holds for no values of what it reads beside the view, where
            /// each of them has few (`valueCount`) and they have at most `tried_values`
            /// combinations, each tried. One that reads nothing but the view holds or not for
            /// good.
            fn possible(comptime name: def.Name, comptime place: Place, comptime view: ?View, comptime G: type) bool {
                return trial(name, place, view, G).can_hold;
            }

            /// What trying the condition `name` at `place` in `view`, for an action given `G`,
            /// says: whether it can hold there (`possible`), and the reasons it can give there,
            /// a flag for each value of the enum of a condition that names its reasons, in its
            /// order. Where it can't hold it gives none, and where it is not tried, every one.
            /// A condition without reasons is tried until a value holds; one with reasons with
            /// every value, to gather its reasons. In a machine with relations, the `when` of an
            /// action in a view is tried with the values the facts of the view that bear on it
            /// leave (`related`), where they can be tried, up to `tried_values` combinations left.
            fn trial(comptime name: def.Name, comptime place: Place, comptime view: ?View, comptime G: type) Trial {
                const all: [d.relations.len]bool = @splat(true);
                return trialUnder(name, place, view, G, &all);
            }

            /// `trial` under the view's `requires` and the relations `allowed` flags, by their
            /// place among the relations; under no fact where it is null. `ruledOut` tries a
            /// reason under each in turn.
            fn trialUnder(
                comptime name: def.Name,
                comptime place: Place,
                comptime view: ?View,
                comptime G: type,
                comptime allowed: ?[]const bool,
            ) Trial {
                @setEvalBranchQuota(quota);
                const c = declOf(name);
                const count = if (c.why) |W| @typeInfo(W).@"enum".field_names.len else 0;
                const all: [count]bool = @splat(true);
                const none: [count]bool = @splat(false);
                const untried: Trial = .{ .can_hold = true, .given = &all };
                const top = view orelse return untried;
                for (c.reads) |r| if (paramOfRead(r)) |param| {
                    if (has(G, param) or has(ViewParamsOf(top), param)) continue;
                    return .{ .can_hold = false, .given = &none };
                };
                // A view no error route opens never holds an error.
                for (c.reads) |r| if (r.of == .@"error" and ErrorHeld(top) == void) {
                    return .{ .can_hold = false, .given = &none };
                };
                if (d.relations.len != 0 and (place == .own or place == .global)) if (allowed) |under| {
                    if (related(name, place, top, G, under)) |t| return t;
                };
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                // The type each variable is tried with, found once: each combination below
                // takes a value of it.
                var tried: [c.reads.len]type = undefined;
                var counts: [c.reads.len]usize = undefined;
                var total: usize = 1;
                for (c.reads, types, &tried, &counts) |r, P, *T, *n| {
                    T.* = if (r.of == .view) void else Tried(r, P, place, top, G);
                    n.* = if (r.of == .view) 1 else valueCount(T.*) orelse return untried;
                    total *= n.*;
                    if (total > tried_values) return untried;
                }
                var can_hold = false;
                var given = none;
                for (0..total) |combination| {
                    var args: Args(name, place, view, G) = undefined;
                    var rest = combination;
                    for (c.reads, tried, counts, 0..) |r, T, n, i| {
                        args[i] = if (r.of == .view) top else valueAt(T, rest % n);
                        rest /= n;
                    }
                    const said = @call(.auto, function(name), args);
                    if (c.why) |W| switch (said) {
                        .yes => can_hold = true,
                        .no => |why| given[valueIndex(W, why)] = true,
                    } else if (said) return .{ .can_hold = true, .given = &none };
                }
                const done = if (can_hold) given else none;
                return .{ .can_hold = can_hold, .given = &done };
            }

            // ---- the relations ----

            /// A variable of a trial under facts (`related`): what it reads, the type of the
            /// values it is tried with, and whether the action is given its param, so that no
            /// fact reads the same.
            const TrialVariable = struct { read: def.Read, T: type, given: bool };

            /// Does the relation at `i` among the relations stand in `view`: does the view hold
            /// each param it reads, by itself or by a projection (`check.standsIn`)?
            fn standsIn(comptime i: usize, comptime view: View) bool {
                return check.standsIn(d, declOf(d.relations[i].always), d.views[@backingInt(view)]);
            }

            /// The place among `vars` of the variable a fact reads as `r`, or null.
            fn varOf(comptime vars: []const TrialVariable, comptime r: def.Read) ?usize {
                for (vars, 0..) |v, i| if (!v.given and indexOfRead(&.{v.read}, r) != null) return i;
                return null;
            }

            /// What trying the condition `name` at `place` in `view`, for an action given `G`,
            /// says where only the values the facts of the view that bear on it leave are tried.
            /// The facts are the view's `requires` and each relation `allowed` flags that stands
            /// in the view, each read as the `requires` is (`factHolds`); one bears on it where it
            /// reads a variable the condition reads, or one another such fact reads. A variable
            /// of a param the action is given is the action's, which no fact reads.
            ///
            /// The facts that read a variable in common are a group (`factGroups`), tried apart
            /// from the condition: each combination of the group's variables in which its facts
            /// hold leaves the values it holds of the condition's variables (`leftBy`). The
            /// condition is then tried with each combination each group leaves, and each value of
            /// a variable no group reads: the combinations the facts rule out are never counted,
            /// so a condition of more than `tried_values` combinations is tried where the facts
            /// leave at most that many. A group with a variable of many values, or more than
            /// `tried_values` combinations, is left out. Null where no group is left, or a
            /// variable of the condition has many values, or the combinations left are more than
            /// `tried_values`: the trial is then the plain one.
            fn related(
                comptime name: def.Name,
                comptime place: Place,
                comptime view: View,
                comptime G: type,
                comptime allowed: []const bool,
            ) ?Trial {
                @setEvalBranchQuota(quota);
                const c = declOf(name);
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                var vars: []const TrialVariable = &.{};
                var slots: [c.reads.len]usize = undefined;
                for (c.reads, types, &slots) |r, P, *slot| {
                    if (r.of == .view) continue;
                    const given = if (paramOfRead(r)) |p| has(G, p) else false;
                    if (!given) if (varOf(vars, r)) |k| {
                        slot.* = k;
                        continue;
                    };
                    slot.* = vars.len;
                    vars = vars ++ .{TrialVariable{ .read = r, .T = Tried(r, P, place, view, G), .given = given }};
                }
                // The condition's own variables come first among `vars`, those only a fact reads
                // after them.
                const own_vars = vars.len;
                // A `requires` that reads a param the view doesn't hold never holds, and the
                // view is never open: it is no fact there.
                var candidates: []const def.Name = &.{};
                const dv = d.views[@backingInt(view)];
                if (dv.requires) |req| if (check.standsIn(d, declOf(req.holds), dv)) {
                    candidates = candidates ++ .{req.holds};
                };
                for (allowed, d.relations, 0..) |on, rel, i| if (on and standsIn(i, view)) {
                    candidates = candidates ++ .{rel.always};
                };
                var facts: []const def.Name = &.{};
                var taken: [candidates.len]bool = @splat(false);
                var grew = true;
                while (grew) {
                    grew = false;
                    for (candidates, &taken) |f, *t| {
                        if (t.*) continue;
                        const bears = for (declOf(f).reads) |r| {
                            if (r.of != .view and varOf(vars, r) != null) break true;
                        } else false;
                        if (!bears) continue;
                        t.* = true;
                        grew = true;
                        facts = facts ++ .{f};
                        for (declOf(f).reads) |r| if (r.of != .view and varOf(vars, r) == null) {
                            const T = Value(r, .requires, view, void);
                            vars = vars ++ .{TrialVariable{ .read = r, .T = T, .given = false }};
                        };
                    }
                }
                if (facts.len == 0) return null;
                const count = if (c.why) |W| @typeInfo(W).@"enum".field_names.len else 0;
                const none: [count]bool = @splat(false);
                var counts: [vars.len]?usize = undefined;
                for (vars, &counts) |v, *n| n.* = valueCount(v.T);
                for (counts[0..own_vars]) |n| if (n == null) return null;
                const groups = factGroups(vars, facts);
                // Each group leaves some combinations of the condition's variables it holds;
                // those are tried, and every value of each variable no group holds.
                var lefts: []const Left = &.{};
                var bound: [vars.len]bool = @splat(false);
                for (groups) |group| {
                    const left = leftBy(view, vars, &counts, own_vars, group) orelse continue;
                    if (left.keys.len == 0) return .{ .can_hold = false, .given = &none };
                    for (left.tied) |i| bound[i] = true;
                    lefts = lefts ++ .{left};
                }
                if (lefts.len == 0) return null;
                var total: usize = 1;
                for (counts[0..own_vars], bound[0..own_vars]) |n, b| if (!b) {
                    total *= n.?;
                    if (total > tried_values) return null;
                };
                for (lefts) |left| {
                    total *= left.keys.len;
                    if (total > tried_values) return null;
                }
                var can_hold = false;
                var given: [count]bool = @splat(false);
                for (0..total) |combination| {
                    var at: [vars.len]usize = @splat(0);
                    var rest = combination;
                    for (at[0..own_vars], counts[0..own_vars], bound[0..own_vars]) |*k, n, b| if (!b) {
                        k.* = rest % n.?;
                        rest /= n.?;
                    };
                    for (lefts) |left| {
                        var key = left.keys[rest % left.keys.len];
                        rest /= left.keys.len;
                        for (left.tied) |i| {
                            at[i] = key % counts[i].?;
                            key /= counts[i].?;
                        }
                    }
                    var args: Args(name, place, view, G) = undefined;
                    for (c.reads, slots, 0..) |r, k, i| {
                        args[i] = if (r.of == .view) view else valueAt(vars[k].T, at[k]);
                    }
                    const said = @call(.auto, function(name), args);
                    if (c.why) |W| switch (said) {
                        .yes => can_hold = true,
                        .no => |why| given[valueIndex(W, why)] = true,
                    } else if (said) can_hold = true;
                }
                const done = if (can_hold) given else none;
                return .{ .can_hold = can_hold, .given = &done };
            }

            /// Facts that read the same variables, by one or through others, and the variables
            /// they read, by their place among the variables of a trial.
            const FactGroup = struct { facts: []const def.Name, members: []const usize };

            /// The facts `facts` in groups: two facts that read a variable of `vars` in common
            /// are of one group, and so are two that each share one with a third.
            fn factGroups(comptime vars: []const TrialVariable, comptime facts: []const def.Name) []const FactGroup {
                var label: [vars.len]usize = undefined;
                for (&label, 0..) |*l, i| l.* = i;
                for (facts) |f| {
                    var first: ?usize = null;
                    for (declOf(f).reads) |r| if (r.of != .view) {
                        const l = label[varOf(vars, r).?];
                        const to = first orelse {
                            first = l;
                            continue;
                        };
                        if (l != to) for (&label) |*x| if (x.* == l) {
                            x.* = to;
                        };
                    };
                }
                var out: []const FactGroup = &.{};
                var done: [vars.len]bool = @splat(false);
                for (facts) |f| {
                    const l = for (declOf(f).reads) |r| {
                        if (r.of != .view) break label[varOf(vars, r).?];
                    } else unreachable;
                    if (done[l]) continue;
                    done[l] = true;
                    var group: FactGroup = .{ .facts = &.{}, .members = &.{} };
                    for (facts) |g| for (declOf(g).reads) |r| if (r.of != .view) {
                        if (label[varOf(vars, r).?] == l) group.facts = group.facts ++ .{g};
                        break;
                    };
                    for (label, 0..) |x, i| if (x == l) {
                        group.members = group.members ++ .{i};
                    };
                    out = out ++ .{group};
                }
                return out;
            }

            /// What the facts of a group leave of the condition's variables it reads, `tied`,
            /// by their place among the variables of a trial: each combination of their values,
            /// `keys`, that some values of the other variables of the group complete to one in
            /// which each fact of the group holds. A key holds the place of the value of each
            /// variable of `tied` in turn, the first the lowest.
            const Left = struct { tied: []const usize, keys: []const usize };

            /// What the facts of `group` leave of the condition's variables, the first `own` of
            /// `vars`, each of whose values `counts` counts, null for many; null where a
            /// variable of the group has many values, or the group's combinations are more
            /// than `tried_values`, as its facts are then not tried.
            fn leftBy(
                comptime view: View,
                comptime vars: []const TrialVariable,
                comptime counts: []const ?usize,
                comptime own: usize,
                comptime group: FactGroup,
            ) ?Left {
                var total: usize = 1;
                for (group.members) |i| {
                    total *= counts[i] orelse return null;
                    if (total > tried_values) return null;
                }
                var tied: []const usize = &.{};
                var key_count: usize = 1;
                for (group.members) |i| if (i < own) {
                    tied = tied ++ .{i};
                    key_count *= counts[i].?;
                };
                var seen: [key_count]bool = @splat(false);
                for (0..total) |combination| {
                    var at: [vars.len]usize = @splat(0);
                    var rest = combination;
                    for (group.members) |i| {
                        at[i] = rest % counts[i].?;
                        rest /= counts[i].?;
                    }
                    const holds_all = for (group.facts) |f| {
                        if (!factHolds(f, view, vars, &at)) break false;
                    } else true;
                    if (!holds_all) continue;
                    var key: usize = 0;
                    var radix: usize = 1;
                    for (tied) |i| {
                        key += at[i] * radix;
                        radix *= counts[i].?;
                    }
                    seen[key] = true;
                }
                var keys: []const usize = &.{};
                for (seen, 0..) |s, k| if (s) {
                    keys = keys ++ .{k};
                };
                return .{ .tied = tied, .keys = keys };
            }

            /// Does the fact `n`, a condition read as a `requires` is, hold in `view` where each
            /// variable of `vars` has the value at its place in `at`? One whose function takes
            /// a `T` where the value is null doesn't, as it is not called.
            fn factHolds(
                comptime n: def.Name,
                comptime view: View,
                comptime vars: []const TrialVariable,
                comptime at: []const usize,
            ) bool {
                const c = declOf(n);
                var args: Args(n, .requires, view, void) = undefined;
                for (c.reads, 0..) |r, i| {
                    if (r.of == .view) {
                        args[i] = view;
                        continue;
                    }
                    const k = varOf(vars, r).?;
                    const value = valueAt(vars[k].T, at[k]);
                    const Arg = @TypeOf(args[i]);
                    const unwrap = @typeInfo(@TypeOf(value)) == .optional and @typeInfo(Arg) != .optional;
                    if (@TypeOf(value) != Arg and unwrap) {
                        args[i] = value orelse return false;
                    } else args[i] = value;
                }
                const said = @call(.auto, function(n), args);
                return if (c.why == null) said else said == .yes;
            }

            /// The params the `when` of `a`, an action at `place` where `view` takes it, null
            /// for an app action, proves there: each param it reads, by itself or by a
            /// projection, that the action is given as a `?T`, or the view holds as one where
            /// the action is not given it, and that the condition holds for no value of what it
            /// reads with the param null (`proves`). On a way from the action, a required param
            /// of a view or an operation it proves is supplied. `place` is `.own`, `.global`
            /// or `.app`.
            pub fn proven(comptime view: ?View, comptime place: Place, comptime a: def.Action) []const []const u8 {
                comptime {
                    @setEvalBranchQuota(quota);
                    const name = a.when orelse return &.{};
                    const G = a.given orelse void;
                    const P = if (view) |v| ViewParamsOf(v) else void;
                    var tried: []const []const u8 = &.{};
                    var out: []const []const u8 = &.{};
                    for (declOf(name).reads) |r| {
                        const param = paramOfRead(r) orelse continue;
                        if (indexOf(tried, param) != null) continue;
                        tried = tried ++ .{param};
                        const Held = if (has(G, param)) G else if (has(P, param)) P else continue;
                        if (@typeInfo(@FieldType(Held, param)) != .optional) continue;
                        if (proves(name, place, view, G, param)) out = out ++ .{param};
                    }
                    return out;
                }
            }

            /// Does the condition `name` at `place` in `view`, for an action given `G`, hold
            /// for no value of what it reads with the param `param` null? Then the param is
            /// there wherever it holds. It is tried as `trial` tries a condition: the param and
            /// each projection of it null, the view at its value, and every other variable at
            /// each of its values, each of few (`valueCount`), in at most `tried_values`
            /// combinations; one with another variable, or more combinations, proves nothing.
            /// One whose function takes the param or a projection of it as a `T` or an `A`
            /// holds for none, as it is not called for a null one, and one that can't hold
            /// there proves it for good.
            fn proves(
                comptime name: def.Name,
                comptime place: Place,
                comptime view: ?View,
                comptime G: type,
                comptime param: []const u8,
            ) bool {
                @setEvalBranchQuota(quota);
                if (!possible(name, place, view, G)) return true;
                const c = declOf(name);
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                for (c.reads, types) |r, P| if (tiedTo(r, param) and !takesNull(r, P)) return true;
                var counts: [c.reads.len]usize = undefined;
                var total: usize = 1;
                for (c.reads, types, &counts) |r, P, *n| {
                    n.* = if (tiedTo(r, param))
                        1
                    else if (r.of == .view)
                        (if (view == null) return false else 1)
                    else
                        valueCount(Tried(r, P, place, view, G)) orelse return false;
                    total *= n.*;
                    if (total > tried_values) return false;
                }
                for (0..total) |combination| {
                    var args: Args(name, place, view, G) = undefined;
                    var rest = combination;
                    for (c.reads, types, counts, 0..) |r, P, n, i| {
                        if (tiedTo(r, param)) {
                            args[i] = null;
                        } else if (r.of == .view) {
                            args[i] = view.?;
                        } else args[i] = valueAt(Tried(r, P, place, view, G), rest % n);
                        rest /= n;
                    }
                    const said = @call(.auto, function(name), args);
                    if (if (c.why == null) said else said == .yes) return false;
                }
                return true;
            }

            /// Does `r` read the param `param`, by itself or by a projection of it?
            fn tiedTo(comptime r: def.Read, comptime param: []const u8) bool {
                const read = paramOfRead(r) orelse return false;
                return std.mem.eql(u8, read, param);
            }

            /// The value of the param `param` where a condition stands at `place`, for an
            /// action given `G`: the context's in a route, what the action is given, `given`,
            /// where `G` has it, and the top view's in `cx.params` otherwise.
            fn paramValue(
                comptime param: []const u8,
                comptime place: Place,
                comptime G: type,
                cx: anytype,
                given: G,
            ) ParamValue(param, place, G, @TypeOf(cx)) {
                if (comptime place == .route) {
                    return @field(cx.context, param);
                } else if (comptime has(G, param)) {
                    return @field(given, param);
                } else return @field(cx.params, param);
            }

            fn ParamValue(comptime param: []const u8, comptime place: Place, comptime G: type, comptime Cx: type) type {
                if (place == .route) return @FieldType(@FieldType(Cx, "context"), param);
                if (has(G, param)) return @FieldType(G, param);
                return @FieldType(@FieldType(Cx, "params"), param);
            }

            /// What trying a condition in a view says (`trial`).
            const Trial = struct { can_hold: bool, given: []const bool };

            /// The type whose values `possible` tries for `r` at `place` in
            /// `view`, where the function takes it as `P`: that of its
            /// value, or of the value it holds where the value is optional
            /// and the function takes a `T`, which doesn't hold for null: the
            /// answer `A` of a projection where it may be null and the
            /// function takes an `A`.
            fn Tried(
                comptime r: def.Read,
                comptime P: ?type,
                comptime place: Place,
                comptime view: ?View,
                comptime G: type,
            ) type {
                const V = Value(r, place, view, G);
                if (r.of == .projection) {
                    const A = AnswerOf(projectionOf(r.name.?));
                    return if (V == ?A and !takesNull(r, P)) A else V;
                }
                return switch (@typeInfo(V)) {
                    .optional => |o| if (takesNull(r, P)) V else o.child,
                    else => V,
                };
            }

            /// Calls the function of the condition `name` at `place` with the
            /// variables it reads, from `cx`, unless it can't hold there: what
            /// it says, with its reason if it names its reasons. Where it
            /// can't hold, or a param it takes as a `T` is null, or the param
            /// of a projection whose answer it takes as an `A`, it doesn't,
            /// for no reason, and the app core is asked for no answer. In the
            /// `when` of `action`, a param the action is given is read from what
            /// the app core gives it, `cx.given.of(view, action)`, asked only
            /// where the condition reads one.
            fn holds(
                comptime name: def.Name,
                comptime place: Place,
                comptime view: ?View,
                comptime action: ?Action,
                cx: anytype,
            ) Verdict {
                if (problem) |p| @compileError(p);
                const G = if (action) |act| GivenOf(view, act) else void;
                if (comptime !possible(name, place, view, G)) return .{ .no = null };
                const c = comptime declOf(name);
                if (comptime view != null and onlyView(c)) return .yes;
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                const given: G = if (comptime readsGiven(c, G)) cx.given.of(view, action.?) else undefined;
                // A param that is null where the function can't take its null: no
                // projection is asked for.
                inline for (c.reads, types) |r, P| if (comptime paramOfRead(r) != null and !takesNull(r, P)) {
                    const value = paramValue(comptime paramOfRead(r).?, place, G, cx, given);
                    if (comptime @typeInfo(@TypeOf(value)) == .optional) {
                        if (value == null) return .{ .no = null };
                    }
                };
                var args: Args(name, place, view, G) = undefined;
                inline for (c.reads, types, 0..) |r, P, i| switch (r.of) {
                    .live => args[i] = if ((P orelse void) == State) cx.state.* else cx.state,
                    .state => args[i] = stateValue(@tagName(r.name.?), cx.state),
                    .view => args[i] = if (view) |v| v else if (place == .task or place == .source or place == .opens)
                        cx.view.?
                    else
                        cx.view,
                    .param => {
                        const value = paramValue(@tagName(r.name.?), place, G, cx, given);
                        if (comptime @typeInfo(@TypeOf(value)) == .optional and !takesNull(r, P)) {
                            args[i] = value.?;
                        } else args[i] = value;
                    },
                    // The app core's answer for the argument; none asked for a null one.
                    .projection => {
                        const p = comptime projectionOf(r.name.?);
                        const value = paramValue(argumentName(p), place, G, cx, given);
                        if (comptime @typeInfo(@TypeOf(value)) != .optional) {
                            args[i] = cx.answers.answer(p, value);
                        } else if (value) |argument| {
                            args[i] = cx.answers.answer(p, argument);
                        } else if (comptime takesNull(r, P)) {
                            args[i] = null;
                        } else unreachable;
                    },
                    .params => args[i] = if (place == .global) cx.all else cx.params,
                    .context => args[i] = cx.context,
                    .payload => args[i] = cx.payload,
                    .@"error" => args[i] = cx.@"error",
                    // The checks refuse it where no window is.
                    .window => args[i] = windowValue(@tagName(r.name.?), cx.window.?.state()),
                };
                const said = @call(.auto, function(name), args);
                if (comptime c.why == null) return if (said) .yes else .{ .no = null };
                return switch (said) {
                    .yes => .yes,
                    .no => |why| .{ .no = @unionInit(Reason, @tagName(name), why) },
                };
            }

            // ---- the ways of the routes ----

            /// Where a route is reached from, as its ways are tried (`waysOf`): the top view
            /// where it is known, and the params the constants set on the way fix.
            pub const Arrival = struct {
                /// The top view: that of the action sent, where no `replace` on the way popped
                /// it; null where it is any, or none.
                view: ?View = null,
                /// The params the constants of the action and of the ways taken fix, by name.
                fixed: []const []const u8 = &.{},
                /// Their values.
                context: Context = .{},
            };

            /// A way of a route: a case, by its place among the route's cases, or its
            /// `otherwise`, null.
            pub const Way = struct { route: Route, case: ?usize };

            /// Which ways of `route` are taken where it is reached from `from`: a flag for each
            /// case, in their order, then one for the `otherwise`. The variables the conditions
            /// of the cases read are tried over every combination of their values, as `canHold`
            /// tries those of an action's condition, the view and the params `from` fixes at
            /// their values: a way is taken where a combination makes it the first that holds.
            /// Where the combinations are more than `tried_values`, or a variable has many
            /// values, each case is tried alone: one that holds for no values is not taken, nor
            /// is any way after one that holds for every value; every other way is.
            pub fn waysOf(comptime route: Route, comptime from: Arrival) []const bool {
                comptime {
                    @setEvalBranchQuota(quota);
                    const r = d.routes[@backingInt(route)];
                    var vars: []const def.Read = &.{};
                    for (r.cases) |c| for (declOf(c.when).reads) |read| {
                        if (indexOfRead(vars, read) == null) vars = vars ++ .{read};
                    };
                    var out: [r.cases.len + 1]bool = @splat(false);
                    if (combinations(vars, from)) |total| {
                        var left = out.len;
                        for (0..total) |combination| {
                            const digits = digitsOf(vars, from, combination);
                            const way = for (r.cases, 0..) |c, i| {
                                if (caseHolds(c.when, vars, from, &digits)) break i;
                            } else r.cases.len;
                            if (!out[way]) left -= 1;
                            out[way] = true;
                            if (left == 0) break;
                        }
                    } else {
                        var after_always = false;
                        for (r.cases, 0..) |c, i| {
                            const alone = caseAlone(c.when, from);
                            out[i] = alone.can_hold and !after_always;
                            after_always = after_always or alone.always;
                        }
                        out[r.cases.len] = !after_always;
                    }
                    const done = out;
                    return &done;
                }
            }

            /// The ways the routes `to` goes through take, before a view is shown or an
            /// operation runs, where it is reached from `from`: each way `waysOf` takes, and on
            /// through the target of each, with the constants it sets fixed; a `replace` pops a
            /// top view that is no main view, which leaves the view any. Each way once. A route
            /// reached again on its own way takes every way of the routes it leads to.
            pub fn waysFrom(comptime to: m.Target, comptime from: Arrival) []const Way {
                comptime {
                    @setEvalBranchQuota(quota);
                    return walk(to, from, &.{});
                }
            }

            /// Where the action at `k` among those `view` accepts reaches its `do` from: `view` on
            /// top, and the constants of the action fixed, but those its payload may set.
            pub fn actionArrival(comptime view: View, comptime k: usize) Arrival {
                comptime {
                    const info = &tables.views[@backingInt(view)].accepts[k];
                    const a = actionDef(Owner.of(info), info.place);
                    // An app action acts in no window: no view is on top where it goes.
                    return fix(if (info.app) .{} else .{ .view = view }, a.params, a.payload);
                }
            }

            /// For each route, the ways some place takes (`waysOf`), as `waysOf` gives them: from
            /// an action of a view whose condition can hold there, through its `do`
            /// (`actionArrival`); and with the view any or none and no param fixed, from the
            /// `then` of an action and of an operation, the error routes of an operation, of a
            /// kind of window and of the machine, and the start.
            pub const ways_taken: [d.routes.len][]const bool = blk: {
                @setEvalBranchQuota(quota);
                var flags: [way_count]bool = @splat(false);
                var general: []const m.Target = &.{tables.start};
                for (tables.windows) |kind| {
                    general = general ++ .{kind.start};
                    for (kind.errors) |e| general = general ++ .{e.target};
                }
                for (tables.operations) |o| {
                    general = general ++ .{o.then};
                    for (o.errors) |e| general = general ++ .{e.target};
                }
                for (tables.errors) |e| general = general ++ .{e.target};
                for (tables.app) |*info| {
                    if (info.def.then) |then| general = general ++ .{then};
                    if (!canHoldApp(info.place)) continue;
                    const a = d.app[info.place];
                    for (waysFrom(info.def.do, fix(.{}, a.params, a.payload))) |w| flags[wayIndex(w)] = true;
                }
                for (tables.views, 0..) |v, vi| for (v.accepts, 0..) |*info, k| {
                    if (info.def.then) |then| general = general ++ .{then};
                    if (!canHold(@fromBackingInt(vi), Owner.of(info), info.place)) continue;
                    for (waysFrom(info.def.do, actionArrival(@fromBackingInt(vi), k))) |w| flags[wayIndex(w)] = true;
                };
                for (general) |to| for (waysFrom(to, .{})) |w| {
                    flags[wayIndex(w)] = true;
                };
                var out: [d.routes.len][]const bool = undefined;
                for (&out, d.routes, 0..) |*o, r, ri| {
                    const done = flags[way_starts[ri]..][0 .. r.cases.len + 1].*;
                    o.* = &done;
                }
                break :blk out;
            };

            /// How many ways the routes have, a case or an `otherwise` each.
            const way_count = blk: {
                var n: usize = 0;
                for (d.routes) |r| n += r.cases.len + 1;
                break :blk n;
            };

            /// Where the ways of each route begin among all of them.
            const way_starts: [d.routes.len]usize = blk: {
                var out: [d.routes.len]usize = undefined;
                var at: usize = 0;
                for (&out, d.routes) |*o, r| {
                    o.* = at;
                    at += r.cases.len + 1;
                }
                break :blk out;
            };

            fn wayIndex(comptime w: Way) usize {
                const ri = @backingInt(w.route);
                return way_starts[ri] + (w.case orelse d.routes[ri].cases.len);
            }

            /// The ways `waysFrom` gives, where `path` holds the routes on the way to `to`.
            fn walk(comptime to: m.Target, comptime from: Arrival, comptime path: []const usize) []const Way {
                switch (to) {
                    .replace => |inner| return walk(inner.*, popped(from), path),
                    // In the window it opens, whose top view is any.
                    .open_at, .open_with => |o| {
                        var in_window = from;
                        in_window.view = null;
                        return walk(o.target.*, in_window, path);
                    },
                    .cancel_of => |c| return walk(c.target.*, from, path),
                    // Over the view it shows, which is then on top.
                    .over => |o| {
                        var on = from;
                        on.view = @fromBackingInt(o.view);
                        return walk(o.target.*, on, path);
                    },
                    .route => |ri| {
                        if (std.mem.indexOfScalar(usize, path, ri) != null) return everyWay(to, &.{});
                        const route: Route = @fromBackingInt(ri);
                        const r = d.routes[ri];
                        var out: []const Way = &.{};
                        for (waysOf(route, from), 0..) |taken, k| if (taken) {
                            const case: ?usize = if (k < r.cases.len) k else null;
                            out = withWay(out, .{ .route = route, .case = case });
                            const next = if (case) |c| tables.routes[ri].cases[c] else tables.routes[ri].otherwise;
                            const constants = if (case) |c| r.cases[c].params else r.otherwise_params;
                            for (walk(next, fix(from, constants, null), path ++ .{ri})) |w| out = withWay(out, w);
                        };
                        return out;
                    },
                    else => return &.{},
                }
            }

            /// Every way of the routes `to` goes through, each route once.
            fn everyWay(comptime to: m.Target, comptime seen: []const usize) []const Way {
                switch (to) {
                    .replace => |inner| return everyWay(inner.*, seen),
                    .open_at, .open_with => |o| return everyWay(o.target.*, seen),
                    .over => |o| return everyWay(o.target.*, seen),
                    .cancel_of => |c| return everyWay(c.target.*, seen),
                    .route => |ri| {
                        if (std.mem.indexOfScalar(usize, seen, ri) != null) return &.{};
                        const route: Route = @fromBackingInt(ri);
                        const r = tables.routes[ri];
                        var out: []const Way = &.{};
                        for (0..r.cases.len + 1) |k| {
                            const case: ?usize = if (k < r.cases.len) k else null;
                            out = withWay(out, .{ .route = route, .case = case });
                            const next = if (case) |c| r.cases[c] else r.otherwise;
                            for (everyWay(next, seen ++ .{ri})) |w| out = withWay(out, w);
                        }
                        return out;
                    },
                    else => return &.{},
                }
            }

            fn withWay(comptime ways: []const Way, comptime way: Way) []const Way {
                for (ways) |w| if (w.route == way.route and w.case == way.case) return ways;
                return ways ++ .{way};
            }

            /// `from` after a `replace`: a known top view stays where it is a main view.
            fn popped(comptime from: Arrival) Arrival {
                var out = from;
                if (from.view) |v| if (d.views[@backingInt(v)].kind != .main) {
                    out.view = null;
                };
                return out;
            }

            /// `from` with the params `constants` sets fixed at their values, but those
            /// `Carried`, the struct of the payload merged after them, holds.
            fn fix(comptime from: Arrival, comptime constants: ?def.Constants, comptime Carried: ?type) Arrival {
                const c = constants orelse return from;
                var out = from;
                const values = constantsOf(c);
                for (c.names()) |name| {
                    if (Carried) |P| if (@hasField(P, name)) continue;
                    @field(out.context, name) = @field(values, name);
                    if (indexOf(out.fixed, name) == null) out.fixed = out.fixed ++ .{name};
                }
                return out;
            }

            /// The type of the values a route's condition is handed for `r`.
            fn RouteValue(comptime r: def.Read) type {
                return switch (r.of) {
                    .live => State,
                    .params => ViewParams,
                    else => Value(r, .route, null, void),
                };
            }

            /// How many values of `r` are tried where a route is reached from `from`: one where
            /// `from` fixes it, null where it has many.
            fn routeCount(comptime r: def.Read, comptime from: Arrival) ?usize {
                if (r.of == .view and from.view != null) return 1;
                if (r.of == .param and indexOf(from.fixed, @tagName(r.name.?)) != null) return 1;
                return valueCount(RouteValue(r));
            }

            /// The value at `k` of `r` where a route is reached from `from`.
            fn routeValue(comptime r: def.Read, comptime from: Arrival, comptime k: usize) RouteValue(r) {
                if (r.of == .view) if (from.view) |v| return v;
                if (r.of == .param and indexOf(from.fixed, @tagName(r.name.?)) != null)
                    return @field(from.context, @tagName(r.name.?));
                return valueAt(RouteValue(r), k);
            }

            /// How many combinations of values of `vars` are tried, null where they are more
            /// than `tried_values` or one has many values.
            fn combinations(comptime vars: []const def.Read, comptime from: Arrival) ?usize {
                var total: usize = 1;
                for (vars) |r| {
                    total *= routeCount(r, from) orelse return null;
                    if (total > tried_values) return null;
                }
                return total;
            }

            /// The place of the value of each of `vars` in the combination at `combination`.
            fn digitsOf(
                comptime vars: []const def.Read,
                comptime from: Arrival,
                comptime combination: usize,
            ) [vars.len]usize {
                var out: [vars.len]usize = undefined;
                var rest = combination;
                for (vars, &out) |r, *digit| {
                    const n = routeCount(r, from).?;
                    digit.* = rest % n;
                    rest /= n;
                }
                return out;
            }

            /// Does the condition `name` of a case hold for the values at `digits` of `vars`?
            /// Not where a param or the argument of a projection is null and its function takes
            /// a `T`, which `routeCase` doesn't call it for.
            fn caseHolds(
                comptime name: def.Name,
                comptime vars: []const def.Read,
                comptime from: Arrival,
                comptime digits: []const usize,
            ) bool {
                const c = declOf(name);
                const types = @typeInfo(@TypeOf(function(name))).@"fn".param_types;
                var args: Args(name, .route, null, void) = undefined;
                for (c.reads, types, 0..) |r, P, i| {
                    const value = routeValue(r, from, digits[indexOfRead(vars, r).?]);
                    if (paramOfRead(r) != null and !takesNull(r, P)) {
                        args[i] = value orelse return false;
                    } else args[i] = value;
                }
                const said = @call(.auto, function(name), args);
                return if (c.why == null) said else said == .yes;
            }

            /// What trying the condition `name` of a case alone says: whether it holds for some
            /// values and for every value of what it reads. One not tried can hold, and doesn't
            /// always.
            fn caseAlone(comptime name: def.Name, comptime from: Arrival) struct { can_hold: bool, always: bool } {
                const vars = declOf(name).reads;
                const total = combinations(vars, from) orelse return .{ .can_hold = true, .always = false };
                var can_hold = false;
                var always = true;
                for (0..total) |combination| {
                    const holds_here = caseHolds(name, vars, from, &digitsOf(vars, from, combination));
                    can_hold = can_hold or holds_here;
                    always = always and holds_here;
                }
                return .{ .can_hold = can_hold, .always = always };
            }
        };

        // ---- what the declarations above are built from ----

        /// The backwards branches each declaration above may take at compile time. Its
        /// checks grow with the machine, and so does the quota: a floor for a small
        /// machine, and a share for each view, action, condition and operation, generous
        /// enough that a machine that grows by a view keeps compiling.
        const quota: u32 = blk: {
            @setEvalBranchQuota(10_000_000);
            var size: u64 = d.views.len + d.global.len + d.app.len + d.conditions.len + d.operations.len;
            for (d.views) |v| size += v.actions.len;
            break :blk @intCast(@min(std.math.maxInt(u32), 100_000_000 + size * 250_000));
        };

        const error_names: []const []const u8 = blk: {
            @setEvalBranchQuota(quota);
            var out: []const []const u8 = &check.own_errors;
            for (d.error_data) |e| {
                if (indexOf(out, @tagName(e.name)) == null) out = out ++ .{@tagName(e.name)};
            }
            var lists: []const []const def.ErrorRoute = &.{d.errors};
            for (d.windows) |k| lists = lists ++ .{k.errors};
            for (d.operations) |o| lists = lists ++ .{o.errors};
            for (lists) |list| for (list) |e| {
                if (e.name != .any and indexOf(out, @tagName(e.name)) == null) out = out ++ .{@tagName(e.name)};
            };
            for (d.other_errors ++ d.core_errors) |name| {
                if (indexOf(out, @tagName(name)) == null) out = out ++ .{@tagName(name)};
            }
            break :blk out;
        };

        const action_names: []const []const u8 = blk: {
            @setEvalBranchQuota(quota);
            var lists: []const []const def.Action = &.{ d.global, d.app };
            for (d.views) |v| lists = lists ++ .{v.actions};
            var total = 0;
            for (lists) |list| total += list.len;
            var out: [total][]const u8 = undefined;
            var len = 0;
            var seen: check.NameTable(void) = .{};
            for (lists) |list| for (list) |a| {
                if (seen.get(@tagName(a.name)) != null) continue;
                seen.put(@tagName(a.name), {});
                out[len] = @tagName(a.name);
                len += 1;
            };
            const done = out[0..len].*;
            break :blk &done;
        };

        /// The place of each action name in `action_names`.
        const action_index: check.NameTable(usize) = blk: {
            @setEvalBranchQuota(quota);
            break :blk .of(action_names);
        };

        const form_names = namesOf(d.forms);

        /// What the conditions read, each once, in their order.
        const variables: []const def.Read = blk: {
            @setEvalBranchQuota(quota);
            var out: []const def.Read = &.{};
            for (d.conditions) |c| for (c.reads) |r| {
                if (indexOfRead(out, r) == null) out = out ++ .{r};
            };
            break :blk out;
        };

        const variable_names: []const []const u8 = blk: {
            var out: [variables.len][]const u8 = undefined;
            for (&out, variables) |*name, r| name.* = switch (r.of) {
                .state, .param, .projection, .window => @tagName(r.of) ++ "." ++ @tagName(r.name.?),
                else => @tagName(r.of),
            };
            const done = out;
            break :blk &done;
        };

        const effect_names = namesOf(d.effects);

        const kind_names: []const []const u8 = if (d.windows.len == 0) &.{"main"} else namesOf(d.windows);
        const kind_params: []const type = if (d.windows.len == 0) &.{void} else fieldTypes("params", d.windows);
        const kind_states: []const type = if (d.windows.len == 0) &.{void} else fieldTypes("state", d.windows);

        const turn_names: []const []const u8 = blk: {
            var out: [d.turns.len][]const u8 = undefined;
            for (&out, d.turns) |*name, t| name.* = @tagName(t);
            const done = out;
            break :blk &done;
        };

        const sometimes_names: []const []const u8 = blk: {
            var out: [d.sometimes.len][]const u8 = undefined;
            for (&out, d.sometimes) |*name, s| name.* = @tagName(s);
            const done = out;
            break :blk &done;
        };

        /// The payload types, each once, in the order the actions name them.
        const payload_types: []const type = blk: {
            @setEvalBranchQuota(quota);
            var out: []const type = &.{};
            for (d.views) |v| for (v.actions) |a| {
                out = with(out, a.payload);
            };
            for (d.global) |a| out = with(out, a.payload);
            for (d.app) |a| out = with(out, a.payload);
            break :blk out;
        };

        const payload_cases: []const type = &[_]type{void} ++ payload_types;

        /// The place of the first action that names each payload type, in the order of `payload_types`.
        const payload_places: []const []const u8 = blk: {
            @setEvalBranchQuota(quota);
            var out: [payload_types.len][]const u8 = undefined;
            var found: [payload_types.len]bool = @splat(false);
            const lists = [_][]const def.Action{ d.global, d.app };
            const ats = [_][]const u8{ "global", "app" };
            for (d.views) |v| for (v.actions) |a| if (a.payload) |P| {
                const i = std.mem.indexOfScalar(type, payload_types, P).?;
                if (!found[i]) out[i] = "views." ++ @tagName(v.name) ++ ".actions." ++ @tagName(a.name) ++ ".payload";
                found[i] = true;
            };
            for (lists, ats) |list, at| for (list) |a| if (a.payload) |P| {
                const i = std.mem.indexOfScalar(type, payload_types, P).?;
                if (!found[i]) out[i] = at ++ ".actions." ++ @tagName(a.name) ++ ".payload";
                found[i] = true;
            };
            const done = out;
            break :blk &done;
        };

        /// The name of the case of each payload type, after `none`: its name without its namespace,
        /// or the whole name where another payload type has that name, or it is `none`.
        const payload_names: []const []const u8 = blk: {
            @setEvalBranchQuota(quota);
            var out: []const []const u8 = &.{"none"};
            for (payload_types) |P| {
                const short = shortName(P);
                var shared = std.mem.eql(u8, short, "none");
                for (payload_types) |Q| shared = shared or (Q != P and std.mem.eql(u8, shortName(Q), short));
                const name = if (shared) @typeName(P) else short;
                // Two types of one whole name, which Zig may give, are told apart by their case's index.
                const unique = indexOf(out, name) == null;
                out = out ++ .{if (unique) name else name ++ std.fmt.comptimePrint("#{d}", .{out.len})};
            }
            break :blk out;
        };

        /// The structs whose fields a `Context` holds: the params of the
        /// kinds of windows, the views and the operations, then the payload
        /// types; and where each is declared.
        const context_sources: struct { types: []const type, ats: []const []const u8 } = blk: {
            var out: []const type = &.{};
            var ats: []const []const u8 = &.{};
            for (d.windows) |k| if (k.params) |P| {
                out = out ++ .{P};
                ats = ats ++ .{"windows." ++ @tagName(k.name) ++ ".params"};
            };
            for (d.views) |v| if (v.params) |P| {
                out = out ++ .{P};
                ats = ats ++ .{"views." ++ @tagName(v.name) ++ ".params"};
            };
            for (d.operations) |o| if (o.params) |P| {
                out = out ++ .{P};
                ats = ats ++ .{"operations." ++ @tagName(o.name) ++ ".params"};
            };
            break :blk .{ .types = out ++ payload_types, .ats = ats ++ payload_places };
        };

        const list_names: []const []const u8 = blk: {
            var out: []const []const u8 = &.{};
            for (d.views) |v| for (v.lists) |l| {
                if (indexOf(out, @tagName(l.name)) == null) out = out ++ .{@tagName(l.name)};
            };
            break :blk out;
        };

        /// The item type of each list. A list has one in the whole machine.
        const list_items: []const type = blk: {
            var out: [list_names.len]type = @splat(void);
            for (d.views) |v| for (v.lists) |l| {
                const i = indexOf(list_names, @tagName(l.name)).?;
                if (out[i] != void and out[i] != l.type) @compileError(std.fmt.comptimePrint(
                    "views.{s}.lists.{s}: the list holds {s}, but {s} in another view; " ++
                        "a list has one item type in the whole machine",
                    .{ @tagName(v.name), @tagName(l.name), @typeName(l.type), @typeName(out[i]) },
                ));
                out[i] = l.type;
            };
            const done = out;
            break :blk &done;
        };

        fn constantsOf(comptime c: def.Constants) Context {
            var out: Context = .{};
            const literal = c.value();
            for (c.names()) |name| {
                @field(out, name) = convert(@FieldType(Context, name), @field(literal, name));
            }
            return out;
        }

        fn tablesOf() m.Tables {
            var views: [d.views.len]m.View = undefined;
            for (&views, d.views) |*out, v| {
                var lists: [v.lists.len]m.Index = undefined;
                for (&lists, v.lists) |*index, l| index.* = indexOf(list_names, @tagName(l.name)).?;
                const view_lists = lists;
                out.* = .{
                    .name = @tagName(v.name),
                    .kind = v.kind,
                    .global = v.global,
                    .form = if (v.form) |form| indexOf(form_names, @tagName(form)) orelse @compileError(
                        "views." ++ @tagName(v.name) ++ ": the form \"" ++ @tagName(form) ++
                            "\" is not one of the machine's forms",
                    ) else null,
                    .lists = &view_lists,
                    // A dialog the model opens closes when its condition stops holding.
                    .requires = if (v.requires) |r|
                        target(r.otherwise, "views." ++ @tagName(v.name) ++ ".requires")
                    else if (v.opens != null)
                        .back
                    else
                        null,
                    .actions = actionsOf(v.actions, "views." ++ @tagName(v.name), formFieldsOf(v.form)),
                };
            }
            var routes: [d.routes.len]m.Route = undefined;
            for (&routes, d.routes) |*out, r| {
                for (r.cases, 0..) |c, ci| if (c.params) |constants| {
                    knownParams(constants, std.fmt.comptimePrint("routes.{s}.cases[{d}]", .{ @tagName(r.name), ci }));
                };
                if (r.otherwise_params) |constants|
                    knownParams(constants, "routes." ++ @tagName(r.name) ++ ".otherwise");
                var cases: [r.cases.len]m.Target = undefined;
                for (&cases, r.cases) |*case, c| case.* = target(c.do, "routes." ++ @tagName(r.name));
                const route_cases = cases;
                out.* = .{
                    .name = @tagName(r.name),
                    .cases = &route_cases,
                    .otherwise = target(r.otherwise, "routes." ++ @tagName(r.name)),
                };
            }
            var operations: [d.operations.len]m.Operation = undefined;
            for (&operations, d.operations) |*out, o| out.* = .{
                .name = @tagName(o.name),
                .then = target(o.then, "operations." ++ @tagName(o.name)),
                .errors = errorRoutes(o.errors, "operations." ++ @tagName(o.name)),
                .mode = o.mode,
                .cancellable = o.cancellable,
                .subject = o.subject,
                .reads = o.reads,
                .asks = indicesOf(namesOf(d.views), o.asks),
                .starts = indicesOf(namesOf(d.tasks), o.starts),
                .stops = indicesOf(namesOf(d.tasks), o.stops),
            };
            var tasks: [d.tasks.len]m.Task = undefined;
            for (&tasks, d.tasks) |*out, t| out.* = .{
                .name = @tagName(t.name),
                .operation = indexOf(namesOf(d.operations), @tagName(t.op)) orelse
                    @compileError("tasks." ++ @tagName(t.name) ++ ": \"" ++ @tagName(t.op) ++ "\" is not an operation"),
                .while_running = t.while_running,
                .window = kindOfPart(t.window),
            };
            var effects: [d.effects.len]m.Effect = undefined;
            for (&effects, d.effects) |*out, e| out.* = .{
                .name = @tagName(e.name),
                .ends_call = e.ends_call,
                // check.zig refuses a turn the machine doesn't name.
                .turn = if (e.turn) |t| indexOf(turn_names, @tagName(t)) else null,
            };
            var sources: [d.sources.len]m.Source = undefined;
            for (&sources, d.sources) |*out, s| out.* = .{
                .name = @tagName(s.name),
                .posts = indicesOf(namesOf(d.notifications), s.posts),
                .starts = indicesOf(namesOf(d.tasks), s.starts),
                .requested = s.request != null,
                .runs = s.runs,
                .window = kindOfPart(s.window),
            };
            // A machine that names no windows starts its one window at its `start`.
            var kinds: [kind_names.len]m.WindowKind = undefined;
            if (d.windows.len == 0) {
                kinds[0] = .{ .name = "main", .start = target(d.start, "start") };
            } else for (&kinds, d.windows) |*out, k| {
                const at = "windows." ++ @tagName(k.name);
                out.* = .{
                    .name = @tagName(k.name),
                    .start = target(k.start, at ++ ".start"),
                    .errors = errorRoutes(k.errors, at),
                };
            }
            const done_routes = routes;
            const done_operations = operations;
            const done_effects = effects;
            const done_tasks = tasks;
            const done_sources = sources;
            const done_kinds = kinds;
            var opened: []const m.Opened = &.{};
            for (d.views, 0..) |v, vi| if (v.opens) |o| {
                opened = opened ++ .{m.Opened{ .view = vi, .kinds = opensIn(o, "views." ++ @tagName(v.name)) }};
            };
            // What a view accepts is found on the tables without it.
            const base_views = views;
            const base: m.Tables = .{
                .start = if (d.windows.len == 0) .{ .open = 0 } else target(d.start, "start"),
                .windows = &done_kinds,
                .errors = errorRoutes(d.errors, "errors"),
                .error_count = error_names.len,
                .views = &base_views,
                .routes = &done_routes,
                .operations = &done_operations,
                .effects = &done_effects,
                .tasks = &done_tasks,
                .sources = &done_sources,
                .global = actionsOf(d.global, "global", null),
                .app = &.{},
                .at_quit = if (d.at_quit) |name| indexOf(namesOf(d.operations), @tagName(name)) orelse
                    @compileError("at_quit: \"" ++ @tagName(name) ++ "\" is not an operation") else null,
                .opened = opened,
            };
            const app_actions = actionsOf(d.app, "app", null);
            var app: [app_actions.len]m.Accepted = undefined;
            for (&app, app_actions, 0..) |*out, *a, i| {
                out.* = accepted(&base, a, null, i);
                out.app = true;
            }
            var global: [base.global.len]m.Accepted = undefined;
            for (&global, base.global, 0..) |*out, *g, i| out.* = accepted(&base, g, null, i);
            // The global actions that quit and close are taken on every view, one that takes no
            // other global action too; the app's on every view, where no action of its own or
            // global one it takes has the name.
            for (&views, 0..) |*v, vi| {
                var accepts: []const m.Accepted = &.{};
                for (global) |g| {
                    if (!takesGlobal(v.*, g.def.*)) continue;
                    const own = for (v.actions, 0..) |*a, ai| {
                        if (a.action == g.def.action) break accepted(&base, a, vi, ai);
                    } else g;
                    accepts = accepts ++ .{own};
                }
                for (app) |a| {
                    const named = for (accepts) |taken| {
                        if (taken.def.action == a.def.action) break true;
                    } else for (v.actions) |own| {
                        if (own.action == a.def.action) break true;
                    } else false;
                    if (!named) accepts = accepts ++ .{a};
                }
                for (v.actions, 0..) |*a, ai| {
                    const replaced = for (global) |g| {
                        if (g.def.action == a.action and takesGlobal(v.*, g.def.*)) break true;
                    } else false;
                    if (!replaced) accepts = accepts ++ .{accepted(&base, a, vi, ai)};
                }
                v.accepts = accepts;
            }
            const done_app = app;
            var with_accepts = base;
            with_accepts.app = &done_app;
            // The action that quits is the app's, else a global one, as a shell sends it.
            with_accepts.quit_action = for (done_app) |a| {
                if (a.def.do == .quit) break a.def.action;
            } else for (base.global) |g| {
                if (g.do == .quit) break g.action;
            } else null;
            const accepting = views;
            with_accepts.views = &accepting;
            // The kinds each view is shown in, found on the tables with what each view accepts.
            const reached = check.places(&with_accepts);
            for (&views, 0..) |*v, vi| {
                var shown_in: []const m.Index = &.{};
                for (0..kinds.len) |k| if (reached[vi].has(k)) {
                    shown_in = shown_in ++ .{k};
                };
                v.kinds = shown_in;
            }
            const done_views = views;
            var done = with_accepts;
            done.views = &done_views;
            return done;
        }

        /// Does `view` take the global action `g`? Every view takes the one that quits and the
        /// one that closes; a view with `global` takes every one.
        fn takesGlobal(comptime view: m.View, comptime g: m.Action) bool {
            return view.global or g.do == .quit or g.do == .close;
        }

        /// The kinds of windows the dialog of `at` the model opens in (`o.in`): `main` in a
        /// machine that names no windows, where check.zig refuses an `in`.
        fn opensIn(comptime o: def.Opens, comptime at: []const u8) []const m.Index {
            if (d.windows.len == 0) return &.{0};
            var out: [o.in.len]m.Index = undefined;
            for (&out, o.in) |*k, name| k.* = indexOf(kind_names, @tagName(name)) orelse
                @compileError(at ++ ".opens.in: \"" ++ @tagName(name) ++ "\" is not a kind of window of the machine");
            const done = out;
            return &done;
        }

        /// The kind of window a task or a source names, `main` for every one of a machine that
        /// names no windows, null for one of the app.
        fn kindOfPart(comptime name: ?def.Name) ?m.Index {
            if (d.windows.len == 0) return 0;
            const n = name orelse return null;
            // check.zig refuses a kind the machine doesn't name.
            return indexOf(kind_names, @tagName(n)) orelse 0;
        }

        fn accepted(
            comptime base: *const m.Tables,
            comptime action: *const m.Action,
            comptime source: ?m.Index,
            comptime place: m.Index,
        ) m.Accepted {
            return .{
                .def = action,
                .source = source,
                .place = place,
                .exclusive = check.startsExclusive(base, action.do, action.then),
            };
        }

        /// The fields type of the form `name` names, null for none or for one the machine
        /// doesn't have, which check.zig refuses.
        fn formFieldsOf(comptime name: ?def.Name) ?type {
            const n = name orelse return null;
            for (d.forms) |f| if (std.mem.eql(u8, @tagName(f.name), @tagName(n))) return f.type;
            return null;
        }

        /// The actions of `list`, at `at`, of a view whose form's fields are `FormFields`, null for
        /// a view without a form and for the global and the app's actions.
        fn actionsOf(
            comptime list: []const def.Action,
            comptime at: []const u8,
            comptime FormFields: ?type,
        ) []const m.Action {
            var out: [list.len]m.Action = undefined;
            for (&out, list) |*action, a| {
                const here = at ++ ".actions." ++ @tagName(a.name);
                if (a.params) |c| knownParams(c, here);
                // A field the form doesn't have, or a view without a form, check.zig refuses.
                const on_edit: ?m.Index = edited: {
                    const field = a.on_edit orelse break :edited null;
                    const F = FormFields orelse break :edited null;
                    for (@typeInfo(F).@"struct".field_names, 0..) |name, i| {
                        if (std.mem.eql(u8, name, @tagName(field))) break :edited i;
                    }
                    break :edited null;
                };
                action.* = .{
                    .on_edit = on_edit,
                    .starts = indicesOf(namesOf(d.tasks), a.starts),
                    .stops = indicesOf(namesOf(d.tasks), a.stops),
                    .action = action_index.get(@tagName(a.name)).?,
                    .do = target(a.do, here),
                    .then = if (a.then) |t| target(t, here) else null,
                    .valid_form = a.valid_form,
                    .payload = if (a.payload) |P| std.mem.indexOfScalar(type, payload_cases, P).? else 0,
                    .question = switch (a.do.where) {
                        .answer => .answer,
                        .cancel => .cancel,
                        else => null,
                    },
                };
            }
            const done = out;
            return &done;
        }

        /// The place of each of `named` among `names`. One that is not among them is left
        /// out, which check.zig refuses.
        fn indicesOf(comptime names: []const []const u8, comptime named: []const def.Name) []const m.Index {
            var out: []const m.Index = &.{};
            for (named) |name| if (indexOf(names, @tagName(name))) |index| {
                out = out ++ .{index};
            };
            return out;
        }

        /// Fails the compilation where a constant of `c`, at `at`, names a param that no view and
        /// no operation declares.
        fn knownParams(comptime c: def.Constants, comptime at: []const u8) void {
            for (c.names()) |name| if (!@hasField(Context, name))
                @compileError(at ++ ": no view and no operation declares the param \"" ++ name ++ "\"");
        }

        fn errorRoutes(comptime list: []const def.ErrorRoute, comptime at: []const u8) []const m.ErrorRoute {
            var out: [list.len]m.ErrorRoute = undefined;
            for (&out, list) |*route, e| route.* = .{
                .@"error" = if (e.name == .any) null else indexOf(error_names, @tagName(e.name)).?,
                .target = target(e.do, at ++ ".errors." ++ @tagName(e.name)),
                .quiet = e.quiet,
            };
            const done = out;
            return &done;
        }

        fn target(comptime t: def.Target, comptime at: []const u8) m.Target {
            const named: m.Target = switch (t.where) {
                .back => return .back,
                .home => return .home,
                .stay => return .stay,
                .quit => return .quit,
                .close => return .close,
                // The action holds it (`m.Action.question`); check.zig refuses it anywhere else.
                .answer, .cancel => return .stay,
                .open => return .{ .open = kindIndex(t.name.?, at) },
                .open_each => return .{ .open_each = kindIndex(t.name.?, at) },
                .reopen => return .{ .reopen = kindIndex(t.name.?, at) },
                .reopen_with => return .{ .reopen_with = kindIndex(t.name.?, at) },
                .open_at => {
                    const inner = target(t.at.?.*, at);
                    return .{ .open_at = .{ .kind = kindIndex(t.name.?, at), .target = &inner } };
                },
                .open_with => {
                    const inner = target(t.at.?.*, at);
                    return .{ .open_with = .{ .kind = kindIndex(t.name.?, at), .target = &inner } };
                },
                .over => {
                    const inner = target(t.at.?.*, at ++ " (over " ++ @tagName(t.name.?) ++ ")");
                    const node = node_index.get(@tagName(t.name.?)) orelse
                        @compileError(at ++ ": \"" ++ @tagName(t.name.?) ++ "\" is not a view of the machine");
                    if (node != .view)
                        @compileError(at ++ ": \"" ++ @tagName(t.name.?) ++ "\" is not a view: .over shows a view");
                    return .{ .over = .{ .view = node.view, .target = &inner } };
                },
                .cancel_of => {
                    const inner = target(t.at.?.*, at);
                    const op = indexOf(namesOf(d.operations), @tagName(t.name.?)) orelse
                        @compileError(at ++ ": \"" ++ @tagName(t.name.?) ++ "\" is not an operation of the machine");
                    return .{ .cancel_of = .{ .operation = op, .target = &inner } };
                },
                .name => node_index.get(@tagName(t.name.?)) orelse
                    @compileError(at ++ ": \"" ++ @tagName(t.name.?) ++ "\" is not a view, a route or an operation"),
            };
            return if (t.replaces) .{ .replace = &named } else named;
        }

        /// The place of the kind of window `name` among the kinds.
        fn kindIndex(comptime name: def.Name, comptime at: []const u8) m.Index {
            return indexOf(kind_names, @tagName(name)) orelse
                @compileError(at ++ ": \"" ++ @tagName(name) ++ "\" is not a kind of window of the machine");
        }

        /// The node of each name of a view, a route and an operation, put in that order: what a
        /// target that names it leads to, a view before a route or an operation of its name.
        const node_index: check.NameTable(m.Target) = blk: {
            @setEvalBranchQuota(quota);
            var nodes: check.NameTable(m.Target) = .{};
            for (d.views, 0..) |v, i| nodes.put(@tagName(v.name), .{ .view = i });
            for (d.routes, 0..) |r, i| nodes.put(@tagName(r.name), .{ .route = i });
            for (d.operations, 0..) |o, i| nodes.put(@tagName(o.name), .{ .operation = i });
            break :blk nodes;
        };
    };
}

// ---- types built from names and types ----

/// An enum with a case per name, in their order: the value of a case is its
/// index.
pub fn EnumOf(comptime names: []const []const u8) type {
    if (names.len == 0) return enum(noreturn) {};
    @setEvalBranchQuota(1000 + 10 * names.len);
    var values: [names.len]m.Index = undefined;
    for (&values, 0..) |*v, i| v.* = i;
    return @Enum(m.Index, .exhaustive, names, &values);
}

/// A union tagged by `Tag`, an enum of `names`, with the case of each name of
/// its type in `types`.
pub fn UnionOf(comptime Tag: type, comptime names: []const []const u8, comptime types: []const type) type {
    return @Union(.auto, Tag, names, types[0..names.len], &@splat(.{}));
}

/// A struct with a `?T = null` field for every field name of the structs
/// `sources`, where `T` is the field's type without `?`. Two fields of one
/// name have one type: the error names where each stands, the source at
/// `ats` of its index. A source that is no struct adds nothing: the checks
/// refuse it, naming where it stands.
pub fn ContextOf(comptime sources: []const type, comptime ats: []const []const u8) type {
    @setEvalBranchQuota(100_000_000);
    var names: []const []const u8 = &.{};
    var types: []const type = &.{};
    var firsts: []const []const u8 = &.{};
    for (sources, ats) |S, at| {
        if (@typeInfo(S) != .@"struct") continue;
        const s = @typeInfo(S).@"struct";
        for (s.field_names, s.field_types) |name, F| {
            const T = ?Bare(F);
            if (indexOf(names, name)) |i| {
                if (types[i] != T) @compileError(std.fmt.comptimePrint(
                    "{s}.{s}: it is a {s}, but a {s} in {s}; a param or payload field has one type in the whole " ++
                        "machine",
                    .{ at, name, @typeName(Bare(F)), @typeName(Bare(types[i])), firsts[i] },
                ));
                continue;
            }
            names = names ++ .{name};
            types = types ++ .{T};
            firsts = firsts ++ .{at ++ "." ++ name};
        }
    }
    var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
    for (&attrs, types) |*a, T| {
        const none: T = null;
        a.* = .{ .default_value_ptr = @ptrCast(&none) };
    }
    return @Struct(.auto, null, names, types[0..names.len], &attrs);
}

/// A struct with a `?[]const u8 = null` field for every field of the
/// struct `F`, in its order: a text or none per field.
pub fn Notes(comptime F: type) type {
    const names = @typeInfo(F).@"struct".field_names;
    const T = ?[]const u8;
    const none: T = null;
    const attrs: [names.len]std.lang.Type.Struct.FieldAttributes = @splat(.{ .default_value_ptr = @ptrCast(&none) });
    const types: [names.len]type = @splat(T);
    return @Struct(.auto, null, names, &types, &attrs);
}

/// A struct with a `bool = false` field for every field of the struct `F`,
/// in its order: a flag per field.
pub fn Flags(comptime F: type) type {
    const names = @typeInfo(F).@"struct".field_names;
    const off = false;
    const attrs: [names.len]std.lang.Type.Struct.FieldAttributes = @splat(.{ .default_value_ptr = @ptrCast(&off) });
    const types: [names.len]type = @splat(bool);
    return @Struct(.auto, null, names, &types, &attrs);
}

/// The most combinations of values a condition is tried with at compile time
/// in a view (`conditions.canHold`); one whose variables have more is taken
/// as able to hold.
pub const tried_values = 1024;

/// How many values `T` has, if it has few enough to try each: a `bool`, an
/// exhaustive enum, or an optional of one of them. Null for any other type.
pub const valueCount = check.valueCount;

/// The value of `T` at `k` among its values (`valueCount`): `false` before
/// `true`, an enum's in its order, and `null` before the others.
pub fn valueAt(comptime T: type, k: usize) T {
    return switch (@typeInfo(T)) {
        .bool => k == 1,
        .@"enum" => std.enums.values(T)[k],
        .optional => |o| if (k == 0) null else valueAt(o.child, k - 1),
        else => @compileError(@typeName(T) ++ " has too many values to try each"),
    };
}

/// The place of `value` among the values of `T` (`valueAt`).
pub fn valueIndex(comptime T: type, value: T) usize {
    return switch (@typeInfo(T)) {
        .bool => @intFromBool(value),
        .@"enum" => |e| {
            // One comparison per value, in their order: a search per value of all of them would
            // grow with the square of an enum's values.
            @setEvalBranchQuota(1000 + 10 * e.field_values.len);
            inline for (e.field_values, 0..) |v, i| if (@backingInt(value) == v) return i;
            unreachable;
        },
        .optional => |o| if (value) |v| 1 + valueIndex(o.child, v) else 0,
        else => @compileError(@typeName(T) ++ " has too many values to try each"),
    };
}

/// `F` without its `?`.
pub const Bare = check.Bare;

/// Does `T`, a struct or `void` for none, have a field `name`?
fn has(comptime T: type, comptime name: []const u8) bool {
    return T != void and @hasField(T, name);
}

/// The name of `T` without its namespace.
pub const shortName = check.shortName;

pub fn indexOf(comptime names: []const []const u8, comptime name: []const u8) ?m.Index {
    for (names, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

/// The place of `r` in `reads`, or null.
fn indexOfRead(comptime reads: []const def.Read, comptime r: def.Read) ?m.Index {
    for (reads, 0..) |x, i| {
        if (x.of != r.of or (x.name == null) != (r.name == null)) continue;
        if (r.name == null or std.mem.eql(u8, @tagName(x.name.?), @tagName(r.name.?))) return i;
    }
    return null;
}

/// The value at the dotted `path` through the structs from `s`, a pointer
/// to the first.
fn stateValue(comptime path: []const u8, s: anytype) check.fieldAt(@TypeOf(s.*), path).? {
    if (comptime std.mem.indexOfScalar(u8, path, '.')) |dot|
        return stateValue(path[dot + 1 ..], &@field(s, path[0..dot]));
    return @field(s, path);
}

/// The names of the values of the enum `E`, in their order.
pub fn tagNames(comptime E: type) []const []const u8 {
    const names = @typeInfo(E).@"enum".field_names;
    @setEvalBranchQuota(1000 + 10 * names.len);
    var out: [names.len][]const u8 = undefined;
    for (&out, names) |*name, field| name.* = field;
    const done = out;
    return &done;
}

/// The `name` of each of `items`.
pub const namesOf = check.namesOf;

/// The `type` of each of `items`.
fn typesOf(comptime items: []const def.Typed) []const type {
    var out: [items.len]type = undefined;
    for (&out, items) |*T, item| T.* = item.type;
    const done = out;
    return &done;
}

/// The type each of `items` names in `field`, or `void`.
fn fieldTypes(comptime field: []const u8, comptime items: anytype) []const type {
    var out: [items.len]type = undefined;
    for (&out, items) |*T, item| T.* = @field(item, field) orelse void;
    const done = out;
    return &done;
}

/// A type that crosses the C ABI, and where in the machine it is first found.
pub const Crossing = struct {
    T: type,
    at: []const u8,
};

/// The types that cross the C ABI, each once (`crossing`).
const Crossings = struct {
    list: []const Crossing = &.{},

    fn has(comptime c: Crossings, comptime T: type) bool {
        for (c.list) |crossing| if (crossing.T == T) return true;
        return false;
    }

    /// The types alone, in the order of the list.
    fn types(comptime c: Crossings) []const type {
        var out: [c.list.len]type = undefined;
        for (&out, c.list) |*T, crossing| T.* = crossing.T;
        const done = out;
        return &done;
    }

    /// `c` with `T`, found at `at`, unless it holds `T` or `T` is null.
    fn with(comptime c: Crossings, comptime T: ?type, comptime at: []const u8) Crossings {
        const t = T orelse return c;
        if (c.has(t)) return c;
        return .{ .list = c.list ++ .{Crossing{ .T = t, .at = at }} };
    }
};

/// `list` with `T`, unless it is null or already there.
fn with(comptime list: []const type, comptime T: ?type) []const type {
    const t = T orelse return list;
    if (std.mem.indexOfScalar(type, list, t) != null) return list;
    return list ++ .{t};
}

/// The constant `v` as a value of `T`: a struct literal becomes the struct
/// field by field, and a tuple the items of a slice.
fn convert(comptime T: type, comptime v: anytype) T {
    const V = @TypeOf(v);
    if (V == T) return v;
    switch (@typeInfo(T)) {
        .optional => |o| return if (V == @TypeOf(null)) null else convert(o.child, v),
        .@"struct" => |s| if (@typeInfo(V) == .@"struct") {
            var out: T = undefined;
            for (@typeInfo(V).@"struct".field_names) |name| if (!@hasField(T, name))
                @compileError("a constant has the field \"" ++ name ++ "\", which " ++ @typeName(T) ++ " lacks");
            for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                @field(out, name) = if (@hasField(V, name))
                    convert(F, @field(v, name))
                else
                    attrs.defaultValue(F) orelse
                        @compileError("a constant of type " ++ @typeName(T) ++ " lacks the field \"" ++ name ++ "\"");
            }
            return out;
        },
        .pointer => |p| if (p.size == .one and @typeInfo(p.child) == .@"struct") {
            const inner: p.child = convert(p.child, v.*);
            return &inner;
        } else if (p.size == .slice and p.child != u8) {
            const from = if (@typeInfo(V) == .pointer) v.* else v;
            var out: [from.len]p.child = undefined;
            for (&out, 0..) |*item, i| item.* = convert(p.child, from[i]);
            const done = out;
            return &done;
        },
        else => {},
    }
    return v;
}

test "an enum, a union and a context from names and types" {
    const Path = struct { path: []const u8, label: ?[]const u8 = null };
    const Pick = struct { count: u32, label: []const u8 };
    const names: []const []const u8 = &.{ "Home", "Op.Sync" };
    const E = EnumOf(names);
    try std.testing.expectEqual(1, @backingInt(E.@"Op.Sync"));
    try std.testing.expectEqual(0, @typeInfo(EnumOf(&.{})).@"enum".field_names.len);
    const U = UnionOf(E, names, &.{ void, Path });
    const u: U = .{ .@"Op.Sync" = .{ .path = "/a" } };
    try std.testing.expectEqualStrings("/a", u.@"Op.Sync".path);
    const none = UnionOf(EnumOf(&.{}), &.{}, &.{});
    try std.testing.expectEqual(0, @typeInfo(none).@"union".field_names.len);
    const Context = ContextOf(&.{ Path, Pick }, &.{ "views.Home.params", "views.Home.actions.pick.payload" });
    const cx: Context = .{ .count = 3 };
    try std.testing.expectEqual(?u32, @TypeOf(cx.count));
    try std.testing.expectEqual(?[]const u8, @TypeOf(cx.label));
    try std.testing.expectEqual(null, cx.path);
}

test "a constant becomes a value of its type" {
    const Where = struct {
        const Self = @This();

        x: i64,
        next: ?*const Self = null,
        label: ?[]const u8 = null,
    };
    const Speed = enum { fast, slow };
    try std.testing.expectEqual(Speed.slow, comptime convert(?Speed, .slow).?);
    try std.testing.expectEqualStrings("a", comptime convert(?[]const u8, "a").?);
    const where = comptime convert(?Where, .{ .x = 2, .next = &Where{ .x = 3 } }).?;
    try std.testing.expectEqual(3, where.next.?.x);
    try std.testing.expectEqual(null, where.label);
    const speeds = comptime convert([]const Speed, .{ .fast, .slow });
    try std.testing.expectEqual(2, speeds.len);
    try std.testing.expectEqual(Speed.slow, speeds[1]);
}
