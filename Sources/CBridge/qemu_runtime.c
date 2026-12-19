// SPDX-License-Identifier: GPL-2.0-or-later

#include "ZeroVMBridge.h"

#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef void (*qemu_init_fn)(int argc, char **argv);
typedef int (*qemu_main_loop_fn)(void);
typedef void (*qemu_cleanup_fn)(int status);
typedef void (*bql_unlock_fn)(void);
typedef void (*qemu_powerdown_fn)(void);

typedef struct {
    int argc;
    char **argv;
    char *stdio_path;
    qemu_init_fn init;
    qemu_main_loop_fn main_loop;
    qemu_cleanup_fn cleanup;
    bql_unlock_fn unlock_bql;
    qemu_powerdown_fn powerdown;
    void *completion_context;
    ZeroVMQEMUCompletion completion;
} zerovm_qemu_runtime;

static pthread_mutex_t qemu_lock = PTHREAD_MUTEX_INITIALIZER;
static zerovm_qemu_runtime *active_runtime;
static pthread_t qemu_thread;
static bool qemu_thread_valid;
static bool qemu_running;
static bool qemu_consumed;
static bool exit_handler_registered;

static void copy_error(char *error, size_t capacity, const char *message)
{
    if (error && capacity > 0) {
        snprintf(error, capacity, "%s", message);
    }
}

static void free_runtime(zerovm_qemu_runtime *runtime)
{
    if (!runtime) {
        return;
    }
    for (int index = 0; index < runtime->argc; ++index) {
        free(runtime->argv[index]);
    }
    free(runtime->argv);
    free(runtime->stdio_path);
    free(runtime);
}

static bool capture_stdio(const char *path)
{
    if (!path) {
        return true;
    }
    int descriptor = open(path, O_CREAT | O_TRUNC | O_WRONLY, 0600);
    if (descriptor < 0) {
        return false;
    }
    bool success = dup2(descriptor, STDOUT_FILENO) >= 0 &&
        dup2(descriptor, STDERR_FILENO) >= 0;
    close(descriptor);
    return success;
}

static void notify_completion(zerovm_qemu_runtime *runtime, int status)
{
    if (runtime->completion) {
        runtime->completion(runtime->completion_context, status);
    }
}

static void *run_qemu(void *context)
{
    zerovm_qemu_runtime *runtime = context;

    pthread_mutex_lock(&qemu_lock);
    qemu_thread = pthread_self();
    qemu_thread_valid = true;
    pthread_mutex_unlock(&qemu_lock);

    if (!capture_stdio(runtime->stdio_path)) {
        pthread_mutex_lock(&qemu_lock);
        qemu_running = false;
        qemu_thread_valid = false;
        active_runtime = NULL;
        pthread_mutex_unlock(&qemu_lock);
        notify_completion(runtime, -2);
        free_runtime(runtime);
        return NULL;
    }

    // qemu_init_subsystems() acquires the BQL. Keeping initialization and the
    // main loop on this same pthread preserves the lock ownership expected by
    // qemu_main_loop() and qemu_cleanup(). The main loop releases it while polling.
    runtime->init(runtime->argc, runtime->argv);
    int status = runtime->main_loop();
    runtime->cleanup(status);
    runtime->unlock_bql();

    pthread_mutex_lock(&qemu_lock);
    qemu_running = false;
    qemu_thread_valid = false;
    active_runtime = NULL;
    pthread_mutex_unlock(&qemu_lock);

    notify_completion(runtime, status);
    free_runtime(runtime);
    return NULL;
}

static bool register_exit_handler(char *error, size_t capacity)
{
    pthread_mutex_lock(&qemu_lock);
    if (exit_handler_registered) {
        pthread_mutex_unlock(&qemu_lock);
        return true;
    }
    int result = atexit_b(^{
        pthread_mutex_lock(&qemu_lock);
        bool is_qemu_thread = qemu_thread_valid && pthread_equal(pthread_self(), qemu_thread);
        zerovm_qemu_runtime *runtime = is_qemu_thread ? active_runtime : NULL;
        if (is_qemu_thread) {
            qemu_running = false;
            qemu_thread_valid = false;
            active_runtime = NULL;
        }
        pthread_mutex_unlock(&qemu_lock);

        if (runtime) {
            // Several QEMU initialization failures call exit(). Do not let that
            // terminate the host app. The value -1 denotes this intercepted path;
            // the actual exit status is not supplied to atexit handlers.
            notify_completion(runtime, -1);
            free_runtime(runtime);
            pthread_exit(NULL);
        }
    });
    if (result == 0) {
        exit_handler_registered = true;
    }
    pthread_mutex_unlock(&qemu_lock);

    if (result != 0) {
        copy_error(error, capacity, "Unable to register QEMU exit interception");
        return false;
    }
    return true;
}

bool zerovm_start_qemu(const char *path, const char *stdio_path,
                       int argc, const char *const argv[],
                       void *completion_context, ZeroVMQEMUCompletion completion,
                       char *error, size_t capacity)
{
    if (!path || argc <= 0 || argc > 128 || !argv || !completion) {
        copy_error(error, capacity, "Invalid QEMU launch request");
        return false;
    }

    pthread_mutex_lock(&qemu_lock);
    if (qemu_consumed) {
        pthread_mutex_unlock(&qemu_lock);
        copy_error(error, capacity, "QEMU can only run once per app process; restart ZeroVM");
        return false;
    }
    pthread_mutex_unlock(&qemu_lock);

    if (!register_exit_handler(error, capacity)) {
        return false;
    }

    void *library = dlopen(path, RTLD_LOCAL | RTLD_LAZY | RTLD_FIRST);
    if (!library) {
        const char *message = dlerror();
        copy_error(error, capacity, message ? message : "Unable to load QEMU");
        return false;
    }

    zerovm_qemu_runtime *runtime = calloc(1, sizeof(*runtime));
    if (!runtime) {
        copy_error(error, capacity, "Unable to allocate QEMU runtime");
        return false;
    }
    runtime->init = (qemu_init_fn)dlsym(library, "qemu_init");
    runtime->main_loop = (qemu_main_loop_fn)dlsym(library, "qemu_main_loop");
    runtime->cleanup = (qemu_cleanup_fn)dlsym(library, "qemu_cleanup");
    runtime->unlock_bql = (bql_unlock_fn)dlsym(library, "bql_unlock");
    runtime->powerdown = (qemu_powerdown_fn)dlsym(library, "qemu_system_powerdown_request");
    if (!runtime->init || !runtime->main_loop || !runtime->cleanup ||
        !runtime->unlock_bql || !runtime->powerdown) {
        copy_error(error, capacity, "QEMU is missing one or more M1 runtime symbols");
        free_runtime(runtime);
        return false;
    }

    runtime->argc = argc;
    if (stdio_path) {
        runtime->stdio_path = strdup(stdio_path);
        if (!runtime->stdio_path) {
            copy_error(error, capacity, "Unable to copy QEMU log path");
            free_runtime(runtime);
            return false;
        }
    }
    runtime->argv = calloc((size_t)argc + 1, sizeof(char *));
    if (!runtime->argv) {
        copy_error(error, capacity, "Unable to allocate QEMU arguments");
        free_runtime(runtime);
        return false;
    }
    for (int index = 0; index < argc; ++index) {
        if (!argv[index]) {
            copy_error(error, capacity, "QEMU argument is null");
            free_runtime(runtime);
            return false;
        }
        runtime->argv[index] = strdup(argv[index]);
        if (!runtime->argv[index]) {
            copy_error(error, capacity, "Unable to copy QEMU arguments");
            free_runtime(runtime);
            return false;
        }
    }
    runtime->completion_context = completion_context;
    runtime->completion = completion;

    pthread_t thread;
    pthread_mutex_lock(&qemu_lock);
    if (qemu_consumed) {
        pthread_mutex_unlock(&qemu_lock);
        free_runtime(runtime);
        copy_error(error, capacity, "QEMU was already started");
        return false;
    }
    active_runtime = runtime;
    qemu_running = true;
    qemu_consumed = true;
    int result = pthread_create(&thread, NULL, run_qemu, runtime);
    if (result == 0) {
        qemu_thread = thread;
    } else {
        active_runtime = NULL;
        qemu_running = false;
        qemu_consumed = false;
    }
    pthread_mutex_unlock(&qemu_lock);

    if (result != 0) {
        free_runtime(runtime);
        copy_error(error, capacity, "Unable to create QEMU thread");
        return false;
    }
    // Keep the library and its registered QEMU types resident for the process.
    return true;
}

bool zerovm_qemu_request_powerdown(char *error, size_t capacity)
{
    pthread_mutex_lock(&qemu_lock);
    qemu_powerdown_fn powerdown = qemu_running && active_runtime ? active_runtime->powerdown : NULL;
    pthread_mutex_unlock(&qemu_lock);
    if (!powerdown) {
        copy_error(error, capacity, "QEMU is not running");
        return false;
    }
    powerdown();
    return true;
}
