//! The app core of the shelf (uim/docs/getting-started.md): the model, which is the books as the
//! app last read or wrote them and the values of the forms, and the hooks the runtime calls. It
//! does no IO: a read and a write of the shelf are effects, which an executor runs.

// doc:begin imports
const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Rt = uim.Runtime(M);
const must = uim.must;
// doc:end

// doc:begin model
pub const Core = struct {
    gpa: Allocator,
    /// Whether the shelf was read.
    loaded: bool = false,
    /// The books as the app last read or wrote them, in `books_arena`.
    books: []const shelf.Book = &.{},
    books_arena: std.heap.ArenaAllocator,
    /// The values of the forms of the open views.
    forms: uim.FormStore(M),

    pub fn init(gpa: Allocator) Core {
        return .{ .gpa = gpa, .books_arena = .init(gpa), .forms = .init(gpa) };
    }

    pub fn deinit(c: *Core) void {
        c.forms.deinit();
        c.books_arena.deinit();
    }

    /// Takes `books` as the shelf: a copy, as they live in a call that ends.
    fn keep(c: *Core, books: []const shelf.Book) void {
        var next: std.heap.ArenaAllocator = .init(c.gpa);
        const copy = uim.typed.clone(next.allocator(), books);
        c.books_arena.deinit();
        c.books_arena = next;
        c.books = copy;
        c.loaded = true;
    }
    // doc:end

    // doc:begin reading
    pub fn state(c: *const Core, _: Allocator, _: []const Rt.Running) M.State {
        return .{ .loaded = c.loaded, .count = @intCast(c.books.len) };
    }

    pub fn viewModel(
        c: *const Core,
        a: Allocator,
        comptime view: M.View,
        _: M.WindowRef,
        _: M.ViewParamsOf(view),
        err: M.ErrorHeld(view),
        _: []const Rt.Running,
    ) M.ViewModelOf(view) {
        return switch (view) {
            .Shelf => .{
                .books = uim.typed.clone(a, c.books),
                .problem = if (err) |e| problemOf(a, e) else null,
            },
            .AddBook => {},
        };
    }

    /// The error the shelf holds, in the app's words: a switch over the operations whose error
    /// routes open the shelf, so one that newly does doesn't compile until it is worded.
    fn problemOf(a: Allocator, e: M.ErrorOf(.Shelf)) []const u8 {
        const what = switch (e.op) {
            .@"Op.Load" => "The shelf could not be read",
            .@"Op.Add" => "The book could not be added",
            .@"Op.Mark" => "The book could not be marked",
        };
        if (e.cause.len == 0) return must(std.fmt.allocPrint(a, "{s}.", .{what}));
        return must(std.fmt.allocPrint(a, "{s}: {s}.", .{ what, e.cause }));
    }

    pub fn validate(c: *const Core, _: Allocator, comptime form: M.Form, _: M.WindowRef) Rt.Checked(form) {
        switch (form) {
            .NewBook => {
                const fields = c.forms.get(.NewBook) orelse return .{ .fields = .{}, .quiet = .{ .title = true } };
                var checked: Rt.Checked(form) = .{ .fields = fields };
                if (fields.title) |typed| {
                    if (titleOf(typed) == null) checked.errors.title = "A book has a title of one line.";
                } else checked.quiet.title = true; // nothing typed yet: not valid, and nothing to say
                return checked;
            },
        }
    }

    pub fn whyNot(
        _: *const Core,
        _: Allocator,
        comptime condition: M.Condition,
        _: M.WindowRef,
        reason: M.ReasonOf(condition),
        _: M.Action,
    ) []const u8 {
        return switch (condition) {
            .addable => switch (reason) {
                .unread => "The shelf is not read yet.",
            },
            .markable => switch (reason) {
                .unread => "The shelf is not read yet.",
                .empty => "The shelf has no book yet.",
            },
            else => comptime unreachable,
        };
    }

    pub fn doing(_: *const Core, _: Allocator, comptime op: M.Operation, _: Rt.Call(op)) []const u8 {
        return switch (op) {
            .@"Op.Load" => "Reading the shelf…",
            .@"Op.Add", .@"Op.Mark" => "Saving the shelf…",
        };
    }
    // doc:end

    // doc:begin calls
    /// The request of a call, made once from the model. `a` lives as long as the call, and the
    /// request is the call's: it is made in `a`, as the model and the form may change before the
    /// call ends.
    pub fn prepare(c: *const Core, a: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op) {
        switch (op) {
            .@"Op.Load" => return .{ .request = {} },
            .@"Op.Add" => {
                // The form is checked again: the request is made of what it holds now.
                const fields = c.forms.get(.NewBook) orelse return .{ .fail = .of(.@"Form.Invalid", "") };
                const title = titleOf(fields.title orelse "") orelse return .{ .fail = .of(.@"Form.Invalid", "") };
                const books = must(a.alloc(shelf.Book, c.books.len + 1));
                for (books[0..c.books.len], c.books) |*book, kept| book.* = uim.typed.clone(a, kept);
                books[c.books.len] = .{ .title = must(a.dupe(u8, title)), .read = false };
                return .{ .request = .{ .books = books } };
            },
            .@"Op.Mark" => {
                const at = call.action.mark.index;
                if (at >= c.books.len) return .{ .fail = .of(.@"Book.Missing", "no such book") };
                const books = must(a.alloc(shelf.Book, c.books.len));
                for (books, c.books) |*book, kept| book.* = uim.typed.clone(a, kept);
                books[at].read = !books[at].read;
                return .{ .request = .{ .books = books } };
            },
        }
    }

    pub fn step(
        c: *Core,
        _: Allocator,
        comptime op: M.Operation,
        call: Rt.StepCall(op),
        last: ?M.Last(op),
    ) M.Next(op) {
        switch (op) {
            .@"Op.Load" => {
                const ended = last orelse return .{ .@"Shelf.Read" = {} };
                switch (ended) {
                    .@"Shelf.Read" => |read| switch (read) {
                        .result => |found| {
                            c.keep(found.books);
                            return .done;
                        },
                        .failure => |err| return .{ .fail = err },
                    },
                }
            },
            .@"Op.Add", .@"Op.Mark" => {
                const ended = last orelse return .{ .@"Shelf.Write" = call.request };
                switch (ended) {
                    .@"Shelf.Write" => |wrote| switch (wrote) {
                        .result => {
                            c.keep(call.request.books);
                            return .done;
                        },
                        .failure => |err| return .{ .fail = err },
                    },
                }
            },
        }
    }
    // doc:end

    // doc:begin views
    pub fn onOpen(
        c: *Core,
        comptime view: M.View,
        _: M.WindowRef,
        params: M.ViewParamsOf(view),
        _: M.ErrorHeld(view),
    ) void {
        c.forms.openFor(view, params);
    }

    pub fn onClose(c: *Core, comptime view: M.View, _: M.WindowRef, _: M.ViewParamsOf(view)) void {
        if (comptime M.formOf(view)) |form| c.forms.close(form);
    }

    pub fn edit(c: *Core, comptime form: M.Form, _: M.WindowRef, fields: M.FieldsOf(form)) void {
        c.forms.edit(form, fields);
    }
    // doc:end
};

/// The title a book takes from what was typed: without the spaces around it, of one line and not
/// empty, or null.
pub fn titleOf(typed: []const u8) ?[]const u8 {
    const title = std.mem.trim(u8, typed, " \t\r");
    if (title.len == 0 or std.mem.indexOfScalar(u8, title, '\n') != null) return null;
    return title;
}
