#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK="$ROOT/.build/ios-arm64"
DOWNLOADS="$WORK/downloads"
SYSROOT="$ROOT/sysroot-ios-arm64"
DIST="$ROOT/dist"
MIN_IOS=16.0

fail() {
    echo "error: $*" >&2
    exit 1
}

check_meson_version() {
    python3 - "$1" <<'PY'
import re
import sys

version = re.match(r"^(\d+)\.(\d+)\.(\d+)", sys.argv[1])
if version is None or tuple(map(int, version.groups())) < (1, 6, 0):
    raise SystemExit(f"Meson >= 1.6.0 is required, found {sys.argv[1]}")
PY
}

require_meson() {
    command -v meson >/dev/null || fail "Meson >= 1.6.0 is required"
    check_meson_version "$(meson --version)"
}

digest() {
    shasum -a 256 "$1" | awk '{print $1}'
}

download_source() {
    local name="$1"
    local version license filename checksum url archive temporary
    IFS='|' read -r _ version license filename checksum url < <(
        awk -F'|' -v name="$name" '$1 == name {print; exit}' "$ROOT/scripts/sources.lock"
    ) || fail "No locked source for $name"
    mkdir -p "$DOWNLOADS"
    archive="$DOWNLOADS/$filename"
    if [[ -f "$archive" && "$(digest "$archive")" == "$checksum" ]]; then
        printf '%s\n' "$archive"
        return
    fi

    temporary=$(mktemp "$DOWNLOADS/$filename.XXXXXX")
    if ! curl --fail --show-error --silent --location --retry 3 \
        --proto '=https' --proto-redir '=https' -o "$temporary" "$url" ||
        [[ "$(digest "$temporary")" != "$checksum" ]]; then
        rm -f "$temporary"
        fail "$name download or SHA-256 verification failed"
    fi
    mv -f "$temporary" "$archive"
    printf '%s\n' "$archive"
}

extract_source() {
    local name="$1" destination="$2" archive
    archive=$(download_source "$name") || fail "Cannot obtain $name"
    rm -rf "$destination"
    mkdir -p "$destination"
    tar -xf "$archive" --strip-components=1 -C "$destination"
}

write_cross_properties() {
    cat <<'EOF'
[properties]
needs_exe_wrapper = true
has_function_pipe2 = false
has_function_dup3 = false
EOF
}

prepare_ios_tools() {
    require_meson
    [[ "$(uname -s)" == Darwin ]] || fail "The iOS compiler runs on a macOS runner"
    SDK=$(xcrun --sdk iphoneos --show-sdk-path) || fail "The iphoneos SDK is required on the runner"
    CLANG=$(xcrun --sdk iphoneos --find clang)
    CLANGXX=$(xcrun --sdk iphoneos --find clang++)
    AR=$(xcrun --sdk iphoneos --find ar)
    NM=$(xcrun --sdk iphoneos --find nm)
    STRIP=$(xcrun --sdk iphoneos --find strip)
    RANLIB=$(xcrun --sdk iphoneos --find ranlib)
    PKGCONF=$(command -v pkg-config) || fail "pkg-config is required"
    HOST_CLANG=$(xcrun --sdk macosx --find clang)
    HOST_SDK=$(xcrun --sdk macosx --show-sdk-path)
    TARGET="arm64-apple-ios$MIN_IOS"
    TOOL_DIR="$WORK/tools"
    HOST_CC="$TOOL_DIR/host-cc"
    mkdir -p "$TOOL_DIR" "$SYSROOT"

    # Compiler driver wrappers also keep configure's space-splitting out of SDK paths.
    for name in cc cxx; do
        compiler="$CLANG"
        [[ "$name" != cxx ]] || compiler="$CLANGXX"
        printf '#!/usr/bin/env bash\nexec %q -target %q -isysroot %q "$@"\n' \
            "$compiler" "$TARGET" "$SDK" > "$TOOL_DIR/$name"
    done
    printf '#!/usr/bin/env bash\nexec %q -isysroot %q "$@"\n' \
        "$HOST_CLANG" "$HOST_SDK" > "$HOST_CC"

    printf '#!/usr/bin/env bash\nunset PKG_CONFIG_PATH PKG_CONFIG_SYSROOT_DIR\nexport PKG_CONFIG_LIBDIR=%q\nexec %q --static "$@"\n' \
        "$SYSROOT/lib/pkgconfig:$SYSROOT/share/pkgconfig" "$PKGCONF" > "$TOOL_DIR/pkg-config"
    chmod +x "$TOOL_DIR/cc" "$TOOL_DIR/cxx" "$HOST_CC" "$TOOL_DIR/pkg-config"

    CROSS="$WORK/iphoneos-arm64.ini"
    python3 - "$TOOL_DIR" "$AR" "$STRIP" "$RANLIB" > "$CROSS" <<'PY'
import pathlib
import sys

tools = pathlib.Path(sys.argv[1])
binaries = {
    "c": str(tools / "cc"),
    "cpp": str(tools / "cxx"),
    "objc": str(tools / "cc"),
    "ar": sys.argv[2],
    "strip": sys.argv[3],
    "ranlib": sys.argv[4],
    "pkg-config": str(tools / "pkg-config"),
}
print("[binaries]")
for key, value in binaries.items():
    print(f"{key} = {value!r}")
print()
PY
    write_cross_properties >> "$CROSS"
    cat >> "$CROSS" <<'EOF'

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF
}

audit_ios_dylib() {
    local file="$1" report="$2"
    local dependency
    [[ "$(xcrun lipo -archs "$file")" == arm64 ]] || fail "Expected a thin arm64 Mach-O"
    xcrun vtool -show-build "$file" >> "$report"
    awk '$1 == "platform" && $2 == "IOS" { ios = 1 }
         $1 == "minos" && $2 ~ /^16\.0(\.0)?$/ { min = 1 }
         END { exit !(ios && min) }' "$report" || fail "Expected an iOS 16.0 device binary"
    xcrun otool -L "$file" | tee -a "$report"

    # The first otool entry is LC_ID_DYLIB. All other load commands must resolve
    # to the iOS SDK, with specific system libraries and frameworks allowed.
    while IFS= read -r dependency; do
        case "$dependency" in
            /usr/lib/libSystem.B.dylib|/usr/lib/libc++.1.dylib|/usr/lib/libobjc.A.dylib|\
            /usr/lib/libresolv.9.dylib|/usr/lib/libiconv.2.dylib|/usr/lib/libz.1.dylib|\
            /System/Library/Frameworks/CoreFoundation.framework/CoreFoundation|\
            /System/Library/Frameworks/Foundation.framework/Foundation|\
            /System/Library/Frameworks/IOKit.framework/IOKit|\
            /System/Library/Frameworks/Security.framework/Security)
                ;;
            *) fail "Unexpected QEMU dynamic dependency: $dependency" ;;
        esac
    done < <(awk 'NR > 2 {print $1}' < <(xcrun otool -L "$file"))
}
