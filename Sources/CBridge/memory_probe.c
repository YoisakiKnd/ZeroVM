// SPDX-License-Identifier: GPL-2.0-or-later

#include "ZeroVMBridge.h"

#include <TargetConditionals.h>
#include <mach/mach.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif

uint64_t zerovm_available_memory(void)
{
#if TARGET_OS_IOS
    return os_proc_available_memory();
#else
    return 0;
#endif
}

int zerovm_physical_footprint(uint64_t *bytes)
{
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO,
                                     (task_info_t)&info, &count);
    if (result != KERN_SUCCESS) {
        return result;
    }
    if (count < TASK_VM_INFO_REV1_COUNT) {
        return KERN_NOT_SUPPORTED;
    }
    *bytes = info.phys_footprint;
    return KERN_SUCCESS;
}
