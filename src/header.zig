//! Writes the C header of the ABI that `abi.exportAll` exports for a
//! compiled machine: the functions, the event structs, an id type with a
//! constant for every view, operation, error, action, form, notification
//! kind, list and task, a struct for every type a value of the ABI has, and
//! typed `static inline` functions over the exported ones: one that reads
//! each value of an event, an effect or a window as its struct, and one that
//! sends each action, edits each field of a form, resolves each operation
//! with a result, sends each notification and names each id. `uim-gen` is a
//! program built around `write` for one machine.
//!
//! The types are read from the Zig types of the machine (cabi.zig says how
//! each is held in C):
//! - a struct is `<prefix>_<Name>`, named as its Zig type without its
//!   namespace, and a field as its field
//! - an enum is a C enum `<prefix>_<Name>` with a constant
//!   `<PREFIX>_<Name>_<case>` per case
//! - a character of a name that can't be part of a C identifier becomes `_`
//!
//! Two things that need the same C name, and a field called as a word C
//! reserves, are compile errors.

const std = @import("std");
const Writer = std.Io.Writer;
const abi = @import("abi.zig");
const def = @import("def.zig");
const cabi = @import("cabi.zig");
const compile = @import("compile.zig");
const rt_mod = @import("runtime.zig");

/// Is `prefix` one a header can be written for: a C identifier?
pub fn isPrefix(prefix: []const u8) bool {
    if (!isFieldName(prefix)) return false;
    for (prefix) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') return false;
    return true;
}

/// Writes the header of the compiled machine `M` for the prefix `prefix`,
/// which `isPrefix` accepts.
pub fn write(comptime M: type, prefix: []const u8, w: *Writer) Writer.Error!void {
    @setEvalBranchQuota(100_000_000);
    comptime cabi.requireLayouts(M.crossing);
    const types = comptime typesOf(M);
    comptime checkNames(M, types);
    const d = M.definition;
    var upper_buffer: [64]u8 = undefined;
    const upper = std.ascii.upperString(&upper_buffer, prefix[0..@min(prefix.len, upper_buffer.len)]);
    const h: Header = .{ .prefix = prefix, .upper = upper, .w = w };

    try h.fixed(intro);
    try h.fixed(
        \\#ifndef $P_UIM_H
        \\#define $P_UIM_H
        \\
        \\#include <stddef.h>
        \\#include <stdint.h>
        \\
        \\#ifdef __cplusplus
        \\extern "C" {
        \\#endif
        \\
        \\
    );

    // ---- the ids ----

    const actions = comptime plain(compile.tagNames(M.Action));
    const forms = comptime noted(compile.tagNames(M.Form), caseTypes(M.Fields), "fields");
    const kinds = comptime noted(compile.tagNames(M.NotificationKind), caseTypes(M.Notification), "data");
    const lists = comptime noted(compile.tagNames(M.List), caseTypes(M.Item), "items");
    try h.ids("view", "The views: `view_id` of $p_shown.", comptime viewNotes(d));
    try h.ids("op", "The operations: `op_id` of $p_effect.", comptime opNotes(M));
    try h.ids("error", "The errors: `error_id` of $p_error_info and $p_op_error.", comptime errorNotes(M));
    try h.ids("action", "The actions: `action` of $p_send, and the `actions` of $p_shown.", actions);
    try h.ids("form", "The forms: `form` of $p_edit, and `form_id` of $p_form.", forms);
    try h.ids("notification", "The notification kinds: `kind` of $p_notify.", kinds);
    try h.ids("list", "The lists: `list` of $p_slice and of $p_window.", lists);
    try h.ids("task", "The tasks: `task` of $p_running.", comptime plain(compile.namesOf(d.tasks)));

    try h.fixed(fixed_types);

    // ---- the fields of each form, by their index in $p_form ----

    if (d.forms.len != 0) {
        try h.fixed("/* The fields of each form: the index of each in `errors` and `hints` of $p_form. */\nenum {\n");
        inline for (d.forms) |f| inline for (@typeInfo(f.type).@"struct".field_names, 0..) |field, i| {
            const form = comptime ident(@tagName(f.name));
            try h.fixed(comptime std.fmt.comptimePrint("    $P_FIELD_{s}_{s} = {d},\n", .{ form, ident(field), i }));
        };
        try w.writeAll("};\n\n");
    }

    // ---- the types ----

    try w.writeAll("/* The types, named as the Zig types of the machine. */\n\n");
    inline for (types.structs) |T| try h.fixed("typedef struct $p_" ++ cName(T) ++ " $p_" ++ cName(T) ++ ";\n");
    if (types.structs.len != 0) try w.writeAll("\n");
    inline for (types.enums) |T| {
        try h.fixed("typedef enum $p_" ++ cName(T) ++ " {\n");
        inline for (@typeInfo(T).@"enum".field_names, 0..) |case, i|
            try h.fixed(std.fmt.comptimePrint("    $P_{s}_{s} = {d},\n", .{ cName(T), ident(case), i }));
        try h.fixed("} $p_" ++ cName(T) ++ ";\n\n");
    }
    inline for (types.structs) |T| {
        try h.fixed("struct $p_" ++ cName(T) ++ " {\n");
        const names = @typeInfo(T).@"struct".field_names;
        if (names.len == 0) try w.writeAll("    uint8_t unused; /* C has no struct without fields */\n");
        inline for (names) |name| {
            const shape = comptime cabi.shapeOf(T, name);
            if (shape == .optional or shape == .optional_list) try w.print("    uint8_t has_{s};\n", .{name});
            switch (shape) {
                .plain, .optional => {
                    const F = comptime compile.Bare(@FieldType(T, name));
                    try h.fixed("    " ++ declared(F) ++ name ++ ";\n");
                },
                .list, .optional_list => {
                    const Item = cabi.Pointee(T, name);
                    try h.fixed("    const " ++ cType(Item) ++ spaced(cType(Item)) ++
                        (if (Item == []const u8) "const *" else "*") ++ name ++ ";\n");
                    try w.print("    size_t {s}_len;\n", .{name});
                },
                .box => {
                    const P = comptime cType(cabi.Pointee(T, name));
                    try h.fixed("    const " ++ P ++ " *" ++ name ++ "; /* NULL if absent */\n");
                },
            }
        }
        try w.writeAll("};\n\n");
    }

    if (comptime pointer(d.settings)) |P| try h.fixed(
        "/* Creates a core and its threads with `settings`. NULL if that fails, or\n" ++
            " * if the settings are NULL or can't be read. Nothing happens until\n" ++
            " * $p_start. */\n$p_core *$p_create(const " ++ P ++ " *settings);\n\n",
    ) else try h.fixed(
        "/* Creates a core and its threads; `settings` is NULL: the machine names\n" ++
            " * none. NULL if that fails. Nothing happens until $p_start. */\n" ++
            "$p_core *$p_create(const void *settings);\n\n",
    );
    try h.fixed(fixed_functions);
    try typedFunctions(M, h);

    try h.fixed(
        \\
        \\#ifdef __cplusplus
        \\}
        \\#endif
        \\
        \\#endif /* $P_UIM_H */
        \\
    );
}

const intro =
    \\/* Generated by uim-gen from the machine. Do not edit; change the machine and rebuild.
    \\ *
    \\ * The C ABI of the core: one opaque core, message calls that only queue,
    \\ * and two callbacks that run on the core thread.
    \\ *
    \\ * Memory: an event and an effect a callback is passed, and a window
    \\ * $p_slice returns, are each one allocation with everything they point
    \\ * to, and belong to the shell until it gives them back with
    \\ * $p_release_event, $p_release_effect or $p_release_window: from any
    \\ * thread, also after $p_destroy, which frees none of them. What a
    \\ * function is passed, and everything that points to, is copied before
    \\ * the function returns.
    \\ *
    \\ * A string is UTF-8 and ends with a zero byte. An array is a pointer `x`
    \\ * and a count `x_len`; the pointer must not be read when the count is 0.
    \\ * An enum and an id are C enums, as wide as a uint32_t; a flag is a
    \\ * uint8_t that is 0 or 1.
    \\ *
    \\ * The values with a type in the machine are `const void *` in the structs
    \\ * of the ABI: the params and the view model of a view, the fields of its
    \\ * form, the items of its lists, the payload of an action, the payload,
    \\ * the subject and the result of an effect, the data of an error and of a
    \\ * notification. The `static inline` functions at the end read and pass
    \\ * each as its struct: $p_shown_<View>, $p_params_<View>, $p_form_<Form>,
    \\ * $p_effect_<Op>, $p_items_<list>, $p_send_<action>,
    \\ * $p_edit_<Form>_<field>, $p_resolve_<Op> and $p_notify_<kind>. Each
    \\ * reads NULL for a value of another view, operation, form or list.
    \\ *
    \\ * In a struct, a field whose type is `?T` has a `has_x` in front of it;
    \\ * with `has_x` 0 the value is absent and `x` must not be read. A `?T`
    \\ * whose `T` holds the struct itself is a pointer instead, NULL when
    \\ * absent.
    \\ *
    \\ * A function names a view, an operation, an action, a form, a
    \\ * notification kind, a list and a task by its id, and so does an event.
    \\ * $p_<kind>_name(id) names an id, for logging.
    \\ *
    \\ * What the core is passed is checked: an id out of range, a string that
    \\ * is NULL or not UTF-8, an array that is NULL though its count is not 0
    \\ * and an enum out of range refuse the message with a $p_rejected event,
    \\ * or fail the effect as `Internal`.
    \\ */
    \\
;

/// One id of a kind: its name and a note of what goes with it, in which
/// `$p` stands for the prefix.
const Id = struct { name: []const u8, note: []const u8 = "" };

const Header = struct {
    prefix: []const u8,
    upper: []const u8,
    w: *Writer,

    /// Writes `text` with the prefix in place of `$p` and, in capitals, `$P`.
    fn fixed(h: Header, comptime text: []const u8) Writer.Error!void {
        comptime var rest: []const u8 = text;
        inline while (comptime std.mem.indexOfScalar(u8, rest, '$')) |i| {
            try h.w.writeAll(rest[0..i]);
            try h.w.writeAll(if (rest[i + 1] == 'p') h.prefix else h.upper);
            rest = rest[i + 2 ..];
        }
        try h.w.writeAll(rest);
    }

    /// The id type `<prefix>_<kind>_id`: a C enum with a constant
    /// `<PREFIX>_<KIND>_<name>` per id, its index. A `uint32_t` for a kind
    /// without ids, since C has no enum without constants.
    fn ids(
        h: Header,
        comptime kind: []const u8,
        comptime title: []const u8,
        comptime of: []const Id,
    ) Writer.Error!void {
        try h.fixed("/* " ++ title ++ " */\n");
        if (of.len == 0) return h.fixed("typedef uint32_t $p_" ++ kind ++ "_id; /* the machine has none */\n\n");
        try h.fixed("typedef enum $p_" ++ kind ++ "_id {\n");
        inline for (of, 0..) |id, i| {
            const note = if (id.note.len == 0) "" else " /* " ++ id.note ++ " */";
            const constant = comptime upperOf(kind) ++ "_" ++ ident(id.name);
            const line = comptime std.fmt.comptimePrint("    $P_{s} = {d},{s}\n", .{ constant, i, note });
            try h.fixed(line);
        }
        try h.fixed("} $p_" ++ kind ++ "_id;\n\n");
    }

    /// `<prefix>_<kind>_name`: the name of an id, for logging; NULL for an
    /// id the machine doesn't have.
    fn nameFunction(h: Header, comptime kind: []const u8, comptime names: []const []const u8) Writer.Error!void {
        try h.fixed("static inline const char *$p_" ++ kind ++ "_name($p_" ++ kind ++ "_id id) {\n");
        if (names.len == 0) return h.fixed("    (void)id;\n    return NULL;\n}\n\n");
        try h.w.writeAll("    switch (id) {\n");
        inline for (names) |name| {
            try h.fixed("    case $P_" ++ upperOf(kind) ++ "_" ++ ident(name) ++ ": return \"");
            try std.zig.stringEscape(name, h.w);
            try h.w.writeAll("\";\n");
        }
        try h.w.writeAll("    default: return NULL;\n    }\n}\n\n");
    }
};

/// The functions of the header that are written for the machine at hand.
fn typedFunctions(comptime M: type, h: Header) Writer.Error!void {
    const d = M.definition;
    try h.fixed(
        \\
        \\/* ---- Typed functions over the ones above, for this machine. ---- */
        \\
        \\/* A struct with every field zero, in C and in C++. */
        \\#ifdef __cplusplus
        \\#define $P_ZERO {}
        \\#else
        \\#define $P_ZERO {0}
        \\#endif
        \\
        \\
    );

    // What an event, an effect and a window hold, as their structs.
    try h.fixed(
        \\/* The blocking request the machine waits for: the entry of a shown event's
        \\ * `running` whose mode is blocking, or NULL for none and for another event. */
        \\static inline const $p_running *$p_blocking(const $p_event *event) {
        \\    if (!event || !event->shown) return NULL;
        \\    for (size_t i = 0; i < event->shown->running_len; i++) {
        \\        if (event->shown->running[i].mode == $P_MODE_BLOCKING) return &event->shown->running[i];
        \\    }
        \\    return NULL;
        \\}
        \\
        \\
    );
    inline for (d.views) |v| {
        const name = comptime ident(@tagName(v.name));
        if (comptime pointer(v.view_model)) |P| try h.fixed(
            "/* The view model of a shown event of " ++ @tagName(v.name) ++ ", or NULL for another event. */\n" ++
                "static inline const " ++ P ++ " *$p_shown_" ++ name ++ "(const $p_event *event) {\n" ++
                "    return event && event->shown && event->shown->view_id == $P_VIEW_" ++ name ++ "\n" ++
                "        ? (const " ++ P ++ " *)event->shown->view_model : NULL;\n}\n\n",
        );
        if (comptime pointer(v.params)) |P| try h.fixed(
            "/* The params of a shown event of " ++ @tagName(v.name) ++ ", or NULL for another event. */\n" ++
                "static inline const " ++ P ++ " *$p_params_" ++ name ++ "(const $p_event *event) {\n" ++
                "    return event && event->shown && event->shown->view_id == $P_VIEW_" ++ name ++ "\n" ++
                "        ? (const " ++ P ++ " *)event->shown->params : NULL;\n}\n\n",
        );
    }
    inline for (d.forms) |f| {
        const name = comptime ident(@tagName(f.name));
        if (comptime pointer(f.type)) |P| try h.fixed(
            "/* The fields of the form of a shown event, if it is " ++ @tagName(f.name) ++ ", or NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_form_" ++ name ++ "(const $p_event *event) {\n" ++
                "    return event && event->shown && event->shown->form && event->shown->form->form_id == $P_FORM_" ++
                name ++ "\n        ? (const " ++ P ++ " *)event->shown->form->fields : NULL;\n}\n\n",
        );
    }
    inline for (d.operations) |o| {
        const name = comptime ident(@tagName(o.name));
        if (comptime pointer(o.request)) |P| try h.fixed(
            "/* The payload of an effect of " ++ @tagName(o.name) ++ ", or NULL for another effect. */\n" ++
                "static inline const " ++ P ++ " *$p_effect_" ++ name ++ "(const $p_effect *effect) {\n" ++
                "    return effect && effect->op_id == $P_OP_" ++ name ++
                "\n        ? (const " ++ P ++ " *)effect->payload : NULL;\n}\n\n",
        );
    }
    if (comptime pointer(d.subject)) |P| try h.fixed(
        "/* What an effect acts on, or NULL for an operation without a subject. */\n" ++
            "static inline const " ++ P ++ " *$p_effect_subject(const $p_effect *effect) {\n" ++
            "    return effect ? (const " ++ P ++ " *)effect->subject : NULL;\n}\n\n",
    );
    inline for (comptime compile.tagNames(M.List)) |list| {
        const name = comptime ident(list);
        if (comptime pointer(@FieldType(M.Item, list))) |P| try h.fixed(
            "/* The items of a window of the list " ++ list ++ ", or NULL for a window of another list. */\n" ++
                "static inline const " ++ P ++ " *$p_items_" ++ name ++ "(const $p_window *window) {\n" ++
                "    return window && window->list == $P_LIST_" ++ name ++
                "\n        ? (const " ++ P ++ " *)window->items : NULL;\n}\n\n",
        );
    }

    // The messages, each with its struct.
    inline for (comptime compile.tagNames(M.Action)) |action| {
        const name = comptime ident(action);
        const payloads = comptime payloadsOf(d, action);
        const begin = "static inline void $p_send_" ++ name;
        const call = "    $p_send(core, revision, view_id, $P_ACTION_" ++ name;
        const args = "($p_core *core, uint64_t revision, $p_view_id view_id";
        if (payloads.none) {
            try h.fixed("/* Sends " ++ action ++ ", where it takes no payload. */\n" ++ begin ++ args ++ ") {\n" ++
                call ++ ", NULL);\n}\n\n");
        }
        inline for (payloads.types) |P| {
            const suffix = comptime if (sendNamedByType(payloads)) "_" ++ cName(P) else "";
            const payload = comptime "$p_" ++ cName(P);
            try h.fixed("/* Sends " ++ action ++ " with its payload, where it is a " ++ payload ++ ". */\n" ++
                begin ++ suffix ++ args ++ ", const " ++ payload ++ " *payload) {\n" ++
                call ++ ", payload);\n}\n\n");
        }
    }
    inline for (d.forms) |f| {
        const form = comptime ident(@tagName(f.name));
        const fields_type = comptime "$p_" ++ cName(f.type);
        inline for (@typeInfo(f.type).@"struct".field_names) |field| {
            const shape = comptime cabi.shapeOf(f.type, field);
            const B = compile.Bare(@FieldType(f.type, field));
            const value: struct { []const u8, []const u8 } = comptime switch (shape) {
                .optional => if (@typeInfo(B) == .@"struct")
                    .{ "const " ++ cType(B) ++ " *value", "    fields." ++ field ++ " = *value;\n" }
                else
                    .{ declared(B) ++ "value", "    fields." ++ field ++ " = value;\n" },
                .optional_list => blk: {
                    const Item = cabi.Pointee(f.type, field);
                    const pointer_to = if (Item == []const u8) "const *" else "*";
                    break :blk .{
                        "const " ++ cType(Item) ++ spaced(cType(Item)) ++ pointer_to ++ "value, size_t value_len",
                        "    fields." ++ field ++ " = value;\n    fields." ++ field ++ "_len = value_len;\n",
                    };
                },
                .box => .{
                    "const " ++ cType(cabi.Pointee(f.type, field)) ++ " *value",
                    "    fields." ++ field ++ " = value;\n",
                },
                .plain, .list => unreachable, // the field of a form is `?T`
            };
            const has = if (shape == .box) "" else "    fields.has_" ++ field ++ " = 1;\n";
            try h.fixed("/* An edit of the field " ++ field ++ " of " ++ @tagName(f.name) ++ ". */\n" ++
                "static inline void $p_edit_" ++ form ++ "_" ++ ident(field) ++
                "($p_core *core, uint64_t revision, " ++ value[0] ++ ") {\n" ++
                "    " ++ fields_type ++ " fields = $P_ZERO;\n" ++ has ++ value[1] ++
                "    $p_edit(core, revision, $P_FORM_" ++ form ++ ", &fields);\n}\n\n");
        }
    }
    inline for (d.operations) |o| {
        const name = comptime ident(@tagName(o.name));
        if (comptime pointer(o.result)) |P| try h.fixed(
            "/* Resolves an effect of " ++ @tagName(o.name) ++ " with its result. */\n" ++
                "static inline void $p_resolve_" ++ name ++
                "($p_core *core, uint64_t request_id, const " ++ P ++ " *result) {\n" ++
                "    $p_outcome outcome = {NULL, result};\n" ++
                "    $p_resolve(core, request_id, $P_OP_" ++ name ++ ", &outcome);\n}\n\n",
        );
    }
    inline for (d.notifications) |n| {
        const name = comptime ident(@tagName(n.name));
        if (comptime pointer(n.type)) |P| {
            try h.fixed("/* Sends the notification " ++ @tagName(n.name) ++ ". */\n" ++
                "static inline void $p_notify_" ++ name ++ "($p_core *core, const " ++ P ++ " *data) {\n" ++
                "    $p_notify(core, $P_NOTIFICATION_" ++ name ++ ", data);\n}\n\n");
        } else try h.fixed("/* Sends the notification " ++ @tagName(n.name) ++ ". */\n" ++
            "static inline void $p_notify_" ++ name ++ "($p_core *core) {\n" ++
            "    $p_notify(core, $P_NOTIFICATION_" ++ name ++ ", NULL);\n}\n\n");
    }

    // The names of the ids.
    try h.fixed("/* The name of an id, for logging; NULL for one the machine doesn't have. */\n");
    inline for (id_kinds) |kind| try h.nameFunction(kind, comptime namesOfKind(M, kind));
}

/// The kinds of ids, as they are called in the header.
const id_kinds = [_][]const u8{ "view", "op", "error", "action", "form", "notification", "list", "task" };

fn namesOfKind(comptime M: type, comptime kind: []const u8) []const []const u8 {
    const d = M.definition;
    if (std.mem.eql(u8, kind, "view")) return compile.namesOf(d.views);
    if (std.mem.eql(u8, kind, "op")) return compile.namesOf(d.operations);
    if (std.mem.eql(u8, kind, "error")) return compile.tagNames(M.Error);
    if (std.mem.eql(u8, kind, "action")) return compile.tagNames(M.Action);
    if (std.mem.eql(u8, kind, "form")) return compile.tagNames(M.Form);
    if (std.mem.eql(u8, kind, "notification")) return compile.tagNames(M.NotificationKind);
    if (std.mem.eql(u8, kind, "list")) return compile.tagNames(M.List);
    if (std.mem.eql(u8, kind, "task")) return compile.namesOf(d.tasks);
    unreachable;
}

/// The payloads of an action: the types it names in the views and the
/// global actions, each once, and whether it takes none somewhere. A payload
/// without fields is passed as nothing, so it is none.
const Payloads = struct { types: []const type = &.{}, none: bool = false };

fn payloadsOf(comptime d: def.Machine, comptime action: []const u8) Payloads {
    var out: Payloads = .{};
    var lists: []const []const def.Action = &.{d.global};
    for (d.views) |v| lists = lists ++ .{v.actions};
    for (lists) |list| for (list) |a| {
        if (!std.mem.eql(u8, @tagName(a.name), action)) continue;
        const P: ?type = a.payload;
        if (pointer(P) == null) {
            out.none = true;
        } else if (std.mem.indexOfScalar(type, out.types, P.?) == null) out.types = out.types ++ .{P.?};
    };
    return out;
}

/// Is a send of the action named by its payload's type too? So it is when
/// the action has more than one send.
fn sendNamedByType(comptime payloads: Payloads) bool {
    return payloads.types.len + @intFromBool(payloads.none) > 1;
}

/// The C type a `const void *` of `T` points to, with `$p` for the prefix,
/// or null where nothing is passed: no type, or a struct without fields.
fn pointer(comptime T: ?type) ?[]const u8 {
    const t = T orelse return null;
    return switch (@typeInfo(t)) {
        .void => null,
        .@"struct" => |s| if (s.field_names.len == 0) null else "$p_" ++ cName(t),
        .@"enum" => "$p_" ++ cName(t),
        else => @compileError("a value of the ABI is a struct or an enum, not a " ++ @typeName(t)),
    };
}

/// What a `const void *` of `T` points to, for a note.
fn pointee(comptime T: ?type) []const u8 {
    const p = pointer(T) orelse return "NULL";
    return if (@typeInfo(T.?) == .@"enum") p ++ ", an enum" else p;
}

fn plain(comptime names: []const []const u8) []const Id {
    var out: []const Id = &.{};
    for (names) |name| out = out ++ .{Id{ .name = name }};
    return out;
}

fn noted(comptime names: []const []const u8, comptime types: []const type, comptime what: []const u8) []const Id {
    var out: []const Id = &.{};
    for (names, 0..) |name, i| out = out ++ .{Id{ .name = name, .note = what ++ ": " ++ pointee(types[i]) }};
    return out;
}

fn viewNotes(comptime d: anytype) []const Id {
    var out: []const Id = &.{};
    for (d.views) |v| out = out ++ .{Id{
        .name = @tagName(v.name),
        .note = "params: " ++ pointee(v.params) ++ "; view model: " ++ pointee(v.view_model),
    }};
    return out;
}

fn opNotes(comptime M: type) []const Id {
    const d = M.definition;
    var out: []const Id = &.{};
    for (d.operations) |o| out = out ++ .{Id{
        .name = @tagName(o.name),
        .note = "payload: " ++ pointee(o.request) ++ "; subject: " ++ pointee(if (o.subject) d.subject else null) ++
            "; result: " ++ pointee(o.result),
    }};
    return out;
}

fn errorNotes(comptime M: type) []const Id {
    var out: []const Id = &.{};
    for (compile.tagNames(M.Error)) |name| out = out ++ .{Id{
        .name = name,
        .note = "data: " ++ (if (@hasField(M.Failure, name)) pointee(@FieldType(M.Failure, name)) else "NULL"),
    }};
    return out;
}

/// The C type of `T` where a field or a parameter of it is declared, with
/// `$p` for the prefix.
fn cType(comptime T: type) []const u8 {
    if (T == []const u8) return "char *";
    return switch (@typeInfo(T)) {
        .bool => "uint8_t",
        .int => |i| std.fmt.comptimePrint("{s}int{d}_t", .{ if (i.signedness == .unsigned) "u" else "", i.bits }),
        .float => |f| if (f.bits == 32) "float" else "double",
        .@"enum", .@"struct" => "$p_" ++ cName(T),
        else => unreachable, // `write` refused it (`cabi.requireLayouts`)
    };
}

/// A field or a parameter of the type `T`, up to its name.
fn declared(comptime T: type) []const u8 {
    if (T == []const u8) return "const char *";
    return cType(T) ++ " ";
}

/// What follows a C type before a name: nothing after a `*`, else a space.
fn spaced(comptime c: []const u8) []const u8 {
    return if (c[c.len - 1] == '*') "" else " ";
}

/// The types of the cases of the union `U`.
fn caseTypes(comptime U: type) []const type {
    return @typeInfo(U).@"union".field_types;
}

/// The enums and the structs the header declares.
const Types = struct {
    enums: []const type,
    /// A struct comes after the structs it holds by value.
    structs: []const type,
};

fn typesOf(comptime M: type) Types {
    @setEvalBranchQuota(10_000_000);
    var types: Types = .{ .enums = &.{}, .structs = &.{} };
    var seen: []const type = &.{};
    for (M.crossing) |T| visit(T, &types, &seen);
    return types;
}

fn visit(comptime T: type, comptime types: *Types, comptime seen: *[]const type) void {
    if (T == []const u8) return;
    switch (@typeInfo(T)) {
        .optional => |o| visit(o.child, types, seen),
        .pointer => |p| visit(p.child, types, seen),
        .@"enum" => if (std.mem.indexOfScalar(type, types.enums, T) == null) {
            types.enums = types.enums ++ .{T};
        },
        .@"struct" => |s| {
            if (std.mem.indexOfScalar(type, seen.*, T) != null) return;
            seen.* = seen.* ++ .{T};
            for (s.field_types) |F| visit(F, types, seen);
            types.structs = types.structs ++ .{T};
        },
        else => {},
    }
}

/// The C name of the type `T`, without the prefix.
fn cName(comptime T: type) []const u8 {
    return ident(compile.shortName(T));
}

/// `name` with `_` for every character that can't be part of a C identifier.
fn ident(comptime name: []const u8) []const u8 {
    var out: [name.len]u8 = undefined;
    for (&out, name) |*to, ch| to.* = if (std.ascii.isAlphanumeric(ch) or ch == '_') ch else '_';
    const done = out;
    return &done;
}

fn upperOf(comptime text: []const u8) []const u8 {
    var out: [text.len]u8 = undefined;
    for (&out, text) |*to, ch| to.* = std.ascii.toUpper(ch);
    const done = out;
    return &done;
}

/// Fails the compilation if two things of the header need the same C name,
/// or a field is called as a word C reserves.
fn checkNames(comptime M: type, comptime types: Types) void {
    @setEvalBranchQuota(100_000_000);
    const d = M.definition;
    // Names that follow the prefix as it is, and those that follow it in capitals.
    var lower: Declared = .{};
    var upper: Declared = .{};
    for (fixed_names) |name| lower.add(name, "the ABI");
    for (fixed_constants) |name| upper.add(name, "the ABI");
    for (id_kinds) |kind| {
        lower.add(kind ++ "_id", "the ABI");
        lower.add(kind ++ "_name", "the ABI");
        for (namesOfKind(M, kind)) |name| upper.add(upperOf(kind) ++ "_" ++ ident(name), "the " ++ kind ++ " " ++ name);
    }
    for (types.enums) |T| {
        lower.add(cName(T), "the type " ++ @typeName(T));
        for (@typeInfo(T).@"enum".field_names) |case|
            upper.add(cName(T) ++ "_" ++ ident(case), "the type " ++ @typeName(T));
    }
    for (types.structs) |T| {
        lower.add(cName(T), "the type " ++ @typeName(T));
        for (@typeInfo(T).@"struct".field_names) |name| {
            if (!isFieldName(name)) @compileError(@typeName(T) ++ "." ++ name ++ ": the field has no C name");
        }
    }
    // The typed functions.
    for (d.views) |v| {
        const of = "the view " ++ @tagName(v.name);
        if (pointer(v.view_model) != null) lower.add("shown_" ++ ident(@tagName(v.name)), of);
        if (pointer(v.params) != null) lower.add("params_" ++ ident(@tagName(v.name)), of);
    }
    for (d.forms) |f| {
        const of = "the form " ++ @tagName(f.name);
        if (pointer(f.type) != null) lower.add("form_" ++ ident(@tagName(f.name)), of);
        for (@typeInfo(f.type).@"struct".field_names) |field| {
            lower.add("edit_" ++ ident(@tagName(f.name)) ++ "_" ++ ident(field), of);
            upper.add("FIELD_" ++ ident(@tagName(f.name)) ++ "_" ++ ident(field), of);
        }
    }
    for (d.operations) |o| {
        const of = "the operation " ++ @tagName(o.name);
        if (pointer(o.request) != null) lower.add("effect_" ++ ident(@tagName(o.name)), of);
        if (pointer(o.result) != null) lower.add("resolve_" ++ ident(@tagName(o.name)), of);
    }
    if (pointer(d.subject) != null) lower.add("effect_subject", "the subject");
    for (compile.tagNames(M.List)) |list| {
        if (pointer(@FieldType(M.Item, list)) != null) lower.add("items_" ++ ident(list), "the list " ++ list);
    }
    for (compile.tagNames(M.Action)) |action| {
        const payloads = payloadsOf(d, action);
        if (payloads.none or !sendNamedByType(payloads)) lower.add("send_" ++ ident(action), "the action " ++ action);
        if (sendNamedByType(payloads)) for (payloads.types) |P|
            lower.add("send_" ++ ident(action) ++ "_" ++ cName(P), "the action " ++ action);
    }
    for (d.notifications) |n| lower.add("notify_" ++ ident(@tagName(n.name)), "the notification " ++ @tagName(n.name));
}

const Declared = struct {
    names: []const []const u8 = &.{},
    origins: []const []const u8 = &.{},

    fn add(comptime into: *Declared, comptime name: []const u8, comptime origin: []const u8) void {
        for (into.names, into.origins) |have, from| if (std.mem.eql(u8, have, name))
            @compileError(from ++ " and " ++ origin ++ " both make the C name <prefix>_" ++ name);
        into.names = into.names ++ .{name};
        into.origins = into.origins ++ .{origin};
    }
};

/// What a field can't be called in C or C++.
const reserved = [_][]const u8{
    "auto",     "break",   "case",      "char",     "const",    "continue", "default",  "do",
    "double",   "else",    "enum",      "extern",   "float",    "for",      "goto",     "if",
    "inline",   "int",     "long",      "register", "restrict", "return",   "short",    "signed",
    "sizeof",   "static",  "struct",    "switch",   "typedef",  "union",    "unsigned", "void",
    "volatile", "while",   "bool",      "true",     "false",    "class",    "delete",   "friend",
    "new",      "private", "protected", "public",   "template", "this",     "throw",    "try",
    "catch",    "virtual", "namespace", "operator", "using",    "typename", "explicit", "export",
    "mutable",  "and",     "or",        "not",      "xor",      "typeof",   "nullptr",  "alignas",
    "alignof",  "asm",
};

fn isFieldName(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (reserved) |word| if (std.mem.eql(u8, word, name)) return false;
    return true;
}

const fixed_types =
    \\typedef struct $p_core $p_core;
    \\
    \\typedef enum $p_event_type {
    \\    $P_EVENT_SHOWN = 1, $P_EVENT_REJECTED = 2, $P_EVENT_FINISHED = 3, $P_EVENT_FAILED = 4
    \\} $p_event_type;
    \\
    \\/* The kind of a view. */
    \\typedef enum $p_kind {
    \\    $P_KIND_MAIN = 0, $P_KIND_DIALOG = 1, $P_KIND_FOLDOUT = 2, $P_KIND_POPOVER = 3, $P_KIND_MENU = 4
    \\} $p_kind;
    \\
    \\/* How an operation runs. */
    \\typedef enum $p_mode { $P_MODE_BLOCKING = 0, $P_MODE_DETACHED = 1, $P_MODE_CONCURRENT = 2 } $p_mode;
    \\
    \\typedef struct $p_error_info {
    \\    $p_error_id error_id;
    \\    const char *cause;
    \\} $p_error_info;
    \\
    \\/* A request in flight. `id` is what $p_cancel takes. */
    \\typedef struct $p_running {
    \\    uint64_t id;
    \\    $p_op_id op;
    \\    uint8_t has_task; /* whether it belongs to a background task */
    \\    $p_task_id task; /* if `has_task` */
    \\    $p_mode mode;
    \\    uint8_t cancellable;
    \\    uint8_t cancelling;
    \\} $p_running;
    \\
    \\/* The form of the top view: whether it is valid, how many edits of it the
    \\ * core has applied, its fields ($p_form_<Form> reads them), and an error
    \\ * and a hint per field, NULL for none, indexed by the $P_FIELD_ constants.
    \\ * A text field that has sent more edits than `edits` counts shows what it
    \\ * holds: the event is the echo of an older keystroke. */
    \\typedef struct $p_form {
    \\    $p_form_id form_id;
    \\    uint8_t valid;
    \\    uint64_t edits;
    \\    const void *fields;
    \\    const char *const *errors;
    \\    const char *const *hints;
    \\    size_t fields_len; /* the length of `errors` and `hints` */
    \\} $p_form;
    \\
    \\/* The top view changed, was shown again, or its data changed. Render
    \\ * the view model ($p_shown_<View> reads it), enable exactly `actions`,
    \\ * and pass `revision` and `view_id` back with $p_send. */
    \\typedef struct $p_shown {
    \\    uint64_t revision;
    \\    $p_view_id view_id;
    \\    $p_kind kind;
    \\    const void *params;
    \\    const $p_view_id *stack; /* the open views, the top one last */
    \\    size_t stack_len;
    \\    const $p_error_info *error; /* the error that led to this view, or NULL */
    \\    const void *view_model;
    \\    const $p_form *form; /* the form of the top view, or NULL */
    \\    const $p_action_id *actions; /* the available actions */
    \\    size_t actions_len;
    \\    const $p_running *running; /* the requests in flight; $p_blocking finds the one the machine waits for */
    \\    size_t running_len;
    \\} $p_shown;
    \\
    \\/* The functions whose message can be refused. */
    \\typedef enum $p_message {
    \\    $P_MESSAGE_START = 0,
    \\    $P_MESSAGE_SEND = 1,
    \\    $P_MESSAGE_EDIT = 2,
    \\    $P_MESSAGE_NOTIFY = 3,
    \\    $P_MESSAGE_PROGRESS = 4,
    \\    $P_MESSAGE_RESOLVE = 5,
    \\    $P_MESSAGE_CANCEL = 6,
    \\    $P_MESSAGE_START_TASK = 7
    \\} $p_message;
    \\
    \\/* Why a message was refused: no session runs; the session has already
    \\ * started; it was sent for an older revision; the machine waits for a
    \\ * request; the view has no such action; the action or the task is not
    \\ * available now; the view's form is not valid; the payload or the progress
    \\ * data is of another type; no open view has the form; the core made no
    \\ * request with this id; the operation can't be cancelled; the task runs
    \\ * already; or a value could not be read. A stale message is an ordinary
    \\ * race, which a shell drops; most of the others are bugs of the shell. */
    \\typedef enum $p_rejected_reason {
    \\    $P_REJECTED_NOT_RUNNING = 0,
    \\    $P_REJECTED_ALREADY_STARTED = 1,
    \\    $P_REJECTED_STALE = 2,
    \\    $P_REJECTED_BUSY = 3,
    \\    $P_REJECTED_NO_SUCH_ACTION = 4,
    \\    $P_REJECTED_NOT_AVAILABLE = 5,
    \\    $P_REJECTED_FORM_NOT_VALID = 6,
    \\    $P_REJECTED_WRONG_PAYLOAD = 7,
    \\    $P_REJECTED_NO_FORM = 8,
    \\    $P_REJECTED_UNKNOWN_REQUEST = 9,
    \\    $P_REJECTED_NOT_CANCELLABLE = 10,
    \\    $P_REJECTED_ALREADY_RUNNING = 11,
    \\    $P_REJECTED_UNREADABLE = 12
    \\} $p_rejected_reason;
    \\
    \\/* A message was refused and nothing ran. `message` says which function
    \\ * sent it, and `id` what it was about: the id of the action of a send, of
    \\ * the form of an edit, of the kind of a notify and of the task of a
    \\ * start_task, and the request id of a progress, a resolve and a cancel.
    \\ * Compare `reason`; `detail` says more, for logs. */
    \\typedef struct $p_rejected {
    \\    $p_message message;
    \\    uint8_t has_id; /* 0 for a start, and for an id the machine doesn't have */
    \\    uint64_t id;
    \\    $p_rejected_reason reason;
    \\    const char *detail;
    \\} $p_rejected;
    \\
    \\/* Why the machine is broken: the app core broke its contract, a target
    \\ * needed an open view and none was open, too many steps showed no view,
    \\ * or an operation failed with an error that has no error route. */
    \\typedef enum $p_failed_reason {
    \\    $P_FAILED_INTERNAL = 0, $P_FAILED_NO_VIEW = 1, $P_FAILED_LOOP = 2, $P_FAILED_NO_ERROR_ROUTE = 3
    \\} $p_failed_reason;
    \\
    \\/* The machine is broken: a bug, not a user error. */
    \\typedef struct $p_failed {
    \\    $p_failed_reason reason;
    \\    const char *cause;
    \\} $p_failed;
    \\
    \\/* `type` says which of the pointers is set; the others are NULL, and
    \\ * $P_EVENT_FINISHED sets none. The shell's until $p_release_event. */
    \\typedef struct $p_event {
    \\    $p_event_type type;
    \\    const $p_shown *shown;
    \\    const $p_rejected *rejected;
    \\    const $p_failed *failed;
    \\} $p_event;
    \\
    \\/* A shell effect to run: $p_effect_<Op> reads its payload. The shell's
    \\ * until $p_release_effect. */
    \\typedef struct $p_effect {
    \\    uint64_t request_id;
    \\    $p_op_id op_id;
    \\    const void *payload;
    \\    const void *subject;
    \\} $p_effect;
    \\
    \\/* A failed effect. The error selects the error route. */
    \\typedef struct $p_op_error {
    \\    $p_error_id error_id; /* it says what `data` points to */
    \\    const char *cause; /* NULL is the empty string */
    \\    const void *data; /* not read for an error without data */
    \\} $p_op_error;
    \\
    \\/* A window of a long list, from $p_slice: `items_len` items of the list
    \\ * `list` ($p_items_<list> reads them), NULL if there are none. The
    \\ * shell's until $p_release_window. */
    \\typedef struct $p_window {
    \\    $p_list_id list;
    \\    const void *items;
    \\    size_t items_len;
    \\} $p_window;
    \\
    \\/* The outcome of a shell effect, for $p_resolve. */
    \\typedef struct $p_outcome {
    \\    const $p_op_error *error; /* NULL if the effect succeeded */
    \\    const void *result; /* if `error` is NULL; what it points to depends on the operation */
    \\} $p_outcome;
    \\
    \\/* Receives every event, on the core thread. */
    \\typedef void (*$p_event_fn)(void *ctx, const $p_event *event);
    \\
    \\/* Receives a shell effect to run, on the core thread. The shell reports
    \\ * the outcome with $p_resolve. */
    \\typedef void (*$p_effect_fn)(void *ctx, const $p_effect *effect);
    \\
    \\
;

const fixed_functions =
    \\/* Handles the messages queued so far, stops every thread and frees the
    \\ * core. No callback runs after it returns. Not from inside a callback.
    \\ * The events, effects and windows the shell holds stay valid. */
    \\void $p_destroy($p_core *core);
    \\
    \\/* Passes the callbacks and their context, and begins the session.
    \\ * `on_effect` may be NULL: a shell effect then fails as Internal. No
    \\ * function but $p_destroy may be called before it returns. A second
    \\ * $p_start keeps the callbacks of the first. */
    \\void $p_start($p_core *core, $p_event_fn on_event, $p_effect_fn on_effect, void *ctx);
    \\
    \\/* Messages: queued for the core thread; they return at once. */
    \\/* `revision` and `view_id` are those of the $p_shown the user acted on.
    \\ * `view_id` and `action` say what `payload` points to; `view_id` is used
    \\ * for nothing else. */
    \\void $p_send($p_core *core, uint64_t revision, $p_view_id view_id, $p_action_id action, const void *payload);
    \\/* `form` says what `fields` points to. */
    \\void $p_edit($p_core *core, uint64_t revision, $p_form_id form, const void *fields);
    \\/* `op_id` is the one of the effect. */
    \\void $p_resolve($p_core *core, uint64_t request_id, $p_op_id op_id, const $p_outcome *outcome);
    \\void $p_cancel($p_core *core, uint64_t request_id);
    \\/* `kind` says what `data` points to. */
    \\void $p_notify($p_core *core, $p_notification_id kind, const void *data);
    \\
    \\/* Queries: answered by the core thread; not from inside a callback. */
    \\/* A window of a long list of the view shown at `revision`, the caller's
    \\ * until $p_release_window. NULL if the revision is stale, the view has no
    \\ * such list, or it is called from inside a callback. */
    \\$p_window *$p_slice($p_core *core, uint64_t revision, $p_list_id list, uint32_t offset, uint32_t limit);
    \\
    \\/* Give back what a callback was passed and what $p_slice returned; from
    \\ * any thread, also after $p_destroy. NULL is ignored. */
    \\void $p_release_event(const $p_event *event);
    \\void $p_release_effect(const $p_effect *effect);
    \\void $p_release_window(const $p_window *window);
    \\
;

/// The names `fixed_types` and `fixed_functions` declare, without the prefix.
const fixed_names = [_][]const u8{
    "core",     "event_type", "kind",   "mode",            "error_info", "running",  "shown",
    "message",  "rejected",   "failed", "failed_reason",   "event",      "op_error", "outcome",
    "event_fn", "effect_fn",  "window", "rejected_reason", "form",       "effect",
} ++ abi.function_names;

const fixed_constants = [_][]const u8{
    "EVENT_SHOWN",           "EVENT_REJECTED",  "EVENT_FINISHED",  "EVENT_FAILED",       "KIND_MAIN",
    "KIND_DIALOG",           "KIND_FOLDOUT",    "KIND_POPOVER",    "KIND_MENU",          "MODE_BLOCKING",
    "MODE_DETACHED",         "MODE_CONCURRENT", "FAILED_INTERNAL", "FAILED_NO_VIEW",     "FAILED_LOOP",
    "FAILED_NO_ERROR_ROUTE", "MESSAGE_START",   "MESSAGE_SEND",    "MESSAGE_EDIT",       "MESSAGE_NOTIFY",
    "MESSAGE_PROGRESS",      "MESSAGE_RESOLVE", "MESSAGE_CANCEL",  "MESSAGE_START_TASK", "UIM_H",
    "ZERO",
} ++ rejected_constants;

/// `REJECTED_<REASON>` for every reason a message is refused with.
const rejected_constants = blk: {
    const reasons = @typeInfo(rt_mod.RejectedReason).@"enum".field_names;
    var out: [reasons.len][]const u8 = undefined;
    for (&out, reasons) |*name, reason| name.* = "REJECTED_" ++ upperOf(reason);
    break :blk out;
};

test "the header has a constant for every reason a message is refused with" {
    inline for (rejected_constants, 0..) |name, value| {
        const line = std.fmt.comptimePrint("    $P_{s} = {d}", .{ name, value });
        try std.testing.expect(std.mem.indexOf(u8, fixed_types, line) != null);
        const reason = @typeInfo(rt_mod.RejectedReason).@"enum".field_names[value];
        try std.testing.expectEqual(value, @backingInt(@field(rt_mod.RejectedReason, reason)));
    }
}
