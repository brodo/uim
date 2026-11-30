//! What a test reads of a runtime it drives as the host does: the event a message led to, and
//! the requests it started. Each takes a `*Runtime(M)` or its one window (`one_window.zig`), and
//! the events of either; a test names the ones it reads: `const shown = queries.shown;`.

const std = @import("std");
const uim = @import("uim");

/// The shown event `ev` is, of a runtime or of its one window.
pub fn shown(ev: anytype) !@FieldType(@TypeOf(ev), "shown") {
    if (ev == .shown) return ev.shown;
    unexpected("shown", ev);
    return error.TestExpectedShown;
}

/// The reason of the rejection `ev` is.
pub fn rejected(ev: anytype) !uim.runtime.RejectedReason {
    if (ev == .rejected) return ev.rejected.reason;
    unexpected("rejected", ev);
    return error.TestExpectedRejected;
}

fn unexpected(comptime wanted: []const u8, ev: anytype) void {
    std.debug.print("expected " ++ wanted ++ ", got {t}", .{ev});
    switch (ev) {
        .rejected => |r| std.debug.print(": {t} ({s})\n", .{ r.reason, r.detail }),
        .failed => |f| std.debug.print(": {t}: {s}\n", .{ f.reason, f.cause }),
        else => std.debug.print("\n", .{}),
    }
}

/// The queries on the requests of `Runtime(M)`.
pub fn Of(comptime M: type) type {
    return struct {
        const Rt = uim.Runtime(M);

        /// The one request the last message started.
        pub fn started(rt: anytype) !*const Rt.Request {
            const list = rt.takeStarted();
            if (list.len == 1) return list[0];
            std.debug.print("expected one request started, got {d}\n", .{list.len});
            for (list) |r| if (r.waitsFor()) |effect| {
                std.debug.print("  {t}, waiting for {t}\n", .{ r.call.op, effect });
            } else {
                std.debug.print("  {t}, not begun\n", .{r.call.op});
            };
            return error.TestExpectedOneEffect;
        }

        /// The one request the last message started, of a call of `op`.
        pub fn startedOf(rt: anytype, op: M.Operation) !*const Rt.Request {
            const r = try started(rt);
            try std.testing.expectEqual(op, r.call.op);
            return r;
        }

        /// Ends the effect `r` waits for with its result, which holds nothing.
        pub fn done(rt: anytype, r: *const Rt.Request) @TypeOf(rt.resolve(0, 0, undefined)) {
            return rt.resolve(r.call.id, r.step, ok(r.waitsFor().?));
        }

        /// The outcome of `effect` that is its result, which holds nothing.
        pub fn ok(effect: M.Effect) Rt.Outcome {
            return .{ .result = switch (effect) {
                inline else => |e| @unionInit(M.Result, @tagName(e), {}),
            } };
        }
    };
}
