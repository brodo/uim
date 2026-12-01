//! The tests of the shelf (uim/docs/getting-started.md): journeys of the app core, the store on a
//! folder of its own, the terminal shell on a transcript, and the simulator on the world.

const std = @import("std");
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Core = @import("core.zig").Core;
const Store = @import("store.zig").Store;
const shell = @import("shell.zig");
const world = @import("world.zig");
const Rt = uim.Runtime(M);
const Host = uim.Host(M);
const S = uim.sim.Simulation(M);
const gpa = std.testing.allocator;
const io = std.testing.io;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "the stacks a window can hold are within max_depth" {
    try uim.stacks.expectBounded(M);
}

// doc:begin journey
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
// doc:end

test "a shelf that could not be read is written over by nothing, and is read again" {
    var core: Core = .init(gpa);
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const window = uim.runtime.main_window;

    _ = rt.start();
    const read = rt.takeStarted()[0];
    const failed = rt.resolve(read.call.id, read.step, .{ .failure = .of(.@"Store.Failed", "AccessDenied") }).shown;
    const w = &failed.windows[0];
    try expectEqualStrings("The shelf could not be read: AccessDenied.", w.modelOf(.Shelf).?.problem.?);
    try expect(std.mem.indexOfScalar(M.Action, w.actions, .reload) != null);
    const withheld = w.top().?.withheld;
    try expectEqual(2, withheld.len);
    try expectEqual(.add, withheld[0].action);
    try expectEqualStrings("The shelf is not read yet.", withheld[0].why);

    const again = rt.send(window, .reload, {}, null).shown;
    try expect(again.blocking(window) != null);
    try expectEqual(1, rt.takeStarted().len);
}

test "a submit of a title not typed yet is refused by the form, which then says nothing" {
    var core: Core = .init(gpa);
    defer core.deinit();
    const rt = Rt.create(gpa, .of(&core));
    defer rt.destroy();
    const window = uim.runtime.main_window;

    _ = rt.start();
    const read = rt.takeStarted()[0];
    _ = rt.resolve(read.call.id, read.step, .{ .result = .{ .@"Shelf.Read" = .{ .books = &.{} } } });
    _ = rt.send(window, .add, {}, null);
    const refused = rt.send(window, .@"dialog.submit", {}, null).shown;
    const form = refused.windows[0].top().?.form.?;
    try expectEqual(1, form.refused);
    try expectEqual(.quiet, form.state(.NewBook, .title).?);
    try expectEqual(0, rt.takeStarted().len);

    const typed = rt.edit(window, .{ .NewBook = .{ .title = "two\nlines" } }, null).shown;
    const title = typed.windows[0].top().?.form.?.checked.NewBook.errors.title.?;
    try expectEqualStrings("A book has a title of one line.", title);
}

test "the store writes a line per book, and reads them back" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var store: Store = .{ .dir = tmp.dir };
    const routes = Host.routesOf(&.{ .@"Shelf.Read", .@"Shelf.Write" }, &store);

    const none = Host.TestJob(.@"Shelf.Read").create(arena.allocator(), io, {}, null);
    try expectEqual(0, (try none.run(routes[0].executor)).books.len);

    const books: []const shelf.Book = &.{ .{ .title = "Dune", .read = true }, .{ .title = "Emma", .read = false } };
    const write = Host.TestJob(.@"Shelf.Write").create(arena.allocator(), io, .{ .books = books }, null);
    try write.run(routes[1].executor);
    var buffer: [64]u8 = undefined;
    try expectEqualStrings("x Dune\n- Emma\n", try tmp.dir.readFile(io, "shelf.txt", &buffer));

    const back = Host.TestJob(.@"Shelf.Read").create(arena.allocator(), io, {}, null);
    try expect(uim.typed.eql(books, (try back.run(routes[0].executor)).books));
}

// doc:begin transcript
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
// doc:end

// doc:begin simulation
test "random sessions keep the invariants of the world" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const maker: world.Maker = .{};
    for (0..20) |seed| if (try S.simulateScheduled(gpa, &maker, seed, 60)) |violation| {
        defer violation.deinit();
        std.debug.print("{f}\n", .{violation});
        return error.TestUnexpectedResult;
    };
}

test "the script of a book added takes its steps" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const maker: world.Maker = .{};
    const course = try S.courseScript(gpa, &maker, &world.Maker.scripts[0], 20, .{});
    defer course.deinit();
    if (course.problem) |problem| {
        std.debug.print("{s}\n", .{problem});
        return error.TestUnexpectedResult;
    }
}

test "an exploration reaches every point of the machine" {
    if (!uim.sim.Scheduled.supported) return error.SkipZigTest;
    const maker: world.Maker = .{};
    const explored = try S.exploreScheduled(gpa, io, &maker, &.{ 1, 2 }, .{ .rounds = 400, .messages = 30 });
    defer explored.deinit();
    if (explored.violation) |violation| {
        std.debug.print("{f}\n", .{violation});
        return error.TestUnexpectedResult;
    }
    var missed: std.Io.Writer.Allocating = .init(gpa);
    defer missed.deinit();
    try explored.coverage.writeMissed(&missed.writer);
    std.debug.print("{s}", .{missed.written()});
    try expectEqual(0, explored.coverage.missed.len);
}
// doc:end
