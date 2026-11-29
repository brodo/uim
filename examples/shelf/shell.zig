//! A shell of the shelf for a terminal (uim/docs/getting-started.md), through the library's typed
//! API: it builds the app core, the runtime, the executor and the host, draws each event as text
//! and sends what the person types as an action or an edit. It decides nothing: what is offered,
//! what a form says and every word come from the core.
//!
//! A command is the name of an action offered in the top view, with the number of a book for an
//! action that takes one, such as `mark 2`, or `set <field> <text>` for an edit of the form of
//! the top view. At the end of the input the shell sends the action that quits.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Core = @import("core.zig").Core;
const Store = @import("store.zig").Store;
const Rt = uim.Runtime(M);
const Host = uim.Host(M);

pub const Options = struct {
    /// Writes each command before what it led to, for a transcript of input that is not typed.
    echo: bool = false,
};

// doc:begin run
/// Runs the app on the shelf of `dir` with the commands of `in`, and draws it on `out`.
pub fn run(gpa: Allocator, io: Io, dir: Io.Dir, in: *Io.Reader, out: *Io.Writer, options: Options) !void {
    var core: Core = .init(gpa);
    defer core.deinit();
    const runtime = Rt.create(gpa, .of(&core));
    defer runtime.destroy();
    var store: Store = .{ .dir = dir };
    const routes = Host.routesOf(&.{ .@"Shelf.Read", .@"Shelf.Write" }, &store);
    var screen: Screen = .{ .io = io, .out = out };
    const host = try Host.create(gpa, io, runtime, .{ .routes = &routes, .ctx = &screen, .onEvent = Screen.onEvent });
    defer host.destroy();

    screen.waitFor(host.start());
    while (!screen.ended()) {
        const line = (in.takeDelimiter('\n') catch null) orelse {
            // The input ended: the person leaves.
            screen.waitFor(host.send(screen.windowId(), .quit, {}, null));
            continue;
        };
        if (options.echo) _ = screen.say("> {s}\n", .{line});
        if (screen.command(host, line)) |number| screen.waitFor(number);
    }
}
// doc:end

/// What the shell knows of the app: the last event it drew, as the core thread left it. The
/// core thread draws each event in `onEvent`, under the lock, and the thread that reads the
/// commands waits there until the event of its command came and no call is in flight.
const Screen = struct {
    io: Io,
    out: *Io.Writer,
    mutex: Io.Mutex = .init,
    changed: Io.Condition = .init,
    /// The number of the newest message an event answered.
    answered: u64 = 0,
    /// A call is in flight: the screen waits for the event its end leads to.
    busy: bool = false,
    /// The session finished or failed.
    over: bool = false,
    /// The window's id and its revision in the last event, which each message to it names.
    window: u64 = 0,
    revision: u64 = 0,
    /// The top view and its form in the last event.
    top: ?M.View = null,
    form: ?M.Form = null,

    // doc:begin draw
    /// Called on the core thread with each event. What it is handed lives for the call, so it
    /// draws the event here and keeps what a command needs.
    fn onEvent(ctx: ?*anyopaque, event: Host.Event, answers: Host.Answers) void {
        const s: *Screen = @ptrCast(@alignCast(ctx.?));
        s.mutex.lockUncancelable(s.io);
        defer {
            s.mutex.unlock(s.io);
            s.changed.broadcast(s.io);
        }
        s.answered = answers.number;
        switch (event) {
            .shown => |shown| s.draw(shown),
            .rejected => |r| s.print("refused: {s}\n", .{r.detail}),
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
    fn draw(s: *Screen, shown: *const Rt.Shown) void {
        const window = &shown.windows[0];
        s.window = window.id;
        s.revision = window.revision;
        s.busy = shown.running.len != 0;
        if (shown.blocking(window.id)) |call| return s.print("… {s}\n", .{call.doing});
        const top = window.top() orelse return;
        s.top = top.view;
        s.form = if (window.form) |f| f.form() else null;
        if (window.modelOf(.Shelf)) |model| {
            s.print("Shelf\n", .{});
            if (model.books.len == 0) s.print("  (no book)\n", .{});
            for (model.books, 1..) |book, n| {
                s.print("  {d}. [{s}] {s}\n", .{ n, if (book.read) "x" else " ", book.title });
            }
            if (model.problem) |problem| s.print("  ! {s}\n", .{problem});
        }
        if (window.form) |f| switch (f.checked) {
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
        for (window.withheld) |w| s.print("  {t}: {s}\n", .{ w.action, w.why });
    }
    // doc:end

    // doc:begin command
    /// Sends what `line` says, and returns the number of its message, or null for a line that
    /// says nothing the shell can send.
    fn command(s: *Screen, host: *Host, line: []const u8) ?u64 {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const word = words.next() orelse return null;
        const rest = std.mem.trim(u8, words.rest(), " ");
        s.mutex.lockUncancelable(s.io);
        const window, const revision, const form = .{ s.window, s.revision, s.form };
        s.mutex.unlock(s.io);
        if (std.mem.eql(u8, word, "set")) {
            const f = form orelse return s.say("No form is open.\n", .{});
            var parts = std.mem.tokenizeScalar(u8, rest, ' ');
            const name = parts.next() orelse return s.say("set <field> <text>\n", .{});
            const text = std.mem.trim(u8, parts.rest(), " ");
            switch (f) {
                .NewBook => inline for (comptime std.enums.values(M.FieldOf(.NewBook))) |field| {
                    if (std.mem.eql(u8, name, @tagName(field))) {
                        var fields: M.FieldsOf(.NewBook) = .{};
                        @field(fields, @tagName(field)) = text;
                        return host.edit(window, .{ .NewBook = fields }, revision);
                    }
                },
            }
            return s.say("The form has no field {s}.\n", .{name});
        }
        const action = std.meta.stringToEnum(M.Action, word) orelse return s.say("No action {s}.\n", .{word});
        switch (action) {
            inline else => |a| {
                const payload = payloadOf(M.PayloadOf(a), rest) orelse return s.say("{t} takes a number.\n", .{a});
                return host.send(window, a, payload, revision);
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
    // doc:end

    /// Waits until the event of the message `number`, or a later one, came, and no call is in
    /// flight: then the screen shows what the message led to.
    fn waitFor(s: *Screen, number: u64) void {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        while (!s.over and (s.answered < number or s.busy)) s.changed.waitUncancelable(s.io, &s.mutex);
    }

    fn ended(s: *Screen) bool {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.over;
    }

    fn windowId(s: *Screen) u64 {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        return s.window;
    }

    /// Writes to the screen under its lock, from the thread that reads the commands; null, so
    /// a command that says something sends nothing.
    fn say(s: *Screen, comptime fmt: []const u8, args: anytype) ?u64 {
        s.mutex.lockUncancelable(s.io);
        defer s.mutex.unlock(s.io);
        s.print(fmt, args);
        return null;
    }

    /// Writes to the screen; the lock is held.
    fn print(s: *Screen, comptime fmt: []const u8, args: anytype) void {
        s.out.print(fmt, args) catch {};
        s.out.flush() catch {};
    }
};
