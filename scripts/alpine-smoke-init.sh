#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later

export PATH=/sbin:/usr/sbin:/bin:/usr/bin HOME=/root TERM=dumb
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
hostname zerovm

start_system() {
    local volume=/mnt/system newroot=/newroot
    local seed="$volume/.rootfs-staging" rootfs="$volume/rootfs"
    mkdir -p "$volume" "$newroot" &&
        modprobe virtio_blk && modprobe ext4 &&
        mount -t ext4 /dev/vda "$volume" || return 1

    if [ ! -e "$rootfs" ]; then
        printf '\nZeroVM: installing Alpine on the system disk.\n'
        # An interrupted first boot can only leave the unpublished staging directory.
        rm -rf "$seed" &&
            mkdir "$seed" &&
            cp -a /bin /etc /home /lib /media /opt /root /sbin /srv /usr /var "$seed" &&
            mkdir "$seed/dev" "$seed/mnt" "$seed/proc" "$seed/run" "$seed/sys" "$seed/tmp" &&
            chmod 1777 "$seed/tmp" &&
            sync && mv "$seed" "$rootfs" && sync || return 1
    fi

    test -x "$rootfs/usr/local/sbin/zerovm-system-init" &&
        mount --bind "$rootfs" "$newroot" &&
        mount --move /proc "$newroot/proc" &&
        mount --move /sys "$newroot/sys" &&
        mount --move /dev "$newroot/dev" || return 1
    exec /bin/busybox switch_root "$newroot" /usr/local/sbin/zerovm-system-init
}

case " $(cat /proc/cmdline) " in
    *" zerovm.root=1 "*)
        start_system
        printf '\nZeroVM: persistent system root could not be started.\n'
        poweroff -f
        while :; do sleep 1; done
        ;;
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
