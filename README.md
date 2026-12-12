# uim – UI machine library in Zig

uim builds the user interface of an app as a **machine**: its views, the actions each view takes,
the operations those run and the pieces of IO they ask for, written as one Zig value and checked
when the app is compiled. One core, in Zig, runs the machine and holds every rule, word and
decision of the app; a thin **shell** per platform draws what the core shows and reports what the
person does. It needs Zig 0.17.1 and has no dependencies.

What it is:

- **A format** for the machine (`uim.Machine`), whose mistakes are compile errors: a view no way
  reaches, a param a view needs that no way supplies, a view model of the wrong type.
- **A pure runtime** (`uim.Runtime`) that runs the machine on the project's **app core**, its
  model and the hooks the runtime calls, with no IO, no clock and no threads, so a test drives it
  one message after another.
- **A host** (`uim.Host`), the core thread with its mailbox, which runs each piece of IO on an
  **executor** the project injects, on threads of an `std.Io`.
- **A C ABI and a header** (`uim.abi`, `uim-gen`) through which a shell in any language, Swift,
  C#, C with GTK, drives the core, every value a C struct of its type.
- **A simulator** (`uim.sim`) that runs random sessions, scripts and explorations of the machine
  through a host against a fake of the world, and holds the invariants after every event. It
  counts what of the machine a session reached, and what the app core states is sometimes so.
- **A message log** (`uim.MessageLog`) that records a session and replays it on a fresh core.

What it is not:

- **No widgets and no drawing.** A shell draws with its platform's own toolkit; the core says what
  is shown, not how.
- **No IO of its own.** Files, the network and the platform's services are the project's
  executors and its shells'; the library schedules them.
- **No async.** The runtime is synchronous: a call in flight is data, and concurrency lives in the
  executors.

Read in this order:

1. [docs/getting-started.md](docs/getting-started.md): a small app, the shelf, from nothing to
   running, with a shell in Zig and one in C, in code the build compiles and tests
   (`examples/shelf/`)
2. [docs/ui-machine-format.md](docs/ui-machine-format.md): the machine an app writes, its checks
   and the runtime's contract
3. [docs/hooks.md](docs/hooks.md): every hook of an app core, and when the runtime calls it
4. [docs/architecture.md](docs/architecture.md): how an app is built around a machine: the
   layers, the message cycle, threads, the host, the C ABI, the simulator and the message log
5. [docs/simulation.md](docs/simulation.md): the simulator, and how to write a world
6. [docs/shells.md](docs/shells.md): what a shell on a new platform does, as a checklist

## The parts

The API of each part is described at the top of its file and on its declarations:

- `src/def.zig`: A machine as its author writes it (`uim.Machine`), its sources among it, an
  interval (`uim.Every`), the request of a source that `uim.host.every` runs, a wait
  (`uim.Wait`), the request of an effect that `uim.host.wait` runs, what the
  function of a condition that names its reasons returns (`uim.Holds(Why)`), and a text that is
  secret (`uim.Secret`), of which a log holds only whether it is empty
- `src/compile.zig`: `Compiled(machine)`, the enums, unions and tables the rest runs a machine
  on, the type of each case (`M.RequestOf(effect)`, `M.OpRequestOf(op)`, `M.ViewModelOf(view)`,
  …), the types of a step of an operation, built from the effects it lists (`M.Last(op)`,
  `M.Next(op)`, `M.effectOf(op, e)`, `M.requestOf(op, step)`, …), the question of an operation
  that asks and its answer, typed per view and action (`M.AskOf(op)`, `M.Asked(op)`,
  `M.AnsweredOf(op)`), what a call of it keeps between its steps
  (`M.KeptOf(op)`), the actions that can reach an operation, each with its payload
  (`M.ActionOf(op)`), the one payload type of an action (`M.PayloadOf(action)`), the form of a
  view (`M.formOf(view)`), the fields of a form as an enum (`M.FieldOf(form)`) and the label of
  each (`M.labelOf(form, field)`), the conditions and the variables each reads, with their
  types (`M.Condition`, `M.Variable`, `M.ValueOf(variable)`, `M.conditions.reads(condition)`),
  the reasons of the conditions that name them (`M.Reason`, `M.ReasonOf(condition)`), each with
  a flat id (`M.reasonId(reason)`), and those the `when` of an action can give in a view
  (`M.conditions.reasonsIn`), tried with the values the view's `requires` and the machine's
  relations leave, the conditions it names as always holding (`M.conditions.relations`), with
  the facts that rule a reason out (`M.conditions.ruledOut`) and the relation that doesn't hold
  in an open view (`M.conditions.brokenRelation`), the projections of the model that take a param, with the type of
  each one's argument and answer (`M.Projection`, `M.ArgumentOf(p)`, `M.AnswerOf(p)`), and the
  argument the params of a view hold (`M.conditions.argumentOf`), what the app core gives an
  action where a view takes it, looked up by the view and the action (`M.GivenOf(view, action)`,
  `M.given_places`), and the params its `when` proves there (`M.conditions.proven`), the request of a source
  (`M.SourceRequestOf(source)`), what the app core gives for a source of one run or of many
  (`M.SourceRequestsOf(source)`) and the source of a kind or a task
  (`M.sourceOfKind(kind)`, `M.sourceOfTask(task)`), the kinds of windows, a window with its
  params and with its id (`M.WindowKind`, `M.Window`, `M.WindowRef`), the params and the live
  state of a kind (`M.WindowParamsOf(kind)`, `M.WindowStateOf(kind)`), the kinds a view is shown
  in (`M.kindsOf(view)`), the machine's texts (`M.texts`) and its digest (`M.digest`)
- `src/digest.zig`: The digest of a compiled machine, a hash of its names, types, tables and
  relations made when it is compiled, by which a log names the machine it was recorded on
- `src/check.zig`: The checks Zig's compiler doesn't make, run at compile time, which actions
  reach each operation, what keeps `uim.host.every` from running a source (`check.everySource`)
  and `uim.host.wait` from running an effect (`check.waitEffect`),
  and which hook an app core lacks for a machine or takes a pointer it
  can write through where it only reads (`check.appCore`)
- `src/stacks.zig`: The stacks of views a window of a machine can hold, listed from its tables
  without allocating
- `src/stacks_expect.zig`: `uim.stacks`: the listing, and the check a test of the project
  calls, which fails where a stack is deeper than the machine's `max_depth` and logs it
  (`stacks.expectBounded(M)`)
- `src/machine.zig`: The tables a machine compiles into
- `src/runtime.zig`: `Runtime(M)`, which runs each operation as a call of steps the app core
  orders, one effect at a time, each with what it keeps between its steps, each effect with its
  number in the call, which a result, a failure and a progress report name, refusing one of a
  step the call has left as `stale`, and failing with `Internal` a call that asks for an effect
  after one that ends its call (`ends_call`), a call that asks the person with a dialog its
  operation names (`asks`) and waits, with no effect handed out, for the dialog's answer, typed
  per view and action, or its cancel (`.answer`, `.cancel`), an action that cancels the calls
  of an operation in its window, offered while one is there to cancel (`.cancelOf`), a dialog
  the model opens over whatever a window shows where its condition holds, and closes once it
  stops holding (`opens`), a view shown and a target gone on at over it in one message
  (`.over`), the tasks an action and an operation start and stop beside their target, the new
  call of a task whose call is stopping beginning once that one ends (`starts`, `stops`), the
  calls of one
  subject one after the other, a newer call of a concurrent operation replacing an older one of
  its subject only, the effects of one turn one at a time, in the order their steps
  asked for them (`turns`, `Effect.turn`), the runs of the sources, turned on and off after
  each message by their condition and the requests the app core gives (`takeSources`), whose
  messages name
  their run, the windows of a machine, each of a kind it names, with its own stack, each open
  view saying what it offers, its form and what covers it, a view under a dialog left where it
  is when what it rests on goes and an action of one under a popover taken, its error and slot
  of calls, opened, brought to the front, reopened, with the params of the context or
  those a call found (`.reopenWith`, `reopens`), gone on in from no window with the window a
  call found (`.openWith`), and closed by the targets of the
  windows, the app's actions and calls in no window, and the event of the one window of a
  machine that names none, which a test that drives it reads (`One`), and
  `App.of(&impl)` for the hooks of an app core ([docs/hooks.md](docs/hooks.md)), each handed the
  window it is about, each called with the types of the operation, view, list or form it is for,
  the hooks that only read on a `*const` app core, and what
  `validate` says of a form (`Checked(form)`), whose fields are each valid, quiet or in error
  (`FieldState`), and the `Shown` event, with an entry for each open window (`OpenWindow`), each
  with an entry for each open view (`OpenView`), each
  with the view model the app core built for it with that event, and the actions withheld for
  a reason of their condition (`Withheld`), each with the words of the app core's `whyNot`, and
  the answers of the app core's `project` to the projections the conditions read, and what its
  `given` gives the actions, kept while the live state stands (`answer`, `givenOf`)
- `src/typed.zig`: Copying, comparing, hashing and picking values of a machine's types, and a
  value as a log holds it (`typed.logged`), where its type declares `logged`
- `src/form_store.zig`: `FormStore(M)`, the values of a machine's forms as an app core holds
  them, each form opened with the params of its view, each secret overwritten before it is freed
- `src/host.zig`: `Host(M)`, the core thread, which numbers each message as it queues it,
  a message of the user's naming the window it was sent in, and
  hands each event, with every window, with the message it answers (`Answers`), with
  `Executor`s, each written on the types of one
  effect and routed by effect, jobs, each with the step of its call, a job for tests, runners of
  the runs of sources, each on a
  thread of its own from on to off and routed by source, and `every`, the library's runner of an
  interval (`uim.Every`), at once if its request says so, which is where an app core gets the
  time: a kind it posts that carries a `uim.Instant` carries the time of the clock of the
  host's `Io` as it posts; `wait`, the library's executor of a wait (`uim.Wait`), which a stop
  of its job ends at once (`Job.sleep`); and `Driver`, for a thread that sends a message and waits for what
  it led to, the event of the message, the end of a call or the host being still
- `src/abi.zig`: `Abi(Project)` and `exportAll`, the C ABI of a core, whose shown event holds
  every window (`Window`) with the app's actions and error, and every call in flight
  (`Running`), with the view it asks the person with while it asks, whose messages name the window they
  are for by its id, 0 for the app, which records the
  session's message log when the shell asks and hands it each line as its message is done,
  and hands the shell the runs of the sources without a route, for which it posts by the
  run's id
- `src/cabi.zig`: The C struct of a type, a tagged union's among them, and the copies between
  the two
- `src/header.zig`, `src/gen_main.zig`: `uim-gen`, which writes the C header of a machine's ABI,
  with its typed inline functions, which find a window of a shown event by its id and the call
  it waits for, read the params of a window, the model of the app's error, and a view model of
  a window by its view or its type wherever the view is in the stack, or of one open view, its
  texts as string constants, each word of each case
  of an enum or a union, its `text` and every other function of the type that takes the case and returns a string,
  each word of each field of a form, its `label` and every other function of its fields type that takes the
  field and returns a string, an id
  for each reason of each condition, and `<prefix>_Secret`, by which a shell knows a secret field;
  each struct, field, enum, case and word with the doc comment of its source, which
  `src/docs.zig` reads
- `src/sim.zig`: `Simulation(M)`, the simulator, and `World.of(&impl)` for what a project
  tells it: its executor, which answers effects, typed per effect, the data of the errors an
  executor fails with, the values a user could pick where they go, in the window of the place,
  changes from outside, with a notification for the core or none, what a run of a source posts
  and its invariants, which see every window and the view model of every open view, and its
  properties of a step, which see the picture the check before saw beside this one. A session
  that sent its budget finishes within a bound of messages more (`Options.ending`), or fails
  naming each call it still holds. It sends to
  any window and to the app, types a secret as it types a text and writes each value of what
  it sent as a log holds it, closes windows as the user does, holds its invariants per window,
  naming the window of a problem, and counts per kind of window one opened, closed and reopened
  and a close that waited for calls as points, and per view an operation asks with a question
  asked, answered and cancelled. A world
  that behaves at random is told its seed when a session starts. A world may declare measures,
  numbers it reads after each check such as the bytes its app core holds, each held against one
  of what is shown, and a session fails where one grows past a limit over a window of checks
  while what is shown stays as large, or, for one with a bound, where it is more than a share
  of what it is held against at a check: a measure reads the work of the events since the last
  check, per view the view models built, their rows and those that changed, so the rows an
  event built are held to the rows that changed. The time is the world's: it
  says what a run of an interval posts whose kind carries a `uim.Instant`. It ends a run of a
  source that is not an interval by itself now and then, with an error a runner could end it
  with or none, the data of one that carries data from the world, and counts that as a point of
  the source. It reports now and
  then for a step a call has left, which must be refused as stale, and holds every message the
  runtime refuses to the last picture shown, which it must leave as it was. It holds the actions a shown
  event withholds to their conditions, and counts each reason a view can give as a point. It
  holds each relation of the machine in every open view it stands in, and names, where a maker's
  `never` lists a reason the facts of its view rule out, which facts do (`whyNoPoint`). It
  reads the answer of a projection for the top view's param, or for the one an action of it is
  given, as an input of the conditions. It
  runs sessions through a host, which run the world as the executor of an effect, or answer the
  effect themselves as the shell, by a coin of their seed, and count the points of the machine
  they reach, as the replay of their history does: on the host's threads (`simulateHosted`), or
  on a scheduler where the seed gives the course (`simulateScheduled`), and where a session turns
  to another seed at each place a list of turns names (`courseTurns`). A script names the steps
  of a session by what they are, an action sent, an edit, an effect ended as aimed or with an
  error, a change from outside, by a seed or by a case of the `Change` its world may name, a wait
  until the calls have ended and a check of what must hold there, which the world answers and
  the invariants hold along; a step that can't be taken, or a check that fails, fails the
  session, naming the step and what was shown (`Script`, `Check`, `courseScript`). Each session leaves out
  kinds of message, holding effects in flight and actions of its own, as swarm testing does, and
  one in three keeps them all (`Swarm`). An exploration of such sessions (`exploreScheduled`)
  goes on from the places where a session reached something new, and from the end of each
  script its maker declares (`scripts`), prefers what no round had
  reached as its turn's round began, aims an effect at an end its world names (`Aim`) that no
  call of its operation ended as, directs one round in as many as its budget says, which heads by
  the machine's graph of views, built at compile time, for a view where something is not reached
  yet and fails an effect with the error whose route leads there (`Budget.directed`), runs its
  seeds at once, each on a thread of its own with
  cores its maker makes there, and returns the points every seed missed, how many seeds reached
  each other point, and the violation of the first seed in its list that found one, named by its
  round and the turns that take the same course to it; a round that comes to a place of its
  prefix by another course than the session that kept it is a violation. A session on real
  threads and a round of an exploration write their history to a file as they go (`Keep`), which
  a process an assertion ended leaves, and which a later one reads back (`readKept`), replays,
  holding each message to the check of what it led to, and runs again by the round's turns,
  with what each knew; a replay from a file that takes another course names the build the file
  was kept on and the one that replays it, and where the file holds what a log holds of a value,
  as of a secret, says so (`Kept.replay`). A violation is made shorter by
  replays (`shrinkHosted`): after measuring how often a replay of the whole comes to it again, it
  leaves out a round's turns, a script's round's too, and then runs of messages while the same
  invariant still fails, handing out the ids of calls, runs and windows anew, so a call left out
  shifts none that a later message names. A way of a route has a point where some
  place takes it, tried at compile time, and a maker names the points no round can reach, which
  an exploration takes as settled and holds against every round. A session that kept every
  invariant is replayed through its message log on a fresh core of its maker, and the first
  message whose check differs is a violation, so an app core that decides by more of a value
  than a log keeps of it, as by a secret's letters, is found: every session by default, and
  each n-th round of an exploration where its budget says so (`replay_every`). What a caller
  passes wrong, turns out of order, a script of another seed, no seed or a count of 0, is
  refused with an error (`InputError`) before a session starts
- `src/sessions.zig`: `sim.sessions`, the sessions of the simulator that run now, which a
  process that ends in one writes to its standard error, by a handler of the signal of an abort
  or by the panic handler of a program (`sim.panic`)
- `src/kept.zig`: the file a session of the simulator keeps its history in as it goes, in a
  directory its caller names (`Keep`)
- `src/scheduled.zig`: `sim.Scheduled`, an `std.Io` for threading and the time whose tasks run
  as fibers on the thread that made it, one at a time, in an order its seed gives, with a time
  of its own; where every task waits it says who waits for what. It runs on aarch64 and x86_64
  (`Scheduled.supported`), under the thread sanitizer too
- `src/sanitizer.zig`: the thread sanitizer's fibers, one for each task of a scheduler, which it
  is told of at each change of task; where the build has no sanitizer, nothing
- `src/message_log.zig`: `MessageLog(M)`, the messages of a session recorded through the
  runtime's `recorder`, written to an `Io.Writer` as lines of JSON as each is done, after a
  first line that names the machine and the build the project hands in and holds the settings,
  each with a check of what it led
  to, each value written and hashed as a log holds it (`logged`); `MessageLog(M).Reader`,
  which reads them back a line at a time and replays them on a
  fresh core, the times a source posted among them, refusing a log of another machine,
  replaying one of another build as one of the same, and stopping at the first message whose
  check differs, which holds of a refusal its reason and not its words; `messagesOnly` and `Reader.initMessages`
  write and read the lines of messages without the first line, as the simulator does
- `src/layers.zig`: `layers.Layering(Layer)`, which checks that a project's files keep to their
  layers: from their source, their imports, their IO and what they read of the process, with
  names followed across files, through constants of expressions and of nested containers, and
  into each module a layer that refuses anything imports, whose root file a project lists; and
  from the types, what the public declarations of a layer hold, take and return, an instance
  of a generic type of a module it knows by the path of its function
- `src/must.zig`: `uim.must`, how the library and an app core's hooks allocate: a result, or
  the end of the process where memory ran out
- `src/assertions.zig`: `uim.Always.at(.name, condition)`, the assertion of what must always
  hold, by its name, which the library asserts with too: where the condition fails the process
  ends with a panic that names it; and `uim.Sometimes(M).at(.name, condition)`, by which an app core states,
  in any function, that what a name of its machine's `sometimes` names is so: the runtime
  installs its record on the thread while it handles a message and tells its probe each name
  stated, and the simulator and a counter count each as a point. It is nothing outside a test,
  but in a program whose root file asks for it
- `src/options.zig`: `uim.Options`, what a program's root file declares of the library as
  `pub const uim_options`: whether it counts what an app core states is sometimes so
- `src/root.zig`: The package's root, which names each part and the declarations a project
  reaches as `uim.<name>`
- `test/`: The tests of each part, on machines written in Zig beside them; `test/header/` has a
  shell in C and one in C++ on the header of a machine that names no windows, whose form has a
  secret field, and one of each on
  that of a machine of two kinds of windows, which the tests compile with every warning an error
- `examples/shelf/`: The example app of [docs/getting-started.md](docs/getting-started.md): its
  machine, app core, executor, a terminal shell in Zig and one in C on its header, its world for
  the simulator and their tests; `examples/doc_test.zig` holds the docs to its code
- `bench/`: `shown_bench.zig`, what a `Shown` event costs per message when the main view's model
  holds a long list, alone and under a menu: the hooks, the runtime around them, the C ABI's
  conversion and a log's check

## Build

```bash
cd uim; zig build test
```

A job of GitHub Actions, `.github/workflows/suite.yml`, runs it on each push to `main` and by
hand, on a Mac GitHub hosts; a run that fails names the seeds of the simulation that failed in
its summary, and keeps its log.

`zig build bench` runs the benchmark, in Debug; `-Doptimize=` runs it in the mode it names, so
it measures what an app costs in the mode the app is built in: `ReleaseSafe` keeps the library's
assertions and Zig's safety checks, `ReleaseFast` leaves them out. `zig build shelf-tests` runs the tests of the
example app alone and checks the docs that show its code; `zig build shelf` and `zig build
shelf-c` run its shell in Zig and its shell in C in a terminal.

## Use in a project

The project lists the package in its `build.zig.zon`, as `.uim = .{ .path = "uim" }` among its
`.dependencies` for a copy beside it, and imports the module:

```zig
const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("uim", uim_dep.module("uim"));
```

Its machine is a file of its own source that imports `uim` and declares `M`, the compiled
machine (`uim.Compiled(machine)`), which `Runtime`, `Host`, `abi.Abi` and `sim.Simulation` take.

`addMachineHeader` returns the C header of the ABI that `uim.abi.exportAll` exports under the
prefix given last. Before it come the modules the machine imports beside `uim`, a list of none
for a machine of `uim` and the files beside it:

```zig
const header = @import("uim").addMachineHeader(b, uim_dep, "app.h", b.path("src/machine.zig"), &.{}, "app");
b.getInstallStep().dependOn(&b.addInstallHeaderFile(header, "app.h").step);
```

A machine that imports a module of the build's options names it there, and the project's own
module of the machine imports the same one: a module of options is of no target, and the
generator compiles it for the host.
The header is written again whenever the machine or one of those modules changes.
