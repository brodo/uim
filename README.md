# uim – UI machine library in Zig

The Zig side of the UI machine library ([architecture](docs/architecture.md),
[format](docs/ui-machine-format.md)). It needs Zig 0.17.1.

The module `uim`, which an app links. It doesn't read Ziggy:

- `src/machine.zig`: The tables a machine compiles into: `Machine`, `View`, `List`, `Action`,
  `Route`, `Operation`, `Task`, `Invariant`, `Notification`, `Target`, `Schema` and `TypeDef`.
  They hold what the runtime, the C ABI and the simulator index: names, kinds, targets, modes,
  error routes, and for each value the index of its type
- `src/runtime.zig`: `Runtime(M)`, which runs the machine of a generated file `M` against an
  `App` on the Zig types of that file (format section 10); `App.of(&impl)` wraps the project's
  hooks
- `src/condition.zig`: `compare`, which the generated conditions call on values of the machine's
  Zig types, and `Test`, what a comparison compares with
- `src/typed.zig`: `pick` and `merge`, which copy fields by name between values of those types
  and a `Context`; `clone`, a deep copy of one; `eql`, which compares two; `blank`, one with
  nothing in it
- `src/cabi.zig`: Copies a value between its Zig type and its C struct: `read` checks what C can
  get wrong, `write` allocates in an arena
- `src/host.zig`: `Host(M)`, the core thread of a `Runtime(M)`: a mailbox for messages from any
  thread, callbacks for events and shell effects, `Executor`s on the threads of an `Io`, and
  timers for tasks
- `src/abi.zig`: The C ABI of a core built on `Host(M)`: the event structs, `Abi(Project)` and
  `exportAll`
- `src/sim.zig`: `Simulation(M)`, the simulator of a `Runtime(M)`: its `Simulator` sends random
  messages from one seed and checks invariants after each; `World.of(&impl)` wraps what the
  project tells it; `simulate`, `replay` and `shrink`

The compiler, which `uim-gen` runs. Only it reads Ziggy:

- `src/compiler/machine.zig`: The compiler's form of a machine, which the loader fills and the
  checker and the generators read: what the tables hold, and the fields and doc comments of the
  types, the trees of the conditions and the constants of each action (ADR 0033)
- `src/compiler/load.zig`: Parses a machine file, which is [Ziggy](https://ziggy-lang.io), and its
  types file into that form, checks it, and makes its JSON form
- `src/compiler/types.zig`: Reads a types file, which is a Ziggy schema, and makes JSON Schema of
  its types
- `src/compiler/check.zig`: The checks that need the whole machine: variables and their scope,
  dropped params, reachability, detached operations, and required params and their types
- `src/compiler/gen.zig`: Writes a loaded machine as Zig source with one `machine` value (the
  tables), the enums `View`, `Route`, `Operation`, `Task`, `Invariant`, `Action` and `Form`, the machine's Zig
  types and its conditions as Zig code; writes a machine file as JSON; writes the C header of a
  machine's ABI
- `src/compiler/gen_c.zig`: Plans the C struct of every type of a machine, and writes them as Zig
  `extern struct`s (the namespace `c`) and as the C header
- `src/compiler/gen_zig.zig`: Writes the types of a machine as Zig types (`types`), its errors
  with data (`Failure`), `Context`, `Payload` and the unions of the hooks
- `src/compiler/main.zig`: `uim-gen`, the command-line front end

The tests:

- `test/load_test.zig`: What the loader checks: machines with one mistake each, and the problem
  reported for it
- `test/check_test.zig`: The same for the checks that need the whole machine, with machines
  close to a mistake that are accepted
- `test/gen_c_test.zig`: The C struct of every kind of field, what the header says about each
  value, and the names it refuses
- `test/compiler_oom_test.zig`: The loader, the generator and the header with each allocation
  failing once
- `test/runtime_test.zig`: Runtime behaviour on the machines in `test/runtime_machines.zig`,
  which the build generates; the test acts as the host and resolves requests. Also what the types
  can't hold, such as the result of another operation, and a machine with nothing but views
- `test/oom_test.zig`: A session of the runtime on the machine in `test/oom.ziggy`, with each
  allocation failing once
- `test/sim_test.zig`: Random sessions on the machines in `test/sim_machines.zig`, which the
  build generates, and planted bugs the simulator must find
- `test/host_test.zig`: The host and the C ABI on real threads, on the machine in
  `test/host.ziggy`: executors, shell effects, cancelling, timers, queries, and messages from many
  threads at once; the event structs
- `test/typed_test.zig`: Values as structs and back on the machine in `test/typed.ziggy`, the
  header of that machine compared with the Zig structs, and sessions through the header: with
  the shell and an executor running operations; view models, windows of a list, notifications
  and form edits as structs; what the core refuses to read; and running out of memory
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
`machine.views`. `machine.types` names the types, and a `Schema` is the index of a type there.
The tables hold no condition and no field of a type: the conditions are the functions of
`conditions`, and the types the Zig types of `types`. The C struct of each struct is in the
file's namespace `c`, and the Zig type names it as `C`. The tables hold no JSON.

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

`Runtime(M)` is the runtime for the file `uim-gen` wrote for a machine, `M`. It has the API of
format section 10 in Zig names: `start`, `send`, `edit`, `resolve`, `progress`, `cancel`,
`notify`, `refresh`, `startTask`, `takeStarted`, `slice`, `availableActions`, `isAvailable`,
`isInFlight` and `violatedInvariants`. It is pure and single-threaded; the host runs the
requests it hands out and reports back with `resolve`.

```zig
const g = @import("app_machine");
const R = uim.Runtime(g);
const rt = try R.create(gpa, R.App.of(&app));
const ev = try rt.send(.@"note.open", .{ .id = "n1" }, revision);
```

- **Names** are the enums of the file: a view is a `M.View`, an action a `M.Action`, an operation
  a `M.Operation`, a task a `M.Task`, a list a `M.List`. `Rejected.action` stays text, since it
  also names an edit (`edit:<form>`), a progress report (`progress:<operation>`) and a task
  (`task:<task>`). Error names stay text too.
- **Values** are the unions of the file. A `Frame` holds a `M.ViewParams`, an `OpCall` a
  `M.OpParams` and the action's `M.Payload`, a `Request` a `M.Request` and a `M.Subject`, an
  `Outcome` a `M.Result`, and a `Shown` the view's `M.ViewParams` and `M.ViewModel`. `edit` takes a
  `M.Fields`, `notify` a `M.Notification`, `progress` a `M.Progress`, and `slice` returns
  `[]const M.Item`. `State` is the struct `state` names.
- **Payloads.** `send` takes a `M.Payload`: a union with a case for every type an action names
  as its payload, and `none` for an action without one, e.g. `.{ .NoteId = .{ .id = "n1" } }`.
  A payload whose case isn't the type the action declares in the top view is `rejected`; nothing
  is checked per field. An app core that reads `call.payload` switches on its case.
- **The context** of an action is a `M.Context`: the top view's params without the dropped ones,
  then the action's constants, then the payload. A view and an operation take the fields they
  declare from it. A route reads `$.payload` from the payload alone: `$.payload.x` is `x` of
  whichever case the payload is, and nothing in a case without it.
- **The app core.** `App.of(&impl)` takes any type and uses the hooks it declares: `state`,
  `prepare`, `subject`, `apply`, `applyError`, `onProgress`, `viewModel`, `slice`, `edit`,
  `onOpen`, `onClose`, `onExternal`. It needs `state`. It needs `prepare`, `subject` or
  `viewModel` if an operation has a request type or a subject type, or a view a view model type;
  without those types the request, the subject and the view model are empty. A hook returns an
  error instead of raising: in `prepare`, `apply` and `applyError` it is the error `Internal` of
  that operation, in any other hook it fails the machine. `prepare` returns a `Prepared`: a
  request, `none`, or an early `fail`. `apply` gets a null result for a call that made no request.
- **What a type can't hold.** A union says which view, operation or list a value is for, and a hook
  can return the case of another one. The request `prepare` built or the result a request was
  resolved with is then the error `Internal` of the operation. A view model, a subject or an item
  of a list fails the machine. Progress data is `rejected`. Nothing else is checked at run time.
- **Error data.** An `OpError` holds a `?M.Failure`. An error whose name `errorData` declares must
  carry the data of that name; otherwise it becomes `Internal`. An error with another name carries
  none.
- **Conditions** are the functions of `M.conditions`.
- **A machine without operations** has no value of `M.Operation`, so it has no call and no request.
- **Memory.** An `Event` and what it points to stay valid until the next call that changes the
  runtime. Values passed to a hook are valid during the hook; values a hook returns are allocated
  with the allocator it is given.
- **Who owns a value.** A request in flight owns one copy of the context and the payload of the
  action behind it; its call, its `then` and its error routes read that copy. An open view owns
  its params, and a `Shown` points at them. A view that closes while a message is handled is
  freed when the next message begins, so the context of an action points into the top view's
  params. An error's name and cause are copied once, and a `Shown` points at that copy.
- **Held requests.** A request is counted. The runtime holds it while it is in flight; a driver
  that reads it longer calls `retain(request)` and later `release(request)`, on the core thread.
- **Out of memory.** A call that returns `error.OutOfMemory` may have handled part of its
  message. The runtime can still be queried and destroyed, and it leaks nothing, but the session
  can't be relied on to continue.
- **Events.** A message returns the event a shell sees: `shown`, `rejected`, `finished` or
  `failed`. While the machine waits for a blocking request, `shown` has `busy` set; while it
  waits and no view is open yet, as it can at `start`, the event is `waiting`.
- **Started requests.** Every request leaves the runtime through `takeStarted`, in any mode. It
  returns the requests started since the last call that are still in flight; one a newer request
  already replaced isn't included. A driver calls it after every message and runs what it
  returns.
- **Contract errors.** Calling `start` twice, sending a message before `start` or an action after
  the session finished, or naming a request that was never made returns an error (`AlreadyStarted`,
  `NotRunning`, `UnknownRequest`, `NotCancellable`). After the session finished, `notify`,
  `refresh`, `edit` and `progress` return `finished` and call no hook.
- **Lists.** `slice` takes the arena the items go into, hands it to the `slice` hook and returns
  the items of the window. For a list the `slice` hook returns `NoSuchList` for, it returns
  `NoSuchList`. The machine doesn't change.

## Simulation

`sim.Simulation(M)` holds the simulator of the machine in `M` and the types around it. Its
`Simulator` drives a `Runtime(M)` with random messages and checks invariants after each one. It
acts as the host: it runs the requests the runtime hands out, and keeps some in flight to finish,
fail or cancel them later.

- **Messages.** User actions with payloads generated from their types, form edits of the fields
  the machine declares (text a validator may refuse for a string field), results and
  failures of held requests in any order, progress, cancelling, tasks and changes from outside. It
  also sends what a correct shell wouldn't (an unavailable action, a stale revision, a payload
  of another type than the action's) and checks that those are rejected and change nothing.
- **Values.** A value is made from its Zig type: a string is `"sample"`, a number 0 to 5, a
  union any case, a list or a map one to three items, a `?T` there or not, and a struct that
  holds itself ends after a few levels. Nothing reads the constraints in doc comments.
- **Invariants.** The generic ones are built in: an available action is never rejected, the
  machine never fails, no operation ends in `Internal`, the stack is one main view with others on
  top, every other view can be left, an open view's form is published, a request in flight is
  held, nothing runs once every request finished, and a notification from the world is accepted.
  The machine's `invariants` are checked with `violatedInvariants`, which calls the generated
  `conditions.invariantHolds`, and the project's with its `check` hook.
- **The world.** `World.of(&impl)` takes any type and uses the hooks it declares: `execute` (the
  executor; it runs when the request finishes), `candidates` (the values a user could pick for a
  payload or form field, as `sim.Candidates`: strings or integers), `disturb` (a change from
  outside, an `M.Notification`), `fail` (the error an executor would report) and `check`. Without
  `execute`, a request ends with a result of its type with nothing in it (`typed.blank`).
- **Violations.** `run` and `replay` return a `Violation` or null. It owns its memory (`deinit`)
  and prints as the seed, the problem and the last messages. Its `steps` replay without the seed.
- **One seed.** `simulate(gpa, &maker, seed, steps)` runs a seed twice on fresh cores and reports
  runs that differ. `maker.make()` returns a pointer to a value with `runtime`, `world` and
  `destroy()`. `shrink` replays a violation's steps with chunks left out, then single ones, and
  returns the shortest sequence it finds that still violates in the same way.

```zig
const S = uim.sim.Simulation(@import("app_machine"));
for (0..50) |seed| if (try S.simulate(gpa, &maker, seed, 300)) |found| {
    const short = try S.shrink(gpa, &maker, found, 400);
    defer short.deinit();
    std.debug.print("{f}\n", .{short});
    return error.Violation;
};
```

## Host

`Host(M)` drives a `Runtime(M)`. `Host(M).create(gpa, io, runtime, options)` starts a core thread
that owns the runtime. Its message functions (`start`, `send`, `edit`, `resolve`, `progress`,
`cancel`, `notify`, `startTask`) copy their data, queue it and return; they are safe from any
thread, also from inside a callback.

- **Data** is typed, as for the runtime: `send` takes an `M.Action` and an `M.Payload`, `edit` an
  `M.Fields`, `notify` an `M.Notification`, `resolve` an `Outcome` and `progress` an `M.Progress`.
  Each is copied into the message with `typed.clone`. A caller that has to build the value first,
  as the C ABI does, takes a `draft`: a message with an arena to build in, which it posts or
  discards.
- **Events.** `Options.onEvent` gets every `shown`, `rejected`, `finished` and `failed` event on
  the core thread. What it is handed is valid only during the call. While the machine waits for a
  blocking request, it gets a `shown` with `busy` set; a `waiting` event is not passed on.
- **Executors.** `Options.routes` names the executor of an `M.Operation`. `Executor.of(&impl)`
  takes any type with `run(job) !Outcome`, which runs on a thread of the `Io` and may block, and
  optionally `cancel(job)`. A `Job` has the request's `id`, `op`, `payload` (an `M.Request`) and
  `subject` (an `M.Subject`), an `arena` for the outcome, `progress(data)` and `isCancelled()`.
  The payload and the subject are those of the runtime's request, which the job holds: they
  aren't copied, and they stay while the executor runs, also once a newer request replaced it.
  An error from `run` is the error `Internal`; `error.Canceled` is `Cancelled`.
  `return job.fail(name, cause)` ends the request with the error `name`; the name, the cause
  and the data live as long as the job, so an executor builds them in the job's arena.
- **Typed executors.** `Executor.typed(.@"Op.X", &impl)` takes any type with
  `run(job, request) !Result`, where the two types are the cases of that operation in `M.Request`
  and `M.Result`, `void` for one the operation doesn't declare. Nothing is converted. A typed
  error carries its data: `return job.fail(M.Failure{ .@"Git.MergeConflict" = .{ ... } }, cause)`.
- **Shell effects.** An operation without a route goes to `Options.onEffect`. The shell reports
  with `resolve`, which takes an `Outcome`: a `result`, the case of the request's operation, or a
  `failure` with a name, a cause and data.
- **Timers.** `Options.timers` starts an `M.Task` at an interval.
- **Queries.** `slice` waits for the core thread and returns a `Window`: the view and its items,
  which the `slice` hook builds in the caller's arena. Inside a callback it returns
  `error.WouldDeadlock`.
- **Wrong calls** end in a `rejected` event; late results, progress and cancels are dropped.
- **Out of memory.** A message function returns `error.OutOfMemory` and queues nothing. If the
  core thread runs out, or the caller reports a lost message with `reportOutOfMemory`, the host
  pushes `failed` with the error `OutOfMemory` once and handles nothing after that.
- **The allocator** must be thread-safe.

`destroy` handles what is queued, tells the executors to stop and waits for them.

## C ABI

`abi.Abi(Project)` has the same messages as C functions, and `abi.exportAll(Project, "app")`
exports them as `app_create`, `app_send` and so on. `Project` declares `machine`, the generated
file, `create(gpa, io)`, `destroy`, `app`, and optionally `routes`, `timers` and `allocator`.
[Architecture section 6.5](docs/architecture.md#65-c-abi) describes the ABI from the shell's side.

- **Events** are `extern struct`s: an `Event` with a `type` and a pointer to a `Shown`, a
  `Rejected` or a `Failed`. Strings end with a zero byte, an array is a pointer and a count, an
  enum is a `u32` and a flag a `u8`.
- **Values with a type** (the params and the view model of a view, the items of its lists, the
  payload of an action, the payload, the subject and the result of an effect, the data of an
  error that `errorData` declares, the data of a notification and the fields of a form) are a
  `Shaped`, a `?*const anyopaque`: a pointer to the C struct of the type, to a `u32` for a union
  without data, or null where the machine names no type or the type is a struct without fields.
  `Shown.view_id` and the `op_id` of the effect callback are the indices of the view and the
  operation, which say what the pointers point to; the ids of the notification kind, the form
  and the list say it for the others. `resolve` takes the `op_id` and an `Outcome`. The
  `error_id` of an `OpError` is one more than the index of its name in `errorData`, or
  `abi.error_undeclared`, and says what its data points to.
- **Ids.** Every function names a thing of the machine by its id, a `u32`: `send` takes the id
  of the action, `edit` that of the form, `notify` that of the kind and `slice` that of the
  list, each its index in the machine. An id out of range refuses the message. Events keep the
  names beside the ids, and `Shown.actions` is a list of action ids. `send` also takes the
  `view_id`, which only says what the payload points to, since an action's payload type can
  differ by view: the host doesn't compare it with the top view. The revision refuses a message
  sent for another view stack, and the runtime a payload of another type than the action's.
- **Structs.** Every struct of the types file has a C struct of its name (`src/gen_c.zig`,
  `src/cabi.zig`). `bytes` is a `const char *`, `int` an `int64_t`, `float` a `double`, `bool` a
  `uint8_t`, a union a `uint32_t`, and a struct the struct. `[]T` is a pointer `x` and a count
  `x_len`. `{:}T` is a pointer to entries of a `key` and a `value`, and a count. A field of type
  `?T` has a `has_x` flag in front of it; where `T` holds the struct itself, it is a pointer
  that is null when absent. A struct without fields has one `uint8_t` nobody reads.
- **Copies.** A value crosses with one copy in each direction. What a function is passed is
  copied into the message before it returns, and checked on the way: a string that is null or
  not UTF-8, an array that is null though its count is not 0, an enum out of range, the id of
  an action, form or notification kind the machine doesn't have. Such a message ends in a `rejected` event
  that says what is wrong; a result or error data fails its effect as `Internal`.
- **Windows.** `slice` returns an `abi.Window`: its items, one after another, each the C value
  of the list's item type.
- **Memory.** What a callback is passed is valid only during the callback. It is written into
  an arena the core keeps and reuses (`abi.EventBuffer`), so a callback allocates nothing once
  it has grown. The window `slice` returns belongs to the caller, who frees it with `free`.
- **Inside the core** the runtime, the `App` hooks and the executors work on the Zig types.

`uim-gen --header --prefix=<prefix> <machine.ziggy> <out.h>` writes the C header of that ABI:
the functions, the event structs, `<PREFIX>_VIEW_*`, `<PREFIX>_OP_*` and `<PREFIX>_ERROR_*`
constants for `view_id`, `op_id` and `error_id`, `<PREFIX>_ACTION_*`, `<PREFIX>_FORM_*`,
`<PREFIX>_NOTIFICATION_*` and `<PREFIX>_LIST_*` constants for the ids `send`, `edit`, `notify`
and `slice` take, and the structs of the machine's types, named as the types. The prefix is the one passed to `exportAll`. Next to each constant the header says
what the view's params and view model, the operation's payload, subject and result, the
error's data, the notification kind's data and the form's fields point to, and it lists what
the items of each list and the payload of each action are, by view. It declares the structs of the
types a value of the ABI uses, so not those only the state has. A field whose name C reserves,
and two fields that need the same C name, such as `a_len` beside a list `a`, fail the
generation. The tests read the header with `translate-c` and compare the size and the field offsets of every struct,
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
- `Failure`, a union of the errors with declared data.
- `c`: the C struct of every struct of the types file, an `extern struct` of the same name
  (`src/gen_c.zig`). `types.X.C` is `c.X`.
- `Context`: a `?T` field for every param and payload field name (ADR 0025). `Payload`: a union
  with a case for every type an action names as its payload, called as the type, and `none`
  (ADR 0031). `actionConstants(view, action)` is an action's constant `params`
  as a `Context`; a name no view or operation declares is left out.
- The unions the hooks of the app core and the executors take: `ViewParams` and `ViewModel`
  (`union(View)`), `OpParams`, `Request`, `Result`, `Subject` and `Progress`
  (`union(Operation)`), `Fields` (`union(Form)`), `Notification` (over `NotificationKind`) and
  `Item` (over `List`). A case without a type is `void`.
- `conditions`: the machine's conditions as Zig code. `when(view, action, cx)`, `requires(view,
  cx)`, `routeCase(route, case, cx)`, `taskWhen(task, cx)` and `invariantHolds(invariant, cx)`
  take where a condition stands and a `cx` with `state` and `view`, `params` where a condition may
  read them, and `payload` and `error` in a route. A place without a condition holds. The
  runtime calls them.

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
