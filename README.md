# uim – UI machine library in Zig

The Zig side of the UI machine library ([architecture](docs/architecture.md),
[format](docs/ui-machine-format.md)). It needs Zig 0.17.1.

- `src/machine.zig`: The tables a machine compiles into: `Machine`, `View`, `List`, `Action`,
  `Route`, `Operation`, `Task`, `Invariant`, `Notification`, `Target`, `Condition`, `Schema`, and
  the types of the types file: `TypeDef`, `Field`, `Type`
- `src/load.zig`: Parses a machine file, which is [Ziggy](https://ziggy-lang.io), and its types
  file into a `Machine`, checks it, and makes its JSON form
- `src/types.zig`: Reads a types file, which is a Ziggy schema, and makes JSON Schema of its types
- `src/check.zig`: The checks that need the whole machine: variables and their scope, dropped
  params, reachability, detached operations, and required params and their types
- `src/gen.zig`: Writes a loaded `Machine` as Zig source with one `machine` value, the enums
  `View`, `Route`, `Operation`, `Task`, `Invariant`, `Action` and `Form`, the machine's Zig types
  and its conditions as Zig code; writes a machine file as JSON; writes the C header of a
  machine's ABI
- `src/gen_c.zig`: Plans which types of a machine become C structs, and writes them as Zig
  `extern struct`s with their layouts and as the C header
- `src/gen_zig.zig`: Writes the types of a machine as Zig types (`types`), and the requests and
  results of its operations (`Op`) and its errors with data (`Failure`) in them
- `src/typed.zig`: Values of those types as `std.json.Value`s and back; `pick` and `merge`, which
  copy fields by name between them and a `Context`
- `src/cstruct.zig`: The layout of such a struct (`Struct`); `read` makes a `std.json.Value` of a
  struct, and `Buffer` writes a value as one
- `src/gen_main.zig`: `uim-gen`, the command-line front end
- `src/runtime.zig`: `Runtime`, which runs a `Machine` against an `App` (format section 10);
  `App.of(&impl)` wraps the project's hooks
- `src/condition.zig`: Evaluates conditions against the live state, `$.view`, `$.params`,
  `$.payload` and `$.error` as `std.json.Value`s, and `compare`, which the generated conditions
  call on values of the machine's Zig types
- `src/sim.zig`: `Simulator`, which sends random messages from one seed and checks invariants
  after each; `World.of(&impl)` wraps what the project tells it; `simulate`, `replay` and `shrink`
- `src/host.zig`: `Host`, the core thread: a mailbox for messages from any thread, callbacks for
  events and shell effects, `Executor`s on the threads of an `Io`, typed or not, and timers for
  tasks
- `src/abi.zig`: The C ABI of a core built on `Host`: the event structs, `Abi(Project)` and
  `exportAll`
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
  cancelling, timers, queries, and messages from many threads at once; the event structs
- `test/gen_c_test.zig`: Which types become C structs and which cross as JSON text, and what the
  header says about them
- `test/typed_test.zig`: Values as structs and back on the machine in `test/typed.ziggy`, the
  header of that machine compared with the Zig structs, and sessions through the header: with
  the shell and an executor running operations; view models, windows of a list, notifications
  and form edits as structs; and running out of memory
- `test/typed_executor_test.zig`: The Zig types of the same machine, and typed executors on them
  through a host: requests, results, typed errors, maps, a type that holds itself, and operations
  without a type
- `test/generated_test.zig`: The generated code of the machine in `test/generated.ziggy`: its
  conditions in every place one stands, `Context`, `Payload`, the constants of actions, the
  unions of the hooks, and params taken from a context
- `build.zig`: Builds the module `uim` and `uim-gen`; `addMachine` compiles a machine file in the
  build of a project that uses the package, `addMachineHeader` writes the C header of its ABI
  there, `addMachineJson` its JSON form, and
  `addMachineFmt` lays it and its types file out with `ziggy fmt`

`uim-gen <machine.ziggy> <out.zig>` writes a machine as one Zig file, which imports `uim`. It
reads the types file beside the machine file, `<machine.ziggy>-schema` (format section 1.3).
Indices in the tables follow the enums, so `@backingInt(View.ChangesView)` is that view's index in
`machine.views`. The types are in `machine.types`. Each `Schema` names its type and keeps the
JSON Schema made from it, `{"$ref": "#/$defs/<type>"}`, as JSON text, together with its field
names and the ones that aren't `?T`; `machine.defs` is the JSON Schema of every type. A `Schema`
whose values cross the C ABI as a struct also has a `layout`; the structs themselves are in the
file's namespace `c`.

The loader runs every check of the format (section 9), so `uim-gen` refuses a machine that has
one of those problems and prints all it found as `file: location: message`. The checks come in
steps, and each step only runs on a machine without problems so far:

1. What a well-formed table needs: the structure of the file, name patterns, unique names,
   targets, conditions, forms, `then` only after an operation, `validForm` only with a form,
   `requires.otherwise`, task operations, the types file and the types the machine names, the
   names the runtime reserves in the live state (`view`, `params`, `payload`, `error`), and
   error data for the errors the runtime and the host raise themselves.
   Together with these: every variable of a condition is in the state's type or available where
   the condition stands, and an action only drops params its view declares.
2. Every view, route and operation can be reached from `start` or a task.
3. A detached operation doesn't continue with a blocking or detached one, and its error routes
   don't close a view.
4. Every param and payload field of the same name has the same type, and so do the items of every
   list of the same name; every required param is supplied on every way to a view or operation,
   and every constant fits the param it reaches.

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
- **Error data.** An error from an executor or from `prepare` whose name `errorData` declares
  carries data that matches that type; otherwise it becomes `Internal`, as a result that doesn't
  match its type does.
- **Checking the app core.** The runtime checks what the app core builds against the machine's
  types: the live state each time it reads it, every view model, the items `slice` returns and
  the subject of every request. A mismatch fails the machine. `Options.check_app` turns this on or
  off; it is on in debug builds unless set, and the simulator turns it on.
- **Checking what comes in.** Payloads, the fields of `edit` and the data of `notify` are always
  checked: one that doesn't match its type, or a notification kind the machine doesn't declare,
  is `rejected`.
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
- **Lists.** `slice` returns the items of the window, a JSON array. For a list the top view
  doesn't declare in `lists`, or one the `slice` hook returns `NoSuchList` for, it returns
  `NoSuchList`. The machine doesn't change.

## Simulation

`sim.Simulator` drives a `Runtime` with random messages and checks invariants after each one. It
acts as the host: it runs the requests the runtime hands out, and keeps some in flight to finish,
fail or cancel them later.

- **Messages.** User actions with payloads generated from their types, form edits of the fields
  the machine declares (text a validator may refuse for a string field), results and
  failures of held requests in any order, progress, cancelling, tasks and changes from outside. It
  also sends what a correct shell wouldn't (an unavailable action, a stale revision, a payload
  with an unknown field) and checks that those are rejected and change nothing.
- **Invariants.** The generic ones are built in: an available action is never rejected, the
  machine never fails, no operation ends in `Internal`, the stack is one main view with others on
  top, every other view can be left, an open view's form is published, a request in flight is
  held, nothing runs once every request finished, a notification from the world is accepted, and
  what the app core builds matches its types (`check_app`). The machine's `invariants` are checked with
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

- **Data.** JSON goes in as `Data`: text, which the core thread parses, a `std.json.Value`, or a
  C struct with its layout, which is read into a value when the message is queued.
- **Events.** `Options.onEvent` gets every `shown`, `rejected`, `finished` and `failed` event on
  the core thread. What it is handed is valid only during the call. While the machine waits for a
  blocking request, it gets a `shown` with `busy` set instead of `requested`.
- **Executors.** `Options.routes` names the executor of an operation. `Executor.of(&impl)` takes
  any type with `run(job) !Outcome`, which runs on a thread of the `Io` and may block, and
  optionally `cancel(job)`. A `Job` has the request's `id`, `op`, `payload` and `subject`, an
  `arena` for the outcome, `progress(data)` and `isCancelled()`. An error from `run` is the error
  `Internal`; `error.Canceled` is `Cancelled`. `return job.fail(name, cause)` ends the request
  with the error `name`.
- **Typed executors.** `Executor.typed(Op, &impl)` takes one of the `Op` namespace of the
  machine's generated file (see below) and any type with `run(job, request: Op.Request)
  !Op.Result`. The job's payload is parsed into the request type, and the result is turned back
  into a value, which the runtime checks against its type as before. An operation without a
  request or result type has `void` there. A typed error carries its data: `return
  job.fail(g.Failure{ .@"Git.MergeConflict" = .{ ... } }, cause)`.
- **Shell effects.** An operation without a route goes to `Options.onEffect`. The shell reports
  with `resolve`, which takes a `Reported`: a `result`, or a `failure` with a name, a cause and
  data.
- **Actions for a view.** `sendFrom` is `send` with the index of the view the action was sent
  for. It is rejected unless that view is the top one.
- **Timers.** `Options.timers` starts a task at an interval.
- **Queries.** `slice` waits for the core thread and returns a `Host.Window`: the index of the view
  and its items, copied into the caller's arena. Inside a callback it
  returns `error.WouldDeadlock`.
- **Wrong calls** end in a `rejected` event; late results, progress and cancels are dropped.
- **Out of memory.** A message function returns `error.OutOfMemory` and queues nothing. If the
  core thread runs out, or the caller reports a lost message with `reportOutOfMemory`, the host
  pushes `failed` with the error `OutOfMemory` once and handles nothing after that.
- **The allocator** must be thread-safe.

`destroy` handles what is queued, tells the executors to stop and waits for them.

## C ABI

`abi.Abi(Project)` has the same messages as C functions, and `abi.exportAll(Project, "app")`
exports them as `app_create`, `app_send` and so on. `Project` declares `machine`,
`create(gpa, io)`, `destroy`, `app`, and optionally `routes`, `timers` and `allocator`.
[Architecture section 6.5](docs/architecture.md#65-c-abi) describes the ABI from the shell's side.

- **Events** are `extern struct`s: an `Event` with a `type` and a pointer to a `Shown`, a
  `Rejected` or a `Failed`. Strings end with a zero byte, an array is a pointer and a count, an
  enum is a `u32` and a flag a `u8`.
- **Values with a type** (the params and the view model of a view, the items of its lists, the
  payload of an action, the payload, the subject and the result of an effect, the data of an
  error that `errorData` declares, the data of a notification and the fields of a form) are a
  `Shaped`, a `?*const anyopaque`. `abi.Slot` says what one points to: the C struct of the
  type, JSON text, or nothing. `Shown.view_id` and the `op_id` of the effect callback are the
  indices of the view and the operation, which select the slot; the notification kind, the form
  and the list name select the others. `send` takes the `view_id` and `resolve` the `op_id`
  and an `Outcome`. The `error_id` of an `OpError` is one more than the index of its name in
  `errorData`, or `abi.error_undeclared`, and selects the slot of its data.
- **Structs.** `uim-gen` makes a C struct of a struct of the types file that holds `bytes`,
  `int`, `float`, `bool`, unions without data, structs that do the same, lists of those, and `?`
  of any of these (`src/gen_c.zig`). A field of type `?T` has a `has_x` flag in front of it. A
  value of a type with anything else, or of a union, crosses as JSON text as a whole, and so does
  every value of a machine that was loaded rather than generated.
- **Without a type**, a view has no params and an empty view model, an action no payload, an
  effect no subject and a form no fields (null), and the payload and the result of an effect and
  the data of an error are JSON text.
- **Windows.** `slice` returns an `abi.Window`: its items, one struct after another, or JSON
  text of the array.
- **Memory.** What a callback is passed is valid only during the callback. It is written into
  buffers the core keeps and reuses (`abi.EventBuffer`, `cstruct.Buffer`), so a callback allocates
  nothing once they have grown. What a function is passed is copied before it returns: a struct
  is read into a `std.json.Value`, which the runtime checks against its type as it checks JSON
  text. The window `slice` returns belongs to the caller, who frees it with `free`.
- **Inside the core** nothing changes with the ABI: the runtime, the `App` hooks and the
  executors work on `std.json.Value`, a typed executor on the Zig types of its operation.

`uim-gen --header --prefix=<prefix> <machine.ziggy> <out.h>` writes the C header of that ABI:
the functions, the event structs, `<PREFIX>_VIEW_*`, `<PREFIX>_OP_*` and `<PREFIX>_ERROR_*`
constants for `view_id`, `op_id` and `error_id`, and the structs of the machine's types, named as
the types. The prefix is the one passed to `exportAll`. Next to each constant the header says
what the view's params and view model, the operation's payload, subject and result, and the
error's data point to, and it lists what the items of each list, the data of each notification
kind, the fields of each form and the payload of each action are. For each value that crosses as
JSON text because of its type, `uim-gen` prints a note with the reason. The tests
read the header with `translate-c` and compare the size and the field offsets of every struct,
and the constants, with the Zig side.

## Build

```bash
cd uim; zig build test
```

`zig build` installs `uim-gen` to `zig-out/bin`. `zig build fmt` lays out the test machine file
with `ziggy fmt`; `zig build test` fails when it isn't laid out that way.

## Use in a project

The project lists the package in its `build.zig.zon` and compiles its machine file in its
`build.zig`:

```zig
const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
const machine = @import("uim").addMachine(b, uim_dep, "app_machine", b.path("ui.ziggy"));
exe.root_module.addImport("uim", uim_dep.module("uim"));
exe.root_module.addImport("app_machine", machine.module);
```

`machine.module` is the generated file as a module, and `machine.source` is the file itself.

`addMachineHeader` returns the C header of the ABI that `uim.abi.exportAll` exports under the
prefix given last:

```zig
const header = @import("uim").addMachineHeader(b, uim_dep, "app.h", b.path("ui.ziggy"), "app");
b.getInstallStep().dependOn(&b.addInstallHeaderFile(header, "app.h").step);
```

The generated file also holds the machine's Zig types (`src/gen_zig.zig`):
- `types`: every struct and union of the types file, named as there. `bytes` is `[]const u8`,
  `int` `i64`, `float` `f64`, `[]T` `[]const T`, `{:}T` `[]const uim.machine.Entry(T)`, `?T`
  `?T = null` (`?*const T` where `T` holds the struct itself), and a union an `enum`.
- `Op.@"<name>"` for each operation, with its `name`, `Request` and `Result`, `void` where it has
  no type.
- `Failure`, a union of the errors with declared data.
- `Context` and `Payload`: a `?T` field for every param and payload field name, and for every
  payload field name (ADR 0025). `actionConstants(view, action)` is an action's constant `params`
  as a `Context`; a name no view or operation declares is left out.
- The unions the app core's hooks will take: `ViewParams` and `ViewModel` (`union(View)`),
  `OpParams`, `Request`, `Result` and `Subject` (`union(Operation)`), `Fields` (`union(Form)`),
  `Notification` (over `NotificationKind`) and `Item` (over `List`). A case without a type is
  `void`.
- `conditions`: the machine's conditions as Zig code. `when(view, action, cx)`, `requires(view,
  cx)`, `routeCase(route, case, cx)`, `taskWhen(task, cx)` and `invariantHolds(invariant, cx)`
  take where a condition stands and a `cx` with `state` and `view`, `params` where a condition may
  read them, and `payload` and `error` in a route. A place without a condition holds. The runtime
  doesn't call them yet; it evaluates `machine`'s conditions on `std.json.Value`.

`uim-gen --json [--schema=<ref>] <machine.ziggy> <out.json>` writes the machine's JSON form
(format section 1.2) for tools that don't read Ziggy; `--schema` gives it a root `$schema`. In a
build script it is `addMachineJson`, which returns the JSON file:

```zig
const json = @import("uim").addMachineJson(b, uim_dep, "ui.json", b.path("ui.ziggy"), null);
```

Each of these reads the types file beside the machine file, and runs again when either changes.
The machine file must be a file of the project's source tree.

`addMachineFmt` lays out machine files and their types files with `ziggy fmt`, in place. With `true` as its last
argument it changes nothing and fails when a file isn't laid out:

```zig
const files: []const std.Build.LazyPath = &.{b.path("ui.ziggy")};
b.step("fmt", "Lay out the machine file").dependOn(@import("uim").addMachineFmt(b, uim_dep, files, false));
test_step.dependOn(@import("uim").addMachineFmt(b, uim_dep, files, true));
```

`ziggy fmt` breaks a list or an object over lines when its last element is followed by a comma,
like `zig fmt`.

The package depends on [ziggy](https://github.com/kristoff-it/ziggy) 0.3.0, which the loader
parses machine files and types files with.
