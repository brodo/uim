# UI machine architecture: pure core, injected IO, thin shells

An app built on the UI machine library has three layers: a core with all logic, IO that is
injected into it, and thin native shells that render. The design borrows from
[Crux](https://github.com/redbadger/crux), with one big difference: Crux runs all IO in the
shells, while this library lets the core's side run IO too, injected as **executors**.

- [getting-started.md](getting-started.md): A small app built from nothing, each layer below in
  real code; the place to start
- [ui-machine-format.md](ui-machine-format.md): The machine, which is written in Zig, and the
  runtime's contract (section 10). This document uses that contract's names
- [hooks.md](hooks.md), [simulation.md](simulation.md), [shells.md](shells.md): The hooks of an
  app core, the simulator and its world, and what a shell on a new platform does
- [uim/](../README.md): The Zig library, which implements the contract

The examples are taken from a notes app that syncs with a server, as in the format.

1. [Layers](#1-layers)
2. [The message cycle](#2-the-message-cycle)
3. [Executors and routing](#3-executors-and-routing)
4. [Where state lives](#4-where-state-lives)
5. [Testing](#5-testing): [simulation testing](#51-simulation-testing),
   [recording and replaying a session](#52-recording-and-replaying-a-session)
6. [Threads, the core actor and the C ABI](#6-threads-the-core-actor-and-the-c-abi):
   [the runtime is synchronous](#61-the-runtime-is-synchronous),
   [one core thread with a mailbox](#62-one-core-thread-with-a-mailbox),
   [events are pushed to the shells](#63-events-are-pushed-to-the-shells), [the host](#64-the-host),
   [C ABI](#65-c-abi)
7. [Calls beside the user, cancelling, typed steps and long
   lists](#7-calls-beside-the-user-cancelling-typed-steps-and-long-lists)

## 1. Layers

```
┌────────────────────────────────────────────────────────┐
│ shells, one per platform: UI only                      │
│   draw shown events, send actions and form edits,      │
│   read ranges of long lists, run shell effects         │
│   (clipboard, open URL, pickers)                       │
└────────────────────────────────────────────────────────┘
      │ app_send, app_edit, app_resolve,       ^ callbacks: events,
      │ app_slice, …                           │ shell effects
      v                                        │
┌────────────────────────────────────────────────────────┐
│ C ABI (abi.Abi), one header from uim-gen: a C struct   │
│   in becomes a Zig value, an event or effect out       │
│   becomes C structs; one copy each way                 │
└────────────────────────────────────────────────────────┘
      │ queues messages,                       ^ events,
      │ waits for queries                      │ shell effects
      v                                        │
┌────────────────────────────────────────────────────────┐     ┌────────────────────┐
│ host (Host): the core thread and its mailbox; sends an │ job │ core executors     │
│   effect with a route to its executor, on a thread of  ├────>│ and runners        │
│   the Io, and one without to the shell; runs a run of  │<────┤ (injected, do IO): │
│   a source with a route on a thread of its own, and    │ run │ files, network,    │
│   hands one without to the shell                       │     │ clock; return an   │
└────────────────────────────────────────────────────────┘     │ outcome, report    │
      │ one message at a time                  ^ events,       │ progress, post     │
      v                                        │ effects, runs └────────────────────┘
┌────────────────────────────────────────────────────────┐
│ runtime (Runtime(M), generic, pure): the machine, the  │
│   view stack, availability, routes, error routing,     │
│   the calls in flight, the order of the calls of one   │
│   subject and of the effects of one turn, the runs of  │
│   the sources that are on; it                          │
│   calls the app core's hooks:                          │
│  ┌──────────────────────────────────────────────────┐  │
│  │ app core (App.of(&impl), per project, pure): the │  │
│  │   model, the request and the steps of each       │  │
│  │   operation, state, view models, form validators │  │
│  └──────────────────────────────────────────────────┘  │
└────────────────────────────────────────────────────────┘
```

- Runtime
  - Generic or per project: generic (the library)
  - Does IO?: no
  - Zig: `Runtime(M)` (`src/runtime.zig`), on the compiled machine `M = uim.Compiled(machine)`
- App core
  - Generic or per project: per project
  - Does IO?: no
  - Zig: the hooks behind `App.of(&impl)`, each called for one operation, view, list or form
    with the types of that one
- Host / bridge
  - Generic or per project: generic
  - Does IO?: none of the app's own: no files, no network, nothing of the app's data. It owns the
    core thread and its mailbox, and calls each executor, and the runner of each run of a
    source, on a thread of its `Io` (§6.4)
  - Zig: `Host` (`src/host.zig`), `abi.Abi` (`src/abi.zig`)
- Executors and runners
  - Generic or per project: per project (some generic: clock, files; `uim.host.every`, the
    runner of an interval)
  - Does IO?: **yes**
  - Zig: `Executor.of(effect, &impl)` for one effect or `Host.routesOf(effects, &impl)` for
    many, on the types of each effect; `Host.sourceRoute(source, &impl)` for the runs of a
    source
- Shells
  - Generic or per project: per project and platform
  - Does IO?: UI only

A test checks these layers from the source and from the types (§5).
"No IO" refuses all of `std.Io` but its `Writer` and `Reader`, its clock with it, and allows
`std.time`, whose units and calendar read no clock. It refuses what writes to the standard error
by itself, `std.log` and what of `std.debug` prints, dumps or locks it, and allows a panic and an
assertion. So the check a test makes of a machine's stacks, which logs the stack too deep, is in
a file of the testing layer (`src/stacks_expect.zig`), beside the listing, which does no IO.
The simulator runs the seeds of an exploration on threads of the `Io` it is handed, and does no
other IO (§5.1), but in three files of a layer of its own, of what the process leaves as it ends:
what names its sessions (`src/sessions.zig`) handles the signal of an abort and writes to the
standard error, the file a session keeps its history in (`src/kept.zig`) is created,
written, closed and deleted in a directory a caller names, and the page that guards a task's
stack on the scheduler (`src/guard.zig`) is made one that may not be read or written.
What an app core states is sometimes so (`src/assertions.zig`) does no IO, and writes the record
a runtime installs in a variable of the thread; whether it counts reads what the program's root
file declares of the library (`src/options.zig`), a layer of one file that the check, given the
root file of no program, refuses nothing.

"Pure" means no IO, no clock and no randomness. Time and ids come in as data. The runtime plus the
app core is a deterministic function of the messages it receives: the simulator relies on it to
run a seed again and replay a session's history (§5.1), and a message log on it to bring a fresh core to
the state of a recorded session (§5.2).

**The runtime and the host assert what they need and what they leave.** A function of theirs
that changes state says so with `uim.Always.at(.name, condition)`, which names what must hold and
ends the process with a panic that names it where it fails (`src/assertions.zig`), from what it
has at hand: that a call is
handed no step at its first and the effect it waited for at each after, that a slot holds one
call, that the id of a call, a window or a run is never 0 and never given twice, that a view
opens over what its kind opens over and within the stack's bound, that the mailbox hands the
core thread its messages in the order of their numbers. A build with safety checks
(`Debug`, `ReleaseSafe`) ends the process where one fails. What comes from outside is not
asserted: a message of a shell, an outcome of an executor and what a runner posts are refused
with `rejected` or dropped as a race (§6.4), and a machine that is wrong does not compile. What a
test passes the simulator's public functions is not asserted either: turns out of order, a
script of another seed than its first turn, no seed, and a count of 0 where one divides are
refused with an `sim.InputError` before a session starts (§5.1).

**The files of `src/` depend on each other one way:** no two need each other, in a map of what
depends on what. Within a file, what names each other is accepted where it is the shape of the
thing: a type that holds itself through another, as a figure holds a group of figures, a function
that writes a value and the one that writes a list of them, a type worked out from the type of its
fields (`cabi.zig`), and a pass over a file with the table it fills (`docs.zig`). A machine and
its conditions name each other too, as a condition is typed on the machine that names it.

**Two words name more than one thing.** The docs and the API say which one by what stands
beside the word:

- *request*
  - the request of a call: what `prepare` makes of the model once, the operation's `request`
    type, `call.request` (`M.OpRequestOf(op)`)
  - the request of an effect: what an executor runs, the effect's `request` type, which `step`
    answers with and a job holds (`M.RequestOf(effect)`, `M.Request`)
  - the request of a run of a source: what the `sources` hook gives, each turning a run on
    (`M.SourceRequestOf(source)`)
  - `Runtime(M).Request`: a call in flight as the runtime hands it to its driver, with its
    call, the request of the call and the effect it waits for with that effect's request
    (`takeStarted`, `request(id)`, `waiting(window)`)
  - a request id, `request_id`: the id of a call, under which its effects are resolved, named
    so in the runtime's functions and the C ABI's
- *turn*
  - the turn of a subject: the calls of one subject that write it run one after the other,
    and a call waits for its turn, has begun or was replaced (`Runtime(M).Turn`, `turnOf(id)`)
  - a turn of effects: one of the machine's `turns`, which an effect takes (`Effect.turn`), so
    the effects of one turn run one at a time in the order their steps asked (`InTurn`)
  - a turn of a simulated session on a scheduler: a place where it goes on with another seed
    (`Simulation(M).Turn`, a list of them giving a session its course, `courseTurns`, §5.1)

## 2. The message cycle

1. The shell sends a user action: `send(window, action, payload)`, to the window it acts in, or
   to the app with no window for an item of the menu bar that needs none.
2. The runtime checks it (is the action available, does the payload match) and resolves the
   machine's targets. Most actions end at a view, and the runtime returns
   `Shown(stack, actions, …)`: an entry for each open view, with its view model. A target that
   shows a view and goes on over it (`.over`) places the view as a view target does and resolves
   its second target in the same loop, the view on top, so one `Shown` carries both.
3. If the machine reaches an **operation**, the runtime makes a **call** of it, and the app core
   makes the call's **request** from the model once (`App.prepare`): what the call is to do, with
   every value it needs. `prepare` only reads: what the call changes when it starts, its first
   step changes. No executor gets the request; every step of the call reads it. The operation's
   *mode* says what the machine does meanwhile (§7.1):
   - For a **blocking** operation the window waits, or the app for a call made in no window.
     The runtime returns `Shown` with the call in `running` as the entry of the window whose
     mode is blocking, which `Shown.blocking(window)` finds, and no actions of the window
     enabled but the one that quits, the one that closes and the app's; a window with no view
     open yet is listed with an empty stack. While it waits, `send()` to the window is
     rejected as *busy*; `Shown` events still arrive (for progress or other results), and the
     other windows go on.
   - For a **detached** or **concurrent** operation the machine continues at once, so the user
     can go on while the call runs.
   - `prepare` can also fail early by returning an error. For example, it re-checks a form and
     returns `Form.Invalid`.
4. The app core orders the **steps** of the call (`App.step`): it is asked for the first, and
   answers with the request of an **effect**, one piece of IO the operation lists, with `done`, or
   with an error that fails the operation. Some operations need no IO, such as changing a sort
   order: their first step is `done`. A call waits for one effect at a time.
5. The host takes the effects the message asked for from the runtime (`takeStarted`) and passes
   each to the executor of that effect.
6. The host reports how the effect ended with `resolve(id, step, result=…)` or
   `resolve(id, step, error=OpError(…))`, under the id of the call and the effect's step (below).
   No effect ends with an error only
   the app core raises (the machine's `core_errors`, such as `Form.Invalid`) or only the runtime
   (`Busy`, `Superseded`): the runtime makes it `Internal`.
7. `step` is handed the effect that ended, with its result or its error, and the call with its
   request and what it kept from the steps before (§7.3). It folds that into the model, keeps
   on the call what the steps after need, and answers with the next effect, back to step 5, or
   ends the operation. Errors can carry data; a sync conflict, for example, comes with the notes
   that conflict. A failed step is handed to `step` like a result: the app core may go on, to
   read what a conflict left behind, and fail the operation after. The operation has one
   outcome, that of its last step: after a blocking operation the machine continues with the
   operation's `then` or its error route, back to step 2.

**Each effect a call asks for has its number in the call**, its *step*: 1 for the first, one
more for each after it. The request `takeStarted` hands out carries it beside the id of the
call, and a result, a failure and a progress report name both: the runtime takes one of the
step the call waits at. One of a
step the call has left, such as a second result of an effect resolved twice or the late progress
of an effect the call asked for again, is refused as `stale` and changes nothing; one of a step
the call has not reached, as a call that waits for one of its subject has none, or whose effect
waits for its turn (§7.1) and was not handed out, as `unknown_request`. A cancel names the call
alone, whatever step it is at.

**An operation is steps the app core orders.**
Which step follows which, what a failed step leaves to do and what the model takes from each is
logic, so it is in the pure core, where a journey states it and the simulation runs it. An
executor does one piece of IO and decides nothing. Writing a note, uploading it and reading the
notebook again is three effects of one call.

**Changes from outside the app**, such as a file watcher or the app becoming active again, come
from a **source** the machine names, with the kinds it posts and the tasks it starts
([format](ui-machine-format.md), section 7.3).
After each message, and as part of it, the runtime reads each source's condition and the
requests the app core gives for it (`App.sources`): a source is on once per request, each a
**run** with an id. A source with a type of request has one run, `runs = .one`, the default,
and the hook answers a request or none for it, or many, `.many`, and the hook answers a list.
It tells its driver of each run it turned on and off (`takeSources`), as it hands out the
effects a message asked for, and the driver runs it from on to off. A run posts with its id,
`post(run, kind, data)` and `post_task(run, task)`: the runtime refuses a
message of a run that is off, and one of a kind or a task its source doesn't name. A kind no
source posts comes with `notify(kind, data)`. The machine declares each kind and the type of
its data; over the C ABI any other kind, and data that can't be read, is refused. The app core
folds them in (`App.onExternal`), and the runtime shows the open views again. **Background work
that needs IO**, such as a periodic sync, is a *task* (§7.1), which a source with an interval
starts. A run that reports a change, such as a watcher, starts its task once per change: a
task that runs once more (`while_running = .once_more`) started while its call runs begins
again when that call ends, so the read after a change is never lost to the read before it.
The run hears nothing of what became of a start: what the core does with a fact from outside
is the machine's.

**A view rests on what its `requires` names.** After each message the runtime checks the
`requires` of every open view of each window, from the top down, and leaves a view whose condition
no longer holds where it is, as its `otherwise` says: taken out, or with a view in its place. The
views over it stay, so a sheet the person types in never closes because what is under it
changed, and a view over it that rests on the same ground says so in a `requires` of its own and
leaves first. The check waits while the window waits for a blocking call, while a close waits,
and while the app decides to quit or quits ([format](ui-machine-format.md), section 3.3). A
blocking call that asks the person holds the window for the person, not for itself: the views
under its question are checked.

**A fact of the model may open a dialog.** A view that names `opens`, a condition and the kinds
of windows, is a dialog no action leads to: after each message, where the runtime checks the
open views' `requires`, the first such view whose condition holds in a window of its kinds opens over
whatever the window shows, as a dialog opens, with the window's params, and it closes when the
condition stops holding, as a `requires` with `.back` leaves a view. It waits while the window
waits for a blocking call, while a question of a call is on top, while a close waits, while
the app decides to quit or quits, and while another such view is open in the window
([format](ui-machine-format.md), section 3). A document changed on disk, a sign-in that ran out
or a download that needs a decision, which a notification, a source or a task makes true, comes
up over a menu or a dialog that knows nothing of it.

**The time is posted by a source.** A message carries no time, the runtime has none, and no
hook is handed one. The time is a fact from outside, which an app core keeps in its model as
what it knows of anything outside: a source run by `uim.host.every` whose one kind carries a
`uim.Instant`, milliseconds since the Unix epoch, UTC, posts the time the host's clock read as it
posted (§6.4), every interval, and at once as its run is turned on if its request says so
(`at_once`). An app core that needs the time from its first view asks for it at once, and words
a time after the one it has as it words the present. A text worded by the time is as old as the
last time posted, at most the interval; the time of one event, closer than that, is the result
of an effect, asked of an executor as anything else. The time is a wall clock's: it jumps, and
may go back, so an app core takes a negative difference of two times as none. A test posts the
time for the run, a replay posts what the log holds (§5.2), and in an exploration the world
gives it (§5.1).

**A quit runs the machine's quit operation first, whatever blocks.**
The action that quits is named once, an app action or a global one whose `do` is `.quit`
(`M.quit_action`), and every view takes it, one that takes no other global action too, whatever
is on top and whatever call blocks. A machine that saves or asks before it ends names the
operation a quit runs first (`at_quit`): every way to a quit makes its call, as a task's call is
made, holding no slot, beside whatever runs, the start among it, in the window the quit was sent
to or in none. While it runs the app decides (`quitPhase() == .deciding`): the runtime takes no
action but those of the view the call asks with, no job is told to stop, and a call that ends
follows no target. Its question cancelled, the quit is withdrawn and the app goes on, `withdrawn`
one more; ended any other way, the quit waits for the calls that run.

**A quit waits for the calls that run.**
With no call in flight the session is finished at the quit. With some, the runtime is
quitting: it refuses every action, a second quit among them, as `busy`, the host tells every
job to stop, and each call stops, as the calls of a window do at its close: `step` hears how
each effect ended with `stopping`, each effect it asks for after is told to stop as it is
handed out, and the call ends where `step` says so, following no route.
A `Shown` whose `quit` is `waiting` follows the quit and each call that ends
while others run, its `running` the calls waited for with their words, and `finished` follows
the last ([format](ui-machine-format.md), section 10). What stopping means is the executor's: it
ends at once, or goes on to the end of what it does. A shell draws the event as it draws a
blocking call, with nothing to cancel, and ends at `finished`.

**Form edits** go through `edit(form, fields)`, which the runtime checks against the type the
machine declares for the form's fields and hands to the app core (`App.edit`, §4). They are not
actions: they change the model, the runtime asks the app core's `validate` for the form again
and counts the edit, and the shell renders the form the next `Shown` carries. An edit of a field
that an action names in `on_edit` then takes that action in the same message, as a send takes
it, with the value edited as its payload, such as a search that starts as its field is typed
into; the shell sends the edit alone, and a log holds the edit alone, whose replay takes the
action again (ui-machine-format.md, section 3.1). A submit sent
while its form is not valid is refused by the form, not rejected: nothing runs, the app core
hears of it (`App.onRefused`), and the top view is shown again.

## 3. Executors and routing

The host routes each effect to an executor by the effect's name. That mapping is configuration
passed in when the host is built, not part of the machine, so the format stays generic:

- core
  - Examples: the file system, a server's API, token storage
  - Runs in: core executors, on the threads of the host's `Io`
- shell
  - Examples: clipboard, open in browser, notification permission, folder picker
  - Runs in: the shell, over the C ABI
- none
  - Examples: changing a sort order or an option
  - Runs in: the app core itself (the first step of the call is `done`)

Tests inject fake or scripted executors in the same place.

## 4. Where state lives

The rule: **state goes in the core if a condition, a route, an operation, a validator or a test
reads it, or if it must survive a restart**. Everything else is visual and stays in the shell.
A core serves every window of the app: one machine and one session, which opens a window per
document and many at once, each of a kind the machine names
([format](ui-machine-format.md), section 3.5). The runtime keeps what each window has in a
`Window`: its id and its params, its stack of views, an array of the machine's `max_depth`, and
its revision, the error it shows, the forms of its open views with the edits and refusals of each
form, its slot of blocking and detached calls, its live state and the answers of the
projections read in it, and whether a close waits for its calls. The rest is the app's: its
live state and the answers of the projections read in no window, its own slot of the calls made
in no window with the error no window shows, the calls of the background, the turns of subjects
and of effects, the runs of the sources and whether the session runs, quits or has ended.
Messages to a window name it by its id, and one `Shown` event holds every open window. A machine
that names no windows has one, of the kind `main`, which the start opens and nothing closes. The
host, the C ABI and the simulator drive every window alike (§5.1, §6.4, §6.5); a test that
drives a machine that names no windows one message after another may read the event of its one
window (`Runtime(M).One`).

- Facts about the app's data
  - Owner: core
  - The app core owns a **model**. Machine conditions read `App.state()`, a projection of that
    model of the `state` type of the machine, and the **projections that take a param**, each a
    fact of the model about a value a view holds, such as whether the item a menu is on can be
    moved, which the app core answers with its `project` hook for the param of the top view,
    handed the window it is read in, or none in a route reached in no window.
    An answer has few values, and the runtime keeps it beside the live state, per window and
    once for the app, as long as the live state stands.
    What is selected, and what a form holds, are values of the model too: an action that acts on
    one names the type of what the app core **gives** it (`given`), which the app core answers
    with its `given` hook from the model, typed by the view and the action, and which fills the
    action's context by its names as a payload does. The action's `when` reads a param from it,
    and every projection of that param, so a command of the menu bar acts on the item selected
    with the condition and the dialog of the item's context menu. The runtime keeps the answer
    beside the answers of the projections, as long as the live state stands, and the context of
    a send takes the answer its availability read; the checks prove a required param there where
    the condition holds for no value with it null.
    Each view gets its own **view model**
    (`App.viewModel`), so shells render data without computing anything. The machine names a
    type for each view model, so the compiler checks what the app core builds. A `Shown` event
    has an entry for each open view, the bottom one first and the top one last: the view, its
    kind, its params and its view model, which the runtime asks the app core for with every
    event, for each open view with its own params. A view under a dialog, a popover or a menu
    stays on screen, and a shell draws it from its entry, so it shows what the model says now. A
    message costs a view model for each open view; a stack is a main view and the few views
    over it. Each entry also carries what its view offers now by its own rules, `actions`, its
    own, the global ones and the app's, read with its own params, and `withheld`, those whose
    condition names its reasons and gives one, each with the reason and its words, which the app
    core's `whyNot` hook says for the action; its `form`; and `covered`, what is over it. So a
    shell draws every view's controls without evaluating any rules, the view under a popover as
    the view on top, and the rule that withholds an action and the words that say why live in
    one place. An action kept out by a call in flight, a submit whose form is not valid and one
    whose condition names no reasons are in neither list. A view under a dialog takes no input
    until the dialog closes; an action of a view that only foldouts, popovers and menus cover is
    taken, the runtime closing them first in the same message, so a click under a popover does
    what was clicked. The window's `actions` are what a send to it takes now. A message costs
    the conditions of every open view's actions, as it costs their view models.
- The values of a form
  - Owner: core. The app core keeps them in a `uim.FormStore(M)`, which the library builds from
    the machine's forms. A form opens with the params of its view: `openFor(view, params)` sets
    each field that has the name of a param. The app core presets the rest from its model and
    may set them; its `validate` hook returns them with an error and a hint per field, and the
    fields that are quiet: not valid, with nothing to show yet. The runtime keeps what
    `validate` said of the form of each open view, decides from it whether the form is valid,
    counts the edits it receives and the submits the form refused, and sends it with each
    `Shown`, in the entry of the view that has it ([format](ui-machine-format.md), section 8).
    When to say nothing yet, such as before a field is edited, is the app core's to decide. The
    label of a field never changes: the fields type declares it, and no event carries it. The
    store overwrites the bytes of each `uim.Secret` it held before it frees them, when the form
    closes, is set again or the store is deinitialized; the copies the runtime, the C ABI and an
    executor make are not overwritten

## 5. Testing

- Layers
  - What: Each file keeps to its layer: the layers and modules it imports, how much IO it does
    (none, threads and timers, or any), whether it reads the process, and the paths it may not
    use, followed through aliases, other files and the modules whose root file is listed; and
    what the public types of each layer hold, take and return, a type of `std` or of a module the
    project names known by its path. A file imported without a layer fails, and so does a file
    of the source folder that has none.
    A constant is followed whether its value is a chain of names, an expression, where it names
    every path the expression names (`if (c) std.Io else void`), or a constant of a nested
    container, which other files reach by its path (`e.Outer.Io`). A `@field` whose name is
    computed fails where its layer refuses a path under what it begins at (`@field(std, name)`
    in a layer that does no IO). An import of a module fails in a layer that refuses anything
    where the check isn't given the module's root file, as `File.ofModule` or the root of a
    `readFolder`, since what the module re-exports can't be followed: a project lists each
    module such a layer imports, a generated one by the file the build writes, and there is no
    way to name one it doesn't want followed. A layer that refuses nothing, such as one that
    may do any IO and read the process, may import any module it names. An instance of a
    generic type of a module the check knows is known by the path of the function that makes
    it (`uim.host.Host`); Zig doesn't say which function made an instance, so a type of another
    module whose name gives the same chain is taken for it.
    What the check doesn't see: what a function does behind a pointer to it or an
    `*anyopaque`, which is how an executor is injected, until a file names the type it casts
    back to; a value of a refused type that comes in through an `anytype` and is used without a
    name, until a project checks the instance by type; and a private declaration whose type
    no public declaration reaches and no name in the source gives, as Zig shows a namespace's
    public declarations alone. `test/layers_planted_test.zig` plants each
  - Uses: `uim.layers.Layering(Layer)` on every file of the library or the project, with its
    source from `@embedFile`, or from `readFolder` for a folder whose files are all of one
    layer, read when the test runs; the build copies `src/` beside the test and gives it the
    copy's path. `expectTypes` on all the namespaces of each layer in one call, with the same
    rules, or `expectTypesKnowing` with the modules whose types it knows by path.
    A module checks the files its root imports privately from a test inside it: a file of the
    module, which the root imports from a `test` declaration, imports them by path and gets the
    instances the module compiles. The file is of a layer of its own, which the module's layer
    names in `Rules.test_imports`: a `test` declaration may import it, and no other code.
    The check by type keeps the types it has seen in a table and what is left to look at on a
    stack of its own, so its work grows with the types and places it reaches, and a chain of
    types as long as a project makes is no deeper for the compiler; it raises the compiler's
    limit of branches by that work itself
  - Zig: `src/layers.zig`, `test/layers_test.zig`, `test/layers_planted_test.zig`
- Machine
  - What: What a machine compiles into, and the mistakes that keep one from compiling
  - Uses: Small machines, each with one mistake
  - Zig: `test/compile_test.zig`, `test/check_test.zig`
- Stacks
  - What: No stack of views a window can hold is deeper than the machine's `max_depth`: the
    stacks of each kind of window are listed from the tables, every condition and every error
    taken every way and the slot of the window followed, and the first that is too deep is
    named by its views ([format](ui-machine-format.md), sections 3 and 9).
    The library's own tests hold the list to machines it refuses and accepts: two dialogs that
    open each other, a chain at the bound and one over it, a dialog that takes the place of
    another, the error route of a detached operation over what is shown by then, the target of
    an `.openAt` and of an `.openWith`, the stacks an `.over` makes, a call that waited for its
    turn and ends inside the message of another, a
    dialog the model opens over a dialog, a list at compile time and a machine too large for
    one; and to the runtime, which reaches
    the stacks they name and fails the machine at a view past the bound, as the simulator
    reports
  - Uses: `uim.stacks.expectBounded(M)` in a test of the project, on its machine; it allocates
    nothing
  - Zig: `src/stacks.zig`, `src/stacks_expect.zig`, `test/stacks_test.zig`
- Refusals
  - What: What Zig's compiler, the C ABI, the header, the host and the store of the forms refuse
    to compile: an unknown target, each kind of type without a C layout (named by its path from
    the type that crosses, such as `Pick.where.line`), two things of one C name, an
    executor whose `run` has the wrong form, an effect `routesOf` is given twice, a param
    unlike the field of its name in the form, a condition whose function takes another type
    than its variable, one that reads what its place doesn't have, one that gives a reason it
    names in no view, an app core without `whyNot` for a machine whose conditions name reasons,
    and one whose `whyNot` has no words for a reason, two reasons of one C name, a projection a
    condition reads that the machine doesn't declare, one whose answer has many values, one
    that takes no param, one read in a task, an app core without `project` for a machine with
    projections, what an action is given that names no param, has another type than the param or
    the name of a field of its payload, a condition with reasons that takes as a `T` a param
    given as a `?T`, a required param given as a `?T` whose condition proves nothing, or that
    is not tried, an app core without `given` for a machine whose actions are given something,
    a simulator's
    world without `fail` where an executor fails with an error that carries data, an
    exploration handed a maker that is not a `*const`, a `never` that names what is no point, a
    reason a relation rules out among them, named with it, or a point twice, an app action,
    which acts in no window, that goes on to a view, a `.reopenWith` in no window, as no
    operation's then, after a concurrent call or reopening two kinds, a `.openWith` as no
    operation's then or after a concurrent call, an app core without
    `reopens` for one, an interval of more than one kind or of a kind that carries data, a route
    that sets a param nothing declares, an operation that reads a subject it has none of, a type
    named as `uim.Secret`, a condition that reads what compile time can't, an `app_error_model`
    no error reaches and an app core without `appErrorModel` for one
  - Uses: A file each with one mistake, whose build must fail with the error `build.zig` names
    beside it (`expect_errors`)
  - Zig: `test/refused/`
- Runtime
  - What: Format semantics: the stack, availability, payloads, calls, their steps and resolve,
    errors, the order of the calls of one subject, and the readers beside them, and that of the
    effects of one turn, explored at random with quits, cancels and replaced calls; the runs of the
    sources, turned on and off by request and condition, and the messages of a run; the
    actions withheld for a reason of their condition, with their words; the conditions that
    read a projection of the model that takes a param, and the answers kept while the live
    state stands; actions given the item selected by the app core, whose condition is that of
    the item's menu with its reasons, whose send opens a dialog with it, the hook asked once per
    action while the live state stands, the trial that proves a param where a condition holds
    for no value with it null, a view of 1098 places given a value, and an exploration of them
    that replays its log; a quit taken on every view, which waits for the calls that run; one route
    reached by two actions whose payloads differ, whose dialog and operations take the params
    each payload fills; the windows: a
    machine of three kinds and some sixty views, windows opened, brought to the front, reopened
    and closed, a blocking call in each of two windows, a writer of one subject in one window
    waiting for one in another, a close that waits, the app's actions, a source per window, a
    message to a closed window, a projection read in no window, a `.reopen` met while an error
    is routed, the app's error in the event and a cancel of a call of a closing window; a
    window that takes the params a call found, `.reopenWith`, with params of its own and with
    those of a window elsewhere, from a call done at its first step, and none from a call
    whose window closes; a call in no window that goes on in the window it found, `.openWith`,
    opened and going on once its start shows a view, open and going on at once, its slot taken,
    its start failing or closed first, and explored by the simulator; the
    calls that stop at a close and a quit: a write, a read and a step that waits for its turn
    in the window that closes, each heard with `stopping`, the effects asked for after marked;
    an action that cancels the calls of an operation (`.cancelOf`), offered while one runs where
    it is sent and is not cancelling, which marks each, a task's among them, as a `cancel` does,
    and is busy under a blocking call; a dialog the model opens (`opens`), over a menu, which
    closes, and over a dialog, which stays under it, one at a time in the machine's order,
    waiting under a blocking call and a question, and in each window of its kinds; payload
    types that share a name without their namespace, each a case of `Payload` by its whole
    name; the operation a quit runs first, made while
    the start runs and while a blocking call of its window runs, whose question opens over that
    call and is answered or cancelled, a cancel that withdraws the quit, a question another call
    asks meanwhile, which opens after the withdrawal, a view a call took the ground of meanwhile,
    which stays and is left by its `requires` after the withdrawal, its replay, a host that tells
    no job to stop
    while the app decides, an exploration that decides and withdraws, and a simulator that
    compiles for a machine of 1240 actions none of which quits; a task that runs once more, and
    a call of it that ends without a report of its effect; an effect that ends its call and a
    source of one run; a quiet error route, and a call that ends in `Internal` by one; the calls
    that wait for their subject once the session failed; a call that asks the person with a view
    its operation `asks` with, the one way a call asks, and waits for the answer, and a question
    asked while its call is cancelled; error routes that fall
    back by where a call runs, a view an error opens holding the error, the app's error and the
    model the app core builds of it, and a task's call, which follows no route; the time an
    interval posts; a view under others whose ground goes, left where it is by each kind of
    `otherwise`, under a question of a call that stays on top, and after a view over it that
    rests on the same ground; and a machine whose conditions and what its call keeps are made
    of the compiled machine in files that import none (`holds_of`, `keeps_of`)
  - Uses: A toy `App`; the test acts as the host. A machine that names no windows is driven
    through its one window, whose event the test reads (`test/one_window.zig`)
  - Zig: `test/runtime_test.zig`, `test/steps_test.zig`, `test/sources_test.zig`,
    `test/reasons_test.zig`, `test/projections_test.zig`, `test/given_test.zig`, `test/quit_test.zig`,
    `test/turns_test.zig`, `test/turns_spike_test.zig`, `test/two_payloads_spike_test.zig`,
    `test/windows_spike_test.zig`, `test/stopping_spike_test.zig`, `test/reopen_with_spike_test.zig`,
    `test/open_with_test.zig`,
    `test/at_quit_test.zig`, `test/once_more_test.zig`,
    `test/once_more_ends_test.zig`, `test/ends_call_test.zig`, `test/quiet_error_test.zig`,
    `test/internal_error_test.zig`, `test/stopped_internal_test.zig`,
    `test/waiting_after_failure_test.zig`, `test/asks_test.zig`,
    `test/asks_cancelling_test.zig`, `test/fallbacks_test.zig`, `test/view_error_test.zig`,
    `test/app_error_test.zig`, `test/task_errors_test.zig`, `test/time_test.zig`,
    `test/late_types_test.zig`, `test/cancel_of_test.zig`, `test/model_opens_test.zig`,
    `test/payload_names_test.zig`, `test/under_test.zig`, `test/over_test.zig`,
    `test/beside_test.zig`
- App core
  - What: **Journeys**: send an action, check each effect its call asks for, resolve it with a
    prepared result, check the view, view model and state
  - Uses: No executors at all
- Integration
  - What: The core and fake executors fit together
  - Uses: `Host` + fake executors
- Simulation
  - What: Random sessions through a host with invariants checked after every event, and
    explorations of such sessions, of several seeds at once (§5.1); sessions that find a fault
    of a world that shows only in some orders of the host's threads, and whose history replays
    to it, and which run long and quit now and then; the same sessions on a scheduler, where a
    seed takes the same course every time and a session in which every task waits is a
    violation; the points such a session reaches, which the replay of its history counts too,
    and the effects it answers as the shell; a message the runtime refuses held to the last
    picture shown, and an app core that changes its model on one named at that message; each
    family of the generic invariants catching a fault planted in an app core or a world, where
    the same history without it keeps them all; a request that changed between `prepare` and
    the call's end, and a subject the runtime copies; the values the simulator makes for a
    payload, and a candidate of the world's that its field can't hold
  - Uses: The simulator + fakes, driven by a seed; `zig build test -Dsanitize-thread` runs the
    sessions on the host's threads and on the scheduler, and the explorations, under the thread
    sanitizer
  - Zig: `src/sim.zig` (the simulator), `src/scheduled.zig` (the scheduler, `sim.Scheduled`),
    `src/sanitizer.zig` (the thread sanitizer's fibers, one for each task of a scheduler),
    `src/sessions.zig` (the sessions that run, named as the process ends, `sim.sessions`),
    `src/kept.zig` (the file a session keeps its history in, `Keep`),
    `test/ends_in_session.zig` (a program the build runs, whose sessions end at an assertion),
    `test/ends_in_session_panic.zig` (the same with the simulator's panic handler in its root),
    `src/assertions.zig` (what an app core states is sometimes so, `uim.Sometimes`),
    `test/sometimes_test.zig` (its names counted by a session, an exploration and a counter, two
    runtimes on one thread each counting their own), `test/sometimes_program.zig` (a program the
    build runs, whose root file asks the library to count them),
    `test/refusals_test.zig`, `test/invariant_faults_test.zig`, `test/request_contract_test.zig`,
    `test/sim_values_test.zig`, `test/sim_test.zig`, `test/hosted_test.zig`, `test/scheduled_test.zig`,
    `test/hosted_points_test.zig` (the points of sessions through a host beside an
    exploration's, the same in the replay of each history, an effect answered as the shell and
    a report that is late),
    `test/hosted_exploration_test.zig` (a session of turns, the prefixes of an exploration, which
    run again to their points, and the points it reaches), `test/swarm_test.zig` (features left
    out), `test/scripts_test.zig` (the steps of a session named by what they are),
    `test/asks_end_test.zig` (a session that ends with a question open),
    `test/hosted_once_more_test.zig` (a task that runs once more, through a host),
    `test/app_given_sim_test.zig` (the condition of an app action, answered in no window),
    `test/open_with_test.zig` (the windows calls in no window found, opened or brought forward
    and gone on in), `test/over_test.zig` (what the target of an `.over` shows over its view),
    `test/relations_test.zig` (the reasons a relation rules out, of the state, a window's and a
    projection, and of a condition of more combinations than the trial counts, no points and
    named so, and a core that breaks one failing a session), and on a
    machine of two kinds `test/windows_sim_test.zig`: two windows of one kind and of two kinds,
    `.openEach`, `.openAt` and `.reopen`, the app's actions, a close while calls run, a quit
    that leaves a closing window as it is, the points of each kind, an invariant that names its
    window, and sessions through a host that send to every window and to the app and reach the
    points of the windows and of a form
- Message log
  - What: A session's messages, recorded, written, read back and replayed on a fresh core,
    reach the state and the view of the recorded session (§5.2); a value that says what a log
    holds of it, such as a secret
  - Uses: The simulator, a test and a host each drive a session, with a toy `App`
  - Zig: `src/message_log.zig`, `test/message_log_test.zig`, `test/secret_test.zig`
- A large machine
  - What: A machine of 200 effects, 64 operations, 60 views and 124 actions compiles, routes
    every effect, runs a call, writes, reads and replays its log, writes its header and lists
    its simulation's points, with the compiler's default limit of branches in the test's code
  - Uses: `test/large_machine.zig`
  - Zig: `test/large_test.zig`
- Many actions
  - What: A machine of 1100 actions in one view and 1100 cases in one route compiles with the
    compiler's default limit of branches in the test's code, the last action and the last
    case each hand on the constant param they set, and its header is written and its log
    replayed
  - Uses: `test/many_actions_machine.zig`
  - Zig: `test/many_actions_test.zig`
- Many reasons
  - What: A maker names each of the 120 reasons of a condition in its `never`, which compiles
    with the compiler's default limit of branches in the test's code, and an exploration
    misses none of them
  - Uses: `test/many_reasons_machine.zig`
  - Zig: `test/many_reasons_test.zig`
- Concurrency and scale
  - What: Operation modes, tasks, progress, cancelling, typed checks, paging
  - Uses: `Host` + fakes that keep an effect in flight
- Host
  - What: The mailbox, the callbacks, executors on worker threads, shell effects, the runs of
    sources on threads of their own, the shell's runs, `uim.host.every` and the C ABI; messages
    from many threads at once; a host that settled and one that is idle
  - Uses: `Host` + a toy `App` and executor, on real threads. A test waits for what it waits for
    on a condition its callbacks signal, and checks that nothing happened once the host is still
    (`waitUntil`, §6.4), with no fixed pause
  - Zig: `test/host_test.zig`
- C header
  - What: The C struct of every kind of field; the header declares every struct with the layout,
    and every id with the number, the core uses; a session through the header's typed functions;
    an event that outlives the core; a payload without fields, which a shell passes as `NULL`
  - Uses: `uim-gen` on a small machine (`test/typed_machine.zig`); the header as a C compiler
    reads it (`translate-c`), and a shell in C and one in C++ compiled on it with every warning
    an error (`test/header/`), and on the header of a machine that holds what the first doesn't
    (`test/header_machine.zig`); the header of a machine that imports a module of the build's
    options (`test/options_machine.zig`); on a machine of two kinds of windows
    (`test/windows_machine.zig`), a session through its header: a start in no window, windows
    that wait before their first view, an app's action sent with no window, a blocking call in one window while
    another takes actions, a close that waits, the params of a window, which came to the front
    last, and messages to a window that closed, with a shell in C and one in C++ on that header;
    the names Zig gives types, by which `uim-gen` finds their doc comments
  - Zig: `test/typed_test.zig`, `test/options_test.zig`, `test/windows_abi_test.zig`,
    `test/abi_payload_test.zig`, `test/type_names_spike_test.zig`
- Typed executors
  - What: The Zig types of a machine's executors; typed executors through a host, one effect
    after the other
  - Uses: the types of a small machine; `Host` + typed executors, on real threads
  - Zig: `test/typed_executor_test.zig`
- Executors
  - What: Real IO against temporary files or a test server
  - Uses: The project's own tests
- The example app
  - What: The shelf of [getting-started.md](getting-started.md): journeys of its app core, its
    executor on a folder of its own, a shell in Zig and one in C through its header on one
    transcript, random sessions, a script and an exploration that reaches every point; and that
    each block the docs show of it is the part of its file it names
  - Uses: `examples/shelf/`, a world of its own (`world.zig`), and the core as a library with a C
    ABI (`abi.zig`); `zig build shelf-tests` runs them alone
  - Zig: `examples/shelf/shelf_test.zig`, `examples/shelf/shell.c`, `examples/doc_test.zig`
- Shells
  - What: Rendering a view model; sending actions
  - Uses: Few, small UI tests

Most tests should be **app-core journeys**. They need no IO and no UI, run in milliseconds, and
make the core's effects and their order explicit: "saving asks for `Note.Write {id, text}`, then
`Note.Upload {id}`, then `Notebook.Read`".

### 5.1 Simulation testing

Journeys test the paths someone thought of. A **simulation** runs the machine through a host,
sends random messages and checks after each event that the invariants still hold. It finds the
combinations nobody wrote a journey for: a result that arrives after the user opened another
notebook, or a menu-bar action used while a context menu is open.

- **Messages.** The simulator picks among user actions with generated payloads, form edits,
  results and failures of effects in any order, progress, cancelling, tasks no source starts,
  changes from outside (**Changes from outside**), what a run of a source posts, and the end of a
  run by itself (**Sources**). It also sends
  what a correct shell wouldn't (an unavailable action, a stale revision, a bad payload) and
  checks that those are rejected. Now and then it reports, as the shell, for a step a call has
  left, while the call is at a later one: the outcome the effect ended with again, a failure, or
  progress of it (**Late reports**, below). The runtime must refuse it as `stale`. A message the
  runtime refuses changes nothing shown (**Refusals**, below). An action an edit sends
  (`on_edit`) is reached by the edits of its field alone: it has no point of an action sent, and
  a session holds that no event offers or withholds it.
- **Windows.** The simulator sends to any window.
  It chooses a window among those of the last event, or the app, and an action offered there,
  the action that closes a window as any other, and sends an app action to no window; an edit
  goes to the window of its form, a stale revision is a window's, and a task of a kind starts in
  a window of that kind with a view open. While a close waits
  for the calls of its window, the executor of one that can be cancelled gives up with
  `Cancelled`, as one told to stop does, and the runtime takes no cancel of it. While no window shows
  a view and a blocking call runs, as while the start waits, it sends no change from outside and
  starts no task of the app.
- **Changes from outside.** The world's `disturb(arena, random)` changes the world outside the
  app, with a generator of its own, and hands back what it did, a `Disturbed`:
  `.unchanged`, `.changed` for a change the core is told nothing of, or `.notified` with a
  notification of a kind no source posts.
  A change, with a notification or none, is an entry of the session's history that holds its
  seed, and a replay makes it again; `.unchanged` is none. A change without a notification sends
  the core nothing, and the invariants are checked after it: what the app shows must still hold
  against a world that changed behind it, where an invariant says so.
- **Sources.** The simulator posts only for the runs that are on, which it reads from the
  runtime. The world is asked what a run posts (`World.post`, with the run's request and a
  generator of its own), and posts nothing for one that is off. A source that
  `uim.host.every` can run is an interval: it is due when the session chooses it, and posts
  its one kind that carries nothing, or starts its one task, without asking the world; for a
  kind that carries a time, the world is asked (**Time**). A task a run
  starts that can't start now doesn't, as with a host; any other refusal of a message of a run
  that is on is a violation. The world says what a run posts, and the simulator posts it
  whatever runs. Now and then the simulator ends a run that is on by itself, as a runner that
  returns does, of a source `uim.host.every` can't run: an interval never ends. It sends
  `end_run` with an error a runner could end it with, or none, each as likely: an error an
  effect can end with but `Cancelled`, or `Internal`, which the host makes of any error a runner
  returns, with the cause "simulated", and the data of one that carries data from the world's
  `ended`. Its end is never refused, whether the run is still on as the core handles it
  or a message before turned it off; after it the run is off, the driver hears no `off` of it,
  and the world is not asked what it posts. When the runtime turns it on again is the runtime's,
  and the invariants are checked after the end as after any message. The history holds the
  `end_run` as any message, with its error and data.
- **Tasks that run once more.** A start of a task that runs once more is never refused as
  `already_running`, from a run or with `start_task`; after a message that ended a call of it a
  start marked, not cancelled, or marked while it was cancelling, by `start_task`, a run or a
  way's `starts`, a call of the task began in that message where a view is open
  and its `when` holds: it runs, or the runtime's probe told of it (`once_more`), as it does of
  a call that ended at its first step. Either is a violation otherwise. The marks are held
  against the runtime after every event, whatever ended the call: a report of its effect, a
  newer call that let it begin and end at its first step, or a cancel of a step that waits for
  the turn of its effect; a message the runtime refuses, a cancel among them, decides nothing
  of how a call ended. A session holds both, from what the runtime tells its
  recorder of each message, the refusals the host drops among it, and from what it tells the
  probe: a start taken while a call of the task ran (`while_running`) and the call it marked
  (`marked`), a call a way's `stops` cancelled (`stopped`), and the task run once more
  (`once_more`) in the messages since the last event. An exploration's `start_task` starts no
  task a way starts.
- **A quit that waits.** A session sends the action that quits once in `quit_weight` sends of an
  action, and an exploration as any other it never sent in its view, with calls in flight or
  none. While a quit waits, it goes on answering the effects of the shell's it holds, failing
  them, reporting their progress and late reports, and the executor of a call that can be
  cancelled gives up with `Cancelled`, as one told to stop does; it also sends what a shell may
  send meanwhile, an edit, a notification, which the runtime must refuse as `busy`. It holds
  that no action is offered or withheld, no call can be cancelled, the views stay as the quit
  left them, and that every call ends: the session ends at the `finished` once every executor
  has answered. The action that quits is read from the app and the global actions
  (`M.quit_action`), not searched for in every view, which a large machine can't afford within
  the compiler's default limit of branches.
- **A quit that decides.** In a machine with an operation a quit runs first, a quit makes its call
  (`quit_called`). While the app decides, the session answers the effects as ever and the
  question of that call as any question, and holds that only that question's actions are offered,
  that no call but that one can be cancelled, that no job is told to stop but those of a closing
  window, and that no call that ends follows a target: the views of each window stay as the first
  event of the decision showed them, but the question over them. After a withdrawal
  (`quit_withdrawn`) the actions are offered again, and `withdrawn` is the count of withdrawals
  the probe told. A session that withdrew its own last quit sends it again, and at its end it
  answers the question, as a person who is done does.
- **A job told to stop.** The world's `execute` is told whether its executor was told to stop
  by the time the effect began (`job.told_to_stop`): the request came marked, as an effect a
  call asks for while it stops does, or its call stops, is cancelling or was replaced. It
  answers as its executor does, with `Cancelled` where that ends the effect at once, or with
  what the effect does where it runs to its end.
  A session through a host hands it what the host's job said as the executor began, or what
  the host told the session of an effect it runs as the shell, and its history keeps it, so a
  replay hands the same.
- **Time.** The simulator has no time of its own. The world is asked what a run of an interval
  posts whose kind carries a time, a `uim.Instant`, as it is asked for any source, so the time
  is the world's: it moves it as a wall clock moves, forward and now and then back, keeps it
  for its fakes to stamp with, and an invariant reads it from the world or from the model.
- **Steps.** Any effect a call asks for is one the session may fail before an executor runs it,
  or hold as the shell, and the world may change between two: a call that stops half way is a
  case it finds.
- **Payloads.** Values are made from each action's payload type, and the fields of an edit from
  the type of its form. For names that mean something in the project, such as a note's id, the
  project says what a user could pick right now. It is told where the value goes: the payload
  of which action, the field of which form, or the progress data of which effect, so a `path`
  of a payload can be a file and one of a form a folder, and the window of the place as the last
  event shows it: the one the action is sent to, of the form or of the call, none for an action
  sent to the app or a call made in no window. A tagged union is a case the simulator chooses,
  and the project is asked for its value by the name of the case, as for a field. A
  `uim.Secret` is typed as a text is, the project asked for it by the name of its field: the
  app core is handed what was typed, and the line that says what the session sent, in its
  history and in a violation's, writes each value as a message log holds it (§5.2), so a
  secret is `"•"` or the empty text there.
- **Outcomes.** The project's `World` executes each effect: it returns the result of the
  effect's type or fails it, as an executor does, and builds the data of an error that carries
  data. Nothing is made up from a type. The simulator fails an effect with any error of the
  machine an effect can end with, never with one only the app core raises (`core_errors`) or the
  runtime (`Busy`, `Superseded`).
- **The hooks of a world.** `World.of(&impl)` takes what the implementation declares, and the
  rest has a default. `execute(arena, effect, job)` hands back the result of the effect or fails
  it; it is needed where an effect has a result type, and without it an effect without one ends
  with no result. `fail(arena, err, request)` hands back the data of an error that carries data,
  or null where an executor couldn't fail with it now (the effect is then not failed); it is
  needed where an effect can end with an error of `error_data`, one that is not among the
  `core_errors` (`Simulation(M).executor_data_errors`), and a world without it there does not
  compile, with an error that names one such error. For a machine that has none, no world needs
  it. An error without data needs nothing: the simulator fails with its name. The others are
  optional: `disturb` (**Changes from outside**, default `.unchanged`), `Change` with
  `disturbAs(arena, change)`, the changes from outside a script names by what they are, each made
  from the world's state and nothing at random (**Scripts**, default none), `post` (**Sources**,
  default nothing), `ended`, `left` (**What a failure left**), `begin` (**A world that behaves at
  random**), `candidates` (**Payloads**, default a value made from the type), `calls`,
  `check`, the project's invariants, handed the last event with every window, `checkStep`, its
  properties of a step (**A property of a step**), and `measures` with `growth` (**A cost that
  grows**, default nothing measured).
  `post(arena, source, request, random)` hands back what a run that is on posts, or nothing; a
  `post` that declares `run: u64` before `random` is handed the id of the run it posts for too,
  as a world that holds what reached the core needs where several runs of a source are on.
  `ended(arena, source, request, err)` hands back the data of an error that carries data, of
  those an executor fails with, that a runner of the run would end it with, or null where it
  couldn't now (the run is then not ended); it reads the world and changes nothing. A world
  without it ends no run with an error that carries data (**Sources**). `execute` reads
  the effect's request, the call's subject
  and the world, and nothing else, as a host's executor does: not the rest of the call, not the
  runtime and not the app core. What it needs to know of the calls, the world keeps from
  `calls(held)`, which is handed the calls the runtime holds, each with where it is in the turn
  of its subject, at each event; the world copies what it keeps of them.
- **A property of a step.** A world may declare `checkStep(sim, before, after, problems)`, which
  is handed the picture its check saw before and the one it sees now, each a `Shown` with every
  window and the view model of every open view. It runs after the world's `check`, wherever that
  runs on a picture newer than the one before: after every event that shows one, at the
  session's end, and in a replay of a history and its shrinking, where the history's checks are;
  not at the first check, which has nothing before it. Its problems are a violation as a check's
  are. Several messages may come between two checks, each a step of the app's; `before` and
  `after` span them all, and a property says what may change over any number of them. A session
  and a replay keep the two pictures in two arenas that take turns (`Pictures`): a picture shown
  goes into the arena of the last one, but where that is the one checked, which stays until the
  check after. `checkStep` reads and chooses nothing, and takes no turn of a scheduler, so a
  session takes the same course with it as without; its name is not `step`, the app core's hook,
  as one type may be both. "Always" is a check, "next" is a `checkStep`, and what
  holds "eventually" holds once the app is settled, at `sim.quiet()`, or as the session ends
  (Bombadil's specification language, its idea and not its names). `test/world_step_test.zig`
  holds a page turned to be the one before, one more or one less.
- **A cost that grows.** A world may declare `measures`, each a `uim.sim.Measure(T)`: a name, a
  function that reads a number of the world and what it holds, such as the bytes its app core
  holds or the work the last event took, and a second number it is held against, of what the
  app shows, such as the rows its lists show. With them it declares `growth`, a
  `uim.sim.Growth`: a window of checks, a limit in percent and in the measure's own units, and
  the checks of a session's start to pass over. The simulator reads every measure after each
  check that found nothing, and a session fails as a violation where, over the window, a
  measure's least value among the newest eighth of its checks is past the limit above its least
  among the oldest eighth, while what it is held against at the check of the one least is no
  more than at the check of the other. The violation names the measure, both values, the checks
  that begin and end the window, and what it is held against at either end. The leasts let a
  measure rise and fall within an end, as the work of one event does; each is held against what
  was shown at its own check, so a value from before a list was read is not held against the
  list. A measure reads what the messages made, so a
  replay of the history comes to the same violation, and a world that declares none is as it
  was: it implements no hook more (Bombadil's `noResourceLeak`, a window of time over the heap
  and the DOM, is the model; a window of checks takes the place of time). `test/growth_test.zig`
  plants a leak.
- **The work of an event.** Each function of a measure is handed, beside the world, the work of
  the events since the last check (`uim.sim.Work`), per view of the machine: the view models
  built, which are those of every open view of every window of each shown event, as the
  runtime builds them, their rows, and of them the view models and the rows that changed. A
  row is an item of a list of a view model, any slice but a text, and each row an item holds;
  a view model changed where it differs from what the same entry of the same window showed in
  the shown event before, or the entry is new, and a row where its list held another at its
  place, or none. The session counts them from the events, as the runtime tells its recorder
  what a message led to, in a session and in its replay alike, and only for a world that
  declares measures; the runtime counts nothing. A measure with a `uim.sim.Bound` is held at
  each check to at most a percent of what it is held against and a number besides, and not to
  `growth`, which a world then needs only for its other measures: the rows built held against
  the rows that changed fail where one row changed and every row was built again, and pass
  where ten rows came and ten were built. The violation names the measure, the check and both
  numbers. `test/work_test.zig` holds an app core whose view model holds every row of a list to
  it, and passes the one whose view model holds the ten that came last and leaves the rest to
  `slice`. What a shell asks of `slice` is not counted: a session asks for none.
- **What a failure left.** An executor that fails or is cancelled may have done some of its
  work. Where the simulator fails an effect, or cancels its call, it first asks the world's
  optional `left(arena, effect, job, failure, random)` what the effect left, with a generator
  of its own, whose seed the history holds: the world changes as the work done so far
  changed it, and the call is handed the failure after. A world without the hook is left as it
  was, and draws no seed for it, so its course is the same as without it.
- **One seed.** Every choice comes from one seeded random generator and the core is
  deterministic, so a session on a scheduler that runs its seed again takes the same course to
  its violation (**On a scheduler**, below); a test runs a seed twice and compares the courses.
- **Features left out (swarm testing).** A session leaves out features of its own, as
  swarm testing does (Groce, Zhang, Eide, Chen and Regehr, "Swarm Testing", ISSTA 2012): each
  kind of message but sending an action (an edit, a misuse, an outcome of an effect, a failure,
  progress, a cancel, a task, a change from outside, a post, a late report and an end of a run),
  holding an
  effect in flight, and each action of the machine, each kept or left out by a fair coin. The
  features come from the session's seed, from a generator of their own, so its other choices
  are those of a session that keeps every feature, and one session in `Swarm.full` (three) keeps
  every feature. A feature left out undoes nothing another builds up, as a stack's `pop`
  undoes its `push`: with no action that goes back a session goes deep, and with no outcome
  sent the effects of the shell's it holds pile up until its budget is sent. The kinds it keeps
  share the length of the session that every kind would share. Where no kind it keeps has a
  message to send now, a session chooses as one that keeps every feature does, so it never
  stands still; the quit it sends is drawn apart from the actions it keeps. The name of a
  session as a process ends in it says its features. `Options.swarm` sets the share of
  sessions that keep every feature, and `Swarm.off` makes every one keep them. A session keeps
  one set for all its messages, or, with `Swarm.messages`, draws the next set after each that
  many, at least 1 (`error.SwarmMessagesZero` refuses 0), from its seed and the number of the
  set, so that a long session tries several sets;
  the first set is the one it keeps otherwise, so a session takes the course of one set up to
  where it draws the next, and the same seed the same course. In a session of turns the count
  starts again at each turn, from whose seed its sets are drawn. A replay sends what the history
  holds, whatever the sets (`test/swarm_test.zig`).
- **A world that behaves at random.** A session draws a seed for the world from its generator
  as it starts, which its history keeps, and the world's optional `begin(seed)` hook gets it
  before the runtime starts. The world seeds its own generator with it and draws from that for
  the state it starts in and in `execute`, and from nothing else. `candidates`, and a `fail`
  that returns null, run while a message is chosen and not when its history is replayed, so what
  they do at random they work out from the seed. `disturb` and `left` get the generator of their
  own entry, whose seed the history keeps. A replay hands over the seeds the history recorded.

The machine's **points** are what a session counts and an exploration seeks:

- **Points.** A point is one thing of the machine's tables that happened: a view was shown, an
  action a view accepts was sent there while available, where its condition can hold (one that
  reads a param the view doesn't hold, or holds there for no values of the few-valued variables
  it reads beside the view, can't), a case of a route or its `otherwise` was taken, where some
  place takes it (below), an effect was asked for or ended with a result or an error, a report
  for a step that asked for an effect came after its call left that step and was refused as
  stale (`stale`; an effect that ends every call that asks for it, `ends_call`, has no such
  point, as no call leaves its step for a later one), a call of an operation ended, an operation
  took one of its error routes (`op_error`), a call took a route of the kind of its window
  (`kind_error`, one per route of a kind) or one of the machine's (`machine_error`, one per
  route), each a point once whatever operation leaves an error to it, a task was started,
  a notification of a kind was sent, the world changed from outside and notified nothing
  (`changed`, one for the machine), a form was valid while its view was the top one: that is
  where an action that needs a valid form is available. A run of a source was turned on, one
  was turned off, and a source of many runs had two runs on at once; any other source is on at
  most once, and has no such point. A run of a source ended by itself (`source_ended`), but of
  one `uim.host.every` can run, which the simulator never ends. The kinds a source posts and the tasks it
  starts are points as every kind and task are. A quit was reached while calls ran, and waited
  for them (`quitting`, one for a machine where an action quits and effects are asked for); a
  quit made the call of the operation it runs first (`quit_called`), and that call's cancel
  withdrew the quit (`quit_withdrawn`, where that operation asks). A
  step that asked for an effect of a turn waited for it (`turn_waited`, one per turn). Per kind
  of window, one opened (`window_opened`), closed (`window_closed`) and took new params
  (`window_reopened`), and a close was reached while calls of the window ran, and waited for them
  (`closing`): a kind has the first where a target opens a window of it, the second and the last
  where a target closes a window and, for `closing`, effects are asked for, and the third where a
  `.reopen` or a `.reopenWith` names it; a machine that names no windows has none of them. Per
  view an operation names in its `asks`, a call of it asked with the view (`question`), the
  question was answered (`answered`) and cancelled (`question_cancelled`), whichever way. The
  app core stated a name of the machine's `sometimes` (`sometimes`, one per name, whether a line
  states it or none; ui-machine-format.md, section 7.4): the runtime installs its record on the
  thread while it handles a message, and tells its probe each name stated in it, once. A
  view, an action and a reason are points of the view, whichever window shows it; an app action
  sent to no window is no point. A task that runs once more was started while a
  call of it ran (`while_running`), and ran once more (`once_more`); a task refused while it
  runs has neither point. An action of a view was withheld for a reason
  while the view was the top one: a view has a point for each reason the `when` of an action it
  accepts can give there (`M.conditions.reasonsIn`), so an exploration seeks each.
  `Simulation(M).Point` names one with
  the machine's enums, and `Simulation(M).points` lists them all, built at compile time from
  the tables. The runtime tells the ways it goes to its optional `probe`, which a host and the
  C ABI leave unset, and each message it receives, with what the message led to, to its
  optional `recorder`; one place tells the points from the two (`Simulation(M).Tally`), which a
  session's simulator and a counter share.
- **A counter.** `Simulation(M).Counter` counts the points a runtime reaches with no world and
  no simulator: it listens to the runtime as its probe and its recorder, telling on to those
  the runtime had (`counter.listen(rt)`, `counter.stop()`), whoever drives it, a test that is
  the shell and the executors as well as a host, and holds them in `counter.reached`. It counts
  every point a session counts but `changed`: a change from outside that told the core nothing
  shows in no message, and only a session's world makes one (`Counter.countable`). An effect
  asked for and how it ended it counts from the messages, where a session counts them as its
  world runs the effect (**Its points**, below). A project's test that drives its core message by message counts with
  one what its tests reach, which a coverage test holds beside what an exploration reached.
- **The ways of a route.** The library tries the ways of each route from each place it is
  reached from: an action of a view, through the routes and the `replace`s its `do` goes
  through, an operation's `then`, its error routes, those of the kinds and the machine's, an action's
  `then` and the start. The variables the conditions of its cases read are tried over every
  combination of their values, as an action's condition is: the view is that of the action
  where no `replace` popped it, and any otherwise, and the params the constants of the action
  and of the ways taken set are fixed. A way is taken from there where a combination makes it
  the first that holds. Where the combinations are more than `uim.compile.tried_values`, or a
  variable has many values, each case is tried alone: one that holds for no values is not
  taken, nor is any way after one that holds for every value; every other way is. A way no
  place takes has no point (`M.conditions.ways_taken`, `M.conditions.waysFrom`).
A **session through a host** runs the machine as an app does, with the world as the executor
of an effect, or as what the shell runs for it. It runs on the host's threads
(`simulateHosted(gpa, io, &maker, seed, budget)`), in the orders the threads take, or on a
scheduler of the simulator's (`simulateScheduled(gpa, &maker, seed, budget)`), in an order the
seed gives (**On a scheduler**, below):

- **The host.** It runs any machine, one that names its windows too: it sends to every window
  and to the app, and the host's events hold every window (§6.4). It makes a
  core of `maker`, and a `Host` on `io` whose executor of an effect
  is the world's `execute`, on the host's threads; the runs of the sources are the shell's
  (`onRun`), and the session posts for those that are on what the world's `post` says, or what
  an interval posts. `gpa` needn't serve threads: the session hands it to the host and the core
  behind a lock of its own.
- **The shell's effects.** Which effects have an executor is the host's routes, not the
  machine's, so the session draws it: each effect is the shell's by a coin of the seed
  (`Options.shell_chance`, 0.5; 0 gives every effect an executor, 1 none), from a generator of
  its own, so the session's other choices are those of a session whose executors run every
  effect. The host hands such an effect to the session (`onEffect`) before the event of the
  message that asked for it, and the session plays the shell: it runs the world's `execute` for
  it on the core thread, under the
  lock, at once or, as likely as an effect stays in flight (`Options.hold_chance`, 0.4), when it
  chooses to, and reports the outcome with the host's `resolve`. While it holds one it
  reports progress of it, fails it with `fail` and `left`, or gives it up for a cancel, which
  it sends before the outcome `Cancelled`. `execute` is handed whether the host told the shell
  to stop the effect (`onEffectStop`). Once its budget is sent, and where it has nothing else
  to send, it answers every one it holds, as nothing else ends their calls.
- **Late reports.** A step the session answered as the shell is one it reports for again, as
  `Late` says, once its call has left it: the runtime refuses the report as `stale`. It reports
  so while the call waits at a later step, whoever runs it: an executor, the shell, or nobody
  yet, as the call waits for its turn or asks the person. A host refuses a shell's report only
  of the step an executor runs, and drops one for a call that ended, which reaches nothing. The
  host hands the shell no event of a report refused as stale: the session holds, where the
  runtime tells its recorder what the message led to, that the runtime takes one outcome of a
  step and no second, and holds it as every refusal (**Refusals**).
- **Refusals.** Where the runtime tells its recorder that it refused a message, on the core
  thread, the session reads the picture the runtime holds (`Runtime.picture`, §5.2) and holds it
  to the last one an event showed, value for value: a refusal makes no picture, so that is the
  runtime's newest. It holds so of every refusal, of a message of the session's, a late report,
  one of an executor or a runner, whatever came between, and whether the host hands the shell
  the refusal or drops it. A refused edit is the one exception the runtime makes on purpose, a
  message the core could not read among them: each counts in its form's `edits`, so the forms
  shown may count as many more edits as were refused since the last shown event. A difference is
  the violation "a message the runtime refused changed what is shown", with the message, its
  reason and the first part of the picture that differs: an app core whose hook changes its
  model as the runtime refuses a message, or a runtime that lets a refused message change the
  app, is named at that message, not at a later event. The picture asks the app core's reading
  hooks, as a shown event does, on the core thread; it draws nothing from the seed, so it changes
  no course. A replay holds the same at each refused message of the history.
- **Choosing.** The session chooses on the core thread, in the event callback, where it may read
  the runtime and the app core: among the actions of the last shown event, with payloads and
  edits, misuses, cancels, tasks, changes from outside, posts and ends of runs, which it sends
  with `Host.endRun`, as a shell does for a run of its own. Where the view offers the
  action that quits, the session sends it once in `quit_weight` (128) sends of an action, and
  chooses among the others otherwise: a session of a few hundred messages quits about once, with
  calls in flight or none. It queues each message with the host, and knows the event that
  answers it by the number the event names. It waits for the answer to an action, an edit and a
  notification, which lead to an event for sure, and chooses on at once after one that may lead
  to none: a cancel, a start of a task, what a run posts, an end of a run. An effect no executor
  ran yet it fails now and then in place of running it, with `fail` and
  `left` on the core thread, and the executor returns that failure; a cancel of a call whose
  effect no executor ran makes it give up with `Cancelled`, after `left`. It also cancels, as
  the driver does, a call shown running that can be cancelled and has no effect in flight: one
  that asks the person, whose step waits for the turn of its effect, or that waits for a call of
  its subject. Where no action quits, a question still open is ended by the first action of its
  view that cancels it whose payload the world has a value for. It sends no outcome
  and no progress of an executor's effect, which the executors report.
- **The end.** The session ends at the `finished` that follows a quit, of its choosing or its own
  once `budget` messages are chosen, which it sends again where it was not taken, as one sent on
  a view another event changed is not; the quit waits for the calls that run, so the session
  needs no clock. A call that waits for what never comes ends a session on a scheduler as the
  violation "every task waits". One that asks for one effect after another without end keeps
  the session answering: once its budget is sent, a session finishes within `Options.ending`
  messages more that the runtime receives, 10 000 by default, or ends as the violation "the
  session did not finish within N messages after its budget: it holds …", with each call the
  runtime holds, its operation, its step and what it waits for, an effect, the turn of one, a
  call of its subject or the person. The bound is of messages and not of time, which fails on a
  machine under load; it changes only a session that would not have ended, and draws nothing.
  The longest end of the library's and an app's sessions is about 400 messages, mostly the
  effects a session held in flight, answered once its budget is sent.
  `test/ending_test.zig` holds a call that never ends. With nothing to
  send and no call held, it quits; a machine where no action quits ends there, once the runtime
  holds no call. The quit of its own is the action that quits (`M.quit_action`), the app's or a
  global one: a machine whose only quit is an action of a view's own, or a route to `.quit`,
  never quits at the session's end, which ends as one where no action quits does. While it
  chooses, the session sends a view's quit as any quit, once in `quit_weight` sends where the
  view offers it, and a session that sent none ends without a quit. A call that asks the person
  holds on until its question ends, and a quit or the close of its window ends it: where no
  action quits, the session dismisses each
  question still open once its budget is sent, or once it has nothing else to send, as a person
  who is done does, by the action of its view that cancels it (`.cancel`), one window at a time.
- **One lock.** The session holds one lock around every hook of the world: `execute` on an
  executor's thread, and `candidates`, `disturb`, `post`, `ended`, `fail`, `left`, `calls` and `check` on
  the core thread. A world needs no lock of its own, and one `execute` runs at a time: a session
  tests the order in which the host's threads start executors and hand in their outcomes, not
  two executors that work at once.
- **What it holds.** After each event: the generic invariants that hold in any order, which
  are those of a simulator but that an effect in flight is held, those of a task that runs once
  more (**Tasks that run once more**), and the world's `check`, with
  `sim.quiet()` true while the runtime holds no call and every message the session sent was
  handled, and the app has not finished; `sim.settled()` says that every message was handled,
  which a world reads where the core gets what its `disturb` or `post` gave after the world
  gave it; after it, the world's `checkStep`, where a picture came since the check before (**A
  property of a step**). The answer to a message of the session's is held where no other event came between
  the one it was chosen on and its own, as nothing else was handled between: an action
  available is taken, and a message a correct shell would not send is refused as it must be,
  but for a submit its form refuses. No `failed` event; the quit that ends it finishes, with
  no call held, and at its `finished` the world's `check` runs once more, on the last shown
  event, and its `checkStep` where that is newer than the picture checked before, beside a call
  that ended in `Internal` or whose request changed in the last message; nothing leaks; and on
  real threads under `-Dsanitize-thread`, no data race. On real threads it does not promise the
  same course twice. It never has two executors at work at once; its violation is made shorter
  by replays of its history (**Made shorter**, below). A point the maker names as one no round
  can reach (`never`) is a violation where it is reached, in a session and in its replay.
- **Its points.** A session counts the points it reaches (`PointSet`; `Course.reached`, and
  `simulateHostedCounting`, which adds them to a set), of every kind an exploration counts,
  each in one place, under the lock:
  - as the runtime's probe tells it: a case of a route and its `otherwise`, a call ended, an
    error route, a run of a source on, off and on twice, a task started while it ran and run
    once more, a quit and a close that waited, a turn that waited, and a window opened, closed
    and reopened;
  - as the runtime tells its recorder what a message led to (`Tally`): a view, a form valid and
    a reason an action is withheld for, of each open view of a shown event; an action taken in
    the view that took it, the top one or one only transient views covered, which offered it as
    the message came, by the last shown event; a task
    started; a notification taken, sent or posted by a run; a report refused as stale, for the
    effect its step asked for; and the end of a run that was on as the message came;
  - as an effect is run: asked for, and ended with a result or an error, on the executor's
    thread, or on the core thread where the session runs it as the shell;
  - as the session decides it: an effect asked for and failed, where it fails one or gives
    one up in place of its run, and a change from outside that notified nothing.

  A counter counts the same points from the same messages, but a change from outside that
  notified nothing: an effect asked for as a call asks for it, and how it ended as the runtime
  takes the report of it, where a session counts them first, as the effect is run or failed.
  The two agree where each effect a call asked for was run and its outcome reported, as in a
  session that ends at its quit
  (`test/hosted_points_test.zig`); the session counts them there so that an exploration's
  prefixes and preferences follow what its world did as it did it.

  It counts nothing once it ended, so its points are those of its history, and
  `replayHostedCounting(gpa, &maker, history, &reached)` counts the same, each where its entry
  is replayed. What a session of a seed alone reaches less often than an exploration: a report
  that is late for an effect, which needs the effect to be the shell's and the call to wait at a
  later step as the session chooses; and an action few sessions come to, as it starts from nothing each time and prefers
  nothing it never did. An exploration through a host (below) goes on from where a session
  reached something new and prefers what was never done.
- **The history.** Every change of the world happens under the lock, and every message of the
  runtime on the core thread, whose recorder the session is, so the session records one
  sequence (`HistoryEntry`): each message the runtime received, as a log has it, the session's
  own marked with what its answer must be, and each hook that took the lock: an `execute` with
  the effect's request, the call's subject and its outcome, a failure the session decided, a
  change from outside, what the world was asked a run posts, the calls handed, and each check.
  `replayHosted(gpa, &maker, history)` runs it on a fresh core and world on the caller's thread,
  and checks where the session checked: a violation prints its history (`HostedViolation`),
  which replays to the same violation, every time, but for "every task waits" on a scheduler
  (below), which no replay on one thread reaches: its history replays up to where the tasks
  waited.
- **On a scheduler.** `sim.Scheduled` (`src/scheduled.zig`) is an `std.Io` made with a seed, for
  threading and the time and nothing else.
  The host does all of its threading through its `Io`, so it runs on this one as it is: every
  task, the core thread, each executor's job and each run of a source, is a fiber with a stack
  of its own on the thread that made the scheduler, one runs at a time, and the scheduler
  chooses the next by its seed wherever a task calls the `Io`: as a task is started, awaited or
  cancelled, at a wait for a lock that is held, for a condition or for an event, as one of
  those wakes a task, at a sleep and as a task ends. A lock taken free and a signal no task
  waits for never reach the `Io`, and the core thread waits for nothing while its mailbox
  holds a message, so the session gives the scheduler a turn (`Scheduled.turn`) at every event
  it is handed and around every hook of the world: without them it handles message after
  message while the executors it started wait. The time is the scheduler's: it starts at
  `Scheduled.start` and moves, when no task can go on, to the time the earliest sleep or
  timeout ends at, so a run of `every` posts at its interval with no real wait
  (`test/time_test.zig`). A file, a process, the network and randomness fail on it.
  `simulateScheduled` makes one of the seed and runs the session on it as a task of its own.
  The same seed takes the same course, so a violation is reproduced by its seed as well as by
  its history; `courseScheduled` returns the whole course (`Course`: the history, the points
  reached, the tasks started, the changes of task and a hash of their order), which a test
  compares for two runs
  of a seed, and `courseScheduledWith` takes the simulator's options beside. Where no task can
  go on, none sleeps and the session has not ended, it ends as the violation "every task
  waits", which names each task by the order it was started in,
  the caller's as 0 and the session's as 1, and what it waits for, a lock, a condition or an
  event as a numbered futex; the tasks are freed where they wait, and what they hold with
  them. It finds no data race, as two tasks never run at once: the sessions on real threads
  under the thread sanitizer do. It runs on aarch64 and x86_64 (`Scheduled.supported`):
  elsewhere `Scheduled.create` and `simulateScheduled` do not compile, and a test asks first and
  is skipped. Under the thread sanitizer each task is a fiber of the sanitizer's, which the
  scheduler tells of each change of task (`src/sanitizer.zig`), so the sanitizer follows the
  change of stack, and what one task did happens before what the next does: a race it reports
  in a session on a scheduler is one with another thread, as between the seeds of an
  exploration. A task's stack is 16 MiB unless `Scheduled.create` is given another size
  (`test/scheduled_test.zig`), in whole pages, and below its end is a page that may not be read
  or written (`src/guard.zig`, `std.process.protectMemory`): a task that needs more than its stack
  faults there, where its stack grows into the page; a frame larger than a page that touches
  nothing in it jumps over it unless the compiler probes the stack. In a build with Zig's
  handler of a fault (`Debug`, `ReleaseSafe`), the process writes "Segmentation fault" or "Bus
  error at address …" and the stack trace, and aborts, and the
  abort names the session the task was of, as an assertion does (below); without it, the process
  ends by the fault's signal, and names nothing. The scheduler also looks at the word at each
  stack's end at each change of task, and panics where it was written: on a platform that
  protects no memory, that is all that holds a stack to its end. The host tells its core thread
  by a variable of the thread, which the scheduler keeps for each task and swaps as it changes
  from one task to another (`uim.host.swapCoreThread`): the host's `slice`, `waitUntil` and its
  driver's waits answer `error.WouldDeadlock` on the core thread's task alone, and from any
  other task wait for the core thread as from another thread (`test/scheduled_test.zig`).
- **Turns.** A session on a scheduler takes turns (`Turn`): where it comes to choose its next
  message with `at` messages chosen, its generator, its features and the scheduler's generator
  become those of the turn's `seed`. Its first turn is at 0 and holds the seed it starts with, of
  which the world's seed and the effects it answers as the shell are drawn; each other is at a
  place later than the one before, or the second at 0 too. A turn of an exploration holds what
  its round knew (`Turn.known`), and the effects it aims a late report at, which the session
  answers as the shell from its start. A turn at a place the session never comes to, as at its
  end once its budget is sent, names nothing else. Turns that break this order are refused:
  none (`error.NoTurns`), a first not at 0 (`error.FirstTurnNotAtZero`), and one no later than
  the turn before it (`error.TurnsOutOfOrder`); so is a script whose seed is not the first
  turn's (`error.ScriptSeedDiffers`).
  `courseTurns(gpa, &maker, turns, budget, options)` runs one: the same turns take the same
  course, and up to a turn's place the course of the turns before it
  (`test/hosted_exploration_test.zig`).
- **Scripts.** A place a session comes to only by a rare conjunction of choices is named by
  seeds, which any change of the machine or the world sends another way. A script
  (`Simulation(M).Script`) names the steps of a session by what they are, with the machine's
  enums and types: an action sent where a window takes it, with its payload or
  one of the simulator's maker of values (`send`); an edit of an open form with its fields
  (`edit`), or with a value of the maker for each (`fill`); an effect a call asked for, ended
  with what the world's `execute` gives, aimed at a case of the world's `Aim`, which the world
  must give, or failed with an error an executor fails with (`effect`, `Finish`); an effect a
  call asked for held in flight, past the step and past the script, until the session chooses
  to end it as it does any effect of the shell's it holds (`hold`); a change from
  outside (`change`, `Change`), as the world's `disturb` makes it with a seed, or a case of the
  world's own `Change` by what it is, as its `disturbAs` makes it (`Change.as`), which can't be
  taken where the world names no such case or the change leaves it as it was; and going on
  until nothing comes by itself, no executor's outcome to come and every message answered,
  while a call that asks the person waits on (`settle`); and what must hold there (`check`,
  `Check`): what the step says holds, in words, and a function of the script's own, handed the
  maker's world as `World.ptr` points at it, the runtime and what the last event showed, which
  returns null where it holds and the problem in words where it does not, and sends nothing.
  A failed check is a step that can't be taken, as below. A session on a scheduler takes the
  steps in order from its start, before it chooses anything, each once its last message was
  answered, and the world answers them as it answers any session, through the host, with every
  invariant checked after every event and each message held to what it must lead to. It plays
  the shell for each effect a step ends or holds, from its start, and holds one a call asks for
  while the step that ends or holds it is the next; any other effect of the shell's it answers at
  once. A script that ends a step of a call and holds the next leaves the call parked where a
  report late for the step it left reaches the runtime, which a round from its end prefers
  (**What a session prefers**, below) and the runtime must refuse as stale: the late report
  comes behind the script, not by the coins that make two effects in a row the shell's. The
  script's `seed` is that of the session's first turn: of the world's seed, the effects it
  plays the shell for, the order of the scheduler and the values the maker makes, so the same
  script takes the same course. A step that can't be taken waits while an executor's outcome is
  to come, and otherwise ends the session as a violation that names the script, the step, why,
  and what the last event showed: each window's top view with the actions it offers and those
  it withholds, the app's actions and the calls that run. So a script that a change of the
  machine left behind fails, as a journey does. After the last step, once it is answered, the
  session chooses as a session of its seed does, and its turns count their places from there.
  `courseScript(gpa, &maker, &script, budget, options)` runs one with `budget` messages after
  it, and `courseScriptTurns` with turns (`test/scripts_test.zig`). A script needs nothing more
  of a world than a session does: a check is the script's, and no hook of the world's; a change
  named by its case needs the world's `Change` and `disturbAs`, which a world may leave out, as
  it runs every script that names no change but by a seed.

An **exploration** (`exploreScheduled(gpa, io, &maker, seeds, budget)`) runs sessions through a
host on a scheduler, round after round, each going on from where an earlier session reached
something new, and says what no session reached. Where `Scheduled.supported` is false it does
not compile, and a test asks first and is skipped:

- **Places.** A session tells the exploration the place of what it reaches: where it comes to
  choose its next message with as many messages chosen as now, or with one more once it came
  there. A point is kept with the place where a session reached it first: its prefix
  (`Prefix`) is the turns before that place and the place, and the session of those turns with
  the place as its budget reaches the point before it ends. A shorter prefix that reaches it
  later takes its place: one whose round replays fewer messages, a script's among them
  (`Prefix.replays`). An action point no round reached also has a prefix up to the place
  where the action was first available in its view, and one up to where it was first available
  in any view, until the point is reached: a state where a rare action is at hand is kept though
  nothing new happened in it. And each input of a condition has a prefix per combination of its
  values: up to the first place where a session ended a message with it, or a shorter one since.
  An input is what a condition reads of the view, of the values of the state with few values (a
  `bool`, an exhaustive enum, an optional of one) and of the projections that take a param,
  whose answer it reads for the argument the top view holds, null where it holds none, with at
  most `uim.compile.tried_values` combinations; conditions that read the same have one. So a
  state that no message ended in before is kept though it made no point reachable yet, and so
  is one where a menu first ended on an item of a new answer. What is available and what an
  input holds is read from the runtime as the session comes to the place, with the actions each
  window takes, each of the view that takes it, which a round that goes on from there chooses
  among.
- **The end of a script.** The maker may declare scripts, `pub const scripts = [_]S.Script{ …
  }`, which `exploreScheduled` reads at compile time. Before its other rounds, an exploration
  runs each script as a round of its own that sends no message after it, and keeps the place of
  its end as a prefix (`Prefix.script`, its place in `scripts`, and the script's seed as the
  first turn), whatever that place is kept for: it weighs as rare as the rarest of the points
  the script's session reached, so its rounds come as a rare place's do, and its actions count
  as any prefix's. A prefix that a round going on from a script kept names the script too, its
  places counted from the script's end. A round from such a prefix is the script, the turns of
  the prefix and one more turn; the script's messages count among those it replays, in its
  weight and in `budget.total_messages`. Its history is that of any session, each message and
  each hook of the world, and replays as any does. The script's own round sends nothing after
  its end, so the effects a call asked for first after the end are learned from the rounds that
  go on from it: each adds those of its session to the end's, which a later round from there
  aims a late report at as it aims at those a prefix's own round asked for after its place
  (**What a session prefers**).
- **Rounds.** Each round is a session with a fresh core, world, host and scheduler: from nothing,
  with a seed of its own, or from a prefix chosen by weight, with one more turn at the prefix's
  place, of a seed of the round's. It chooses `budget.messages` messages after its last turn and
  then sends a quit of its own. A prefix weighs more with each action available at its end, the
  more the more seldom it was available there, fully if it was never sent in that view and a
  thirty-second for each other view with a point of it where it never was. An action that leads
  to a route, directly or through other routes, counts as never sent while a way of such a route
  that it takes from its view was never taken: sending it again may take the way left. Beside
  them, a prefix weighs by the rarest of what it is kept for, as a power schedule of a
  coverage-guided fuzzer weighs an input: the exploration counts the rounds that reached each
  point and met each combination of values, in the turns of their prefix too, and a prefix weighs
  the more the fewer rounds reached the rarest point it is kept for, up to 4096 times as much as
  one kept for what every round reaches, and fully where it is kept for an action no round sent.
  Each round that goes on from it reaches that point too, so a rare place gets rounds until it is
  no rarer than the others. That weight is shared by what a round from the prefix costs: a prefix
  at a place of `at` messages weighs `(messages + 1) / (messages + 1 + at)` of it, as its round
  replays them before its own. The actions available count 4096 times as much as well, so an
  action never sent weighs against the rarest prefix as it would against a prefix of what every
  round reaches. A prefix weighs less each time its round reached nothing new, no point and no combination of
  values, and the points that share a prefix share that record; one after which no window shows
  a view and the app offers no action weighs nothing. One round in eight of those that go on
  from a prefix chooses it among all that can go on, each as likely, so no prefix starves. The
  first round after the scripts' starts from nothing, and so does one in `budget.starts`, with a
  new seed for the world: a prefix carries the seed of the round it comes from, so the corpus
  holds worlds of several seeds. The scripts' rounds run whatever the budget; then
  `budget.rounds` bounds the rounds, theirs among them, and `budget.total_messages`, where
  it is set, the messages their sessions choose in all, those a round replays up to its last
  turn too: a round begins while fewer were chosen, so the last may go past it. A message costs
  about as much in a prefix as after it, so the messages bound the time an exploration takes,
  where the rounds don't: a seed whose prefixes are long replays more of them in each round. An
  exploration ends before either when every point is reached but those the maker names.
- **What a session prefers.** From each turn on a session prefers what was never done: the
  actions never sent in their view, those that lead to a way of a route never taken, and, while
  a call asks with the top view, the answer and the cancel no call of its operation ended a
  question with there, come first; where the top view accepts an action that needs a valid form
  and was never sent there, or such an answer, and its form is not valid, an edit of that form
  comes before them, until four edits of the
  session left it invalid there, and such an edit sets every field of its form more often than
  not, each from what the world says a user could pick and from its type otherwise; an effect
  that never ended with an error, or never with one an error route names, is failed with such an
  error, one of the shell's, which the session holds for that, as one no executor ran yet; an
  effect whose world names ends it may be aimed at (its `Aim` and `aims`, below) is aimed, by
  whoever runs it, executor or shell, at one no effect of a call of its operation ended as,
  those of a task's calls, which never ask, counted apart from the others; an
  end of a run is likelier while a run is on of a source no run of which ended yet, and takes
  first an error, or none, that no run of its source ended with; and a
  report late for a step whose effect none was late for comes first among the late reports, for
  which the session holds, as the shell where it is the shell's, the effect the call asks for
  next, so that the report reaches the runtime. As a report is late through a host only for a
  step the shell ran, the last turn of a round may aim at an effect no report was late for yet,
  drawn as its round began among those a call was seen to go on from: the session plays the
  shell beside for it (`Known.shells`). The host's routes are made once, so the session plays the shell for
  the aims of all its turns from its start; a turn aims at no effect a call of the session of its
  prefix asked for before its place, so up to there the session takes the course of the turns
  before it. Where a call asked for such an effect after the place, in the round that kept the
  prefix or, at the end of a script, in a round that went on from it, the round will likely come
  to it, and aims at one of those three times in four;
  otherwise one round in two aims at one of all. Never
  is by what its turn holds (`Turn.known`): the points the exploration had reached, the errors
  each effect had ended with, the ends of the world's `Aim` the calls of each operation had ended
  an effect as and the errors the runs of each source had ended with, as the round that
  made the turn began, and what the session
  reached itself. It reads nothing else of the exploration, so the same turns take the same
  course in any round, and a prefix runs again as it went. Its features, from each turn on, are
  drawn from the turn's seed (**Features left out**, `budget.swarm`): an action the session
  leaves out is not sent, nor counts as one never sent, and a failure, a late report or an edit
  that would come first comes only in a session that keeps its kind. Which effects are the
  shell's is drawn from its first seed, as for any session through a host, and from the
  `Known.shells` of each of its turns. At an event where a
  call waits for an effect an executor runs, a session chooses nothing, as likely as an effect
  of the shell's is answered at once (`Options.hold_chance`), and chooses at the event its
  outcome leads to: so a session spends fewer of its messages while the calls it started run.
- **Directed rounds.** One round in `budget.directed`, 0 for none, is directed from its last turn
  on (`Known.directed`): where no action in view is one the session prefers, it sends, of the
  actions offered, one that leads nearest to a view where something is not reached yet, the view
  itself, an action it offers that a round prefers, or its form valid. Nearest is counted in
  actions over the machine's graph, built at compile time: where an action of a view may lead,
  through every way of its routes and every end of its operations, their error routes, those of
  the kinds and the machine's, and the views they ask with, and, by the window's stack, `back` and
  `home`. An action that leads no nearer than the view on top is not sent so. Where a call's
  effect is held and the route an error of it takes, where the call was made, leads nearer than
  the call's `then` and the views it asks with, the turn fails the effect with that error, of
  those nearest (`Simulator.errorsToward`). The distances are worked out again where the session
  reached a point new to it. The random choice fills in the payload, and what the graph can't
  arrange: a condition that withholds the action on the way, a reason, which only a state of the
  world gives, the actions of the app and those of a window that closes
  (`test/directed_test.zig`).
- **The points no round can reach.** What the machine says makes no point: an action whose
  condition can't hold in a view, a reason of a condition the facts of its view rule out, the
  view's `requires` and the relations that stand there (ui-machine-format.md, section 6.2), a
  way no place takes, a source of one run on twice and a report late for an effect that ends its
  call. What only the app core keeps out, the project names: its
  maker declares `pub const never = [_]S.Point{ … }`, which `exploreScheduled`, every session
  through a host and `replayHosted` read at compile time; a value that is not a point of the
  machine, or a point named twice, doesn't compile, and a maker without `never` names none. A
  reason the facts of its view rule out is named with them, as `S.whyNoPoint(point)` names
  them: `Maker.never: … is not a point of the machine: the relation syncedSignedIn, with the
  requires of SyncLog rules it out`. An
  exploration takes a point named as settled: wherever it chooses by what was reached, the point
  counts as reached, so an action that leads to a way named is not first for it. A session that
  reaches one is a violation.
- **A violation** names its round: `HostedViolation.round` names the exploration's seed, the
  round's number, the turns of its session and its budget of messages and options, and the
  script it took first where it took one (`InRound.script`): `courseTurns` with them, or
  `courseScriptTurns` with the maker's script, takes the same course to it, and its history
  replays to it (`replayHosted`). It is made shorter on request (**Made shorter**, below).
- **Made shorter.** `shrinkHosted(gpa, &maker, &violation, .{})` makes the history of a
  violation of a session through a host, of real threads, a scheduler or a round, shorter by
  replays while the same invariant fails, one whose problem has the same words whatever numbers
  it names (`sameInvariant`). It replays the whole history `measure` times first, 8 by default,
  and returns null where none came to the invariant again; where only some did, as one that
  needs an order of threads, it tries each shorter history as often as brings it to the
  invariant 19 times in 20 where it can, at most 16 times. A round's violation first leaves out
  the turns after the first, one at a time from the last, where the session of the rest
  (`courseTurns`, or `courseScriptTurns` after the script the round took first, whose turns
  count from its end) comes to the invariant with a history no longer. Then it leaves out messages,
  each with the hooks of the world that follow it, in runs that halve from half the messages
  down to one, the start never, and keeps a history without a run where its replay still comes
  to the invariant, up to where it does. A single message is also left out alone, its hooks kept:
  those that follow a message may be of a call another message made, as an executor's that ran
  on while the session sent something else. Where a single message went, the runs are tried
  again from the longest, as messages that only go together, a view opened and closed again
  before a message sent stale to the revision between, may go now. A replay of a history with
  entries left out sends an action and an edit at the revision their window shows then, as the
  session would on the view before it, but one sent stale on purpose, and reads no check of a
  message. It hands out the ids of the calls, the runs of sources and the windows anew, as the
  runtime does, one after the other: an entry that names one, a message or a hook of the world,
  names the one the same message made at the same place among those it made, which the replay
  before learned of each message, and none, 0, where the message that made it was left out. So
  a run that leaves out a call before a message that names a later call by its id goes too
  (`test/history_test.zig`: a session of puts and peeks comes to its start, a put and its
  result). The words of what the session sent, in a line of the history, keep the ids of the
  session. Once
  no run can go, it replays the result once more, writing the check of what each message leads
  to and the revision it went at, so it replays with its checks held, and is written as a kept
  history (`writeKept`). `Shrunk` holds it with how often the whole came to the invariant, how
  often each shorter one was tried and how many replays it took, at most `most`, 4000. A session
  of 34 messages that puts three times comes to 7: its start and the three puts with their
  results (`test/history_test.zig`).
- **A prefix's course.** A round that goes on from a prefix comes to each of the prefix's places
  by the course the session that kept it came there by: at each place an exploration's session
  comes to, it hashes its history so far and the order of the scheduler's tasks, and a prefix
  keeps the hash of each of its places. A round that comes to one with another hash is the
  violation that names the round of the prefix, its place and the first place where the two
  part: an app core or a world that draws from elsewhere than its seed, or answers the same
  messages otherwise the second time (`test/hosted_exploration_test.zig`). The hash costs a
  pass over each entry of the history as it is recorded, in an exploration alone.
- **Replayed through its log.** A session through a host records each message its runtime
  receives as a message log holds it (§5.2), the lines of messages without the first line, in
  memory, and tells the recorder the core had as well. Once
  it ended, keeping every invariant, a fresh core of its maker is handed the lines, with no
  world, no executor and no source, as any replay of a log is: where the check of a message
  differs, the session ends as a violation that names the message, counted from 1, the part that
  differs and the line. A line that reads as no message is one too. So an app core that decides,
  shows or asks for by more of a value than its `logged` keeps, as by the letters of a
  `uim.Secret`, is found, and so is a value that doesn't read back as it was written.
  `Options.replay_log`, true by default, says whether a session is replayed so; an exploration
  replays each round whose number `budget.replay_every` divides, 1 by default, null for none
  (`error.ReplayEveryZero` refuses 0), and
  the options of a violation's round say whether it was, so `courseTurns` replays it again.
  `replayHosted` records the messages of the history it replays and replays them through the
  log once the history kept every invariant, so a violation found so replays to it. A replay
  makes one more core of the maker, and costs the session's messages again on the app core
  alone.
- **Seeds.** Each seed runs an exploration of its own, with the budget, on a thread of `io` of
  its own, with schedulers, cores and worlds of its own, which `maker.make(a)` makes on its
  thread with the allocator `a` it is handed; a list of one runs on the caller's thread, and an
  empty one is refused (`error.NoSeeds`).
  `maker` is a `*const`, or the exploration doesn't compile. Every seed allocates from `gpa`,
  which `exploreScheduled` hands to the threads behind a lock of its own, so `gpa` needn't serve
  threads. The tasks of a scheduler run on the thread that made it, and the host names its core
  thread by a variable of the thread, so the sessions of several seeds share nothing but the
  table of sessions (`src/sessions.zig`), which they enter by a compare and swap. A run takes
  the time of its slowest seed and the memory of all of them. The seed drives the choice of
  prefixes and every message after them, so the same seeds and budget give the same rounds,
  points, prefixes and violation. It runs where the scheduler does, and under the thread
  sanitizer too, which sees what the seeds' threads share.
- **Coverage.** `exploreScheduled` returns an `ExploredScheduled`: the violation, if there is
  one, and a `Coverage` of all the seeds together: the points a seed reached, each with the
  shortest prefix among the seeds that reached it, by the messages its round replays (of the
  first seed in the list where two are as short), the seed of that prefix and how many seeds
  reached it; and those every seed missed, but those the maker names. `explorations` says, per
  seed, how many rounds it ran, points it reached and messages its rounds chose, and how many
  of those they replayed up to their last turn. A violation of any seed is the exploration's:
  that of the first seed in the list that found one, whichever ended first, so two runs say the
  same. A project's test holds a point
  every seed missed as reached where its own tests reached it, as a counter counts them
  (**A counter**, above), and fails on any other missed. `writeThin(w, n)` writes the points
  fewer than `n` seeds reached, as a list of points with the count of each and the script its
  prefix takes, where it takes one, so a test shows on
  request a point few seeds reach, without failing on it. `writeMissed(w)` writes the points every
  seed missed, as such a list, and says on the line of a stale point that no call could reach
  that its effect is the only step, or the last, of every call that asked for it, which
  `ends_call` on the effect says (`endsCalls`): a call asked for the effect, none asked for
  another after it, and none was of an operation with `asks`, which may ask the person after it.

A **process that ends in a session** names it on its standard error (`src/sessions.zig`,
`sim.sessions`). An assertion that fails, in the runtime, the host or an app core, ends the
process where it stands, and no violation is returned. So every session is entered in a table of
the library's while it runs, by one compare and swap, with a function that writes what names it:

- **How it is written.** The first session a process enters installs a handler of `SIGABRT`,
  which stays: **the simulator changes the process's handler of that signal from its first
  session on**, and a process that runs no session keeps its own. Zig's panic writes its line
  (`panic: …`) and its stack trace and aborts; the handler then writes the sessions, with
  `write(2)` from a buffer on its stack and no allocation, puts back what handled the signal
  before it and raises the signal again, so the process ends by the signal as it would without
  the simulator. A test needs nothing for it: the root of a test's build is its runner, whose
  panic handler a test file can't replace. A program that runs sessions may declare
  `pub const panic = uim.sim.panic;` in its root file, which writes the sessions before Zig's
  panic line; they are written once either way. On a platform without the signal
  (`sim.sessions.signalled`, false on Windows) a test names nothing, and a program with the
  panic handler does.
- **Which sessions.** Those the thread that ends the process entered: a seed of an exploration
  runs on a thread of its own, and a session on a scheduler has every task on the thread that
  entered it. Where that thread entered none, every session that runs is written: a session
  through a host on real threads fails on the host's core thread or an executor's. No thread
  reads what another may change: a session is read in full by the thread that entered it, and
  a thread that did not enter it reads what the session wrote into the table as it was entered,
  its kind, its seed, the call, the effects it answers as the shell and the file it keeps its
  history in, which stays the table's until the session leaves; a session that leaves while it
  is read waits for the read to end. A table of 64 sessions is kept, with 1536 bytes of each;
  one entered beyond them is counted and not named, and what is longer is cut.
- **What names each kind,** after its kind and its seed:
  - a session on a scheduler: the call `courseScheduledWith(gpa, &maker, seed, budget,
    options)`, or `courseTurns` with its turns where it has more than one, which takes the same
    course to the assertion, the effects it answers as the shell, and its history, each entry a
    line, the last the message that failed: the session records a message as the runtime
    receives it.
  - a round of `exploreScheduled`: its number, the exploration's seed, the call
    `exploreScheduled(gpa, io, &maker, &.{seed}, budget)` that reaches the assertion again in
    the round of that number, and its session as above, its turns written with their places and
    seeds; what each turn knew is not printed: the file a round keeps its history in holds it
    (**Kept in a file**, below).
  - a session on real threads: the call that runs its seed on a scheduler,
    `simulateScheduled(gpa, &maker, seed, budget)`, which takes a course of its own and may not
    reach the assertion, and the effects it answers as the shell. Its history is the host's
    threads' to change as its own thread waits, so it is not read: what runs the session again
    is the file it keeps its history in (`simulateHostedKeeping`), and one that keeps none says
    so.
  - `replayHosted`: the entry it ran, and the entries up to it. The caller has the history.

  A session that keeps its history in a file names the file.
- **Checked.** The build runs `test/ends_in_session.zig`, a program whose app core asserts what
  the third put of a session breaks, once for each kind, and expects the signal, Zig's panic
  line and the session's name on its standard error; `test/ends_in_session_panic.zig` is the
  same program with the panic handler in its root, which runs a session on real threads; and a
  session on a scheduler whose world's third put needs more than its task's stack (`overflow`),
  in frames smaller than a page so that none passes over the page that guards it, ends by the
  abort of Zig's message of the fault at that page, with its session named. They run
  where assertions are on (`Debug`, `ReleaseSafe`), and the kinds on a scheduler, a round of
  `exploreScheduled` among them, where the target has one. A session on real threads and a round
  of an exploration run once more keeping their histories in a directory of the build's; a
  second process reads each file back and replays it (`kept`), and runs the round's turns again
  (`kept_turns`), and each ends at the same assertion.

A **history kept in a file** is what a later process runs a session again from, as an
assertion that ends the process leaves it:

- **Where.** `Keep` names a directory and the `Io` that writes real files there, whatever `Io`
  the session runs on, and the build the session runs on, a text the project's build hands in,
  or none. `simulateHostedKeeping(gpa, io, &maker, seed, budget, options, keep,
  &reached)`, which counts its points as `simulateHostedCounting` does,
  keeps the history of a session on real threads in `history-<seed>.jsonl`, and
  `Budget.keep` that of each round of an exploration in `history-round-of-<seed>.jsonl` of
  its seed, which each round writes anew. A session that ends keeping every invariant deletes
  its file; one that ends at a violation leaves it and names it (`HostedViolation.kept`), and
  one an assertion ends leaves it as far as it came. A file that can't be written is left out,
  and the session runs on.
- **The form.** Lines of JSON, each ended by a newline and flushed as it is written, each an
  object of one member: `head` first, what ran (`Head`: the digest of the machine, the build its
  `Keep` named, null for none and none where the head has no such member, the seed, the
  budget, the options, the turns with what each knew, whether it ran on real threads, the
  script by its place and the round of an exploration), then an `entry` of the history as the
  session records it, `own`, the answer its own message must lead to, and `check`, the hash of
  each part of what a message led to, each of an entry by its place, as the session learns
  them, and `end`, the problem it ended at or null, where it ended. A value is written as a
  message log writes it (§5.2), so a `uim.Secret` is `"•"`, and a file never holds a secret: a
  world that answers by more of a value than its `logged` keeps replays otherwise from a file,
  and no replay from it can come to the answer the session had. It is a form of the simulator's
  own, beside the log of §5.2, whose lines hold the runtime's messages alone: a history holds
  the world's hooks, the seeds of its changes, what each message of the session's must lead to,
  and a round's turns.
- **Reading back.** `readKept(gpa, text)` reads it up to its last whole line, a line an
  assertion cut off left out, refuses one of another machine (`error.OtherMachine`) and one
  without its head (`error.NoFirstLine`), and returns the head, the history and how it ended
  (`Kept`), with the first entry that holds a value of a type that declares `logged`
  (`Kept.hides`). `kept.replay(gpa, &maker, build)` replays the history as `replayHosted` does,
  on `build`, the build that replays, as a `Keep` names it. A history of another build replays
  as one of the same does, and where the replay takes another course, its violation names the
  build the head names and the one that replays: where they differ, a change between them may
  lead it otherwise, and it says to replay on the head's; where they are the same, the app core
  or the world decided by something the history does not hold, which is a fault; and a head
  that names none is said to name none. Where it takes another course from the entry `hides`
  names on, the violation says too that the file holds what a log holds of such a value, and
  that an app core or a world that answered by more of it answers otherwise from the file.
  `courseTurns` with the head's turns, budget and options runs a round again, with what each
  turn knew, and no exploration. `writeKept` writes a violation's history in the same form.
- **Another course.** Each message of a history holds the check of what it led to, the hashes a
  line of a message log holds, and `replayHosted` holds what each message leads to to it: a
  replay that takes another course, of an app core or a world that answers otherwise, ends as
  the violation that names the entry of the message where the two part, and the part, and,
  replayed from a file, the builds (`test/history_test.zig`).

The simulator is part of the library (`src/sim.zig`): `sim.Simulation(M)` for the compiled
machine `M`. What it needs to know about a project comes from the project's `World`.

The invariants live in two places:

- Generic, for every machine
  - Where: The simulator (`Simulator.generic`)
  - Examples: An available action is never rejected, and is never one whose condition can't
    hold in the view that takes it. Each entry of a stack offers what its view offers by its own
    rules, read with its own params: what it offers once the views over it close. Its
    `withheld` is exactly the actions of its view whose condition gives `.no` with a reason,
    each with that reason, but those a call in flight keeps out; none of them is offered, and
    each reason is one the condition can give in the view. Its `covered` is what is over it. An action
    that cancels the calls of an operation is available only where `running` holds a call of it
    to cancel. The machine never fails and no call ends in `Internal`: the runtime tells its
    probe the error each call ended with, by the error route it follows, or apart
    (`unrouted_error`) for a call that follows no route: one that stops at the close of its
    window or a quit, a concurrent call or one of a task, whose first step or `prepare` may end
    it as it begins, one that ends while the app decides to quit, and the call a quit runs
    first; and the simulator, the probe while it runs, reports an `Internal` once, with its
    cause, at the check after the message the call ended in, the `finished` among them, whether
    the route shows the error or is quiet; what the event carries is not read for it.
    No call's request changes while the call runs: the runtime tells its probe of each call as
    it is made, before each of its steps and as it lets go of it, and the simulator takes a copy
    of the request as the call is made, compares the request with it at the others, and reports
    the first call whose request differed, at the check after that message.
    Every view other than a main view can be left, but a dialog the model opens, which is open
    in a window where its condition holds and nothing keeps it out, one at a time and in a kind
    it opens in, and in no other: on top, its condition holds, and with none open, the
    condition of none of its kinds holds over the view on top. The `requires` of every open
    view holds, read with its own params and error, but while a blocking call of its window
    that asks nothing waits, a close waits or a quit is on its way. Each relation the machine
    names (ui-machine-format.md, section 6.2) holds in every open view it stands in, read as the
    view's `requires` is, with its params and its window: one that doesn't is named with the
    view, `the relation syncedSignedIn doesn't hold in NotesView`. No two writers of one subject
    hold its turn at once, a writer waits only behind a writer of its subject, and a call that only reads its
    subject never waits. Of the calls in flight that no task made, no two of one concurrent
    operation are of one subject, or both of none. No two effects of one turn are in flight at
    once, a step waits for its turn only behind steps of the turn that asked before it, and
    every one is handed out once
    the turn is its. The session ends at the `finished` that follows its quit, with no call held.
    While a quit waits, no window and no app offers or withholds an action, no call can be
    cancelled and the views don't change; while the app decides, the same holds but of the call
    a quit runs first, its question and what that question closed. The windows of a shown event are the open windows, in
    the order they opened, and the stack of each is its open views, each with its params and a
    view model of its view, and no deeper than the machine's `max_depth`: a stack the list of
    `uim.stacks` does not hold and a session reaches fails the machine in the runtime, which
    is a violation with a history that replays to it.
    Per window, and named by its kind and its id where a problem is one
    of a window: its actions are what its top view offers and what a view under it that only
    transient views cover offers where the top view takes no action of the name, or with no
    view the action that closes and the app's; an action no call of its window keeps out, nor the
    app's slot for one of the app's, whose condition holds and whose form is valid, is offered,
    whatever another window runs; a blocking call keeps out every action of its window but the
    one that quits, the one that closes and the app's, and while it asks only what a detached
    call keeps out; a call that asks shows the view it asks with on top and waits for no effect,
    and a view an operation asks with is open only on top, while a call of its window asks with
    it; and a closing window takes none but the one that quits, and has
    a call of its own to wait for, but while a quit waits, which leaves it open once its last
    call ended. No two windows of a kind have equal params, and no call outlives its window.
    The app's error is of an operation whose error can stay the app's, and its model is built
    for every event that carries it and for no other
- The project's own
  - Where: The project's simulation code (the `check` hook of its `World`), which is handed the
    shown event with every window and an entry for every open view, so it holds a view under a
    dialog to the world as it holds the top one
  - Examples: Conflicted notes exist only while signed in. With nothing in flight, the core's
    notes equal the server's

### 5.2 Recording and replaying a session

A session's messages are enough to reach its state again, so a bug report carries them.

A log is handed out a line at a time, as each message is done, and says what it was recorded
on, so a replay refuses a log of another machine and says where it takes another course.

- **What is recorded.** The runtime's optional `recorder` is told each message it receives,
  with its data, before it handles it: a `Runtime(M).Input`, one case per message function
  (`start`, `send`, `edit`, `resolve`, `progress`, `cancel`, `notify`, `start_task`, `post`,
  `post_task`, `end_run`, `refresh`, `refuse`); a `send`, an `edit` and a `start_task` with the
  window they name, none for the app; a result, a failure and a progress report with the step of
  their call they report for, beside its id. A window opens and closes by the messages, so a
  replay hands out the same window ids. Refused messages are recorded too, and a message a
  driver could not read, `refuse`, with the window it was sent to, null for none: a refused
  edit counts in that window's form, so a replay counts it there. A start of a task that marks
  the call that runs is a message as any start, and the message that ends that call holds the
  call it began in its check of the effects: a replay marks and begins the same calls under the
  same ids. Once the message is handled it is told what the message
  led to, a `Runtime(M).Led`: the event, the calls that asked for an effect in it and the runs
  of sources it turned on and off, as `takeStarted` and `takeSources` hand them out after it,
  and the params each `.reopenWith` or `.openWith` it met gave its window, which the app core's
  `reopens` read
  from the call that ended. What a run of a source posted is recorded with its run's id. The
  time an app core read is in the log as what was posted: the data of the notification of an
  interval. Queries (`slice`, `state`, the available actions) are not messages: they call only
  the reading hooks. Nor is `picture(arena)`, the picture as the runtime holds it, built in
  `arena`: what a shown event made now would show, but that no view whose `requires` no longer
  holds is left and no dialog the model opens opens, so it changes nothing; right after a
  refusal it is the last picture shown, but a refused edit's count in its form. A recorder may
  read it in `led`, the one call of the runtime it makes, as a session holds a refusal to it
  (§5.1). What a driver drops before the runtime, such as a host's outcome for a call
  nobody waits for, is not recorded. A host sets no recorder; a driver that records sets one
  before `start`. A runtime without one costs what it does without a log.
- **The log.** `uim.MessageLog(M).init(writer, settings, build)` writes to the `std.Io.Writer`
  it is given, and keeps nothing: the first line when it is made, and a message's line when the
  message is done, each flushed with its newline. `log.recorder()` is the runtime's recorder. A
  driver that wants the log in memory gives it a writer into memory; a host calls it on its
  core thread. A write that fails sets `log.failed`, and no line is written after it.
  `MessageLog(M).messagesOnly(writer)` writes the lines of messages without the first line, and
  `Reader.initMessages(gpa, text)` reads them as lines of this machine, with no settings: the
  simulator records and replays a session so, whose cores its maker makes (§5.1).
- **Through the C ABI.** A shell names a function with `app_record(core, on_line, ctx)`
  before `app_start`, and the core calls it with each line, on the core thread: the first
  with the message of `start`, each one after as its message is done, before the event it led
  to. The line is the core's and lasts for the call; where it goes is the shell's. A shell that
  appends each line to a file has a log of every message but one the core crashed in (§6.5).
- **The text.** Lines of JSON, each ended by a newline. The first names the machine by its
  digest, `M.digest`, a hash made when the machine is compiled of its names, its types and its
  tables, and of its `max_depth` where it names one other than the default (`src/digest.zig`),
  and holds the project's settings. Each line after it is a message,
  in the encoding `std.json.Stringify` gives the machine's Zig types (a case of a union is an
  object of one field named for it, a name of the machine a string, an absent value `null`),
  with its check: a hash of each part of what it led to, the event, the effects and the runs
  of sources, 16 hex digits each; and after it, where the message met a `.reopenWith` or a
  `.openWith`,
  `reopened`, the params each gave its window, in their order, each a case of `M.Window`. A line
  without `reopened` met none. The event's hash takes in every entry of a shown event's
  stack, what it offers and withholds with their reasons and words among it, so a message that
  changed only what a view under the top one shows differs in it, and whether a quit waits. The digest
  takes in the reasons of the conditions, the actions each view accepts, the quit among them,
  the turns, with the one each effect takes, the kinds of windows, the app's actions and the
  targets of the windows. The event's hash takes in every window. The hash of a refusal takes in
  the message and the reason, and not `detail`, the words the runtime gives it for the log
  (`Rejected.logged`), so a change of those words changes no check.

  The first line names the build the session was recorded on, `build`, where the project hands
  one in: a text its build gives it at compile time, such as the commit the app was made from
  (§6.5, `build` of the project). The library reads nothing of its process for it, and a project
  that hands in none writes a first line without it. The digest sees a change of the machine's
  names, types and tables, and not of the code that runs on them, its conditions, the app core
  and the runtime; the build names that code.

  ```json
  {"machine":"5e0c7d2a91f3b4e8","build":"69a82c9d","settings":{"dir":"/tmp/app"}}
  {"message":{"start":{}},"check":{"event":"…","effects":"…","sources":"…"}}
  {"message":{"post":{"run":1,"notification":{"tick":{"milliseconds":1767225600000}}}},"check":{…}}
  {"message":{"send":{"window":1,"action":"pick","payload":{"Pick":{"path":"a.txt"}},"revision":1}},"check":{…}}
  {"message":{"resolve":{"id":4,"step":1,"outcome":{…}}},"check":{…},"reopened":[{"Doc":{"path":"b.txt"}}]}
  ```

  A float without a JSON number is the string `"NaN"`, `"Infinity"` or `"-Infinity"`, and a
  check hashes every NaN as one. A text that is no UTF-8, as a file name may be, is an array of
  its bytes, as `std.json.Stringify` writes it, and reads back as the text. The settings of a
  project have a JSON both ways: a struct, a union or an enum that declares `jsonStringify` is
  written by it, so a project leaves out of its log a setting that must not be in a report, and
  a field left out reads as its default. One that declares `jsonParseFromValue` is read back by
  it, as `std.json` reads it: a type that `jsonStringify` writes in another shape than its
  fields declares it.
- **What a log holds of a value.** A struct, a union or an enum of the machine that declares
  `pub fn logged(x: T) T` is written as `logged(x)`
  (`uim.typed.logged`) wherever a value of it is in a message, in `reopened` and in the
  settings, and the check hashes `logged(x)` wherever one is in the event, the effects and the
  runs of sources. `logged` is a projection: `logged(logged(x))` is `logged(x)`. A replay reads
  `logged(x)` back as the value, so it takes the course of the session where nothing the app
  core decides, shows or asks for depends on more of `x` than `logged(x)` keeps, and its check
  differs at the first message where something does. `uim.Secret`, a text such as a password,
  keeps only whether it is empty: the empty text, or `"•"` for any other (§6.5, and
  [ui-machine-format.md, section 8](ui-machine-format.md#8-forms)). A value `jsonStringify` leaves
  out is still hashed whole. A machine with no such type writes the same lines and hashes.
- **Reading.** `MessageLog(M).Reader.init(gpa, text)` reads the first line: `machine`, the
  digest of the machine the log was recorded on, `build`, the build, null for a log that names
  none, and `settings`, the session's, null for a log
  of another machine, whose settings this one may not read. `reader.next()` reads a message at
  a time, with its check. A text cut off in a line reads up to the last whole one, and
  `reader.cutOff()` is what follows it. A line with a member it doesn't know is refused, and so
  is one without a member it needs: a result or a progress report without its step. A line of a
  refused message without its window reads as one with null, whose edit counts in the window
  in front.
- **Replay.** `reader.replaying(rt)` refuses a log of another machine with
  `error.OtherMachine`, before any message. Its `next()` hands the next message to the
  function that received it, takes the effects and the runs of sources it asked for, as a
  driver does, compares what it led to with the check of its line, and returns the message's
  place in the log, the message and its line, the event it led to, valid until the next
  message, and `differs`, the first part that differs, or null. It stops after the first that
  differs: every message after it is another course. A log of the same machine and another
  build replays as one of the same build does; the replay says nothing of the build, and a
  driver reads `reader.build` and says at the start and at a message that differs which build
  the log was recorded on and which replays it: a change between two builds may lead a message
  otherwise, and on the same build a message that differs is a fault. `rt` is fresh, on an app core made from
  the log's settings. The replay runs no effect, since the log holds how each ended, under the
  call ids and the steps the replay hands out again, and no source: the runtime turns the same
  runs on and off under the same ids, and the log holds what each posted, the time among it, so a replay
  words what the session worded. It hands the runtime the params a line's `reopened` holds,
  `rt.reopens_given`, for the message of that line, and the runtime gives each window the
  params of the session in place of asking `reopens`, so a replay needs no hook to agree.
  `reader.replay(rt)` replays the rest at once and returns the
  last message it replayed. A `failed` event holds a `Runtime(M).Failed`, beside the
  `Runtime(M).Rejected` of a `rejected` one.
- **Checked.** `test/message_log_test.zig` records sessions the simulator drives through a host
  with every kind of message, the session passing what its runtime tells it on to the log the
  core had as its recorder, reads each log back and replays it on a fresh core, every check holding,
  which records the same log again and reaches the same state and view, and whose hooks were
  handed the same values; it reads a log cut off in a line, refuses one of another machine
  before any message, and stops a replay at the message whose check differs, in each part. It
  reads the build of a first line that names one and replays its log as one that names none,
  and replays a log whose refusal is worded otherwise with every check holding. It
  replays a session of two windows whose edit no driver could read went to the one not in
  front, and reads the line of such an edit without its window.
  `test/host_test.zig` records a session a shell drives through the C functions, a line at a
  time, and `test/typed_test.zig` one through the C header, with its settings and a float
  without a JSON number. `test/time_test.zig` replays a log whose session worded a time a
  source posted, which words it again, and reads no line with a member beside its message.
  `test/reopen_with_spike_test.zig` replays sessions whose calls reopened their window with
  what they found, with params of its own and with those of a window elsewhere, on a core whose
  `reopens` answers otherwise and is never asked; `test/open_with_test.zig` so replays sessions
  whose calls in no window opened or brought forward the window they found and went on there.
  `test/secret_test.zig` records a session that
  types a password a letter at a time into a secret field and signs in with it: its log holds
  no two bytes of the password and replays with every check agreeing, and a core that words an
  error by the password's length replays otherwise at the first letter, in the event. An
  exploration of its machine, whose world types the password into the field, replays every
  round through its log with no violation; with the core that words by the length, it ends at
  the first round that typed the password, with a violation that holds the line of the edit,
  which holds `"•"`, that its round's turns run again to and its history replays to, and an
  exploration that replays no round finds nothing.

## 6. Threads, the core actor and the C ABI

### 6.1 The runtime is synchronous

The runtime has no async/await and needs none. Each call takes one message, updates the state and
returns at once; it never waits.

- **Waiting is data.** A call in flight is an entry in a table: the one blocking or detached
  call, and the concurrent calls by id. Each entry stores the call's request, the effect it waits
  for and its step, and what happens next: the `then` target, the params and the user action. A
  later `resolve(id, step, …)` looks the entry up, hands the app core's `step` the effect that
  ended, and carries on with the next effect or the end of the operation. An async design would keep the
  same thing in a suspended function, and chain the steps as code; here `step` says the sequence
  as data.
- **The runtime never starts work.** It hands out effects and the runs of sources it turned on
  and off; executors, runners and shells do the work.
- **No language support needed.** Nothing depends on async in the language, which suits Zig: it
  has no language-level async.

So a test can keep effects in flight while it sends actions, starts tasks, and reports progress
and results in any order, all through plain synchronous calls.

### 6.2 One core thread with a mailbox

The runtime and the app core aren't thread-safe. A single **core thread** owns them and handles
one message at a time from its **mailbox**:

- `send(window, action, payload)`, `edit(window, form, fields)`: Shells, on their UI threads, to
  the window the user acted in by its id, or to the app with none for an action of the app
- `resolve(id, step, outcome)`, `progress(id, step, data)` for shell effects: Shells, once a
  platform effect is done, and while it runs
- The outcome and the progress of a job: Core executors, on worker threads
- `post(run, kind, data)`, `post_task(run, task)`, `end_run(run, error)`: The run of a source,
  on a thread of its own: a file watcher, or an interval, every few minutes for `AutoSync`; or
  the shell, for a run of a source of its own, such as the app becoming active again
- `notify(kind, data)`, `start_task(window, name)`: A kind no source posts, and a task no source
  starts, in a window for a task of a kind and in none for one of the app
- `cancel(id)`: Shells (the user pressed Cancel); the core then tells the executor of the effect
  in flight

Messages are handled in arrival order. When results arrive in an awkward order, call ids
(§7.1) sort it out; no locks around the model are needed.

**Each message has a number.** The mailbox numbers each message as it queues it, under its lock:
1 for the first, one more for each after it, so the numbers are in the order the core thread
handles the messages, whichever thread sent each. A message of an executor, of a runner and of
the host itself is numbered as the shell's are; a query and the host's stop are not messages,
and take none. Each function that queues a message returns its number, `run.post` and
`run.start` among them, and each event names the message it answers (§6.3).

**Concurrency lives only in the executors.** File and network work runs on the threads of the
host's `Io`, or whatever IO mechanism the executors use, and posts its outcome back to the
mailbox. Work that must not overlap is ordered by the runtime: the calls that write one subject
run one at a time, and so do the effects of one turn (§7.1), so the executors hold no lock. A
call that only reads its subject runs beside them, so its executor takes no lock a writer needs.
Which runs of the sources are on is the runtime's, and running them the host's: a test reads
the runs from the runtime and posts for them itself.

### 6.3 Events are pushed to the shells

Many events don't answer a shell call. A background sync finishes, an upload reports progress, a
file watcher reports a change. So the core delivers events through a **callback** instead of
return values:

- **Where it runs.** The callback runs on the core thread. The event is the shell's until it
  releases it (§6.5), so the shell hands the event itself to its UI thread:
  `DispatchQueue.main.async` on macOS, `DispatcherQueue.TryEnqueue` in WinUI 3, `GLib.Idle.add`
  in GTK. The UI thread reads its C structs and releases it when it draws a newer one.
- **Dropping events.** `Shown` events are complete snapshots, of every open window and view, so
  a shell that falls behind may drop, and release, all but the newest: a window's `front` says
  which came to the front since it drew it, whichever events it dropped. It must not drop
  shell-effect requests.
- **Drawing the windows.** A shell makes each window an event lists that it doesn't have, draws
  each from its entry, and closes each it has that the event doesn't list. The user's close of a
  window is the action that closes sent to it: the shell keeps the window until it leaves an
  event. An item of the menu bar goes to the window in front, or with none open to the app.
- **Drawing an event.** A shell draws each open view from its entry, every time: a main view
  under a dialog, a popover or a menu shows what its entry says, and keeps no model of an
  earlier event.
- **Stale messages.** A shell acts on the last `Shown` it rendered, and the core may be ahead of
  it. Every window of a `Shown` carries a `revision` that changes whenever its view stack
  changes. The shell passes it back with the window's id with `app_send`, `app_edit` and
  `app_slice`. A message sent for an older view stack of its window, or to a window that closed,
  is refused, so a second click on a dialog's button can't confirm the dialog that opened in
  between. The shell drops the refusal without telling the user. New data in the same views
  doesn't change the revision, so progress reports never invalidate a click. An action of the
  app is checked against no revision (§6.5).
- **What an event answers.** Every event says which message it answers: its number, as the
  function that sent it returned it, which function sent it, who sent it (the shell, an
  executor or a runner) and what it was about, as a refusal names it: the action, the form, the
  kind, the task, the call or the run. A message leads to one event or none: none for a race the
  host drops, or a start of a task that can't start now; an action, an edit and a notification
  lead to one. An event that answers a later number tells a shell that a message before it was
  handled without one. What follows from a message is followed by its ids: the event of an action that
  begins a call holds the call in `running`, and the event that answers the `resolve` of that
  call, from an executor or the shell, says when it ended. A shell that draws may ignore it all:
  it draws each `shown` whole, and `revision` guards what the user acted on. A shell that waits
  for what its message led to, as a test does, waits for the event that answers the number it was
  returned, in Zig with a driver of the host (§6.4), and tells its own messages from a runner's
  or an executor's by the sender: the numbers alone would not tell a shell's run's `post` from a
  runner's, nor a shell's `resolve` from an executor's. The runtime numbers nothing: its
  functions return their event to their caller, so a journey, a replay and the simulator have
  the event of each message already.
- **No deadlocks.** Message calls (`app_send`, `app_edit`, …) only queue a message, so they are
  safe from anywhere, including inside the callback. Query calls like `app_slice` wait for the
  core thread, so they must be made from the UI thread, never from inside the callback. A
  message call returns the number of its message, not its event: a UI thread would otherwise
  wait for the core thread, and a callback that sends would wait for itself.

### 6.4 The host

`Host` (`src/host.zig`) is the core thread. It is built from a runtime, an `Io`, the routes of
the effects and of the sources, and four callbacks, and it has one function per message of
§6.2. A message of the user's names the window it was sent in, or none for the app:
`send(window, action, payload, revision)`, `edit(window, fields, revision)`,
`startTask(window, task)`, and the query `slice(arena, window, list, offset, limit, revision)`.
Its events are the runtime's, with every open window, the app's actions and the app's error,
whichever machine it runs: one that names no windows has its one window in each.

- **The mailbox** is an unbounded queue. A message call copies its data, queues it and returns;
  it never waits for the core thread.
- **Executors.** A route names the executor of an effect. For each effect a call asks for, the
  host makes a *job* with a copy of the effect's request and the call's subject, and runs the
  executor on a thread of the `Io`. The executor returns the outcome, and reports progress
  through the job's `Reporter`, which the host implements. A job carries the id of its call and
  its step, and what its executor returns and reports is handed to the runtime under them, so an
  executor names no number. An executor fails its effect with `job.fail(err, cause)`, where
  `err` is an `M.Error` or a case of `M.Failure`; `OpError.of(err, cause)` builds the failure,
  for the job of a host and that of the simulator alike. A job holds no host:
  `Host(M).TestJob(effect)` is a job of the effect `effect` for a test that runs an executor of
  it itself, records the progress it reports, and is cancelled with `cancel(executor)` as a
  host cancels a job.
- **An executor told to stop.** The job of a call that is cancelled, that a newer one
  replaced, that ended by a failure or that stops, its window closing or a quit waiting, is
  marked as cancelled, and its executor told, once; an effect asked for in a call marked as
  cancelling or stopping starts cancelled. `job.isCancelled()` turns true then, and stays: an
  executor that works in pieces reads it between them. An implementation may declare
  `cancel(job: *Job) void`, which the host calls once per job, from another thread while `run`
  runs, to wake what `run` waits on; it must not block. An executor that waits for a time waits
  with `job.sleep(duration)`, which a stop wakes with `error.Canceled`; `uim.host.wait`, the
  library's executor of an effect whose request is a `uim.Wait`, does no more, routed with
  `Executor.of(effect, uim.host.wait)`. Either way what stopping means is the
  executor's: it returns at once, or goes on to the end of what it does. What `run` returns
  ends the effect all the same, as the outcome of its step: `error.Canceled`, which an `Io`
  call returns where its task is cancelled, is the error `Cancelled`, the error of `job.fail`
  the error it was given, and any other error `Internal`. At `destroy` the host marks every
  job that runs as cancelled and calls each `cancel`, then cancels the tasks of its `Io` that
  run the executors, so an executor blocked in an `Io` call returns `error.Canceled`, and
  waits for each to return; what they return reaches no one.
- **Shell effects.** An effect without a route goes to the effect callback, with its step. The
  shell reports its outcome with `resolve`, and its progress with `progress`, under the id of the
  call and that step. A
  shell's progress takes the way an executor's does, so it reaches the app core's `onProgress`
  and the call's entry in `running` alike. The host tells the shell to stop an effect of its own
  where it tells an executor's job to stop, through the stop callback, with the id of the call
  and the step: at a cancel of its call; in a call marked as cancelling, when the effect is handed
  and then told at once; once its call is no longer in flight, replaced or ended by a failure;
  once its call stops, its window closing or a quit waiting, and then for each effect the call
  asks for after, marked (`Request.stopping`), as it is handed and then told at once; and at
  `destroy`. Each effect is told at most once, before the event of the message that led to it.
  The host keeps the shell's effects that are out, by call and step, beside its jobs; one leaves
  when its outcome is handled, or once it was told to stop and the runtime no longer waits for
  it. What stopping means is the shell's, as it is an executor's: it
  ends the effect now, such as closing a picker, or lets it run to its end; while the core lives
  it still resolves the effect, with `Cancelled` where it stopped it, and the host and the runtime
  take that outcome as an executor's. A stop may cross an outcome already sent, and the shell
  passes over a stop of an effect it resolved. A shell that passes no stop callback hears of no
  stop.
- **Sources.** A route names the runner of a source: `Host(M).sourceRoute(source, &impl)`, one
  route a source at most (`error.SourceRoutedTwice`). The
  host runs a source as it runs an effect: for each run the runtime turns on, it makes a `Run`
  with a copy of the run's request and runs the runner on a thread of its own, from on to off.
  What runs it posts with what it is handed, `run.post(kind, data)` and `run.start(task)`, as a
  message of the run; reads `run.isOff()`; waits with `run.sleep(duration)`, which ends early
  once the run is off and counts the time by the clock that goes on while the computer sleeps
  (`Io.Clock.boot`), so an interval that spans a sleep of the computer is not late by it; and
  ends the run with an error with `run.fail(err, cause)`. When the runtime turns a run off, the
  host sets it off and tells the runner (`off`), which wakes what it waits for; a runner that
  returns while its run is on has ended it by itself, and the host tells the runtime with
  `end_run`, with the error it returned. A task a run starts that can't start now doesn't,
  without an event, and a message of a run that is off is an ordinary race, dropped without one.
  `run.start(task)` returns the number of its message, as `run.post` does, 0 once the run is
  off, when nothing is sent; whether the start was taken, marked a call that runs, or was
  refused is the core's, and a runner that reports each change once relies on a task that runs
  once more, not on starting again.
- **Intervals.** `uim.host.every` is the library's runner of a source whose request is an
  interval, `uim.Every`: each time the interval has passed, a run posts the one kind its source
  posts, or starts the one task its source starts; with `at_once`, it does so also as it is
  turned on. A kind that carries a `uim.Instant` carries the time: the run reads the real clock
  of the host's `Io` as it posts. The host reads no clock but there, and the runtime none: the
  host is where the IO is. Any other kind carries nothing. A route of a source that posts a
  kind that carries anything else, or posts or starts anything else, doesn't compile. The app
  core's `sources` gives the interval, so it says how long it is and whether it posts at once.
  A test of a host that needs a time of its own routes the source to a runner of its own, which
  posts that time.
- **Shell runs.** A run of a source without a route goes to the run callback, on and off. The
  shell posts for it with `post` and `post_task`, and tells of one that ended by itself with
  `end_run`, under the run's id; one of a run a runner runs is refused as `not_available`. The
  shell stops a run when it is told it is off and at no other time: every run it is told is on,
  it is told once is off, by a message, at a quit or a failure, or at `destroy`, unless it ended
  by itself.
- **Events.** Each message ends in at most one event for the callback: `shown`, `rejected`,
  `finished` or `failed`, handed to `onEvent`, and to the drivers, with the `Answers` of its message: its number, the
  runtime's `Message` that names its function and its id, and its `Sender`. A job's progress is
  a `progress` of its executor and its outcome a `resolve`, what a runner's run posts a `post` or
  a `post_task` of the runner, and a runner that returned an `end_run` of it. While a window, or
  the app, waits for a blocking call, the event is a `shown` whose `running` holds that call with
  its window, none for the app's, and its mode, blocking; a window that waits before its first
  view is listed with no view, and a start that waits in no window lists none.
- **Stillness.** `waitUntil(quiet, timeout)` waits until the host is still, for at most the
  timeout. It is *settled* once its core thread has handled every message queued, the event of
  each delivered, and waits for the next with none queued: what comes next comes from a job, a
  run or the shell. It is *idle* once it is settled and none of the work of its own threads is
  out: no job runs or has its outcome on the way, and no runner of a run turned off is yet to
  return. A run that is on is not work the host waits for, nor is a shell's effect: a source
  posts when its world or its time says, as the user acts, and an interval that is not due
  keeps no host busy. Stillness is a moment: what a job, a run or the shell sends after it
  makes the host busy again, and a message queued before the call is waited for. A test that
  holds its jobs waits until the host settled to check that nothing happened meanwhile, and one
  that lets them run until it is idle; neither pauses for a fixed time, which tests less under
  load. It returns `error.WouldDeadlock` inside a callback, where the core thread would wait for
  itself, and is not on the C ABI: a shell knows what is in flight from `running`. Where
  nobody waits, it costs the core thread one atomic load each time it begins to wait.
- **Drivers.** A thread that sends a message and waits for what it led to, as a shell in a
  terminal does, or a tool that runs a script against the app, drives the host with a
  `Driver`, made with `host.driver(timeout)` and destroyed before the host; `destroy` waits for
  the core thread to take what a wait that ended left in its mailbox. The event callback is
  optional, and a driver hears of every event beside it, which stays as it is.
  A driver has each message function of the host: `driver.send(window, action, payload,
  revision)` queues the message as `host.send` does, and returns the event of the message itself
  instead of its number: a `rejected` one with its reason where it was refused, and none where
  the host handled it with none, as a race it drops. The message is queued under the lock of the drivers, so the
  core thread hands the driver its event however soon it handles it, and no count of answers
  is kept by the shell. An action that begins a call is answered at once, with the call in
  `running`; what the call then leads to comes in the event of the message that ends it.
  `driver.waitForEnd(id)` waits until that call is no longer in flight, and
  `driver.waitUntil(quiet)` until the host is still; each returns the newest *picture*, the
  latest event that is not a refusal, if no wait of the driver returned it yet, so a picture is
  handed once. The driver keeps a copy of the newest picture as each event comes, so one that
  came between two waits is not lost; the core thread answers `waitForEnd` in the order of its
  mailbox, so a call that ended before has ended at once. A driver is used by one thread at a
  time, and what a wait returns lives until its next wait. Each wait waits for at most the
  driver's timeout, ends with `error.Canceled` where its task is cancelled, the message being
  handled all the same, and returns `error.WouldDeadlock` inside a callback; on the thread of an
  executor, its own job keeps the host from being idle and its call from ending. A host without
  a driver pays one atomic load per event. The C ABI has no driver: a C shell is driven by the
  events of its platform, and one that waits counts the answers itself (getting-started.md,
  section 6).
- **Closing and quitting.** While the app decides to quit, the host tells no job to stop. At a
  close or a quit that waits, and after every message while it
  waits, the host tells every job of a call that stops to stop, and each job a stopping call
  asks for after starts cancelled; the executor ends at once or goes on to its end. It tells the
  shell to stop each effect of its own of such a call, before the event. It hands the runtime
  each report, which `step` hears, and the shell a `shown` as each call ends while others run:
  with `quit` `waiting` and then `finished` after the last at a quit (§2), without the window once its
  last call ended at a close. The shell destroys the host after `finished`.
- **Data.** A message carries its data as values of the machine's Zig types. The host copies
  them when the message is queued. The C ABI builds them from C structs in the message's own
  memory (§6.5), so the runtime and the app core only see Zig values.
- **Wrong calls.** The runtime refuses a message with a `rejected` event, and the host passes
  that on as it is: a message before `start` (the C ABI drops it before it is queued), a second
  `start`, cancelling an operation that
  isn't cancellable, a call id the runtime never handed out, a step its call has not reached. A
  message the C ABI can't read
  is `rejected` as `unreadable`, and a shell's `resolve` or `progress` of the step of a call
  whose effect an executor runs as `not_available`: the host tells a shell's message from what
  an executor reports through its job; one of another step of that call is judged as below. A
  result, a progress report or a cancel for a call that is no longer in flight is an ordinary
  race, and dropped without an event; the outcome of the effect of a replaced call is passed on,
  since it ends that call's hold on its subject. A result or a progress report of a step the
  call has left is that race too: the runtime refuses it as `stale`, and the host drops the
  refusal without an event.
- **Out of memory.** The host and the runtime abort: an app with a UI can't go on without its
  core. No message and no hook of the app core returns `OutOfMemory`; a hook allocates with
  `uim.must`.
- **Shutting down.** Destroying the host handles the messages queued so far; then the core
  thread tells the shell to stop each effect of its own not told yet, an effect handed during
  `destroy` among them, through the stop callback, and then passes every run the runtime holds
  as on as turned off, the way a message turns runs off: a runner's is set off and its runner
  told, and a shell's goes to the run callback, a run a message handled during `destroy` turned
  on among them. A stop and an off at `destroy` come after the event of the last message, answer
  no message and lead to no event; the log holds nothing of them, and the runtime is not told,
  as it is destroyed right after. A message a shell sends then is dropped, as is everything
  queued after the host's stop. The host then tells every executor to stop and waits for the
  executors and the runners; no callback runs after `destroy` returns, and by then every effect
  whose outcome the host did not handle has been told to stop.

### 6.5 C ABI

The functions are `abi.Abi(Project)` (`src/abi.zig`), generic over the project's app core, the
routes of its effects (`routes(p)`) and those of its sources (`sourceRoutes(p)`).
`abi.exportAll(Project, "app")` exports them under a prefix, here `app`. `Project` is a type of
the project's, which declares, with `M` its compiled machine:

- `pub const machine = M`
- `pub fn create(gpa: Allocator, io: std.Io, settings: M.Settings) !*Project`: the project of a
  core, made when the shell calls `app_create`, on the core's allocator and `Io`, with the
  settings the shell passed, valid during the call. `error.OutOfMemory` is the failure
  `_MEMORY`, and any other error `_PROJECT` with its name
- `pub fn destroy(p: *Project) void`, called at `app_destroy` once the host and the runtime are destroyed, and
  where `app_create` fails after `create`
- `pub fn app(p: *Project) uim.Runtime(M).App`: its app core, `App.of(&core)`, asked once
- and, where it has them, `pub fn routes(p: *Project) []const uim.Host(M).Route`, the executors
  of the effects, and `pub fn sourceRoutes(p: *Project) []const uim.Host(M).SourceRoute`, the
  runners of the sources, each asked once and living as long as `p`: an effect or a source
  without a route is the shell's, so a project without either has the shell run every effect or
  every run
- and, where it has one, `pub fn allocator() Allocator`, which takes no project: the allocator
  of the core, of everything the C ABI allocates and of `create`'s `gpa`;
  `std.heap.smp_allocator` without it
- and, where it has one, `pub const build: []const u8` (or `?[]const u8`), a text the project's
  build hands in at compile time, such as the commit the app was made from, which the first line
  of a log names (§5.2); without it, or null, a log names no build

The machine
is compiled into the core, so the shell doesn't pass it. The shell passes the settings the
machine names (`Machine.settings`) to `app_create`, and the callbacks to `app_start`, so their
context can be the object that owns the core. The core reads nothing of the process it runs in
and is handed no environment: what a project uses of the shell's environment is a field of its
settings, which the shell fills, and the project's `create` gets the settings. The core's `Io`
holds no environment on any platform, so a child process started through it gets only the
`environ_map` the project passes, and a project names its program by a path.
Where `app_create` makes no core it returns `NULL` and writes why to an `app_create_failure` of
the shell's, where the shell passes one: a kind, which the shell words for a person as the
platform shows an app that can't start, and a sentence for its log. The Zig API answers with its
errors: `Host.create` and the project's `create` keep theirs, and the C `create` makes each a
kind: an unreadable setting with what the reader says of it, no memory, no thread, the project's
error by its name, and the effect or source that `Options.twice` names.
Every message function, `app_start` among them, returns the number of its message (§6.2), a
`uint64_t`. Until `app_start` every message function returns 0, a number no message gets, at
once and queues nothing: a message sent before it is dropped, and no event answers it. A message
the core can't read is queued as refused, with a number of its own. The functions carry no time: the
time comes from a source routed to `uim.host.every` (§2, §6.4).

The shells get the ABI as one C header, which `uim-gen --prefix=app` writes from the machine
and its Zig types at build time. A project's build calls `addMachineHeader` with the machine's
file and the modules it imports beside `uim`, a module of the build's options among them, which
the generator compiles for the host.
Each struct, field, enum, case and word of a case the header declares carries the doc comment
of its Zig source as a C comment: Zig can't read a doc comment at compile time, so `uim-gen`
reads the files of the machine's folder and of the library's `src/` that its types are
declared in, parsed with `std.zig.Ast` (`uim.docs`), and finds each comment by the name
`@typeName` gives what it documents: the path of its file below the folder of its module's
root, with dots, then the declarations it is in, `types.Area.help` for `help` of `Area` in
`types.zig` (`test/type_names_spike_test.zig` holds that naming). `*/`, `/*` and `??` in a
comment are broken by a space. The files it read are dependencies of the step, so a change
of a comment alone writes the header again; a type a function makes has no comment.
`uim.header.write` writes the header without them, `writeDocumented` with them.
The header declares the functions, the event structs, an id type for
every kind of id, a struct for every type a value of the ABI uses, and typed `static inline`
functions for the machine at hand. These are its parts that are the same for every machine:

```c
typedef enum app_sender { APP_SENDER_SHELL = 0, APP_SENDER_EXECUTOR = 1, APP_SENDER_RUNNER = 2 } app_sender;

// The message an event answers: `number` as the function that sent it returned it, `message`
// an APP_MESSAGE_ constant, which function sent it, and `id` what it was about: an action, a
// form, a notification kind, a task, a call (an executor's among them) or a run (a runner's
// among them). `has_id` is 0 for a start, and for an id the machine doesn't have.
typedef struct app_answers {
    uint64_t number;
    app_message message;
    app_sender sender;
    uint8_t has_id;
    uint64_t id;
} app_answers;

typedef struct app_event {
    app_event_type type;           // APP_EVENT_SHOWN | _REJECTED | _FINISHED | _FAILED
    app_answers answers;           // the message it answers
    const app_shown *shown;        // the one that `type` names is set, the others are NULL;
    const app_rejected *rejected;  // APP_EVENT_FINISHED sets none
    const app_failed *failed;
} app_event;

// An action of an open view withheld for a reason of its condition: `why` is the reason in the
// app's words, the help of the disabled control. A shell compares `reason_id` with nothing.
typedef struct app_withheld {
    app_action_id action_id;
    app_reason_id reason_id;
    const char *why;
} app_withheld;

// An open view: app_model_<View> reads `view_model` as its struct, app_view_params_<View>
// `params`. A shell draws its controls from it, whatever covers it.
typedef struct app_open_view {
    app_view_id view_id;           // which view
    app_kind kind;                 // APP_KIND_MAIN, _DIALOG, _FOLDOUT, _POPOVER, _MENU
    const void *params;
    const void *view_model;
    const app_action_id *actions;  // what its view offers now, by its own rules: its own, the
    size_t actions_len;            // global ones and the app's
    const app_withheld *withheld;  // its actions withheld for a reason, none of them offered
    size_t withheld_len;
    const app_form *form;          // the form of its view, or NULL
    app_covered covered;           // APP_COVERED_NONE on top, _TRANSIENT under foldouts, popovers
                                   // and menus alone, whose actions a send takes, _DIALOG
} app_open_view;

// A window by the id the core gave it as it opened, never given again; 0 is no window: the app.
typedef uint64_t app_window_id;

// An open window: app_window_params_<Kind> reads `params`.
typedef struct app_window {
    app_window_id id;              // what a message to the window names
    app_window_kind_id kind;       // APP_WINDOW_<Kind>
    const void *params;
    const app_open_view *stack;    // an entry for each open view, the top one last; empty while a
    size_t stack_len;              // blocking call of the window's own runs before its first view.
                                   // app_top gives the top one; app_shown_<View> reads a view model
                                   // and app_params_<View> params wherever the view is in the stack
    const app_error_info *error;   // {error_id, cause} of the error that led to the top view, or NULL
                                   // where none did or its route was quiet
    const app_action_id *actions;  // what a send to it takes now: what the top view offers, and
    size_t actions_len;            // what a view only transient views cover offers where the top
                                   // view takes no action of the name; with no view, the one that
                                   // closes and the app's
    uint64_t revision;             // passed back with each message to the window
    uint64_t front;                // the windows opened or brought to the front up to its last time
    uint8_t closing;               // 1 while a close waits for its calls: it offers the quit alone
} app_window;

typedef struct app_shown {
    const app_window *windows;     // every open window, in the order they opened; none is a normal
    size_t windows_len;            // state. app_find_window finds one by its id
    const app_action_id *app_actions;  // the app's actions offered with no window
    size_t app_actions_len;
    const app_error_info *error;   // the app's error that no window shows, or NULL
    const void *error_model;       // its model, which app_app_error_model reads, or NULL
    const app_running *running;    // {id, window, op, has_task, task, has_effect, effect, mode,
                                   // cancellable, cancelling, doing, has_progress, progress,
                                   // has_asking, asking} each, a call in flight, the window it was
                                   // made in (0 for none), the effect it waits for, its latest
                                   // progress and the view it asks the person with; app_blocking
                                   // finds the one a window, or the app, waits for
    size_t running_len;
    app_quit quit;                 // APP_QUIT_DECIDING while the call a quit runs first runs,
                                   // APP_QUIT_WAITING while a quit waits for the calls of
                                   // `running` to end: draw that as a blocking call, with nothing
                                   // to cancel (§2)
    uint32_t withdrawn;            // the quits withdrawn: a quit the platform waits for is
                                   // answered no where it grew since, yes at APP_EVENT_FINISHED
} app_shown;

// The form of an open view: app_form_<Form> reads `fields` as its struct; `errors` and `hints`
// hold one text per field, NULL for none, which app_<Form>_error and app_<Form>_hint read. A
// field that is not valid with nothing to show yet has no error; `valid` is 0 all the same.
typedef struct app_form {
    app_form_id form_id;
    uint8_t valid;
    uint64_t edits;                // the edits of this form the core received, refused ones too
    uint64_t refused;              // the submits of this form it refused, as it was not valid
    const void *fields;
    const char *const *errors;
    const char *const *hints;
    size_t fields_len;
} app_form;

// The message refused is the one the event answers. `reason` is an APP_REJECTED_ constant,
// which a shell compares; `detail` says more, for logs.
typedef struct app_rejected { app_rejected_reason reason; const char *detail; } app_rejected;
typedef struct app_failed { app_failed_reason reason; const char *cause; } app_failed;

// A shell effect to run, the step `step` of the call `request_id`, 1 for the first effect the
// call asks for: its outcome and its progress name both. app_effect_<Effect> reads `payload`
// as its struct. The next step of the call, if any, comes as an effect of its own.
typedef struct app_effect {
    uint64_t request_id;
    app_window_id window;          // the window its call was made in, 0 for none
    uint32_t step;
    app_effect_id effect_id;
    const void *payload;
    const void *subject;           // what the call acts on; app_effect_subject reads it
} app_effect;

// The outcome of a shell effect.
typedef struct app_op_error {
    app_error_id error_id;         // selects the error route, says what `data` points to
    const char *cause;             // NULL is the empty string
    const void *data;              // not read for an error without data
} app_op_error;
typedef struct app_outcome {
    const app_op_error *error;     // NULL if the effect succeeded
    const void *result;            // if `error` is NULL
} app_outcome;

// A range of a long list, from app_slice: `items_len` items of the list `list`, one after
// another; app_items_<list> reads them.
typedef struct app_range { app_list_id list; const void *items; size_t items_len; } app_range;

// A run of a source of the shell's, one without a route, turned on (`on` 1) or off (0):
// app_run_<Source> reads `request` as its struct. Its messages name `run_id`.
typedef struct app_run {
    uint64_t run_id;
    app_window_id window;          // the window it is on in, 0 for a source of the app
    app_source_id source_id;
    uint8_t on;
    const void *request;
} app_run;

typedef void (*app_event_fn)(void *ctx, const app_event *event);
// The core tells the shell through on_effect_stop when the effect is to stop.
typedef void (*app_effect_fn)(void *ctx, const app_effect *effect);
// Tells the shell to stop the shell effect at `step` of the call `request_id`: its call was
// cancelled, or was replaced, or the session failed; its call stops, its window closing or the app
// quitting, and then also as each effect it asks for after is handed out; or app_destroy runs.
// Once for an effect, unless its outcome reached the core first; a stop of an effect the shell
// has resolved is passed over. What stopping means is the shell's: it ends the effect now or lets
// it run to its end. While the core lives the shell still resolves it: with Cancelled where it
// stopped it, else with its outcome. One in app_destroy comes after the last event, and what the
// shell sends then is dropped.
typedef void (*app_effect_stop_fn)(void *ctx, uint64_t request_id, uint32_t step);
// A run turned on is turned off once, by the time app_destroy returns, unless the shell ended it
// with app_end_run. One turned off in app_destroy comes after the last event; a message sent for
// it then is dropped.
typedef void (*app_run_fn)(void *ctx, const app_run *run);
// A line of the log (§5.2): `len` bytes of JSON without the newline that ends it in a log, and a
// zero byte after them. The core's, for the call.
typedef void (*app_line_fn)(void *ctx, const char *line, size_t len);

// Why app_create made no core, in the shell's memory, which holds nothing to release: the
// settings are NULL or can't be read, there was no memory, the core's thread could not be
// started, the project's create failed, or the project routes an effect or a source twice.
typedef enum app_create_failure_kind {
    APP_CREATE_FAILURE_SETTINGS = 0, APP_CREATE_FAILURE_MEMORY = 1, APP_CREATE_FAILURE_THREADS = 2,
    APP_CREATE_FAILURE_PROJECT = 3, APP_CREATE_FAILURE_ROUTES = 4
} app_create_failure_kind;
typedef struct app_create_failure {
    app_create_failure_kind kind;  // what a shell words for a person
    char text[256];                // a sentence for a log, ending with a zero, cut where a character begins
} app_create_failure;

// `settings` is the struct of the machine's settings type, app_settings whatever it is called
// in Zig, or `const void *` and NULL for a machine without one; the core copies it. NULL if it
// fails, or the settings are NULL or can't be read: then `why`, where it is not NULL, says why.
app_core *app_create(const app_settings *settings, app_create_failure *why);
// Handles the messages queued so far, then tells the shell to stop each effect of its own whose
// outcome it has not handled, through on_effect_stop, and turns off every run of the shell's that
// is on, through on_run, both on the core thread; stops every thread and frees the core. No
// callback runs after it returns, and no function but the release ones may be called with the
// core then. Not from inside a callback.
void      app_destroy(app_core *);
// Begins the session with the callbacks; `on_effect`, `on_effect_stop` and `on_run` may be NULL.
// The number of its message, as for the messages below.
uint64_t  app_start(app_core *, app_event_fn on_event, app_effect_fn on_effect,
                    app_effect_stop_fn on_effect_stop, app_run_fn on_run, void *ctx);

// Messages: queued for the core thread; they return immediately, with the number of the message,
// which `answers` of the event that answers it holds. Outcomes arrive via on_event.
// Before app_start each returns 0 at once and queues nothing: the message is dropped.
// `window` is the window the user acted in, 0 for an action of the app sent with no window;
// `revision` is that window's in the shown event the user acted on, which an action of the app is
// not checked against; a stale message, and one to a window that closed, is refused (§6.3).
// `action` says what `payload` points to: an action has one payload type.
uint64_t app_send  (app_core *, app_window_id window, uint64_t revision, app_action_id action,
                    const void *payload);
uint64_t app_edit  (app_core *, app_window_id window, uint64_t revision, app_form_id form,
                    const void *fields);
// An edit whose fields the core can't read is refused as `unreadable`, and counts in the `edits`
// of the form of `window`, where it is open, so the shell's count of that window agrees.
// A shell effect names its call and its step, as app_effect holds them; one of a step the call
// has left is dropped, as one of a call that ended is.
// Progress of a shell effect; `effect_id` is the one of the effect and says what `data` points to:
// its progress type.
uint64_t app_progress(app_core *, uint64_t request_id, uint32_t step, app_effect_id effect_id,
                      const void *data);
// `effect_id` is the one of the effect; it says what `outcome->result` points to.
uint64_t app_resolve(app_core *, uint64_t request_id, uint32_t step, app_effect_id effect_id,
                     const app_outcome *outcome);
// Fails a shell effect with an error without data; `cause` may be NULL. Its message is a resolve.
uint64_t app_fail(app_core *, uint64_t request_id, uint32_t step, app_error_id error_id, const char *cause);
uint64_t app_cancel(app_core *, uint64_t request_id);  // of the call, whatever step it is at
uint64_t app_notify(app_core *, app_notification_id kind, const void *data);  // a kind no source posts
// What the shell's run `run_id` posts: a kind or a task its source names; one of a run that is
// off is dropped. And that it ended by itself, with an error or NULL.
uint64_t app_post(app_core *, uint64_t run_id, app_notification_id kind, const void *data);
uint64_t app_post_task(app_core *, uint64_t run_id, app_task_id task);
uint64_t app_end_run(app_core *, uint64_t run_id, const app_op_error *error);

// Queries: answered by the core thread from memory (never IO). Call from the UI thread, not from a callback.
app_range *app_slice(app_core *, app_window_id window,      // a range of a long list of the open
                     uint64_t revision, app_list_id list,   // view of the window nearest its top
                     uint32_t offset, uint32_t limit);      // that has it at `revision`; NULL if the
                                                            // window is not open, the revision is
                                                            // stale or no open view has the list

// Recording, for a bug report (§5.2). Before app_start, from the thread that calls it;
// after it, and a second time, it is ignored. `on_line` is called on the core thread with
// each line of the log: the first, which names the machine and the project's build and holds
// the settings, with the message of app_start, and each one after as its message is done,
// before its event.
void app_record(app_core *, app_line_fn on_line, void *ctx);

// What the shell gives back, from any thread, also after app_destroy. What each points to
// lives as long as it does.
void app_release_event(const app_event *);
void app_release_effect(const app_effect *);
void app_release_run(const app_run *);
void app_release_range(const app_range *);
```

And these come from the machine, here for a kind of window `Notebook` whose params are a
`NotebookRef`, a view `NoteContextMenu` whose params are a `NoteId`
and whose view model is a `Menu`, an action `notes.item.select` with the same payload, an
effect `Clipboard.Copy` whose `request` is a `ClipboardText`, without a `result`, an error
`Sync.Conflict` whose data is a `NoteId`, a list `notes` of `NotesView` of `NoteInfo`s, the
notification kind `watcher` with a `NotebookStatus`, which no source posts, the source
`Notebook.Watch` with a `Notebook` as its request, which posts the kind `changed`, the source
`Sync.Due` with an interval, which starts the task `AutoSync`, and the form `RenameNote` with
`RenameFields`:

```c
typedef enum app_window_kind_id {
    APP_WINDOW_Notebook = 0,         /* params: app_NotebookRef */
    APP_WINDOW_Settings = 1,         /* params: NULL */
} app_window_kind_id;                /* a machine that names no windows has APP_WINDOW_main */
typedef enum app_view_id {
    APP_VIEW_NotesView = 0,          /* params: NULL; view model: app_NotesModel */
    APP_VIEW_NoteContextMenu = 1,    /* params: app_NoteId; view model: app_Menu */
    …
} app_view_id;
/* So for app_op_id (APP_OP_Op_Copy, …), app_effect_id (APP_EFFECT_Clipboard_Copy, …),
 * app_error_id (APP_ERROR_Sync_Conflict, …), app_action_id (APP_ACTION_notes_item_select, …),
 * app_form_id, app_notification_id, app_list_id, app_task_id, app_source_id
 * (APP_SOURCE_Notebook_Watch, …) and app_reason_id, a value for each reason of each condition
 * (APP_REASON_canSync_signedOut, …). A kind without ids is a uint32_t. */
typedef enum app_RenameNote_field {   /* the fields of the form, in the order of its type */
    APP_RenameNote_title = 0, …
} app_RenameNote_field;

typedef struct app_NoteId app_NoteId;
struct app_NoteId { const char *id; };
…

/* Of a window: its params, NULL for a window of another kind */
static inline const app_NotebookRef *app_window_params_Notebook(const app_window *window);
/* Of a window, wherever the view is in its stack: NULL if it is not open */
static inline const app_Menu *app_shown_NoteContextMenu(const app_window *window);
static inline const app_Menu *app_shown_as_Menu(const app_window *window);  /* the one nearest the top */
static inline const app_NoteId *app_params_NoteContextMenu(const app_window *window);
/* Of one open view: NULL for another view */
static inline const app_Menu *app_model_NoteContextMenu(const app_open_view *open);
static inline const app_Menu *app_model_as_Menu(const app_open_view *open);  /* NULL for another model */
static inline const app_NoteId *app_view_params_NoteContextMenu(const app_open_view *open);
/* Of a shown event: the model of the app's error, NULL where there is none */
static inline const app_AppErrorModel *app_app_error_model(const app_shown *shown);
static inline const app_RenameFields *app_form_RenameNote(const app_window *window);
static inline const app_ClipboardText *app_effect_Clipboard_Copy(const app_effect *effect);
static inline const app_Percent *app_progress_Notes_Download(const app_running *running);  /* NULL for another effect */
static inline const app_Percent *app_progress_as_Percent(const app_running *running);  /* NULL for another type */
static inline const app_NoteInfo *app_items_notes(const app_range *range);
static inline uint64_t app_send_notes_item_select(app_core *, app_window_id window, uint64_t revision,
                                                  const app_NoteId *payload);
static inline uint64_t app_edit_RenameNote_title(app_core *, app_window_id window, uint64_t revision,
                                                 const char *value);
static inline const char *app_RenameNote_error(const app_form *form, app_RenameNote_field field);
static inline const char *app_RenameNote_hint(const app_form *form, app_RenameNote_field field);
static inline const char *app_RenameNote_label(app_RenameNote_field field);  /* NULL for a value that is no field */
static inline const char *app_RenameNote_placeholder(app_RenameNote_field field);  /* and one per other word */
static inline uint64_t app_report_Notes_Download(app_core *, uint64_t request_id, uint32_t step,
                                                 const app_Percent *data);
static inline uint64_t app_resolve_Clipboard_Copy(app_core *, uint64_t request_id, uint32_t step);  /* no result */
static inline uint64_t app_notify_watcher(app_core *, const app_NotebookStatus *data);
static inline const app_Notebook *app_run_Notebook_Watch(const app_run *run);  /* NULL for another source */
static inline uint64_t app_post_changed(app_core *, uint64_t run_id, const app_Notebook *data);
static inline uint64_t app_post_task_AutoSync(app_core *, uint64_t run_id);
static inline const char *app_view_name(app_view_id id);   /* and one per kind of id, for logging */
static inline const char *app_rejected_reason_name(app_rejected_reason id);  /* NULL for no reason */
static inline const app_window *app_find_window(const app_event *event, app_window_id id);  /* or NULL */
/* The call the window, or the app for 0, waits for: NULL if nothing blocks */
static inline const app_running *app_blocking(const app_event *event, app_window_id window);
static inline const app_open_view *app_top(const app_window *window);  /* the last entry of its stack */
static inline const app_open_view *app_find_view(const app_window *window, app_view_id view);  /* or NULL */
#define APP_TEXT_trash "Trash"                                   /* one per text of the machine */
static inline const char *app_SortOrder_text(app_SortOrder value);  /* NULL for a value that is no case */
static inline const char *app_SortOrder_help(app_SortOrder value);  /* and one per other word of the enum */
```

- **Layout.** A string is UTF-8 and ends with a zero byte. An array is a pointer `x` and a count
  `x_len`; the pointer must not be read when the count is 0. What can be absent is a `NULL`
  pointer. An enum and an id are C enums, as wide as a `uint32_t`; a flag is a `uint8_t` that
  is 0 or 1.
- **Events** are an `app_event`: `shown`, `rejected`, `finished` or `failed`, each with the
  `app_answers` of the message it answers (§6.3). A shell that draws reads none of it; a shell
  that waits for what one of its messages led to, such as a refusal, reads the event whose
  `answers.number` is the number it was returned, and passes over one whose `sender` is a
  runner's or an executor's where it waits for its own.
- **Why a message was refused** is the `reason` of `app_rejected`, an `app_rejected_reason`
  with an `APP_REJECTED_` constant per reason: `NOT_RUNNING`, `ALREADY_STARTED`, `STALE`, `BUSY`,
  `NO_SUCH_ACTION`, `NOT_AVAILABLE`, `WRONG_PAYLOAD`, `NO_FORM`, `UNKNOWN_REQUEST`,
  `NOT_CANCELLABLE`, `ALREADY_RUNNING`, `UNREADABLE`, `RUN_OFF` and `WRONG_SOURCE`. A message is
  `STALE` when it was sent for an older revision, or reports for a step its call has left; the
  host drops the second without an event, as it drops a `RUN_OFF` one. A shell drops a `STALE`
  one without a word, and treats the others as it sees fit; most are its own bugs, a step its
  call has not reached (`UNKNOWN_REQUEST`) among them. The `detail` beside it is
  text for logs. A submit whose form is not valid is answered with a shown event, whose form
  counts it in `refused`.
- **Values with a type.** Every value that crosses has a type in the machine: the
  params of a kind of window, the
  params and the view model of a view, the fields of its form, the items of its lists, the
  payload of an action, the payload of an effect (the effect's `request`), the subject of its
  call, its result and the data of its latest progress report, the data of an error whose name
  the machine's `error_data` declares, the data of a notification, the request of a run of a
  source, the model of the app's error and the settings `app_create` takes. The request of an
  operation stays
  in the core. In the structs of the ABI each is a `const void *`:
  - a struct, if the type is a struct with fields
  - a `uint32_t`, the index of the case, if the type is an enum
  - the struct of a union, if the type is a tagged union
  - a `const char *`, if the type is a string, and the number, if it is a number or a `bool`, as
    the items of a list, the request, the result and the progress of an effect, the subject,
    the data of an error and of a notification, and the request of a run of a source may be
  - `NULL` without a type, or for a struct without fields, since there is nothing to pass

  A shell doesn't cast one by an id. The header's typed functions read each as its struct, a
  string as a `const char *const *` and a number as a pointer to it, or
  `NULL` for a value of another kind of window, view, form, effect, list or source:
  `app_window_params_<Kind>`, `app_shown_<View>`,
  `app_shown_as_<Type>`, `app_params_<View>`, `app_model_<View>`, `app_model_as_<Type>`,
  `app_view_params_<View>`, `app_form_<Form>`, `app_effect_<Effect>`,
  `app_effect_subject`, `app_progress_<Effect>`, `app_progress_as_<Type>`,
  `app_items_<list>`, `app_run_<Source>`, the request of a run, and `app_app_error_model`.
- **The windows.** The `windows` of a shown event are every open window, in the order they
  opened, each an `app_window` with its id, its kind, its params, its stack of views, the error
  of its top view, the actions a send to it takes, its `revision`, its `front` and whether it is
  `closing`.
  `app_find_window(event, id)` finds one by its id, `app_window_params_<Kind>(window)` reads the
  params of a window of a kind that has them, and `app_blocking(event, window)` the call the
  window waits for, or the app for 0. The event holds `app_actions`, the app's actions offered
  with no window, and `error`, the app's error that no window shows, with `error_model`, its
  model, where the machine names an `app_error_model`: `app_app_error_model(shown)` reads it as
  its struct, which the app core's `appErrorModel` built for the event from the operation that
  failed and the error, and `NULL` where there is no app's error, so a shell draws the app's
  error from the core's words.
  A message of the user's names its window by its id, an `app_window_id`, 0 for the app: the
  core gives a window its id as it opens and never gives it again. A call in flight, a shell
  effect and a run say the window they are of, 0 for none. A machine that names no windows has
  its one window of the kind `main` in every event, from the start: a shell reads its id from
  the event, and names it in every message.
- **The open views.** The `stack` of a window has an entry for each open view, the bottom
  one first and the top one last, each an `app_open_view` with its view's id, its kind, its
  params, its view model, the actions its view offers and withholds, its form and what covers
  it: `APP_COVERED_NONE` for the top one, which takes the input, `APP_COVERED_TRANSIENT` under
  foldouts, popovers and menus alone, whose actions a send to the window takes, the core closing
  those first, and `APP_COVERED_DIALOG` under a dialog. A shell draws each view's controls from
  its entry, and sends a click under a popover where the platform lets it through.
  `app_top(window)` gives the top one; `app_find_view(window, view)` the
  entry of a view wherever it is, the one nearest the top if the view is open twice.
  `app_shown_<View>(window)`, `app_params_<View>(window)` and `app_form_<Form>(window)` read the
  view model and the params of the view's entry wherever it is in the stack, and the fields of
  the form of the entry nearest the top that has it, `NULL` while none is open, so a shell
  that draws the main view under a popover reads its model from the same window as the
  popover's. `app_model_<View>(open)` and `app_view_params_<View>(open)` read one entry,
  `NULL` for an entry of another view.
  `app_model_as_<Type>(open)`, one per type that a view names as its view model and that
  passes something, reads the view model of an entry of any view whose model is of the type,
  and `NULL` for one of a view with another model or none; `app_shown_as_<Type>(window)` reads
  that of the entry nearest the top whose model is of the type. The header lists the views, so
  a shell that draws every view of one type with one piece of code names none of them, and a
  view the machine adds with the type is read without a change to the shell.
  `app_blocking(event, window)` finds
  the entry of a shown event's `running` that the window waits for, or `NULL`. An entry's `doing` is what the app
  core's `doing` hook says of the call and its step, a text that is empty without the hook and
  never `NULL`, and its `effect` is the effect it waits for, if `has_effect`. Its `asking` is
  the view it asks the person with, open over its window, if `has_asking`: such a call waits for
  no effect, the window waits for the person, and `app_blocking` passes over a blocking call
  that asks, so a shell draws no blocking call over the view. Its `progress` is the data of the
  latest progress report of that effect, written into the event, if `has_progress`: 0 for a call
  that reported nothing and for an effect without a progress type.
  `app_progress_<Effect>(running)`, one per effect with a progress type that passes something
  (not a struct without fields), reads it as its struct,
  and `NULL` for an entry that waits for another effect or has none; `app_running` has one
  layout for every machine, and its `effect` is the tag.
  `app_progress_as_<Type>(running)`, one per type that an effect names as its progress and that
  passes something, reads it as that struct for an entry whose effect is any of those that
  report the type, and `NULL` otherwise: the header lists the effects, so a shell that shows the
  progress of whatever call it is names none, and an effect the machine adds with the type is
  read without a change to the shell. A type that is an enum reads as the pointer to its
  `uint32_t`, as the function of an effect does. `progress_as_<Type>` is checked with the other
  names.
  And they pass each as its struct: one
  `app_send_<action>` per action, with the action's payload or without one,
  `app_edit_<Form>_<field>` with one field's value, `app_report_<Effect>` with the progress
  data, one per effect with a progress type (without data for a struct without fields),
  `app_resolve_<Effect>` with a result, or
  without one for an effect that has none, `app_notify_<kind>` with the data, one per kind no
  source posts, `app_post_<kind>` with a run's id and the data, one per kind a source
  posts, and `app_post_task_<Task>` with a run's id, one per task a source starts. Each returns
  the number of its message, as the function it calls does.
  `app_fail` fails an effect
  with an error that carries no data; a shell builds no `app_outcome` but for an error with
  data. `app_<Form>_error` and `app_<Form>_hint` read the text of a field, named by the enum
  `app_<Form>_field`. They are `static inline` over the exported functions, which stay public:
  every machine exports the same symbols.
- **Ids.** A function names a kind of window, a view, an operation, an effect, an action, a
  form, a notification kind, a list, a task and a source by its id: its index in the machine.
  Each kind has a C enum of its own, `app_window_kind_id` (with a constant
  `APP_WINDOW_<Kind>`), `app_view_id`, `app_op_id`, `app_effect_id`, `app_error_id`,
  `app_action_id`, `app_form_id`, `app_notification_id`, `app_list_id`, `app_task_id`,
  `app_source_id` and `app_reason_id`, and so do the enums of the machine's types. A reason's id
  is flat: its place among every reason of every condition, in their order (`M.reasonId`), with
  a constant `APP_REASON_<condition>_<reason>`, and `app_reason_name` names it
  `<condition>.<reason>`. C++ refuses an id of another
  kind, Swift imports each as a type of its own, and a C compiler warns on a mix. An id out of
  range refuses the message. Events carry ids too: the view of each entry of the stack and the actions of a
  shown event and of each entry, the action and the reason of each of an entry's `withheld`, its
  form, and the operation,
  the effect and the task of a call in flight; and a run its source. `app_<kind>_name(id)`
  names an id, for logging, and `app_rejected_reason_name(reason)` the reason of a refusal. A run's id is the runtime's,
  as a call's is, which `app_post`, `app_post_task` and `app_end_run` take, and so is a window's,
  which `app_send`, `app_edit` and `app_slice` take.
  `app_send` names its window and no view: the revision already refuses a message sent for another view stack,
  the action names the one type of its payload, and the runtime refuses a payload of another
  type than the action's. An effect resolved with an unknown `effect_id`, with the id
  of another effect than the one in flight, without an outcome, with an `error_id` that isn't
  the one of the error's name, or with a result or data the core can't read fails as
  `Internal`. Progress with an unknown `effect_id` or data the core can't read is `rejected` as
  `unreadable`, and progress of another effect than the one in flight as `wrong_payload`.
- **Structs from types.** Every struct a value of the ABI has gets a C struct, built from the
  Zig type:
  - a field is a field of the C struct, in the order of the type; a struct is held by value
  - `[]const u8` is a `const char *`, `bool` a `uint8_t`, `f32` a `float`, `f64` a `double`
  - an int keeps its width: an `i32` is an `int32_t`, a `u64` a `uint64_t`
  - an exhaustive enum is the C enum `<prefix>_<type>`, the index of the case whatever value
    Zig gives it, with a constant `<PREFIX>_<type>_<case>` for each case; a non-exhaustive one
    doesn't cross
  - `[]const T` is a pointer `x` and a `size_t x_len`; its items are strings, numbers, bools,
    enums, structs or tagged unions
  - `?T` has a `uint8_t has_x` in front of it. With `has_x` 0 the value is absent, and `x` must
    not be read
  - `?*const T`, for a struct that holds itself, is a pointer, `NULL` when absent
  - `uim.Secret` is the struct `<prefix>_Secret` with its `const char *text`: a field of a form
    of that type is a secret field, which a shell draws with its platform's field that hides what
    is typed, and edits with a pointer to the struct. No type of the machine is named `Secret`
  - a struct without fields has one `uint8_t unused`, since C has no empty struct
  - a `union(enum)` is a struct `<prefix>_<type>` of its `tag`, the C enum
    `<prefix>_<type>_tag`, the index of the case with a constant `<PREFIX>_<type>_<case>` per
    case, and a field per case that holds a value, named for the case: a pointer to the value,
    `NULL` unless the tag names the case. A string case is its `const char *`, a case of
    `*const T` points to the `T`, and a case without a value (`void` or a struct without fields)
    has no field. It is laid out as an event is, whose `type` names the one pointer that is set
  - every struct is declared before any is defined, so one can point to another; a struct is
    defined after the structs it holds by value

  ```c
  typedef enum app_Preview_tag {
      APP_Preview_empty = 0, APP_Preview_text = 1, APP_Preview_image = 2,
  } app_Preview_tag;
  struct app_Preview {
      app_Preview_tag tag;
      const char *text;               /* NULL unless `tag` is APP_Preview_text */
      const app_ImageInfo *image;     /* NULL unless `tag` is APP_Preview_image */
  };
  ```

  A shell reads a case with one check for `NULL`, and one that passes a union sets the tag and
  the pointer of its case. A type C has no layout for, such as an `i128`, a hash map, a list of
  lists or a union without a tag, is a compile error of `abi.Abi` and of the header; the runtime
  and the simulator run on it.
- **Names.** A struct is called as its Zig type without its namespace, a field as its field;
  the settings are `app_settings`, whatever their Zig type is called.
  Only the types a value of the ABI has are declared. A character of a view, operation, error
  or case name that can't be part of a C identifier becomes `_`. Two things that need the same
  C name don't compile, and neither does a field of a declared struct, or a case with a value
  of a union, whose name C can't write or that is called as a word C, up to C23, or C++, up to
  C++20, reserves, a struct with a field `has_x` beside a `?T` called `x` or `x_len` beside a
  list `x`, or a prefix without a lowercase letter, whose names would meet its constants.
- **Words.** Each text of the machine's `texts` is a string constant
  `APP_TEXT_<name>`, a `#define` of a string literal, which C99, C++17 and Swift read as a
  constant (Swift as a `String`). An enum among the types that cross that declares
  `pub fn text(value: @This()) []const u8` gets `app_<Enum>_text(value)`, which returns the
  text of the case, written when the header is, and `NULL` for a value that is no case; a
  tagged union that declares `pub fn text(tag: std.meta.Tag(@This())) []const u8` gets
  `app_<Union>_text(tag)`, which takes the tag. Every other public function of the enum that
  takes the case alone and returns a `[]const u8` is a word of it too, such as `help`, and gets
  `app_<Enum>_<word>(value)`, a union's `app_<Union>_<word>(tag)`. A form whose fields type
  declares
  `pub fn label(field: std.meta.FieldEnum(@This())) []const u8` gets `app_<Form>_label(field)`,
  which returns the label of the field and `NULL` for a value that is no field, and so every
  other public function of the type that takes the field alone and returns a `[]const u8`, such
  as `placeholder`, gets `app_<Form>_<word>(field)`. A literal holds printable ASCII as it is,
  escapes `"`, `\` and `?` (no trigraph), writes a newline as `\n` and every other byte, UTF-8
  among them, as a three-digit octal escape, which can't run into the character after it, as a
  hex escape can. A text with values in it is
  formatted by the app core and carried by a view model; the header has no template. What
  a call in flight is doing, and its progress, are in its entry in `running`, the same for
  every view, so a busy overlay reads no view model. Why an action is withheld is the `why`
  of its entry in the `withheld` of its view's entry, worded by the app core for the action; a shell words no reason
  from its id.
- **Memory.** An event, an effect and a run a callback is passed, and the range `app_slice`
  returns, are each one allocation with everything they point to, and belong to the shell
  until it gives them back with `app_release_event`, `app_release_effect`, `app_release_run`
  or `app_release_range`: from any thread, also after `app_destroy`, since they hold nothing
  of the core. `app_destroy` frees none of them; one never released is a leak, which a test's
  checking allocator reports. A line `on_line` is handed is the core's, and lasts for the call.
  What a function is passed, and everything that points to, is copied before the function
  returns.
- **Out of the core.** The core thread writes each event, and each effect, into an arena of its
  own (`abi.writeEvent`), which the release frees. `cabi.write` makes the C struct of a Zig
  value; the value of a union's case is written into the same arena.
- **Into the core.** What a function is passed is copied into the memory of its message before
  the function returns: `cabi.read` makes the Zig value of a C struct. It checks what a C struct
  can hold and its type can't: a string that is `NULL` or not UTF-8, an array that is `NULL`
  though its count is not 0, an enum out of range, and a union whose tag is out of range or
  whose pointer of the case the tag names is `NULL`; the pointers of its other cases are not
  read. A message that fails the check, or names
  an action, a form or a notification kind the machine doesn't have, ends in `rejected` with the
  reason `unreadable` and a detail such as `Item.name is NULL`; an edit refused so of a form of
  the machine still counts in the `edits` of the form of the window `edit` names, where that
  window is open, and nowhere where it is not, as a readable one. A result or error data that
  fails it fails the effect as `Internal`, with that detail as the cause.
- **One copy each way.** A value is copied once on its way in and once on its way out. Inside
  the core nothing is a C struct: the runtime, the `App` hooks and the executors work on the Zig
  types the machine names.
- **Inside the core** a value has one owner. A call in flight owns one copy of the
  context and the payload of its action, its request and the request of the effect it waits
  for, and the job of an executor a copy of the effect's request and of the call's subject. A
  run that is on owns its request, and a run of a runner a copy of it, which lives until the
  runner returns. An open view owns its params; the runtime's `Shown` points at them, and a view
  that closes is freed when the next message begins. An event of the ABI holds a copy. The items of a range
  are built once, in the memory of the caller of `slice`, and converted once.

Several things stay inside the core and have no ABI functions:
- the core executors, which return outcomes and report progress
- the runners of the sources with a route, such as a watcher or `uim.host.every`, which post
  for their runs

The shells see only the events, the shell effects and the runs of the sources without a route.

## 7. Calls beside the user, cancelling, typed steps and long lists

### 7.1 Operation modes, tasks and the order of calls

Each operation has a **mode** in the machine ([format](ui-machine-format.md), section 5.2).
It says what the machine does while its call runs, whatever steps the call takes:

- `blocking` (default)
  - The user meanwhile: Waits: actions are rejected as busy, only quitting gets through
  - `then`: Followed when the result arrives
  - A failure: Follows the error route
  - Use it for: Work with a dialog or a view that waits for it
- `detached`
  - The user meanwhile: Goes on, but can't start another blocking or detached operation
  - `then`: Followed at once
  - A failure: Follows the error route when it arrives, and opens over whatever is shown
  - Use it for: Long work the user started and wants to hear about, such as a sync
- `concurrent`
  - The user meanwhile: Goes on freely
  - `then`: Followed at once
  - A failure: Goes to the app core, which shows a notice
  - Use it for: Loading what a view shows; operations that need no IO

- **One slot.** Blocking and detached operations share one slot, so two of them never run at
  once. The `actions` of a `Shown` event leave out every action that could start one while the
  slot is taken.
- **Latest wins, of one subject.** A newer call of a concurrent operation replaces an older one
  of the same operation and the same subject. Selecting three notes of a notebook in a row makes
  three load calls, and only the last result is applied; a load of another notebook, as another
  window makes it, runs beside them to its end. The calls of an operation without a subject are
  all of none, so a newer one replaces each older one. The app core hears of each replaced call
  as the error `Superseded`, and the call takes no further step.
- **One outcome.** An operation ends once, with the outcome of its last step. Its mode, `then`,
  its error routes, the one slot and latest-wins are the operation's and read no step.
- **One table.** The runtime keeps the calls in flight, each under its id with its operation,
  task, subject, request, the effect it waits for and that effect's latest progress data, and
  what the call kept between its steps, and hands the list (`running`) to the `state`,
  `viewModel` and `project` hooks, as data without words. The app core keeps no table of its own: what
  `step` finds on the way, it keeps on the call (§7.3), and the runtime frees it when the call
  ends. A reading hook reads what a call of the list was made with where it names the
  operation: `running[i].call(op)` is a `?Call(op)`, the call as `doing` gets it, with its
  action and payload, its params, its request, its step and what it kept, read-only and valid
  during the hook; null for a call of another operation. A call that waits for its turn was
  prepared when it was made, so a view model says what it is about to change before it starts.
  The `shown` event carries the list too, and each of its entries also says what the call is
  doing, in the words of the app core's `doing` hook, which the runtime asks once per call when
  it builds the event. An entry of an event holds no call, and is not handed to a
  hook: an event is data a driver copies whole, and it outlives the calls it lists. Only the
  runtime makes a `Running`, with its record of the call. A driver that wants what a hook says
  of the calls in flight asks the runtime, which runs the hook with its records:
  `Runtime.state()` for the live state, `Runtime.answer(p, argument)` for a projection, and
  the event's view models. `Runtime.running(a)` hands a driver that calls a hook itself the
  list the hooks get, valid until the next message; a driver that calls one with no calls
  passes `&.{}`.
- **Tasks.** The machine declares tasks under `tasks`, for example
  `.{ .name = .AutoSync, .op = .@"Op.Sync", .when = .signedIn }`. A source starts one, such as
  an interval, `.{ .name = .@"Sync.Due", .starts = &.{.AutoSync}, .when = .signedIn, .request =
  uim.Every }`, which the host runs with `uim.host.every`, because time is IO: the run starts
  the task each time the interval has passed, with `post_task(run, name)`. An action or an
  operation starts and stops tasks beside its target, `.starts` and `.stops`, once the message
  resolved it: the action's, then each operation's whose call the message made, each its stops
  before its starts, so opening a book stops the index of the one before and starts its own. A
  stop cancels the call as `cancel` does. Any other task is started with
  `start_task(window, name)`. A task runs its operation as a concurrent call,
  only while its `when` holds, and never twice at once. A start while it runs is refused, or,
  for a task with `while_running = .once_more`, marks the call that runs, which starts the task
  again in the message that ends it, unless it ended cancelled. A start while the call is
  cancelling marks it whatever the task's `while_running`, and the task starts again however
  the call ends, so its new call never runs beside the old.
- **No navigation without the user.** The outcome of a concurrent call or a task goes to the
  app core's `step`, and the top view is shown again. Errors become a *notice* in the view
  model (for example "Couldn't sync: offline"), not a dialog, so an open dialog and its input
  stay as they are. Only the failure of a detached operation opens a dialog later, and it opens
  on top.
- **In-flight work in the state.** The app core can show work in flight in the live state,
  from the `running` its `state` hook is handed. A condition that reads it disables an action,
  or stops a task from starting, while that work runs.
- **Calls name their subject.** A call carries what it acts on (`subject`), for example the
  notebook that was open when it was made. An executor acts on the subject, not on whatever is
  current when it runs. The machine names one subject type, and each operation says whether its
  calls have a subject.
- **The calls of one subject that write it run one at a time.** A call whose subject equals that
  of a writer that has begun waits for it to end before its first step is asked for, so no other
  writer's step comes between two steps of one call. Writers wait in the order they were made,
  and a call without a subject waits for none. A replaced writer whose effect is still in flight
  holds the turn until that effect ends. The order is the runtime's, and data: an entry of
  `running` without an effect waits, and `calls()` lists every call with its turn, which the
  simulator checks. The runtime compares subjects, so a subject is made of values that can be
  compared.
- **A call that only reads its subject takes no turn.** An operation with `reads` says that its
  calls change nothing of their subject: one begins when it is made, beside the writers and the
  other readers, and no writer waits for it. What it reads may be a writer's half-done state, and
  its outcome reaches `step` whenever it arrives: the app core names what its readers read so
  that the answer doesn't change, or drops or sets right what a half-done state brought.
- **The effects of one turn run one at a time.** What calls of different subjects touch for one
  step, such as a file of the app's, is a turn the machine names, which an effect takes
  ([format](ui-machine-format.md), section 5). A step that asks for such an effect waits until
  no effect of the turn asked for before it is in flight, across every call, in the order the
  steps asked, and holds the turn while its effect runs. Meanwhile the call is at its step with no
  effect handed out: its entry of `running` has none, `takeStarted` hands it out when the turn is
  its, and `calls()` says which turn each step waits for or holds, and when it asked, which the
  simulator checks. A turn never waits for a subject: a step holds one only while its effect is
  in flight, when it waits for nothing. A newer call that replaces a call that waits for a turn
  ends it, and a cancel, the close of its window and a quit end its step with `Cancelled`, its
  effect never asked of an executor.
- **Calls that stop.** At the close of its window, or a quit, a call stops: `step` hears how
  each effect ended with `call.stopping`, each effect it asks for after is handed out marked and
  told to stop, and where it ends, no target, `then` or error route is followed; one that waits
  for its subject before its first step hears `Cancelled` through `applyError`, and one a newer
  call replaced is waited for until its effect ends. The model hears how each command ended and
  says what is left to do, such as recording what one that wrote did
  ([format](ui-machine-format.md), section 5).
- **Calls that ask the person.** A blocking or detached operation names the dialogs it may ask
  with in `asks`. Where `step` is handed how an effect ended, it may answer `ask` with one of
  them and its params: the runtime opens the dialog over the call's window, on top of whatever
  is shown, and the call waits at its step with no effect handed out, as one that waits for a
  turn does; its entry of `running` says `asking`, and `doing` is handed it. A blocking call
  that asks lets the dialog's actions through and holds the slot as a detached call does. The
  dialog's `.answer` hands `step` the answer, by view and action with the action's payload, and
  its form while it is open; its `.cancel`, the driver's `cancel`, the close of the window and a
  quit hand it `Cancelled`, after which it may ask for one more effect. The dialog closes after
  `step` answered. A question of a task's call, of a call of no window or that stops, at the
  first step, after an effect that ends its call, right after a cancelled question, or in a
  window with no view yet fails the call with `Internal`. No executor and no log line knows of a
  question: it is what `step` answered to a `resolve`, and the answer is a `send`
  ([format](ui-machine-format.md), section 5).
- **Late outcomes.** The runtime hands every outcome of an effect in flight to `step`. Whether an
  outcome still matters (its subject is no longer current, or newer facts arrived first) is the
  app core's decision, in `step`.
- **Changes from outside** are notifications, from a run of a source or with `notify`. They
  need no call and no effect, only "something changed, here is the new data".

### 7.2 Progress and cancelling

- **Progress.** An executor, or the shell that runs an effect (`app_progress`), reports progress
  for the effect a call waits for with `progress(id, step, data)`, the data of that effect. The
  runtime keeps the latest data of each call's effect in `running`, and of the step it waits at
  only: progress of an effect the call asked for before shows on no later one. The app core's
  `onProgress` hook hears of each report. A shell reads it from the call's entry in the event,
  the same for every view, by its effect or by its type
  (section 6.5); a view model may read it from the `running` it is handed, for what only its
  view shows of a call.
- **Cancelling.** Operations marked `cancellable` in the machine can be cancelled with
  `cancel(id)`:
  1. The runtime marks the call as cancelling and returns the top view shown again, whose
     `running` shows that. `cancel` for an operation that isn't cancellable is `rejected`.
  2. The host tells the executor of the effect in flight, if it holds a job for it.
  3. The executor stops and fails the effect with the error `Cancelled`, or resolves it normally
     if it was too late.
  4. `step` is handed the step that ended, so the app core says what is left to do before the
     operation ends. The mark holds until a step ends with `Cancelled` or a question ends: an
     effect asked for while it holds starts cancelled, and a question asked while it holds is
     cancelled at once, with no view opened, so `step` is handed `Cancelled` in the same message.
     Every hook of a call reads the mark, `call.cancelling`. While a quit waits, or a close of
     the call's window, a cancel is refused: every executor of the call has been told to stop, and the call stops (§2).
  5. The operation's error, `Cancelled` or another, is routed like any other error. Routed to
     `stay`, a cancelled operation leaves its dialog open with its input. A route marked `quiet`
     shows no error: the event carries none, and the one shown before is cleared, while `step`
     is handed `Cancelled` all the same
     ([format](ui-machine-format.md), section 5).
- **An action that cancels.** An action whose `do` is `.cancelOf(.Op, target)` cancels by the
  operation, where `cancel(id)` cancels by the id: a Stop item of a menu, a Stop button beside a
  load, the Stop of "Stop syncing?". Sent, it cancels each call of the operation made in its
  window, or in no window for an app action, that is in flight and not cancelling yet, each as
  `cancel` does in step 1, and then goes on at `target`. The host reads the marks after the
  message as it reads one of `cancel` (`toStop`), so steps 2 to 5 follow for each call. The
  action is offered only while there is such a call to cancel, absent otherwise with no reason,
  and under a blocking call it is `busy` as every action; the progress's Cancel, by the id of
  the call a shell draws, stays what stops work that holds the window
  ([format](ui-machine-format.md), sections 2 and 3.1).
- **Late messages.** `progress`, `cancel` and `resolve` for a call that is no longer in flight
  are ignored. They are ordinary races: the user presses Cancel as the result arrives, or a newer
  call replaced the one that just finished. `progress` and `resolve` of a step the call has left
  are that race too, and `rejected` as `stale`, which a host drops. An id the runtime never
  handed out, or a step its call has not reached, is a bug of the driver, and `rejected` as
  `unknown_request`.
- **What the shell sees.** `request.cancellable` and `Shown.running`, which lists every
  call in flight with `cancellable`, `cancelling` and its latest progress. The shell uses them
  to show Cancel buttons and how far a call has come.

### 7.3 Typed steps

- **Declaring them.** An operation may name the type of its `request`, and lists the effects it
  may ask for; an effect may name the types of its `request`, its `result` and its `progress`.
  Zig types that many operations and effects can share.
- **Checked by the compiler.** A hook of the app core is called for one operation, known at
  compile time, with its types, and a typed executor for one effect with the effect's: the app
  core builds a request of the operation's type, `step` is handed `M.Last(op)`, a union of the
  effects the operation lists, each with its result or its error, and answers with `M.Next(op)`,
  the request of one of them, `done` or `fail`. For an operation that asks, `M.Next(op)` has
  `ask`, one of its views with that view's params (`M.AskOf(op)`), and `M.Last(op)` has `asked`,
  the answer, a case per view and per action that answers holding the action's payload
  (`M.AnsweredOf(op)`), or `Cancelled`. The app core switches over `last` without a default. The
  wrong shape, and the request or the result of another effect, don't compile.
  Nor does an action that can't reach the operation, in a hook's switch over `call.action`, or a
  payload of the wrong type in `send`.
  An action has one payload type in the whole machine, and its case of `call.action` holds it.
  So the hooks of a view, `viewModel`, `onOpen` and `slice`, are handed the error the view holds,
  `M.ErrorHeld(view)`: `void` for a view no error route opens, `M.ErrorOf(view)` for one only
  error routes open, and `?` of it for one another way opens too. Its operation is one of
  `M.FailedInto(view)`, those whose error routes open the view where their call follows them,
  which a task's call does nowhere, so a view model
  words each of them in a switch without a default, and one that newly opens the view doesn't
  compile until it is worded.
  The reading hooks, `state`, `windowState`, `opens`, `reopens`, `prepare`, `viewModel`,
  `appErrorModel`, `validate`, `doing`, `whyNot`, `slice`, `subject`, `sources`, `project` and
  `given`, are called on a `*const T` and take `*const T` or `T`; `App.of` refuses one that
  takes a pointer it can write through, such as `App.viewModel must take *const App: it only
  reads`. The other hooks take `*T`. `const` is shallow: it rules out a write to the app core's
  own fields, not one through a pointer the app core holds. So `prepare` is a function of the
  model and the call: what a call changes when it starts, its first `step` changes, which for a
  call that waits for one of its subject is when its turn comes.
- **What a call keeps.** An operation may name the type of what its calls keep between their
  steps, `keeps`, a struct whose every field has a default, or a function of the compiled
  machine that gives it, `keeps_of`; `M.KeptOf(op)` is that type, `void` without one. A call
  starts with `.{}`. `step` gets the call as `StepCall(op)`, whose `kept` is a `*M.KeptOf(op)`
  it reads and writes and whose `keep` allocates what it puts there, in an
  arena of the call's. The other hooks get `Call(op)`, whose `kept` is a `?*const
  M.KeptOf(op)`: null in `prepare` and `subject`, and for a call that was not prepared. The
  runtime frees both when the call ends, with `done`, with an error, or as a call a newer one
  replaced. It crosses no C ABI, is no part of `running`, and the simulator makes no value of it.
- **The call of a step.** A call takes no step before `prepare` made its request, so
  `StepCall(op).request` is an `M.OpRequestOf(op)`, the empty request for an operation without a
  request type; in `Call(op)` it is optional, since `prepare`, `subject` and `applyError` for a
  call that was not prepared get the call before there is one. `call.read()` of a `StepCall(op)`
  is the call as a `Call(op)`: the same values, with `kept` as a `*const` and without `keep`. A
  function that `step` and another hook both use takes a `Call(op)`, and `step` hands it
  `call.read()`.
- **The effect of a step.** `call.effect` is the effect of `call.step` as an `M.Effect`, null
  where `call.step` is, and `M.effectOf(op, e)` is the `M.Effect` of a case of `M.EffectOf(op)`.
  `M.requestOf(op, step)` is a `M.StepOf(op)` as the `M.Request` of one of all effects, and
  copies nothing the step points to. Words common to every operation read them without a switch
  over the effects of one.
- **An effect that ends its call.** An effect with `ends_call` is the last step of every call
  that asks for it: after it, `step` answers `done` or `fail`, and an effect it asks for is not
  asked for, the call failing with `Internal`, which the simulator reports as any `Internal`.
- **From outside the core** a value arrives as a case of a union: a shell's `resolve`, a
  driver's `progress`. A result of another effect than the one in flight becomes the error
  `Internal`, which `step` is handed; progress data of another effect is `rejected`.
- **Subjects.** The machine may name the type of a call's `subject`, and an operation whether
  its calls have one.
- **Errors** are the cases of the enum `Error`, and carry optional data. `error_data` declares the
  type of an error's data. An error that carries the data of another name, or none, becomes `Internal`.
- **Across the C ABI.** The same types are the structs a shell gets for an effect's payload and
  its call's subject and passes for its result (§6.5).
- **Typed executors.** `Executor.of(effect, &impl)` serves one effect: `impl.run(job,
  request)` takes the effect's request and returns its result as their types. An implementation
  whose `run(comptime effect, job, request)` takes the effect serves many, and
  `Host.routesOf(effects, &impl)` routes each of `effects` to it; an effect that isn't listed is
  the shell's. The form of `run` is told by the type of its first parameter, and the wrong form
  for either is a compile error that names the form wanted. An effect listed twice doesn't
  compile. One listed twice across the lists a host is given (`Options.routes`), and a source
  twice in `Options.sources`, is refused by `Host.create`, with `error.EffectRoutedTwice` or
  `error.SourceRoutedTwice`, and `Options.twice` names the first: no route silently wins.
- **The compiler's limit of branches.** Where the library's own work at compile time grows with
  the machine, the library raises the limit it needs, so a project raises none for it:
  `routesOf` goes once through its list, and a machine of 200 effects compiles and routes
  with the default limit in the project's code, as does one of 1100 actions in a view and 1100
  cases in a route, and a maker's `never` of the 120 reasons of a condition.
- **Names found by a hash.** Where the library looks a name up among many at compile time, it
  keeps the names in a table hashed on their bytes (`check.NameTable`), whose `get` gives the
  first put of a name, as a search in their order does: the action names of `compile.zig`, the
  view, route or operation a target names, the actions of a view and their payload types in
  the checks, and the C names the header declares. That work grows with the names, not with
  their square.

### 7.4 Long lists: pages in the core, ranges for the shell

- **Small view models.** A view model carries only a first range of a long list, plus counts:
  `notes: {total, loaded, items}`.
- **Ranges.** A virtualized list in the shell reads more of what the core already holds with
  `slice(window, list, offset, limit, revision)`, which returns the items in that range. That's a
  view-model call with no IO, like a form edit. A view declares its lists in `lists`, each with
  the type of its items. `slice` reads the list of the open view of the window nearest its top
  that declares it, so a shell that draws a view under a dialog or a menu from its entry reads
  the rest of its lists too, and it refuses a list no open view of the window declares.
- **Loading more.** When the shell scrolls near the end of what's loaded, it sends an action that
  is available while there is more to load. That runs an operation which loads the next page from
  the executor, with `offset` and `limit` in its request.
- **Keeping pages** is the app core's job: it decides when the pages loaded so far are still
  valid and when loading starts over.
