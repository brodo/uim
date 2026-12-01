//! The C structs of a machine's types, on the machine in typed_machine.zig:
//! a value as its struct and back, and a session with a core through the C
//! header that `uim-gen` writes for it, whose operations the shell or an
//! executor runs.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const abi = uim.abi;
const cabi = uim.cabi;
const recording = @import("recorder.zig");
const types = @import("typed_machine.zig");
const g = types.M;
const t = types;
const Held = cabi.Held;
const Rt = uim.Runtime(g);
const Host = uim.Host(g);
/// typed.h, as a C compiler reads it.
const h = @import("typed_h");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// What a hand-made event answers: the first message, a start.
const sent_first: Host.Answers = .{ .number = 1, .message = .start, .sender = .shell };

// ---- a value as a struct, and back ----

test "a struct has a C struct, also one that holds itself and one that never crosses" {
    try expectEqual(?[*:0]const u8, @FieldType(Held(t.Path), "path"));
    try expectEqual(?*const anyopaque, @FieldType(Held(t.Tree), "children")); // holds itself in a list
    try expectEqual(?*const anyopaque, @FieldType(Held(t.Chain), "next")); // holds itself
    try expectEqual(usize, @FieldType(Held(t.Loose), "labels_len"));
    // The state never crosses, so the header leaves it out.
    try expect(!@hasDecl(h, "t_State"));
    // An int keeps its width.
    try expectEqual(i32, @FieldType(Held(t.Where), "x"));
    try expectEqual(u32, @FieldType(Held(t.Item), "size"));
    try expectEqual(u64, @FieldType(Held(t.Found), "total"));
    try expectEqual(i32, @FieldType(h.t_Where, "x"));
    try expectEqual(u32, @FieldType(h.t_Item, "size"));
    try expectEqual(u64, @FieldType(h.t_Found, "total"));
    try expectEqual([*c]const i16, @FieldType(h.t_Pick, "sizes"));
}

const sample: t.Pick = .{
    .count = 3,
    .ratio = 0.5,
    .mode = .slow,
    .note = "hi \"there\" \u{00e4}\u{20ac}",
    .items = &.{ .{ .name = "a", .tags = &.{ "x", "y" }, .size = 7 }, .{ .name = "b", .tags = &.{} } },
    .where = .{ .x = 4 },
    .modes = &.{ .b, .a },
};

test "a written struct is the extern struct of the type" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const pick = try cabi.write(arena_state.allocator(), sample);
    try expectEqual(Held(t.Pick), @TypeOf(pick));
    try expectEqual(3, pick.count);
    try expectEqual(.{ 1, 0.5 }, .{ pick.has_ratio, pick.ratio });
    try expectEqual(0, pick.has_flag);
    try expectEqual(.{ 1, @as(u32, h.T_Speed_slow) }, .{ pick.has_mode, pick.mode });
    try expectEqual(1, pick.has_note);
    try expectEqualStrings(sample.note.?, std.mem.span(pick.note.?));
    try expectEqual(.{ 1, 2 }, .{ pick.has_items, pick.items_len });
    const items = cabi.itemsOf(t.Pick, "items", &pick);
    try expectEqualStrings("a", std.mem.span(items[0].name.?));
    try expectEqual(2, items[0].tags_len);
    const tags = cabi.itemsOf(t.Item, "tags", &items[0]);
    try expectEqualStrings("x", std.mem.span(tags[0].?));
    try expectEqualStrings("y", std.mem.span(tags[1].?));
    try expectEqual(.{ 1, 7 }, .{ items[0].has_size, items[0].size });
    try expectEqualStrings("b", std.mem.span(items[1].name.?));
    try expectEqual(.{ 0, null, 0 }, .{ items[1].tags_len, items[1].tags, items[1].has_size });
    try expectEqual(.{ 1, 4, 0 }, .{ pick.has_where, pick.where.x, pick.where.has_label });
    try expectEqual(.{ 0, 0 }, .{ pick.has_sizes, pick.sizes_len });
    try expectEqual(.{ 1, 2 }, .{ pick.has_modes, pick.modes_len });
    const modes = cabi.itemsOf(t.Pick, "modes", &pick);
    try expectEqual(.{ @as(u32, h.T_Letter_b), @as(u32, h.T_Letter_a) }, .{ modes[0], modes[1] });
}

/// `x` as JSON text, without what is absent.
fn text(a: Allocator, x: anytype) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, x, .{ .emit_null_optional_fields = false });
}

test "values survive the way through a struct" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const picks = [_]t.Pick{
        sample,
        // Only what is required.
        .{ .count = 1 },
        // What is present but empty stays present.
        .{ .count = 1, .flag = false, .note = "", .items = &.{}, .where = .{ .x = 0 }, .sizes = &.{}, .modes = &.{} },
        .{ .count = 9007199254740993, .sizes = &.{ 1, -2, 32767 } },
    };
    for (picks) |pick| {
        const back = try cabi.read(t.Pick, a, &try cabi.write(a, pick), &why);
        try expectEqualStrings(try text(a, pick), try text(a, back));
    }
    const loose: t.Loose = .{ .value = "v", .labels = &.{
        .{ .key = "a", .value = "1" },
        .{ .key = "b", .value = "" },
    } };
    try expectEqualStrings(try text(a, loose), try text(a, try cabi.read(t.Loose, a, &try cabi.write(a, loose), &why)));
    const tree: t.Tree = .{ .children = &.{ .{}, .{ .children = &.{.{}} } } };
    try expectEqualStrings(try text(a, tree), try text(a, try cabi.read(t.Tree, a, &try cabi.write(a, tree), &why)));
    const chain: t.Chain = .{ .name = "a", .next = &.{ .name = "b", .next = &.{ .name = "c" } } };
    const held = try cabi.write(a, chain);
    const last = cabi.boxOf(t.Chain, "next", cabi.boxOf(t.Chain, "next", &held).?).?;
    try expectEqualStrings("c", std.mem.span(last.name.?));
    try expectEqualStrings(
        "{\"name\":\"a\",\"next\":{\"name\":\"b\",\"next\":{\"name\":\"c\"}}}",
        try text(a, try cabi.read(t.Chain, a, &held, &why)),
    );
}

test "a struct built in C is read as its value, or refused" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    const tags = [_][*c]const u8{ "x", "y" };
    const items = [_]h.t_Item{
        .{ .name = "a", .tags = &tags, .tags_len = 2, .has_size = 1, .size = 7 },
        .{ .name = "b", .tags = null, .tags_len = 0, .has_size = 0, .size = 0 },
    };
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 3;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_very_slow;
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    try expectEqualStrings(
        "{\"count\":3,\"mode\":\"very_slow\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]}",
        try text(a, try cabi.read(t.Pick, a, @ptrCast(&pick), &why)),
    );

    // What the struct can hold but the type can't.
    pick.mode = 9;
    try expectEqual(error.Invalid, cabi.read(t.Pick, a, @ptrCast(&pick), &why));
    try expectEqualStrings("Pick.mode is not a case of Speed", why);
    pick.has_mode = 0;
    pick.has_note = 1;
    try expectEqual(error.Invalid, cabi.read(t.Pick, a, @ptrCast(&pick), &why));
    try expectEqualStrings("Pick.note is NULL", why);
}

/// The one window of the machine, which names none.
const main = uim.runtime.main_window;

/// The one window, showing Home, whose model says "home", under Detail, whose params hold
/// `path`. `stack` holds the two.
fn windowWith(stack: *[2]Rt.OpenView, path: []const u8) Rt.OpenWindow {
    stack.* = .{
        .{ .view = .Home, .kind = .main, .params = .{ .Home = {} }, .view_model = .{ .Home = .{ .last = "home" } } },
        .{
            .view = .Detail,
            .kind = .dialog,
            .params = .{ .Detail = .{ .path = path } },
            .view_model = .{ .Detail = .{} },
            .actions = &.{.close},
            .form = .{ .valid = false, .edits = 3, .refused = 1, .checked = .{ .Rename = .{
                .fields = .{ .name = "a.txt", .keep = true },
                .errors = .{ .name = "Taken" },
                .hints = .{ .keep = "It stays" },
                .quiet = .{ .keep = true },
            } } },
        },
    };
    stack[0].covered = .dialog;
    return .{
        .id = main,
        .kind = .main,
        .params = .{ .main = {} },
        .stack = stack,
        .@"error" = null,
        .actions = &.{.close},
        .revision = 2,
        .closing = false,
        .front = 1,
    };
}

/// A shown event of `windows`, with nothing running.
fn shownOf(windows: []const Rt.OpenWindow) Rt.Shown {
    return .{
        .windows = windows,
        .app_actions = &.{},
        .@"error" = null,
        .running = &.{},
        .quit = .none,
        .withdrawn = 0,
    };
}

test "an event holds copies of its params and its form, and the typed functions read them" {
    var path = "some/long/path/to/a/file".*;
    var stack: [2]Rt.OpenView = undefined;
    const windows = [_]Rt.OpenWindow{windowWith(&stack, &path)};
    const shown = shownOf(&windows);
    const event = try abi.writeEvent(g, std.testing.allocator, .{ .shown = &shown }, sent_first);
    defer abi.releaseEvent(event);
    @memset(&path, 'x');
    const e: *const h.t_event = @ptrCast(event);
    // The one window, by its id; none by another.
    const c: *const h.t_window = h.t_find_window(e, main);
    try expectEqual(&e.shown.*.windows[0], c);
    try expect(h.t_find_window(e, main + 1) == null and h.t_find_window(null, main) == null);
    try expectEqual(.{ main, @as(c_uint, h.T_WINDOW_main), null }, .{ c.id, c.kind, c.params });
    try expectEqual(.{ 2, 1, 0 }, .{ c.revision, c.front, c.closing });
    try expectEqualStrings("main", std.mem.span(h.t_window_kind_name(h.T_WINDOW_main)));
    // A kind without params has no reader of them.
    try expect(!@hasDecl(h, "t_window_params_main"));
    try expectEqualStrings("some/long/path/to/a/file", std.mem.span(h.t_params_Detail(c).*.path));
    try expect(h.t_params_Detail(null) == null);
    // The entries, bottom first: each with its ids, its params and its model.
    try expectEqual(2, c.stack_len);
    const top: *const h.t_open_view = h.t_top(c);
    try expectEqual(&c.stack[1], top);
    try expectEqual(.{ @as(c_uint, h.T_VIEW_Detail), @as(c_uint, h.T_KIND_DIALOG) }, .{ top.view_id, top.kind });
    try expectEqual(h.t_view_params_Detail(top), h.t_params_Detail(c));
    try expectEqual(h.t_model_Detail(top), h.t_shown_Detail(c));
    try expect(h.t_model_Home(top) == null and h.t_view_params_Detail(&c.stack[0]) == null);
    // Home is under Detail, and its model is read by its name wherever it is in the stack.
    const home: *const h.t_Model = h.t_shown_Home(c);
    try expectEqual(home, h.t_model_Home(h.t_find_view(c, h.T_VIEW_Home)));
    try expectEqualStrings("home", std.mem.span(home.last));
    try expect(h.t_find_view(c, h.T_VIEW_Count) == null and h.t_shown_Count(c) == null); // not open
    try expect(h.t_top(null) == null and h.t_find_view(null, h.T_VIEW_Home) == null);
    // By the type of its view model, whichever view it is: the top one's is a Model, not a Tally.
    try expectEqual(h.t_shown_Detail(c), h.t_shown_as_Model(c));
    try expectEqual(h.t_model_as_Model(top), h.t_shown_as_Model(c));
    try expect(h.t_shown_as_Tally(c) == null and h.t_model_as_Tally(top) == null);
    // The form is Detail's, in its entry, which the reader of the form finds; what each entry
    // offers and what covers it.
    try expect(c.stack[0].form == null);
    const form: *const h.t_form = top.form;
    try expectEqual(@as(c_uint, h.T_FORM_Rename), form.form_id);
    try expectEqual(@as(?*const h.t_RenameFields, @ptrCast(@alignCast(form.fields))), h.t_form_Rename(c));
    try expectEqual(.{ 1, @as(c_uint, h.T_ACTION_close) }, .{ top.actions_len, top.actions[0] });
    const covered = .{ @as(c_uint, h.T_COVERED_DIALOG), @as(c_uint, h.T_COVERED_NONE) };
    try expectEqual(covered, .{ c.stack[0].covered, top.covered });
    try expectEqual(.{ 0, 3, 1, 3 }, .{ form.valid, form.edits, form.refused, form.fields_len });
    try expectEqualStrings("Taken", std.mem.span(h.t_Rename_error(form, h.T_Rename_name)));
    try expect(h.t_Rename_error(form, h.T_Rename_keep) == null); // quiet: not valid, nothing to show
    try expect(h.t_Rename_hint(form, h.T_Rename_name) == null);
    try expectEqualStrings("It stays", std.mem.span(h.t_Rename_hint(form, h.T_Rename_keep)));
    try expect(h.t_Rename_error(null, h.T_Rename_name) == null);
    try expect(h.t_Rename_hint(form, 7) == null); // no such field
    const fields = h.t_form_Rename(c);
    try expectEqualStrings("a.txt", std.mem.span(fields.*.name));
    try expectEqual(.{ 1, 1 }, .{ fields.*.has_keep, fields.*.keep });
    try expectEqual(0, fields.*.has_password);
}

test "the typed functions read the view model of a window by its type, whichever view it is" {
    var stack: [2]Rt.OpenView = undefined;
    const first = windowWith(&stack, "a");
    const home: Rt.OpenView = stack[0];
    var failed = first;
    failed.stack = &.{
        home,
        .{ .view = .Err, .kind = .dialog, .params = .{ .Err = {} }, .view_model = .{ .Err = .{ .last = "failed" } } },
    };
    failed.revision = 3;
    var counted = first;
    counted.stack = &.{
        home,
        .{ .view = .Count, .kind = .popover, .params = .{ .Count = {} }, .view_model = .{
            .Count = .{ .last = "counted", .count = 7 },
        } },
    };
    counted.revision = 4;
    const windows = [_][1]Rt.OpenWindow{ .{first}, .{failed}, .{counted} };
    var views: [windows.len]Rt.Shown = undefined;
    for (&views, &windows) |*view, *of| view.* = shownOf(of);
    views[2].quit = .waiting;
    views[2].withdrawn = 3;
    var events: [views.len]*const h.t_event = undefined;
    var shown: [views.len]*const h.t_window = undefined;
    for (&events, &shown, &views) |*event, *window, *of| {
        event.* = @ptrCast(try abi.writeEvent(g, std.testing.allocator, .{ .shown = of }, sent_first));
        window.* = h.t_find_window(event.*, main);
    }
    defer for (events) |event| abi.releaseEvent(@ptrCast(event));

    // A type three views have: the one function reads the model of each, as the function of the view does.
    try expectEqual(h.t_shown_Detail(shown[0]), h.t_shown_as_Model(shown[0]));
    const err: *const h.t_Model = h.t_shown_as_Model(shown[1]);
    try expectEqual(h.t_shown_Err(shown[1]), err);
    try expectEqualStrings("failed", std.mem.span(err.last));
    // Count's model is a Tally: the Model nearest the top is that of Home, under it.
    const under: *const h.t_Model = h.t_shown_as_Model(shown[2]);
    try expectEqual(h.t_shown_Home(shown[2]), under);
    try expectEqual(h.t_model_as_Model(&shown[2].stack[0]), under);
    try expectEqualStrings("home", std.mem.span(under.last));
    try expect(h.t_model_as_Model(h.t_top(shown[2])) == null);
    // A type one view has.
    const tally: *const h.t_Tally = h.t_shown_as_Tally(shown[2]);
    try expectEqual(h.t_model_as_Tally(h.t_top(shown[2])), tally);
    try expectEqual(7, tally.count);
    try expectEqualStrings("counted", std.mem.span(tally.last));
    try expect(h.t_shown_as_Tally(shown[0]) == null and h.t_shown_as_Tally(shown[1]) == null);
    // An event that says a quit waits, after three were withdrawn.
    try expect(events[1].shown.*.quit == h.T_QUIT_NONE);
    try expect(events[2].shown.*.quit == h.T_QUIT_WAITING);
    try expectEqual(0, events[1].shown.*.withdrawn);
    try expectEqual(3, events[2].shown.*.withdrawn);
    // Another event, which has no window, and none.
    const rejected = try abi.writeEvent(g, std.testing.allocator, .{ .rejected = .{
        .message = .{ .send = .pick },
        .reason = .busy,
    } }, .{ .number = 7, .message = .{ .send = .pick }, .sender = .shell });
    defer abi.releaseEvent(rejected);
    try expect(h.t_find_window(@ptrCast(rejected), main) == null);
    try expect(h.t_blocking(@ptrCast(rejected), main) == null);
    // What it answers, through the header: the message, its function, its sender and its action.
    const answers = @as(*const h.t_event, @ptrCast(rejected)).answers;
    try expectEqual(7, answers.number);
    try expectEqual(@as(c_uint, h.T_MESSAGE_SEND), answers.message);
    try expectEqual(@as(c_uint, h.T_SENDER_SHELL), answers.sender);
    try expectEqual(1, answers.has_id);
    try expectEqual(h.T_ACTION_pick, answers.id);
    try expect(h.t_shown_as_Model(null) == null and h.t_shown_as_Tally(null) == null);
    // A type no view has as its model has no function.
    try expect(!@hasDecl(h, "t_shown_as_Path") and !@hasDecl(h, "t_shown_as_Gauge"));
}

/// An entry of `running` that waits for `effect` and has reported `progress`.
fn entry(id: u64, op: g.Operation, effect: ?g.Effect, progress: ?g.Progress) Rt.Entry {
    return .{
        .id = id,
        .op = op,
        .mode = .concurrent,
        .window = uim.runtime.main_window,
        .task = null,
        .cancellable = false,
        .cancelling = false,
        .subject = null,
        .effect = effect,
        .progress = progress,
    };
}

test "an entry of running carries a copy of its progress, which the typed functions read per effect" {
    var phase = "copying".*;
    var stack: [2]Rt.OpenView = undefined;
    const windows = [_]Rt.OpenWindow{windowWith(&stack, "a")};
    var shown = shownOf(&windows);
    shown.running = &.{
        entry(1, .@"Op.Run", .@"Fs.Run", .{ .@"Fs.Run" = .{ .done = 3, .phase = &phase } }),
        entry(2, .@"Op.Pick", .@"Fs.Pick", .{ .@"Fs.Pick" = .very_slow }),
        entry(3, .@"Op.Run", .@"Fs.Run", null), // it reported nothing yet
        entry(4, .@"Op.Plain", .@"Fs.Plain", .{ .@"Fs.Plain" = {} }), // an effect without a progress type
        entry(5, .@"Op.Pick", null, null), // it waits for a call of its subject
    };
    const event = try abi.writeEvent(g, std.testing.allocator, .{ .shown = &shown }, sent_first);
    defer abi.releaseEvent(event);
    @memset(&phase, 'x');
    const c: *const h.t_event = @ptrCast(event);
    const running: [*]const h.t_running = c.shown.*.running;
    try expectEqual(5, c.shown.*.running_len);
    // Each is a call of the window it was made in.
    try expectEqual(main, running[0].window);

    // A struct, copied into the event.
    try expectEqual(1, running[0].has_progress);
    const gauge: *const h.t_Gauge = h.t_progress_Fs_Run(&running[0]);
    try expectEqual(3, gauge.done);
    try expectEqualStrings("copying", std.mem.span(gauge.phase));
    try expect(h.t_progress_Fs_Pick(&running[0]) == null); // the function of another effect
    // An enum, as its uint32_t.
    try expectEqual(@as(c_uint, h.T_Speed_very_slow), h.t_progress_Fs_Pick(&running[1]).*);
    try expect(h.t_progress_Fs_Run(&running[1]) == null);
    // None: no report, no progress type, no effect, and no entry.
    try expectEqual(.{ 0, null }, .{ running[2].has_progress, running[2].progress });
    try expect(h.t_progress_Fs_Run(&running[2]) == null);
    try expectEqual(.{ 0, null }, .{ running[3].has_progress, running[3].progress });
    try expect(!@hasDecl(h, "t_progress_Fs_Plain") and !@hasDecl(h, "t_progress_Fs_Loose"));
    try expect(h.t_progress_Fs_Pick(&running[4]) == null);
    try expect(h.t_progress_Fs_Run(null) == null);
}

test "an entry of running says the view a call asks with, and t_blocking passes over a call that asks" {
    var stack: [2]Rt.OpenView = undefined;
    const windows = [_]Rt.OpenWindow{windowWith(&stack, "a")};
    var shown = shownOf(&windows);
    var asks = entry(1, .@"Op.Run", null, null);
    asks.mode = .blocking;
    asks.asking = .Err;
    var waits = entry(2, .@"Op.Pick", .@"Fs.Pick", null);
    waits.mode = .blocking;
    shown.running = &.{ asks, waits };
    const event = try abi.writeEvent(g, std.testing.allocator, .{ .shown = &shown }, sent_first);
    defer abi.releaseEvent(event);
    const c: *const h.t_event = @ptrCast(event);
    const running: [*]const h.t_running = c.shown.*.running;
    // The call that asks, with the view it asks with, and no effect.
    try expectEqual(1, running[0].has_asking);
    try expectEqual(@as(c_uint, h.T_VIEW_Err), running[0].asking);
    try expectEqual(0, running[0].has_effect);
    try expectEqual(.{ 0, 0 }, .{ running[1].has_asking, running[1].asking });
    // The window waits for the person while a blocking call asks: t_blocking finds the other.
    try expectEqual(&running[1], h.t_blocking(c, main));
    shown.running = &.{asks};
    const only = try abi.writeEvent(g, std.testing.allocator, .{ .shown = &shown }, sent_first);
    defer abi.releaseEvent(only);
    try expect(h.t_blocking(@ptrCast(only), main) == null);
    try expect(only.shown.?.blocking(main) == null);
}

test "the typed functions read the progress of an entry by its type, whichever effect reports it" {
    var stack: [2]Rt.OpenView = undefined;
    const windows = [_]Rt.OpenWindow{windowWith(&stack, "a")};
    var shown = shownOf(&windows);
    shown.running = &.{
        entry(1, .@"Op.Run", .@"Fs.Run", .{ .@"Fs.Run" = .{ .done = 3 } }),
        entry(2, .@"Op.Copy", .@"Fs.Copy", .{ .@"Fs.Copy" = .{ .done = 5, .phase = "copying" } }),
        entry(3, .@"Op.Pick", .@"Fs.Pick", .{ .@"Fs.Pick" = .very_slow }), // another progress type
        entry(4, .@"Op.Plain", .@"Fs.Plain", .{ .@"Fs.Plain" = {} }), // an effect without a progress type
        entry(5, .@"Op.Copy", .@"Fs.Copy", null), // it reported nothing yet
        entry(6, .@"Op.Pick", null, null), // it waits for a call of its subject
    };
    const event = try abi.writeEvent(g, std.testing.allocator, .{ .shown = &shown }, sent_first);
    defer abi.releaseEvent(event);
    const c: *const h.t_event = @ptrCast(event);
    const running: [*]const h.t_running = c.shown.*.running;

    // A struct two effects report, read from either.
    const run: *const h.t_Gauge = h.t_progress_as_Gauge(&running[0]);
    try expectEqual(.{ 3, 0 }, .{ run.done, run.has_phase });
    const copy: *const h.t_Gauge = h.t_progress_as_Gauge(&running[1]);
    try expectEqual(5, copy.done);
    try expectEqualStrings("copying", std.mem.span(copy.phase));
    // The functions per effect read the same entries, each its own.
    try expectEqual(run, h.t_progress_Fs_Run(&running[0]));
    try expectEqual(copy, h.t_progress_Fs_Copy(&running[1]));
    try expect(h.t_progress_Fs_Run(&running[1]) == null and h.t_progress_Fs_Copy(&running[0]) == null);
    // An enum one effect reports, as its uint32_t, from the function per effect too.
    try expectEqual(@as(c_uint, h.T_Speed_very_slow), h.t_progress_as_Speed(&running[2]).*);
    try expectEqual(h.t_progress_as_Speed(&running[2]), h.t_progress_Fs_Pick(&running[2]));
    try expect(h.t_progress_as_Speed(&running[0]) == null and h.t_progress_as_Speed(&running[1]) == null);
    // None: another progress type, no progress type, no report, no effect, and no entry.
    try expect(h.t_progress_as_Gauge(&running[2]) == null);
    try expect(h.t_progress_as_Gauge(&running[3]) == null and h.t_progress_as_Speed(&running[3]) == null);
    try expect(h.t_progress_as_Gauge(&running[4]) == null);
    try expect(h.t_progress_as_Gauge(&running[5]) == null and h.t_progress_as_Speed(&running[5]) == null);
    try expect(h.t_progress_as_Gauge(null) == null and h.t_progress_as_Speed(null) == null);
    // A type no effect reports, and one that passes nothing, have no function.
    try expect(!@hasDecl(h, "t_progress_as_Path") and !@hasDecl(h, "t_progress_as_void"));
}

// ---- the header ----

fn expectSameLayout(comptime Zig: type, comptime C: type) !void {
    try expectEqual(@sizeOf(Zig), @sizeOf(C));
    try expectEqual(@alignOf(Zig), @alignOf(C));
    const fields = @typeInfo(Zig).@"struct".field_names;
    try expectEqual(fields.len, @typeInfo(C).@"struct".field_names.len);
    inline for (fields) |field| try expectEqual(@offsetOf(Zig, field), @offsetOf(C, field));
}

test "the header lays out every struct as Zig does" {
    comptime var declared = 0;
    inline for (comptime std.meta.declarations(types)) |name| {
        const T = @field(types, name);
        if (@TypeOf(T) != type) continue;
        // A tagged union is a C struct: its tag, and a pointer per case with a value.
        if (@typeInfo(T) != .@"struct" and @typeInfo(T) != .@"union") continue;
        // The header leaves out what no value of the ABI uses.
        if (@hasDecl(h, "t_" ++ name)) {
            try expectSameLayout(Held(T), @field(h, "t_" ++ name));
            declared += 1;
        }
    }
    // The settings are `t_settings`, whatever their Zig type is called.
    try expect(!@hasDecl(h, "t_Setup"));
    try expectSameLayout(Held(types.Setup), h.t_settings);
    try expectEqual(16, declared);
    try expectSameLayout(abi.Event, h.t_event);
    try expectSameLayout(abi.Shown, h.t_shown);
    try expectSameLayout(abi.Window, h.t_window);
    try expectSameLayout(abi.Run, h.t_run);
    try expectEqual(u64, h.t_window_id);
    try expectSameLayout(abi.Withheld, h.t_withheld);
    try expectSameLayout(abi.OpenView, h.t_open_view);
    try expectSameLayout(abi.Form, h.t_form);
    try expectSameLayout(abi.Effect, h.t_effect);
    try expectSameLayout(abi.Range, h.t_range);
    // An id and an enum are C enums as wide as the uint32_t the core writes.
    const ids = .{
        h.t_view_id,   h.t_op_id,   h.t_effect_id,      h.t_error_id, h.t_action_id,
        h.t_form_id,   h.t_list_id, h.t_Speed,          h.t_kind,     h.t_Shape_tag,
        h.t_reason_id, h.t_sender,  h.t_window_kind_id,
    };
    inline for (ids) |id| try expectEqual(4, @sizeOf(id));
    try expectSameLayout(abi.ErrorInfo, h.t_error_info);
    try expectSameLayout(abi.Running, h.t_running);
    try expectSameLayout(abi.Rejected, h.t_rejected);
    try expectSameLayout(abi.Answers, h.t_answers);
    try expectSameLayout(abi.Failed, h.t_failed);
    try expectSameLayout(abi.Outcome, h.t_outcome);
    try expectSameLayout(abi.OpError, h.t_op_error);
}

test "the header numbers actions, forms, notification kinds and lists as the machine does" {
    inline for (@typeInfo(g.Action).@"enum".field_names) |name|
        try expectEqual(@backingInt(@field(g.Action, name)), @field(h, "T_ACTION_" ++ name));
    try expectEqual(@backingInt(g.Action.pick), h.T_ACTION_pick);
    // A reason a message is refused with has the value of the library's enum.
    inline for (@typeInfo(uim.runtime.RejectedReason).@"enum".field_names) |name| {
        const constant = comptime blk: {
            var upper: [name.len]u8 = undefined;
            _ = std.ascii.upperString(&upper, name);
            break :blk "T_REJECTED_" ++ upper;
        };
        try expectEqual(@backingInt(@field(uim.runtime.RejectedReason, name)), @field(h, constant));
        // And a name for a log, the case's.
        try expectEqualStrings(name, std.mem.span(h.t_rejected_reason_name(@field(h, constant))));
    }
    try expect(h.t_rejected_reason_name(99) == null);
    try expectEqual(@backingInt(g.Form.Rename), h.T_FORM_Rename);
    try expectEqual(@backingInt(g.NotificationKind.moved), h.T_NOTIFICATION_moved);
    try expectEqual(@backingInt(g.NotificationKind.linked), h.T_NOTIFICATION_linked);
    try expectEqual(@backingInt(g.List.items), h.T_LIST_items);
    // A reason has one id among those of every condition, in their order, and a name for a log.
    try expectEqual(.{ 0, 1, 2 }, .{
        h.T_REASON_canCount_locked,
        h.T_REASON_canCount_empty,
        h.T_REASON_canCopy_locked,
    });
    try expectEqual(g.reasonId(g.reasonOf(.canCopy, .locked)), h.T_REASON_canCopy_locked);
    try expectEqualStrings("canCopy.locked", std.mem.span(h.t_reason_name(h.T_REASON_canCopy_locked)));
    try expectEqual(null, h.t_reason_name(3));
}

test "a shown event carries the actions withheld for a reason, each with its ids and its words" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    var core: Core = .{ .arena = arena_state.allocator(), .forms = .init(std.testing.allocator), .lock = .locked };
    defer core.forms.deinit();
    const rt = Rt.create(std.testing.allocator, .of(&core));
    defer rt.destroy();
    var ev = rt.start();
    var event: *const h.t_event = @ptrCast(try abi.writeEvent(g, std.testing.allocator, ev, sent_first));
    // In the order of the actions of Home: copy, then count, each for the lock, in its entry.
    var window: *const h.t_window = h.t_find_window(event, main);
    var shown: *const h.t_open_view = h.t_top(window);
    try expectEqual(2, shown.withheld_len);
    try expectEqual(@as(c_uint, h.T_ACTION_copy), shown.withheld[0].action_id);
    try expectEqual(@as(c_uint, h.T_REASON_canCopy_locked), shown.withheld[0].reason_id);
    try expectEqualStrings("Locked: nothing to copy", std.mem.span(shown.withheld[0].why));
    try expectEqual(@as(c_uint, h.T_ACTION_count), shown.withheld[1].action_id);
    try expectEqual(@as(c_uint, h.T_REASON_canCount_locked), shown.withheld[1].reason_id);
    try expectEqualStrings("Locked: nothing to count", std.mem.span(shown.withheld[1].why));
    for (shown.actions[0..shown.actions_len]) |action|
        try expect(action != h.T_ACTION_copy and action != h.T_ACTION_count);
    abi.releaseEvent(@ptrCast(event));

    core.lock = .empty;
    ev = rt.refresh();
    event = @ptrCast(try abi.writeEvent(g, std.testing.allocator, ev, sent_first));
    defer abi.releaseEvent(@ptrCast(event));
    window = h.t_find_window(event, main);
    shown = h.t_top(window);
    try expectEqual(1, shown.withheld_len);
    try expectEqual(@as(c_uint, h.T_REASON_canCount_empty), shown.withheld[0].reason_id);
    try expectEqualStrings("Empty: nothing to count", std.mem.span(shown.withheld[0].why));
}

test "the header has the machine's texts and the text of each case of an enum that has one" {
    // The same constants in Zig and in C.
    try expectEqualStrings(t.texts.pick, h.T_TEXT_pick);
    try expectEqualStrings(g.texts.tricky, h.T_TEXT_tricky);
    try expectEqualStrings("", h.T_TEXT_empty);
    // An escaped text is written so that C reads its bytes, UTF-8 too, and no trigraph.
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try uim.header.write(g, "t", &out.writer);
    try std.testing.expect(std.mem.indexOf(
        u8,
        out.written(),
        "#define T_TEXT_tricky \"\\\"Say \\\\what\\\"\\?\\?=\\n\\011next \\342\\200\\246 \\360\\237\\230\\200\"\n",
    ) != null);
    // An enum's text, and NULL for a value that is no case.
    try expectEqualStrings("Fast", std.mem.span(h.t_Speed_text(h.T_Speed_fast)));
    try expectEqualStrings(t.Speed.very_slow.text(), std.mem.span(h.t_Speed_text(h.T_Speed_very_slow)));
    try expectEqual(null, h.t_Speed_text(99));
    // An enum without a text has no function.
    try expect(!@hasDecl(h, "t_Pace_text"));
    // A union's text takes the tag.
    try expectEqualStrings("A group", std.mem.span(h.t_Shape_text(h.T_Shape_group)));
    try expectEqualStrings(t.Shape.text(.inverse), std.mem.span(h.t_Shape_text(h.T_Shape_inverse)));
    try expectEqual(null, h.t_Shape_text(99));
}

test "the header has every word of an enum and of a union, and no other function of theirs" {
    // A word is a public function that takes the case alone and returns a []const u8.
    try expectEqualStrings("Goes fast", std.mem.span(h.t_Speed_help(h.T_Speed_fast)));
    try expectEqualStrings(t.Speed.very_slow.help(), std.mem.span(h.t_Speed_help(h.T_Speed_very_slow)));
    try expectEqual(null, h.t_Speed_help(99));
    try expect(!@hasDecl(h, "t_Speed_times"));
    try expect(!@hasDecl(h, "t_Speed_rank"));
    // A union's words take the tag.
    try expectEqualStrings("Groups", std.mem.span(h.t_Shape_plural(h.T_Shape_group)));
    try expectEqual(null, h.t_Shape_plural(99));
    // The library and the header list the same words.
    const words = comptime uim.check.wordsOf(t.Speed);
    try expectEqual(2, words.len);
    try expectEqualStrings("text", words[0]);
    try expectEqualStrings("help", words[1]);
}

test "the header the build writes carries the doc comments of the machine's source" {
    const has = struct {
        fn has(part: []const u8) !void {
            if (std.mem.indexOf(u8, @embedFile("typed_h_text"), part) == null) {
                std.debug.print("the header lacks:\n{s}\n", .{part});
                return error.TestUnexpectedResult;
            }
        }
    }.has;
    // A struct, and a field, the comment above its flag.
    try has("/* How far an effect has come: what it reports progress with. */\nstruct t_Gauge {\n");
    try has("    /* A secret field: the header has it as the library's `t_Secret`. */\n" ++
        "    uint8_t has_password;\n");
    // A case of an enum, a word of it, and a union.
    try has("typedef enum t_Speed {\n    /* The fastest: a case's doc comment, which the header writes above " ++
        "its constant. */\n    T_Speed_fast = 0,\n");
    try has("struct. */\n/* One of the cases of `tag`.");
    try has("/* A second word of each case: the header has `t_Speed_help` beside `t_Speed_text`. */\n" ++
        "/* The help of a case of Speed");
    // A word of a form's field.
    try has("/* A second word of each field, which the header has as `t_Rename_placeholder`. */\n" ++
        "/* The placeholder of a field of the form Rename");
    // A comment that would end the C comment, open another or hold a trigraph, and an empty line.
    try has("    /* How many are done: a comment that holds * /, / * and ? ?= in the source,\n     *\n" ++
        "     * and an empty line, which the header writes so that the comment ends where it should. */\n" ++
        "    uint32_t done;\n");
    // The library's own types, from its source.
    try has("hands it what the log holds. */\nstruct t_Secret {\n");
    // A header written without docs has none.
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try uim.header.write(g, "t", &out.writer);
    try expect(std.mem.indexOf(u8, out.written(), "What keeps `count`") == null);
}

test "the header has the label of each field of a form that declares labels" {
    // The same labels in Zig and in C, and NULL for a value that is no field.
    try expectEqualStrings("New name", g.labelOf(.Rename, .name).?);
    try expectEqualStrings("New name", std.mem.span(h.t_Rename_label(h.T_Rename_name)));
    try expectEqualStrings(g.labelOf(.Rename, .keep).?, std.mem.span(h.t_Rename_label(h.T_Rename_keep)));
    try expectEqual(null, h.t_Rename_label(7));

    // Every other word of a field, by the same rule: a public function that takes the field alone
    // and returns a []const u8. A word other than the label may be empty.
    try expectEqualStrings("A name of letters", std.mem.span(h.t_Rename_placeholder(h.T_Rename_name)));
    try expectEqualStrings("", std.mem.span(h.t_Rename_placeholder(h.T_Rename_keep)));
    try expectEqual(null, h.t_Rename_placeholder(7));
    try expect(!@hasDecl(h, "t_Rename_repeated"));
    try expect(!@hasDecl(h, "t_Rename_rank"));
    // The library and the header list the same words, in the order the type declares them.
    const words = comptime uim.check.fieldWordsOf(t.RenameFields);
    try expectEqual(2, words.len);
    try expectEqualStrings("label", words[0]);
    try expectEqualStrings("placeholder", words[1]);

    // A form whose fields type declares no label has no labels, in Zig and in the header.
    const Plain = struct { name: ?[]const u8 = null };
    const Plain_M = uim.Compiled(.{
        .start = .to(.Home),
        .state = struct {},
        .forms = &.{.{ .name = .Plain, .type = Plain }},
        .views = &.{.{ .name = .Home, .kind = .main, .form = .Plain }},
    });
    try expectEqual(null, Plain_M.labelOf(.Plain, .name));
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try uim.header.write(Plain_M, "p", &out.writer);
    try expect(std.mem.indexOf(u8, out.written(), "p_Plain_error(") != null);
    try expect(std.mem.indexOf(u8, out.written(), "p_Plain_label") == null);
}

test "the header numbers the cases of a union as the machine does, and a case without a value has no field" {
    inline for (@typeInfo(t.Shape).@"union".field_names, 0..) |name, i| {
        try expectEqual(i, @field(h, "T_Shape_" ++ name));
        try expectEqual(i, @backingInt(@field(std.meta.Tag(t.Shape), name)));
    }
    try expect(!@hasField(h.t_Shape, "none"));
    try expectEqual([*c]const u8, @FieldType(h.t_Shape, "label"));
    try expectEqual([*c]const i64, @FieldType(h.t_Shape, "count"));
    try expectEqual([*c]const h.t_Shape, @FieldType(h.t_Shape, "inverse"));
    try expectEqual([*c]const h.t_Group, @FieldType(h.t_Shape, "group"));
    try expectEqual(h.t_Shape, @FieldType(h.t_Pick, "shape"));
    try expectEqual([*c]const h.t_Shape, @FieldType(h.t_Pick, "shapes"));
}

test "the header numbers views, operations, effects and enums as the machine does" {
    try expectEqual(@backingInt(g.View.Home), h.T_VIEW_Home);
    try expectEqual(@backingInt(g.View.Detail), h.T_VIEW_Detail);
    try expectEqual(@backingInt(g.View.Err), h.T_VIEW_Err);
    try expectEqual(@backingInt(g.Operation.@"Op.Pick"), h.T_OP_Op_Pick);
    try expectEqual(@backingInt(g.Operation.@"Op.Loose"), h.T_OP_Op_Loose);
    try expectEqual(@backingInt(g.Operation.@"Op.Plain"), h.T_OP_Op_Plain);
    try expectEqual(@backingInt(g.Operation.@"Op.Run"), h.T_OP_Op_Run);
    inline for (@typeInfo(g.Effect).@"enum".field_names) |name| {
        const constant = comptime blk: {
            var c: [name.len]u8 = name[0..name.len].*;
            for (&c) |*ch| if (ch.* == '.') {
                ch.* = '_';
            };
            break :blk "T_EFFECT_" ++ c;
        };
        try expectEqual(@backingInt(@field(g.Effect, name)), @field(h, constant));
    }
    // An effect is named by the functions that read and resolve it; an operation has none.
    try expect(@hasDecl(h, "t_effect_Fs_Pick") and @hasDecl(h, "t_resolve_Fs_Pick"));
    try expect(@hasDecl(h, "t_resolve_Fs_Plain") and !@hasDecl(h, "t_effect_Fs_Plain")); // no request type
    try expect(!@hasDecl(h, "t_effect_Op_Pick") and !@hasDecl(h, "t_resolve_Op_Pick"));
    try expectEqualStrings("Fs.Loose", std.mem.span(h.t_effect_name(h.T_EFFECT_Fs_Loose)));
    try expect(h.t_effect_name(99) == null);
    try expectEqual(@backingInt(t.Speed.very_slow), h.T_Speed_very_slow);
    try expectEqual(@backingInt(t.Pace.slow), h.T_Pace_slow);
    try expectEqual(@backingInt(t.Oddity.odder), h.T_Oddity_odder);
    try expectEqual(@backingInt(abi.EventType.failed), h.T_EVENT_FAILED);
    try expectEqual(@backingInt(abi.Kind.menu), h.T_KIND_MENU);
    try expectEqual(@backingInt(uim.runtime.Failed.Reason.no_error_route), h.T_FAILED_NO_ERROR_ROUTE);
    try expectEqual(@backingInt(abi.Mode.concurrent), h.T_MODE_CONCURRENT);
    try expectEqual(@backingInt(g.Error.@"Pick.Conflict"), h.T_ERROR_Pick_Conflict);
    try expectEqual(@backingInt(g.Error.Internal), h.T_ERROR_Internal);
    try expectEqualStrings("Pick.Odd", std.mem.span(h.t_error_name(h.T_ERROR_Pick_Odd)));
    // The names of the ids, for logging.
    try expectEqualStrings("Detail", std.mem.span(h.t_view_name(h.T_VIEW_Detail)));
    try expectEqualStrings("Op.Loose", std.mem.span(h.t_op_name(h.T_OP_Op_Loose)));
    try expectEqualStrings("pick", std.mem.span(h.t_action_name(h.T_ACTION_pick)));
    try expectEqualStrings("Rename", std.mem.span(h.t_form_name(h.T_FORM_Rename)));
    try expectEqualStrings("linked", std.mem.span(h.t_notification_name(h.T_NOTIFICATION_linked)));
    try expectEqualStrings("items", std.mem.span(h.t_list_name(h.T_LIST_items)));
    try expect(h.t_view_name(99) == null);
    try expectEqualStrings("Refresh", std.mem.span(h.t_task_name(h.T_TASK_Refresh)));
    try expectEqualStrings("Tick", std.mem.span(h.t_source_name(h.T_SOURCE_Tick)));
    try expectEqual(@backingInt(g.Source.Tick), h.T_SOURCE_Tick);
    try expect(h.t_source_name(2) == null);
    // A kind a source posts has a function that posts it for a run, and none that notifies it.
    try expect(@hasDecl(h, "t_post_changed") and !@hasDecl(h, "t_notify_changed"));
    try expect(@hasDecl(h, "t_notify_moved") and !@hasDecl(h, "t_post_moved"));
    try expect(@hasDecl(h, "t_post_task_Refresh") and @hasDecl(h, "t_run_Watch") and @hasDecl(h, "t_run_Tick"));
    try expectEqual(@backingInt(abi.MessageKind.end_run), h.T_MESSAGE_END_RUN);
    try expectEqual(@backingInt(abi.Sender.shell), h.T_SENDER_SHELL);
    try expectEqual(@backingInt(abi.Sender.executor), h.T_SENDER_EXECUTOR);
    try expectEqual(@backingInt(abi.Sender.runner), h.T_SENDER_RUNNER);
    try expectEqual(@backingInt(uim.runtime.RejectedReason.wrong_source), h.T_REJECTED_WRONG_SOURCE);
    try expectEqual(.{ 0, 1, 2 }, .{ h.T_Rename_name, h.T_Rename_keep, h.T_Rename_password });
    // A secret field of a form is the library's struct of its text, and is edited by it.
    try expectEqual([*c]const u8, @FieldType(h.t_Secret, "text"));
    try expectEqual(h.t_Secret, @FieldType(h.t_RenameFields, "password"));
    try expectEqual(u8, @FieldType(h.t_RenameFields, "has_password"));
    try expectEqual([*c]const h.t_Secret, @typeInfo(@TypeOf(h.t_edit_Rename_password)).@"fn".param_types[3].?);
    inline for (abi.function_names) |name| try expect(@hasDecl(h, "t_" ++ name));
}

// ---- a session through the header ----

/// The app core: an operation requests what its action was sent with, and
/// the view model is the last outcome, as JSON text.
const Core = struct {
    arena: Allocator,
    last: ?[]const u8 = null,
    /// The fields of the form Rename while its view is open, as the edits left them.
    forms: uim.FormStore(g),
    /// What keeps `count` and `copy` from being offered.
    lock: t.Lock = .open,

    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) t.State {
        return .{ .lock = c.lock };
    }

    /// Why `count` or `copy` is withheld, in the words of each.
    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime condition: g.Condition,
        _: g.WindowRef,
        reason: g.ReasonOf(condition),
        action: g.Action,
    ) []const u8 {
        return switch (condition) {
            .canCount => switch (reason) {
                .locked => "Locked: nothing to count",
                .empty => "Empty: nothing to count",
            },
            .canCopy => switch (reason) {
                .locked => if (action == .copy) "Locked: nothing to copy" else "Locked",
            },
        };
    }

    /// Keeps `x` as text, or nothing for a value without a type.
    fn keep(c: *Core, x: anytype) void {
        c.last = if (@TypeOf(x) == void) null else uim.must(text(c.arena, x));
    }

    pub fn prepare(_: *const Core, _: Allocator, comptime op: g.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        // The fields of the action's payload, by name.
        var fields: g.Context = .{};
        uim.typed.merge(&fields, call.action);
        return .{ .request = uim.typed.pick(g.OpRequestOf(op), fields).? };
    }

    /// Asks for the effects of the operation in their order, and keeps the
    /// result of the last, or the data of an error, which fails the operation.
    pub fn step(c: *Core, _: Allocator, comptime op: g.Operation, call: Rt.StepCall(op), last: ?g.Last(op)) g.Next(op) {
        const effects = comptime uim.compile.tagNames(g.EffectOf(op));
        const l = last orelse return ask(op, call, effects[0]);
        switch (l) {
            inline else => |ended, effect| {
                const at = comptime uim.compile.indexOf(effects, @tagName(effect)).?;
                switch (ended) {
                    .result => |result| {
                        if (at + 1 < effects.len) return ask(op, call, effects[at + 1]);
                        c.keep(result);
                        return .done;
                    },
                    .failure => |err| {
                        c.keepError(err);
                        return .{ .fail = err };
                    },
                }
            },
        }
    }

    /// The step of `op` that asks for the effect `name`, with the request of the call if the
    /// effect takes one.
    fn ask(comptime op: g.Operation, call: Rt.StepCall(op), comptime name: []const u8) g.Next(op) {
        const R = g.RequestOf(@field(g.Effect, name));
        return @unionInit(g.Next(op), name, if (R == void) {} else call.request);
    }

    fn keepError(c: *Core, err: Rt.OpError) void {
        if (err.data) |data| switch (data) {
            inline else => |of_error| c.keep(of_error),
        } else c.last = null;
    }

    pub fn applyError(c: *Core, comptime op: g.Operation, _: Rt.Call(op), err: Rt.OpError) void {
        c.keepError(err);
    }

    /// Op.Pick acts on a path; the other operations have no subject.
    pub fn subject(_: *const Core, _: Allocator, comptime op: g.Operation, _: Rt.Call(op)) g.Subject {
        return .{ .path = "here" };
    }

    /// What a call is doing: its operation, what it acts on if it has a subject, and its step.
    pub fn doing(_: *const Core, a: Allocator, comptime op: g.Operation, call: Rt.Call(op)) []const u8 {
        const step_name = if (call.step) |s| @tagName(std.meta.activeTag(s)) else "waiting";
        const subject_of = call.subject orelse return uim.must(a.print("doing {t}, {s}", .{ op, step_name }));
        return uim.must(a.print("doing {t} for {s}, {s}", .{ op, subject_of.path, step_name }));
    }

    pub fn viewModel(
        c: *const Core,
        _: Allocator,
        comptime view: g.View,
        _: g.WindowRef,
        _: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
        _: []const Rt.Running,
    ) g.ViewModelOf(view) {
        return .{ .last = c.last };
    }

    /// The items `item<n>` from `offset` on, each with the tag `t`.
    pub fn slice(
        _: *const Core,
        a: Allocator,
        comptime view: g.View,
        comptime list: g.List,
        _: g.WindowRef,
        _: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
        offset: usize,
        limit: usize,
    ) ?[]const g.ItemOf(list) {
        const items = uim.must(a.alloc(g.ItemOf(list), limit));
        for (items, offset..) |*item, number| item.* = .{
            .name = uim.must(a.print("item{d}", .{number})),
            .tags = &.{"t"},
            .size = if (number % 2 == 0) @intCast(number) else null,
        };
        return items;
    }

    pub fn onExternal(c: *Core, comptime kind: g.NotificationKind, _: ?g.WindowRef, data: g.NotificationOf(kind)) void {
        c.keep(data);
    }

    /// One folder, and an interval of a minute: the shell runs both.
    pub fn sources(
        _: *const Core,
        _: Allocator,
        comptime source: g.Source,
        _: ?g.WindowRef,
    ) g.SourceRequestsOf(source) {
        return switch (source) {
            .Watch => .{ .path = "a" },
            .Tick => .{ .milliseconds = 60_000 },
        };
    }

    pub fn onSourceEnded(
        c: *Core,
        comptime source: g.Source,
        _: ?g.WindowRef,
        _: g.SourceRequestOf(source),
        err: ?Rt.OpError,
    ) void {
        c.last = uim.must(c.arena.dupe(u8, if (err) |e| @tagName(e.name) else "ended"));
    }

    pub fn edit(c: *Core, comptime form: g.Form, _: g.WindowRef, fields: g.FieldsOf(form)) void {
        c.keep(fields);
        c.forms.edit(form, fields);
    }

    pub fn onOpen(
        c: *Core,
        comptime view: g.View,
        _: g.WindowRef,
        params: g.ViewParamsOf(view),
        _: g.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Core, comptime view: g.View, _: g.WindowRef, _: g.ViewParamsOf(view)) void {
        if (view == .Detail) c.forms.close(.Rename);
    }

    /// A name is required; keeping it gets a hint.
    pub fn validate(c: *const Core, _: Allocator, comptime form: g.Form, _: g.WindowRef) Rt.Checked(form) {
        const rename = c.forms.get(form).?; // asked for the form of the top view, which is open
        const blank = rename.name == null or rename.name.?.len == 0;
        return .{
            .fields = rename,
            .errors = .{ .name = if (blank) "Required" else null },
            .hints = .{ .keep = if (rename.keep orelse false) "It stays" else null },
        };
    }
};

/// Runs `Fs.Run`: it reports how far it has come, once, and its result is the request it was handed.
const Echo = struct {
    pub fn run(_: *Echo, job: *Host.Job, request: t.Pick) !t.Pick {
        job.progress(.{ .@"Fs.Run" = .{ .done = 1, .phase = "echoing" } });
        return request;
    }
};

const Project = struct {
    arena: std.heap.ArenaAllocator,
    core: Core,
    echo: Echo,
    table: [1]Host.Route,

    pub const machine = g;

    pub fn allocator() Allocator {
        return std.testing.allocator;
    }

    pub fn create(gpa: Allocator, io: Io, settings: g.Settings) !*Project {
        const p = try gpa.create(Project);
        p.arena = .init(gpa);
        // What the shell created the core with, copied: the settings are valid during `create` only.
        created_with = .{
            .label = try p.arena.allocator().dupe(u8, settings.label),
            .limit = settings.limit,
            .child_sees = try childSees(p.arena.allocator(), io),
        };
        p.core = .{ .arena = p.arena.allocator(), .forms = .init(gpa) };
        p.echo = .{};
        p.table = .{.{ .effect = .@"Fs.Run", .executor = .of(.@"Fs.Run", &p.echo) }};
        return p;
    }

    pub fn destroy(p: *Project) void {
        const gpa = p.arena.child_allocator;
        p.core.forms.deinit();
        p.arena.deinit();
        gpa.destroy(p);
    }

    pub fn app(p: *Project) Rt.App {
        return .of(&p.core);
    }

    pub fn routes(p: *Project) []const Host.Route {
        return &p.table;
    }
};

/// What the last project was created with.
var created_with: ?struct { label: []const u8, limit: ?u32, child_sees: ?[]const u8 } = null;

/// What `env` prints when the core's `Io` starts it without an `environ_map`:
/// the variables the `Io` holds. Null where there is no `/usr/bin/env`.
fn childSees(arena: Allocator, io: Io) !?[]const u8 {
    if (builtin.os.tag == .windows) return null;
    const ran = std.process.run(arena, io, .{ .argv = &.{"/usr/bin/env"} }) catch |e| switch (e) {
        error.FileNotFound => return null,
        else => return e,
    };
    return ran.stdout;
}

comptime {
    abi.exportAll(Project, "t");
}

/// What the callbacks were handed, as lines of text, for the test thread.
const Log = struct {
    gpa: Allocator,
    lines: recording.Recorder(recording.Lines),
    /// The id of the call of the last effect, and the step of that call it is: written with its
    /// line, under the lock of `lines`.
    request: u64 = 0,
    step: u32 = 0,

    fn init(gpa: Allocator, io: Io) Log {
        return .{ .gpa = gpa, .lines = .{ .io = io, .seen = .{} } };
    }

    fn deinit(log: *Log) void {
        log.lines.seen.deinit(log.gpa);
        log.* = undefined;
    }

    fn add(log: *Log, out: *Io.Writer.Allocating, effect: ?*const h.t_effect) void {
        const line = out.toOwnedSlice() catch @panic("out of memory");
        log.lines.lock().add(log.gpa, line);
        if (effect) |e| {
            log.request = e.request_id;
            log.step = e.step;
        }
        log.lines.unlock();
    }

    /// How many lines `next` has not returned yet.
    fn pending(log: *Log) usize {
        defer log.lines.unlock();
        return log.lines.lock().pending();
    }

    /// The next line, once the callbacks have written it.
    fn next(log: *Log) ![]const u8 {
        return log.lines.wait({}, recording.Lines.next);
    }

    fn onEvent(ctx: ?*anyopaque, event: [*c]const h.t_event) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        // The event is the shell's: it is read here and given back.
        defer h.t_release_event(event);
        var out: Io.Writer.Allocating = .init(log.gpa);
        describeEvent(&out.writer, event) catch @panic("out of memory");
        log.add(&out, null);
    }

    /// A run of a source of the shell's: `run <Source> on|off <id>`, and the path of a folder.
    fn onRun(ctx: ?*anyopaque, run: [*c]const h.t_run) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        defer h.t_release_run(run);
        var out: Io.Writer.Allocating = .init(log.gpa);
        const r: *const h.t_run = run;
        out.writer.print("run {s} {s} {d}", .{
            h.t_source_name(r.source_id),
            if (r.on != 0) "on" else "off",
            r.run_id,
        }) catch @panic("out of memory");
        if (@as(?*const h.t_Path, h.t_run_Watch(run))) |folder| {
            out.writer.print(" path={s}", .{folder.path}) catch @panic("out of memory");
        }
        if (@as(?*const h.t_Every, h.t_run_Tick(run))) |every| {
            out.writer.print(" every={d}", .{every.milliseconds}) catch @panic("out of memory");
        }
        log.add(&out, null);
    }

    fn onEffect(ctx: ?*anyopaque, effect: [*c]const h.t_effect) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        defer h.t_release_effect(effect);
        var out: Io.Writer.Allocating = .init(log.gpa);
        const w = &out.writer;
        (blk: {
            w.print("effect {s} subject=", .{h.t_effect_name(effect.*.effect_id)}) catch |e| break :blk e;
            if (@as(?*const h.t_Path, h.t_effect_subject(effect))) |path| {
                w.print("(path={s}) ", .{path.path}) catch |e| break :blk e;
            } else w.writeAll("NULL ") catch |e| break :blk e;
            // The typed functions read the payload of their effect, and nothing for another.
            if (@as(?*const h.t_Pick, h.t_effect_Fs_Pick(effect))) |pick| {
                describePick(w, pick) catch |e| break :blk e;
            } else if (@as(?*const h.t_Loose, h.t_effect_Fs_Loose(effect))) |loose| {
                w.print("value={s}", .{loose.value}) catch |e| break :blk e;
                if (loose.has_labels != 0) for (loose.labels[0..loose.labels_len]) |label| {
                    w.print(" {s}:{s}", .{ label.key, label.value }) catch |e| break :blk e;
                };
            } else if (effect.*.effect_id == h.T_EFFECT_Fs_Plain or effect.*.effect_id == h.T_EFFECT_Fs_Draw or
                effect.*.effect_id == h.T_EFFECT_Fs_Copy)
            {
                w.writeAll(if (effect.*.payload == null) "NULL" else "?") catch |e| break :blk e;
            } else @panic("an effect the machine doesn't have");
        }) catch @panic("out of memory");
        log.add(&out, effect);
    }

    /// A shell effect to stop: `stop <request id> <step>`.
    fn onEffectStop(ctx: ?*anyopaque, request_id: u64, step: u32) callconv(.c) void {
        const log: *Log = @ptrCast(@alignCast(ctx.?));
        var out: Io.Writer.Allocating = .init(log.gpa);
        out.writer.print("stop {d} {d}", .{ request_id, step }) catch @panic("out of memory");
        log.add(&out, null);
    }
};

fn describeEvent(w: *Io.Writer, event: *const h.t_event) Io.Writer.Error!void {
    switch (event.type) {
        h.T_EVENT_SHOWN => {
            // The machine names no windows: the event holds the one window, which the start opened.
            const shown: *const h.t_window = h.t_find_window(event, main);
            const top: *const h.t_open_view = h.t_top(shown);
            try w.print("shown {s} revision={d} blocking=", .{ h.t_view_name(top.view_id), shown.revision });
            // The blocking request of the window, and what the app core says it is doing.
            if (@as(?*const h.t_running, h.t_blocking(event, shown.id))) |r| {
                try w.print("{s}({s})", .{ h.t_op_name(r.op), r.doing });
                // Its progress, read as the struct of its type, whichever effect reports it.
                if (@as(?*const h.t_Gauge, h.t_progress_as_Gauge(r))) |gauge| {
                    const phase = if (gauge.has_phase != 0) std.mem.span(gauge.phase) else "-";
                    try w.print("[{d} {s}]", .{ gauge.done, phase });
                }
                if (@as(?*const h.t_Speed, h.t_progress_as_Speed(r))) |speed| try w.print("[speed {d}]", .{speed.*});
            } else try w.writeAll("-");
            try w.writeAll(" params=");
            if (@as(?*const h.t_Path, h.t_params_Detail(shown))) |params| {
                try w.print("(path={s})", .{params.path});
            } else try w.writeAll(if (top.params == null) "NULL" else "?");
            if (shown.@"error") |e| try w.print(" error={s}:{s}", .{ h.t_error_name(e.*.error_id), e.*.cause });
            // The view model by its type, which names no view: every view the session opens has a Model.
            const model: *const h.t_Model = h.t_shown_as_Model(shown) orelse @panic("a view without a Model");
            try w.print(" model={s}", .{if (model.has_last != 0) std.mem.span(model.last) else "null"});
            if (@as(?*const h.t_form, top.form)) |form| {
                const fields: *const h.t_RenameFields = h.t_form_Rename(shown) orelse @panic("not the form Rename");
                try w.print(" form={s} valid={d} edits={d} name={s} keep={d}", .{
                    h.t_form_name(form.form_id),
                    form.valid,
                    form.edits,
                    if (fields.has_name != 0) std.mem.span(fields.name) else "-",
                    fields.keep,
                });
                for (0..form.fields_len) |i| {
                    if (form.errors[i] != null) try w.print(" error[{d}]={s}", .{ i, form.errors[i] });
                    if (form.hints[i] != null) try w.print(" hint[{d}]={s}", .{ i, form.hints[i] });
                }
            }
        },
        h.T_EVENT_REJECTED => {
            const r = event.rejected.*;
            // The message it refuses is the one the event answers.
            const m = event.answers;
            const known = m.has_id != 0;
            try w.writeAll("rejected ");
            switch (m.message) {
                h.T_MESSAGE_SEND => if (known)
                    try w.print("{s}", .{h.t_action_name(@intCast(m.id))})
                else
                    try w.writeAll("send"),
                h.T_MESSAGE_EDIT => if (known)
                    try w.print("edit:{s}", .{h.t_form_name(@intCast(m.id))})
                else
                    try w.writeAll("edit"),
                h.T_MESSAGE_NOTIFY => if (known)
                    try w.print("notify:{s}", .{h.t_notification_name(@intCast(m.id))})
                else
                    try w.writeAll("notify"),
                h.T_MESSAGE_PROGRESS => try w.print("progress:{d}", .{m.id}),
                h.T_MESSAGE_POST => try w.print("post:{d}", .{m.id}),
                else => try w.print("message {d}", .{m.message}),
            }
            const reason: uim.runtime.RejectedReason = @fromBackingInt(r.reason);
            try w.print(": {t}: {s}", .{ reason, r.detail });
        },
        h.T_EVENT_FINISHED => try w.writeAll("finished"),
        h.T_EVENT_FAILED => try w.print("failed {d}: {s}", .{ event.failed.*.reason, event.failed.*.cause }),
        else => @panic("an event the ABI doesn't have"),
    }
}

fn describePick(w: *Io.Writer, pick: *const h.t_Pick) Io.Writer.Error!void {
    try w.print("count={d}", .{pick.count});
    if (pick.has_ratio != 0) try w.print(" ratio={d}", .{pick.ratio});
    if (pick.has_flag != 0) try w.print(" flag={d}", .{pick.flag});
    if (pick.has_mode != 0) try w.print(" mode={d}", .{pick.mode});
    if (pick.has_note != 0) try w.print(" note={s}", .{pick.note});
    if (pick.has_items != 0) {
        try w.writeAll(" items=");
        for (0..pick.items_len) |i| {
            const item = pick.items[i];
            try w.print("[{s}", .{item.name});
            for (0..item.tags_len) |tag| try w.print(" #{s}", .{item.tags[tag]});
            if (item.has_size != 0) try w.print(" size={d}", .{item.size});
            try w.writeAll("]");
        }
    }
    if (pick.has_where != 0) {
        try w.print(" where={d}", .{pick.where.x});
        if (pick.where.has_label != 0) try w.print(",{s}", .{pick.where.label});
    }
    if (pick.has_sizes != 0) {
        try w.writeAll(" sizes=");
        for (0..pick.sizes_len) |i| try w.print("{d},", .{pick.sizes[i]});
    }
    if (pick.has_modes != 0) {
        try w.writeAll(" modes=");
        for (0..pick.modes_len) |i| try w.print("{d},", .{pick.modes[i]});
    }
    if (pick.has_shape != 0) {
        try w.writeAll(" shape=");
        try describeShape(w, &pick.shape);
    }
    if (pick.has_shapes != 0) {
        try w.writeAll(" shapes=");
        for (0..pick.shapes_len) |i| {
            try describeShape(w, &pick.shapes[i]);
            try w.writeAll(",");
        }
    }
}

/// A union as a shell reads it: the field of the case its tag names, which is not NULL.
fn describeShape(w: *Io.Writer, of: [*c]const h.t_Shape) Io.Writer.Error!void {
    const shape: *const h.t_Shape = of;
    try w.print("{s}", .{h.t_Shape_text(shape.tag)});
    switch (shape.tag) {
        h.T_Shape_none => {},
        h.T_Shape_label => try w.print(":{s}", .{shape.label}),
        h.T_Shape_count => try w.print(":{d}", .{shape.count.*}),
        h.T_Shape_speed => try w.print(":{s}", .{h.t_Speed_text(shape.speed.*)}),
        h.T_Shape_at => try w.print(":{d}", .{shape.at.*.x}),
        h.T_Shape_inverse => {
            try w.writeAll("(");
            try describeShape(w, shape.inverse);
            try w.writeAll(")");
        },
        h.T_Shape_group => {
            try w.writeAll("[");
            for (0..shape.group.*.shapes_len) |i| {
                if (i != 0) try w.writeAll(",");
                try describeShape(w, &shape.group.*.shapes[i]);
            }
            try w.writeAll("]");
        },
        else => @panic("a case Shape doesn't have"),
    }
}

test "a session through the C header: structs in, structs out" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "first", .has_limit = 1, .limit = 7 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    // The settings reach the project.
    try expectEqualStrings("first", created_with.?.label);
    try expectEqual(7, created_with.?.limit);
    // The core's `Io` holds no environment: a child it starts sees none.
    if (created_with.?.child_sees) |seen| try expectEqualStrings("", seen);

    // The start is the first message; a typed function returns the number of its message too.
    try expectEqual(1, h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log));
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    // A payload as a struct becomes the params of the view, as a struct. It
    // is copied before the call returns.
    const path = try gpa.dupeSentinel(u8, "docs/a b.md", 0);
    var open: h.t_Path = .{ .path = path.ptr };
    try expectEqual(2, h.t_send_open(core, main, 1, &open));
    @memset(path, 'x');
    gpa.free(path);
    open.path = null;
    try expectEqualStrings(
        "shown Detail revision=2 blocking=- params=(path=docs/a b.md) model=null " ++
            "form=Rename valid=0 edits=0 name=- keep=0 error[0]=Required",
        try log.next(),
    );

    // An action of this view with a payload of its own.
    _ = h.t_send_confirm(core, main, 2, &h.t_Sure{ .sure = 1 });
    try expectEqualStrings("shown Home revision=3 blocking=- params=NULL model=null", try log.next());

    // Every kind of field, on its way to the shell as the payload of an effect.
    const tags = [_][*c]const u8{ "x", "y" };
    const items = [_]h.t_Item{
        .{ .name = "a", .tags = &tags, .tags_len = 2, .has_size = 1, .size = 7 },
        .{ .name = "b", .tags = null, .tags_len = 0, .has_size = 0, .size = 0 },
    };
    const sizes = [_]i16{ 1, -2 };
    const modes = [_]h.t_Letter{ h.T_Letter_b, h.T_Letter_a };
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 3;
    pick.has_ratio = 1;
    pick.ratio = 0.5;
    pick.has_flag = 1;
    pick.flag = 1;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_very_slow;
    pick.has_note = 1;
    pick.note = "hi";
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    pick.has_where = 1;
    pick.where = .{ .x = 4, .has_label = 1, .label = "here" };
    pick.has_sizes = 1;
    pick.sizes = &sizes;
    pick.sizes_len = sizes.len;
    pick.has_modes = 1;
    pick.modes = &modes;
    pick.modes_len = modes.len;
    _ = h.t_send_pick(core, main, 3, &pick);
    try expectEqualStrings(
        "effect Fs.Pick subject=(path=here) count=3 ratio=0.5 flag=1 mode=2 note=hi items=[a #x #y size=7][b] " ++
            "where=4,here sizes=1,-2, modes=1,0,",
        try log.next(),
    );
    try expectEqualStrings(
        "shown Home revision=3 blocking=Op.Pick(doing Op.Pick for here, Fs.Pick) params=NULL model=null",
        try log.next(),
    );

    // The result as a struct.
    const found = [_]h.t_Item{.{ .name = "c", .tags = &tags, .tags_len = 1, .has_size = 0, .size = 0 }};
    const result: h.t_Found = .{
        .items = &found,
        .items_len = 1,
        .total = 12,
        .has_mode = 1,
        .mode = h.T_Pace_slow,
    };
    _ = h.t_resolve_Fs_Pick(core, log.request, log.step, &result);
    try expectEqualStrings(
        "shown Home revision=3 blocking=- params=NULL " ++
            "model={\"items\":[{\"name\":\"c\",\"tags\":[\"x\"]}],\"total\":12,\"mode\":\"slow\"}",
        try log.next(),
    );

    // What a struct can hold but its type can't refuses the message.
    const nameless = [_]h.t_Item{.{ .name = null, .tags = null, .tags_len = 0, .has_size = 0, .size = 0 }};
    pick.items = &nameless;
    pick.items_len = nameless.len;
    _ = h.t_send(core, main, 3, h.T_ACTION_pick, &pick);
    try expectEqualStrings("rejected pick: unreadable: Item.name is NULL", try log.next());
    pick.items = &items;
    pick.items_len = items.len;
    pick.count = 1;
    pick.mode = 3;
    _ = h.t_send(core, main, 3, h.T_ACTION_pick, &pick);
    try expectEqualStrings("rejected pick: unreadable: Pick.mode is not a case of Speed", try log.next());
    _ = h.t_send(core, main, 3, h.T_ACTION_open, null);
    try expectEqualStrings("rejected open: unreadable: the payload is NULL", try log.next());
    // The action alone says what the payload points to; the runtime refuses it where the view has no such action.
    _ = h.t_send(core, main, 3, h.T_ACTION_confirm, &h.t_Sure{ .sure = 1 });
    try expectEqualStrings("rejected confirm: no_such_action: Home has no action confirm", try log.next());
    _ = h.t_send(core, main, 3, 99, &pick);
    try expectEqualStrings("rejected send: unreadable: the machine has no such action", try log.next());

    // A result that can't be read fails the effect; an error is routed.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    _ = h.t_send(core, main, 3, h.T_ACTION_pick, &pick);
    try expectEqualStrings("effect Fs.Pick subject=(path=here) count=1", try log.next());
    _ = try log.next();
    _ = h.t_resolve(core, log.request, log.step, h.T_EFFECT_Fs_Pick, &h.t_outcome{ .@"error" = null, .result = null });
    try expectEqualStrings(
        "shown Err revision=4 blocking=- params=NULL error=Internal:the Found is NULL model=null",
        try log.next(),
    );
    _ = h.t_send(core, main, 4, h.T_ACTION_close, null);
    _ = try log.next();
    _ = h.t_send(core, main, 5, h.T_ACTION_pick, &pick);
    _ = try log.next();
    _ = try log.next();
    const failure: h.t_op_error = .{ .error_id = h.T_ERROR_Pick_Failed, .cause = "no luck", .data = null };
    const with_failure: h.t_outcome = .{ .@"error" = &failure, .result = null };
    _ = h.t_resolve(core, log.request, log.step, h.T_EFFECT_Fs_Pick, &with_failure);
    try expectEqualStrings(
        "shown Err revision=6 blocking=- params=NULL error=Pick.Failed:no luck model=null",
        try log.next(),
    );
    _ = h.t_send(core, main, 6, h.T_ACTION_close, null);
    _ = try log.next();

    // A call of two steps: each is an effect of its own under the id of the call. Then a map, and a
    // result that holds itself.
    const labels = [_]h.t_Label{ .{ .key = "a", .value = "1" }, .{ .key = "b", .value = "2" } };
    const loose: h.t_Loose = .{ .value = "thing", .has_labels = 1, .labels = &labels, .labels_len = labels.len };
    _ = h.t_send_loose(core, main, 7, &loose);
    try expectEqualStrings("effect Fs.Plain subject=NULL NULL", try log.next());
    try expectEqualStrings(
        "shown Home revision=7 blocking=Op.Loose(doing Op.Loose, Fs.Plain) params=NULL model=null",
        try log.next(),
    );
    const call = log.request;
    try expectEqual(1, log.step);
    _ = h.t_resolve_Fs_Plain(core, call, log.step);
    try expectEqualStrings("effect Fs.Loose subject=NULL value=thing a:1 b:2", try log.next());
    try expectEqualStrings(
        "shown Home revision=7 blocking=Op.Loose(doing Op.Loose, Fs.Loose) params=NULL model=null",
        try log.next(),
    );
    // The next effect is the call's second step.
    try expectEqual(.{ call, @as(u32, 2) }, .{ log.request, log.step });
    // The first step resolved again, as a shell that resolves twice does: dropped, without an event.
    _ = h.t_resolve_Fs_Plain(core, call, 1);
    // A step the call has not reached is the shell's bug.
    _ = h.t_resolve_Fs_Plain(core, call, 3);
    const unreached = try gpa.print(
        "rejected message {d}: unknown_request: the call has not reached step 3: it is at step 2",
        .{h.T_MESSAGE_RESOLVE},
    );
    defer gpa.free(unreached);
    try expectEqualStrings(unreached, try log.next());
    const leaves = [_]h.t_Tree{std.mem.zeroes(h.t_Tree)};
    const tree: h.t_Tree = .{ .has_children = 1, .children = &leaves, .children_len = leaves.len };
    _ = h.t_resolve_Fs_Loose(core, log.request, log.step, &tree);
    try expectEqualStrings("shown Home revision=7 blocking=- params=NULL model={\"children\":[{}]}", try log.next());

    // No type: nothing to send, and nothing to resolve with.
    _ = h.t_send_plain(core, main, 7);
    try expectEqualStrings("effect Fs.Plain subject=NULL NULL", try log.next());
    _ = try log.next();
    _ = h.t_resolve_Fs_Plain(core, log.request, log.step);
    try expectEqualStrings("shown Home revision=7 blocking=- params=NULL model=null", try log.next());

    // A payload as a struct, for an operation an executor runs: the executor
    // gets it as its Zig struct, and no effect reaches the shell.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 2;
    pick.has_mode = 1;
    pick.mode = h.T_Speed_slow;
    pick.has_note = 1;
    pick.note = "run";
    pick.has_items = 1;
    pick.items = &items;
    pick.items_len = items.len;
    pick.has_where = 1;
    pick.where = .{ .x = -1, .has_label = 0, .label = null };
    pick.has_modes = 1;
    pick.modes = &modes;
    pick.modes_len = modes.len;
    _ = h.t_send_run(core, main, 7, &pick);
    try expectEqualStrings(
        "shown Home revision=7 blocking=Op.Run(doing Op.Run, Fs.Run) params=NULL model=null",
        try log.next(),
    );
    // The progress the executor reports comes with the call's entry in the event.
    try expectEqualStrings(
        "shown Home revision=7 blocking=Op.Run(doing Op.Run, Fs.Run)[1 echoing] params=NULL model=null",
        try log.next(),
    );
    try expectEqualStrings(
        "shown Home revision=7 blocking=- params=NULL model={\"count\":2,\"mode\":\"slow\",\"note\":\"run\"," ++
            "\"items\":[{\"name\":\"a\",\"tags\":[\"x\",\"y\"],\"size\":7},{\"name\":\"b\",\"tags\":[]}]," ++
            "\"where\":{\"x\":-1},\"modes\":[\"b\",\"a\"]}",
        try log.next(),
    );
    // It is read before the executor runs.
    pick.has_items = 1;
    pick.items = &nameless;
    pick.items_len = nameless.len;
    _ = h.t_send(core, main, 7, h.T_ACTION_run, &pick);
    try expectEqualStrings("rejected run: unreadable: Item.name is NULL", try log.next());

    // The data of an error whose name the machine declares crosses as its
    // struct, or as the number of its case for a union. The error id says which.
    pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    var revision: u64 = 7;
    const conflict: h.t_Path = .{ .path = "a.txt" };
    const empty: h.t_Path = .{ .path = null };
    const odder: h.t_Oddity = h.T_Oddity_odder;
    const beyond: h.t_Oddity = 2;
    const cases = [_]struct { failure: h.t_op_error, shown: []const u8 }{
        .{
            .failure = .{ .error_id = h.T_ERROR_Pick_Conflict, .data = &conflict },
            .shown = "error=Pick.Conflict: model={\"path\":\"a.txt\"}",
        },
        .{
            .failure = .{ .error_id = h.T_ERROR_Pick_Odd, .data = &odder },
            .shown = "error=Pick.Odd: model=\"odder\"",
        },
        // It is read like a result.
        .{
            .failure = .{ .error_id = h.T_ERROR_Pick_Conflict, .data = &empty },
            .shown = "error=Internal:Path.path is NULL",
        },
        .{
            .failure = .{ .error_id = h.T_ERROR_Pick_Odd, .data = &beyond },
            .shown = "error=Internal:Oddity is not a case of Oddity",
        },
        .{
            .failure = .{ .error_id = h.T_ERROR_Pick_Odd, .data = null },
            .shown = "error=Internal:the Oddity is NULL",
        },
        // An error id the machine doesn't have fails the effect.
        .{
            .failure = .{ .error_id = 99, .data = null },
            .shown = "error=Internal:resolved with an unknown error id",
        },
    };
    for (cases) |case| {
        _ = h.t_send(core, main, revision, h.T_ACTION_pick, &pick);
        try expectEqualStrings("effect Fs.Pick subject=(path=here) count=1", try log.next());
        _ = try log.next();
        const outcome: h.t_outcome = .{ .@"error" = &case.failure, .result = null };
        _ = h.t_resolve(core, log.request, log.step, h.T_EFFECT_Fs_Pick, &outcome);
        const err_shown = try log.next();
        const prefix = try log.gpa.print("shown Err revision={d} blocking=- params=NULL ", .{revision + 1});
        defer log.gpa.free(prefix);
        try expect(std.mem.startsWith(u8, err_shown, prefix));
        const rest = err_shown[prefix.len..];
        try expectEqualStrings(case.shown, rest[0..@min(case.shown.len, rest.len)]);
        _ = h.t_send(core, main, revision + 1, h.T_ACTION_close, null);
        _ = try log.next();
        revision += 2;
    }

    // An error without data fails an effect with `fail`; one with data is passed with its
    // outcome, so `fail` makes it Internal, as an unknown error.
    const fails = [_]struct { id: h.t_error_id, cause: ?[*:0]const u8, shown: []const u8 }{
        .{ .id = h.T_ERROR_Pick_Gone, .cause = "gone", .shown = "error=Pick.Gone:gone" },
        .{ .id = h.T_ERROR_Pick_Gone, .cause = null, .shown = "error=Pick.Gone: " },
        .{
            .id = h.T_ERROR_Pick_Conflict,
            .cause = "x",
            .shown = "error=Internal:failed with Pick.Conflict, which carries data: resolve it with an outcome",
        },
        .{ .id = 99, .cause = "x", .shown = "error=Internal:failed with an unknown error id" },
    };
    for (fails) |case| {
        _ = h.t_send(core, main, revision, h.T_ACTION_pick, &pick);
        _ = try log.next();
        _ = try log.next();
        _ = h.t_fail(core, log.request, log.step, case.id, case.cause);
        const failed = try log.next();
        if (std.mem.indexOf(u8, failed, case.shown) == null) {
            std.debug.print("\"{s}\" does not contain \"{s}\"\n", .{ failed, case.shown });
            return error.TestExpectedContains;
        }
        _ = h.t_send(core, main, revision + 1, h.T_ACTION_close, null);
        _ = try log.next();
        revision += 2;
    }

    _ = h.t_send_quit(core, main, revision);
    try expectEqualStrings("finished", try log.next());
}

test "a shell runs the sources without a route: it hears of each run and posts for it by its id" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "runs", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, Log.onRun, &log);
    // The runs are turned on with the first view, each with its request as its struct.
    try expectEqualStrings("run Watch on 1 path=a", try log.next());
    try expectEqualStrings("run Tick on 2 every=60000", try log.next());
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    // A kind the folder posts, with its data as a struct.
    var b: h.t_Path = .{ .path = "b" };
    _ = h.t_post_changed(core, 1, &b);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model={\"path\":\"b\"}", try log.next());
    // The task the interval starts: its effect is the shell's too.
    _ = h.t_post_task_Refresh(core, 2);
    try expectEqualStrings("effect Fs.Plain subject=NULL NULL", try log.next());
    _ = try log.next();
    _ = h.t_resolve_Fs_Plain(core, log.request, log.step);
    _ = try log.next();
    // A kind its source doesn't post is refused, under the run's id.
    _ = h.t_post(core, 1, h.T_NOTIFICATION_moved, &b);
    try expectEqualStrings("rejected post:1: wrong_source: Watch doesn't post moved", try log.next());
    // The run ends by itself, with an error.
    const gone: h.t_op_error = .{ .error_id = h.T_ERROR_Pick_Gone, .cause = "the folder is gone", .data = null };
    _ = h.t_end_run(core, 1, &gone);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=Pick.Gone", try log.next());
    // It is off: what the shell posts for it is dropped.
    _ = h.t_post_changed(core, 1, &b);
    _ = h.t_notify_moved(core, &b);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model={\"path\":\"b\"}", try log.next());
    // Quitting turns every run off; the shell is told of those that were on.
    _ = h.t_send_quit(core, main, 1);
    try expectEqualStrings("run Tick off 2 every=60000", try log.next());
    try expectEqualStrings("finished", try log.next());
}

test "a shell that destroys the core without a quit hears on_run with on 0 for each run on" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "runs", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, Log.onRun, &log);
    try expectEqualStrings("run Watch on 1 path=a", try log.next());
    try expectEqualStrings("run Tick on 2 every=60000", try log.next());
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());
    h.t_destroy(core);
    // Each run on is turned off, in the order it was turned on, before t_destroy returns.
    try expectEqual(2, log.pending());
    try expectEqualStrings("run Watch off 1 path=a", try log.next());
    try expectEqualStrings("run Tick off 2 every=60000", try log.next());
}

test "a shell reports the progress of its effect through the C header, as an executor does" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "progress", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    _ = h.t_send_copy(core, main, 1);
    try expectEqualStrings("effect Fs.Copy subject=NULL NULL", try log.next());
    try expectEqualStrings(
        "shown Home revision=1 blocking=Op.Copy(doing Op.Copy, Fs.Copy) params=NULL model=null",
        try log.next(),
    );
    const copy = log.request;
    const step = log.step;
    // The progress comes with the call's entry in the event, as the struct of the effect's progress type.
    // It is copied before the call returns.
    const phase = try gpa.dupeSentinel(u8, "copying", 0);
    _ = h.t_report_Fs_Copy(core, copy, step, &h.t_Gauge{ .done = 2, .has_phase = 1, .phase = phase.ptr });
    @memset(phase, 'x');
    gpa.free(phase);
    try expectEqualStrings(
        "shown Home revision=1 blocking=Op.Copy(doing Op.Copy, Fs.Copy)[2 copying] params=NULL model=null",
        try log.next(),
    );
    // The latest report replaces the one before.
    _ = h.t_progress(core, copy, step, h.T_EFFECT_Fs_Copy, &h.t_Gauge{ .done = 3, .has_phase = 0, .phase = null });
    try expectEqualStrings(
        "shown Home revision=1 blocking=Op.Copy(doing Op.Copy, Fs.Copy)[3 -] params=NULL model=null",
        try log.next(),
    );

    // What can't be read, and the progress of an effect the call doesn't wait for, refuse the message.
    const refused = [_]struct { effect: h.t_effect_id, data: ?*const anyopaque, detail: []const u8 }{
        .{ .effect = 99, .data = null, .detail = "unreadable: the machine has no such effect" },
        .{ .effect = h.T_EFFECT_Fs_Copy, .data = null, .detail = "unreadable: the Gauge is NULL" },
        .{
            .effect = h.T_EFFECT_Fs_Copy,
            .data = &h.t_Gauge{ .done = 1, .has_phase = 1, .phase = "\xff" },
            .detail = "unreadable: Gauge.phase is not UTF-8",
        },
        .{
            .effect = h.T_EFFECT_Fs_Pick,
            .data = &@as(h.t_Speed, h.T_Speed_fast),
            .detail = "wrong_payload: the data is that of Fs.Pick, not of Fs.Copy",
        },
        .{
            .effect = h.T_EFFECT_Fs_Pick,
            .data = &@as(h.t_Speed, 7),
            .detail = "unreadable: Speed is not a case of Speed",
        },
    };
    for (refused) |case| {
        _ = h.t_progress(core, copy, step, case.effect, case.data);
        const line = try log.next();
        const expected = try gpa.print("rejected progress:{d}: {s}", .{ copy, case.detail });
        defer gpa.free(expected);
        try expectEqualStrings(expected, line);
    }

    _ = h.t_resolve_Fs_Copy(core, copy, step);
    try expect(std.mem.startsWith(u8, try log.next(), "shown Home revision=1 blocking=- "));
    // Progress for a call that ended is an ordinary race, and dropped.
    _ = h.t_report_Fs_Copy(core, copy, step, &h.t_Gauge{ .done = 4, .has_phase = 0, .phase = null });

    // A progress type that is an enum is passed as its uint32_t.
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    _ = h.t_send_pick(core, main, 1, &pick);
    try expect(std.mem.startsWith(u8, try log.next(), "effect Fs.Pick "));
    _ = try log.next();
    _ = h.t_report_Fs_Pick(core, log.request, log.step, &@as(h.t_Speed, h.T_Speed_very_slow));
    const reported = try log.next();
    const speed = try gpa.print("[speed {d}]", .{h.T_Speed_very_slow});
    defer gpa.free(speed);
    try expect(std.mem.indexOf(u8, reported, speed) != null);
    _ = h.t_fail(core, log.request, log.step, h.T_ERROR_Pick_Gone, null);
    try expect(std.mem.startsWith(u8, try log.next(), "shown Err revision=2 "));
    _ = h.t_send_close(core, main, 2);
    _ = try log.next();
    _ = h.t_send_quit(core, main, 3);
    try expectEqualStrings("finished", try log.next());
}

test "a shell is told through the C header to stop its effect at a cancel and at destroy, once for each" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "stops", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    _ = h.t_start(core, Log.onEvent, Log.onEffect, Log.onEffectStop, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    _ = h.t_send_copy(core, main, 1);
    try expectEqualStrings("effect Fs.Copy subject=NULL NULL", try log.next());
    _ = try log.next();
    const first = .{ log.request, log.step };
    // The stop names the call and the step, and comes before the event of the cancel.
    _ = h.t_cancel(core, first[0]);
    const stop = try gpa.print("stop {d} {d}", .{ first[0], first[1] });
    defer gpa.free(stop);
    try expectEqualStrings(stop, try log.next());
    try expect(std.mem.startsWith(u8, try log.next(), "shown Home revision=1 blocking=Op.Copy"));
    // A second cancel tells the shell nothing more; the shell stopped the effect, and says so.
    _ = h.t_cancel(core, first[0]);
    _ = try log.next();
    _ = h.t_fail(core, first[0], first[1], h.T_ERROR_Cancelled, null);
    try expectEqualStrings("shown Err revision=2 blocking=- params=NULL error=Cancelled: model=null", try log.next());
    _ = h.t_send_close(core, main, 2);
    try expectEqualStrings("shown Home revision=3 blocking=- params=NULL model=null", try log.next());

    // An effect out at destroy is told to stop after the last event, and the stopped one is not told again.
    _ = h.t_send_copy(core, main, 3);
    try expectEqualStrings("effect Fs.Copy subject=NULL NULL", try log.next());
    _ = try log.next();
    const second = .{ log.request, log.step };
    h.t_destroy(core);
    try expectEqual(1, log.pending());
    const at_destroy = try gpa.print("stop {d} {d}", .{ second[0], second[1] });
    defer gpa.free(at_destroy);
    try expectEqualStrings(at_destroy, try log.next());
}

test "a view model, the items of a list, a notification and the fields of a form as structs" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "second", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    // A range of items, as structs one after another.
    const range: *h.t_range = h.t_slice(core, main, 1, h.T_LIST_items, 3, 2);
    defer h.t_release_range(range);
    try expectEqual(2, range.items_len);
    try expectEqual(@as(c_uint, h.T_LIST_items), range.list);
    const items: [*]const h.t_Item = h.t_items_items(range);
    try expectEqualStrings("item3", std.mem.span(items[0].name));
    try expectEqual(0, items[0].has_size);
    try expectEqualStrings("t", std.mem.span(items[0].tags[0]));
    try expectEqualStrings("item4", std.mem.span(items[1].name));
    try expectEqual(.{ 1, 4 }, .{ items[1].has_size, items[1].size });
    const empty: *h.t_range = h.t_slice(core, main, 1, h.T_LIST_items, 0, 0);
    try expectEqual(.{ 0, null }, .{ empty.items_len, empty.items });
    h.t_release_range(empty);
    h.t_release_range(null);
    try expect(h.t_slice(core, main, 1, 99, 0, 1) == null);
    try expect(h.t_slice(core, main, 9, h.T_LIST_items, 0, 1) == null); // stale

    // The data of a notification, as the struct of its kind.
    _ = h.t_notify_moved(core, &h.t_Path{ .path = "b.txt" });
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model={\"path\":\"b.txt\"}", try log.next());
    _ = h.t_notify(core, h.T_NOTIFICATION_moved, &h.t_Path{ .path = null });
    try expectEqualStrings("rejected notify:moved: unreadable: Path.path is NULL", try log.next());
    _ = h.t_notify(core, h.T_NOTIFICATION_moved, null);
    try expectEqualStrings("rejected notify:moved: unreadable: the Path is NULL", try log.next());
    _ = h.t_notify(core, 99, null);
    try expectEqualStrings("rejected notify: unreadable: the machine declares no such notification", try log.next());

    // A struct that holds itself points to the next one, or to nothing.
    const tail: h.t_Chain = .{ .name = "b", .next = null };
    _ = h.t_notify_linked(core, &h.t_Chain{ .name = "a", .next = &tail });
    try expectEqualStrings(
        "shown Home revision=1 blocking=- params=NULL model={\"name\":\"a\",\"next\":{\"name\":\"b\"}}",
        try log.next(),
    );

    // The form of the view comes with the event: what the app core holds, whether it is
    // valid, how many edits it had, and an error and a hint per field.
    _ = h.t_send_open(core, main, 1, &h.t_Path{ .path = "a" });
    try expectEqualStrings(
        "shown Detail revision=2 blocking=- params=(path=a) model={\"name\":\"a\",\"next\":{\"name\":\"b\"}} " ++
            "form=Rename valid=0 edits=0 name=- keep=0 error[0]=Required",
        try log.next(),
    );
    // An edit of one field, as the struct of the form with that field present.
    _ = h.t_edit_Rename_name(core, main, 2, "c.txt");
    try expectEqualStrings(
        "shown Detail revision=2 blocking=- params=(path=a) model={\"name\":\"c.txt\"} " ++
            "form=Rename valid=1 edits=1 name=c.txt keep=0",
        try log.next(),
    );
    _ = h.t_edit_Rename_keep(core, main, 2, 1);
    try expectEqualStrings(
        "shown Detail revision=2 blocking=- params=(path=a) model={\"keep\":true} " ++
            "form=Rename valid=1 edits=2 name=c.txt keep=1 hint[1]=It stays",
        try log.next(),
    );
    // A refused edit is counted too, as one whose fields can't be read: a shell compares
    // what it sent for the form with `edits`. An edit of no form of the machine is of none.
    _ = h.t_edit_Rename_keep(core, main, 1, 0);
    try expectEqualStrings("rejected edit:Rename: stale: sent for revision 1, now at 2", try log.next());
    _ = h.t_edit(core, main, 2, h.T_FORM_Rename, null);
    try expectEqualStrings("rejected edit:Rename: unreadable: the RenameFields is NULL", try log.next());
    _ = h.t_edit(core, main, 2, 99, null);
    try expectEqualStrings("rejected edit: unreadable: the machine has no such form", try log.next());
    _ = h.t_edit_Rename_name(core, main, 2, "");
    try expectEqualStrings(
        "shown Detail revision=2 blocking=- params=(path=a) model={\"name\":\"\"} " ++
            "form=Rename valid=0 edits=5 name= keep=1 error[0]=Required hint[1]=It stays",
        try log.next(),
    );
}

/// A `t_Shape` as a shell builds one: the tag, and the fields of `case` set, the others NULL.
fn shaped(tag: anytype, case: anytype) h.t_Shape {
    var shape = std.mem.zeroes(h.t_Shape);
    shape.tag = @intCast(tag);
    inline for (@typeInfo(@TypeOf(case)).@"struct".field_names) |name| @field(shape, name) = @field(case, name);
    return shape;
}

test "a tagged union through the C header: a field, the items of a list and a whole value" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "unions", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());

    // A shell sets the tag and the pointer of its case; one that holds itself points to
    // another, directly or through a struct.
    const count: i64 = 7;
    const speed: h.t_Speed = h.T_Speed_slow;
    const where: h.t_Where = .{ .x = 4, .has_label = 0, .label = null };
    const labelled = shaped(h.T_Shape_label, .{ .label = "x" });
    const inner = [_]h.t_Shape{
        shaped(h.T_Shape_count, .{ .count = &count }),
        shaped(h.T_Shape_none, .{}),
        shaped(h.T_Shape_speed, .{ .speed = &speed }),
    };
    const group: h.t_Group = .{ .shapes = &inner, .shapes_len = inner.len };
    const shapes = [_]h.t_Shape{
        shaped(h.T_Shape_inverse, .{ .inverse = &labelled }),
        shaped(h.T_Shape_group, .{ .group = &group }),
    };
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    pick.has_shape = 1;
    pick.shape = shaped(h.T_Shape_at, .{ .at = &where });
    pick.has_shapes = 1;
    pick.shapes = &shapes;
    pick.shapes_len = shapes.len;

    // Into the core, and out again as the payload of an effect, in its arena.
    _ = h.t_send_pick(core, main, 1, &pick);
    try expectEqualStrings(
        "effect Fs.Pick subject=(path=here) count=1 shape=A place:4 " ++
            "shapes=The inverse(A label:x),A group[A number:7,Nothing,A speed:Slow],",
        try log.next(),
    );
    _ = try log.next();
    _ = h.t_resolve_Fs_Pick(core, log.request, log.step, &std.mem.zeroes(h.t_Found));
    _ = try log.next();
    // An executor gets it as its Zig value.
    _ = h.t_send_run(core, main, 1, &pick);
    _ = try log.next();
    _ = try log.next(); // its progress
    try expectEqualStrings(
        "shown Home revision=1 blocking=- params=NULL model={\"count\":1,\"shape\":{\"at\":{\"x\":4}}," ++
            "\"shapes\":[{\"inverse\":{\"label\":\"x\"}},{\"group\":{\"shapes\":[{\"count\":7},{\"none\":{}}," ++
            "{\"speed\":\"slow\"}]}}]}",
        try log.next(),
    );

    // A union as the whole result of an effect.
    _ = h.t_send_draw(core, main, 1);
    try expectEqualStrings("effect Fs.Draw subject=NULL NULL", try log.next());
    _ = try log.next();
    _ = h.t_resolve_Fs_Draw(core, log.request, log.step, &shaped(h.T_Shape_group, .{ .group = &group }));
    try expectEqualStrings(
        "shown Home revision=1 blocking=- params=NULL " ++
            "model={\"group\":{\"shapes\":[{\"count\":7},{\"none\":{}},{\"speed\":\"slow\"}]}}",
        try log.next(),
    );
    // A tag out of range, and a NULL pointer of the case the tag names, fail it as Internal.
    const unreadable = [_]struct { h.t_Shape, []const u8 }{
        .{ shaped(7, .{}), "Shape.tag is not a case of Shape" },
        .{ shaped(h.T_Shape_at, .{ .label = "not read" }), "Shape.at is NULL" },
    };
    var revision: u64 = 1;
    for (unreadable) |case| {
        _ = h.t_send_draw(core, main, revision);
        _ = try log.next();
        _ = try log.next();
        _ = h.t_resolve_Fs_Draw(core, log.request, log.step, &case[0]);
        const failed = try gpa.print(
            "shown Err revision={d} blocking=- params=NULL error=Internal:{s} model=null",
            .{ revision + 1, case[1] },
        );
        defer gpa.free(failed);
        try expectEqualStrings(failed, try log.next());
        _ = h.t_send_close(core, main, revision + 1);
        _ = try log.next();
        revision += 2;
    }

    // A union as the whole data of a notification. The pointers of the other cases are not read.
    const garbage: [*c]const u8 = @ptrFromInt(0x8);
    const elsewhere: [*c]const h.t_Where = @ptrFromInt(0x8);
    _ = h.t_notify_drawn(core, &shaped(h.T_Shape_none, .{ .label = garbage, .at = elsewhere }));
    const drawn = try gpa.print("shown Home revision={d} blocking=- params=NULL model={{\"none\":{{}}}}", .{revision});
    defer gpa.free(drawn);
    try expectEqualStrings(drawn, try log.next());
    const countless = shaped(h.T_Shape_count, .{});
    const nowhere: h.t_Group = .{ .shapes = null, .shapes_len = 1 };
    const refused = [_]struct { ?*const h.t_Shape, []const u8 }{
        .{ &shaped(9, .{}), "Shape.tag is not a case of Shape" },
        .{ &shaped(h.T_Shape_label, .{}), "Shape.label is NULL" },
        .{ &shaped(h.T_Shape_inverse, .{ .inverse = &countless }), "Shape.count is NULL" },
        .{ &shaped(h.T_Shape_group, .{ .group = &nowhere }), "Group.shapes is NULL, but shapes_len is not 0" },
        .{ null, "the Shape is NULL" },
    };
    for (refused) |case| {
        _ = h.t_notify_drawn(core, case[0]);
        const rejected = try gpa.print("rejected notify:drawn: unreadable: {s}", .{case[1]});
        defer gpa.free(rejected);
        try expectEqualStrings(rejected, try log.next());
    }
}

/// Keeps the first event it is handed, and gives back the others.
const Keeper = struct {
    io: Io,
    kept: ?*const h.t_event = null,
    got: Io.Event = .unset,

    fn onEvent(ctx: ?*anyopaque, event: [*c]const h.t_event) callconv(.c) void {
        const keeper: *Keeper = @ptrCast(@alignCast(ctx.?));
        if (keeper.kept != null) return h.t_release_event(event);
        keeper.kept = event;
        keeper.got.set(keeper.io);
    }
};

test "a shell effect fails as Internal when the shell passed no effect callback" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "no effects", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    defer h.t_destroy(core);
    _ = h.t_start(core, Log.onEvent, null, null, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.has_where = 1;
    pick.where = .{ .x = 1, .has_label = 1, .label = "here" };
    _ = h.t_send_pick(core, main, 1, &pick);
    try expectEqualStrings(
        "shown Home revision=1 blocking=Op.Pick(doing Op.Pick for here, Fs.Pick) params=NULL model=null",
        try log.next(),
    );
    try expectEqualStrings(
        "shown Err revision=2 blocking=- params=NULL " ++
            "error=Internal:no executor and no shell runs this effect model=null",
        try log.next(),
    );
}

/// The log a shell that records appends to: each line it is handed, and a newline.
const Appended = struct {
    gpa: Allocator,
    io: Io,
    mutex: Io.Mutex = .init,
    text: std.ArrayList(u8) = .empty,

    fn onLine(ctx: ?*anyopaque, line: [*c]const u8, len: usize) callconv(.c) void {
        const a: *Appended = @ptrCast(@alignCast(ctx.?));
        a.mutex.lockUncancelable(a.io);
        defer a.mutex.unlock(a.io);
        // The line ends with a zero byte.
        if (line[len] != 0) @panic("a line without its zero byte");
        a.text.appendSlice(a.gpa, line[0..len]) catch @panic("out of memory");
        a.text.append(a.gpa, '\n') catch @panic("out of memory");
    }
};

test "a session through the C header is recorded a line at a time, with the settings, and replays" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    var appended: Appended = .{ .gpa = gpa, .io = std.testing.io };
    defer appended.text.deinit(gpa);
    const setup: h.t_settings = .{ .label = "recorded \"here\"", .has_limit = 1, .limit = 9 };
    const core = h.t_create(&setup, null).?;
    h.t_record(core, Appended.onLine, &appended);
    _ = h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log);
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());
    // A float without a JSON number is in the log as a string: a NaN of any bits as "NaN".
    var pick: h.t_Pick = std.mem.zeroes(h.t_Pick);
    pick.count = 1;
    pick.has_ratio = 1;
    pick.ratio = -std.math.nan(f64);
    pick.has_where = 1;
    pick.where = .{ .x = 1, .has_label = 1, .label = "there" };
    _ = h.t_send_pick(core, main, 1, &pick);
    _ = try log.next();
    _ = try log.next();
    h.t_destroy(core);

    const written = appended.text.items;
    var lines = std.mem.splitScalar(u8, written, '\n');
    const first = try std.fmt.allocPrint(gpa, "{{\"machine\":\"{x:0>16}\",\"settings\":" ++
        "{{\"label\":\"recorded \\\"here\\\"\",\"limit\":9}}}}", .{g.digest});
    defer gpa.free(first);
    try expectEqualStrings(first, lines.next().?);
    try expect(std.mem.indexOf(u8, written, "\"ratio\":\"NaN\"") != null);
    try expectEqual(3, std.mem.count(u8, written, "\n"));

    // The settings read back from the first line, as the shell created the core with them.
    var read = try uim.MessageLog(g).Reader.init(gpa, written);
    defer read.deinit();
    try expectEqualStrings("recorded \"here\"", read.settings.?.label);
    try expectEqual(9, read.settings.?.limit);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fresh: Core = .{ .arena = arena.allocator(), .forms = .init(gpa) };
    defer fresh.forms.deinit();
    const rt = Rt.create(gpa, .of(&fresh));
    defer rt.destroy();
    const last = (try read.replay(rt)).?;
    try expectEqual(null, last.differs);
    try expectEqual(1, last.index);
    try expect(std.math.isNan(last.input.send.payload.Pick.ratio.?));
}

test "a core is not created without its settings, or with settings it can't read, and says why" {
    // A shell that asks no reason passes NULL.
    try expectEqual(null, h.t_create(null, null));
    var why: h.t_create_failure = undefined;
    try expectEqual(null, h.t_create(null, &why));
    try expect(why.kind == h.T_CREATE_FAILURE_SETTINGS);
    try expect(std.mem.indexOf(u8, std.mem.sliceTo(&why.text, 0), "NULL") != null);

    const unreadable: h.t_settings = .{ .label = null, .has_limit = 0, .limit = 0 };
    try expectEqual(null, h.t_create(&unreadable, null));
    why = .{ .kind = h.T_CREATE_FAILURE_MEMORY, .text = @splat('x') };
    try expectEqual(null, h.t_create(&unreadable, &why));
    try expect(why.kind == h.T_CREATE_FAILURE_SETTINGS);
    // The sentence names the field, and ends with a zero.
    const said = std.mem.sliceTo(&why.text, 0);
    try expect(said.len < why.text.len);
    try expect(std.mem.indexOf(u8, said, "label") != null);

    // A core that is made leaves `why` as it was.
    why = .{ .kind = h.T_CREATE_FAILURE_ROUTES, .text = @splat('x') };
    const setup: h.t_settings = .{ .label = "made", .has_limit = 0, .limit = 0 };
    h.t_destroy(h.t_create(&setup, &why).?);
    try expect(why.kind == h.T_CREATE_FAILURE_ROUTES);
    try expectEqual('x', why.text[0]);
}

test "a message before start is dropped where it is sent, and nothing arrives for it" {
    const gpa = std.testing.allocator;
    var log: Log = .init(gpa, std.testing.io);
    defer log.deinit();
    const setup: h.t_settings = .{ .label = "early", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    // Every message function but destroy returns 0 at once before start, and queues nothing.
    const early = [_]u64{
        h.t_send_open(core, main, 1, &h.t_Path{ .path = "early" }),
        h.t_send(core, main, 1, 99, null),
        h.t_edit_Rename_name(core, main, 1, "early"),
        h.t_notify_moved(core, &h.t_Path{ .path = "early.txt" }),
        h.t_progress(core, 1, 1, 99, null),
        h.t_resolve(core, 1, 1, h.T_EFFECT_Fs_Pick, null),
        h.t_cancel(core, 1),
    };
    for (early) |number| try expectEqual(0, number);
    try expect(h.t_slice(core, main, 1, h.T_LIST_items, 0, 1) == null);

    // The start's message is the first that has a number.
    try expectEqual(1, h.t_start(core, Log.onEvent, Log.onEffect, null, null, &log));
    try expectEqualStrings("shown Home revision=1 blocking=- params=NULL model=null", try log.next());
    // Messages are handled in order: had one of those been queued, its event would come first.
    try expectEqual(2, h.t_notify_moved(core, &h.t_Path{ .path = "late.txt" }));
    try expectEqualStrings(
        "shown Home revision=1 blocking=- params=NULL model={\"path\":\"late.txt\"}",
        try log.next(),
    );
    // The core handles what is queued before it stops: nothing more.
    h.t_destroy(core);
    try expectEqual(0, log.pending());
}

test "an event the shell keeps outlives the core, until the shell releases it" {
    var keeper: Keeper = .{ .io = std.testing.io };
    const setup: h.t_settings = .{ .label = "kept", .has_limit = 0, .limit = 0 };
    const core = h.t_create(&setup, null).?;
    _ = h.t_start(core, Keeper.onEvent, null, null, null, &keeper);
    try keeper.got.waitTimeout(keeper.io, .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } });
    h.t_destroy(core);
    // The core is gone; the event holds nothing of it. The checking allocator of the
    // tests reports an event that is never released.
    const event = keeper.kept.?;
    const kept: *const h.t_window = h.t_find_window(event, main);
    try expect(h.t_shown_Home(kept) != null);
    try expectEqual(@as(u64, 1), kept.revision);
    h.t_release_event(event);
}
