# UI machine format (`ui-machine/1`)

A UI machine is a [Ziggy](https://ziggy-lang.io) file, edited by hand, that describes an app's
user interface: its views, the actions each view accepts, and the routes and operations between
them. The values it describes have types, which a Ziggy schema file beside it declares (section
1.3). The app core runs the machine; the shells use it to know what to render and which controls
to enable. This document specifies the file format.

The examples are taken from a notes app that syncs with a server. They are illustrations; the
format gives no name a special meaning beyond the reserved words in section 2.

- [architecture.md](architecture.md): How an app is built around a machine: the layers, the
  message cycle, threads, the host and the C ABI
- [ui-machine.schema.json](ui-machine.schema.json): JSON Schema of a machine's JSON form
  (section 1.2)
- [prototype/uim/uim.py](../../prototype/uim/uim.py): The frozen Python checker and runtime. It
  reads the JSON form and doesn't follow changes to the format
- [uim/](../README.md): The Zig library: `uim-gen` compiles a machine into Zig tables and Zig
  types at build time, and `Runtime(M)` runs them

`uim-gen` checks a machine file whenever it reads one (section 9):

```bash
uim-gen machine.ziggy machine.zig
```

The frozen Python checker checks the JSON form:

```bash
uim-gen --json machine.ziggy machine.json
```

```bash
python3 prototype/uim/uim.py check machine.json
```

## 1. Top level

```ziggy
.format = "ui-machine/1",
.comment = "…",
.start = "Op.LoadAppState",
.errors = { "*": "ErrorDialog" },
.errorData = { … }, // the type of the data of each error name
.notifications = { … }, // the type of the data of each kind of notify
.forms = { … }, // the type of the fields of each form
.state = "State", // the type of the live state
.global = { … }, // actions
.views = { … },
.routes = { … },
.operations = { … },
```

- `format` (required): Always `"ui-machine/1"`. Incompatible changes bump the number
- `start` (required): Where the machine starts (a [target](#2-names-and-targets)), usually an
  operation that loads app state
- `state` (required): The type of the live state the core publishes, a struct (section 7)
- `views` (required): The screens, dialogs, foldouts, popovers and menus (section 3)
- `operations` (required): Work done by the core: IO, network (section 5)
- `routes` (optional): Decision points without side effects (section 4)
- `tasks` (optional): Background tasks the host starts, e.g. on a timer (section 5.1)
- `global` (optional): Actions offered by every view marked `.global = true`: the menu bar, toolbar
  and shortcuts
- `invariants` (optional): Conditions that must hold after every message (section 7.1)
- `errors` (optional): Default error routing for all operations
- `errorData` (optional): The type of the data an error carries, by error name (section 5.3)
- `notifications` (optional): The type of the data of each kind of `notify` (section 7.2)
- `forms` (optional): The type of the fields an edit of each form sends, a struct (section 8)
- `comment` (optional): Documentation. It is part of the machine, unlike a `//` comment

### 1.1 Syntax

A machine file is a Ziggy document. It uses two of Ziggy's containers, and which one depends on
who chose the keys:

- **A struct, `.{ .key = value }`,** is an object whose keys the format defines: a view, an
  action, `requires`, a route, a case, an operation, a task, an invariant and the
  `.{ .replace = "X" }` target. The root is a struct too, written without its braces.
- **A dictionary, `{ "key": value }`,** is a map whose keys the machine chooses: `views`,
  `actions`, `global`, `routes`, `operations`, `tasks`, `invariants`, `errors`, `errorData`,
  `notifications`, `forms`, a view's `lists` and an action's constant `params`. Conditions and
  constants are dictionaries all the way down, so they read as they do in JSON.

```ziggy
.views = {
    "NotesView": .{
        .kind = "main",
        .global = true,
        .actions = {
            // The trash is a main view of its own.
            "trash.open": .{ .do = "TrashView" },
        },
    },
},
```

- **Types** are named by their name, a string: `.payload = "Path"` (section 1.3).
- **Empty objects** are written `{}`, whether the format asks for a struct or a dictionary.
- **Strings** are quoted; a string over several lines can be written as lines that start with
  `\\`. Names, kinds, modes and reserved targets are strings: `.kind = "main"`, not `.kind = .main`.
- **Comments** start with `//`. Trailing commas are allowed.
- **Not allowed:** a struct where the format asks for a dictionary and the other way round, enum
  literals, tagged unions, `nan` and `inf`, a backslash in a dictionary key, and a root `$schema`.

### 1.2 The JSON form

`uim-gen --json` writes a machine file as JSON: the same keys in the same order, without the `//`
comments, with `{ "$ref": "#/$defs/Name" }` where the machine names a type, and with the JSON
Schema of every type under `$defs`, last (section 1.3). `--schema=<ref>` adds a root `$schema`,
so that an editor finds [ui-machine.schema.json](ui-machine.schema.json). The JSON form is for
tools that don't read Ziggy, such as the reference checker. It is generated; the machine is
edited in the Ziggy files.

### 1.3 Types

The types of a machine file are in a [Ziggy schema](https://ziggy-lang.io) file beside it, named
as the machine file with `-schema` after it: `ui.ziggy-schema` for `ui.ziggy`.

```ziggy-schema
$ = any

struct NoteId {
    /// constraint: minLength 1
    id: bytes,
}

struct NotesModel {
    folder: ?bytes,
    notes: NoteList,
}

struct NoteList {
    total: int,
    /// The first window; `slice` reads the others.
    items: []NoteInfo,
}

union SyncStatus {
    idle,
    busy,
}
```

- **Types.** Every type is a struct or a union, declared at the top level with a name of its
  own. A union's cases carry no data. The root expression `$ = …` that Ziggy schema needs is not
  read; write `$ = any`.
- **Fields** have a type expression: `bytes`, `int`, `float`, `bool`, the name of a type,
  `[]T` (a list), `{:}T` (a map from strings) or `?T`. A field of type `?T` may be null or left
  out, the two mean the same; every other field must be there. A struct has exactly its fields.
- **Naming types.** Where the machine has a value, it names the type of it: the live state, a
  view's `params`, `viewModel` and `lists`, an action's `payload`, an operation's `params`,
  `request`, `result`, `subject` and `progress`, and the values of `errorData`, `notifications` and `forms`.
  The live state, params, view models, payloads and the fields of forms are structs; the others
  may also be unions.
- **Lists and maps.** An item of a `[]T` and a value of a `{:}T` is `bytes`, `int`, `float`,
  `bool` or a type by its name. A list of lists, a list of `?T` and a map of either have no C
  layout, so the inner one gets a struct of its own.
- **Doc comments** (`///`) are the documentation of a type or a field. Ziggy 0.3.0 accepts them
  on fields and on the first type of the file only. Ziggy schema has no other comments.
- **Constraints** that a type can't say, such as a string that must not be empty, are kept as a
  doc comment of the field, `/// constraint: minLength 1`, or `/// constraint: items minLength 1`
  for the items of a list. Nothing checks them.
- **As JSON Schema** (the JSON form, and what the runtime checks with): a struct is an object
  with `properties`, `required` for each field that isn't `?T`, and `additionalProperties`
  `false`; a union is an `enum` of its cases' names; `?T` also admits null; `[]T` is an array
  with `items`, `{:}T` an object with `additionalProperties`. A doc comment is
  a `description`, without its constraint lines.

## 2. Names and targets

- **View, route and operation names** are `PascalCase` segments joined by dots, such as
  `NotesView`, `Prompt.DeleteNote` or `Op.SaveNote`. They share one namespace. By convention,
  operations start with `Op.` and routes end in `.Route` or start with `Prompt.`.
- **Action names** are lowerCamel segments joined by dots, such as `note.save` or `dismiss`.

A **target** says where to go next. It can be any of these:

- a view name: Show the view, following the stack rules in section 3
- a route name: Evaluate the route, then continue with its result
- an operation name: Run the operation, then continue with its `then` or its error route
- `"back"`: Close the top view. The bottom main view is never closed
- `"home"`: Close everything above the main view
- `"stay"`: Show the top view again (for example after an operation that changed its data)
- `"quit"`: End the session
- `.{ .replace = T }`: Close the top view unless it's a main view, then continue with `T`. Used
  when a result dialog takes the place of the dialog that caused it (a sync conflict)

## 3. Views and the view stack

```ziggy
"CreateNoteDialog": .{
    .kind = "dialog",
    .comment = "New note in the current folder.",
    .form = "CreateNoteDialog",
    .actions = {
        "dialog.submit": .{ .do = "Op.CreateNote", .validForm = true },
        "dialog.cancel": .{ .do = "back" },
    },
},
```

- `kind`: `main`, `dialog`, `foldout`, `popover` or `menu`. Determines the stack behaviour (below)
- `actions`: The actions this view accepts (section 3.1). Every view other than a main view needs at
  least one action, so it can be left
- `global`: `true` to also accept the top-level `global` actions. If a view and `global` define the
  same action, the view's version wins
- `form`: A form id. While the view is open, the core publishes `$.forms.<id>` (section 8)
- `params`: The type of the params the view holds (section 3.2). Without it the view holds none
- `viewModel`: The type of the view model (section 3.4). Without it the view model is `{}`
- `lists`: The long lists of the view model that `slice` reads, each with the type of its items
  (section 3.4). Without it the view has none
- `requires`: `.{ .holds = condition, .otherwise = target }`: the view is shown only while the
  condition holds (section 3.3)
- `comment`: Free text

The runtime keeps a **stack** of open views, each with its **params**. The bottom of the stack is
always a main view. Showing a view changes the stack according to its kind:

- `main`: Replaces the whole stack
- `dialog`: Closes transient views (foldouts, popovers, menus) on top, then opens on top. If the
  dialog is already on top, it stays as it is
- `foldout` (rank 1), `popover` (rank 2), `menu` (rank 3): Transient views. Closes transient views
  on top whose rank is the same or higher, then opens on top. So a menu can open over a foldout,
  while a second foldout replaces the first

For each view opened or closed the runtime calls the app core's `on_open(frame)` and `on_close(frame)`. The core
uses these to set up and discard per-view state, such as a dialog's form.

### 3.1 Actions

```ziggy
"notes.item.select": .{
    .do = "Op.LoadNote",
    .when = { "Variable": "$.notebook.isOpen", "BooleanEquals": true },
    .payload = "NoteId",
},
```

- `do`: Required. The target to go to
- `when`: A condition (section 6). The action is **available** only while it holds. It may read the
  live state, `$.view` (the top view's name) and `$.params` (the top view's params)
- `validForm`: `true` means the action also needs `$.forms.<form of this view>.valid` to be `true`.
  A missing form counts as invalid
- `payload`: The type of the action's payload, a struct. Without `payload`, the action takes no
  payload. The type can't be called `none`
- `params`: Constant fields added to the action's context (section 3.2), e.g. `{ "format": "pdf" }`.
  Lets two actions share a dialog
- `drop`: Names of the view's params that this action leaves out of its context (section 3.2)
- `then`: Only allowed when `do` is an operation. Replaces that operation's `then` for this action,
  e.g. a link in Settings that opens a browser but keeps Settings open

**Availability** depends only on the action's definition and the current state. An action is
available if four things hold:
1. The top view, or `global` for a global view, defines it.
2. Its `when` holds, if it has one.
3. Its form is valid, if it has `validForm`.
4. No request in flight keeps it out (section 5.2).

Availability never depends on the payload. Shells grey out unavailable actions using the same
check, `Runtime.is_available(action)`, or read `actions` from the `Shown` event.

**Sending** an action, `send(action, payload)`, works like this:
1. The action is rejected, and nothing happens, if it isn't available or the payload isn't a
   value of its type. The result is a `Rejected` event that gives the reason.
2. Otherwise the current error is cleared, `params` is merged into the payload, and the runtime
   resolves `do` until a view is shown, the session ends, or the machine fails.

### 3.2 Params

Params carry context from one view to the next, such as the note a context menu was opened on.

```ziggy
"NoteContextMenu": .{ .kind = "menu", .params = "NoteId", .actions = { … } },
"ConfirmDeleteNoteDialog": .{ .kind = "dialog", .params = "NoteTitle", .actions = { … } },
```

- **Context.** Each action has a context: the top view's params without the ones the action lists
  in `drop`, plus the action's `params`, plus its payload. Later ones win. The context stays the same while the action is resolved, through
  routes, operations and their error routes.
- **Declaring.** A view or an operation declares the params it holds with `params`, a struct like
  `payload`, here `struct NoteTitle { id: bytes, title: ?bytes }`.
- **Scoping.** A view that opens takes only its declared fields from the context, and an
  operation's `OpCall.params` holds only its declared fields. Everything else is dropped. A
  view or operation without `params` holds none, so a main view doesn't carry the context of the
  menu or dialog the user came from.
- **Dropping.** An action lists params in `drop` when the view it leads to declares the same name
  but means something else. `MoveNoteDialog` holds the `folder` to move into. Its `folder.new.open`
  drops it, so `CreateFolderDialog`, whose `folder` is the parent, creates the folder at the top
  level, not inside that one.
- **Required params.** The checker makes sure every param that isn't `?T` is supplied on every way
  that leads to the view or operation (section 9). An action that only makes sense with an optional
  param says so in its `when`, e.g. `{ "Variable": "$.params.folder", "IsPresent": true }`.
- **One type per name.** A param or payload field has the same type wherever its name appears in
  the machine, up to `?`: `id: bytes` in one view and `id: ?bytes` in another is fine, `id: int`
  is not. They are fields of one context.

For example, `notes.item.contextMenu {id}` opens `NoteContextMenu`, which holds `{id}`. Its
`note.delete` opens `ConfirmDeleteNoteDialog`, which also declares `id`, and the submit hands
`{id}` to `Op.DeleteNote`. Going from the menu to `TrashView` drops `id`, because that view
doesn't declare it.

### 3.3 Requires

A view can name what it rests on. When that is gone, the machine leaves the view by itself:

```ziggy
"TrashView": .{
    .kind = "main",
    .requires = .{
        .holds = { "Variable": "$.notebook.hasTrash", "BooleanEquals": true },
        .otherwise = "NotesView",
    },
    .actions = { … },
},
```

- `holds` is a condition (section 6). It may read the live state, `$.view` and `$.params`.
- `otherwise` is `back`, `home` or a view without required params. A main view names a view.
- The runtime checks the top view before every `Shown` event: after an action, a result, a
  `notify`. If `holds` is false it goes to `otherwise` and checks again, so a view whose
  requirement doesn't hold is never shown; opening one leads straight to its `otherwise`.
- Only the top view is checked. A view lower in the stack is checked when it is on top again.
- Nothing moves while the machine waits for a blocking request; the check runs when it ends.
- The stack changes, so the revision changes: what the shell sent for the view that was left is
  stale (section 10).

Use it for views that an outside change can pull the ground from, such as a trash emptied on
another device.

### 3.4 View models and lists

```ziggy
"NotesView": .{
    .kind = "main",
    .viewModel = "NotesModel",
    .lists = { "notes": "NoteInfo" },
    .actions = { … },
},
```

The app core builds a view model for the top view, `view_model(frame)`, and the shell renders it.
`viewModel` is its type, a struct like `params`; `NotesModel` is in the example of section 1.3. A
view model carries only the first part of a long list; the shell reads the rest with
`slice(list, offset, limit)`, which returns the items in that window. `lists` names those lists
and gives the type of their items.

- **Checking.** The view model and the items are built by the app core, so a mismatch is a bug in
  it. The runtime checks them where it checks the live state (section 7): in debug builds, tests
  and simulations. A view model that doesn't match fails the machine, and so do items that don't
  match: `Failed` with the error `Internal`.
- **Lists.** `slice` for a list that the top view doesn't name in `lists` is refused for that call
  (`NoSuchList`), as is one the app core has no items for.
- **One item type per name.** A list has the same item type in every view that names it
  (section 9).

## 4. Routes

A route is a decision with no side effects. Confirmation prompts and buttons whose effect depends
on the state or the settings are routes.

```ziggy
"CloseNote.Route": .{
    .cases = [
        .{ .when = { "Variable": "$.editor.hasUnsavedChanges", "BooleanEquals": false }, .do = "Op.CloseNote" },
        .{ .when = { "Variable": "$.settings.closeBehavior", "StringEquals": "ask" }, .do = "UnsavedChangesDialog" },
    ],
    .otherwise = "Op.SaveAndCloseNote",
},
```

Cases are checked in order, and the first one that matches wins; if none matches, `otherwise`
applies. A route's conditions can read more than an action's `when`: the live state, `$.view`,
`$.params`, `$.payload` (the current action's payload) and `$.error`. An action's payload type
can differ by view, so `$.payload.x` reads `x` of whichever type the payload is, and finds
nothing in one without it.

## 5. Operations and errors

```ziggy
"Op.Sync": .{
    .comment = "Upload local changes and download the server's.",
    .then = "back",
    .errors = { "Sync.Conflict": "SyncConflictDialog", "Auth.Required": "SignInDialog" },
},
```

The runtime is pure, so it doesn't run operations itself. When it reaches one, it builds an
`OpCall` (the operation name, the user's action, its payload, the merged params, and the view
stack) and hands it to the app core. The app core turns it into **one effect request**, or into
none:
- **One request.** Whoever drives the runtime runs it and reports back with `resolve(id, …)`.
  What the machine does meanwhile depends on the operation's `mode` (section 5.2).
- **No request.** If the app core needs no IO, it applies the operation immediately.
- **An early failure.** The app core raises an error before any request, e.g. `Form.Invalid`.

The executor's result goes to the app core's reducer, which updates the model the machine reads.

- **On success**, the runtime continues with the action's `then` if it has one, otherwise with the
  operation's `then`. A blocking operation does that when the result arrives; the other modes do
  it when the request starts.
- **On failure**, the error has a name, such as `Sync.Conflict` or `Form.Invalid`. It may come
  from the executor, or from the app core before any request. The runtime picks the first target
  it finds, in this order:
  1. the operation's entry for that error name
  2. the operation's `"*"` entry
  3. the top-level `errors` entry for that error name
  4. the top-level `"*"` entry

  If none exists, the session fails with `Failed`, because that's a bug in the machine. An
  unexpected crash in an executor, or in the app core while it builds a request or applies an
  outcome, is routed as the error `Internal`.
- **The error itself**, `{name, cause}`, is attached to every `Shown` event until the user's next
  accepted action clears it. A dialog that a failure leads to, such as `ErrorDialog`, therefore
  receives the error, and a handled error never leaks into later views.

**More operation keys:**

- `mode`: `blocking` (the default), `detached` or `concurrent` (section 5.2)
- `params`: The type of the params the operation reads from the action's context, a struct
  (section 3.2). Without it `OpCall.params` is empty
- `cancellable`: `true` means the user may cancel the request while it runs. The executor then fails
  it with the error `Cancelled`, which is routed like any other error
- `request`: The type of the request payload. The runtime checks it before the request leaves the
  core; a mismatch is the error `Internal` and no request is made
- `result`: The type of a successful result. The runtime checks it on `resolve`; a mismatch is
  the error `Internal` and the result isn't applied
- `subject`: The type of the request's subject, what it acts on (section 10). Without it the
  subject is null. The app core builds it, so it is checked where the live state is (section 7):
  a mismatch fails the machine
- `progress`: The type of the data a progress report of its request carries. Without it a report
  carries none. The data comes into the core, so it is checked like a payload: a report that
  doesn't match is `Rejected`. The prototype passes the data of an operation without `progress`
  on as it is

Any request in flight can report `progress(id, data)`, which the app core folds into its view
models. `progress`, `cancel` and `resolve` for a request that is no longer in flight are ignored.

### 5.1 Tasks

```ziggy
.tasks = {
    "AutoSync": .{
        .op = "Op.Sync",
        .when = { "Variable": "$.account.signedIn", "BooleanEquals": true },
    },
},
```

- **Starting.** The host starts a task with `start_task(name)`, typically from a timer. The task
  runs its operation as a **concurrent** request (section 5.2), whatever the operation's `mode`. It is rejected if its `when` doesn't hold
  (`when` may read live state and `$.view`) or if it's already running.
- **Never navigates.** The result or error goes to the app core's reducers only. The
  operation's `then` and `errors` aren't used, and the top view is shown again.
- **Errors** are the app core's business. It can show them as a notice in the view model, for
  example, rather than as a dialog. A crash in the app core while it builds the request or applies the result is the
  error `Internal`, handed to `apply_error` like any other. The same holds for the outcome of a
  concurrent operation.

### 5.2 Modes

```ziggy
"Op.Sync": .{ .mode = "detached", .then = "back", .errors = { "Sync.Conflict": "SyncConflictDialog" } },
"Op.LoadNote": .{ .mode = "concurrent", .then = "back" },
```

An operation's `mode` says what the machine does while its request runs:

- `blocking`
  - Actions meanwhile: All rejected as busy, except an action whose `do` is `quit`
  - `then`: Followed when the result arrives
  - Success: Reducer, then `then`
  - Failure: Reducer, then the error route
- `detached`
  - Actions meanwhile: Allowed, except those that could start a blocking or detached operation
  - `then`: Followed when the request starts
  - Success: Reducer; the top view is shown again
  - Failure: Reducer, then the error route, from whatever is shown by then
- `concurrent`
  - Actions meanwhile: Allowed, except while a blocking request is pending
  - `then`: Followed when the request starts
  - Success: Reducer; the top view is shown again
  - Failure: Reducer only; the top view is shown again

- **One slot.** Blocking and detached operations share one slot: while one is in flight, no
  other can start. An action *could start* one if its `do` leads to one before a view is shown.
  Routes count with every case, and a concurrent operation counts with its `then`. Such actions
  are unavailable while the slot is taken, so a rejected action never leaves anything half done.
- **Latest wins.** Starting a concurrent operation again replaces its request in flight. The
  result of the older request is ignored when it arrives. Requests started by tasks aren't
  replaced.
- **Errors before the request** (the app core raises, or the request doesn't match its type)
  follow the error route at once in every mode.
- **An operation without a request** is applied at once in every mode. Mark it `concurrent`, so
  it stays available beside a detached operation.

A detached operation's origin view may be gone when it ends, so the checker restricts it
(section 9): its `then` can't lead to another blocking or detached operation, and its error
routes, including the top-level `errors`, can't be `back`, `home` or `.{ .replace = … }`.

### 5.3 Error data

```ziggy
.errorData = {
    "Sync.Conflict": "NoteId",
},
```

An error may carry data for the app core's `apply_error`, such as the note a sync conflict is
about. `errorData` declares its type once per error name, because an error name such as
`Auth.Required` is raised by many operations and means one shape of data in the whole machine.

- **Checking.** The runtime checks the data of an error whose name is declared when it arrives:
  from the executor on `resolve`, or from the app core's `prepare`. Data that doesn't match,
  including none, is a bug in whoever raised it: the failure becomes the error `Internal`, as a
  result that doesn't match its type does.
- **Undeclared names.** An error whose name `errorData` doesn't declare may carry any data,
  unchecked.
- **The runtime's own errors** carry no data, so `errorData` can't declare `Internal`, `Busy`,
  `Superseded` or `Cancelled`.

## 6. Conditions

A condition is a dictionary. It is either a **comparison** or a **combinator**.

A comparison has a `Variable` (a path such as `$.sync.status`) and exactly one operator:

- `StringEquals`: is that string
- `StringMatches`: is a string matching the pattern; `*` matches any run of characters, `\*` a
  literal star
- `NumericEquals`, `NumericLessThan`, `NumericLessThanEquals`, `NumericGreaterThan`,
  `NumericGreaterThanEquals`: is a number comparing that way
- `BooleanEquals`: is that boolean
- `IsPresent`: exists and isn't null (`true`), or doesn't (`false`)
- `IsNull`, `IsString`, `IsNumeric`, `IsBoolean`: has (`true`) or hasn't (`false`) that type; a
  union's case is a string

A combinator holds a list or a single condition:

| Combinator   | Holds when                        |
| ------------ | --------------------------------- |
| `And: [ … ]` | every condition in the list holds |
| `Or: [ … ]`  | at least one holds                |
| `Not: { … }` | the condition doesn't hold        |

```ziggy
{
    "And": [
        { "Variable": "$.account.signedIn", "BooleanEquals": true },
        { "Not": { "Variable": "$.sync.status", "StringEquals": "busy" } },
    ],
}
```

A value of the wrong type never matches. For example, `StringEquals` on a boolean is false. A
comparison on a **missing variable is false**, so missing data disables an action rather than
crashing the UI. The check of the live state against its type (section 7) catches the bugs this
could hide.

A `?T` that is null and one left out are the same (section 1.3): the variable exists and is
null. So `IsNull: true` holds for `$.repo.operation` when `repo` exists and `operation` is null or
left out, and is false when `repo` itself is missing.

`uim-gen` writes the conditions as Zig code over the machine's Zig types (`conditions` in the
generated file), so a path is resolved when the core is compiled.

## 7. Live state

`state` names the struct of the data the core publishes, such as `$.account`, `$.notebook`,
`$.editor`, `$.settings` and `$.forms`.
- **Loading:** the checker makes sure every variable used in a condition exists in this type: a
  field of a struct, through `?T`, or any key of a `{:}T`.
- **Running:** the prototype's runtime can check what the app core builds against the machine's
  types: the live state each time it evaluates something, every view model, the items of a list
  and the subject of every request (`check_app`, on by default). The Zig runtime works on the
  machine's types as Zig types, so the compiler has checked them.
- **Reserved names:** `view`, `params`, `payload` and `error` can't be fields of the state's
  struct; the runtime adds them.

### 7.1 Invariants

```ziggy
.invariants = {
    "ConflictsNeedAccount": .{
        .comment = "Conflicted notes exist only while signed in.",
        .holds = {
            "Or": [
                { "Not": { "Variable": "$.notebook.conflictedNotes", "NumericGreaterThan": 0 } },
                { "Variable": "$.account.signedIn", "BooleanEquals": true },
            ],
        },
    },
},
```

An invariant is a named condition (section 6) that must hold after every message the core
handles. It may read the live state and `$.view`. The runtime doesn't enforce invariants; it
reports the ones that don't hold with `violated_invariants()`, and the project's simulation tests
check that after every message.

An invariant can only say what a condition can say about the live state. "If A then B" is written
as `Or: [Not A, B]`. A rule that compares two values, looks into a list, or needs the outside
world itself belongs in the project's simulation code.

### 7.2 Notifications

```ziggy
.notifications = {
    "watcher": "NotebookStatus",
    "appActivated": "Nothing", // struct Nothing {}
},
```

A change from outside, such as a file watcher, reaches the app core with `notify(kind, data)`.
`notifications` declares each kind with the type of its data. The data comes into the core,
so the runtime always checks it, like a payload: a kind that isn't declared, or data that doesn't
match, is `Rejected` and reaches no hook. A kind's name is a lowerCamel dotted name, like an
action's.

## 8. Forms

```ziggy
.forms = {
    "CreateNoteDialog": "NoteFields", // struct NoteFields { title: ?bytes, pinned: ?bool }
},
```

Form rules live in the core's view models, which every shell shares, not in the machine.
1. **Editing:** field edits go to the app core with `edit(form, fields)`. They are not actions,
   and they are refused if no open view has the form. `forms` declares the type of the fields an
   edit of each form sends, a struct like a payload. An edit sends the fields that changed, so a
   field is usually `?T`. The runtime always checks the fields and refuses an edit that doesn't
   match; a form `forms` doesn't list takes no fields.
2. **Publishing:** after each edit the core publishes `$.forms.<FormId> = {valid, errors, hints}`.
   The values stay in the app core, which shows them through the view model.
3. **Gating:** the machine only reads `valid`, through `validForm` on the actions that submit.
4. **Re-checking:** the operation behind a submit validates again, because the world can change
   while a dialog is open. If that check fails it raises `Form.Invalid`, which is routed to
   `"stay"`: the dialog stays open, the input is kept, and the error is shown.

A multi-step flow has one form, and therefore one validity flag, per step. The forms are the
fields of the struct of the state's `forms`, and each key of `forms` must be one of them.

## 9. Checks

`uim.py check`, `Machine(...)` and `uim-gen` reject a machine that has any of these problems:
- It doesn't have the structure this document describes; for the JSON form that is
  `ui-machine.schema.json`. `uim-gen` also rejects a file that isn't valid Ziggy or that uses what
  section 1.1 doesn't allow, and a types file that isn't valid Ziggy schema or has what section
  1.3 doesn't allow: a type declared inside another, or a union whose cases carry data.
- A name is defined twice, or uses a reserved target word. A task can't have the name of a view,
  route or operation either.
- A target is unknown, or `.{ .replace = … }` is given a reserved word.
- A condition reads a variable that isn't in the state's type, or reads `$.payload` or `$.error`
  where they aren't available (in `when`).
- A `when` reads a `$.params` name that the view doesn't declare. For a global action, at least
  one global view must declare it.
- A view or operation can be reached without one of its required params. A param counts as
  supplied if the view the action is sent in requires it and the action doesn't drop it, if the
  action sets it in `params`, or if the action's payload requires it. `start` and tasks supply none.
- A constant in an action's `params` doesn't match the type of the param it reaches. A payload
  field that the payload requires overrides a constant.
- Two params or payload fields of the same name have different types, other than `?` (section
  3.2). `uim.py check` doesn't check this; it rejects a payload field or param of the view whose
  type admits a value the receiver's type refuses. Where a field is `{}`, only its runtime can
  tell (the error `Internal`).
- Two lists of the same name have different item types (section 3.4). `uim.py check` doesn't
  check this.
- An action drops a param that its view doesn't declare.
- A view's `requires.otherwise` isn't `back`, `home` or another view; it is `back` or `home` on a
  main view; or it names a view with required params.
- `validForm` is used on a view without a form or on a global action, or a view's `form` or a key
  of `forms` isn't a field of the state's `forms`.
- A list name of a view's `lists` or a kind of `notifications` isn't a lowerCamel dotted name.
- `then` is used on an action whose `do` isn't an operation.
- A view other than a main view has no actions.
- A task's `op` isn't an operation, or its `when` reads something it may not.
- An invariant reads a variable that isn't in the state's type, or one that isn't available to it.
- A detached operation's `then` leads to a blocking or detached operation, or one of its error
  routes closes a view (section 5.2).
- The machine names a type that the types file doesn't declare, or a union where it needs a struct
  (section 1.3). A type has a list of lists, a list of `?T`, or a map of a list, a map or a `?T`
  (section 1.3). In the JSON form: a `$ref` in a schema (`state`, a payload, `params`, a view
  model, the items of a list, an operation's `request`, `result`, `subject` or `progress`, error
  data, the
  data of a notification, or the fields of a form) can't be resolved.
- An error name in `errorData` isn't a PascalCase dotted name, or is one the runtime or the host
  raises itself (section 5.3).
- In the JSON form, a schema uses a keyword the prototype's validator doesn't check. The validator
  checks `type`,
  `const`, `enum`, `properties`, `required`, `additionalProperties`, `propertyNames`, `items`,
  `minItems`, `minLength`, `minimum`, `maximum`, `minProperties`, `maxProperties`, `anyOf` and
  `$ref`; annotations such as `title`, `description` and `default` are allowed. A number without a
  fractional part, such as `3.0`, is an `integer`.
- A view, route or operation can't be reached from `start` or from a task.

Both checkers report a problem as `location: message`, where the location is a path into the
machine file such as `$.views.Home.actions.open`, and they use the same text for it. The
exceptions are a file that doesn't have the structure of the format, and the reason a constant
doesn't match a type: there each checker words its own message. Reachability is only checked on
a machine without other problems, detached operations after that, and params last.

## 10. Runtime contract

These are the events the runtime produces, in the reference runtime's names:

- `Shown(view, kind, params, stack, error, view_model, actions, busy, running, revision)`: The top
  view changed, was shown again, or its data changed. Render `view_model` (section 3.4) and enable
  exactly `actions`. `revision` changes whenever the view stack changes. `busy` names the blocking operation
  the machine waits for; then `actions` holds at most actions that quit. `running` lists every
  request in flight with its `mode`, `cancellable` and `cancelling`
- `Waiting`: The machine waits for a blocking request and no view is open yet, as it can at
  `start`. There is nothing to show
- `Rejected(action, reason)`: The action, edit, notification or progress report was refused
  and nothing ran: not available, an invalid payload, fields or data, an unknown notification kind,
  busy, or stale
- `Finished`: `quit` was reached
- `Failed(error, cause)`: The machine is broken: an error with no route, a view opened with a param
  of the wrong type, more than 1000 steps through routes and operations in one message (also when
  an error route leads back to the operation that failed), a view whose `requires` doesn't hold
  with no view below it to go back to, or an app core that broke its contract (below). Every later
  message returns the same event

The runtime has this API:
- `start()` begins.
- `send(action, payload, revision)` delivers a user action.
- `edit(form, fields, revision)` reports edited form fields and shows the top view again. Fields
  that don't match the form's type are refused (section 8).
- `resolve(request_id, result=… | error=…)` reports an effect's outcome.
- `take_started()` returns the requests started since the last call that are still in flight, in
  any mode; one that a newer request already replaced isn't included. Every request leaves the
  runtime this way. The driver calls it after every message, runs each `request` (id, op,
  payload, subject, mode, cancellable) and reports back with `resolve`. Over the C ABI a request
  without an executor in the core is passed to the effect callback.
- `notify(kind, data)` reports a change from outside, such as a file watcher. A kind the machine
  doesn't declare, or data that doesn't match its type, is refused (section 7.2).
- `refresh()` shows the top view again.
- `available_actions()` and `is_available(action)` report what can be done in the top view.
- `violated_invariants()` names the machine's invariants that don't hold right now.
- `start_task(name)` starts a background task.
- `progress(request_id, data)` reports progress for a request in flight. Data that doesn't match
  the operation's `progress` type is refused (section 5).
- `cancel(request_id)` marks a cancellable request as cancelling; the host then tells its executor.
- `slice(list, offset, limit, revision)` returns the items of a window of a long list in the top
  view's view model (section 3.4), or nothing if it is stale. A list the view doesn't declare, or
  the app core has no items for, is refused for that call only (`NoSuchList`): the shell may ask by
  a name that is out of date. It is a view-model call, so
  it does no IO and the machine doesn't change state.

**Outside a session.** A message before `start` is a bug in the caller (`NotRunning`), and so is
an action or a task after `quit`. After `quit`, `notify`, `refresh`, `edit` and `progress` return
`Finished` and call no hook. `slice` returns nothing outside a session.

**Stale messages.** `send`, `edit` and `slice` take the `revision` of the `Shown` event the shell
acted on. If the view stack has changed since, the message may be meant for a view that is no
longer on top, so it is refused: `Rejected` with a reason that starts with `stale`. New data in
the same views doesn't change the revision.

The project supplies an `App` with these hooks; none of them may do IO. No exception leaves
the runtime:
- In `prepare`, `apply` and `apply_error` an exception is the error `Internal` of that operation.
  If `apply_error` raises while handling an error, the machine fails.
- In every other hook an exception fails the machine: `Failed` with the error `Internal`. So does
  a live state, a view model, a subject or the items of a list that don't match their type,
  where the runtime checks them (section 7). The one exception is `NoSuchList` from `slice`,
  which the runtime passes to the caller of `slice`.

Calls and requests:
- A call carries the id of the request it makes (`call.id`), so the app core can keep what it
  knows about a request under that id.
- Every call that `prepare` built a request for ends in exactly one `apply` or `apply_error`. A
  concurrent request that a newer one replaced ends with the error `Superseded`.
- `subject(call)` says what the request acts on, for example which notebook. The runtime
  passes it on as `request.subject` and doesn't read it, but checks it against the operation's
  `subject` type (section 5). An executor acts on the subject and
  never on whatever is current when the request reaches it.

The hooks:
- `state()`
- `prepare(call)`
- `subject(call)`
- `edit(form, fields)`
- `apply(call, result)`
- `apply_error(call, error)`
- `view_model(frame)`
- `on_open(frame)`
- `on_close(frame)`
- `on_external(kind, data)`
- `on_progress(call, data)`
- `slice(frame, list, offset, limit)`: the items of the window, as a list; raises `NoSuchList` if
  the view has no such list

The [Zig library](../README.md) implements this contract in Zig names. Over its C ABI every
value with a type is the C struct of its type: the params and the view model of a view, the
items of its lists, the payload of an action, the `request`, `subject` and `result` of an
operation, the data of an error that `errorData` declares, the data of a notification and the
fields of a form. A union crosses as the number of its case. [architecture.md](architecture.md),
section 6.5, says how each type is laid out.
