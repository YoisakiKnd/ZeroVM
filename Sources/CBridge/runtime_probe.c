// SPDX-License-Identifier: GPL-2.0-or-later

#include "ZeroVMBridge.h"

#include <dlfcn.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc.h>
#include <sys/sysctl.h>
#include <unistd.h>

int zerovm_debugger_attached(void)
{
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info = {0};
    size_t size = sizeof(info);
    if (sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size != sizeof(info)) {
        return -1;
    }
    return (info.kp_proc.p_flag & P_TRACED) != 0;
}

bool zerovm_in_livecontainer(void)
{
    return getenv("LC_HOME_PATH") != NULL;
}

static const uint8_t *find_entitlements(const uint8_t *signature, size_t size,
                                        size_t *xml_size)
{
    const uint32_t embedded_signature_magic = 0xfade0cc0;
    const uint32_t entitlements_magic = 0xfade7171;
    const uint32_t entitlements_slot = 5;

    if (size < 12 || OSReadBigInt32(signature, 0) != embedded_signature_magic) {
        return NULL;
    }

    size_t total = OSReadBigInt32(signature, 4);
    size_t slots = OSReadBigInt32(signature, 8);
    if (total < 12 || total > size || slots > (total - 12) / 8) {
        return NULL;
    }

    size_t index_end = 12 + slots * 8;
    for (size_t index = 12; index < index_end; index += 8) {
        if (OSReadBigInt32(signature, index) != entitlements_slot) {
            continue;
        }
        size_t offset = OSReadBigInt32(signature, index + 4);
        if (offset < index_end || offset > total - 8 ||
            OSReadBigInt32(signature, offset) != entitlements_magic) {
            return NULL;
        }

        size_t length = OSReadBigInt32(signature, offset + 4);
        if (length < 8 || length > total - offset) {
            return NULL;
        }
        *xml_size = length - 8;
        return signature + offset + 8;
    }
    return NULL;
}

const uint8_t *zerovm_entitlements_xml(const uint8_t *image, size_t image_size,
                                      size_t *xml_size, bool *is_dylib)
{
    *xml_size = 0;
    *is_dylib = false;
    struct mach_header_64 header;
    if (!image || image_size < sizeof(header)) {
        return NULL;
    }

    memcpy(&header, image, sizeof(header));
    if (header.magic != MH_MAGIC_64 ||
        header.sizeofcmds > image_size - sizeof(header)) {
        return NULL;
    }

    *is_dylib = header.filetype == MH_DYLIB;
    if (header.filetype != MH_EXECUTE) {
        return NULL;
    }

    size_t end = sizeof(header) + header.sizeofcmds;
    size_t offset = sizeof(header);
    for (uint32_t index = 0; index < header.ncmds; ++index) {
        struct load_command command;
        if (end - offset < sizeof(command)) {
            return NULL;
        }
        memcpy(&command, image + offset, sizeof(command));
        if (command.cmdsize < sizeof(command) || command.cmdsize > end - offset) {
            return NULL;
        }

        if (command.cmd == LC_CODE_SIGNATURE) {
            struct linkedit_data_command signature;
            if (command.cmdsize < sizeof(signature)) {
                return NULL;
            }
            memcpy(&signature, image + offset, sizeof(signature));
            if (signature.dataoff > image_size ||
                signature.datasize > image_size - signature.dataoff) {
                return NULL;
            }
            return find_entitlements(image + signature.dataoff,
                                     signature.datasize, xml_size);
        }
        offset += command.cmdsize;
    }
    return NULL;
}

int zerovm_signed_canary(void)
{
    return 42;
}

bool zerovm_probe_qemu(const char *path, char *error, size_t capacity)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static void *library;
    const char *required[] = {
        "qemu_init", "qemu_main_loop", "qemu_cleanup",
        "bql_unlock", "qemu_system_powerdown_request"
    };
    bool ready = true;

    pthread_mutex_lock(&lock);
    if (!library) {
        library = dlopen(path, RTLD_LOCAL | RTLD_LAZY | RTLD_FIRST);
    }
    if (!library) {
        const char *message = dlerror();
        snprintf(error, capacity, "%s", message ? message : "dlopen failed");
        ready = false;
    } else {
        for (size_t i = 0; i < sizeof(required) / sizeof(required[0]); ++i) {
            dlerror();
            void *symbol = dlsym(library, required[i]);
            const char *message = dlerror();
            if (!symbol || message) {
                snprintf(error, capacity, "%s: %s", required[i],
                         message ? message : "missing symbol");
                ready = false;
                break;
            }
        }
    }
    // Keep the library resident since its constructors register QEMU types.
    pthread_mutex_unlock(&lock);
    return ready;
}
