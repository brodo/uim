/* A shell in C on the header of typed_machine.zig: it compiles with every warning as an
 * error, so the header stays usable from C. */
#include "typed.h"

/* The window of the shell, as the event lists it: the machine names no windows, so its one
 * window is the first. */
static const t_window *window_of(const t_event *event) {
    return event->shown && event->shown->windows_len != 0 ? &event->shown->windows[0] : NULL;
}

static void on_event(void *ctx, const t_event *event) {
    t_core *core = (t_core *)ctx;
    const t_window *window = window_of(event);
    const t_Model *home = t_shown_Home(window);
    const t_RenameFields *rename = t_form_Rename(window);
    /* The top view's entry: its form, what it offers and withholds, and what covers it. */
    const t_open_view *top = t_top(window);
    if (home && top && top->form == NULL && top->covered == T_COVERED_NONE)
        t_send_plain(core, window->id, window->revision);
    if (rename && rename->has_name) t_edit_Rename_name(core, window->id, window->revision, rename->name);
    /* A secret field is the library's struct of its text, which a shell draws hidden. */
    if (rename && rename->has_password) {
        const t_Secret *password = &rename->password;
        if (password->text[0] != '\0') t_edit_Rename_password(core, window->id, window->revision, password);
    }
    if (top && t_Rename_error(top->form, T_Rename_name))
        t_edit_Rename_keep(core, window->id, window->revision, 1);
    (void)t_Rename_hint(top ? top->form : NULL, T_Rename_keep);
    /* The label of a field: a constant of the form, NULL for a value that is no field. */
    if (rename) (void)t_Rename_label(T_Rename_name)[0];
    /* Another word of a field, by the same rule. */
    if (rename) (void)t_Rename_placeholder(T_Rename_name)[0];
    (void)t_view_name(t_top(window) ? t_top(window)->view_id : T_VIEW_Home);
    /* The window by its id, and its kind, named for a log. */
    if (window && t_find_window(event, window->id) == window) (void)t_window_kind_name(window->kind);
    if (window && window->kind == T_WINDOW_main && window->closing == 0) (void)window->front;
    /* The app's actions, offered with no window, and the app's error that no window shows. */
    if (event->shown) {
        size_t i;
        for (i = 0; i < event->shown->app_actions_len; i++) (void)t_action_name(event->shown->app_actions[i]);
        if (event->shown->error) (void)t_error_name(event->shown->error->error_id);
    }
    /* Each open view from its entry, the bottom one first: by its view, and by the type of its model. */
    if (window) {
        size_t i;
        for (i = 0; i < window->stack_len; i++) {
            const t_open_view *open = &window->stack[i];
            const t_Model *model = t_model_as_Model(open);
            const t_Path *path = t_view_params_Detail(open);
            if (t_model_Home(open) && model && model->has_last) (void)model->last[0];
            if (path) (void)path->path[0];
            if (open->kind == T_KIND_POPOVER) (void)t_model_as_Tally(open);
        }
    }
    /* An action withheld for a reason: its words are the help of its disabled control; the id of the
     * reason is compared with nothing, and named for a log. */
    if (top) {
        size_t i;
        for (i = 0; i < top->withheld_len; i++) {
            const t_withheld *withheld = &top->withheld[i];
            if (withheld->action_id == T_ACTION_count) (void)withheld->why[0];
            (void)t_reason_name(withheld->reason_id);
        }
    }
    (void)t_reason_name(T_REASON_canCopy_locked);
    /* A refusal, its reason named for a log. */
    if (event->rejected) (void)t_rejected_reason_name(event->rejected->reason);
    if (t_find_view(window, T_VIEW_Detail)) (void)t_params_Detail(window);
    /* The blocking request of the window, by its id; 0 is the app's. */
    if (window && t_blocking(event, window->id)) (void)t_op_name(t_blocking(event, window->id)->op);
    if (t_blocking(event, 0)) (void)t_blocking(event, 0)->window;
    /* The effect the call waits for, if it has begun. */
    if (window && t_blocking(event, window->id) && t_blocking(event, window->id)->has_effect)
        (void)t_effect_name(t_blocking(event, window->id)->effect);
    /* What the blocking request is doing, in the app's words: a text, never NULL. */
    if (window && t_blocking(event, window->id)) (void)t_blocking(event, window->id)->doing[0];
    /* The progress of a call, as the struct of its effect's progress type: NULL for another effect. */
    if (event->shown) {
        size_t i;
        for (i = 0; i < event->shown->running_len; i++) {
            const t_Gauge *gauge = t_progress_Fs_Run(&event->shown->running[i]);
            const t_Speed *speed = t_progress_Fs_Pick(&event->shown->running[i]);
            if (gauge && gauge->has_phase) (void)gauge->phase[0];
            if (gauge) (void)gauge->done;
            if (speed) (void)t_Speed_text(*speed);
            /* A call that asks the person: the view it asks with, named for a log. */
            if (event->shown->running[i].has_asking) (void)t_view_name(event->shown->running[i].asking);
        }
    }
    /* The progress of the blocking request by its type, whichever effect reports it: NULL for another type. */
    {
        const t_Gauge *gauge = t_progress_as_Gauge(t_blocking(event, window ? window->id : 0));
        const t_Speed *speed = t_progress_as_Speed(t_blocking(event, window ? window->id : 0));
        if (gauge) (void)gauge->done;
        if (speed) (void)t_Speed_text(*speed);
    }
    /* The view model by its type, whichever view it is: NULL for a view with another type. */
    {
        const t_Model *model = t_shown_as_Model(window);
        const t_Tally *tally = t_shown_as_Tally(window);
        if (model && model->has_last) (void)model->last[0];
        if (tally) (void)tally->count;
    }
    /* The app's words: a constant, and the text of an enum's case. */
    if (home && home->has_last) (void)t_Speed_text(T_Speed_slow);
    (void)t_Speed_text(T_Speed_fast)[0];
    t_release_event(event);
}

/* A text is a string constant, its escapes read as the 29 bytes of the Zig text. */
static const char pick_text[] = T_TEXT_pick;
typedef char tricky_has_29_bytes[sizeof(T_TEXT_tricky) == 29 + 1 ? 1 : -1];

static void on_effect(void *ctx, const t_effect *effect) {
    t_core *core = (t_core *)ctx;
    const t_Pick *pick = t_effect_Fs_Pick(effect);
    const t_Path *subject = t_effect_subject(effect);
    /* The window the call was made in, 0 for none. */
    (void)effect->window;
    /* A union: the field of the case its tag names, which is not NULL, and the text of the case. */
    if (pick && pick->has_shape) {
        switch (pick->shape.tag) {
        case T_Shape_label: (void)pick->shape.label[0]; break;
        case T_Shape_inverse: (void)pick->shape.inverse->tag; break;
        case T_Shape_group: (void)pick->shape.group->shapes_len; break;
        default: (void)t_Shape_text(pick->shape.tag); break;
        }
    }
    if (pick && subject) {
        t_Found found = {0};
        /* Progress as the struct of the effect's progress type, then the result, each under
         * the call's id and the step it was handed. */
        t_Speed speed = T_Speed_fast;
        t_report_Fs_Pick(core, effect->request_id, effect->step, &speed);
        found.total = (uint64_t)pick->count;
        t_resolve_Fs_Pick(core, effect->request_id, effect->step, &found);
    } else if (effect->effect_id == T_EFFECT_Fs_Plain) {
        /* A step of a call; the next comes as an effect of its own, with a step one more. */
        t_resolve_Fs_Plain(core, effect->request_id, effect->step);
    } else {
        t_fail(core, effect->request_id, effect->step, T_ERROR_Pick_Gone, "the shell can't do it");
    }
    t_release_effect(effect);
}

/* A stop of a shell effect, by its call and its step: this shell resolves each effect as it is
 * handed, so it passes over the stop. */
static void on_effect_stop(void *ctx, uint64_t request_id, uint32_t step) {
    (void)ctx;
    (void)request_id;
    (void)step;
}

/* A run of a source of the shell's: its request as its struct, and what it posts under its id. */
/* A line of the log, for a bug report: the shell appends it and a newline wherever it keeps the log. */
static void on_line(void *ctx, const char *line, size_t len) {
    (void)ctx;
    if (len != 0 && line[len] == '\0') (void)line[0];
}

static void on_run(void *ctx, const t_run *run) {
    t_core *core = (t_core *)ctx;
    const t_Path *folder = t_run_Watch(run);
    const t_Every *every = t_run_Tick(run);
    if (run->on && folder) t_post_changed(core, run->run_id, folder);
    if (run->on && every && every->milliseconds != 0) t_post_task_Refresh(core, run->run_id);
    if (!run->on) (void)t_source_name(run->source_id);
    /* The window it is on in, 0 for a source of the app. */
    (void)run->window;
    if (folder && folder->path[0] == '\0') t_end_run(core, run->run_id, NULL);
    t_release_run(run);
}

int shell_main(void);
int shell_main(void) {
    t_settings setup = {"core", 1, 3};
    t_create_failure why;
    t_core *core = t_create(&setup, &why);
    t_Path path = {"a"};
    int64_t count = 3;
    t_Shape drawn = {0};
    t_range *range;
    /* The id of the window an event listed, which a message to it names. */
    t_window_id window = 1;
    /* A core not made says why: a kind to word, and a sentence for a log. */
    if (core == NULL) return why.kind == T_CREATE_FAILURE_SETTINGS && why.text[0] != '\0' ? 2 : 1;
    /* Recording is turned on before the session starts. */
    t_record(core, on_line, NULL);
    /* The callbacks come after the core, so their context can be the core. */
    t_start(core, on_event, on_effect, on_effect_stop, on_run, core);
    t_send_open(core, window, 1, &path);
    t_notify_moved(core, &path);
    /* A shell that passes a union sets the tag and the pointer of its case. */
    drawn.tag = T_Shape_count;
    drawn.count = &count;
    t_notify_drawn(core, &drawn);
    range = t_slice(core, window, 1, T_LIST_items, 0, 10);
    if (t_items_items(range)) (void)t_items_items(range)[0].name;
    t_release_range(range);
    (void)pick_text;
    t_destroy(core);
    return 0;
}
