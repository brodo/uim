//! The messages of a session, recorded and replayed. The runtime plus an app
//! core is a deterministic function of the messages it receives
//! (docs/architecture.md, section 1), so the messages of a session are
//! enough to reach its state again: a bug report carries them.
//!
//! `MessageLog(M)` is the runtime's `Recorder`: set on a runtime before its
//! session starts, it keeps a copy of every message the runtime receives,
//! with its data and the time it arrived at, refused ones too, whichever
//! driver sends it. `format` writes the log as JSON, one message per line,
//! and `read` reads that text back. `replay` hands each message to a fresh
//! runtime, in order, at its time, as the driver did; on a fresh app core
//! made as the recorded one was, it reaches
//! the same state and shows the same views. `replaying` does so a message at
//! a time, and says how each ended. A shell gets the text of the log of its
//! core through the C ABI, with `record` and `recorded` (abi.zig).
//!
//!     var log: uim.MessageLog(M) = .init(gpa);
//!     defer log.deinit();
//!     rt.recorder = log.recorder();
//!     // … the session …
//!     const text = try std.fmt.allocPrint(gpa, "{f}", .{log});
//!
//!     var read = try uim.MessageLog(M).read(gpa, text);
//!     defer read.deinit();
//!     var replay = read.replaying(fresh_rt);
//!     while (replay.next()) |replayed| if (replayed.event == .rejected) … ;

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const typed = @import("typed.zig");
const runtime = @import("runtime.zig");
const must = @import("must.zig").must;

/// Why the text of a log could not be read: it is no JSON, or no log of
/// this machine.
pub const ReadError = std.json.ParseError(std.json.Scanner);

/// The value of `T`, a type of a machine, that the JSON `json` holds as
/// `std.json.Stringify` writes it, in `a`. A type of which there is no value,
/// such as the enum of the tasks of a machine without tasks, holds none.
fn valueOf(comptime T: type, a: Allocator, json: std.json.Value) std.json.ParseFromValueError!T {
    // A union of the machine has a case per view, effect or action: the cases are unrolled here.
    @setEvalBranchQuota(1_000_000);
    if (comptime impossible(T)) return error.UnexpectedToken;
    switch (@typeInfo(T)) {
        .void => return switch (json) {
            .object => |object| if (object.count() == 0) {} else error.UnknownField,
            else => error.UnexpectedToken,
        },
        .bool => return switch (json) {
            .bool => |b| b,
            else => error.UnexpectedToken,
        },
        .int => return switch (json) {
            .number_string => |s| try std.fmt.parseInt(T, s, 10),
            else => error.UnexpectedToken,
        },
        .float => return switch (json) {
            .number_string, .string => |s| try std.fmt.parseFloat(T, s),
            else => error.UnexpectedToken,
        },
        .@"enum" => return switch (json) {
            .string => |s| std.meta.stringToEnum(T, s) orelse error.InvalidEnumTag,
            else => error.UnexpectedToken,
        },
        .optional => |o| return switch (json) {
            .null => null,
            else => try valueOf(o.child, a, json),
        },
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8) return switch (json) {
                    .string => |s| try a.dupe(u8, s),
                    else => error.UnexpectedToken,
                };
                const array = switch (json) {
                    .array => |array| array,
                    else => return error.UnexpectedToken,
                };
                const items = try a.alloc(p.child, array.items.len);
                for (items, array.items) |*item, from| item.* = try valueOf(p.child, a, from);
                return items;
            },
            .one => {
                const item = try a.create(p.child);
                item.* = try valueOf(p.child, a, json);
                return item;
            },
            else => @compileError("no log holds a " ++ @typeName(T)),
        },
        .@"struct" => |s| {
            const object = switch (json) {
                .object => |object| object,
                else => return error.UnexpectedToken,
            };
            for (object.keys()) |key| {
                for (s.field_names) |name| {
                    if (std.mem.eql(u8, key, name)) break;
                } else return error.UnknownField;
            }
            var out: T = undefined;
            inline for (s.field_names, s.field_types, s.field_attrs) |name, F, attrs| {
                if (object.get(name)) |field| {
                    @field(out, name) = try valueOf(F, a, field);
                } else if (attrs.defaultValue(F)) |default| {
                    @field(out, name) = default;
                } else return error.MissingField;
            }
            return out;
        },
        .@"union" => |u| {
            const object = switch (json) {
                .object => |object| object,
                else => return error.UnexpectedToken,
            };
            if (object.count() != 1) return error.UnexpectedToken;
            const key = object.keys()[0];
            inline for (u.field_names, u.field_types) |name, F| {
                if (comptime impossible(F)) continue;
                if (std.mem.eql(u8, key, name)) return @unionInit(T, name, try valueOf(F, a, object.values()[0]));
            }
            return error.UnknownField;
        },
        else => @compileError("no log holds a " ++ @typeName(T)),
    }
}

/// Is there no value of `T`? So it is for an enum or a union without cases,
/// and for a struct that holds one.
fn impossible(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"enum" => |e| e.field_names.len == 0,
        .@"union" => |u| for (u.field_types) |F| {
            if (!impossible(F)) break false;
        } else true,
        .@"struct" => |s| for (s.field_types) |F| {
            if (impossible(F)) break true;
        } else false,
        else => false,
    };
}

/// The messages a runtime of the compiled machine `M` received, in the
/// order it received them.
pub fn MessageLog(comptime M: type) type {
    return struct {
        const Self = @This();
        pub const Rt = runtime.Runtime(M);
        /// A message, with its data: the runtime's.
        pub const Input = Rt.Input;

        /// Holds the messages and everything they point to.
        arena: ArenaAllocator,
        inputs: std.ArrayList(Input) = .empty,
        /// The time each message of `inputs` arrived at, in milliseconds
        /// since the Unix epoch, UTC: the runtime's (`setTime`).
        times: std.ArrayList(i64) = .empty,

        pub fn init(gpa: Allocator) Self {
            return .{ .arena = .init(gpa) };
        }

        pub fn deinit(log: *Self) void {
            log.arena.deinit();
            log.* = undefined;
        }

        /// The recorder to set on a runtime, as `rt.recorder`, before its
        /// session starts. The log must outlive the runtime's messages, and
        /// is read once none is handled any more: a host handles them on
        /// its core thread, so it is read after the host is destroyed.
        pub fn recorder(log: *Self) Rt.Recorder {
            return .{ .ptr = log, .heard = heard };
        }

        fn heard(ptr: *anyopaque, at: i64, input: Input) void {
            const log: *Self = @ptrCast(@alignCast(ptr));
            log.add(at, input);
        }

        /// Appends a copy of `input`, which arrived at the time `at`.
        pub fn add(log: *Self, at: i64, input: Input) void {
            const a = log.arena.allocator();
            must(log.inputs.append(a, typed.clone(a, input)));
            must(log.times.append(a, at));
        }

        /// Writes the log as JSON: an object whose `inputs` holds one
        /// message per line, each an object with a field named for its
        /// case, as `{"send":{"action":"open","payload":{"none":{}},"revision":1}}`,
        /// and before it the time it arrived at, `"at"`, unless that is 0:
        /// `{"at":1767225600000,"refresh":{}}`. A name of the machine is a
        /// string, an absent value `null`.
        pub fn format(log: Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            try w.writeAll("{\"inputs\":[");
            for (log.inputs.items, log.times.items, 0..) |input, at, i| {
                try w.writeAll(if (i == 0) "\n" else ",\n");
                var json: std.json.Stringify = .{ .writer = w };
                try json.beginObject();
                if (at != 0) {
                    try json.objectField("at");
                    try json.write(at);
                }
                switch (input) {
                    inline else => |data, case| {
                        try json.objectField(@tagName(case));
                        if (@TypeOf(data) == void) {
                            try json.beginObject();
                            try json.endObject();
                        } else try json.write(data);
                    },
                }
                try json.endObject();
            }
            try w.writeAll("\n]}\n");
        }

        /// The log `text` holds, as `format` writes it. A message without
        /// `"at"` arrived at 0. Nothing of it points into `text`.
        pub fn read(gpa: Allocator, text: []const u8) ReadError!Self {
            var log: Self = .init(gpa);
            errdefer log.deinit();
            const a = log.arena.allocator();
            var scratch: ArenaAllocator = .init(gpa);
            defer scratch.deinit();
            const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
            var doc = try std.json.parseFromSliceLeaky(std.json.Value, scratch.allocator(), text, options);
            const top = switch (doc) {
                .object => |*object| object,
                else => return error.UnexpectedToken,
            };
            for (top.keys()) |key| if (!std.mem.eql(u8, key, "inputs")) return error.UnknownField;
            const inputs = top.getPtr("inputs") orelse return error.MissingField;
            const lines = switch (inputs.*) {
                .array => |array| array.items,
                else => return error.UnexpectedToken,
            };
            for (lines) |*line| {
                const at: i64 = switch (line.*) {
                    .object => |*object| if (object.fetchOrderedRemove("at")) |kv| try valueOf(i64, a, kv.value) else 0,
                    else => 0,
                };
                const input = try valueOf(Input, a, line.*);
                try log.inputs.append(a, input);
                try log.times.append(a, at);
            }
            return log;
        }

        /// Hands every message of the log to `rt`, in order, as `replaying`
        /// does. Returns the event of the last message, valid as the
        /// runtime's events are, or null for an empty log.
        pub fn replay(log: *const Self, rt: *Rt) ?Event {
            var replay_of = log.replaying(rt);
            var last: ?Event = null;
            while (replay_of.next()) |replayed| last = replayed.event;
            return last;
        }

        /// A replay of the log on `rt`, a message each time its `next` is
        /// called. `rt` is fresh, on an app core made as the recorded one
        /// was. The log must outlive the replay.
        pub fn replaying(log: *const Self, rt: *Rt) Replay {
            return .{ .log = log, .rt = rt };
        }

        /// The event a message led to.
        pub const Event = Rt.Event;
        /// A message the runtime refused: what a `rejected` event says.
        pub const Rejected = Rt.Rejected;
        /// The machine is broken: what a `failed` event says.
        pub const Failed = Rt.Failed;

        /// A message of a log that was replayed, and how it ended.
        pub const Replayed = struct {
            /// Its place in the log, from 0.
            index: usize,
            /// The time it arrived at, which the replay set before it.
            at: i64,
            /// The message, as the log holds it.
            input: Input,
            /// The event it led to, valid as the runtime's events are: until
            /// the next message.
            event: Event,
        };

        /// Hands the messages of a log to a runtime one at a time, so that
        /// a caller sees how each ended, and may read the runtime between
        /// two.
        pub const Replay = struct {
            log: *const Self,
            rt: *Rt,
            /// The place of the next message in the log.
            index: usize = 0,

            /// Sets the runtime's time to that of the next message of the
            /// log, hands the message to the runtime, through the function
            /// that received it, and takes the effects it asked for and the
            /// runs of sources it turned on and off, as a driver does; none
            /// is run, since the log holds how each effect ended and what
            /// each run posted. Null once every message is replayed.
            pub fn next(r: *Replay) ?Replayed {
                if (r.index == r.log.inputs.items.len) return null;
                const input = r.log.inputs.items[r.index];
                const at = r.log.times.items[r.index];
                const rt = r.rt;
                rt.setTime(at);
                const event = switch (input) {
                    .start => rt.start(),
                    .send => |s| rt.sendAny(s.action, s.payload, s.revision),
                    .edit => |e| rt.edit(e.fields, e.revision),
                    .resolve => |o| rt.resolve(o.id, o.outcome),
                    .progress => |p| rt.progress(p.id, p.data),
                    .cancel => |id| rt.cancel(id),
                    .notify => |n| rt.notify(n),
                    .start_task => |t| rt.startTask(t),
                    .post => |p| rt.post(p.run, p.notification),
                    .post_task => |p| rt.postTask(p.run, p.task),
                    .end_run => |e| rt.endRun(e.run, e.@"error"),
                    .refresh => rt.refresh(),
                    .refuse => |o| rt.refuse(o),
                };
                _ = rt.takeStarted();
                _ = rt.takeSources();
                defer r.index += 1;
                return .{ .index = r.index, .at = at, .input = input, .event = event };
            }
        };
    };
}
