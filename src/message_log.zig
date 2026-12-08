//! The messages of a session, recorded and replayed. The runtime plus an app
//! core is a deterministic function of the messages it receives
//! (docs/architecture.md, section 1), so the messages of a session are
//! enough to reach its state again: a bug report carries them.
//!
//! A log is lines of JSON, each ended by a newline. The first says what the
//! session was recorded on: the digest of the machine (`M.digest`), the build
//! the project's build named, where it named one, and the project's settings.
//! Each line after it is a message the runtime received,
//! with a check of what it led to: a hash of the event the runtime gave for
//! it, of the effects it asked for and of the runs of sources it turned on
//! and off. A result, a failure and a progress report hold the step of their
//! call they report for, `step`, beside its `id`: a line of one without it is
//! not one of a log, and is refused. A message that ended a blocking call
//! whose `then` is a `.reopenWith` or a `.openWith` holds the params the app
//! core's `reopens` gave for each such call, in their order, in `reopened`,
//! after its check, whether its window took them or stayed as it was (another
//! window has those params, or a call holds the slot), or the window of those
//! params opened or came to the front; a line without it met none. A
//! replay hands them to the runtime (`reopens_given`), which takes them in
//! place of asking the app core's `reopens`.
//!
//!     {"machine":"1f0c…","build":"69a82c9d","settings":{"dir":"/tmp"}}
//!     {"message":{"start":{}},"check":{"event":"9a3e…","effects":"0b11…","sources":"77d0…"}}
//!     {"message":{"resolve":{…}},"check":{…},"reopened":[{"Doc":{"doc":"b"}}]}
//!
//! `MessageLog(M)` is the runtime's `Recorder`: set on a runtime before its
//! session starts, it writes each message the runtime receives, with its
//! data, refused ones too, whichever driver sends it, to the `Io.Writer` it
//! is given, a line as each message is done, and keeps nothing. A driver
//! that wants the log in memory gives it a writer into memory. A shell gets
//! each line of its core through the C ABI, with `record` (abi.zig).
//!
//! `Reader` reads the text of a log a line at a time; a text cut off in a
//! line reads up to the last whole one. Its `replaying` hands each message
//! to a fresh runtime, in order, as the driver did, on a fresh app core
//! made from the log's settings: it refuses a log of another machine before
//! any message, compares the check of each message with what the message
//! led to on the replay, and stops at the first that differs. A log of the
//! same machine and another build replays as one of the same build does: the
//! reader holds the build the log names (`Reader.build`), and a driver says
//! which build replays it, so that a person knows whether a message that
//! differs was led otherwise by a change of the code or by a fault. A log made by
//! `messagesOnly` writes the lines of messages without the first line, and
//! `Reader.initMessages` reads them: the simulator replays each session it
//! records so, on a fresh core its maker makes (sim.zig).
//!
//!     var log: uim.MessageLog(M) = .init(&writer, settings, build);
//!     rt.recorder = log.recorder();
//!     // … the session …
//!
//!     var reader = try uim.MessageLog(M).Reader.init(gpa, text);
//!     defer reader.deinit();
//!     // … a fresh core, made from reader.settings.? …
//!     var replay = try reader.replaying(fresh_rt);
//!     while (try replay.next()) |replayed| if (replayed.differs) |part| … ;
//!
//! A value is written as a log holds it: a struct, a union or an enum that
//! declares `pub fn logged(x: T) T` is written, and hashed in the check of
//! each line, as `logged(x)` (`typed.logged`), wherever a value of it is in a
//! message, in `reopened` and in the settings; `uim.Secret` keeps only whether
//! its text is empty. A replay reads `logged(x)` back as the value.
//! It is written as `std.json.Stringify` writes the machine's Zig types, but
//! for a float without a JSON number, which is the string `"NaN"`,
//! `"Infinity"` or `"-Infinity"`, and a field of type `void`, which is `{}`. A text
//! that is no UTF-8 is an array of its bytes, as `std.json.Stringify` writes it, and
//! reads back as the text.
//! A struct, a union or an enum that declares `jsonStringify` is written by
//! it, and one that declares `jsonParseFromValue` is read back by it, as
//! `std.json` does both: a project leaves a setting out of its log so, and
//! the field's default is read back in its place. A type that `jsonStringify`
//! writes in another shape than its fields reads back by its
//! `jsonParseFromValue`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const Writer = std.Io.Writer;
const Stringify = std.json.Stringify;
const runtime = @import("runtime.zig");
const typed = @import("typed.zig");

/// Why the text of a log could not be read: it is no JSON, holds no first
/// line, or a line is not one of a log of this machine.
pub const ReadError = std.json.ParseError(std.json.Scanner) || error{NoFirstLine};

const no_log = "no log holds a ";
const ends_in_sentinel = ", which ends in a sentinel";

/// Writes `x`, a value of the types of a machine, as the JSON of a log: each
/// value as a log holds it (`typed.logged`). A field that is null is left out
/// where `jw`'s options say so, as `std.json` does; a log writes each.
pub fn writeValue(jw: *Stringify, value: anytype) Stringify.Error!void {
    const T = @TypeOf(value);
    const x = typed.logged(value);
    switch (@typeInfo(T)) {
        .void => {
            try jw.beginObject();
            try jw.endObject();
        },
        .bool, .int => try jw.write(x),
        .float => {
            if (std.math.isNan(x)) return jw.write("NaN");
            if (std.math.isInf(x)) return jw.write(if (x > 0) "Infinity" else "-Infinity");
            try jw.write(x);
        },
        .@"enum" => if (comptime std.meta.hasFn(T, "jsonStringify")) try x.jsonStringify(jw) else try jw.write(x),
        .optional => if (x) |inner| try writeValue(jw, inner) else try jw.write(null),
        .pointer => |p| switch (p.size) {
            .slice => {
                if (p.child == u8) return jw.write(x);
                try jw.beginArray();
                for (x) |item| try writeValue(jw, item);
                try jw.endArray();
            },
            .one => try writeValue(jw, x.*),
            else => @compileError("no log holds a " ++ @typeName(T)),
        },
        // As a slice of its items: a text of bytes is a string.
        .array => |a| {
            if (a.sentinel_ptr != null) @compileError(no_log ++ @typeName(T) ++ ends_in_sentinel);
            try writeValue(jw, @as([]const a.child, &x));
        },
        .@"struct" => |s| {
            if (comptime std.meta.hasFn(T, "jsonStringify")) return x.jsonStringify(jw);
            try jw.beginObject();
            inline for (s.field_names, s.field_types) |name, F| {
                const left_out = @typeInfo(F) == .optional and
                    !jw.options.emit_null_optional_fields and @field(x, name) == null;
                if (!left_out) {
                    try jw.objectField(name);
                    try writeValue(jw, @field(x, name));
                }
            }
            try jw.endObject();
        },
        .@"union" => {
            if (comptime std.meta.hasFn(T, "jsonStringify")) return x.jsonStringify(jw);
            try jw.beginObject();
            switch (x) {
                inline else => |case, tag| {
                    try jw.objectField(@tagName(tag));
                    try writeValue(jw, case);
                },
            }
            try jw.endObject();
        },
        else => @compileError("no log holds a " ++ @typeName(T)),
    }
}

/// The value of `T`, a type of a machine, that the JSON `json` holds as
/// `writeValue` writes it, in `a`. A type of which there is no value, such
/// as the enum of the tasks of a machine without tasks, holds none. A field
/// left out reads as its default, and a struct, a union or an enum that
/// declares `jsonParseFromValue` reads by it.
pub fn valueOf(comptime T: type, a: Allocator, json: std.json.Value) std.json.ParseFromValueError!T {
    // A union of the machine has a case per view, effect or action: the cases are unrolled here.
    @setEvalBranchQuota(1_000_000);
    if (comptime typed.impossible(T)) return error.UnexpectedToken;
    // Read by its own, as `std.json` reads it: what its `jsonStringify` writes.
    switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => if (comptime std.meta.hasFn(T, "jsonParseFromValue"))
            return T.jsonParseFromValue(a, json, .{ .allocate = .alloc_always }),
        else => {},
    }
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
            .number_string => |s| try std.fmt.parseFloat(T, s),
            .string => |s| if (std.mem.eql(u8, s, "NaN"))
                std.math.nan(T)
            else if (std.mem.eql(u8, s, "Infinity"))
                std.math.inf(T)
            else if (std.mem.eql(u8, s, "-Infinity"))
                -std.math.inf(T)
            else
                // A float wider than an f64, as `std.json.Stringify` writes one.
                try std.fmt.parseFloat(T, s),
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
                    // Bytes that are no UTF-8, as a file name may be: `std.json.Stringify` writes
                    // them as an array of their numbers.
                    .array => |array| {
                        const bytes = try a.alloc(u8, array.items.len);
                        for (bytes, array.items) |*byte, from| byte.* = try valueOf(u8, a, from);
                        return bytes;
                    },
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
        // A slice of its length.
        .array => |arr| {
            if (arr.sentinel_ptr != null) @compileError(no_log ++ @typeName(T) ++ ends_in_sentinel);
            const items = try valueOf([]const arr.child, a, json);
            if (items.len != arr.len) return error.LengthMismatch;
            return items[0..arr.len].*;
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
                } else if (F == void) {
                    @field(out, name) = {};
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
                if (comptime typed.impossible(F)) continue;
                if (std.mem.eql(u8, key, name)) return @unionInit(T, name, try valueOf(F, a, object.values()[0]));
            }
            return error.UnknownField;
        },
        else => @compileError("no log holds a " ++ @typeName(T)),
    }
}

/// The object of a line, each of whose members is one of `names`.
fn objectOf(json: std.json.Value, comptime names: []const []const u8) ReadError!std.json.ObjectMap {
    const object = switch (json) {
        .object => |object| object,
        else => return error.UnexpectedToken,
    };
    for (object.keys()) |key| {
        for (names) |name| {
            if (std.mem.eql(u8, key, name)) break;
        } else return error.UnknownField;
    }
    return object;
}

/// The hash a log holds as a string of 16 hex digits.
fn hashOf(object: std.json.ObjectMap, name: []const u8) ReadError!u64 {
    return switch (object.get(name) orelse return error.MissingField) {
        .string => |s| if (s.len == 16) try std.fmt.parseInt(u64, s, 16) else error.InvalidNumber,
        else => error.UnexpectedToken,
    };
}

/// The parts of what a message led to that its check hashes.
pub const Part = enum {
    /// The event the runtime gave for the message.
    event,
    /// The effects it asked for: the calls that asked for one, with their requests.
    effects,
    /// The runs of sources it turned on and off.
    sources,
};

/// The messages a runtime of the compiled machine `M` received, in the
/// order it received them, written as a log.
pub fn MessageLog(comptime M: type) type {
    return struct {
        const Self = @This();
        pub const Rt = runtime.Runtime(M);
        /// A message, with its data: the runtime's.
        pub const Input = Rt.Input;
        /// The event a message led to.
        pub const Event = Rt.Event;
        /// A message the runtime refused: what a `rejected` event says.
        pub const Rejected = Rt.Rejected;
        /// The machine is broken: what a `failed` event says.
        pub const Failed = Rt.Failed;

        /// Where the lines go.
        writer: *Writer,
        /// Did a write fail? No line is written after it.
        failed: bool = false,

        /// A log that writes to `writer`, beginning with its first line,
        /// which names the machine and `build`, and holds `settings`. `build`
        /// is a text the project's build hands in, such as the commit it was
        /// made from; null names none, and the first line holds no `build`.
        pub fn init(writer: *Writer, settings: M.Settings, build: ?[]const u8) Self {
            var log: Self = .{ .writer = writer };
            log.write(writeFirst, .{ writer, settings, build });
            return log;
        }

        /// A log that writes to `writer` the lines of messages alone, without the first line:
        /// what a reader made by `Reader.initMessages` reads. The simulator records each
        /// session so, whose cores its maker makes, and not the settings.
        pub fn messagesOnly(writer: *Writer) Self {
            return .{ .writer = writer };
        }

        /// The recorder to set on a runtime, as `rt.recorder`, before its
        /// session starts. The log must outlive the runtime's messages: a
        /// host handles them on its core thread, which writes the lines.
        pub fn recorder(log: *Self) Rt.Recorder {
            return .{ .ptr = log, .heard = heard, .led = led };
        }

        fn heard(ptr: *anyopaque, input: Input) void {
            const log: *Self = @ptrCast(@alignCast(ptr));
            log.write(writeMessage, .{ log.writer, input });
        }

        fn led(ptr: *anyopaque, to: Rt.Led) void {
            const log: *Self = @ptrCast(@alignCast(ptr));
            log.write(writeCheck, .{ log.writer, Check.of(to), to.reopened });
        }

        fn write(log: *Self, comptime f: anytype, args: anytype) void {
            if (log.failed) return;
            @call(.auto, f, args) catch {
                log.failed = true;
            };
        }

        /// `{"machine":"<digest>","build":"<build>","settings":<settings>}`, without `build` where
        /// there is none, and the newline.
        fn writeFirst(w: *Writer, settings: M.Settings, build: ?[]const u8) Writer.Error!void {
            try w.print("{{\"machine\":\"{x:0>16}\",", .{M.digest});
            if (build) |text| {
                try w.writeAll("\"build\":");
                var text_jw: Stringify = .{ .writer = w };
                try writeValue(&text_jw, text);
                try w.writeByte(',');
            }
            try w.writeAll("\"settings\":");
            var jw: Stringify = .{ .writer = w };
            try writeValue(&jw, settings);
            try w.writeAll("}\n");
            try w.flush();
        }

        /// `{"message":<input>`, which the check ends.
        fn writeMessage(w: *Writer, input: Input) Writer.Error!void {
            try w.writeAll("{\"message\":");
            var jw: Stringify = .{ .writer = w };
            try writeValue(&jw, input);
        }

        /// `,"check":{"event":…,"effects":…,"sources":…}`, then
        /// `,"reopened":[<window>,…]` where the message met a `.reopenWith` or a
        /// `.openWith`, `}` and the newline.
        fn writeCheck(w: *Writer, check: Check, reopened: []const M.Window) Writer.Error!void {
            try w.writeAll(",\"check\":{");
            inline for (comptime std.enums.values(Part), 0..) |part, i| {
                if (i != 0) try w.writeByte(',');
                try w.print("\"{t}\":\"{x:0>16}\"", .{ part, @field(check, @tagName(part)) });
            }
            try w.writeByte('}');
            if (reopened.len != 0) {
                try w.writeAll(",\"reopened\":");
                var jw: Stringify = .{ .writer = w };
                try writeValue(&jw, reopened);
            }
            try w.writeAll("}\n");
            try w.flush();
        }

        /// A check of what a message led to: a hash of each part.
        pub const Check = struct {
            event: u64,
            effects: u64,
            sources: u64,

            pub fn of(to: Rt.Led) Check {
                var event: std.hash.Wyhash = .init(0);
                typed.hash(&event, to.event);
                var effects: std.hash.Wyhash = .init(0);
                typed.hash(&effects, to.started);
                var sources: std.hash.Wyhash = .init(0);
                typed.hash(&sources, to.switched);
                return .{ .event = event.final(), .effects = effects.final(), .sources = sources.final() };
            }

            /// The first part in which `a` and `b` differ, null if none does.
            pub fn differs(a: Check, b: Check) ?Part {
                inline for (comptime std.enums.values(Part)) |part| {
                    if (@field(a, @tagName(part)) != @field(b, @tagName(part))) return part;
                }
                return null;
            }
        };

        /// A line of a message, as a reader reads it.
        pub const Line = struct {
            /// The message's place in the log, from 0: the first line is none.
            index: usize,
            /// The line, without its newline: part of the text.
            text: []const u8,
            input: Input,
            check: Check,
            /// The params each `.reopenWith` or `.openWith` the message met gave its window, in
            /// their order:
            /// a replay hands them to the runtime in place of the app core's `reopens`.
            reopened: []const M.Window = &.{},
        };

        /// Reads the text of a log a line at a time. The text must outlive
        /// it.
        pub const Reader = struct {
            gpa: Allocator,
            text: []const u8,
            /// Where the next line begins.
            at: usize,
            /// The digest of the machine the session was recorded on.
            machine: u64,
            /// The build the session was recorded on, in `first`, as the project's build named
            /// it; null for a log that names none.
            build: ?[]const u8,
            /// The project's settings of the session, in `first`; null for a
            /// log of another machine, whose settings this machine can't read.
            settings: ?M.Settings,
            /// Holds the settings.
            first: ArenaAllocator,
            /// Holds the message last read, until the next one is.
            line: ArenaAllocator,
            /// The place of the next message.
            index: usize = 0,

            /// Reads the first line of `text`. `error.NoFirstLine` if `text`
            /// holds no whole line.
            pub fn init(gpa: Allocator, text: []const u8) ReadError!Reader {
                var r: Reader = .{
                    .gpa = gpa,
                    .text = text,
                    .at = 0,
                    .machine = 0,
                    .build = null,
                    .settings = null,
                    .first = .init(gpa),
                    .line = .init(gpa),
                };
                errdefer r.deinit();
                const line = r.nextLine() orelse return error.NoFirstLine;
                const a = r.first.allocator();
                const object = try objectOf(try parse(a, line), &.{ "machine", "build", "settings" });
                r.machine = try hashOf(object, "machine");
                if (object.get("build")) |build| r.build = try valueOf([]const u8, a, build);
                if (r.machine != M.digest) return r;
                const settings = object.get("settings") orelse return error.MissingField;
                r.settings = try valueOf(M.Settings, a, settings);
                return r;
            }

            pub fn deinit(r: *Reader) void {
                r.first.deinit();
                r.line.deinit();
                r.* = undefined;
            }

            /// Reads `text`, the lines of messages a log made without its first line wrote
            /// (`MessageLog.messagesOnly`), as lines of a log of this machine: its settings are
            /// null. The simulator replays a session so, whose maker makes the fresh core.
            pub fn initMessages(gpa: Allocator, text: []const u8) Reader {
                return .{
                    .gpa = gpa,
                    .text = text,
                    .at = 0,
                    .machine = M.digest,
                    .build = null,
                    .settings = null,
                    .first = .init(gpa),
                    .line = .init(gpa),
                };
            }

            /// Was the log recorded on this machine?
            pub fn ofThisMachine(r: *const Reader) bool {
                return r.machine == M.digest;
            }

            /// The next message, valid until the next call; null after the
            /// last whole line. A log of another machine has none.
            pub fn next(r: *Reader) ReadError!?Line {
                if (!r.ofThisMachine()) return null;
                const text = r.nextLine() orelse return null;
                _ = r.line.reset(.retain_capacity);
                const a = r.line.allocator();
                const object = try objectOf(try parse(a, text), &.{ "message", "check", "reopened" });
                const check = try objectOf(object.get("check") orelse return error.MissingField, &.{
                    "event", "effects", "sources",
                });
                const reopened: []const M.Window = if (object.get("reopened")) |given|
                    try valueOf([]const M.Window, a, given)
                else
                    &.{};
                defer r.index += 1;
                return .{
                    .index = r.index,
                    .text = text,
                    .input = try valueOf(Input, a, object.get("message") orelse return error.MissingField),
                    .check = .{
                        .event = try hashOf(check, "event"),
                        .effects = try hashOf(check, "effects"),
                        .sources = try hashOf(check, "sources"),
                    },
                    .reopened = reopened,
                };
            }

            /// What follows the last whole line: the part of a line that was
            /// cut off, empty for a log that ends with its newline.
            pub fn cutOff(r: *const Reader) []const u8 {
                const end = if (std.mem.lastIndexOfScalar(u8, r.text, '\n')) |i| i + 1 else 0;
                return r.text[end..];
            }

            fn nextLine(r: *Reader) ?[]const u8 {
                const end = std.mem.indexOfScalarPos(u8, r.text, r.at, '\n') orelse return null;
                defer r.at = end + 1;
                return r.text[r.at..end];
            }

            fn parse(a: Allocator, line: []const u8) ReadError!std.json.Value {
                const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
                return std.json.parseFromSliceLeaky(std.json.Value, a, line, options);
            }

            /// A replay of the rest of the log on `rt`, a message each time its
            /// `next` is called. `rt` is fresh, on an app core made from
            /// `settings`. `error.OtherMachine` for a log of another machine,
            /// before any message. The reader must outlive the replay.
            pub fn replaying(r: *Reader, rt: *Rt) error{OtherMachine}!Replay {
                if (!r.ofThisMachine()) return error.OtherMachine;
                return .{ .reader = r, .rt = rt };
            }

            /// Hands every message of the rest of the log to `rt`, as
            /// `replaying` does, up to the first whose check differs. Returns
            /// the last message it replayed, null for a log without messages.
            pub fn replay(r: *Reader, rt: *Rt) (ReadError || error{OtherMachine})!?Replayed {
                var replay_of = try r.replaying(rt);
                var last: ?Replayed = null;
                while (try replay_of.next()) |replayed| last = replayed;
                return last;
            }
        };

        /// A message of a log that was replayed, and how it ended.
        pub const Replayed = struct {
            /// Its place in the log, from 0.
            index: usize,
            /// The message, as the log holds it, and its line.
            input: Input,
            text: []const u8,
            /// The event it led to, valid as the runtime's events are: until
            /// the next message.
            event: Event,
            /// The first part in which what it led to differs from what the
            /// log's check says; null if none does. The replay stops after it.
            differs: ?Part,
        };

        /// Hands the messages of a log to a runtime one at a time, so that
        /// a caller sees how each ended, and may read the runtime between
        /// two.
        pub const Replay = struct {
            reader: *Reader,
            rt: *Rt,
            /// The message whose check differed, and in which part.
            differed: ?struct { index: usize, part: Part } = null,

            /// Hands the next message of the log to the runtime, through the
            /// function that received it, and takes the effects it asked for and the
            /// runs of sources it turned on and off, as a driver does; none
            /// is run, since the log holds how each effect ended and what
            /// each run posted. It compares what the message led to with
            /// the check of its line. Null once every message is replayed,
            /// or after one whose check differed.
            pub fn next(r: *Replay) ReadError!?Replayed {
                if (r.differed != null) return null;
                const line = try r.reader.next() orelse return null;
                const rt = r.rt;
                // The params the session's `.reopenWith`s and `.openWith`s gave, whatever
                // `reopens` answers now.
                rt.reopens_given = line.reopened;
                defer rt.reopens_given = &.{};
                const event = line.input.to(rt);
                const to: Rt.Led = .{ .event = event, .started = rt.takeStarted(), .switched = rt.takeSources() };
                const differs = Check.differs(line.check, .of(to));
                if (differs) |part| r.differed = .{ .index = line.index, .part = part };
                return .{
                    .index = line.index,
                    .input = line.input,
                    .text = line.text,
                    .event = event,
                    .differs = differs,
                };
            }
        };
    };
}

test "a text that is no UTF-8 is an array of its bytes, and reads back" {
    var arena: ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Named = struct { path: []const u8, other: ?[]const u8 };
    const named: Named = .{ .path = "latin-\xe9.txt", .other = "plain" };
    var out: Writer.Allocating = .init(a);
    var jw: Stringify = .{ .writer = &out.writer };
    try writeValue(&jw, named);
    try std.testing.expectEqualStrings(
        \\{"path":[108,97,116,105,110,45,233,46,116,120,116],"other":"plain"}
    , out.written());
    const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
    const json = try std.json.parseFromSliceLeaky(std.json.Value, a, out.written(), options);
    const read = try valueOf(Named, a, json);
    try std.testing.expectEqualStrings(named.path, read.path);
    try std.testing.expectEqualStrings("plain", read.other.?);
    // A number that is no byte is none.
    const wide = try std.json.parseFromSliceLeaky(std.json.Value, a, "[300]", options);
    try std.testing.expectError(error.Overflow, valueOf([]const u8, a, wide));
}

test "an array is written as a slice of its items is, and reads back at its length alone" {
    var arena: ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Pair = struct { names: [2][]const u8, code: [3]u8, odd: [2]u8 };
    const pair: Pair = .{ .names = .{ "a", "b" }, .code = "xyz".*, .odd = .{ 0xe9, 'a' } };
    var out: Writer.Allocating = .init(a);
    var jw: Stringify = .{ .writer = &out.writer };
    try writeValue(&jw, pair);
    try std.testing.expectEqualStrings(
        \\{"names":["a","b"],"code":"xyz","odd":[233,97]}
    , out.written());
    const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
    const json = try std.json.parseFromSliceLeaky(std.json.Value, a, out.written(), options);
    try std.testing.expect(typed.eql(pair, try valueOf(Pair, a, json)));
    // Another length is none.
    const short = try std.json.parseFromSliceLeaky(std.json.Value, a, "[\"a\"]", options);
    try std.testing.expectError(error.LengthMismatch, valueOf([2][]const u8, a, short));
    const long = try std.json.parseFromSliceLeaky(std.json.Value, a, "\"wxyz\"", options);
    try std.testing.expectError(error.LengthMismatch, valueOf([3]u8, a, long));
}

test "a float without a JSON number is a string, and reads back" {
    var arena: ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Ratios = struct { ratios: []const f64, none: void, wide: f32 };
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const ratios: Ratios = .{ .ratios = &.{ 0.5, nan, inf, -inf }, .none = {}, .wide = -inf };
    var out: Writer.Allocating = .init(a);
    var jw: Stringify = .{ .writer = &out.writer };
    try writeValue(&jw, ratios);
    try std.testing.expectEqualStrings(
        \\{"ratios":[0.5,"NaN","Infinity","-Infinity"],"none":{},"wide":"-Infinity"}
    , out.written());
    const options: std.json.ParseOptions = .{ .allocate = .alloc_always, .parse_numbers = false };
    const json = try std.json.parseFromSliceLeaky(std.json.Value, a, out.written(), options);
    const read = try valueOf(Ratios, a, json);
    try std.testing.expectEqual(0.5, read.ratios[0]);
    try std.testing.expect(std.math.isNan(read.ratios[1]));
    try std.testing.expectEqual(inf, read.ratios[2]);
    try std.testing.expectEqual(-inf, read.ratios[3]);
    try std.testing.expectEqual(-std.math.inf(f32), read.wide);
    // Another string is no float.
    const other = try std.json.parseFromSliceLeaky(std.json.Value, a, "\"many\"", options);
    try std.testing.expectError(error.InvalidCharacter, valueOf(f64, a, other));
}
