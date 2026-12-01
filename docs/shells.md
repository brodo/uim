# What a shell on a new platform does

A shell draws what the core shows and reports what the person does, on one platform: AppKit,
WinUI, GTK, UIKit. Every rule, every word and every decision is the core's; a shell that finds it
has to decide something has found a gap in the core. This is the checklist a shell's author
follows, item by item, each with the section that says it in full. The shell in C of
[getting-started.md](getting-started.md), section 6, does the first items in a terminal, on the
header of a small machine.

The names below are the C ABI's with the prefix `app`; a project exports its core under a prefix
of its own (`uim.abi.exportAll(Project, "app")`), and `uim-gen` writes the header, `app.h`, from its
machine ([architecture.md](architecture.md), section 6.5). A shell in Zig uses the host directly,
with the same steps ([getting-started.md](getting-started.md), section 4).

- [1. Build and link](#1-build-and-link)
- [2. Start](#2-start)
- [3. Threads](#3-threads)
- [4. Events](#4-events)
- [5. Windows](#5-windows)
- [6. Views](#6-views)
- [7. Sending actions](#7-sending-actions)
- [8. Forms](#8-forms)
- [9. Calls in flight](#9-calls-in-flight)
- [10. Effects of the shell's](#10-effects-of-the-shells)
- [11. Runs of the shell's sources](#11-runs-of-the-shells-sources)
- [12. Long lists](#12-long-lists)
- [13. Quit](#13-quit)
- [14. The log](#14-the-log)
- [15. Memory](#15-memory)

## 1. Build and link

- [ ] Build the core as a library of the project's, with `exportAll` on a type of the project's
  that says how a core is made of the settings (architecture.md, section 6.5, lists what it
  declares), for the platform's target, and link it: a static library for a C or Swift shell,
  a dynamic one where the platform's language loads one.
- [ ] Write the header with `addMachineHeader` in the project's build (README.md, "Use in a
  project"), and import it: C and C++ include it, Swift through a module map, C# and others
  through a binding generated from it. The header is written again whenever the machine changes,
  so a shell that does not compile against a new header names what changed.
- [ ] Read the header's comments: each struct, field, enum, case and word carries the doc comment
  of its Zig source (architecture.md, section 6.5).

## 2. Start

- [ ] **Settings.** Fill the struct of the machine's `settings`, `app_settings`, with what the core
  needs of the platform: folders, a user's preferences, what the environment holds that the app
  uses. The core reads nothing of the process it runs in, no environment and no current folder,
  so whatever it needs of them is a field of the settings
  ([ui-machine-format.md](ui-machine-format.md), section 1; architecture.md, section 6.5).
- [ ] **Create**, `app_create(&settings, &why)`: the core copies the settings, and returns `NULL`
  where it makes no core. `why` is an `app_create_failure` of the shell's, or `NULL` for a shell
  that asks no reason, and is written only where `NULL` is returned: its `kind`,
  `APP_CREATE_FAILURE_SETTINGS` where the settings are `NULL` or can't be read, `_MEMORY`,
  `_THREADS` where the core's thread could not be started, `_PROJECT` where the project's `create`
  failed and `_ROUTES` where the project routes an effect or a source twice; and its `text`, a
  sentence for a log that names the field, the project's error or what is routed twice. Show it as
  the platform shows an app that can't start, with a sentence of the app's for each kind and the
  `text` for a kind the shell doesn't know, and write the `text` to the platform's log.
- [ ] **Record**, where the log is kept (section 14), `app_record(core, on_line, ctx)`, before
  the start.
- [ ] **Start**, `app_start(core, on_event, on_effect, on_effect_stop, on_run, ctx)`: the
  callbacks, with the object that owns the core as their context. A callback the machine never
  calls may be `NULL`: `on_effect` and `on_effect_stop` where every effect has an executor in the
  core, `on_run` where every source has a runner. A message sent before the start is dropped.

## 3. Threads

- [ ] **Callbacks run on the core thread** (architecture.md, sections 6.2 and 6.3). Hand each
  event, effect and run to the UI thread: `DispatchQueue.main.async` on macOS and iOS,
  `DispatcherQueue.TryEnqueue` in WinUI 3, `g_idle_add` (or `GLib.Idle.add`) in GTK.
- [ ] **Message functions only queue**, and return the number of their message: call them from
  any thread, a callback among them.
- [ ] **Queries wait for the core thread**: call `app_slice` from the UI thread, never from a
  callback, where it would wait for itself.
- [ ] **Never wait on the UI thread for an event.** A shell draws each event as it comes; what a
  message led to arrives as an event like any other.
- [ ] **A shell in Zig that is not driven by events**, as one in a terminal or a tool that runs a
  script, waits with a driver of the host instead of a lock and a count of its own:
  `driver.send(…)` returns the event of the message instead of its number, `driver.waitUntil(.idle)`
  and `driver.waitForEnd(id)` the newest event once the jobs or one call ended
  (architecture.md, section 6.4; getting-started.md, section 4). Never from a callback.

## 4. Events

- [ ] **One callback, four kinds** (architecture.md, section 6.5): `APP_EVENT_SHOWN` with the
  whole picture, `APP_EVENT_REJECTED` for a message refused, `APP_EVENT_FINISHED` at the end of the
  session, and `APP_EVENT_FAILED` where the machine broke, with its cause.
- [ ] **Draw each shown event whole.** It holds every open window and every open view with its
  view model: a shell keeps no model of an earlier event. One that falls behind may drop all but
  the newest shown event, and release the others; it never drops an effect or a run.
- [ ] **A refusal is mostly the shell's own bug.** Drop one whose reason is `APP_REJECTED_STALE`
  without a word: the person acted on a picture the core had moved past. Treat the others as the
  shell sees fit, and log them with the name of their reason, `app_rejected_reason_name(reason)`,
  and their `detail`. A submit whose form is not valid is not refused:
  the form counts it in `refused`, and the shown event says what is wrong (section 8).
- [ ] **What an event answers** is in `event->answers`: the number of the message, which message it
  was and who sent it. A shell that draws needs none of it; one that waits for what its own
  message led to, as a test does, reads it (architecture.md, section 6.3).
- [ ] **`APP_EVENT_FAILED` ends the session.** Show the cause as the platform shows a crash, and
  destroy the core.

## 5. Windows

- [ ] **Make, draw and close windows by the event** (ui-machine-format.md, section 3.5): make each
  window the event lists that the shell doesn't have, draw each from its entry, and close each it
  has that the event doesn't list. A window is named by its `id`, which the core never gives
  again, and is of a `kind`, `APP_WINDOW_<Kind>`, with params `app_window_params_<Kind>` reads. A
  machine that names no windows has one, of the kind `main`, which the start opens and nothing
  closes; read its id from the event.
- [ ] **No window open is a normal state**: the event lists none, and the app's actions
  (`app_actions`). Where the platform keeps an app running with no window, as macOS does, offer
  those in the menu bar.
- [ ] **Bring forward** the windows whose `front` grew since the shell drew them, in the order of
  their numbers.
- [ ] **The person's close of a window is an action**: send the action whose `do` is `.close` to the
  window, and keep the window until an event leaves it out. A window that is `closing` waits for
  its calls: it offers the action that quits and no other.
- [ ] **A platform that shows one window at a time**, as an iPhone does, shows the window whose
  `front` is the greatest, and offers the others as the platform offers documents.

## 6. Views

- [ ] **The stack.** A window's `stack` is its open views, the bottom one first and the top one
  last, each with its id, its kind, its view model, what it offers and what covers it
  (ui-machine-format.md, section 3). Draw a main view as the window's content, a dialog as a
  sheet or a modal, a foldout, a popover and a menu as the platform draws them; draw a view under
  another from its own entry, its controls too, as it stays on screen. A view under a menu or a
  popover stays drawn as it is, a sheet among them: close nothing the event still lists.
- [ ] **Read a view model with the typed functions**, `app_shown_<View>(window)` wherever the view
  is in the stack, `app_model_<View>(open)` for one entry, and `app_model_as_<Type>(open)` to draw
  every view of one type with one piece of code. Params as `app_params_<View>(window)`.
- [ ] **An empty stack** is a window that waits for a blocking call of its own before its first
  view, as at the start: draw it as waiting (section 9).
- [ ] **The error** of a window, `window->error`, is the one that led to its top view, `NULL` where
  none did; a view an error opened holds it in its view model, worded by the core. The app's
  error, which no window shows, is `shown->error` with its model `app_app_error_model(shown)`:
  draw it where the platform shows what belongs to no window.
- [ ] **Words are the core's.** Every text a view shows comes from its view model, a text constant
  `APP_TEXT_<name>`, or a word of an enum's case or a form's field (`app_<Enum>_text`,
  `app_<Form>_label`). Only the platform's own words, such as its standard menus, stay in the
  shell.

## 7. Sending actions

- [ ] **Draw each view's controls from its entry**: an entry's `actions` are the ones its view,
  its global actions and the app's offer now, by its own rules; draw each control of the view
  enabled where its action is there, disabled where it is not, whatever covers the view
  (ui-machine-format.md, section 3.1). Keep no actions of an older event for a view that is not
  on top: its entry says them now.
- [ ] **Say why**: an entry of an entry's `withheld` is an action kept out for a reason, with
  `why`, the reason in the app's words: show it as the help of the disabled control. Compare
  `reason_id` with nothing.
- [ ] **A click under a menu or a popover is sent**: a view whose entry is `covered` by
  `APP_COVERED_TRANSIENT` takes the actions it offers, and the core closes the views over it
  first, in the same message. Where the platform lets the click through, as a macOS popover does,
  send the action to the window; where it stops it, as a modal menu does, the click is not sent.
  A view `covered` by `APP_COVERED_DIALOG` takes nothing until the dialog closes: the platform's
  sheet or modal keeps the clicks from it. The window's `actions` are what a send to it takes now.
- [ ] **Send** with `app_send_<action>(core, window, revision, &payload)`, the payload as the
  struct of the action's type, or without one; `window` the id of the window the person acted in,
  and `revision` that window's in the event the shell drew. A message sent for a picture that
  changed since is refused as stale (architecture.md, section 6.3).
- [ ] **The menu bar, the toolbar and the keys** send to the window in front, or with no window
  open to the app, as window 0. An action of the app is checked against no revision.
- [ ] **What the core gives an action** (`given`) is not sent: a command that acts on what is
  selected sends no selection, and the core gives the action what its model holds.

## 8. Forms

- [ ] **A form is its view's**, the `form` of the view's entry, with its fields as
  `app_form_<Form>(window)`, which reads them from the entry nearest the top that has the form,
  and per field an error and a hint, `app_<Form>_error(form, field)` and `app_<Form>_hint`, `NULL`
  for none (ui-machine-format.md, section 8). Show the error of a field that has one; a quiet
  field, not valid with nothing to say yet, has none.
- [ ] **Send an edit** as the person types, with the fields that changed:
  `app_edit_<Form>_<field>(core, window, revision, value)`. An edit is not an action, and no
  control waits for its answer.
- [ ] **Keep what is typed** while the shell is ahead of the core: `form->edits` counts the edits
  the core received of the form, so a field that has sent more edits than an event counts keeps
  its text, and the next event catches up.
- [ ] **A secret field**, of the type `app_Secret`, is drawn with the platform's field that hides
  what is typed, and edited with a pointer to the struct.
- [ ] **A submit** is an action with `valid_form`: offered while the form is valid. One sent while
  it is not is refused by the form, which counts it in `refused`, and the next event shows what
  the core made of it.

## 9. Calls in flight

- [ ] **`running`** lists every call in flight, with its window, its operation, whether it can be
  cancelled and is cancelling, the effect it waits for with its latest progress, the view it asks
  the person with, and `doing`, what it does in the app's words (ui-machine-format.md, section
  10).
- [ ] **A window that waits**: `app_blocking(event, window)` is the call the window waits for, or
  `NULL`. Draw it over the window's views, as the platform draws work in progress, with `doing`
  and the progress, `app_progress_<Effect>(running)` or `app_progress_as_<Type>(running)`. Its
  actions then hold the one that quits, the one that closes and the app's.
- [ ] **Cancel** a call that is `cancellable` with `app_cancel(core, id)`, from a Cancel button of
  its progress; show it as cancelling while `cancelling` is set.
- [ ] **A call that asks the person** opens the dialog it asks with as the top view, which the
  shell draws as any dialog; `app_blocking` passes over it.

## 10. Effects of the shell's

An effect with no executor in the core is the shell's: one that needs the platform, such as the
clipboard, a file picker, a permission prompt or a browser (architecture.md, section 3).

- [ ] **Run it** as `on_effect` hands it: `app_effect_<Effect>(effect)` reads its request, and
  `app_effect_subject(effect)` what its call acts on. One that waits for the person, as a picker,
  stays open as long as it takes.
- [ ] **Report how it ended** under its `request_id` and its `step`:
  `app_resolve_<Effect>(core, request_id, step, &result)`, `app_fail(core, request_id, step,
  error_id, cause)` for an error without data, and `app_resolve` with an `app_outcome` for one
  with data. Report progress with `app_report_<Effect>`. Every effect handed is resolved once.
- [ ] **Stop it** when `on_effect_stop` says so: its call was cancelled or replaced, its window
  closes, the app quits, or the core is destroyed. Close a picker then, and resolve it with
  `Cancelled`; or let it run to its end and resolve it as it ended. A stop may cross an outcome
  already sent: pass over a stop of an effect resolved.

## 11. Runs of the shell's sources

A source with no runner in the core is the shell's: a fact of the platform, such as the app
becoming active again or a change the platform watches (ui-machine-format.md, section 7.3).

- [ ] **Run it from on to off**: `on_run` hands a run turned on, `run->on` 1, with its request,
  `app_run_<Source>(run)`, and the same run turned off. Every run turned on is turned off once.
- [ ] **Post for it** what happens: `app_post_<kind>(core, run_id, &data)` and
  `app_post_task_<Task>(core, run_id)`; one for a run that is off is dropped.
- [ ] **End it** with `app_end_run(core, run_id, error)` where it ends by itself, as a watched
  folder that went away; it is then off, and no `off` follows.

## 12. Long lists

- [ ] **A view model carries the first part of a long list**, and the shell reads the rest as it
  scrolls: `app_slice(core, window, revision, list, offset, limit)`, from the UI thread, read with
  `app_items_<list>(range)` and released with `app_release_range` (ui-machine-format.md, section
  3.4; architecture.md, section 7.4). `NULL` for a window that closed or a stale revision.
- [ ] **Load more** by sending the action the view offers for it near the end of what is loaded.

## 13. Quit

- [ ] **The action that quits** is one of the machine's, an app action or a global one; every view
  takes it, whatever blocks. Send it for the platform's Quit, to the window in front or to the
  app.
- [ ] **The app may decide**: where the machine names an operation a quit runs first, the event's
  `quit` is `APP_QUIT_DECIDING` while it runs, and the dialog it asks with, if any, is the top view
  of its window. Where the person cancels it, the quit is withdrawn and `withdrawn` grows by one.
  A shell that asked the platform to wait for the quit answers it no where `withdrawn` grew since
  it asked.
- [ ] **The app waits**: `APP_QUIT_WAITING` while the quit waits for the calls in flight. Draw it as
  a blocking call with nothing to cancel.
- [ ] **`APP_EVENT_FINISHED`** ends the session: answer the platform's quit yes, and destroy the
  core with `app_destroy`, from the shell's own thread and not from a callback.

## 14. The log

- [ ] **Keep the log of a session** for a bug report: `app_record(core, on_line, ctx)` before the
  start hands each line on the core thread, the first with the start and each one after as its
  message is done. Append each line and a newline to a file of the app's (architecture.md,
  section 5.2). A log of a session the app crashed in holds every message but the last.
- [ ] **A bug report carries the log**: a test of the project replays it on a fresh core with
  `uim.MessageLog(M).Reader`, which reaches the state of the session and says where a replay takes
  another course. A secret is in the log only as whether it is empty.

## 15. Memory

- [ ] **What a callback is handed is the shell's** until it gives it back: `app_release_event`,
  `app_release_effect`, `app_release_run`, and `app_release_range` for what `app_slice` returns,
  from any thread, also after `app_destroy` (architecture.md, section 6.5).
- [ ] **What a function is passed is copied** before it returns: a shell frees its own values when
  it likes.
- [ ] **A line `on_line` is handed** lasts for the call alone.
