//! The machine of the shelf, the example app of uim/docs/getting-started.md: a list of books to
//! read, where a book is added through a dialog and marked as read, and the list is kept in a
//! file. The parts between `// doc:begin` and `// doc:end` are shown in the doc as they are.

const std = @import("std");
const uim = @import("uim");

// doc:begin types
/// A book on the shelf.
pub const Book = struct {
    title: []const u8,
    read: bool,
};

/// Every book on the shelf, in its order: what the file holds.
pub const Books = struct {
    books: []const Book,
};

/// The book an action is about, by its place on the shelf, from 0.
pub const BookAt = struct {
    index: u32,
};

/// What the conditions read.
pub const State = struct {
    /// The shelf was read: until it is, nothing may be written over it.
    loaded: bool,
    /// How many books are on the shelf.
    count: u32,
};

/// What a shell draws of the shelf.
pub const ShelfModel = struct {
    books: []const Book,
    /// What went wrong with the last call, in the app's words.
    problem: ?[]const u8 = null,
};

/// The fields of the form of a new book.
pub const BookFields = struct {
    title: ?[]const u8 = null,

    pub fn label(field: std.meta.FieldEnum(BookFields)) []const u8 {
        return switch (field) {
            .title => "Title",
        };
    }
};

/// What a shell over the C ABI creates the core with: the folder of the shelf's file.
pub const Settings = struct {
    folder: []const u8,
};

/// Why a book can't be added.
pub const NotAddable = enum { unread };

/// Why no book can be marked.
pub const NotMarkable = enum { unread, empty };
// doc:end

// doc:begin machine
pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Load"),
    .state = State,
    .settings = Settings,
    .conditions = &.{
        .{ .name = .unloaded, .reads = &.{.state(.loaded)} },
        .{ .name = .addable, .reads = &.{.state(.loaded)}, .why = NotAddable },
        .{ .name = .markable, .reads = &.{ .state(.loaded), .state(.count) }, .why = NotMarkable },
    },
    .holds = conditions,
    .errors = &.{.{ .name = .any, .do = .to(.Shelf) }},
    .other_errors = &.{.@"Store.Failed"},
    .core_errors = &.{ .@"Form.Invalid", .@"Book.Missing" },
    .forms = &.{.{ .name = .NewBook, .type = BookFields }},
    .global = &.{.{ .name = .quit, .do = .quit }},
    .views = &.{
        .{
            .name = .Shelf,
            .kind = .main,
            .view_model = ShelfModel,
            .global = true,
            .actions = &.{
                .{ .name = .add, .do = .to(.AddBook), .when = .addable },
                .{ .name = .mark, .do = .to(.@"Op.Mark"), .payload = BookAt, .when = .markable },
                .{ .name = .reload, .do = .to(.@"Op.Load"), .when = .unloaded },
            },
        },
        .{
            .name = .AddBook,
            .kind = .dialog,
            .form = .NewBook,
            .actions = &.{
                .{ .name = .@"dialog.submit", .do = .to(.@"Op.Add"), .valid_form = true },
                .{ .name = .@"dialog.cancel", .do = .back },
            },
        },
    },
    .operations = &.{
        .{ .name = .@"Op.Load", .then = .to(.Shelf), .effects = &.{.@"Shelf.Read"} },
        .{ .name = .@"Op.Add", .then = .back, .request = Books, .effects = &.{.@"Shelf.Write"} },
        .{ .name = .@"Op.Mark", .then = .stay, .request = Books, .effects = &.{.@"Shelf.Write"} },
    },
    // Each is the last step of every call that asks for it.
    .effects = &.{
        .{ .name = .@"Shelf.Read", .result = Books, .ends_call = true },
        .{ .name = .@"Shelf.Write", .request = Books, .ends_call = true },
    },
};

/// The machine as the runtime, the host and the simulator run it.
pub const M = uim.Compiled(machine);
// doc:end

// doc:begin conditions
pub const conditions = struct {
    pub fn unloaded(loaded: bool) bool {
        return !loaded;
    }

    pub fn addable(loaded: bool) uim.Holds(NotAddable) {
        return if (loaded) .yes else .{ .no = .unread };
    }

    pub fn markable(loaded: bool, count: u32) uim.Holds(NotMarkable) {
        if (!loaded) return .{ .no = .unread };
        if (count == 0) return .{ .no = .empty };
        return .yes;
    }
};
// doc:end
