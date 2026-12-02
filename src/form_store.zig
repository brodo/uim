//! `FormStore(M)`: the values of every form of the compiled machine `M`, as
//! an app core holds them (uim/docs/ui-machine-format.md, section 8). The
//! store is a field of the app core, not of the runtime: the app core's
//! `edit`, `onOpen` and `onClose` hooks, its `validate`, its request builders
//! and its reducers read and write it.
//!
//! A form is null while it is not open. `open` sets it to what its fields
//! type starts with: `pub const initial: @This()` if the type declares one,
//! else every field null. `openFor` opens the form of a view with the params
//! of the view: each param sets the field of its name, and a param that is
//! null leaves the field as it starts. A param and a field of one name have
//! one type, `T` or `?T` for a field of type `?T`, or the machine's store
//! doesn't compile. `open` opens a form no view opens, or one that outlives
//! its view. An app core that presets a form from its model sets the fields
//! after, with `edit`. `edit` merges the fields an edit sends into the
//! values held, and does nothing for a form that is not open.
//!
//! Memory: the store copies what it is handed, each form into an arena of
//! its own, and frees it when the form is closed, set again or the store is
//! deinitialized; it overwrites the bytes of each `uim.Secret` it held before
//! it frees them. What `get` returns is valid until the form changes. When
//! memory runs out, it aborts, as the runtime does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const typed = @import("typed.zig");
const Secret = @import("def.zig").Secret;
const Always = @import("assertions.zig").Always;

/// The store of the values of the forms of the compiled machine `M`.
pub fn FormStore(comptime M: type) type {
    const names = @typeInfo(M.Form).@"enum".field_names;
    comptime checkParams(M);
    return struct {
        const Self = @This();

        /// A field per form, named as the form: its values while it is open.
        pub const Values = blk: {
            var types: [names.len]type = undefined;
            var attrs: [names.len]std.lang.Type.Struct.FieldAttributes = undefined;
            for (names, &types, &attrs) |name, *T, *attr| {
                T.* = ?M.FieldsOf(@field(M.Form, name));
                const none: T.* = null;
                attr.* = .{ .default_value_ptr = @ptrCast(&none) };
            }
            break :blk @Struct(.auto, null, names, &types, &attrs);
        };

        gpa: Allocator,
        values: Values = .{},
        /// What the values of each open form point into, by the form's index.
        arenas: [names.len]?ArenaAllocator = @splat(null),

        pub fn init(gpa: Allocator) Self {
            return .{ .gpa = gpa };
        }

        pub fn deinit(store: *Self) void {
            inline for (names) |name| store.close(@field(M.Form, name));
            store.* = undefined;
        }

        /// What `form` starts with: the `initial` of its fields type, or
        /// every field null.
        pub fn initial(comptime form: M.Form) M.FieldsOf(form) {
            const F = M.FieldsOf(form);
            if (@hasDecl(F, "initial")) {
                const start: F = F.initial;
                return start;
            }
            var none: F = undefined;
            inline for (@typeInfo(F).@"struct".field_names) |field| @field(none, field) = null;
            return none;
        }

        /// The values of `form`, null while it is not open.
        pub fn get(store: *const Self, comptime form: M.Form) ?M.FieldsOf(form) {
            return @field(store.values, @tagName(form));
        }

        /// Opens `form` with what it starts with, in place of what it held.
        pub fn open(store: *Self, comptime form: M.Form) void {
            store.set(form, initial(form));
        }

        /// Opens the form of `view` with what it starts with, and sets each
        /// field that has the name of a param of the view to that param; a
        /// param that is null leaves the field as it starts. Nothing happens
        /// for a view without a form.
        pub fn openFor(store: *Self, comptime view: M.View, params: M.ViewParamsOf(view)) void {
            const of_view = comptime M.formOf(view);
            const form = of_view orelse return;
            const P = M.ViewParamsOf(view);
            var values = initial(form);
            if (P != void) inline for (@typeInfo(P).@"struct".field_names) |name| {
                if (comptime !@hasField(M.FieldsOf(form), name)) continue;
                const param = @field(params, name);
                if (comptime @typeInfo(@TypeOf(param)) == .optional) {
                    if (param) |value| @field(values, name) = value;
                } else @field(values, name) = param;
            };
            store.set(form, values);
        }

        /// Holds a copy of `values` as those of `form`, which is open from
        /// now on. `values` may point into what the form held before.
        pub fn set(store: *Self, comptime form: M.Form, values: M.FieldsOf(form)) void {
            var arena: ArenaAllocator = .init(store.gpa);
            const copy = typed.clone(arena.allocator(), values);
            store.close(form);
            // Closed, it holds no memory: the copy's is the only one of the form.
            Always.at(
                .closed_form_holds_no_memory,
                store.arenas[@backingInt(form)] == null and store.get(form) == null,
            );
            store.arenas[@backingInt(form)] = arena;
            @field(store.values, @tagName(form)) = copy;
        }

        /// Forgets the values of `form`, which is not open any more. The bytes of each secret
        /// it held are overwritten before they are freed.
        pub fn close(store: *Self, comptime form: M.Form) void {
            const held = &store.arenas[@backingInt(form)];
            // A form has values exactly while it has the memory they point into.
            Always.at(.form_values_with_their_memory, (held.* != null) == (store.get(form) != null));
            if (store.get(form)) |values| wipe(values);
            if (held.*) |*arena| arena.deinit();
            held.* = null;
            @field(store.values, @tagName(form)) = null;
        }

        /// Sets each field of `form` that `fields` holds, as an edit sends
        /// them. Nothing happens to a form that is not open.
        pub fn edit(store: *Self, comptime form: M.Form, fields: M.FieldsOf(form)) void {
            var values = store.get(form) orelse return;
            Always.at(.edited_form_has_memory, store.arenas[@backingInt(form)] != null);
            typed.merge(&values, fields);
            store.set(form, values);
        }
    };
}

/// Overwrites the bytes of each `Secret` that `x`, a value the store holds in its arena, holds.
fn wipe(x: anytype) void {
    const T = @TypeOf(x);
    if (comptime !holdsSecret(T, &.{})) return;
    if (T == Secret) return std.crypto.secureZero(u8, @constCast(x.text));
    switch (@typeInfo(T)) {
        .optional => if (x) |inner| wipe(inner),
        .pointer => |p| switch (p.size) {
            .slice => for (x) |item| wipe(item),
            .one => wipe(x.*),
            else => comptime unreachable, // the store copies no other pointer
        },
        .array => for (x) |item| wipe(item),
        .@"struct" => |s| inline for (s.field_names) |name| wipe(@field(x, name)),
        .@"union" => switch (x) {
            inline else => |case| wipe(case),
        },
        else => comptime unreachable, // `holdsSecret` holds for no other type
    }
}

/// Can a value of `T` hold a `Secret`? `seen` holds the types it is asked within.
fn holdsSecret(comptime T: type, comptime seen: []const type) bool {
    if (T == Secret) return true;
    if (std.mem.indexOfScalar(type, seen, T) != null) return false;
    const within = seen ++ .{T};
    return switch (@typeInfo(T)) {
        .optional => |o| holdsSecret(o.child, within),
        .pointer => |p| holdsSecret(p.child, within),
        .array => |a| holdsSecret(a.child, within),
        .@"struct" => |s| for (s.field_types) |F| {
            if (holdsSecret(F, within)) break true;
        } else false,
        .@"union" => |u| for (u.field_types) |F| {
            if (holdsSecret(F, within)) break true;
        } else false,
        else => false,
    };
}

/// Refuses a view of `M` with a param and a field of its form of one name
/// and different types: a field of type `?T` takes a param of type `T` or
/// `?T`. It runs for every view when the store of `M` is made.
fn checkParams(comptime M: type) void {
    @setEvalBranchQuota(100_000);
    for (@typeInfo(M.View).@"enum".field_names) |view_name| {
        const view = @field(M.View, view_name);
        const form = M.formOf(view) orelse continue;
        const P = M.ViewParamsOf(view);
        if (P == void) continue;
        const F = M.FieldsOf(form);
        const params = @typeInfo(P).@"struct";
        for (params.field_names, params.field_types) |name, Param| {
            if (!@hasField(F, name)) continue;
            const Field = @FieldType(F, name);
            if (Param == Field or Param == @typeInfo(Field).optional.child) continue;
            @compileError(std.fmt.comptimePrint(
                "views.{s}.params.{s}: the param is a {s}, but the field of its name in the form {s} is a {s}; " ++
                    "a param fills the field of its name in the view's form, so it is a {s} or a {s}",
                .{
                    view_name,        name,                                       @typeName(Param), @tagName(form),
                    @typeName(Field), @typeName(@typeInfo(Field).optional.child), @typeName(Field),
                },
            ));
        }
    }
}

const Note = struct {
    title: ?[]const u8 = null,
    tags: ?[]const []const u8 = null,
    pinned: ?bool = null,

    pub const initial: Note = .{ .title = "", .tags = &.{}, .pinned = false };
};

const Search = struct {
    query: ?[]const u8 = null,
};

/// What `Edit` opens with: a `T` and a `?T` for fields of `Note`, and a
/// param without a field of its name.
const NoteParams = struct {
    title: []const u8,
    pinned: ?bool = null,
    reason: ?[]const u8 = null,
};

const compile = @import("compile.zig");

const test_machine = compile.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{ .{ .name = .Note, .type = Note }, .{ .name = .Search, .type = Search } },
    .views = &.{
        .{
            .name = .Home,
            .kind = .main,
            .form = .Search,
            .actions = &.{
                .{ .name = .edit, .do = .to(.Edit), .params = .of(.{ .title = "" }) },
                .{ .name = .about, .do = .to(.About), .params = .of(.{ .title = "" }) },
            },
        },
        .{ .name = .Edit, .kind = .main, .form = .Note, .params = NoteParams },
        .{ .name = .About, .kind = .main, .params = NoteParams },
    },
});

test "a form is null until it opens, starts with its initial values, and is forgotten when it closes" {
    const Store = FormStore(test_machine);
    var store: Store = .init(std.testing.allocator);
    defer store.deinit();
    try std.testing.expectEqual(null, store.get(.Note));
    store.open(.Note);
    const note = store.get(.Note).?;
    try std.testing.expectEqualStrings("", note.title.?);
    try std.testing.expectEqual(0, note.tags.?.len);
    try std.testing.expectEqual(false, note.pinned.?);
    // A fields type without `initial` starts with every field null.
    store.open(.Search);
    try std.testing.expectEqual(null, store.get(.Search).?.query);
    store.close(.Note);
    try std.testing.expectEqual(null, store.get(.Note));
    try std.testing.expect(store.get(.Search) != null);
    store.close(.Note); // closing a form that is not open does nothing
}

test "an edit sets the fields it sends, and copies what it keeps" {
    const Store = FormStore(test_machine);
    var store: Store = .init(std.testing.allocator);
    defer store.deinit();
    var title = "draft".*;
    store.edit(.Note, .{ .title = &title }); // the form is not open: nothing happens
    try std.testing.expectEqual(null, store.get(.Note));
    store.open(.Note);
    var tag = "a".*;
    const tags = [_][]const u8{&tag};
    store.edit(.Note, .{ .title = &title, .tags = &tags });
    store.edit(.Note, .{ .pinned = true });
    title[0] = 'x';
    tag[0] = 'x';
    const note = store.get(.Note).?;
    try std.testing.expectEqualStrings("draft", note.title.?);
    try std.testing.expectEqualStrings("a", note.tags.?[0]);
    try std.testing.expectEqual(true, note.pinned.?);
    // `set` replaces the values, also with values that point into them, and opens the form.
    store.set(.Note, .{ .title = store.get(.Note).?.title });
    try std.testing.expectEqualStrings("draft", store.get(.Note).?.title.?);
    try std.testing.expectEqual(null, store.get(.Note).?.pinned);
    store.set(.Search, .{ .query = "q" });
    try std.testing.expectEqualStrings("q", store.get(.Search).?.query.?);
    // Opening again starts over.
    store.open(.Note);
    try std.testing.expectEqualStrings("", store.get(.Note).?.title.?);
}

/// An allocator that keeps what is freed readable, so a test reads what the store left in the
/// memory it freed. `release` frees it.
const Keeping = struct {
    backing: Allocator,
    freed: [32]struct { memory: []u8, alignment: std.mem.Alignment } = undefined,
    count: usize = 0,

    fn allocator(k: *Keeping) Allocator {
        return .{ .ptr = k, .vtable = &.{
            .alloc = alloc,
            .resize = Allocator.noResize,
            .remap = Allocator.noRemap,
            .free = free,
        } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const k: *Keeping = @ptrCast(@alignCast(ptr));
        return k.backing.rawAlloc(len, alignment, ret_addr);
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, _: usize) void {
        const k: *Keeping = @ptrCast(@alignCast(ptr));
        k.freed[k.count] = .{ .memory = memory, .alignment = alignment };
        k.count += 1;
    }

    /// Does the memory freed so far hold `text`?
    fn holds(k: *const Keeping, text: []const u8) bool {
        for (k.freed[0..k.count]) |f| if (std.mem.indexOf(u8, f.memory, text) != null) return true;
        return false;
    }

    fn release(k: *Keeping) void {
        for (k.freed[0..k.count]) |f| k.backing.rawFree(f.memory, f.alignment, @returnAddress());
        k.count = 0;
    }
};

const Login = struct {
    user: ?[]const u8 = null,
    password: ?Secret = null,
};

const secret_machine = compile.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{.{ .name = .Login, .type = Login }},
    .views = &.{.{ .name = .Home, .kind = .main, .form = .Login }},
});

test "the store overwrites a secret before it frees it: set again, closed, and deinitialized" {
    var keeping: Keeping = .{ .backing = std.testing.allocator };
    defer keeping.release();
    var store: FormStore(secret_machine) = .init(keeping.allocator());
    store.set(.Login, .{ .user = "ada", .password = .{ .text = "first-pw" } });
    // An edit sets the form again: the values it held are freed, the secret overwritten first.
    store.edit(.Login, .{ .password = .{ .text = "second-pw" } });
    try std.testing.expectEqualStrings("second-pw", store.get(.Login).?.password.?.text);
    try std.testing.expect(keeping.count != 0);
    // What is freed stays readable: the user is there, and the secret is not.
    try std.testing.expect(keeping.holds("ada"));
    try std.testing.expect(!keeping.holds("first-pw"));
    store.close(.Login);
    try std.testing.expect(!keeping.holds("second-pw"));
    store.set(.Login, .{ .password = .{ .text = "third-pw" } });
    store.deinit();
    try std.testing.expect(!keeping.holds("third-pw"));
}

test "a form opens with the params of its view, and keeps copies of them" {
    const Store = FormStore(test_machine);
    const gpa = std.testing.allocator;
    var store: Store = .init(gpa);
    defer store.deinit();
    // A `T` and a `?T` param set the fields of their names; `reason` has no field, and `tags`
    // has no param: it starts as `initial` has it.
    const title = try gpa.dupe(u8, "draft");
    const reason = try gpa.dupe(u8, "why");
    store.openFor(.Edit, .{ .title = title, .pinned = true, .reason = reason });
    gpa.free(title);
    gpa.free(reason);
    var note = store.get(.Note).?;
    try std.testing.expectEqualStrings("draft", note.title.?);
    try std.testing.expectEqual(true, note.pinned.?);
    try std.testing.expectEqual(0, note.tags.?.len);
    // A param that is null leaves the field as `initial` has it.
    store.openFor(.Edit, .{ .title = "again" });
    note = store.get(.Note).?;
    try std.testing.expectEqualStrings("again", note.title.?);
    try std.testing.expectEqual(false, note.pinned.?);
    // A view without params opens its form with what it starts with.
    store.openFor(.Home, {});
    try std.testing.expectEqual(null, store.get(.Search).?.query);
    // A view without a form opens none.
    store.close(.Note);
    store.close(.Search);
    store.openFor(.About, .{ .title = "about" });
    try std.testing.expectEqual(null, store.get(.Note));
    try std.testing.expectEqual(null, store.get(.Search));
}
