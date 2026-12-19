// SPDX-License-Identifier: GPL-2.0-or-later

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int step;
static volatile bool powerdown;

void qemu_init(int argc, char **argv)
{
    if (argc > 1 && strcmp(argv[1], "fatal") == 0) {
        fputs("fake fatal initialization error\n", stderr);
        exit(1);
    }
    step = 1;
}

int qemu_main_loop(void)
{
    if (step != 1) {
        return 20;
    }
    step = 2;
    while (!powerdown) {
        usleep(1000);
    }
    return 0;
}

void qemu_cleanup(int status)
{
    if (status == 0 && step == 2) {
        step = 3;
    }
}

void bql_unlock(void)
{
    if (step == 3) {
        step = 4;
    }
}

void qemu_system_powerdown_request(void)
{
    powerdown = true;
}

int fake_qemu_step(void)
{
    return step;
}
