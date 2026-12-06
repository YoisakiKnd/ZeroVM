#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later

export PATH=/sbin:/usr/sbin:/bin:/usr/bin HOME=/root TERM=dumb
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
hostname zerovm
case " $(cat /proc/cmdline) " in
    *" zerovm.data=1 "*)
        mkdir -p /mnt/data
        if ! modprobe virtio_blk || ! modprobe ext4 ||
            ! mount -t ext4 /dev/vda /mnt/data; then
            printf '\nZeroVM: persistent disk mount failed.\n'
            poweroff -f
            while :; do sleep 1; done
        fi
        export HOME=/mnt/data
        printf '\nZeroVM: persistent data disk mounted at /mnt/data.\n'
        ;;
esac
cd "$HOME" || exit 1

printf '\nZeroVM Alpine shell is ready on ttyAMA0.\n'
setsid -c /bin/sh -i </dev/ttyAMA0 >/dev/ttyAMA0 2>&1
if [ "$HOME" = /mnt/data ]; then
    cd /
    sync
    until umount /mnt/data; do
        printf 'ZeroVM: waiting to unmount the data disk.\n'
        sleep 1
    done
fi
poweroff -f
while :; do sleep 1; done
