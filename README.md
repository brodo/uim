# uim – UI machine library in Zig

The Zig side of the UI machine library ([format](docs/ui-machine-format.md)). It needs Zig 0.17.1.

- `src/machine.zig`: The tables a machine compiles into: `Machine`, `View`, `Action`, `Route`,
  `Operation`, `Task`, `Invariant`, `Target`, `Condition`, `Schema`
- `src/load.zig`: Reads a machine file into a `Machine` and checks it
- `src/gen.zig`: Writes a loaded `Machine` as Zig source with one `machine` value and the enums
  `View`, `Route`, `Operation`, `Task`, `Invariant`, `Action` and `Form`
- `src/gen_main.zig`: `uim-gen <machine.json> <out.zig>`, the command-line front end
- `src/runtime.zig`: `Runtime`, which runs a `Machine` against an `App` (format section 10);
  `App.of(&impl)` wraps the project's hooks
- `src/condition.zig`: Evaluates conditions against the live state, `$.view`, `$.params`,
  `$.payload` and `$.error`
- `src/sim.zig`: `Simulator`, which sends random messages from one seed and checks invariants
  after each; `World.of(&impl)` wraps what the project tells it; `simulate`, `replay` and `shrink`
- `src/json.zig`: Deep copies and equality for `std.json.Value`, and the JSON Schema subset the
  runtime checks with
- `test/load_test.zig`: What the loader checks: machines with one mistake each, and the problem
  reported for it
- `test/runtime_test.zig`: Runtime behaviour on small machines; the test acts as the host and
  resolves requests
- `test/sim_test.zig`: Random sessions on small machines, and planted bugs the simulator must find
- `build.zig`: Builds the module `uim` and `uim-gen`; `addMachine` compiles a machine file in the
  build of a project that uses the package

`uim-gen` writes a machine as one Zig file, which imports `uim`. Indices in the tables follow the
enums, so `@backingInt(View.ChangesView)` is that view's index in `machine.views`. Schemas are kept as JSON
text, together with their property and required names. `$ref`s in the live-state schema point into
that schema; all others point into the machine file, whose `$defs` are in `machine.defs`.

The loader checks what a well-formed table needs: the structure of the file, name patterns, unique
names, targets, conditions, forms, `then` only after an operation, `validForm` only with a form,
`requires.otherwise`, task operations, `$ref`s and the names the runtime reserves in the live state
(`view`, `params`, `payload`, `error`). It refuses a schema that uses a keyword the runtime's
validator doesn't check, such as `pattern` or `maxLength`. The remaining checks of the format
(section 9) are only in the Python checker.

## Runtime

The runtime has the API of format section 10 in Zig names: `start`, `send`, `edit`, `resolve`,
`progress`, `cancel`, `notify`, `refresh`, `startTask`, `takeStarted`, `slice`,
`availableActions`, `isAvailable` and `violatedInvariants`. It is pure and single-threaded; the host
runs the requests it hands out and reports back with `resolve`.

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
