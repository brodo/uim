//! A machine of two kinds of windows, a library and a document per window, for
//! windows_sim_test.zig and windows_abi_test.zig: the start restores two
//! documents with `.openEach`, the app's actions open a document and the
//! library, and bring the library forward at its find dialog with `.openAt`; a
//! document's `rename` takes new params with `.reopen`, and its `copy` those
//! of the document after it, which the call found, with `.reopenWith`; every
//! window closes, a close while a save or a scan runs waiting for it. A document's
//! view has a form, its note, so two windows show a form at once.

const uim = @import("uim");

pub const State = struct { leavable: bool };
pub const Doc = enum { a, b, c };
/// Which document a window of the kind `Doc` shows.
pub const DocRef = struct { doc: Doc };
/// What a save writes: one shelf, which every document is on.
pub const Shelf = struct { shelf: u8 };
pub const DocState = struct { dirty: bool };
/// The form of a document's view: a note on it.
pub const Note = struct { text: ?[]const u8 = null };

const holds = struct {
    pub fn clean(dirty: bool) bool {
        return !dirty;
    }
    pub fn leavable(can: bool) bool {
        return can;
    }
};

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.Restore"),
    .state = State,
    .subject = Shelf,
    .conditions = &.{
        .{ .name = .clean, .reads = &.{.window(.dirty)} },
        .{ .name = .leavable, .reads = &.{.state(.leavable)} },
    },
    .holds = holds,
    .windows = &.{
        .{ .name = .Library, .start = .to(.LibraryView) },
        .{ .name = .Doc, .params = DocRef, .state = DocState, .start = .to(.@"Op.Load") },
    },
    .app = &.{
        .{ .name = .new, .do = .open(.Doc), .payload = DocRef },
        .{ .name = .library, .do = .open(.Library) },
        .{ .name = .find, .do = .openAt(.Library, .to(.FindDialog)) },
        .{ .name = .quit, .do = .quit },
    },
    .global = &.{.{ .name = .close, .do = .close }},
    .forms = &.{.{ .name = .Note, .type = Note }},
    .views = &.{
        .{ .name = .LibraryView, .kind = .main, .global = true, .actions = &.{
            .{ .name = .scan, .do = .to(.@"Op.Scan") },
            .{ .name = .open, .do = .open(.Doc), .payload = DocRef },
        } },
        .{ .name = .DocView, .kind = .main, .global = true, .form = .Note, .actions = &.{
            .{ .name = .save, .do = .to(.@"Op.Save") },
            .{ .name = .keep, .do = .to(.@"Op.Keep") },
            .{ .name = .rename, .do = .reopen(.Doc), .payload = DocRef },
            .{ .name = .copy, .do = .to(.@"Op.Copy") },
            .{ .name = .share, .do = .to(.Shared), .when = .clean },
            .{ .name = .trap, .do = .to(.Stuck) },
        } },
        .{ .name = .FindDialog, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Shared, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back }} },
        .{ .name = .Stuck, .kind = .dialog, .actions = &.{.{ .name = .done, .do = .back, .when = .leavable }} },
    },
    .operations = &.{
        .{ .name = .@"Op.Restore", .then = .openEach(.Doc), .effects = &.{.Read} },
        .{ .name = .@"Op.Load", .then = .to(.DocView), .params = DocRef, .effects = &.{.Read} },
        .{ .name = .@"Op.Scan", .then = .stay, .cancellable = true, .effects = &.{.Read} },
        .{ .name = .@"Op.Copy", .then = .reopenWith(.Doc), .params = DocRef, .effects = &.{.Read} },
        .{ .name = .@"Op.Save", .then = .stay, .params = DocRef, .subject = true, .effects = &.{.Write} },
        .{
            .name = .@"Op.Keep",
            .then = .stay,
            .mode = .concurrent,
            .params = DocRef,
            .subject = true,
            .effects = &.{.Write},
        },
    },
    .effects = &.{ .{ .name = .Read }, .{ .name = .Write } },
    .errors = &.{.{ .name = .any, .do = .stay }},
};

pub const M = uim.Compiled(machine);

/// The document a copy of `doc` makes: the one after it.
pub fn copyOf(doc: Doc) DocRef {
    return .{ .doc = switch (doc) {
        .a => .b,
        .b => .c,
        .c => .a,
    } };
}
