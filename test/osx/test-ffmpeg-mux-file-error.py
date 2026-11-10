#!/usr/bin/env python3
"""Run the real muxer queue on macOS with an injected disk-full error.

Use python3 test/osx/test-ffmpeg-mux-file-error.py --frameworks <OBS.app>/Contents/Frameworks.
Pass --source to compare with an earlier ffmpeg-mux.c.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--frameworks", type=Path, required=True)
parser.add_argument("--config-headers", type=Path, required=True)
parser.add_argument("--ffmpeg-headers", type=Path, required=True)
parser.add_argument("--source", type=Path, default=ROOT / "plugins/obs-ffmpeg/ffmpeg-mux/ffmpeg-mux.c")
args = parser.parse_args()

HARNESS = r'''
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <util/threading.h>

static os_event_t *writer_entered, *fail_write, *producer_reached, *producer_can_lock;
static os_event_t *queue_space;
static pthread_mutex_t *queue_mutex;
static _Thread_local bool gate_producer_lock;
static bool inject_disk_full;

static size_t test_fwrite(const void *buf, size_t size, size_t count, FILE *file)
{
    if (!inject_disk_full)
        return fwrite(buf, size, count, file);

    os_event_signal(writer_entered);
    os_event_wait(fail_write);
    errno = ENOSPC;
    return 0;
}

static int test_event_wait(os_event_t *event)
{
    if (event == queue_space && !producer_can_lock)
        os_event_signal(producer_reached);
    return os_event_wait(event);
}

static int test_mutex_lock(pthread_mutex_t *mutex)
{
    if (gate_producer_lock && mutex == queue_mutex) {
        gate_producer_lock = false;
        os_event_signal(producer_reached);
        os_event_wait(producer_can_lock);
    }
    return pthread_mutex_lock(mutex);
}

#define main original_mux_main
#define fwrite test_fwrite
#define os_event_wait test_event_wait
#define pthread_mutex_lock test_mutex_lock
#include MUX_SOURCE
#undef pthread_mutex_lock
#undef os_event_wait
#undef fwrite
#undef main

static void *produce_packet(void *data)
{
    const uint8_t byte = 42;
    gate_producer_lock = producer_can_lock != NULL;
    int result = ffmpeg_mux_write_av_buffer(data, &byte, 1);
    assert(result == AVERROR(EIO));
    return NULL;
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    const bool before_wait = strcmp(argv[1], "before-wait") == 0;
    inject_disk_full = strcmp(argv[1], "healthy") != 0;
    struct ffmpeg_mux ffm = {0};
    uint8_t payload[AVIO_BUFFER_SIZE];
    memset(payload, 42, sizeof(payload));

    ffm.io.output_file = tmpfile();
    assert(ffm.io.output_file);
    int read_fd = dup(fileno(ffm.io.output_file));
    assert(read_fd >= 0);
    dstr_copy(&ffm.params.printable_file, "test output");
    assert(pthread_mutex_init(&ffm.io.data_mutex, NULL) == 0);
    assert(os_event_init(&ffm.io.buffer_space_available_event, OS_EVENT_TYPE_AUTO) == 0);
    assert(os_event_init(&ffm.io.new_data_available_event, OS_EVENT_TYPE_AUTO) == 0);
    queue_space = ffm.io.buffer_space_available_event;
    queue_mutex = &ffm.io.data_mutex;

    assert(os_event_init(&writer_entered, OS_EVENT_TYPE_AUTO) == 0);
    assert(os_event_init(&fail_write, OS_EVENT_TYPE_AUTO) == 0);
    assert(os_event_init(&producer_reached, OS_EVENT_TYPE_AUTO) == 0);

    assert(ffmpeg_mux_write_av_buffer(&ffm, payload, sizeof(payload)) == sizeof(payload));
    assert(pthread_create(&ffm.io.io_thread, NULL, ffmpeg_mux_io_thread, &ffm) == 0);
    if (inject_disk_full) {
        assert(os_event_timedwait(writer_entered, 3000) == 0);

        // The worker already removed the seed packet. It now fails fwrite and
        // will never read the deque again, so only its full-queue metadata matters.
        pthread_mutex_lock(&ffm.io.data_mutex);
        ffm.io.data.capacity = ffm.io.data.size = 256 * 1048576;
        pthread_mutex_unlock(&ffm.io.data_mutex);

        if (before_wait)
            assert(os_event_init(&producer_can_lock, OS_EVENT_TYPE_AUTO) == 0);
        pthread_t producer;
        assert(pthread_create(&producer, NULL, produce_packet, &ffm) == 0);
        assert(os_event_timedwait(producer_reached, 3000) == 0);
        os_event_signal(fail_write);
        assert(pthread_join(ffm.io.io_thread, NULL) == 0);
        if (before_wait)
            os_event_signal(producer_can_lock);
        assert(pthread_join(producer, NULL) == 0);
    } else {
        os_atomic_set_bool(&ffm.io.shutdown_requested, true);
        pthread_mutex_lock(&ffm.io.data_mutex);
        os_event_signal(ffm.io.new_data_available_event);
        pthread_mutex_unlock(&ffm.io.data_mutex);
        assert(pthread_join(ffm.io.io_thread, NULL) == 0);
        uint8_t saved[sizeof(payload)];
        assert(pread(read_fd, saved, sizeof(saved), 0) == sizeof(saved));
        assert(memcmp(payload, saved, sizeof(payload)) == 0);
    }

    close(read_fd);
    if (producer_can_lock)
        os_event_destroy(producer_can_lock);
    os_event_destroy(producer_reached);
    os_event_destroy(fail_write);
    os_event_destroy(writer_entered);
    os_event_destroy(ffm.io.new_data_available_event);
    os_event_destroy(ffm.io.buffer_space_available_event);
    pthread_mutex_destroy(&ffm.io.data_mutex);
    deque_free(&ffm.io.data);
    dstr_free(&ffm.params.printable_file);
}
'''

with tempfile.TemporaryDirectory(prefix="obs-mux-file-error-", suffix=".noindex") as directory:
    harness = Path(directory) / "harness.c"
    binary = Path(directory) / "harness"
    harness.write_text(HARNESS)
    frameworks = args.frameworks.resolve()
    subprocess.run([
        "xcrun", "clang", "-Wall", "-Wextra", "-Werror", "-Wno-unused-parameter",
        f'-DMUX_SOURCE="{args.source.resolve()}"',
        "-I", str(ROOT / "libobs"), "-I", str(args.config_headers.resolve()),
        "-I", str(args.ffmpeg_headers.resolve()),
        "-I", str(ROOT / "plugins/obs-ffmpeg/ffmpeg-mux"),
        "-F", str(frameworks), "-L", str(frameworks), "-rpath", str(frameworks),
        str(harness), "-framework", "libobs", "-lavcodec", "-lavformat", "-lavutil",
        "-o", str(binary),
    ], check=True)
    for scenario in ("healthy", "while-waiting", "before-wait"):
        subprocess.run([str(binary), scenario], timeout=5, check=True)
        print(f"{scenario}: passed", flush=True)
