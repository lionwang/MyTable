// Linux system services for zui: XDG portal file dialogs, xdg-open and
// libcurl HTTP. Kept in C because the D-Bus portal protocol is a tree of
// variants that is far shorter to build with libdbus than with hand-written
// Zig bindings.
#include <curl/curl.h>
#include <dbus/dbus.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

static char *xstrdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s) + 1;
    char *p = malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

int zui_linux_open_url(const char *url) {
    if (!url || !*url) return 0;
    pid_t pid = fork();
    if (pid < 0) return 0;
    if (pid == 0) {
        execlp("xdg-open", "xdg-open", url, (char *)NULL);
        _exit(127);
    }
    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return 0;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

// ---------------------------------------------------------------------------
// FileChooser portal
// ---------------------------------------------------------------------------

static uint32_t request_counter = 0;

static void append_string_variant(DBusMessageIter *dict, const char *key, const char *value) {
    DBusMessageIter entry, variant;
    dbus_message_iter_open_container(dict, DBUS_TYPE_DICT_ENTRY, NULL, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "s", &variant);
    dbus_message_iter_append_basic(&variant, DBUS_TYPE_STRING, &value);
    dbus_message_iter_close_container(&entry, &variant);
    dbus_message_iter_close_container(dict, &entry);
}

static void append_bool_variant(DBusMessageIter *dict, const char *key, dbus_bool_t value) {
    DBusMessageIter entry, variant;
    dbus_message_iter_open_container(dict, DBUS_TYPE_DICT_ENTRY, NULL, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "b", &variant);
    dbus_message_iter_append_basic(&variant, DBUS_TYPE_BOOLEAN, &value);
    dbus_message_iter_close_container(&entry, &variant);
    dbus_message_iter_close_container(dict, &entry);
}

// Extract the first URI from a{sv} results.
static bool results_first_uri(DBusMessageIter *results, char *out, size_t cap) {
    DBusMessageIter dict;
    dbus_message_iter_recurse(results, &dict);
    while (dbus_message_iter_get_arg_type(&dict) == DBUS_TYPE_DICT_ENTRY) {
        DBusMessageIter entry, variant;
        const char *key = NULL;
        dbus_message_iter_recurse(&dict, &entry);
        dbus_message_iter_get_basic(&entry, &key);
        dbus_message_iter_next(&entry);
        dbus_message_iter_recurse(&entry, &variant);
        if (key && strcmp(key, "uris") == 0 &&
            dbus_message_iter_get_arg_type(&variant) == DBUS_TYPE_ARRAY) {
            DBusMessageIter arr;
            dbus_message_iter_recurse(&variant, &arr);
            if (dbus_message_iter_get_arg_type(&arr) == DBUS_TYPE_STRING) {
                const char *uri = NULL;
                dbus_message_iter_get_basic(&arr, &uri);
                if (uri) {
                    size_t n = strlen(uri);
                    if (n >= cap) n = cap ? cap - 1 : 0;
                    memcpy(out, uri, n);
                    out[n] = '\0';
                    return true;
                }
            }
        }
        dbus_message_iter_next(&dict);
    }
    return false;
}

static bool uri_to_path(const char *uri, char *out, size_t cap) {
    if (!uri || !*uri) return false;
    const char *p = uri;
    if (strncmp(p, "file://", 7) == 0) {
        p += 7;
        // file://host/path: drop an authority if present. Normally empty.
        const char *slash = strchr(p, '/');
        if (slash) p = slash;
    }
    size_t o = 0;
    while (*p && o + 1 < cap) {
        if (*p == '%' && p[1] && p[2]) {
            int hi = p[1] >= '0' && p[1] <= '9' ? p[1] - '0' : (p[1] | 0x20) - 'a' + 10;
            int lo = p[2] >= '0' && p[2] <= '9' ? p[2] - '0' : (p[2] | 0x20) - 'a' + 10;
            if (hi >= 0 && hi < 16 && lo >= 0 && lo < 16) {
                out[o++] = (char)((hi << 4) | lo);
                p += 3;
                continue;
            }
        }
        out[o++] = *p++;
    }
    out[o] = '\0';
    return o > 0;
}

ssize_t zui_linux_pick_file(int save, const char *title, const char *filter,
                          const char *default_name, char *out, size_t cap) {
    (void)filter;
    if (!out || cap == 0) return -1;
    out[0] = '\0';

    DBusError err;
    dbus_error_init(&err);
    DBusConnection *conn = dbus_bus_get(DBUS_BUS_SESSION, &err);
    if (!conn) {
        dbus_error_free(&err);
        return -1;
    }
    dbus_connection_set_exit_on_disconnect(conn, FALSE);

    char token[64];
    snprintf(token, sizeof token, "mytable%d_%u", (int)getpid(), request_counter++);

    DBusMessage *msg = dbus_message_new_method_call(
        "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.FileChooser", save ? "SaveFile" : "OpenFile");
    if (!msg) return -1;

    DBusMessageIter args, options;
    dbus_message_iter_init_append(msg, &args);
    const char *parent = "";
    const char *title_s = title ? title : "";
    dbus_message_iter_append_basic(&args, DBUS_TYPE_STRING, &parent);
    dbus_message_iter_append_basic(&args, DBUS_TYPE_STRING, &title_s);
    dbus_message_iter_open_container(&args, DBUS_TYPE_ARRAY, "{sv}", &options);
    append_string_variant(&options, "handle_token", token);
    append_bool_variant(&options, "multiple", FALSE);
    if (save && default_name && *default_name)
        append_string_variant(&options, "current_name", default_name);
    dbus_message_iter_close_container(&args, &options);

    DBusMessage *reply = dbus_connection_send_with_reply_and_block(conn, msg, 10000, &err);
    dbus_message_unref(msg);
    if (!reply) {
        dbus_error_free(&err);
        return -1;
    }

    const char *request_path = NULL;
    if (!dbus_message_get_args(reply, &err, DBUS_TYPE_OBJECT_PATH, &request_path,
                               DBUS_TYPE_INVALID)) {
        dbus_message_unref(reply);
        dbus_error_free(&err);
        return -1;
    }
    char *path = xstrdup(request_path);
    dbus_message_unref(reply);
    if (!path) return -1;

    char match[512];
    snprintf(match, sizeof match,
             "type='signal',interface='org.freedesktop.portal.Request',"
             "member='Response',path='%s'", path);
    dbus_bus_add_match(conn, match, &err);
    dbus_connection_flush(conn);
    if (dbus_error_is_set(&err)) {
        dbus_error_free(&err);
        free(path);
        return -1;
    }

    ssize_t result = -1;
    const int deadline_ms = 10 * 60 * 1000;
    int waited = 0;
    while (waited < deadline_ms) {
        dbus_connection_read_write_dispatch(conn, 200);
        waited += 200;
        DBusMessage *sig;
        while ((sig = dbus_connection_pop_message(conn)) != NULL) {
            if (dbus_message_is_signal(sig, "org.freedesktop.portal.Request", "Response") &&
                strcmp(dbus_message_get_path(sig), path) == 0) {
                DBusMessageIter it;
                dbus_message_iter_init(sig, &it);
                uint32_t response = 1;
                if (dbus_message_iter_get_arg_type(&it) == DBUS_TYPE_UINT32)
                    dbus_message_iter_get_basic(&it, &response);
                dbus_message_iter_next(&it);
                if (response == 0 && dbus_message_iter_get_arg_type(&it) == DBUS_TYPE_ARRAY) {
                    char uri[4096];
                    if (results_first_uri(&it, uri, sizeof uri) &&
                        uri_to_path(uri, out, cap)) {
                        result = (ssize_t)strlen(out);
                    }
                }
                dbus_message_unref(sig);
                if (result >= 0) goto done;
                continue;
            }
            dbus_message_unref(sig);
        }
    }
done:

    dbus_bus_remove_match(conn, match, NULL);
    free(path);
    return result;
}

// ---------------------------------------------------------------------------
// HTTP (libcurl)
// ---------------------------------------------------------------------------

struct body_buf {
    char *data;
    size_t len;
};

static size_t write_body(char *ptr, size_t size, size_t nmemb, void *userdata) {
    struct body_buf *buf = (struct body_buf *)userdata;
    size_t n = size * nmemb;
    char *nb = realloc(buf->data, buf->len + n + 1);
    if (!nb) return 0;
    memcpy(nb + buf->len, ptr, n);
    buf->len += n;
    nb[buf->len] = '\0';
    buf->data = nb;
    return n;
}

int zui_linux_http_get(const char *url, const char *user, const char *pass,
                       char **body_out, size_t *body_len) {
    if (!url || !body_out || !body_len) return -1;
    *body_out = NULL;
    *body_len = 0;
    static bool curl_ready = false;
    if (!curl_ready) {
        curl_global_init(CURL_GLOBAL_DEFAULT);
        curl_ready = true;
    }
    CURL *curl = curl_easy_init();
    if (!curl) return -1;

    struct body_buf buf = { NULL, 0 };
    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(curl, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, 30L);
    curl_easy_setopt(curl, CURLOPT_CONNECTTIMEOUT, 10L);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, write_body);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &buf);
    char *pair = NULL;
    if (user && pass) {
        pair = malloc(strlen(user) + strlen(pass) + 2);
        if (pair) {
            sprintf(pair, "%s:%s", user, pass);
            curl_easy_setopt(curl, CURLOPT_USERPWD, pair);
        }
    }

    CURLcode rc = curl_easy_perform(curl);
    long status = 0;
    if (rc == CURLE_OK) curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &status);
    curl_easy_cleanup(curl);
    free(pair);
    if (rc != CURLE_OK) {
        free(buf.data);
        return -1;
    }
    *body_out = buf.data;
    *body_len = buf.len;
    return (int)status;
}

void zui_linux_free(void *ptr) { free(ptr); }
