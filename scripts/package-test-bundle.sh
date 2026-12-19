#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ $# != 1 || "$1" != *.ipa ]]; then
    printf 'Usage: %s /path/to/ZeroVM-tcti.ipa\n' "$0" >&2
    exit 2
fi
IPA=$1
GUEST="$ROOT/dist/guest"
OUT="$ROOT/dist/test"
STAGING="$ROOT/.build/test-package"
[[ -s "$IPA" ]] || { printf 'error: IPA is missing\n' >&2; exit 1; }
[[ -s "$GUEST/Image" && -s "$GUEST/initramfs" ]] ||
    { printf 'error: run scripts/prepare-guest.sh first\n' >&2; exit 1; }

rm -rf "$STAGING"
mkdir -p "$STAGING/Guest" "$OUT"
cp "$IPA" "$STAGING/ZeroVM-M1-tcti.ipa"
cp "$GUEST/Image" "$GUEST/initramfs" "$STAGING/Guest/"
cp "$ROOT/Documentation/TESTING-M1.md" "$STAGING/TESTING-M1.md"
printf 'ZeroVM M1 TCTI test\nSource revision: %s\n' \
    "$(git -C "$ROOT" rev-parse HEAD)" > "$STAGING/VERSION.txt"
(
    cd "$STAGING"
    shasum -a 256 ZeroVM-M1-tcti.ipa Guest/Image Guest/initramfs > SHA256SUMS
    shasum -a 256 -c SHA256SUMS
    zip -qry "$OUT/ZeroVM-M1-test.zip" .
)
printf 'Test bundle: %s\n' "$OUT/ZeroVM-M1-test.zip"
