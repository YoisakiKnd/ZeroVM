#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BUILD="$ROOT/.build/host-runtime-tests"
mkdir -p "$BUILD"

clang -fPIC -dynamiclib -Wall -Wextra -Werror \
    "$ROOT/Tests/CBridgeTests/fake_qemu.c" -o "$BUILD/fake_qemu.dylib"
clang -fblocks -Wall -Wextra -Werror \
    -I"$ROOT/Sources/CBridge" \
    "$ROOT/Tests/CBridgeTests/qemu_runtime_harness.c" \
    "$ROOT/Sources/CBridge/qemu_runtime.c" -o "$BUILD/qemu_runtime_harness"

"$BUILD/qemu_runtime_harness" "$BUILD/fake_qemu.dylib" normal "$BUILD/normal.log"
"$BUILD/qemu_runtime_harness" "$BUILD/fake_qemu.dylib" fatal "$BUILD/fatal.log"
grep -q "fake fatal initialization error" "$BUILD/fatal.log"
