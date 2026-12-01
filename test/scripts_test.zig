//! Scripts (`Simulation(M).Script`, architecture.md section 5.1): the steps of a session named by
//! what they are, which the world answers as it answers any session, and whose end an exploration
//! goes on from.
//!
//! The machine is a vault behind a dial. Each `dial` turns it to the digit of its payload, an
//! effect `Turn` whose world clicks or slips by a coin of its own, or as it is aimed (`Aim`);
//! four clicks on the digits of the code, in a row, open the vault. In the vault, `count` asks
//! for `Count`, which jams now and then (`Count.Jammed`, a view of its own), `sign` needs its note
//! to say the word no maker of values makes, `bolt` counts and then bolts the door, one call of
//! two effects, and `smash` breaks the vault, which a planted world takes for a violation. A
//! random session of a small budget never comes to the vault, nor an exploration of a small
//! budget without the script.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;
const io = std.testing.io;
const Scheduled = uim.sim.Scheduled;

pub const Digit = struct { digit: u8 };
pub const Turned = struct { opened: bool };
pub const NoteFields = struct { text: ?[]const u8 = null };
pub const State = struct { open: bool };

pub const conditions = struct {
    pub fn isOpen(open: bool) bool {
        return open;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.Door),
    .state = State,
    .conditions = &.{.{ .name = .isOpen, .reads = &.{.state(.open)} }},
    .holds = conditions,
    .forms = &.{.{ .name = .Note, .type = NoteFields }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .other_errors = &.{.@"Count.Jammed"},
    .errors = &.{.{ .name = .any, .do = .stay }},
    .routes = &.{.{ .name = .Opened, .cases = &.{.{ .when = .isOpen, .do = .to(.Vault) }}, .otherwise = .stay }},
    .views = &.{
        .{ .name = .Door, .kind = .main, .global = true, .actions = &.{
            .{ .name = .dial, .do = .to(.@"Op.Dial"), .payload = Digit },
            .{ .name = .knock, .do = .stay },
        } },
        .{ .name = .Vault, .kind = .dialog, .form = .Note, .actions = &.{
            .{ .name = .count, .do = .to(.@"Op.Count") },
            .{ .name = .sign, .do = .stay, .valid_form = true },
            .{ .name = .bolt, .do = .to(.@"Op.Bolt") },
            .{ .name = .smash, .do = .to(.@"Op.Smash") },
            .{ .name = .leave, .do = .back },
        } },
        .{ .name = .Jammed, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Dial", .then = .to(.Opened), .request = Digit, .effects = &.{.Turn} },
        .{
            .name = .@"Op.Count",
            .then = .stay,
            .effects = &.{.Count},
            .errors = &.{.{ .name = .@"Count.Jammed", .do = .to(.Jammed) }},
        },
        .{ .name = .@"Op.Bolt", .then = .stay, .effects = &.{ .Count, .Bolt } },
        .{ .name = .@"Op.Smash", .then = .stay, .effects = &.{.Break} },
    },
    .effects = &.{
        .{ .name = .Turn, .request = Digit, .result = Turned },
        .{ .name = .Count },
        .{ .name = .Bolt },
        .{ .name = .Break },
    },
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

/// The digits that open the vault, in order.
const code = [_]u8{ 3, 1, 4, 1 };

/// The app core and the world of the vault.
const Vault = struct {
    gpa: Allocator,
    runtime: *Rt,
    world: S.World,
    forms: uim.FormStore(M),
    planted: bool,
    /// The app core: the vault opened.
    open: bool = false,
    /// The world: how many digits of the code clicked in a row, whether it broke, how often it
    /// changed from outside, and its coin.
    clicked: usize = 0,
    broken: bool = false,
    changes: usize = 0,
    prng: std.Random.DefaultPrng = .init(0),

    /// The ends of a turn of the dial a session may aim it at.
    pub const Aim = enum { click, slip };

    pub fn aims(comptime effect: M.Effect) []const Aim {
        return if (effect == .Turn) &.{ .click, .slip } else &.{};
    }

    pub fn destroy(v: *Vault) void {
        v.forms.deinit();
        v.runtime.destroy();
        v.gpa.destroy(v);
    }

    pub fn state(v: *const Vault, _: Allocator, _: []const Rt.Running) State {
        return .{ .open = v.open };
    }

    pub fn prepare(_: *const Vault, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        if (comptime op != .@"Op.Dial") return .{ .request = {} };
        var fields: M.Context = .{};
        uim.typed.merge(&fields, call.action);
        return .{ .request = .{ .digit = fields.digit orelse 0 } };
    }

    pub fn step(
        v: *Vault,
        _: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        const l = last orelse return switch (op) {
            .@"Op.Dial" => .{ .Turn = .{ .digit = call.request.digit } },
            .@"Op.Count", .@"Op.Bolt" => .{ .Count = {} },
            .@"Op.Smash" => .{ .Break = {} },
        };
        switch (l) {
            inline else => |ended, effect| switch (ended) {
                .failure => |err| return .{ .fail = err },
                .result => |result| {
                    // The door is bolted once it was counted.
                    if (comptime op == .@"Op.Bolt" and std.mem.eql(u8, @tagName(effect), "Count")) {
                        return .{ .Bolt = {} };
                    }
                    if (comptime std.mem.eql(u8, @tagName(effect), "Turn")) if (result.opened) {
                        v.open = true;
                    };
                    return .done;
                },
            },
        }
    }

    pub fn edit(v: *Vault, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        v.forms.edit(form, fields);
    }

    pub fn onOpen(
        v: *Vault,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        v.forms.openFor(view, params);
    }

    pub fn onClose(v: *Vault, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view)) |form| v.forms.close(form);
    }

    /// The note is valid where it says the word.
    pub fn validate(v: *const Vault, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        const fields = v.forms.get(form).?;
        const says = std.mem.eql(u8, fields.text orelse "", "open sesame");
        return .{ .fields = fields, .errors = .{ .text = if (says) null else "Say the word" } };
    }

    pub fn begin(v: *Vault, seed: u64) !void {
        v.prng = .init(seed);
    }

    /// A turn clicks or slips as it is aimed, or by the world's coin; a click on the next digit
    /// of the code moves on, and any other turn starts again.
    pub fn execute(v: *Vault, _: Allocator, comptime effect: M.Effect, job: *S.Job) !M.ResultOf(effect) {
        switch (effect) {
            .Turn => {
                const aim = job.aimedAt(Aim) orelse if (v.prng.random().boolean()) Aim.click else Aim.slip;
                job.endAs(aim);
                const digit = job.request.effect.?.Turn.digit;
                if (aim == .click and digit == code[v.clicked]) v.clicked += 1 else v.clicked = 0;
                const opened = v.clicked == code.len;
                if (opened) v.clicked = 0;
                return .{ .opened = opened };
            },
            .Count, .Bolt => {},
            .Break => v.broken = true,
        }
    }

    pub fn disturb(v: *Vault, _: Allocator, _: std.Random) !S.Disturbed {
        v.changes += 1;
        return .changed;
    }

    /// The changes from outside a script names: someone spins the dial back, and the clicks in
    /// a row so far count for nothing.
    pub const Change = enum { spun_back };

    pub fn disturbAs(v: *Vault, _: Allocator, change: Change) !S.Disturbed {
        switch (change) {
            .spun_back => {
                if (v.clicked == 0) return .unchanged;
                v.clicked = 0;
                v.changes += 1;
                return .changed;
            },
        }
    }

    pub fn check(v: *Vault, _: *const S.Simulator, _: *const Rt.Shown, problems: *uim.sim.Problems) !void {
        if (v.planted and v.broken) try problems.add("the vault broke", .{});
    }

    fn create(a: Allocator, breaks: bool) !*Vault {
        const v = try a.create(Vault);
        v.* = .{ .gpa = a, .runtime = undefined, .world = .of(v), .forms = .init(a), .planted = breaks };
        v.runtime = Rt.create(a, .of(v));
        return v;
    }
};

/// Into the vault: the four digits, each turn aimed at a click, and the word written in the note.
const into: S.Script = .{
    .name = "into the vault, the word written",
    .seed = 7,
    .steps = &.{
        .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 3 } } } },
        .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
        .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 1 } } } },
        .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
        .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 4 } } } },
        .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
        .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 1 } } } },
        .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
        .settle,
        .{ .change = .{ .seed = 1 } },
        .{ .fill = .{ .form = .Note } },
        .{ .edit = .{ .fields = .{ .Note = .{ .text = "open sesame" } } } },
    },
};

/// Into the vault, and bolted: the count of the bolt ended as the shell, and the bolt held, so its
/// call waits at the bolt past the script, where a report late for the count reaches the runtime.
const bolted: S.Script = .{
    .name = "into the vault, the bolt held after its count",
    .seed = into.seed,
    .steps = into.steps ++ &[_]S.Step{
        .{ .send = .{ .action = .bolt } },
        .{ .effect = .{ .effect = .Count } },
        .{ .hold = .Bolt },
    },
};

/// The makers: one with the script, one with none, one whose world takes a vault that broke for a
/// violation, and one with the script that holds the bolt.
const Bolted = struct {
    pub const scripts = [_]S.Script{bolted};

    pub fn make(_: *const Bolted, a: Allocator) !*Vault {
        return Vault.create(a, false);
    }
};

const Scripted = struct {
    pub const scripts = [_]S.Script{into};

    pub fn make(_: *const Scripted, a: Allocator) !*Vault {
        return Vault.create(a, false);
    }
};

const Plain = struct {
    pub fn make(_: *const Plain, a: Allocator) !*Vault {
        return Vault.create(a, false);
    }
};

const Planted = struct {
    pub const scripts = [_]S.Script{into};

    pub fn make(_: *const Planted, a: Allocator) !*Vault {
        return Vault.create(a, true);
    }
};

const scripted: Scripted = .{};
const plain: Plain = .{};
const planted: Planted = .{};
const bolted_maker: Bolted = .{};

fn unexpected(problem: []const u8) error{TestUnexpectedViolation} {
    std.debug.print("{s}\n", .{problem});
    return error.TestUnexpectedViolation;
}

test "a script reaches the vault, which random sessions of a small budget never come to" {
    if (!Scheduled.supported) return error.SkipZigTest;
    for (0..64) |seed| {
        const course = try S.courseScheduled(gpa, &plain, seed, 30);
        defer course.deinit();
        if (course.problem) |p| return unexpected(p);
        try expect(!course.reached.has(.{ .view = .Vault }));
    }
    const course = try S.courseScript(gpa, &scripted, &into, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    try expect(course.reached.has(.{ .view = .Vault }));
    try expect(course.reached.has(.{ .valid = .Note }));
    try expect(course.reached.has(.changed));
    // The script takes the same course again, and goes on as a session of its seed does.
    const again = try S.courseScript(gpa, &scripted, &into, 0, .{});
    defer again.deinit();
    try expect(course.eql(&again));
    const on = try S.courseScript(gpa, &scripted, &into, 40, .{});
    defer on.deinit();
    if (on.problem) |p| return unexpected(p);
    try expect(on.history.len > course.history.len);
}

test "a script whose step can't be taken fails, naming the step and what was shown" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const unoffered: S.Script = .{ .name = "counts at the door", .steps = &.{.{ .send = .{ .action = .count } }} };
    const course = try S.courseScript(gpa, &plain, &unoffered, 0, .{});
    defer course.deinit();
    const problem = course.problem orelse return error.TestExpectedViolation;
    try expectEqualStrings(
        "the script \"counts at the door\" can't take its step 1 of 1, send count: count is not offered; " ++
            "shown: Door offers quit dial knock",
        problem,
    );
    const unasked: S.Script = .{ .name = "turns no dial", .steps = &.{
        .{ .send = .{ .action = .knock } },
        .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
    } };
    const never = try S.courseScript(gpa, &plain, &unasked, 0, .{});
    defer never.deinit();
    const why = never.problem orelse return error.TestExpectedViolation;
    const named = "step 2 of 2, end Turn as case 0 of the world's Aim: no call asked for Turn";
    try expect(std.mem.indexOf(u8, why, named) != null);
}

/// The vault is open on top, and its world changed from outside: a check of a script, which
/// reads the world and what was shown.
fn inVault(a: Allocator, world: *anyopaque, _: *Rt, shown: *const Rt.Shown) Allocator.Error!?[]const u8 {
    const v: *Vault = @ptrCast(@alignCast(world));
    const top = shown.windows[0].top().?.view;
    if (top != .Vault) return try std.fmt.allocPrint(a, "{t} is on top", .{top});
    if (v.changes == 0) return "the world never changed";
    return null;
}

test "a script checks what must hold at a step, and one that doesn't fails naming the step and what was shown" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const check: S.Step = .{ .check = .{ .what = "the vault is open", .problem = inVault } };
    var steps: [into.steps.len + 1]S.Step = undefined;
    @memcpy(steps[0..into.steps.len], into.steps);
    steps[into.steps.len] = check;
    const checked: S.Script = .{ .name = "into the vault, checked", .seed = into.seed, .steps = &steps };
    // A check sends nothing.
    try expectEqual(into.messages(), checked.messages());
    const course = try S.courseScript(gpa, &plain, &checked, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    // The same course as the script without the check.
    const unchecked = try S.courseScript(gpa, &plain, &into, 0, .{});
    defer unchecked.deinit();
    try expect(course.eql(&unchecked));

    const at_door: S.Script = .{
        .name = "checks at the door",
        .steps = &.{ .{ .send = .{ .action = .knock } }, check },
    };
    const failed = try S.courseScript(gpa, &plain, &at_door, 0, .{});
    defer failed.deinit();
    const problem = failed.problem orelse return error.TestExpectedViolation;
    try expectEqualStrings(
        "the script \"checks at the door\" can't take its step 2 of 2, check that the vault is open: " ++
            "Door is on top; shown: Door offers quit dial knock",
        problem,
    );
}

/// The door is on top: the vault stayed shut.
fn atDoor(a: Allocator, _: *anyopaque, _: *Rt, shown: *const Rt.Shown) Allocator.Error!?[]const u8 {
    const top = shown.windows[0].top().?.view;
    if (top != .Door) return try std.fmt.allocPrint(a, "{t} is on top", .{top});
    return null;
}

/// Three digits of the code dialled, each turn aimed at a click.
const three_clicks = [_]S.Step{
    .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 3 } } } },
    .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
    .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 1 } } } },
    .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
    .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 4 } } } },
    .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
    .settle,
};

/// The last digit of the code dialled, its turn aimed at a click, and the vault held shut.
const last_click = [_]S.Step{
    .{ .send = .{ .action = .dial, .payload = .{ .Digit = .{ .digit = 1 } } } },
    .{ .effect = .{ .effect = .Turn, .end = .as(Vault.Aim.click) } },
    .settle,
    .{ .check = .{ .what = "the vault stayed shut", .problem = atDoor } },
};

test "a script names a change from outside by what it is, and a replay makes it again" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const spun: S.Script = .{
        .name = "three clicks, the dial spun back, and the last",
        .seed = into.seed,
        .steps = &three_clicks ++ &[_]S.Step{.{ .change = .as(Vault.Change.spun_back) }} ++ &last_click,
    };
    const course = try S.courseScript(gpa, &plain, &spun, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    try expect(course.reached.has(.changed));
    // The history holds the change by its case, and replays to the same end.
    var named = false;
    for (course.history) |entry| if (entry == .change) {
        try expectEqual(S.Change.as(Vault.Change.spun_back), entry.change);
        named = true;
    };
    try expect(named);
    if (try S.replayHosted(gpa, &plain, course.history)) |v| {
        defer v.deinit();
        return unexpected(v.problem);
    }
    // Without the change, the last click opens the vault, and the script's check fails.
    const unspun: S.Script = .{ .name = "four clicks", .seed = into.seed, .steps = &three_clicks ++ &last_click };
    const opened = try S.courseScript(gpa, &plain, &unspun, 0, .{});
    defer opened.deinit();
    const problem = opened.problem orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, problem, "check that the vault stayed shut: Vault is on top") != null);
}

test "a change a script names that the world can't make now, or doesn't name, is a step that can't be taken" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const at_once: S.Script = .{ .name = "spins a dial never turned", .steps = &.{
        .{ .send = .{ .action = .knock } },
        .{ .change = .as(Vault.Change.spun_back) },
    } };
    const course = try S.courseScript(gpa, &plain, &at_once, 0, .{});
    defer course.deinit();
    try expectEqualStrings(
        "the script \"spins a dial never turned\" can't take its step 2 of 2, change from outside, case 0 of " ++
            "the world's Change: the world did not change; shown: Door offers quit dial knock",
        course.problem orelse return error.TestExpectedViolation,
    );
    const unnamed: S.Script = .{ .name = "names no change", .steps = &.{
        .{ .send = .{ .action = .knock } },
        .{ .change = .{ .named = 1 } },
    } };
    const none = try S.courseScript(gpa, &plain, &unnamed, 0, .{});
    defer none.deinit();
    const why = none.problem orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, why, "the world names no such case of its Change") != null);
}

test "a script fails an effect with an error, and its route shows the view of the error" {
    if (!Scheduled.supported) return error.SkipZigTest;
    var steps: [into.steps.len + 2]S.Step = undefined;
    @memcpy(steps[0..into.steps.len], into.steps);
    steps[into.steps.len] = .{ .send = .{ .action = .count } };
    steps[into.steps.len + 1] = .{ .effect = .{ .effect = .Count, .end = .{ .fail = .@"Count.Jammed" } } };
    const jams: S.Script = .{ .name = "jams the count", .seed = into.seed, .steps = &steps };
    const course = try S.courseScript(gpa, &plain, &jams, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    try expect(course.reached.has(.{ .view = .Jammed }));
    try expect(course.reached.has(.{ .op_error = .{ .op = .@"Op.Count", .@"error" = .@"Count.Jammed" } }));
}

const budget: S.Budget = .{ .rounds = 150, .messages = 12 };

test "the exploration goes on from the end of a script, and reaches what is behind it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const without = try S.exploreScheduled(gpa, io, &plain, &.{1}, budget);
    defer without.deinit();
    if (without.violation) |v| return unexpected(v.problem);
    try expect(!without.coverage.has(.{ .view = .Vault }));

    const with = try S.exploreScheduled(gpa, io, &scripted, &.{1}, budget);
    defer with.deinit();
    if (with.violation) |v| return unexpected(v.problem);
    for ([_]S.Point{
        .{ .view = .Vault },
        .{ .action = .{ .view = .Vault, .action = .sign } },
        .{ .action = .{ .view = .Vault, .action = .count } },
        .{ .view = .Jammed },
    }) |p| {
        const r = with.coverage.find(p) orelse {
            std.debug.print("not reached: {f}\n", .{p});
            return error.TestExpectedPoint;
        };
        // What is behind the script has a prefix that names it, and that replays its messages.
        try expectEqual(0, r.prefix.script.?);
        try expectEqual(r.prefix.at + Scripted.scripts[0].messages(), r.prefix.replays);
    }
    // The thin coverage says how many messages a prefix replays, its script's among them.
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try with.coverage.writeThin(&out.writer, 2);
    const vault = with.coverage.find(.{ .view = .Vault }).?;
    const line = try std.fmt.allocPrint(gpa, ".{{ .view = .Vault }}, // 1 of 1 seeds; the prefix of seed 1, " ++
        "{d} messages after the maker's scripts[0]\n", .{vault.prefix.replays});
    defer gpa.free(line);
    try expect(std.mem.indexOf(u8, out.written(), line) != null);
}

test "a violation behind a script names its script, and runs again and replays to it" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const found = try S.exploreScheduled(gpa, io, &planted, &.{1}, budget);
    defer found.deinit();
    const v = found.violation orelse return error.TestExpectedViolation;
    try expectEqualStrings("the vault broke", v.problem);
    const round = v.round.?;
    try expectEqual(0, round.script.?);
    const script = &Planted.scripts[0];
    const again = try S.courseScriptTurns(gpa, &planted, script, round.turns, round.messages, round.options);
    defer again.deinit();
    try expectEqualStrings("the vault broke", again.problem.?);
    const replayed = (try S.replayHosted(gpa, &planted, v.history)) orelse return error.TestExpectedViolation;
    defer replayed.deinit();
    try expectEqualStrings("the vault broke", replayed.problem);
}

test "a script holds an effect past its end, and a step that holds what no call asked for fails" {
    if (!Scheduled.supported) return error.SkipZigTest;
    const course = try S.courseScript(gpa, &plain, &bolted, 0, .{});
    defer course.deinit();
    if (course.problem) |p| return unexpected(p);
    // The bolt held is answered as the session ends, and the call of the bolt ends.
    try expect(course.reached.has(.{ .result = .Bolt }));
    try expect(course.reached.has(.{ .ended = .@"Op.Bolt" }));
    // The hold sends no message: the script's messages are those of `into` and two.
    try expectEqual(into.messages() + 2, bolted.messages());

    const unasked: S.Script = .{ .name = "holds no bolt", .steps = &.{
        .{ .send = .{ .action = .knock } },
        .{ .hold = .Bolt },
    } };
    const never = try S.courseScript(gpa, &plain, &unasked, 0, .{});
    defer never.deinit();
    const why = never.problem orelse return error.TestExpectedViolation;
    try expect(std.mem.indexOf(u8, why, "step 2 of 2, hold Bolt: no call asked for Bolt") != null);
}

test "behind a script that holds an effect, a report late for the step its call left is refused as stale" {
    if (!Scheduled.supported) return error.SkipZigTest;
    // Behind the script that stops in the vault, a round sends `bolt` and comes to a late report
    // for the count only where the count and the bolt are both the shell's by its coins: not in
    // these rounds.
    const few: S.Budget = .{ .rounds = 24, .messages = 12 };
    const by_chance = try S.exploreScheduled(gpa, io, &scripted, &.{1}, few);
    defer by_chance.deinit();
    if (by_chance.violation) |v| return unexpected(v.problem);
    try expect(!by_chance.coverage.has(.{ .stale = .Count }));
    // Behind the script that holds the bolt, the count's report comes late in a round from its end.
    const found = try S.exploreScheduled(gpa, io, &bolted_maker, &.{1}, few);
    defer found.deinit();
    if (found.violation) |v| return unexpected(v.problem);
    const r = found.coverage.find(.{ .stale = .Count }) orelse return error.TestExpectedPoint;
    try expectEqual(0, r.prefix.script.?);
}
