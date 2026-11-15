# UI machine architecture: pure core, injected IO, thin shells

An app built on the UI machine library has three layers: a core with all logic, IO that is
injected into it, and thin native shells that render. The design borrows from
[Crux](https://github.com/redbadger/crux), with one big difference: Crux runs all IO in the
shells, while this library lets the core's side run IO too, injected as **executors**.

- [ui-machine-format.md](ui-machine-format.md): The machine, which is written in Zig, and the
  runtime's contract (section 10). This document uses that contract's names
- [uim/](../README.md): The Zig library, which implements the contract in Zig names

The examples are taken from a notes app that syncs with a server, as in the format.

## 1. Layers

```
 shells (one per platform) ──────── render view models, send actions and form edits,
        │                            run platform effects (clipboard, open URL, pickers)
        │  C ABI: messages in (queued) · events out (callback)   (C structs, one header)
 ┌──────┴────────────────────────────────────────────────────────────┐
 │ bridge / host: routes each effect request to an executor            │
 │   ├─ core executors: files, network, clock          ← injected       │
 │   └─ shell executors: platform effects               ← over the ABI  │
 ├────────────────────────────────────────────────────────────────────┤
 │ runtime (generic library, pure): the machine, the view stack,       │
 │   availability, routes, error routing, the requests in flight        │
 ├────────────────────────────────────────────────────────────────────┤
 │ app core (per project, pure): model, reducers, request builders,     │
 │   view models, form validators                                       │
 └────────────────────────────────────────────────────────────────────┘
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
    core thread and its mailbox, runs the timers of tasks on its `Io`, and calls each executor
    on a thread of that `Io` (§6.4)
  - Zig: `Host` (`src/host.zig`), `abi.Abi` (`src/abi.zig`)
- Executors
  - Generic or per project: per project (some generic: clock, files)
  - Does IO?: **yes**
  - Zig: `Executor.typed(op, &impl)` for one operation or `Host.routesOf(ops, &impl)` for many,
    on the types of each operation
- Shells
  - Generic or per project: per project and platform
  - Does IO?: UI only

A test checks these layers from the source (§5,
[ADR 0059](../../docs/adr/0059-a-test-checks-the-layers-from-the-source.md)).

"Pure" means no IO, no clock and no randomness. Time and ids come in as data. The runtime plus the
app core is a deterministic function of the messages it receives: the simulator relies on it to
run a seed again and replay its steps (§5.1).

## 2. The message cycle

1. The shell sends a user action: `send(action, payload)`.
2. The runtime checks it (is the action available, does the payload match) and resolves the
   machine's targets. Most actions end at a view, and the runtime returns
   `Shown(view, view_model, actions, …)`.
3. If the machine reaches an **operation**, the app core turns it into **exactly one effect
   request** (`App.prepare`). The operation's *mode* says what the machine does meanwhile (§7.1):
   - For a **blocking** operation the machine waits. The runtime returns `Shown` with the
     request in `running` as the entry whose mode is blocking, which `Shown.blocking()` finds,
     and no actions enabled except quitting, or `Waiting` if no view is open yet. While it
     waits, `send()` is rejected as *busy*; `Shown` events still arrive (for progress or other
     results).
   - For a **detached** or **concurrent** operation the machine continues at once, so the user
     can go on while the request runs.
   - Some operations need no IO, such as changing a sort order. For those, `prepare` returns
     no request. The app core applies them immediately.
   - `prepare` can also fail early by returning an error. For example, it re-checks a form and
     returns `Form.Invalid`.
4. The host takes the requests the message started from the runtime (`take_started`) and passes
   each to an executor, chosen by the operation's name.
5. The host reports the outcome with `resolve(id, result=…)` or `resolve(id, error=OpError(…))`.
   No request ends with an error only the app core raises (the machine's `core_errors`, such as
   `Form.Invalid`) or only the runtime (`Busy`, `Superseded`): the runtime makes it `Internal`.
6. The app core's reducer folds the result into the model (`App.apply` / `App.apply_error`),
   with the request `prepare` made on the call. Errors can carry data; a sync conflict, for
   example, comes with the notes that conflict. `apply` may refuse a result that it can't take,
   which then counts as a failure. After a blocking operation the machine then continues with
   the operation's `then` or its error route, back to step 2.

**One request per operation** keeps the machine simple, and each test step resolves one thing.
Multi-step IO, such as writing a note, uploading it and reading the notebook again, happens inside
one executor call, which returns one result.

**Changes from outside the app** are reported with `notify(kind, data)`: a file watcher, or the
app becoming active again. The machine declares each kind and the type of its data; over the C
ABI any other kind, and data that can't be read, is refused. The app core folds them in
(`App.on_external`), and the runtime shows the top view again. **Background work that needs
IO**, such as a periodic sync, is a *task* (§7.1).

**Form edits** go through `edit(form, fields)`, which the runtime checks against the type the
machine declares for the form's fields and hands to the app core (`App.edit`, §4). They are not
actions: they change the model, the runtime asks the app core's `validate` for the form again
and counts the edit, and the shell renders the form the next `Shown` carries.

## 3. Executors and routing

The host routes each request to an executor by the operation's name. That mapping is
configuration passed in when the host is built, not part of the machine, so the format stays
generic:

- core
  - Examples: the file system, a server's API, token storage
  - Runs in: core executors, on the threads of the host's `Io`
- shell
  - Examples: clipboard, open in browser, notification permission, folder picker
  - Runs in: the shell, over the C ABI
- none
  - Examples: changing a sort order or an option
  - Runs in: the app core itself (`prepare` makes no request)

Tests inject fake or scripted executors in the same place.

## 4. Where state lives

The rule: **state goes in the core if a condition, a route, an operation, a validator or a test
reads it, or if it must survive a restart**. Everything else is visual and stays in the shell.
A core serves one window: it has one view stack, and its messages and events name no window.
An app with several windows creates a core for each.

- Facts about the app's data
  - Owner: core
  - The app core owns a **model**. Machine conditions read `App.state()`, a projection of that
    model of the `state` type of the machine. Each view gets its own **view model**
    (`App.view_model`), so shells render data without computing anything. The machine names a
    type for each view model, so the compiler checks what the app core builds. Each `Shown`
    event also carries `actions`, the available actions, so shells enable controls without
    evaluating any rules.
- The values of a form
  - Owner: core. The app core keeps them in a `uim.FormStore(M)`, which the library builds from
    the machine's forms, presets them and may set them; its `validate` hook returns them with an
    error and a hint per field. The runtime keeps what `validate` said of the form of the top
    view, decides from it whether the form is valid, counts the edits it receives and sends it
    with each `Shown` ([format](ui-machine-format.md), section 8)

## 5. Testing

- Layers
  - What: Each file keeps to its layer: the layers and modules it imports, how much IO it does
    (none, threads and timers, or any), whether it reads the process, and the paths it may not
    use. A file imported without a layer fails
  - Uses: `uim.layers.Layering(Layer)` on every file of the library or the project, with its
    source from `@embedFile`; the build copies `src/` beside the test
  - Zig: `src/layers.zig`, `test/layers_test.zig`
- Machine
  - What: What a machine compiles into, and the mistakes that keep one from compiling
  - Uses: Small machines, each with one mistake
  - Zig: `test/compile_test.zig`, `test/check_test.zig`
- Runtime
  - What: Format semantics: the stack, availability, payloads, requests and resolve, errors
  - Uses: A toy `App`; the test acts as the host
  - Zig: `test/runtime_test.zig`
- App core
  - What: **Journeys**: send an action, check the request it makes, resolve it with a prepared
    result, check the view, view model and state
  - Uses: No executors at all
- Integration
  - What: The core and fake executors fit together
  - Uses: `Host` + fake executors
- Simulation
  - What: Random sessions with invariants checked after every message (§5.1)
  - Uses: The simulator + fakes, driven by a seed
  - Zig: `src/sim.zig` (the simulator), `test/sim_test.zig`
- Concurrency and scale
  - What: Operation modes, tasks, progress, cancelling, typed checks, paging
  - Uses: `Host` + fakes that keep a request in flight
- Host
  - What: The mailbox, the callbacks, executors on worker threads, shell effects, timers and the C
    ABI; messages from many threads at once
  - Uses: `Host` + a toy `App` and executor, on real threads
  - Zig: `test/host_test.zig`
- C header
  - What: The C struct of every kind of field; the header declares every struct with the layout,
    and every id with the number, the core uses; a session through the header's typed functions;
    an event that outlives the core
  - Uses: `uim-gen` on a small machine; the header as a C compiler reads it (`translate-c`), and a
    shell in C and one in C++ compiled on it with every warning an error (`test/header/`)
  - Zig: `test/typed_test.zig`
- Typed executors
  - What: The Zig types of a machine's executors; typed executors through a host
  - Uses: the types of a small machine; `Host` + typed executors, on real threads
  - Zig: `test/typed_executor_test.zig`
- Executors
  - What: Real IO against temporary files or a test server
  - Uses: The project's own tests
- Shells
  - What: Rendering a view model; sending actions
  - Uses: Few, small UI tests

Most tests should be **app-core journeys**. They need no IO and no UI, run in milliseconds, and
make the core's requests explicit: "syncing asks for `Op.Sync {notebook: …}`".

### 5.1 Simulation testing

Journeys test the paths someone thought of. A **simulation** sends random messages and checks
after each one that the invariants still hold. It finds the combinations nobody wrote a journey
for: a result that arrives after the user opened another notebook, or a menu-bar action used
while a context menu is open.

- **Messages.** The simulator picks among user actions with generated payloads, form edits,
  results and failures of requests in any order, progress, cancelling, tasks, and changes from
  outside. It also sends what a correct shell wouldn't (an unavailable action, a stale revision,
  a bad payload) and checks that those are rejected and change nothing.
- **Payloads.** Values are made from each action's payload type, and the fields of an edit from
  the type of its form. For names that mean something in the project, such as a note's id, the
  project says what a user could pick right now. It is told where the value goes: the payload
  of which action, the field of which form, or the progress data of which operation, so a
  `path` of a payload can be a file and one of a form a folder.
- **Outcomes.** The project's `World` executes each request: it returns the result of the
  operation's type or fails it, as an executor does, and builds the data of an error that
  carries data. Nothing is made up from a type. The simulator fails a request with any error of
  the machine a request can end with, never with one only the app core raises (`core_errors`)
  or the runtime (`Busy`, `Superseded`).
- **One seed.** Every choice comes from one seeded random generator and the core is
  deterministic, so running a seed again reproduces its violation. Each seed runs twice and both
  runs must take the same course.
- **Shrinking.** Each message is also kept as a step that can be replayed without the seed. A
  violation is reported with the shortest sequence of steps the simulator finds that still
  violates: it replays the steps with chunks left out, then single ones (`shrink`).

The simulator is part of the library (`src/sim.zig`): `sim.Simulation(M)` for the compiled
machine `M`. What it needs to know about a project comes from the project's `World`.

The invariants live in two places:

- Generic, for every machine
  - Where: The simulator (`Simulator.generic`)
  - Examples: An available action is never rejected. The machine never fails and no operation ends
    in `Internal`. Every view other than a main view can be left. A request in flight is held by an
    executor. Once every executor has answered, nothing is running
- The project's own
  - Where: The project's simulation code (the `check` hook of its `World`)
  - Examples: Conflicted notes exist only while signed in. With nothing in flight, the core's
    notes equal the server's

## 6. Threads, the core actor and the C ABI

### 6.1 The runtime is synchronous

The runtime has no async/await and needs none. Each call takes one message, updates the state and
returns at once; it never waits.

- **Waiting is data.** A request in flight is an entry in a table: the one blocking or detached
  request, and the concurrent requests by id. Each entry stores what happens next: the `then`
  target, the params and the user action. A later `resolve(id, …)` looks the entry up and carries
  on. An async design would keep the same thing in a suspended function.
- **The runtime never starts work.** It hands out requests; executors, shells and timers do the
  work.
- **No language support needed.** Nothing depends on async in the language, which suits Zig: it
  has no language-level async.

So a test can keep requests in flight while it sends actions, starts tasks, and reports progress
and results in any order, all through plain synchronous calls.

### 6.2 One core thread with a mailbox

The runtime and the app core aren't thread-safe. A single **core thread** owns them and handles
one message at a time from its **mailbox**:

- `send(action, payload)`, `edit(form, fields)`: Shells, on their UI threads
- `resolve(id, outcome)` for shell effects: Shells, once a platform effect is done
- `resolve(id, outcome)`, `progress(id, data)`: Core executors, on worker threads
- `start_task(name)`: Timers owned by the host, e.g. every few minutes for `AutoSync`
- `notify(kind, data)`: A file watcher, or a shell telling the core the app became active again
- `cancel(id)`: Shells (the user pressed Cancel); the core then tells the executor

Messages are handled in arrival order. When results arrive in an awkward order, request ids
(§7.1) sort it out; no locks around the model are needed.

**Concurrency lives only in the executors.** File and network work runs on the threads of the
host's `Io`, or whatever IO mechanism the executors use, and posts its outcome back to the
mailbox. Work that must not overlap is serialized by the executors, not by the runtime. Timers
belong to the host, not to the runtime: tests skip them and call `start_task` directly.

### 6.3 Events are pushed to the shells

Many events don't answer a shell call. A background sync finishes, an upload reports progress, a
file watcher reports a change. So the core delivers events through a **callback** instead of
return values:

- **Where it runs.** The callback runs on the core thread. The event is the shell's until it
  releases it (§6.5), so the shell hands the event itself to its UI thread:
  `DispatchQueue.main.async` on macOS, `DispatcherQueue.TryEnqueue` in WinUI 3, `GLib.Idle.add`
  in GTK. The UI thread reads its C structs and releases it when it draws a newer one.
- **Dropping events.** `Shown` events are complete snapshots, so a shell that falls behind may
  drop, and release, all but the newest. It must not drop shell-effect requests.
- **Stale messages.** A shell acts on the last `Shown` it rendered, and the core may be ahead of
  it. Every `Shown` carries a `revision` that changes whenever the view stack changes. The shell
  passes it back with `app_send`, `app_edit` and `app_slice`. A message sent for an older view
  stack is refused, so a second click on a dialog's button can't confirm the dialog that opened in
  between. The shell drops the refusal without telling the user. New data in the same views
  doesn't change the revision, so progress reports never invalidate a click. `app_send` also
  names the view the action was sent for, and an action for a view that isn't on top is refused
  (§6.5).
- **No deadlocks.** Message calls (`app_send`, `app_edit`, …) only queue a message, so they are
  safe from anywhere, including inside the callback. Query calls like `app_slice` wait for the
  core thread, so they must be made from the UI thread, never from inside the callback.

### 6.4 The host

`Host` (`src/host.zig`) is the core thread. It is built from a runtime, an `Io`, the routes, the
timers and two callbacks, and it has one function per message of §6.2.

- **The mailbox** is an unbounded queue. A message call copies its data, queues it and returns;
  it never waits for the core thread.
- **Executors.** A route names the executor of an operation. The host makes a *job* with a copy
  of the request's payload and subject, and runs the executor on a thread of the `Io`. The
  executor returns the outcome, and reports progress through the job's `Reporter`, which the host
  implements. A request that is cancelled, or that a newer one replaced, has its job marked as
  cancelled, and the executor is told. A job holds no host: `Host(M).TestJob(op)` is a job of
  the operation `op` for a test that runs an executor of it itself, and records the progress it
  reports (ADR 0048, ADR 0051). An executor fails its request with `job.fail(err, cause)`,
  where `err` is an `M.Error` or a case of `M.Failure`; `OpError.of(err, cause)` builds the
  failure, for the job of a host and that of the simulator alike (ADR 0057).
- **Shell effects.** An operation without a route goes to the effect callback. The shell reports
  its outcome with `resolve`.
- **Timers.** A timer names a task and an interval. The host starts the task at each interval; a
  task that can't start then is skipped without an event.
- **Events.** Each message ends in at most one event for the callback: `shown`, `rejected`,
  `finished` or `failed`. While the machine waits for a blocking request, the event is a `shown`
  whose `running` holds that request with its mode, blocking.
- **Data.** A message carries its data as values of the machine's Zig types. The host copies
  them when the message is queued. The C ABI builds them from C structs in the message's own
  memory (§6.5), so the runtime and the app core only see Zig values.
- **Wrong calls.** The runtime refuses a message with a `rejected` event, and the host passes
  that on as it is: a message before `start` (the C ABI drops it before it is queued), a second
  `start`, cancelling an operation that
  isn't cancellable, a request id the runtime never handed out. A message the C ABI can't read
  is `rejected` as `unreadable`, and a shell's `resolve` for a request an executor runs as
  `not_available`. A result, a progress report or a cancel for a request that is no longer in
  flight is an ordinary race, and dropped without an event.
- **Out of memory.** The host and the runtime abort: an app with a UI can't go on without its
  core. No message and no hook of the app core returns `OutOfMemory`; a hook allocates with
  `uim.must`.
- **Shutting down.** Destroying the host handles the messages queued so far, tells every executor
  to stop, and waits for them.

### 6.5 C ABI

The functions are `abi.Abi(Project)` (`src/abi.zig`), generic over the project's app core, routes
and timers. `abi.exportAll(Project, "app")` exports them under a prefix, here `app`. The machine
is compiled into the core, so the shell doesn't pass it. The shell passes the settings the
machine names (`Machine.settings`) to `app_create`, and the callbacks to `app_start`, so their
context can be the object that owns the core. The core reads nothing of the process it runs in
and is handed no environment: what a project uses of the shell's environment is a field of its
settings, which the shell fills, and the project's `create` gets the settings. The core's `Io`
holds no environment on any platform, so a child process started through it gets only the
`environ_map` the project passes, and a project names its program by a path
([ADR 0056](../../docs/adr/0056-a-core-has-no-environment-and-its-settings-name-what-it-uses.md)).
Until `app_start` every message function returns at once and queues nothing:
a message sent before it is dropped, and no event answers it.

The shells get the ABI as one C header, which `uim-gen --prefix=app` writes from the machine
and its Zig types at build time. It declares the functions, the event structs, an id type for
every kind of id, a struct for every type a value of the ABI uses, and typed `static inline`
functions for the machine at hand. These are its parts that are the same for every machine:

```c
typedef struct app_event {
    app_event_type type;           // APP_EVENT_SHOWN | _REJECTED | _FINISHED | _FAILED
    const app_shown *shown;        // the one that `type` names is set, the others are NULL;
    const app_rejected *rejected;  // APP_EVENT_FINISHED sets none
    const app_failed *failed;
} app_event;

typedef struct app_shown {
    uint64_t revision;
    app_view_id view_id;           // which view; app_shown_<View> reads `view_model` as its struct
    app_kind kind;                 // APP_KIND_MAIN, _DIALOG, _FOLDOUT, _POPOVER, _MENU
    const void *params;            // app_params_<View> reads them
    const app_view_id *stack;      // the open views, the top one last
    size_t stack_len;
    const app_error_info *error;   // {error_id, cause} of the error that led to this view, or NULL
    const void *view_model;
    const app_form *form;          // the form of the top view, or NULL
    const app_action_id *actions;  // the available actions
    size_t actions_len;
    const app_running *running;    // {id, op, has_task, task, mode, cancellable, cancelling} each;
                                   // app_blocking finds the one the machine waits for
    size_t running_len;
} app_shown;

// The form of the top view: app_form_<Form> reads `fields` as its struct; `errors` and `hints`
// hold one text per field, NULL for none, which app_<Form>_error and app_<Form>_hint read.
typedef struct app_form {
    app_form_id form_id;
    uint8_t valid;
    uint64_t edits;                // the edits of this form the core received, refused ones too
    const void *fields;
    const char *const *errors;
    const char *const *hints;
    size_t fields_len;
} app_form;

// `message` is an APP_MESSAGE_ constant: which function was refused. `id` is what it was about:
// an action, a form, a notification kind, a task or a request. `reason` is an APP_REJECTED_
// constant, which a shell compares; `detail` says more, for logs.
typedef struct app_rejected {
    app_message message; uint8_t has_id; uint64_t id;
    app_rejected_reason reason; const char *detail;
} app_rejected;
typedef struct app_failed { app_failed_reason reason; const char *cause; } app_failed;

// A shell effect to run: app_effect_<Op> reads `payload` as its struct.
typedef struct app_effect {
    uint64_t request_id;
    app_op_id op_id;
    const void *payload;
    const void *subject;           // app_effect_subject reads it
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

// A window of a long list, from app_slice: `items_len` items of the list `list`, one after
// another; app_items_<list> reads them.
typedef struct app_window { app_list_id list; const void *items; size_t items_len; } app_window;

typedef void (*app_event_fn)(void *ctx, const app_event *event);
typedef void (*app_effect_fn)(void *ctx, const app_effect *effect);

// `settings` is the struct of the machine's settings type, app_settings whatever it is called
// in Zig, or `const void *` and NULL for a machine without one; the core copies it. NULL if it
// fails, or the settings are NULL or can't be read.
app_core *app_create(const app_settings *settings);
void      app_destroy(app_core *);  // stops every thread; not from inside a callback
// Begins the session with the callbacks; `on_effect` may be NULL.
void      app_start(app_core *, app_event_fn on_event, app_effect_fn on_effect, void *ctx);

// Messages: queued for the core thread; they return immediately. Outcomes arrive via on_event.
// Before app_start each returns at once and queues nothing: the message is dropped.
// `revision` is that of the shown event the user acted on; a stale message is refused (§6.3).
// `action` says what `payload` points to: an action has one payload type.
void app_send  (app_core *, uint64_t revision, app_action_id action, const void *payload);
void app_edit  (app_core *, uint64_t revision, app_form_id form, const void *fields);
// `op_id` is the one of the effect; it says what `outcome->result` points to.
void app_resolve(app_core *, uint64_t request_id, app_op_id op_id, const app_outcome *outcome);
// Fails a shell effect with an error without data; `cause` may be NULL.
void app_fail(app_core *, uint64_t request_id, app_error_id error_id, const char *cause);
void app_cancel(app_core *, uint64_t request_id);
void app_notify(app_core *, app_notification_id kind, const void *data);

// Queries: answered by the core thread from memory (never IO). Call from the UI thread, not from a callback.
app_window *app_slice(app_core *, uint64_t revision, app_list_id list,  // a window of a long list of
                      uint32_t offset, uint32_t limit);                 // the view shown at `revision`;
                                                                        // NULL if the revision is stale
                                                                        // or the view has no such list

// What the shell gives back, from any thread, also after app_destroy. What each points to
// lives as long as it does.
void app_release_event(const app_event *);
void app_release_effect(const app_effect *);
void app_release_window(const app_window *);
```

And these come from the machine, here for a view `NoteContextMenu` whose params are a `NoteId`
and whose view model is a `Menu`, an action `notes.item.select` with the same payload, an
operation `Op.CopyToClipboard` whose `request` is a `ClipboardText`, without a `result`, an
error `Sync.Conflict` whose data is a `NoteId`, a list `notes` of `NotesView` of `NoteInfo`s,
the notification kind `watcher` with a `NotebookStatus` and the form `RenameNote` with
`RenameFields`:

```c
typedef enum app_view_id {
    APP_VIEW_NotesView = 0,          /* params: NULL; view model: app_NotesModel */
    APP_VIEW_NoteContextMenu = 1,    /* params: app_NoteId; view model: app_Menu */
    …
} app_view_id;
/* So for app_op_id (APP_OP_Op_CopyToClipboard, …), app_error_id (APP_ERROR_Sync_Conflict, …),
 * app_action_id (APP_ACTION_notes_item_select, …), app_form_id, app_notification_id,
 * app_list_id and app_task_id. A kind without ids is a uint32_t. */
typedef enum app_RenameNote_field {   /* the fields of the form, in the order of its type */
    APP_RenameNote_title = 0, …
} app_RenameNote_field;

typedef struct app_NoteId app_NoteId;
struct app_NoteId { const char *id; };
…

static inline const app_Menu *app_shown_NoteContextMenu(const app_event *event);  /* NULL for another view */
static inline const app_NoteId *app_params_NoteContextMenu(const app_event *event);
static inline const app_RenameFields *app_form_RenameNote(const app_event *event);
static inline const app_ClipboardText *app_effect_Op_CopyToClipboard(const app_effect *effect);
static inline const app_NoteInfo *app_items_notes(const app_window *window);
static inline void app_send_notes_item_select(app_core *, uint64_t revision, const app_NoteId *payload);
static inline void app_edit_RenameNote_title(app_core *, uint64_t revision, const char *value);
static inline const char *app_RenameNote_error(const app_form *form, app_RenameNote_field field);
static inline const char *app_RenameNote_hint(const app_form *form, app_RenameNote_field field);
static inline void app_resolve_Op_CopyToClipboard(app_core *, uint64_t request_id);  /* no result */
static inline void app_notify_watcher(app_core *, const app_NotebookStatus *data);
static inline const char *app_view_name(app_view_id id);   /* and one per kind of id, for logging */
static inline const app_running *app_blocking(const app_event *event);  /* NULL if nothing blocks */
#define APP_TEXT_trash "Trash"                                   /* one per text of the machine */
static inline const char *app_SortOrder_text(app_SortOrder value);  /* NULL for a value that is no case */
```

- **Layout.** A string is UTF-8 and ends with a zero byte. An array is a pointer `x` and a count
  `x_len`; the pointer must not be read when the count is 0. What can be absent is a `NULL`
  pointer. An enum and an id are C enums, as wide as a `uint32_t`; a flag is a `uint8_t` that
  is 0 or 1.
- **Events** are an `app_event`: `shown`, `rejected`, `finished` or `failed`.
- **Why a message was refused** is the `reason` of `app_rejected`, an `app_rejected_reason`
  with an `APP_REJECTED_` constant per reason: `NOT_RUNNING`, `ALREADY_STARTED`, `STALE`, `BUSY`,
  `NO_SUCH_ACTION`, `NOT_AVAILABLE`, `FORM_NOT_VALID`, `WRONG_PAYLOAD`, `NO_FORM`,
  `UNKNOWN_REQUEST`, `NOT_CANCELLABLE`, `ALREADY_RUNNING` and `UNREADABLE`. A shell drops a
  `STALE` one without a word and treats the others as it sees fit; most are its own bugs. The
  `detail` beside it is text for logs.
- **Values with a type.** Every value that crosses has a type in the machine (ADR 0017): the
  params and the view model of a view, the fields of its form, the items of its lists, the
  payload of an action, the payload of an effect (the operation's `request`), its subject and
  its result, the data of an error whose name the machine's `error_data` declares, the data
  of a notification and the settings `app_create` takes. In the structs of the ABI each is a
  `const void *`:
  - a struct, if the type is a struct with fields
  - a `uint32_t`, the index of the case, if the type is an enum
  - `NULL` without a type, or for a struct without fields, since there is nothing to pass

  A shell doesn't cast one by an id. The header's typed functions read each as its struct, or
  `NULL` for a value of another view, form, operation or list: `app_shown_<View>`,
  `app_params_<View>`, `app_form_<Form>`, `app_effect_<Op>`, `app_effect_subject` and
  `app_items_<list>`; `app_blocking` finds the entry of a shown event's `running` that the
  machine waits for, or `NULL`. An entry's `doing` is what the app core's `doing` hook says of
  the request, a text that is empty without the hook and never `NULL`. And they pass each as its struct: one `app_send_<action>` per
  action, with the action's payload or without one (ADR 0050), `app_edit_<Form>_<field>`
  with one field's value, `app_resolve_<Op>` with a result, or without one for an operation
  that has none, and `app_notify_<kind>` with the data (ADR 0046). `app_fail` fails an effect
  with an error that carries no data; a shell builds no `app_outcome` but for an error with
  data. `app_<Form>_error` and `app_<Form>_hint` read the text of a field, named by the enum
  `app_<Form>_field` (ADR 0053). They are `static inline` over the exported functions, which stay public:
  every machine exports the same symbols.
- **Ids.** A function names a view, an operation, an action, a form, a notification kind and a
  list by its id: its index in the machine (ADR 0034). Each kind has a C enum of its own,
  `app_view_id`, `app_op_id`, `app_error_id`, `app_action_id`, `app_form_id`,
  `app_notification_id`, `app_list_id` and `app_task_id`, and so do the enums of the machine's
  types. C++ refuses an id of another kind, Swift imports each as a type of its own, and a C
  compiler warns on a mix. An id out of range refuses the message. Events carry ids too: the
  view, the stack and the actions of a shown event, its form, and the operation and the task of
  a request in flight. `app_<kind>_name(id)` names an id, for logging. `app_send` names no
  view: the revision already refuses a message sent for another view stack, the action names
  the one type of its payload, and the runtime refuses a payload of another type than the
  action's (ADR 0057). A request resolved with an unknown `op_id`, without an outcome, with an
  `error_id` that isn't the one of the error's name, or with a result or data the core can't
  read fails as `Internal`.
- **Structs from types.** Every struct a value of the ABI has gets a C struct, built from the
  Zig type:
  - a field is a field of the C struct, in the order of the type; a struct is held by value
  - `[]const u8` is a `const char *`, `bool` a `uint8_t`, `f32` a `float`, `f64` a `double`
  - an int keeps its width: an `i32` is an `int32_t`, a `u64` a `uint64_t`
  - an enum is the C enum `<prefix>_<type>`, the index of the case, with a constant
    `<PREFIX>_<type>_<case>` for each case
  - `[]const T` is a pointer `x` and a `size_t x_len`; its items are strings, numbers, bools,
    enums or structs
  - `?T` has a `uint8_t has_x` in front of it. With `has_x` 0 the value is absent, and `x` must
    not be read
  - `?*const T`, for a struct that holds itself, is a pointer, `NULL` when absent
  - a struct without fields has one `uint8_t unused`, since C has no empty struct
  - every struct is declared before any is defined, so one can point to another; a struct is
    defined after the structs it holds by value

  A type C has no layout for, such as an `i128`, a hash map or a list of lists, is a compile
  error of `abi.Abi` and of the header; the runtime and the simulator run on it.
- **Names.** A struct is called as its Zig type without its namespace, a field as its field;
  the settings are `app_settings`, whatever their Zig type is called.
  Only the types a value of the ABI has are declared. A character of a view, operation, error
  or case name that can't be part of a C identifier becomes `_`. Two things that need the same
  C name don't compile, and neither does a field of a declared struct that is called as a word
  C reserves.
- **Words** (ADR 0058). Each text of the machine's `texts` is a string constant
  `APP_TEXT_<name>`, a `#define` of a string literal, which C99, C++17 and Swift read as a
  constant (Swift as a `String`). An enum among the types that cross that declares
  `pub fn text(value: @This()) []const u8` gets `app_<Enum>_text(value)`, which returns the
  text of the case, written when the header is, and `NULL` for a value that is no case. A
  literal holds printable ASCII as it is, escapes `"`, `\` and `?` (no trigraph), writes a
  newline as `\n` and every other byte, UTF-8 among them, as a three-digit octal escape, which
  can't run into the character after it, as a hex escape can. A text with values in it is
  formatted by the app core and carried by a view model; the header has no template. What
  a request in flight is doing is the `doing` of its entry in `running`, the same for every
  view, so a busy overlay reads no view model.
- **Memory.** An event and an effect a callback is passed, and the window `app_slice` returns,
  are each one allocation with everything they point to, and belong to the shell until it gives
  them back with `app_release_event`, `app_release_effect` or `app_release_window`: from any
  thread, also after `app_destroy`, since they hold nothing of the core. `app_destroy` frees
  none of them; one never released is a leak, which a test's checking allocator reports. What a
  function is passed, and everything that points to, is copied before the function returns.
- **Out of the core.** The core thread writes each event, and each effect, into an arena of its
  own (`abi.writeEvent`), which the release frees. `cabi.write` makes the C struct of a Zig
  value.
- **Into the core.** What a function is passed is copied into the memory of its message before
  the function returns: `cabi.read` makes the Zig value of a C struct. It checks what a C struct
  can hold and its type can't: a string that is `NULL` or not UTF-8, an array that is `NULL`
  though its count is not 0, and an enum out of range. A message that fails the check, or names
  an action, a form or a notification kind the machine doesn't have, ends in `rejected` with the
  reason `unreadable` and a detail such as `Item.name is NULL`; an edit refused so of a form of
  the machine still counts in the form's `edits`. A result or error data that fails it fails
  the effect as `Internal`, with that detail as the cause.
- **One copy each way.** A value is copied once on its way in and once on its way out. Inside
  the core nothing is a C struct: the runtime, the `App` hooks and the executors work on the Zig
  types the machine names (ADR 0017).
- **Inside the core** a value has one owner (ADR 0030). A request in flight owns one copy of the
  context and the payload of its action, and the job of its executor a copy of its payload and
  its subject. An open view owns its params; the runtime's `Shown` points at them, and a view
  that closes is freed when the next message begins. An event of the ABI holds a copy. The items of a window
  are built once, in the memory of the caller of `slice`, and converted once.

Several things stay inside the core and have no ABI functions:
- the core executors, which return outcomes and report progress
- watchers, which post `notify`
- the timers, which start tasks

The shells see only the events and the shell effects.

## 7. Requests beside the user, cancelling, typed requests and long lists

### 7.1 Operation modes and tasks

Each operation has a **mode** in the machine ([format](ui-machine-format.md), section 5.2).
It says what the machine does while the request runs:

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
  - Use it for: Loading what a view shows; operations that need no request

- **One slot.** Blocking and detached operations share one slot, so two of them never run at
  once. The `actions` of a `Shown` event leave out every action that could start one while the
  slot is taken.
- **Latest wins.** A newer request for a concurrent operation replaces an older one. Selecting
  three notes in a row starts three load requests, and only the last result is applied. The app
  core hears of each replaced request as the error `Superseded`.
- **One table.** The runtime keeps the requests in flight, each under its id with its
  operation, task, subject and latest progress data, and hands the list (`running`) to the
  `state` and `viewModel` hooks. The app core keeps no table of its own. Each entry also says
  what the request is doing, in the words of the app core's `doing` hook, and the `shown`
  event carries the list.
- **Tasks.** The machine declares tasks under `tasks`, for example
  `.{ .name = .AutoSync, .op = .@"Op.Sync", .when = .signedIn }`. The host starts them from its timers with
  `start_task(name)`, because time is IO. A task runs its operation as a concurrent request,
  only while its `when` holds, and never twice at once.
- **No navigation without the user.** The outcome of a concurrent request or a task goes to the
  app core's reducers, and the top view is shown again. Errors become a *notice* in the view
  model (for example "Couldn't sync: offline"), not a dialog, so an open dialog and its input
  stay as they are. Only the failure of a detached operation opens a dialog later, and it opens
  on top.
- **In-flight work in the state.** The app core can show work in flight in the live state,
  from the `running` its `state` hook is handed. A condition that reads it disables an action,
  or stops a task from starting, while that work runs.
- **Requests name their subject.** A request carries what it acts on (`subject`), for example
  the notebook that was open when it was made. An executor acts on the subject, not on whatever
  is current when it runs. The machine names one subject type, and each operation says whether
  its requests have a subject.
- **Late outcomes.** The runtime applies every outcome of a request in flight. Whether an outcome
  still matters (its subject is no longer current, or newer facts arrived first) is the app
  core's decision, in its reducers.
- **Changes from outside** stay `notify`. They need no request and no result, only "something
  changed, here is the new data".

### 7.2 Progress and cancelling

- **Progress.** An executor reports progress for any request in flight with
  `progress(id, data)`. The runtime keeps the latest data of each request in `running`, where
  view models read it, and the app core's `onProgress` hook hears of each report.
- **Cancelling.** Operations marked `cancellable` in the machine can be cancelled with
  `cancel(id)`:
  1. The runtime marks the request as cancelling and returns the top view shown again, whose
     `running` shows that. `cancel` for an operation that isn't cancellable is `rejected`.
  2. The host tells the executor of a request it holds a job for.
  3. The executor stops and fails the request with the error `Cancelled`, or resolves it normally
     if it was too late.
  4. `Cancelled` is routed like any other error. Routed to `stay`, a cancelled operation leaves
     its dialog open with its input.
- **Late messages.** `progress`, `cancel` and `resolve` for a request that is no longer in flight
  are ignored. They are ordinary races: the user presses Cancel as the result arrives, or a newer
  request replaced the one that just finished. An id the runtime never handed out is a bug of the
  driver, and `rejected` as `unknown_request`.
- **What the shell sees.** `request.cancellable` and `Shown.running`, which lists every
  request in flight with `cancellable` and `cancelling`. The shell uses them to show Cancel
  buttons.

### 7.3 Typed requests and results

- **Declaring them.** Operations may name the types of their `request` and `result`, Zig
  types that many operations can share.
- **Checked by the compiler.** A hook of the app core and a typed executor are called for one
  operation, known at compile time, with its types: the app core builds a request of that
  type, an executor returns a result of it, and a reducer gets that result with its request.
  The wrong shape, and the request or the result of another operation, don't compile
  ([ADR 0039](../../docs/adr/0039-a-hook-is-called-with-the-types-of-its-case.md)). Nor does
  an action that can't reach the operation, in a hook's switch over `call.action`, or a payload
  of the wrong type in `send`
  ([ADR 0047](../../docs/adr/0047-a-reducer-gets-its-request-and-an-action-has-the-types-of-its-case.md)).
  An action has one payload type in the whole machine, and its case of `call.action` holds it
  ([ADR 0050](../../docs/adr/0050-an-action-has-one-payload-type-and-a-call-carries-it-with-its-action.md)).
- **From outside the core** a value arrives as a case of a union: a shell's `resolve`, a
  driver's `progress`. A result that is another operation's becomes the error `Internal` and
  isn't applied; progress data of another operation is `rejected`.
- **Subjects.** The machine may name the type of a request's `subject`, and an operation
  whether its requests have one.
- **Errors** are the cases of the enum `Error`, and carry optional data. `error_data` declares the
  type of an error's data. An error that carries the data of another name, or none, becomes `Internal`.
- **Across the C ABI.** The same types are the structs a shell gets for an effect's payload and
  subject and passes for its result (§6.5).
- **Typed executors.** `Executor.typed(op, &impl)` serves one operation: `impl.run(job,
  request)` takes the request and returns the result as their types (ADR 0036). An
  implementation whose `run(comptime op, job, request)` takes the operation serves many, and
  `Host.routesOf(ops, &impl)` routes each of `ops` to it; an operation that isn't listed is a
  shell effect (ADR 0048). The form of `run` is told by the type of its first parameter, and the
  wrong form for either is a compile error that names the form wanted (ADR 0051).

### 7.4 Long lists: pages in the core, windows for the shell

- **Small view models.** A view model carries only a first window of a long list, plus counts:
  `notes: {total, loaded, items}`.
- **Windows.** A virtualized list in the shell reads more of what the core already holds with
  `slice(list, offset, limit, revision)`, which returns the items in that window. That's a
  view-model call with no IO, like a form edit. A view declares its lists in `lists`, each with
  the type of its items, and `slice` refuses a list the view shown doesn't declare.
- **Loading more.** When the shell scrolls near the end of what's loaded, it sends an action that
  is available while there is more to load. That runs an operation which loads the next page from
  the executor, with `offset` and `limit` in its request.
- **Keeping pages** is the app core's job: it decides when the pages loaded so far are still
  valid and when loading starts over.
