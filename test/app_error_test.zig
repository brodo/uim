//! The app's error has a model the app core builds
//! (docs/adr/0270-the-apps-error-has-a-model-the-app-core-builds.md): the error of a call made in
//! no window whose route goes on in no window is the app's, which no view shows. A machine that
//! names `app_error_model` has the app core's `appErrorModel` build it from the operation that
//! failed and the error, once for each event that carries the error, and the event carries the
//! model beside it. `M.FailedInTheApp` names the operations whose error can stay the app's, worked
//! out from the compiled tables: reached in no window, with a route they take there, not quiet,
//! that goes on in no window, through a route too, a concurrent one among them, as an error
//! `prepare` returns follows the route of every call. The hook words each in a `switch` with no
//! `else`.
//!
//! The machine opens a page, checks for updates, peeks, restores and fetches, each an action of
//! the app. The start's error opens the window, which shows it; a fetch's is shown in the window
//! it brings forward; a restore's stays the app's where its route stays, and goes to the window
//! where it opens it; the check's `Offline` is quiet. The quit saves first, and its operation
//! takes no route.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// What a shell shows of the app's error: an alert's title and its message, in the app's words.
pub const AppErrorModel = struct { title: []const u8, message: []const u8 };
/// The data of a page that is not there: its address.
pub const Missing = struct { url: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{
        .{ .name = .page, .do = .to(.@"Op.OpenPage") },
        .{ .name = .updates, .do = .to(.@"Op.CheckUpdates") },
        .{ .name = .peek, .do = .to(.@"Op.Peek") },
        .{ .name = .restore, .do = .to(.@"Op.Restore") },
        .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
        .{ .name = .dismiss, .do = .stay },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .at_quit = .@"Op.SaveAll",
    .app_error_model = AppErrorModel,
    .conditions = &.{.{ .name = .offline, .reads = &.{.@"error"} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{.{ .name = .save, .do = .to(.@"Op.Save") }} },
    },
    .routes = &.{.{
        .name = .@"Restore.Route",
        .cases = &.{.{ .when = .offline, .do = .stay }},
        .otherwise = .open(.Doc),
    }},
    .operations = &.{
        // The start: its error opens the window, which shows it.
        .{
            .name = .@"Op.Load",
            .then = .open(.Doc),
            .errors = &.{.{ .name = .any, .do = .open(.Doc) }},
            .effects = &.{.Read},
        },
        .{ .name = .@"Op.OpenPage", .then = .stay, .effects = &.{.Page} },
        .{
            .name = .@"Op.CheckUpdates",
            .then = .stay,
            .errors = &.{.{ .name = .Offline, .do = .stay, .quiet = true }},
            .effects = &.{.Page},
        },
        // Its error at once follows the machine's routes where its `prepare` fails.
        .{ .name = .@"Op.Peek", .then = .stay, .mode = .concurrent, .effects = &.{.Read} },
        .{
            .name = .@"Op.Restore",
            .then = .stay,
            .errors = &.{.{ .name = .any, .do = .to(.@"Restore.Route") }},
            .effects = &.{.Read},
        },
        // Its error goes to the window it brings forward.
        .{
            .name = .@"Op.Fetch",
            .then = .stay,
            .errors = &.{.{ .name = .any, .do = .open(.Doc) }},
            .effects = &.{.Read},
        },
        .{ .name = .@"Op.SaveAll", .then = .quit, .effects = &.{.Write} },
        // Of a window: its error is the window's.
        .{ .name = .@"Op.Save", .then = .stay, .effects = &.{.Write} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Page }, .{ .name = .Write } },
    .error_data = &.{.{ .name = .@"Page.Missing", .type = Missing }},
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const conditions = struct {
    pub fn offline(err: ?M.ErrorInfo) bool {
        return if (err) |e| e.name == .Offline else false;
    }
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;

test "the app's error names the operations whose error can stay the app's" {
    const names = @typeInfo(M.FailedInTheApp).@"enum".field_names;
    try expectEqual(4, names.len);
    inline for (.{ "Op.OpenPage", "Op.CheckUpdates", "Op.Peek", "Op.Restore" }, names) |want, have|
        try expectEqualStrings(want, have);
    // The start's error and the fetch's open a window, which shows it; the quit's operation takes
    // no route; a window's error is the window's.
    inline for (.{ .@"Op.Load", .@"Op.Fetch", .@"Op.SaveAll", .@"Op.Save" }) |op|
        try expectEqual(null, M.failedInTheApp(op));
    try expectEqual(.@"Op.Peek", M.failedInTheApp(.@"Op.Peek").?);
    try expect(M.AppErrorModel == AppErrorModel);
}

/// The app core: each call asks for one effect of its operation and fails as it ended;
/// `peek_fails` fails a peek before its first step. It words the app's error by what failed.
const Core = struct {
    peek_fails: bool = false,
    /// In an exploration, the runtime and the world its maker made it with.
    gpa: Allocator = undefined,
    runtime: *Rt = undefined,
    world: S.World = undefined,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    const Make = struct {
        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a };
            c.world = .of(c);
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };

    /// The data of a page that is not there, as an executor reports it.
    pub fn fail(_: *Core, _: Allocator, comptime err: M.DataError, _: *const Rt.Request) !?M.DataOf(err) {
        return switch (err) {
            .@"Page.Missing" => .{ .url = "https://example.com/help" },
        };
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{};
    }

    pub fn prepare(c: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) Rt.Prepared(op) {
        if (op == .@"Op.Peek" and c.peek_fails) return .{ .fail = .{ .name = .Internal, .cause = "no server" } };
        return .{ .request = {} };
    }

    pub fn step(_: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        if (last) |l| switch (l) {
            inline else => |how| return if (how == .failure) .{ .fail = how.failure } else .done,
        };
        return switch (op) {
            .@"Op.OpenPage", .@"Op.CheckUpdates" => .{ .Page = {} },
            .@"Op.Load", .@"Op.Peek", .@"Op.Restore", .@"Op.Fetch" => .{ .Read = {} },
            .@"Op.SaveAll", .@"Op.Save" => .{ .Write = {} },
        };
    }

    /// Each operation whose error can stay the app's is worded, in a `switch` with no `else`.
    pub fn appErrorModel(_: *const Core, a: Allocator, err: M.AppError) AppErrorModel {
        const message = if (err.data) |data| switch (data) {
            .@"Page.Missing" => |missing| uim.must(std.fmt.allocPrint(a, "{s} is not there.", .{missing.url})),
        } else err.cause;
        return .{ .message = message, .title = switch (err.op) {
            .@"Op.OpenPage" => "Couldn't Open the Page",
            .@"Op.CheckUpdates" => "Couldn't Check for Updates",
            .@"Op.Peek" => "Couldn't Look at the Server",
            .@"Op.Restore" => "Couldn't Restore the Documents",
        } };
    }
};

fn shown(ev: Rt.Event) !*const Rt.Shown {
    if (ev != .shown) return error.TestExpectedShown;
    return ev.shown;
}

/// The one effect the last message asked for, of a call of `op`.
fn started(rt: *Rt, op: M.Operation) !*const Rt.Request {
    const list = rt.takeStarted();
    if (list.len != 1) return error.TestExpectedOneEffect;
    try expectEqual(op, list[0].call.op);
    return list[0];
}

fn done(rt: *Rt, r: *const Rt.Request) Rt.Event {
    return rt.resolve(r.call.id, r.step, .{ .result = switch (r.waitsFor().?) {
        inline else => |effect| @unionInit(M.Result, @tagName(effect), {}),
    } });
}

/// A runtime of a core, started, its window open, with nothing in flight.
fn begin(core: *Core) !struct { *Rt, u64 } {
    const rt = Rt.create(gpa, .of(core));
    _ = try shown(rt.start());
    const opened = try shown(done(rt, try started(rt, .@"Op.Load")));
    return .{ rt, opened.windows[0].id };
}

/// Sends the app's `action` and fails the call it makes with `err`.
fn failApp(rt: *Rt, comptime action: M.Action, op: M.Operation, err: Rt.OpError) !*const Rt.Shown {
    _ = try shown(rt.send(null, action, {}, null));
    const r = try started(rt, op);
    return shown(rt.resolve(r.call.id, r.step, .{ .failure = err }));
}

test "the app's error is worded by what failed, until an action of the app clears it" {
    var core: Core = .{};
    const rt, const doc = try begin(&core);
    defer rt.destroy();
    const failed = try failApp(rt, .page, .@"Op.OpenPage", .{ .name = .Internal, .cause = "the system didn't do it" });
    try expectEqual(.Internal, failed.@"error".?.name);
    const model = failed.app_error_model.?;
    try expectEqualStrings("Couldn't Open the Page", model.title);
    try expectEqualStrings("the system didn't do it", model.message);
    try expectEqual(.@"Op.OpenPage", rt.appError().?.op);
    // It is built for each event that carries the error: a save in the window shows it again.
    const saving = try shown(rt.send(doc, .save, {}, null));
    try expectEqualStrings("Couldn't Open the Page", saving.app_error_model.?.title);
    _ = try shown(done(rt, try started(rt, .@"Op.Save")));
    const cleared = try shown(rt.send(null, .dismiss, {}, null));
    try expectEqual(null, cleared.@"error");
    try expectEqual(null, cleared.app_error_model);
    // The data of the error is handed to the hook.
    const missing = M.Failure{ .@"Page.Missing" = .{ .url = "https://example.com/help" } };
    const again = try failApp(rt, .page, .@"Op.OpenPage", .of(missing, "404"));
    try expectEqualStrings("https://example.com/help is not there.", again.app_error_model.?.message);
}

test "a quiet route leaves no error, and no model is built" {
    var core: Core = .{};
    const rt, _ = try begin(&core);
    defer rt.destroy();
    const quiet = try failApp(rt, .updates, .@"Op.CheckUpdates", .{ .name = .Offline, .cause = "no network" });
    try expectEqual(null, quiet.@"error");
    try expectEqual(null, quiet.app_error_model);
    const loud = try failApp(rt, .updates, .@"Op.CheckUpdates", .{ .name = .Internal, .cause = "the server said no" });
    try expectEqualStrings("Couldn't Check for Updates", loud.app_error_model.?.title);
}

test "an error a route takes to a window is the window's, and one it keeps in no window the app's" {
    var core: Core = .{};
    const rt, const doc = try begin(&core);
    defer rt.destroy();
    const fetched = try failApp(rt, .fetch, .@"Op.Fetch", .{ .name = .Internal, .cause = "the server hung up" });
    try expectEqual(null, fetched.@"error");
    try expectEqual(null, fetched.app_error_model);
    try expectEqualStrings("the server hung up", fetched.window(doc).?.@"error".?.cause);
    // Through the restore's route: its case stays in no window, its otherwise opens the window.
    const stayed = try failApp(rt, .restore, .@"Op.Restore", .{ .name = .Offline, .cause = "no network" });
    try expectEqualStrings("Couldn't Restore the Documents", stayed.app_error_model.?.title);
    _ = try shown(rt.send(null, .dismiss, {}, null));
    const opened = try failApp(rt, .restore, .@"Op.Restore", .{ .name = .Internal, .cause = "unreadable" });
    try expectEqual(null, opened.app_error_model);
    try expectEqualStrings("unreadable", opened.window(doc).?.@"error".?.cause);
}

test "a concurrent call whose prepare fails leaves its error to the app" {
    var core: Core = .{ .peek_fails = true };
    const rt, _ = try begin(&core);
    defer rt.destroy();
    const peeked = try shown(rt.send(null, .peek, {}, null));
    try expectEqualStrings("Couldn't Look at the Server", peeked.app_error_model.?.title);
    try expectEqualStrings("no server", peeked.app_error_model.?.message);
}

test "the model crosses the C ABI as a view model does" {
    var core: Core = .{};
    const rt, _ = try begin(&core);
    defer rt.destroy();
    const failed = try failApp(rt, .page, .@"Op.OpenPage", .{ .name = .Internal, .cause = "the system didn't do it" });
    const answers: uim.Host(M).Answers = .{ .number = 1, .message = .{ .send = .page }, .sender = .shell };
    const event = try uim.abi.writeEvent(M, gpa, .{ .shown = failed }, answers);
    defer uim.abi.releaseEvent(event);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var why: []const u8 = "";
    const back = try uim.cabi.readValue(AppErrorModel, arena.allocator(), event.shown.?.error_model, &why);
    try expectEqualStrings("Couldn't Open the Page", back.title);
    try expectEqualStrings("the system didn't do it", back.message);
    // Without the app's error, the event carries no model.
    const cleared = try shown(rt.send(null, .dismiss, {}, null));
    const none = try uim.abi.writeEvent(M, gpa, .{ .shown = cleared }, answers);
    defer uim.abi.releaseEvent(none);
    try expectEqual(null, none.shown.?.error_model);
}

test "a machine's digest takes in the model of its app's error" {
    const Other = struct { text: []const u8 };
    const digests = comptime [_]u64{ little(null), little(AppErrorModel), little(Other) };
    for (digests, 0..) |a, i| for (digests[i + 1 ..]) |b| try expect(a != b);
}

/// The digest of a machine whose page's error stays the app's, with `model` as its model.
fn little(comptime model: ?type) u64 {
    return uim.Compiled(.{
        .start = .stay,
        .state = struct {},
        .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
        .app = &.{ .{ .name = .open, .do = .open(.Doc) }, .{ .name = .page, .do = .to(.@"Op.OpenPage") } },
        .app_error_model = model,
        .views = &.{.{ .name = .DocView, .kind = .main }},
        .operations = &.{.{ .name = .@"Op.OpenPage", .then = .stay }},
        .errors = &.{.{ .name = .any, .do = .stay }},
    }).digest;
}

test "an exploration finds the model built whenever the event carries the app's error" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    // The machine's route kept the page's error in no window, and the restore's case did.
    try expect(found.coverage.has(.{ .machine_error = null }));
    try expect(found.coverage.has(.{ .case = .{ .route = .@"Restore.Route", .case = 0 } }));
}
