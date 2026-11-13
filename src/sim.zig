//! Simulation testing for a UI machine.
//!
//! A `Simulator` drives a `Runtime` with random messages: user actions with
//! generated payloads, form edits, results and failures of requests in any
//! order, progress, cancelling, tasks and changes from outside. It acts as the
//! host: it runs the requests the runtime hands out through the project's
//! `World` and keeps some of them in flight. After every message it checks
//! invariants:
//!
//! - generic ones that hold for every machine (`Simulator.generic`), among
//!   them that what the app core builds matches the machine's schemas: the
//!   simulator turns on the runtime's `check_app`, whatever the build mode,
//!   so a view model, a list item or a subject that doesn't match fails the
//!   machine,
//! - the machine file's own `invariants`,
//! - and those of the project's `World.check`, which may compare the core with
//!   the fake world.
//!
//! Everything is driven by one seed, and the core is deterministic. A
//! `Violation` therefore names the seed and the messages that led to it, and
//! running that seed again reproduces it. Each message is also kept as a step
//! that can be replayed without the seed, so `shrink` can drop the steps that
//! don't matter and report a short sequence that still violates.
//!
//!     if (try sim.simulate(gpa, &maker, 7, 300)) |found| {
//!         const short = try sim.shrink(gpa, &maker, found, 400);
//!         defer short.deinit();
//!         std.debug.print("{f}\n", .{short});
//!     }

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const m = @import("machine.zig");
const json = @import("json.zig");
const load = @import("load.zig");
const rt_mod = @import("runtime.zig");
const Runtime = rt_mod.Runtime;
const Request = rt_mod.Request;
const Outcome = rt_mod.Outcome;
const OpError = rt_mod.OpError;
const Shown = rt_mod.Shown;
const Event = rt_mod.Event;

/// Errors of the simulator's public functions: those of the runtime. A
/// violation is not an error; it is returned.
pub const Error = rt_mod.Error;
const Err = Error || error{Violation};

/// A held request, named by its operation and its place among the requests
/// held for that operation, oldest first. Unlike an id, it still means
/// something after earlier steps are dropped.
pub const Ref = struct {
    op: m.Index,
    k: usize,
};

/// A message a correct shell would not send.
pub const Misuse = enum {
    /// An action of the view that is not available now.
    unavailable,
    /// An available action, sent for an older revision.
    stale,
    /// An available action with a payload its schema doesn't allow.
    payload,
};

/// One message in a form that can be replayed.
pub const Step = union(enum) {
    start,
    send: struct { action: []const u8, payload: Value },
    edit: struct { form: []const u8, fields: Value },
    misuse: struct { kind: Misuse, action: []const u8, payload: Value },
    finish: Ref,
    fail: struct { ref: Ref, error_name: []const u8 },
    progress: struct { ref: Ref, percent: u8 },
    cancel: Ref,
    task: m.Index,
    /// A change from outside. The seed drives the project's `disturb`, so a
    /// replayed change may differ from the recorded one when the world does.
    notify: u64,
};

/// A step with the decisions made while it ran: for each request the runtime
/// handed out, whether it stayed in flight.
pub const Recorded = struct {
    step: Step,
    defers: []const bool = &.{},
};

/// An invariant did not hold. `log` lists the messages sent so far, the last
/// one last; `steps` holds them as replayable steps.
pub const Violation = struct {
    arena: ArenaAllocator,
    seed: u64,
    problem: []const u8,
    log: []const []const u8,
    steps: []const Recorded,

    pub fn deinit(v: Violation) void {
        v.arena.deinit();
    }

    pub fn format(v: Violation, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("seed {d}, message {d}: {s}\n  last messages:", .{ v.seed, v.log.len, v.problem });
        for (v.log[v.log.len -| 12..]) |line| try w.print("\n  {s}", .{line});
    }
};

/// The problems a check found.
pub const Problems = struct {
    arena: Allocator,
    list: std.ArrayList([]const u8) = .empty,

    pub fn add(p: *Problems, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try p.list.append(p.arena, try p.arena.print(fmt, args));
    }
};

/// A change of the world outside the app, as the core is notified of it.
pub const Change = struct {
    kind: []const u8,
    data: Value = .null,
};

/// What the simulator needs to know about a project: its executor, the values
/// a user could pick, how the world changes from outside, and the project's
/// own invariants. Build one with `World.of(&impl)`; every hook the
/// implementation doesn't declare has a default. A hook error other than
/// `OutOfMemory` is a violation, except in `execute`, where it is the error
/// `Internal` of the request.
pub const World = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        execute: *const fn (Allocator, *anyopaque, *const Request) anyerror!Outcome,
        candidates: *const fn (Allocator, *anyopaque, []const u8, *const Shown) anyerror!?[]const Value,
        disturb: *const fn (Allocator, *anyopaque, std.Random) anyerror!?Change,
        fail: *const fn (Allocator, *anyopaque, *const Request, []const u8) anyerror!OpError,
        check: *const fn (*anyopaque, *const Simulator, *const Shown, *Problems) anyerror!void,
    };

    /// Wraps a pointer to an implementation. It may declare any of:
    /// - `execute(arena, request) !Outcome`: the executor. It runs when the
    ///   request finishes, which may be many messages after it was made.
    ///   Default: the result `{}`.
    /// - `candidates(arena, name, shown) !?[]const Value`: the values a user could pick
    ///   for the payload or form field `name`, e.g. the changed paths for "path". Empty if
    ///   there are none right now (the action is then skipped); null if the name means
    ///   nothing special (the simulator then makes a value up from the schema). Default: null.
    /// - `disturb(arena, random) !?Change`: changes the world outside the app and returns
    ///   what to notify the core with. Default: null.
    /// - `fail(arena, request, error_name) !OpError`: the error an executor would report
    ///   for `request`, with the data it carries. Default: the name, with the cause "simulated".
    /// - `check(sim, shown, problems) !void`: the project's invariants. `sim.quiet()` is
    ///   true when no request is in flight.
    pub fn of(impl: anytype) World {
        const T = @typeInfo(@TypeOf(impl)).pointer.child;
        const Wrap = struct {
            fn self(p: *anyopaque) *T {
                return @ptrCast(@alignCast(p));
            }
            fn execute(a: Allocator, p: *anyopaque, request: *const Request) anyerror!Outcome {
                return if (@hasDecl(T, "execute")) self(p).execute(a, request) else .{ .result = json.emptyObject() };
            }
            fn candidates(a: Allocator, p: *anyopaque, name: []const u8, shown: *const Shown) anyerror!?[]const Value {
                return if (@hasDecl(T, "candidates")) self(p).candidates(a, name, shown) else null;
            }
            fn disturb(a: Allocator, p: *anyopaque, random: std.Random) anyerror!?Change {
                return if (@hasDecl(T, "disturb")) self(p).disturb(a, random) else null;
            }
            fn fail(a: Allocator, p: *anyopaque, request: *const Request, error_name: []const u8) anyerror!OpError {
                if (@hasDecl(T, "fail")) return self(p).fail(a, request, error_name);
                return .{ .name = error_name, .cause = "simulated" };
            }
            fn check(p: *anyopaque, sim: *const Simulator, shown: *const Shown, problems: *Problems) anyerror!void {
                if (@hasDecl(T, "check")) return self(p).check(sim, shown, problems);
            }
            const vtable: VTable = .{
                .execute = execute,
                .candidates = candidates,
                .disturb = disturb,
                .fail = fail,
                .check = check,
            };
        };
        return .{ .ptr = impl, .vtable = &Wrap.vtable };
    }
};

pub const Options = struct {
    /// How likely a request stays in flight instead of finishing at once.
    keepsInFlightchance: f64 = 0.4,
};

/// A request in flight that the simulator finishes, fails or cancels later.
const Held = struct {
    arena: ArenaAllocator,
    request: Request,
};

/// A form value longer than a field usually takes.
const long_text: Value = .{ .string = "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" };

const Choice = enum { send, edit, misuse, finish, fail, progress, cancel, task, notify };

pub const Simulator = struct {
    gpa: Allocator,
    rt: *Runtime,
    machine: *const m.Machine,
    world: World,
    seed: u64,
    options: Options,
    prng: std.Random.DefaultPrng,
    /// `{"$defs": …}`: the root that `$ref`s in payload schemas resolve against.
    doc: Value,
    doc_arena: ArenaAllocator,
    /// Holds the log, the steps and the trace. A violation takes it over.
    record: ArenaAllocator,
    /// Holds the values of the message being chosen and run.
    scratch: ArenaAllocator,
    /// The requests in flight, oldest first.
    held: std.ArrayList(*Held) = .empty,
    /// The messages sent so far.
    log: std.ArrayList([]const u8) = .empty,
    /// The same messages as replayable steps.
    steps: std.ArrayList(Recorded) = .empty,
    /// What each message led to; two runs of one seed must agree on it.
    trace: std.ArrayList([]const u8) = .empty,
    /// The session ended with `quit`.
    finished: bool = false,
    /// The deferral decisions of the step that runs.
    defers: std.ArrayList(bool) = .empty,
    /// The recorded decisions, while replaying a step.
    replaying: ?[]const bool = null,
    problem: []const u8 = "",

    /// A simulator for a runtime that has not been started. `rt` and what
    /// `world` points to must outlive it. It turns on `rt.options.check_app`.
    pub fn init(gpa: Allocator, rt: *Runtime, world: World, seed: u64, options: Options) Allocator.Error!Simulator {
        rt.options.check_app = true;
        var doc_arena: ArenaAllocator = .init(gpa);
        errdefer doc_arena.deinit();
        const a = doc_arena.allocator();
        const defs = std.json.parseFromSliceLeaky(Value, a, rt.machine.defs, .{}) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => json.emptyObject(), // the loader wrote it, so it parses
        };
        var doc: ObjectMap = .empty;
        try doc.put(a, "$defs", defs);
        return .{
            .gpa = gpa,
            .rt = rt,
            .machine = rt.machine,
            .world = world,
            .seed = seed,
            .options = options,
            .prng = .init(seed),
            .doc = .{ .object = doc },
            .doc_arena = doc_arena,
            .record = .init(gpa),
            .scratch = .init(gpa),
        };
    }

    pub fn deinit(sim: *Simulator) void {
        for (sim.held.items) |h| sim.freeHeld(h);
        sim.held.deinit(sim.gpa);
        sim.doc_arena.deinit();
        sim.record.deinit();
        sim.scratch.deinit();
        sim.* = undefined;
    }

    // ---- running ----

    /// Starts the session, sends up to `steps` random messages and lets every
    /// request finish. Returns the violation, if an invariant did not hold;
    /// the simulator can then only be destroyed.
    pub fn run(sim: *Simulator, steps: usize) Error!?Violation {
        sim.runInner(steps) catch |e| switch (e) {
            error.Violation => return sim.takeViolation(),
            else => |other| return other,
        };
        return null;
    }

    /// Runs recorded steps, skipping those that no longer apply (e.g. the
    /// action is not available or the request is not held), then lets every
    /// request finish.
    pub fn replay(sim: *Simulator, steps: []const Recorded) Error!?Violation {
        sim.replayInner(steps) catch |e| switch (e) {
            error.Violation => return sim.takeViolation(),
            else => |other| return other,
        };
        return null;
    }

    /// True when no request is in flight.
    pub fn quiet(sim: *const Simulator) bool {
        return sim.held.items.len == 0 and sim.rt.pending == null and sim.rt.background.count() == 0;
    }

    fn runInner(sim: *Simulator, steps: usize) Err!void {
        _ = try sim.runStep(.start);
        for (0..steps) |_| {
            if (sim.finished) break;
            _ = sim.scratch.reset(.retain_capacity);
            var left = try sim.weights();
            while (true) {
                var total: u32 = 0;
                for (left) |w| total += w;
                if (total == 0) break;
                var point = sim.random().uintLessThan(u32, total);
                const index = for (left, 0..) |w, i| {
                    if (point < w) break i;
                    point -= w;
                } else unreachable;
                if (try sim.pick(@fromBackingInt(@intCast(index)))) break;
                left[index] = 0; // nothing to do of that kind right now
            }
        }
        try sim.settle();
    }

    fn replayInner(sim: *Simulator, steps: []const Recorded) Err!void {
        for (steps) |recorded| {
            if (sim.finished) break;
            _ = sim.scratch.reset(.retain_capacity);
            sim.replaying = recorded.defers;
            _ = try sim.runStep(recorded.step);
        }
        sim.replaying = &.{}; // settling defers nothing
        try sim.settle();
    }

    /// Lets every request in flight finish. Afterwards nothing may be running.
    fn settle(sim: *Simulator) Err!void {
        for (0..1000) |_| {
            if (sim.held.items.len == 0 or sim.finished) break;
            _ = sim.scratch.reset(.retain_capacity);
            _ = try sim.finish(sim.refOf(0));
        }
        if (sim.finished) return;
        const shown = try sim.shownNow();
        if (shown == null or shown.?.running.len != 0 or shown.?.busy != null) {
            const count = if (shown) |s| s.running.len else 0;
            return sim.violate("requests still in flight after every executor answered: {d}", .{count});
        }
    }

    fn random(sim: *Simulator) std.Random {
        return sim.prng.random();
    }

    fn choose(sim: *Simulator, comptime T: type, items: []const T) T {
        return items[sim.random().uintLessThan(usize, items.len)];
    }

    fn weights(sim: *Simulator) Err![@typeInfo(Choice).@"enum".field_names.len]u32 {
        const held: u32 = @intFromBool(sim.held.items.len != 0);
        const in_flight: u32 = @intFromBool((try sim.flying()).len != 0);
        var out: [@typeInfo(Choice).@"enum".field_names.len]u32 = undefined;
        for (&out, 0..) |*w, i| w.* = switch (@as(Choice, @fromBackingInt(@intCast(i)))) {
            .send => 10,
            .edit => 4,
            .misuse => 1,
            .finish => 6 * held,
            .fail => 2 * held,
            .progress => in_flight,
            .cancel => in_flight,
            .task => @intFromBool(sim.machine.tasks.len != 0),
            .notify => 2,
        };
        return out;
    }

    /// Chooses a message of one kind and sends it. False if there is none to send now.
    fn pick(sim: *Simulator, choice: Choice) Err!bool {
        const r = sim.random();
        switch (choice) {
            .send => return sim.pickSend(),
            .edit => return sim.pickEdit(),
            .misuse => return sim.pickMisuse(),
            .finish => return sim.finish(sim.refOf(r.uintLessThan(usize, sim.held.items.len))),
            .fail => return sim.pickFail(r.uintLessThan(usize, sim.held.items.len)),
            .progress => {
                const index = sim.choose(usize, try sim.flying());
                return sim.progress(sim.refOf(index), r.uintLessThan(u8, 100));
            },
            .cancel => {
                var cancellable: std.ArrayList(usize) = .empty;
                for (try sim.flying()) |i| {
                    if (sim.held.items[i].request.cancellable) try cancellable.append(sim.scratch.allocator(), i);
                }
                if (cancellable.items.len == 0) return false;
                return sim.cancel(sim.refOf(sim.choose(usize, cancellable.items)));
            },
            .task => return sim.task(r.uintLessThan(m.Index, @intCast(sim.machine.tasks.len))),
            .notify => return sim.notify(r.int(u32)),
        }
    }

    /// The places in `held` of the requests the runtime still waits for. A
    /// concurrent request that a newer one replaced is held but not in flight.
    fn flying(sim: *Simulator) Allocator.Error![]const usize {
        var out: std.ArrayList(usize) = .empty;
        for (sim.held.items, 0..) |h, i| {
            if (sim.inFlight(h.request.call.id)) try out.append(sim.scratch.allocator(), i);
        }
        return out.items;
    }

    fn inFlight(sim: *const Simulator, id: u64) bool {
        if (sim.rt.background.contains(id)) return true;
        return if (sim.rt.pending) |p| p.request.call.id == id else false;
    }

    fn isHeld(sim: *const Simulator, id: u64) bool {
        for (sim.held.items) |h| if (h.request.call.id == id) return true;
        return false;
    }

    /// How a step names the request at `index` in `held`.
    fn refOf(sim: *const Simulator, index: usize) Ref {
        const op = sim.held.items[index].request.call.op;
        var k: usize = 0;
        for (sim.held.items[0..index]) |h| k += @intFromBool(h.request.call.op == op);
        return .{ .op = op, .k = k };
    }

    /// The place in `held` of the request a step names, if it is held.
    fn heldIndex(sim: *const Simulator, ref: Ref) ?usize {
        var k: usize = 0;
        for (sim.held.items, 0..) |h, i| {
            if (h.request.call.op != ref.op) continue;
            if (k == ref.k) return i;
            k += 1;
        }
        return null;
    }

    /// A step is about to run: keep it, and collect its deferral decisions.
    fn begin(sim: *Simulator, step: Step) Allocator.Error!void {
        const a = sim.record.allocator();
        sim.defers = .empty;
        try sim.steps.append(a, .{ .step = try cloneStep(a, step) });
    }

    /// Whether the request that was just handed out stays in flight.
    fn keepsInFlight(sim: *Simulator) Allocator.Error!bool {
        const held = if (sim.replaying) |recorded| blk: {
            if (recorded.len == 0) break :blk false;
            sim.replaying = recorded[1..];
            break :blk recorded[0];
        } else sim.random().float(f64) < sim.options.keepsInFlightchance;
        try sim.defers.append(sim.record.allocator(), held);
        sim.steps.items[sim.steps.items.len - 1].defers = sim.defers.items;
        return held;
    }

    // ---- the host ----

    /// Runs the requests the runtime hands out until it waits for none that
    /// the simulator doesn't hold.
    fn drive(sim: *Simulator, first: Event) Err!Event {
        var ev = first;
        while (true) {
            // Resolving a request invalidates the list, so the requests are copied first.
            var started: std.ArrayList(*Held) = .empty;
            errdefer for (started.items) |h| sim.freeHeld(h);
            for (try sim.rt.takeStarted()) |r| {
                const h = try sim.hold(r);
                started.append(sim.scratch.allocator(), h) catch |e| {
                    sim.freeHeld(h);
                    return e;
                };
            }
            const any = started.items.len != 0;
            while (started.items.len != 0) {
                const out = try sim.runRequest(started.orderedRemove(0));
                if (ev != .requested) ev = out orelse try sim.rt.refresh();
            }
            if (ev == .requested and !sim.isHeld(ev.requested.call.id)) {
                const background = ev.requested.background();
                if (try sim.runRequest(try sim.hold(ev.requested))) |out| {
                    ev = out;
                } else if (background) {
                    ev = try sim.rt.refresh();
                }
            } else if (!any) return ev;
        }
    }

    /// Runs one request: it stays in flight, or the executor answers at once.
    /// Returns the runtime's event, or null if the request is held. Takes `h`.
    fn runRequest(sim: *Simulator, h: *Held) Err!?Event {
        const held = sim.keepsInFlight() catch |e| {
            sim.freeHeld(h);
            return e;
        };
        if (held) {
            sim.held.append(sim.gpa, h) catch |e| {
                sim.freeHeld(h);
                return e;
            };
            return null;
        }
        defer sim.freeHeld(h);
        const ev = try sim.rt.resolve(h.request.call.id, try sim.execute(h));
        return ev;
    }

    fn execute(sim: *Simulator, h: *Held) Allocator.Error!Outcome {
        const a = h.arena.allocator();
        return sim.world.vtable.execute(a, sim.world.ptr, &h.request) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return .{ .failure = .{ .name = "Internal", .cause = try a.print("{t}", .{e}) } };
        };
    }

    /// A copy of `r`, which the runtime frees when the request ends.
    fn hold(sim: *Simulator, r: *const Request) Allocator.Error!*Held {
        const h = try sim.gpa.create(Held);
        h.arena = .init(sim.gpa);
        errdefer sim.freeHeld(h);
        const a = h.arena.allocator();
        const stack = try a.alloc([]const u8, r.call.stack.len);
        for (stack, r.call.stack) |*to, from| to.* = try a.dupe(u8, from);
        h.request = .{
            .call = .{
                .op = r.call.op,
                .op_name = try a.dupe(u8, r.call.op_name),
                .action = if (r.call.action) |s| try a.dupe(u8, s) else null,
                .payload = try json.clone(a, r.call.payload),
                .params = try json.clone(a, r.call.params),
                .view = if (r.call.view) |s| try a.dupe(u8, s) else null,
                .stack = stack,
                .task = if (r.call.task) |s| try a.dupe(u8, s) else null,
                .mode = r.call.mode,
                .id = r.call.id,
            },
            .payload = try json.clone(a, r.payload),
            .cancellable = r.cancellable,
            .subject = try json.clone(a, r.subject),
        };
        return h;
    }

    fn freeHeld(sim: *Simulator, h: *Held) void {
        h.arena.deinit();
        sim.gpa.destroy(h);
    }

    // ---- choosing messages ----

    fn pickSend(sim: *Simulator) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        const view = sim.rt.top().?.view;
        var actions: std.ArrayList([]const u8) = .empty;
        for (shown.actions) |name| {
            if (findAction(sim.machine, view, name).?.do != .quit) try actions.append(a, name);
        }
        sim.shuffle(actions.items);
        for (actions.items[0..@min(5, actions.items.len)]) |name| {
            const schema = try sim.payloadSchema(findAction(sim.machine, view, name).?);
            const payload = sim.value(schema, "", shown) catch |e| switch (e) {
                error.NoValue => continue,
                else => |other| return other,
            };
            return sim.send(name, payload);
        }
        return false;
    }

    fn pickEdit(sim: *Simulator) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        var forms: std.ArrayList([]const u8) = .empty;
        for (0..sim.rt.depth()) |i| {
            if (sim.machine.views[sim.rt.frameAt(i).view].form) |f| try forms.append(a, sim.machine.form_names[f]);
        }
        if (forms.items.len == 0) return false;
        const form = sim.choose([]const u8, forms.items);
        const index = for (sim.machine.form_names, 0..) |name, i| {
            if (eql(name, form)) break i;
        } else unreachable;
        const schema = rt_mod.objectSchema(a, sim.doc, sim.machine.form_fields[index]) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return false, // the loader wrote it, so it parses
        };
        const props = schema.object.get("properties") orelse return false;
        if (props != .object or props.object.count() == 0) return false;
        const at = sim.random().uintLessThan(usize, props.object.count());
        const field = props.object.keys()[at];
        const field_schema = props.object.values()[at];
        // Text a validator may refuse for a string, otherwise a value of the field's schema.
        const texts = [_]Value{ .{ .string = "" }, .{ .string = "topic" }, .{ .string = "two words" }, long_text };
        const picks = try sim.candidates(field, shown) orelse if (sim.isText(field_schema))
            &texts
        else
            try a.dupe(Value, &.{sim.value(field_schema, field, shown) catch |e| switch (e) {
                error.NoValue => return false,
                else => |err| return err,
            }});
        if (picks.len == 0) return false;
        var fields: ObjectMap = .empty;
        try fields.put(a, field, sim.choose(Value, picks));
        return sim.edit(form, .{ .object = fields });
    }

    /// Messages a correct shell would not send. They must be rejected and change nothing.
    fn pickMisuse(sim: *Simulator) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        const view = sim.rt.top().?.view;
        var unavailable: std.ArrayList([]const u8) = .empty;
        for (try actionNames(a, sim.machine, view)) |name| {
            if (!contains(shown.actions, name)) try unavailable.append(a, name);
        }
        var kinds: std.ArrayList(Misuse) = .empty;
        if (unavailable.items.len != 0) try kinds.append(a, .unavailable);
        if (shown.actions.len != 0) try kinds.appendSlice(a, &.{ .stale, .payload });
        if (kinds.items.len == 0) return false;
        switch (sim.choose(Misuse, kinds.items)) {
            .unavailable => {
                return sim.misuse(.unavailable, sim.choose([]const u8, unavailable.items), json.emptyObject());
            },
            .stale => return sim.misuse(.stale, sim.choose([]const u8, shown.actions), json.emptyObject()),
            .payload => {
                const name = sim.choose([]const u8, shown.actions);
                const schema = try sim.payloadSchema(findAction(sim.machine, view, name).?);
                const additional = schema.object.get("additionalProperties");
                if (additional == null or additional.? != .bool or additional.?.bool) return false;
                var payload: ObjectMap = .empty;
                try payload.put(a, "not a field", .{ .integer = 1 });
                return sim.misuse(.payload, name, .{ .object = payload });
            },
        }
    }

    fn pickFail(sim: *Simulator, index: usize) Err!bool {
        const a = sim.scratch.allocator();
        const op = sim.held.items[index].request.call.op;
        var names: std.ArrayList([]const u8) = .empty;
        for ([_][]const m.ErrorRoute{ sim.machine.operations[op].errors, sim.machine.errors }) |routes| {
            for (routes) |route| {
                const name = route.error_name orelse continue;
                if (eql(name, "Form.Invalid") or eql(name, "Cancelled") or contains(names.items, name)) continue;
                try names.append(a, name);
            }
        }
        try names.append(a, "Sim.Unknown");
        return sim.fail(sim.refOf(index), sim.choose([]const u8, names.items));
    }

    // ---- running steps (each returns false if it doesn't apply now) ----

    fn runStep(sim: *Simulator, step: Step) Err!bool {
        return switch (step) {
            .start => sim.start(),
            .send => |s| sim.send(s.action, s.payload),
            .edit => |s| sim.edit(s.form, s.fields),
            .misuse => |s| sim.misuse(s.kind, s.action, s.payload),
            .finish => |ref| sim.finish(ref),
            .fail => |s| sim.fail(s.ref, s.error_name),
            .progress => |s| sim.progress(s.ref, s.percent),
            .cancel => |ref| sim.cancel(ref),
            .task => |index| sim.task(index),
            .notify => |seed| sim.notify(seed),
        };
    }

    fn start(sim: *Simulator) Err!bool {
        try sim.begin(.start);
        try sim.did("start", try sim.drive(try sim.rt.start()), true);
        return true;
    }

    fn send(sim: *Simulator, action: []const u8, payload: Value) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        if (!contains(shown.actions, action)) return false;
        try sim.begin(.{ .send = .{ .action = action, .payload = payload } });
        const ev = try sim.drive(try sim.rt.send(action, payload, shown.revision));
        const reason = if (ev == .rejected) try a.dupe(u8, ev.rejected.reason) else null;
        try sim.did(try a.print("send {s} {f}", .{ action, std.json.fmt(payload, .{}) }), ev, true);
        if (reason) |why|
            return sim.violate("{s} was available in {s} but rejected: {s}", .{ action, shown.view, why });
        return true;
    }

    fn edit(sim: *Simulator, form: []const u8, fields: Value) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        const open = for (0..sim.rt.depth()) |i| {
            const f = sim.machine.views[sim.rt.frameAt(i).view].form orelse continue;
            if (eql(sim.machine.form_names[f], form)) break true;
        } else false;
        if (!open) return false;
        try sim.begin(.{ .edit = .{ .form = form, .fields = fields } });
        const ev = try sim.rt.edit(form, fields, shown.revision);
        const reason = if (ev == .rejected) try a.dupe(u8, ev.rejected.reason) else null;
        try sim.did(try a.print("edit {s} {f}", .{ form, std.json.fmt(fields, .{}) }), ev, true);
        if (reason) |why| return sim.violate("an edit of the open form {s} was rejected: {s}", .{ form, why });
        return true;
    }

    fn misuse(sim: *Simulator, kind: Misuse, action: []const u8, payload: Value) Err!bool {
        const a = sim.scratch.allocator();
        const shown = try sim.shownNow() orelse return false;
        if (findAction(sim.machine, sim.rt.top().?.view, action) == null) return false;
        if (contains(shown.actions, action) == (kind == .unavailable)) return false;
        try sim.begin(.{ .misuse = .{ .kind = kind, .action = action, .payload = payload } });
        const revision = shown.revision - @intFromBool(kind == .stale);
        const ev = try sim.drive(try sim.rt.send(action, payload, revision));
        const was_rejected = ev == .rejected;
        try sim.did(try a.print("misuse ({t})", .{kind}), ev, false);
        if (!was_rejected) return sim.violate("a {t} message was not rejected", .{kind});
        const after = try sim.shownNow();
        if (after == null or !shownEql(after.?, shown))
            return sim.violate("a rejected {t} message changed what is shown", .{kind});
        try sim.check(after);
        return true;
    }

    fn finish(sim: *Simulator, ref: Ref) Err!bool {
        const a = sim.scratch.allocator();
        const index = sim.heldIndex(ref) orelse return false;
        try sim.begin(.{ .finish = ref });
        const h = sim.held.orderedRemove(index);
        defer sim.freeHeld(h);
        const outcome = try sim.execute(h);
        const call = &h.request.call;
        const what = switch (outcome) {
            .result => try a.print("finish {s} #{d}", .{ call.op_name, call.id }),
            .failure => |e| try a.print("finish {s} #{d} with {s}", .{ call.op_name, call.id, e.name }),
        };
        try sim.did(what, try sim.drive(try sim.rt.resolve(h.request.call.id, outcome)), true);
        return true;
    }

    fn fail(sim: *Simulator, ref: Ref, error_name: []const u8) Err!bool {
        const a = sim.scratch.allocator();
        const index = sim.heldIndex(ref) orelse return false;
        try sim.begin(.{ .fail = .{ .ref = ref, .error_name = error_name } });
        const h = sim.held.orderedRemove(index);
        defer sim.freeHeld(h);
        const err = sim.world.vtable.fail(h.arena.allocator(), sim.world.ptr, &h.request, error_name) catch |e|
            return sim.hookFailed("fail", e);
        const what = try a.print("fail {s} #{d} with {s}", .{ h.request.call.op_name, h.request.call.id, err.name });
        try sim.did(what, try sim.drive(try sim.rt.resolve(h.request.call.id, .{ .failure = err })), true);
        return true;
    }

    fn progress(sim: *Simulator, ref: Ref, percent: u8) Err!bool {
        const a = sim.scratch.allocator();
        const index = sim.heldIndex(ref) orelse return false;
        const id = sim.held.items[index].request.call.id;
        if (!sim.inFlight(id)) return false;
        try sim.begin(.{ .progress = .{ .ref = ref, .percent = percent } });
        var data: ObjectMap = .empty;
        try data.put(a, "percent", .{ .integer = percent });
        try sim.did(try a.print("progress #{d}", .{id}), try sim.rt.progress(id, .{ .object = data }), true);
        return true;
    }

    /// The executor gives a held request up at once: it ends with `Cancelled`.
    fn cancel(sim: *Simulator, ref: Ref) Err!bool {
        const a = sim.scratch.allocator();
        const index = sim.heldIndex(ref) orelse return false;
        const id = sim.held.items[index].request.call.id;
        if (!sim.inFlight(id) or !sim.held.items[index].request.cancellable) return false;
        try sim.begin(.{ .cancel = ref });
        const ev = if (try sim.rt.cancel(id) == null) try sim.rt.refresh() else blk: {
            const h = sim.held.orderedRemove(index);
            defer sim.freeHeld(h);
            const cause = try a.print("{s} was cancelled", .{h.request.call.op_name});
            const cancelled: Outcome = .{ .failure = .{ .name = "Cancelled", .cause = cause } };
            break :blk try sim.drive(try sim.rt.resolve(id, cancelled));
        };
        try sim.did(try a.print("cancel #{d}", .{id}), ev, true);
        return true;
    }

    fn task(sim: *Simulator, index: m.Index) Err!bool {
        if (sim.rt.depth() == 0 or index >= sim.machine.tasks.len) return false;
        try sim.begin(.{ .task = index });
        const what = try sim.scratch.allocator().print("task {s}", .{sim.machine.tasks[index].name});
        try sim.did(what, try sim.drive(try sim.rt.startTask(index)), true);
        return true;
    }

    fn notify(sim: *Simulator, seed: u64) Err!bool {
        const a = sim.scratch.allocator();
        if (sim.rt.depth() == 0) return false;
        var prng: std.Random.DefaultPrng = .init(seed);
        const change = sim.world.vtable.disturb(a, sim.world.ptr, prng.random()) catch |e|
            return sim.hookFailed("disturb", e);
        const c = change orelse return false;
        try sim.begin(.{ .notify = seed });
        const ev = try sim.drive(try sim.rt.notify(c.kind, c.data));
        const reason = if (ev == .rejected) try a.dupe(u8, ev.rejected.reason) else null;
        try sim.did(try a.print("notify {s}", .{c.kind}), ev, true);
        if (reason) |why| return sim.violate("the notification {s} was rejected: {s}", .{ c.kind, why });
        return true;
    }

    // ---- payloads from schemas ----

    fn candidates(sim: *Simulator, name: []const u8, shown: *const Shown) Err!?[]const Value {
        return sim.world.vtable.candidates(sim.scratch.allocator(), sim.world.ptr, name, shown) catch |e|
            return sim.hookFailed("candidates", e);
    }

    /// The payload of an action as an object schema.
    fn payloadSchema(sim: *Simulator, action: *const m.Action) Allocator.Error!Value {
        return rt_mod.objectSchema(sim.scratch.allocator(), sim.doc, action.payload) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            else => json.emptyObject(), // the loader wrote it, so it parses
        };
    }

    /// A value the schema allows. `error.NoValue` if a value is needed that
    /// the user could not pick right now.
    fn value(sim: *Simulator, schema_in: Value, name: []const u8, shown: *const Shown) (Err || error{NoValue})!Value {
        const a = sim.scratch.allocator();
        const r = sim.random();
        if (schema_in != .object) return .{ .string = "sample" };
        var schema = schema_in.object;
        if (schema.get("$ref")) |ref| if (ref == .string) if (load.lookupRef(sim.doc, ref.string)) |target| {
            var merged: ObjectMap = .empty;
            if (target == .object) for (target.object.keys(), target.object.values()) |k, v| try merged.put(a, k, v);
            for (schema.keys(), schema.values()) |k, v| if (!eql(k, "$ref")) try merged.put(a, k, v);
            schema = merged;
        };
        if (schema.get("const")) |v| return v;
        if (schema.get("enum")) |v| if (v == .array and v.array.items.len != 0) return sim.choose(Value, v.array.items);
        // `?T` of a named type: mostly a value of the type, sometimes null.
        if (schema.get("anyOf")) |v| if (v == .array and v.array.items.len != 0) {
            const options = v.array.items;
            return sim.value(if (r.uintLessThan(u8, 4) == 0) sim.choose(Value, options) else options[0], name, shown);
        };
        const kind: []const u8 = if (schema.get("type")) |t| switch (t) {
            .string => |s| s,
            .array => |list| if (list.items.len != 0 and list.items[0] == .string) list.items[0].string else "",
            else => "",
        } else "";
        if (eql(kind, "null")) return .null;
        const properties = schema.get("properties");
        if (eql(kind, "object") or properties != null) {
            var out: ObjectMap = .empty;
            if (properties == null or properties.? != .object) return .{ .object = out };
            const props = properties.?.object;
            const required = schema.get("required");
            for (props.keys(), props.values()) |k, sub| {
                const needed = required != null and required.? == .array and for (required.?.array.items) |item| {
                    if (item == .string and eql(item.string, k)) break true;
                } else false;
                if (needed or r.boolean()) try out.put(a, k, try sim.value(sub, k, shown));
            }
            return .{ .object = out };
        }
        if (eql(kind, "array")) {
            const min = schema.get("minItems") orelse Value.null;
            const least: usize = if (min == .integer and min.integer > 1) @intCast(min.integer) else 1;
            const count = r.intRangeAtMost(usize, least, @max(least, 3));
            var out: std.json.Array = try .initCapacity(a, count);
            const items = schema.get("items") orelse json.emptyObject();
            for (0..count) |_| out.appendAssumeCapacity(try sim.value(items, name, shown));
            return .{ .array = out };
        }
        if (try sim.candidates(name, shown)) |picks| {
            if (picks.len == 0) return error.NoValue;
            return sim.choose(Value, picks);
        }
        if (eql(kind, "boolean")) return .{ .bool = r.boolean() };
        if (eql(kind, "integer") or eql(kind, "number")) {
            const min = json.number(schema.get("minimum") orelse .null);
            const max = json.number(schema.get("maximum") orelse .null);
            const low: i64 = if (min) |n| @intFromFloat(@ceil(n)) else 0;
            const high: i64 = if (max) |n| @intFromFloat(@floor(n)) else low + 5;
            return .{ .integer = r.intRangeAtMost(i64, low, @max(low, @min(low + 5, high))) };
        }
        return .{ .string = "sample" };
    }

    /// Whether a value of `schema` is a string: its type, after a `$ref`, is
    /// `string` or a list that holds it, and it has no `enum` or `const`.
    fn isText(sim: *Simulator, schema: Value) bool {
        const s = load.resolveRef(sim.doc, schema);
        if (s != .object or s.object.contains("enum") or s.object.contains("const")) return false;
        return switch (s.object.get("type") orelse return false) {
            .string => |t| eql(t, "string"),
            .array => |list| for (list.items) |t| {
                if (t == .string and eql(t.string, "string")) break true;
            } else false,
            else => false,
        };
    }

    fn shuffle(sim: *Simulator, items: [][]const u8) void {
        var i = items.len;
        while (i > 1) : (i -= 1) std.mem.swap([]const u8, &items[i - 1], &items[sim.random().uintLessThan(usize, i)]);
    }

    // ---- invariants ----

    /// A message was sent and `ev` is what the runtime made of it.
    fn did(sim: *Simulator, what: []const u8, ev: Event, check_after: bool) Err!void {
        const a = sim.record.allocator();
        try sim.log.append(a, try a.dupe(u8, what));
        sim.finished = ev == .finished;
        var line: std.ArrayList(u8) = .empty;
        try line.print(a, "{s} -> {t}", .{ what, ev });
        const stack: ?[]const []const u8 = switch (ev) {
            .shown => |s| s.stack,
            .rejected => |r| if (r.shown) |s| s.stack else null,
            else => null,
        };
        if (stack) |names| for (names) |name| try line.print(a, " {s}", .{name});
        if (ev == .rejected) try line.print(a, ": {s}", .{ev.rejected.reason});
        try sim.trace.append(a, line.items);
        if (ev == .failed) return sim.violate("the machine failed: {s} — {s}", .{ ev.failed.name, ev.failed.cause });
        if (check_after and ev != .finished) try sim.check(try sim.shownNow());
    }

    /// What is shown now, copied; null before the first view (the start
    /// operation is still in flight) and after the session finished.
    fn shownNow(sim: *Simulator) Err!?*const Shown {
        if (sim.rt.depth() == 0) return null;
        switch (try sim.rt.refresh()) {
            .shown => |s| return try cloneShown(sim.scratch.allocator(), s),
            .failed => |f| return sim.violate("the machine failed: {s} — {s}", .{ f.name, f.cause }),
            else => return null,
        }
    }

    fn liveState(sim: *Simulator) Err!Value {
        return sim.rt.app.vtable.state(sim.scratch.allocator(), sim.rt.app.ptr) catch |e|
            return sim.hookFailed("state", e);
    }

    fn check(sim: *Simulator, shown: ?*const Shown) Err!void {
        const s = shown orelse return;
        var problems: Problems = .{ .arena = sim.scratch.allocator() };
        try sim.generic(s, &problems);
        sim.world.vtable.check(sim.world.ptr, sim, s, &problems) catch |e| return sim.hookFailed("check", e);
        if (problems.list.items.len != 0) return sim.violate("{s}", .{problems.list.items[0]});
    }

    /// The invariants that hold for every machine.
    fn generic(sim: *Simulator, shown: *const Shown, problems: *Problems) Err!void {
        const mach = sim.machine;
        const depth = sim.rt.depth();
        if (depth == 0) return;
        if (shown.@"error") |e| if (eql(e.name, "Internal"))
            try problems.add("an operation ended in Internal: {s}", .{e.cause});

        var one_main = mach.views[sim.rt.frameAt(0).view].kind == .main;
        for (1..depth) |i| one_main = one_main and mach.views[sim.rt.frameAt(i).view].kind != .main;
        if (!one_main)
            try problems.add("the stack must be one main view with others on top, but has {d} views", .{depth});

        const available = try sim.rt.availableActions();
        const same = available.len == shown.actions.len and for (available, shown.actions) |x, y| {
            if (!eql(x, y)) break false;
        } else true;
        if (!same) try problems.add("Shown.actions differs from availableActions()", .{});

        const view = sim.rt.top().?.view;
        var leaves = false;
        var acts = false;
        for (shown.actions) |name| {
            const do = (findAction(mach, view, name) orelse continue).do;
            acts = acts or do != .quit;
            leaves = leaves or do == .back or do == .home or (do == .view and mach.views[do.view].kind == .main);
        }
        if (shown.busy) |op| {
            if (acts) try problems.add("actions are available while the machine waits for {s}", .{op});
        } else if (shown.kind != .main and !leaves) {
            const view_name = shown.view;
            try problems.add("{s} cannot be left: no available action goes back, home or to a main view", .{view_name});
        }

        const live = try sim.liveState();
        for (0..depth) |i| {
            const frame = sim.rt.frameAt(i);
            const form = mach.form_names[mach.views[frame.view].form orelse continue];
            if (json.lookup(live, &.{ "forms", form }) == null)
                try problems.add("{s} is open, but its form {s} is not published", .{ frame.name, form });
        }

        for (shown.running) |running| {
            if (!sim.isHeld(running.id))
                try problems.add("a request is in flight that no executor holds: {s}", .{running.op_name});
        }
        for (try sim.rt.violatedInvariants()) |name| try problems.add("invariant {s} does not hold", .{name});
    }

    fn violate(sim: *Simulator, comptime fmt: []const u8, args: anytype) Err {
        sim.problem = sim.record.allocator().print(fmt, args) catch return error.OutOfMemory;
        return error.Violation;
    }

    fn hookFailed(sim: *Simulator, comptime hook: []const u8, e: anyerror) Err {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return sim.violate("the simulation's " ++ hook ++ " failed: {t}", .{e});
    }

    /// The violation that ended the run. It takes the record with it.
    fn takeViolation(sim: *Simulator) Violation {
        const v: Violation = .{
            .arena = sim.record,
            .seed = sim.seed,
            .problem = sim.problem,
            .log = sim.log.items,
            .steps = sim.steps.items,
        };
        sim.record = .init(sim.gpa);
        sim.log = .empty;
        sim.steps = .empty;
        sim.trace = .empty;
        sim.defers = .empty;
        sim.problem = "";
        return v;
    }
};

/// Runs one seed twice and checks that both runs took the same course: the
/// core is deterministic. `maker.make()` returns a fresh core: a pointer to a
/// value with the fields `runtime: *Runtime` (not started) and `world: World`,
/// and with `destroy()`.
pub fn simulate(gpa: Allocator, maker: anytype, seed: u64, steps: usize) !?Violation {
    const first_core = try maker.make();
    defer first_core.destroy();
    var first: Simulator = try .init(gpa, first_core.runtime, first_core.world, seed, .{});
    defer first.deinit();
    if (try first.run(steps)) |v| return v;

    const second_core = try maker.make();
    defer second_core.destroy();
    var second: Simulator = try .init(gpa, second_core.runtime, second_core.world, seed, .{});
    defer second.deinit();
    if (try second.run(steps)) |v| return v;

    const a = first.trace.items;
    const b = second.trace.items;
    const at = for (0..@min(a.len, b.len)) |i| {
        if (!eql(a[i], b[i])) break i;
    } else if (a.len == b.len) return null else @min(a.len, b.len);

    var arena: ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const log = try arena.allocator().alloc([]const u8, @min(at + 1, first.log.items.len));
    for (log, first.log.items[0..log.len]) |*to, from| to.* = try arena.allocator().dupe(u8, from);
    const problem = try arena.allocator().print("two runs of the same seed differ at message {d}: {s} != {s}", .{
        at + 1,
        if (at < a.len) a[at] else "nothing",
        if (at < b.len) b[at] else "nothing",
    });
    return .{ .arena = arena, .seed = seed, .problem = problem, .log = log, .steps = &.{} };
}

/// Runs recorded steps against a fresh core of `maker` (see `simulate`).
pub fn replay(gpa: Allocator, maker: anytype, steps: []const Recorded, seed: u64) !?Violation {
    const core = try maker.make();
    defer core.destroy();
    var sim: Simulator = try .init(gpa, core.runtime, core.world, seed, .{});
    defer sim.deinit();
    return sim.replay(steps);
}

/// The same kind of violation from fewer messages: drops chunks of steps, then
/// single steps, as long as a replay still violates (delta debugging). Replays
/// at most `budget` times. Takes `violation` and returns it or a shorter one.
pub fn shrink(gpa: Allocator, maker: anytype, violation: Violation, budget: usize) !Violation {
    var best = violation;
    errdefer best.deinit();
    if (best.steps.len == 0 or std.mem.startsWith(u8, best.problem, "two runs of the same seed differ")) return best;
    const wanted = try kindOf(gpa, best.problem);
    defer gpa.free(wanted);

    var left = budget;
    var n: usize = 2;
    while (left > 0) {
        const rest = best.steps[1..]; // the start step stays
        if (rest.len == 0) break;
        const size = @max(1, rest.len / n);
        var stopped = false;
        var i: usize = 0;
        while (i < rest.len) : (i += size) {
            left -= 1;
            const after = rest[@min(i + size, rest.len)..];
            const candidate = try std.mem.concat(gpa, Recorded, &.{ best.steps[0..1], rest[0..i], after });
            defer gpa.free(candidate);
            if (try replay(gpa, maker, candidate, best.seed)) |found| {
                const kind = kindOf(gpa, found.problem) catch |e| {
                    found.deinit();
                    return e;
                };
                defer gpa.free(kind);
                if (eql(kind, wanted) and found.steps.len < best.steps.len) {
                    best.deinit();
                    best = found;
                    n = @max(n - 1, 2);
                    stopped = true;
                    break;
                }
                found.deinit();
            }
            if (left == 0) {
                stopped = true;
                break;
            }
        }
        if (!stopped) {
            if (size == 1) break;
            n = @min(n * 2, rest.len);
        }
    }
    return best;
}

/// What a problem is about, without the details that change when steps are
/// dropped: its text up to the first `:` or `(`, with every number as `N`.
fn kindOf(gpa: Allocator, problem: []const u8) Allocator.Error![]u8 {
    const end = std.mem.indexOfAny(u8, problem, ":(") orelse problem.len;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var in_number = false;
    for (std.mem.trim(u8, problem[0..end], " ")) |c| {
        const digit = std.ascii.isDigit(c);
        if (!digit or !in_number) try out.append(gpa, if (digit) 'N' else c);
        in_number = digit;
    }
    return out.toOwnedSlice(gpa);
}

// ---- helpers ----

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn contains(list: []const []const u8, item: []const u8) bool {
    for (list) |x| if (eql(x, item)) return true;
    return false;
}

/// The action `name` of a view: its own, or a global one if the view takes those.
fn findAction(machine: *const m.Machine, view: m.Index, name: []const u8) ?*const m.Action {
    const v = &machine.views[view];
    for (v.actions) |*act| if (eql(machine.action_names[act.action], name)) return act;
    if (v.global) for (machine.global) |*act| if (eql(machine.action_names[act.action], name)) return act;
    return null;
}

/// The names of every action a view has, available or not.
fn actionNames(a: Allocator, machine: *const m.Machine, view: m.Index) Allocator.Error![]const []const u8 {
    const v = &machine.views[view];
    var out: std.ArrayList([]const u8) = .empty;
    if (v.global) for (machine.global) |act| try out.append(a, machine.action_names[act.action]);
    for (v.actions) |act| {
        const name = machine.action_names[act.action];
        if (!contains(out.items, name)) try out.append(a, name);
    }
    return out.items;
}

fn cloneStep(a: Allocator, step: Step) Allocator.Error!Step {
    return switch (step) {
        .start, .finish, .progress, .cancel, .task, .notify => step,
        .send => |s| .{ .send = .{ .action = try a.dupe(u8, s.action), .payload = try json.clone(a, s.payload) } },
        .edit => |s| .{ .edit = .{ .form = try a.dupe(u8, s.form), .fields = try json.clone(a, s.fields) } },
        .misuse => |s| .{ .misuse = .{
            .kind = s.kind,
            .action = try a.dupe(u8, s.action),
            .payload = try json.clone(a, s.payload),
        } },
        .fail => |s| .{ .fail = .{ .ref = s.ref, .error_name = try a.dupe(u8, s.error_name) } },
    };
}

fn cloneShown(a: Allocator, s: *const Shown) Allocator.Error!*const Shown {
    const stack = try a.alloc([]const u8, s.stack.len);
    for (stack, s.stack) |*to, from| to.* = try a.dupe(u8, from);
    const actions = try a.alloc([]const u8, s.actions.len);
    for (actions, s.actions) |*to, from| to.* = try a.dupe(u8, from);
    const running = try a.alloc(rt_mod.Running, s.running.len);
    for (running, s.running) |*to, from| {
        to.* = from;
        to.op_name = try a.dupe(u8, from.op_name);
        if (from.task) |t| to.task = try a.dupe(u8, t);
    }
    const out = try a.create(Shown);
    out.* = .{
        .view = try a.dupe(u8, s.view),
        .kind = s.kind,
        .params = try json.clone(a, s.params),
        .stack = stack,
        .@"error" = if (s.@"error") |e| .{ .name = try a.dupe(u8, e.name), .cause = try a.dupe(u8, e.cause) } else null,
        .view_model = try json.clone(a, s.view_model),
        .actions = actions,
        .busy = if (s.busy) |b| try a.dupe(u8, b) else null,
        .running = running,
        .revision = s.revision,
    };
    return out;
}

fn optEql(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return eql(a.?, b.?);
}

fn shownEql(a: *const Shown, b: *const Shown) bool {
    if (!eql(a.view, b.view) or a.kind != b.kind or a.revision != b.revision or !optEql(a.busy, b.busy)) return false;
    if (!json.eql(a.params, b.params) or !json.eql(a.view_model, b.view_model)) return false;
    if ((a.@"error" == null) != (b.@"error" == null)) return false;
    if (a.@"error") |e| if (!eql(e.name, b.@"error".?.name) or !eql(e.cause, b.@"error".?.cause)) return false;
    if (a.stack.len != b.stack.len or a.actions.len != b.actions.len or a.running.len != b.running.len) return false;
    for (a.stack, b.stack) |x, y| if (!eql(x, y)) return false;
    for (a.actions, b.actions) |x, y| if (!eql(x, y)) return false;
    for (a.running, b.running) |x, y| {
        if (x.id != y.id or x.mode != y.mode) return false;
        if (x.cancellable != y.cancellable or x.cancelling != y.cancelling) return false;
        if (!eql(x.op_name, y.op_name) or !optEql(x.task, y.task)) return false;
    }
    return true;
}

test "the kind of a problem leaves out what changes" {
    const gpa = std.testing.allocator;
    const a = try kindOf(gpa, "Dlg2 cannot be left: no available action");
    defer gpa.free(a);
    try std.testing.expectEqualStrings("DlgN cannot be left", a);
    const b = try kindOf(gpa, "request 12 (Op.Run) lost");
    defer gpa.free(b);
    try std.testing.expectEqualStrings("request N", b);
}
