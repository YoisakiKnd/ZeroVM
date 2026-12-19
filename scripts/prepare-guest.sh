#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK="$ROOT/.build/guest"
OUT="$ROOT/dist/guest"
LOCK="$ROOT/scripts/guest.lock"

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

digest() {
    shasum -a 256 "$1" | awk '{print $1}'
}

IFS='|' read -r _ version filename checksum url < <(
    awk -F'|' '$1 == "alpine-standard" {print; exit}' "$LOCK"
)
[[ -n "${version:-}" && -n "${filename:-}" && -n "${checksum:-}" && -n "${url:-}" ]] ||
    fail "Missing Alpine guest lock row"
[[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || fail "Invalid guest SHA-256"
[[ "$url" == https://* ]] || fail "Guest download requires HTTPS"
command -v bsdtar >/dev/null || fail "bsdtar is required to extract the Alpine ISO"

mkdir -p "$WORK" "$OUT"
archive="$WORK/$filename"
if [[ ! -f "$archive" || "$(digest "$archive")" != "$checksum" ]]; then
    temporary=$(mktemp "$WORK/$filename.XXXXXX")
    if ! curl --fail --show-error --silent --location --retry 3 \
        --proto '=https' --proto-redir '=https' -o "$temporary" "$url" ||
        [[ "$(digest "$temporary")" != "$checksum" ]]; then
        rm -f "$temporary"
        fail "Alpine guest download or SHA-256 verification failed"
    fi
    mv -f "$temporary" "$archive"
fi

extract="$WORK/extracted"
rm -rf "$extract"
mkdir -p "$extract"
bsdtar -xf "$archive" -C "$extract" boot/vmlinuz-lts boot/initramfs-lts
[[ -s "$extract/boot/vmlinuz-lts" && -s "$extract/boot/initramfs-lts" ]] ||
    fail "The locked Alpine ISO does not contain the expected ARM64 boot files"

cp "$extract/boot/vmlinuz-lts" "$OUT/Image"
cp "$extract/boot/initramfs-lts" "$OUT/initramfs"
(
    cd "$OUT"
    shasum -a 256 Image initramfs > SHA256SUMS
)
printf 'Alpine Standard %s aarch64\nSource: %s\nISO SHA-256: %s\n' \
    "$version" "$url" "$checksum" > "$OUT/SOURCE.txt"
printf 'Guest ready: %s\n' "$OUT"
