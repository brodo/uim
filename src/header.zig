//! Writes the C header of the ABI that `abi.exportAll` exports for a
//! compiled machine: the functions, the event structs, an id type with a
//! constant for every kind of window, view, operation, effect, error, action, form,
//! notification kind, list, task, source and reason of a condition, an enum of the fields of each form, a
//! struct for every type a value of the ABI has, and typed `static inline`
//! functions over the exported ones: one that reads each value of a window,
//! an effect or a range as its struct, and the model of the app's error of a
//! shown event, one per type of a view model and per
//! type of progress that reads it whichever view or effect has it, and one
//! that sends each action, edits
//! each field of a form, reads the error and the hint of a field, reports
//! the progress of each effect that has a progress type, resolves each
//! effect, sends each notification, reads the request of a run of each
//! source, posts for a run each kind and task a source names and names each
//! id. `uim-gen` is a
//! program built around `write` for one machine.
//!
//! The types are read from the Zig types of the machine (cabi.zig says how
//! each is held in C):
//! - a struct is `<prefix>_<Name>`, named as its Zig type without its
//!   namespace, and a field as its field
//! - an enum is a C enum `<prefix>_<Name>` with a constant
//!   `<PREFIX>_<Name>_<case>` per case
//! - a tagged union is a struct `<prefix>_<Name>` of a `tag`, the C enum
//!   `<prefix>_<Name>_tag` with a constant `<PREFIX>_<Name>_<case>` per case,
//!   and a pointer per case that holds a value, named for the case
//! - a character of a name that can't be part of a C identifier becomes `_`
//!   in the name of an id, a type and a constant
//!
//! Two things that need the same C name, and a field or a case with a value
//! that C or C++ can't call by its name (`cabi.nameRefusal`), are compile
//! errors.
//!
//! `writeDocumented` writes the doc comments of the machine's source above
//! what each documents, which `uim-gen` reads from the source (docs.zig).

const std = @import("std");
const Writer = std.Io.Writer;
const abi = @import("abi.zig");
const Always = @import("assertions.zig").Always;
const cabi = @import("cabi.zig");
const check = @import("check.zig");
const compile = @import("compile.zig");
const rt_mod = @import("runtime.zig");
const Docs = @import("docs.zig").Docs;

/// The names Zig gives the types the header declares, `@typeName` of each,
/// whose doc comments `writeDocumented` writes: what `uim-gen` reads the
/// files of.
pub fn documented(comptime M: type) []const []const u8 {
    @setEvalBranchQuota(100_000_000);
    const types = typesOf(M);
    var names: []const []const u8 = &.{};
    for (types.enums ++ types.structs) |T| names = names ++ .{@typeName(T)};
    return names;
}

/// The longest prefix a header can be written for.
pub const max_prefix_len = 64;

/// Is `prefix` one a header can be written for: a C identifier of at most
/// `max_prefix_len` characters with a lowercase letter? The names of the
/// header follow the prefix as it is and the constants follow it in capitals,
/// so the two differ.
pub fn isPrefix(prefix: []const u8) bool {
    if (prefix.len > max_prefix_len or cabi.nameRefusal(prefix) != null) return false;
    for (prefix) |ch| if (std.ascii.isLower(ch)) return true;
    return false;
}

test "a prefix is a C identifier with a lowercase letter" {
    for ([_][]const u8{ "t", "app", "my_app2", "uI" }) |prefix| try std.testing.expect(isPrefix(prefix));
    const long: [max_prefix_len + 1]u8 = @splat('a');
    for ([_][]const u8{ "", "T", "APP_2", "2app", "my-app", "int", "concept", &long }) |prefix|
        try std.testing.expect(!isPrefix(prefix));
}

/// Writes the header of the compiled machine `M` for the prefix `prefix`,
/// which `isPrefix` accepts, without the doc comments of its source.
pub fn write(comptime M: type, prefix: []const u8, w: *Writer) Writer.Error!void {
    return writeDocumented(M, prefix, null, w);
}

/// Writes the header as `write` does, with a comment above each struct,
/// field, enum, case and word of a case whose doc comment `docs` holds by
/// the name Zig gives it (docs.zig).
pub fn writeDocumented(comptime M: type, prefix: []const u8, docs: ?*const Docs, w: *Writer) Writer.Error!void {
    const S = SettingsOf(M.definition);
    @setEvalBranchQuota(100_000_000);
    comptime cabi.requireNames(M.crossing);
    const types = comptime typesOf(M);
    comptime checkNames(M, types);
    const d = M.definition;
    Always.at(.prefix_is_a_c_name, isPrefix(prefix));
    var upper_buffer: [max_prefix_len]u8 = undefined;
    const upper = std.ascii.upperString(&upper_buffer, prefix);
    const h: Header = .{ .prefix = prefix, .upper = upper, .w = w, .docs = docs };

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

    inline for (comptime std.enums.values(IdKind)) |kind| {
        try h.ids(@tagName(kind), comptime kind.title(), comptime idsOfKind(S, M, kind));
    }

    // ---- the texts ----

    const text_names = comptime @typeInfo(d.texts).@"struct".decl_names;
    if (text_names.len != 0) {
        try w.writeAll("/* The texts of the app: string constants of UTF-8. */\n");
        inline for (text_names) |name| {
            try h.fixed("#define $P_TEXT_" ++ comptime ident(name) ++ " ");
            try stringLiteral(@field(d.texts, name), w);
            try w.writeAll("\n");
        }
        try w.writeAll("\n");
    }

    try h.fixed(fixed_types);

    // ---- the fields of each form ----

    inline for (d.forms) |f| {
        const form = comptime ident(@tagName(f.name));
        const fields = @typeInfo(f.type).@"struct".field_names;
        if (fields.len != 0) {
            const takes = comptime takes: {
                var out: []const u8 = "_error, $p_" ++ form ++ "_hint";
                for (check.fieldWordsOf(f.type)) |word| out = out ++ ", $p_" ++ form ++ "_" ++ ident(word);
                break :takes out ++ " take. */\n";
            };
            try h.fixed("/* The fields of the form " ++ @tagName(f.name) ++ ": what $p_" ++ form ++ takes ++
                "typedef enum $p_" ++ form ++ "_field {\n");
            inline for (fields, 0..) |field, i|
                try h.fixed(comptime std.fmt.comptimePrint("    $P_{s}_{s} = {d},\n", .{ form, ident(field), i }));
            try h.fixed("} $p_" ++ form ++ "_field;\n\n");
        }
    }

    // ---- the types ----

    try w.writeAll("/* The types, named as the Zig types of the machine. */\n\n");
    inline for (types.structs) |T| try h.fixed("typedef struct $p_" ++ cName(S, T) ++ " $p_" ++ cName(S, T) ++ ";\n");
    if (types.structs.len != 0) try w.writeAll("\n");
    inline for (types.enums) |T| {
        try h.doc("", @typeName(T));
        try h.fixed("typedef enum $p_" ++ cName(S, T) ++ " {\n");
        inline for (@typeInfo(T).@"enum".field_names, 0..) |case, i| {
            try h.doc("    ", @typeName(T) ++ "." ++ case);
            try h.fixed(std.fmt.comptimePrint("    $P_{s}_{s} = {d},\n", .{ cName(S, T), ident(case), i }));
        }
        try h.fixed("} $p_" ++ cName(S, T) ++ ";\n\n");
    }
    inline for (types.structs) |T| if (@typeInfo(T) == .@"union") {
        const name = comptime cName(S, T);
        try h.fixed("/* The cases of " ++ name ++ ": its `tag`. */\ntypedef enum $p_" ++ name ++ "_tag {\n");
        inline for (@typeInfo(T).@"union".field_names, 0..) |case, i| {
            try h.doc("    ", @typeName(T) ++ "." ++ case);
            try h.fixed(std.fmt.comptimePrint("    $P_{s}_{s} = {d},\n", .{ name, ident(case), i }));
        }
        try h.fixed("} $p_" ++ name ++ "_tag;\n\n");
    };
    inline for (types.structs) |T| if (@typeInfo(T) == .@"union") {
        const name = comptime cName(S, T);
        try h.doc("", @typeName(T));
        try h.fixed("/* One of the cases of `tag`. The field of the case `tag` names points to\n" ++
            " * its value; the fields of the other cases are NULL. */\nstruct $p_" ++ name ++ " {\n" ++
            "    $p_" ++ name ++ "_tag tag;\n");
        inline for (@typeInfo(T).@"union".field_names) |case| {
            const note = " /* NULL unless `tag` is $P_" ++ name ++ "_" ++ comptime ident(case) ++ " */\n";
            switch (comptime cabi.caseShapeOf(T, case)) {
                .none => {},
                .text => try h.fixed("    const char *" ++ case ++ ";" ++ note),
                .value, .ref => {
                    const P = comptime cType(S, cabi.CaseValue(T, case));
                    try h.fixed("    const " ++ P ++ spaced(P) ++ "*" ++ case ++ ";" ++ note);
                },
            }
        }
        try w.writeAll("};\n\n");
    } else {
        try h.doc("", @typeName(T));
        try h.fixed("struct $p_" ++ cName(S, T) ++ " {\n");
        const names = @typeInfo(T).@"struct".field_names;
        if (names.len == 0) try w.writeAll("    uint8_t unused; /* C has no struct without fields */\n");
        inline for (names) |name| {
            try h.doc("    ", @typeName(T) ++ "." ++ name);
            const shape = comptime cabi.shapeOf(T, name);
            if (shape == .optional or shape == .optional_list) try w.print("    uint8_t has_{s};\n", .{name});
            switch (shape) {
                .plain, .optional => {
                    const F = comptime compile.Bare(@FieldType(T, name));
                    try h.fixed("    " ++ declared(S, F) ++ name ++ ";\n");
                },
                .list, .optional_list => {
                    const Item = cabi.Pointee(T, name);
                    try h.fixed("    const " ++ cType(S, Item) ++ spaced(cType(S, Item)) ++
                        (if (Item == []const u8) "const *" else "*") ++ name ++ ";\n");
                    try w.print("    size_t {s}_len;\n", .{name});
                },
                .box => {
                    const P = comptime cType(S, cabi.Pointee(T, name));
                    try h.fixed("    const " ++ P ++ " *" ++ name ++ "; /* NULL if absent */\n");
                },
            }
        }
        try w.writeAll("};\n\n");
    };

    if (comptime pointer(S, d.settings)) |P| try h.fixed(
        "/* Creates a core and its threads with `settings`. NULL if that fails, or\n" ++
            " * if the settings are NULL or can't be read: then `why`, where it is not\n" ++
            " * NULL, says why, and is not written otherwise. Nothing happens until\n" ++
            " * $p_start. The core reads nothing of the process it runs in: what it\n" ++
            " * uses of the shell's environment is a field of the settings.\n */\n" ++
            "$p_core *$p_create(const " ++ P ++ " *settings, $p_create_failure *why);\n\n",
    ) else try h.fixed(
        "/* Creates a core and its threads; `settings` is NULL: the machine names\n" ++
            " * none. NULL if that fails: then `why`, where it is not NULL, says why,\n" ++
            " * and is not written otherwise. Nothing happens until $p_start. The\n" ++
            " * core reads nothing of the process it runs in.\n */\n" ++
            "$p_core *$p_create(const void *settings, $p_create_failure *why);\n\n",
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
    \\ * and four callbacks that run on the core thread: of events, of shell
    \\ * effects, of their stops and of runs of the shell's sources.
    \\ *
    \\ * Memory: an event, an effect and a run a callback is passed, and a
    \\ * range $p_slice returns, are each one allocation
    \\ * with everything they point to, and belong to the shell until it gives
    \\ * them back with $p_release_event, $p_release_effect, $p_release_run or
    \\ * $p_release_range: from any thread, also after
    \\ * $p_destroy, which frees none of them. A line of the log a $p_line_fn
    \\ * is passed is the core's, and lasts for the call. What a
    \\ * function is passed, and everything that points to, is copied before
    \\ * the function returns.
    \\ *
    \\ * A string is UTF-8 and ends with a zero byte. An array is a pointer `x`
    \\ * and a count `x_len`; the pointer must not be read when the count is 0.
    \\ * An enum and an id are C enums, as wide as a uint32_t; a flag is a
    \\ * uint8_t that is 0 or 1.
    \\ *
    \\ * A shown event holds every open window, each a $p_window with its id,
    \\ * which the core gives it as it opens and never gives again, its kind and
    \\ * its params, and its views. A message of the user's names the window it
    \\ * was sent in by its id, 0 for the app; so do a call in flight, a shell
    \\ * effect and a run, 0 for none. $p_find_window finds a window of an event
    \\ * by its id, and $p_blocking the call a window waits for.
    \\ *
    \\ * The values with a type in the machine are `const void *` in the structs
    \\ * of the ABI: the params of a window, the params and the view model of a
    \\ * view, the fields of its form, the items of its lists, the payload of an
    \\ * action, the payload, the subject and the result of an effect, the data
    \\ * of an error and of a notification, the progress of a call in flight,
    \\ * the request of a run of a source and the model of the app's error of a
    \\ * shown event. The `static inline`
    \\ * functions at the end read and pass each as its struct, and a value that
    \\ * is a string or a number as a pointer to its `const char *` or its number:
    \\ * $p_window_params_<Kind>, $p_shown_<View>,
    \\ * $p_shown_as_<Type>, $p_params_<View>, $p_model_<View>, $p_model_as_<Type>,
    \\ * $p_view_params_<View>, $p_form_<Form>, $p_effect_<Effect>, $p_effect_subject,
    \\ * $p_progress_<Effect>, $p_progress_as_<Type>, $p_items_<list>, $p_run_<Source>,
    \\ * $p_app_error_model,
    \\ * $p_send_<action>, $p_edit_<Form>_<field>, $p_report_<Effect>,
    \\ * $p_resolve_<Effect>, $p_notify_<kind>, $p_post_<kind> and $p_post_task_<Task>.
    \\ * Each reads NULL for a value of another kind of window, view, effect,
    \\ * form, list or source; $p_shown_as_<Type> and $p_model_as_<Type> read the
    \\ * view model of every view whose model is of the type, and
    \\ * $p_progress_as_<Type> the progress of every effect that reports the type,
    \\ * each NULL for another. $p_shown_<View>, $p_params_<View>,
    \\ * $p_shown_as_<Type> and $p_form_<Form> read a window, and find the entry
    \\ * of the view wherever it is in its stack; $p_model_<View>,
    \\ * $p_view_params_<View> and $p_model_as_<Type> read one entry, an open view.
    \\ *
    \\ * Each function that sends a message, a typed one among them, returns
    \\ * the number of the message, and `answers` of each event names the
    \\ * message it answers by its number, the function that sent it, who sent
    \\ * it and what it was about. A shell that waits for what a message of its
    \\ * own led to waits for the event that answers its number.
    \\ *
    \\ * An operation runs as a call, whose steps the core orders: each is one
    \\ * effect. A shell effect is the step `step` of the call `request_id`, 1
    \\ * for the first effect the call asks for, whose progress the shell
    \\ * reports and which it resolves under that id and that step; the next
    \\ * step, if any, comes as an effect of its own. An outcome or progress of
    \\ * a step the call has left is dropped, as one of a call that ended is.
    \\ * $p_<Form>_error and $p_<Form>_hint read the text of a field of a form,
    \\ * named by the enum $p_<Form>_field, and $p_<Form>_<word>(field) a word
    \\ * of a field, such as $p_<Form>_label its label, NULL for a value that is
    \\ * no field. A form has a word per public function of its fields type that
    \\ * takes a field and returns a string.
    \\ *
    \\ * In a struct, a field whose type is `?T` has a `has_x` in front of it;
    \\ * with `has_x` 0 the value is absent and `x` must not be read. A `?T`
    \\ * whose `T` holds the struct itself is a pointer instead, NULL when
    \\ * absent.
    \\ *
    \\ * A tagged union is a struct of its `tag`, a $p_<Union>_tag, and a
    \\ * pointer per case that holds a value, named for the case: the one the
    \\ * tag names points to the value, a string case is its `const char *`,
    \\ * and the others are NULL. A case without a value has no field. A shell
    \\ * that passes a union sets the tag and the pointer of its case.
    \\ *
    \\ * A function names a kind of window, a view, an operation, an effect, an
    \\ * action, a form, a notification kind, a list, a task and a source by its
    \\ * id, and so does
    \\ * an event, which names each reason an action is withheld for by an id
    \\ * too. $p_<kind>_name(id) names an id, for logging, and
    \\ * $p_rejected_reason_name(reason) a reason a message is refused with.
    \\ *
    \\ * A source of the shell's is one the core runs no runner of: the shell
    \\ * hears of each run of it turned on and off, and posts what it notifies
    \\ * and the tasks it starts with the run's id.
    \\ *
    \\ * The app's words: $P_TEXT_<name> is a text of the machine, a string
    \\ * constant, and $p_<Enum>_<word>(value) a word of a case of an enum, such
    \\ * as $p_<Enum>_text(value) its text, NULL for a value that is no case;
    \\ * $p_<Union>_<word>(tag) the same for a union. An enum or a union has a
    \\ * word per public function of its type that takes a case and returns a
    \\ * string.
    \\ *
    \\ * What the core is passed is checked: an id out of range, a string that
    \\ * is NULL or not UTF-8, an array that is NULL though its count is not 0,
    \\ * an enum or a tag out of range and a NULL pointer of the case a tag
    \\ * names refuse the message with a $p_rejected event, or fail the effect
    \\ * as `Internal`.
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
    docs: ?*const Docs = null,

    /// Writes the doc comment of what Zig names `name`, indented by
    /// `indent`, as a C comment of its lines, if the docs hold one.
    fn doc(h: Header, comptime indent: []const u8, name: []const u8) Writer.Error!void {
        const docs = h.docs orelse return;
        const text = docs.of(name) orelse return;
        try h.w.writeAll(indent ++ "/* ");
        var lines = std.mem.splitScalar(u8, text, '\n');
        var first = true;
        while (lines.next()) |line| {
            if (!first) try h.w.writeAll(if (line.len == 0) "\n" ++ indent ++ " *" else "\n" ++ indent ++ " * ");
            first = false;
            try commentText(line, h.w);
        }
        try h.w.writeAll(" */\n");
    }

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
    /// `<PREFIX>_<KIND>_<name>` per id, its index (`constantOf`). A
    /// `uint32_t` for a kind without ids, since C has no enum without
    /// constants.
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
            const constant = comptime constantOf(kind, id.name);
            const line = comptime std.fmt.comptimePrint("    $P_{s} = {d},{s}\n", .{ constant, i, note });
            try h.fixed(line);
        }
        try h.fixed("} $p_" ++ kind ++ "_id;\n\n");
    }

    /// `<prefix>_<kind>_name`: the name of an id, for logging; NULL for an
    /// id the machine doesn't have.
    fn nameFunction(h: Header, comptime kind: []const u8, comptime names: []const []const u8) Writer.Error!void {
        const constants = comptime blk: {
            var out: [names.len][]const u8 = undefined;
            for (&out, names) |*constant, name| constant.* = constantOf(kind, name);
            const done = out;
            break :blk &done;
        };
        return h.namesOf("$p_" ++ kind ++ "_name", "$p_" ++ kind ++ "_id", constants, names);
    }

    /// `<prefix>_rejected_reason_name`: the name of a reason a message is refused with, for
    /// logging, by the rule of the names of the ids; NULL for a value that is no reason.
    fn rejectedReasonName(h: Header) Writer.Error!void {
        const names = @typeInfo(rt_mod.RejectedReason).@"enum".field_names;
        return h.namesOf("$p_rejected_reason_name", "$p_rejected_reason", &rejected_constants, names);
    }

    /// `function`, which names each value of the C type `c_type`: the constant `constants[i]`
    /// is named `names[i]`, and any other value NULL.
    fn namesOf(
        h: Header,
        comptime function: []const u8,
        comptime c_type: []const u8,
        comptime constants: []const []const u8,
        comptime names: []const []const u8,
    ) Writer.Error!void {
        try h.fixed("static inline const char *" ++ function ++ "(" ++ c_type ++ " id) {\n");
        if (names.len == 0) return h.fixed("    (void)id;\n    return NULL;\n}\n\n");
        try h.w.writeAll("    switch (id) {\n");
        inline for (constants, names) |constant, name| {
            try h.fixed("    case $P_" ++ constant ++ ": return \"");
            try std.zig.stringEscape(name, h.w);
            try h.w.writeAll("\";\n");
        }
        try h.w.writeAll("    default: return NULL;\n    }\n}\n\n");
    }
};

/// The functions of the header that are written for the machine at hand.
fn typedFunctions(comptime M: type, h: Header) Writer.Error!void {
    const S = SettingsOf(M.definition);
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

    // What an event, an effect and a range hold, as their structs.
    try h.fixed(
        \\/* The open window `id` of a shown event, or NULL if it is not open and for
        \\ * another event. */
        \\static inline const $p_window *$p_find_window(const $p_event *event, $p_window_id id) {
        \\    if (!event || !event->shown) return NULL;
        \\    for (size_t i = 0; i < event->shown->windows_len; i++) {
        \\        if (event->shown->windows[i].id == id) return &event->shown->windows[i];
        \\    }
        \\    return NULL;
        \\}
        \\
        \\/* The blocking request the window `window` waits for, or the app for 0: the
        \\ * entry of a shown event's `running` of that window whose mode is blocking
        \\ * and that asks nothing, or NULL for none and for another event. While a
        \\ * call asks, the window waits for the person. */
        \\static inline const $p_running *$p_blocking(const $p_event *event, $p_window_id window) {
        \\    if (!event || !event->shown) return NULL;
        \\    for (size_t i = 0; i < event->shown->running_len; i++) {
        \\        const $p_running *running = &event->shown->running[i];
        \\        if (running->mode == $P_MODE_BLOCKING && !running->has_asking && running->window == window)
        \\            return running;
        \\    }
        \\    return NULL;
        \\}
        \\
        \\/* The top view of a window: the last entry of its stack, which takes the
        \\ * input, or NULL while none is open and for NULL. */
        \\static inline const $p_open_view *$p_top(const $p_window *window) {
        \\    if (!window || window->stack_len == 0) return NULL;
        \\    return &window->stack[window->stack_len - 1];
        \\}
        \\
        \\/* The entry of the view `view` in a window, wherever it is in the stack:
        \\ * the one nearest the top if it is open more than once, or NULL if it is
        \\ * not open and for NULL. */
        \\static inline const $p_open_view *$p_find_view(const $p_window *window, $p_view_id view) {
        \\    if (!window) return NULL;
        \\    for (size_t i = window->stack_len; i > 0; i--) {
        \\        if (window->stack[i - 1].view_id == view) return &window->stack[i - 1];
        \\    }
        \\    return NULL;
        \\}
        \\
        \\
    );
    inline for (comptime compile.tagNames(M.WindowKind)) |kind| {
        const name = comptime ident(kind);
        if (comptime pointer(S, @FieldType(M.Window, kind))) |P| try h.fixed(
            "/* The params of a window, if it is of the kind " ++ kind ++ ", or NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_window_params_" ++ name ++ "(const $p_window *window) {\n" ++
                "    return window && window->kind == $P_WINDOW_" ++ name ++ " ? (const " ++ P ++
                " *)window->params : NULL;\n}\n\n",
        );
    }
    inline for (comptime textEnums(typesOf(M).enums ++ typesOf(M).structs)) |E| {
        const name = comptime cName(S, E);
        // A union's words are those of its case, and each function takes the tag.
        const Tag = if (@typeInfo(E) == .@"union") std.meta.Tag(E) else E;
        const arg = if (Tag == E) "value" else "tag";
        const param = if (Tag == E) "$p_" ++ name ++ " value" else "$p_" ++ name ++ "_tag tag";
        inline for (comptime check.wordsOf(E)) |word| {
            try h.doc("", @typeName(E) ++ "." ++ word);
            try h.fixed("/* The " ++ word ++ " of a case of " ++ name ++ ", or NULL for a " ++ arg ++
                " that is no case. */\n" ++
                "static inline const char *$p_" ++ name ++ "_" ++ comptime ident(word) ++ "(" ++ param ++
                ") {\n    switch (" ++
                arg ++ ") {\n");
            inline for (@typeInfo(Tag).@"enum".field_names) |case| {
                try h.fixed("    case $P_" ++ name ++ "_" ++ comptime ident(case) ++ ": return ");
                try stringLiteral(comptime @field(E, word)(@field(Tag, case)), h.w);
                try h.w.writeAll(";\n");
            }
            try h.w.writeAll("    default: return NULL;\n    }\n}\n\n");
        }
    }
    inline for (d.views) |v| {
        const name = comptime ident(@tagName(v.name));
        if (comptime pointer(S, v.view_model)) |P| try h.fixed(
            "/* The view model of an open view, if it is " ++ @tagName(v.name) ++ ", or NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_model_" ++ name ++ "(const $p_open_view *open) {\n" ++
                "    return open && open->view_id == $P_VIEW_" ++ name ++ " ? (const " ++ P ++
                " *)open->view_model : NULL;\n}\n\n" ++
                "/* The view model of " ++ @tagName(v.name) ++ " in a window, wherever it is in the stack,\n" ++
                " * or NULL if it is not open and for NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_shown_" ++ name ++ "(const $p_window *window) {\n" ++
                "    return $p_model_" ++ name ++ "($p_find_view(window, $P_VIEW_" ++ name ++ "));\n}\n\n",
        );
        if (comptime pointer(S, v.params)) |P| try h.fixed(
            "/* The params of an open view, if it is " ++ @tagName(v.name) ++ ", or NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_view_params_" ++ name ++ "(const $p_open_view *open) {\n" ++
                "    return open && open->view_id == $P_VIEW_" ++ name ++ " ? (const " ++ P ++
                " *)open->params : NULL;\n}\n\n" ++
                "/* The params of " ++ @tagName(v.name) ++ " in a window, wherever it is in the stack,\n" ++
                " * or NULL if it is not open and for NULL. */\n" ++
                "static inline const " ++ P ++ " *$p_params_" ++ name ++ "(const $p_window *window) {\n" ++
                "    return $p_view_params_" ++ name ++ "($p_find_view(window, $P_VIEW_" ++ name ++ "));\n}\n\n",
        );
    }
    inline for (comptime viewModelTypes(S, d)) |T| try h.fixed(comptime shownAs(S, d, T));
    if (comptime pointer(S, d.app_error_model)) |P| try h.fixed(
        "/* The model of the app's error that no window shows, of a shown event, or NULL where\n" ++
            " * there is no app's error and for NULL. */\n" ++
            "static inline const " ++ P ++ " *$p_app_error_model(const $p_shown *shown) {\n" ++
            "    return shown ? (const " ++ P ++ " *)shown->error_model : NULL;\n}\n\n",
    );
    inline for (d.forms) |f| {
        const name = comptime ident(@tagName(f.name));
        if (comptime pointer(S, f.type)) |P| try h.fixed(
            "/* The fields of the form " ++ @tagName(f.name) ++ " of a window: of the open view nearest the\n" ++
                " * top that has it, or NULL where none has. */\n" ++
                "static inline const " ++ P ++ " *$p_form_" ++ name ++ "(const $p_window *window) {\n" ++
                "    for (size_t i = window ? window->stack_len : 0; i > 0; i--) {\n" ++
                "        const $p_form *form = window->stack[i - 1].form;\n" ++
                "        if (form && form->form_id == $P_FORM_" ++ name ++ ") return (const " ++ P ++
                " *)form->fields;\n    }\n    return NULL;\n}\n\n",
        );
        if (@typeInfo(f.type).@"struct".field_names.len != 0) inline for (.{ "error", "hint" }) |note| {
            try h.fixed("/* The " ++ note ++ " of a field of the form, if it is " ++ @tagName(f.name) ++
                ", or NULL for none and for another form. */\n" ++
                "static inline const char *$p_" ++ name ++ "_" ++ note ++
                "(const $p_form *form, $p_" ++ name ++ "_field field) {\n" ++
                "    return form && form->form_id == $P_FORM_" ++ name ++ " && (size_t)field < form->fields_len\n" ++
                "        ? form->" ++ note ++ "s[field] : NULL;\n}\n\n");
        };
        const Field = std.meta.FieldEnum(f.type);
        if (@typeInfo(f.type).@"struct".field_names.len != 0) inline for (comptime check.fieldWordsOf(f.type)) |word| {
            try h.doc("", @typeName(f.type) ++ "." ++ word);
            try h.fixed("/* The " ++ word ++ " of a field of the form " ++ @tagName(f.name) ++
                ", or NULL for a field that is none. */\n" ++
                "static inline const char *$p_" ++ name ++ "_" ++ comptime ident(word) ++
                "($p_" ++ name ++ "_field field) {\n" ++
                "    switch (field) {\n");
            inline for (@typeInfo(f.type).@"struct".field_names) |field| {
                try h.fixed("    case $P_" ++ name ++ "_" ++ comptime ident(field) ++ ": return ");
                try stringLiteral(comptime @field(f.type, word)(@field(Field, field)), h.w);
                try h.w.writeAll(";\n");
            }
            try h.w.writeAll("    default: return NULL;\n    }\n}\n\n");
        };
    }
    inline for (d.effects) |e| {
        const name = comptime ident(@tagName(e.name));
        if (comptime pointer(S, e.request)) |P| try h.fixed(
            "/* The payload of an effect " ++ @tagName(e.name) ++ ", or NULL for another effect. */\n" ++
                "static inline const " ++ P ++ " *$p_effect_" ++ name ++ "(const $p_effect *effect) {\n" ++
                "    return effect && effect->effect_id == $P_EFFECT_" ++ name ++
                "\n        ? (const " ++ P ++ " *)effect->payload : NULL;\n}\n\n",
        );
        if (comptime pointer(S, e.progress)) |P| try h.fixed(
            "/* The latest progress of a call in flight that waits for " ++ @tagName(e.name) ++
                ", or NULL for one that\n * waits for another effect or reported none. */\n" ++
                "static inline const " ++ P ++ " *$p_progress_" ++ name ++ "(const $p_running *running) {\n" ++
                "    return running && running->has_effect && running->effect == $P_EFFECT_" ++ name ++
                " && running->has_progress\n        ? (const " ++ P ++ " *)running->progress : NULL;\n}\n\n",
        );
    }
    inline for (comptime progressTypes(S, d)) |T| try h.fixed(comptime progressAs(S, d, T));
    if (comptime pointer(S, d.subject)) |P| try h.fixed(
        "/* What the call of an effect acts on, or NULL for an operation without a subject. */\n" ++
            "static inline const " ++ P ++ " *$p_effect_subject(const $p_effect *effect) {\n" ++
            "    return effect ? (const " ++ P ++ " *)effect->subject : NULL;\n}\n\n",
    );
    inline for (comptime compile.tagNames(M.List)) |list| {
        const name = comptime ident(list);
        if (comptime pointer(S, @FieldType(M.Item, list))) |P| try h.fixed(
            "/* The items of a range of the list " ++ list ++ ", or NULL for a range of another list. */\n" ++
                "static inline const " ++ P ++ " *$p_items_" ++ name ++ "(const $p_range *range) {\n" ++
                "    return range && range->list == $P_LIST_" ++ name ++
                "\n        ? (const " ++ P ++ " *)range->items : NULL;\n}\n\n",
        );
    }

    // The messages, each with its struct.
    inline for (comptime compile.tagNames(M.Action)) |action| {
        // An action edits alone send is no message of the shell's.
        if (comptime M.sentByEditsAlone(@field(M.Action, action))) continue;
        const name = comptime ident(action);
        const begin = "static inline uint64_t $p_send_" ++ name;
        const call = "    return $p_send(core, window, revision, $P_ACTION_" ++ name;
        const args = "($p_core *core, $p_window_id window, uint64_t revision";
        if (comptime pointer(S, M.PayloadOf(@field(M.Action, action)))) |payload| {
            try h.fixed("/* Sends " ++ action ++ " with its payload. */\n" ++
                begin ++ args ++ ", const " ++ payload ++ " *payload) {\n" ++
                call ++ ", payload);\n}\n\n");
        } else try h.fixed("/* Sends " ++ action ++ ", which takes no payload. */\n" ++ begin ++ args ++ ") {\n" ++
            call ++ ", NULL);\n}\n\n");
    }
    inline for (d.forms) |f| {
        const form = comptime ident(@tagName(f.name));
        const fields_type = comptime "$p_" ++ cName(S, f.type);
        inline for (@typeInfo(f.type).@"struct".field_names) |field| {
            const shape = comptime cabi.shapeOf(f.type, field);
            const B = compile.Bare(@FieldType(f.type, field));
            const value: struct { []const u8, []const u8 } = comptime switch (shape) {
                .optional => if (@typeInfo(B) == .@"struct" or @typeInfo(B) == .@"union")
                    .{ "const " ++ cType(S, B) ++ " *value", "    fields." ++ field ++ " = *value;\n" }
                else
                    .{ declared(S, B) ++ "value", "    fields." ++ field ++ " = value;\n" },
                .optional_list => blk: {
                    const Item = cabi.Pointee(f.type, field);
                    const pointer_to = if (Item == []const u8) "const *" else "*";
                    break :blk .{
                        "const " ++ cType(S, Item) ++ spaced(cType(S, Item)) ++ pointer_to ++ "value, size_t value_len",
                        "    fields." ++ field ++ " = value;\n    fields." ++ field ++ "_len = value_len;\n",
                    };
                },
                .box => .{
                    "const " ++ cType(S, cabi.Pointee(f.type, field)) ++ " *value",
                    "    fields." ++ field ++ " = value;\n",
                },
                .plain, .list => unreachable, // the field of a form is `?T`
            };
            const has = if (shape == .box) "" else "    fields.has_" ++ field ++ " = 1;\n";
            try h.fixed("/* An edit of the field " ++ field ++ " of " ++ @tagName(f.name) ++ ". */\n" ++
                "static inline uint64_t $p_edit_" ++ form ++ "_" ++ ident(field) ++
                "($p_core *core, $p_window_id window, uint64_t revision, " ++ value[0] ++ ") {\n" ++
                "    " ++ fields_type ++ " fields = $P_ZERO;\n" ++ has ++ value[1] ++
                "    return $p_edit(core, window, revision, $P_FORM_" ++ form ++ ", &fields);\n}\n\n");
        }
    }
    inline for (d.effects) |e| {
        const name = comptime ident(@tagName(e.name));
        if (comptime pointer(S, e.result)) |P| try h.fixed(
            "/* Resolves the step `step` of the call `request_id`, an effect " ++ @tagName(e.name) ++
                ", with its result. */\n" ++
                "static inline uint64_t $p_resolve_" ++ name ++
                "($p_core *core, uint64_t request_id, uint32_t step, const " ++ P ++ " *result) {\n" ++
                "    $p_outcome outcome = {NULL, result};\n" ++
                "    return $p_resolve(core, request_id, step, $P_EFFECT_" ++ name ++ ", &outcome);\n}\n\n",
        ) else try h.fixed(
            "/* Resolves the step `step` of the call `request_id`, an effect " ++ @tagName(e.name) ++
                ", which has no result. */\n" ++
                "static inline uint64_t $p_resolve_" ++ name ++
                "($p_core *core, uint64_t request_id, uint32_t step) {\n" ++
                "    $p_outcome outcome = {NULL, NULL};\n" ++
                "    return $p_resolve(core, request_id, step, $P_EFFECT_" ++ name ++ ", &outcome);\n}\n\n",
        );
        if (e.progress != null) if (comptime pointer(S, e.progress)) |P| try h.fixed(
            "/* Reports progress of the step `step` of the call `request_id`, an effect " ++ @tagName(e.name) ++
                ", with its progress type. */\n" ++
                "static inline uint64_t $p_report_" ++ name ++
                "($p_core *core, uint64_t request_id, uint32_t step, const " ++ P ++ " *data) {\n" ++
                "    return $p_progress(core, request_id, step, $P_EFFECT_" ++ name ++ ", data);\n}\n\n",
        ) else try h.fixed(
            "/* Reports progress of the step `step` of the call `request_id`, an effect " ++ @tagName(e.name) ++
                ", whose progress type has no fields. */\n" ++
                "static inline uint64_t $p_report_" ++ name ++
                "($p_core *core, uint64_t request_id, uint32_t step) {\n" ++
                "    return $p_progress(core, request_id, step, $P_EFFECT_" ++ name ++ ", NULL);\n}\n\n",
        );
    }
    inline for (d.notifications) |n| {
        const name = comptime ident(@tagName(n.name));
        if (comptime postedBy(d, n.name)) |source| {
            const by = "/* Posts the notification " ++ @tagName(n.name) ++ " for a run of " ++ source ++ ". */\n";
            if (comptime pointer(S, n.type)) |P| {
                try h.fixed(by ++ "static inline uint64_t $p_post_" ++ name ++
                    "($p_core *core, uint64_t run_id, const " ++ P ++ " *data) {\n" ++
                    "    return $p_post(core, run_id, $P_NOTIFICATION_" ++ name ++ ", data);\n}\n\n");
            } else try h.fixed(by ++ "static inline uint64_t $p_post_" ++ name ++
                "($p_core *core, uint64_t run_id) {\n" ++
                "    return $p_post(core, run_id, $P_NOTIFICATION_" ++ name ++ ", NULL);\n}\n\n");
        } else if (comptime pointer(S, n.type)) |P| {
            try h.fixed("/* Sends the notification " ++ @tagName(n.name) ++ ". */\n" ++
                "static inline uint64_t $p_notify_" ++ name ++ "($p_core *core, const " ++ P ++ " *data) {\n" ++
                "    return $p_notify(core, $P_NOTIFICATION_" ++ name ++ ", data);\n}\n\n");
        } else try h.fixed("/* Sends the notification " ++ @tagName(n.name) ++ ". */\n" ++
            "static inline uint64_t $p_notify_" ++ name ++ "($p_core *core) {\n" ++
            "    return $p_notify(core, $P_NOTIFICATION_" ++ name ++ ", NULL);\n}\n\n");
    }
    inline for (d.sources) |s| {
        const source = comptime ident(@tagName(s.name));
        if (comptime pointer(S, s.request)) |P| try h.fixed(
            "/* The request of a run of " ++ @tagName(s.name) ++ ", or NULL for a run of another source. */\n" ++
                "static inline const " ++ P ++ " *$p_run_" ++ source ++ "(const $p_run *run) {\n" ++
                "    return run && run->source_id == $P_SOURCE_" ++ source ++
                "\n        ? (const " ++ P ++ " *)run->request : NULL;\n}\n\n",
        );
        inline for (s.starts) |task| {
            const name = comptime ident(@tagName(task));
            try h.fixed("/* Starts the task " ++ @tagName(task) ++ " for a run of " ++ @tagName(s.name) ++ ". */\n" ++
                "static inline uint64_t $p_post_task_" ++ name ++ "($p_core *core, uint64_t run_id) {\n" ++
                "    return $p_post_task(core, run_id, $P_TASK_" ++ name ++ ");\n}\n\n");
        }
    }

    // The names of the ids.
    try h.fixed("/* The name of an id, for logging; NULL for one the machine doesn't have. */\n");
    inline for (comptime std.enums.values(IdKind)) |kind| {
        try h.nameFunction(@tagName(kind), comptime namesOfKind(M, kind));
    }
    try h.fixed("/* The name of a reason a message is refused with, for logging; NULL for a value that is none. */\n");
    try h.rejectedReasonName();
}

/// The name of the source of the machine `d` that posts the kind `kind`, or
/// null for a kind that comes with `notify`.
fn postedBy(comptime d: anytype, comptime kind: anytype) ?[]const u8 {
    for (d.sources) |s| for (s.posts) |posted| {
        if (std.mem.eql(u8, @tagName(posted), @tagName(kind))) return @tagName(s.name);
    };
    return null;
}

/// The enums and the unions of `types` that declare a word.
fn textEnums(comptime types: []const type) []const type {
    var out: []const type = &.{};
    for (types) |E| if (@typeInfo(E) != .@"struct" and check.wordsOf(E).len != 0) {
        out = out ++ .{E};
    };
    return out;
}

/// Writes `text` as a C string literal that C99, C++17 and Swift read as
/// the same bytes: printable ASCII as it is, but for `"`, `\` and `?` (which
/// could begin a trigraph), each escaped; a newline as `\n`; and every other
/// byte, a byte of UTF-8 among them, as a three-digit octal escape, which
/// unlike a hex escape can't run into the character after it.
fn stringLiteral(text: []const u8, w: *Writer) Writer.Error!void {
    try w.writeByte('"');
    for (text) |ch| switch (ch) {
        '"', '\\', '?' => {
            try w.writeByte('\\');
            try w.writeByte(ch);
        },
        '\n' => try w.writeAll("\\n"),
        ' '...'!', '#'...'>', '@'...'[', ']'...'~' => try w.writeByte(ch),
        else => try w.print("\\{o:0>3}", .{ch}),
    };
    try w.writeByte('"');
}

/// Writes a line of a doc comment as the text of a C comment: a space breaks
/// `*/`, which would end the comment, `/*`, which a compiler warns of in a
/// comment, and `??`, which could begin a trigraph.
fn commentText(line: []const u8, w: *Writer) Writer.Error!void {
    for (line, 0..) |ch, i| {
        try w.writeByte(ch);
        const next = if (i + 1 < line.len) line[i + 1] else continue;
        if ((ch == '*' and next == '/') or (ch == '/' and next == '*') or (ch == '?' and next == '?'))
            try w.writeByte(' ');
    }
}

/// The kinds of ids, as they are called in the header, in its order.
const IdKind = enum {
    window_kind,
    view,
    op,
    effect,
    @"error",
    action,
    form,
    notification,
    list,
    task,
    source,
    reason,

    /// The comment over the id type of the kind, with `$p` for the prefix.
    fn title(kind: IdKind) []const u8 {
        return switch (kind) {
            .window_kind => "The kinds of windows: `kind` of $p_window, $P_WINDOW_<Kind>. " ++
                "A machine that names none has main.",
            .view => "The views: `view_id` of $p_open_view.",
            .op => "The operations: `op` of $p_running.",
            .effect => "The effects: `effect_id` of $p_effect, and `effect` of $p_running.",
            .@"error" => "The errors: `error_id` of $p_error_info and $p_op_error.",
            .action => "The actions: `action` of $p_send, and the `actions` of $p_shown.",
            .form => "The forms: `form` of $p_edit, and `form_id` of $p_form.",
            .notification => "The notification kinds: `kind` of $p_notify.",
            .list => "The lists: `list` of $p_slice and of $p_range.",
            .task => "The tasks: `task` of $p_running and of $p_post_task.",
            .source => "The sources: `source_id` of $p_run.",
            .reason => "The reasons an action is withheld for, each of its condition: `reason_id` of $p_withheld.",
        };
    }
};

/// The ids of `kind` of the machine `M`, each with its note, in the order of `namesOfKind`.
fn idsOfKind(comptime S: type, comptime M: type, comptime kind: IdKind) []const Id {
    return switch (kind) {
        .window_kind => noted(S, compile.tagNames(M.WindowKind), caseTypes(M.Window), "params"),
        .view => viewNotes(M.definition),
        .op => opNotes(M),
        .effect => effectNotes(M),
        .@"error" => errorNotes(M),
        .action => plain(compile.tagNames(M.Action)),
        .form => noted(S, compile.tagNames(M.Form), caseTypes(M.Fields), "fields"),
        .notification => noted(S, compile.tagNames(M.NotificationKind), caseTypes(M.Notification), "data"),
        .list => noted(S, compile.tagNames(M.List), caseTypes(M.Item), "items"),
        .task => plain(compile.namesOf(M.definition.tasks)),
        .source => sourceNotes(M),
        .reason => plain(M.reason_names),
    };
}

/// The constant of the id `name` of `kind`, without the prefix:
/// `<KIND>_<name>`, and `WINDOW_<Kind>` for a kind of window.
fn constantOf(comptime kind: []const u8, comptime name: []const u8) []const u8 {
    const upper = if (std.mem.eql(u8, kind, "window_kind")) "WINDOW" else upperOf(kind);
    return upper ++ "_" ++ ident(name);
}

/// The names of the ids of `kind` of the machine `M`.
fn namesOfKind(comptime M: type, comptime kind: IdKind) []const []const u8 {
    const d = M.definition;
    return switch (kind) {
        .window_kind => compile.tagNames(M.WindowKind),
        .view => compile.namesOf(d.views),
        .op => compile.namesOf(d.operations),
        .effect => compile.namesOf(d.effects),
        .@"error" => compile.tagNames(M.Error),
        .action => compile.tagNames(M.Action),
        .form => compile.tagNames(M.Form),
        .notification => compile.tagNames(M.NotificationKind),
        .list => compile.tagNames(M.List),
        .task => compile.namesOf(d.tasks),
        .source => compile.namesOf(d.sources),
        .reason => M.reason_names,
    };
}

/// The C type a `const void *` of `T` points to, with `$p` for the prefix,
/// or null where nothing is passed: no type, or a struct without fields. A
/// string is a `const char *`, so a pointer to one is a `const char *const *`.
fn pointer(comptime S: type, comptime T: ?type) ?[]const u8 {
    const t = T orelse return null;
    if (t == []const u8) return "char *const";
    return switch (@typeInfo(t)) {
        .void => null,
        .@"struct" => |s| if (s.field_names.len == 0) null else "$p_" ++ cName(S, t),
        .@"enum", .@"union", .int, .float, .bool => cType(S, t),
        else => comptime unreachable, // `write` refused it (`cabi.requireLayouts`)
    };
}

/// Is `T` declared by the header, under a name of its own: a struct, an enum or a union?
fn isNamed(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"enum", .@"union" => true,
        else => false,
    };
}

/// The types that the effects of the machine `d` report progress with and that pass something,
/// each once, in the order of the first effect that reports it: the structs, enums and unions,
/// which have a name of their own.
fn progressTypes(comptime S: type, comptime d: anytype) []const type {
    var out: []const type = &.{};
    for (d.effects) |e| {
        const T = e.progress orelse continue;
        if (!isNamed(T) or pointer(S, T) == null) continue;
        if (std.mem.indexOfScalar(type, out, T) == null) out = out ++ .{T};
    }
    return out;
}

/// `$p_progress_as_<Type>`: the progress of an entry of `running` as `T`, for each effect of the
/// machine `d` that reports `T`.
fn progressAs(comptime S: type, comptime d: anytype, comptime T: type) []const u8 {
    const P = pointer(S, T).?;
    var effects: []const u8 = "";
    var tests: []const u8 = "";
    for (d.effects) |e| {
        if (e.progress != T) continue;
        const name = @tagName(e.name);
        effects = effects ++ (if (effects.len == 0) "" else ", ") ++ name;
        const compare = "running->effect == $P_EFFECT_" ++ ident(name);
        tests = tests ++ (if (tests.len == 0) "" else "\n            || ") ++ compare;
    }
    return "/* The latest progress of a call in flight whose effect reports " ++ cName(S, T) ++ " (" ++ effects ++
        "),\n * or NULL for one whose effect reports another type or none, that waits for no effect, or that\n" ++
        " * reported none. */\n" ++
        "static inline const " ++ P ++ " *$p_progress_as_" ++ cName(S, T) ++ "(const $p_running *running) {\n" ++
        "    return running && running->has_effect && running->has_progress\n" ++
        "        && (" ++ tests ++ ")\n" ++
        "        ? (const " ++ P ++ " *)running->progress : NULL;\n}\n\n";
}

/// The types that the views of the machine `d` name as their view model and that pass
/// something, each once, in the order of the first view that names it.
fn viewModelTypes(comptime S: type, comptime d: anytype) []const type {
    var out: []const type = &.{};
    for (d.views) |v| {
        const T = v.view_model orelse continue;
        if (pointer(S, T) != null and std.mem.indexOfScalar(type, out, T) == null) out = out ++ .{T};
    }
    return out;
}

/// `$p_shown_as_<Type>`: the view model of a shown event as `T`, for each view of the machine `d`
/// whose view model is a `T`.
fn shownAs(comptime S: type, comptime d: anytype, comptime T: type) []const u8 {
    const P = pointer(S, T).?;
    var views: []const u8 = "";
    var tests: []const u8 = "";
    for (d.views) |v| {
        if (v.view_model != T) continue;
        const name = @tagName(v.name);
        views = views ++ (if (views.len == 0) "" else ", ") ++ name;
        const compare = "open->view_id == $P_VIEW_" ++ ident(name);
        tests = tests ++ (if (tests.len == 0) "" else "\n            || ") ++ compare;
    }
    const of = cName(S, T);
    return "/* The view model of an open view whose model is a " ++ of ++ " (" ++ views ++
        "),\n * or NULL for a view with another view model or none, and for NULL. */\n" ++
        "static inline const " ++ P ++ " *$p_model_as_" ++ of ++ "(const $p_open_view *open) {\n" ++
        "    return open\n" ++
        "        && (" ++ tests ++ ")\n" ++
        "        ? (const " ++ P ++ " *)open->view_model : NULL;\n}\n\n" ++
        "/* The view model of the open view nearest the top of a window whose model is a " ++ of ++
        ",\n * wherever it is in the stack, or NULL if none is open and for NULL. */\n" ++
        "static inline const " ++ P ++ " *$p_shown_as_" ++ of ++ "(const $p_window *window) {\n" ++
        "    if (!window) return NULL;\n" ++
        "    for (size_t i = window->stack_len; i > 0; i--) {\n" ++
        "        const " ++ P ++ " *model = $p_model_as_" ++ of ++ "(&window->stack[i - 1]);\n" ++
        "        if (model) return model;\n" ++
        "    }\n" ++
        "    return NULL;\n}\n\n";
}

/// What a `const void *` of `T` points to, for a note.
fn pointee(comptime S: type, comptime T: ?type) []const u8 {
    const p = pointer(S, T) orelse return "NULL";
    if (T.? == []const u8) return "const char *, a string";
    return switch (@typeInfo(T.?)) {
        .@"enum" => p ++ ", an enum",
        .@"union" => p ++ ", a union",
        else => p,
    };
}

fn plain(comptime names: []const []const u8) []const Id {
    var out: []const Id = &.{};
    for (names) |name| out = out ++ .{Id{ .name = name }};
    return out;
}

fn noted(
    comptime S: type,
    comptime names: []const []const u8,
    comptime types: []const type,
    comptime what: []const u8,
) []const Id {
    var out: []const Id = &.{};
    for (names, 0..) |name, i| out = out ++ .{Id{ .name = name, .note = what ++ ": " ++ pointee(S, types[i]) }};
    return out;
}

fn viewNotes(comptime d: anytype) []const Id {
    const S = SettingsOf(d);
    var out: []const Id = &.{};
    for (d.views) |v| out = out ++ .{Id{
        .name = @tagName(v.name),
        .note = "params: " ++ pointee(S, v.params) ++ "; view model: " ++ pointee(S, v.view_model),
    }};
    return out;
}

fn opNotes(comptime M: type) []const Id {
    const S = SettingsOf(M.definition);
    const d = M.definition;
    var out: []const Id = &.{};
    for (d.operations) |o| out = out ++ .{Id{
        .name = @tagName(o.name),
        .note = "subject of its effects: " ++ pointee(S, if (o.subject) d.subject else null),
    }};
    return out;
}

fn effectNotes(comptime M: type) []const Id {
    const S = SettingsOf(M.definition);
    var out: []const Id = &.{};
    for (M.definition.effects) |e| out = out ++ .{Id{
        .name = @tagName(e.name),
        .note = "payload: " ++ pointee(S, e.request) ++ "; result: " ++ pointee(S, e.result) ++
            (if (e.progress) |P| "; progress: " ++ pointee(S, P) else ""),
    }};
    return out;
}

fn sourceNotes(comptime M: type) []const Id {
    const S = SettingsOf(M.definition);
    var out: []const Id = &.{};
    for (M.definition.sources) |s| {
        var named: []const u8 = "";
        for (s.posts) |kind| named = named ++ (if (named.len == 0) "" else ", ") ++ @tagName(kind);
        for (s.starts) |task| named = named ++ (if (named.len == 0) "" else ", ") ++ "task " ++ @tagName(task);
        out = out ++ .{Id{
            .name = @tagName(s.name),
            .note = "request: " ++ pointee(S, s.request) ++ "; posts: " ++ (if (named.len == 0) "nothing" else named),
        }};
    }
    return out;
}

fn errorNotes(comptime M: type) []const Id {
    const S = SettingsOf(M.definition);
    var out: []const Id = &.{};
    for (compile.tagNames(M.Error)) |name| out = out ++ .{Id{
        .name = name,
        .note = "data: " ++ (if (@hasField(M.Failure, name)) pointee(S, @FieldType(M.Failure, name)) else "NULL"),
    }};
    return out;
}

/// The C type of `T` where a field or a parameter of it is declared, with
/// `$p` for the prefix.
fn cType(comptime S: type, comptime T: type) []const u8 {
    if (T == []const u8) return "char *";
    return switch (@typeInfo(T)) {
        .bool => "uint8_t",
        .int => |i| std.fmt.comptimePrint("{s}int{d}_t", .{ if (i.signedness == .unsigned) "u" else "", i.bits }),
        .float => |f| if (f.bits == 32) "float" else "double",
        .@"enum", .@"struct", .@"union" => "$p_" ++ cName(S, T),
        else => unreachable, // `write` refused it (`cabi.requireLayouts`)
    };
}

/// A field or a parameter of the type `T`, up to its name.
fn declared(comptime S: type, comptime T: type) []const u8 {
    if (T == []const u8) return "const char *";
    return cType(S, T) ++ " ";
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
    /// The structs and the tagged unions, each a C struct. A struct comes
    /// after the structs and the unions it holds by value.
    structs: []const type,
};

fn typesOf(comptime M: type) Types {
    @setEvalBranchQuota(10_000_000);
    var types: Types = .{ .enums = &.{}, .structs = &.{} };
    var seen: []const type = &.{};
    for (M.crossing) |c| visit(c.T, &types, &seen);
    return types;
}

/// Adds `T` and the types it holds to `types`. A struct is added after the types it holds by
/// value, and before those it reaches through a pointer, which a declaration is enough for: a
/// struct may hold by value one that holds a list of it.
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
            for (s.field_types) |F| if (!throughPointer(F)) visit(F, types, seen);
            types.structs = types.structs ++ .{T};
            for (s.field_types) |F| if (throughPointer(F)) visit(F, types, seen);
        },
        // A union holds the value of each case through a pointer.
        .@"union" => |u| {
            if (std.mem.indexOfScalar(type, seen.*, T) != null) return;
            seen.* = seen.* ++ .{T};
            types.structs = types.structs ++ .{T};
            for (u.field_types) |F| visit(F, types, seen);
        },
        else => {},
    }
}

/// Does a field of the type `F` hold its value through a pointer: a list, a box or a string?
fn throughPointer(comptime F: type) bool {
    const B = if (@typeInfo(F) == .optional) @typeInfo(F).optional.child else F;
    return @typeInfo(B) == .pointer;
}

/// The type of the settings of the machine `d`, `void` for none.
fn SettingsOf(comptime d: anytype) type {
    return d.settings orelse void;
}

/// The C name of the type `T`, without the prefix, where `S` is the type of
/// the settings, `void` for none: `settings` for that one, whatever it is
/// called in Zig.
fn cName(comptime S: type, comptime T: type) []const u8 {
    if (S == T) return "settings";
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

/// Fails the compilation if two things of the header need the same C name.
fn checkNames(comptime M: type, comptime types: Types) void {
    const S = SettingsOf(M.definition);
    @setEvalBranchQuota(100_000_000);
    const d = M.definition;
    // Names that follow the prefix as it is, and those that follow it in capitals.
    var lower: Declared = .{};
    var upper: Declared = .{};
    for (fixed_names) |name| lower.add(name, "the ABI");
    for (fixed_constants) |name| upper.add(name, "the ABI");
    for (std.enums.values(IdKind)) |of| {
        const kind = @tagName(of);
        lower.add(kind ++ "_id", "the ABI");
        lower.add(kind ++ "_name", "the ABI");
        for (namesOfKind(M, of)) |name| upper.add(constantOf(kind, name), "the " ++ kind ++ " " ++ name);
    }
    for (compile.tagNames(M.WindowKind)) |kind| {
        if (pointer(S, @FieldType(M.Window, kind)) != null)
            lower.add("window_params_" ++ ident(kind), "the kind of window " ++ kind);
    }
    for (@typeInfo(d.texts).@"struct".decl_names) |name| upper.add("TEXT_" ++ ident(name), "the text " ++ name);
    for (types.enums) |T| {
        lower.add(cName(S, T), "the type " ++ @typeName(T));
        for (check.wordsOf(T)) |word|
            lower.add(cName(S, T) ++ "_" ++ ident(word), "the " ++ word ++ " of " ++ @typeName(T));
        for (@typeInfo(T).@"enum".field_names) |case|
            upper.add(cName(S, T) ++ "_" ++ ident(case), "the type " ++ @typeName(T));
    }
    for (types.structs) |T| {
        lower.add(cName(S, T), "the type " ++ @typeName(T));
        if (@typeInfo(T) == .@"union") {
            lower.add(cName(S, T) ++ "_tag", "the type " ++ @typeName(T));
            for (check.wordsOf(T)) |word|
                lower.add(cName(S, T) ++ "_" ++ ident(word), "the " ++ word ++ " of " ++ @typeName(T));
            for (@typeInfo(T).@"union".field_names) |case|
                upper.add(cName(S, T) ++ "_" ++ ident(case), "the type " ++ @typeName(T));
        }
    }
    // The typed functions.
    for (d.views) |v| {
        const of = "the view " ++ @tagName(v.name);
        if (pointer(S, v.view_model) != null) {
            lower.add("shown_" ++ ident(@tagName(v.name)), of);
            lower.add("model_" ++ ident(@tagName(v.name)), of);
        }
        if (pointer(S, v.params) != null) {
            lower.add("params_" ++ ident(@tagName(v.name)), of);
            lower.add("view_params_" ++ ident(@tagName(v.name)), of);
        }
    }
    for (viewModelTypes(S, d)) |T| {
        lower.add("shown_as_" ++ cName(S, T), "the view model type " ++ @typeName(T));
        lower.add("model_as_" ++ cName(S, T), "the view model type " ++ @typeName(T));
    }
    if (pointer(S, d.app_error_model) != null) lower.add("app_error_model", "the model of the app's error");
    for (d.forms) |f| {
        const of = "the form " ++ @tagName(f.name);
        const form = ident(@tagName(f.name));
        if (pointer(S, f.type) != null) lower.add("form_" ++ form, of);
        const fields = @typeInfo(f.type).@"struct".field_names;
        if (fields.len != 0) for ([_][]const u8{ "field", "error", "hint" }) |suffix| {
            lower.add(form ++ "_" ++ suffix, of);
        };
        if (fields.len != 0) for (check.fieldWordsOf(f.type)) |word|
            lower.add(form ++ "_" ++ ident(word), "the " ++ word ++ " of a field of " ++ of);
        for (fields) |field| {
            lower.add("edit_" ++ form ++ "_" ++ ident(field), of);
            upper.add(form ++ "_" ++ ident(field), of);
        }
    }
    for (d.effects) |e| {
        const of = "the effect " ++ @tagName(e.name);
        if (pointer(S, e.request) != null) lower.add("effect_" ++ ident(@tagName(e.name)), of);
        if (pointer(S, e.progress) != null) lower.add("progress_" ++ ident(@tagName(e.name)), of);
        lower.add("resolve_" ++ ident(@tagName(e.name)), of);
        if (e.progress != null) lower.add("report_" ++ ident(@tagName(e.name)), of);
    }
    for (progressTypes(S, d)) |T| lower.add("progress_as_" ++ cName(S, T), "the progress type " ++ @typeName(T));
    if (pointer(S, d.subject) != null) lower.add("effect_subject", "the subject");
    for (compile.tagNames(M.List)) |list| {
        if (pointer(S, @FieldType(M.Item, list)) != null) lower.add("items_" ++ ident(list), "the list " ++ list);
    }
    for (compile.tagNames(M.Action)) |action| lower.add("send_" ++ ident(action), "the action " ++ action);
    for (d.notifications) |n| {
        const prefix = if (postedBy(d, n.name) == null) "notify_" else "post_";
        lower.add(prefix ++ ident(@tagName(n.name)), "the notification " ++ @tagName(n.name));
    }
    for (d.sources) |s| {
        const of = "the source " ++ @tagName(s.name);
        if (pointer(S, s.request) != null) lower.add("run_" ++ ident(@tagName(s.name)), of);
        for (s.starts) |task| lower.add("post_task_" ++ ident(@tagName(task)), of);
    }
}

/// The C names declared so far, each with what made it.
const Declared = struct {
    origins: check.NameTable([]const u8) = .{},

    fn add(comptime into: *Declared, comptime name: []const u8, comptime origin: []const u8) void {
        if (into.origins.get(name)) |from|
            @compileError(from ++ " and " ++ origin ++ " both make the C name <prefix>_" ++ name);
        into.origins.put(name, origin);
    }
};

const fixed_types =
    \\typedef struct $p_core $p_core;
    \\
    \\/* Why $p_create made no core: the settings are NULL where the machine has
    \\ * some, or can't be read; there was no memory; the core's thread could not
    \\ * be started; the project's create failed; or the project routes an effect
    \\ * or a source twice. A shell words each kind for a person, as the platform
    \\ * shows an app that can't start. */
    \\typedef enum $p_create_failure_kind {
    \\    $P_CREATE_FAILURE_SETTINGS = 0,
    \\    $P_CREATE_FAILURE_MEMORY = 1,
    \\    $P_CREATE_FAILURE_THREADS = 2,
    \\    $P_CREATE_FAILURE_PROJECT = 3,
    \\    $P_CREATE_FAILURE_ROUTES = 4
    \\} $p_create_failure_kind;
    \\
    \\/* Why $p_create made no core, in the shell's memory, written only where
    \\ * $p_create returns NULL: there is nothing to release. `text` is a sentence
    \\ * for a log, UTF-8 and ending with a zero byte, cut where a character
    \\ * begins when it is longer: the field the settings can't be read at, the
    \\ * name of the error the project's create failed with, or what is routed
    \\ * twice. A shell writes it to its log, and shows it where it does not know
    \\ * the kind. */
    \\typedef struct $p_create_failure {
    \\    $p_create_failure_kind kind;
    \\    char text[256];
    \\} $p_create_failure;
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
    \\/* Which part of a quit the app is in: none; deciding, while the call of the
    \\ * operation a quit runs first runs; waiting, while the quit waits for the
    \\ * calls that run to end. */
    \\typedef enum $p_quit { $P_QUIT_NONE = 0, $P_QUIT_DECIDING = 1, $P_QUIT_WAITING = 2 } $p_quit;
    \\
    \\/* What covers an open view: nothing, as the top view; transient views
    \\ * alone, foldouts, popovers and menus, whose actions a send to the window
    \\ * takes, the core closing them first; or a dialog, which takes the input. */
    \\typedef enum $p_covered { $P_COVERED_NONE = 0, $P_COVERED_TRANSIENT = 1, $P_COVERED_DIALOG = 2 } $p_covered;
    \\
    \\typedef struct $p_error_info {
    \\    $p_error_id error_id;
    \\    const char *cause;
    \\} $p_error_info;
    \\
    \\/* A window, by the id the core gave it as it opened, which is never given
    \\ * again: what a message to the window names. 0 is no window: the app. */
    \\typedef uint64_t $p_window_id;
    \\
    \\/* A call in flight. `id` is what $p_cancel takes. */
    \\typedef struct $p_running {
    \\    uint64_t id;
    \\    $p_window_id window; /* the window it was made in, 0 for none */
    \\    $p_op_id op;
    \\    uint8_t has_task; /* whether it belongs to a background task */
    \\    $p_task_id task; /* if `has_task` */
    \\    uint8_t has_effect; /* whether it waits for an effect; else for a call of its subject to end */
    \\    $p_effect_id effect; /* if `has_effect` */
    \\    $p_mode mode;
    \\    uint8_t cancellable;
    \\    uint8_t cancelling;
    \\    const char *doing; /* what it is doing, in the app's words; "" if the app core says nothing */
    \\    uint8_t has_progress; /* whether its effect reported progress */
    \\    /* if `has_progress`: the latest report; $p_progress_<Effect> reads it by its effect,
    \\     * $p_progress_as_<Type> by its type */
    \\    const void *progress;
    \\    /* whether it asks the person: a call that asks waits for no effect, and a
    \\     * shell draws none that blocks over the view it asks with */
    \\    uint8_t has_asking;
    \\    $p_view_id asking; /* if `has_asking`: the view it asks with, open over its window */
    \\} $p_running;
    \\
    \\/* The form of an open view: whether it is valid, its fields ($p_form_<Form>
    \\ * reads them), an error and a hint per field, NULL for none, which
    \\ * $p_<Form>_error and $p_<Form>_hint read, and `edits`: how many edits of
    \\ * the form the core received in this window while the session runs, those
    \\ * it refused too, one it could not read among them.
    \\ * A shell counts the edits it sends for the form. A text field that has
    \\ * sent more than `edits` counts shows what it holds: the event is the echo
    \\ * of an older keystroke. One with as many shows the fields: what the core
    \\ * made of the edits, or a value it set. A field that is not valid has no
    \\ * error while it has nothing to show yet; `valid` is 0 all the same.
    \\ * `refused` counts the submits the form refused while the session runs,
    \\ * because it was not valid: such a submit is answered with the form. */
    \\typedef struct $p_form {
    \\    $p_form_id form_id;
    \\    uint8_t valid;
    \\    uint64_t edits;
    \\    uint64_t refused;
    \\    const void *fields;
    \\    const char *const *errors;
    \\    const char *const *hints;
    \\    size_t fields_len; /* the length of `errors` and `hints` */
    \\} $p_form;
    \\
    \\/* An action of an open view that is not offered, for a reason of the
    \\ * condition of its `when`: `why` is the reason in the app's words, which
    \\ * a shell shows as the help of the disabled control. A shell compares
    \\ * `reason_id` with nothing; $p_reason_name names it, for logging. */
    \\typedef struct $p_withheld {
    \\    $p_action_id action_id;
    \\    $p_reason_id reason_id;
    \\    const char *why;
    \\} $p_withheld;
    \\
    \\/* An open view of a shown event: which view, its kind, its params and its
    \\ * view model, which $p_model_<View>, $p_model_as_<Type> and
    \\ * $p_view_params_<View> read, and what it offers now by its own rules.
    \\ * Draw its controls from its entry, whatever covers it: enable those of
    \\ * `actions`, and say why each of `withheld` is not. An action in neither
    \\ * is not offered, and nothing says why: a call in flight keeps it out of
    \\ * every entry, its form is not valid, or its condition names no reasons or
    \\ * can't hold in the view. `form` is its view's form, or NULL. `covered`
    \\ * says what is over it: under $P_COVERED_TRANSIENT, send an action of
    \\ * the view where the platform lets the click through, and the core closes
    \\ * the views over it first; under $P_COVERED_DIALOG the window takes no
    \\ * click. */
    \\typedef struct $p_open_view {
    \\    $p_view_id view_id;
    \\    $p_kind kind;
    \\    const void *params;
    \\    const void *view_model;
    \\    const $p_action_id *actions; /* the actions its view offers now */
    \\    size_t actions_len;
    \\    const $p_withheld *withheld; /* the actions withheld for a reason, each with its words */
    \\    size_t withheld_len;
    \\    const $p_form *form; /* the form of its view, or NULL */
    \\    $p_covered covered;
    \\} $p_open_view;
    \\
    \\/* An open window: its id, its kind and its params ($p_window_params_<Kind>
    \\ * reads them), and what it shows. `stack` holds an entry for each open
    \\ * view, the bottom one first and the top one last, and is empty while a
    \\ * blocking call of the window's own runs before its first view: draw each
    \\ * from its entry ($p_top gives the top one, $p_shown_<View> and
    \\ * $p_shown_as_<Type> read a view model wherever it is in the stack), and
    \\ * pass `id` and `revision` back with each message to the window.
    \\ * `actions` are what a send to the window takes now: those its top view
    \\ * offers, and those a view under it that only transient views cover
    \\ * offers, where the top view takes no action of the name; with no view
    \\ * open, the one that closes and the app's. `front` counts the
    \\ * windows the app opened or brought to the front up to this one's last
    \\ * time: bring forward, in the order of their numbers, the windows whose
    \\ * number grew since they were drawn. `closing` is 1 while a close waits
    \\ * for the window's calls to end: it offers no action but the one that
    \\ * quits, and leaves the event
    \\ * once the last ends. */
    \\typedef struct $p_window {
    \\    $p_window_id id;
    \\    $p_window_kind_id kind;
    \\    const void *params;
    \\    const $p_open_view *stack; /* the open views, the top one last */
    \\    size_t stack_len;
    \\    const $p_error_info *error; /* the error that led to the top view, or NULL */
    \\    const $p_action_id *actions; /* what a send to the window takes now */
    \\    size_t actions_len;
    \\    uint64_t revision;
    \\    uint64_t front;
    \\    uint8_t closing;
    \\} $p_window;
    \\
    \\/* A window opened, closed or came to the front, a view opened or closed,
    \\ * was shown again, or the data of an open view changed: every open
    \\ * window, in the order they opened, none at all a normal state. Make the
    \\ * windows it lists that are not drawn, draw each, and close those drawn
    \\ * that it doesn't list. `app_actions` are the app's actions offered with
    \\ * no window, which an item of the menu bar sends with no window open,
    \\ * `error` the app's error that no window shows, and `error_model` its model,
    \\ * which the core built for the event where the machine names one: draw the
    \\ * app's error from it. `quit` is $P_QUIT_DECIDING
    \\ * while the call a quit runs first runs, when no action is offered but
    \\ * those of the view it asks with, and $P_QUIT_WAITING while the quit waits
    \\ * for the calls of `running` to end, and for a replaced one whose effect is
    \\ * in flight: draw that as a blocking call, with nothing to cancel;
    \\ * $P_EVENT_FINISHED follows the last. `withdrawn` counts the quits
    \\ * withdrawn in the session: where the platform waits for a quit, answer it
    \\ * yes at $P_EVENT_FINISHED, and no where `withdrawn` grew since it asked. */
    \\typedef struct $p_shown {
    \\    const $p_window *windows; /* $p_find_window finds one by its id */
    \\    size_t windows_len;
    \\    const $p_action_id *app_actions;
    \\    size_t app_actions_len;
    \\    const $p_error_info *error; /* the app's error that no window shows, or NULL */
    \\    const void *error_model; /* its model, which $p_app_error_model reads, or NULL */
    \\    const $p_running *running; /* the calls in flight; $p_blocking finds the one a window waits for */
    \\    size_t running_len;
    \\    $p_quit quit; /* the part of a quit the app is in */
    \\    uint32_t withdrawn; /* how many quits were withdrawn, a number that grows */
    \\} $p_shown;
    \\
    \\/* The functions that send a message; $p_fail sends a resolve. */
    \\typedef enum $p_message {
    \\    $P_MESSAGE_START = 0,
    \\    $P_MESSAGE_SEND = 1,
    \\    $P_MESSAGE_EDIT = 2,
    \\    $P_MESSAGE_NOTIFY = 3,
    \\    $P_MESSAGE_PROGRESS = 4,
    \\    $P_MESSAGE_RESOLVE = 5,
    \\    $P_MESSAGE_CANCEL = 6,
    \\    $P_MESSAGE_START_TASK = 7,
    \\    $P_MESSAGE_POST = 8,
    \\    $P_MESSAGE_POST_TASK = 9,
    \\    $P_MESSAGE_END_RUN = 10
    \\} $p_message;
    \\
    \\/* Who sent a message: the shell, an executor of the core (the outcome
    \\ * and the progress of an effect it runs), or a runner of the core (what
    \\ * a run of a source with a runner posts, and that it ended). */
    \\typedef enum $p_sender { $P_SENDER_SHELL = 0, $P_SENDER_EXECUTOR = 1, $P_SENDER_RUNNER = 2 } $p_sender;
    \\
    \\/* The message an event answers: `number` as the function that sent it
    \\ * returned it, `message` which function sent it, `sender` who did, and
    \\ * `id` what it was about: the id of the action of a send, of the form of
    \\ * an edit, of the kind of a notify and of the task of a start_task, the
    \\ * request id of a progress, a resolve and a cancel, an executor's among
    \\ * them, and the run id of a post, a post_task and an end_run, a runner's
    \\ * among them. A message leads to one event or none: an event that answers
    \\ * a later number tells that a message before it was handled with none. */
    \\typedef struct $p_answers {
    \\    uint64_t number;
    \\    $p_message message;
    \\    $p_sender sender;
    \\    uint8_t has_id; /* 0 for a start, and for an id the machine doesn't have */
    \\    uint64_t id;
    \\} $p_answers;
    \\
    \\/* Why a message was refused: no session runs; the session has already
    \\ * started; it was sent for an older revision; the machine waits for a
    \\ * request; the view has no such action; the action or the task is not
    \\ * available now; the payload or the progress data is of another type; no
    \\ * open view has the form; the core made no request or run with this id,
    \\ * or the call has not reached the step; the operation can't be
    \\ * cancelled; the task runs already; a value could not be read; the run
    \\ * is off; or the kind or the task is not the message's: a run's of one
    \\ * its source doesn't name, or a notify or a start_task of one a source
    \\ * names. A message is stale when it was sent for an older revision, or
    \\ * reports for a step its call has left: the core drops the second
    \\ * without an event. A stale message and one of a run that is off are
    \\ * ordinary races, which a shell drops; most of the
    \\ * others are bugs of the shell. A submit whose form is not valid is not
    \\ * refused so: the form refuses it, and counts it in `refused` of
    \\ * $p_form. */
    \\typedef enum $p_rejected_reason {
    \\    $P_REJECTED_NOT_RUNNING = 0,
    \\    $P_REJECTED_ALREADY_STARTED = 1,
    \\    $P_REJECTED_STALE = 2,
    \\    $P_REJECTED_BUSY = 3,
    \\    $P_REJECTED_NO_SUCH_ACTION = 4,
    \\    $P_REJECTED_NOT_AVAILABLE = 5,
    \\    $P_REJECTED_WRONG_PAYLOAD = 6,
    \\    $P_REJECTED_NO_FORM = 7,
    \\    $P_REJECTED_UNKNOWN_REQUEST = 8,
    \\    $P_REJECTED_NOT_CANCELLABLE = 9,
    \\    $P_REJECTED_ALREADY_RUNNING = 10,
    \\    $P_REJECTED_UNREADABLE = 11,
    \\    $P_REJECTED_RUN_OFF = 12,
    \\    $P_REJECTED_WRONG_SOURCE = 13
    \\} $p_rejected_reason;
    \\
    \\/* A message was refused and nothing ran: the event's `answers` says which.
    \\ * Compare `reason`; $p_rejected_reason_name names it, and `detail` says
    \\ * more, for logs. */
    \\typedef struct $p_rejected {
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
    \\ * $P_EVENT_FINISHED sets none. `answers` is the message it answers. The
    \\ * shell's until $p_release_event. */
    \\typedef struct $p_event {
    \\    $p_event_type type;
    \\    $p_answers answers;
    \\    const $p_shown *shown;
    \\    const $p_rejected *rejected;
    \\    const $p_failed *failed;
    \\} $p_event;
    \\
    \\/* A shell effect to run, the step `step` of the call `request_id`, 1 for
    \\ * the first effect the call asks for: its outcome and its progress name
    \\ * both. $p_effect_<Effect> reads its payload, and $p_effect_subject what
    \\ * the call acts on. The shell's until $p_release_effect. */
    \\typedef struct $p_effect {
    \\    uint64_t request_id;
    \\    $p_window_id window; /* the window the call was made in, 0 for none */
    \\    uint32_t step;
    \\    $p_effect_id effect_id;
    \\    const void *payload;
    \\    const void *subject;
    \\} $p_effect;
    \\
    \\/* A run of a source of the shell's, turned on (`on` is 1) or off (0):
    \\ * $p_run_<Source> reads its request. The shell runs it from on to off,
    \\ * posts for it with $p_post and $p_post_task under `run_id`, and tells
    \\ * of one that ended by itself with $p_end_run. The shell's until
    \\ * $p_release_run. */
    \\typedef struct $p_run {
    \\    uint64_t run_id;
    \\    $p_window_id window; /* the window it is on in, 0 for a source of the app */
    \\    $p_source_id source_id;
    \\    uint8_t on;
    \\    const void *request;
    \\} $p_run;
    \\
    \\/* A failed effect. The error selects the error route. */
    \\typedef struct $p_op_error {
    \\    $p_error_id error_id; /* it says what `data` points to */
    \\    const char *cause; /* NULL is the empty string */
    \\    const void *data; /* not read for an error without data */
    \\} $p_op_error;
    \\
    \\/* A range of a long list, from $p_slice: `items_len` items of the list
    \\ * `list` ($p_items_<list> reads them), NULL if there are none. The
    \\ * shell's until $p_release_range. */
    \\typedef struct $p_range {
    \\    $p_list_id list;
    \\    const void *items;
    \\    size_t items_len;
    \\} $p_range;
    \\
    \\/* The outcome of a shell effect, for $p_resolve. */
    \\typedef struct $p_outcome {
    \\    const $p_op_error *error; /* NULL if the effect succeeded */
    \\    const void *result; /* if `error` is NULL; what it points to depends on the effect */
    \\} $p_outcome;
    \\
    \\/* Receives every event, on the core thread. */
    \\typedef void (*$p_event_fn)(void *ctx, const $p_event *event);
    \\
    \\/* Receives a shell effect to run, on the core thread. The shell reports
    \\ * progress with $p_progress and the outcome with $p_resolve, each with
    \\ * the effect's `request_id` and `step`. The core tells the shell through
    \\ * on_effect_stop when the effect is to stop. */
    \\typedef void (*$p_effect_fn)(void *ctx, const $p_effect *effect);
    \\
    \\/* Tells the shell to stop the shell effect at `step` of the call `request_id`, on the core
    \\ * thread: its call was cancelled, or was replaced, or the session failed; its call stops, its
    \\ * window closing or the app quitting, and then also as each effect it asks for after is
    \\ * handed out; or $p_destroy runs. Once for an effect, unless its outcome reached the core
    \\ * first; a stop of an effect the shell has resolved is passed over. What stopping means is the
    \\ * shell's: it ends the effect now or lets it run to its end. While the core lives the shell
    \\ * still resolves it: with Cancelled where it stopped it, else with its outcome. One in
    \\ * $p_destroy comes after the last event, and what the shell sends then is dropped. */
    \\typedef void (*$p_effect_stop_fn)(void *ctx, uint64_t request_id, uint32_t step);
    \\
    \\/* Receives a run of a source of the shell's turned on or off, on the core thread. A run
    \\ * turned on is turned off once, by the time $p_destroy returns, unless the shell ended it
    \\ * with $p_end_run. One turned off in $p_destroy comes after the last event; a message
    \\ * sent for it then is dropped. */
    \\typedef void (*$p_run_fn)(void *ctx, const $p_run *run);
    \\
    \\/* Receives a line of the log of the session, on the core thread: `len`
    \\ * bytes of JSON, without the newline that ends it in a log, and a zero
    \\ * byte after them. A shell that appends each line and a newline to a
    \\ * file has a log of every message but one the core crashed in. */
    \\typedef void (*$p_line_fn)(void *ctx, const char *line, size_t len);
    \\
    \\
;

const fixed_functions =
    \\/* Handles the messages queued so far, then tells the shell to stop each effect of its own
    \\ * whose outcome it has not handled, through on_effect_stop, and turns off every run of the
    \\ * shell's that is on, through on_run, both on the core thread; stops every thread and frees
    \\ * the core. No callback runs after it returns, and no function but the release ones may be
    \\ * called with the core then. Not from inside a callback. The events, effects and ranges the
    \\ * shell holds stay valid. */
    \\void $p_destroy($p_core *core);
    \\
    \\/* Passes the callbacks and their context, and begins the session: the
    \\ * number of its message, as for the messages below. `on_effect` may be
    \\ * NULL: a shell effect then fails as Internal; `on_effect_stop`: the shell
    \\ * then hears of no stop, and runs each effect to its end; and `on_run`: a
    \\ * run of a source of the shell's then posts nothing. A second $p_start
    \\ * keeps the callbacks of the first. */
    \\uint64_t $p_start($p_core *core, $p_event_fn on_event, $p_effect_fn on_effect,
    \\    $p_effect_stop_fn on_effect_stop, $p_run_fn on_run, void *ctx);
    \\
    \\/* Messages: queued for the core thread; they return at once, with the
    \\ * number of the message, which `answers` of the event that answers it
    \\ * holds: 1 for the first, one more for each after it, the messages of
    \\ * the core's executors and runners among them, in the order the core
    \\ * handles them. A shell that draws may ignore it. Before $p_start each
    \\ * returns 0, a number no message gets, and queues nothing: the message
    \\ * is dropped, and no event ever answers it. $p_slice then returns NULL. */
    \\/* `window` is the id of the $p_window the user acted in, 0 for an action
    \\ * of the app sent with no window, such as an item of the menu bar with no
    \\ * window open, and `revision` that window's in the $p_shown the user acted
    \\ * on; an action of the app is checked against none. `action` says what
    \\ * `payload` points to: the action has one payload type. A message to a
    \\ * window that closed is refused as stale. */
    \\uint64_t $p_send($p_core *core, $p_window_id window, uint64_t revision, $p_action_id action,
    \\    const void *payload);
    \\/* An edit of the form of the window `window`. `form` says what `fields` points to.
    \\ * One whose fields can't be read is refused as unreadable, and counts in the
    \\ * `edits` of the form of `window`, where that window is open. */
    \\uint64_t $p_edit($p_core *core, $p_window_id window, uint64_t revision, $p_form_id form, const void *fields);
    \\/* Reports progress of the shell effect at `step` of the call
    \\ * `request_id`, as an executor does. `effect_id` is the one of the
    \\ * effect, and says what `data` points to: its progress type.
    \\ * $p_report_<Effect> passes both. Progress for a call that ended, or for
    \\ * a step it has left, is dropped. */
    \\uint64_t $p_progress($p_core *core, uint64_t request_id, uint32_t step, $p_effect_id effect_id,
    \\    const void *data);
    \\/* The outcome of the shell effect at `step` of the call `request_id`.
    \\ * `effect_id` is the one of the effect. $p_resolve_<Effect> passes it. An
    \\ * outcome for a call that ended, or for a step it has left, is dropped. */
    \\uint64_t $p_resolve($p_core *core, uint64_t request_id, uint32_t step, $p_effect_id effect_id,
    \\    const $p_outcome *outcome);
    \\/* Fails the shell effect at `step` of the call `request_id` with an error
    \\ * that carries no data, and `cause`, NULL for none. An error with data is
    \\ * passed with $p_resolve. */
    \\uint64_t $p_fail($p_core *core, uint64_t request_id, uint32_t step, $p_error_id error_id, const char *cause);
    \\/* Asks to cancel the call `request_id`, whatever step it is at. */
    \\uint64_t $p_cancel($p_core *core, uint64_t request_id);
    \\/* `kind` says what `data` points to: a kind no source posts. */
    \\uint64_t $p_notify($p_core *core, $p_notification_id kind, const void *data);
    \\/* What a run of a source of the shell's posts, under its `run_id`: a
    \\ * notification of a kind its source names, `kind` saying what `data`
    \\ * points to ($p_post_<kind> passes both), or a task it names to start
    \\ * ($p_post_task_<Task>). One of a run that is off is dropped. */
    \\uint64_t $p_post($p_core *core, uint64_t run_id, $p_notification_id kind, const void *data);
    \\uint64_t $p_post_task($p_core *core, uint64_t run_id, $p_task_id task);
    \\/* A run of a source of the shell's ended by itself, with `error`, NULL
    \\ * for none. */
    \\uint64_t $p_end_run($p_core *core, uint64_t run_id, const $p_op_error *error);
    \\
    \\/* Queries: answered by the core thread; not from inside a callback. */
    \\/* A range of a long list of the views the window `window` shows at
    \\ * `revision`, that of its open view nearest the top that has it, the
    \\ * caller's until $p_release_range. NULL if the window is not open, the
    \\ * revision is stale, no open view of the window has such a list, or it
    \\ * is called from inside a callback or before $p_start. */
    \\$p_range *$p_slice($p_core *core, $p_window_id window, uint64_t revision, $p_list_id list, uint32_t offset,
    \\    uint32_t limit);
    \\
    \\/* Recording, for a bug report: the log of the session, lines of JSON
    \\ * that a fresh core replays to the same state. The first names the
    \\ * machine and holds the settings; each one after is a message the core
    \\ * received, refused ones too, with a check of what it led to. */
    \\/* Calls `on_line` with each line, on the core thread, with `ctx`: the
    \\ * first with the message of $p_start, and each one after as its message
    \\ * is done, before the event it led to. Before $p_start, from the thread
    \\ * that calls it; after it, and a second time, it is ignored. */
    \\void $p_record($p_core *core, $p_line_fn on_line, void *ctx);
    \\
    \\/* Give back what a callback was passed and what $p_slice returned; from
    \\ * any thread, also after $p_destroy. NULL is ignored. What an event, an
    \\ * effect or a range points to lives as long as it: a view that keeps a
    \\ * row of an event keeps the event. */
    \\void $p_release_event(const $p_event *event);
    \\void $p_release_effect(const $p_effect *effect);
    \\void $p_release_run(const $p_run *run);
    \\void $p_release_range(const $p_range *range);
    \\
;

/// The names `fixed_types` and `fixed_functions` declare, without the prefix.
const fixed_names = [_][]const u8{
    "core",                 "event_type", "kind",           "mode",            "error_info", "running",     "shown",
    "message",              "rejected",   "failed",         "failed_reason",   "event",      "op_error",    "outcome",
    "event_fn",             "effect_fn",  "range",          "rejected_reason", "form",       "effect",      "line_fn",
    "run",                  "run_fn",     "open_view",      "blocking",        "top",        "find_view",   "withheld",
    "sender",               "answers",    "effect_stop_fn", "window",          "window_id",  "find_window", "quit",
    "rejected_reason_name", "covered",
} ++ [_][]const u8{ "create_failure", "create_failure_kind" } ++ abi.function_names;

const fixed_constants = [_][]const u8{
    "EVENT_SHOWN",           "EVENT_REJECTED",    "EVENT_FINISHED",  "EVENT_FAILED",       "KIND_MAIN",
    "KIND_DIALOG",           "KIND_FOLDOUT",      "KIND_POPOVER",    "KIND_MENU",          "MODE_BLOCKING",
    "MODE_DETACHED",         "MODE_CONCURRENT",   "FAILED_INTERNAL", "FAILED_NO_VIEW",     "FAILED_LOOP",
    "FAILED_NO_ERROR_ROUTE", "MESSAGE_START",     "MESSAGE_SEND",    "MESSAGE_EDIT",       "MESSAGE_NOTIFY",
    "MESSAGE_PROGRESS",      "MESSAGE_RESOLVE",   "MESSAGE_CANCEL",  "MESSAGE_START_TASK", "MESSAGE_POST",
    "MESSAGE_POST_TASK",     "MESSAGE_END_RUN",   "SENDER_SHELL",    "SENDER_EXECUTOR",    "SENDER_RUNNER",
    "UIM_H",                 "ZERO",              "QUIT_NONE",       "QUIT_DECIDING",      "QUIT_WAITING",
    "COVERED_NONE",          "COVERED_TRANSIENT", "COVERED_DIALOG",
} ++ rejected_constants ++ create_failure_constants;

/// `CREATE_FAILURE_<KIND>` for every kind of `abi.CreateFailureKind`.
const create_failure_constants = blk: {
    const kinds = @typeInfo(abi.CreateFailureKind).@"enum".field_names;
    var out: [kinds.len][]const u8 = undefined;
    for (&out, kinds) |*name, kind| name.* = "CREATE_FAILURE_" ++ upperOf(kind);
    break :blk out;
};

test "the header has a constant for every kind of a core not made, and the text's length" {
    inline for (create_failure_constants, 0..) |name, value| {
        const line = std.fmt.comptimePrint("    $P_{s} = {d}", .{ name, value });
        try std.testing.expect(std.mem.indexOf(u8, fixed_types, line) != null);
    }
    const text = std.fmt.comptimePrint("    char text[{d}];", .{abi.create_failure_text_len});
    try std.testing.expect(std.mem.indexOf(u8, fixed_types, text) != null);
}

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
