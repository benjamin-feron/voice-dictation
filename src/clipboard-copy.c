/*
 * clipboard-copy: copy standard input to the Wayland clipboard, marked so
 * that clipboard managers leave it out of their history.
 *
 * Like wl-copy, it offers the text in the usual text MIME types and stays in
 * the background to serve it until something else is copied. In addition, it
 * offers the x-kde-passwordManagerHint MIME type with the value "secret",
 * which Klipper (KDE) honours by not recording the entry. wl-copy cannot do
 * this: it offers a single MIME type per copy.
 *
 * It uses the wlr data-control protocol, so it needs no focused window.
 *
 * Usage: clipboard-copy < text
 */
#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <wayland-client.h>

#include "wlr-data-control-unstable-v1-client-protocol.h"

static const char *const text_types[] = {
    "text/plain;charset=utf-8",
    "text/plain",
    "UTF8_STRING",
    "TEXT",
    "STRING",
};
static const char secret_type[] = "x-kde-passwordManagerHint";
static const char secret_value[] = "secret";

static char *text;
static size_t text_len;

static struct wl_seat *seat;
static struct zwlr_data_control_manager_v1 *manager;
static int running = 1;

static void die(const char *message)
{
    fprintf(stderr, "clipboard-copy: %s\n", message);
    exit(EXIT_FAILURE);
}

static void read_input(void)
{
    size_t capacity = 4096;
    ssize_t n;

    text = malloc(capacity);
    if (!text)
        die("out of memory");
    for (;;) {
        if (text_len == capacity) {
            char *grown = realloc(text, capacity *= 2);
            if (!grown)
                die("out of memory");
            text = grown;
        }
        n = read(STDIN_FILENO, text + text_len, capacity - text_len);
        if (n == 0)
            return;
        if (n < 0) {
            if (errno == EINTR)
                continue;
            die("cannot read standard input");
        }
        text_len += (size_t)n;
    }
}

/* Write the whole buffer, giving up silently if the reader goes away. */
static void write_all(int fd, const char *buffer, size_t length)
{
    while (length > 0) {
        ssize_t n = write(fd, buffer, length);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            return;
        }
        buffer += n;
        length -= (size_t)n;
    }
}

static void source_send(void *data, struct zwlr_data_control_source_v1 *source,
                        const char *mime_type, int32_t fd)
{
    (void)data;
    (void)source;
    if (strcmp(mime_type, secret_type) == 0)
        write_all(fd, secret_value, sizeof(secret_value) - 1);
    else
        write_all(fd, text, text_len);
    close(fd);
}

/* Something else was copied: the text is no longer ours to serve. */
static void source_cancelled(void *data,
                             struct zwlr_data_control_source_v1 *source)
{
    (void)data;
    (void)source;
    running = 0;
}

static const struct zwlr_data_control_source_v1_listener source_listener = {
    .send = source_send,
    .cancelled = source_cancelled,
};

/*
 * The device also reports the selections of other clients, our own included.
 * Their offers are of no use here: each one is released when the selection
 * event that follows its announcement hands it over.
 */
static void device_data_offer(void *data,
                              struct zwlr_data_control_device_v1 *device,
                              struct zwlr_data_control_offer_v1 *offer)
{
    (void)data;
    (void)device;
    (void)offer;
}

static void device_selection(void *data,
                             struct zwlr_data_control_device_v1 *device,
                             struct zwlr_data_control_offer_v1 *offer)
{
    (void)data;
    (void)device;
    if (offer)
        zwlr_data_control_offer_v1_destroy(offer);
}

static void device_finished(void *data,
                            struct zwlr_data_control_device_v1 *device)
{
    (void)data;
    (void)device;
    running = 0;
}

static void device_primary_selection(void *data,
                                     struct zwlr_data_control_device_v1 *device,
                                     struct zwlr_data_control_offer_v1 *offer)
{
    device_selection(data, device, offer);
}

static const struct zwlr_data_control_device_v1_listener device_listener = {
    .data_offer = device_data_offer,
    .selection = device_selection,
    .finished = device_finished,
    .primary_selection = device_primary_selection,
};

static void registry_global(void *data, struct wl_registry *registry,
                            uint32_t name, const char *interface,
                            uint32_t version)
{
    (void)data;
    (void)version;
    if (!seat && strcmp(interface, wl_seat_interface.name) == 0)
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    else if (strcmp(interface, zwlr_data_control_manager_v1_interface.name) == 0)
        manager = wl_registry_bind(registry, name,
                                   &zwlr_data_control_manager_v1_interface, 1);
}

static void registry_global_remove(void *data, struct wl_registry *registry,
                                   uint32_t name)
{
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {
    .global = registry_global,
    .global_remove = registry_global_remove,
};

/* Leave the caller's pipes and terminal, as wl-copy does. */
static void detach(void)
{
    pid_t pid = fork();
    int null_fd;

    if (pid < 0)
        die("cannot fork");
    if (pid > 0)
        _exit(EXIT_SUCCESS);
    setsid();
    if (chdir("/") != 0)
        die("cannot change to the root directory");
    null_fd = open("/dev/null", O_RDWR);
    if (null_fd >= 0) {
        dup2(null_fd, STDIN_FILENO);
        dup2(null_fd, STDOUT_FILENO);
        dup2(null_fd, STDERR_FILENO);
        if (null_fd > STDERR_FILENO)
            close(null_fd);
    }
}

int main(int argc, char *argv[])
{
    struct wl_display *display;
    struct wl_registry *registry;
    struct zwlr_data_control_device_v1 *device;
    struct zwlr_data_control_source_v1 *source;
    size_t i;

    (void)argv;
    if (argc > 1) {
        fprintf(stderr, "usage: clipboard-copy < text\n");
        return 2;
    }
    /* A reader closing its end early must not kill the process. */
    signal(SIGPIPE, SIG_IGN);

    read_input();

    display = wl_display_connect(NULL);
    if (!display)
        die("cannot connect to the Wayland display");
    registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_listener, NULL);
    wl_display_roundtrip(display);
    if (!seat)
        die("no seat found");
    if (!manager)
        die("the compositor does not support wlr data-control");

    device = zwlr_data_control_manager_v1_get_data_device(manager, seat);
    zwlr_data_control_device_v1_add_listener(device, &device_listener, NULL);

    source = zwlr_data_control_manager_v1_create_data_source(manager);
    zwlr_data_control_source_v1_add_listener(source, &source_listener, NULL);
    for (i = 0; i < sizeof(text_types) / sizeof(text_types[0]); i++)
        zwlr_data_control_source_v1_offer(source, text_types[i]);
    zwlr_data_control_source_v1_offer(source, secret_type);
    zwlr_data_control_device_v1_set_selection(device, source);

    /* The selection is set once the compositor has processed the request:
     * only then may the caller go on and expect a paste to work. */
    if (wl_display_roundtrip(display) < 0)
        die("lost the connection to the Wayland display");
    detach();

    while (running && wl_display_dispatch(display) != -1)
        ;

    zwlr_data_control_source_v1_destroy(source);
    zwlr_data_control_device_v1_destroy(device);
    zwlr_data_control_manager_v1_destroy(manager);
    wl_seat_destroy(seat);
    wl_registry_destroy(registry);
    wl_display_disconnect(display);
    free(text);
    return EXIT_SUCCESS;
}
