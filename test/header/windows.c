/* A shell in C on the header of windows_machine.zig, a machine of two kinds of windows: it
 * compiles with every warning as an error, so the header's windows stay usable from C. */
#include "windowed.h"

/* Draws every window the event lists, and sends to a window by its id. */
static void on_event(void *ctx, const w_event *event) {
    w_core *core = (w_core *)ctx;
    size_t i;
    if (!event->shown) {
        w_release_event(event);
        return;
    }
    for (i = 0; i < event->shown->windows_len; i++) {
        const w_window *window = &event->shown->windows[i];
        const w_DocRef *doc = w_window_params_Doc(window);
        const w_open_view *top = w_top(window);
        /* A window whose own blocking call runs before its first view has no view yet. */
        if (!top) continue;
        if (window->kind == W_WINDOW_Library && w_find_view(window, W_VIEW_FindDialog)) (void)window->front;
        if (doc && doc->doc == W_Doc_a && !w_blocking(event, window->id) && window->closing == 0)
            w_send_save(core, window->id, window->revision);
        if (doc && doc->doc == W_Doc_b) {
            const w_DocRef rename = {W_Doc_c};
            w_send_rename(core, window->id, window->revision, &rename);
        }
        (void)w_window_kind_name(window->kind);
    }
    /* The app's actions are sent with no window: 0, and no revision. */
    for (i = 0; i < event->shown->app_actions_len; i++) {
        if (event->shown->app_actions[i] == W_ACTION_library) w_send_library(core, 0, 0);
    }
    if (w_blocking(event, 0)) (void)w_blocking(event, 0)->doing[0];
    if (event->shown->error) (void)w_error_name(event->shown->error->error_id);
    /* The app's error is drawn from its model, its title over its message. */
    if (w_app_error_model(event->shown)) (void)w_app_error_model(event->shown)->title[0];
    if (w_find_window(event, 1)) (void)w_find_window(event, 1)->kind;
    w_release_event(event);
}

/* Each effect of a call, under its id and its step, whichever window it was made in. */
static void on_effect(void *ctx, const w_effect *effect) {
    w_core *core = (w_core *)ctx;
    (void)effect->window;
    if (effect->effect_id == W_EFFECT_Read) w_resolve_Read(core, effect->request_id, effect->step);
    else w_resolve_Write(core, effect->request_id, effect->step);
    w_release_effect(effect);
}

int windows_shell_main(void);
int windows_shell_main(void) {
    w_core *core = w_create(NULL, NULL);
    const w_DocRef doc = {W_Doc_a};
    w_start(core, on_event, on_effect, NULL, NULL, core);
    w_send_new(core, 0, 0, &doc);
    w_destroy(core);
    return 0;
}
