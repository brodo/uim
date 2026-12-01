# Getting started: an app from nothing to running

This builds a small app on the library, the **shelf**: a list of books to read, where a book is
added through a dialog and marked as read, and the list is kept in a file. It has every layer an
app has: a machine, an app core, an executor that does the IO, a shell in Zig through the typed
API and one in C through the generated header, and a world for the simulator.

The code is in [`examples/shelf/`](../examples/shelf/), and every block below is a part of a file
there as it is: `zig build test` runs `examples/doc_test.zig`, which fails where a block and its
file differ. The line above each block names the file and the part.

```bash
cd uim
zig build shelf-tests   # the example's tests alone, and this doc's check
zig build shelf         # the shell in Zig, on shelf.txt of the folder it runs in
zig build shelf-c       # the shell in C, on the same file
```

- [1. The machine](#1-the-machine)
- [2. The app core](#2-the-app-core)
- [3. The executor](#3-the-executor)
- [4. A shell in Zig](#4-a-shell-in-zig)
- [5. Tests](#5-tests)
- [6. A shell over the C ABI](#6-a-shell-over-the-c-abi)
- [7. Where to go from here](#7-where-to-go-from-here)

A project that uses the library depends on the package and imports its module, as
[README.md](../README.md) shows under "Use in a project"; the example is built by the library's
own `build.zig`, which does the same with the module it declares.

## 1. The machine

The machine is the app's user interface as data: its views, the actions each view takes, the
operations those actions run and the effects, the pieces of IO, an operation asks for. It is one
Zig value of the type `uim.Machine`, and the types of everything it describes are plain Zig
types ([ui-machine-format.md](ui-machine-format.md) is the whole format).

The types come first. `State` is what the conditions read, `ShelfModel` what a shell draws,
`BookFields` the form of a new book, with a label for each field, and the two enums the reasons
a condition gives when an action is withheld:

<!-- shelf: machine.zig types -->
```zig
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
```

Then the machine. It starts by reading the shelf (`Op.Load`), and goes on to the view `Shelf`.
`Shelf` is a main view, the bottom of the window's stack of views; `AddBook` is a dialog over it,
with the form `NewBook`. Each action names where it goes (`do`) and the condition it is offered
under (`when`). An operation is blocking unless it says otherwise: while its call runs, the window
takes no action but the one that quits. An error of any operation goes to `Shelf`, which holds
it, so its view model can say what went wrong:

<!-- shelf: machine.zig machine -->
```zig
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
```

`uim.Compiled(machine)` checks the machine when the app is compiled: a target that names no view,
a view no way reaches, a param a view needs that no way supplies, a condition whose function
takes other types than what it reads, and many more are compile errors that say where the
mistake is ([ui-machine-format.md](ui-machine-format.md), section 9). `M` is what everything else
is generic over: its enums (`M.View`, `M.Action`, `M.Operation`, `M.Effect`, …) and the type of
each case (`M.ViewModelOf(view)`, `M.PayloadOf(action)`, `M.RequestOf(effect)`, …).

A condition is a function of what it reads, in the namespace `holds` names. One that names its
reasons (`why`) returns `uim.Holds(Why)`: where it gives `.no`, the action is *withheld*, and the
event says why in the app's words, which a shell shows as the help of the disabled control:

<!-- shelf: machine.zig conditions -->
```zig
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
```

Why `loaded` at all: a shelf that could not be read shows no book, and a book added then would be
written over the file's books. The machine keeps that out, and the simulator's world holds it
(section 5).

## 2. The app core

The app core is the project's pure part: the model and the hooks the runtime calls. It does no IO
and reads no clock: what it learns of the world comes in as the outcome of an effect. Its file
names what the blocks below use: `shelf`, the file of the machine, with its types and `M`; `Rt`,
the runtime on that machine, whose types are those of the hooks (`Rt.Running`, `Rt.Call(op)`,
…); `Allocator`, of what a hook allocates in; and `must`, which a hook allocates with, as it
can't fail: it ends the process where memory runs out:

<!-- shelf: core.zig imports -->
```zig
const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Rt = uim.Runtime(M);
const must = uim.must;
```

Its model here is the books as the app last read or wrote them, and the values of the forms,
which a `uim.FormStore(M)` holds:

<!-- shelf: core.zig model -->
```zig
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
```

The runtime calls `Runtime(M).App.of(&core)`'s hooks by their names; which ones a machine needs,
and when each is called, is in [hooks.md](hooks.md). `App.of` checks at compile time that the core
has the hooks its machine needs, and that a hook that only reads takes `*const Core`.

The **reading hooks** build what the runtime and the shell read: the live state, a view model for
each open view, what the form says of its fields, the words of a withheld action and of a call in
flight. Each is called for one view, form, condition or operation, known at compile time, with
the types of that one, so a view model of another view doesn't compile. What one allocates comes
from the arena it is handed, which lives as long as the event:

<!-- shelf: core.zig reading -->
```zig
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
```

A field that is not valid is one of two: in `error`, with words to show, or `quiet`, with
nothing to say yet, as a title never typed. Either keeps the submit from being offered; a submit
sent all the same is refused by the form, and the dialog stays.

The **hooks of a call** are where an operation happens. When the machine reaches an operation,
the runtime makes a call of it and asks `prepare` for its request once: what the call is to do,
with every value it needs, made from the model as it is now. Then `step` orders the call's steps:
it is asked for the first with `last` null and answers with the request of an effect, `done`, or
an error; once the effect ended it is handed how, folds that into the model and answers again.
`last` is a union of the effects the operation lists, so `step` switches over them without a
default:

<!-- shelf: core.zig calls -->
```zig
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
```

`prepare` makes the whole request in the arena it is handed, the call's: a title that pointed
into the form would change under the call with the next edit, which a person may type while the
write runs. The simulator found that, in a session that edited the form while the write ran.
`call.action` is a union of the actions that can
reach the operation, each with its payload, so `call.action.mark` is the `BookAt` the shell sent.

The **hooks of views and forms** set up and discard what belongs to an open view. A dialog's form
opens with it and closes with it, and each edit the shell sends is merged into the store:

<!-- shelf: core.zig views -->
```zig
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
```

## 3. The executor

An executor does one piece of IO and decides nothing: which step follows which is the app core's.
The host runs it on a thread of its `Io`, with a *job* that holds a copy of the effect's request
and an arena that lives as long as the job. One that serves many effects takes the effect at
compile time, so its request and its result are of that effect's types; it fails an effect with
`job.fail`, with an error of the machine:

<!-- shelf: store.zig store -->
```zig
pub const Store = struct {
    dir: std.Io.Dir,
    sub_path: []const u8 = "shelf.txt",

    /// Runs either effect: `effect` is known at compile time, and so are the types of its
    /// request and its result.
    pub fn run(s: *Store, comptime effect: M.Effect, job: *Job, request: M.RequestOf(effect)) !M.ResultOf(effect) {
        switch (effect) {
            .@"Shelf.Read" => {
                const text = s.dir.readFileAlloc(job.io, s.sub_path, job.arena, .limited(1 << 20)) catch |e|
                    switch (e) {
                        error.FileNotFound => return .{ .books = &.{} },
                        else => return job.fail(.@"Store.Failed", @errorName(e)),
                    };
                return .{ .books = try parse(job.arena, text) };
            },
            .@"Shelf.Write" => {
                const text = try format(job.arena, request.books);
                s.dir.writeFile(job.io, .{ .sub_path = s.sub_path, .data = text }) catch |e|
                    return job.fail(.@"Store.Failed", @errorName(e));
            },
        }
    }
};
```

`error.Canceled` ends the effect with `Cancelled`, and any other error it returns with `Internal`.

An executor is told to stop when its call is cancelled or replaced, its window closes, the app
quits or the host is destroyed: `job.isCancelled()` turns true, and a `cancel(job: *Job) void`
the executor declares is called once, from another thread while `run` runs, to wake what it
waits on. What stopping means is the executor's: the store writes one small file, so it reads
neither and goes on to the end. At `destroy` the host also cancels the tasks of its `Io` that
run the executors, so one blocked in an `Io` call returns `error.Canceled`, and waits for them
([architecture.md](architecture.md), section 6.4).

An effect no executor is routed to is
the shell's: the host hands it to the shell, which runs it and reports how it ended, as a
clipboard or a file picker is run ([architecture.md](architecture.md), section 3).

## 4. A shell in Zig

A shell draws what the core shows and reports what the person does; it decides nothing. This one
runs in a terminal and is written in Zig against the typed API, so it sends each action with its
payload as Zig values. It builds the four parts and starts the session:

<!-- shelf: shell.zig run -->
```zig
/// Runs the app on the shelf of `dir` with the commands of `in`, and draws it on `out`.
pub fn run(gpa: Allocator, io: Io, dir: Io.Dir, in: *Io.Reader, out: *Io.Writer, options: Options) !void {
    var core: Core = .init(gpa);
    defer core.deinit();
    const runtime = Rt.create(gpa, .of(&core));
    defer runtime.destroy();
    var store: Store = .{ .dir = dir };
    const routes = Host.routesOf(&.{ .@"Shelf.Read", .@"Shelf.Write" }, &store);
    const host = try Host.create(gpa, io, runtime, .{ .routes = &routes });
    defer host.destroy();
    const driver = host.driver(.none);
    defer driver.destroy();

    var screen: Screen = .{ .out = out, .driver = driver };
    try screen.show(try driver.start());
    while (!screen.over) {
        const line = (in.takeDelimiter('\n') catch null) orelse {
            // The input ended: the person leaves.
            try screen.show(try driver.send(screen.window, .quit, {}, null));
            continue;
        };
        if (options.echo) screen.print("> {s}\n", .{line});
        try screen.show(try screen.command(line));
    }
}
```

The **runtime** (`uim.Runtime(M)`) runs the machine on the app core; it is synchronous and not
thread-safe. The **host** (`uim.Host(M)`) owns it from `create` to `destroy`: a core thread that
handles one message at a time from a mailbox and runs each effect on its executor. A message
function (`start`, `send`, `edit`, …) only queues the message and returns its number. A GUI shell
passes an `onEvent` callback, which the core thread calls with every event, and its UI thread draws
each as it comes.

A shell in a terminal reads a command, and draws what it led to before it reads the next: it waits.
It does so with a **driver** of the host, `host.driver(timeout)`, which has the host's message
functions: `driver.send(window, action, payload, revision)` queues the message as `host.send`
does, and returns the event of the message itself instead of its number, a `rejected` one where
the core refused it. An action that begins a call is answered at
once, with the call in flight; what the call led to comes in a later event, so the shell then
waits until the host is idle, every job ended, with `driver.waitUntil(.idle)`, which returns the
newest event no wait returned yet, or null. `driver.waitForEnd(id)` waits for the end of one call.
What a wait returns lives until the next.

The shell draws each event it is handed and keeps what its commands need: the window's id and
revision, and the form of the top view. Every event is a whole picture: each open view with its
view model, the actions it offers, those it withholds with their words and its form, the
actions the window takes, and the calls in flight with what they are doing:

<!-- shelf: shell.zig draw -->
```zig
    /// Draws what a message led to, then waits until the host is idle, every job ended, and
    /// draws what the jobs led to, if anything.
    fn show(s: *Screen, event: ?Host.Event) !void {
        if (event) |e| s.draw(e);
        if (try s.driver.waitUntil(.idle)) |e| s.draw(e);
    }

    /// Draws an event, and keeps what a command needs.
    fn draw(s: *Screen, event: Host.Event) void {
        switch (event) {
            .shown => |shown| s.drawWindow(shown),
            .rejected => |r| s.print("refused ({t}): {s}\n", .{ r.reason, r.detail }),
            .finished => {
                s.over = true;
                s.print("Goodbye.\n", .{});
            },
            .failed => |f| {
                s.over = true;
                s.print("The app failed: {s}\n", .{f.cause});
            },
        }
    }

    /// Draws the one window of the machine: a call in flight, or its views, the top one last,
    /// with what it offers and what it withholds, and why.
    fn drawWindow(s: *Screen, shown: *const Rt.Shown) void {
        const window = &shown.windows[0];
        s.window = window.id;
        s.revision = window.revision;
        if (shown.blocking(window.id)) |call| return s.print("… {s}\n", .{call.doing});
        const top = window.top() orelse return;
        s.form = if (top.form) |f| f.form() else null;
        if (window.modelOf(.Shelf)) |model| {
            s.print("Shelf\n", .{});
            if (model.books.len == 0) s.print("  (no book)\n", .{});
            for (model.books, 1..) |book, n| {
                s.print("  {d}. [{s}] {s}\n", .{ n, if (book.read) "x" else " ", book.title });
            }
            if (model.problem) |problem| s.print("  ! {s}\n", .{problem});
        }
        if (top.form) |f| switch (f.checked) {
            .NewBook => |checked| {
                s.print("New book\n", .{});
                inline for (comptime std.enums.values(M.FieldOf(.NewBook))) |field| {
                    const value = @field(checked.fields, @tagName(field)) orelse "";
                    s.print("  {s}: \"{s}\"", .{ M.labelOf(.NewBook, field).?, value });
                    if (@field(checked.errors, @tagName(field))) |e| s.print(" ({s})", .{e});
                    s.print("\n", .{});
                }
            },
        };
        s.print("  offers:", .{});
        for (window.actions) |action| s.print(" {t}", .{action});
        s.print("\n", .{});
        for (top.withheld) |w| s.print("  {t}: {s}\n", .{ w.action, w.why });
    }
```

The machine names no windows, so the event has one, which the start opens. A window that waits
for a blocking call before its first view, as at the start, has an empty stack, and
`shown.blocking(window.id)` is the call it waits for. A view under the dialog stays on screen and
is drawn from its own entry (`window.modelOf(.Shelf)` finds it wherever it is in the stack).

A command is the name of an action, which `send` takes at compile time with its payload as
`M.PayloadOf(action)`, or `set <field> <text>`, an edit of the form of the top view. Each message
to the window names the revision of the event the person acted on: one sent for a stack of views
that changed since is refused as stale, so a second press can't hit the dialog that opened in
between:

<!-- shelf: shell.zig command -->
```zig
    /// Sends what `line` says, and returns the event it led to, or null for a line that says
    /// nothing the shell can send.
    fn command(s: *Screen, line: []const u8) Host.WaitError!?Host.Event {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const word = words.next() orelse return null;
        const rest = std.mem.trim(u8, words.rest(), " ");
        if (std.mem.eql(u8, word, "set")) {
            const f = s.form orelse return s.say("No form is open.\n", .{});
            var parts = std.mem.tokenizeScalar(u8, rest, ' ');
            const name = parts.next() orelse return s.say("set <field> <text>\n", .{});
            const text = std.mem.trim(u8, parts.rest(), " ");
            switch (f) {
                .NewBook => inline for (comptime std.enums.values(M.FieldOf(.NewBook))) |field| {
                    if (std.mem.eql(u8, name, @tagName(field))) {
                        var fields: M.FieldsOf(.NewBook) = .{};
                        @field(fields, @tagName(field)) = text;
                        return s.driver.edit(s.window, .{ .NewBook = fields }, s.revision);
                    }
                },
            }
            return s.say("The form has no field {s}.\n", .{name});
        }
        const action = std.meta.stringToEnum(M.Action, word) orelse return s.say("No action {s}.\n", .{word});
        switch (action) {
            inline else => |a| {
                const payload = payloadOf(M.PayloadOf(a), rest) orelse return s.say("{t} takes a number.\n", .{a});
                return s.driver.send(s.window, a, payload, s.revision);
            },
        }
    }

    /// The payload of an action of the type `P`, from the words after its name.
    fn payloadOf(comptime P: type, words: []const u8) ?P {
        if (P == void) return {};
        if (P == shelf.BookAt) {
            const n = std.fmt.parseInt(u32, words, 10) catch return null;
            if (n == 0) return null;
            return .{ .index = n - 1 };
        }
        @compileError("the shell sends no payload of " ++ @typeName(P));
    }
```

The shell doesn't check whether an action is offered before it sends it: the core refuses one
that is not, with a `rejected` event, and a GUI shell offers only the event's `actions` as enabled
controls. A session in the terminal (`zig build shelf`), with each command before what it led to:

```text
… Reading the shelf…
Shelf
  (no book)
  offers: quit add
  mark: The shelf has no book yet.
> add
Shelf
  (no book)
New book
  Title: ""
  offers: quit dialog.cancel
> set title Dune
Shelf
  (no book)
New book
  Title: "Dune"
  offers: quit dialog.submit dialog.cancel
> dialog.submit
… Saving the shelf…
Shelf
  1. [ ] Dune
  offers: quit add mark
```

## 5. Tests

Most tests of an app are **journeys** of its app core: the test is the shell and the executor at
once, drives the runtime one message after another, checks each effect a call asks for and hands
it the outcome. They need no IO and no threads, and say the order of the effects outright. A
journey passes `null` for the revision, which checks none:

<!-- shelf: shelf_test.zig journey -->
```zig
test "a book added is written after the books the shelf holds" {
    var core: Core = .init(gpa);
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const window = uim.runtime.main_window;

    // The start reads the shelf: the window waits, with no view yet.
    try expect(rt.start().shown.blocking(window) != null);
    const read = rt.takeStarted()[0];
    const dune: []const shelf.Book = &.{.{ .title = "Dune", .read = true }};
    _ = rt.resolve(read.call.id, read.step, .{ .result = .{ .@"Shelf.Read" = .{ .books = dune } } });

    _ = rt.send(window, .add, {}, null);
    _ = rt.edit(window, .{ .NewBook = .{ .title = " Emma " } }, null);
    const saving = rt.send(window, .@"dialog.submit", {}, null).shown;
    try expectEqualStrings("Saving the shelf…", saving.blocking(window).?.doing);

    // One write, of both books: the new one last, without the spaces around its title.
    const write = rt.takeStarted()[0];
    const books = write.effect.?.@"Shelf.Write".books;
    try expectEqual(2, books.len);
    try expectEqualStrings("Emma", books[1].title);

    const shown = rt.resolve(write.call.id, write.step, .{ .result = .{ .@"Shelf.Write" = {} } }).shown;
    try expectEqual(.Shelf, shown.windows[0].top().?.view);
    try expectEqual(2, shown.windows[0].modelOf(.Shelf).?.books.len);
}
```

Every message returns its event, valid until the next message, and `takeStarted` hands out the
effects the message asked for, each with the id of its call and its step. `uim.runtime.main_window`
is the id of the one window of a machine that names none.

The executor is tested on its own with a job of the host's for tests (`Host(M).TestJob(effect)`,
in `shelf_test.zig`), and the shell on a transcript: `transcript.in` holds the commands, and
`transcript.out` what the shell must draw of them, which the shell in C of section 6 draws too:

<!-- shelf: shelf_test.zig transcript -->
```zig
// The shell's commands, and what it draws of them, which the shell in C draws too (build.zig).
test "the shell draws what each command led to" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var in: std.Io.Reader = .fixed(@embedFile("transcript.in"));
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try shell.run(gpa, io, tmp.dir, &in, &out.writer, .{ .echo = true });
    try expectEqualStrings(@embedFile("transcript.out"), out.written());
    var buffer: [64]u8 = undefined;
    try expectEqualStrings("x Dune\n", try tmp.dir.readFile(io, "shelf.txt", &buffer));
}
```

A journey tests the paths someone thought of. The **simulator** runs sessions nobody wrote,
through a host, with a fake of the world in place of the executor, and checks after every event
what must always hold: of the shelf, that no write leaves out a book of the file, and that a
shelf that was read shows what the file holds once nothing is in flight. It found the request
that pointed into the form; with `loaded` taken out of the machine, a script of a failed read, a
book added and its write finds the books written over. [simulation.md](simulation.md) writes the
shelf's world step by step.

A test of every project lists the stacks of views a window can hold, and fails where one is
deeper than the machine's `max_depth`: `try uim.stacks.expectBounded(M);`.

## 6. A shell over the C ABI

A shell that is not written in Zig, in Swift, C# or C with GTK, calls the core through its C ABI.
The core is then a library the project builds: `uim.abi.exportAll(Project, prefix)` exports the C
functions, and the project type says how a core is made of the settings a shell passes:

<!-- shelf: abi.zig project -->
```zig
/// What the C ABI makes of the settings a shell creates the core with: the app core and the
/// executor of its effects, on the folder the settings name.
const Project = struct {
    gpa: Allocator,
    io: std.Io,
    folder: std.Io.Dir,
    core: Core,
    store: Store,
    table: [2]Host.Route,

    pub const machine = M;

    pub fn create(gpa: Allocator, io: std.Io, settings: M.Settings) !*Project {
        const p = try gpa.create(Project);
        errdefer gpa.destroy(p);
        const folder = try std.Io.Dir.cwd().openDir(io, settings.folder, .{});
        p.* = .{
            .gpa = gpa,
            .io = io,
            .folder = folder,
            .core = .init(gpa),
            .store = .{ .dir = folder },
            .table = undefined,
        };
        p.table = Host.routesOf(&.{ .@"Shelf.Read", .@"Shelf.Write" }, &p.store);
        return p;
    }

    pub fn destroy(p: *Project) void {
        p.core.deinit();
        p.folder.close(p.io);
        p.gpa.destroy(p);
    }

    pub fn app(p: *Project) uim.Runtime(M).App {
        return .of(&p.core);
    }

    pub fn routes(p: *Project) []const Host.Route {
        return &p.table;
    }
};

comptime {
    uim.abi.exportAll(Project, "shelf");
}
```

The C ABI builds the runtime and the host itself, on an `Io` of its own; the project gives the
app core and the executors. What a project type must and may declare is in
[architecture.md](architecture.md), section 6.5: the shelf runs both effects in the core, so it
has `routes` and no `sourceRoutes`, and its allocator is the default. The core reads nothing of
the process it runs in: what it needs of the shell's world, here the folder, is a field of the
machine's `settings`, which the shell fills.

A project's build writes the header of its machine with `addMachineHeader` (README.md, "Use in a
project"); the example's build does the same with the library's own `headerOf`, and compiles
`shell.c` on `shelf.h` and the core as a static library. What a shell over the C ABI does
otherwise than the shell in Zig is four things.

**It creates the core with settings, then starts it with the callbacks**, whose context can be the
object that owns the core. Where it makes no core, `shelf_create` returns `NULL` and says why in
the `shelf_create_failure` the shell passes: a kind the shell words, and a sentence for a log.
Every message function returns the number of its message, as the host's do. The C ABI has no
driver, so this shell waits on its own: `wait_for` waits, under a lock of the shell's, for the
event that answers that number in `event->answers`, and for the calls in flight to end:

<!-- shelf: shell.c c-start -->
```c
    settings.folder = argv[1];
    core = shelf_create(&settings, &why);
    if (core == NULL) {
        /* The kind is what a person is told; the text, for a log, says more. */
        if (why.kind == SHELF_CREATE_FAILURE_PROJECT) {
            fprintf(stderr, "The folder %s can't be opened (%s).\n", argv[1], why.text);
        } else {
            fprintf(stderr, "The shelf can't start: %s\n", why.text);
        }
        return 1;
    }
    /* No effect, stop or run of the shell's: the core runs every effect itself. */
    wait_for(&s, shelf_start(core, on_event, NULL, NULL, NULL, &s));
```

**An event is the shell's until it releases it**, so a shell with a UI thread hands the event
there and releases it once it drew a newer one. Values are C structs, which the header's typed
functions read by view, form and effect, `NULL` for another one: `shelf_shown_Shelf(window)` is
the view model of `Shelf` wherever it is in the stack, `shelf_form_NewBook(window)` the fields of
the form, `shelf_NewBook_label(field)` a label, `shelf_rejected_reason_name(reason)` the reason
of a refusal. An optional is a `has_x` flag before its value, and
a list a pointer and a count:

<!-- shelf: shell.c c-draw -->
```c
/* Draws the one window of a shown event: a call in flight, or its views, with what it offers and
 * what it withholds, and why. The lock is held. */
static void draw(screen *s, const shelf_event *event) {
    const shelf_window *window = &event->shown->windows[0];
    const shelf_running *call = shelf_blocking(event, window->id);
    const shelf_ShelfModel *model = shelf_shown_Shelf(window);
    const shelf_BookFields *fields = shelf_form_NewBook(window);
    const shelf_open_view *top = shelf_top(window);
    size_t i;
    s->window = window->id;
    s->revision = window->revision;
    s->busy = event->shown->running_len != 0;
    if (call) {
        printf("\xE2\x80\xA6 %s\n", call->doing);
        return;
    }
    if (top == NULL) return;
    if (model) {
        printf("Shelf\n");
        if (model->books_len == 0) printf("  (no book)\n");
        for (i = 0; i < model->books_len; i++)
            printf("  %zu. [%s] %s\n", i + 1, model->books[i].read ? "x" : " ", model->books[i].title);
        if (model->has_problem) printf("  ! %s\n", model->problem);
    }
    if (fields) {
        const char *error = shelf_NewBook_error(top->form, SHELF_NewBook_title);
        printf("New book\n  %s: \"%s\"", shelf_NewBook_label(SHELF_NewBook_title),
               fields->has_title ? fields->title : "");
        if (error) printf(" (%s)", error);
        printf("\n");
    }
    printf("  offers:");
    for (i = 0; i < window->actions_len; i++) printf(" %s", shelf_action_name(window->actions[i]));
    printf("\n");
    for (i = 0; i < top->withheld_len; i++)
        printf("  %s: %s\n", shelf_action_name(top->withheld[i].action_id), top->withheld[i].why);
}

/* Called on the core thread with each event, which is the shell's until it releases it. A shell
 * with a UI thread hands the event there; this one draws it here, under its lock. */
static void on_event(void *ctx, const shelf_event *event) {
    screen *s = (screen *)ctx;
    pthread_mutex_lock(&s->mutex);
    s->answered = event->answers.number;
    switch (event->type) {
    case SHELF_EVENT_SHOWN: draw(s, event); break;
    case SHELF_EVENT_REJECTED:
        printf("refused (%s): %s\n", shelf_rejected_reason_name(event->rejected->reason), event->rejected->detail);
        break;
    case SHELF_EVENT_FINISHED:
        s->over = 1;
        printf("Goodbye.\n");
        break;
    case SHELF_EVENT_FAILED:
        s->over = 1;
        printf("The app failed: %s\n", event->failed->cause);
        break;
    }
    fflush(stdout);
    pthread_cond_broadcast(&s->changed);
    pthread_mutex_unlock(&s->mutex);
    shelf_release_event(event);
}
```

**It sends with the typed functions** of the header, one per action, `shelf_send_<action>` with
the action's payload as its struct, and one per field of each form, `shelf_edit_<Form>_<field>`.
A window is named by the id the event gave it, and a message the core can't read is refused as
`unreadable`:

<!-- shelf: shell.c c-command -->
```c
/* Sends what `line` says, with the typed functions of the header, and returns the number of its
 * message, or 0 for a line that says nothing the shell can send. */
static uint64_t command(shelf_core *core, screen *s, const char *line) {
    shelf_window_id window;
    uint64_t revision;
    pthread_mutex_lock(&s->mutex);
    window = s->window;
    revision = s->revision;
    pthread_mutex_unlock(&s->mutex);
    if (strcmp(line, "add") == 0) return shelf_send_add(core, window, revision);
    if (strcmp(line, "reload") == 0) return shelf_send_reload(core, window, revision);
    if (strcmp(line, "dialog.submit") == 0) return shelf_send_dialog_submit(core, window, revision);
    if (strcmp(line, "dialog.cancel") == 0) return shelf_send_dialog_cancel(core, window, revision);
    if (strcmp(line, "quit") == 0) return shelf_send_quit(core, window, revision);
    if (strncmp(line, "set title ", 10) == 0) return shelf_edit_NewBook_title(core, window, revision, line + 10);
    if (strncmp(line, "mark ", 5) == 0) {
        shelf_BookAt at;
        long n = strtol(line + 5, NULL, 10);
        if (n < 1) return 0;
        at.index = (uint32_t)(n - 1);
        return shelf_send_mark(core, window, revision, &at);
    }
    return 0;
}
```

**It destroys the core** after `finished`, from its own thread and not from a callback; the
events it still holds stay valid until it releases them.

Everything a shell on a new platform has to do, a GTK or an iOS one among them, is the checklist
of [shells.md](shells.md); the header and every function of the ABI are in
[architecture.md](architecture.md), section 6.5.

## 7. Where to go from here

- [hooks.md](hooks.md): every hook of the app core, its signature, when it is called and what it
  may do
- [simulation.md](simulation.md): the simulator, and how to write a world, on the shelf's
- [shells.md](shells.md): what a shell on a new platform has to do
- [ui-machine-format.md](ui-machine-format.md): the whole format of a machine, with windows,
  routes, operation modes, tasks, sources, projections and what the checks refuse
- [architecture.md](architecture.md): the layers, the message cycle, threads, the host, the C ABI
  and the message log
