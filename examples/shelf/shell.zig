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
// doc:end

/// What the shell knows of the app: what it needs of the last event it drew to send a command.
const Screen = struct {
    out: *Io.Writer,
    driver: *Host.Driver,
    /// The session finished or failed.
    over: bool = false,
    /// The window's id and its revision in the last event, which each message to it names.
    window: u64 = 0,
    revision: u64 = 0,
    /// The form of the top view in the last event.
    form: ?M.Form = null,

    // doc:begin draw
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
        if (window.top() == null) return;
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
    // doc:end

    /// Writes what a command says instead of sending it; null, so it led to no event.
    fn say(s: *Screen, comptime fmt: []const u8, args: anytype) ?Host.Event {
        s.print(fmt, args);
        return null;
    }

    fn print(s: *Screen, comptime fmt: []const u8, args: anytype) void {
        s.out.print(fmt, args) catch {};
        s.out.flush() catch {};
    }
};
