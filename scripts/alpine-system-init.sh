#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later

export PATH=/sbin:/usr/sbin:/bin:/usr/bin HOME=/root TERM=dumb
cd "$HOME" || exit 1

printf '\nZeroVM: persistent system root is mounted.\n'
printf '\nZeroVM Alpine shell is ready on ttyAMA0.\n'
setsid -c /bin/sh -i </dev/ttyAMA0 >/dev/ttyAMA0 2>&1

cd /
sync
until mount -o remount,ro /; do
    printf 'ZeroVM: waiting to remount the system disk read-only.\n'
    sleep 1
done
printf 'ZeroVM: system disk remounted read-only.\n'
poweroff -f
while :; do sleep 1; done
