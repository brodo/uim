//! A value that says what a log holds of it
//! (docs/adr/0249-a-value-says-what-a-log-holds-of-it.md): a type of a machine that declares
//! `pub fn logged(x: T) T` is written to a log as `logged(x)` and hashed so in the check of each
//! line. `uim.Secret`, a text whose `logged` keeps only whether it is empty, is a field of the
//! form of a sign-in dialog, whose submit asks for an effect that carries it. The log of a
//! session that types a password holds no part of it, and replays with every check agreeing;
//! an app core that words an error by the password's length replays otherwise, at the edit
//! that typed it. The simulator types a secret as it types a text, and its trace of a session
//! holds what a log holds of it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

const Secret = uim.Secret;

pub const Login = struct {
    user: ?[]const u8 = null,
    password: ?Secret = null,
};

/// What the effect of a sign-in asks for.
pub const Credentials = struct { user: []const u8, password: Secret };

pub const State = struct { signed_in: bool = false };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .forms = &.{.{ .name = .Login, .type = Login }},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .signIn, .do = .to(.SignIn) }} },
        .{ .name = .SignIn, .kind = .dialog, .form = .Login, .actions = &.{
            .{ .name = .submit, .do = .to(.@"Op.SignIn"), .valid_form = true },
            .{ .name = .cancel, .do = .back },
        } },
    },
    .operations = &.{.{ .name = .@"Op.SignIn", .then = .home, .effects = &.{.SignIn} }},
    .effects = &.{.{ .name = .SignIn, .request = Credentials }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const Log = uim.MessageLog(M);
const One = @import("one_window.zig").OneWindow(M);

/// The app core. A password is required; `by_length` words its error by the password's length,
/// which a log does not keep.
const Core = struct {
    forms: uim.FormStore(M) = .init(gpa),
    signed_in: bool = false,
    by_length: bool = false,
    /// Set where an edit hands the core the password itself.
    saw_password: ?*bool = null,

    fn deinit(c: *Core) void {
        c.forms.deinit();
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .signed_in = c.signed_in };
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last != null) {
            c.signed_in = true;
            return .done;
        }
        const login = c.forms.get(.Login).?;
        return .{ .SignIn = .{ .user = login.user orelse "", .password = login.password.? } };
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        if (fields.password) |p| if (std.mem.eql(u8, p.text, password)) if (c.saw_password) |saw| {
            saw.* = true;
        };
        c.forms.edit(form, fields);
    }

    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view)) |form| c.forms.close(form);
    }

    pub fn validate(c: *const Core, a: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = c.forms.get(form).?;
        const typed = if (fields.password) |p| p.text else "";
        const why: ?[]const u8 = if (typed.len == 0)
            "Enter a password"
        else if (c.by_length and typed.len < 8)
            must(std.fmt.allocPrint(a, "{d} letters, at least 8", .{typed.len}))
        else
            null;
        return .{ .fields = fields, .errors = .{ .password = why } };
    }
};

/// A password no part of which, two bytes or longer, is in a log's JSON or in its hashes, which
/// are lowercase hex.
const password = "Qx!9vZ%kW#yP";

/// A session of `core`, recorded into `out`: the dialog opens, the user is typed, the password
/// is typed a letter at a time, cleared and typed again, and the submit asks for the effect
/// with it, which succeeds.
fn session(core: *Core, out: *std.Io.Writer.Allocating) !void {
    const rt = One.create(gpa, .of(core));
    defer rt.destroy();
    var log: Log = .init(&out.writer, {});
    rt.inner.recorder = log.recorder();
    _ = rt.start();
    _ = rt.send(.signIn, {}, null);
    _ = rt.edit(.{ .Login = .{ .user = "ada" } }, null);
    for (1..password.len + 1) |n| _ = rt.edit(.{ .Login = .{ .password = .{ .text = password[0..n] } } }, null);
    // Cleared, the form says a password is required: whether it is empty decides.
    const cleared = rt.edit(.{ .Login = .{ .password = .{ .text = "" } } }, null).shown;
    try expect(!cleared.form.?.checked.Login.valid());
    const typed = rt.edit(.{ .Login = .{ .password = .{ .text = password } } }, null).shown;
    try expect(typed.form.?.checked.Login.valid());
    try expectEqualStrings(password, typed.form.?.checked.Login.fields.password.?.text);
    _ = rt.send(.submit, {}, null);
    const started = rt.takeStarted();
    try expectEqual(1, started.len);
    // The request the executor is handed holds the password itself.
    try expectEqualStrings(password, started[0].effect.?.SignIn.password.text);
    try expectEqualStrings("ada", started[0].effect.?.SignIn.user);
    _ = rt.resolve(started[0].call.id, started[0].step, .{ .result = .SignIn });
    try expectEqual(.Home, rt.top().?.view);
    try expect(core.signed_in);
    rt.inner.recorder = null;
    try expect(!log.failed);
}

/// Does `text` hold no part of the password two bytes or longer?
fn expectNoPartOfPassword(text: []const u8) !void {
    for (0..password.len) |from| for (from + 2..password.len + 1) |to| {
        if (std.mem.indexOf(u8, text, password[from..to]) != null) {
            std.debug.print("the log holds \"{s}\":\n{s}\n", .{ password[from..to], text });
            return error.TestPasswordInLog;
        }
    };
}

test "a log holds no part of a secret, only whether it is empty, and a replay agrees at every check" {
    var core: Core = .{};
    defer core.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try session(&core, &out);
    const text = out.written();
    try expectNoPartOfPassword(text);
    // An edit of the password holds what `logged` keeps: "•", or the empty text.
    try expect(std.mem.indexOf(u8, text, "\"password\":{\"text\":\"•\"}") != null);
    try expect(std.mem.indexOf(u8, text, "\"password\":{\"text\":\"\"}") != null);

    // A fresh core is handed "•" for the password, and every check agrees with the recorded one.
    var read = try Log.Reader.init(gpa, text);
    defer read.deinit();
    var fresh: Core = .{};
    defer fresh.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    var out_again: std.Io.Writer.Allocating = .init(gpa);
    defer out_again.deinit();
    var log_again: Log = .init(&out_again.writer, read.settings.?);
    again.recorder = log_again.recorder();
    var replay = try read.replaying(again);
    var count: usize = 0;
    while (try replay.next()) |r| : (count += 1) {
        if (r.differs) |part| {
            std.debug.print("message {d} differs in its {t}: {s}\n", .{ r.index, part, r.text });
            return error.TestUnexpectedDifference;
        }
    }
    again.recorder = null;
    // start, signIn, the user, the password a letter at a time, cleared, typed, submit, its result
    try expectEqual(3 + password.len + 2 + 2, count);
    try expect(fresh.signed_in);
    // The replay, recorded, writes the same log: what it was handed is what `logged` keeps.
    try expectEqualStrings(text, out_again.written());
}

test "an app core that decides by a secret's length replays otherwise, at the edit that typed it" {
    var core: Core = .{ .by_length = true };
    defer core.deinit();
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try session(&core, &out);
    const text = out.written();
    try expectNoPartOfPassword(text);

    var read = try Log.Reader.init(gpa, text);
    defer read.deinit();
    var fresh: Core = .{ .by_length = true };
    defer fresh.deinit();
    const again = Rt.create(gpa, .of(&fresh));
    defer again.destroy();
    var replay = try read.replaying(again);
    while (try replay.next()) |_| {}
    // The first letter: the session's core found no fault with it, the replay's is handed "•",
    // three bytes, and words the error "3 letters, at least 8". The event of that edit differs.
    const differed = replay.differed orelse return error.TestExpectedDifference;
    try expectEqual(3, differed.index);
    try expectEqual(.event, differed.part);
    const shown = again.oneEvent(again.refresh()).shown;
    try expectEqualStrings("3 letters, at least 8", shown.form.?.checked.Login.errors.password.?);
}

test "a secret field crosses the C ABI as a struct of its text, and the header declares it so" {
    uim.cabi.requireLayouts(M.crossing);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const login: Login = .{ .user = "ada", .password = .{ .text = password } };
    const held = try uim.cabi.write(a, login);
    try expectEqual(1, held.has_password);
    try expectEqualStrings(password, std.mem.span(held.password.text.?));
    var why: []const u8 = "";
    const back = try uim.cabi.read(Login, a, &held, &why);
    try expectEqualStrings(password, back.password.?.text);
    // The header has the library's secret as the struct <prefix>_Secret of its text, by which a
    // shell knows a secret field, and the field and its edit by it.
    var header: std.Io.Writer.Allocating = .init(gpa);
    defer header.deinit();
    try uim.header.write(M, "s", &header.writer);
    const h = header.written();
    try expect(std.mem.indexOf(u8, h, "typedef struct s_Secret s_Secret;") != null);
    try expect(std.mem.indexOf(u8, h, "struct s_Secret {\n    const char *text;\n};") != null);
    try expect(std.mem.indexOf(u8, h, "uint8_t has_password;\n    s_Secret password;") != null);
    try expect(std.mem.indexOf(u8, h, "uint64_t revision, const s_Secret *value)") != null);
}

test "logged is a projection, and a value of a type without it is itself" {
    const typed = uim.typed;
    const secret: Secret = .{ .text = password };
    try expectEqualStrings("•", typed.logged(secret).text);
    try expectEqualStrings("•", typed.logged(typed.logged(secret)).text);
    try expectEqualStrings("", typed.logged(Secret{ .text = "" }).text);
    const login: Login = .{ .user = "ada", .password = secret };
    // The hook is the type's: a struct that holds a secret is no secret itself, and is hashed
    // with its secret as a log holds it.
    try expectEqualStrings(password, typed.logged(login).password.?.text);
    const Of = struct {
        fn hashOf(x: anytype) u64 {
            var h: std.hash.Wyhash = .init(0);
            typed.hash(&h, x);
            return h.final();
        }
    };
    const other: Login = .{ .user = "ada", .password = .{ .text = "other" } };
    const empty: Login = .{ .user = "ada", .password = .{ .text = "" } };
    try expectEqual(Of.hashOf(login), Of.hashOf(other));
    try expect(Of.hashOf(login) != Of.hashOf(empty));
    try expectEqual(42, typed.logged(@as(u8, 42)));
}

const S = uim.sim.Simulation(M);

/// The core of a session the simulator drives, and its world, which gives the empty text and the
/// password for the field `password`.
const Simulated = struct {
    gpa: Allocator,
    core: Core,
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(s: *Simulated) void {
        s.runtime.destroy();
        s.core.deinit();
        s.gpa.destroy(s);
    }

    pub fn candidates(
        _: *Simulated,
        _: Allocator,
        _: S.Place,
        field: []const u8,
        _: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        if (!std.mem.eql(u8, field, "password")) return null;
        return .{ .bytes = &.{ "", password } };
    }

    const Make = struct {
        saw: *bool,
        /// The core words its error by the password's length.
        by_length: bool = false,

        pub fn make(mk: *const Make, a: Allocator) !*Simulated {
            const s = try a.create(Simulated);
            s.* = .{
                .gpa = a,
                .core = .{ .forms = .init(a), .saw_password = mk.saw, .by_length = mk.by_length },
                .runtime = undefined,
                .world = .of(s),
            };
            s.runtime = S.Rt.create(a, .of(&s.core));
            return s;
        }
    };
};

test "the simulator types a secret as a text, and its trace holds what a log holds of it" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var saw = false;
    const mk: Simulated.Make = .{ .saw = &saw };
    var trace: std.ArrayList(u8) = .empty;
    defer trace.deinit(gpa);
    for (0..16) |seed| {
        const course = try S.courseScheduled(gpa, &mk, seed, 40);
        defer course.deinit();
        if (course.problem) |problem| {
            std.debug.print("seed {d}: {s}\n", .{ seed, problem });
            return error.TestUnexpectedViolation;
        }
        for (course.history) |entry| {
            if (entry != .message) continue;
            const own = entry.message.own orelse continue;
            try trace.appendSlice(gpa, own.sent.what);
            try trace.append(gpa, '\n');
        }
    }
    // The core was handed the password, and the trace holds "•" and the empty text in its place.
    try expect(saw);
    try expectNoPartOfPassword(trace.items);
    try expect(std.mem.indexOf(u8, trace.items, "\"password\":{\"text\":\"•\"}") != null);
    try expect(std.mem.indexOf(u8, trace.items, "\"password\":{\"text\":\"\"}") != null);
}

test "an exploration replays each session through its log, and keeps a core that decides by what the log keeps" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var saw = false;
    const mk: Simulated.Make = .{ .saw = &saw };
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{1}, .{ .rounds = 60, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    // Its sessions typed the password, which every replay was handed as "•", and the core
    // decides only by whether it is empty.
    try expect(saw);
}

test "an exploration finds a core that decides by a secret's length, by the replay of a session's log" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    var saw = false;
    const mk: Simulated.Make = .{ .saw = &saw, .by_length = true };
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{1}, .{ .rounds = 60, .messages = 30 });
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    // The first edit that typed the password: the session's core found no fault with its twelve
    // letters, the replay's is handed "•" and words "3 letters, at least 8". The violation names
    // the message and holds its line, which holds what the log keeps of the password.
    const replayed = "replayed through its message log on a fresh core, message ";
    try expect(std.mem.startsWith(u8, v.problem, replayed));
    try expect(std.mem.indexOf(u8, v.problem, "led otherwise, in its event: {\"message\":{\"edit\":") != null);
    try expect(std.mem.indexOf(u8, v.problem, "\"password\":{\"text\":\"•\"}") != null);
    try expectNoPartOfPassword(v.problem);
    // Its round's session runs again to it, with the turns and the options it names.
    const round = v.round.?;
    try expect(round.options.replay_log);
    const again = try S.courseTurns(gpa, &mk, round.turns, round.messages, round.options);
    defer again.deinit();
    try expectEqualStrings(v.problem, again.problem.?);
    // Its history replays to it, recorded as a log and replayed through it.
    const replayed_again = try S.replayHosted(gpa, &mk, v.history) orelse return error.TestExpectedViolation;
    defer replayed_again.deinit();
    try expectEqualStrings(v.problem, replayed_again.problem);
    // An exploration that replays no round finds nothing.
    const unreplayed = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{1}, .{
        .rounds = 60,
        .messages = 30,
        .replay_every = null,
    });
    defer unreplayed.deinit();
    try expectEqual(null, unreplayed.violation);
}
