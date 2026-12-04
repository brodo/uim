//! Operations of several steps (the machine `steps` of runtime_machines.zig):
//! the types of the `step` hook are built from the effects each operation
//! lists, the app core orders the steps, a failed or cancelled step is handed
//! to it, the calls of one subject that write it run one at a time, and those
//! that only read it run beside them. The test acts as the host and resolves
//! each effect itself.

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
/// they found, and logs every step it is handed. What a call found on the
/// way, it keeps on the call (`machines.steps.Left`).
const Core = struct {
    a: Allocator,
    sealed: []const u8 = "",
    files: i64 = 0,
    /// "Op.Save Disk.Write" for each step that ended, "Op.Save Disk.Seal Disk.Clash" for one that
    /// failed, "Op.Save first" for the first.
    log: std.ArrayList([]const u8) = .empty,
    /// "Op.Peek 3 Superseded" for each error a call failed with, which `step` answered or
    /// `applyError` heard of, with "kept 1 Cancelled" for a call that kept something: how many
    /// steps ended, and the error it kept.
    told: std.ArrayList([]const u8) = .empty,
    /// What `state` read of each call in flight, the last time it was asked: "4 Op.Save save b fix
    /// a.txt,b.txt", its id, its operation, its action with the folder of its payload, and for a
    /// save the note and the paths of its request. The hook only reads, and writes it through this.
    made_with: *std.ArrayList([]const u8),
    /// The calls of Op.Survey that counted again.
    recounted: std.ArrayList(u64) = .empty,

    pub fn state(c: *const Core, _: Allocator, running: []const R.Running) machines.State {
        c.made_with.clearRetainingCapacity();
        for (running) |*r| switch (r.op) {
            inline else => |op| {
                const call = r.call(op).?;
                // As a call of another operation it is none.
                std.debug.assert(r.call(if (op == .@"Op.Save") .@"Op.Pull" else .@"Op.Save") == null);
                const action, const target = switch (call.action) {
                    inline else => |payload, tag| .{ @tagName(tag), payload.path orelse "home" },
                };
                const request = if (comptime op == .@"Op.Save") blk: {
                    const paths = must(std.mem.join(c.a, ",", call.request.?.paths));
                    break :blk must(c.a.print(" {s} {s}", .{ call.request.?.note, paths }));
                } else "";
                const text = must(c.a.print("{d} {t} {s} {s}{s}", .{ call.id, op, action, target, request }));
                must(c.made_with.append(c.a, text));
            },
        };
        return .{ .ok = true };
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: M.Operation, _: R.Call(op)) R.Prepared(op) {
        return .{ .request = if (op == .@"Op.Save") .{ .note = "fix", .paths = &.{ "a.txt", "b.txt" } } else {} };
    }

    /// The folder the action names.
    pub fn subject(_: *const Core, _: Allocator, comptime op: M.Operation, call: R.Call(op)) M.Subject {
        const target = switch (call.action) {
            inline else => |payload| payload,
        };
        return .{ .path = target.path orelse "home" };
    }

    /// What a call is doing: its operation and the effect it waits for, and how many steps ended
    /// for one that keeps count.
    pub fn doing(_: *const Core, a: Allocator, comptime op: M.Operation, call: R.Call(op)) []const u8 {
        const effect_name = if (call.effect) |e| @tagName(e) else "waiting";
        if (comptime M.KeptOf(op) == void) return must(a.print("{t}: {s}", .{ op, effect_name }));
        return must(a.print("{t}: {s} after {d}", .{ op, effect_name, call.kept.?.ended }));
    }

    pub fn applyError(c: *Core, comptime op: M.Operation, call: R.Call(op), err: R.OpError) void {
        c.tell(op, call, err);
    }

    /// The call of `op` failed with `err`: what `step` and `applyError` both do.
    fn tell(c: *Core, comptime op: M.Operation, call: R.Call(op), err: R.OpError) void {
        const told = must(c.a.print("{t} {d} {t}", .{ op, call.id, err.name }));
        const kept = if (comptime M.KeptOf(op) == void) null else call.kept;
        const left = if (kept) |k| must(c.a.print(" kept {d} {s}", .{
            k.ended,
            if (k.failure) |f| @tagName(f.name) else "-",
        })) else "";
        must(c.told.append(c.a, must(std.mem.concat(c.a, u8, &.{ told, left }))));
    }

    pub fn step(c: *Core, _: Allocator, comptime op: M.Operation, call: R.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        const next = c.order(op, call, last);
        if (next == .fail) c.tell(op, call.read(), next.fail);
        return next;
    }

    fn order(c: *Core, comptime op: M.Operation, call: R.StepCall(op), last: ?M.Last(op)) M.Next(op) {
        c.note(op, last);
        if (comptime M.KeptOf(op) != void) {
            if (last != null) call.kept.ended += 1;
        }
        switch (op) {
            .@"Op.Save" => {
                const request = call.request;
                const l = last orelse return .{ .@"Disk.Clear" = {} };
                switch (l) {
                    .@"Disk.Clear" => |ended| switch (ended) {
                        .result => return .{ .@"Disk.Write" = .{ .paths = request.paths } },
                        .failure => |err| return .{ .fail = err },
                    },
                    .@"Disk.Write" => |ended| switch (ended) {
                        // The step that ended is the call's, with its request.
                        .result => {
                            const asked = M.requestOf(op, call.step.?);
                            std.debug.assert(asked.@"Disk.Write".paths.len == request.paths.len);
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
                        .failure => |err| return countThenFail(op, call, err),
                    },
                    .@"Disk.Scan" => |ended| return c.counted(op, call, ended),
                }
            },
            .@"Op.Pull" => {
                const l = last orelse return .{ .@"Net.Fetch" = {} };
                return switch (l) {
                    .@"Net.Fetch" => |ended| switch (ended) {
                        .result => .{ .@"Disk.Scan" = {} },
                        // Cancelled or failed: count what is there, and fail after.
                        .failure => |err| countThenFail(op, call, err),
                    },
                    .@"Disk.Scan" => |ended| c.counted(op, call, ended),
                };
            },
            .@"Op.Peek", .@"Op.Look", .@"Op.Survey" => {
                const l = last orelse return .{ .@"Disk.Scan" = {} };
                return switch (l) {
                    .@"Disk.Scan" => |ended| {
                        // A survey that counted no files counts again, once: the same effect, a step later.
                        const none = ended == .result and ended.result.files == 0;
                        const again = std.mem.indexOfScalar(u64, c.recounted.items, call.id) == null;
                        if (op == .@"Op.Survey" and none and again) {
                            must(c.recounted.append(c.a, call.id));
                            return .{ .@"Disk.Scan" = {} };
                        }
                        return c.counted(op, call, ended);
                    },
                };
            },
        }
    }

    /// Keeps `err` on the call, its cause copied with the call's `keep`, and asks to count the files.
    fn countThenFail(comptime op: M.Operation, call: R.StepCall(op), err: R.OpError) M.Next(op) {
        call.kept.failure = .{ .name = err.name, .cause = must(call.keep.dupe(u8, err.cause)) };
        return .{ .@"Disk.Scan" = {} };
    }

    /// The files were counted: done, or failed with the error an earlier step left, if the call
    /// keeps one.
    fn counted(c: *Core, comptime op: M.Operation, call: R.StepCall(op), ended: M.Ended(.@"Disk.Scan")) M.Next(op) {
        switch (ended) {
            .result => |count| c.files = count.files,
            .failure => |err| return .{ .fail = err },
        }
        if (comptime M.KeptOf(op) != void) if (call.kept.failure) |failure| return .{ .fail = failure };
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
    made_with: std.ArrayList([]const u8) = .empty,
    rt: @import("one_window.zig").OneWindow(M),

    fn create() !*Session {
        const gpa = std.testing.allocator;
        const s = try gpa.create(Session);
        s.arena = .init(gpa);
        s.made_with = .empty;
        s.core = .{ .a = s.arena.allocator(), .made_with = &s.made_with };
        s.rt = .create(gpa, R.App.of(&s.core));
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

    /// The step the call `id` waits at; the first for one the runtime no longer holds.
    fn at(s: *Session, id: u64) u32 {
        return s.rt.stepAt(id) orelse 1;
    }

    /// The step the call `id` waits at ends with `result`.
    fn ok(s: *Session, id: u64, result: M.Result) R.One.Event {
        return s.rt.resolve(id, s.at(id), .{ .result = result });
    }

    fn fail(s: *Session, id: u64, name: M.Error, cause: []const u8) R.One.Event {
        return s.rt.resolve(id, s.at(id), .{ .failure = .{ .name = name, .cause = cause } });
    }
};

const shown = @import("queries.zig").shown;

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
    try expect(!comptime M.crosses(machines.SaveRequest));
    try expect(comptime M.crosses(machines.Paths));
}

test "an operation names what its calls keep, which only step writes" {
    const Left = machines.steps.Left;
    try expectEqual(Left, M.KeptOf(.@"Op.Save"));
    try expectEqual(void, M.KeptOf(.@"Op.Peek"));
    try expectEqual(*Left, @FieldType(R.StepCall(.@"Op.Save"), "kept"));
    try expectEqual(Allocator, @FieldType(R.StepCall(.@"Op.Save"), "keep"));
    try expectEqual(?*const Left, @FieldType(R.Call(.@"Op.Save"), "kept"));
    try expectEqual(?*const void, @FieldType(R.Call(.@"Op.Peek"), "kept"));
    // It stays in the core.
    try expect(!comptime M.crosses(Left));
    // A case of the effects of one operation is the machine's `Effect` it names.
    try expectEqual(M.Effect.@"Disk.Scan", M.effectOf(.@"Op.Pull", .@"Disk.Scan"));
    try expectEqual(M.Effect.@"Disk.Seal", M.effectOf(.@"Op.Save", .@"Disk.Seal"));
}

test "a call keeps a value between its steps, which goes with the call" {
    const s = try Session.create();
    defer s.destroy();
    // Done: the save keeps count of its steps, and `doing` reads it.
    _ = s.rt.send(.save, .{}, null);
    _ = s.ok(1, .{ .@"Disk.Clear" = {} });
    var ev = try shown(s.ok(1, .{ .@"Disk.Write" = {} }));
    try expectEqualStrings("Op.Save: Disk.Seal after 2", ev.blocking().?.doing);
    try expectEqual(.@"Disk.Seal", ev.blocking().?.effect.?);
    _ = s.ok(1, .{ .@"Disk.Seal" = .{ .id = "s1" } });
    ev = try shown(s.ok(1, .{ .@"Disk.Scan" = .{ .files = 2 } }));
    try expectEqual(.Home, ev.top().view);
    // Failed: the error of the seal, kept with a cause copied with `keep`, fails the save after the count.
    _ = s.rt.send(.save, .{}, null);
    _ = s.ok(2, .{ .@"Disk.Clear" = {} });
    _ = s.ok(2, .{ .@"Disk.Write" = {} });
    var cause = "clash in a.txt".*;
    _ = s.fail(2, .@"Disk.Clash", &cause);
    @memset(&cause, 'x');
    ev = try shown(s.ok(2, .{ .@"Disk.Scan" = .{ .files = 1 } }));
    try expectEqual(.@"Disk.Clash", ev.@"error".?.name);
    try expectEqualStrings("clash in a.txt", ev.@"error".?.cause);
    _ = s.rt.send(.close, {}, null);
    // A new call starts with `.{}`.
    ev = try shown(s.rt.send(.save, .{}, null));
    try expectEqualStrings("Op.Save: Disk.Clear after 0", ev.blocking().?.doing);
    _ = s.ok(3, .{ .@"Disk.Clear" = {} });
    // The runtime lets go of a call in flight with what it kept: the test's allocator sees no leak.
}

test "a call a newer one replaced is told with what it kept, which goes when its effect ends" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    _ = s.fail(1, .@"Disk.Clash", "fetch");
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    // The newer pull replaces it: `applyError` sees what it kept.
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectStrings(&.{"Op.Pull 1 Superseded kept 1 Disk.Clash"}, s.core.told.items);
    try expect(s.rt.awaits(1));
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 2 } });
    try expectStrings(&.{"2 Net.Fetch"}, s.asked());
    // The newer call keeps its own, from `.{}`.
    const ev = try shown(s.ok(2, .{ .@"Net.Fetch" = {} }));
    try expectEqualStrings("Op.Pull: Disk.Scan after 1", ev.running[0].doing);
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 3 } });
    try expectEqual(3, s.core.files);
    // A call replaced while it waited for its first step kept `.{}`, and goes at once.
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectEqual(.waiting, s.rt.turnOf(4).?);
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectEqualStrings("Op.Pull 4 Superseded kept 0 -", s.core.told.items[2]);
    try expectEqual(null, s.rt.turnOf(4));
    // The runtime lets go of the replaced call 3 and the waiting call 5 with what they kept.
}

test "a call asks for one effect at a time, in the order the app core says" {
    const s = try Session.create();
    defer s.destroy();
    var ev = try shown(s.rt.send(.save, .{ .path = "a" }, null));
    try expectStrings(&.{"1 Disk.Clear"}, s.asked());
    try expectEqual(.@"Disk.Clear", ev.blocking().?.effect.?);
    try expectEqualStrings("Op.Save: Disk.Clear after 0", ev.blocking().?.doing);
    ev = try shown(s.ok(1, .{ .@"Disk.Clear" = {} }));
    try expectStrings(&.{"1 Disk.Write"}, s.asked());
    // The request of the effect comes from that of the call, which `prepare` made once.
    const write = s.rt.request(1).?;
    try expectEqualStrings("b.txt", write.effect.?.@"Disk.Write".paths[1]);
    try expectEqualStrings("fix", write.request.@"Op.Save".note);
    try expectEqualStrings("a", write.subject.?.path);
    // `doing` reads what the call kept: one step ended.
    try expectEqualStrings("Op.Save: Disk.Write after 1", ev.blocking().?.doing);
    _ = s.ok(1, .{ .@"Disk.Write" = {} });
    try expectStrings(&.{"1 Disk.Seal"}, s.asked());
    try expectEqualStrings("fix", s.rt.request(1).?.effect.?.@"Disk.Seal".note);
    _ = s.ok(1, .{ .@"Disk.Seal" = .{ .id = "s1" } });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    ev = try shown(s.ok(1, .{ .@"Disk.Scan" = .{ .files = 2 } }));
    // The operation has the one outcome of its last step: done, and then its `then`.
    try expectEqual(0, ev.running.len);
    try expectEqual(.Home, ev.top().view);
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
    try expectEqual(.Err, ev.top().view);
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
    // `step` tells of the errors it answered with as `applyError` does, through `call.read()`.
    try expectStrings(
        &.{ "Op.Save 1 Disk.Clash kept 4 Disk.Clash", "Op.Save 2 Internal kept 1 -" },
        s.core.told.items,
    );
}

test "the call of a step has its request, and reads as the call of the other hooks" {
    const Left = machines.steps.Left;
    // The request is made before the first step, also the empty one of an operation without a type.
    try expectEqual(machines.SaveRequest, @FieldType(R.StepCall(.@"Op.Save"), "request"));
    try expectEqual(void, M.OpRequestOf(.@"Op.Peek"));
    try expectEqual(void, @FieldType(R.StepCall(.@"Op.Peek"), "request"));
    try expectEqual(?machines.SaveRequest, @FieldType(R.Call(.@"Op.Save"), "request"));
    // `read` is the same call, with `kept` a `*const` to the same value and without `keep`.
    var left: Left = .{ .ended = 2 };
    const paths: []const []const u8 = &.{"a.txt"};
    const call: R.StepCall(.@"Op.Save") = .{
        .action = .{ .save = .{ .path = "a" } },
        .params = {},
        .form = null,
        .view = .Home,
        .stack = &.{.Home},
        .task = null,
        .mode = .blocking,
        .id = 7,
        .window = .{ .id = 1, .window = .{ .main = {} } },
        .request = .{ .note = "fix", .paths = paths },
        .subject = .{ .path = "a" },
        .step = .{ .@"Disk.Write" = .{ .paths = paths } },
        .effect = .@"Disk.Write",
        .kept = &left,
        .keep = std.testing.allocator,
    };
    const read: R.Call(.@"Op.Save") = call.read();
    try expect(!@hasField(R.Call(.@"Op.Save"), "keep"));
    try expectEqual(&left, read.kept.?);
    try expectEqual(2, read.kept.?.ended);
    try expectEqualStrings("fix", read.request.?.note);
    try expectEqual(paths.ptr, read.request.?.paths.ptr);
    try expectEqualStrings("a", read.action.save.path.?);
    try expectEqualStrings("a", read.subject.?.path);
    try expectEqual(.{ 7, .blocking, .Home, null, null }, .{ read.id, read.mode, read.view.?, read.form, read.task });
    try expectEqual(call.stack.ptr, read.stack.ptr);
    try expectEqual(paths.ptr, read.step.?.@"Disk.Write".paths.ptr);
    try expectEqual(.@"Disk.Write", read.effect.?);
}

test "the request of a step is one of all effects, and points where the step does" {
    const save = M.Operation.@"Op.Save";
    const paths: []const []const u8 = &.{ "a.txt", "b.txt" };
    const write = M.requestOf(save, .{ .@"Disk.Write" = .{ .paths = paths } });
    try expectEqual(M.Effect.@"Disk.Write", std.meta.activeTag(write));
    try expectEqual(paths.ptr, write.@"Disk.Write".paths.ptr);
    const note = "fix";
    const seal = M.requestOf(save, .{ .@"Disk.Seal" = .{ .note = note } });
    try expectEqual(M.Effect.@"Disk.Seal", std.meta.activeTag(seal));
    try expectEqual(@as([]const u8, note).ptr, seal.@"Disk.Seal".note.ptr);
    // An effect without a request type is the case without data.
    try expectEqual(M.Effect.@"Disk.Scan", std.meta.activeTag(M.requestOf(.@"Op.Pull", .@"Disk.Scan")));
}

test "cancelling tells the effect in flight, and step says what is left to do" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{}, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    // Progress is that of the effect in flight; the data of another effect is refused.
    var ev = try shown(s.rt.progress(1, 1, .{ .@"Net.Fetch" = .{ .percent = 40 } }));
    try expectEqual(40, ev.running[0].progress.?.@"Net.Fetch".percent);
    try expectEqual(.wrong_payload, s.rt.progress(1, 1, .{ .@"Disk.Scan" = {} }).rejected.reason);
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
    try expectEqual(.Home, ev.top().view); // a concurrent call never navigates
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
    try expectEqualStrings("Op.Save: waiting after 0", ev.blocking().?.doing);
    try expectEqual(.waiting, s.rt.turnOf(3).?);
    try expectEqual(.waiting, s.rt.turnOf(4).?);
    // A call that waits for one of its subject has reached no step: it has no effect to end.
    try expectEqual(0, s.rt.stepAt(4).?);
    try expectEqual(.unknown_request, s.rt.resolve(4, 1, .{ .result = .{ .@"Disk.Clear" = {} } }).rejected.reason);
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

test "a reading hook reads what a call in flight was made with, also while it waits for its turn" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    // The save waits for the pull and has taken no step, yet its action, payload and request are there.
    const ev = try shown(s.rt.send(.save, .{ .path = "a" }, null));
    try expectEqual(.waiting, s.rt.turnOf(2).?);
    try expectStrings(&.{ "2 Op.Save save a fix a.txt,b.txt", "1 Op.Pull pull a" }, s.made_with.items);
    // A driver has the calls as the hooks get them from the runtime, the waiting save among them.
    const in_flight = s.rt.running(s.arena.allocator());
    try expectEqual(2, in_flight.len);
    try expectEqual(ev.running[0].id, in_flight[0].id);
    const waiting = in_flight[0].call(.@"Op.Save").?;
    try expectEqualStrings("fix", waiting.request.?.note);
    try expectEqual(null, waiting.step);
    try expectEqual(null, in_flight[0].call(.@"Op.Pull"));
    // The event is data a driver copies: its entries hold no record of the call, and can't be read
    // as one.
    try expect(!@hasField(R.Entry, "made"));
    try expect(!@hasDecl(R.Entry, "call"));
    // A `Running` has the record of its call: only the runtime makes one.
    const fields = @typeInfo(R.Running).@"struct";
    const made = comptime for (fields.field_names, 0..) |name, i| {
        if (std.mem.eql(u8, name, "made")) break i;
    } else unreachable;
    try expect(@typeInfo(fields.field_types[made]) == .pointer);
    try expectEqual(null, fields.field_attrs[made].default_value_ptr);
    // Its turn comes: the first step reads the request it was made with.
    _ = s.ok(1, .{ .@"Net.Fetch" = {} });
    _ = s.asked();
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectStrings(&.{"2 Disk.Clear"}, s.asked());
    try expectStrings(&.{"2 Op.Save save a fix a.txt,b.txt"}, s.made_with.items);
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

test "a call that only reads its subject begins beside a writer of it, and no writer waits for it" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    // The look begins at once, beside the pull.
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    try expectStrings(&.{"2 Disk.Scan"}, s.asked());
    try expectEqual(.begun, s.rt.turnOf(2).?);
    // A writer waits for the writer before it.
    _ = s.rt.send(.peek, .{ .path = "a" }, null);
    try expectEqual(0, s.asked().len);
    try expectEqual(.waiting, s.rt.turnOf(3).?);
    // The look ends while the pull runs: its step takes it, and the peek still waits.
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 4 } });
    try expectEqual(4, s.core.files);
    try expectEqual(0, s.asked().len);
    try expectEqual(.waiting, s.rt.turnOf(3).?);
    // Another look begins beside the pull too, and goes on beside the peek once the pull ends.
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    try expectStrings(&.{"4 Disk.Scan"}, s.asked());
    _ = s.ok(1, .{ .@"Net.Fetch" = {} });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectStrings(&.{"3 Disk.Scan"}, s.asked());
    try expectEqual(.begun, s.rt.turnOf(4).?);
    // A writer made while only a reader of its subject runs begins at once.
    _ = s.ok(3, .{ .@"Disk.Scan" = .{ .files = 2 } });
    _ = s.rt.send(.save, .{ .path = "a" }, null);
    try expectStrings(&.{"5 Disk.Clear"}, s.asked());
    // What the look read is handed to its step while the save runs.
    _ = s.ok(4, .{ .@"Disk.Scan" = .{ .files = 9 } });
    try expectEqual(9, s.core.files);
    try expectEqual(.begun, s.rt.turnOf(5).?);
    try expectStrings(
        &.{ "Op.Pull first", "Op.Look first", "Op.Look Disk.Scan", "Op.Look first", "Op.Pull Net.Fetch" },
        s.core.log.items[0..5],
    );
}

test "readers of one subject run together, and a blocking one blocks the view, not the subject" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    var ev = try shown(s.rt.send(.survey, .{ .path = "a" }, null));
    try expectStrings(&.{ "1 Net.Fetch", "2 Disk.Scan", "3 Disk.Scan" }, s.asked());
    try expectEqual(3, ev.running.len);
    // The survey blocks the view as any blocking call does, and the view shows it.
    try expectEqual(3, ev.blocking().?.id);
    try expectEqual(.@"Disk.Scan", ev.blocking().?.effect.?);
    try expectEqual(.busy, s.rt.send(.look, .{ .path = "a" }, null).rejected.reason);
    ev = try shown(s.ok(3, .{ .@"Disk.Scan" = .{ .files = 6 } }));
    try expectEqual(null, ev.blocking());
    try expectEqual(2, ev.running.len);
    try expectEqual(6, s.core.files);
    // A blocking writer made now waits for the pull, and not for the look; the view stays blocked.
    ev = try shown(s.rt.send(.save, .{ .path = "a" }, null));
    try expectEqual(0, s.asked().len);
    try expectEqual(null, ev.blocking().?.effect);
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectEqual(0, s.asked().len);
    _ = s.ok(1, .{ .@"Net.Fetch" = {} });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectStrings(&.{"4 Disk.Clear"}, s.asked());
}

test "a result of a step the call has left is stale, where the next step asks for the same effect again" {
    const s = try Session.create();
    defer s.destroy();
    var ev = try shown(s.rt.send(.survey, .{ .path = "a" }, null));
    try expectEqual(1, s.rt.takeStarted()[0].step);
    // Progress of the first asking shows on it.
    ev = try shown(s.rt.progress(1, 1, .{ .@"Disk.Scan" = {} }));
    try expect(ev.blocking().?.progress != null);
    // It counted no files: the survey asks for the same effect again, as its second step.
    ev = try shown(s.rt.resolve(1, 1, .{ .result = .{ .@"Disk.Scan" = .{ .files = 0 } } }));
    const second = s.rt.takeStarted();
    try expectEqual(.{ 1, @as(u32, 2) }, .{ second[0].call.id, second[0].step });
    try expectEqual(.@"Disk.Scan", ev.blocking().?.effect.?);
    try expectEqual(null, ev.blocking().?.progress);
    const log = s.core.log.items.len;

    // The first step resolved again, as by a shell that resolves twice, and its progress, late: each
    // is stale, and changes nothing.
    const again = s.rt.resolve(1, 1, .{ .result = .{ .@"Disk.Scan" = .{ .files = 9 } } }).rejected;
    try expectEqual(.stale, again.reason);
    try expectEqual(1, again.message.resolve);
    try expectEqualStrings("the call has left step 1: it waits at step 2", again.detail);
    const late = s.rt.progress(1, 1, .{ .@"Disk.Scan" = {} }).rejected;
    try expectEqual(.stale, late.reason);
    try expectEqual(1, late.message.progress);
    ev = try shown(s.rt.refresh());
    try expectEqual(null, ev.blocking().?.progress); // the first asking's progress doesn't show on the second
    try expectEqual(log, s.core.log.items.len);
    try expectEqual(0, s.core.files);
    try expectEqual(0, s.rt.takeStarted().len);

    // A step the call has not reached is a driver's bug.
    const ahead = s.rt.resolve(1, 3, .{ .result = .{ .@"Disk.Scan" = .{ .files = 9 } } }).rejected;
    try expectEqual(.unknown_request, ahead.reason);
    try expectEqualStrings("the call has not reached step 3: it is at step 2", ahead.detail);
    try expectEqual(.unknown_request, s.rt.progress(1, 0, .{ .@"Disk.Scan" = {} }).rejected.reason);

    // The second step's own result ends the call; then the second is late, as for any call that ended.
    ev = try shown(s.rt.resolve(1, 2, .{ .result = .{ .@"Disk.Scan" = .{ .files = 4 } } }));
    try expectEqual(null, ev.blocking());
    try expectEqual(4, s.core.files);
    ev = try shown(s.rt.resolve(1, 2, .{ .result = .{ .@"Disk.Scan" = .{ .files = 5 } } }));
    try expectEqual(4, s.core.files);
    try expectEqual(null, s.rt.stepAt(1));
}

test "an effect of a replaced call ends at its step; one of a step it left is stale" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Net.Fetch"}, s.asked());
    _ = s.ok(1, .{ .@"Net.Fetch" = {} });
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    try expectEqual(2, s.rt.stepAt(1).?);
    // A newer pull replaces the first while its count is in flight.
    _ = s.rt.send(.pull, .{ .path = "a" }, null);
    try expectEqual(.draining, s.rt.turnOf(1).?);
    // The runtime holds a replaced call while it drains, though no request of it is in flight.
    try expect(s.rt.holds(1) and s.rt.request(1) == null);
    try expectEqual(.stale, s.rt.resolve(1, 1, .{ .result = .{ .@"Net.Fetch" = {} } }).rejected.reason);
    try expectEqual(.draining, s.rt.turnOf(1).?);
    _ = try shown(s.rt.resolve(1, 2, .{ .result = .{ .@"Disk.Scan" = .{ .files = 1 } } }));
    try expectEqual(null, s.rt.turnOf(1));
    try expect(!s.rt.holds(1) and s.rt.holds(2));
    // The newer one begins once the replaced one let go of the folder.
    try expectStrings(&.{"2 Net.Fetch"}, s.asked());
}

test "a newer call replaces an older one of its subject, and none of another" {
    const s = try Session.create();
    defer s.destroy();
    // Two looks of two folders: neither replaces the other, and each result is handed to its step.
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    var ev = try shown(s.rt.send(.look, .{ .path = "b" }, null));
    try expectStrings(&.{ "1 Disk.Scan", "2 Disk.Scan" }, s.asked());
    try expectEqual(0, s.core.told.items.len);
    try expectEqual(2, ev.running.len);
    try expect(s.rt.isInFlight(1) and s.rt.isInFlight(2));
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 4 } });
    try expectEqual(4, s.core.files);
    ev = try shown(s.ok(2, .{ .@"Disk.Scan" = .{ .files = 5 } }));
    try expectEqual(5, s.core.files);
    try expectEqual(0, ev.running.len);
    try expectStrings(
        &.{ "Op.Look first", "Op.Look first", "Op.Look Disk.Scan", "Op.Look Disk.Scan" },
        s.core.log.items,
    );
    // Two of one folder beside one of another: the older of the folder is `Superseded`, and the
    // other goes on.
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    _ = s.rt.send(.look, .{ .path = "b" }, null);
    try expectStrings(&.{ "3 Disk.Scan", "4 Disk.Scan" }, s.asked());
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    try expectStrings(&.{"5 Disk.Scan"}, s.asked());
    try expectStrings(&.{"Op.Look 3 Superseded"}, s.core.told.items);
    try expect(!s.rt.isInFlight(3) and s.rt.isInFlight(4) and s.rt.isInFlight(5));
    _ = s.ok(3, .{ .@"Disk.Scan" = .{ .files = 7 } });
    try expectEqual(5, s.core.files);
    _ = s.ok(4, .{ .@"Disk.Scan" = .{ .files = 8 } });
    try expectEqual(8, s.core.files);
    _ = s.ok(5, .{ .@"Disk.Scan" = .{ .files = 9 } });
    try expectEqual(9, s.core.files);
}

test "a newer writer of another subject leaves an older one's turn as it is" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.peek, .{ .path = "a" }, null);
    _ = s.rt.send(.peek, .{ .path = "b" }, null);
    // Each holds the turn of its own folder.
    try expectStrings(&.{ "1 Disk.Scan", "2 Disk.Scan" }, s.asked());
    try expectEqual(.begun, s.rt.turnOf(1).?);
    try expectEqual(.begun, s.rt.turnOf(2).?);
    try expectEqual(0, s.core.told.items.len);
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 1 } });
    try expectEqual(1, s.core.files);
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 2 } });
    try expectEqual(2, s.core.files);
}

test "a newer reader replaces an older one, and begins beside its effect in flight" {
    const s = try Session.create();
    defer s.destroy();
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    try expectStrings(&.{"1 Disk.Scan"}, s.asked());
    _ = s.rt.send(.look, .{ .path = "a" }, null);
    try expectStrings(&.{"2 Disk.Scan"}, s.asked());
    try expectStrings(&.{"Op.Look 1 Superseded"}, s.core.told.items);
    try expect(!s.rt.isInFlight(1) and s.rt.awaits(1));
    try expectEqual(.draining, s.rt.turnOf(1).?);
    // Neither holds the folder: a writer begins at once.
    _ = s.rt.send(.save, .{ .path = "a" }, null);
    try expectStrings(&.{"3 Disk.Clear"}, s.asked());
    // The replaced look's effect ends: no step is handed it.
    _ = s.ok(1, .{ .@"Disk.Scan" = .{ .files = 7 } });
    try expectEqual(0, s.core.files);
    try expect(s.rt.isLate(1));
    _ = s.ok(2, .{ .@"Disk.Scan" = .{ .files = 3 } });
    try expectEqual(3, s.core.files);
    try expectEqual(0, s.asked().len);
}
