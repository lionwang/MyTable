// Wayland-native services zui needs but GLFW does not expose: text-input-v3
// (IME preedit/candidates/commit) and the text clipboard over wl_data_device.
//
// Everything runs on the UI thread and dispatches from GLFW's existing
// wl_display event loop, so no extra thread or event source is introduced.
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <wayland-client.h>

#include "text-input-unstable-v3-client-protocol.h"

// ---------------------------------------------------------------------------
// Shared state
// ---------------------------------------------------------------------------

static struct wl_display *g_display;
static struct wl_seat *g_seat;
static struct wl_registry *g_registry;

static struct zwp_text_input_manager_v3 *g_ti_mgr;
static struct zwp_text_input_v3 *g_ti;
static struct wl_surface *g_ti_surface;

static bool g_focus;            // the focused zui node is a text field
static bool g_multiline;
static int g_rect_x, g_rect_y, g_rect_w, g_rect_h;
static bool g_rect_valid;

static char *g_preedit;         // applied preedit (NULL = none)
static size_t g_preedit_len;
static int g_preedit_cursor_begin = -1;
static int g_preedit_cursor_end = -1;
static bool g_composing;

static char *g_pending_preedit;
static size_t g_pending_preedit_len;
static bool g_pending_preedit_set;
static int g_pending_cursor_begin;
static int g_pending_cursor_end;
static char *g_pending_commit;
static size_t g_pending_commit_len;

struct commit_node {
    char *text;
    struct commit_node *next;
};
static struct commit_node *g_commits_head;
static struct commit_node *g_commits_tail;

static char *xstrdup_n(const char *s, size_t n) {
    if (!s) n = 0;
    char *p = malloc(n + 1);
    if (!p) return NULL;
    if (n) memcpy(p, s, n);
    p[n] = '\0';
    return p;
}

static void free_preedit(void) {
    free(g_preedit);
    g_preedit = NULL;
    g_preedit_len = 0;
    g_preedit_cursor_begin = g_preedit_cursor_end = -1;
    g_composing = false;
}

static void queue_commit(const char *text, size_t len) {
    if (!text || len == 0) return;
    struct commit_node *n = calloc(1, sizeof *n);
    if (!n) return;
    n->text = xstrdup_n(text, len);
    if (!n->text) {
        free(n);
        return;
    }
    if (g_commits_tail) g_commits_tail->next = n;
    else g_commits_head = n;
    g_commits_tail = n;
}

static void commit_done_state(void) {
    if (g_pending_commit) {
        queue_commit(g_pending_commit, g_pending_commit_len);
        free(g_pending_commit);
        g_pending_commit = NULL;
        g_pending_commit_len = 0;
    }
    if (g_pending_preedit_set) {
        free(g_preedit);
        g_preedit = g_pending_preedit;
        g_preedit_len = g_pending_preedit_len;
        g_preedit_cursor_begin = g_pending_cursor_begin;
        g_preedit_cursor_end = g_pending_cursor_end;
        g_pending_preedit = NULL;
        g_pending_preedit_len = 0;
        g_pending_preedit_set = false;
        g_composing = g_preedit_len > 0;
    }
    if (g_pending_commit == NULL && g_pending_preedit_set == false &&
        g_pending_preedit_len == 0 && g_preedit_len == 0)
        g_composing = false;
}

// ---------------------------------------------------------------------------
// text-input-v3
// ---------------------------------------------------------------------------

static void ti_commit_state(void) {
    if (!g_ti) return;
    if (g_focus && g_ti_surface) {
        zwp_text_input_v3_enable(g_ti);
        zwp_text_input_v3_set_content_type(
            g_ti,
            (g_multiline ? ZWP_TEXT_INPUT_V3_CONTENT_HINT_MULTILINE : ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE),
            ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_NORMAL);
        if (g_rect_valid) {
            zwp_text_input_v3_set_cursor_rectangle(g_ti, g_rect_x, g_rect_y,
                                                   g_rect_w, g_rect_h);
        }
    } else {
        zwp_text_input_v3_disable(g_ti);
    }
    zwp_text_input_v3_commit(g_ti);
}

static void ti_preedit_string(void *data, struct zwp_text_input_v3 *ti,
                              const char *text, int32_t cursor_begin,
                              int32_t cursor_end) {
    (void)data;
    (void)ti;
    free(g_pending_preedit);
    g_pending_preedit = NULL;
    g_pending_preedit_len = 0;
    g_pending_preedit_set = true;
    g_pending_cursor_begin = cursor_begin;
    g_pending_cursor_end = cursor_end;
    if (text && *text) {
        g_pending_preedit_len = strlen(text);
        g_pending_preedit = xstrdup_n(text, g_pending_preedit_len);
    }
}

static void ti_commit_string(void *data, struct zwp_text_input_v3 *ti,
                             const char *text) {
    (void)data;
    (void)ti;
    free(g_pending_commit);
    g_pending_commit = NULL;
    g_pending_commit_len = 0;
    if (text && *text) {
        g_pending_commit_len = strlen(text);
        g_pending_commit = xstrdup_n(text, g_pending_commit_len);
    }
}

static void ti_delete_surrounding_text(void *data, struct zwp_text_input_v3 *ti,
                                       uint32_t before_length,
                                       uint32_t after_length) {
    (void)data;
    (void)ti;
    (void)before_length;
    (void)after_length;
    // Pinyin does not need this in practice. The field's own Backspace path
    // remains the fallback; Japanese reconversion is future work.
}

static void ti_done(void *data, struct zwp_text_input_v3 *ti, uint32_t serial) {
    (void)data;
    (void)ti;
    (void)serial;
    commit_done_state();
    // A null preedit + no commit is still a "composition ended" state.
    if (g_pending_preedit == NULL && g_preedit_len == 0) g_composing = false;
}

static void ti_enter(void *data, struct zwp_text_input_v3 *ti,
                     struct wl_surface *surface) {
    (void)data;
    (void)ti;
    g_ti_surface = surface;
    if (g_focus) ti_commit_state();
}

static void ti_leave(void *data, struct zwp_text_input_v3 *ti,
                     struct wl_surface *surface) {
    (void)data;
    (void)ti;
    (void)surface;
    g_ti_surface = NULL;
    free_preedit();
    free(g_pending_preedit);
    g_pending_preedit = NULL;
    g_pending_preedit_len = 0;
    g_pending_preedit_set = false;
    if (g_ti) {
        zwp_text_input_v3_disable(g_ti);
        zwp_text_input_v3_commit(g_ti);
    }
}

static const struct zwp_text_input_v3_listener ti_listener = {
    .enter = ti_enter,
    .leave = ti_leave,
    .preedit_string = ti_preedit_string,
    .commit_string = ti_commit_string,
    .delete_surrounding_text = ti_delete_surrounding_text,
    .done = ti_done,
};

// ---------------------------------------------------------------------------
// Clipboard (wl_data_device)
// ---------------------------------------------------------------------------

static struct wl_data_device_manager *g_ddm;
static struct wl_data_device *g_data_device;
static struct wl_data_offer *g_selection_offer;
static char *g_selection_mimes[32];
static int g_selection_mime_count;

static struct wl_data_source *g_source;
static char *g_source_text;
static size_t g_source_len;
static char *g_local_text;
static size_t g_local_len;

struct offer_state {
    struct wl_data_offer *offer;
};

static void offer_offer(void *data, struct wl_data_offer *offer,
                        const char *mime_type) {
    (void)data;
    (void)offer;
    if (!mime_type) return;
    if (g_selection_mime_count >= (int)(sizeof g_selection_mimes / sizeof g_selection_mimes[0]))
        return;
    g_selection_mimes[g_selection_mime_count++] = strdup(mime_type);
}

static const struct wl_data_offer_listener offer_listener = {
    .offer = offer_offer,
    .source_actions = NULL,
    .action = NULL,
};

static const char *pick_text_mime(void) {
    for (int i = 0; i < g_selection_mime_count; i++) {
        const char *m = g_selection_mimes[i];
        if (!m) continue;
        if (strcmp(m, "text/plain;charset=utf-8") == 0) return m;
    }
    for (int i = 0; i < g_selection_mime_count; i++) {
        const char *m = g_selection_mimes[i];
        if (!m) continue;
        if (strcmp(m, "UTF8_STRING") == 0 || strcmp(m, "text/plain") == 0)
            return m;
    }
    return NULL;
}

static void clear_selection(void) {
    if (g_selection_offer) {
        wl_data_offer_destroy(g_selection_offer);
        g_selection_offer = NULL;
    }
    for (int i = 0; i < g_selection_mime_count; i++) free(g_selection_mimes[i]);
    g_selection_mime_count = 0;
}

static void data_offer(void *data, struct wl_data_device *device,
                       struct wl_data_offer *offer) {
    (void)data;
    (void)device;
    struct offer_state *st = calloc(1, sizeof *st);
    if (!st) return;
    st->offer = offer;
    wl_data_offer_add_listener(offer, &offer_listener, st);
}

static void data_selection(void *data, struct wl_data_device *device,
                           struct wl_data_offer *offer) {
    (void)data;
    (void)device;
    if (offer == g_selection_offer) return;
    clear_selection();
    if (offer) {
        g_selection_offer = offer;
    }
}

static void data_enter(void *data, struct wl_data_device *device, uint32_t serial,
                       struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y,
                       struct wl_data_offer *offer) {
    (void)data; (void)device; (void)serial; (void)surface; (void)x; (void)y; (void)offer;
}
static void data_leave(void *data, struct wl_data_device *device) {
    (void)data; (void)device;
}
static void data_motion(void *data, struct wl_data_device *device, uint32_t time,
                        wl_fixed_t x, wl_fixed_t y) {
    (void)data; (void)device; (void)time; (void)x; (void)y;
}
static void data_drop(void *data, struct wl_data_device *device) {
    (void)data; (void)device;
}

static const struct wl_data_device_listener data_device_listener = {
    .data_offer = data_offer,
    .enter = data_enter,
    .leave = data_leave,
    .motion = data_motion,
    .drop = data_drop,
    .selection = data_selection,
};

static void source_send(void *data, struct wl_data_source *source,
                        const char *mime_type, int32_t fd) {
    (void)data; (void)source; (void)mime_type;
    if (g_source_text && g_source_len) {
        size_t off = 0;
        while (off < g_source_len) {
            ssize_t n = write(fd, g_source_text + off, g_source_len - off);
            if (n <= 0) break;
            off += (size_t)n;
        }
    }
    close(fd);
}

static void source_cancelled(void *data, struct wl_data_source *source) {
    (void)data;
    if (g_source == source) {
        wl_data_source_destroy(g_source);
        g_source = NULL;
        free(g_source_text);
        g_source_text = NULL;
        g_source_len = 0;
    }
}

static void source_target(void *data, struct wl_data_source *source,
                          const char *mime_type) {
    (void)data; (void)source; (void)mime_type;
}

static const struct wl_data_source_listener source_listener = {
    .target = source_target,
    .send = source_send,
    .cancelled = source_cancelled,
    .dnd_drop_performed = NULL,
    .dnd_finished = NULL,
    .action = NULL,
};

// ---------------------------------------------------------------------------
// Registry
// ---------------------------------------------------------------------------

static void registry_global(void *data, struct wl_registry *registry,
                            uint32_t name, const char *interface,
                            uint32_t version) {
    (void)data;
    if (strcmp(interface, "zwp_text_input_manager_v3") == 0 && !g_ti_mgr) {
        g_ti_mgr = wl_registry_bind(registry, name,
                                    &zwp_text_input_manager_v3_interface,
                                    version < 1 ? version : 1);
    } else if (strcmp(interface, "wl_data_device_manager") == 0 && !g_ddm) {
        g_ddm = wl_registry_bind(registry, name,
                                 &wl_data_device_manager_interface,
                                 version < 3 ? version : 3);
    }
}

static void registry_remove(void *data, struct wl_registry *registry,
                            uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_remove,
};

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

int zui_wl_init(struct wl_display *display, struct wl_seat *seat) {
    if (!display || !seat) return 0;
    g_display = display;
    g_seat = seat;
    if (!g_registry) {
        g_registry = wl_display_get_registry(display);
        if (!g_registry) return 0;
        wl_registry_add_listener(g_registry, &registry_listener, NULL);
        wl_display_roundtrip(display);
    }
    if (g_ti_mgr && !g_ti) {
        g_ti = zwp_text_input_manager_v3_get_text_input(g_ti_mgr, seat);
        if (g_ti)
            zwp_text_input_v3_add_listener(g_ti, &ti_listener, NULL);
    }
    if (g_ddm && !g_data_device) {
        g_data_device = wl_data_device_manager_get_data_device(g_ddm, seat);
        if (g_data_device)
            wl_data_device_add_listener(g_data_device, &data_device_listener, NULL);
    }
    return g_ti ? 1 : 0;
}

void zui_wl_shutdown(void) {
    clear_selection();
    if (g_data_device) wl_data_device_destroy(g_data_device);
    g_data_device = NULL;
    if (g_ti) zwp_text_input_v3_destroy(g_ti);
    g_ti = NULL;
    if (g_ti_mgr) zwp_text_input_manager_v3_destroy(g_ti_mgr);
    g_ti_mgr = NULL;
    if (g_ddm) wl_data_device_manager_destroy(g_ddm);
    g_ddm = NULL;
    if (g_registry) wl_registry_destroy(g_registry);
    g_registry = NULL;
    free_preedit();
    free(g_pending_preedit);
    g_pending_preedit = NULL;
    g_pending_preedit_set = false;
    free(g_pending_commit);
    g_pending_commit = NULL;
    while (g_commits_head) {
        struct commit_node *n = g_commits_head;
        g_commits_head = n->next;
        free(n->text);
        free(n);
    }
    g_commits_tail = NULL;
}

int zui_wl_text_available(void) { return g_ti != NULL; }

void zui_wl_set_text_focus(int focused, int multiline) {
    if (g_focus == (focused != 0) && g_multiline == (multiline != 0)) return;
    g_focus = focused != 0;
    g_multiline = multiline != 0;
    ti_commit_state();
}

void zui_wl_set_cursor_rect(int x, int y, int w, int h) {
    if (g_rect_valid && g_rect_x == x && g_rect_y == y && g_rect_w == w &&
        g_rect_h == h)
        return;
    g_rect_x = x;
    g_rect_y = y;
    g_rect_w = w;
    g_rect_h = h;
    g_rect_valid = true;
    if (g_ti) ti_commit_state();
}

int zui_wl_composing(void) { return g_composing ? 1 : 0; }

size_t zui_wl_preedit(char *out, size_t cap, int *cursor_begin, int *cursor_end) {
    if (!out || cap == 0) return 0;
    size_t n = g_preedit_len < cap - 1 ? g_preedit_len : cap - 1;
    if (n) memcpy(out, g_preedit, n);
    out[n] = '\0';
    if (cursor_begin) *cursor_begin = g_preedit_cursor_begin;
    if (cursor_end) *cursor_end = g_preedit_cursor_end;
    return n;
}

int zui_wl_pending_commit(void) {
    int n = 0;
    for (struct commit_node *c = g_commits_head; c; c = c->next) n++;
    return n;
}

size_t zui_wl_take_commit(char *out, size_t cap) {
    if (!out || cap == 0 || !g_commits_head) return 0;
    struct commit_node *n = g_commits_head;
    g_commits_head = n->next;
    if (!g_commits_head) g_commits_tail = NULL;
    size_t len = strlen(n->text);
    if (len >= cap) len = cap - 1;
    memcpy(out, n->text, len);
    out[len] = '\0';
    free(n->text);
    free(n);
    return len;
}

int zui_wl_clipboard_set(const char *utf8, size_t len, uint32_t serial) {
    if (!g_data_device || !utf8) return 0;
    free(g_source_text);
    g_source_text = xstrdup_n(utf8, len);
    g_source_len = len;
    if (!g_source_text) return 0;
    free(g_local_text);
    g_local_text = xstrdup_n(utf8, len);
    g_local_len = len;
    if (g_source) {
        wl_data_source_destroy(g_source);
        g_source = NULL;
    }
    g_source = wl_data_device_manager_create_data_source(g_ddm);
    if (!g_source) return 0;
    wl_data_source_add_listener(g_source, &source_listener, NULL);
    wl_data_source_offer(g_source, "text/plain;charset=utf-8");
    wl_data_source_offer(g_source, "text/plain");
    wl_data_source_offer(g_source, "UTF8_STRING");
    wl_data_source_offer(g_source, "STRING");
    wl_data_device_set_selection(g_data_device, g_source, serial);
    wl_display_flush(g_display);
    return 1;
}

size_t zui_wl_clipboard_get(char *out, size_t cap, uint32_t serial) {
    if (!out || cap == 0) return 0;
    out[0] = '\0';
    if (!g_data_device) return 0;
    if (!g_selection_offer) {
        // A freshly focused app may not have received the selection yet.
        if (g_display) wl_display_roundtrip(g_display);
    }
    const char *mime = pick_text_mime();
    if (!g_selection_offer || !mime) {
        // The same-process copy may not have produced a selection offer yet
        // (or the compositor does not echo our own selection back); keep
        // intra-app paste working from the last copied text.
        if (g_local_text) {
            size_t n = g_local_len < cap - 1 ? g_local_len : cap - 1;
            memcpy(out, g_local_text, n);
            out[n] = '\0';
            return n;
        }
        return 0;
    }

    int fds[2];
    if (pipe(fds) != 0) return 0;
    wl_data_offer_accept(g_selection_offer, serial, mime);
    wl_data_offer_receive(g_selection_offer, mime, fds[1]);
    close(fds[1]);
    wl_display_flush(g_display);

    size_t total = 0;
    struct pollfd pfd = { .fd = fds[0], .events = POLLIN };
    for (;;) {
        int pr = poll(&pfd, 1, 500);
        if (pr <= 0) break;
        ssize_t n = read(fds[0], out + total, cap - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
        if (total >= cap - 1) break;
    }
    close(fds[0]);
    out[total] = '\0';
    if (total == 0 && g_local_text) {
        total = g_local_len < cap - 1 ? g_local_len : cap - 1;
        memcpy(out, g_local_text, total);
        out[total] = '\0';
    }
    return total;
}
