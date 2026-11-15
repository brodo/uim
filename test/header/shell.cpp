/* A shell in C++ on the header of typed_machine.zig: it compiles with every warning as an
 * error, so the header stays usable from C++. */
#include "typed.h"

static void on_event(void *ctx, const t_event *event) {
    t_core *core = static_cast<t_core *>(ctx);
    const t_Model *home = t_shown_Home(event);
    const t_RenameFields *rename = t_form_Rename(event);
    if (home && event->shown->form == NULL) t_send_plain(core, event->shown->revision, event->shown->view_id);
    if (rename && rename->has_name) t_edit_Rename_name(core, event->shown->revision, rename->name);
    if (event->shown && event->shown->form && event->shown->form->errors[T_FIELD_Rename_name])
        t_edit_Rename_keep(core, event->shown->revision, 1);
    (void)t_view_name(event->shown ? event->shown->view_id : T_VIEW_Home);
    if (t_blocking(event)) (void)t_op_name(t_blocking(event)->op);
    t_release_event(event);
}

static void on_effect(void *ctx, const t_effect *effect) {
    t_core *core = static_cast<t_core *>(ctx);
    const t_Pick *pick = t_effect_Op_Pick(effect);
    const t_Path *subject = t_effect_subject(effect);
    if (pick && subject) {
        t_Found found = {};
        found.total = (uint64_t)pick->count;
        t_resolve_Op_Pick(core, effect->request_id, &found);
    }
    t_release_effect(effect);
}

extern "C" int shell_main(void);
int shell_main(void) {
    t_settings setup = {"core", 1, 3};
    const char *const env[] = {"PATH=/bin", NULL};
    t_core *core = t_create(&setup, env);
    t_Path path = {"a"};
    t_window *window;
    /* The callbacks come after the core, so their context can be the core. */
    t_start(core, on_event, on_effect, core);
    t_send_open(core, 1, T_VIEW_Home, &path);
    t_notify_moved(core, &path);
    window = t_slice(core, 1, T_LIST_items, 0, 10);
    if (t_items_items(window)) (void)t_items_items(window)[0].name;
    t_release_window(window);
    t_destroy(core);
    return 0;
}
