#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later

export PATH=/sbin:/usr/sbin:/bin:/usr/bin HOME=/root TERM=dumb
cd "$HOME" || exit 1

printf '\nZeroVM: persistent system root is mounted.\n'
if [ "${1:-}" = network ]; then
    ip link set lo up
    if ip link set eth0 up &&
        udhcpc -i eth0 -n -t 3 -T 2 -p /run/zerovm-udhcpc.pid </dev/null &&
        ip -4 address show dev eth0 | grep -q 'inet '; then
        printf 'ZeroVM: IPv4 DHCP lease configured.\n'
    else
        printf 'ZeroVM: IPv4 DHCP setup failed on eth0.\n'
    fi
fi
printf '\nZeroVM Alpine shell is ready on ttyAMA0.\n'
setsid -c /bin/sh -i </dev/ttyAMA0 >/dev/ttyAMA0 2>&1

cd /
if [ -s /run/zerovm-udhcpc.pid ]; then
    kill "$(cat /run/zerovm-udhcpc.pid)" 2>/dev/null
fi
sync
until mount -o remount,ro /; do
    printf 'ZeroVM: waiting to remount the system disk read-only.\n'
    sleep 1
done
printf 'ZeroVM: system disk remounted read-only.\n'
poweroff -f
while :; do sleep 1; done
