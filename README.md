# uim – UI machine library in Zig

The Zig side of the UI machine library ([architecture](docs/architecture.md),
[format](docs/ui-machine-format.md)). It needs Zig 0.17.1.

- `src/machine.zig`: The tables a machine compiles into: `Machine`, `View`, `Action`, `Route`,
  `Operation`, `Task`, `Invariant`, `Target`, `Condition`, `Schema`
- `src/load.zig`: Reads a machine file into a `Machine` and checks it
- `src/check.zig`: The checks that need the whole machine: variables and their scope, dropped
  params, reachability, detached operations, and required params and their types
- `src/gen.zig`: Writes a loaded `Machine` as Zig source with one `machine` value and the enums
  `View`, `Route`, `Operation`, `Task`, `Invariant`, `Action` and `Form`
- `src/gen_main.zig`: `uim-gen <machine.json> <out.zig>`, the command-line front end
- `src/runtime.zig`: `Runtime`, which runs a `Machine` against an `App` (format section 10);
  `App.of(&impl)` wraps the project's hooks
- `src/condition.zig`: Evaluates conditions against the live state, `$.view`, `$.params`,
  `$.payload` and `$.error`
- `src/sim.zig`: `Simulator`, which sends random messages from one seed and checks invariants
  after each; `World.of(&impl)` wraps what the project tells it; `simulate`, `replay` and `shrink`
- `src/host.zig`: `Host`, the core thread: a mailbox for messages from any thread, callbacks for
  events and shell effects, `Executor`s on the threads of an `Io`, and timers for tasks
- `src/abi.zig`: The C ABI of a core built on `Host`; `Abi(Project)` and `exportAll`
- `src/json.zig`: Deep copies and equality for `std.json.Value`, and the JSON Schema subset the
  runtime checks with
- `test/load_test.zig`: What the loader checks: machines with one mistake each, and the problem
  reported for it
- `test/check_test.zig`: The same for the checks that need the whole machine, with machines
  close to a mistake that are accepted
- `test/runtime_test.zig`: Runtime behaviour on small machines; the test acts as the host and
  resolves requests
- `test/sim_test.zig`: Random sessions on small machines, and planted bugs the simulator must find
- `test/host_test.zig`: The host and the C ABI on real threads: executors, shell effects,
  cancelling, timers, queries, and messages from many threads at once
- `build.zig`: Builds the module `uim` and `uim-gen`; `addMachine` compiles a machine file in the
  build of a project that uses the package

`uim-gen` writes a machine as one Zig file, which imports `uim`. Indices in the tables follow the
enums, so `@backingInt(View.ChangesView)` is that view's index in `machine.views`. Schemas are kept as JSON
text, together with their property and required names. `$ref`s in the live-state schema point into
that schema; all others point into the machine file, whose `$defs` are in `machine.defs`.

The loader runs every check of the format (section 9), so `uim-gen` refuses a machine that has
one of those problems and prints all it found as `file: location: message`. The checks come in
steps, and each step only runs on a machine without problems so far:

1. What a well-formed table needs: the structure of the file, name patterns, unique names,
   targets, conditions, forms, `then` only after an operation, `validForm` only with a form,
   `requires.otherwise`, task operations, `$ref`s, schema keywords the runtime's validator checks,
   and the names the runtime reserves in the live state (`view`, `params`, `payload`, `error`).
   Together with these: every variable of a condition is in the state schema or available where
   the condition stands, and an action only drops params its view declares.
2. Every view, route and operation can be reached from `start` or a task.
3. A detached operation doesn't continue with a blocking or detached one, and its error routes
   don't close a view.
4. Every required param is supplied on every way to a view or operation, with a type the receiver
   declares.

## Runtime

The runtime has the API of format section 10 in Zig names: `start`, `send`, `edit`, `resolve`,
`progress`, `cancel`, `notify`, `refresh`, `startTask`, `takeStarted`, `slice`,
`availableActions`, `isAvailable`, `isInFlight` and `violatedInvariants`. It is pure and
single-threaded; the host runs the requests it hands out and reports back with `resolve`.

- **Data.** Payloads, params, the live state, results and view models are `std.json.Value`.
- **The app core.** `App.of(&impl)` takes any type and uses the hooks it declares: `state`,
  `prepare`, `subject`, `apply`, `applyError`, `onProgress`, `viewModel`, `slice`, `edit`,
  `onOpen`, `onClose`, `onExternal`. A hook returns an error instead of raising: in `prepare`,
  `apply` and `applyError` it is the error `Internal` of that operation, in any other hook it fails
  the machine. `prepare` returns a `Prepared`: a request payload, `none`, or an early `fail`.
- **State check.** The runtime checks the live state against the machine's `state` schema each
  time it reads it. `Options.check_state` turns this on or off; it is on in debug builds unless
  set.
- **Memory.** An `Event` and what it points to stay valid until the next call that changes the
  runtime. Values passed to a hook are valid during the hook; values a hook returns are allocated
  with the allocator it is given.
- **Out of memory.** A call that returns `error.OutOfMemory` may have handled part of its
  message. The runtime can still be queried and destroyed, and it leaks nothing, but the session
  can't be relied on to continue.
- **Started requests.** `takeStarted` returns the detached and concurrent requests started since
  the last call that are still in flight; one a newer request already replaced isn't included.
- **Contract errors.** Calling `start` twice, sending a message before `start` or an action after
  the session finished, or naming a request that was never made returns an error (`AlreadyStarted`,
  `NotRunning`, `UnknownRequest`, `NotCancellable`). After the session finished, `notify`,
  `refresh`, `edit` and `progress` return `finished` and call no hook.
- **Unknown lists.** `slice` for a list the view model doesn't have returns `NoSuchList`, the
  error the `slice` hook returns for it. The machine doesn't change.

## Simulation

`sim.Simulator` drives a `Runtime` with random messages and checks invariants after each one. It
acts as the host: it runs the requests the runtime hands out, and keeps some in flight to finish,
fail or cancel them later.

- **Messages.** User actions with payloads generated from their schemas, form edits, results and
  failures of held requests in any order, progress, cancelling, tasks and changes from outside. It
  also sends what a correct shell wouldn't (an unavailable action, a stale revision, a payload
  with an unknown field) and checks that those are rejected and change nothing.
- **Invariants.** The generic ones are built in: an available action is never rejected, the
  machine never fails, no operation ends in `Internal`, the stack is one main view with others on
  top, every other view can be left, an open view's form is published, a request in flight is
  held, and nothing runs once every request finished. The machine's `invariants` are checked with
  `violatedInvariants`, and the project's with its `check` hook.
- **The world.** `World.of(&impl)` takes any type and uses the hooks it declares: `execute` (the
  executor; it runs when the request finishes), `candidates` (the values a user could pick for a
  payload or form field), `disturb` (a change from outside), `fail` (the error an executor would
  report) and `check`.
- **Violations.** `run` and `replay` return a `Violation` or null. It owns its memory (`deinit`)
  and prints as the seed, the problem and the last messages. Its `steps` replay without the seed.
- **One seed.** `simulate(gpa, &maker, seed, steps)` runs a seed twice on fresh cores and reports
  runs that differ. `maker.make()` returns a pointer to a value with `runtime`, `world` and
  `destroy()`. `shrink` replays a violation's steps with chunks left out, then single ones, and
  returns the shortest sequence it finds that still violates in the same way.

```zig
for (0..50) |seed| if (try uim.sim.simulate(gpa, &maker, seed, 300)) |found| {
    const short = try uim.sim.shrink(gpa, &maker, found, 400);
    defer short.deinit();
    std.debug.print("{f}\n", .{short});
    return error.Violation;
};
```

## Host

`Host.create(gpa, io, runtime, options)` starts a core thread that owns the runtime. Its message
functions (`start`, `send`, `edit`, `resolve`, `progress`, `cancel`, `notify`, `startTask`) copy
their data, queue it and return; they are safe from any thread, also from inside a callback.

- **Data.** JSON goes in as `Data`: text, which the core thread parses, or a `std.json.Value`.
- **Events.** `Options.onEvent` gets every `shown`, `rejected`, `finished` and `failed` event on
  the core thread. What it is handed is valid only during the call. While the machine waits for a
  blocking request, it gets a `shown` with `busy` set instead of `requested`.
- **Executors.** `Options.routes` names the executor of an operation. `Executor.of(&impl)` takes
  any type with `run(job) !Outcome`, which runs on a thread of the `Io` and may block, and
  optionally `cancel(job)`. A `Job` has the request's `id`, `op`, `payload` and `subject`, an
  `arena` for the outcome, `progress(data)` and `isCancelled()`. An error from `run` is the error
  `Internal`; `error.Canceled` is `Cancelled`.
- **Shell effects.** An operation without a route goes to `Options.onEffect`. The shell reports
  with `resolve`: `{"result": …}` or `{"error": {"name": …, "cause": …, "data": …}}`.
- **Timers.** `Options.timers` starts a task at an interval.
- **Queries.** `slice` waits for the core thread and returns JSON text. Inside a callback it
  returns `error.WouldDeadlock`.
- **Wrong calls** end in a `rejected` event; late results, progress and cancels are dropped.
- **Out of memory.** A message function returns `error.OutOfMemory` and queues nothing. If the
  core thread runs out, or the caller reports a lost message with `reportOutOfMemory`, the host
  pushes `failed` with the error `OutOfMemory` once and handles nothing after that.
- **The allocator** must be thread-safe.

`destroy` handles what is queued, tells the executors to stop and waits for them.

`abi.Abi(Project)` has the same messages as C functions with JSON strings, and
`abi.exportAll(Project, "app")` exports them as `app_create`, `app_send` and so on. `Project` declares
`machine`, `create(gpa, io)`, `destroy`, `app`, and optionally `routes`, `timers` and `allocator`.

## Build

```bash
cd uim; zig build test
```

`zig build` installs `uim-gen` to `zig-out/bin`.

## Use in a project

The project lists the package in its `build.zig.zon` and compiles its machine file in its
`build.zig`:

```zig
const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
const machine = @import("uim").addMachine(b, uim_dep, "app_machine", b.path("ui.json"));
exe.root_module.addImport("uim", uim_dep.module("uim"));
exe.root_module.addImport("app_machine", machine.module);
```

`machine.module` is the generated file as a module, and `machine.source` is the file itself.
