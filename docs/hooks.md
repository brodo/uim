# The hooks of an app core

The app core is the part of an app the project writes beside its machine: its model, and the
functions the runtime calls, its **hooks**. This is the reference of every hook: its signature,
when the machine needs it, when the runtime calls it, on which thread, and what it may do.
[getting-started.md](getting-started.md) writes the hooks of a small app, and
[ui-machine-format.md](ui-machine-format.md) says what each value of the machine means.

- [How the runtime calls a hook](#how-the-runtime-calls-a-hook)
- [The live state](#the-live-state): `state`, `windowState`, `project`, `given`
- [Views and windows](#views-and-windows): `viewModel`, `appErrorModel`, `slice`, `onOpen`,
  `onClose`, `onOpenWindow`, `onCloseWindow`, `opens`
- [Forms](#forms): `validate`, `edit`, `onRefused`
- [Calls](#calls): `prepare`, `subject`, `step`, `applyError`, `onProgress`, `doing`, `reopens`
- [Withheld actions](#withheld-actions): `whyNot`
- [Changes from outside](#changes-from-outside): `onExternal`, `sources`, `onSourceEnded`
- [What a call hook is handed](#what-a-call-hook-is-handed)

## How the runtime calls a hook

The project wraps a pointer to its app core, `uim.Runtime(M).App.of(&core)`, where `M` is the
compiled machine, `uim.Compiled(machine)`. The runtime calls each hook by its name, as a method of
the core's type: `core.viewModel(arena, view, …)`.

- **Checked when it is compiled.** `App.of` refuses a core that lacks a hook its machine needs,
  with an error that names the hook and what in the machine needs it, such as
  ``Core has no `step` hook for the machine's effects`` (`uim.check.appCore`). A hook no part of
  the machine needs may be left out; the runtime then does what the entry below says.
- **Typed per case.** A hook about one view, operation, form, list, condition, projection,
  notification kind, source or kind of window takes it as a `comptime` parameter and gets the
  types of that one: `viewModel` of `.Shelf` returns `M.ViewModelOf(.Shelf)`, and a view model of
  another view doesn't compile. A `switch` on the `comptime` parameter compiles the branch of each
  case alone.
- **Reading hooks** only read the model: `state`, `windowState`, `opens`, `reopens`, `prepare`,
  `subject`, `viewModel`, `appErrorModel`, `validate`, `doing`, `whyNot`, `slice`, `sources`,
  `project` and `given`. The runtime calls them on a `*const` core, so each takes `*const Core`
  or `Core` by value, and `App.of` refuses one that takes a pointer it can write through, such as
  `Core.viewModel must take *const Core: it only reads`. `const` is shallow: it keeps a hook from
  writing the core's own fields, not from writing through a pointer the core holds. A reading
  hook may be called more than once for the same model, and its answer is kept no longer than
  the entry says.
- **The other hooks change the model**: `step`, `applyError`, `onProgress`, `edit`, `onRefused`,
  `onOpen`, `onClose`, `onOpenWindow`, `onCloseWindow`, `onExternal` and `onSourceEnded` take
  `*Core`. After each, the runtime forgets the live state, the answers of the projections, what
  the actions are given and what `validate` said, and asks again where it needs them.
- **One thread at a time.** The runtime is not thread-safe, and every hook runs on the thread
  that drives it, never two at once: the host's core thread for an app (`uim.Host`, and the C ABI
  built on it, from `create` to `destroy`), the test's thread for a journey, and the core thread
  of the session's host, or the scheduler's one thread, in the simulator. A hook needs no lock for
  the model. An executor runs on other threads and never calls a hook.
- **No IO, no time, no failure.** A hook reads nothing of the world: no file, no network, no
  clock, no randomness and nothing of the process. The world reaches the model as the outcome of
  an effect, a notification or a run of a source, and the time as the data of an interval
  (ui-machine-format.md, section 7.3). So the runtime and the app core are a function of the
  messages they receive, which a message log replays. No hook returns an error: `prepare` and
  `step` fail their operation by returning one of the machine's errors, and a hook that runs out
  of memory ends the process, as `uim.must(x)` does for the allocation `x`.
- **Nothing is sent from a hook.** A hook calls no function of the runtime or the host: what
  happens next is what it returns.
- **What is sometimes so is stated, and read by nothing.** A hook, or any function it calls,
  states a name of the machine's `sometimes` where it holds, `uim.Sometimes(M).at(.name,
  condition)`, which a simulation counts (ui-machine-format.md, section 7.4). In a test build the
  line writes into the runtime's record, which the runtime installs on the thread while it
  handles a message; the hook reads nothing of it, and decides the same with it or without. In
  the app as it ships the line is nothing.
- **Memory.** A reading hook allocates what it returns in the arena it is handed, which lives as
  long as the entry says; it never frees. A hook that changes the model copies into the model's
  own memory what it keeps of what it is handed, which lives only for the call.

## The live state

**`state`**

```zig
pub fn state(c: *const Core, arena: Allocator, running: []const Rt.Running) M.State
```

- Required always.
- The live state of the app, of the machine's `state` type, which the conditions read with
  `.state(…)` and `.live`.
- Called when a condition first reads it after it was forgotten: once per message, and again
  after a hook that changes the model or when the calls in flight change. `running` is every call
  in flight (below).
- `arena` lives until the live state is forgotten.

**`windowState`**

```zig
pub fn windowState(
    c: *const Core,
    arena: Allocator,
    comptime kind: M.WindowKind,
    window: M.WindowRef,
    running: []const Rt.Running,
) M.WindowStateOf(kind)
```

- Required where a kind of window declares a `state`.
- The live state of the window `window`, which a condition reads with `.window(…)`.
- Called as `state` is, for each window a condition reads it in.

**`project`**

```zig
pub fn project(
    c: *const Core,
    arena: Allocator,
    comptime projection: M.Projection,
    window: ?M.WindowRef,
    argument: M.ArgumentOf(projection),
    running: []const Rt.Running,
) M.AnswerOf(projection)
```

- Required where the machine declares `projections`.
- The answer of a fact of the model about a param, such as whether the item a menu is on can be
  moved, for `argument`, the value of the param (ui-machine-format.md, section 6.1). `window` is
  the window the condition reads it in, null for a route reached in no window.
- Called where a condition first reads the projection of that argument while the live state
  stands; the answer is kept, per window and once for the app, as long as the live state.
- It switches over the projections, so one without an answer doesn't compile.

**`given`**

```zig
pub fn given(
    c: *const Core,
    arena: Allocator,
    comptime view: ?M.View,
    comptime action: M.Action,
    window: ?M.WindowRef,
    params: M.GivenParamsOf(view),
    running: []const Rt.Running,
) M.GivenOf(view, action)
```

- Required where an action names `given`.
- What the app core gives `action` where `view`, the top view of `window`, takes it, with the
  view's params, such as the item selected for a menu bar's Delete: a value of the model. For an
  action of the app, `view` and `window` are null and `params` is `void` (ui-machine-format.md,
  section 3.1).
- Called where the action's `when` first reads a param of it, or the action is sent, and kept as
  long as the live state; a send takes the answer its availability read. Nothing of it is in a
  message or a log: a replay asks again.
- It switches over the actions, and a place given nothing is `comptime unreachable`.

## Views and windows

**`viewModel`**

```zig
pub fn viewModel(
    c: *const Core,
    arena: Allocator,
    comptime view: M.View,
    window: M.WindowRef,
    params: M.ViewParamsOf(view),
    err: M.ErrorHeld(view),
    running: []const Rt.Running,
) M.ViewModelOf(view)
```

- Required where a view has a `view_model`; without it every view model is `void`.
- What a shell draws of an open view, with the view's own params and the error it holds.
- Called for every open view of every window each time an event is built: a view under a dialog
  stays on screen and is drawn from its own model.
- `err` is `void` for a view no error route opens, `M.ErrorOf(view)` for one only error routes
  open, and `?M.ErrorOf(view)` for one another way opens too: the operation that failed, of
  `M.FailedInto(view)`, with the error's name, its cause and its data. A switch over the operation
  without a default words each, so an operation that newly opens the view doesn't compile until
  it is worded.
- `arena` lives as long as the event. A view model that points into the model points at memory
  the next message may change: a driver that keeps an event past the next message, as a journey
  does, reads a copy (`uim.typed.clone(arena, …)`).

**`appErrorModel`**

```zig
pub fn appErrorModel(c: *const Core, arena: Allocator, err: M.AppError) M.AppErrorModel
```

- Required where the machine names `app_error_model`.
- What a shell shows of the app's error, the error of a call made in no window that no window
  shows: the operation that failed, of `M.FailedInTheApp`, with the error's name, cause and data.
- Called once for each event that carries the app's error.

**`slice`**

```zig
pub fn slice(
    c: *const Core,
    arena: Allocator,
    comptime view: M.View,
    comptime list: M.List,
    window: M.WindowRef,
    params: M.ViewParamsOf(view),
    err: M.ErrorHeld(view),
    offset: usize,
    limit: usize,
) ?[]const M.ItemOf(list)
```

- Optional; without it every range is null, as for a list the app core has no items for (`NULL`
  over the C ABI).
- A range of a long list of the view, which the view names in `lists`: what a shell reads past
  the first part its view model carries (ui-machine-format.md, section 3.4). Null where the app
  core has none.
- Called by the query `slice` of the runtime or the host, for the open view of the window nearest
  the top that names the list. It is no message, and changes nothing.
- `arena` is the caller's.

**`onOpen`** and **`onClose`**

```zig
pub fn onOpen(
    c: *Core,
    comptime view: M.View,
    window: M.WindowRef,
    params: M.ViewParamsOf(view),
    err: M.ErrorHeld(view),
) void
pub fn onClose(c: *Core, comptime view: M.View, window: M.WindowRef, params: M.ViewParamsOf(view)) void
```

- Optional.
- A view opened in `window`, with its params and the error it holds, and a view closed: set up
  and discard what belongs to the open view, such as its form, `forms.openFor(view, params)` of a
  `uim.FormStore(M)`.
- Called for each view the stack takes on and lets go of, in the message that does it.

**`onOpenWindow`** and **`onCloseWindow`**

```zig
pub fn onOpenWindow(c: *Core, window: M.WindowRef) void
pub fn onCloseWindow(c: *Core, window: M.WindowRef) void
```

- Optional.
- A window opened, before its first view opens, and closed, after its last view closed: set up
  and discard what is the window's, kept by its id. A `.reopen` is a close and an open of the same
  id.

**`opens`**

```zig
pub fn opens(c: *const Core, arena: Allocator, comptime kind: M.WindowKind) []const M.WindowParamsOf(kind)
```

- Required where a target is an `.openEach`.
- The params of the windows `.openEach(kind)` opens, in their order: the windows a session
  restores.

## Forms

**`validate`**

```zig
pub fn validate(c: *const Core, arena: Allocator, comptime form: M.Form, window: M.WindowRef) Rt.Checked(form)
```

- Required where the machine has `forms`.
- The fields of the form of the top view of `window` as the app core holds them, with an error
  and a hint per field, null for none, and the fields that are quiet: not valid, with nothing to
  show yet (ui-machine-format.md, section 8). A field with an error, or quiet, keeps the form
  from being valid, and so keeps out each action with `valid_form`.
- Called for the top view's form when it opens, after an edit, before an action with
  `valid_form`, and after a hook that changes the model; kept until then.

**`edit`**

```zig
pub fn edit(c: *Core, comptime form: M.Form, window: M.WindowRef, fields: M.FieldsOf(form)) void
```

- Optional; without it an edit changes nothing.
- The fields an edit of the shell sent, the ones that changed, the others null: merge them,
  `forms.edit(form, fields)`. Called for an edit of a form an open view of the window has.

**`onRefused`**

```zig
pub fn onRefused(c: *Core, comptime form: M.Form, window: M.WindowRef) void
```

- Optional.
- A submit, an action with `valid_form`, was refused by the form of the top view, as it was not
  valid. The top view is shown again after it, so an app core that shows more of a form after a
  submit, such as the errors of its quiet fields, does so here.

## Calls

A call is made each time the machine reaches an operation. Its hooks are handed `call`, typed for
the operation: `Rt.Call(op)`, and in `step` `Rt.StepCall(op)` ([below](#what-a-call-hook-is-handed)).

**`prepare`**

```zig
pub fn prepare(c: *const Core, arena: Allocator, comptime op: M.Operation, call: Rt.Call(op)) Rt.Prepared(op)
```

- Required where an operation has a `request` type; without it every call has the empty request.
- The request of the call, `.{ .request = … }`, made once from the model: what the call is to do,
  with every value it needs, which every step reads, so a step never reads a model that changed
  while the call ran. Or `.{ .fail = … }`, an error of the machine that fails the call before any
  step, such as a form that is not valid any more.
- Called when the call is made, before its first step; a blocking or detached call reached while
  the slot is taken fails with `Busy` before it is prepared.
- It changes nothing: what a call changes when it starts, its first step changes, which for a call
  that waits for one of its subject is when its turn comes.
- `arena` is the call's and lives until it ends. The runtime keeps the request as it is returned,
  without a copy: what it points at lives, and is unchanged, until the call ends. So the request
  is made in `arena` whole, or points only at what does not change: one that points into the
  model or a form points at memory that may change before the call ends.
- The simulator holds every request to that: a request that changed between `prepare` and a
  step, or the call's end, is a violation (simulation.md, section 6).

**`subject`**

```zig
pub fn subject(c: *const Core, arena: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.Subject
```

- Required where an operation has `subject = true`.
- What the call acts on, of the machine's `subject` type: the calls of one subject that write it
  run one at a time, and a newer call of a concurrent operation replaces an older one of its
  subject only (ui-machine-format.md, section 5). Called once `call.request` is made.
- The runtime copies what it returns into the call's arena, as it copies the call's payload and
  params, so a subject may point into the model.

**`step`**

```zig
pub fn step(c: *Core, arena: Allocator, comptime op: M.Operation, call: Rt.StepCall(op), last: ?M.Last(op)) M.Next(op)
```

- Required where the machine has effects; without it every call is done at its first step.
- The steps of a call. `last` is null for the first step; after that it is how the effect the
  call waited for ended, a case of `M.Last(op)` per effect the operation lists, each `.result` or
  `.failure`, `Cancelled` among the failures. It folds that into the model and answers
  `M.Next(op)`: the request of the next effect, a case per effect, `.done`, or `.fail` with the
  error that fails the operation. An operation that `asks` may also answer `.ask`, a question,
  and is handed `.asked` with its answer or `Cancelled` (ui-machine-format.md, section 5).
- Called at the first step once the call may begin, and after each effect it asked for ended:
  with a result or a failure an executor or the shell reported, `Cancelled` after a cancel, or
  `Internal` for a result of another effect. A call that a newer one replaced takes no step more.
- `call.stopping` is true from the step that hears that the call's window closes, or the app
  quits, on: each effect it asks for is told to stop, and where it ends, no route of it is
  followed.
- The effect it asks for is copied into the call, so `arena` lives for the message. What the call keeps
  between its steps it writes in `call.kept`, allocated with `call.keep`, which lives until the
  call ends.

**`applyError`**

```zig
pub fn applyError(c: *Core, comptime op: M.Operation, call: Rt.Call(op), err: M.OpError) void
```

- Optional.
- An error of a call that no `step` saw: `Busy`, when the slot was taken and the call was not
  prepared; the error `prepare` failed the call with, which a reading hook could not keep;
  `Superseded`, when a newer call of a concurrent operation and of its subject replaced it; and
  `Cancelled`, for a call that waited for its subject before its first step when its window
  closed or the app quit.

**`onProgress`**

```zig
pub fn onProgress(c: *Core, comptime op: M.Operation, call: Rt.Call(op), data: M.StepProgress(op)) void
```

- Optional.
- A progress report of the effect the call waits for, from its executor or the shell, a case per
  effect the operation lists. The latest data is in the call's entry of `running` either way.

**`doing`**

```zig
pub fn doing(c: *const Core, arena: Allocator, comptime op: M.Operation, call: Rt.Call(op)) []const u8
```

- Optional; without it the words are empty.
- What a call in flight is doing, in the app's words, such as "Saving the shelf…": `call.step` is
  its step, `call.effect` its effect and `call.asking` the view it asks the person with. Called
  once for each call in flight when an event is built, which carries it as the call's `doing`.

**`reopens`**

```zig
pub fn reopens(c: *const Core, arena: Allocator, comptime op: M.Operation, call: Rt.Call(op)) M.ReopensOf(op)
```

- Required where a `then` is a `.reopenWith` or a `.openWith`.
- The params the window of a call of `op` that is done takes, or those of the window a
  `.openWith` opens or brings to the front, read from what the call found: `call.request` and
  `call.kept` (ui-machine-format.md, section 3.5). A replay of a log gives the window the params
  the log holds and doesn't ask it.

## Withheld actions

**`whyNot`**

```zig
pub fn whyNot(
    c: *const Core,
    arena: Allocator,
    comptime condition: M.Condition,
    window: M.WindowRef,
    reason: M.ReasonOf(condition),
    action: M.Action,
) []const u8
```

- Required where a condition names its reasons (`why`).
- Why `action` of the top view of `window` is withheld, in the app's words for that action: a
  shell shows it as the help of the disabled control. It switches over the reasons, so a reason
  without words doesn't compile; a condition with no reasons is `comptime unreachable`.
- Called once for each withheld action when an event is built.

## Changes from outside

**`onExternal`**

```zig
pub fn onExternal(c: *Core, comptime kind: M.NotificationKind, window: ?M.WindowRef, data: M.NotificationOf(kind)) void
```

- Optional; without it a notification changes nothing.
- A change from outside, a notification with its data: from `notify` for a kind no source posts,
  or from a run of the source that posts it, in the run's window, null for a source of the app.
  The time reaches the model this way, as the data of an interval (ui-machine-format.md, section
  7.3).

**`sources`**

```zig
pub fn sources(
    c: *const Core,
    arena: Allocator,
    comptime source: M.Source,
    window: ?M.WindowRef,
) M.SourceRequestsOf(source)
```

- Required where a source has a `request` type.
- The requests of a source whose condition holds, each a run of it: `?R` for a source of one run,
  `[]const R` for one of `.many`. A request that is new turns a run on, one that is gone turns it
  off, and one given again runs on.
- Called after each message, per window for a source of a kind and with null for one of the app.

**`onSourceEnded`**

```zig
pub fn onSourceEnded(
    c: *Core,
    comptime source: M.Source,
    window: ?M.WindowRef,
    request: M.SourceRequestOf(source),
    err: ?M.OpError,
) void
```

- Optional.
- A run of the source ended by itself, with the error it ended with or none: its runner returned,
  or the shell said so with `end_run`.

## What a call hook is handed

`Rt` is `uim.Runtime(M)`. `Rt.Call(op)`, as `prepare`, `subject`, `applyError`, `onProgress`,
`doing` and `reopens` get it, holds:

- `action`: the action that led to the call with its payload, `M.CallAction(op)`, a union of the
  actions that can reach the operation, each holding its payload, `void` for none; optional where
  the operation can also run without one, from the start or as a task. An action an edit of a
  field sends (`on_edit`) is among them, with the value edited as its payload. A hook switches
  over it without a default.
- `params`: the params of the operation, `M.OpParamsOf(op)`, taken from the action's context.
- `form`: the form the action submitted, for an action with `valid_form`.
- `view`, `stack`: the top view and the stack of views when the call was made.
- `task`: the task that made the call, null for one of the person's.
- `mode`, `id`, `window`: its mode, its id, under which each effect is reported, and the window
  it was made in, null for none.
- `request`: what `prepare` made, null in `prepare`.
- `subject`: what the call acts on, null in `prepare` and for an operation without one.
- `step`, `effect`: the effect the call waits for with its request, and in `step` the one that
  just ended; null before the first and while the call waits for one of its subject.
- `kept`: a `*const M.KeptOf(op)`, what the call keeps between its steps, null in `prepare` and
  `subject`, and in `applyError` for a call that was not prepared.
- `asking`: the view the call asks the person with while it asks.
- `cancelling`: the call is marked as cancelling, from `cancel` until a step ends with
  `Cancelled` or a question ends.

`Rt.StepCall(op)`, as `step` gets it, holds the same, with `request` always there, `kept` a
`*M.KeptOf(op)` to write, `keep`, the allocator of what lives as long as the call, and
`stopping`. `call.read()` is the call as a `Call(op)`, for a function `step` shares with another
hook.

`running`, which `state`, `windowState`, `viewModel`, `project` and `given` are handed, is every
call in flight as data: its id, operation, mode, window, task, `cancellable`, `cancelling`,
subject, the effect it waits for, its latest progress and the view it asks with. Its words are
not in it; `running[i].call(op)` reads what a call of `op` was made with, null for one of another
operation, valid during the hook. A call that waits for one of its subject has all of it but a
step, so a view model can say what such a call is about to change. The app core keeps no table
of the calls of its own.
