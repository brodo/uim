/* The shelf of uim/docs/getting-started.md in a terminal, as a shell in C on the C ABI: it calls
 * the core through the header uim-gen writes of the machine (shelf.h), and draws what shell.zig
 * draws. The core runs its executor itself; the shell draws events and sends what is typed.
 *
 *     shelf_c <folder> [echo]
 *
 * `folder` holds the shelf's file; with `echo` each command is written before what it led to. */
#define _POSIX_C_SOURCE 200809L
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "shelf.h"

/* What the shell knows of the app, as the core thread left it at its last event. */
typedef struct screen {
    pthread_mutex_t mutex;
    pthread_cond_t changed;
    uint64_t answered;     /* the number of the newest message an event answered */
    int busy;              /* a call is in flight */
    int over;              /* the session finished or failed */
    shelf_window_id window;
    uint64_t revision;
} screen;

/* doc:begin c-draw */
/* Draws the one window of a shown event: a call in flight, or its views, with what it offers and
 * what it withholds, and why. The lock is held. */
static void draw(screen *s, const shelf_event *event) {
    const shelf_window *window = &event->shown->windows[0];
    const shelf_running *call = shelf_blocking(event, window->id);
    const shelf_ShelfModel *model = shelf_shown_Shelf(window);
    const shelf_BookFields *fields = shelf_form_NewBook(window);
    const shelf_open_view *top = shelf_top(window);
    size_t i;
    s->window = window->id;
    s->revision = window->revision;
    s->busy = event->shown->running_len != 0;
    if (call) {
        printf("\xE2\x80\xA6 %s\n", call->doing);
        return;
    }
    if (top == NULL) return;
    if (model) {
        printf("Shelf\n");
        if (model->books_len == 0) printf("  (no book)\n");
        for (i = 0; i < model->books_len; i++)
            printf("  %zu. [%s] %s\n", i + 1, model->books[i].read ? "x" : " ", model->books[i].title);
        if (model->has_problem) printf("  ! %s\n", model->problem);
    }
    if (fields) {
        const char *error = shelf_NewBook_error(top->form, SHELF_NewBook_title);
        printf("New book\n  %s: \"%s\"", shelf_NewBook_label(SHELF_NewBook_title),
               fields->has_title ? fields->title : "");
        if (error) printf(" (%s)", error);
        printf("\n");
    }
    printf("  offers:");
    for (i = 0; i < window->actions_len; i++) printf(" %s", shelf_action_name(window->actions[i]));
    printf("\n");
    for (i = 0; i < top->withheld_len; i++)
        printf("  %s: %s\n", shelf_action_name(top->withheld[i].action_id), top->withheld[i].why);
}

/* Called on the core thread with each event, which is the shell's until it releases it. A shell
 * with a UI thread hands the event there; this one draws it here, under its lock. */
static void on_event(void *ctx, const shelf_event *event) {
    screen *s = (screen *)ctx;
    pthread_mutex_lock(&s->mutex);
    s->answered = event->answers.number;
    switch (event->type) {
    case SHELF_EVENT_SHOWN: draw(s, event); break;
    case SHELF_EVENT_REJECTED:
        printf("refused (%s): %s\n", shelf_rejected_reason_name(event->rejected->reason), event->rejected->detail);
        break;
    case SHELF_EVENT_FINISHED:
        s->over = 1;
        printf("Goodbye.\n");
        break;
    case SHELF_EVENT_FAILED:
        s->over = 1;
        printf("The app failed: %s\n", event->failed->cause);
        break;
    }
    fflush(stdout);
    pthread_cond_broadcast(&s->changed);
    pthread_mutex_unlock(&s->mutex);
    shelf_release_event(event);
}
/* doc:end */

/* doc:begin c-command */
/* Sends what `line` says, with the typed functions of the header, and returns the number of its
 * message, or 0 for a line that says nothing the shell can send. */
static uint64_t command(shelf_core *core, screen *s, const char *line) {
    shelf_window_id window;
    uint64_t revision;
    pthread_mutex_lock(&s->mutex);
    window = s->window;
    revision = s->revision;
    pthread_mutex_unlock(&s->mutex);
    if (strcmp(line, "add") == 0) return shelf_send_add(core, window, revision);
    if (strcmp(line, "reload") == 0) return shelf_send_reload(core, window, revision);
    if (strcmp(line, "dialog.submit") == 0) return shelf_send_dialog_submit(core, window, revision);
    if (strcmp(line, "dialog.cancel") == 0) return shelf_send_dialog_cancel(core, window, revision);
    if (strcmp(line, "quit") == 0) return shelf_send_quit(core, window, revision);
    if (strncmp(line, "set title ", 10) == 0) return shelf_edit_NewBook_title(core, window, revision, line + 10);
    if (strncmp(line, "mark ", 5) == 0) {
        shelf_BookAt at;
        long n = strtol(line + 5, NULL, 10);
        if (n < 1) return 0;
        at.index = (uint32_t)(n - 1);
        return shelf_send_mark(core, window, revision, &at);
    }
    return 0;
}
/* doc:end */

/* Waits until the event of the message `number`, or a later one, came, and no call is in flight. */
static void wait_for(screen *s, uint64_t number) {
    pthread_mutex_lock(&s->mutex);
    while (!s->over && (s->answered < number || s->busy)) pthread_cond_wait(&s->changed, &s->mutex);
    pthread_mutex_unlock(&s->mutex);
}

int main(int argc, char **argv) {
    shelf_settings settings;
    shelf_create_failure why;
    shelf_core *core;
    screen s;
    char line[1024];
    int echo = argc > 2 && strcmp(argv[2], "echo") == 0;
    if (argc < 2) {
        fprintf(stderr, "usage: shelf_c <folder> [echo]\n");
        return 2;
    }
    memset(&s, 0, sizeof s);
    pthread_mutex_init(&s.mutex, NULL);
    pthread_cond_init(&s.changed, NULL);
    /* doc:begin c-start */
    settings.folder = argv[1];
    core = shelf_create(&settings, &why);
    if (core == NULL) {
        /* The kind is what a person is told; the text, for a log, says more. */
        if (why.kind == SHELF_CREATE_FAILURE_PROJECT) {
            fprintf(stderr, "The folder %s can't be opened (%s).\n", argv[1], why.text);
        } else {
            fprintf(stderr, "The shelf can't start: %s\n", why.text);
        }
        return 1;
    }
    /* No effect, stop or run of the shell's: the core runs every effect itself. */
    wait_for(&s, shelf_start(core, on_event, NULL, NULL, NULL, &s));
    /* doc:end */
    for (;;) {
        uint64_t number;
        size_t len;
        pthread_mutex_lock(&s.mutex);
        if (s.over) {
            pthread_mutex_unlock(&s.mutex);
            break;
        }
        pthread_mutex_unlock(&s.mutex);
        if (fgets(line, sizeof line, stdin) == NULL) {
            /* The input ended: the person leaves. */
            wait_for(&s, command(core, &s, "quit"));
            continue;
        }
        len = strlen(line);
        if (len != 0 && line[len - 1] == '\n') line[--len] = '\0';
        if (echo) {
            pthread_mutex_lock(&s.mutex);
            printf("> %s\n", line);
            fflush(stdout);
            pthread_mutex_unlock(&s.mutex);
        }
        number = command(core, &s, line);
        if (number != 0) wait_for(&s, number);
    }
    shelf_destroy(core);
    pthread_cond_destroy(&s.changed);
    pthread_mutex_destroy(&s.mutex);
    return 0;
}
