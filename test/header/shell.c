/* A shell in C on the header of typed_machine.zig: it compiles with every warning as an
 * error, so the header stays usable from C. */
#include "typed.h"

static void on_event(void *ctx, const t_event *event) {
    t_core *core = (t_core *)ctx;
    const t_Model *home = t_shown_Home(event);
    const t_RenameFields *rename = t_form_Rename(event);
    if (home && event->shown->form == NULL) t_send_plain(core, event->shown->revision);
    if (rename && rename->has_name) t_edit_Rename_name(core, event->shown->revision, rename->name);
    if (event->shown && t_Rename_error(event->shown->form, T_Rename_name))
        t_edit_Rename_keep(core, event->shown->revision, 1);
    (void)t_Rename_hint(event->shown ? event->shown->form : NULL, T_Rename_keep);
    /* The label of a field: a constant of the form, NULL for a value that is no field. */
    if (rename) (void)t_Rename_label(T_Rename_name)[0];
    (void)t_view_name(t_top(event) ? t_top(event)->view_id : T_VIEW_Home);
    /* Each open view from its entry, the bottom one first: by its view, and by the type of its model. */
    if (event->shown) {
        size_t i;
        for (i = 0; i < event->shown->stack_len; i++) {
            const t_open_view *open = &event->shown->stack[i];
            const t_Model *model = t_model_as_Model(open);
            const t_Path *path = t_view_params_Detail(open);
            if (t_model_Home(open) && model && model->has_last) (void)model->last[0];
            if (path) (void)path->path[0];
            if (open->kind == T_KIND_POPOVER) (void)t_model_as_Tally(open);
        }
    }
    /* An action withheld for a reason: its words are the help of its disabled control; the id of the
     * reason is compared with nothing, and named for a log. */
    if (event->shown) {
        size_t i;
        for (i = 0; i < event->shown->withheld_len; i++) {
            const t_withheld *withheld = &event->shown->withheld[i];
            if (withheld->action_id == T_ACTION_count) (void)withheld->why[0];
            (void)t_reason_name(withheld->reason_id);
        }
    }
    (void)t_reason_name(T_REASON_canCopy_locked);
    if (t_find_view(event, T_VIEW_Detail)) (void)t_params_Detail(event);
    if (t_blocking(event)) (void)t_op_name(t_blocking(event)->op);
    /* The effect the call waits for, if it has begun. */
    if (t_blocking(event) && t_blocking(event)->has_effect) (void)t_effect_name(t_blocking(event)->effect);
    /* What the blocking request is doing, in the app's words: a text, never NULL. */
    if (t_blocking(event)) (void)t_blocking(event)->doing[0];
    /* The progress of a call, as the struct of its effect's progress type: NULL for another effect. */
    if (event->shown) {
        size_t i;
        for (i = 0; i < event->shown->running_len; i++) {
            const t_Gauge *gauge = t_progress_Fs_Run(&event->shown->running[i]);
            const t_Speed *speed = t_progress_Fs_Pick(&event->shown->running[i]);
            if (gauge && gauge->has_phase) (void)gauge->phase[0];
            if (gauge) (void)gauge->done;
            if (speed) (void)t_Speed_text(*speed);
        }
    }
    /* The progress of the blocking request by its type, whichever effect reports it: NULL for another type. */
    {
        const t_Gauge *gauge = t_progress_as_Gauge(t_blocking(event));
        const t_Speed *speed = t_progress_as_Speed(t_blocking(event));
        if (gauge) (void)gauge->done;
        if (speed) (void)t_Speed_text(*speed);
    }
    /* The view model by its type, whichever view it is: NULL for a view with another type. */
    {
        const t_Model *model = t_shown_as_Model(event);
        const t_Tally *tally = t_shown_as_Tally(event);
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
    if (folder && folder->path[0] == '\0') t_end_run(core, run->run_id, NULL);
    t_release_run(run);
}

int shell_main(void);
int shell_main(void) {
    t_settings setup = {"core", 1, 3};
    t_core *core = t_create(&setup);
    t_Path path = {"a"};
    int64_t count = 3;
    t_Shape drawn = {0};
    t_window *window;
    /* Recording is turned on before the session starts. */
    t_record(core, on_line, NULL);
    /* The callbacks come after the core, so their context can be the core. */
    t_start(core, on_event, on_effect, on_effect_stop, on_run, core);
    t_send_open(core, 1, &path);
    t_notify_moved(core, &path);
    /* A shell that passes a union sets the tag and the pointer of its case. */
    drawn.tag = T_Shape_count;
    drawn.count = &count;
    t_notify_drawn(core, &drawn);
    window = t_slice(core, 1, T_LIST_items, 0, 10);
    if (t_items_items(window)) (void)t_items_items(window)[0].name;
    t_release_window(window);
    (void)pick_text;
    t_destroy(core);
    return 0;
}
