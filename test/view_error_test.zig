//! A view an error route opens holds the error
//! (docs/adr/0269-a-view-an-error-opens-holds-the-error.md): which operation failed, the error's
//! name, its cause and its data, from when the routing of the error shows the view until it
//! closes. The type of it is worked out per view from the compiled tables, as `call.action` is per
//! operation: `M.FailedInto(view)` names the operations whose error routes open the view where they
//! run, through routes and a `.replace`, before another operation is reached, a concurrent one
//! among them, as an error `prepare` returns follows the route of every call. The hooks of a view
//! are handed `void` for a view no error route opens, the error for one only error routes open,
//! and `?` of it for one other ways open too, and a condition of a view's own action reads it as
//! `.@"error"`.
//!
//! The machine uploads and downloads: a rejected upload opens a dialog that names the server's
//! newer version from the error's data, a download that stops at conflicts one that lists the
//! files from its data and that an action opens too, and any other error the error dialog, whose
//! "Try Again" is offered for an upload alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const gpa = std.testing.allocator;

/// The data of a rejected upload: the server's version that is newer.
pub const Rejected = struct { version: []const u8 };
/// The data of a download that stopped at conflicts: the files in conflict.
pub const Conflict = struct { files: []const []const u8 };

pub const ErrorModel = struct { title: []const u8, cause: []const u8 };
pub const RejectedModel = struct { version: []const u8 };
pub const ConflictsModel = struct { title: []const u8 };
pub const File = struct { path: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = struct {},
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{
            .{ .name = .upload, .do = .to(.@"Op.Upload") },
            .{ .name = .download, .do = .to(.@"Op.Download") },
            .{ .name = .peek, .do = .to(.@"Op.Peek") },
            .{ .name = .archive, .do = .to(.@"Op.Archive") },
            .{ .name = .conflicts, .do = .to(.ConflictsDialog) },
            .{ .name = .about, .do = .to(.AboutDialog) },
            .{ .name = .quit, .do = .quit },
        } },
        .{ .name = .ErrorDialog, .kind = .dialog, .view_model = ErrorModel, .actions = &.{
            .{ .name = .ok, .do = .back },
            .{ .name = .again, .do = .to(.@"Op.Upload"), .when = .uploadFailed },
            .{ .name = .look, .do = .stay },
        } },
        .{ .name = .RejectedDialog, .kind = .dialog, .view_model = RejectedModel, .actions = &.{
            .{ .name = .ok, .do = .back },
        } },
        .{
            .name = .ConflictsDialog,
            .kind = .dialog,
            .view_model = ConflictsModel,
            .lists = &.{.{ .name = .files, .type = File }},
            .actions = &.{.{ .name = .ok, .do = .back }},
        },
        .{ .name = .AboutDialog, .kind = .dialog, .actions = &.{
            .{ .name = .ok, .do = .back },
            .{ .name = .again, .do = .to(.@"Op.Upload"), .when = .uploadFailed },
        } },
    },
    .routes = &.{.{
        .name = .@"Rejected.Route",
        .cases = &.{.{ .when = .isRejected, .do = .replace(.RejectedDialog) }},
        .otherwise = .to(.ErrorDialog),
    }},
    .conditions = &.{
        .{ .name = .isRejected, .reads = &.{.@"error"} },
        .{ .name = .uploadFailed, .reads = &.{.@"error"} },
    },
    .holds = conditions,
    .operations = &.{
        .{
            .name = .@"Op.Upload",
            .then = .stay,
            .errors = &.{.{ .name = .@"Upload.Rejected", .do = .to(.@"Rejected.Route") }},
            .effects = &.{.Upload},
        },
        .{
            .name = .@"Op.Download",
            .then = .stay,
            .mode = .detached,
            .errors = &.{.{ .name = .@"Download.Conflict", .do = .to(.ConflictsDialog) }},
            .effects = &.{.Download},
        },
        // Its error at once follows the machine's routes; one of a later step reaches `step` alone.
        .{ .name = .@"Op.Peek", .then = .stay, .mode = .concurrent, .effects = &.{.Download} },
        // Its own `.any` stays: the error dialog is no way on from it.
        .{
            .name = .@"Op.Archive",
            .then = .stay,
            .errors = &.{.{ .name = .any, .do = .stay }},
            .effects = &.{.Upload},
        },
    },
    .effects = &.{ .{ .name = .Upload }, .{ .name = .Download } },
    .error_data = &.{
        .{ .name = .@"Upload.Rejected", .type = Rejected },
        .{ .name = .@"Download.Conflict", .type = Conflict },
    },
    .errors = &.{
        .{ .name = .Cancelled, .do = .stay, .quiet = true },
        .{ .name = .any, .do = .to(.ErrorDialog) },
    },
};

pub const conditions = struct {
    pub fn isRejected(err: ?M.ErrorInfo) bool {
        return if (err) |e| e.name == .@"Upload.Rejected" else false;
    }

    /// Read in a view's own action: the error the view holds, whatever the window's is now.
    pub fn uploadFailed(err: ?M.ErrorInfo) bool {
        return if (err) |e| std.mem.startsWith(u8, e.cause, "upload:") else false;
    }
};

pub const M = uim.Compiled(machine);
const S = uim.sim.Simulation(M);
const Rt = S.Rt;
const One = @import("one_window.zig").OneWindow(M);

fn names(comptime E: type) []const []const u8 {
    return @typeInfo(E).@"enum".field_names;
}

test "the error of a view names the operations whose error routes open it where they run" {
    // The concurrent call's error at once follows the machine's routes; the archive's own `.any`
    // leaves none to them.
    const into_dialog = comptime names(M.FailedInto(.ErrorDialog));
    try expectEqual(3, into_dialog.len);
    inline for (.{ "Op.Upload", "Op.Download", "Op.Peek" }, into_dialog) |want, have| {
        try expectEqualStrings(want, have);
    }
    // Through a route, by its case that replaces and its otherwise.
    try expectEqual(1, comptime names(M.FailedInto(.RejectedDialog)).len);
    try expectEqual(1, comptime names(M.FailedInto(.ConflictsDialog)).len);
    try expectEqual(0, comptime names(M.FailedInto(.AboutDialog)).len);
    try expectEqual(null, M.failedInto(.ErrorDialog, .@"Op.Archive"));
    try expectEqual(.@"Op.Peek", M.failedInto(.ErrorDialog, .@"Op.Peek").?);
}

test "a view no error opens holds none, one only an error opens holds one, and one opened otherwise may" {
    try expect(M.ErrorHeld(.AboutDialog) == void);
    try expect(M.ErrorHeld(.Home) == void);
    try expect(M.ErrorHeld(.ErrorDialog) == M.ErrorOf(.ErrorDialog));
    try expect(M.ErrorHeld(.RejectedDialog) == M.ErrorOf(.RejectedDialog));
    try expect(M.ErrorHeld(.ConflictsDialog) == ?M.ErrorOf(.ConflictsDialog));
    // A view no error route opens never holds one: an action that reads it there is never offered.
    const again: usize = 1;
    try expect(comptime M.conditions.canHold(.ErrorDialog, .{ .view = .ErrorDialog }, again));
    try expect(!comptime M.conditions.canHold(.AboutDialog, .{ .view = .AboutDialog }, again));
}

/// The app core: each call asks for one effect, and fails as it ended; `peek_fails` fails a peek
/// before its first step. Its view models word each view by the error it holds.
const Core = struct {
    peek_fails: bool = false,
    /// What `onOpen` was handed for the conflicts dialog, by its cause, "" for none.
    opened_with: []const u8 = "-",
    /// In an exploration, the runtime and the world its maker made it with.
    gpa: Allocator = undefined,
    runtime: *Rt = undefined,
    world: S.World = undefined,

    pub fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.gpa.destroy(c);
    }

    /// The data of a rejected upload and of a download that stopped, as an executor reports them.
    pub fn fail(_: *Core, _: Allocator, comptime err: M.DataError, _: *const Rt.Request) !?M.DataOf(err) {
        return switch (err) {
            .@"Upload.Rejected" => .{ .version = "version 7" },
            .@"Download.Conflict" => .{ .files = &.{"a.txt"} },
        };
    }

    const Make = struct {
        /// Each call asks for one effect, so none is late for a step a call has left; and the
        /// world never changes.
        pub const never = [_]S.Point{ .{ .stale = .Upload }, .{ .stale = .Download }, .changed };

        pub fn make(_: *const Make, a: Allocator) !*Core {
            const c = try a.create(Core);
            c.* = .{ .gpa = a };
            c.world = .of(c);
            c.runtime = Rt.create(a, .of(c));
            return c;
        }
    };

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
            .@"Op.Upload", .@"Op.Archive" => .{ .Upload = {} },
            .@"Op.Download", .@"Op.Peek" => .{ .Download = {} },
        };
    }

    /// Each operation that can open a view is worded there, in a `switch` with no `else`.
    pub fn viewModel(
        _: *const Core,
        _: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        held: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        return switch (view) {
            .ErrorDialog => .{ .cause = held.cause, .title = switch (held.op) {
                .@"Op.Upload" => "Couldn't Upload",
                .@"Op.Download" => "Couldn't Download",
                .@"Op.Peek" => "Couldn't Look at the Server",
            } },
            .RejectedDialog => .{ .version = switch (held.op) {
                .@"Op.Upload" => if (held.data) |d| d.@"Upload.Rejected".version else "",
            } },
            .ConflictsDialog => .{ .title = if (held) |e| switch (e.op) {
                .@"Op.Download" => "The Download Stopped at Conflicts",
            } else "Conflicts" },
            .Home, .AboutDialog => {},
        };
    }

    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        held: M.ErrorHeld(view),
    ) void {
        if (view == .ConflictsDialog) c.opened_with = if (held) |e| e.cause else "";
    }

    /// The files of a download's conflicts, from the data of the error the dialog holds.
    pub fn slice(
        _: *const Core,
        a: Allocator,
        comptime view: M.View,
        comptime list: M.List,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        held: M.ErrorHeld(view),
        offset: usize,
        limit: usize,
    ) ?[]const M.ItemOf(list) {
        if (view != .ConflictsDialog) return null;
        const data = (held orelse return null).data orelse return null;
        const files = data.@"Download.Conflict".files;
        const from = @min(offset, files.len);
        const to = @min(from +| limit, files.len);
        const out = uim.must(a.alloc(File, to - from));
        for (out, files[from..to]) |*o, path| o.* = .{ .path = path };
        return out;
    }
};

/// The one effect handed out: its call and its step.
fn handed(rt: One) struct { u64, u32 } {
    const started = rt.takeStarted();
    std.debug.assert(started.len == 1);
    return .{ started[0].call.id, started[0].step };
}

fn failWith(rt: One, err: Rt.OpError) One.Event {
    const id, const step = handed(rt);
    return rt.resolve(id, step, .{ .failure = err });
}

test "the error dialog is worded from the error it holds, which outlives the window's" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.upload, {}, null);
    const failed = failWith(rt, .{ .name = .Internal, .cause = "upload: the server hung up" });
    const model = failed.shown.modelOf(.ErrorDialog).?;
    try expectEqualStrings("Couldn't Upload", model.title);
    try expectEqualStrings("upload: the server hung up", model.cause);
    // An accepted action clears the window's error; the dialog keeps its own, and so its words
    // and the action its condition offers.
    const looked = rt.send(.look, {}, failed.shown.revision);
    try expectEqual(null, looked.shown.@"error");
    try expectEqualStrings("upload: the server hung up", looked.shown.modelOf(.ErrorDialog).?.cause);
    try expect(std.mem.indexOfScalar(M.Action, looked.shown.actions, .again) != null);
    try expectEqual(.@"Op.Upload", rt.top().?.@"error".?.op);
}

test "a dialog on top that an error route shows again takes the newer error" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.download, {}, null);
    const downloaded = failWith(rt, .{ .name = .Internal, .cause = "download: no network" });
    try expectEqualStrings("Couldn't Download", downloaded.shown.modelOf(.ErrorDialog).?.title);
    // A download's error offers no Try Again, which uploads.
    try expect(std.mem.indexOfScalar(M.Action, downloaded.shown.actions, .again) == null);
    // A peek whose `prepare` fails: its error at once follows the machine's routes, to the
    // dialog on top, which stays and holds it.
    core.peek_fails = true;
    _ = rt.send(.ok, {}, downloaded.shown.revision);
    _ = rt.send(.upload, {}, null);
    const again = failWith(rt, .{ .name = .Internal, .cause = "upload: refused" });
    try expectEqual(2, rt.depth());
    _ = rt.send(.again, {}, again.shown.revision);
    const twice = failWith(rt, .{ .name = .Internal, .cause = "upload: refused again" });
    try expectEqual(2, rt.depth());
    try expectEqualStrings("upload: refused again", twice.shown.modelOf(.ErrorDialog).?.cause);
    _ = rt.send(.ok, {}, twice.shown.revision);
    const peeked = rt.send(.peek, {}, null);
    try expectEqual(.ErrorDialog, rt.top().?.view);
    try expectEqualStrings("Couldn't Look at the Server", peeked.shown.modelOf(.ErrorDialog).?.title);
}

test "a route's case that replaces opens its view with the error and its data" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.upload, {}, null);
    const rejected = failWith(rt, .of(M.Failure{ .@"Upload.Rejected" = .{ .version = "version 7" } }, "newer"));
    try expectEqual(.RejectedDialog, rt.top().?.view);
    try expectEqualStrings("version 7", rejected.shown.modelOf(.RejectedDialog).?.version);
}

test "a view opened otherwise too holds the error only where an error route opened it" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    // Opened by an action: no error, and no list from one.
    const opened = rt.send(.conflicts, {}, null);
    try expectEqualStrings("Conflicts", opened.shown.modelOf(.ConflictsDialog).?.title);
    try expectEqualStrings("", core.opened_with);
    try expectEqual(null, rt.slice(gpa, .files, 0, 10, null));
    _ = rt.send(.ok, {}, opened.shown.revision);
    // Opened by the download's conflicts: the error, and the files of its data.
    _ = rt.send(.download, {}, null);
    const files: []const []const u8 = &.{ "a.txt", "b.txt" };
    const stopped = failWith(rt, .of(M.Failure{ .@"Download.Conflict" = .{ .files = files } }, "conflicts"));
    const title = stopped.shown.modelOf(.ConflictsDialog).?.title;
    try expectEqualStrings("The Download Stopped at Conflicts", title);
    try expectEqualStrings("conflicts", core.opened_with);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const items = rt.slice(arena.allocator(), .files, 1, 10, null).?;
    try expectEqual(1, items.len);
    try expectEqualStrings("b.txt", items[0].files.path);
}

test "a view an error route stays on holds none" {
    var core: Core = .{};
    const rt = One.create(gpa, .of(&core));
    defer rt.destroy();
    _ = rt.start();
    _ = rt.send(.archive, {}, null);
    const stayed = failWith(rt, .{ .name = .Internal, .cause = "archive: nothing to archive" });
    try expectEqual(.Home, rt.top().?.view);
    try expectEqual(null, rt.top().?.@"error");
    try expectEqual(.Internal, stayed.shown.@"error".?.name);
}

test "an exploration finds every view an error opens holding its error" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const mk: Core.Make = .{};
    const found = try S.exploreScheduled(gpa, std.testing.io, &mk, &.{ 1, 2 }, .{ .rounds = 100, .messages = 30 });
    defer found.deinit();
    if (found.violation) |v| {
        std.debug.print("{f}\n", .{v});
        return error.TestUnexpectedViolation;
    }
    inline for (.{ .ErrorDialog, .RejectedDialog, .ConflictsDialog }) |view| {
        try expect(found.coverage.has(.{ .view = view }));
    }
}
