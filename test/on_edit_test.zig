//! An action an edit of a field sends (`on_edit`, ui-machine-format.md, sections 3.1 and 8):
//! `FindPanel`, a dialog with the form `Find`, whose action `find.text.edited` an edit of the
//! field `text` sends, with the text as its payload, to `Op.Find`, a concurrent read that waits a
//! moment (`uim.Wait`) and then searches; and `find.scope.edited`, which an edit of `scope` sends,
//! and which stays.
//!
//! - The shell sends the edit alone: the runtime takes the action in the message of the edit,
//!   where it is available, and never offers it; a send of it is rejected.
//! - An edit typed while the read of the one before waits replaces it, and the last text alone
//!   is searched; through a host, `uim.host.wait` ends the replaced wait at once.
//! - The checks hold the payload to the field, and the action to a `do` that leads to no view.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

pub const State = struct { open: bool = true };
pub const Scope = enum { book, library };
pub const FindFields = struct {
    text: ?[]const u8 = null,
    scope: ?Scope = null,
    limit: ?u16 = null,
    password: ?uim.Secret = null,
};
/// The payload of `find.text.edited`: the text edited.
pub const Query = struct { text: []const u8 };
pub const OfScope = struct { scope: Scope };
pub const Hits = struct { count: u32 };

pub const conditions = struct {
    pub fn bookOpen(open: bool) bool {
        return open;
    }
};

const edited: uim.def.Action = .{
    .name = .@"find.text.edited",
    .on_edit = .text,
    .do = .to(.@"Op.Find"),
    .payload = Query,
    .when = .bookOpen,
};

/// The machine, with `extra` among the actions of `FindPanel`.
fn machineWith(comptime extra: []const uim.def.Action) uim.Machine {
    return .{
        .start = .to(.Home),
        .state = State,
        .conditions = &.{.{ .name = .bookOpen, .reads = &.{.state(.open)} }},
        .holds = conditions,
        .forms = &.{.{ .name = .Find, .type = FindFields }},
        .views = &.{
            .{ .name = .Home, .kind = .main, .actions = &.{
                .{ .name = .@"find.open", .do = .to(.FindPanel) },
                .{ .name = .quit, .do = .quit },
            } },
            .{ .name = .FindPanel, .kind = .dialog, .form = .Find, .actions = &[_]uim.def.Action{
                edited,
                .{ .name = .@"find.scope.edited", .on_edit = .scope, .do = .stay, .payload = OfScope },
                .{ .name = .@"find.close", .do = .back },
            } ++ extra },
        },
        .operations = &.{.{
            .name = .@"Op.Find",
            .then = .stay,
            .mode = .concurrent,
            .request = Query,
            .errors = &.{.{ .name = .any, .do = .stay, .quiet = true }},
            .effects = &.{ .Wait, .Search },
        }},
        .effects = &.{
            .{ .name = .Wait, .request = uim.Wait },
            .{ .name = .Search, .request = Query, .result = Hits },
        },
    };
}

pub const machine = machineWith(&.{});
pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);
const window = Rt.One.window;

const Core = struct {
    forms: uim.FormStore(M),
    open: bool = true,
    /// How long a call waits before it searches, by its text: the first text typed waits long.
    long: []const u8 = "",
    /// "Superseded 1;" for a call a newer one replaced, "found whale;" for a search done.
    heard: std.ArrayList(u8) = .empty,

    fn init() Core {
        return .{ .forms = .init(gpa) };
    }

    fn deinit(c: *Core) void {
        c.forms.deinit();
        c.heard.deinit(gpa);
    }

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{ .open = c.open };
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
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

    pub fn validate(c: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        return .{ .fields = c.forms.get(form).? };
    }

    /// The text of the edit that sent the action: the payload, which the call holds a copy of.
    pub fn prepare(_: *const Core, _: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        return .{ .request = switch (call.action) {
            .@"find.text.edited" => |query| query,
        } };
    }

    /// A moment's wait, then the search: a newer call replaces the call while it waits.
    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse {
            const long = std.mem.eql(u8, call.request.text, c.long);
            return .{ .Wait = .{ .milliseconds = if (long) 60_000 else 1 } };
        };
        return switch (l) {
            .Wait => |ended| switch (ended) {
                .result => .{ .Search = call.request },
                .failure => |err| .{ .fail = err },
            },
            .Search => {
                c.heard.print(gpa, "found {s};", .{call.request.text}) catch @panic("out of memory");
                return .done;
            },
        };
    }

    pub fn applyError(c: *Core, comptime op: M.Operation, call: Rt.Call(op), err: Rt.OpError) void {
        c.heard.print(gpa, "{t} {d};", .{ err.name, call.id }) catch @panic("out of memory");
    }
};

fn started(core: *Core) !One {
    const rt = One.create(gpa, .of(core));
    try expect(rt.start() == .shown);
    try expect(rt.send(.@"find.open", {}, null) == .shown);
    try expectEqual(.FindPanel, rt.top().?.view);
    return rt;
}

fn typed(rt: One, text: []const u8) !void {
    try expect(rt.edit(.{ .Find = .{ .text = text } }, null) == .shown);
}

test "an edit of the field sends the action with the value edited, which the shell never sends" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();

    try typed(rt, "whale");
    const calls = rt.takeStarted();
    try expectEqual(1, calls.len);
    try expectEqual(.@"Op.Find", calls[0].call.op);
    try expectEqual(.@"find.text.edited", calls[0].call.action.?);
    try expectEqualStrings("whale", calls[0].call.payload.Query.text);
    try expectEqual(.Wait, calls[0].waitsFor().?);
    try expectEqualStrings("whale", core.forms.get(.Find).?.text.?);

    // Neither offered nor withheld, and a send of it is rejected.
    try expect(!rt.inner.isAvailable(window, .@"find.text.edited"));
    try expect(rt.inner.isAvailable(window, .@"find.close"));
    const sent = rt.send(.@"find.text.edited", .{ .text = "whale" }, null);
    try expectEqual(.not_available, sent.rejected.reason);
    try expectEqualStrings("an edit of Find.text sends it", sent.rejected.detail);
    try expect(M.sentByEditsAlone(.@"find.text.edited") and !M.sentByEditsAlone(.@"find.close"));
}

test "an edit typed while the read of the one before waits replaces it, and the last text alone is searched" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();

    try typed(rt, "wh");
    const one = rt.takeStarted()[0].call.id;
    try typed(rt, "whale");
    const second = rt.takeStarted();
    try expectEqual(1, second.len);
    const two = second[0].call.id;
    try expect(!rt.isInFlight(one));
    try expectEqualStrings("Superseded 1;", core.heard.items);

    // The wait of the replaced call ends: nothing is handed on.
    _ = rt.resolve(one, 1, .{ .result = .Wait });
    try expectEqual(0, rt.takeStarted().len);

    // The wait of the last ends: it searches for the last text, and the dialog stays.
    _ = rt.resolve(two, 1, .{ .result = .Wait });
    const search = rt.takeStarted();
    try expectEqual(.Search, search[0].waitsFor().?);
    _ = rt.resolve(two, 2, .{ .result = .{ .Search = .{ .count = 3 } } });
    try expectEqualStrings("Superseded 1;found whale;", core.heard.items);
    try expectEqual(.FindPanel, rt.top().?.view);
}

test "an edit takes the action of each field it carries, and none of a field it leaves alone" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();

    // The scope alone: its action stays, and no read starts.
    try expect(rt.edit(.{ .Find = .{ .scope = .library } }, null) == .shown);
    try expectEqual(0, rt.takeStarted().len);
    try expectEqual(.library, core.forms.get(.Find).?.scope.?);
    // The limit, which sends nothing.
    try expect(rt.edit(.{ .Find = .{ .limit = 10 } }, null) == .shown);
    try expectEqual(0, rt.takeStarted().len);
    // Both: the read starts, and the scope's action is taken.
    try expect(rt.edit(.{ .Find = .{ .text = "ahab", .scope = .book } }, null) == .shown);
    try expectEqual(1, rt.takeStarted().len);
    try expectEqual(.FindPanel, rt.top().?.view);
}

test "where the action is not available, the edit stands and nothing starts" {
    var core: Core = .init();
    defer core.deinit();
    const rt = try started(&core);
    defer rt.destroy();

    core.open = false;
    try typed(rt, "whale");
    try expectEqual(0, rt.takeStarted().len);
    try expectEqualStrings("whale", core.forms.get(.Find).?.text.?);
    core.open = true;
    try typed(rt, "whales");
    try expectEqual(1, rt.takeStarted().len);
}

/// The executor of `Search`, on the host's threads: it finds what it is asked for.
const Finder = struct {
    pub fn run(_: *Finder, _: *uim.Host(M).Job, _: Query) !Hits {
        return .{ .count = 1 };
    }
};

test "through a host, uim.host.wait ends the wait of a replaced call at once" {
    const io = std.testing.io;
    const Host = uim.Host(M);
    // Its hooks run on the core thread alone; it is read once the host is idle.
    var core: Core = .init();
    defer core.deinit();
    core.long = "wh";
    const runtime = Rt.create(gpa, .of(&core));
    defer runtime.destroy();
    var finder: Finder = .{};
    const host = try Host.create(gpa, io, runtime, .{ .routes = &.{
        .{ .effect = .Wait, .executor = .of(.Wait, uim.host.wait) },
        .{ .effect = .Search, .executor = .of(.Search, &finder) },
    } });
    defer host.destroy();
    const timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

    _ = host.start();
    _ = host.send(window, .@"find.open", {}, null);
    // The first text waits a minute; the second replaces it, and its wait is told to stop.
    const begun = Io.Clock.awake.now(io).toMilliseconds();
    _ = host.edit(window, .{ .Find = .{ .text = "wh" } }, null);
    _ = host.edit(window, .{ .Find = .{ .text = "whale" } }, null);
    try host.waitUntil(.idle, timeout);
    // Well within the minute the first wait would have taken.
    try expect(Io.Clock.awake.now(io).toMilliseconds() - begun < 30_000);
    try expectEqualStrings("Superseded 1;found whale;", core.heard.items);
}

const S = uim.sim.Simulation(M);
const Made = @import("made.zig").Made;

/// The app core as the simulator's world: each wait passes, and each search finds one.
const Simulated = struct {
    core: Core,

    pub const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Made(M, Simulated) {
            return .create(a, .{ .core = .init() });
        }
    };

    pub fn deinit(s: *Simulated) void {
        s.core.deinit();
    }

    pub fn execute(_: *Simulated, _: Allocator, comptime effect: M.Effect, _: *S.Job) !M.ResultOf(effect) {
        return switch (effect) {
            .Wait => {},
            .Search => .{ .count = 1 },
        };
    }

    pub fn state(s: *const Simulated, a: Allocator, running: []const Rt.Running) State {
        return s.core.state(a, running);
    }
    pub fn edit(s: *Simulated, comptime form: M.Form, w: M.WindowRef, fields: M.FieldsOf(form)) void {
        s.core.edit(form, w, fields);
    }
    pub fn onOpen(
        s: *Simulated,
        comptime view: M.View,
        w: M.WindowRef,
        params: M.ViewParamsOf(view),
        err: M.ErrorHeld(view),
    ) void {
        s.core.onOpen(view, w, params, err);
    }
    pub fn onClose(s: *Simulated, comptime view: M.View, w: M.WindowRef, params: M.ViewParamsOf(view)) void {
        s.core.onClose(view, w, params);
    }
    pub fn validate(s: *const Simulated, a: Allocator, comptime form: M.Form, w: M.WindowRef) Rt.Checked(form) {
        return s.core.validate(a, form, w);
    }
    pub fn prepare(s: *const Simulated, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        return s.core.prepare(a, op, call);
    }
    pub fn step(
        s: *Simulated,
        a: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        return s.core.step(a, op, call, last);
    }
    pub fn applyError(s: *Simulated, comptime op: M.Operation, call: Rt.Call(op), err: Rt.OpError) void {
        s.core.applyError(op, call, err);
    }
};

test "a simulation's edits start the read, and every session keeps every invariant" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Simulated.Make = .{};
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 60, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{s}\n", .{v.problem});
        return error.TestUnexpectedViolation;
    }
    for (found.coverage.reached) |r| {
        if (uim.typed.eql(r.point, S.Point{ .ended = .@"Op.Find" })) break;
    } else return error.TestExpectedReached;
}

/// The problem of the machine with `extra` among the actions of `FindPanel`.
fn problemWith(comptime extra: []const uim.def.Action) ?[]const u8 {
    return comptime uim.Compiled(machineWith(extra)).problem;
}

test "the checks hold an action an edit sends to its field, and to a do that leads to no view" {
    const at = "views.FindPanel.actions.";
    const cases = .{
        .{
            uim.def.Action{ .name = .other, .on_edit = .author, .do = .stay, .payload = Query },
            "other.on_edit: the form Find has no field author",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .stay },
            "other.on_edit: it takes no payload; an edit hands it struct { limit: u16 }",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .stay, .payload = struct { limit: u32 } },
            "other.on_edit: its payload's limit is u32, the field holds u16",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .stay, .payload = struct { limit: ?u16 } },
            "other.on_edit: its payload's limit is ?u16, the field holds u16",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .stay, .payload = OfScope },
            "other.on_edit: its payload on_edit_test.OfScope is no struct { limit: u16 }",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .text, .do = .stay, .payload = Query },
            "other.on_edit: another action of the view is sent by text",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .stay, .valid_form = true },
            "other.on_edit: an action an edit sends submits nothing: no \"valid_form\"",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .password, .do = .stay },
            "other.on_edit: password is a secret field: a log holds \"•\" for it, " ++
                "and a replay would hand the call that",
        },
        .{
            uim.def.Action{ .name = .other, .on_edit = .limit, .do = .back, .payload = struct { limit: u16 } },
            "other.on_edit: an edit leaves the view in front: its \"do\" is .stay, a concurrent " ++
                "operation whose \"then\" stays, or a route whose ways do",
        },
    };
    inline for (cases) |case| {
        const problem = problemWith(&.{case[0]}) orelse return error.TestExpectedProblem;
        try expectEqualStrings(at ++ case[1], problem);
    }
    try expectEqual(null, problemWith(&.{}));
}
