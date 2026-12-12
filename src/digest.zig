//! The digest of a compiled machine, `M.digest`: a hash, made when the
//! machine is compiled, of its names, its types and its tables. A log says
//! which machine it was recorded on by it, and a replay refuses a log of
//! another (message_log.zig): a machine whose names, types or tables differ
//! reads a log otherwise, or takes another course on it.
//!
//! What is hashed: the tables (`M.machine`), with the kinds of windows, the
//! app's actions and the targets of the windows, and the dialogs the model
//! opens where the machine has any, so that one with none has the digest of
//! the tables without them; each enum of the machine's names
//! with its names in their order, the param each projection takes, each place
//! an action is given something with the type it is given there, and each
//! type of its values, the arguments and the answers of the projections
//! among them, and the app's error, with the operations whose error can stay the app's, and its
//! model, and the depth of a window's stack where the machine names one other than the
//! default, so that a log of a machine with a deeper stack is refused at its start, and the
//! conditions the machine names as relations where it names any, which change which actions
//! can be available, and the tasks an action or an operation starts and stops where it names
//! any; the types
//! all the way down: the kind of each type, the names of its
//! fields and cases in their order and the type of each, the width of a
//! number and the length of an array. A type that holds itself is hashed
//! once, and where it is held again, by its place among the types hashed. A
//! type's own name and its declarations are not hashed, nor the values of
//! defaults and the functions of the conditions.
//!
//! The hash is FNV-1a of 64 bits, a byte at a time, which compile time can
//! afford.

const std = @import("std");
const def = @import("def.zig");
const m = @import("machine.zig");

/// The digest of the compiled machine `M`.
pub fn of(comptime M: type) u64 {
    comptime {
        @setEvalBranchQuota(100_000_000);
        var d: Digest = .{};
        // The tables, the dialogs the model opens only where it has any: a machine that names
        // none has the digest of the tables without them.
        const t = M.machine;
        for (@typeInfo(@TypeOf(t)).@"struct".field_names) |name| {
            if (!std.mem.eql(u8, name, "opened")) d.value(@field(t, name));
        }
        if (t.opened.len != 0) d.value(t.opened);
        for (typesOf(M)) |T| d.typeOf(T);
        // The param each projection takes, whose type `Argument` holds.
        for (M.definition.projections) |p| d.bytes(@tagName(p.of.name.?));
        // What each place is given, by its view, none for an app action, and its action.
        for (M.given_places) |p| {
            d.value(@as(?u64, if (p.view) |v| @backingInt(v) else null));
            d.int(@backingInt(p.action));
            d.typeOf(p.type);
        }
        // The depth of a window's stack, where the machine names one of its own: one that
        // leaves the default has the digest without it.
        if (M.max_depth != def.default_max_depth) d.int(M.max_depth);
        // The relations, which change which actions can be available, where the machine names
        // any: one that names none has the digest without them.
        if (M.conditions.relations.len != 0) d.value(@as([]const M.Condition, &M.conditions.relations));
        return d.h;
    }
}

/// The names and the types of the values of `M`, which a digest hashes.
fn typesOf(comptime M: type) []const type {
    return &.{
        // The names.
        M.View,          M.Route,        M.Operation,     M.Effect,           M.Task,
        M.Source,        M.Action,       M.Form,          M.NotificationKind, M.List,
        M.Error,         M.DataError,    M.Condition,     M.Variable,         M.Reason,
        M.Projection,    M.Turn,         M.WindowKind,
            // The values.
           M.Window,           M.WindowState,
        M.Payload,       M.ViewParams,   M.ViewModel,     M.OpParams,         M.OpRequest,
        M.Request,       M.Result,       M.Progress,      M.Subject,          M.Settings,
        M.Fields,        M.Notification, M.SourceRequest, M.Item,             M.Failure,
        M.OpError,       M.ErrorInfo,    M.Argument,      M.Answer,           M.AppError,
        M.AppErrorModel,
    };
}

/// Is the field `name` of the type of the tables `T` a list of the tasks an action or an operation
/// starts or stops, which is hashed where it names any?
fn beside(comptime T: type, comptime name: []const u8) bool {
    if (T != m.Action and T != m.Operation) return false;
    return std.mem.eql(u8, name, "starts") or std.mem.eql(u8, name, "stops");
}

const Digest = struct {
    h: u64 = 0xcbf29ce484222325,
    /// The types hashed so far that can hold themselves, in the order they were.
    seen: []const type = &.{},

    fn byte(comptime d: *Digest, comptime b: u8) void {
        d.h = (d.h ^ b) *% 0x100000001b3;
    }

    fn bytes(comptime d: *Digest, comptime s: []const u8) void {
        d.int(s.len);
        for (s) |b| d.byte(b);
    }

    fn int(comptime d: *Digest, comptime x: u64) void {
        for (0..8) |i| d.byte(@truncate(x >> (8 * i)));
    }

    /// A value of the tables: a number, a flag, a name, a list, a struct or
    /// an optional of them.
    fn value(comptime d: *Digest, comptime x: anytype) void {
        const T = @TypeOf(x);
        switch (@typeInfo(T)) {
            .void => {},
            .bool => d.byte(@intFromBool(x)),
            .int, .comptime_int => d.int(x),
            .@"enum" => d.int(@backingInt(x)),
            .optional => if (x) |inner| {
                d.byte(1);
                d.value(inner);
            } else d.byte(0),
            .pointer => |p| switch (p.size) {
                .slice => if (p.child == u8) d.bytes(x) else {
                    d.int(x.len);
                    for (x) |item| d.value(item);
                },
                .one => d.value(x.*),
                else => @compileError("no digest of a " ++ @typeName(T)),
            },
            .@"struct" => |s| inline for (s.field_names) |name| {
                if (comptime beside(T, name)) {
                    // The tasks a way starts and stops, by the name of the list, where it names any.
                    if (@field(x, name).len != 0) {
                        d.bytes(name);
                        d.value(@field(x, name));
                    }
                } else d.value(@field(x, name));
            },
            .@"union" => switch (x) {
                inline else => |case, tag| {
                    d.int(@backingInt(tag));
                    d.value(case);
                },
            },
            else => @compileError("no digest of a " ++ @typeName(T)),
        }
    }

    /// A type, all the way down.
    fn typeOf(comptime d: *Digest, comptime T: type) void {
        const info = @typeInfo(T);
        d.byte(@backingInt(std.meta.activeTag(info)));
        switch (info) {
            .void, .bool => {},
            .int => |i| {
                d.byte(@backingInt(i.signedness));
                d.int(i.bits);
            },
            .float => |f| d.int(f.bits),
            .@"enum" => |e| {
                d.int(e.field_names.len);
                for (e.field_names) |name| d.bytes(name);
            },
            .optional => |o| d.typeOf(o.child),
            .array => |a| {
                d.int(a.len);
                d.typeOf(a.child);
            },
            .pointer => |p| {
                d.byte(@backingInt(p.size));
                d.typeOf(p.child);
            },
            .@"struct" => |s| {
                if (d.again(T)) return;
                d.int(s.field_names.len);
                for (s.field_names, s.field_types) |name, F| {
                    d.bytes(name);
                    d.typeOf(F);
                }
            },
            .@"union" => |u| {
                if (d.again(T)) return;
                d.int(u.field_names.len);
                for (u.field_names, u.field_types) |name, F| {
                    d.bytes(name);
                    d.typeOf(F);
                }
            },
            else => @compileError("no digest of a " ++ @typeName(T)),
        }
    }

    /// Was `T` hashed before? Its place among the types is hashed then;
    /// otherwise it is added to them.
    fn again(comptime d: *Digest, comptime T: type) bool {
        for (d.seen, 0..) |S, i| if (S == T) {
            d.byte(1);
            d.int(i);
            return true;
        };
        d.byte(0);
        d.seen = d.seen ++ .{T};
        return false;
    }
};
