//! The world of the shelf for the simulator (uim/docs/simulation.md): the file the store
//! executor reads and writes, held in memory, what a person could type and pick, and what must
//! hold after every event. A maker makes a fresh core and world for each session.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uim = @import("uim");
const shelf = @import("machine.zig");
const M = shelf.M;
const Core = @import("core.zig").Core;
const titleOf = @import("core.zig").titleOf;
const S = uim.sim.Simulation(M);

// doc:begin world
/// The file of the shelf, as the simulator's world: what the store executor would find there.
pub const FakeStore = struct {
    arena: std.heap.ArenaAllocator,
    books: []const shelf.Book = &.{},
    /// The number of the first book of the file that a write left out: the app removes none.
    lost: ?usize = null,

    /// The session starts with a shelf of none to three books, drawn from the world's seed.
    pub fn begin(w: *FakeStore, seed: u64) !void {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        const titles = [_][]const u8{ "Dune", "Emma", "Ulysses" };
        var books: [titles.len]shelf.Book = undefined;
        const n = random.uintAtMost(usize, titles.len);
        for (books[0..n], titles[0..n]) |*book, title| book.* = .{ .title = title, .read = random.boolean() };
        w.keep(books[0..n]);
    }

    /// Runs an effect as the store executor does, on the file in memory, and notes a write that
    /// leaves out a book of the file, each of which keeps its place.
    pub fn execute(w: *FakeStore, arena: Allocator, comptime effect: M.Effect, job: *S.Job) !M.ResultOf(effect) {
        switch (effect) {
            .@"Shelf.Read" => return .{ .books = uim.typed.clone(arena, w.books) },
            .@"Shelf.Write" => {
                const written = job.request.effect.?.@"Shelf.Write".books;
                for (w.books, 0..) |book, i| {
                    if (i >= written.len or !std.mem.eql(u8, book.title, written[i].title)) {
                        w.lost = w.lost orelse i + 1;
                        break;
                    }
                }
                w.keep(written);
            },
        }
    }

    /// What a person could type or pick: a title of every kind the form meets, and the number of
    /// each book shown, with one past them.
    pub fn candidates(
        _: *FakeStore,
        arena: Allocator,
        place: S.Place,
        field: []const u8,
        window: ?*const S.Rt.OpenWindow,
    ) !?uim.sim.Candidates {
        switch (place) {
            .form => if (std.mem.eql(u8, field, "title")) {
                return .{ .bytes = &.{ "Dune", "  Middlemarch ", "", "   ", "Two\nlines" } };
            },
            .payload => |action| if (action == .mark and std.mem.eql(u8, field, "index")) {
                const shown = if (window) |w| if (w.modelOf(.Shelf)) |model| model.books.len else 0 else 0;
                const numbers = try arena.alloc(i64, shown + 1);
                for (numbers, 0..) |*n, i| n.* = @intCast(i);
                return .{ .int = numbers };
            },
            .progress => {},
        }
        return null;
    }

    /// What must hold after every event: no write left out a book, the file holds titles a book
    /// takes, and once nothing is in flight, a shelf that was read shows what the file holds.
    pub fn check(
        w: *FakeStore,
        sim: *const S.Simulator,
        shown: *const S.Rt.Shown,
        problems: *uim.sim.Problems,
    ) !void {
        if (w.lost) |n| try problems.add("a write left out book {d} of the file", .{n});
        for (w.books) |book| {
            const title = titleOf(book.title) orelse "";
            if (!std.mem.eql(u8, title, book.title))
                try problems.add("the file holds the title \"{s}\"", .{book.title});
        }
        if (!sim.quiet() or !sim.rt.state().loaded) return;
        const model = shown.windows[0].modelOf(.Shelf) orelse return;
        if (!uim.typed.eql(model.books, w.books))
            try problems.add("the shelf shows {d} books, and the file holds {d}", .{ model.books.len, w.books.len });
    }

    fn keep(w: *FakeStore, books: []const shelf.Book) void {
        var next: std.heap.ArenaAllocator = .init(w.arena.child_allocator);
        const copy = uim.typed.clone(next.allocator(), books);
        w.arena.deinit();
        w.arena = next;
        w.books = copy;
    }
};
// doc:end

// doc:begin maker
/// Makes a fresh core and world for each session: an exploration makes them on the thread of
/// each seed, with the allocator it hands.
pub const Maker = struct {
    /// The points no session can reach: the file changes only by the app's writes, as the
    /// world has no `disturb`, so it never changes from outside without a word.
    pub const never = [_]S.Point{.changed};

    /// What an exploration runs first, and goes on from: a book added and written.
    pub const scripts = [_]S.Script{.{
        .name = "a book added",
        .steps = &.{
            .{ .effect = .{ .effect = .@"Shelf.Read" } },
            .{ .send = .{ .action = .add } },
            .{ .edit = .{ .fields = .{ .NewBook = .{ .title = "Dune" } } } },
            .{ .send = .{ .action = .@"dialog.submit" } },
            .{ .effect = .{ .effect = .@"Shelf.Write" } },
        },
    }};

    pub fn make(_: *const Maker, a: Allocator) !*Made {
        const made = try a.create(Made);
        made.* = .{
            .gpa = a,
            .core = .init(a),
            .store = .{ .arena = .init(a) },
            .runtime = undefined,
            .world = undefined,
        };
        made.runtime = S.Rt.create(a, .of(&made.core));
        made.world = .of(&made.store);
        return made;
    }
};

/// A core as the simulator takes it: its `runtime`, not started, its `world`, and `destroy`.
pub const Made = struct {
    gpa: Allocator,
    core: Core,
    store: FakeStore,
    runtime: *S.Rt,
    world: S.World,

    pub fn destroy(made: *Made) void {
        made.runtime.destroy();
        made.core.deinit();
        made.store.arena.deinit();
        made.gpa.destroy(made);
    }
};
// doc:end
