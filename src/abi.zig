//! The C ABI of a core built on `Host`: one opaque core, message calls that
//! only queue, and four callbacks that run on the core thread: of events,
//! of shell effects, of their stops and of runs of the shell's sources. An
//! event is a C struct. A shell posts for a run of a source of its own by the
//! run's id.
//!
//! A shown event holds every open window, each with its id, its kind, its
//! params and its views; a message of the user's names the window it was
//! sent in by its id, 0 for the app, and so do a call in flight, a shell
//! effect and a run, 0 for none.
//!
//! Every value that crosses has a type in the machine: the params of a kind
//! of window, the params and the view model of a view, the items of its lists, the payload of an action,
//! the payload of an effect (the effect's `request`), the subject of its call,
//! its result and the data of its latest progress report, the data of an
//! error whose name `error_data` declares, the data of a notification, the
//! fields of a form, the request of a run of a source, the model of the
//! app's error a shown event holds and the settings of `create`.
//! Each crosses as a `Shaped`: a pointer to the C struct of its type (a
//! tagged union's among them), to the `uint32_t` of an enum, or null where
//! the machine names no type. Which one is fixed per kind of window, view, list, action, effect,
//! error name, notification kind, form and source, and for the subject, the model of the app's
//! error and the settings per machine, which an operation has or has not; the
//! header `uim-gen` writes says it, and its typed functions read and pass
//! each as its struct. A function names each of those by its id, a constant
//! of that header whose C enum is the kind's: the index of a kind of window,
//! a view, an operation, an effect, an action, a form, a notification kind,
//! a list, a task or a source in the machine. An id out of range refuses the message. Events carry ids too; the
//! header has a function that names each id, for logging. cabi.zig copies
//! a value between its Zig type and its C struct, once in each direction, and
//! checks what comes in.
//! A value that fails the check refuses its message with a `rejected` event,
//! or fails its effect as `Internal`.
//!
//! A project exports it under its own prefix:
//!
//!     comptime { uim.abi.exportAll(App, "app"); }
//!
//! The project type declares:
//! - `machine`: the compiled machine, `uim.Compiled(...)`
//! - `create(gpa, io, settings) !*Project` and `destroy(p) void`: `settings`
//!   is the `machine.Settings` the shell created the core with, valid
//!   during the call
//! - `app(p) uim.Runtime(machine).App`
//! - optionally `routes(p) []const uim.Host(machine).Route`, the executors
//!   of the effects, and `sourceRoutes(p) []const
//!   uim.Host(machine).SourceRoute`, the runners of the sources; an effect
//!   or a source without one is the shell's
//! - optionally `allocator() Allocator`; the default is `std.heap.smp_allocator`
//! - optionally `build: []const u8`, a text the project's build hands in at
//!   compile time, such as the commit the core was made from: the first line
//!   of a log names it (`record`)
//!
//! `create(settings, why)` returns null where it makes no core, and then
//! writes why to `why`, where it is not null: a `CreateFailure`, whose kind a
//! shell words for a person and whose text goes to its log.
//!
//! The callbacks come with `start`, after `create`, so their context can be
//! the object that owns the core. A message function, `start` among them,
//! returns the number the host gave its message, and every event names in
//! `answers` the message it answers, by that number. A message function
//! called before `start` returns 0 at once and the message is dropped.
//!
//! A core reads nothing of the process it runs in, and is handed no
//! environment: what a project uses of the shell's is a field of its
//! settings. The core's `Io` holds no environment on any platform, so a
//! child it starts gets only what the project gives it in `environ_map`.
//!
//! Recording: `record(core, on_line, ctx)`, before `start`, has the core
//! write a `uim.MessageLog(M)` of its session, and hands the shell each line
//! of it with `on_line`, on the core thread: the first, which names the
//! machine and the project's `build`, and holds the settings, with the
//! message of `start`, and each one
//! after as its message is done, before the event it led to. Where a line
//! goes is the shell's.
//!
//! Memory: an event, an effect and a run a callback is passed, and the range
//! `slice` returns, are each an allocation of its own,
//! with everything they point to. They belong to the shell, which gives each
//! back with `release_event`, `release_effect`, `release_run` or
//! `release_range`, from any thread and also after
//! `destroy`: they hold nothing
//! of the core. `destroy` frees none of them. A line `on_line` is passed is
//! the core's, and lasts for the call. What a function is passed, and
//! everything that points to, is copied before the function returns. When
//! memory runs out, `create` makes no core and says so in its `why`, a
//! struct of the shell's; after it the core aborts.
//!
//! Layout: the structs are `extern`, so they are laid out as a C compiler
//! lays out the same fields in the same order. A string is UTF-8 and ends
//! with a zero byte. An array is a pointer and a count; the pointer must not
//! be read when the count is 0. What can be absent is a null pointer. An enum
//! and an id are a C enum, as wide as a `uint32_t`, a flag a `uint8_t` that is
//! 0 or 1.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Io = std.Io;
const cabi = @import("cabi.zig");
const m = @import("machine.zig");
const count = m.count;
const host_mod = @import("host.zig");
const rt_mod = @import("runtime.zig");
const message_log = @import("message_log.zig");
const typed = @import("typed.zig");

/// Receives every event, on the core thread. The event is the shell's until
/// it calls `release_event`.
pub const EventFn = *const fn (ctx: ?*anyopaque, event: *const Event) callconv(.c) void;

/// Receives a shell effect to run, on the core thread. The shell reports
/// progress with `progress` and the outcome with `resolve`, each with the
/// effect's `request_id` and `step`, and the effect is the shell's until it
/// calls `release_effect`. The core tells the shell through `EffectStopFn`
/// when the effect is to stop.
pub const EffectFn = *const fn (ctx: ?*anyopaque, effect: *const Effect) callconv(.c) void;

/// Tells the shell to stop the shell effect at `step` of the call
/// `request_id`, on the core thread: its call was cancelled, or was replaced,
/// or the session failed; its call stops, its window closing or the app
/// quitting, and then also as each effect it asks for after is handed out; or
/// `destroy` runs. Once for an effect, unless its outcome reached the core
/// first; a stop of an effect the
/// shell has resolved is passed over. What stopping means is the shell's: it
/// ends the effect now or lets it run to its end. While the core lives the
/// shell still resolves it: with `Cancelled` where it stopped it, else with
/// its outcome. One in `destroy` comes after the last event, and what the
/// shell sends then is dropped.
pub const EffectStopFn = *const fn (ctx: ?*anyopaque, request_id: u64, step: u32) callconv(.c) void;

/// Receives a run of a source of the shell's that was turned on or off, on
/// the core thread. The shell runs it from on to off, posts for it with
/// `post` and `post_task`, and tells of one that ended by itself with
/// `end_run`. A run turned on is turned off once, by the time `destroy`
/// returns, unless the shell ended it with `end_run`. One turned off in
/// `destroy` comes after the last event; a message sent for it then is
/// dropped. The run is the shell's until it calls `release_run`.
pub const RunFn = *const fn (ctx: ?*anyopaque, run: *const Run) callconv(.c) void;

/// Receives a line of the log of the session, on the core thread: `len`
/// bytes of JSON, without the newline that ends the line in a log, and a
/// zero byte after them. The line is the core's, and lasts for the call.
pub const LineFn = *const fn (ctx: ?*anyopaque, line: [*:0]const u8, len: usize) callconv(.c) void;

/// A value with a type in the machine: a pointer to its C struct, to the
/// `uint32_t` of an enum, or null without a type.
pub const Shaped = ?*const anyopaque;

pub const EventType = enum(u32) { shown = 1, rejected = 2, finished = 3, failed = 4 };

/// The kind of a view.
pub const Kind = enum(u32) { main = 0, dialog = 1, foldout = 2, popover = 3, menu = 4 };

/// How an operation runs.
pub const Mode = enum(u32) { blocking = 0, detached = 1, concurrent = 2 };

/// Which part of a quit the app is in: none, deciding, or waiting for the calls that run.
pub const Quit = rt_mod.Quit;

/// Why `create` made no core, which a shell words for a person: the settings are NULL where the
/// machine has some, or can't be read; there was no memory; the core's thread could not be
/// started; the project's `create` failed; or the project routes an effect or a source twice.
pub const CreateFailureKind = enum(u32) { settings = 0, memory = 1, threads = 2, project = 3, routes = 4 };

/// Why `create` made no core, in the shell's memory: `kind`, and `text`, a sentence for a log in
/// UTF-8 that ends with a zero byte, cut where a character begins when it is longer. A shell that
/// does not know the kind shows the text.
pub const CreateFailure = extern struct {
    kind: CreateFailureKind,
    text: [create_failure_text_len]u8,
};

/// The bytes of `CreateFailure.text`, its zero among them.
pub const create_failure_text_len = 256;

/// An event. `type` says which of the pointers is set; the others are null,
/// and `finished` sets none. `answers` is the message it answers.
pub const Event = extern struct {
    type: EventType,
    answers: Answers,
    shown: ?*const Shown = null,
    rejected: ?*const Rejected = null,
    failed: ?*const Failed = null,
};

/// Who sent a message: the shell, an executor or a runner of the core.
pub const Sender = host_mod.Sender;

/// The message an event answers: `number` as the function that sent it
/// returned it, `message` which function sent it, `sender` who did, and
/// `id` what it was about: the id of the action of a `send`, of the form of
/// an `edit`, of the kind of a `notify` and of the task of a `start_task`,
/// the request id of a `progress`, a `resolve` and a `cancel`, an
/// executor's among them, and the run id of a `post`, a `post_task` and an
/// `end_run`, a runner's among them. `has_id` is 0 for a `start`, and for an
/// id the machine doesn't have.
pub const Answers = extern struct {
    number: u64,
    message: MessageKind,
    sender: Sender,
    has_id: u8,
    id: u64,
};

/// What covers an open view: nothing, transient views alone, or a dialog.
pub const Covered = rt_mod.Covered;

/// An open view of a shown event: which view, its kind, its params and its
/// view model, and what it offers now by its own rules. A shell draws each
/// view's controls from its entry, whatever covers it.
pub const OpenView = extern struct {
    /// The index of the view in the machine. It says what `params` and
    /// `view_model` point to.
    view_id: u32,
    kind: Kind,
    params: Shaped,
    view_model: Shaped,
    /// The ids of the actions its view offers now: its own, the global ones
    /// it takes and the app's, each by its condition read with the view's
    /// params; a call in flight keeps an action out of every entry alike.
    actions: [*]const u32,
    actions_len: usize,
    /// The actions of its view withheld for a reason of their condition,
    /// each with the reason in the app's words.
    withheld: [*]const Withheld,
    withheld_len: usize,
    /// The form of its view, or null if it has none.
    form: ?*const Form,
    /// What is over it: nothing for the top view, transient views alone,
    /// whose actions a send to the window takes, the runtime closing them
    /// first, or a dialog, which takes the input.
    covered: Covered,
};

/// An open window of a shown event: its id, which the messages to it name,
/// its kind and its params, and what it shows. The shell renders each open
/// view of `stack` from its entry, its controls by what the entry offers,
/// and passes `revision` back with `send`, `edit` and `slice` to the window.
pub const Window = extern struct {
    /// Given by the core as the window opens, and never given again; never 0.
    id: u64,
    /// The index of the window's kind in the machine. It says what
    /// `params` points to.
    kind: u32,
    params: Shaped,
    /// The open views, the bottom one first and the top one last; empty
    /// while a blocking call of the window's own runs before its first view.
    stack: [*]const OpenView,
    stack_len: usize,
    /// The error that led to the top view, or null.
    @"error": ?*const ErrorInfo,
    /// The ids of the actions a send to the window takes now: those its top
    /// view offers, and those a view under it that only transient views
    /// cover offers where the top view takes no action of the name; with no
    /// view open, the action that closes and the app's.
    actions: [*]const u32,
    actions_len: usize,
    revision: u64,
    /// How many windows the app opened or brought to the front up to this
    /// one's last time: a shell brings forward, in the order of their
    /// numbers, the windows whose number grew since it drew them.
    front: u64,
    /// 1 while a close waits for the calls of the window to end: it offers
    /// no action but the one that quits, and leaves the event once the last
    /// ends.
    closing: u8,

    /// The top view: the last entry of `stack`, null while none is open.
    pub fn top(window: *const Window) ?*const OpenView {
        if (window.stack_len == 0) return null;
        return &window.stack[window.stack_len - 1];
    }

    /// The entry of the view `view_id`, wherever it is in the stack: the
    /// one nearest the top if it is open more than once.
    pub fn find(window: *const Window, view_id: u32) ?*const OpenView {
        var i = window.stack_len;
        while (i > 0) {
            i -= 1;
            if (window.stack[i].view_id == view_id) return &window.stack[i];
        }
        return null;
    }
};

/// A window opened, closed or came to the front, a view opened or closed,
/// was shown again, or the data of an open view changed: every open window,
/// in the order they opened, none at all a normal state. A shell draws every
/// window from it, makes those it doesn't have and closes those it has that
/// it doesn't list.
pub const Shown = extern struct {
    windows: [*]const Window,
    windows_len: usize,
    /// The ids of the app's actions that are available with no window.
    app_actions: [*]const u32,
    app_actions_len: usize,
    /// The app's error that no window shows, or null: that of a call made
    /// in no window whose error route went on to no window.
    @"error": ?*const ErrorInfo,
    /// The model of the app's error, the machine's `app_error_model`, which the app core built
    /// for this event; null where there is no app's error, and for a machine that names none.
    error_model: Shaped = null,
    /// The calls in flight, each with its window. The one of a window whose
    /// mode is blocking, if any, is the one the window waits for.
    running: [*]const Running,
    running_len: usize,
    /// Which part of a quit the app is in: `deciding` while the call of
    /// the operation a quit runs first runs, when no action is offered but
    /// those of the view it asks with, and `waiting` while the quit waits
    /// for the calls of `running` to end, and for a replaced one whose
    /// effect is in flight: no action is offered and none of them can be
    /// cancelled; `finished` follows the last. A shell draws the waiting as
    /// a blocking call, with nothing to cancel.
    quit: Quit,
    /// How many quits were withdrawn in the session, a number that grows: a
    /// shell that asked the platform to wait for a quit answers no where it
    /// grew since it asked.
    withdrawn: u32,

    /// The open window `id`, if it is open.
    pub fn window(shown: *const Shown, id: u64) ?*const Window {
        for (shown.windows[0..shown.windows_len]) |*w| if (w.id == id) return w;
        return null;
    }

    /// The blocking call the window `id` waits for, or the app for 0, if any:
    /// one that asks nothing. While it asks, the window waits for the person.
    pub fn blocking(shown: *const Shown, id: u64) ?*const Running {
        for (shown.running[0..shown.running_len]) |*r| {
            if (r.mode == .blocking and r.has_asking == 0 and r.window == id) return r;
        }
        return null;
    }
};

/// An action of the top view that is not offered, for a reason of the
/// condition of its `when`: `reason_id` is the flat id of the reason
/// (`M.reasonId`), and `why` the reason in the app's words, which a shell
/// shows as the help of the disabled control.
pub const Withheld = extern struct {
    action_id: u32,
    reason_id: u32,
    why: [*:0]const u8,
};

/// The form of the top view: whether it is valid, how many edits of it the
/// core has received, how many submits of it were refused because it was not
/// valid, its fields (the struct of the form's fields type), and an error and
/// a hint per field, in the order of the fields, null for none. A field that
/// is not valid and has nothing to show yet has no error.
pub const Form = extern struct {
    /// The id of the form. It says what `fields` points to.
    form_id: u32,
    valid: u8,
    edits: u64,
    refused: u64,
    fields: Shaped,
    errors: ?[*]const ?[*:0]const u8,
    hints: ?[*]const ?[*:0]const u8,
    /// How many fields the form has: the length of `errors` and `hints`.
    fields_len: usize,
};

/// A shell effect to run, the step `step` of the call `request_id`, 1 for
/// the first effect the call asks for: its outcome and its progress name
/// both. `effect_id` is the id of the effect, which says what `payload`
/// points to; `subject` is what the call acts on, and `window` the window
/// the call was made in, 0 for none.
pub const Effect = extern struct {
    request_id: u64,
    window: u64,
    step: u32,
    effect_id: u32,
    payload: Shaped,
    subject: Shaped,
};

/// A run of a source of the shell's, turned on or off. `source_id` is the id
/// of the source, which says what `request` points to: the source's type of
/// request. A message of the run names `run_id`. `window` is the window it
/// is on in, 0 for a source of the app.
pub const Run = extern struct {
    run_id: u64,
    window: u64,
    source_id: u32,
    /// 1 if the run was turned on, 0 if it was turned off.
    on: u8,
    request: Shaped,
};

pub const ErrorInfo = extern struct {
    /// The id of the error: its value in the machine's `Error` enum.
    error_id: u32,
    cause: [*:0]const u8,
};

/// A call in flight. `id` is what `cancel` takes.
pub const Running = extern struct {
    id: u64,
    /// The window it was made in, 0 for a call made in no window.
    window: u64,
    /// The id of its operation.
    op: u32,
    /// Whether it belongs to a background task: `task` is the task's id.
    has_task: u8,
    task: u32,
    /// Whether it waits for an effect: `effect` is the effect's id. A call
    /// without one waits for a call of its subject to end.
    has_effect: u8,
    effect: u32,
    mode: Mode,
    cancellable: u8,
    cancelling: u8,
    /// What it is doing, in the app's words: empty if the app core says
    /// nothing of it, never null.
    doing: [*:0]const u8,
    /// Whether the effect it waits for reported progress: `progress` is the
    /// data of the latest report, as the struct of the effect's progress type
    /// (null for a struct without fields). 0 for a call that reported
    /// nothing, and for one whose effect has no progress type. `effect` says
    /// what `progress` points to.
    has_progress: u8,
    progress: Shaped,
    /// Whether it asks the person (`asks`): `asking` is the id of the view it
    /// asks with, open over its window. A call that asks waits for no effect,
    /// and a shell draws none that blocks over the view.
    has_asking: u8,
    asking: u32,
};

/// The functions that send a message. `fail` sends a `resolve`.
pub const MessageKind = enum(u32) {
    start = 0,
    send = 1,
    edit = 2,
    notify = 3,
    progress = 4,
    resolve = 5,
    cancel = 6,
    start_task = 7,
    post = 8,
    post_task = 9,
    end_run = 10,
};

/// A message was refused and nothing ran: the event's `answers` says which.
/// `reason` says why, and is what a shell compares; `detail` says more, for
/// logs.
pub const Rejected = extern struct {
    reason: rt_mod.RejectedReason,
    detail: [*:0]const u8,
};

/// The machine is broken: a bug, not a user error.
pub const Failed = extern struct {
    reason: rt_mod.Failed.Reason,
    cause: [*:0]const u8,
};

/// The outcome of a shell effect, for `resolve`.
pub const Outcome = extern struct {
    /// The error the effect ended with, or null if it succeeded.
    @"error": ?*const OpError = null,
    /// The result, if `error` is null: the effect's result type. Not read
    /// for an effect without one.
    result: Shaped = null,
};

/// A range of a long list, from `slice`. `items` points to `items_len`
/// values of the item type of the list `list`, one after another. Null if
/// there are none.
pub const Range = extern struct {
    list: u32,
    items: Shaped,
    items_len: usize,
};

/// A failed effect. The error selects the error route.
pub const OpError = extern struct {
    /// The id of the error: its value in the machine's `Error` enum. It
    /// says what `data` points to.
    error_id: u32,
    /// Null is the empty string.
    cause: ?[*:0]const u8 = null,
    /// The data of the error. Not read for an error without data.
    data: Shaped = null,
};

/// What a value of the ABI is allocated in: one arena that holds the value
/// and everything it points to, and is freed with it.
fn Owned(comptime T: type) type {
    return struct {
        arena: ArenaAllocator,
        value: T,

        const Self = @This();

        /// A new one, with `value` undefined, in an arena of `gpa`.
        fn create(gpa: Allocator) Allocator.Error!*Self {
            var arena: ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const owned = try arena.allocator().create(Self);
            owned.* = .{ .arena = arena, .value = undefined };
            return owned;
        }

        /// The allocator of what the value points to.
        fn allocator(owned: *Self) Allocator {
            return owned.arena.allocator();
        }

        /// Frees the value that `create` made, and everything it points to.
        fn release(value: *const T) void {
            const owned: *const Self = @alignCast(@fieldParentPtr("value", value));
            var arena = owned.arena;
            arena.deinit();
        }
    };
}

/// An event and the structs it points to, in one allocation.
const EventParts = struct {
    event: Event,
    shown: Shown,
    rejected: Rejected,
    failed: Failed,
    /// The app's error, which no window shows.
    error_info: ErrorInfo,
};

const OwnedEvent = Owned(EventParts);

/// The `Event` of the runtime's event `event` that answers the message
/// `answers`, in an allocation of its own in `gpa`, which `releaseEvent`
/// frees.
pub fn writeEvent(
    comptime M: type,
    gpa: Allocator,
    event: rt_mod.Runtime(M).Event,
    answers: host_mod.Host(M).Answers,
) Allocator.Error!*const Event {
    const owned = try OwnedEvent.create(gpa);
    errdefer OwnedEvent.release(&owned.value);
    const a = owned.allocator();
    const b = &owned.value;
    const about = idOfMessage(M, answers.message);
    const answered: Answers = .{
        .number = answers.number,
        .message = switch (answers.message) {
            inline else => |_, tag| @field(MessageKind, @tagName(tag)),
        },
        .sender = answers.sender,
        .has_id = @intFromBool(about != null),
        .id = about orelse 0,
    };
    switch (event) {
        .shown => |shown| {
            const windows = try a.alloc(Window, shown.windows.len);
            for (windows, shown.windows) |*out, *w| out.* = try writeWindow(M, a, w);
            const running = try a.alloc(Running, shown.running.len);
            for (running, shown.running) |*out, r| {
                const progress = try writeProgress(M, a, r.progress);
                out.* = .{
                    .id = r.id,
                    .window = r.window orelse 0,
                    .op = @backingInt(r.op),
                    .has_task = @intFromBool(r.task != null),
                    .task = if (r.task) |task| @backingInt(task) else 0,
                    .has_effect = @intFromBool(r.effect != null),
                    .effect = if (r.effect) |effect| @backingInt(effect) else 0,
                    .has_asking = @intFromBool(r.asking != null),
                    .asking = if (r.asking) |view| @backingInt(view) else 0,
                    .mode = switch (r.mode) {
                        .blocking => .blocking,
                        .detached => .detached,
                        .concurrent => .concurrent,
                    },
                    .cancellable = @intFromBool(r.cancellable),
                    .cancelling = @intFromBool(r.cancelling),
                    .doing = try text(a, r.doing),
                    .has_progress = @intFromBool(progress.has),
                    .progress = progress.data,
                };
            }
            if (shown.@"error") |e|
                b.error_info = .{ .error_id = @backingInt(e.name), .cause = try text(a, e.cause) };
            const app_actions = try writeActions(a, shown.app_actions);
            b.shown = .{
                .windows = windows.ptr,
                .windows_len = windows.len,
                .app_actions = app_actions.ptr,
                .app_actions_len = app_actions.len,
                .@"error" = if (shown.@"error" != null) &b.error_info else null,
                .error_model = if (shown.app_error_model) |model| try cabi.writeValue(a, model) else null,
                .running = running.ptr,
                .running_len = running.len,
                .quit = shown.quit,
                .withdrawn = shown.withdrawn,
            };
            b.event = .{ .type = .shown, .answers = answered, .shown = &b.shown };
        },
        .rejected => |rejected| {
            b.rejected = .{ .reason = rejected.reason, .detail = try text(a, rejected.detail) };
            b.event = .{ .type = .rejected, .answers = answered, .rejected = &b.rejected };
        },
        .finished => b.event = .{ .type = .finished, .answers = answered },
        .failed => |failed| {
            b.failed = .{ .reason = failed.reason, .cause = try text(a, failed.cause) };
            b.event = .{ .type = .failed, .answers = answered, .failed = &b.failed };
        },
    }
    return &b.event;
}

/// The C struct of the open window `w` of a `shown` event, in `a`.
fn writeWindow(comptime M: type, a: Allocator, w: *const rt_mod.Runtime(M).OpenWindow) Allocator.Error!Window {
    const stack = try a.alloc(OpenView, w.stack.len);
    for (stack, w.stack) |*out, *open| {
        const actions = try writeActions(a, open.actions);
        const withheld = try a.alloc(Withheld, open.withheld.len);
        for (withheld, open.withheld) |*held_out, held| held_out.* = .{
            .action_id = @backingInt(held.action),
            .reason_id = M.reasonId(held.reason),
            .why = try text(a, held.why),
        };
        const form: ?*const Form = if (open.form) |*f| blk: {
            const written = try a.create(Form);
            written.* = try writeForm(M, a, f);
            break :blk written;
        } else null;
        out.* = .{
            .view_id = @backingInt(open.view),
            .kind = switch (open.kind) {
                .main => .main,
                .dialog => .dialog,
                .foldout => .foldout,
                .popover => .popover,
                .menu => .menu,
            },
            .params = try cabi.writeCase(a, open.params),
            .view_model = try cabi.writeCase(a, open.view_model),
            .actions = actions.ptr,
            .actions_len = actions.len,
            .withheld = withheld.ptr,
            .withheld_len = withheld.len,
            .form = form,
            .covered = open.covered,
        };
    }
    const actions = try writeActions(a, w.actions);
    const error_info: ?*const ErrorInfo = if (w.@"error") |e| blk: {
        const info = try a.create(ErrorInfo);
        info.* = .{ .error_id = @backingInt(e.name), .cause = try text(a, e.cause) };
        break :blk info;
    } else null;
    return .{
        .id = w.id,
        .kind = @backingInt(w.kind),
        .params = try cabi.writeCase(a, w.params),
        .stack = stack.ptr,
        .stack_len = stack.len,
        .@"error" = error_info,
        .actions = actions.ptr,
        .actions_len = actions.len,
        .revision = w.revision,
        .front = w.front,
        .closing = @intFromBool(w.closing),
    };
}

/// The ids of `actions`, in `a`.
fn writeActions(a: Allocator, actions: anytype) Allocator.Error![]const u32 {
    const out = try a.alloc(u32, actions.len);
    for (out, actions) |*id, action| id.* = @backingInt(action);
    return out;
}

/// What `message` was about, as `Answers.id` holds it: null for a `start`,
/// and for an id the machine doesn't have.
fn idOfMessage(comptime M: type, message: rt_mod.Runtime(M).Message) ?u64 {
    return switch (message) {
        .start => null,
        .send => |action| if (action) |x| m.indexOf(x) else null,
        .edit => |form| if (form) |x| m.indexOf(x) else null,
        .notify => |kind| if (kind) |x| m.indexOf(x) else null,
        .progress, .resolve, .cancel => |request_id| request_id,
        .start_task => |task| m.indexOf(task),
        .post, .post_task, .end_run => |run_id| run_id,
    };
}

/// The progress of an entry of `running`, in `a`: whether there is any, and
/// its data as the struct of its type. A case of `void`, an effect without a
/// progress type, has none.
fn writeProgress(
    comptime M: type,
    a: Allocator,
    progress: ?M.Progress,
) Allocator.Error!struct { has: bool, data: Shaped } {
    if (comptime cabi.isEmpty(M.Progress)) return .{ .has = false, .data = null };
    const p = progress orelse return .{ .has = false, .data = null };
    switch (p) {
        inline else => |data| {
            if (@TypeOf(data) == void) return .{ .has = false, .data = null };
            return .{ .has = true, .data = try cabi.writeValue(a, data) };
        },
    }
}

/// The C struct of the form of a `shown` event, in `a`.
fn writeForm(comptime M: type, a: Allocator, f: *const rt_mod.Runtime(M).Form) Allocator.Error!Form {
    switch (f.checked) {
        inline else => |checked, form| {
            const names = @typeInfo(@TypeOf(checked.errors)).@"struct".field_names;
            const errors = try a.alloc(?[*:0]const u8, names.len);
            const hints = try a.alloc(?[*:0]const u8, names.len);
            inline for (names, 0..) |name, i| {
                errors[i] = if (@field(checked.errors, name)) |note| try text(a, note) else null;
                hints[i] = if (@field(checked.hints, name)) |note| try text(a, note) else null;
            }
            return .{
                .form_id = @backingInt(form),
                .valid = @intFromBool(f.valid),
                .edits = f.edits,
                .refused = f.refused,
                .fields = try cabi.writeValue(a, checked.fields),
                .errors = if (names.len == 0) null else errors.ptr,
                .hints = if (names.len == 0) null else hints.ptr,
                .fields_len = names.len,
            };
        },
    }
}

/// Frees an event `writeEvent` made. Any thread may call it.
pub fn releaseEvent(event: ?*const Event) callconv(.c) void {
    const e = event orelse return;
    const parts: *const EventParts = @alignCast(@fieldParentPtr("event", e));
    OwnedEvent.release(parts);
}

const OwnedEffect = Owned(Effect);

/// Frees an effect the effect callback was passed. Any thread may call it.
pub fn releaseEffect(effect: ?*const Effect) callconv(.c) void {
    OwnedEffect.release(effect orelse return);
}

const OwnedRun = Owned(Run);

/// Frees a run the run callback was passed. Any thread may call it.
pub fn releaseRun(run: ?*const Run) callconv(.c) void {
    OwnedRun.release(run orelse return);
}

const OwnedRange = Owned(Range);

/// Frees a range that `slice` returned. Any thread may call it.
pub fn releaseRange(range: ?*const Range) callconv(.c) void {
    OwnedRange.release(range orelse return);
}

fn text(a: Allocator, s: []const u8) Allocator.Error![*:0]const u8 {
    return (try a.dupeSentinel(u8, s, 0)).ptr;
}

const no_memory = "the core ran out of memory";

/// Writes `kind` and the sentence `parts` make to `why`, and refuses the core.
fn unmade(why: *CreateFailure, kind: CreateFailureKind, parts: []const []const u8) error{NoCore} {
    why.kind = kind;
    const room = why.text[0 .. why.text.len - 1];
    var len: usize = 0;
    for (parts) |part| {
        const take = @min(part.len, room.len - len);
        @memcpy(room[len..][0..take], part[0..take]);
        len += take;
    }
    len = whole(room[0..len]);
    why.text[len] = 0;
    return error.NoCore;
}

/// How much of `bytes` ends where a character ends: all of it, unless its last character was
/// cut.
fn whole(bytes: []const u8) usize {
    var start = bytes.len;
    while (start > 0 and bytes.len - start < 4) {
        start -= 1;
        if (bytes[start] & 0b1100_0000 != 0b1000_0000) break;
    }
    if (start == bytes.len) return start;
    const len = std.unicode.utf8ByteSequenceLength(bytes[start]) catch return bytes.len;
    return if (start + len > bytes.len) start else bytes.len;
}

test "the sentence of a core not made is cut where a character begins" {
    var why: CreateFailure = undefined;
    // 254 bytes, then a character of two that does not fit before the zero.
    const as: [254]u8 = @splat('a');
    try std.testing.expectEqual(error.NoCore, unmade(&why, .project, &.{ &as, "\u{e9}", " and more" }));
    try std.testing.expectEqual(.project, why.kind);
    try std.testing.expectEqualStrings(&as, std.mem.sliceTo(&why.text, 0));
    // One that fits is kept whole, with the character it ends with.
    _ = unmade(&why, .routes, &.{ "the effect ", "\u{e9}t\u{e9}", " is routed twice" }) catch {};
    try std.testing.expectEqualStrings("the effect \u{e9}t\u{e9} is routed twice", std.mem.sliceTo(&why.text, 0));
}

/// The functions of the ABI for `Project`, in the C calling convention.
pub fn Abi(comptime Project: type) type {
    return struct {
        const M = blk: {
            cabi.requireLayouts(Project.machine.crossing);
            break :blk Project.machine;
        };
        const Rt = rt_mod.Runtime(M);
        const H = host_mod.Host(M);
        const has_effects = count(M.Effect) != 0;
        const MessageLog = message_log.MessageLog(M);
        /// The build the project's build named, which the first line of a log names.
        const project_build: ?[]const u8 = if (@hasDecl(Project, "build")) Project.build else null;

        pub const Core = struct {
            gpa: Allocator,
            /// The core's `Io`.
            threaded: Io.Threaded,
            project: *Project,
            runtime: *Rt,
            host: *H,
            /// Set by `start`, before `started`.
            callbacks: Callbacks = undefined,
            started: std.atomic.Value(bool) = .init(false),
            /// The settings the core was created with, in `settings_arena`:
            /// the first line of a log holds them.
            settings: M.Settings,
            settings_arena: ArenaAllocator,
            /// Set by `record`, before `start`; the core thread writes to it.
            recording: ?Recording = null,
        };

        /// The log of a session a shell records: the log writes its lines
        /// into `lines`, which hands each to `on_line` once its message is done.
        const Recording = struct {
            on_line: LineFn,
            ctx: ?*anyopaque,
            lines: Io.Writer.Allocating,
            log: MessageLog,
        };

        const Callbacks = struct {
            on_event: EventFn,
            on_effect: ?EffectFn,
            on_effect_stop: ?EffectStopFn,
            on_run: ?RunFn,
            ctx: ?*anyopaque,
        };

        /// Creates a core and its threads with `settings`, a pointer to the
        /// C struct of the machine's `Settings`, NULL for a machine without
        /// settings. Null if that fails, or the settings can't be read: then
        /// `why`, where it is not null, says why, and is not written otherwise.
        /// Nothing happens until `start`.
        pub fn create(settings: Shaped, why: ?*CreateFailure) callconv(.c) ?*Core {
            var unasked: CreateFailure = undefined;
            return tryCreate(settings, why orelse &unasked) catch null;
        }

        /// The core, or `error.NoCore` with `why` written.
        fn tryCreate(settings: Shaped, why: *CreateFailure) error{NoCore}!*Core {
            const gpa = if (@hasDecl(Project, "allocator")) Project.allocator() else std.heap.smp_allocator;
            var arena: ArenaAllocator = .init(gpa);
            defer arena.deinit();
            var unread: []const u8 = "";
            const read = cabi.readValue(M.Settings, arena.allocator(), settings, &unread) catch |err|
                return switch (err) {
                    error.Invalid => unmade(why, .settings, &.{unread}),
                    error.OutOfMemory => unmade(why, .memory, &.{no_memory}),
                };

            const core = gpa.create(Core) catch return unmade(why, .memory, &.{no_memory});
            errdefer gpa.destroy(core);
            core.* = .{
                .gpa = gpa,
                .threaded = undefined,
                .project = undefined,
                .runtime = undefined,
                .host = undefined,
                .settings = undefined,
                .settings_arena = .init(gpa),
            };
            errdefer core.settings_arena.deinit();
            core.settings = typed.clone(core.settings_arena.allocator(), read);
            core.threaded = .init(gpa, .{});
            errdefer core.threaded.deinit();
            const io = core.threaded.io();
            core.project = Project.create(gpa, io, read) catch |err| {
                const any: anyerror = err;
                return if (any == error.OutOfMemory)
                    unmade(why, .memory, &.{no_memory})
                else
                    unmade(why, .project, &.{@errorName(err)});
            };
            errdefer core.project.destroy();
            core.runtime = Rt.create(gpa, core.project.app());
            errdefer core.runtime.destroy();
            const options: H.Options = .{
                .routes = if (@hasDecl(Project, "routes")) core.project.routes() else &.{},
                .sources = if (@hasDecl(Project, "sourceRoutes")) core.project.sourceRoutes() else &.{},
                .ctx = core,
                .onEvent = onEvent,
                .onEffect = onEffect,
                .onEffectStop = onEffectStop,
                .onRun = onRun,
            };
            core.host = H.create(gpa, io, core.runtime, options) catch |err| return switch (err) {
                error.OutOfMemory => unmade(why, .memory, &.{no_memory}),
                error.ConcurrencyUnavailable => unmade(why, .threads, &.{"the core's thread could not be started"}),
                error.EffectRoutedTwice, error.SourceRoutedTwice => switch (options.twice().?) {
                    .effect => |e| unmade(why, .routes, &.{ "the effect ", @tagName(e), " is routed twice" }),
                    .source => |s| unmade(why, .routes, &.{ "the source ", @tagName(s), " is routed twice" }),
                },
            };
            return core;
        }

        /// Handles the messages queued so far, then tells the shell to stop
        /// each effect of its own whose outcome it has not handled, through
        /// `on_effect_stop`, and turns off every run of the shell's that is
        /// on, through `on_run`, both on the core thread; stops every thread
        /// and frees the core. No callback runs after it returns, and no
        /// function but the release ones may be called with the core then.
        /// Not from inside a callback. The events, effects and ranges the
        /// shell holds stay valid until it releases them.
        pub fn destroy(core: ?*Core) callconv(.c) void {
            const c = core orelse return;
            c.host.destroy();
            c.runtime.destroy();
            c.project.destroy();
            c.threaded.deinit();
            if (c.recording) |*r| r.lines.deinit();
            c.settings_arena.deinit();
            c.gpa.destroy(c);
        }

        /// Passes the callbacks and their context, and begins the session:
        /// the number of its message, as a message function returns it.
        /// `on_effect` may be null: a shell effect then fails as `Internal`;
        /// `on_effect_stop`: the shell then hears of no stop, and runs each
        /// effect to its end; and `on_run`: a run of a source of the shell's
        /// then posts nothing.
        /// It sets the flag the message functions read before it queues
        /// anything; a message sent before it is dropped. A second `start`
        /// keeps the callbacks of the first. It is not called concurrently
        /// with itself.
        pub fn start(
            core: *Core,
            on_event: EventFn,
            on_effect: ?EffectFn,
            on_effect_stop: ?EffectStopFn,
            on_run: ?RunFn,
            ctx: ?*anyopaque,
        ) callconv(.c) u64 {
            if (!core.started.load(.acquire)) {
                core.callbacks = .{
                    .on_event = on_event,
                    .on_effect = on_effect,
                    .on_effect_stop = on_effect_stop,
                    .on_run = on_run,
                    .ctx = ctx,
                };
                core.started.store(true, .release);
            }
            return core.host.start();
        }

        // ---- messages: queued for the core thread; they return at once ----
        //
        // Each returns the number of its message, which the event that
        // answers it names in `answers`. Before `start` each of them returns
        // 0, a number no message gets, and queues nothing: such a message is
        // dropped where it is sent.

        /// Queues the message `build` makes in the draft's arena, and
        /// returns its number. One it can't read is queued as refused, as
        /// the message `label` sent to the window `window`, null for none,
        /// with a number of its own: an edit counts in that window's form.
        fn queue(core: *Core, label: Rt.Message, window: ?u64, build: anytype, args: anytype) u64 {
            const d = core.host.draft();
            var why: []const u8 = "";
            const body = @call(.auto, build, .{ d.arena, &why } ++ args) catch |e| switch (e) {
                error.OutOfMemory => oom(),
                error.Invalid => return d.post(.{ .refuse = .{
                    .window = window,
                    .message = label,
                    .reason = .unreadable,
                    .detail = why,
                } }),
            };
            return d.post(body);
        }

        /// `window` is the id of the window the action was sent in, 0 for an
        /// action of the app sent with no window; `revision` is that of the
        /// window in the `shown` event the user acted on, which an action of
        /// the app is not checked against; and `action` is the id of the
        /// action, which says what `payload` points to: the one payload type
        /// of the action.
        pub fn send(core: *Core, window: u64, revision: u64, action: u32, payload: Shaped) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            const known: ?M.Action = if (action < count(M.Action)) @fromBackingInt(@intCast(action)) else null;
            const in: ?u64 = if (window == 0) null else window;
            return queue(core, .{ .send = known }, in, sendBody, .{ window, revision, action, payload });
        }

        fn sendBody(
            a: Allocator,
            why: *[]const u8,
            window: u64,
            revision: u64,
            action_id: u32,
            payload: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (action_id >= count(M.Action)) return cabi.invalid("the machine has no such action", why);
            const action: M.Action = @fromBackingInt(@intCast(action_id));
            return .{ .send = .{
                .window = if (window == 0) null else window,
                .action = action,
                .payload = try readPayload(a, why, action, payload),
                .revision = revision,
            } };
        }

        /// The payload of `action`, read from the C struct of its type; none
        /// for an action without a payload type, and nothing read for a
        /// payload type without fields, which a shell passes as NULL.
        fn readPayload(a: Allocator, why: *[]const u8, action: M.Action, ptr: Shaped) cabi.ReadError!M.Payload {
            switch (action) {
                inline else => |known| {
                    const T = M.PayloadOf(known);
                    if (T == void) return .none;
                    if (ptr == null and comptime !cabi.isBare(T)) return cabi.invalid("the payload is NULL", why);
                    return M.payloadOf(known, try cabi.readValue(T, a, ptr, why));
                },
            }
        }

        /// An edit of the form of the window `window`. `form` is the id of
        /// the form. It says what `fields` points to.
        pub fn edit(core: *Core, window: u64, revision: u64, form: u32, fields: Shaped) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            const known: ?M.Form = if (form < count(M.Form)) @fromBackingInt(@intCast(form)) else null;
            return queue(core, .{ .edit = known }, window, editBody, .{ window, revision, form, fields });
        }

        fn editBody(
            a: Allocator,
            why: *[]const u8,
            window: u64,
            revision: u64,
            form_id: u32,
            fields: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (form_id >= count(M.Form)) return cabi.invalid("the machine has no such form", why);
            const form: M.Form = @fromBackingInt(@intCast(form_id));
            return .{ .edit = .{
                .window = window,
                .fields = try cabi.readCase(M.Fields, a, form, fields, why),
                .revision = revision,
            } };
        }

        /// The outcome of the shell effect at `step` of the call
        /// `request_id`, as the effect callback was passed them. `effect_id`
        /// is the one it was passed too; it says what `outcome.result` points
        /// to. An unknown `effect_id`, a null `outcome`, an unknown
        /// `error_id`, or a result or data that can't be read fails the
        /// effect as `Internal`. An outcome of a step the call has left is
        /// dropped, as one of a call that ended is; one of a call whose effect
        /// an executor runs is refused as `not_available`, and one of a step
        /// the call has not reached as `unknown_request`.
        pub fn resolve(
            core: *Core,
            request_id: u64,
            step: u32,
            effect_id: u32,
            outcome: ?*const Outcome,
        ) callconv(.c) u64 {
            // A machine without effects has no call to resolve: the message is dropped.
            if (comptime !has_effects) return 0;
            if (!core.started.load(.acquire)) return 0;
            const d = core.host.draft();
            const reported = outcomeOf(d.arena, effect_id, outcome) catch oom();
            return d.post(.{ .resolve = .{ .id = request_id, .step = step, .outcome = reported } });
        }

        /// Reports progress of the shell effect at `step` of the call
        /// `request_id`, as an executor does with `Job.progress`. `effect_id`
        /// is the one the effect callback was passed; it says what `data`
        /// points to: the struct of the effect's progress type, NULL for a
        /// type without fields. An unknown `effect_id` or data that can't be
        /// read refuses the message; so does the progress of an effect the
        /// call doesn't wait for (`wrong_payload`), of one an executor runs
        /// (`not_available`) and of a step the call has not reached
        /// (`unknown_request`). Progress for a call that ended, or for a step
        /// it has left, is dropped.
        pub fn progress(core: *Core, request_id: u64, step: u32, effect_id: u32, data: Shaped) callconv(.c) u64 {
            if (comptime !has_effects) return 0;
            if (!core.started.load(.acquire)) return 0;
            return queue(core, .{ .progress = request_id }, null, progressBody, .{ request_id, step, effect_id, data });
        }

        fn progressBody(
            a: Allocator,
            why: *[]const u8,
            request_id: u64,
            step: u32,
            effect_id: u32,
            data: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (comptime !has_effects) unreachable;
            if (effect_id >= count(M.Effect)) return cabi.invalid("the machine has no such effect", why);
            const effect: M.Effect = @fromBackingInt(@intCast(effect_id));
            return .{ .progress = .{
                .id = request_id,
                .step = step,
                .data = try cabi.readCase(M.Progress, a, effect, data, why),
            } };
        }

        /// Fails the shell effect at `step` of the call `request_id` with
        /// the error `error_id`, one without data, and `cause`, NULL for
        /// none. An unknown `error_id`, an error that carries data, which
        /// `resolve` passes with its outcome, or a cause that can't be read
        /// fails it as `Internal`.
        pub fn fail(core: *Core, request_id: u64, step: u32, error_id: u32, cause: ?[*:0]const u8) callconv(.c) u64 {
            if (comptime !has_effects) return 0;
            if (!core.started.load(.acquire)) return 0;
            const d = core.host.draft();
            const failure = failureWithout(d.arena, error_id, cause) catch oom();
            return d.post(.{ .resolve = .{ .id = request_id, .step = step, .outcome = failure } });
        }

        fn failureWithout(a: Allocator, error_id: u32, cause: ?[*:0]const u8) Allocator.Error!Rt.Outcome {
            if (error_id >= count(M.Error)) return internal("failed with an unknown error id");
            const name: M.Error = @fromBackingInt(@intCast(error_id));
            if (M.dataError(name)) |with_data| switch (with_data) {
                inline else => |e| return internal(
                    "failed with " ++ @tagName(e) ++ ", which carries data: resolve it with an outcome",
                ),
            };
            var why: []const u8 = "";
            const text_of = if (cause) |c| cabi.readText(a, "the cause of the error", c, &why) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => return internal(why),
            } else "";
            return .{ .failure = .{ .name = name, .cause = text_of } };
        }

        fn internal(cause: []const u8) Rt.Outcome {
            return .{ .failure = .{ .name = .Internal, .cause = cause } };
        }

        fn outcomeOf(a: Allocator, effect_id: u32, outcome: ?*const Outcome) Allocator.Error!Rt.Outcome {
            if (effect_id >= count(M.Effect)) return internal("resolved with an unknown effect id");
            const effect: M.Effect = @fromBackingInt(@intCast(effect_id));
            const o = outcome orelse return internal("resolved without an outcome");
            var why: []const u8 = "";
            const e = o.@"error" orelse {
                const result = cabi.readCase(M.Result, a, effect, o.result, &why) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Invalid => return internal(why),
                };
                return .{ .result = result };
            };
            return .{ .failure = failureOf(a, e, &why) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => return internal(why),
            } };
        }

        fn failureOf(a: Allocator, e: *const OpError, why: *[]const u8) cabi.ReadError!Rt.OpError {
            if (e.error_id >= count(M.Error)) return cabi.invalid("resolved with an unknown error id", why);
            const name: M.Error = @fromBackingInt(@intCast(e.error_id));
            const cause = if (e.cause) |cause| try cabi.readText(a, "the cause of the error", cause, why) else "";
            const tag = M.dataError(name) orelse return .{ .name = name, .cause = cause };
            return .{ .name = name, .cause = cause, .data = try cabi.readCase(M.Failure, a, tag, e.data, why) };
        }

        pub fn cancel(core: *Core, request_id: u64) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            return core.host.cancel(request_id);
        }

        /// `kind` is the id of the notification kind. It says what `data` points to.
        pub fn notify(core: *Core, kind: u32, data: Shaped) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            const known: ?M.NotificationKind =
                if (kind < count(M.NotificationKind)) @fromBackingInt(@intCast(kind)) else null;
            return queue(core, .{ .notify = known }, null, notifyBody, .{ kind, data });
        }

        fn notifyBody(a: Allocator, why: *[]const u8, kind_id: u32, data: Shaped) cabi.ReadError!H.Message.Body {
            if (kind_id >= count(M.NotificationKind))
                return cabi.invalid("the machine declares no such notification", why);
            const kind: M.NotificationKind = @fromBackingInt(@intCast(kind_id));
            return .{ .notify = try cabi.readCase(M.Notification, a, kind, data, why) };
        }

        /// Posts a notification for the shell's run `run_id` of a source.
        /// `kind` is the id of the notification kind, one the source names,
        /// and says what `data` points to. One for a run that is off is
        /// dropped.
        pub fn post(core: *Core, run_id: u64, kind: u32, data: Shaped) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            return queue(core, .{ .post = run_id }, null, postBody, .{ run_id, kind, data });
        }

        fn postBody(
            a: Allocator,
            why: *[]const u8,
            run_id: u64,
            kind_id: u32,
            data: Shaped,
        ) cabi.ReadError!H.Message.Body {
            if (kind_id >= count(M.NotificationKind))
                return cabi.invalid("the machine declares no such notification", why);
            const kind: M.NotificationKind = @fromBackingInt(@intCast(kind_id));
            return .{ .post = .{
                .run = run_id,
                .notification = try cabi.readCase(M.Notification, a, kind, data, why),
                .by_shell = true,
            } };
        }

        /// Starts the task `task`, one its source names, for the shell's run
        /// `run_id` of a source. Nothing is heard of a task that can't start now.
        pub fn post_task(core: *Core, run_id: u64, task: u32) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            return queue(core, .{ .post_task = run_id }, null, postTaskBody, .{ run_id, task });
        }

        fn postTaskBody(_: Allocator, why: *[]const u8, run_id: u64, task_id: u32) cabi.ReadError!H.Message.Body {
            if (task_id >= count(M.Task)) return cabi.invalid("the machine has no such task", why);
            return .{ .post_task = .{ .run = run_id, .task = @fromBackingInt(@intCast(task_id)), .by_shell = true } };
        }

        /// The shell's run `run_id` of a source ended by itself, with
        /// `error`, NULL for none. An error the core can't read ends it with
        /// `Internal`.
        pub fn end_run(core: *Core, run_id: u64, err: ?*const OpError) callconv(.c) u64 {
            if (!core.started.load(.acquire)) return 0;
            const d = core.host.draft();
            var why: []const u8 = "";
            const ended: ?Rt.OpError = if (err) |e| failureOf(d.arena, e, &why) catch |x| switch (x) {
                error.OutOfMemory => oom(),
                error.Invalid => .{ .name = .Internal, .cause = why },
            } else null;
            return d.post(.{ .end_run = .{ .run = run_id, .@"error" = ended } });
        }

        // ---- queries: answered by the core thread; not from inside a callback ----

        /// A range of a long list of the window `window`, the caller's until
        /// it calls `release_range`. `list` is the id of the list. It says
        /// what the items are; the list is that of the open view of the
        /// window nearest its top that has it. Null if the window is not
        /// open, the revision is stale, no open view of the window has such
        /// a list, it is called from inside a callback or before `start`.
        pub fn slice(core: *Core, window: u64, revision: u64, list: u32, offset: u32, limit: u32) callconv(.c) ?*Range {
            if (!core.started.load(.acquire)) return null;
            if (list >= count(M.List)) return null;
            const which: M.List = @fromBackingInt(@intCast(list));
            return trySlice(core, window, revision, which, offset, limit) catch |e| switch (e) {
                error.OutOfMemory => oom(),
                error.WouldDeadlock => return null,
            };
        }

        fn trySlice(
            core: *Core,
            window: u64,
            revision: u64,
            list: M.List,
            offset: u32,
            limit: u32,
        ) (Allocator.Error || H.SliceError)!?*Range {
            const owned = try OwnedRange.create(core.gpa);
            errdefer OwnedRange.release(&owned.value);
            const a = owned.allocator();
            const range = try core.host.slice(a, window, list, offset, limit, revision) orelse {
                OwnedRange.release(&owned.value);
                return null;
            };
            owned.value = .{
                .list = @backingInt(list),
                .items = try cabi.writeItems(M.Item, a, list, range.items),
                .items_len = range.items.len,
            };
            return &owned.value;
        }

        // ---- recording ----

        /// Records the session: `on_line` is called with each line of its
        /// log, on the core thread, with `ctx`; the first line, which names
        /// the machine and the project's `build`, and holds the settings,
        /// with the message of `start`.
        /// It is called before `start`, from the thread that calls `start`,
        /// and ignored after it, as a second `record` is: a log replays a
        /// session from its start. No message reaches the runtime before
        /// `start`, which queues the first, so the core thread sees the
        /// recorder it sets.
        pub fn record(core: *Core, on_line: LineFn, ctx: ?*anyopaque) callconv(.c) void {
            if (core.started.load(.acquire) or core.recording != null) return;
            core.recording = .{ .on_line = on_line, .ctx = ctx, .lines = .init(core.gpa), .log = undefined };
            const r = &core.recording.?;
            r.log = .init(&r.lines.writer, core.settings, project_build);
            core.runtime.recorder = .{ .ptr = core, .heard = heard, .led = led };
        }

        /// The runtime's recorder, on the core thread.
        fn heard(ptr: *anyopaque, input: Rt.Input) void {
            const core: *Core = @ptrCast(@alignCast(ptr));
            const log = core.recording.?.log.recorder();
            log.heard(log.ptr, input);
        }

        /// Hands the shell the lines the message ended: its own, and the
        /// first line with the first message.
        fn led(ptr: *anyopaque, to: Rt.Led) void {
            const core: *Core = @ptrCast(@alignCast(ptr));
            const r = &core.recording.?;
            const log = r.log.recorder();
            log.led(log.ptr, to);
            // The log writes into memory: it fails only when memory runs out.
            if (r.log.failed) oom();
            var lines = r.lines.written();
            while (std.mem.indexOfScalar(u8, lines, '\n')) |end| {
                lines[end] = 0;
                r.on_line(r.ctx, lines[0..end :0].ptr, end);
                lines = lines[end + 1 ..];
            }
            r.lines.clearRetainingCapacity();
        }

        pub const release_event = releaseEvent;
        pub const release_effect = releaseEffect;
        pub const release_run = releaseRun;
        pub const release_range = releaseRange;

        // ---- callbacks, on the core thread ----

        fn onEvent(ctx: ?*anyopaque, event: Rt.Event, answers: H.Answers) void {
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            if (!core.started.load(.acquire)) return;
            const cb = core.callbacks;
            cb.on_event(cb.ctx, writeEvent(M, core.gpa, event, answers) catch oom());
        }

        fn onEffect(ctx: ?*anyopaque, request: *const Rt.Request) void {
            if (comptime !has_effects) unreachable;
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            const on_effect = if (core.started.load(.acquire)) core.callbacks.on_effect else null;
            const run = on_effect orelse {
                _ = core.host.resolve(request.call.id, request.step, .{ .failure = .{
                    .name = .Internal,
                    .cause = "no executor and no shell runs this effect",
                } });
                return;
            };
            run(core.callbacks.ctx, writeEffect(core.gpa, request) catch oom());
        }

        /// Only for an effect `on_effect` was handed: one the core failed
        /// itself, without a shell that runs it, is not the shell's to stop.
        fn onEffectStop(ctx: ?*anyopaque, request_id: u64, step: u32) void {
            if (comptime !has_effects) unreachable;
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            if (!core.started.load(.acquire) or core.callbacks.on_effect == null) return;
            const on_effect_stop = core.callbacks.on_effect_stop orelse return;
            on_effect_stop(core.callbacks.ctx, request_id, step);
        }

        fn onRun(ctx: ?*anyopaque, switched: Rt.Switched) void {
            if (comptime count(M.Source) == 0) unreachable;
            const core: *Core = @ptrCast(@alignCast(ctx.?));
            if (!core.started.load(.acquire)) return;
            const on_run = core.callbacks.on_run orelse return;
            on_run(core.callbacks.ctx, writeRun(core.gpa, switched) catch oom());
        }

        /// The run `switched` turned on or off, in an allocation of its own.
        fn writeRun(gpa: Allocator, switched: Rt.Switched) Allocator.Error!*const Run {
            const owned = try OwnedRun.create(gpa);
            errdefer OwnedRun.release(&owned.value);
            const r = switch (switched) {
                inline else => |r| r,
            };
            owned.value = .{
                .run_id = r.id,
                .window = r.window orelse 0,
                .source_id = @backingInt(r.source),
                .on = @intFromBool(switched == .on),
                .request = try cabi.writeCase(owned.allocator(), r.request),
            };
            return &owned.value;
        }

        /// The effect `request` waits for, in an allocation of its own.
        fn writeEffect(gpa: Allocator, request: *const Rt.Request) Allocator.Error!*const Effect {
            const owned = try OwnedEffect.create(gpa);
            errdefer OwnedEffect.release(&owned.value);
            const a = owned.allocator();
            const effect = request.effect.?;
            owned.value = .{
                .request_id = request.call.id,
                .window = if (request.call.window) |w| w.id else 0,
                .step = request.step,
                .effect_id = @backingInt(std.meta.activeTag(effect)),
                .payload = try cabi.writeCase(a, effect),
                .subject = if (request.subject) |s| try cabi.writeValue(a, s) else null,
            };
            return &owned.value;
        }
    };
}

fn oom() noreturn {
    @panic("the core ran out of memory");
}

/// The functions `exportAll` exports, without the prefix.
pub const function_names = [_][]const u8{
    "create",        "destroy", "start",  "send",          "edit",           "progress",
    "resolve",       "fail",    "cancel", "notify",        "post",           "post_task",
    "end_run",       "slice",   "record", "release_event", "release_effect", "release_run",
    "release_range",
};

/// Exports the ABI of `Project` as `<prefix>_create`, `<prefix>_destroy`,
/// `<prefix>_start`, `<prefix>_send`, `<prefix>_edit`, `<prefix>_progress`,
/// `<prefix>_resolve`, `<prefix>_fail`, `<prefix>_cancel`, `<prefix>_notify`, `<prefix>_post`,
/// `<prefix>_post_task`, `<prefix>_end_run`, `<prefix>_slice`, `<prefix>_record`,
/// `<prefix>_release_event`, `<prefix>_release_effect`, `<prefix>_release_run` and
/// `<prefix>_release_range`.
pub fn exportAll(comptime Project: type, comptime prefix: []const u8) void {
    const F = Abi(Project);
    inline for (function_names) |name| {
        @export(&@field(F, name), .{ .name = prefix ++ "_" ++ name });
    }
}
