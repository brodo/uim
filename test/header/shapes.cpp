/* A shell in C++ on the header of header_machine.zig: it compiles with every warning as an error,
 * so a struct held by value in one that it holds a list of, and the strings and numbers the
 * machine passes as whole values, stay usable from C++. */
#include "shapes.h"

/* Opens a folder whose file holds the folder by value. */
static void open_folder(s_core *core, const s_window &window) {
    s_File file = S_ZERO;
    file.name = "a.txt";
    file.in.name = "docs";
    s_Folder folder = S_ZERO;
    folder.name = "docs";
    folder.files = &file;
    folder.files_len = 1;
    s_send_open(core, window.id, window.revision, &folder);
}

static void on_event(void *ctx, const s_event *event) {
    s_core *core = static_cast<s_core *>(ctx);
    if (event->shown && event->shown->windows_len != 0) {
        const s_window &window = event->shown->windows[0];
        s_range *names = s_slice(core, window.id, window.revision, S_LIST_names, 0, 10);
        s_range *sizes = s_slice(core, window.id, window.revision, S_LIST_sizes, 0, 10);
        s_range *ratios = s_slice(core, window.id, window.revision, S_LIST_ratios, 0, 10);
        /* The items of a list of strings are strings, and of numbers numbers. */
        const char *const *name = s_items_names(names);
        const uint64_t *size = s_items_sizes(sizes);
        const double *ratio = s_items_ratios(ratios);
        if (name && names->items_len != 0) (void)name[0][0];
        if (size && sizes->items_len != 0 && ratio && ratios->items_len != 0 &&
            static_cast<double>(size[0]) > ratio[0])
            open_folder(core, window);
        s_release_range(names);
        s_release_range(sizes);
        s_release_range(ratios);
    }
    if (event->shown && event->shown->running_len != 0) {
        if (const uint32_t *done = s_progress_Fs_Read(&event->shown->running[0])) (void)*done;
    }
    s_release_event(event);
}

/* An effect whose request, subject, result and progress are a string, a string, a string and a
 * number: each passed by a pointer to it. */
static void on_effect(void *ctx, const s_effect *effect) {
    s_core *core = static_cast<s_core *>(ctx);
    const char *const *path = s_effect_Fs_Read(effect);
    const char *const *subject = s_effect_subject(effect);
    const uint32_t done = 1;
    s_report_Fs_Read(core, effect->request_id, effect->step, &done);
    if (path && subject && (*path)[0] == (*subject)[0]) {
        const char *text = "read";
        s_resolve_Fs_Read(core, effect->request_id, effect->step, &text);
    } else {
        /* The data of an error is a string too. */
        const char *gone = "gone";
        const s_op_error error = {S_ERROR_Fs_Gone, nullptr, &gone};
        const s_outcome outcome = {&error, nullptr};
        s_resolve(core, effect->request_id, effect->step, S_EFFECT_Fs_Read, &outcome);
    }
    s_release_effect(effect);
}

/* A run of a source whose request is a string posts a string. */
static void on_run(void *ctx, const s_run *run) {
    s_core *core = static_cast<s_core *>(ctx);
    const char *const *folder = s_run_Watch(run);
    if (folder && run->on) s_post_named(core, run->run_id, folder);
    s_release_run(run);
}

int shapes_shell_cpp_main();
int shapes_shell_cpp_main() {
    s_core *core = s_create(nullptr, nullptr);
    const uint32_t count = 2;
    const uint8_t flag = 1;
    s_start(core, on_event, on_effect, nullptr, on_run, core);
    s_notify_counted(core, &count);
    s_notify_flagged(core, &flag);
    s_destroy(core);
    return 0;
}
