//! An error route that is quiet (`quiet`): the event it leads to carries no error, nor do those
//! after it, and the error attached before it is cleared; `step` is handed the error all the
//! same, and a route it leads to reads it (ui-machine-format.md, section 5).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const gpa = std.testing.allocator;

pub const State = struct {};

pub const machine: uim.Machine = .{
    .start = .to(.Home),
    .state = State,
    .other_errors = &.{.Clash},
    .conditions = &.{.{ .name = .cancelled, .reads = &.{.@"error"} }},
    .holds = conditions,
    .views = &.{
        .{ .name = .Home, .kind = .main, .actions = &.{.{ .name = .open, .do = .to(.Form) }} },
        .{ .name = .Form, .kind = .dialog, .actions = &.{
            .{ .name = .fetch, .do = .to(.@"Op.Fetch") },
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .check, .do = .to(.@"Op.Check") },
            .{ .name = .close, .do = .back },
        } },
        .{ .name = .Told, .kind = .dialog, .actions = &.{.{ .name = .close, .do = .back }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Fetch", .then = .stay, .mode = .detached, .cancellable = true, .effects = &.{.Fetch} },
        // Fails at its first step, which follows its error route at once beside a detached call.
        .{ .name = .@"Op.Check", .then = .stay, .mode = .concurrent, .effects = &.{.Check} },
        // A cancelled save goes by a route, which reads the error the quiet route leads there with.
        .{
            .name = .@"Op.Save",
            .then = .stay,
            .cancellable = true,
            .effects = &.{.Save},
            .errors = &.{.{ .name = .Cancelled, .do = .to(.@"Cancelled.Route"), .quiet = true }},
        },
    },
    .routes = &.{
        .{ .name = .@"Cancelled.Route", .cases = &.{.{ .when = .cancelled, .do = .stay }}, .otherwise = .to(.Told) },
    },
    .effects = &.{ .{ .name = .Fetch }, .{ .name = .Save }, .{ .name = .Check } },
    .errors = &.{ .{ .name = .Cancelled, .do = .stay, .quiet = true }, .{ .name = .any, .do = .stay } },
};

pub const M = uim.Compiled(machine);
const Rt = uim.Runtime(M);
const One = @import("one_window.zig").OneWindow(M);

pub const conditions = struct {
    /// It takes `anytype`, so that a machine made from this one reads it too.
    pub fn cancelled(failed: anytype) bool {
        const e = failed orelse return false;
        return e.name == .Cancelled;
    }
};

/// The app core: it asks for the operation's one effect, and keeps the errors `step` is handed.
const Core = struct {
    runtime: One,
    told: std.ArrayList(M.Error) = .empty,

    fn create() *Core {
        const c = must(gpa.create(Core));
        c.* = .{ .runtime = undefined };
        c.runtime = .create(gpa, .of(c));
        _ = c.runtime.start();
        return c;
    }

    fn destroy(c: *Core) void {
        c.runtime.destroy();
        c.told.deinit(gpa);
        gpa.destroy(c);
    }

    pub fn state(_: *const Core, _: Allocator, _: []const Rt.Running) State {
        return .{};
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, _: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const l = last orelse switch (op) {
            .@"Op.Fetch" => return .{ .Fetch = {} },
            .@"Op.Save" => return .{ .Save = {} },
            .@"Op.Check" => {
                must(c.told.append(gpa, .Clash));
                return .{ .fail = .{ .name = .Clash, .cause = "" } };
            },
        };
        switch (l) {
            inline else => |ended| switch (ended) {
                .result => return .done,
                .failure => |err| {
                    must(c.told.append(gpa, err.name));
                    return .{ .fail = err };
                },
            },
        }
    }

    /// The call of the one effect the last message asked for.
    fn started(c: *Core) !*const Rt.Request {
        const list = c.runtime.takeStarted();
        if (list.len != 1) return error.TestExpectedOneEffect;
        return list[0];
    }

    fn fail(c: *Core, r: *const Rt.Request, name: M.Error) !*const One.Shown {
        const ev = c.runtime.resolve(r.call.id, r.step, .{ .failure = .{ .name = name, .cause = "" } });
        if (ev != .shown) return error.TestExpectedShown;
        return ev.shown;
    }
};

fn shown(ev: One.Event) !*const One.Shown {
    if (ev != .shown) return error.TestExpectedShown;
    return ev.shown;
}

test "an error route says whether its error is shown, and the tables and the digest hold it" {
    try expect(M.machine.errors[0].quiet);
    try expect(!M.machine.errors[1].quiet);
    comptime var shows = machine;
    shows.errors = comptime &.{ .{ .name = .Cancelled, .do = .stay }, .{ .name = .any, .do = .stay } };
    try expect(uim.Compiled(shows).digest != M.digest);
}

test "a call that fails by a quiet route shows its view with no error, and step is handed it" {
    const c = Core.create();
    defer c.destroy();
    _ = c.runtime.send(.open, {}, null);
    _ = c.runtime.send(.save, {}, null);
    const save = try c.started();
    _ = c.runtime.cancel(save.call.id);
    const ev = try c.fail(save, .Cancelled);
    // The route read the error, and stayed.
    try expectEqual(.Form, ev.top().view);
    try expectEqual(null, ev.@"error");
    try expectEqual(null, (try shown(c.runtime.refresh())).@"error");
    try expectEqualSlices(M.Error, &.{.Cancelled}, c.told.items);
}

test "a quiet route clears the error attached before it, and a route that is not quiet shows its own" {
    const c = Core.create();
    defer c.destroy();
    _ = c.runtime.send(.open, {}, null);
    _ = c.runtime.send(.fetch, {}, null);
    const fetch = try c.started();
    // A route that is not quiet: the error is attached until an accepted action.
    var ev = try shown(c.runtime.send(.check, {}, null));
    try expectEqual(.Clash, ev.@"error".?.name);
    ev = try shown(c.runtime.cancel(fetch.call.id));
    try expectEqual(.Clash, ev.@"error".?.name);
    // The detached fetch, cancelled, follows the quiet route: the Clash is shown no more.
    ev = try c.fail(fetch, .Cancelled);
    try expectEqual(.Form, ev.top().view);
    try expectEqual(null, ev.@"error");
    try expectEqual(null, (try shown(c.runtime.refresh())).@"error");
    try expectEqualSlices(M.Error, &.{ .Clash, .Cancelled }, c.told.items);
}
