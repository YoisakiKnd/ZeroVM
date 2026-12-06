#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later

export PATH=/sbin:/usr/sbin:/bin:/usr/bin HOME=/root TERM=dumb
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
hostname zerovm
cd "$HOME" || exit 1

printf '\nZeroVM Alpine shell is ready on ttyAMA0.\n'
setsid -c /bin/sh -i </dev/ttyAMA0 >/dev/ttyAMA0 2>&1
poweroff -f
while :; do sleep 1; done
