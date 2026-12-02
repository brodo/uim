//! Simulation: random sessions on small machines, and planted bugs that the
//! simulator must find. The
//! machines are in sim_machines.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("sim_machines.zig");
const sim = uim.sim;
const plain = machines.plain.M;
const no_way_out = machines.no_way_out.M;
const busy = machines.busy.M;
const core_data = machines.core_data.M;
const gpa = std.testing.allocator;
const io = std.testing.io;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqualSlices = std.testing.expectEqualSlices;

const Bug = enum {
    none,
    /// `prepare` builds the request of another operation for Op.Run.
    crashes,
    /// Op.Flip turns `$.ok` off.
    flips,
    /// `prepare` fails now and then, from a generator the runs share.
    dice,
};

/// Shared by every core, so two runs of one seed draw different numbers.
var dice: std.Random.DefaultPrng = .init(1);

/// The app core, the executor and the world of the tests, for the machine in `M`.
fn Core(comptime M: type) type {
    return struct {
        const Self = @This();
        const S = sim.Simulation(M);
        const Rt = S.Rt;

        gpa: Allocator,
        runtime: *Rt,
        world: S.World,
        bug: Bug,
        never_in_dialog: bool,
        always_ok: bool,
        /// Home, under a dialog, shows `ok` on.
        ok_under_a_dialog: bool = false,
        ok: bool = true,
        /// The values of the form F while a view of it is open.
        forms: uim.FormStore(M),
        has_files: bool = true,
        picked: usize = 0,
        progress: i64 = 0,
        /// The places the simulator asked for a `path` or a `title` at.
        asked: std.ArrayList(S.Place) = .empty,
        /// The calls of Op.Push that asked for their effect a second time.
        again: std.ArrayList(u64) = .empty,
        /// Where it counts what it saw beside, so that a test reads it once the session that
        /// made the core ended; null for nowhere.
        out: ?*Out = null,
        /// Of `busy`, by its line: a run of it ended by itself with an error, and the line is
        /// given still, so the runtime keeps it off.
        kept_off: [3]bool = @splat(false),
        /// Of `busy`, by its line: a run of it ended by itself.
        ended_lines: [3]bool = @splat(false),
        /// Of `busy`: the line whose run ended by itself with no error, which the core gives not
        /// until the next notification.
        rest: ?i64 = null,

        /// What cores counted: the places the simulator asked for a `path` or a `title` at, the
        /// picks and the progress, and the ends of runs: the errors they ended with, whether one
        /// ended with none, and how often a line was on again after a run of it ended.
        pub const Out = struct {
            asked: std.ArrayList(S.Place) = .empty,
            picked: usize = 0,
            progress: i64 = 0,
            ended_with: std.EnumSet(M.Error) = .empty,
            ended_with_none: bool = false,
            on_again: usize = 0,

            fn deinit(o: *Out) void {
                o.asked.deinit(gpa);
            }
        };

        pub fn destroy(c: *Self) void {
            c.asked.deinit(c.gpa);
            c.again.deinit(c.gpa);
            c.forms.deinit();
            c.runtime.destroy();
            c.gpa.destroy(c);
        }

        // ---- the app core ----

        pub fn state(c: *const Self, _: Allocator, _: []const Rt.Running) M.State {
            return .{ .ok = c.ok };
        }

        /// The lines of `busy`, but the one that rests, and an interval of a second.
        pub fn sources(
            c: *const Self,
            a: Allocator,
            comptime source: M.Source,
            _: ?M.WindowRef,
        ) M.SourceRequestsOf(source) {
            if (comptime M.SourceRequestOf(source) == uim.Every) return .{ .milliseconds = 1000 };
            const all = machines.busy.lines(c.ok);
            const resting = c.rest orelse return all;
            var given: std.ArrayList(machines.At) = .empty;
            for (all) |line| if (line.line != resting) given.append(a, line) catch @panic("out of memory");
            return given.items;
        }

        /// A run of a line of `busy` ended by itself: with an error, the core gives its line still;
        /// with none, it gives it again after the next notification.
        pub fn onSourceEnded(
            c: *Self,
            comptime source: M.Source,
            _: ?M.WindowRef,
            request: M.SourceRequestOf(source),
            err: ?Rt.OpError,
        ) void {
            if (comptime M.SourceRequestOf(source) != machines.At) unreachable; // an interval never ends
            const line: usize = @intCast(request.line);
            c.ended_lines[line] = true;
            if (err) |e| {
                c.kept_off[line] = true;
                if (c.out) |out| out.ended_with.insert(e.name);
                // The data of an error that carries it is the world's.
                if (e.name == .@"E.Slow") std.debug.assert(std.mem.eql(u8, e.data.?.@"E.Slow".why, "closed"));
            } else {
                c.rest = request.line;
                if (c.out) |out| out.ended_with_none = true;
            }
        }

        /// The line that rests is given again.
        pub fn onExternal(
            c: *Self,
            comptime kind: M.NotificationKind,
            _: ?M.WindowRef,
            _: M.NotificationOf(kind),
        ) void {
            c.rest = null;
        }

        pub fn prepare(c: *const Self, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) Rt.Prepared(op) {
            if (c.bug == .crashes and op == .@"Op.Run") return .{ .fail = .{ .name = .Internal, .cause = "crashed" } };
            if (c.bug == .dice and dice.random().boolean()) return .{ .fail = .{ .name = .Sometimes } };
            return .{ .request = {} };
        }

        /// An operation asks for the one effect it lists, if any, and is
        /// done with its result, or fails with its error. Op.Push asks for
        /// it again after its first result: a step after another.
        pub fn step(
            c: *Self,
            _: Allocator,
            comptime op: M.Operation,
            call: Rt.StepCall(op),
            last: ?M.Last(op),
        ) M.Next(op) {
            const effects = comptime uim.compile.tagNames(M.EffectOf(op));
            const l = last orelse {
                if (comptime effects.len != 0) return @unionInit(M.Next(op), effects[0], {});
                c.applied(op);
                return .done;
            };
            if (comptime effects.len == 0) unreachable;
            switch (l) {
                inline else => |outcome| switch (outcome) {
                    .result => {
                        const first = std.mem.indexOfScalar(u64, c.again.items, call.id) == null;
                        if (comptime is(op, "Op.Push")) if (first) {
                            c.again.append(c.gpa, call.id) catch @panic("out of memory");
                            return @unionInit(M.Next(op), effects[0], {});
                        };
                        c.applied(op);
                        return .done;
                    },
                    .failure => |err| return .{ .fail = err },
                },
            }
        }

        fn applied(c: *Self, comptime op: M.Operation) void {
            if (c.bug == .flips and op == .@"Op.Flip") c.ok = false;
            if (comptime is(op, "Op.Pick")) {
                c.picked += 1;
                if (c.out) |out| out.picked += 1;
            }
        }

        pub fn onProgress(c: *Self, comptime op: M.Operation, _: Rt.Call(op), data: M.StepProgress(op)) void {
            if (comptime is(op, "Op.Push")) {
                c.progress += 1 + data.Push.percent;
                if (c.out) |out| out.progress += 1 + data.Push.percent;
            }
        }

        /// A view with a model shows whether `ok` holds.
        pub fn viewModel(
            c: *const Self,
            _: Allocator,
            comptime view: M.View,
            _: M.WindowRef,
            _: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
            _: []const Rt.Running,
        ) M.ViewModelOf(view) {
            if (comptime M.ViewModelOf(view) == void) return {};
            return .{ .ok = c.ok };
        }

        pub fn edit(c: *Self, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
            c.forms.edit(form, fields);
        }

        pub fn onOpen(
            c: *Self,
            comptime view: M.View,
            _: M.WindowRef,
            params: M.ViewParamsOf(view),
            _: M.ErrorHeld(view),
        ) void {
            c.forms.openFor(view, params);
        }

        pub fn onClose(c: *Self, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
            if (comptime M.formOf(view) != null) c.forms.close(.F);
        }

        pub fn validate(c: *const Self, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
            const fields = c.forms.get(form).?; // the form of the top view is open
            const title = fields.title orelse "";
            return .{ .fields = fields, .errors = .{ .title = if (title.len == 0) "Required" else null } };
        }

        /// Is `op` the operation called `name`? Not every machine here has it.
        fn is(comptime op: M.Operation, comptime name: []const u8) bool {
            return std.mem.eql(u8, @tagName(op), name);
        }

        // ---- the world ----

        /// The files of the `path` of a payload; the title of the form is made up.
        pub fn candidates(
            c: *Self,
            _: Allocator,
            place: S.Place,
            field: []const u8,
            _: ?*const Rt.OpenWindow,
        ) !?sim.Candidates {
            const asks = std.mem.eql(u8, field, "path") or std.mem.eql(u8, field, "title");
            if (asks) try c.asked.append(c.gpa, place);
            if (asks) if (c.out) |out| try out.asked.append(gpa, place);
            switch (place) {
                .payload => {
                    if (std.mem.eql(u8, field, "path"))
                        return .{ .bytes = if (c.has_files) &.{ "a.txt", "b.txt" } else &.{} };
                    // The case `file` of a union is asked for by its name, as a field.
                    if (std.mem.eql(u8, field, "file")) return .{ .bytes = &.{"f.txt"} };
                    // A field of a struct of a case by its own name.
                    if (std.mem.eql(u8, field, "line")) return .{ .int = &.{42} };
                },
                .form, .progress => {},
            }
            return null;
        }

        /// A slow request fails with why it was slow.
        pub fn fail(_: *Self, _: Allocator, comptime err: M.DataError, _: *const Rt.Request) !?M.DataOf(err) {
            return .{ .why = "slow" };
        }

        pub fn disturb(c: *Self, _: Allocator, random: std.Random) !S.Disturbed {
            c.has_files = random.boolean();
            return .{ .notified = .{ .watcher = .{} } };
        }

        /// A run of a line sees its line. It is told the run it posts for, which is on, with the
        /// request it is handed, whichever of the lines' runs are on.
        pub fn post(
            c: *Self,
            _: Allocator,
            comptime source: M.Source,
            request: M.SourceRequestOf(source),
            run: u64,
            _: std.Random,
        ) !?S.Posted {
            const on = c.runtime.runOf(run) orelse return error.PostedForARunThatIsOff;
            if (on.source != source) return error.PostedForARunOfAnotherSource;
            if (comptime M.SourceRequestOf(source) != machines.At) return null;
            if (@field(on.request, @tagName(source)).line != request.line) return error.PostedForAnotherLine;
            return .{ .notification = @unionInit(M.Notification, "seen", request) };
        }

        /// A run of a line ends as its stream closed.
        pub fn ended(
            _: *Self,
            _: Allocator,
            comptime source: M.Source,
            _: M.SourceRequestOf(source),
            comptime err: M.DataError,
        ) !?M.DataOf(err) {
            return .{ .why = "closed" };
        }

        pub fn check(c: *Self, s: *const S.Simulator, shown: *const Rt.Shown, problems: *sim.Problems) !void {
            // A line whose run ended with an error, and which the core gives still, stays off; one
            // that ended with none is on again once the core gives it again.
            if (comptime @hasField(M.SourceRequest, "Lines")) for (s.rt.runsOn(problems.arena)) |on| {
                if (on.source != .Lines) continue;
                const line: usize = @intCast(on.request.Lines.line);
                if (c.kept_off[line]) try problems.add("line {d} is on, whose run ended while it was given", .{line});
                if (c.ended_lines[line]) if (c.out) |out| {
                    out.on_again += 1;
                };
            };
            // The machine's one window, once it shows a view.
            const w = shown.window(uim.runtime.main_window) orelse return;
            const top = w.top() orelse return;
            if (c.never_in_dialog and top.view == .Dlg) try problems.add("a dialog is open", .{});
            if (c.always_ok and !c.ok) try problems.add("ok is off", .{});
            // What a view under the top one shows, from its entry.
            const shows = comptime @hasField(M.ViewModel, "Home") and @FieldType(M.ViewModel, "Home") == machines.Shows;
            if (comptime shows) if (c.ok_under_a_dialog) for (w.stack[0 .. w.stack.len - 1]) |*open| {
                if (open.modelOf(.Home)) |home| if (!home.ok)
                    try problems.add("Home shows ok off under {t}", .{top.view});
            };
        }
    };
}

fn Maker(comptime M: type) type {
    return struct {
        const Self = @This();
        const S = sim.Simulation(M);

        bug: Bug = .none,
        never_in_dialog: bool = false,
        always_ok: bool = false,
        ok_under_a_dialog: bool = false,
        out: ?*Core(M).Out = null,
        /// The world of each core in place of the core's own, where it is set.
        world: ?S.World = null,

        pub fn make(mk: *const Self, a: Allocator) !*Core(M) {
            const c = try a.create(Core(M));
            errdefer a.destroy(c);
            c.* = .{
                .gpa = a,
                .runtime = undefined,
                .world = .of(c),
                .bug = mk.bug,
                .never_in_dialog = mk.never_in_dialog,
                .always_ok = mk.always_ok,
                .ok_under_a_dialog = mk.ok_under_a_dialog,
                .forms = .init(a),
                .out = mk.out,
            };
            if (mk.world) |w| c.world = w;
            c.runtime = S.Rt.create(a, .of(c));
            return c;
        }

        /// The first violation among `seeds` seeds.
        fn find(mk: *const Self, seeds: u64, messages: usize) !S.HostedViolation {
            for (0..seeds) |seed| if (try S.simulateScheduled(gpa, mk, seed, messages)) |v| return v;
            return error.TestExpectedViolation;
        }

        fn expectFine(mk: *const Self, seeds: u64, messages: usize) !void {
            for (0..seeds) |seed| if (try S.simulateScheduled(gpa, mk, seed, messages)) |v| {
                defer v.deinit();
                std.debug.print("{f}\n", .{v});
                return error.TestUnexpectedViolation;
            };
        }
    };
}

/// What each message of the session's own in `history` was, as its log says it.
fn ownMessages(a: Allocator, history: anytype) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (history) |entry| {
        if (entry != .message) continue;
        const own = entry.message.own orelse continue;
        try out.append(a, own.sent.what);
    }
    return out.items;
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

/// The last message of the session's own in the history of the violation `v`.
fn lastLine(v: anytype) []const u8 {
    var i = v.history.len;
    while (i > 0) {
        i -= 1;
        const entry = v.history[i];
        if (entry == .message) if (entry.message.own) |own| return own.sent.what;
    }
    return "";
}

/// The session of the turns of the prefix of `r`, a point an exploration reached, with the place
/// of the prefix as its budget, keeps every invariant and reaches the point; returns its course.
/// The options of a session of a core that is its world: no replay through its log.
const no_log: sim.Options = .{ .replay_log = false };

fn coursePrefix(comptime S: type, mk: anytype, r: anytype, options: sim.Options) !S.Course {
    const course = try S.courseTurns(gpa, mk, r.prefix.turns, r.prefix.at, options);
    errdefer course.deinit();
    if (course.problem) |problem| {
        std.debug.print("{f}, its prefix: {s}\n", .{ r.point, problem });
        return error.TestUnexpectedViolation;
    }
    try expect(course.reached.has(r.point));
    return course;
}

/// Of the points of a world that changes nothing from outside without notifying the core, an
/// exploration missed only that one.
fn expectMissedOnlyChanged(missed: anytype) !void {
    try expectEqual(1, missed.len);
    try expect(missed[0] == .changed);
}

const Plain = sim.Simulation(plain);
const Busy = sim.Simulation(busy);

test "the planted machine is fine without a bug" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{};
    try mk.expectFine(30, 60);
}

test "invariants hold on a machine that uses every kind of message" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    try mk.expectFine(40, 150);
}

/// What a session did, by the entries of its history.
const Did = enum { send, misuse, edit, report, fail, progress, cancel, task, change, post, notify, end };

test "every kind of message is sent" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var out: Core(busy).Out = .{};
    defer out.deinit();
    const mk: Maker(busy) = .{ .out = &out };
    var seen: std.EnumSet(Did) = .empty;
    var late = false;
    // Sessions that keep every feature (`sim.Swarm`), and play the shell for every effect, which
    // reports progress and what is late.
    for (1..4) |seed| {
        const course = try Busy.courseScheduledWith(gpa, &mk, seed, 600, .{ .swarm = .off, .shell_chance = 1 });
        defer course.deinit();
        try expect(course.problem == null);
        late = late or course.reached.has(.{ .stale = .Push });
        for (course.history) |entry| switch (entry) {
            .fail => seen.insert(.fail),
            .change => seen.insert(.change),
            .message => |m| switch (m.input) {
                .send => {
                    const taken = if (m.own) |own| own.sent.expect == .taken else true;
                    seen.insert(if (taken) .send else .misuse);
                },
                .edit => seen.insert(.edit),
                .resolve => seen.insert(.report),
                .progress => seen.insert(.progress),
                .cancel => seen.insert(.cancel),
                .start_task => seen.insert(.task),
                .post, .post_task => seen.insert(.post),
                .notify => seen.insert(.notify),
                .end_run => seen.insert(.end),
                else => {},
            },
            else => {},
        };
    }
    try expectEqual(@typeInfo(Did).@"enum".field_names.len, seen.count());
    try expect(late);
    try expect(out.picked != 0);
    try expect(out.progress != 0);
}

test "an exploration reports for a step a call has left, which is refused, and reaches the point of its effect" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    const found = try Busy.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 200, .messages = 40 });
    defer found.deinit();
    try expect(found.violation == null);
    // Op.Push asks for Push twice: the first is late once the call is at its second.
    try expect(found.coverage.has(.{ .stale = .Push }));
    // Every other operation asks for one effect, and none is late for a step its call left.
    for ([_]busy.Effect{ .Run, .Pick, .Slow, .Bg }) |effect| try expect(!found.coverage.has(.{ .stale = effect }));
}

test "an exploration posts for the runs that are on, and reaches each source turned on, off and on twice" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    const found = try Busy.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 200, .messages = 40 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    // The world says what a run of a line posts; the interval starts its task by itself.
    for ([_]Busy.Point{
        .{ .source_on = .Lines },
        .{ .source_off = .Lines },
        .{ .source_twice = .Lines },
        .{ .source_on = .Beat },
        .{ .source_off = .Beat },
        .{ .notification = .seen },
        .{ .task = .Pulse },
    }) |p| {
        if (!found.coverage.has(p)) std.debug.print("not reached: {f}\n", .{p});
        try expect(found.coverage.has(p));
    }
    // The interval is a source of one run: it has no point of two runs on at once.
    try expect(!found.coverage.has(.{ .source_twice = .Beat }));
    for (Busy.points) |p| if (p == .source_twice) try expectEqual(.Lines, p.source_twice);
}

test "an exploration ends runs by themselves, with each error a runner can end with and none" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var out: Core(busy).Out = .{};
    defer out.deinit();
    const mk: Maker(busy) = .{ .out = &out };
    const found = try Busy.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 200, .messages = 40 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    try expect(found.coverage.has(.{ .source_ended = .Lines }));
    // The interval is one `uim.host.every` can run, which the simulator never ends.
    for (Busy.points) |p| if (p == .source_ended) try expectEqual(.Lines, p.source_ended);
    // The app core heard each error an effect can end with but `Cancelled`, `Internal`, which
    // the host makes of any error of a runner, an error with the data the world made, and none.
    try expect(out.ended_with_none);
    for ([_]busy.Error{ .Sometimes, .@"E.Slow", .Internal }) |e| {
        if (!out.ended_with.contains(e)) std.debug.print("no run ended with {t}\n", .{e});
        try expect(out.ended_with.contains(e));
    }
    try expectEqual(3, out.ended_with.count());
    // A line whose run ended with no error was on again once the core gave it again, and the world's
    // check held that one that ended with an error stayed off while it was given.
    try expect(out.on_again != 0);
}

test "a session ends runs by themselves, and its history replays the ends" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    var ends: usize = 0;
    for (0..4) |seed| {
        const course = try Busy.courseScheduledWith(gpa, &mk, seed, 300, .{ .swarm = .off });
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
        for (course.history) |entry| if (entry == .message and entry.message.input == .end_run) {
            ends += 1;
        };
        var replayed: Busy.PointSet = .{};
        try expect(try Busy.replayHostedCounting(gpa, &mk, course.history, &replayed) == null);
        try expect(replayed.eql(&course.reached));
    }
    try expect(ends != 0);
}

/// A world of `busy` without the hook `ended`: no run ends with an error that carries data.
const Unended = struct {
    pub fn fail(
        _: *Unended,
        _: Allocator,
        comptime err: busy.DataError,
        _: *const Busy.Rt.Request,
    ) !?busy.DataOf(err) {
        return .{ .why = "slow" };
    }
};

test "a world without `ended` ends no run with an error that carries data" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var out: Core(busy).Out = .{};
    defer out.deinit();
    var unended: Unended = .{};
    const mk: Maker(busy) = .{ .out = &out, .world = .of(&unended) };
    const found = try Busy.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 100, .messages = 40 });
    defer found.deinit();
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .source_ended = .Lines }));
    try expect(!out.ended_with.contains(.@"E.Slow"));
    try expect(out.ended_with.contains(.Sometimes));
}

test "a union in a payload is a case the simulator chooses, with a value it makes" {
    const Case = std.meta.Tag(machines.Figure);
    const mk: Maker(busy) = .{};
    var seen: std.EnumSet(Case) = .empty;
    // The world is asked for the value of a case by its name, and for a field of the struct of a
    // case by its own.
    var file = false;
    var line_ = false;
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (0..6) |seed| {
        const course = try Busy.courseScheduledWith(gpa, &mk, seed, 400, .{ .swarm = .off });
        defer course.deinit();
        try expect(course.problem == null);
        for (try ownMessages(arena.allocator(), course.history)) |line| {
            if (!std.mem.startsWith(u8, line, "send pick ")) continue;
            inline for (@typeInfo(machines.Figure).@"union".field_names) |case| {
                if (std.mem.indexOf(u8, line, "{\"" ++ case ++ "\":") != null) seen.insert(@field(Case, case));
            }
            if (std.mem.indexOf(u8, line, "\"file\":\"f.txt\"") != null) file = true;
            if (std.mem.indexOf(u8, line, "\"line\":42") != null) line_ = true;
            try expect(std.mem.indexOf(u8, line, "\"file\":\"sample\"") == null);
        }
    }
    try expectEqual(@typeInfo(machines.Figure).@"union".field_names.len, seen.count());
    try expect(file and line_);
}

test "an operation that crashes in the app core" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .bug = .crashes };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectContains(v.problem, "ended in Internal");
    try expectContains(lastLine(v), "send run");
}

test "a project invariant about the live state" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .bug = .flips, .always_ok = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectEqualStrings("ok is off", v.problem);
}

test "a dialog that cannot be left" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(no_way_out) = .{};
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectContains(v.problem, "Dlg cannot be left");
}

test "a core that is not deterministic takes another course when its seed runs again" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .bug = .dice };
    const differs = for (0..30) |seed| {
        const first = try Plain.courseScheduled(gpa, &mk, seed, 60);
        defer first.deinit();
        const second = try Plain.courseScheduled(gpa, &mk, seed, 60);
        defer second.deinit();
        if (!first.eql(&second)) break true;
    } else false;
    try expect(differs);
}

test "a project invariant about the view" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .never_in_dialog = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectEqualStrings("a dialog is open", v.problem);
    try expectEqualStrings("send open {}", lastLine(v));
}

test "a project invariant about a view under the top one" {
    // Op.Flip turns ok off in Home; the invariant reads Home's entry once a dialog is over it.
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .bug = .flips, .ok_under_a_dialog = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    try expectEqualStrings("Home shows ok off under Dlg", v.problem);
    try expectEqualStrings("send open {}", lastLine(v));
}

test "a violation is printed with its seed and its history, the message that broke it last" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .never_in_dialog = true };
    const v = try mk.find(30, 60);
    defer v.deinit();
    const text = try gpa.print("{f}", .{v});
    defer gpa.free(text);
    const head = try gpa.print("seed {d}, through a host: a dialog is open\n  the history, ", .{v.seed});
    defer gpa.free(head);
    try expect(std.mem.startsWith(u8, text, head));
    // The message the dialog opened at, then its check.
    try expectContains(text, " <- send open {}\n    check");
    try expect(std.mem.endsWith(u8, text, "check"));
}

test "a session's history replays to the points it reached" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    for (0..4) |seed| {
        const course = try Busy.courseScheduled(gpa, &mk, seed, 80);
        defer course.deinit();
        try expect(course.problem == null);
        var replayed: Busy.PointSet = .{};
        try expect(try Busy.replayHostedCounting(gpa, &mk, course.history, &replayed) == null);
        try expect(replayed.eql(&course.reached));
    }
}

/// The world of `busy` with the hook `left`, which writes down each effect it is asked about, the
/// error it ends with and a number drawn from the step's generator.
const Leaving = struct {
    const Rt = Busy.Rt;

    core: *Core(busy),
    runtime: *Rt,
    world: Busy.World,
    /// Where it writes down what it is asked, a line each, in the arena of the list's owner.
    left_by: *Lines,

    /// The lines of the worlds of a session, in an arena of their own.
    const Lines = struct {
        arena: std.heap.ArenaAllocator = .init(gpa),
        list: std.ArrayList([]const u8) = .empty,

        fn deinit(l: *Lines) void {
            l.arena.deinit();
        }
    };

    const Make = struct {
        left_by: *Lines,

        pub fn make(mk: *const Make, a: Allocator) !*Leaving {
            const inner: Maker(busy) = .{};
            const l = try a.create(Leaving);
            const core = try inner.make(a);
            l.* = .{ .core = core, .runtime = core.runtime, .world = undefined, .left_by = mk.left_by };
            l.world = .of(l);
            return l;
        }
    };

    pub fn destroy(l: *Leaving) void {
        const a = l.core.gpa;
        l.core.destroy();
        a.destroy(l);
    }

    pub fn fail(
        l: *Leaving,
        a: Allocator,
        comptime err: busy.DataError,
        request: *const Rt.Request,
    ) !?busy.DataOf(err) {
        return l.core.fail(a, err, request);
    }

    pub fn left(
        l: *Leaving,
        _: Allocator,
        comptime effect: busy.Effect,
        job: *Busy.Job,
        failure: Rt.OpError,
        random: std.Random,
    ) !void {
        const a = l.left_by.arena.allocator();
        const line = try a.print("{t} {t} {t} {d}", .{ job.request.call.op, effect, failure.name, random.int(u16) });
        try l.left_by.list.append(a, line);
    }
};

test "a world is told what an effect the simulator fails or cancels left, and a replay tells it again" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var first: Leaving.Lines = .{};
    defer first.deinit();
    const mk: Leaving.Make = .{ .left_by = &first };
    const course = try Busy.courseScheduledWith(gpa, &mk, 3, 600, .{ .swarm = .off });
    defer course.deinit();
    try expect(course.problem == null);
    // Once for each effect failed and each call given up for a cancel, and for nothing that finished.
    var failed: usize = 0;
    var cancelled: usize = 0;
    for (course.history) |entry| switch (entry) {
        .fail => failed += 1,
        .cancel => cancelled += 1,
        else => {},
    };
    try expect(failed != 0 and cancelled != 0);
    try expectEqual(failed + cancelled, first.list.items.len);
    var told_cancelled: usize = 0;
    for (first.list.items) |line| told_cancelled += @intFromBool(std.mem.indexOf(u8, line, " Cancelled ") != null);
    try expectEqual(cancelled, told_cancelled);

    // The history holds the seed of what the world draws.
    var second: Leaving.Lines = .{};
    defer second.deinit();
    const again: Leaving.Make = .{ .left_by = &second };
    try expect(try Busy.replayHosted(gpa, &again, course.history) == null);
    try expectEqual(first.list.items.len, second.list.items.len);
    for (first.list.items, second.list.items) |x, y| try expectEqualStrings(x, y);
}

/// The world of `busy`, which changes from outside: one change in three it tells the core of, one
/// it tells nothing of, and one is no change. It writes down each change it makes, and finds a
/// problem once `forbidden` changes were made, if set.
const Quiet = struct {
    const Rt = Busy.Rt;

    gpa: Allocator,
    core: *Core(busy),
    runtime: *Rt,
    world: Busy.World,
    forbidden: ?usize = null,
    changes: std.ArrayList(u16) = .empty,
    /// Where the changes are copied to as it is destroyed, where it is set.
    out: ?*std.ArrayList(u16) = null,

    const Make = struct {
        forbidden: ?usize = null,
        out: ?*std.ArrayList(u16) = null,

        pub fn make(mk: *const Make, a: Allocator) !*Quiet {
            const inner: Maker(busy) = .{};
            const q = try a.create(Quiet);
            errdefer a.destroy(q);
            const core = try inner.make(a);
            q.* = .{
                .gpa = a,
                .core = core,
                .runtime = core.runtime,
                .world = undefined,
                .forbidden = mk.forbidden,
                .out = mk.out,
            };
            q.world = .of(q);
            return q;
        }
    };

    pub fn destroy(q: *Quiet) void {
        if (q.out) |out| out.appendSlice(gpa, q.changes.items) catch @panic("out of memory");
        q.changes.deinit(q.gpa);
        q.core.destroy();
        q.gpa.destroy(q);
    }

    pub fn fail(q: *Quiet, a: Allocator, comptime err: busy.DataError, request: *const Rt.Request) !?busy.DataOf(err) {
        return q.core.fail(a, err, request);
    }

    pub fn disturb(q: *Quiet, _: Allocator, random: std.Random) !Busy.Disturbed {
        const drawn = random.uintLessThan(u8, 3);
        if (drawn == 0) return .unchanged;
        try q.changes.append(q.gpa, random.int(u16));
        return if (drawn == 1) .changed else .{ .notified = .{ .watcher = .{} } };
    }

    pub fn check(q: *Quiet, _: *const Busy.Simulator, _: *const Rt.Shown, problems: *sim.Problems) !void {
        if (q.forbidden) |n| if (q.changes.items.len >= n) try problems.add("{d} changes from outside", .{n});
    }
};

test "a change from outside, with a notification or none, is in the history, which replays it" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var first: std.ArrayList(u16) = .empty;
    defer first.deinit(gpa);
    const mk: Quiet.Make = .{ .out = &first };
    const course = try Busy.courseScheduled(gpa, &mk, 3, 400);
    defer course.deinit();
    try expect(course.problem == null);
    // Each change is an entry, with a notification or none; a draw that changed nothing is none.
    var changes: usize = 0;
    var notified: usize = 0;
    for (course.history) |entry| switch (entry) {
        .change => changes += 1,
        .message => |m| if (m.input == .notify) {
            notified += 1;
        },
        else => {},
    };
    try expectEqual(first.items.len, changes);
    try expect(notified != 0 and notified != changes);

    // A replay makes the same changes.
    var second: std.ArrayList(u16) = .empty;
    defer second.deinit(gpa);
    const again: Quiet.Make = .{ .out = &second };
    try expect(try Busy.replayHosted(gpa, &again, course.history) == null);
    try std.testing.expectEqualSlices(u16, first.items, second.items);
}

test "the invariants are checked after a change from outside that notified nothing" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    // The change that makes a problem comes last, with the check after it, whether it notified or
    // not; one of the seeds ends with one that notified nothing. A session that quits before its
    // second change keeps the invariants.
    const mk: Quiet.Make = .{ .forbidden = 2 };
    var unnotified = false;
    var violated: usize = 0;
    for (0..20) |seed| {
        const course = try Busy.courseScheduledWith(gpa, &mk, seed, 200, .{ .swarm = .off });
        const v = course.violation() orelse continue;
        defer v.deinit();
        violated += 1;
        try expectEqualStrings("2 changes from outside", v.problem);
        // No check comes between the last change and the one that fails.
        const h = v.history;
        try expect(h.len >= 2 and h[h.len - 1] == .check);
        var i = h.len - 1;
        while (i > 0 and h[i - 1] != .change) : (i -= 1) try expect(h[i - 1] != .check);
        try expect(i != 0);
        unnotified = unnotified or h[h.len - 2] == .change;
    }
    try expect(violated >= 15);
    try expect(unnotified);
}

test "an exploration reaches a change from outside that notified nothing" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Busy;
    const mk: Quiet.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    try expect(found.violation == null);
    try expect(found.coverage.has(.changed));
    const text = try gpa.print("{f}", .{S.Point{ .changed = {} }});
    defer gpa.free(text);
    try expectEqualStrings(".changed", text);

    // A world whose every change notifies the core never reaches it.
    const notifying: Maker(busy) = .{};
    const other = try S.exploreScheduled(gpa, io, &notifying, &.{1}, .{ .rounds = 100, .messages = 30 });
    defer other.deinit();
    try expect(other.violation == null);
    try expect(!other.coverage.has(.changed));
}

/// A world of no hooks.
var no_hooks: struct {} = .{};

test "a world without hooks, for a machine without results and error data" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(plain) = .{ .world = .of(&no_hooks) };
    try mk.expectFine(4, 200);
}

test "a world without `fail`, for a machine whose only error with data is raised by its app core" {
    const S = sim.Simulation(core_data);
    // An executor fails with no error of error_data: the simulator never asks for its data.
    try expectEqual(0, S.executor_data_errors.len);
    try expectEqual(1, @typeInfo(core_data.DataError).@"enum".field_names.len);
    // `busy`'s error with data is one an executor fails with: its worlds have the hook.
    try std.testing.expectEqualSlices(busy.DataError, &.{.@"E.Slow"}, Busy.executor_data_errors);
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(core_data) = .{ .world = .of(&no_hooks) };
    try mk.expectFine(4, 200);
}

/// A world of `busy` with only the hook its machine needs: the data of its errors.
const Slow = struct {
    const Request = Busy.Rt.Request;
    failed: usize = 0,

    pub fn fail(w: *Slow, _: Allocator, comptime err: busy.DataError, _: *const Request) !?busy.DataOf(err) {
        w.failed += 1;
        // Now and then the executor could not fail so: the request is not failed.
        if (w.failed % 2 == 0) return null;
        return .{ .why = "slow", .again = &.{ .why = "slower" } };
    }
};

test "a world with only the hook its machine needs: the data of its errors" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var slow: Slow = .{};
    const mk: Maker(busy) = .{ .world = .of(&slow) };
    for (0..4) |seed| {
        const course = try Busy.courseScheduledWith(gpa, &mk, seed, 400, .{ .swarm = .off });
        defer course.deinit();
        try expect(course.problem == null);
    }
    try expect(slow.failed != 0);
}

test "the world is told where a value goes" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var out: Core(busy).Out = .{};
    defer out.deinit();
    const mk: Maker(busy) = .{ .out = &out };
    try expect(try Busy.simulateScheduled(gpa, &mk, 2, 400) == null);
    var payload = false;
    var form = false;
    for (out.asked.items) |place| switch (place) {
        .payload => |action| {
            try expectEqual(.pick, action);
            payload = true;
        },
        .form => |f| {
            try expectEqual(.F, f);
            form = true;
        },
        .progress => {},
    };
    try expect(payload and form);
}

test "a request is never failed with an error only the core raises" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Maker(busy) = .{};
    var failed: usize = 0;
    for (0..20) |seed| {
        const course = try Busy.courseScheduled(gpa, &mk, seed, 150);
        defer course.deinit();
        try expect(course.problem == null);
        for (course.history) |entry| {
            if (entry != .fail) continue;
            failed += 1;
            const name = @tagName(entry.fail.@"error");
            inline for (.{ "Busy", "Superseded", "Cancelled", "Form.Invalid" }) |raised| {
                try expect(!std.mem.eql(u8, name, raised));
            }
        }
    }
    try expect(failed != 0);
}

/// The app core of `machines.unlaid`: it adds up the counts its results bring.
const Tallies = struct {
    const U = machines.unlaid;
    const Rt = uim.Runtime(U.M);

    count: i128 = 0,

    pub fn state(_: *const Tallies, _: Allocator, _: []const Rt.Running) U.M.State {
        return .{ .ok = true };
    }

    pub fn viewModel(
        t: *const Tallies,
        _: Allocator,
        comptime _: U.M.View,
        _: U.M.WindowRef,
        _: void,
        _: void,
        _: []const Rt.Running,
    ) U.Tally {
        return .{ .count = t.count };
    }

    pub fn step(
        t: *Tallies,
        _: Allocator,
        comptime op: U.M.Operation,
        _: Rt.StepCall(op),
        last: ?U.M.Last(op),
    ) U.M.Next(op) {
        const l = last orelse return .{ .Bump = {} };
        switch (l.Bump) {
            .result => |r| t.count += r.count,
            .failure => |err| return .{ .fail = err },
        }
        return .done;
    }

    const S = sim.Simulation(U.M);

    /// The app core, its runtime and a world whose result counts 2^100.
    const Counted = struct {
        gpa: Allocator,
        tallies: Tallies = .{},
        runtime: *Rt,
        world: S.World,

        pub fn execute(_: *Counted, _: Allocator, comptime effect: U.M.Effect, _: *S.Job) !U.M.ResultOf(effect) {
            return .{ .count = 1 << 100 };
        }

        pub fn destroy(c: *Counted) void {
            c.runtime.destroy();
            c.gpa.destroy(c);
        }
    };

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Counted {
            const c = try a.create(Counted);
            c.* = .{ .gpa = a, .runtime = undefined, .world = .of(c) };
            c.runtime = Rt.create(a, .of(&c.tallies));
            return c;
        }
    };
};

test "a type without a C layout runs on the runtime and in the simulator" {
    // An `i128` has no C layout, so `uim.abi.Abi` and `uim.header.write` refuse the machine with
    // a compile error, which a test can't catch. The runtime and the simulator take it.
    const U = machines.unlaid;
    var tallies: Tallies = .{};
    const rt = @import("one_window.zig").OneWindow(U.M).create(gpa, .of(&tallies));
    defer rt.destroy();
    try expectEqual(0, rt.start().shown.top().view_model.Home.count);
    try expect(rt.send(.bump, {}, null) == .shown);
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    const big: i128 = 1 << 100;
    const shown = rt.resolve(started[0].call.id, started[0].step, .{ .result = .{ .Bump = .{ .count = big } } });
    try expectEqual(big, shown.shown.top().view_model.Home.count);

    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Tallies.Make = .{};
    try expect(try Tallies.S.simulateScheduled(gpa, &mk, 3, 100) == null);
}

/// An app core and a world of the machine of steps of runtime_machines.zig:
/// each operation asks for the effects it lists in their order, and one whose
/// step failed counts the files before it fails.
const Folders = struct {
    const F = @import("runtime_machines.zig").steps.M;
    const S = sim.Simulation(F);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    out: *Out,

    /// What the worlds of a maker saw: whether one ran the write of a save and its seal, how many
    /// calls they saw waiting for one of their folder, and how many readers they saw with an effect
    /// in flight beside a writer of their folder with one.
    const Out = struct {
        wrote: bool = false,
        sealed: bool = false,
        waits: usize = 0,
        beside: usize = 0,
    };

    pub fn destroy(f: *Folders) void {
        f.runtime.destroy();
        f.gpa.destroy(f);
    }

    pub fn state(_: *const Folders, _: Allocator, _: []const Rt.Running) F.State {
        return .{ .ok = true };
    }

    pub fn prepare(_: *const Folders, _: Allocator, comptime op: F.Operation, _: Rt.Call(op)) Rt.Prepared(op) {
        return .{ .request = if (op == .@"Op.Save") .{ .note = "n", .paths = &.{"a.txt"} } else {} };
    }

    pub fn subject(_: *const Folders, _: Allocator, comptime op: F.Operation, call: Rt.Call(op)) F.Subject {
        const target = switch (call.action) {
            inline else => |payload| payload,
        };
        return .{ .path = target.path orelse "home" };
    }

    pub fn step(
        _: *Folders,
        _: Allocator,
        comptime op: F.Operation,
        call: Rt.StepCall(op),
        last: ?F.Last(op),
    ) F.Next(op) {
        const effects = comptime uim.compile.tagNames(F.EffectOf(op));
        const l = last orelse return ask(op, call, effects[0]);
        switch (l) {
            inline else => |ended, effect| {
                const at = comptime uim.compile.indexOf(effects, @tagName(effect)).?;
                switch (ended) {
                    .result => if (at + 1 < effects.len) return ask(op, call, effects[at + 1]) else return .done,
                    // A failed step before the last counts the files; the last fails the operation.
                    .failure => |err| return if (at + 1 < effects.len) .{ .@"Disk.Scan" = {} } else .{ .fail = err },
                }
            },
        }
    }

    fn ask(comptime op: F.Operation, call: Rt.StepCall(op), comptime effect: []const u8) F.Next(op) {
        const request: F.RequestOf(@field(F.Effect, effect)) = switch (@field(F.Effect, effect)) {
            .@"Disk.Write" => .{ .paths = call.request.paths },
            .@"Disk.Seal" => .{ .note = call.request.note },
            else => {},
        };
        return @unionInit(F.Next(op), effect, request);
    }

    pub fn execute(f: *Folders, a: Allocator, comptime effect: F.Effect, _: *S.Job) !F.ResultOf(effect) {
        if (effect == .@"Disk.Write") f.out.wrote = true;
        if (effect == .@"Disk.Seal") f.out.sealed = true;
        return switch (effect) {
            .@"Disk.Seal" => .{ .id = try a.dupe(u8, "s") },
            .@"Disk.Scan" => .{ .files = 1 },
            else => {},
        };
    }

    /// Counts the calls seen waiting for one of their folder, and the readers seen with an effect
    /// in flight beside a writer of their folder with one.
    pub fn check(f: *Folders, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        for (shown.running) |r| {
            f.out.waits += @intFromBool(r.effect == null);
            const reads = r.op == .@"Op.Look" or r.op == .@"Op.Survey";
            if (!reads or r.effect == null) continue;
            for (shown.running) |w| {
                const writes = w.op != .@"Op.Look" and w.op != .@"Op.Survey";
                if (writes and w.effect != null and std.mem.eql(u8, w.subject.?.path, r.subject.?.path))
                    f.out.beside += 1;
            }
        }
    }

    /// Two folders, so that calls of one subject meet.
    pub fn candidates(
        _: *Folders,
        _: Allocator,
        place: S.Place,
        field: []const u8,
        _: ?*const Rt.OpenWindow,
    ) !?sim.Candidates {
        if (place == .payload and std.mem.eql(u8, field, "path")) return .{ .bytes = &.{ "a", "b" } };
        return null;
    }

    const Make = struct {
        out: *Out,

        pub fn make(mk: *const Make, a: Allocator) !*Folders {
            const f = try a.create(Folders);
            f.* = .{ .gpa = a, .runtime = undefined, .world = .of(f), .out = mk.out };
            f.runtime = Rt.create(a, .of(f));
            return f;
        }
    };
};

test "the simulator holds and fails any step, the writers of one subject never overlap, and readers do" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    var out: Folders.Out = .{};
    const mk: Folders.Make = .{ .out = &out };
    for (0..30) |seed| if (try Folders.S.simulateScheduled(gpa, &mk, seed, 300)) |v| {
        defer v.deinit();
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    };
    // The steps of a save ran, and the world answered each; calls waited for their folder, and a
    // reader of a folder ran beside a writer of it.
    try expect(out.wrote and out.sealed);
    try expect(out.waits != 0);
    try expect(out.beside != 0);
}

/// The app core and the world of `machines.locks`. `$.ok` holds, or, in a
/// flaky one, only in every other core made: a core that answers the same
/// steps differently. The views it is shown are counted in `seen`.
const Locks = struct {
    const L = machines.locks.M;
    const S = sim.Simulation(L);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    ok: bool,
    seen: *std.EnumSet(L.View),

    pub fn destroy(l: *Locks) void {
        l.runtime.destroy();
        l.gpa.destroy(l);
    }

    pub fn state(l: *const Locks, _: Allocator, _: []const Rt.Running) L.State {
        return .{ .ok = l.ok };
    }

    pub fn step(
        _: *Locks,
        _: Allocator,
        comptime op: L.Operation,
        _: Rt.StepCall(op),
        last: ?L.Last(op),
    ) L.Next(op) {
        const l = last orelse return .{ .Open = {} };
        return switch (l.Open) {
            .result => .done,
            .failure => |err| .{ .fail = err },
        };
    }

    pub fn check(l: *Locks, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        l.seen.insert(top.view);
    }

    const Make = struct {
        seen: *std.EnumSet(L.View),
        made: *usize,
        flaky: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Locks {
            const l = try a.create(Locks);
            const ok = !mk.flaky or mk.made.* % 2 == 0;
            l.* = .{ .gpa = a, .runtime = undefined, .world = .of(l), .ok = ok, .seen = mk.seen };
            l.runtime = Rt.create(a, .of(l));
            mk.made.* += 1;
            return l;
        }
    };
};

test "the points of a machine are built from its tables" {
    const S = Locks.S;
    // 8 views, 39 actions they accept, a case and an otherwise, an effect asked for, ended
    // either way and reported for late, an operation ended, its error route and the machine's,
    // and a change from outside that notified nothing.
    try expectEqual(57, S.points.len);
    try expectEqual(S.Point{ .view = .Door1 }, S.points[0]);
    const text = try gpa.print("{f}", .{S.Point{ .op_error = .{ .op = .@"Op.Open", .@"error" = .Sometimes } }});
    defer gpa.free(text);
    try expectEqualStrings(".{ .op_error = .{ .op = .@\"Op.Open\", .@\"error\" = .Sometimes } }", text);
}

/// The app core and the world of `machines.reads`, which hold nothing.
const Reads = struct {
    const R = machines.reads.M;
    const S = sim.Simulation(R);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,

    pub fn destroy(r: *Reads) void {
        r.runtime.destroy();
        r.gpa.destroy(r);
    }

    pub fn state(_: *const Reads, _: Allocator, _: []const Rt.Running) R.State {
        return .{ .ok = true };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Reads {
            const r = try a.create(Reads);
            r.* = .{ .gpa = a, .runtime = undefined, .world = .of(r) };
            r.runtime = Rt.create(a, .of(r));
            return r;
        }
    };
};

test "an action whose condition can't hold in a view has no point there, and is never available there" {
    const S = Reads.S;
    const c = Reads.R.conditions;
    // In Home, `reveal` and `forget` read a path it doesn't hold, and `home` and `stay` read
    // nothing but the view, and don't hold in it.
    try expect(!c.canHold(.Home, .global, 0) and !c.canHold(.Home, .global, 1) and !c.canHold(.Home, .global, 2));
    try expect(!c.canHold(.Home, .{ .view = .Home }, 2));
    // In Maybe the path may be null: `reveal` may hold, as may `forget`, which takes a `?T`.
    try expect(c.canHold(.Maybe, .global, 0) and c.canHold(.Maybe, .global, 1) and c.canHold(.Maybe, .global, 2));
    // 3 views; Home offers `open` and `maybe`, File `close`, Maybe its two actions and the three global ones;
    // and a change from outside that notified nothing.
    try expectEqual(12, S.points.len);
    for (S.points) |p| if (p == .action and p.action.view == .Home) {
        try expect(p.action.action == .open or p.action.action == .maybe);
    };
    // The runtime never makes one available there (an invariant of the simulator), and the
    // exploration reaches every point but a change from outside, which the world never makes.
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Reads.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    try expect(found.violation == null);
    try expectMissedOnlyChanged(found.coverage.missed);
}

/// The app core and the world of `machines.ways`, whose flag is off.
const Ways = struct {
    const W = machines.ways.M;
    const S = sim.Simulation(W);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,

    pub fn destroy(w: *Ways) void {
        w.runtime.destroy();
        w.gpa.destroy(w);
    }

    pub fn state(_: *const Ways, _: Allocator, _: []const Rt.Running) W.State {
        return .{};
    }

    fn create(a: Allocator) !*Ways {
        const w = try a.create(Ways);
        w.* = .{ .gpa = a, .runtime = undefined, .world = .of(w) };
        w.runtime = Rt.create(a, .of(w));
        return w;
    }

    /// A maker that names no point.
    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Ways {
            return create(a);
        }
    };

    /// A maker that names `named` as the points no round can reach.
    fn Naming(comptime named: []const S.Point) type {
        return struct {
            pub const never = named[0..named.len].*;

            pub fn make(_: *const @This(), a: Allocator) !*Ways {
                return create(a);
            }
        };
    }

    fn isPoint(p: S.Point) bool {
        for (S.points) |q| if (std.meta.eql(p, q)) return true;
        return false;
    }
};

test "a way of a route that no place takes has no point, and an action leads to the ways it takes" {
    const S = Ways.S;
    const c = Ways.W.conditions;
    const views = Ways.W.machine.views;
    // `go` takes the first case of `Go.Route` in Home, its `otherwise` in Other, and `swap`
    // pops Other, so the view is any and either can be taken; `pick` fixes the speed.
    const go_home = comptime c.waysFrom(views[0].accepts[0].def.do, c.actionArrival(.Home, 0));
    try expectEqual(1, go_home.len);
    try expectEqual(@as(?usize, 0), go_home[0].case);
    const go_other = comptime c.waysFrom(views[1].accepts[0].def.do, c.actionArrival(.Other, 0));
    try expectEqual(1, go_other.len);
    try expectEqual(@as(?usize, null), go_other[0].case);
    const swap = comptime c.waysFrom(views[1].accepts[1].def.do, c.actionArrival(.Other, 1));
    try expectEqual(2, swap.len);
    const pick = comptime c.waysFrom(views[0].accepts[2].def.do, c.actionArrival(.Home, 2));
    try expectEqual(1, pick.len);
    try expectEqual(.@"Pick.Route", pick[0].route);
    try expectEqual(@as(?usize, 0), pick[0].case);
    // The second case of `Go.Route` holds for no value of the flag, and no place takes the
    // `otherwise` of `Pick.Route`: neither has a point.
    try expectEqualSlices(bool, &.{ true, false, true }, c.ways_taken[@backingInt(Ways.W.Route.@"Go.Route")]);
    try expectEqualSlices(bool, &.{ true, false }, c.ways_taken[@backingInt(Ways.W.Route.@"Pick.Route")]);
    try expect(Ways.isPoint(.{ .case = .{ .route = .@"Go.Route", .case = 0 } }));
    try expect(!Ways.isPoint(.{ .case = .{ .route = .@"Go.Route", .case = 1 } }));
    try expect(Ways.isPoint(.{ .otherwise = .@"Go.Route" }));
    try expect(Ways.isPoint(.{ .case = .{ .route = .@"Pick.Route", .case = 0 } }));
    try expect(!Ways.isPoint(.{ .otherwise = .@"Pick.Route" }));
    // 4 views, 8 actions, 3 ways and a change from outside that notified nothing.
    try expectEqual(16, S.points.len);
    // The exploration reaches every point but a change from outside, which the world never makes.
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Ways.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    try expect(found.violation == null);
    try expectMissedOnlyChanged(found.coverage.missed);
    try expectEqual(60, found.coverage.rounds);
}

test "a point the maker names as one no round can reach is not missed, and the exploration ends without it" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Ways.S;
    // The world never changes from outside: the maker names that point.
    const mk: Ways.Naming(&.{.changed}) = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 2 }, .{ .rounds = 400, .messages = 20 });
    defer found.deinit();
    try expect(found.violation == null);
    try expectEqual(0, found.coverage.missed.len);
    try expectEqual(S.points.len - 1, found.coverage.reached.len);
    for (found.coverage.explorations) |e| try expect(e.rounds < 400);
}

test "a round that reaches a point the maker names is a violation, which its turns and history run to again" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Ways.S;
    const mk: Ways.Naming(&.{.{ .view = .Fast }}) = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    const problem = ".{ .view = .Fast } was reached, which the maker names as a point no round can reach";
    try expectEqualStrings(problem, v.problem);
    const round = v.round.?;
    const again = try S.courseTurns(gpa, &mk, round.turns, round.messages, round.options);
    defer again.deinit();
    try expectEqualStrings(problem, again.problem.?);
    const replayed = (try S.replayHosted(gpa, &mk, v.history)).?;
    defer replayed.deinit();
    try expectEqualStrings(problem, replayed.problem);
}

/// The app core and the world of `machines.values`, whose state has the flag, the mode `c`
/// and three equal values.
const Values = struct {
    const V = machines.values.M;
    const S = sim.Simulation(V);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,

    pub fn destroy(v: *Values) void {
        v.runtime.destroy();
        v.gpa.destroy(v);
    }

    pub fn state(_: *const Values, _: Allocator, _: []const Rt.Running) V.State {
        return .{ .ok = true, .mode = .c };
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Values {
            const v = try a.create(Values);
            v.* = .{ .gpa = a, .runtime = undefined, .world = .of(v) };
            v.runtime = Rt.create(a, .of(v));
            return v;
        }
    };
};

test "an action whose condition holds in a view for no values of what it reads has no point there" {
    const S = Values.S;
    const c = Values.V.conditions;
    // `peek` holds in Home for neither value of the flag; `pick` holds there for a mode.
    try expect(comptime !c.canHold(.Home, .global, 0) and c.canHold(.Home, .global, 1));
    try expect(c.canHold(.Dialog, .global, 0) and c.canHold(.Dialog, .global, 1));
    // `wide` reads 16 * 16 * 16 combinations, more than are tried: it is taken as able to hold.
    try expect(16 * 16 * 16 > uim.compile.tried_values);
    try expect(c.canHold(.Home, .global, 2) and c.canHold(.Dialog, .global, 2));
    // The runtime agrees: `peek` doesn't hold in Home, whatever the flag.
    const At = struct {
        state: *const Values.V.State,
        view: ?Values.V.View,
        params: Values.V.ViewParams,
        answers: void = {},
        window: ?void = null,
    };
    const on: Values.V.State = .{ .ok = true };
    try expect(!c.when(.global, 0, At{ .state = &on, .view = .Home, .params = .{ .Home = {} } }));
    try expect(c.when(.global, 0, At{ .state = &on, .view = .Dialog, .params = .{ .Dialog = {} } }));
    // 2 views; Home offers `open`, `pick` and `wide`, Dialog `close` and the three global ones;
    // and a change from outside that notified nothing.
    try expectEqual(10, S.points.len);
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Values.Make = .{};
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 60, .messages = 20 });
    defer found.deinit();
    try expect(found.violation == null);
    // Only `wide` in Home, which never holds, is not reached, and a change from outside, which
    // the world never makes.
    try expectEqual(2, found.coverage.missed.len);
    try expect(std.meta.eql(found.coverage.missed[0], S.Point{ .action = .{ .view = .Home, .action = .wide } }));
    try expect(found.coverage.missed[1] == .changed);
}

test "an exploration reaches a view that random sessions of as many messages do not" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Locks.S;
    const rounds = 120;
    const messages = 40;
    var seen: std.EnumSet(Locks.L.View) = .empty;
    var made: usize = 0;
    const mk: Locks.Make = .{ .seen = &seen, .made = &made };
    for (0..rounds) |seed| try expect(try S.simulateScheduled(gpa, &mk, seed, messages) == null);
    try expect(!seen.contains(.Vault));

    seen = .empty;
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = rounds, .messages = messages });
    defer found.deinit();
    try expect(found.violation == null);
    try expect(seen.contains(.Vault));
    const coverage = found.coverage;
    try expect(coverage.has(.{ .view = .Vault }));
    try expect(coverage.has(.{ .case = .{ .route = .Gate, .case = 0 } }));
    try expect(coverage.has(.{ .op_error = .{ .op = .@"Op.Open", .@"error" = .Sometimes } }));
    try expect(coverage.has(.{ .machine_error = null }));
    // `$.ok` always holds, so the gate's otherwise is left; and a call of Op.Open asks for one
    // effect only, so none is late for a step its call left; and the world changes nothing
    // from outside.
    try expectEqual(3, coverage.missed.len);
    try expectEqual(S.Point{ .otherwise = .Gate }, coverage.missed[0]);
    try expectEqual(S.Point{ .stale = .Open }, coverage.missed[1]);
    try expect(coverage.missed[2] == .changed);
    try expectEqual(rounds, coverage.rounds);
    // The report of the missed points says why the stale point is: `Open` is the only step of
    // its calls, which `ends_call` says.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try coverage.writeMissed(&out.writer);
    try expectEqualStrings("    .{ .otherwise = .Gate },\n" ++
        "    .{ .stale = .Open }, // Open is the only step of every call that asked for it: " ++
        "`.ends_call = true` on the effect says so, and an exploration has no stale point of it\n" ++
        "    .changed,\n", out.written());

    // The session of a prefix's turns runs to its point.
    for (coverage.reached) |r| {
        seen = .empty;
        const course = try coursePrefix(S, &mk, r, .{});
        course.deinit();
        if (r.point == .view and r.point.view == .Vault) try expect(seen.contains(.Vault));
    }
}

/// A machine of four effects: `Op.Two` asks for `First` and then `Last`, `Op.One` for `Only`,
/// and `Op.Ask`, which may ask the person, for `Asked`; `Never` is asked for by none.
const steps_machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .two, .do = .to(.@"Op.Two") },
            .{ .name = .one, .do = .to(.@"Op.One") },
            .{ .name = .ask, .do = .to(.@"Op.Ask") },
        } },
        .{ .name = .Ask, .kind = .dialog, .actions = &.{
            .{ .name = .yes, .do = .answer },
            .{ .name = .no, .do = .cancel },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.Two", .then = .stay, .effects = &.{ .First, .Last, .Never } },
        .{ .name = .@"Op.One", .then = .stay, .effects = &.{.Only} },
        .{ .name = .@"Op.Ask", .then = .stay, .cancellable = true, .effects = &.{.Asked}, .asks = &.{.Ask} },
    },
    .effects = &.{
        .{ .name = .First }, .{ .name = .Last }, .{ .name = .Only }, .{ .name = .Asked }, .{ .name = .Never },
    },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

test "the report of the missed points says which stale points no call could reach, and only those" {
    const M = uim.Compiled(steps_machine);
    const S = sim.Simulation(M);
    const effects = @typeInfo(M.Effect).@"enum".field_names.len;
    var steps: S.Coverage.Steps = .{};
    steps.follows.set(@as(usize, @backingInt(M.Effect.First)) * effects + @backingInt(M.Effect.Last));
    steps.asked_by_asking.set(@backingInt(M.Effect.Asked));
    const at: S.Prefix = .{ .turns = &.{}, .at = 0, .replays = 0 };
    var reached: [4]S.Coverage.Reached = undefined;
    for (&reached, [_]M.Effect{ .First, .Last, .Only, .Asked }) |*r, e| {
        r.* = .{ .point = .{ .asked = e }, .prefix = at, .seed = 1, .seeds = 1 };
    }
    const missed = [_]S.Point{
        .{ .stale = .First }, .{ .stale = .Last }, .{ .stale = .Only }, .{ .stale = .Asked }, .{ .stale = .Never },
    };
    const coverage: S.Coverage = .{
        .arena = undefined,
        .reached = &reached,
        .missed = &missed,
        .rounds = 1,
        .explorations = &.{},
        .steps = steps,
    };
    // A call went on after `First`; one may have asked the person after `Asked`; and no call
    // asked for `Never`, whose stale point is missed with its `asked`.
    try expectEqual(null, coverage.endsCalls(.{ .stale = .First }));
    try expectEqual(.last_step, coverage.endsCalls(.{ .stale = .Last }).?);
    try expectEqual(.only_step, coverage.endsCalls(.{ .stale = .Only }).?);
    try expectEqual(null, coverage.endsCalls(.{ .stale = .Asked }));
    try expectEqual(null, coverage.endsCalls(.{ .stale = .Never }));
    try expectEqual(null, coverage.endsCalls(.{ .asked = .Never }));
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try coverage.writeMissed(&out.writer);
    const says = "`.ends_call = true` on the effect says so, and an exploration has no stale point of it\n";
    try expectEqualStrings("    .{ .stale = .First },\n" ++
        "    .{ .stale = .Last }, // Last is the last step of every call that asked for it: " ++ says ++
        "    .{ .stale = .Only }, // Only is the only step of every call that asked for it: " ++ says ++
        "    .{ .stale = .Asked },\n" ++
        "    .{ .stale = .Never },\n", out.written());
}

/// The app core and the world of `machines.dial`: `up` turns the dial a step
/// on when its effect ends with a result, the others turn it back. A stuck
/// one turns only in the first core made: a core whose state answers the
/// same steps differently.
const Dial = struct {
    const D = machines.dial.M;
    const S = sim.Simulation(D);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    at: machines.dial.Step = .s0,
    opened: *bool,
    turns: bool = true,

    pub fn destroy(d: *Dial) void {
        d.runtime.destroy();
        d.gpa.destroy(d);
    }

    pub fn state(d: *const Dial, _: Allocator, _: []const Rt.Running) D.State {
        return .{ .step = d.at };
    }

    pub fn step(
        d: *Dial,
        _: Allocator,
        comptime op: D.Operation,
        _: Rt.StepCall(op),
        last: ?D.Last(op),
    ) D.Next(op) {
        const l = last orelse return .{ .Tick = {} };
        switch (l.Tick) {
            .result => {
                if (op == .@"Op.Reset") {
                    d.at = .s0;
                } else if (d.turns) {
                    d.at = @fromBackingInt(@intCast(@min(@backingInt(d.at) + 1, 5)));
                }
                return .done;
            },
            .failure => |err| return .{ .fail = err },
        }
    }

    pub fn check(d: *Dial, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        if (top.view == .Vault) d.opened.* = true;
    }

    const Make = struct {
        opened: *bool,
        /// For a stuck dial, how many cores were made.
        made: ?*usize = null,

        pub fn make(mk: *const Make, a: Allocator) !*Dial {
            const d = try a.create(Dial);
            d.* = .{ .gpa = a, .runtime = undefined, .world = .of(d), .opened = mk.opened };
            if (mk.made) |made| {
                d.turns = made.* == 0;
                made.* += 1;
            }
            d.runtime = Rt.create(a, .of(d));
            return d;
        }
    };
};

test "an exploration goes on from where a message first ended with values a condition reads" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Dial.S;
    const rounds = 200;
    const messages = 40;
    var opened = false;
    const mk: Dial.Make = .{ .opened = &opened };
    for (0..rounds) |seed| try expect(try S.simulateScheduled(gpa, &mk, seed, messages) == null);
    // Five `up`s in a row, among seven actions, are seldom sent.
    try expect(!opened);

    // A message that first ends with the dial at a step is the end of a prefix, though it
    // reaches no point: each round can go on a step further. An exploration that keeps only
    // the prefixes of points doesn't open the vault in as many rounds with this seed.
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = rounds, .messages = messages });
    defer found.deinit();
    try expect(found.violation == null);
    try expect(opened);
    try expect(found.coverage.has(.{ .action = .{ .view = .Home, .action = .open } }));
    try expect(found.coverage.has(.{ .view = .Vault }));
}

/// The app core and the world of `machines.prompted`: `Op.Toggle` turns the
/// switch. The views it is shown are counted in `seen`.
const Prompted = struct {
    const P = machines.prompted.M;
    const S = sim.Simulation(P);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    asks: bool = true,
    seen: *std.EnumSet(P.View),

    pub fn destroy(p: *Prompted) void {
        p.runtime.destroy();
        p.gpa.destroy(p);
    }

    pub fn state(p: *const Prompted, _: Allocator, _: []const Rt.Running) P.State {
        return .{ .asks = p.asks };
    }

    pub fn step(p: *Prompted, _: Allocator, comptime op: P.Operation, _: Rt.StepCall(op), _: ?P.Last(op)) P.Next(op) {
        p.asks = !p.asks;
        return .done;
    }

    pub fn check(p: *Prompted, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        p.seen.insert(top.view);
    }

    const Make = struct {
        seen: *std.EnumSet(P.View),

        pub fn make(mk: *const Make, a: Allocator) !*Prompted {
            const p = try a.create(Prompted);
            p.* = .{ .gpa = a, .runtime = undefined, .world = .of(p), .seen = mk.seen };
            p.runtime = Rt.create(a, .of(p));
            return p;
        }
    };
};

test "an exploration sends an action again while a case of the route it leads to was never taken" {
    const S = Prompted.S;
    const rounds = 40;
    const messages = 20;
    var seen: std.EnumSet(Prompted.P.View) = .empty;
    const mk: Prompted.Make = .{ .seen = &seen };
    // `go` leads to both ways of the route: once it was sent, its point is reached, but the
    // route's `otherwise` was not, so a prefix that ends where `go` is available weighs as if it
    // was never sent, and `go` comes first there. An exploration that does so only for what was
    // never sent doesn't open the vault in as many rounds with this seed, and does with 28 seeds
    // of 1 to 40: the switch must be off while `go` is chosen among seventeen actions. Each round
    // keeps every feature (`sim.Swarm`), so `go` is offered in every one.
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const budget: S.Budget = .{ .rounds = rounds, .messages = messages, .swarm = .off };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, budget);
    defer found.deinit();
    try expect(found.violation == null);
    try expect(found.coverage.has(.{ .case = .{ .route = .@"Go.Route", .case = 0 } }));
    try expect(found.coverage.has(.{ .otherwise = .@"Go.Route" }));
    try expect(seen.contains(.Vault));
    try expectMissedOnlyChanged(found.coverage.missed);
}

/// Did the two explorations reach the same points in as many rounds, with the same prefixes, and
/// miss the same?
fn expectSameCoverage(a: anytype, b: anytype) !void {
    try expectEqual(a.rounds, b.rounds);
    try expectEqual(a.missed.len, b.missed.len);
    for (a.missed, b.missed) |x, y| try expectEqual(x, y);
    try expect(uim.typed.eql(a.reached, b.reached));
}

test "an exploration is driven by its seed" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Locks.S;
    var seen: std.EnumSet(Locks.L.View) = .empty;
    var made: usize = 0;
    const mk: Locks.Make = .{ .seen = &seen, .made = &made };
    const budget: S.Budget = .{ .rounds = 30, .messages = 30 };
    const first = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer first.deinit();
    const second = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer second.deinit();
    try expect(first.violation == null and second.violation == null);
    try expectSameCoverage(first.coverage, second.coverage);
}

test "a budget of messages ends an exploration after the round that chose as many, as a budget of rounds would" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Locks.S;
    var seen: std.EnumSet(Locks.L.View) = .empty;
    var made: usize = 0;
    const mk: Locks.Make = .{ .seen = &seen, .made = &made };
    const unbounded = try S.exploreScheduled(gpa, io, &mk, &.{7}, .{ .rounds = 30, .messages = 30 });
    defer unbounded.deinit();
    const all = unbounded.coverage.explorations[0];
    try expect(all.replayed != 0 and all.replayed < all.messages);
    // Half the messages: the exploration ends after the round that chose the half.
    const total = all.messages / 2;
    const bounded = try S.exploreScheduled(gpa, io, &mk, &.{7}, .{
        .rounds = 30,
        .messages = 30,
        .total_messages = total,
    });
    defer bounded.deinit();
    const half = bounded.coverage.explorations[0];
    try expect(half.rounds < 30 and half.messages >= total);
    // As many rounds alone take the same course, and one round fewer chooses fewer.
    const rounds = try S.exploreScheduled(gpa, io, &mk, &.{7}, .{ .rounds = half.rounds, .messages = 30 });
    defer rounds.deinit();
    try expectSameCoverage(bounded.coverage, rounds.coverage);
    try expect(uim.typed.eql(bounded.coverage.explorations, rounds.coverage.explorations));
    const fewer = try S.exploreScheduled(gpa, io, &mk, &.{7}, .{ .rounds = half.rounds - 1, .messages = 30 });
    defer fewer.deinit();
    try expect(fewer.coverage.explorations[0].messages < total);
}

/// The app core and the world of `machines.locks`, with a world that behaves
/// by its seed: the gate is open or shut from the start, and the vault opens
/// or jams by a generator the seed starts. One that is `unseeded` starts its
/// generator from how many worlds began before it, not from the seed. The app core is its world:
/// its state is what `begin` drew, which no message carries, so no log of a session replays it,
/// and none of its sessions is replayed through its log (`no_log`).
const Seeded = struct {
    const L = machines.locks.M;
    const S = sim.Simulation(L);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    notes: *Notes,
    unseeded: bool,
    /// The vault may open this often; null for as often as it likes.
    limit: ?u32,
    prng: std.Random.DefaultPrng = .init(0),
    ok: bool = true,
    opened: u32 = 0,

    /// What the worlds of a maker did.
    const Notes = struct {
        /// How many began, and how many of them with the gate shut.
        begun: u64 = 0,
        shut: u64 = 0,
        /// How often the vault of the last one opened.
        opened: u32 = 0,
    };

    pub fn destroy(l: *Seeded) void {
        l.runtime.destroy();
        l.gpa.destroy(l);
    }

    pub fn state(l: *const Seeded, _: Allocator, _: []const Rt.Running) L.State {
        return .{ .ok = l.ok };
    }

    pub fn step(
        _: *Seeded,
        _: Allocator,
        comptime op: L.Operation,
        _: Rt.StepCall(op),
        last: ?L.Last(op),
    ) L.Next(op) {
        const l = last orelse return .{ .Open = {} };
        return switch (l.Open) {
            .result => .done,
            .failure => |err| .{ .fail = err },
        };
    }

    pub fn begin(l: *Seeded, seed: u64) !void {
        l.prng = .init(if (l.unseeded) l.notes.begun else seed);
        l.ok = l.prng.random().boolean();
        l.notes.begun += 1;
        l.notes.shut += @intFromBool(!l.ok);
        l.notes.opened = 0;
    }

    pub fn execute(l: *Seeded, _: Allocator, comptime effect: L.Effect, job: *S.Job) !L.ResultOf(effect) {
        if (l.prng.random().boolean()) return job.fail(.Rarely, "the lock jammed");
        l.opened += 1;
        l.notes.opened = l.opened;
    }

    pub fn check(l: *Seeded, _: *const S.Simulator, _: *const Rt.Shown, problems: *sim.Problems) !void {
        if (l.limit) |limit| if (l.opened > limit) try problems.add("the vault opened more than {d} times", .{limit});
    }

    const Make = struct {
        notes: *Notes,
        unseeded: bool = false,
        limit: ?u32 = null,

        pub fn make(mk: *const Make, a: Allocator) !*Seeded {
            const l = try a.create(Seeded);
            l.* = .{
                .gpa = a,
                .runtime = undefined,
                .world = .of(l),
                .notes = mk.notes,
                .unseeded = mk.unseeded,
                .limit = mk.limit,
            };
            l.runtime = Rt.create(a, .of(l));
            return l;
        }
    };
};

test "a world that behaves by its seed takes the same course when the seed runs again" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Seeded.S;
    var notes: Seeded.Notes = .{};
    const mk: Seeded.Make = .{ .notes = &notes };
    for (0..20) |seed| {
        const first = try S.courseScheduledWith(gpa, &mk, seed, 60, no_log);
        defer first.deinit();
        const second = try S.courseScheduledWith(gpa, &mk, seed, 60, no_log);
        defer second.deinit();
        try expect(first.problem == null);
        try expect(first.eql(&second));
    }
    // Each seed ran twice, and the seeds don't agree on how the world starts.
    try expectEqual(40, notes.begun);
    try expect(notes.shut != 0 and notes.shut != notes.begun);
    try expectEqual(0, notes.shut % 2);
}

test "the prefixes of an exploration carry the seed of their world" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Seeded.S;
    var notes: Seeded.Notes = .{};
    const mk: Seeded.Make = .{ .notes = &notes };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{
        .rounds = 600,
        .messages = 40,
        .starts = 4,
        .replay_every = null,
    });
    defer found.deinit();
    try expect(found.violation == null);
    // Rounds started from nothing with more than one seed: the gate was open in some and shut in others.
    const coverage = found.coverage;
    try expect(coverage.has(.{ .case = .{ .route = .Gate, .case = 0 } }));
    try expect(coverage.has(.{ .otherwise = .Gate }));
    try expect(coverage.has(.{ .result = .Open }));
    try expect(coverage.has(.{ .failed = .Open }));

    // A prefix runs again to its point: the world starts as it did, and draws what it drew.
    for (coverage.reached) |r| switch (r.point) {
        .otherwise => {
            notes = .{};
            const course = try coursePrefix(S, &mk, r, no_log);
            course.deinit();
            try expectEqual(1, notes.shut);
        },
        .result => {
            notes = .{};
            const course = try coursePrefix(S, &mk, r, no_log);
            course.deinit();
            try expect(notes.opened != 0);
        },
        else => {},
    };
}

test "a violation of a world that behaves by its seed violates again when its history is replayed" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Seeded.S;
    var notes: Seeded.Notes = .{};
    const mk: Seeded.Make = .{ .notes = &notes, .limit = 0 };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{
        .rounds = 600,
        .messages = 40,
        .starts = 4,
        .replay_every = null,
    });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expectEqualStrings("the vault opened more than 0 times", v.problem);
    const again = (try S.replayHosted(gpa, &mk, v.history)) orelse return error.TestExpectedViolation;
    defer again.deinit();
    try expectEqualStrings(v.problem, again.problem);
    try expectEqual(v.history.len, again.history.len);
}

/// The app core and the world of `machines.lottery`: `$.ok` holds in a world
/// whose seed is a multiple of `odds`, one in eight. The views it is shown
/// are counted in `seen`, if it is set. The app core is its world, as `Seeded`'s is: none of its
/// sessions is replayed through its log (`no_log`).
const Lottery = struct {
    const L = machines.lottery.M;
    const S = sim.Simulation(L);
    const Rt = S.Rt;
    const odds = 8;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    seen: ?*std.EnumSet(L.View),
    ok: bool = false,

    pub fn destroy(l: *Lottery) void {
        l.runtime.destroy();
        l.gpa.destroy(l);
    }

    pub fn state(l: *const Lottery, _: Allocator, _: []const Rt.Running) L.State {
        return .{ .ok = l.ok };
    }

    pub fn begin(l: *Lottery, seed: u64) !void {
        l.ok = seed % odds == 0;
    }

    pub fn check(l: *Lottery, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        if (l.seen) |seen| seen.insert(top.view);
    }

    const Make = struct {
        seen: ?*std.EnumSet(L.View) = null,

        pub fn make(mk: *const Make, a: Allocator) !*Lottery {
            const l = try a.create(Lottery);
            l.* = .{ .gpa = a, .runtime = undefined, .world = .of(l), .seen = mk.seen };
            l.runtime = Rt.create(a, .of(l));
            return l;
        }
    };
};

test "an exploration reaches what lies behind an action that is seldom available" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Lottery.S;
    const rounds = 100;
    const messages = 20;
    var seen: std.EnumSet(Lottery.L.View) = .empty;
    const mk: Lottery.Make = .{ .seen = &seen };
    for (0..rounds) |seed| {
        try expect((try S.courseScheduledWith(gpa, &mk, seed, messages, no_log)).violation() == null);
    }
    try expect(!seen.contains(.Vault));

    seen = .empty;
    const budget: S.Budget = .{ .rounds = rounds, .messages = messages, .starts = 4, .replay_every = null };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, budget);
    defer found.deinit();
    try expect(found.violation == null);
    const coverage = found.coverage;
    try expect(coverage.has(.{ .action = .{ .view = .Menu, .action = .go } }));
    try expect(coverage.has(.{ .view = .Vault }));
    try expect(seen.contains(.Vault));
    try expectMissedOnlyChanged(coverage.missed);
    for (coverage.reached) |r| if (r.point == .view and r.point.view == .Vault) {
        seen = .empty;
        const course = try coursePrefix(S, &mk, r, no_log);
        course.deinit();
        try expect(seen.contains(.Vault));
    };
}

test "an exploration that weighs what is seldom available is driven by its seed" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Lottery.S;
    var seen: std.EnumSet(Lottery.L.View) = .empty;
    const mk: Lottery.Make = .{ .seen = &seen };
    const budget: S.Budget = .{ .rounds = 120, .messages = 20, .starts = 4, .replay_every = null };
    const first = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer first.deinit();
    const second = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer second.deinit();
    try expect(first.violation == null and second.violation == null);
    try expectSameCoverage(first.coverage, second.coverage);
}

/// The app core and the world of `machines.signup`: every field of a member
/// must be filled in, the mail with an address, which the world offers; a
/// note is valid as it is. The views it is shown are counted in `seen`. A
/// world `without_mail` offers no address, so a member's form is never valid;
/// `visits` counts the edits of each time the dialog was open.
const Signup = struct {
    const U = machines.signup.M;
    const S = sim.Simulation(U);
    const Rt = S.Rt;

    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    forms: uim.FormStore(U),
    seen: *std.EnumSet(U.View),
    without_mail: bool = false,
    visits: ?*Visits = null,

    /// How often the dialog of a member was open, the edits of its form
    /// while it was, and the most edits of one time.
    const Visits = struct {
        count: usize = 0,
        edits: usize = 0,
        now: usize = 0,
        most: usize = 0,
    };

    pub fn destroy(c: *Signup) void {
        c.forms.deinit();
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    pub fn state(_: *const Signup, _: Allocator, _: []const Rt.Running) U.State {
        return .{ .ok = true };
    }

    pub fn edit(c: *Signup, comptime form: U.Form, _: U.WindowRef, fields: U.FieldsOf(form)) void {
        c.forms.edit(form, fields);
        if (form == .Member) if (c.visits) |v| {
            v.edits += 1;
            v.now += 1;
            v.most = @max(v.most, v.now);
        };
    }

    pub fn onOpen(
        c: *Signup,
        comptime view: U.View,
        _: U.WindowRef,
        params: U.ViewParamsOf(view),
        _: U.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
        if (view == .Sign) if (c.visits) |v| {
            v.count += 1;
            v.now = 0;
        };
    }

    pub fn onClose(c: *Signup, comptime view: U.View, _: U.WindowRef, _: U.ViewParamsOf(view)) void {
        if (comptime U.formOf(view)) |form| c.forms.close(form);
    }

    pub fn validate(c: *const Signup, _: Allocator, comptime form: U.Form, _: U.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?; // the form of the top view is open
        if (form == .Note) return .{ .fields = fields };
        var errors: U.NotesOf(form) = .{};
        inline for (@typeInfo(U.FieldsOf(form)).@"struct".field_names) |name| {
            const text: []const u8 = @field(fields, name) orelse "";
            if (text.len == 0) @field(errors, name) = "Required";
        }
        if (errors.mail == null and std.mem.indexOfScalar(u8, fields.mail.?, '@') == null) errors.mail = "No address";
        return .{ .fields = fields, .errors = errors };
    }

    pub fn candidates(
        c: *Signup,
        _: Allocator,
        place: S.Place,
        field: []const u8,
        _: ?*const Rt.OpenWindow,
    ) !?sim.Candidates {
        if (place == .form and std.mem.eql(u8, field, "mail"))
            return .{ .bytes = if (c.without_mail) &.{} else &.{ "a@b.c", "d@e.f" } };
        return null;
    }

    pub fn check(c: *Signup, _: *const S.Simulator, shown: *const Rt.Shown, _: *sim.Problems) !void {
        const top = (shown.window(uim.runtime.main_window) orelse return).top() orelse return;
        c.seen.insert(top.view);
    }

    const Make = struct {
        seen: *std.EnumSet(U.View),
        without_mail: bool = false,
        visits: ?*Visits = null,

        pub fn make(mk: *const Make, a: Allocator) !*Signup {
            const c = try a.create(Signup);
            c.* = .{
                .gpa = a,
                .runtime = undefined,
                .world = .of(c),
                .forms = .init(a),
                .seen = mk.seen,
                .without_mail = mk.without_mail,
                .visits = mk.visits,
            };
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };
};

test "a machine has a point for each form: it was valid" {
    const S = Signup.S;
    // 4 views, 8 actions they accept, a change from outside that notified nothing and 2 forms.
    try expectEqual(15, S.points.len);
    try expect(S.points[12] == .changed);
    try expectEqual(S.Point{ .valid = .Member }, S.points[13]);
    try expectEqual(S.Point{ .valid = .Note }, S.points[14]);
    const text = try gpa.print("{f}", .{S.Point{ .valid = .Member }});
    defer gpa.free(text);
    try expectEqualStrings(".{ .valid = .Member }", text);
    // A machine without forms has none.
    for (Locks.S.points) |p| try expect(std.meta.activeTag(p) != .valid);
}

test "an exploration fills in a form that random sessions of as many messages do not" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Signup.S;
    const rounds = 30;
    const messages = 20;
    var seen: std.EnumSet(Signup.U.View) = .empty;
    const mk: Signup.Make = .{ .seen = &seen };
    var opened: usize = 0;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    for (0..rounds) |seed| {
        const course = try S.courseScheduledWith(gpa, &mk, seed, messages, .{ .swarm = .off });
        defer course.deinit();
        try expect(course.problem == null);
        for (try ownMessages(arena.allocator(), course.history)) |line| {
            opened += @intFromBool(std.mem.startsWith(u8, line, "send sign"));
        }
    }
    // Keeping every feature, they open the dialog often, and leave it before its form is filled
    // in. (A session that leaves out the actions that leave the dialog may fill it in.)
    try expect(opened > rounds);
    try expect(!seen.contains(.Joined));

    seen = .empty;
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = rounds, .messages = messages });
    defer found.deinit();
    try expect(found.violation == null);
    const coverage = found.coverage;
    try expect(coverage.has(.{ .valid = .Member }));
    try expect(coverage.has(.{ .action = .{ .view = .Sign, .action = .join } }));
    try expect(coverage.has(.{ .view = .Joined }));
    try expect(seen.contains(.Joined));
    try expectMissedOnlyChanged(coverage.missed);

    // The session of the prefix of a member's form valid filled the whole form in one edit, the
    // mail with an address the world offers.
    const valid = coverage.find(.{ .valid = .Member }).?;
    const course = try coursePrefix(S, &mk, valid, .{});
    defer course.deinit();
    const whole = for (course.history) |entry| {
        if (entry != .message or entry.message.input != .edit) continue;
        const fields = entry.message.input.edit.fields;
        if (fields != .Member) continue;
        const member = fields.Member;
        if (member.name == null or member.street == null or member.city == null) continue;
        if (std.mem.indexOfScalar(u8, member.mail orelse continue, '@') != null) break true;
    } else false;
    try expect(whole);
}

test "an exploration that fills in forms is driven by its seed" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Signup.S;
    var seen: std.EnumSet(Signup.U.View) = .empty;
    const mk: Signup.Make = .{ .seen = &seen };
    const budget: S.Budget = .{ .rounds = 6, .messages = 10 };
    const first = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer first.deinit();
    const second = try S.exploreScheduled(gpa, io, &mk, &.{7}, budget);
    defer second.deinit();
    try expect(first.violation == null and second.violation == null);
    try expectSameCoverage(first.coverage, second.coverage);
}

test "an edit gives up first place on a form the world has no valid values for" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Signup.S;
    var seen: std.EnumSet(Signup.U.View) = .empty;
    var visits: Signup.Visits = .{};
    const mk: Signup.Make = .{ .seen = &seen, .without_mail = true, .visits = &visits };
    const messages = 20;
    const found = try S.exploreScheduled(gpa, io, &mk, &.{1}, .{ .rounds = 60, .messages = messages, .swarm = .off });
    defer found.deinit();
    try expect(found.violation == null);
    const coverage = found.coverage;
    // The form never turns valid, so `join` is never sent.
    try expect(!coverage.has(.{ .valid = .Member }));
    try expect(!coverage.has(.{ .action = .{ .view = .Sign, .action = .join } }));
    // Each time the dialog is open, a few edits come first; then the round sends other messages.
    try expect(visits.count > 60);
    try expect(visits.edits != 0);
    try expect(visits.most < messages / 2);
    try expect(coverage.has(.{ .action = .{ .view = .Sign, .action = .cancel } }));
}

test "the seeds of an exploration run at once, and a point any of them reaches is reached" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Lottery.S;
    const mk: Lottery.Make = .{};
    // In ten rounds, seeds 70 and 84 start a world where `go` is available and open the vault;
    // seed 1 doesn't.
    const budget: S.Budget = .{ .rounds = 10, .messages = 20, .starts = 4, .swarm = .off, .replay_every = null };
    const seeds = [_]u64{ 1, 70, 84 };
    var alone: [seeds.len]S.ExploredScheduled = undefined;
    for (&alone, seeds) |*each, seed| each.* = try S.exploreScheduled(gpa, io, &mk, &.{seed}, budget);
    defer for (alone) |each| each.deinit();
    const vault: S.Point = .{ .view = .Vault };
    try expect(!alone[0].coverage.has(vault) and alone[1].coverage.has(vault) and alone[2].coverage.has(vault));

    const found = try S.exploreScheduled(gpa, io, &mk, &seeds, budget);
    defer found.deinit();
    try expect(found.violation == null);
    const coverage = found.coverage;
    // A list of one is the exploration of its seed: each says so in the coverage of all.
    try expectEqual(seeds.len, coverage.explorations.len);
    var rounds: usize = 0;
    for (coverage.explorations, seeds, alone) |e, seed, each| {
        try expectEqual(seed, e.seed);
        try expectEqual(each.coverage.rounds, e.rounds);
        try expectEqual(each.coverage.reached.len, e.reached);
        try expectEqual(1, each.coverage.explorations.len);
        for (each.coverage.reached) |r| try expect(r.seed == seed and r.seeds == 1);
        rounds += e.rounds;
    }
    try expectEqual(rounds, coverage.rounds);

    // The vault is reached by two seeds of three, with the shorter prefix of the two.
    const reached = coverage.find(vault).?;
    try expectEqual(2, reached.seeds);
    const seventy = alone[1].coverage.find(vault).?.prefix;
    const eighty_four = alone[2].coverage.find(vault).?.prefix;
    try expectEqual(@as(u64, if (eighty_four.replays < seventy.replays) 84 else 70), reached.seed);
    try expectEqual(@min(seventy.replays, eighty_four.replays), reached.prefix.replays);
    var seen: std.EnumSet(Lottery.L.View) = .empty;
    const watching: Lottery.Make = .{ .seen = &seen };
    const course = try coursePrefix(S, &watching, reached, .{ .swarm = .off, .replay_log = false });
    course.deinit();
    try expect(seen.contains(.Vault));

    // A point is missed where every seed missed it, and reached where one reached it.
    for (S.points) |p| {
        var by: usize = 0;
        for (alone) |each| by += @intFromBool(each.coverage.has(p));
        try expectEqual(by != 0, coverage.has(p));
        if (coverage.find(p)) |r| try expectEqual(by, r.seeds);
    }
    try expectEqual(S.points.len, coverage.reached.len + coverage.missed.len);
}

test "an exploration says how thin its coverage is: the points fewer seeds reached" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Lottery.S;
    const mk: Lottery.Make = .{};
    const budget: S.Budget = .{ .rounds = 10, .messages = 20, .starts = 4, .swarm = .off, .replay_every = null };
    const found = try S.exploreScheduled(gpa, io, &mk, &.{ 1, 70, 84 }, budget);
    defer found.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try found.coverage.writeThin(&out.writer, 3);
    const text = out.written();
    const vault = found.coverage.find(.{ .view = .Vault }).?;
    const line = try gpa.print("    .{{ .view = .Vault }}, // 2 of 3 seeds; the prefix of seed {d}, {d} messages\n", .{
        vault.seed,
        vault.prefix.replays,
    });
    defer gpa.free(line);
    try expectContains(text, line);
    // A point every seed reached is not listed, and each line is one point.
    var lines: usize = 0;
    for (found.coverage.reached) |r| {
        const point = try gpa.print("    {f},", .{r.point});
        defer gpa.free(point);
        try expectEqual(r.seeds < 3, std.mem.indexOf(u8, text, point) != null);
        lines += @intFromBool(r.seeds < 3);
    }
    try expectEqual(lines, std.mem.count(u8, text, "\n"));
    try expect(lines != 0);

    // Fewer than one seed reached none of them.
    var none: std.Io.Writer.Allocating = .init(gpa);
    defer none.deinit();
    try found.coverage.writeThin(&none.writer, 1);
    try expectEqual(0, none.written().len);
}

test "of the seeds that find a violation, the first in the list names it, on every run" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Plain;
    // Op.Flip turns `ok` off, which every seed finds.
    const mk: Maker(plain) = .{ .bug = .flips, .always_ok = true };
    const budget: S.Budget = .{ .rounds = 40, .messages = 30 };
    for ([_][2]u64{ .{ 5, 9 }, .{ 9, 5 } }) |seeds| {
        var alone: [2]S.ExploredScheduled = undefined;
        for (&alone, seeds) |*each, seed| {
            each.* = try S.exploreScheduled(gpa, io, &mk, &.{seed}, budget);
            if (each.violation == null) return error.TestExpectedViolation;
        }
        defer for (alone) |each| each.deinit();
        const first = alone[0].violation.?;
        try expect(!uim.typed.eql(first.history, alone[1].violation.?.history));
        for (0..3) |_| {
            const found = try S.exploreScheduled(gpa, io, &mk, &seeds, budget);
            defer found.deinit();
            const v = found.violation orelse return error.TestExpectedViolation;
            try expectEqual(seeds[0], v.round.?.seed);
            try expectEqualStrings(first.problem, v.problem);
            try expect(uim.typed.eql(first.round, v.round));
            try expect(uim.typed.eql(first.history, v.history));
        }
    }
}

test "the violation of several seeds owns all its memory, where the allocator grows nothing in place" {
    if (!sim.Scheduled.supported) return error.SkipZigTest;
    const S = Plain;
    const mk: Maker(plain) = .{ .bug = .flips, .always_ok = true };
    // Whether an arena grows a block in place or takes a new one goes by what lies beside it,
    // which the other threads move; one that never grows in place takes a new block each time.
    var failing: std.testing.FailingAllocator = .init(gpa, .{ .resize_fail_index = 0 });
    const budget: S.Budget = .{ .rounds = 40, .messages = 30 };
    const found = try S.exploreScheduled(failing.allocator(), io, &mk, &.{ 5, 9 }, budget);
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expectEqual(5, v.round.?.seed);
    try expectEqualStrings("ok is off", v.problem);
}
