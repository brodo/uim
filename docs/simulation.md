# The simulator, and how to write a world

A journey tests the paths someone thought of. The **simulator** runs sessions nobody wrote: it
runs the app as an app runs, through a host, sends messages a person and a shell could send,
answers each effect as the outside of the app could, and checks after every event what must
always hold. It finds the orders nobody wrote a journey for: a form edited while the call it
submitted runs, a result that arrives after the person went elsewhere, a failure halfway.

What a project writes for it is a **world**: the outside of the app as its executors see it, held
in memory, with what must hold of the app against it. This doc writes the world of the shelf of
[getting-started.md](getting-started.md), whose code is in `examples/shelf/world.zig`; every block
is a part of that file as it is, which `zig build test` holds it to.
[architecture.md](architecture.md), section 5.1, is the whole of what the simulator does.

- [1. A session](#1-a-session)
- [2. A world](#2-a-world)
- [3. The maker](#3-the-maker)
- [4. Running it: sessions, scripts and an exploration](#4-running-it-sessions-scripts-and-an-exploration)
- [5. Points](#5-points)
- [6. A violation](#6-a-violation)
- [7. What the shelf's world found](#7-what-the-shelfs-world-found)

## 1. A session

`uim.sim.Simulation(M)`, `S` below, is the simulator of the compiled machine `M`. A **session**
makes a fresh core and world, starts a `Host` on them, and plays the person and the shell:

- **What it sends.** Each action an event offers in a window or the app, with a payload made from
  the action's type or picked among what the world says a person could pick; edits of each open
  form; cancels of a call that can be cancelled; tasks; what a run of a source posts; changes
  from outside. Now and then it sends what a correct shell would not, an action that is not
  offered, a stale revision, a payload of another type, and holds that the runtime refuses it
  and that what it shows stays as it was.
- **How effects end.** The world's `execute` is the executor of every effect: the host runs it on
  its threads, or the session runs it as the shell, by a coin of its seed per effect, at once or
  later. The session fails an effect now and then, with any error of the machine an effect can
  end with, and reports again for a step it ran as the shell once the call waits at a later one,
  whoever runs that: the report comes late, and the runtime must refuse it as stale.
- **What it holds.** After every event: the generic invariants, which hold for every machine (an
  action offered is taken, none is both offered and withheld, the machine never fails, no call
  ends in `Internal`, no call's request changes while the call runs, the views of an event are
  the open views, …), the world's `check`, and its `checkStep` from the picture the check before
  saw, where a picture came since. At every message the runtime refuses, whoever sent it and
  whether the shell hears of the refusal or not: the picture the runtime holds is the last one
  shown, value for value, but that a refused edit counts in its form's `edits`. An app core whose
  hook changes its model as the runtime refuses a message is named at that message.
- **How it ends.** At the `finished` that follows a quit, its own once its budget of messages is
  sent, where the world's `check` runs once more, on the last shown event, and what the last
  message ended is held: no call ended in `Internal`, and no request changed. Once its budget is
  sent it finishes within `Options.ending` messages more, 10 000 by default, or ends as the
  violation "the session did not finish within N messages after its budget", which names each call
  the runtime holds, its operation, its step and what it waits for: a call that asks for one effect
  after another without end is found so, where the session would never end. A session that kept
  every invariant is replayed through its message log on a fresh core,
  and a message whose check differs is a violation too: an app core that decides by more than a
  log keeps of a value is found so.
- **One seed.** Every choice comes from one seed. On a scheduler of the simulator's
  (`uim.sim.Scheduled`), where every thread of the host runs on the caller's thread in an order
  the seed gives, the same seed takes the same course every time, so a violation is reproduced by
  its seed. The scheduler runs on aarch64 and x86_64 (`Scheduled.supported`); a session on real
  threads (`S.simulateHosted`) runs everywhere, and its history replays to its violation.

## 2. A world

A world is a type of the project's whose hooks `S.World.of(&impl)` wraps, as `App.of` wraps an app
core's. The shelf's world is the file of the shelf, in memory:

<!-- shelf: world.zig world -->
```zig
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
```

The hooks a world may declare, each typed per effect, error or source as an app core's hooks are:

- **`execute(arena, comptime effect, job: *S.Job) !M.ResultOf(effect)`**, required where an effect
  has a result type; without it an effect ends with no result. The executor of every effect, on
  the world: it reads the effect's request (`job.request.effect`), the call's subject
  (`job.request.subject`), whether the executor was told to stop (`job.told_to_stop`) and the
  world, and nothing else, as a host's executor does: not the rest of the call, not the runtime,
  not the app core. It fails the effect with `return job.fail(err, cause)`; any other error is the
  error `Internal` of the effect. What it returns is allocated in `arena`.
- **`fail(arena, comptime err: M.DataError, request) !?M.DataOf(err)`**, required where an error of
  `error_data` is one an executor fails with: the data of that error for the effect `request`
  waits for, or null where an executor couldn't fail with it now. An error without data needs
  nothing.
- **`begin(seed) !void`**: the session starts, before the runtime does. A world that starts in a
  state drawn at random seeds its own generator with `seed` and draws from nothing else, so a
  session replays to the same course.
- **`candidates(arena, place, field, window) !?uim.sim.Candidates`**: what a person could pick for
  the field `field` of a payload, a form or a progress report (`place`), in `window` as the last
  event shows it: `.bytes` of texts or `.int` of numbers, empty where there are none now (the
  action or the edit is then skipped), null where the simulator makes a value from the type. A
  number the field's type can't hold is a violation that names the field. A
  field of a struct inside is named by its own name, and the value of a case of a union by the
  name of the case.
- **`check(sim, shown, problems) !void`**: the project's invariants, after every event. `shown` is
  the last event, with every window and the view model of every open view, a view under another
  too. `sim.quiet()` is true while the runtime holds no call and every message the session sent
  was handled, but not once the app finished, where `shown` is the last event before the end;
  `sim.settled()` while every message was handled, and `sim.rt` is the runtime, whose
  `state()` a check may read. Each problem is a line, `problems.add(fmt, args)`.
- **`checkStep(sim, before, after, problems) !void`**: the project's properties of a step, which
  hold of two pictures: `before` is the one the check before saw, `after` the one this check sees,
  each as `check` gets it. It runs after `check`, wherever a check sees a picture newer than the
  one before: after an event that shows one, at the session's end, and in a replay of a history
  and its shrinking, where the history's checks are; not at the first check, which has nothing
  before it. Several messages may come between two checks, so a property says what may change
  over any number of them: a page turned is the one before, one more or one less. It reads and
  chooses nothing, and a session takes the same course with it as without.
- **`disturb(arena, random) !S.Disturbed`**: changes the world from outside, as another program
  does, and says what the core is told: `.unchanged`, `.changed` for a change it is told nothing
  of, or `.notified` with a notification of a kind no source posts.
- **`post(arena, comptime source, request, random) !?S.Posted`**: what a run of a source that is on
  posts now, a notification of a kind it names or one of its tasks, or null. Declared as
  `post(arena, comptime source, request, run: u64, random)`, it is told the id of the run it
  posts for too, whatever number of runs of the source are on. An interval
  (`uim.Every`) posts its kind or starts its task by itself; for a kind that carries a time, the
  world says what it posts, so the time is the world's.
- **`left(arena, comptime effect, job, failure, random) !void`**: what an effect the simulator fails,
  or whose call it cancels, left of its work in the world, as an executor that fails halfway does.
- **`ended(arena, comptime source, request, comptime err) !?M.DataOf(err)`**: the data of an error
  that carries data a runner would end a run with, or null.
- **`calls(held) !void`**: the calls the runtime holds, with where each is in the turn of its
  subject and its effect, before each of the hooks that may go by them; the world copies what it
  keeps.
- **`Aim`, an enum, and `aims(comptime effect) []const Aim`**: the ends of an effect, among those of
  its result, a session of an exploration may aim it at, as a result that leads the app core to
  ask the person; `execute` reads `job.aimedAt(Aim)` and says what it gave with `job.endAs(aim)`.
- **`measures`, a list of `uim.sim.Measure(T)`, and `growth`, a `uim.sim.Growth`**: numbers the
  world reads of what it holds after each check, such as the bytes its app core holds, each held
  against one of what the app shows, such as the rows of its lists; a session fails where a
  measure grows past the limit over a window of checks while what it is held against stays as
  large, and names the measure and both ends of the window. Each reads, beside the world, the
  work of the events since the last check (`uim.sim.Work`): per view, the view models built,
  their rows, and those of them that changed. A measure with a `uim.sim.Bound` is held at each
  check to what it is held against, as the rows built to the rows that changed, and needs no
  `growth`.

**Threads.** The session holds one lock around every hook of the world: `execute` on an executor's
thread of the host, or on the core thread where the session runs the effect as the shell, and
every other hook on the core thread. A world needs no lock of its own, and one hook runs at a
time. A hook of a world may fail, unlike an app core's: an error other than `OutOfMemory` is a
violation, but in `execute`, where it fails the effect.

**What a check holds.** An invariant is a fact of the app against the world that holds whatever
order the messages came in. The shelf's three: no write leaves out a book the file held; the file
holds only titles a book takes; and once nothing is in flight, a shelf that was read shows what
the file holds. The third reads the live state, and holds only at `sim.quiet()`, since a write in
flight has changed the file and not yet the model, or the model and not yet the file. What holds
of the picture before and the one after, such as a list a failed read leaves as it was shown, is
a `checkStep`; what holds once the app is settled, a check holds at `sim.quiet()`.

## 3. The maker

A session makes a fresh core and world of the project's **maker**: `make(a)` returns a value with
its `runtime`, not started, its `world`, and `destroy()`. An exploration makes them on the thread
of each seed, with the allocator it hands, so the maker is a `*const`:

<!-- shelf: world.zig maker -->
```zig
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
```

A maker may declare two things more, which the simulator reads at compile time:

- **`never`**: the points of the machine no session can reach, which only the app core or the world
  keeps out (section 5). An exploration takes them as reached, and a session that reaches one is
  a violation. A value that is no point of the machine, or a point named twice, doesn't compile.
- **`scripts`**: sessions named step by step (section 4), which an exploration runs first and goes
  on from.

## 4. Running it: sessions, scripts and an exploration

Each is a test of the project's:

<!-- shelf: shelf_test.zig simulation -->
```zig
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
```

- **`S.simulateScheduled(gpa, &maker, seed, budget)`** runs one session of `budget` messages on a
  scheduler and returns its violation, or null; under `-Dsanitize-thread` the sanitizer follows
  its tasks, which run one at a time. `S.simulateHosted(gpa, io, &maker, seed, budget)`
  runs it on the threads of `io`, where the same seed may take another course; run under
  `-Dsanitize-thread`, it finds data races in the executors and the host. `S.simulateHostedWith`
  takes the simulator's `Options` beside, as `S.courseScheduledWith` does.
- **A script**, `S.Script`, names the steps of a session by what they are: an action sent
  (`.send`), an edit of an open form with its fields (`.edit`) or with a value of the simulator's
  for each (`.fill`), an effect a call asked for ended as the world's `execute` ends it, aimed at
  an end of the world's `Aim` or failed with an error (`.effect`), an effect held in flight past
  the script (`.hold`), a change from outside (`.change`), and going on until nothing comes by
  itself (`.settle`). The world answers it as it answers any session, with every invariant held.
  A step that can't be taken, as an action not offered, fails the session with the step and what
  was shown, as a journey fails: a script a change of the machine left behind is found.
  `S.courseScript(gpa, &maker, &script, budget, options)` runs one and then `budget` messages of
  its seed; a place a session comes to only by a rare conjunction of choices is named so.
- **An exploration**, `S.exploreScheduled(gpa, io, &maker, seeds, budget)`, runs sessions round
  after round, each going on from a place where an earlier one reached something new, preferring
  what no round did yet: an action never sent in its view, an error an effect never ended with,
  a way of a route never taken. Each seed runs on a thread of its own. It returns the violation of
  the first seed in its list that found one, and a `Coverage`: the points every seed missed
  (`coverage.missed`, which `coverage.writeMissed(w)` writes a line each), and for each point
  reached the shortest session that reaches it and how many seeds reached it. `budget` bounds
  the rounds and the messages of each (`S.Budget`); it ends sooner once every point is reached
  but those of `never`.
- **A directed round**, one in `budget.directed` (0, the default, for none), heads for what is
  left. Where nothing in view is new, it sends the action that leads nearer, in the machine's
  graph of views, to a view where something is not reached yet, and where a call's effect waits
  and an error route of the call leads nearer than its `then`, it fails the effect with that
  error. Everything else it chooses at random, as any round: the payload, the edits, a condition
  that withholds an action on the way, a reason, which only a state of the world gives, and
  what an app action or a closing window does. Directed rounds reach a spot several steps away,
  behind a state a step on the way can undo, in far fewer messages; the random rounds stay, for
  the order of things only chance finds. One in two is a good start.

## 5. Points

A **point** is one thing of the machine's tables that happened: a view shown, an action of a view
sent there while offered, a case of a route taken, an effect asked for and ended with a result or
each error, a call ended, an error route taken, a form valid while its view was on top, an action
withheld for each reason its condition can give in the view, a run of a source turned on and off,
a window of a kind opened and closed, a question asked and answered, a report late for a step a
call left, refused as stale. `S.points` lists them all, built at compile time from the tables, and
`S.Point` names one. The architecture's section 5.1 lists every kind.

The app core adds points of its own: what its code states is sometimes so, a list with more than
one page, a read tried again, by the names of the machine's `sometimes`, each stated with
`uim.Sometimes(M).at(.name, condition)` where it holds (ui-machine-format.md, section 7.4). A
session counts `.{ .sometimes = .name }` in the message that stated it, an exploration seeks it,
and `writeMissed` names one no seed reached as it names any point. A name no line states is
missed too.

What the machine says can't happen has no point: an action whose condition can't hold in a view,
a reason of a condition the facts of its view rule out, a way of a route no place takes, a report
late for an effect that ends its call (`ends_call`). The facts of a view are its `requires` and
the machine's relations, the conditions it names as always holding, such as "the notes are synced
only while the account is signed in" (ui-machine-format.md, section 6.2): in a view that requires
the notes synced, the reason of Sync for an account signed out is no point. `S.whyNoPoint(point)`
names the facts that rule out such a reason, and a `never` that names one doesn't compile, with
them named:

```text
Maker.never: .{ .reason = .{ .view = .SyncLog, .reason = .{ .canSync = .signedOut } } } is not a
point of the machine: the relation syncedSignedIn, with the requires of SyncLog rules it out
```

What only the app core or the world keeps out, the maker names in `never`. An effect that is the
only step of every call that asks for it, or the last, and lacks `ends_call`, has a stale point
no call reaches: `writeMissed` says so on its line, where a call asked for the effect, none asked
for another after it, and none was of an operation that may ask the person after it. The shelf's world has
no `disturb`, so the file never changes from outside without a word, and `.changed` is never.

A project's own tests reach points too: `S.Counter` counts the points a runtime reaches whoever
drives it, a journey among them, and a coverage test holds a point an exploration missed as
reached where a journey reached it.

## 6. A violation

A violation prints as a history of the session: each message the runtime received, as a log
holds it, with what chose it, and each hook of the world that ran, with the check where it failed:

```text
seed 2, through a host: the shelf shows 2 books, and the file holds 2
  the history, 56 entries:
  start, seed 2, the world's 14116099294885116970
  start
    check
    fail #1 at step 1 with Store.Failed
  failure of #1 at step 1: Store.Failed
    check
  send reload, revision 1 <- send reload {}
    execute Shelf.Read #2 at step 1
  …
```

The seed runs the session again on a scheduler (`S.simulateScheduled` with that seed), and the
history replays it on one thread (`S.replayHosted(gpa, &maker, history)`), to the same violation,
every time; but for "every task waits", which only tasks that wait on one another reach: its
history replays the session up to where they waited, and keeps every invariant there. A
violation of an exploration names its round and the turns of its session, which
`S.courseTurns` runs again. A process that ends in an assertion inside a session names the session
and its history on the standard error as it ends (architecture.md, section 5.1).

To run such a session again in a later process, keep its history in a file as it goes: a
session on real threads with `S.simulateHostedKeeping(gpa, io, &maker, seed, budget, .{}, keep,
&reached)`,
an exploration with `.keep = keep` in its budget, where `keep` is
`.{ .io = io, .dir = dir, .build = build }`, and `build` is a text the app's build hands in, such
as the commit it was made from, or null. A session that ends at a violation leaves
`history-<seed>.jsonl` (`history-round-of-<seed>.jsonl` for a round) in `dir`, its head naming
the build, and one an assertion ends leaves it as far as it came; `S.readKept` reads it back,
`kept.replay(gpa, &maker, build)` replays its history on the build that replays, and a round's
turns, with what each knew, run it again with `S.courseTurns`. A replay whose core or world
answers otherwise than the file holds ends at the entry where the two part, and names the build
the file was kept on and the one that replays it: on another build, a change between them may
have led it otherwise, and on the same one it is a fault. A file holds what a log holds of a value, so a
secret is `"•"` there: where a core or a world answered by a secret's letters, the replay ends
where the two part and says so.

`S.shrinkHosted(gpa, &maker, &violation, .{})` makes a violation's history shorter: it replays
the whole a few times to see how often the violation comes again, then leaves out a round's
turns and runs of messages while the same invariant still fails, each replay handing out the ids
of calls, runs and windows anew, and returns the shortest
history it found (`Shrunk`), which replays to it and `S.writeKept` writes as a kept history.

**A relation that doesn't hold** is a violation as any invariant is, at the check after the
message that broke it, named with the open view it stands in: `the relation syncedSignedIn
doesn't hold in NotesView`. The simulator holds each relation of the machine (ui-machine-format.md,
section 6.2) in every open view it stands in, after every message, in every session and in the
replay of a history: a fact the trial believed, which the app core or the world broke.

**A request that changed while its call ran** is a violation of its own, which names the call:
`the request of Op.Add #2 changed while its call ran: …`. What a call's request points at lives,
unchanged, until the call ends ([hooks.md](hooks.md), `prepare`). As a call is made, the
simulator takes a copy of its request; before each step of the call, and as the runtime lets go
of the call once it ended, it compares the request with the copy, and the check after that
message reports the first that differs. It does so in every session, a script's and an
exploration's among them, and in the replay of a history. It checks every request: a machine the
simulator runs has requests made of bools, numbers, enums, tagged unions, structs, arrays,
slices, `?T` and pointers to one value, which `typed.clone` copies whole and `typed.eql`
compares. A request of another type, such as one that holds an `std.ArrayList` or an array with
a sentinel, is a compile error in the simulator. A request that points at memory the app
core freed is compared by reading that memory, which may hold anything by then.

## 7. What the shelf's world found

The violation above is the world's check of a shelf whose `prepare` makes the request of `Op.Add`
with the title as the form holds it, pointing into the form's memory: the form changes while the
write runs, so when the write ends the core keeps a title that is no longer there, and the shelf
no longer shows what the file holds. The simulator's own check of the request finds it first.
With that `prepare`, the random sessions of the shelf's tests, its script and its exploration
each end at

```text
the request of Op.Add #2 changed while its call ran: what a request points at lives, unchanged, until its call ends
```

at the step after the write, as the dialog closes on its submit and the store frees its form.
The runtime keeps a call's request as `prepare` returns it ([hooks.md](hooks.md)), so the shelf's
`prepare` makes it whole in its arena.

The world's first invariant guards the reason the machine has `loaded`. With the condition taken
out, so that a book can be added to a shelf that could not be read, a script of a failed read, a
book added and its write ends as `a write left out book 2 of the file` on each seed whose world
starts with more than one book; twenty random sessions of sixty messages and an exploration that
reaches every point pass it by, as the session must fail the one read and then add a book, which
is what a script is for.
