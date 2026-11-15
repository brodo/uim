//! Operations of several steps (the machine `steps` of runtime_machines.zig):
//! the types of the `step` hook are built from the effects each operation
//! lists, the app core orders the steps, a failed or cancelled step is handed
//! to it, and the calls of one subject run one at a time. The test acts as
//! the host and resolves each effect itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const machines = @import("runtime_machines.zig");
const M = machines.steps.M;
const R = uim.Runtime(M);
const must = uim.must;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// An app core of steps: it orders the steps of each operation, keeps what
/// they found, and logs every step it is handed.
const Core = struct {
    a: Allocator,
    sealed: []const u8 = "",
    files: i64 = 0,
    /// The error a failed step left a call with, by the id of the call,
    /// until a later step fails the operation with it.
    failures: std.AutoHashMapUnmanaged(u64, R.OpError) = .empty,
    /// "Op.Save Disk.Write" for each step that ended, "Op.Save Disk.Seal Disk.Clash" for one that
    /// failed, "Op.Save first" for the first.
    log: std.ArrayList([]const u8) = .empty,
    /// "Op.Peek 3 Superseded" for each error applyError heard of.
    told: std.ArrayList([]const u8) = .empty,

    pub fn state(_: *const Core, _: Allocator, _: []const R.Running) machines.State {
        return .{ .ok = true };
    }

    pub fn prepare(_: *Core, _: Allocator, comptime op: M.Operation, _: R.Call(op)) R.Prepared(op) {
        return .{ .request = if (op == .@"Op.Save") .{ .note = "fix", .paths = &.{ "a.txt", "b.txt" } } else {} };
    }

    /// The folder the action names.
    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: R.Call(op)) M.Subject {
        const target = switch (call.action) {
            inline else => |payload| payload,
        };
        return .{ .path = target.path orelse "home" };
    }

    /// What a call is doing: its operation and the effect it waits for.
    pub fn doing(_: *const Core, a: Allocator, comptime op: M.Operation, call: R.Call(op)) []const u8 {
        const step_name = if (call.step) |s| @tagName(std.meta.activeTag(s)) else "waiting";
        return must(a.print("{t}: {s}", .{ op, step_name }));
    }

    pub fn applyError(c: *Core, comptime op: M.Operation, call: R.Call(op), err: R.OpError) void {
        must(c.told.append(c.a, must(c.a.print("{t} {d} {t}", .{ op, call.id, err.name }))));
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: R.Call(op), last: ?M.Last(op)) M.Next(op) {
        c.note(op, last);
        switch (op) {
            .@"Op.Save" => {
                const request = call.request.?;
                const l = last orelse return .{ .@"Disk.Clear" = {} };
                switch (l) {
                    .@"Disk.Clear" => |ended| switch (ended) {
                        .result => return .{ .@"Disk.Write" = .{ .paths = request.paths } },
                        .failure => |err| return .{ .fail = err },
                    },
                    .@"Disk.Write" => |ended| switch (ended) {
                        // The step that ended is the call's, with its request.
                        .result => {
                            std.debug.assert(call.step.?.@"Disk.Write".paths.len == request.paths.len);
                            return .{ .@"Disk.Seal" = .{ .note = request.note } };
                        },
                        .failure => |err| return .{ .fail = err },
                    },
                    .@"Disk.Seal" => |ended| switch (ended) {
                        .result => |sealed| {
                            c.sealed = must(c.a.dupe(u8, sealed.id));
                            return .{ .@"Disk.Scan" = {} };
                        },
                        // Count what a clash left behind, and fail after.
                        .failure => |err| return c.countThenFail(op, call.id, err),
                    },
                    .@"Disk.Scan" => |ended| return c.counted(op, call.id, ended),
                }
            },
            .@"Op.Pull" => {
                const l = last orelse return .{ .@"Net.Fetch" = {} };
                return switch (l) {
                    .@"Net.Fetch" => |ended| switch (ended) {
                        .result => .{ .@"Disk.Scan" = {} },
                        // Cancelled or failed: count what is there, and fail after.
                        .failure => |err| c.countThenFail(op, call.id, err),
                    },
                    .@"Disk.Scan" => |ended| c.counted(op, call.id, ended),
                };
            },
            .@"Op.Peek" => {
                const l = last orelse return .{ .@"Disk.Scan" = {} };
                return switch (l) {
                    .@"Disk.Scan" => |ended| c.counted(op, call.id, ended),
                };
            },
        }
    }

    /// Keeps `err` for the call, and asks to count the files.
    fn countThenFail(c: *Core, comptime op: M.Operation, id: u64, err: R.OpError) M.Next(op) {
        must(c.failures.put(c.a, id, .{ .name = err.name, .cause = must(c.a.dupe(u8, err.cause)) }));
        return .{ .@"Disk.Scan" = {} };
    }

    /// The files were counted: done, or failed with the error an earlier step left.
    fn counted(c: *Core, comptime op: M.Operation, id: u64, ended: M.Ended(.@"Disk.Scan")) M.Next(op) {
        switch (ended) {
            .result => |count| c.files = count.files,
            .failure => |err| return .{ .fail = err },
        }
        if (c.failures.fetchRemove(id)) |kept| return .{ .fail = kept.value };
        return .done;
    }

    fn note(c: *Core, comptime op: M.Operation, last: ?M.Last(op)) void {
        const l = last orelse return must(c.log.append(c.a, must(c.a.print("{t} first", .{op}))));
        const text = switch (l) {
            inline else => |ended, effect| switch (ended) {
                .result => must(c.a.print("{t} {t}", .{ op, effect })),
                .failure => |err| must(c.a.print("{t} {t} {t}", .{ op, effect, err.name })),
            },
        };
        must(c.log.append(c.a, text));
    }
};

const Session = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    rt: *R,

    fn create() !*Session {
        const gpa = std.testing.allocator;
        const s = try gpa.create(Session);
        s.arena = .init(gpa);
        s.core = .{ .a = s.arena.allocator() };
        s.rt = R.create(gpa, R.App.of(&s.core));
        _ = s.rt.start();
        return s;
    }

    fn destroy(s: *Session) void {
        s.rt.destroy();
        s.arena.deinit();
        std.testing.allocator.destroy(s);
    }

    /// The effects asked for since the last message, as "id effect".
    fn asked(s: *Session) []const []const u8 {
        const a = s.arena.allocator();
        var out: std.ArrayList([]const u8) = .empty;
        for (s.rt.takeStarted()) |r| must(out.append(a, must(a.print("{d} {t}", .{ r.call.id, r.waitsFor().? }))));
        return out.items;
    }

    fn ok(s: *Session, id: u64, result: M.Result) R.Event {
        return s.rt.resolve(id, .{ .result = result });
    }

    fn fail(s: *Session, id: u64, name: M.Error, cause: []const u8) R.Event {
        return s.rt.resolve(id, .{ .failure = .{ .name = name, .cause = cause } });
    }
};

fn shown(ev: R.Event) !*const R.Shown {
    if (ev != .shown) {
        std.debug.print("expected shown, got {t}\n", .{ev});
        return error.TestUnexpectedEvent;
    }
    return ev.shown;
}

fn expectStrings(expected: []const []const u8, actual: []const []const u8) !void {
    try expectEqual(expected.len, actual.len);
    for (expected, actual) |e, x| try expectEqualStrings(e, x);
}

test "the types of a step are built from the effects an operation lists" {
    const save = M.Operation.@"Op.Save";
    try expectStrings(
        &.{ "Disk.Clear", "Disk.Write", "Disk.Seal", "Disk.Scan" },
        comptime uim.compile.tagNames(M.EffectOf(save)),
    );
    try expectStrings(&.{ "Net.Fetch", "Disk.Scan" }, comptime uim.compile.tagNames(M.EffectOf(.@"Op.Pull")));
    try expectEqual(machines.Paths, @FieldType(M.Next(save), "Disk.Write"));
    try expectEqual(void, @FieldType(M.Next(save), "Disk.Clear"));
    try expectEqual(void, @FieldType(M.Next(save), "done"));
    try expectEqual(R.OpError, @FieldType(M.Next(save), "fail"));
    try expectEqual(machines.Sealed, @FieldType(@FieldType(M.Last(save), "Disk.Seal"), "result"));
    try expectEqual(machines.Note, @FieldType(M.StepOf(save), "Disk.Seal"));
    try expectEqual(machines.Percent, @FieldType(M.StepProgress(.@"Op.Pull"), "Net.Fetch"));
    try expect(!@hasField(M.Last(save), "Net.Fetch"));
    try expect(!@hasField(M.Next(save), "Net.Fetch"));
    try expectEqual(machines.SaveRequest, M.OpRequestOf(save));
    try expectEqual(machines.Count, M.ResultOf(.@"Disk.Scan"));
    try expectEqual(machines.Percent, M.ProgressOf(.@"Net.Fetch"));
    // The request of an operation stays in the core: the effects' types cross.
    try expect(comptime std.mem.indexOfScalar(type, M.crossing, machines.SaveRequest) == null);
    try expect(comptime std.mem.indexOfScalar(type, M.crossing, machines.Paths) != null);
}

test "a call asks for one effect at a time, in the order the app core says" {
    const s = try Session.create();
    defer s.destroy();
    var ev = try shown(s.rt.send(.save, .{ .path = "a" }, null));
    try expectStrings(&.{"1 Disk.Clear"}, s.asked());
    try expectEqual(.@"Disk.Clear", ev.blocking().?.effect.?);
    try expectEqualStrings("Op.Save: Disk.Clear", ev.blocking().?.doing);
    ev = try shown(s.ok(1, .{ .@"Disk.Clear" = {} }));
    try expectStrings(&.{"1 Disk.Write"}, s.asked());
    // The request of the effect comes from that of the call, which `prepare` made once.
    const write = s.rt.request(1).?;
    try expectEqualStrings("b.txt", write.effect.?.@"Disk.Write".paths[1]);
    try expectEqualStrings("fix", write.request.@"Op.Save".note);
    try expectEqualStrings("a", write.subject.?.path);
    try expectEqualStrings("Op.Save: Disk.Write", ev.blocking().?.doing);
    _ = s.ok(1, .{ .@"Disk.Write" = {} });
    try expectStrings(&.{"1 Disk.Seal"}, s.asked());
    try expectEqualStrings("fix", s.rt.request(1).?.effect.?.@"Disk.Seal".note);
    _ = s.ok(1, .{ .@"Disk.Seal" = .{ .id = "s1" } });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    ev = try shown(s.ok(1, .{ .@"Disk.Scan" = .{ .files = 2 } }));
    // The operation has the one outcome of its last step: done, and then its `then`.
    try expectEqual(0, ev.running.len);
    try expectEqual(.Home, ev.view);
    try expectEqual(null, ev.@"error");
    try expectEqual(0, s.asked().len);
    try expectEqualStrings("s1", s.core.sealed);
    try expectEqual(2, s.core.files);
    try expectStrings(
        &.{ "Op.Save first", "Op.Save Disk.Clear", "Op.Save Disk.Write", "Op.Save Disk.Seal", "Op.Save Disk.Scan" },
        s.core.log.items,
    );
}

test "a failed step is handed to step, which goes on and fails the operation after" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.save, .{}, null);
    _ = s.ok(1, .{ .@"Disk.Clear" = {} });
    _ = s.ok(1, .{ .@"Disk.Write" = {} });
    _ = s.asked();
    // The seal fails; the app core counts what the clash left behind.
    var ev = try shown(s.fail(1, .@"Disk.Clash", "a.txt"));
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    try expectEqual(.@"Disk.Scan", ev.blocking().?.effect.?);
    ev = try shown(s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } }));
    try expectEqual(.Err, ev.view);
    try expectEqual(.@"Disk.Clash", ev.@"error".?.name);
    try expectEqualStrings("a.txt", ev.@"error".?.cause);
    try expectEqual(1, s.core.files);
    try expectEqualStrings("Op.Save Disk.Seal Disk.Clash", s.core.log.items[3]);
    // A step that ended with an error no effect ends with, or with the result of another effect, is
    // handed to `step` as the failure `Internal`.
    _ = s.rt.send(.close, {}, null);
    _ = s.rt.send(.save, .{}, null);
    _ = s.asked();
    ev = try shown(s.ok(2, .{ .@"Disk.Scan" = .{ .files = 9 } }));
    try expectEqual(.Internal, ev.@"error".?.name);
    try expectEqualStrings("Op.Save Disk.Clear Internal", s.core.log.items[s.core.log.items.len - 1]);
}

test "cancelling tells the effect in flight, and step says what is left to do" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{}, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    // Progress is that of the effect in flight; the data of another effect is refused.
    var ev = try shown(s.rt.progress(1, .{ .@"Net.Fetch" = .{ .percent = 40 } }));
    try expectEqual(40, ev.running[0].progress.?.@"Net.Fetch".percent);
    try expectEqual(.wrong_payload, s.rt.progress(1, .{ .@"Disk.Scan" = {} }).rejected.reason);
    ev = try shown(s.rt.cancel(1));
    try expect(ev.running[0].cancelling);
    try expect(s.rt.isCancelling(1));
    // The executor stops: the step ends with `Cancelled`, and the app core counts what is there.
    ev = try shown(s.fail(1, .Cancelled, "stopped"));
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    try expect(!ev.running[0].cancelling); // the mark was the cancelled step's
    try expectEqual(null, ev.running[0].progress); // that of the effect in flight
    ev = try shown(s.ok(1, .{ .@"Disk.Scan" = .{ .files = 4 } }));
    try expectEqual(0, ev.running.len);
    try expectEqual(.Home, ev.view); // a concurrent call never navigates
    try expectEqual(4, s.core.files);
    try expectStrings(&.{ "Op.Pull first", "Op.Pull Net.Fetch Cancelled", "Op.Pull Disk.Scan" }, s.core.log.items);

    // An effect that ended too late leaves the mark: the next one is asked for cancelling.
    _ = s.rt.send(.pull, .{}, null);
    _ = s.asked();
    _ = s.rt.cancel(2);
    _ = s.ok(2, .{ .@"Net.Fetch" = {} });
    try expectStrings(&.{"2 Disk.Scan"}, s.asked());
    try expect(s.rt.isCancelling(2));
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 4 } });
    try expect(!s.rt.isCancelling(2));
}

test "a call whose subject equals that of a begun call waits for it, and one of another doesn't" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    // A call of another folder doesn't wait.
    _ = s.rt.send(.peek, .{ .path = "b" }, null);
    try expectStrings(&.{"2 Disk.Scan"}, s.asked());
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 5 } });
    // Calls of the same folder wait before their first step, in the order they were made: nothing comes
    // between the steps of the pull.
    _ = s.rt.send(.peek, .{ .path = "a" }, null);
    var ev = try shown(s.rt.send(.save, .{ .path = "a" }, null));
    try expectEqual(0, s.asked().len);
    try expectEqual(null, ev.blocking().?.effect);
    try expectEqualStrings("Op.Save: waiting", ev.blocking().?.doing);
    try expectEqual(.waiting, s.rt.turnOf(3).?);
    try expectEqual(.waiting, s.rt.turnOf(4).?);
    try expectEqual(.not_available, s.ok(4, .{ .@"Disk.Clear" = {} }).rejected.reason);
    _ = s.ok(1, .{ .@"Net.Fetch" = {} });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    // The pull ends: the peek begins, and the save still waits, behind it.
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectStrings(&.{"3 Disk.Scan"}, s.asked());
    const order = s.rt.calls(s.arena.allocator());
    try expectEqual(2, order.len);
    try expectEqual(.{ 3, .begun }, .{ order[0].request.call.id, order[0].turn });
    try expectEqual(.{ 4, .waiting }, .{ order[1].request.call.id, order[1].turn });
    _ = s.ok(3, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectStrings(&.{"4 Disk.Clear"}, s.asked());
}

test "a call a newer one replaced takes no further step, and holds its subject until its effect ends" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.peek, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    var ev = try shown(s.rt.send(.peek, .{ .path = "a" }, null));
    try expectStrings(&.{"Op.Peek 1 Superseded"}, s.core.told.items);
    try expectEqual(1, ev.running.len); // the replaced call is no longer in flight
    try expectEqual(2, ev.running[0].id);
    try expectEqual(null, ev.running[0].effect); // its effect still holds the folder
    try expectEqual(0, s.asked().len);
    try expect(!s.rt.isInFlight(1) and s.rt.awaits(1));
    // Its effect ends: no step is handed it, and the newer call begins.
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 7 } });
    try expectStrings(&.{"2 Disk.Scan"}, s.asked());
    try expectEqual(0, s.core.files);
    try expectStrings(&.{ "Op.Peek first", "Op.Peek first" }, s.core.log.items);
    try expect(s.rt.isLate(1));
    ev = try shown(s.ok(2, .{ .@"Disk.Scan" = .{ .files = 3 } }));
    try expectEqual(0, ev.running.len);
    try expectEqual(3, s.core.files);
}
