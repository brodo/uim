//! `FormStore(M)`: the values of every form of the compiled machine `M`, as
//! an app core holds them (uim/docs/ui-machine-format.md, section 7). The
//! store is a field of the app core, not of the runtime: the app core's
//! `edit`, `onOpen` and `onClose` hooks, its `validate`, its request builders
//! and its reducers read and write it.
//!
//! A form is null while it is not open. `open` sets it to what its fields
//! type starts with: `pub const initial: @This()` if the type declares one,
//! else every field null. An app core that presets a form from its model
//! sets the fields after `open`. `edit` merges the fields an edit sends into
//! the values held, and does nothing for a form that is not open.
//!
//! Memory: the store copies what it is handed, each form into an arena of
//! its own, and frees it when the form is closed, set again or the store is
//! deinitialized. What `get` returns is valid until the form changes. When
//! memory runs out, it aborts, as the runtime does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const typed = @import("typed.zig");

/// The store of the values of the forms of the compiled machine `M`.
pub fn FormStore(comptime M: type) type {
    const names = @typeInfo(M.Form).@"enum".field_names;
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
            for (&store.arenas) |*held| if (held.*) |*arena| arena.deinit();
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

        /// Holds a copy of `values` as those of `form`, which is open from
        /// now on. `values` may point into what the form held before.
        pub fn set(store: *Self, comptime form: M.Form, values: M.FieldsOf(form)) void {
            var arena: ArenaAllocator = .init(store.gpa);
            const copy = typed.clone(arena.allocator(), values);
            store.close(form);
            store.arenas[@backingInt(form)] = arena;
            @field(store.values, @tagName(form)) = copy;
        }

        /// Forgets the values of `form`, which is not open any more.
        pub fn close(store: *Self, comptime form: M.Form) void {
            const held = &store.arenas[@backingInt(form)];
            if (held.*) |*arena| arena.deinit();
            held.* = null;
            @field(store.values, @tagName(form)) = null;
        }

        /// Sets each field of `form` that `fields` holds, as an edit sends
        /// them. Nothing happens to a form that is not open.
        pub fn edit(store: *Self, comptime form: M.Form, fields: M.FieldsOf(form)) void {
            var values = store.get(form) orelse return;
            typed.merge(&values, fields);
            store.set(form, values);
        }
    };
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

const compile = @import("compile.zig");

const test_machine = compile.Compiled(.{
    .start = .to(.Home),
    .state = struct {},
    .forms = &.{ .{ .name = .Note, .type = Note }, .{ .name = .Search, .type = Search } },
    .views = &.{
        .{ .name = .Home, .kind = .main, .form = .Search },
        .{ .name = .Edit, .kind = .main, .form = .Note },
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
