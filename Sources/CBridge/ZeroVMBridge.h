// SPDX-License-Identifier: GPL-2.0-or-later

#ifndef ZEROVM_BRIDGE_H
#define ZEROVM_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

uint64_t zerovm_available_memory(void);
int zerovm_physical_footprint(uint64_t *bytes);
int zerovm_debugger_attached(void);
bool zerovm_in_livecontainer(void);

// Returns a borrowed XML slice for a main executable and reports a dylib image separately.
const uint8_t *zerovm_entitlements_xml(const uint8_t *image, size_t image_size,
                                      size_t *xml_size, bool *is_dylib);
int zerovm_signed_canary(void);
bool zerovm_probe_qemu(const char *path, char *error, size_t capacity);
// Starts the TCTI core once and returns the caller-owned console socket.
// System boots also return a caller-owned power channel when requested.
int zerovm_start_alpine(const char *library_path, const char *kernel_path,
                       const char *initramfs_path, const char *disk_options,
                       bool system_disk, bool network, int *power_control_fd,
                       char *error, size_t capacity);

#endif
