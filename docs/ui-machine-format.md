# UI machine format

A UI machine describes an app's user interface: its views, the actions each view accepts, and
the routes and operations between them. It is Zig data: a file of the app declares one value of
the type `uim.Machine`, the types of the values the machine describes as plain Zig types, and
its conditions as Zig functions of the variables they read. The app core runs the machine; the
shells use it to know what
to render and which controls to enable. This document specifies the format.

The examples are taken from a notes app that syncs with a server. They are illustrations; the
format gives no name a special meaning. [getting-started.md](getting-started.md) builds a whole
app, a smaller one, from nothing, and is the place to start.

- [architecture.md](architecture.md): How an app is built around a machine: the layers, the
  message cycle, threads, the host and the C ABI
- [hooks.md](hooks.md): Every hook of the app core, with its Zig signature
- [uim/](../README.md): The Zig library: `uim.Compiled` checks a machine at compile time and
  builds what `Runtime(M)` runs

A machine is checked when the core is compiled (section 9): one with a mistake doesn't compile.

1. [Top level](#1-top-level): [syntax](#11-syntax), [types](#12-types), [texts](#13-texts)
2. [Names and targets](#2-names-and-targets)
3. [Views and the view stack](#3-views-and-the-view-stack): [actions](#31-actions),
   [params](#32-params), [requires](#33-requires), [view models and lists](#34-view-models-and-lists),
   [windows](#35-windows)
4. [Routes](#4-routes)
5. [Operations and errors](#5-operations-and-errors): [tasks](#51-tasks), [modes](#52-modes),
   [error data](#53-error-data), [the errors of the machine](#54-the-errors-of-the-machine)
6. [Conditions](#6-conditions): [projections](#61-projections), [relations](#62-relations)
7. [Live state](#7-live-state): [invariants](#71-invariants), [notifications](#72-notifications),
   [sources](#73-sources)
8. [Forms](#8-forms)
9. [Checks](#9-checks)
10. [Runtime contract](#10-runtime-contract)

## 1. Top level

```zig
const uim = @import("uim");

pub const machine: uim.Machine = .{
    .start = .to(.@"Op.LoadAppState"),
    .state = State, // the type of the live state
    .projections = &.{ … }, // facts of the model about a param, each with its answer's type
    .conditions = &.{ … }, // each with the variables it reads
    .holds = conditions, // the namespace of the conditions' functions
    .relations = &.{ … }, // the conditions that always hold: how values of the state go together
    .errors = &.{.{ .name = .any, .do = .to(.ErrorDialog) }},
    .error_data = &.{ … }, // the type of the data of each error name
    .notifications = &.{ … }, // the type of the data of each kind of notify
    .forms = &.{ … }, // the type of the fields of each form
    .texts = texts, // the namespace of the app's constant words
    .windows = &.{ … }, // the kinds of windows, each with its params, its state and its start
    .max_depth = 4, // the most views the stack of one window holds
    .app = &.{ … }, // actions of the app, offered whatever window is in front and with none
    .global = &.{ … }, // actions
    .views = &.{ … },
    .routes = &.{ … },
    .operations = &.{ … },
    .effects = &.{ … },
    .turns = &.{ … }, // what effects of calls of different subjects touch one at a time
    .tasks = &.{ … },
    .sources = &.{ … },
    .at_quit = .@"Op.SaveNotebooks", // the operation a quit runs first
    .app_error_model = AppErrorModel, // what a shell shows of the app's error
    .sometimes = &.{ … }, // what the app core states is sometimes so, which a session must reach
};

/// The machine as the core runs it.
pub const M = uim.Compiled(machine);
```

- `start` (required): Where the machine starts (a [target](#2-names-and-targets)), usually an
  operation that loads app state. In a machine with `windows` it runs in no window and goes on
  to a target that opens windows; in one without, it is where its one window begins (section 3.5)
- `state` (required): The type of the live state of the app the core publishes, a struct
  (section 7)
- `windows` (optional): The kinds of windows, each with the type of its params, the type of its
  live state and the target a new window of it begins at. A machine without has one kind, `main`,
  whose one window opens at the start and never closes (section 3.5)
- `max_depth` (optional): The most views the stack of one window holds, its main view counted:
  8 where the machine declares none (section 3)
- `app` (optional): The app's actions, offered whatever window is in front and with none, which
  act in no window: the menu bar's items that need no window (section 3.5)
- `views` (required): The screens, dialogs, foldouts, popovers and menus (section 3)
- `conditions` (optional): The conditions the machine names, each with the variables it reads,
  and the reasons it fails for where it names them (section 6)
- `holds` (optional): The namespace of the conditions' functions, one per condition, under its
  name (section 6)
- `holds_of` (optional): The namespace of the conditions' functions as a function of the compiled
  machine, `fn (comptime M: type) type`, which `uim.Compiled` calls with itself: for functions
  typed on `M.View`, `M.Payload` or `M.ErrorInfo` in a file that imports no machine. A machine
  gives `holds` or `holds_of`, not both (section 6)
- `projections` (optional): The projections of the model that take a param, each with the param
  it takes and the type of its answer, which a condition reads and the app core answers
  (section 6.1)
- `relations` (optional): How values of the state go together, each a condition without reasons
  the machine names as always holding, `.{ .always = .name }`: the trial of an action's condition
  leaves out the values they rule out, and the simulator holds them (section 6.2)
- `operations` (optional): Work done by the core, in steps (section 5)
- `effects` (optional): The pieces of IO the steps of the operations ask for, each with its
  types (section 5)
- `turns` (optional): The turns of effects, each a name for what many calls of different
  subjects touch for one step; of the effects that take one turn, one is in flight at a time
  (section 5)
- `routes` (optional): Decision points without side effects (section 4)
- `tasks` (optional): Background tasks, which a source starts, an action or an operation beside
  its target, or a driver with `start_task` (section 5.1)
- `sources` (optional): Where the messages come from that arrive without being asked for, such
  as a watched folder or an interval, each with the kinds it posts and the tasks it starts
  (section 7.3)
- `global` (optional): Actions offered by every view marked `.global = true`: the menu bar,
  toolbar and shortcuts
- `errors` (optional): The error routes every operation but the one a quit runs first falls back
  to last, after its own and those of the kind of the window its call is made in; a call made in
  no window falls back to them alone (section 5)
- `app_error_model` (optional): The type of the model of the app's error, a struct: what a shell
  shows of the error of a call made in no window that no window shows, which the app core's
  `appErrorModel` builds from the operation that failed and the error. Without it a shell shows
  the error's cause (section 3.5)
- `at_quit` (optional): The operation a quit runs first, which saves or asks before the app ends:
  every quit makes a call of it, beside every call, and its `then` is `.quit`. Where it ends
  `Cancelled` the quit is withdrawn, and where it ends otherwise the quit waits for the calls
  that run (section 10). No action, route, `then`, error route or task reaches it
- `error_data` (optional): The type of the data an error carries, by error name (section 5.3)
- `other_errors` (optional): The errors without data and without a route of their own (section 5.4)
- `core_errors` (optional): The errors only the app core raises, which no effect ends with
  (section 5.4)
- `notifications` (optional): The type of the data of each kind of `notify` (section 7.2)
- `forms` (optional): The forms, each with the type of its fields, a struct (section 8)
- `subject` (optional): The type of what a call acts on, one for the whole machine; the calls of
  one subject that write it run one at a time (section 5)
- `settings` (optional): The type of the settings a shell creates a core with, a struct. The C
  ABI hands them to the project; the runtime never reads them. The first line of a log holds
  them as JSON, beside the machine's digest and the build the project names, and a replay makes
  its core from them (architecture.md, section 5.2)
- `texts` (optional): The namespace of the app's words that never change (section 1.3)
- `sometimes` (optional): What the app core's code states is sometimes so, each by its name,
  which the simulation counts as a point some session or journey must reach (section 7.4)

### 1.1 Syntax

The machine is one Zig value, so Zig's compiler checks its shape: a field the format doesn't
have, a value of the wrong type and a missing required field are compile errors.

- **Lists** are slices of structs with a `name`: `.views = &.{ .{ .name = .NotesView, … } }`.
  The order of a list is the order of its ids on the C ABI.
- **Names** of views, routes, operations, effects, turns, actions, tasks, sources, errors, forms,
  lists, conditions and projections are enum literals, where they are defined and where they
  are used: `.NotesView`. A name that isn't a Zig identifier is quoted: `.@"Op.Sync"`. A name
  that isn't defined is a compile error where it is used.
- **Types** are named as Zig types: `.payload = NoteId` (section 1.2).
- **Conditions** are declared in `conditions` with what they read, each a function of `holds`
  or of what `holds_of` gives, and named where they are used: `.when = .isOpen` (section 6).
- **What names the compiled machine** is a function of it: `holds_of` and an operation's
  `keeps_of` take `M`, so the file that holds the functions or the type takes the machine as a
  parameter and imports none, and the machine's file imports it without a loop.
- **Comments** are Zig comments.

### 1.2 Types

The types of the values a machine describes are plain Zig types; the library adds none of its
own.

```zig
pub const NoteId = struct {
    id: []const u8,
};

pub const NotesModel = struct {
    folder: ?[]const u8 = null,
    notes: NoteList,
};

pub const NoteList = struct {
    total: u32,
    /// The first range; `slice` reads the others.
    items: []const NoteInfo,
};

pub const SyncStatus = enum { idle, busy };

pub const Preview = union(enum) {
    empty,
    text: []const u8,
    image: ImageInfo,
};
```

- **Naming types.** Where the machine has a value, it names the type of it: the live state, a
  view's `params`, `view_model` and `lists`, an action's `payload`, an operation's `params`,
  `request` and `keeps`, a kind of window's `params` and `state`, an effect's `request`, `result`
  and `progress`, a source's `request`, the machine's `subject`, `settings` and
  `app_error_model`, and the types of `error_data`, `notifications` and `forms`. The live state,
  params, a kind's state, view models, payloads, the fields of forms, the settings, what an
  operation keeps and the model of the app's error are structs; the others may also be enums or
  tagged unions.
- **What crosses the C ABI** is a type the ABI can lay out: `[]const u8` (a string), an int of
  8, 16, 32 or 64 bits, `f32` and `f64`, `bool`, an enum, a `union(enum)`, a struct of these,
  `[]const T` and `?T`. A struct that holds itself does so through `?*const T` or a list. An
  item of a list is a string, a number, a bool, an enum, a union or a struct: a list of lists or
  of `?T` gets a struct of its own. Any other type, such as an `i128`, a `u7`, a hash map or a
  union without a tag (an `extern` or a `packed` one among them), has no C layout: the C ABI
  and the header refuse it with a compile error (section 9), while the runtime and the
  simulator run on it. The live state and an operation's request don't cross, so they may hold
  anything the runtime runs on. The simulator and a message log copy and hash a call with its
  request, so for them a request is a type `typed.clone` and `typed.hash` take: no hash map, no
  union without a tag, no `std.mem.Allocator`, no `*anyopaque` and no function pointer, no slice
  or array with a sentinel, and no `std.ArrayList`, whose items a request holds as a slice.
- **A tagged union** is a value that is one of several things, each with its own data, such
  as a preview that is empty, a text or an image. It stands where an enum may: as a field, as
  the item of a list, and as a whole value where the machine doesn't ask for a struct.
  A case holds no value (`void` or a struct without fields), or a string, a number, a bool, an
  enum, a struct or a union, or a `*const T` of a struct or a union, through which a union may
  hold itself. A case that is a list or a `?T` gets a struct of its own, and a case can't be
  called `tag`, which its C struct holds.
- **An int keeps its width.** A `u32` crosses as a `uint32_t`, so a type can say that a number
  is never negative or fits in 32 bits.
- **A map** is a list like any other: a slice of a struct of a key and a value.
- **`?T`** may be null, and has `= null` as its default so that a value can leave it out. Every
  other field must be there.
- **What a type can't say,** such as a string that must not be empty, the app core checks.
- **A doc comment is the header's comment too:** the `///` above a type that crosses, above a
  field, a case and a word of a case (section 1.3) stands above the same thing in the header,
  so a shell's author reads what the type's author wrote. A type a function makes, such as
  `List(u8)`, has none.

### 1.3 Texts

What an app says to its user is the same on every platform, so it is written in the core:

```zig
pub const texts = struct {
    pub const trash = "Trash";
    pub const empty_trash = "Empty Trash";
};

pub const SortOrder = enum {
    newest,
    oldest,

    pub fn text(order: SortOrder) []const u8 {
        return switch (order) {
            .newest => "Newest first",
            .oldest => "Oldest first",
        };
    }
};
```

- **A text that never changes** is a public constant of the namespace `texts`: a `[]const u8`
  or a string literal of UTF-8 without a zero byte. `M.texts` is the namespace, for a view
  model, a test and the app core, and the header has a string constant `<P>_TEXT_<name>` for
  each.
- **A case of an enum has a text** if an enum among the types that cross declares
  `pub fn text(value: @This()) []const u8`. The header has `<p>_<Enum>_text(value)`, which
  returns the text of the case and `NULL` for a value that is no case, so a shell switches over
  no case to show it.
- **A case of a tagged union has a text** if the union declares
  `pub fn text(tag: std.meta.Tag(@This())) []const u8`: the text of a case doesn't depend on
  its value. The header has `<p>_<Union>_text(tag)`, which takes the tag.
- **A case has other words beside its text,** one per public function of its enum that takes
  the case alone and returns a `[]const u8`, such as `pub fn help(value: @This()) []const u8`
  for the help of a control, and of its union that takes the tag so. The header has
  `<p>_<Enum>_<word>(value)` for each, as it has `<p>_<Enum>_text`: a shell picks no constant
  text by the case. A function that takes more than the case, or returns something else, is no
  word, and the core keeps a string of a case that is no word of the app, such as an argument
  of a command line, off the types that cross.
- **A field of a form has a label** if the form's fields type declares
  `pub fn label(field: std.meta.FieldEnum(@This())) []const u8`, the same idiom over the
  fields of the form, and other words by the same rule, such as a `placeholder` (section 8).
- **A text with values in it** is a function of the app core, and a view model carries its
  result: the header has no template, and a shell substitutes nothing.
- **What a call in flight is doing** is the `doing` of its entry in the event's `running`,
  which the app core's `doing` hook words, step by step, once per event ([hooks.md](hooks.md)).
- **The words of a platform**, such as the items of its standard menus or what it calls its
  file manager, stay in its shell.

## 2. Names and targets

- **View, route and operation names** are `PascalCase` segments joined by dots, such as
  `NotesView`, `Prompt.DeleteNote` or `Op.SaveNote`. They share one namespace. By convention,
  operations start with `Op.` and routes end in `.Route` or start with `Prompt.`.
- **Effect names** are `PascalCase` segments joined by dots too, in a namespace of their own,
  such as `Note.Write`; by convention the first names what the effect acts on. No effect is
  called `done` or `fail`, which `step` answers with, and an operation that asks (section 5)
  lists none called `ask` or `asked`, its question in `step`.
- **Turn names** are `PascalCase` too, in a namespace of their own, such as `Library`: the
  thing the effects that take the turn touch.
- **Kinds of windows** are `PascalCase`, in a namespace of their own, such as `Notebook`.
- **Action names** are lowerCamel segments joined by dots, such as `note.save` or `dismiss`.

A **target** says where to go next. It can be any of these:

- `.to(.Name)`: A view, a route or an operation by its name. A view is shown, following the
  stack rules in section 3. A route is evaluated, and the machine continues with its result. An
  operation is run, and the machine continues with its `then` or its error route
- `.back`: Close the top view. The bottom main view is never closed
- `.home`: Close everything above the main view
- `.stay`: Show the top view again (for example after an operation that changed its data)
- `.quit`: End the session, once the calls that run have ended (section 10)
- `.replace(.Name)`: Close the top view unless it's a main view, then continue with the view,
  route or operation of that name. Used when a result dialog takes the place of the dialog that
  caused it (a sync conflict)
- `.open(.Kind)`, `.openAt(.Kind, target)`, `.openEach(.Kind)`, `.openWith(.Kind, target)`,
  `.reopen(.Kind)`, `.reopenWith(.Kind)` and `.close`: Open a window, bring it to the front, go
  on in it, go on in the window of what a call found, give the window the machine is in other
  params, of the context or of what a call found, and close it (section 3.5)
- `.over(.View, target)`: Show the view as `.to(.View)` shows it, then go on at `target` in the
  same window and message, with the same context, the view now on top (section 3)
- `.answer` and `.cancel`: Only as the `do` of an action of a view an operation asks with
  (section 5):
  hand the call that asked the answer, or cancel it, and close the view
- `.cancelOf(.Op, target)`: Only as the `do` of an action, and of none of a view an operation
  asks with. Cancel each call of the operation made where the action is taken, in its window or,
  for an app action, in none, that is in flight and not cancelling yet, as the driver's `cancel`
  does (section 10), then go on at `target`: `.back` for the Stop of a question before stopping,
  `.stay` for a toolbar button or a menu item. The calls end later, by their routes for
  `Cancelled`; a call whose step waits for the turn of its effect ends at once. The action is
  offered only while there is such a call (section 3.1). The operation is `cancellable`, and
  `target` is no `.answer`, `.cancel` or `.cancelOf` (section 9). The progress's Cancel of a
  shell stays the driver's `cancel` by the call's id

`.back`, `.home`, `.stay`, `.replace`, `.over` and a view act in the window the machine is in.
What runs in no window, the start, the app's actions and tasks and what they lead to, goes on
only to
`.open`, `.openAt`, `.openEach`, `.openWith`, `.quit`, `.stay`, which shows the windows again, a
route or an operation; a `.cancelOf` goes on as its target does.

## 3. Views and the view stack

```zig
// New note in the current folder.
.{
    .name = .CreateNoteDialog,
    .kind = .dialog,
    .form = .CreateNoteDialog,
    .actions = &.{
        .{ .name = .@"dialog.submit", .do = .to(.@"Op.CreateNote"), .valid_form = true },
        .{ .name = .@"dialog.cancel", .do = .back },
    },
},
```

- `name`: Required
- `kind`: `.main`, `.dialog`, `.foldout`, `.popover` or `.menu`. Determines the stack behaviour
  (below)
- `actions`: The actions this view accepts (section 3.1). Every view other than a main view
  needs at least one action, so it can be left
- `global`: `true` to also accept the top-level `global` actions. If a view and `global` define
  the same action, the view's version wins. A global action whose `do` is `.quit` is accepted by
  every view, one without `global` too, so an app names the action that quits once and every
  view takes it, whatever is on top and whatever call blocks. An app that saves or asks before
  it quits puts that in the operation a quit runs first (`at_quit`, section 10), whose call every
  quit makes.
  So is the global action whose `do` is `.close`, the one that closes a window, of which a machine
  has one at most (section 3.5). Every view also accepts the app's actions, where neither its own
  nor a global one it takes has the name
- `form`: The name of one of the machine's `forms`. While the view is open, every `Shown`
  carries the form in the view's entry (section 8)
- `params`: The type of the params the view holds (section 3.2). Without it the view holds none
- `view_model`: The type of the view model (section 3.4). Without it the view has none
- `lists`: The long lists of the view model that `slice` reads, each with the type of its items
  (section 3.4). Without it the view has none
- `requires`: `.{ .holds = .condition, .otherwise = target }`: the view is shown only while
  the condition holds (section 3.3)
- `opens`: `.{ .when = .condition, .in = &.{.Kind} }`: a dialog the model opens where the
  condition holds, in the windows of the kinds `in` names (below)

The runtime keeps a **stack** of open views, each with its **params**. The bottom of the stack is
always a main view. Showing a view changes the stack according to its kind:

- `main`: Replaces the whole stack
- `dialog`: Closes transient views (foldouts, popovers, menus) on top, then opens on top. If the
  dialog is already on top, it stays as it is
- `foldout` (rank 1), `popover` (rank 2), `menu` (rank 3): Transient views. Closes transient views
  on top whose rank is the same or higher, then opens on top. So a menu can open over a foldout,
  while a second foldout replaces the first

**A view and what opens over it, in one step** (`.over`, section 2). A command that shows a view
and opens another over it, as a Search given anywhere in a reader shows the library with the
search over it, is one target:

```zig
// Search, given in a book: the library, with the search over it where the library holds a book.
.{ .name = .@"library.search", .do = .over(.LibraryView, .to(.@"Search.Route")) },
// …
.{ .name = .@"Search.Route", .cases = &.{
    .{ .when = .libraryHasBooks, .do = .to(.SearchPopover) },
}, .otherwise = .stay },
```

- **The order.** The view is shown as `.to(.View)` shows it, by its kind: from a book, the book's
  view closes and the library opens. Then the second target is resolved in the same message and
  window, with the same context, the view now on top: a route's cases read it as the view on top,
  and a view opens over it by its own kind's rules. The shell sees one `Shown` with both. After
  the message, every open view's `requires` is checked as after any (section 3.3), the one opened
  over too.
- **What the second target may be:** a view opened over the first, a route, an operation or
  `.stay`, which shows the first alone; a route whose cases don't hold goes on at its `otherwise`,
  and `.stay` there leaves the view shown alone. It is no target that undoes the first in the same
  message (section 9): `.back`, `.home`, `.replace`, `.quit`, `.close`, a target of the windows, a
  main view, or a view whose kind closes the first as it opens, a dialog over a transient view or
  a transient view over one of its rank or higher; nor a route or an operation that reaches one
  through the cases and `otherwise` of its routes and the `then` of its operations, of every
  mode, a blocking one's once its call ends.
- **Where it stands:** wherever a target that acts in a window stands: an action's `do`, the
  `then` of an action whose `do` is an operation, a route's case and `otherwise`, an operation's
  `then` and its error routes, and the target of an `.openAt` or of another `.over`. As the `then`
  of a concurrent operation both views show when the call is made; of a blocking one, when the
  call ends, and not where it fails. An action whose `do` is an `.over` has no `then`, which needs
  a `do` that is an operation (section 3.1).
- **Params.** Each view takes its declared params from the one context (section 3.2), and every
  way to either supplies those it requires.
- **Errors.** As an error route, both views hold the error, and the `Shown` carries it. An
  operation the second target runs routes its own errors as any call in the window does, with
  the first view under them. Those error routes are not followed by the check above: one that goes
  `.back` or `.home` closes the view the `.over` showed, as it would close any view.

**A view an operation asks with** (an operation's `asks`, section 5) is a dialog that only a
question of a call of that operation opens: no target names it. It opens over the call's window,
on top of whatever is shown, with the params `step` gave, and nothing opens over it while the
call asks. It has an action whose `do` is `.answer` and one whose `do` is `.cancel`; its other
actions stay, quit or close the window; it has no `requires` and takes no global actions but
the ones that quit and close. So it is left only by an answer, a cancel, the end of its call or
with its window.

**A view the model opens** (`opens`) is a dialog that a fact of the model opens, such as a
document changed on disk by another app, which a notification, a source, a task or the result of
work beside the views makes true:

```zig
.{ .name = .ChangedOnDisk, .kind = .dialog, .opens = .{ .when = .changedOnDisk, .in = &.{.Document} }, … },
```

- **When it opens.** After every message, where a `requires` is checked (section 3.3), in each
  open window of a kind `in` names, `in` left out in a machine that names no windows: where a
  view is open, no close waits (section 3.5), no blocking call of the window runs, no question
  of a call is on top (section 5) and no view the model opens is open, the first such view, in
  the order of the machine's views, whose condition holds there opens over whatever is shown, as
  a dialog opens: a menu, a popover or a foldout on top closes, and a dialog on top stays under
  it, with its form. It holds its window's params and nothing else. Where something keeps it
  out, it opens once that ends, if the condition still holds; while the app decides to quit, or
  quits, nothing opens (section 10).
- **Its condition** reads the live state, the window's state and the view on top, and no param,
  params, projection or error. Read with the view open, its view is on top.
- **When it closes.** It `requires` its condition, with `.back`: wherever it is while the
  condition no longer holds, it closes by itself, and a view it opened over itself stays (section
  3.3). So its actions change the model, through an operation, open a view over it, stay, quit or
  close the window. No action of it goes `.back`, `.home` or
  `.replace`s, and no target opens it (section 9): it has no `requires` of its own.

**A stack has a bound the machine declares**:
`max_depth`, the most views the stack of one window holds, its main view counted, 8 where the
machine declares none. Only a dialog opened over a dialog makes a stack deeper, so two dialogs
that each open the other would grow it for as long as they are sent. With the bound, the stacks a
window can hold are a list:

- **A test of the project lists them** (`uim.stacks.expectBounded(M)`, section 9), and fails
  where one is deeper than `max_depth`, naming it. A dialog that opens over the one that led to
  it, where it could take its place with `.replace`, pays for it in depth, and the stack named
  says where.
- **The runtime keeps a stack in an array of `max_depth` views.** A view that would be one more
  fails the machine with `Failed` (section 10).
- **The bound is of what the machine allows, not of what happens:** the list takes every
  condition either way and every error route from every operation, so its deepest stack may be
  one no session reaches.

Each window has a stack of its own (section 3.5). For each view opened or closed the runtime
calls the app core's `onOpen(view, window, params, err)` and `onClose(view, window, params)`,
`err` the error the view holds (section 5). The
core uses these to set up and discard per-view state, such as a dialog's form, which opens with
the params of its view (section 8).

### 3.1 Actions

```zig
.{ .name = .@"notes.item.select", .do = .to(.@"Op.LoadNote"), .when = .isOpen, .payload = NoteId },
```

- `name`: Required
- `do`: Required. The target to go to
- `when`: The name of a condition (section 6). The action is **available** only while it holds.
  It may read the live state, the view and the view's params, wherever the view is in the
  stack. Where it can't hold, as where it reads a param the view doesn't hold, the action is
  never available. Where a condition with reasons gives `.no`, the action is withheld for the
  reason (below)
- `valid_form`: `true` means the action submits the form of this view and needs it to be
  valid: every field is (section 8)
- `payload`: The type of the action's payload, a struct. Without `payload`, the action takes no
  payload. An action of one name takes one payload type, or none, in every view and among the
  global actions (section 9)
- `params`: Constants added to the action's context (section 3.2), e.g.
  `.of(.{ .format = .pdf })`. Lets two actions share a dialog. A constant sets its param to a
  value; it is never null
- `given`: The type of what the app core gives the action, a struct, such as the note selected
  for a menu bar's Delete or the file typed into a dialog for a command that opens another. The
  app core answers it by its `given` hook ([hooks.md](hooks.md)) from its model; the shell sends
  nothing for it. Its fields fill the action's context by their names (section 3.2), and its `when` reads them as
  params (section 6). An action of a view, a global one and an app's may have one; the type is
  that of the action where a view takes it, `M.GivenOf(view, action)`, `void` for nothing, and
  `M.GivenOf(null, action)` for an app's action
- `then`: Only allowed when `do` is an operation, or a `.replace` of one. Replaces that
  operation's `then` for this action, e.g. a link in Settings that opens a browser but keeps Settings open
- `on_edit`: A field of the view's form whose edit sends the action (below). The shell never
  sends it
- `starts`: The tasks the action starts beside its target, where it is taken (section 5.1)
- `stops`: The tasks whose calls the action cancels where it is taken (section 5.1). It changes
  nothing of whether the action is offered

**An action an edit sends.** A read that starts as a field is edited, such as a search that
searches the book open as it is typed, is an action of the view with the form that names the
field in `on_edit`:

```zig
// Query: struct { text: []const u8 }
.{ .name = .FindPanel, .kind = .dialog, .form = .Find, .actions = &.{
    .{ .name = .@"find.text.edited", .on_edit = .text, .do = .to(.@"Op.Find"), .payload = Query },
    .{ .name = .@"find.close", .do = .back },
} },
```

- **The payload is the value edited:** a struct of one field, of the name of the form's field and
  of the type it holds, `T` where the field is `?T`. The runtime fills it from the edit.
- **It is taken in the message of the edit.** An edit that is applied and carries the field takes
  the action after the app core's `edit` hook merged it, as a send takes it: its `when` is read,
  its context made of the window's params, the view's, what the app core gives it, its constants
  and the payload, and its `do` resolved; the edit's event is the event of both. An edit that
  carries two such fields takes their actions in the order of the form's fields. The view that
  takes it is the one nearest the top of the window with the form, wherever it is in the stack,
  and nothing over it closes.
- **Where it isn't available, the edit stands.** Where its `when` doesn't hold, or a call keeps
  the actions of the window out, the edit is applied and nothing is taken, and nothing is
  `Rejected`. An edit the runtime refuses takes nothing, and while the app decides to quit an
  edit takes none.
- **It doesn't navigate.** Its `do` is `.stay`, a concurrent operation whose `then` (its own or
  the action's) stays, or a route whose ways do, so the view typed into stays in front. An error
  of its call at once follows its route, as for any action (section 5.2).
- **The shell never sends it.** It is in no entry's `actions` or `withheld`, a `send` of it is
  rejected as `not_available`, and the header has no `send` of an action that every view takes
  `on_edit` (`M.sentByEditsAlone`). `call.action` names it with its payload, as a send's.
- **The next edit** replaces the call of the one before, of the same subject, which takes no step
  more: latest wins (section 5.2). A read that waits for a pause in the typing waits in its first
  step, with an effect that `uim.host.wait` runs (section 5), which the next edit's call
  replaces while it waits.
- A value a form opens with, from a param or a preset of the model, is no edit and sends
  nothing.

**Availability** depends only on the action's definition and the current state. An open view
offers an action if four things hold, and a fifth for one whose `do` is a `.cancelOf`:
1. The view, or `global` for a global view, defines it.
2. Its `when` holds, if it has one, read with the view's own params, the error it holds and
   what the app core gives an action of it.
3. Its form is valid, if it has `valid_form`.
4. No call in flight keeps it out (section 5.2): it keeps an action out of every open view alike.
5. A call of the operation it cancels is in flight in the window, or in no window for an app
   action, and not cancelling, nor of a window a close waits for.

Each entry of a window's stack in the `Shown` event carries the `actions` its view offers now,
whatever is over it, and `covered`: `none` for the top view, `transient` where only foldouts,
popovers and menus are over it, `dialog` where a dialog is. An action is **available** in a
window, and in its `actions`, where the top view offers it, or where the top view takes no
action of the name and a view under it that only transient views cover offers it. Availability
never depends on the payload. Shells draw each view's controls by the `actions` of its entry; a
test asks the runtime, `Runtime(M).isAvailable(window, action)` for the window's, and
`offeredAt(window, index)` for an entry's.

**Withheld for a reason.** An action of an open view, its own or a global one the view accepts,
whose `when` names a condition with reasons (section 6) that gives `.no` is *withheld*: the
view's entry in the `Shown` event lists it in `withheld` with the reason and `why`, the reason
in the app's words, which the app core's `whyNot` hook says for the action. A shell shows `why`
as the help of the disabled control. No action is both offered and withheld.
Every other action that is not available is in neither list, and nothing says why: one whose
condition names no reasons, or can't hold in the view; one a call in flight keeps out, which
`running` says, whatever its condition gives; one that cancels the calls of an operation with
none to cancel, which `running` says too, whatever its condition gives; and a submit whose form is not valid while its
condition holds, whose fields' errors and hints say why.

**Sending** an action, `send(window, action, payload)`, to a window or to the app with none
(section 3.5), works like this:
1. The action is rejected, and nothing happens, if it isn't available or the payload isn't a
   value of its type. The result is a `Rejected` event that gives the reason (section 10); for
   a withheld action, `not_available` with a detail that names the condition and the reason. A
   submit that is not available only because its form is not valid is not rejected: the form
   refuses it, and the top view is shown again (section 8). In
   the Zig library a payload of the wrong type doesn't compile: `send` takes the action at
   compile time and the payload as `M.PayloadOf(action)`, the one type the action names, `void`
   for none. A driver that gets the action at run time uses `sendAny`, which checks the payload
   against the action, not against the view.
2. Otherwise the current error is cleared, the action's context is made (section 3.2), and the
   runtime resolves `do` until a view is shown, the session ends, or the machine fails.

**Under transient views.** An action the top view of a window doesn't take is taken by the view
nearest the top under it that only foldouts, popovers and menus cover and that offers it: the
runtime closes the views over it, each as `.back` closes a view, and takes the action there, in
the same message, checked against the revision the shell drew. So a click on a button under a
popover closes the popover and does what was clicked, as a platform that lets the click through
draws it. The top view's action wins where both take one name; a view under a dialog takes
nothing. Its context is made with that view's params and what the app core gives an action of
it, as its `when` read them before the views over it closed. A submit there whose form is not
valid closes them too, and the form refuses it.

### 3.2 Params

Params carry context from one view to the next, such as the note a context menu was opened on.

```zig
.{ .name = .NoteContextMenu, .kind = .menu, .params = NoteId, .actions = &.{ … } },
.{ .name = .ConfirmDeleteNoteDialog, .kind = .dialog, .params = NoteTitle, .actions = &.{ … } },
```

- **Context.** Each action has a context: the params of its window (section 3.5), plus the top
  view's params, plus what the app core gives the action (`given`, section 3.1), plus the
  action's `params`, plus its payload, plus the `params` of each way of a route it takes
  (section 4). Later ones win. What the action is given, its constants and its payload name no
  field in common: one value of one name per send. A field it is given as null is null in the
  context, as its `when` read it. An app action's context starts with what it is given. The
  context stays with the action while it is resolved, through routes, operations and their error
  routes, and only a way of a route adds to it.
- **Given.** What the app core gives an action is a value of its model at the send, as fresh as
  a payload: the answer its `when` read where it reads it, asked once per message and kept while
  the live state stands ([hooks.md](hooks.md)). So a command of a menu bar, a toolbar or a key acts on what
  is selected, with the condition and the dialog of the item's context menu, and a dialog hands
  what was typed into it to the dialog that takes its place. A log holds none of it: a replay
  asks the app core again.
- **Declaring.** A view or an operation declares the params it holds with `params`, a struct
  like `payload`, here `const NoteTitle = struct { id: []const u8, title: ?[]const u8 = null };`.
- **Scoping.** A view that opens takes only its declared fields from the context, and an
  operation's call holds only its declared fields. Everything else is dropped. A view or
  operation without `params` holds none, so a main view doesn't carry the context of the menu
  or dialog the user came from.
- **Names.** Two params that mean different things get different names, so a param a view
  holds never reaches a view that reads another meaning into it. An action can't clear a param.
  `MoveNoteDialog` holds the `folder` to move into, and `CreateFolderDialog` the `parent` to
  create in. Opened by `folder.new.open` of `MoveNoteDialog`, `CreateFolderDialog` has no
  `parent` and creates the folder at the top level, not inside the one to move into.
- **Forms.** A param of a view with a form fills the field of its name when the form opens
  with `uim.FormStore(M).openFor` (section 8), so a dialog's param and the field it fills share
  a name and a type.
- **Required params.** Every param that isn't `?T` is supplied on every way that leads to the
  view or operation (section 9). An action that only makes sense with an optional param says so
  in its `when`: a param the action is given as a `?T`, or the top view holds as one, is
  supplied where the `when` holds for no value with the param null, which the checks try at
  compile time (section 9).
- **One type per name.** A param or payload field has the same type wherever its name appears
  in the machine, up to `?`, the params of the kinds of windows among them: `id: []const u8` in
  one view and `id: ?[]const u8` in another is fine, `id: u32` is not. They are fields of one
  context.

For example, `notes.item.contextMenu {id}` opens `NoteContextMenu`, which holds `{id}`. Its
`note.delete` opens `ConfirmDeleteNoteDialog`, which also declares `id`, and the submit hands
`{id}` to `Op.DeleteNote`. Going from the menu to `TrashView` drops `id`, because that view
doesn't declare it.

### 3.3 Requires

A view can name what it rests on. When that is gone, the machine leaves the view by itself:

```zig
.{
    .name = .TrashView,
    .kind = .main,
    .requires = .{ .holds = .hasTrash, .otherwise = .to(.NotesView) },
    .actions = &.{ … },
},
```

- `holds` is the name of a condition (section 6). It may read the live state, the view and its
  params.
- `otherwise` is `.back`, `.home` or a view without required params. A main view names a main
  view.
- The runtime checks every open view of each window before every `Shown` event: after an action,
  a result, a `notify`. It goes from the top down, and starts again from the top after each
  change, so a view whose requirement doesn't hold is never open; opening one leads straight to
  its `otherwise`. A view under a dialog, a popover or a menu is on screen, and each `Shown`
  carries its view model (section 3.4), so the app core builds no view model of a view whose
  ground is gone.
- **A view is left where it is,** and the views over it stay, as its `otherwise` says:
  - `.back` takes it out of the stack: the views over it are over the view under it;
  - `.home` takes it out with every view between it and the main view;
  - a view of its own kind takes its place: a main view that of the main view at the bottom,
    under the views over it, and a dialog that of the dialog left;
  - a main view another view names replaces the whole stack, as a main view opens;
  - a view of another kind opens as its kind opens over the views under it, once it is out.

  A question of a call (section 3) stays on top whatever is left under it: it rests on its call.
- **From the top down,** so that a view over another that rests on the same ground, and says so
  in a `requires` of its own, leaves by its own `otherwise` first: a menu of an item that goes
  closes before the main view under it gives way.
- The app core hears `onClose` of each view taken out and `onOpen` of each that takes a place.
- Nothing moves while the machine waits for a blocking call; the check runs when it ends, or
  when it asks: the window then waits for the person, and the views under the question are
  checked.
- Nothing moves in a window that closes, nor while the app decides to quit or quits (section 10):
  the views stay as they are, though a call that ended meanwhile took what one rests on. Once a
  quit is withdrawn, the check runs again, and such a view is left then.
- The stack changes, so the revision changes: what the shell sent for the view that was left is
  stale (section 10).

- **What it rules out.** In a machine that names relations (section 6.2), the trial of an
  action's condition in the view (section 6) tries only the values the `requires` leaves, with
  the relations that stand there: a reason it rules out is no reason of the condition in the
  view, and no point of the simulation. In a machine that names none, the trial reads no
  `requires`.

Use it for views that an outside change can pull the ground from, such as a trash emptied on
another device. A view the model opens (section 3) `requires` the condition it opens on, with
`.back`, wherever it is; once the open views are checked, such a view may open, and is checked
in turn.

### 3.4 View models and lists

```zig
.{
    .name = .NotesView,
    .kind = .main,
    .view_model = NotesModel,
    .lists = &.{.{ .name = .notes, .type = NoteInfo }},
    .actions = &.{ … },
},
```

The app core builds a view model for each open view, `viewModel(view, window, params, err,
running)`, with the view's own params and the error it holds (section 5), and the shell renders it. The
runtime asks for every open view with each `Shown` event, so a view under a dialog, a popover or
a menu, which stays on screen, shows what the model says now.
`view_model` is its type, a struct like `params`; `NotesModel` is in the example of section
1.2. A view model carries only the first part of a long list; the shell reads the rest with
`slice(window, list, offset, limit)`, which returns the items in that range of the window's
views; the app core builds them with the params of the view and the error it holds. `lists` names those lists
and gives the type of their items.

- **Checking.** The view model and the items are typed, and the app core builds them in a hook
  that is called for one view, or one list of it, known at compile time ([hooks.md](hooks.md)). So Zig's
  compiler checks what the app core builds: a view model of another view, or items of another
  list, don't compile.
- **Lists.** `slice` reads the list of the open view nearest the top that names it in `lists`,
  with that view's params: a view under a dialog or a menu is drawn from its entry, its lists
  too. One that no open view names returns nothing, as does one the app core has no items for.
  The machine doesn't change.
- **One item type per name.** A list has the same item type in every view that names it
  (section 9).

### 3.5 Windows

A core serves every window of the app: one machine and one session, which opens a window per
document and many at once.

```zig
.windows = &.{
    .{
        .name = .Notebook,
        .params = NotebookRef,
        .state = NotebookState,
        .start = .to(.@"Op.OpenNotebook"),
        .errors = &.{
            .{ .name = .Cancelled, .do = .stay, .quiet = true },
            .{ .name = .any, .do = .to(.ErrorDialog) },
        },
    },
    .{ .name = .Settings, .start = .to(.SettingsView) },
},
.app = &.{
    .{ .name = .@"notebook.open", .do = .open(.Notebook), .payload = NotebookRef },
    .{ .name = .@"settings.open", .do = .open(.Settings) },
    .{ .name = .quit, .do = .quit },
},
.global = &.{.{ .name = .close, .do = .close }},
```

- **Kinds.** A window is of a kind the machine names in `windows`, each with the type of its
  `params`, a struct (none for a kind with one window at most), the type of its live `state`
  (none for a kind with no state of its own) and its `start`, where a new window of it begins,
  with its params as its context and nothing else. Two windows of one kind never have equal
  params: opening one that is open brings that one to the front. A kind may name its `errors`,
  error routes as an operation's, which a call made in a window of it falls back to (section 5).
  The runtime gives each window an
  id, which grows and is never given again; `M.Window` is the union of the kinds, each holding its
  params, and `M.WindowRef` a window with its id. A machine without `windows` has one kind,
  `main`, whose one window opens at the start at the machine's `start` and never closes: its
  runtime, events and log are those of one window. Its sources and tasks are of the kind `main`,
  which has no error routes of its own: the machine's `errors` are its one window's.
- **What a window has.** Its stack of views and its revision, its error, the form of its top
  view with the edits and refusals of each form, and its slot of blocking and detached calls. A
  blocking call keeps out the actions of its window and of no other. The calls of one subject
  still run one at a time across every window (section 5).
- **Where views are shown.** Views belong to no kind. Following targets from each kind's
  `start`, from the target of each `.openAt` and `.openWith` and from the actions of the views it
  reaches, the
  checks know the kinds each view is shown in, `M.kindsOf(view)`; a view reached in no kind
  doesn't compile.
- **Targets.** `.open(.Kind)` brings the window of `Kind` with the params of the context to the
  front, or opens it at its kind's `start`. `.openAt(.Kind, target)` does the same, then goes on
  in that window at `target`, with the action's context over the window's params, where the
  window's slot is free and no close waits there; where a call holds the slot, or the window is
  `closing`, it comes to the front and the target is not followed, and the checks refuse an
  `.openAt` of a kind whose `start` can take the slot before a view. `.openEach(.Kind)` opens a
  window of `Kind` for each params the app core's `opens` gives, in its order, each that is not
  open at its kind's `start`: the windows a session restores. `.reopen(.Kind)` gives the window
  the machine is in the params of the context, keeping its id: its views close and it begins at
  the kind's `start`, unless another window has those params, which comes to the front. It is
  reached from an action or an operation and nowhere else, is not offered while the window's
  slot is taken, and reached from an operation's `then` while it is, fails the operation with
  `Busy`; reached through an error route while it is, the routing ends there, and the window
  stays as it is with the error that was being routed.
  The window's concurrent calls and tasks go on over a `.reopen`, with the window they were made
  in, and its counts of edits and refusals are kept. `.close` closes the window it is reached in.
- **What a call found.** `.reopenWith(.Kind)` gives the window of a call that is done the params
  of `Kind` the app core's `reopens(op, call)` reads from the call's request and what it kept,
  such as the path of a document a call made, which is in no context; it then does what `.reopen`
  does, a window that has those params elsewhere coming to the front:
  ```zig
  .{ .name = .@"Op.CreateNotebook", .then = .reopenWith(.Notebook), .request = NewNotebook, .keeps = Made, … },
  ```
  It is the `then` of a blocking operation, its own or that of an action that sends to it, and
  nothing else: a detached or a concurrent operation follows its `then` when its call is made,
  before the call found anything, and a route, an error route or an action's `do` has no call
  that ended. A call that is done at its first step reopens so too. A call whose window closes,
  or that a quit stops, follows no target, so nothing reopens, and `reopens` is not asked; a
  task's call follows no `then`. The `.reopenWith`s of one operation name one kind, whose
  params `reopens` gives, `M.ReopensOf(op)`. One reached in no window doesn't compile, as a
  `.reopen` there doesn't. The log holds the params with the message that ended the call, so a
  replay gives the window those of the session without asking `reopens`
  ([architecture.md](architecture.md), section 5.2).
- **The window of what a call found.** `.openWith(.Kind, target)` brings the window of `Kind`
  with the params `reopens(op, call)` reads from the call to the front, or opens it at its kind's
  `start`, then goes on there at `target`, with the call's context over the window's params: at
  once where the window was open, its slot free and no close waiting there, else once its start
  shows a view. A call made in no window, such as an app action's, goes on so in the window of
  what it found:
  ```zig
  .{ .name = .@"Op.Find", .then = .openWith(.Doc, .to(.Details)), .request = Pick, .keeps = Found, … },
  ```
  Where a call holds the slot of a window that was open, or it is `closing`, it comes to the
  front and the target is not followed, as for an `.openAt`; so too where the start of a window
  that opens ends at an error, or the window closes before its start ended. Unlike an `.openAt`,
  its kind's `start` may take the slot before a view: the target waits for it. It stands where a
  `.reopenWith` stands, the `then` of a blocking operation alone, in a window or in none, and
  the targets of one operation's `.reopenWith`s and `.openWith`s name one kind, whose params
  `reopens` gives. The log holds the params as it holds those of a `.reopenWith`.
- **The start and the app.** The machine's `start` runs in no window. So do the app's actions,
  offered whatever window is in front and with none, with a context of what each is given alone
  (section 3.1) and a condition that reads the live state of the app and what the action is
  given, and the app's tasks and sources. A call made in no window
  holds the app's slot, which keeps out the app's actions but the quit and no action of a window;
  an error of one that its operation routes none of falls back to the machine's `errors` alone.
  An error of one routed to a target that opens a window or brings one forward is shown in that
  window, with `.openEach` in the last; routed to `.stay` or `.quit`, it is the app's error,
  which the event holds beside the app's actions until an accepted action of the app clears it.
- **The app's error.** It keeps the operation whose call failed beside the error's name, its
  cause and its data. `M.FailedInTheApp` names the operations whose error can stay the app's:
  reached in no window, in any mode, with a route they take there, their own or the machine's,
  that is not quiet and goes on in no window: to `.stay`, `.quit`, an operation, an `.openEach`,
  which may open none, or a route with such a way. The start's error that opens a window is not
  among them, nor is the operation a quit runs first, which takes no route, nor one reached only
  by a task, whose call follows no route: its error is the app core's. A machine that names
  `app_error_model` has its app core's `appErrorModel(arena, err: M.AppError)` build the model,
  asked once for each event that carries the error; `M.AppError` is the operation, of
  `M.FailedInTheApp`, with the error's name, its cause and its data, as a view an error route
  opens holds them. The hook switches over the operations without a default, so one whose error
  newly can stay the app's doesn't compile until it is worded.
  A source of a kind may start a task of the app; a source of the app starts no task of a kind.
  Every view
  accepts the app's actions beside its own; sent to a window, an app action whose name no action
  of the window has is the app's, and is checked against no revision. The action that quits is an
  app action or a global one; a global one is offered in a window only.
- **The close.** The one global action whose `do` is `.close` is taken by every view, whatever is
  on top and whatever blocks; a window with no view offers it and the app's actions. With no call
  of its window running, the window closes at the message. With some, it is `closing`: it takes no
  action but the one that quits, whatever blocks, which reaches the quit in no window, as the
  window takes no call more (section 10); and each call of it stops (section 5): it takes its
  steps, every effect it asks for
  told to stop, and ends where `step` says so, following no target, `then` or error route; one a
  newer call replaced is waited for until its effect ends. The window closes when the last has
  ended. Its runs of sources are off at the close, and a cancel of one of its calls is refused.
  An app that asks
  before a window closes gives its shell another action for the close, with a route to its
  question, which a blocking call keeps out.
- **Live state.** The machine's `state` is the app's, read with `.state(…)`; a kind's `state` is
  its windows', read with `.window(.@"a.b")` where a window is: a view's actions and `requires`, a
  route reached in a window, a task or a source of a kind. It has one type in every kind it is read
  in. The app core gives it with `windowState(kind, window, running)`, asked once per message for
  each window a condition reads it in.
- **Hooks.** Each hook is handed the window it is about, or none: `viewModel`, `validate`, `edit`,
  `onRefused`, `onOpen`, `onClose`, `whyNot` and `slice` get the window of the view, and
  `project` the window a condition reads it in, none in a route reached in no window; a
  call has `call.window`, the window it was made in, null for none; `onExternal`, `sources` and
  `onSourceEnded` get the window of the run, null for a source of the app or a `notify`;
  `onOpenWindow(window)` and `onCloseWindow(window)` hear of a window that opens and closes, a
  `.reopen` being a close and an open of the same id.
- **No window.** A session with no window open is a normal state: the event lists no window, and
  the app's actions. A window with no view open while its own blocking call runs is listed with an
  empty stack, and so is a closing one, which waits for its calls; one with no view, no blocking
  call of its own and no close waiting fails the machine with `no_view`.
- **The event.** One `Shown` event holds every open window, in the order they opened, each with
  its id, kind, params, stack, error, form, actions, withheld, revision, whether it is `closing`
  and `front`, the count of the windows opened or brought to the front at its last time: a shell
  brings forward, in the order of their numbers, the windows whose number grew since it drew them.
  It also holds the app's actions offered with no window, the app's error that no window shows
  with its model, every call in flight with its window, `quit` and `withdrawn` (section 10).

## 4. Routes

A route is a decision with no side effects. Confirmation prompts and buttons whose effect
depends on the state or the settings are routes.

```zig
.{
    .name = .@"CloseNote.Route",
    .cases = &.{
        .{ .when = .nothingToSave, .do = .to(.@"Op.CloseNote") },
        .{ .when = .asksBeforeClosing, .do = .to(.UnsavedChangesDialog) },
    },
    .otherwise = .to(.@"Op.SaveAndCloseNote"),
},
```

Cases are checked in order, and the first one whose condition holds wins; if none does,
`otherwise` applies. A route's conditions can read more than an action's `when`: the live
state, the top view, which may be none yet, the action's context and a param of it, the current
action's payload and the current error (section 6).

A way of a route can set params, for the view or the operation it leads to and for what
follows:

```zig
.{ .name = .@"Export.Route", .cases = &.{
    .{ .when = .isPrintable, .do = .to(.ExportDialog), .params = .of(.{ .format = .pdf }) },
}, .otherwise = .to(.ExportDialog), .otherwise_params = .of(.{ .format = .text }) },
```

- `params` of a case and `otherwise_params` of the route are constants, as an action's `params`
  are (section 3.1): each sets its param to a value, never null.
- The way taken adds them to the action's context (section 3.2), so a view or an operation it
  leads to takes the ones it declares, and a route after it reads them. Later ones win: a way's
  constant wins over the action's constant and a field of the payload of the same name.
- A way sets constants only. A value of the payload enters the context by its name already, and
  one of the state is the model's, which a view model, a condition and `prepare` read
  themselves.

## 5. Operations and errors

```zig
// Upload local changes and download the server's.
.{
    .name = .@"Op.Sync",
    .then = .back,
    .request = SyncRequest,
    .keeps = SyncLeft,
    .subject = true,
    .effects = &.{ .@"Notes.Upload", .@"Notes.Download", .@"Notebook.Read" },
    .errors = &.{
        .{ .name = .@"Sync.Conflict", .do = .to(.SyncConflictDialog) },
        .{ .name = .@"Auth.Required", .do = .to(.SignInDialog) },
    },
},

// The effects, each one piece of IO with its types.
.effects = &.{
    .{ .name = .@"Notes.Upload", .request = NoteIds },
    .{ .name = .@"Notes.Download", .result = Notes, .progress = Percent },
    .{ .name = .@"Notebook.Read", .result = Notebook },
},
```

The runtime is pure, so it doesn't run operations itself. When it reaches one, it makes a
**call** (the operation, the user's action with its payload, the operation's params, the form
the action submitted, and the view stack) and hands it to the app core:
- **The request.** The app core's `prepare` makes the call's request from the model once: what
  the call is to do, with every value it needs. It stays on the call, and every step reads it,
  so a step never reads a model that changed while the call ran. No executor gets it. The
  runtime keeps it as `prepare` returns it, without a copy: what a request points at lives, and
  is unchanged, until its call ends. So `prepare` makes the request whole in the arena it is
  handed, which lives as long as the call, or points only at what does not change; a request
  that points into the model or a form points at memory that may change before the call ends.
  The simulator holds a request to that: it takes a copy of it as the call is made, compares the
  request with the copy before each step and as the call ends, and a request that differs is a
  violation. It does so for every request: a request the simulator runs is of a type
  `typed.clone` copies whole and `typed.eql` compares all the way down (section 1.2).
- **The steps.** The app core's `step` orders the steps of the call. It is asked for the first,
  and answers with the request of one of the effects the operation lists, with `done`, or with
  an error that fails the operation. Whoever drives the runtime runs the effect and reports back
  with `resolve(id, step, …)`, under the id of the call and the effect's step: 1 for the first
  effect the call asks for, one more for each after it. `step` is handed how the effect ended,
  folds that into the model and answers with the next. One effect of a call is in flight at a
  time.
  What the machine does meanwhile depends on the operation's `mode` (section 5.2).
- **What the call keeps.** What `step` finds on the way and needs in a later step, such as
  the error an upload failed with, it keeps on the call, in a value of the type the operation
  names in `keeps`, or in `keeps_of` where that type holds one of the compiled machine's, such
  as `?M.OpError`. A call starts with `.{}`. Only `step` writes it; the other hooks of the
  call read it. The runtime holds it from the first step to the end of the call, and frees it,
  with what `step` allocated for it, when the call ends, with `done`, with an error, or as a
  call a newer one replaced. It stays in the core: no executor and no shell sees it.
- **No IO.** If the app core needs none, the first step is `done`.
- **An early failure.** `prepare` returns an error before any step, e.g. `Form.Invalid`.

A failed step is handed to `step` like a result: the app core may go on, to read the notebook a
conflict left behind, and fail the operation after. An operation has one outcome, that of its
last step.

- **On success**, the runtime continues with the action's `then` if it has one, otherwise with
  the operation's `then`. A blocking operation does that when its last step is done; the other
  modes do it when the call is made.
- **On failure**, the error has a name, such as `Sync.Conflict` or `Form.Invalid`. It comes
  from `step`, which may pass on the error of an effect, or from `prepare`. The runtime picks
  the first target it finds, in this order:
  1. the operation's entry for that error name
  2. the operation's `.any` entry
  3. the entry for that error name of the kind of the window the call was made in (section 3.5)
  4. that kind's `.any` entry
  5. the top-level `errors` entry for that error name
  6. the top-level `.any` entry

  An `.any` entry is for every error without an entry of its own, so no error is called `any`. A
  call made in no window has no kind: it falls back to the top-level `errors` alone. So an
  operation an app action and a view both reach, such as one that opens a page in the browser,
  shows its error where its call runs: in a window by that kind's routes, such as its error
  dialog, and in no window by the machine's, such as the app's error.
  A route of a kind or of the machine is a way on only from an operation that leaves an error to
  it where it runs: none from one whose own `.any` takes every error.

  If none exists, the session fails with `Failed` and the reason `no_error_route`, because that's
  a bug in the machine. `Failed` has a reason and a cause; the other reasons are `internal`
  (a view that may not be shown has no view below it, a param is missing, or a view would be one
  more than `max_depth` in a window's stack), `no_view` and `loop`. An
  unexpected crash in an executor is routed as the error `Internal`.
- **The error itself**, `{name, cause}`, is attached to every `Shown` event until the user's
  next accepted action clears it. A dialog that a failure leads to, such as `ErrorDialog`,
  therefore receives the error, and a handled error never leaks into later views.
- **A view an error route opens holds the error**, as it holds its params, until it closes: the
  operation whose call failed, the error's name, its cause and its data. The views the routing
  of an error shows before it reaches an operation hold it: those of its route, of the cases and
  the `otherwise` of a route it leads to, of a `.replace` and of the target of an `.openAt`. A
  dialog on top that the routing shows again takes the newer error. A view on top at a `.stay`,
  one a `.back` or a `.home` uncovers, one a kind's `start` or a `requires` opens, and one after
  an operation on the way hold none. The window's error above is unchanged by it, so the view
  keeps its error after an accepted action cleared the window's.
  The hooks of a view, `viewModel`, `onOpen` and `slice`, are handed the error it holds, typed
  per view as its params are (section 10), and the conditions of its own actions and its
  `requires` read it (`.@"error"`, section 6). Which operations' errors a view holds is known at
  compile time: those whose error routes, their own and the fallbacks they take where they run,
  open the view, in every mode, as an error at once follows the route of a concurrent call too
  (section 5.2).
- **A quiet route** (`quiet = true`, `false` by default) leads where it says, and its error is
  not shown: the event it leads to carries no error, nor do those after it, and the error
  attached before it is cleared, as an accepted action clears one. `step` and the hooks of the
  call are handed the error as from any route, and a route it leads to reads it (`.@"error"`,
  section 6). Such as a cancel, after which the view the call was made from is shown as it
  was: `.{ .name = .Cancelled, .do = .stay, .quiet = true }`.

**The fields of an operation:**

- `name`, `then`: Required
- `errors`: Its error routes
- `mode`: `.blocking` (the default), `.detached` or `.concurrent` (section 5.2)
- `params`: The type of the params the operation reads from the action's context, a struct
  (section 3.2). Without it the call has none
- `cancellable`: `true` means the user may cancel the call while it runs. The executor of the
  effect in flight then fails it with the error `Cancelled`, which `step` is handed
- `request`: The type of the call's request, which the app core's `prepare` builds
- `keeps`: The type of what a call keeps between its steps, which the app core's `step`
  writes: a struct whose every field has a default. Without it the call keeps nothing. It
  crosses no C ABI and needs no C layout
- `keeps_of`: What a call keeps as a function of the compiled machine,
  `fn (comptime M: type) type`, which `uim.Compiled` calls with itself, checked as `keeps` is:
  for a type that holds one of the machine's, in a file that imports no machine. An operation
  gives `keeps` or `keeps_of`, not both

  ```zig
  // kept.zig: imports no machine.
  pub fn Of(comptime M: type) type {
      return struct { failure: ?M.OpError = null };
  }

  // machine.zig
  .{ .name = .@"Op.Sync", .then = .back, .keeps_of = @import("kept.zig").Of, … },
  ```
- `subject`: `true` means the call names what it acts on (its `subject` hook, [hooks.md](hooks.md)): a value of the
  machine's `subject` type. Without it the call has none. A newer call of a concurrent operation
  replaces an older one of its subject only (section 5)
- `reads`: `true` means a call of it only reads its subject: it takes no turn of its subject
  (below). Only an operation with a subject reads one
- `effects`: The names of the effects its `step` may ask for, each once
- `asks`: The views a call of it may ask the person with, each once (below). Only a blocking or
  a detached operation that is `cancellable` names any
- `starts`: The tasks a call of it starts beside it, where the call is made (section 5.1). The
  operation of a task and the one a quit runs first name none
- `stops`: The tasks whose calls a call of it cancels where it is made (section 5.1)

**The fields of an effect:**

- `name`: Required
- `request`: The type of what a step asks of it. Without it the step passes nothing
- `result`: The type of a successful result
- `progress`: The type of the data a progress report of it carries. Without it a report
  carries none
- `ends_call`: `true` means it ends every call that asks for it: after it ended, with a result
  or an error, `Cancelled` among them, `step` answers `done` or an error. Where `step` asks for
  an effect after it, the runtime asks for none and fails the call with `Internal`, as if `step`
  had answered so. `false` by default, such as an effect that saves what a call made, after which nothing is left to do:
  `.{ .name = .@"Notebook.Save", .request = Notebook, .ends_call = true }`. A report for a step
  of such an effect is never late for a call at a later step, so an exploration has no point of
  it (`stale`)
- `turn`: The name of one of the machine's `turns`, which the effect takes (below). Without it
  the effect takes none

**A wait** is an effect whose request is `uim.Wait`, a number of milliseconds, with no result
and no progress: the library's `uim.host.wait` runs it, and it ends once the time has passed,
or with `Cancelled` as soon as it is told to stop, as when a newer call replaces its call. A
call that waits in its first step starts its work once the person paused, such as the read an
edit of a field starts (section 3.1). The time is the executor's: a log holds the wait's end as
it holds any effect's, and the simulator's world answers it as any effect.

```zig
.effects = &.{.{ .name = .Pause, .request = uim.Wait }},
```

The app core builds a request and reads the outcome of each effect in hooks that are called
for one operation with its types ([hooks.md](hooks.md)): `step` is handed a union of the effects the
operation lists, and answers with the request of one of them, so the request or the result of
an effect the operation doesn't list doesn't compile there. A driver hands a result and
progress data in from outside: a result of another effect than the one in flight is the error
`Internal`, which `step` is handed, and such a progress report is `Rejected`.

The effect a call waits for can report `progress(id, step, data)`, from its executor or from the
shell that runs it; a host refuses a shell's report of an effect an executor runs, as it does its
`resolve`. The runtime keeps the latest data
with the call, and the call's entry in the event's `running` carries it, which is where a shell
reads it, by its effect or by its type: the C header reads it for one effect, and for every
effect that reports one type ([architecture.md](architecture.md), section 6.5). A view model
may read it from the `running` it is handed, for what only its view shows of a call.
`progress`, `cancel` and `resolve` for a call that is no longer in flight are ignored; for an
id the runtime never handed out they are `Rejected`. `progress` and `resolve` name the step
they report for: one of a step the call has left, such as a second result of an effect
resolved twice, is `Rejected` as `stale`, and changes nothing, so the late progress of an
effect never shows on one the call asked for after it; one of a step it has not reached is
`Rejected` as `unknown_request`. `cancel` names the call alone.

**The calls of one subject that write it run one at a time.** A call whose subject equals that of
a writer that has begun waits for it to end before its first step is asked for, so no other
writer's effect comes between two steps of one call. The writers of a subject begin in the order
they were made, and a call without a subject waits for none. A concurrent writer that a newer
call of its subject replaced takes no further step, but holds the turn of its subject until its
effect in flight ends. The runtime compares subjects by their values, so a subject is made of values that can be
compared, and copied: the runtime copies a call's subject into the call's arena when the call is
made, so what the app core names it by may change after.

**A call that only reads its subject takes no turn.** A call of an operation with `reads = true`
begins when it is made, beside the writers of its subject and the other readers, and no writer
waits for it. Its effects may run while a writer of its subject is half done, and its outcome is
handed to `step` whenever it arrives: what it read may be a state between two steps of a writer.
The app core makes its readers fit that, by naming what they read so that the answer doesn't
change, or by dropping or setting right what a half-done state brought; a writer's own steps are
the place for the latter. Latest wins for a reader as for any concurrent call: the newer one of
its subject begins at once, beside the effect of the one it replaced, which holds nothing. A reader is listed
in `running` as any call; it leaves the view as it is, blocked while a blocking writer runs, and
a blocking reader blocks it as any blocking call does.

**The effects of one turn run one at a time.** What many calls of different subjects touch for
one step, such as a file of the app's that the calls of several documents write, is a **turn**
the machine names, and an effect that touches it takes the turn:

```zig
.turns = &.{.Library},
.effects = &.{.{ .name = .@"Library.Save", .request = Library, .turn = .Library }},
```

- **A step waits for its turn.** A step that asks for an effect of a turn waits until no effect
  of that turn asked for before it is in flight, in the order the steps asked, across every
  call: of the effects of one turn, one is in flight at a time. It holds the turn while its
  effect runs, and no longer; the step of a call a newer one replaced holds it until its effect
  ends, as a writer holds its subject.
- **What a call that waits so looks like.** It is at its step, with no effect handed out, as one
  that waits for one of its subject is before its first: `takeStarted` hands the effect out
  when the turn is its, its entry in `running` has no effect, and `doing` is handed the step it
  waits to take. A result or progress for that step is `Rejected` as `unknown_request`, as for a
  step the call has not reached.
- **A turn never waits for a subject.** The turn of a call's subject is unchanged, and the two
  never wait for each other: a step holds a turn only while its effect is in flight, when it
  waits for nothing, so no two calls wait on each other through them. A call holds its subject
  while its step waits for a turn.
- **A call that waits for a turn ends** when a newer call replaces it: with no effect in flight
  it holds its subject no longer, and the calls that waited for that subject begin, before the
  newer call. A cancel of it ends its step with `Cancelled`, which `step` is handed, its effect
  never asked of an executor, and so does the close of its window or a quit (below).

**A call stops at the close of its window and at a quit.**
Its window or the app is going, and the model, which outlives a window, hears how each command
ended and says what is left to do, as after a cancel:
- **It takes its steps, `stopping`.** `step` is handed the outcome of the effect in flight as at
  any step, with `call.stopping` set from that step on. Each effect it asks for is handed out
  marked (`Request.stopping`), and the driver tells it to stop as it hands it out, as it tells
  the effect in flight at the close or the quit. What stopping means is the executor's: it ends
  at once with `Cancelled`, or runs to its end.
- **It ends where `step` says so,** with `done` or an error, and no target, `then` or error route
  of it is followed: its error reaches the model through `step`, as every error of a step does.
- **One that waits for a turn is handed `Cancelled`:** one whose step waits for the turn of its
  effect has that step end with `Cancelled`, which `step` is handed; one that waits for its
  subject before its first step hears it through `applyError`, as a call a newer one replaced
  does. No effect of it was asked of an executor.
- **One a newer call replaced is waited for** until its effect ends. Its outcome goes to nobody,
  since `applyError` heard `Superseded`.
- **It starts no marked task again.**

An app core that does nothing with `stopping` ends its call at the first `Cancelled`, and goes on
after a command that wrote as if nothing closed. One that does asks for no read once stopping,
and for what records what a command did, then ends.

**A call may ask the person and wait for the answer**, such as a sync whose server wants a
passphrase halfway through. The operation names the dialogs it may
ask with in `asks` (section 3):

```zig
.{
    .name = .@"Op.Sync",
    .then = .back,
    .cancellable = true,
    .effects = &.{ .@"Notes.Upload", .@"Notes.Unlock" },
    .asks = &.{.PassphraseDialog},
},
.{ .name = .PassphraseDialog, .kind = .dialog, .form = .Passphrase, .params = Prompt, .actions = &.{
    .{ .name = .@"dialog.submit", .do = .answer, .valid_form = true },
    .{ .name = .@"dialog.cancel", .do = .cancel },
} },
```

- **`step` asks.** Where `step` is handed how an effect ended, it may answer with `ask`: one of
  the views of `asks` with that view's params (`M.AskOf(op)`), as it answers with the next
  effect. The effect before ended with "this is asked" as its result, in the app's own types.
  The call is then at its step with no effect handed out, as one that waits for a turn is; its
  entry in `running` says `asking` with the view, and `doing` is handed it (`call.asking`).
- **The view opens over the call's window,** on top of whatever is shown, with the params `step`
  gave, and stays on top while the call asks: no other blocking or detached call holds the slot
  to end over it, and a concurrent call and a task never navigate.
- **An answer goes on.** An action of the view whose `do` is `.answer` hands the call on: `step`
  is handed `asked` (`M.Asked(op)`), whose `result` names the view and the action, with the
  action's payload in its own type (`M.AnsweredOf(op)`, a case per view, each a case per action
  that answers). An action with `valid_form` submits the view's form as any submit does, and the
  form is still open while `step` reads it from the app core's store. `step` answers with the
  next step: an effect that carries the answer, another question, `done` or an error. The view
  closes after it.
- **A cancel ends it.** An action whose `do` is `.cancel` cancels the call, as the driver's
  `cancel(id)` does, and closes the view. No effect is in flight, so `step` is handed `asked`
  with the error `Cancelled` at once, and may ask for one more effect that gives up what the
  effect before left waiting, before it ends the call with `Cancelled`. The driver's
  `cancel(id)`, the close of the window and a quit reach a call that asks as they reach one that
  waits for a turn: `step` is handed `Cancelled`, `stopping` at a close or a quit, and the view
  closes with it. A question asked while its call is marked as cancelling, the cancel pressed
  while the effect before ran, is cancelled at once, as an effect asked for so starts cancelled:
  no view opens, neither `onOpen` nor `onClose` of it is called, and `step` is handed `asked` with
  `Cancelled` in the same message. Every hook of a call reads the mark, `call.cancelling`, from
  `cancel(id)` until a step ends with `Cancelled` or a question ends.
- **A question that can't be asked fails the call with `Internal`:** one of a call of a task or
  of no window, of a call that stops, one at the first step, one after an effect that ends its
  call, one right after a question that was cancelled, and one in a window that shows no view
  yet.
- **A log has the lines it has.** A question is what `step` answered to a `resolve`, and an
  answer is a `send`; a secret typed into the view is a `uim.Secret` (section 8). No executor
  knows of a question: what one keeps alive between the effect that asked and the one that
  carries the answer, by the id of the call, is its own.

### 5.1 Tasks

```zig
.tasks = &.{
    .{ .name = .AutoSync, .op = .@"Op.Sync", .when = .signedIn },
    .{ .name = .Reindex, .op = .@"Op.Index", .when = .notebookOpen, .while_running = .once_more },
},
```

- **Starting.** A run of the source that names the task starts it, `post_task(run, name)`, such
  as an interval each time it is due (section 7.3); an action or an operation that names it in
  its `starts` starts it beside its target (below); any other task is started with
  `start_task(window, name)`, and one a source or a way names is refused so, as
  `wrong_source`. The task runs its operation
  as a **concurrent** call (section 5.2), whatever the operation's `mode`. It is rejected if its
  `when` doesn't hold (`when` may read the live state, the top view and the window's state, and
  no param).
- **Of a window or of the app.** `window` names the kind a task runs in, once per window of it at
  most, with the window's params as its context: a run of a window starts it there, and
  `start_task` names the window. A task without one is the app's, runs in no window and reads the
  live state of the app alone; `start_task` names no window for it. A start with a window for a
  task of the app, or with none or one of another kind for a task of a kind, is refused as
  `not_available` (section 3.5). In a machine that names no windows every task is of the kind
  `main`.
- **A start while it runs** does what the task's `while_running` says:
  - `.refused`, the default: it is rejected as `already_running`. The call that runs covers it,
    as a sync due while another runs.
  - `.once_more`: it is taken, and the event is a fresh `Shown`; it marks the call that runs,
    once, so a third start changes nothing. When the marked call ends, the task starts in the
    message that ended it, as a start would then: where its `when` holds, a call of it begins,
    and its first effect is handed out with that message's; where it doesn't, the mark goes,
    and nothing tells of it. A call that ends cancelled drops its mark, as does every call a
    close of its window or a quit stops. A read asked for while a read runs, which may have begun before
    what it is asked for, is such a task: the call that runs once more begins after it.

  A start while the call is **cancelling**, by the driver's `cancel`, a `.cancelOf` or a way's
  `stops`, is a start the cancel did not cover: it marks the call whatever the task's
  `while_running`, and the mark holds however the call ends, `Cancelled` or with a late result.
  So the new call begins in the message that ends the old, never beside it, where `when` holds
  then. A mark made before the cancel goes with the cancelled call, as above.

  Whatever became of a start, the run or the driver that sent it hears nothing more than the
  event: a runner reports a fact from outside, and what the core does with it is the machine's.
- **Beside a target.** An action and an operation name the tasks they start, `starts`, and those
  they stop, `stops`: work beside the target that shows nothing and leads nowhere, such as the
  index of a book built beside its pages.

  ```zig
  .{
      .name = .@"Op.OpenBook",
      .then = .to(.BookView),
      .mode = .concurrent,
      .effects = &.{.@"Book.Read"},
      .stops = &.{.IndexBook},
      .starts = &.{.IndexBook},
  },
  .{ .name = .@"book.close", .do = .back, .stops = &.{.IndexBook} },
  ```

  - *When.* In the message that reaches them, once it has resolved its target: the action's
    when it is taken, then those of each operation whose call the message made, by an action, a
    route, a `then` or an error route, in every mode, in the order the calls were made. An
    operation's are not done where `prepare` failed its call or the call failed with `Busy`.
    Each does its `stops`, then its `starts`, so "stop the old and start the new" is one way. A
    task starts once per message. Its `when` reads the view now on top, and its `prepare` the
    model as the target's first step left it; its first effect is handed out with the message's.
  - *A start* is a start as any: where `when` doesn't hold nothing starts and nothing says so;
    while a call of it runs it does what `while_running` says, and marks a call that is
    cancelling (above). The call takes the window's params alone, not the action's, and is not
    replaced by a newer call of the operation that started it (latest wins, section 5.2).
  - *A stop* cancels the call of the task, in the window the action is taken or the call made
    in, or in none for a task of the app, that is in flight and not cancelling, as the driver's
    `cancel` does (section 10): it is marked as cancelling and its executor told after the
    message, and one whose step waits for the turn of its effect ends `Cancelled` at once. The
    call ends later, by `Cancelled` or with a late result, which go to `step` alone. Where no such
    call runs, the stop does nothing. `stops` never changes whether an action is offered; a Stop
    offered only while a call runs is a `.cancelOf` (section 2), which also cancels a task's call
    of the operation it names.
  - *Where.* A task of a kind is named by an action of a view of that kind, and by an operation
    every call of which is made in a window of that kind; the app's tasks by any. A task in
    `stops` runs an operation that is `cancellable`. The operation of a task, and the one a quit
    runs first, name neither list (section 9).
- **Never navigates.** The outcome of each step goes to the app core's `step` only. The
  operation's `then` and `errors` aren't used, and the top view is shown again. Nor does it ask:
  `step` sees `call.task` and asks nothing, and a question of a task's call fails it with
  `Internal` (section 5).
- **Errors** are the app core's business. It can show them as a notice in the view model, for
  example, rather than as a dialog. The same holds for the outcome of a concurrent operation.

### 5.2 Modes

```zig
.{ .name = .@"Op.Sync", .mode = .detached, .then = .back, .errors = &.{ … } },
.{ .name = .@"Op.LoadNote", .mode = .concurrent, .then = .back },
```

An operation's `mode` says what the machine does while its call runs, whatever steps it takes:

- `blocking`
  - Actions meanwhile: All of its window rejected as busy, except the action that quits, the one
    that closes the window and the app's; while the call asks, those of the view it asks with
  - `then`: Followed when the last step is done
  - Success: `step`, then `then`
  - Failure: `step`, then the error route
- `detached`
  - Actions meanwhile: Allowed, except those that could start a blocking or detached operation
  - `then`: Followed when the call is made
  - Success: `step`; the top view is shown again
  - Failure: `step`, then the error route, from whatever is shown by then
- `concurrent`
  - Actions meanwhile: Allowed, except while a blocking call is pending
  - `then`: Followed when the call is made
  - Success: `step`; the top view is shown again
  - Failure: `step` only; the top view is shown again

- **One slot.** Blocking and detached operations share one slot: while one is in flight, no
  other can start. An action *could start* one if its `do` leads to one before a view is shown.
  Routes count with every case, and a concurrent operation counts with its `then`. Such actions
  are unavailable while the slot is taken, so a rejected action never leaves anything half done.
- **A blocking call that asks blocks nothing but its slot.** While it asks (section 5), the
  actions of the view it asks with are taken as beside a detached call, and it holds the slot as
  a detached call does. When the question has ended it blocks again. It is the one blocking call
  with actions taken; its entry in `running` says `asking`, so a shell draws no blocking call over
  the view.
- **The call a quit runs first holds no slot.** Its operation (`at_quit`) names no mode: its
  call is made as a task's call is made, with the mode `concurrent`, beside whatever blocks, the
  start among it, in the window the quit was sent to, or in none: for a quit sent to the app,
  and to a window that is closing, whose question would open in a window that goes. It follows
  no target; while it
  runs the app decides to quit (section 10), and its question opens over the window, a call that
  blocks it among it, as the question of a blocking call that asks does.
- **Latest wins, of one subject.** Starting a concurrent operation again replaces its call in
  flight of the same subject, which takes no further step: the outcome of its effect in flight
  is not handed to `step`. A call of another subject goes on to its end, and its outcome is
  handed to `step`. The calls of an operation without a subject are all of none, so a newer one
  replaces each older one. Calls made by tasks aren't replaced.
- **Errors at once.** An error `prepare` returns, and one `step` answers with at the first step
  of a call that begins when it is made, follow the error route at once in every mode.
- **`Busy`.** A blocking or detached operation that is reached while the slot is taken, as an
  error route can reach one, fails with `Busy` before the app core prepares it, so `prepare`
  never builds a request of a call that is then not made.
- **A refused result.** `step` may refuse the result of an effect by answering with an error of
  the machine. It fails the operation, and the error route follows in the modes above.
- **An operation without IO** is done at its first step, in every mode. Mark it `.concurrent`,
  so it stays available beside a detached operation.

A detached operation's origin view may be gone when it ends, so it is restricted (section 9):
its `then` can't lead to another blocking or detached operation, and its error routes, with
the routes of a kind and the top-level `errors` it leaves an error to where it is reached,
can't be `.back`, `.home` or `.replace(…)`.

### 5.3 Error data

```zig
.error_data = &.{
    .{ .name = .@"Sync.Conflict", .type = NoteId },
},
```

An error may carry data for the app core's `step`, such as the note a sync conflict is about.
`error_data` declares its type once per error name, because an error name such as
`Auth.Required` is raised by many effects and operations and means one shape of data in the
whole machine.

- **Checking.** An error whose name is declared carries the data of that name, from the
  executor on `resolve` or from the app core's `prepare` or `step`. One that carries the data of
  another name, or none, is a bug in whoever raised it: the failure becomes the error `Internal`.
- **Errors without data.** An error whose name `error_data` doesn't declare carries no data.
- **The runtime's own errors** carry no data, so `error_data` can't declare `Internal`, `Busy`,
  `Superseded` or `Cancelled`.

### 5.4 The errors of the machine

```zig
.other_errors = &.{ .@"Sync.Failed", .@"Disk.Full" },
.core_errors = &.{.@"Form.Invalid"},
```

The errors of a machine are a closed set, the enum `Error`: the runtime's own (`Internal`,
`Busy`, `Superseded`, `Cancelled`), those `error_data` declares, those an error route names, the
`other_errors` and the `core_errors`. An executor fails an effect, and the app core an operation,
with one of them, so a name the machine doesn't have is a compile error. `other_errors` lists the
errors that have no data and no route of their own: an `.any` route takes them.

`core_errors` lists the errors only the app core raises, from `prepare` or `step`, such as
`Form.Invalid`; one may have a route of its own. With `Busy` and `Superseded`, which only the
runtime raises, they are the errors no effect ends with (`M.reportable` is false): an effect a
driver resolves with one of them, from an executor, a shell or the simulator, ends with
`Internal`, and the simulator never fails an effect with one. A core error is not one of the
runtime's own and not one of `other_errors`.

## 6. Conditions

A condition says whether something holds. The machine declares each in `conditions`, with the
**variables** it reads, and names it where it stands. Its function is the public function of
its name in the namespace `holds`; it takes exactly those variables, in their order, and
returns `bool`, or `uim.Holds(Why)` for one that names its reasons (below):

```zig
.conditions = &.{
    .{ .name = .signedIn, .reads = &.{.state(.@"account.signedIn")} },
    .{ .name = .canSync, .reads = &.{ .state(.@"account.signedIn"), .state(.@"sync.status") } },
    .{ .name = .notInTrash, .reads = &.{.view} },
    .{ .name = .noteIsPinned, .reads = &.{.param(.pinned)} },
},
.holds = conditions,

pub const conditions = struct {
    pub fn signedIn(value: bool) bool {
        return value;
    }

    pub fn canSync(signed: bool, status: SyncStatus) bool {
        return signed and status != .busy;
    }

    pub fn notInTrash(view: View) bool {
        return view != .TrashView;
    }

    pub fn noteIsPinned(pinned: bool) bool {
        return pinned;
    }
};
```

The variables:

| Variable | Its value | Where |
| -------- | --------- | ----- |
| `.state(.@"a.b")` | the value of the live state at the path through its structs, of the field's type | everywhere |
| `.live` | the live state, whole: `State` or `*const State` | everywhere |
| `.view` | the top view: `View`; `?View` in a route, where no view may be open yet | everywhere |
| `.param(.name)` | a param of the top view, of its type `T` or `?T`, or of what the action is given (below); in a route, the field of the context, `?T` | not in a task, a source or an `opens` |
| `.projection(.name)` | the app core's answer to a projection for its param, as `.param` reads it: `A`, or `?A` where the param may be null (section 6.1) | not in a task, a source or an `opens` |
| `.params` | the params of the top view, whole: the view's params type in its own action and its `requires`, `void` for a view without one; `ViewParams` in a global action | not in a route, a task, a source or an `opens` |
| `.context` | the action's context: `Context` | a route |
| `.payload` | the action's payload: `Payload` | a route |
| `.@"error"` | in a route, the error that led there; in a view's own action and its `requires`, the error the view holds (section 5): `?ErrorInfo` | a route, a view's own action and its `requires` |
| `.window(.@"a.b")` | the value of the live state of the window at the path through the structs of its kind's `state`, of one type in every kind it is read in (section 3.5) | where a window is: not in an app action, task or source, nor in a route reached in no window |

What stands in no window, an app action and a task or a source of the app, reads the live state
of the app alone: no `.view`, param, params, projection or `.window`, but for what an app action
is given. A route reached in no window reads no projection and no `.window`.

**In the `when` of an action given something** (`given`, section 3.1), `.param(.name)` reads the
field of that name of what the action is given, where its type has one, of its type `T` or
`?T`, in place of the top view's; and so does every projection of that param. So the condition
of a context menu's item, which reads the param of the menu, says the same item of the menu bar,
whose action is given the item selected: one condition, with its reasons, for both. A field
given as null, nothing selected, gives the reason of the function that takes it as a `?T`; one
that takes a `T` is not called for it, as for a param the top view holds null.

`View`, `ViewParams`, `Context`, `Payload` and `ErrorInfo` are those of the compiled machine,
`M = uim.Compiled(machine)`. A function can name them because the machine names its namespace,
which Zig reads when the machine is compiled, and holds no function: a machine that held a
function of `M`'s types would be a value made of itself. A namespace in the machine's own file
names `M` there. One in a file of its own is a function of the compiled machine, which the
machine names as `holds_of`, in place of `holds`; `uim.Compiled` calls it with itself, and the
file imports no machine:

```zig
// conditions.zig
pub fn Of(comptime M: type) type {
    return struct {
        pub fn notInTrash(view: M.View) bool {
            return view != .TrashView;
        }
    };
}

// machine.zig
.holds_of = @import("conditions.zig").Of,
```

The namespace it gives is checked as `holds` is, and the messages name `holds_of(M)`. A machine
gives one of `holds` and `holds_of`.

- **A parameter has the type of its variable, or `?` of it.** A `?T` parameter gets the value,
  or null where the variable may be null. A function that takes `anytype` gets the value as it
  is.
- **A param the top view doesn't hold,** and the action isn't given: the condition doesn't hold
  there, and its function is not called. A param that is null doesn't hold for a function that
  takes a `T`; one that takes a `?T` gets the null. So for a projection of the param: neither
  the function nor the app core is asked where the view doesn't hold it, and where it is null an
  answer's type `A` doesn't hold and `?A` gets null.
- **A condition that reads nothing but the top view** is worked out at compile time wherever
  the view is known then: for the actions of a view, global ones among them, and its `requires`.
- **A condition that holds for no values of what it reads beside the view** can't hold there.
  Where the view is known at compile time, the condition is called with every combination of
  the values of its other variables, if each is a `bool`, an exhaustive enum or an optional of
  one, and there are at most `uim.compile.tried_values` (1024) combinations: a projection with
  each value of its answer, of `?A` where the view holds the param as a `?T` and the function
  takes a `?A`. A condition with another variable, or more combinations, is taken as able to
  hold. In a machine with relations, the `when` of an action is tried with the values the facts
  of its view leave, and the combinations they rule out are not counted (section 6.2).
- **A condition that holds for no values with a param null proves the param there.** In the
  `when` of an action, a param the action is given as a `?T`, or the top view holds as one, is
  tried null, with each projection of it, beside every combination of the values of the other
  variables, tried as above; where the condition holds for none, the param is there wherever it
  holds, and counts as supplied on the ways from the action (section 9,
  `M.conditions.proven(view, place, action)`). A function that takes the param as a `T`, or a
  projection of it as an `A`, holds for none, as it is not called for a null one; one with a
  variable of many values beside it, or more combinations, proves nothing.
- **A condition that is tried runs at compile time,** and so does one of a case of a route,
  tried for the ways a place takes (`M.conditions.waysOf`). Its function reads only its
  parameters and what compile time can:
  one that reads a global `var`, calls an `extern` function or calls through a function pointer
  fails with Zig's error, `unable to resolve comptime value` at the line of the function,
  called at comptime from the library's `compile.zig`, and none of the library's (section 9).
- **The error a view holds** is null in a view no error route opens, so a condition that reads
  `.@"error"` there can't hold, as one that reads a param the view doesn't hold.
- **An action whose condition can't hold in a view,** by the rules above, is never
  available there, and the simulator has no point for it there.
- A global action's condition reads the params of whichever view is on top as `.params`, the
  union `ViewParams`; it switches on the view. Or it reads a param by name, which the views that
  don't hold it rule out.
- A route's condition reads the payload as the union `Payload`, since a route is reached from
  actions of different payload types; it switches on the type. A case is named as its type
  without its namespace, or with it where another payload type has the same name.
- A condition is declared once. One that `holds` (or `holds_of`) has no function for, a machine
  that gives both, a function that returns
  something else than `bool` or takes another number of parameters or a parameter of another
  type, a path the state doesn't have, a param no view, operation or payload declares, a
  projection the machine doesn't declare, and a condition that reads what its place doesn't
  have are compile errors (section 9).

**A condition may name its reasons**: `why`, an exhaustive enum of the ways it fails. Its
function then returns `uim.Holds(Why)`, `.yes` or `.no` with a reason, in place of a `bool`:

```zig
.{ .name = .canSync, .reads = &.{ .state(.@"account.signedIn"), .state(.@"sync.status") }, .why = SyncWithheld },

pub const SyncWithheld = enum { signedOut, syncing };

pub fn canSync(signed: bool, status: SyncStatus) uim.Holds(SyncWithheld) {
    if (!signed) return .{ .no = .signedOut };
    if (status == .busy) return .{ .no = .syncing };
    return .yes;
}
```

- **Each way it fails names its reason:** `.no` has no value without one.
- **An action whose `when` gives `.no` is withheld** for the reason (section 3.1), with the
  words of the app core's `whyNot` hook. Where it can't hold, as where it reads a param the view
  doesn't hold, or a param it takes as a `T` is null, it gives no reason, and the action is not
  withheld but absent.
- **The rest of the machine reads it as one that holds or not:** a `requires`, an `opens`, a
  case of a route, a task and a source take `.no` as false.
- **Its reasons in a view are known at compile time**, where the view is: it is tried there as
  above, and the reasons the values give, where one of them holds, are its reasons in the view
  (`M.conditions.reasonsIn`). One that is not tried, as one that reads a string or the live
  state, can give each reason in the view. A reason it gives in no view where an action's
  `when` names it, and a condition with reasons that no action's `when` names, are compile
  errors; so is a param a view holds, or an action is given, as a `?T` that its function takes
  as a `T`, or a projection of it whose answer it takes as an `A`, since the function is not
  called for a null one and no reason would say why.
- **The compiled machine types them:** `M.Reason` is a union with a case for each condition
  that names its reasons, holding its enum, `M.ReasonOf(condition)`, and `M.reasonOf(condition,
  why)` makes one. Each reason also has a flat id, its place among every reason of every
  condition (`M.reason_names`, `M.reasons`, `M.reasonId(reason)`), which the C ABI carries.

**What the compiled machine says of them.** `M.Condition` is the enum of the conditions and
`M.Variable` that of every variable a condition reads, named `state.a.b`, `param.name`,
`projection.name`, `view` and so on; `M.ValueOf(variable)` is the type of its value.
`M.conditions.reads(condition)` lists
the variables of a condition in their order; `whenOf(view, action)`, `appWhenOf(action)` for
an action of the app, which no view accepts, `requiresOf(view)`,
`caseOf(route, case)`, `taskWhenOf(task)` and `sourceWhenOf(source)` name the condition that
stands where. An action is named by its `owner`, an `M.Owner` (`.{ .view = view }` for a
view's own action, `.global` or `.app`), and its place among that owner's actions:
`canHold(view, owner, place)` says whether its `when` can hold where `view` accepts it, and
`reasonsIn(view, owner, place)` which reasons it can give there; `verdict(owner, place, cx)`
says what its `when` gives, an `M.Verdict`: `.yes`, or `.no` with its reason, null where the
condition names none or can't hold, where `cx.given.of(view, action)` answers for an action
given something; `proven(view, place, action)` names
the params its `when` proves there; and `valueOf(variable, state)` reads a variable of the state
from a live state. `M.GivenOf(view, action)` is the type of what an action is given where a view
takes it, `void` for nothing and a null view for an app's action, looked up in a table by view
and action made once per machine; `M.given_places` lists the places given something, and
`M.GivenParamsOf(view)` is what the `given` hook is handed of the top view.

### 6.1 Projections

The live state is a projection of the model that takes no argument. A fact that depends on a
param, such as "the item this menu is on can be moved", is a **projection that takes a param**:
the machine declares it with its name, the param it takes and the type of its answer, and a
condition reads it as a variable:

```zig
.projections = &.{
    .{ .name = .movable, .of = .param(.id), .type = bool },
},
.conditions = &.{
    .{ .name = .canMove, .reads = &.{ .projection(.movable), .state(.@"sync.status") } },
},

pub fn canMove(movable: bool, status: SyncStatus) bool {
    return movable and status != .busy;
}
```

- **The argument is a param,** `.of = .param(.id)`: of the top view in a view's own action, a
  global one and a `requires`, and the field of that name of the context in a route, as
  `.param(.id)` reads it. A projection that takes anything else doesn't compile: one that takes
  nothing is the live state. A condition that reads one stands where its param could, not in a
  task or a source.
- **The answer has few values:** a `bool`, an exhaustive enum or an optional of one, which the
  trial tries (section 6) and the simulator reads. A fact of a list, not the list.
- **The function takes the answer,** `A`, or `?A`. Where the view holds the param as a `?T` and
  it is null, `A` doesn't hold and `?A` gets null; where the view doesn't hold it, the
  condition doesn't hold. The app core is not asked either way.
- **The app core answers** by its reading hook `project` ([hooks.md](hooks.md)), on a read-only app core:
  the answer is a function of the model and the calls in flight, as the live state is.
- **An answer stands as long as the live state does.** The runtime asks for a projection and an
  argument when a condition first reads it, keeps the answer beside the live state, with a copy
  of the argument, and forgets both when it forgets the live state: after a hook that can change
  the model, and when the calls in flight change. Two reads of one projection and argument while
  the state stands see one answer.
- **The compiled machine says what a projection is.** `M.Projection` is the enum of the
  projections, `M.ArgumentOf(p)` the type of the param it takes, without `?`, `M.AnswerOf(p)` the
  type of its answer, and `M.Argument` and `M.Answer` the unions of them that the hook is called
  on. The variable of a projection is `projection.name`, its `M.conditions.kindOf` is
  `.projection` and its `M.ValueOf` is `?M.AnswerOf(p)`: null where the top view holds no
  argument. `M.conditions.argumentOf(p, params)` reads the argument the params of a view hold,
  null for none, and `M.conditions.projectionRead(variable)` names the projection a variable
  reads. `Runtime(M).answer(p, argument)` is a query of the answer, kept or asked for, beside
  `state()`.
- **A shell and a log see nothing of it.** The C ABI has no query of a projection, and the
  header has nothing of it. A log records the messages and replays them on a core that answers
  as the session's did; the digest of a machine takes in its projections.

### 6.2 Relations

Some values of the state go together for what the app knows of its data: the notes are synced
only while the account is signed in, a note in the trash is never pinned. The machine names each
such fact once, as a condition it declares that always holds:

```zig
.conditions = &.{
    .{ .name = .canSync, .reads = &.{ .state(.@"account.signedIn"), .state(.@"sync.status") }, .why = SyncWithheld },
    .{ .name = .synced, .reads = &.{.state(.@"sync.status")} },
    .{ .name = .syncedSignedIn, .reads = &.{ .state(.@"sync.status"), .state(.@"account.signedIn") } },
},
.relations = &.{.{ .always = .syncedSignedIn }},
// The log of the last sync, beside the global actions, Sync among them.
.{
    .name = .SyncLog,
    .kind = .main,
    .global = true,
    .requires = .{ .holds = .synced, .otherwise = .to(.NotesView) },
},

pub fn syncedSignedIn(status: SyncStatus, signed: bool) bool {
    return status != .synced or signed;
}
```

In `SyncLog`, which requires the notes synced, the account is signed in: Sync is never withheld
there for `signedOut`, and that reason is no point of the simulation in the view.

- **A relation is a condition without reasons** the machine declares, `.{ .always = .name }`. It
  reads what a `requires` reads but the error and the params whole: the live state, a window's,
  the view, a param of the view and a projection of one. It **stands in every open view that
  holds each param it reads**, by itself or by a projection.
- **The trial reads it.** The `when` of an action in a view is tried (section 6) only with the
  values the **facts** of the view leave: its `requires` and each relation that stands there,
  where it reads a variable the condition reads, or one another such fact reads. Each
  combination of their values in which a fact doesn't hold is left out. A reason no combination
  left gives is no reason of the condition in the view (`reasonsIn`), so no point of the
  simulation; where no combination left holds, the action is not available there, as for any
  condition that can't hold in a view. The facts that read a variable in common are tried as a
  group, apart from the condition, and leave the combinations of the condition's variables they
  read in which they can all hold; the condition is tried with those alone, beside every value of
  a variable no fact reads. What the facts rule out is never counted, so a condition of more than
  `tried_values` combinations is tried in a view whose facts leave at most that many. A group of
  facts with a variable of many values, or more than `tried_values` combinations, is left out of
  the trial; a condition with a variable of many values, or more than `tried_values` combinations
  left, is tried without the facts. In a machine that names no relation, the trial reads no fact,
  a `requires` neither.
- **What rules a reason out is named.** `M.conditions.ruledOut(view, owner, place, reason)` says
  which facts rule out a reason the condition could give by what it reads alone, such as `the
  relation syncedSignedIn, with the requires of SyncLog`, and null for another; the simulation's
  `whyNoPoint` and the message of a maker's `never` that names such a reason say the same
  ([simulation.md](simulation.md), section 5).
- **The simulator holds it.** After each event it holds each relation of every open view, read
  as the view's `requires` is, with its params and its window: one that doesn't hold is a
  violation, `the relation syncedSignedIn doesn't hold in NotesView` (architecture.md, section
  5.1). The runtime reads no relation: the app as it ships reads it only in what the compiled
  machine says can hold. A relation that is false makes an action absent where its condition
  would hold, and the simulation fails on it first.
- **The compiled machine names them:** `M.conditions.relations` lists the conditions in their
  order, and `M.conditions.brokenRelation(view, cx)` the first that doesn't hold in an open
  view. The digest of a machine takes them in; the header, the C ABI and a log hold nothing of
  them.
- A relation is named once, and names a condition the machine declares, without reasons, that
  reads no context, payload, error or params, and stands in some view; where it reads a window's
  state, each kind of each view it stands in has it (section 9).

## 7. Live state

`state` names the struct of the data the core publishes, such as the account, the notebook, the
editor and the settings. The app core builds it in its `state` hook, and the conditions read
it. It is typed, so Zig's compiler checks both.

### 7.1 Invariants

What the machine says of its state are its relations (section 6.2), which the simulator holds
of every open view. Whatever else must hold after every message the core handles is checked by
the project's simulation, in the `check` hook of its `World` ([architecture.md](architecture.md),
section 5.1).

### 7.2 Notifications

```zig
.notifications = &.{
    .{ .name = .watcher, .type = NotebookStatus },
    .{ .name = .appActivated, .type = Nothing }, // const Nothing = struct {};
},
```

A change from outside, such as a file watcher, reaches the app core's `onExternal`.
`notifications` declares each kind with the type of its data. A kind a source posts comes with a
run of it, `post(run, kind, data)` (section 7.3); one no source posts comes with
`notify(kind, data)`, and `notify` of a kind a source posts is refused. Over the C ABI a kind
that isn't declared, or data that can't be read, is `Rejected` and reaches no hook. A kind's
name is a lowerCamel dotted name, like an action's.

### 7.3 Sources

```zig
.sources = &.{
    .{ .name = .@"Notebook.Watch", .posts = &.{.changed}, .when = .notebookOpen, .request = Notebook },
    .{ .name = .@"Mail.Watch", .posts = &.{.arrived}, .when = .signedIn, .request = Mailbox, .runs = .many },
    .{ .name = .@"Sync.Due", .starts = &.{.AutoSync}, .when = .signedIn, .request = uim.Every },
    .{ .name = .@"App.Active", .posts = &.{.appActivated} },
},
```

Some messages come from outside without being asked for: a file changed, a minute passed, a
task is due. The machine names where each comes from: a **source**, with the kinds of
notification it posts, the tasks it starts, an optional condition `when`, an optional type
of request, and how many runs it has, `runs`.

- **A source is on once per request.** After each message the runtime reads each source's
  condition, which reads the live state and the top view as a task's does, and, while it holds,
  the source's requests from the app core's hook `sources(source)`, which answers
  `M.SourceRequestsOf(source)`. Each request is a **run** of the source, with an id of its own:
  a request that is new is turned on, one that is gone is turned off, one given again runs on,
  and every run of the source is turned off when the condition stops holding. Requests are
  compared by their values, and one given twice is one run. Every run is off after the session
  ended.
- **Of a window or of the app.** `window` names the kind a source is on in: it is on per window
  of that kind, while its condition holds there, reading that window's state and top view; the
  hook is asked with the window, `sources(source, window)`, and each run belongs to it. Its runs
  are off while the window has no view open, and from its close and its `.reopen` on. A source
  without one is the app's: it is on with no window open, reads the live state of the app alone,
  and its runs start the app's tasks. In a machine that names no windows every source is of the
  kind `main`.
- **A source has one run or many.** `runs` is `.one` by default: the hook answers `?R`, where
  `R` is the source's type of request, a request or none, so the source is on at most once by
  the type of its hook. A source of `.many` runs, such as one that watches each mailbox of a
  list, answers `[]const R`, and is on once per request. A source without a type of request is
  on once while its condition holds, and needs no hook; `.many` on one is refused (section 9).
- **The driver hears of each run** turned on and off (`takeSources()`), as it takes the effects
  a message asked for, and runs it from on to off (architecture.md, section 6.4).
- **A message of a source names its run.** What a run posts, `post(run, kind, data)`, reaches
  the app core's `onExternal`, and a task it starts, `post_task(run, task)`, starts as
  `start_task` would. One of a run that is off is refused as `run_off`, and one of a kind or a
  task its source doesn't name as `wrong_source`. Each kind is posted by one source at most, and
  each task started by one.
- **A run that ends by itself is off**: the driver tells the runtime with `end_run(run,
  error)`, with the error it ended with, or none, which the app core's `onSourceEnded` is
  handed. The runtime turns it on again once the request is given anew after a message without
  it, or the condition holds anew. The end of a run that is off changes nothing.
- **An interval** is a source whose request is `uim.Every`, a number of milliseconds, that posts
  one kind or starts one task: the library's `uim.host.every` runs it, and the app core's hook
  sets how long the interval is. With `at_once` (`uim.Every.minutes(1).atOnce()`) a run posts as
  it is turned on, and after each interval; without it, after each interval only. The kind
  carries nothing or a time, `uim.Instant`; a source of an interval whose kind carries anything
  else is refused (section 9), and one that starts a task posts no time.
- **The time is posted by an interval.** A message carries no time and no hook is handed one: an
  app core that words something by the time keeps the time in its model, set by the kind of an
  interval that carries a `uim.Instant`, milliseconds since the Unix epoch, UTC, which the host
  reads from its clock as the run posts. An app core that needs the time from its first view asks for it at once. A text
  worded by the time is as old as the last time posted, at most the interval; the time of one
  event, closer than that, is the result of an effect. A wall clock is set and jumps, so a time
  posted may be before the one the model has: an app core takes a negative difference of two
  times as none.

  ```zig
  .notifications = &.{.{ .name = .tick, .type = uim.Instant }},
  .sources = &.{.{ .name = .Clock, .posts = &.{.tick}, .when = .signedIn, .request = uim.Every }},

  pub fn sources(_: *const App, _: Allocator, comptime source: M.Source, _: ?M.WindowRef) M.SourceRequestsOf(source) {
      return uim.Every.minutes(1).atOnce();
  }
  pub fn onExternal(app: *App, comptime kind: M.NotificationKind, _: ?M.WindowRef, data: M.NotificationOf(kind)) void {
      switch (kind) {
          .tick => app.now = data.milliseconds,
      }
  }
  ```

### 7.4 What is sometimes so

```zig
.sometimes = &.{ .many_pages, .read_retried },
```

What must always hold the app core asserts, by its name, with `uim.Always.at(.name, condition)`,
which ends the process where the condition fails and names the assertion; its names are enum
literals the machine doesn't declare. What must sometimes be so, a list that runs to more
than one page, a read tried again, a branch only a rare course takes, the machine names in
`sometimes`, and the app core states with one line where it holds, in whatever function it
holds, however far from a hook:

```zig
const Sometimes = uim.Sometimes(M);

fn pagesOf(rows: u32, per: u32) u32 {
    const pages = std.math.divCeil(u32, rows, per) catch unreachable;
    Sometimes.at(.many_pages, pages > 1);
    return pages;
}
```

- **Each name is a point** of the simulation (architecture.md, section 5.1): a session counts
  it in the message whose hooks stated it, an exploration seeks it, a journey's counter counts
  it, and a test that holds what was missed fails on one no seed and no journey reached. A name
  declared that no line states is one no session reaches, and shows as missed.
- **The names are checked:** a name the machine doesn't declare doesn't compile, and one
  declared twice is refused (section 9). They are in no table, no header and no log: a shell
  has nothing to do with them, and a machine's digest is the same with them or without.
- **The app core reads nothing of it.** While the runtime handles a message, it installs a
  record of its own in a variable of the thread, and the line writes into it; what a hook
  decides is the same with it or without, and a replay of a log decides the same. A hook called
  between two messages, by a driver's query, states into no record.
- **Outside a test it is nothing.** The call is on where `builtin.is_test` is true, and in a
  program whose root file declares `pub const uim_options: uim.Options = .{ .sometimes = true };`,
  such as one that runs sessions of the simulator. Elsewhere, as in the app that ships, the call
  returns at once and the runtime installs nothing. The condition is worked out by the line, so
  it reads what its function has at hand, as an assertion does.

## 8. Forms

```zig
.forms = &.{
    .{ .name = .CreateNoteDialog, .type = NoteFields }, // struct { title: ?[]const u8 = null, … }
},

.{ .name = .CreateNoteDialog, .kind = .dialog, .form = .CreateNoteDialog, … },
```

Form rules live in the app core, which every shell shares, not in the machine. A form has two
parts: its fields, whose type the machine names, and an envelope the library adds: whether the
form is valid, the state, the error and the hint of each field, how many edits of it the runtime
has received, and how many submits of it were refused.

1. **Declaring:** `forms` names each form with the type of its fields, a struct whose every
   field is `?T`, so that an edit can leave it out. A view names one as its `form`. A form is
   declared nowhere else. `M.formOf(view)` is the form of a view, or null, at compile time and
   at run time.
2. **Editing:** field edits go to the app core with `edit(form, fields)`. They are not actions,
   and they are refused if no open view has the form. An edit sends the fields that changed,
   and takes the actions its fields send, those whose `on_edit` names them (section 3.1).
   The app core keeps the values: it merges each edit, presets the values when a view opens,
   and may set them in a reducer. `uim.FormStore(M)` holds them for it: a field of the app core
   with `get`, `set`, `open`, `openFor`, `close` and `edit` per form, each form null while it
   is not open. `open` sets a form to the `initial` of its fields type, a
   `pub const initial: @This()`, or to every field null for a type without one. A form opens
   with the params of its view: `openFor(view, params)`, called from `onOpen`, opens the form
   of `view` as `open` does and sets each field that has the name of a param of the view to
   that param. A param of type `T` or `?T` sets a field of type `?T`, and one that is null
   leaves the field as it starts; a param and a field of one name and other types don't
   compile, for every view of a machine whose store is made. `openFor` does nothing for a view
   without a form; `open` opens a form no view opens, or one that
   outlives its view. A preset from the model is set after, with `edit`. `edit` merges the
   fields an edit sends into what the store holds. The store copies what it keeps.
   The defaults of the fields don't say what a form starts with: each is null, which is what an
   edit that leaves the field alone sends.
3. **Validating:** the app core's `validate(form)` returns the fields as it holds them, with an
   error and a hint per field (null for none) and the fields that are quiet. The runtime asks
   for the form of each open view when the view opens, after an edit, before an action with
   `valid_form`, and whenever the model may have changed since: the facts a rule reads, such as
   the names already taken, can change while a dialog is open. It keeps the answer until a hook
   that can change the model runs.
4. **The state of a field** is one of three, `uim.runtime.FieldState`: `valid`;
   `quiet`, not valid with nothing to show yet; or `error`, not valid with its error to show. A
   field with an error is in `error`; one without an error that `validate` marks in `quiet` is
   quiet; any other is valid. A form is valid when every field is. So an app core says that a
   field is not valid apart from what it shows: a required field that is empty and was never
   edited is quiet, and its form can't be submitted while its error says nothing yet.
   `Checked(form).quieten(field)` makes a field with an error quiet; `state(field)` reads it.
5. **Showing:** every `Shown` of a view with a form carries the form in the view's entry,
   wherever the view is in the stack: what `validate` said,
   `valid`, `edits`, the number of edits of that form the runtime has received in the window
   while the session runs, whatever it made of them: applied, stale, for a form no open view
   has, or unreadable over the C ABI, which counts in the window the edit was sent to; an edit
   to a window that is not open counts nowhere. `refused` is the submits of it the form
   refused. A shell shows
   the error of a field that has one; a quiet field has none. A shell counts the edits it sends
   for a form; a text field that has sent more edits than an event counts is ahead of it, and
   keeps its text.
6. **Gating:** the machine only reads `valid`, through `valid_form` on the actions that submit.
   Such an action is not available while its form is not valid.
7. **Refusing:**
   a submit sent while its form is not valid, which nothing else keeps out (it is not stale or
   busy, its `when` holds and its payload is of its type), is refused by the form, not rejected.
   Nothing runs and the current error stays; the form's `refused` counts it, the app core's
   `onRefused(form)` hears of it, and the top view is shown again with what the app core made
   of it, such as the errors of its quiet fields. Sent to a view under transient views, it
   closes them first (section 3.1).
8. **Re-checking:** the operation behind a submit validates again as it builds its request, and
   so does one that a confirmation leads to. If that check fails it returns `Form.Invalid`,
   which is routed to `.stay`: the dialog stays open, the input is kept, and the error is shown.
   Behind a confirmation it is routed to `.back`: the confirmation closes, and the view with the
   form under it shows the error. `prepare` only reads; the app core hears of the error it
   returned in `applyError` ([hooks.md](hooks.md)).

A multi-step flow has one form, and therefore one validity flag, per step.

**Labels.** A form's fields type may declare a label per field, as an enum declares the text of
its cases (section 1.3):

```zig
const NoteFields = struct {
    title: ?[]const u8 = null,
    pinned: ?bool = null,

    pub fn label(field: std.meta.FieldEnum(NoteFields)) []const u8 {
        return switch (field) {
            .title => "Title",
            .pinned => "Pin to the top",
        };
    }
};
```

- **Every field or none.** A type that declares `label` labels every field, each with a text
  that is not empty; one that declares none has no labels. A form whose type has a field
  without a label doesn't compile (section 9).
- **Reading.** `M.FieldOf(form)` is the enum of the fields of a form, in their order, and
  `M.labelOf(form, field)` the label of a field, null for a form without labels, for an app
  core, a test and the simulator. The header has `<p>_<Form>_label(field)`, which takes the
  `<p>_<Form>_field` that `_error` and `_hint` take and returns the label, `NULL` for a value
  that is no field. A label never changes, so no event carries it.
- **Forms of one fields type** have the same labels, as they start alike.
- **A field has other words beside its label,** one per public function of the fields type that
  takes the field alone and returns a `[]const u8`, such as
  `pub fn placeholder(field: std.meta.FieldEnum(@This())) []const u8` for what an empty field
  shows. The header has `<p>_<Form>_<word>(field)` for each, as it has `<p>_<Form>_label`, and a
  word that no field needs is the empty text. A function that takes more than the field, or
  returns something else, is no word, and a word whose C name the header has already, such as
  `hint`, doesn't compile.
  `uim.check.fieldWordsOf(F)` lists them, in the order the type declares them.
- A word of a field never changes: a text that depends on the model, such as a suggested name,
  is a field of a view model.

**Secret fields.** A field of type `?uim.Secret` is a secret field, such as a password:

```zig
const SignInFields = struct {
    user: ?[]const u8 = null,
    password: ?uim.Secret = null, // uim.Secret: struct { text: []const u8 }
};
```

- **The app core sees what was typed.** An edit carries the text, the form's view model
  carries it as it carries any field's, and an app core validates it and puts it in the
  request of an effect as it does a text.
- **A log holds only whether it is empty.** `uim.Secret` declares `logged`, which keeps the
  empty text and gives `"•"` for any other; a log writes that, and the check of each line hashes
  it, wherever a secret is in a message, an event, an effect or a run of a source
  ([architecture.md, section 5.2](architecture.md#52-recording-and-replaying-a-session)).
  A replay hands the app core `"•"` in its place, so an app core decides nothing by more of a
  secret than whether it is empty: a session where it does replays otherwise, at the first
  message where it did. A secret is kept out only as long as it is a `uim.Secret`: one an app
  core copies into a plain text is a text, and is written whole.
- **A shell draws it hidden.** The header has `uim.Secret` as the struct `<p>_Secret` with its
  `text`, where a text field is a `const char *`; a shell knows a secret field by that type and
  draws it with its platform's field that hides what is typed. A machine with a type of its own
  named `Secret` among the types that cross the C ABI doesn't compile (section 9).
- **The store overwrites it.** `uim.FormStore(M)` overwrites the bytes of each secret it held
  before it frees them: when the form closes, is set again (an edit sets it) or the store is
  deinitialized. The other copies are not overwritten: those the runtime makes of a request and
  of the fields of an event, those the C ABI makes for the shell, a queued edit, and what an app
  core or an executor keeps.

## 9. Checks

A machine is checked when the core is compiled. Zig's compiler checks what Zig can say:

- The machine has the shape of `uim.Machine`, and a type it names exists.
- A constant in an action's `params`, or in the `params` of a way of a route, fits the param of
  that name, and names a param some view or operation declares.
- A condition's function reads its parameters as their types say.
- A condition that is tried at compile time (section 6) runs there. One whose function can't,
  as one that reads a global `var`, fails with `unable to resolve comptime value` at the line
  of its function: Zig has no way to tell beforehand whether a call can run at compile time.

`uim.Compiled` checks the rest. The first problem is a compile error that says where it is,
such as `views.Home.actions.open: reaches Item without its required params: id`:

- The machine gives both `holds` and `holds_of`, such as `holds_of: the machine gives holds too:
  it gives one of them`.
- A condition is declared twice; `holds` (or what `holds_of` gives, `holds_of(M)` in the
  message) has no function of its name, or one that returns
  something else than `bool`; its function takes another number of parameters than the
  variables it reads, or a parameter of another type than its variable or `?` of it; it reads a
  path the state doesn't have, a param no view, operation or payload declares, or a projection
  the machine doesn't declare (section 6), such as `conditions.idle: it reads the state
  sync.status, a Status, but its function takes a bool there`.
- A projection is declared twice; it takes something else than a param, or a param no view,
  operation or payload declares; its answer has more values than a `bool`, an exhaustive enum
  or an optional of one (section 6.1), such as `projections.infoOf: its answer, a ?ItemInfo,
  has too many values to try; a projection answers a bool, an exhaustive enum or an optional of
  one`.
- A condition's `why` is not an exhaustive enum with a value; its function returns something
  else than `uim.Holds(Why)` of it, or `uim.Holds` without `why`; in the `when` of an action, it
  takes as a `T` a param the view holds as a `?T`, or as an `A` the answer of a projection of
  one (section 6).
- A condition reads what its place doesn't have: the context, the payload or the error outside
  a route, a param, the params or a projection in a task or a source, the params in a route;
  or, in a route, takes the view as a `View`; or, in the `when` of a view's own action or its
  `requires`, the params as
  another type than the view's, such as `tasks.Sync: the condition "hasPath" reads the param
  path, which a task doesn't have`.
- A target, a task's `op`, a view's `form` or a condition is not defined.
- A source is defined twice; it posts a kind `notifications` doesn't declare or starts a task
  the machine doesn't have, or one twice; two sources post one kind, or start one task
  (section 7.3), such as `sources.Other.posts.tick: the source Clock posts it too; a kind comes
  from one source`. Its condition reads a param or the params. It has `.many` runs and no type
  of request.
- A view, a route or an operation is defined twice, or a task has the name of one of them; an
  action is defined twice in one view.
- `max_depth` is 0: a window's stack holds its main view.
- An action of one name takes different payload types in two places, or a payload in one and
  none in another (section 3.1).
- Two params or payload fields of the same name have different types, other than `?` (section
  3.2). Two lists of the same name have different item types (section 3.4). Two payload types
  have the same name.
- The state, a view's `params` or `view_model`, a payload, an operation's `params` or the
  fields of a form are not a struct.
- `app_error_model` is not a struct, or is named where no operation's error can stay the app's
  (section 3.5), so no model would be built: `app_error_model: no operation's error stays the
  app's`.
- A view's `requires.otherwise` isn't `.back`, `.home` or a view; it is `.back` or `.home` on a
  main view, or a view other than a main view on a main view, which the view it names takes the
  place of at the bottom of the stack.
- `valid_form` is used on a view without a form or on a global action, or a field of a form is
  not `?T`.
- An operation has `subject = true` and the machine names no `subject` type, or has
  `reads = true` and no subject.
- An operation's `keeps`, or what its `keeps_of` gives, is not a struct, or has a field without a
  default; an operation gives both `keeps` and `keeps_of`.
- An effect is defined twice or called `done` or `fail`; an operation lists an effect the
  machine doesn't have, or one twice; no operation lists an effect.
- Of the questions (section 5): an operation's `asks` names a view the machine doesn't have, or one twice, such as
  `operations.Op.Sync.asks.Passphrase: the machine has no such view`; an operation that asks is
  concurrent (`operations.Op.Sync.asks: a concurrent operation never navigates, so it asks
  nothing: a call that asks is blocking or detached`) or not `cancellable` (`a question can be
  cancelled, so an operation that asks is cancellable`), or lists an effect called `ask` or
  `asked` (`operations.Op.Sync.effects.ask: an operation that asks lists no effect called "ask":
  its question is called so in \`step\``). A view an operation asks with is not a dialog, has a
  `requires`, or takes the global actions (`views.PassphraseDialog: a view an operation asks
  with takes no global actions but the ones that quit and close`); it has no action whose `do`
  is `.answer`, or none whose `do` is `.cancel` (`a view an operation asks with needs an action
  that cancels`); another action of it does more than stay, quit or close the window
  (`views.PassphraseDialog.actions.later: an action of a view an operation asks with answers,
  cancels, stays, quits or closes the window: it is left by the end of its question alone`). A
  target opens it (`views.Home.actions.ask: it opens PassphraseDialog, which an operation asks
  with: only its call opens it`): its params are those `step` gives with `ask` alone, which
  `M.AskOf(op)` holds whole, so no way supplies them and none is checked for them. `.answer` or
  `.cancel` is the `do` of an action of a view no operation asks with (`views.Lone.actions.yes:
  it answers or cancels a question, but no operation asks with the view`), or stands anywhere
  else, such as `operations.Op.Sync.errors.any: .answer and .cancel are the do of an action of
  a view an operation asks with`.
- The operation a quit runs first (`at_quit`, section 10) has a `then` other than `.quit`
  (`operations.Op.Save: a quit runs it first, and quits after it: its \`then\` is .quit`), error
  routes, params or a mode; or an action, a route, a `then`, an error route or a task reaches it
  (`views.Home.actions.save: it reaches Op.Save, which a quit runs first, at the quit and nowhere
  else`). Its question counts over every stack a window can hold (`uim.stacks`).
- A `.cancelOf` names an operation that is not `cancellable` (`views.Home.actions.stop: a call
  of Op.Sync can't be cancelled, so no action cancels it`), or one no call of which is made where
  the action is taken: in a kind of window a view that takes it is shown in (`no call of Op.Sync
  is made in a window the action is taken in, so it has none to cancel`), or in no window for an
  app action (`a call of Op.Sync is made in a window alone, and an app action cancels those made
  in none`). Where the operation is blocking or detached, its target starts a blocking or
  detached operation or reopens the window (`it goes on to start a blocking or detached
  operation, or to reopen the window, where a call of Op.Sync holds the window's slot until it
  ends`). A `.cancelOf` stands anywhere but the `do` of an action, or holds another
  (`operations.Op.Sync: a .cancelOf is the do of an action alone, and holds no other`), or goes
  on at `.answer` or `.cancel`. In a view an operation asks with, it is refused as any target
  that does more than stay, quit or close.
- A name in the `starts` or the `stops` of an action or an operation is no task
  (`views.BookView.actions.book.close.stops.Indexing: the machine has no such task`), or is
  listed twice (`the task is already listed`). A task of a kind is named by an action taken
  elsewhere (`views.ReadView.actions.read.stops.Count: Count is a task of Shelf, and the action is
  taken in a window of Reader: an action starts and stops the tasks of the kind of window it is
  taken in, and the app's`), or by an operation a call of which is made elsewhere
  (`operations.Op.Fetch.starts.Index: Index is a task of Reader, and a call of the operation is
  made in a window of Shelf: an operation starts and stops the tasks of the kind every call of it
  is made in, and the app's`). A task in `stops` runs an operation that is not `cancellable`
  (`… .stops.Peek: a call of Op.Look can't be cancelled, so nothing stops it`). The operation of
  a task names either list (`operations.Op.Look.starts: the task Peek runs it, and a task's call
  starts and stops no task`), or the one a quit runs first does (`operations.Op.SaveAll.stops: a
  quit runs it first, and stops every call: it starts and stops no task`).
- What an `.over` goes on at undoes the view it shows (section 3): it is, or reaches through the
  cases and `otherwise` of its routes and the `then` of its operations, `.back`, `.home`,
  `.replace`, `.quit`, `.close`, a target of the windows, a main view or a view whose kind closes
  the first, such as `views.Home.actions.go: the target it goes on at over Library reaches .home,
  which undoes the view it shows`. The error routes of those operations are not followed. A
  name in `.over` that is no view of the machine doesn't compile, nor does one that is a route or
  an operation.
- A view the model opens (section 3) is not a dialog (`views.ChangedOnDisk: a view the model
  opens is a dialog`), has a `requires` (`a view the model opens has no requires: its condition
  is that`), or is one an operation asks with (`a view an operation asks with is opened by its
  call alone`). Its condition reads a param, the params, a projection or the error
  (`views.ChangedOnDisk.opens: the condition "changed" reads the param id, which a dialog the
  model opens, over any view, doesn't have`); a param it holds that isn't `?T` is none of the
  params of every kind it opens in (`views.ChangedOnDisk.opens: reaches ChangedOnDisk without
  its required params: id`). `in` is left out where the machine names windows (`the machine
  names windows: \`in\` names the kinds it opens in`), named where it names none, or names a
  kind twice; a kind the machine doesn't have doesn't compile. A target opens it
  (`views.Home.actions.reload: it opens ChangedOnDisk, which the model opens: only its condition
  opens it`), or an action it takes goes `.back`, `.home` or `.replace`s, after a `.cancelOf`
  too (`views.ChangedOnDisk.actions.later: a view the model opens is left when its condition
  stops holding`).
- A turn is named twice in `turns`, or an effect takes a turn `turns` doesn't name, such as
  `effects.Save.turn: the machine names no turn Library in \`turns\``.
- A name is declared twice in `sometimes` (`sometimes.many_pages: the name is already named`).
- A relation (section 6.2) is named twice (`relations.syncedSignedIn: the relation is already
  named`); it names a condition the machine doesn't declare, or one with reasons
  (`relations.canSync: the condition names its reasons, notes.SyncWithheld; a relation is a
  condition without reasons, which always holds`), or one that reads the context, the payload,
  the error or the params; or it stands in no view (`relations.isPinned: it stands in no view:
  none holds each param it reads`). One that reads a window's state is checked where it stands
  as a `requires` is, among the windows below, such as `relations.clean in views.Shelf: it reads
  the window's dirty, a u8 in Lib but a bool elsewhere; …`.
- `then` is used on an action whose `do` isn't an operation or a `.replace` of one.
- A view other than a main view has no actions.
- `error_data` declares an error the runtime raises itself (section 5.3).
- `core_errors` names an error the runtime raises itself, one twice, or one of `other_errors`
  (section 5.4).
- A view, route or operation can't be reached from `start`, an app action or a task, where a
  task reaches its operation and the views that ask, and not what the operation leads to, as its
  call follows no target; a route of a kind's `errors` or of the machine's is one no operation
  leaves an error to, where its call follows its routes (section 5), such as
  `windows.Panel.errors.any: no operation of a window of Panel leaves an error to it` or
  `errors.any: no operation leaves an error to it`; no target opens a kind of window.
- Of the windows (section 3.5): a kind is named twice, or its params or state are not a struct;
  a task or a source names a kind the machine doesn't; a source of the app starts a task of a
  kind, or one of a kind a task of another; a machine that names no windows closes one; two
  global actions close a window, or an app action does; a `.reopen` is reached with no action or
  operation on the way, from a kind's or the machine's `start` or the target of an `.openAt`; an
  `.openAt` opens a kind whose `start` can take the window's slot before a view; a `.reopenWith`
  is anything but the `then` of an operation, its own or an action's, such as `views.Home.actions.go:
  a .reopenWith is the then of an operation alone: it reopens the window with what the call that
  ended found`, the `then` of a detached or a concurrent operation, or one of an operation names
  another kind than another of it; a `.openWith` is so too, such as `views.Home.actions.go: a
  .openWith is the then of an operation alone: it opens a window with what the call that ended
  found`, and a `.reopenWith` and a `.openWith` of one operation name two kinds; what runs in no
  window goes on to a view, an `.over`, `.back`, `.home`, `.replace`, `.reopen`, `.reopenWith` or
  `.close`, such as
  `app.actions.home: it goes on to the view Home where it runs in no window: from the start, an
  app action or an app task`, a route of the machine's that an operation reached there leaves an
  error to among them, named with the operation, such as `errors.any (from operations.Op.Page):
  it goes on to the view ErrorDialog where it runs in no window: …`; a condition of an app
  action, task or source reads the view, a
  param, the params, a projection or the window's state, or one of a route reached in no window
  the window's state; a variable `.window` is read in a kind whose state lacks it, or has two
  types in the kinds it is read in. A projection is read wherever its param is in the context, in
  a route reached in no window too, and one of a param only a window's params give is refused
  there as any read of that param is.
- A detached operation's `then` leads to a blocking or detached operation, or one of its error
  routes closes a view, or a route of a kind or of the machine it leaves an error to where it is
  reached does (section 5.2), such as `windows.Doc.errors.Cancelled: the detached operation
  Op.Sync leaves an error to it, so it can't close a view`.
- An action, a case of a route or its `otherwise` has a constant that is null.
- What an action is given (`given`, section 3.1) is not a struct, or has a field that is no param
  some view, operation or payload declares, is of another type than the param up to `?`, or has
  the name of a field of the action's payload or of one of its constants, such as
  `views.Home.actions.open.given.id: the payload has a field of its name too; a send has one
  value of a name`.
- An action an edit sends (`on_edit`, section 3.1) is a global action or an app's, of a view
  without a form, names a field its form doesn't have or a secret field, has `valid_form`, names
  a field another action of its view names, has a payload other than a struct of one field of
  the field's name and of the type it holds, or a `do` that leads to a view, such as
  `views.FindPanel.actions.find.text.edited.on_edit: its payload's text is ?[]const u8, the
  field holds []const u8`.
- A view or operation can be reached without one of its required params. A param counts as
  supplied if the view the action is sent in requires it, if the action sets it in `params`,
  if the action's payload requires it, if the action is given it as a `T`, if the window it is
  in requires it, or if a way of a route on the way to it sets it. A param the action is given
  as a `?T`, or the view holds as one, counts where the action's `when` proves it: where the
  condition holds for no value of what it reads with the param null, tried at compile time
  (section 6). Each way is followed with what it supplies. A window opened or reopened needs the
  required params of its kind the same way. `start`, a task of the app and a `requires` supply
  none but the window's.
- `texts` is not a struct, has a field, or declares something that is not a constant text; a
  text is not UTF-8 or holds a zero byte. The `text` of an enum among the types that cross is
  not `fn (E) []const u8`, the `text` of a union is not `fn (std.meta.Tag(U)) []const u8`, or
  a case's text, or another word of it, is not UTF-8 or holds a zero byte (section 1.3), such
  as `Area.help: of trash: the text holds a zero byte, which ends a C string`.
- The `label` of a form's fields type is not `fn (std.meta.FieldEnum(F)) []const u8`, or the
  label of a field is empty, is not UTF-8 or holds a zero byte, or another word of a field is
  not UTF-8 or holds a zero byte (section 8), such as `forms.Note.label: of body: the label is
  empty; a form that declares labels labels every field`.
- A type of the machine named `Secret`, among the types that cross and the types they hold, is
  not `uim.Secret`, whose C name `<prefix>_Secret` tells a shell that a field is secret
  (section 8), such as `forms.Login: the type app.Secret is named as uim.Secret, whose C name
  <prefix>_Secret tells a shell that a field is secret; a type of the machine is named
  otherwise`.

- A condition with reasons in the `when` of an action takes as a `T` a param the action is
  given as a `?T`, or a projection of it as an `A`, as for a param the view holds as a `?T`
  (section 6). The trial and `canHold` take the fields of what an action is given as params the
  place holds, and an app action's condition reads them, with the projections of them.
- A condition with reasons gives one of them for no value of what it reads in any view where
  an action's `when` names it and can hold, or no action's `when` names it (section 6), such as
  `conditions.canSync: it gives the reason syncing for no value of what it reads, in any view
  where an action's `when` names it and can hold`.

The declarations of the conditions are checked first. Reachability is only checked on a machine
without the problems before it, the windows after that, then `app_error_model`, detached
operations after that, params after that, then texts, then the words of the forms' fields, then
the name `Secret`, and the reasons last.

The C ABI (`uim.abi.Abi`) and the header (`uim-gen`) check one thing more: every type that
crosses has a C layout (section 1.2). A type without one is a compile error that names where it
crosses: the place in the machine that first uses the type that holds it, then the path from
that type through fields and cases, with `[]` for the items of a list, such as
`views.Home.actions.pick.payload: in app.Pick.where.line: C has no type for a u7`. The place is
a view's `params`, `view_model` or one of its `lists`, the `payload` of an action of a view, a
global one or an app's, a kind of window's `params`, an effect's `request`, `result` or
`progress`, the `subject`, an entry of `error_data` or `notifications`, a form, a source's
`request`, the `settings`, or the `app_error_model`. A machine that only runs on the runtime or
in the simulator needs none.

`uim.FormStore(M)` checks one thing more when it is made: a param of a view and the field of
the view's form of that name have one type, `T` or `?T` for a field of type `?T` (section 8).
A param of another type is a compile error that names the view, the param and the form, such
as `views.Edit.params.pinned: the param is a ?u8, but the field of its name in the form Note
is a ?bool; …`. A machine whose app core keeps no `FormStore` isn't checked for it.

A route of a source to `uim.host.every` (`Host(M).sourceRoute`) checks one thing more
(`uim.check.everySource`): the source's request is `uim.Every`, and it posts one kind, whose
data is nothing or a `uim.Instant`, or starts one task. Another is a compile error, such as
`sources.Clock: uim.host.every runs a source that posts one kind or starts one task, but it
posts 2 and starts 0`, or `sources.Clock: uim.host.every runs a source that posts a kind that
carries nothing or a uim.Instant, but tick carries a Count`.

A route of an effect to `uim.host.wait` (`Host(M).Executor.of(effect, uim.host.wait)`) checks
one thing more (`uim.check.waitEffect`): the effect's request is `uim.Wait`, and it has no
result and no progress, such as `effects.Pause: uim.host.wait runs an effect that has no result,
not app.Hits`.

A test of the project checks one thing more, when it runs: no stack a window can hold is
deeper than the machine's `max_depth` (section 3).

```zig
test "the stacks a window can hold are within max_depth" {
    try uim.stacks.expectBounded(M);
}
```

`uim.stacks` lists the stacks a window of each kind can hold, from the machine's tables alone,
and the test fails with the first that is deeper, by its views, the bottom one first, such as
`a window of main can hold a stack of 4 views, and the machine's max_depth is 3: Home, A, B, A`.
`uim.stacks.problem(M)` returns that text, and `uim.stacks.listing(M, .{})` the list, with the
deepest stack of each kind (`deepest(kind)`). The list follows what the runtime does, and takes
every way what the tables don't say:

- **Actions.** Every action the top view accepts is taken, but the app's, which act in no
  window, and every action of a view that only transient views cover, from the stack with the
  views over it closed. While a detached call holds the slot of the window, the actions that could start a
  blocking or detached operation are not (section 5.2); while a blocking call holds it, none is,
  but while it asks (below).
- **Conditions.** A condition holds or doesn't: every case of a route and its `otherwise` are
  taken, and the `requires` of each open view fails, which leaves it where it is (section 3.3).
  A view left so is no deeper in the stack than it was, but a dialog the model opens that is
  left from under a view it opened over itself may open again over that view: a stack the
  listing names is one the machine allows that way.
- **Operations.** An operation fails where it is reached, with each of its error routes and
  each route of the window's kind and of the machine's it leaves an error to (section 5), and so
  does a blocking or detached one reached while the slot is taken.
  Otherwise a concurrent one goes on with its `then`, a detached one takes the slot and goes on
  with its `then`, and a blocking one takes the slot.
- **The call in the slot ends,** from every stack reached while it holds the slot: a blocking
  one with its `then`, an action's in place of its own, or with an error route; a detached one
  leaving the stack as it is, or with an error route.
- **Questions.** The call in the slot asks with each view its operation names in `asks`, over
  the stack, from every stack reached while it holds the slot with a view open. While that view
  is on top, its actions are taken as beside a detached call, a blocking one's too, and the call
  doesn't end; an answer or a cancel closes the view, the call holding the slot still. So a view
  asked with counts over every stack its operation's call can be in flight under.
- **The views the model opens.** Each opens over every stack of its kinds between two messages
  that holds none of them, where the slot holds no blocking call that asks nothing and no
  question is on top; its actions are taken from there, and its `requires`, `.back`, closes it.
- **Windows.** The target of each `.openAt` and `.openWith` of the kind, wherever it stands in
  the machine, is followed from every stack whose slot is free. A `.reopen` and a `.reopenWith`
  begin at the
  `start` of the kind they name, or leave the window as it is, where another window has the
  params or a call holds the slot.
- **An `.over`.** Its view is shown, and its target followed in the same message over the stack
  that makes.
- **A call that waited for its turn.** A blocking or detached call that waits for the turn of
  its subject (section 5) begins, and may end, inside the message that freed the turn: when a
  concurrent operation replaces a call of its own whose step waited for the turn of an effect,
  before that operation goes on with its `then`; and when a call ends, before its own `then` or
  error route is followed. What such a call leads to in the window, the end of the call in its
  slot or the target of an `.openAt`, is taken between those two steps.

The list allocates nothing: it is held in arrays whose sizes `uim.stacks.Sizes` names, and a
machine too large for them is refused with the size to raise, such as `the machine is too large
for the listing of its stacks: more than 16384 states; a listing with a greater \`states\` in its
uim.stacks.Sizes holds it` (`expectBoundedWith(M, sizes)`). So it runs when a machine is compiled
too, for a machine small enough to afford it: `comptime uim.stacks.problemAtComptime(M, sizes)`.

`App.of` checks the app core against the machine (`uim.check.appCore`): it has the hooks the
machine needs, such as `step` for a machine with effects, `prepare` for one whose operations
have a request type, `sources` for one with a source with a type of request, `whyNot` for
one with a condition that names its reasons, `project` for one that declares projections,
`given` for one with an action given something, `appErrorModel` for one that names
`app_error_model`,
`windowState` for one with a kind of window with a state, `opens` for one with an
`.openEach` and `reopens` for one with a `.reopenWith` or a `.openWith`. One without is
a compile error that names the hook, such as
``App has no `step` hook for the machine's effects``. A reading hook ([hooks.md](hooks.md)) takes
`*const T` or `T` by value; one whose first parameter is a pointer it can write through is a
compile error that names the hook and what it must take, such as
`App.viewModel must take *const App: it only reads`.

## 10. Runtime contract

These are the events the runtime produces:

- `Shown(windows, app_actions, error, app_error_model, running, quit, withdrawn)`:
  A window opened, closed or came to the front, a view opened or closed, was shown again, or the
  data of an open view changed. `windows` has an entry for each open window, in the order they
  opened, none at all a normal state (section 3.5): its id, its kind, its params, its stack,
  error, actions and revision, whether it is `closing`, and `front`. Its `stack` has an entry
  for each open view, the bottom one first and the top one last, empty only while a blocking
  call of the window runs before its first view: its view, its kind, its params, its view model
  (section 3.4), and what it offers: `actions`, those its view offers now, its own, its global
  ones and the app's, `withheld`, those not offered for a reason of their condition, each with
  its reason and `why`, its words (section 3.1), none of them among its `actions`, its `form`
  (section 8), and `covered`, what is over it. Render each view, its controls among it, from its
  entry. The window's `actions` are what a send to it takes now: what the top view offers, and
  what a view under it that only transient views cover offers where the top view takes no action
  of the name; with no view open, the action that closes and the app's. `top()` is the last
  entry, `find(view)` and
  `modelOf(view)` find a view's entry wherever it is in the stack. `revision` changes whenever
  the window's view stack changes. `app_actions` are the app's actions offered with no window,
  and `error` the app's error that no window shows: that of a call made in no window whose error
  route went on in no window, until an accepted action of the app clears it; a shell shows it
  where it shows what belongs to no window, drawn from `app_error_model`, its model, which the
  app core built for the event where the machine names one (section 3.5), and from its cause
  where it names none. `running` lists every call in flight with its window, none for one
  made in no window, its `mode`, `cancellable`, `cancelling`, its subject, the effect it waits
  for (none while it waits for a call of its subject, or for the turn of the effect of its step), the data of that
  effect's latest progress report, `asking`, the view it asks the person with while it asks
  (section 5; it then waits for no effect), and `doing`, what it is doing in the app's words
  (empty for an app core without the `doing` hook). The entry of a window whose mode is
  `blocking` and that asks nothing, if there is one, is the call the window waits for
  (`blocking(window)`); then its `actions` hold at most the action that quits, the one that
  closes and the app's. While a blocking call asks, the window waits for the person: its
  `actions` are those of the view asked with, as beside a detached call, and a shell draws no
  blocking call over the view. A `closing` window offers no action but the one that quits,
  and none of its calls is `cancellable`: a cancel of one is refused as `not_cancellable`.
  `quit` says which part of a quit the app is in (below): `none`; `deciding`, while the call
  of the operation a quit runs first runs, when no window offers an action but the one that call
  asks in, which offers the actions of the view it asks with, but the one that quits and the one
  that closes, and no entry but that call is `cancellable`; or `waiting`, while the quit waits for
  the calls of `running` to end, and for a replaced one whose effect is in flight: no window
  offers an action or withholds one, no entry is `cancellable`, and the views stay as the quit
  left them. A shell draws the waiting as it draws a blocking call, with nothing to cancel.
  `withdrawn` counts the quits withdrawn in the session, a number that grows: a shell that asked
  its platform to wait for a quit answers it no where the count grew since it asked, and yes at
  `Finished`. The host and the C ABI hand on this event whole, for a
  machine that names no windows too: its one window is the one the event lists. A test that
  drives such a machine one message after another may read the event of that window,
  `Runtime(M).One`, made of an event by `oneEvent(event)`: its stack, error, form, actions,
  withheld and revision with `running`, `quit` and `withdrawn`, and `.waiting` where it has no
  view while a blocking call runs, as at `start`
- `Rejected(message, reason, detail)`: The message was refused and nothing ran. It is the one
  way a message is refused. `message` says which message it was and what it was about.
  `reason` is one of the library's reasons, which a shell and a test compare; `detail` is text
  that says more, for logs, which the check of a message in a log leaves out. A submit whose
  form is not valid is not one of them: the form refuses it, and the event is `Shown`
  (section 8). The reasons:
  - `not_running`: a message before `start`, or an action or a task after the session finished
  - `already_started`: a second `start`
  - `stale`: sent for an older view stack of its window (below), or to a window that closed, or a
    `resolve` or a `progress` of a step its call has left; a host drops the last without an event
  - `busy`: the window, or the app, waits for a call that keeps the action out (section 5.1), no
    view is open yet in the window, the window is closing, or a quit is on its way: then every
    action is refused, a second quit among them, and so are an edit, a `notify`, a `cancel` and a
    start of a task, but, while the app decides, the actions of the view the call a quit runs
    first asks with, the edits of its form and a `cancel` of that call
  - `no_such_action`: the top view has no such action, nor a view under it that only transient
    views cover
  - `not_available`: the `when` of the action or the task doesn't hold, and for a withheld
    action `detail` names the condition and the reason; a `start_task` with a window for a task
    of the app, or with none or one of another kind for a task of a kind; from a host, also a
    shell's `resolve` or `progress` of the step whose effect an executor runs
  - `wrong_payload`: the payload is not a value of the action's type, or the progress data is
    not that of the effect in flight
  - `no_form`: no open view has the form of the edit
  - `unknown_request`: a call id, a run id or a window id the runtime never handed out, or a step
    its call has not reached, as a call that waits for one of its subject has none, or whose effect waits
    for its turn and was not handed out
  - `not_cancellable`: `cancel` for an operation that isn't `cancellable`, or for a call a close
    of its window waits for
  - `already_running`: the task runs already, and a start while it runs is refused
    (`while_running = .refused`, section 5.1); a start of one that runs once more is taken
  - `unreadable`: a value the C ABI can't read, or an id the machine doesn't have
  - `run_off`: a message of a run of a source that is off
  - `wrong_source`: a message of a run of a kind or a task its source doesn't name, or a
    `notify` or a `start_task` of one a source names, and a `start_task` of a task an action or
    an operation starts (section 5.1)
- `Finished`: `quit` was reached with no call in flight, or the call a quit runs first ended
  without `Cancelled` with none, or the last call a quit waited for ended
- `Failed(error, cause)`: The machine is broken: an error with no route, a view opened with a param
  of the wrong type, a view that would be one more than the machine's `max_depth` in the stack of
  its window (section 3), whose cause names the stack it would be, such as `a window's stack holds
  3 views at most (max_depth), and A would be one more: Home, A, B, A`, more than 1000 steps
  through routes and operations in one message (also when
  an error route leads back to the operation that failed), a view whose `requires` doesn't hold
  with no view below it to go back to, or a window with no view open, no blocking call of its own
  and no close waiting (`no_view`). Every later message returns the same event

The runtime has this API, `uim.Runtime(M)` in Zig; the host has a function of the same name for
each message (architecture.md, section 6.4), and the C ABI one with the prefix, `app_send`,
`app_post_task`. A message carries no time: the time reaches the app core as the data of a
notification an interval posts (section 7.3).
- `start()` begins.
- `send(window, action, payload, revision)` delivers a user action to a window, or to the app
  for none; `revision` is that of the window, and an app action is checked against none.
- `windows(a)` lists the open windows, `windowOf(id)` one of them, by its id with its kind and
  params, and nothing for one that closed or an id never handed out, and `top(window)`,
  `depth(window)` and `revisionOf(window)` read one.
- `request(request_id)` returns a call while it is in flight, and nothing after.
- `edit(window, fields, revision)` reports edited form fields of a window, the case of their
  form, counts the edit, and shows the windows again.
- `resolve(request_id, step, outcome)` reports how the effect at `step` of a call, the step it
  waits at, ended, with its `.result` or its `.failure`; the call's `step` hook is handed it.
- `stepAt(request_id)` is the step a call waits at while the runtime holds it, 0 while it
  waits for one of its subject, and nothing after.
- `holds(request_id)` says whether the runtime holds a call: from it is made until it is let go
  of, one a newer call replaced and that drains among them.
- `takeStarted()` returns the calls that asked for an effect since the last call and still wait
  for it, in any mode: the first effect of a call, and each one after a `resolve`, and an effect
  whose step waited for its turn once the turn is its. One that a newer call already replaced
  isn't included, nor one that waits for its turn. Every effect leaves the runtime this way. The
  driver calls it after every message, runs the `effect` of each (id, step, op, the effect and
  its request, subject, mode, cancellable) and reports back with `resolve`. Over the C ABI an effect
  without an executor in the core is passed to the effect callback, and the shell reports its
  progress and its outcome.
- `calls(a)` lists the calls the runtime holds, each with where it is in the turn of its subject:
  waiting, begun, or replaced with an effect in flight. A call that only reads its subject is
  never waiting, and holds no turn. A call whose step asked for an effect of a turn says which
  turn, whether it waits for it or holds it, and when the step asked, among every step.
- `notify(notification)` reports a change from outside, the case of its kind with its data, of a
  kind no source posts. A kind the machine doesn't declare is refused (section 7.2).
- `takeSources()` returns the runs of the sources turned on and off since the last call, in
  the order they were, each with its id, its source and its request (section 7.3). The driver
  calls it after every message and runs each run from on to off.
- `post(run, notification)` and `postTask(run, task)` are what a run posts: a notification of a
  kind its source names, and a task it starts. `endRun(run, error)` says that a run ended by
  itself, with its error or none.
- `runsOn(a)` lists the runs that are on, and `runOf(id)` one of them.
- `refresh()` shows the open views again.
- `availableActions(window)` and `isAvailable(window, action)` report what can be done in a
  window, or with none, and `withheld(window)` the actions withheld there for a reason, with
  their words, as `Shown` lists them.
- `startTask(window, task)` starts a background task no source, action or operation starts, in a
  window of its kind, or with none for a task of the app. One whose call is cancelling marks
  it, whatever its `while_running` (section 5.1).
- `progress(request_id, step, data)` reports progress for the effect at `step` of a call, the
  step it waits at. Data of another effect is refused (section 5).
- `cancel(request_id)` marks a cancellable call as cancelling and shows the top view again;
  the host then tells the executor of its effect in flight, whatever step it is at. A call
  whose step waits for the turn of its effect is not marked: its step ends with `Cancelled`,
  which `step` is handed, as from an executor (section 5). Nor is a call that asks: its
  question ends with `Cancelled`, which `step` is handed, and the view it asked with closes.
  The mark holds until a step ends with `Cancelled` or a question ends: an effect asked for
  while it holds starts cancelled, and a question asked while it holds is cancelled at once,
  with no view opened (section 5). An action whose `do` is a `.cancelOf` (section 2) cancels
  each call it finds so, in one `send`, before it goes on at its target; the host tells the
  executors of the calls it marked after the message, as after a `cancel`.
- `slice(a, window, list, offset, limit, revision)` returns the items of a range of a long list in
  the view model of the open view of the window nearest the top that declares it (section 3.4),
  or nothing if it is stale. A list no open view declares, or
  the app core has no items for, returns nothing too: the shell may ask by a name that is out of
  date. It is a view-model call, so it does no IO and the machine doesn't change state.
- `create(gpa, app)` makes a runtime on an app core, `App.of(&core)`, and `destroy()` frees it.
  `sendAny(window, action, payload, revision)` is `send` with the action and its payload known
  at run time, the case of `M.Payload` the action names, as the C ABI and a log send them.
- The queries a driver, a journey or a world reads between messages, none of them a message:
  - of the windows: `frameAt(window, index)`, the open view at `index` from the bottom of the
    stack, below its `depth`; `openWithList(window, list)`, the open view nearest the top that
    declares a list, which `slice` reads; `waiting(window)`, the blocking call a window, or the
    app for null, waits for; `appError()`, the app's error an event carries
  - of the model: `state()` and `stateOfWindow(window)`, the live state as the app core
    publishes it now; `answer(window, projection, argument)` and `givenOf(window, view,
    action)`, the answer of a projection and what an action is given, kept or asked of the hook
    as a condition reads them; `running(a)`, the calls in flight as the reading hooks get them;
    `picture(a)`, what a `Shown` made now would show, which right after a refused message is the
    last picture shown
  - of the calls, by id: `isInFlight(id)`; `awaits(id)`, whether the runtime waits for an
    outcome under it; `isLate(id)`, a call it made and waits for no more, whose messages are an
    ordinary race a driver may drop; `isCancelling(id)`, marked by a cancel; `isStopping(id)`,
    stopping as its window closes or the app quits; `isClosing(id)`, one of a window a close
    waits for; `turnOf(id)`, where it is in the turn of its subject; and `hasCalls()`, whether
    any call runs or a replaced one waits for its effect
  - of the session: `quitPhase()`, `none`, `deciding` or `waiting` as `Shown.quit` says
  - `oneEvent(event)`, for a machine that names no windows: the event as its one window reads
    it (`Runtime(M).One`, above)
- `recorder`, if a driver sets one, is told each message with its data before the runtime
  handles it, refused ones too: `start`, `send`, `edit`, `resolve`, `progress`, `cancel`,
  `notify`, `refresh`, `start_task`, `post`, `post_task`, `end_run`, and a message a driver could
  not read, `refuse(window, rejected)`, with the window it was sent to, null for none. No query
  is a message, and turning a run on or off follows from the messages. Handed to a fresh runtime
  in the same order, on an app core made the same way, the messages reach the same state: a log records
  and replays a session ([architecture.md](architecture.md), section 5.2).

Every message returns an event; none returns an error.

**A quit runs the machine's quit operation first.**
Every way to a quit runs it: the action that quits, and a route, a `then` or an error route that
goes to `.quit`. In a machine with an `at_quit`, the call of that operation is made, beside
whatever runs (section 5.2), and the app decides to quit: the event is a `Shown` whose `quit` is
`deciding`. The runtime refuses every action as `busy`, a second quit and a close among them, but
the actions of the view the call asks with and the edits of its form; it refuses a `notify`, a
`cancel` of another call and a start of a task, and every run of a source is off. The other calls
go on, and are not told to stop; a call that ends meanwhile follows no target, `then` or error
route, its window showing its views again as at `.stay`, and a question one asks meanwhile opens
once the quit is withdrawn. Where the call ends `Cancelled`, its question cancelled or its `step`
ending it so, the quit is withdrawn: the runtime takes actions again, a window a call left with
no view meanwhile begins again at its kind's `start`, the windows are shown as the model says,
a view whose `requires` no longer holds left (section 3.3), a view the model opens opened where
its condition holds (section 3), the runs of the sources are on again
where they hold, and `withdrawn` grows by one. Where it ends any other way, `done` or an error,
which no error route takes, the quit waits for the calls that run. A call of it made in no window
asks nothing: a question there fails it with `Internal`.

**A quit waits for the calls that run.**
With no call in flight, `quit` finishes the session at once. With some, the runtime is
quitting, and the event is a `Shown` whose `quit` is `waiting`. Every call stops (section 5):
one that waits for its subject ends at once, `applyError` handed `Cancelled`; one whose step waits
for the turn of its effect has that step handed `Cancelled`, and one that asks its question,
the view it asked with closing; each takes its steps with
`stopping`, every effect it asks for told to stop, and ends where `step` says so, following
neither its `then` nor an error route; one a newer one replaced is waited for until its effect
ends; and no marked task starts again. Each that ends while others run shows the views again,
and `Finished` follows the last. No window closes meanwhile: one whose close waited stays
`closing` once its last call ended. Meanwhile the runtime takes nothing but the reports of the
calls, their progress among them, and `refresh`; every run of a source is off, so what a run
posts is `Rejected` as `run_off`, and any other message as `busy` (above). The driver tells
every executor to stop, and what stopping means is the executor's: it ends at once, or goes on
to the end of what it does.

**Outside a session.** A message before `start` is a bug in the caller, and so is an action or
a task after the session finished: both are `Rejected` as `not_running`. Over the C ABI a
message before `start` never reaches the runtime: it is dropped where it is sent, and no event
answers it. After the session finished, `notify`, `refresh`, `edit`, `progress`, `resolve`,
`cancel`, `post` and `end_run` return `Finished` and call no hook, and `post_task` is
`Rejected` as `not_running`, as `start_task` is. `slice` returns nothing outside a session.

**Stale messages.** `send`, `edit` and `slice` take the `revision` of the `Shown` event the shell
acted on. If the view stack has changed since, the message may be meant for a view that is no
longer on top, so it is refused: `Rejected` with the reason `stale`. New data in
the same views doesn't change the revision.

The project supplies an `App`, the app core: [hooks.md](hooks.md) gives each of its hooks with
its Zig signature, when the machine needs it, when the runtime calls it and in which arena it
allocates. None of them does IO or fails, a reading hook changes nothing, and each is typed per
case, so a request, a result, a view model or an item of another operation, effect, view or list
doesn't compile. What the contract says beside that:

- **The error a view holds** (section 5), `ErrorHeld(view)`, as the checks know of a required
  param, names its operation as one of `FailedInto(view)`: the operations whose error routes open
  the view where their call follows them, which a task's call does nowhere, as `call.action`
  names only the actions that can reach an operation. No words are written for an operation
  that never opens the view.

- **Calls.** Ids grow, so of two calls the one with the greater id is newer. `call.form` is the
  form of the view the action was sent in, for an action with `valid_form`, and only the first
  operation the action runs has it. `call.effect` is the effect of `call.step` as one of the
  machine's effects, made without a copy, which words common to every operation read. The
  checks follow targets from each action as the runtime does (section 9), so `call.action` is a
  union of just the actions that can reach the operation; the fields of its payload are in the
  context too, and so in the params of the call where the operation declares them (section
  3.2). A call ends once, with the outcome of its last step.
- **A subject is what the executor acts on,** and never whatever is current when the effect
  reaches it.
- **Only the runtime makes an entry of `running`,** with its record of the call. The entries of
  a `Shown` event are data a driver copies, without the call, and are not handed to a hook: a
  driver that wants what a hook says of the calls in flight asks the runtime for the live
  state, a projection's answer or the event's view models, and one that calls a hook itself
  has the list from the runtime, `running(a)`, valid until the next message.

The [Zig library](../README.md) implements this contract. Over its C ABI a message
names its window by its id, 0 for none, and every
value with a type is the C struct of its type: the params of a kind of window, the params and
the view model of a view, the
items of its lists, the payload of an action, the `request`, `result` and `progress` of an
effect and the `subject` of its call, the data of an error that `error_data` declares, the data of a
notification, the fields of a form, the request of a run of a source and the model of the app's
error, and the C header has a
typed function for each. An
enum crosses as the number of its case, and a tagged union as its tag and a pointer per case.
[architecture.md](architecture.md), section 6.5, says how each type is laid out.
