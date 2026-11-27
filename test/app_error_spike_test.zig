//! The spike of the model of the app's error
//! (docs/adr/proposed/the-apps-error-has-a-model-the-app-core-builds.md): the error of a call made in
//! no window whose route goes on in no window, to `.stay` or `.quit`, is the app's, which no view
//! shows. Its type is worked out from the compiled tables: it names only the operations reached in
//! no window whose error can stay the app's there, so the app core's hook words each without an
//! `else`. The model the hook builds, of a type the machine names, crosses to a shell as a view model
//! does: the C ABI's writer lays it out and its reader reads it back.

const std = @import("std");
const uim = @import("uim");
const m = uim.machine;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What a shell shows of the app's error: an alert's title and its message, in the app's words.
pub const AppErrorModel = struct { title: []const u8, message: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = struct {},
    .windows = &.{.{ .name = .Doc, .start = .to(.DocView) }},
    .app = &.{
        .{ .name = .page, .do = .to(.@"Op.OpenPage") },
        .{ .name = .updates, .do = .to(.@"Op.CheckUpdates") },
        .{ .name = .quit, .do = .to(.@"Op.SaveAndQuit") },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .views = &.{
        .{ .name = .DocView, .kind = .main, .global = true, .actions = &.{.{ .name = .save, .do = .to(.@"Op.Save") }} },
    },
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
        .{
            .name = .@"Op.SaveAndQuit",
            .then = .quit,
            .errors = &.{.{ .name = .any, .do = .quit }},
            .effects = &.{.Write},
        },
        // Of a window: its error is the window's.
        .{ .name = .@"Op.Save", .then = .stay, .effects = &.{.Write} },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Page }, .{ .name = .Write } },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);
const t = M.machine;
const error_count = @typeInfo(M.Error).@"enum".field_names.len;

/// The routes an error of `op` takes in no window, each once: its own, then the machine's.
fn takenRoutes(comptime op: usize) []const m.ErrorRoute {
    comptime {
        const lists = [2][]const m.ErrorRoute{ t.operations[op].errors, t.errors };
        var taken: [2][16]bool = @splat(@splat(false));
        for (0..error_count) |e| for (lists, 0..) |list, li| {
            const at = for (list, 0..) |r, ri| {
                if (r.@"error" == null or r.@"error".? == e) break @as(?usize, ri);
            } else null;
            if (at) |ri| {
                taken[li][ri] = true;
                break;
            }
        };
        var out: []const m.ErrorRoute = &.{};
        for (lists, taken) |list, of_list| for (list, 0..) |r, i| if (of_list[i]) {
            out = out ++ .{r};
        };
        return out;
    }
}

/// Does `target`, followed in no window, end there: at `.stay` or `.quit`, or a route that does?
fn staysTheApps(comptime target: m.Target) bool {
    comptime {
        return switch (target) {
            .stay, .quit => true,
            .route => |r| for (t.routes[r].cases ++ .{t.routes[r].otherwise}) |to| {
                if (staysTheApps(to)) break true;
            } else false,
            else => false,
        };
    }
}

/// The operations whose error can stay the app's: a blocking or a detached one, reached in no window,
/// with a route there that ends there and shows its error.
fn operationsOfTheApp() []const []const u8 {
    comptime {
        const reached = uim.check.places(&t);
        var out: []const []const u8 = &.{};
        for (t.operations, 0..) |o, op| {
            if (o.mode == .concurrent) continue;
            if (!reached[t.views.len + t.routes.len + op].none) continue;
            for (takenRoutes(op)) |r| if (!r.quiet and staysTheApps(r.target)) {
                out = out ++ .{o.name};
                break;
            };
        }
        return out;
    }
}

/// The app's error: the operation whose call failed, of those whose error can stay the app's, and
/// the error with its cause.
const AppError = struct {
    op: uim.compile.EnumOf(operationsOfTheApp()),
    name: M.Error,
    cause: []const u8,
};

/// The app core's hook: the model of the app's error, worded by what failed.
fn appErrorModel(err: AppError) AppErrorModel {
    return .{
        .title = switch (err.op) {
            .@"Op.OpenPage" => "Couldn't Open the Page",
            .@"Op.CheckUpdates" => "Couldn't Check for Updates",
            .@"Op.SaveAndQuit" => "Couldn't Save Before Quitting",
        },
        .message = err.cause,
    };
}

test "the app's error names the operations whose error can stay the app's" {
    const names = @typeInfo(@FieldType(AppError, "op")).@"enum".field_names;
    try expectEqual(3, names.len);
    try expectEqualStrings("Op.OpenPage", names[0]);
    try expectEqualStrings("Op.CheckUpdates", names[1]);
    try expectEqualStrings("Op.SaveAndQuit", names[2]);
    // The start's error opens a window, which shows it; a window's error is the window's.
    inline for (names) |name| try expect(!std.mem.eql(u8, name, "Op.Load") and !std.mem.eql(u8, name, "Op.Save"));
}

test "the model of the app's error is worded by what failed, and crosses as a view model does" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const model = appErrorModel(.{ .op = .@"Op.OpenPage", .name = .Internal, .cause = "the system didn't open it" });
    try expectEqualStrings("Couldn't Open the Page", model.title);
    const held = try uim.cabi.writeValue(a, model);
    var why: []const u8 = "";
    const back = try uim.cabi.readValue(AppErrorModel, a, held, &why);
    try expectEqualStrings("Couldn't Open the Page", back.title);
    try expectEqualStrings("the system didn't open it", back.message);
}
