// SPDX-License-Identifier: GPL-2.0-or-later

#include "ZeroVMBridge.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static pthread_mutex_t completion_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t completion_condition = PTHREAD_COND_INITIALIZER;
static int completion_status;
static bool completed;

static void completed_qemu(void *context, int status)
{
    (void)context;
    pthread_mutex_lock(&completion_lock);
    completion_status = status;
    completed = true;
    pthread_cond_signal(&completion_condition);
    pthread_mutex_unlock(&completion_lock);
}

static int wait_for_completion(void)
{
    pthread_mutex_lock(&completion_lock);
    while (!completed) {
        pthread_cond_wait(&completion_condition, &completion_lock);
    }
    int status = completion_status;
    pthread_mutex_unlock(&completion_lock);
    return status;
}

int main(int argc, char **argv)
{
    if (argc != 4 || (strcmp(argv[2], "normal") && strcmp(argv[2], "fatal"))) {
        fprintf(stderr, "Usage: %s /path/to/fake_qemu.dylib normal|fatal log-path\n", argv[0]);
        return 2;
    }
    const char *arguments[] = { "qemu-system-aarch64", argv[2] };
    char error[2048] = {0};
    if (!zerovm_start_qemu(argv[1], argv[3], 2, arguments, NULL, completed_qemu,
                           error, sizeof(error))) {
        fprintf(stderr, "start failed: %s\n", error);
        return 3;
    }
    if (strcmp(argv[2], "normal") == 0) {
        usleep(20000);
        if (!zerovm_qemu_request_powerdown(error, sizeof(error))) {
            fprintf(stderr, "powerdown failed: %s\n", error);
            return 4;
        }
    }

    int status = wait_for_completion();
    if (strcmp(argv[2], "fatal") == 0) {
        if (status != -1) {
            fprintf(stderr, "fatal exit produced status %d\n", status);
            return 5;
        }
    } else {
        if (status != 0) {
            fprintf(stderr, "normal run produced status %d\n", status);
            return 6;
        }
        void *library = dlopen(argv[1], RTLD_LOCAL | RTLD_LAZY);
        int (*final_step)(void) = (int (*)(void))dlsym(library, "fake_qemu_step");
        if (!final_step || final_step() != 4) {
            fprintf(stderr, "QEMU lifecycle order was not init/main-loop/cleanup/unlock\n");
            return 7;
        }
        if (zerovm_qemu_request_powerdown(error, sizeof(error))) {
            fprintf(stderr, "power-down unexpectedly succeeded after completion\n");
            return 8;
        }
        const char *again[] = { "qemu-system-aarch64", "normal" };
        if (zerovm_start_qemu(argv[1], argv[3], 2, again, NULL, completed_qemu,
                              error, sizeof(error))) {
            fprintf(stderr, "second QEMU start unexpectedly succeeded\n");
            return 9;
        }
    }
    printf("PASS %s lifecycle (status %d)\n", argv[2], status);
    return 0;
}
