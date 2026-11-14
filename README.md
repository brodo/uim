# uim – UI machine library in Zig

The UI machine library ([architecture](docs/architecture.md),
[format](docs/ui-machine-format.md)). It needs Zig 0.17.1 and has no dependencies.

The module `uim`, which an app links:

- `src/def.zig`: A machine as its author writes it: `Machine` (also `uim.Machine`), `View`,
  `Action`, `Route`, `Operation`, `Task`, `Target` and the rest of the format, as Zig data
- `src/compile.zig`: `Compiled(machine)`, which builds at compile time what the rest runs a
  machine on: the enums of its names, `Context`, `Payload`, the unions of the hooks, the
  tables, and the dispatch of its conditions
- `src/check.zig`: The checks Zig's compiler doesn't make, run at compile time: the parts fit,
  reachability, detached operations and required params
- `src/machine.zig`: The tables a machine compiles into: `Tables`, `View`, `Action`, `Route`,
  `Operation`, `Task` and `Target`. They hold what the runtime, the C ABI and the simulator
  index: names, kinds, targets, modes and error routes
- `src/runtime.zig`: `Runtime(M)`, which runs the compiled machine `M` against an `App` on the
  Zig types of that machine (format section 10); `App.of(&impl)` wraps the project's hooks
- `src/typed.zig`: `pick`, `merge` and `clear`, which copy fields by name between values of a
  machine's types and a `Context`; `clone`, a deep copy of one; `eql`, which compares two;
  `blank`, one with nothing in it
- `src/cabi.zig`: `Held(T)`, the C struct of a type, built at compile time; `read` and `write`
  copy a value between its Zig type and its C struct, and `read` checks what C can get wrong
- `src/host.zig`: `Host(M)`, the core thread of a `Runtime(M)`: a mailbox for messages from any
  thread, callbacks for events and shell effects, `Executor`s on the threads of an `Io`, and
  timers for tasks
- `src/abi.zig`: The C ABI of a core built on `Host(M)`: the event structs, `Abi(Project)` and
  `exportAll`
- `src/sim.zig`: `Simulation(M)`, the simulator of a `Runtime(M)`: its `Simulator` sends random
  messages from one seed and checks invariants after each; `World.of(&impl)` wraps what the
  project tells it; `simulate`, `replay` and `shrink`
- `src/header.zig`: `write`, which writes the C header of a compiled machine's ABI from its Zig
  types
- `src/gen_main.zig`: `uim-gen`, a program the build compiles for one machine to write that
  header

The tests, each on machines written in Zig beside it:

- `test/compile_test.zig`: What `Compiled` builds for `test/places_machine.zig`: the enums, the
  tables, `Context`, `Payload`, the unions of the hooks, the constants of actions, and its
  conditions in every place one stands
- `test/check_test.zig`: Machines with one mistake each, and the problem the compilation would
  fail with; machines close to a mistake that are accepted
- `test/runtime_test.zig`: The runtime's behaviour on the machines of
  `test/runtime_machines.zig`
- `test/sim_test.zig`: Random sessions on the machines of `test/sim_machines.zig`, and planted
  bugs the simulator must find
- `test/host_test.zig`: The host and the C ABI on `test/host_machine.zig`: messages from many
  threads, executors, shell effects, cancelling, timers, queries and the event structs
- `test/typed_test.zig`: `test/typed_machine.zig` through its C header, as a C compiler reads
  it: the layout of every struct, the constants, the tables of names, and a session
- `test/typed_executor_test.zig`: Typed executors of that machine through a host
- `test/oom_test.zig`: A session of the runtime on `test/oom_machine.zig` in which each
  allocation fails once
- `build.zig`: Builds the module `uim` and the tests; `addMachineHeader` writes the C header of
  a machine in the build of a project that uses the package

## A machine

A machine is a Zig file. It declares its types, the machine and its conditions, and compiles
it:

```zig
const uim = @import("uim");

pub const State = struct { account: Account, notebook: Notebook, forms: Forms };
pub const NoteId = struct { id: []const u8 };

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.LoadAppState"),
    .state = State,
    .conditions = conditions,
    .views = &.{
        .{ .name = .NotesView, .kind = .main, .actions = &.{
            .{ .name = .@"notes.item.select", .do = .to(.@"Op.LoadNote"), .when = .isOpen, .payload = NoteId },
        } },
    },
    .operations = &.{
        .{ .name = .@"Op.LoadAppState", .then = .to(.NotesView) },
        .{ .name = .@"Op.LoadNote", .then = .stay, .mode = .concurrent, .params = NoteId },
    },
};

pub const M = uim.Compiled(machine);

pub const conditions = struct {
    pub fn isOpen(s: *const State) bool {
        return s.notebook.isOpen;
    }
};
```

`uim.Compiled(machine)` is what `Runtime`, `Host`, `abi.Abi` and `sim.Simulation` take. It
declares:

- `State`, and the enums `View`, `Route`, `Operation`, `Task`, `Action`, `Form`,
  `NotificationKind` and `List`. Their values are the indices of the tables, so
  `@backingInt(View.NotesView)` is that view's index in `machine.views`.
- `machine`, the tables, and `definition`, the machine as written.
- `Failure`, a union of the errors with declared data.
- `Context`: a `?T` field for every param and payload field name (ADR 0025). `Payload`: a union
  with a case for every type an action names as its payload, called as the type, and `none`
  (ADR 0031). `actionConstants(view, action)` is an action's constant `params` as a `Context`.
- The unions the hooks of the app core and the executors take: `ViewParams` and `ViewModel`
  (`union(View)`), `OpParams`, `Request`, `Result`, `Subject` and `Progress`
  (`union(Operation)`), `Fields` (`union(Form)`), `Notification` (over `NotificationKind`) and
  `Item` (over `List`). A case without a type is `void`.
- `conditions`: `when(view, action, cx)`, `requires(view, cx)`, `routeCase(route, case, cx)`
  and `taskWhen(task, cx)` call the condition a place names with what it reads from `cx`. A
  place without a condition holds. The runtime calls them.
- `crossing`: the types of the values that cross the C ABI.
- `problem`: what is wrong with the machine, or null.

A machine with a problem doesn't compile: the first one is a compile error such as
`views.Home.actions.open: reaches Item without its required params: id`. The checks (format
section 9):

1. The parts fit: names are defined once, the conditions the machine names exist, forms are
   those of the state, `then` follows an operation, a view that is not a main view can be left,
   and a `requires` leads to a view.
2. Every view, route and operation can be reached from `start` or a task.
3. A detached operation doesn't continue with a blocking or detached one, and its error routes
   don't close a view.
4. Every required param is supplied on every way to a view or operation, and an action only
   clears params its view declares.

Zig's compiler makes the others: a target, a type and a field that don't exist, a constant that
doesn't fit its param, two params of one name with two types, and a condition that reads what
isn't there.

## Runtime

`Runtime(M)` is the runtime of a compiled machine `M`. It has the API of format section 10 in
Zig names: `start`, `send`, `edit`, `resolve`, `progress`, `cancel`, `notify`, `refresh`,
`startTask`, `takeStarted`, `slice`, `availableActions`, `isAvailable` and `isInFlight`. It is pure and single-threaded; the host runs the
requests it hands out and reports back with `resolve`.

```zig
const M = @import("machine.zig").M;
const R = uim.Runtime(M);
const rt = try R.create(gpa, R.App.of(&app));
const ev = try rt.send(.@"notes.item.select", .{ .NoteId = .{ .id = "n1" } }, revision);
```

- **Names** are the enums of the machine: a view is a `M.View`, an action a `M.Action`, an operation
  a `M.Operation`, a task a `M.Task`, a list a `M.List`, an error a `M.Error`. `Rejected.message` is a union that says
  which message was refused: the action of a `send`, the form of an `edit`, the kind of a `notify`,
  the task of a `start_task`, or the request id of a `progress`, a `resolve` or a `cancel`.
- **Values** are the unions of the machine. A `Frame` holds a `M.ViewParams`, an `OpCall` a
  `M.OpParams` and the action's `M.Payload`, a `Request` a `M.Request` and a `M.Subject`, an
  `Outcome` a `M.Result`, and a `Shown` the view's `M.ViewParams` and `M.ViewModel`. `edit` takes a
  `M.Fields`, `notify` a `M.Notification`, `progress` a `M.Progress`, and `slice` returns
  `[]const M.Item`. `State` is the type `state` names.
- **Payloads.** `send` takes a `M.Payload`: a union with a case for every type an action names
  as its payload, and `none` for an action without one, e.g. `.{ .NoteId = .{ .id = "n1" } }`.
  A payload whose case isn't the type the action declares in the top view is `rejected`; nothing
  is checked per field. An app core that reads `call.payload` switches on its case.
- **The context** of an action is a `M.Context`: the top view's params without those a null
  constant clears, then the action's constants, then the payload. A view and an operation take
  the fields they declare from it. A route's condition gets the payload apart from it, as the
  `M.Payload` it was sent as.
- **The app core.** `App.of(&impl)` takes any type and uses the hooks it declares: `state`,
  `prepare`, `subject`, `apply`, `applyError`, `onProgress`, `viewModel`, `slice`, `edit`,
  `onOpen`, `onClose`, `onExternal`. It needs `state`. It needs `prepare`, `subject` or
  `viewModel` if an operation has a request type or a subject type, or a view a view model type;
  without those types the request, the subject and the view model are empty. A hook fails only
  with `error.OutOfMemory`; `slice` may also return `error.NoSuchList`. `prepare` returns a `Prepared`: a
  request, `none`, or an early `fail`. `apply` gets a null result for a call that made no request.
- **What a type can't hold.** A union says which view, operation or list a value is for, and a hook
  can return the case of another one. The request `prepare` built or the result a request was
  resolved with is then the error `Internal` of the operation. A view model, a subject or an item
  of a list fails the machine. Progress data is `rejected`. Nothing else is checked at run time.
- **Error data.** An `OpError` holds an `M.Error` and a `?M.Failure`. An error whose name `error_data`
  declares must carry the data of that name; otherwise it becomes `Internal`. Another error carries
  none.
- **Conditions** are the functions the machine names, called through `M.conditions`.
- **A machine without operations** has no value of `M.Operation`, so it has no call and no request.
- **Memory.** An `Event` and what it points to stay valid until the next call that changes the
  runtime. Values passed to a hook are valid during the hook; values a hook returns are allocated
  with the allocator it is given.
- **Who owns a value.** A request in flight owns one copy of the context and the payload of the
  action behind it; its call, its `then` and its error routes read that copy. An open view owns
  its params, and a `Shown` points at them. A view that closes while a message is handled is
  freed when the next message begins, so the context of an action points into the top view's
  params. An error's name and cause are copied once, and a `Shown` points at that copy.
- **Requests.** A request lives while it is in flight. A driver that reads it longer, such as
  the host for the job of an executor, copies it.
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
- **Values.** A value is made from its Zig type: a string is `"sample"`, a number 0 to 5, an
  enum any case, a list one to three items, a `?T` there or not, and a struct that holds itself
  ends after a few levels.
- **Invariants.** The generic ones are built in: an available action is never rejected, the
  machine never fails, no operation ends in `Internal`, the stack is one main view with others on
  top, every other view can be left, an open view's form is published, a request in flight is
  held, nothing runs once every request finished, and a notification from the world is accepted.
  A project's own invariants are checked by the `check` hook of its `World`.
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
- **Out of memory.** The host aborts. A message function returns nothing.
- **The allocator** must be thread-safe.

`destroy` handles what is queued, tells the executors to stop and waits for them.

## C ABI

`abi.Abi(Project)` has the same messages as C functions, and `abi.exportAll(Project, "app")`
exports them as `app_create`, `app_send` and so on. `Project` declares `machine`, the compiled
machine, `create(gpa, io)`, `destroy`, `app`, and optionally `routes`, `timers` and `allocator`.
[Architecture section 6.5](docs/architecture.md#65-c-abi) describes the ABI from the shell's side.

- **Events** are `extern struct`s: an `Event` with a `type` and a pointer to a `Shown`, a
  `Rejected` or a `Failed`. Strings end with a zero byte, an array is a pointer and a count, an
  enum is a `u32` and a flag a `u8`.
- **Values with a type** (the params and the view model of a view, the items of its lists, the
  payload of an action, the payload, the subject and the result of an effect, the data of an
  error that `error_data` declares, the data of a notification and the fields of a form) are a
  `Shaped`, a `?*const anyopaque`: a pointer to the C struct of the type, to a `u32` for an
  enum, or null where the machine names no type or the type is a struct without fields.
  `Shown.view_id` and the `op_id` of the effect callback are the indices of the view and the
  operation, which say what the pointers point to; the ids of the notification kind, the form
  and the list say it for the others. `resolve` takes the `op_id` and an `Outcome`. The
  `error_id` of an `OpError` and of an `ErrorInfo` is the index of the error in `M.Error`; it says
  what the data of an `OpError` points to.
- **Ids.** Every function names a thing of the machine by its id, a `u32`: `send` takes the id
  of the action, `edit` that of the form, `notify` that of the kind and `slice` that of the
  list, each its index in the machine. An id out of range refuses the message. Events carry
  ids too: the view, the stack, the actions, the operation the machine waits for and the
  operation and the task of a request in flight. The header has a table of the names of each
  kind of id, such as `app_view_names`, for logging. `send` also takes the
  `view_id`, which only says what the payload points to, since an action's payload type can
  differ by view: the host doesn't compare it with the top view. The revision refuses a message
  sent for another view stack, and the runtime a payload of another type than the action's.
- **Structs.** Every struct that crosses has a C struct, `cabi.Held(T)`, built at compile time
  (`src/cabi.zig`). `[]const u8` is a `const char *`, an int of 8, 16, 32 or 64 bits the C int
  of that width, an `f32` a `float`, an `f64` a `double`, a `bool` a `uint8_t`, an enum a
  `uint32_t`, and a struct the struct. `[]const T` is a pointer `x` and a count `x_len`. A field
  of type `?T` has a `has_x` flag in front of it; a `?*const T`, for a struct that holds itself,
  is a pointer that is null when absent. A struct without fields has one `uint8_t` nobody
  reads. Any other type, such as a `u7`, a hash map or a list of lists, is a compile error. A
  pointer of a C struct to a struct is a `?*const anyopaque` in Zig, since a built struct can't
  name itself; `cabi.itemsOf` and `cabi.boxOf` read one.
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

`uim-gen --prefix=<prefix> <out.h>` writes the C header of that ABI for the machine it was
built with: the functions, the event structs, `<PREFIX>_VIEW_*`, `<PREFIX>_OP_*` and
`<PREFIX>_ERROR_*` constants for `view_id`, `op_id` and `error_id`, `<PREFIX>_ACTION_*`,
`<PREFIX>_FORM_*`, `<PREFIX>_NOTIFICATION_*`, `<PREFIX>_LIST_*` and `<PREFIX>_TASK_*` constants
for the other ids, a table of the names of each kind of id (`<prefix>_view_names` and so on),
and the structs of the machine's types, named as the Zig types without their namespace. The
prefix is the one passed to `exportAll`. Next to each constant the header says what the view's
params and view model, the operation's payload, subject and result, the error's data, the
notification kind's data and the form's fields point to, and it lists what the items of each
list and the payload of each action are, by view. It declares the structs of the types a value
of the ABI uses, so not those only the state has. A field whose name C reserves, and two
things that need the same C name, are compile errors. The tests read the header with
`translate-c` and compare the size and the field offsets of every struct, and the constants,
with the Zig side.

## Build

```bash
cd uim; zig build test
```

## Use in a project

The project lists the package in its `build.zig.zon` and imports the module:

```zig
const uim_dep = b.dependency("uim", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("uim", uim_dep.module("uim"));
```

Its machine is a file of its own source that imports `uim`, as above.

`addMachineHeader` returns the C header of the ABI that `uim.abi.exportAll` exports under the
prefix given last. The machine file declares `M`, the compiled machine; it may import `uim` and
files beside it:

```zig
const header = @import("uim").addMachineHeader(b, uim_dep, "app.h", b.path("src/machine.zig"), "app");
b.getInstallStep().dependOn(&b.addInstallHeaderFile(header, "app.h").step);
```

The header is written again whenever the machine changes.
