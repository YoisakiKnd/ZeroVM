// SPDX-License-Identifier: GPL-2.0-or-later

#include "ZeroVMBridge.h"

#include <dlfcn.h>
#include <errno.h>
#include <libkern/OSByteOrder.h>
#include <mach-o/loader.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/proc.h>
#include <sys/socket.h>
#include <sys/time.h>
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

typedef struct {
    void (*initialize)(int, char **);
    int (*main_loop)(void);
    void (*cleanup)(int);
    void (*unlock)(void);
} QEMUEntries;

static bool resolve_qemu(const char *path, QEMUEntries *entries, bool booting,
                         char *error, size_t capacity)
{
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static void *library;

    pthread_mutex_lock(&lock);
    if (!library) {
        library = dlopen(path, RTLD_LOCAL | RTLD_LAZY | RTLD_FIRST);
        if (!library) {
            const char *message = dlerror();
            snprintf(error, capacity, "%s", message ? message : "dlopen failed");
        }
    }
    // Keep the library resident since its constructors register QEMU types.
    void *handle = library;
    pthread_mutex_unlock(&lock);
    if (!handle) {
        return false;
    }

    const char *required[] = { "qemu_init", "qemu_main_loop", "qemu_cleanup", "bql_unlock" };
    void *symbols[sizeof(required) / sizeof(required[0])] = {0};
    size_t count = booting ? 4 : 3;
    for (size_t i = 0; i < count; ++i) {
        dlerror();
        symbols[i] = dlsym(handle, required[i]);
        const char *message = dlerror();
        if (!symbols[i] || message) {
            snprintf(error, capacity, "%s: %s", required[i],
                     message ? message : "missing symbol");
            return false;
        }
    }

    *entries = (QEMUEntries){
        .initialize = (void (*)(int, char **))symbols[0],
        .main_loop = (int (*)(void))symbols[1],
        .cleanup = (void (*)(int))symbols[2],
        .unlock = (void (*)(void))symbols[3],
    };
    return true;
}

bool zerovm_probe_qemu(const char *path, char *error, size_t capacity)
{
    QEMUEntries entries;
    return resolve_qemu(path, &entries, false, error, capacity);
}

typedef struct {
    QEMUEntries entries;
    char *kernel;
    char *initramfs;
    char *disk_options;
    bool system_disk;
    bool network;
    int serial_fd;
    int power_fd;
    int completion_fd;
} AlpineBoot;

static void free_boot(AlpineBoot *boot)
{
    free(boot->kernel);
    free(boot->initramfs);
    free(boot->disk_options);
    free(boot);
}

static void *run_alpine(void *context)
{
    AlpineBoot *boot = context;
    pthread_setname_np("ZeroVM TCTI");

    char serial_option[64];
    snprintf(serial_option, sizeof(serial_option), "socket,id=pl011,fd=%d,server=off",
             boot->serial_fd);
    char *cmdline = "console=ttyAMA0,115200 earlycon rdinit=/init";
    if (boot->network) {
        cmdline = "console=ttyAMA0,115200 earlycon rdinit=/init zerovm.root=1 zerovm.network=1";
    } else if (boot->system_disk) {
        cmdline = "console=ttyAMA0,115200 earlycon rdinit=/init zerovm.root=1";
    } else if (boot->disk_options) {
        cmdline = "console=ttyAMA0,115200 earlycon rdinit=/init zerovm.data=1";
    }
    char power_option[64];
    char *argv[48] = {
        "qemu-system-aarch64",
        "-machine", "virt,gic-version=3,virtualization=off",
        "-cpu", "max,pauth-impdef=on,sve=off,sme=off",
        "-accel", "tcg,thread=single,tb-size=64,split-wx=off",
        "-smp", "1", "-m", "256M",
        "-nodefaults", "-display", "none", "-audio", "none",
        "-nic", "none",
        "-monitor", "none", "-no-reboot",
        "-chardev", serial_option, "-serial", "chardev:pl011",
        "-kernel", boot->kernel, "-initrd", boot->initramfs,
        "-append", cmdline,
    };

    int argc = 0;
    while (argv[argc]) {
        ++argc;
    }
    if (boot->power_fd >= 0) {
        snprintf(power_option, sizeof(power_option), "socket,id=power,fd=%d,server=off",
                 boot->power_fd);
        argv[argc++] = "-chardev";
        argv[argc++] = power_option;
        argv[argc++] = "-serial";
        argv[argc++] = "chardev:power";
    }
    if (boot->disk_options) {
        argv[argc++] = "-blockdev";
        argv[argc++] = boot->disk_options;
        argv[argc++] = "-device";
        argv[argc++] = "virtio-blk-pci,drive=alpine-data";
    }
    if (boot->network) {
        argv[argc++] = "-netdev";
        argv[argc++] = "user,id=alpine-net,ipv6=off";
        argv[argc++] = "-device";
        // The direct Linux boot does not use a PCI network boot ROM.
        argv[argc++] = "virtio-net-pci,netdev=alpine-net,romfile=";
    }
    boot->entries.initialize(argc, argv);
    int status = boot->entries.main_loop();
    boot->entries.cleanup(status);
    // Normal QEMU exit runs on this thread with the big QEMU lock held.
    boot->entries.unlock();

    // QEMU owns serial_fd. The duplicate lets us signal EOF after cleanup finishes.
    shutdown(boot->completion_fd, SHUT_WR);
    close(boot->completion_fd);
    free_boot(boot);
    return NULL;
}

static bool configure_alpine_socket(int fd)
{
    const int no_sigpipe = 1;
    const struct timeval send_timeout = { .tv_sec = 1 };
    return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe)) == 0 &&
           setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &send_timeout, sizeof(send_timeout)) == 0;
}

int zerovm_start_alpine(const char *library_path, const char *kernel_path,
                       const char *initramfs_path, const char *disk_options,
                       bool system_disk, bool network, int *power_control_fd,
                       char *error, size_t capacity)
{
    static pthread_mutex_t start_lock = PTHREAD_MUTEX_INITIALIZER;
    static bool started;
    int sockets[2] = { -1, -1 };
    int power_sockets[2] = { -1, -1 };
    int completion_fd = -1;
    int serial_fd = -1;
    AlpineBoot *boot = NULL;
    pthread_attr_t attributes;
    bool attributes_ready = false;
    int failure = 0;

    if (power_control_fd) {
        *power_control_fd = -1;
    }
    if ((system_disk && !disk_options) || (network && !system_disk)) {
        snprintf(error, capacity, "Alpine system disk options are required");
        return -1;
    }

    pthread_mutex_lock(&start_lock);
    if (started) {
        snprintf(error, capacity, "Restart ZeroVM to start another Alpine session");
        goto done;
    }

    boot = calloc(1, sizeof(*boot));
    if (!boot) {
        failure = ENOMEM;
        goto done;
    }
    if (!resolve_qemu(library_path, &boot->entries, true, error, capacity)) {
        goto done;
    }

    boot->kernel = strdup(kernel_path);
    boot->initramfs = strdup(initramfs_path);
    boot->disk_options = disk_options ? strdup(disk_options) : NULL;
    boot->system_disk = system_disk;
    boot->network = network;
    if (!boot->kernel || !boot->initramfs || (disk_options && !boot->disk_options)) {
        failure = ENOMEM;
        goto done;
    }

    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) != 0) {
        failure = errno;
        goto done;
    }
    completion_fd = dup(sockets[1]);
    if (completion_fd < 0 || !configure_alpine_socket(sockets[0])) {
        failure = errno;
        goto done;
    }
    if (system_disk && power_control_fd &&
        (socketpair(AF_UNIX, SOCK_STREAM, 0, power_sockets) != 0 ||
         !configure_alpine_socket(power_sockets[0]))) {
        failure = errno;
        goto done;
    }
    boot->serial_fd = sockets[1];
    boot->power_fd = power_sockets[1];
    boot->completion_fd = completion_fd;

    failure = pthread_attr_init(&attributes);
    if (failure != 0) {
        goto done;
    }
    attributes_ready = true;
    failure = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    if (failure != 0) {
        goto done;
    }
    failure = pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    if (failure != 0) {
        goto done;
    }

    pthread_t worker;
    failure = pthread_create(&worker, &attributes, run_alpine, boot);
    if (failure == 0) {
        started = true;
        serial_fd = sockets[0];
        if (power_control_fd) {
            *power_control_fd = power_sockets[0];
        }
    }

done:
    if (attributes_ready) {
        pthread_attr_destroy(&attributes);
    }
    if (serial_fd < 0) {
        if (failure != 0) {
            snprintf(error, capacity, "Alpine worker: %s", strerror(failure));
        }
        if (sockets[0] >= 0) close(sockets[0]);
        if (sockets[1] >= 0) close(sockets[1]);
        if (power_sockets[0] >= 0) close(power_sockets[0]);
        if (power_sockets[1] >= 0) close(power_sockets[1]);
        if (completion_fd >= 0) close(completion_fd);
        if (boot) free_boot(boot);
    }
    pthread_mutex_unlock(&start_lock);
    return serial_fd;
}
