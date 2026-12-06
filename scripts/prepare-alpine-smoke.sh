#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cache="$root/.build/alpine-smoke"
variant=AlpineSmoke
disk_kind=
initramfs=initramfs.cpio.gz
case "${1:-}" in
    --persistent) variant=AlpinePersistent; disk_kind=data; disk_size=256M; shift ;;
    --system | --system-network)
        variant=AlpineSystem
        disk_kind=system
        disk_size=512M
        if [[ "$1" == --system-network ]]; then
            initramfs=initramfs-network.cpio.gz
        fi
        shift
        ;;
esac
if (( $# > 1 )) || [[ "${1:-}" == -* ]]; then
    echo "Usage: $0 [--persistent | --system | --system-network] [destination]" >&2
    exit 2
fi
destination="${1:-$root/dist/$variant}"
version=3.23.8
release=https://dl-cdn.alpinelinux.org/alpine/v3.23/releases/aarch64
minirootfs="alpine-minirootfs-$version-aarch64.tar.gz"
mkdir -p "$cache" "$destination"
work=$(mktemp -d "$cache/build.XXXXXX")
trap 'rm -rf "$work"' EXIT

fetch() {
    local name="$1" url="$2" expected="$3"
    local archive="$cache/$name"
    if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" != "$expected" ]]; then
        curl --fail --silent --show-error --location --retry 3 \
            --proto '=https' --proto-redir '=https' -o "$work/$name" "$url"
        echo "$expected  $work/$name" | shasum -a 256 -c -
        mv "$work/$name" "$archive"
    fi
}

fetch "$minirootfs" "$release/$minirootfs" 3f1bd6811370264cc363bb991ff15ac67621b239ea6e25ff2eb22af3d0641473
fetch "vmlinuz-virt-$version" "$release/netboot-$version/vmlinuz-virt" 4ac63d06e6cf5820905ffa7741292cfbe90fb0cf1edba4c42e871f6daf699437

mkdir "$work/root"
tar -xzf "$cache/$minirootfs" --no-same-owner -C "$work/root"
if [[ -n "$disk_kind" ]]; then
    module_image="modloop-virt-$version"
    fetch "$module_image" "$release/netboot-$version/modloop-virt" d41a3c90afb392b538ddb76eadbb26b168bd0c7400d5ff05b7c5e042d0ecd954
    kernel_modules=modules/6.18.60-0-virt
    module_files=(
        kernel/drivers/block/virtio_blk.ko
        kernel/fs/ext4/ext4.ko
        kernel/fs/jbd2/jbd2.ko
        kernel/fs/mbcache.ko
        kernel/lib/crc/crc16.ko
    )
    if [[ "$initramfs" == initramfs-network.cpio.gz ]]; then
        module_files+=(
            kernel/drivers/net/virtio_net.ko
            kernel/drivers/net/net_failover.ko
            kernel/net/core/failover.ko
            kernel/net/packet/af_packet.ko
        )
    fi
    extracted=("$kernel_modules/modules.dep")
    for module in "${module_files[@]}"; do
        extracted+=("$kernel_modules/$module")
    done
    "${UNSQUASHFS:-unsquashfs}" -no-progress -d "$work/module-image" \
        "$cache/$module_image" "${extracted[@]}"
    for module in "${module_files[@]}"; do
        test -s "$work/module-image/$kernel_modules/$module"
    done
    mv "$work/module-image/modules" "$work/root/lib/modules"

    disk="$destination/alpine-$disk_kind.qcow2"
    if [[ ! -e "$disk" ]]; then
        truncate -s "$disk_size" "$work/disk.raw"
        "${MKE2FS:-mke2fs}" -q -F -t ext4 -L "zerovm-$disk_kind" \
            -E lazy_itable_init=0,lazy_journal_init=0 "$work/disk.raw"
        "${QEMU_IMG:-qemu-img}" convert -f raw -O qcow2 "$work/disk.raw" "$work/disk.qcow2"
        "${QEMU_IMG:-qemu-img}" check -f qcow2 "$work/disk.qcow2"
        mv -n "$work/disk.qcow2" "$disk"
    fi
fi

if [[ "$variant" == AlpineSystem ]]; then
    install -d "$work/root/usr/local/sbin"
    install -m 0755 "$root/scripts/alpine-system-init.sh" "$work/root/usr/local/sbin/zerovm-system-init"
fi
install -m 0755 "$root/scripts/alpine-smoke-init.sh" "$work/root/init"
COPYFILE_DISABLE=1 bsdtar --format=newc --uid 0 --gid 0 -czf "$work/$initramfs" -C "$work/root" .

# Alpine arm64 vmlinuz is an EFI zboot container. QEMU's -kernel accepts the raw ARM64 Image.
python3 - "$cache/vmlinuz-virt-$version" "$work/Image" <<'PY'
import gzip
import struct
import sys
from pathlib import Path

wrapped = Path(sys.argv[1]).read_bytes()
if wrapped[:8] != b"MZ\0\0zimg" or wrapped[24:28] != b"gzip":
    raise SystemExit("Unexpected Alpine EFI zboot format")
offset, size = struct.unpack_from("<II", wrapped, 8)
if offset > len(wrapped) or size > len(wrapped) - offset:
    raise SystemExit("Alpine zboot payload is truncated")
image = gzip.decompress(wrapped[offset:offset + size])
if image[56:60] != b"ARM\x64":
    raise SystemExit("Alpine payload is not an ARM64 Linux Image")
Path(sys.argv[2]).write_bytes(image)
PY

mv "$work/Image" "$work/$initramfs" "$destination/"
echo "Alpine $version ARM64 boot files prepared in $destination"
