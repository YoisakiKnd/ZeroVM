#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/ios-build-common.sh"

"$ROOT/scripts/check-licenses.sh"
prepare_ios_tools

sources="$WORK/deps-src"
build="$WORK/deps-build"
rm -rf "$build" "$SYSROOT"
mkdir -p "$build" "$SYSROOT"
export PKG_CONFIG="$TOOL_DIR/pkg-config"

meson_setup() {
    local name="$1"
    shift
    meson setup "$build/$name" "$sources/$name" \
        --cross-file "$CROSS" --wrap-mode=nodownload \
        --prefix "$SYSROOT" --libdir lib --buildtype release \
        --default-library static -Db_staticpic=true "$@"
}

meson_install() {
    local name="$1"
    shift
    if (( $# > 0 )); then
        ninja -C "$build/$name" "$@"
    else
        meson compile -C "$build/$name"
    fi
    meson install -C "$build/$name" --no-rebuild
}

extract_source libucontext "$sources/libucontext"
meson_setup libucontext -Dfreestanding=true
meson_install libucontext libucontext.a

# libffi uses its upstream autotools build. The same compiler wrapper sets
# the SDK and target as the Meson cross file.
extract_source libffi "$sources/libffi"
mkdir -p "$build/libffi"
(
    cd "$build/libffi"
    CC="$TOOL_DIR/cc" CXX="$TOOL_DIR/cxx" AR="$AR" RANLIB="$RANLIB" \
        CFLAGS="-O2 -fPIC" "$sources/libffi/configure" \
        --build="$("$sources/libffi/config.guess")" --host=aarch64-apple-darwin \
        --prefix="$SYSROOT" --libdir="$SYSROOT/lib" \
        --enable-static --disable-shared --disable-docs --disable-multi-os-directory
    make -j "$(getconf _NPROCESSORS_ONLN)"
    make install
)

extract_source glib "$sources/glib"
extract_source pcre2 "$sources/glib/subprojects/pcre2-10.44"
unzip -oq "$(download_source pcre2-meson)" -d "$sources/glib/subprojects"
extract_source proxy-libintl "$sources/glib/subprojects/proxy-libintl"
meson_setup glib -Dpcre2:jit=disabled -Dtests=false -Ddtrace=disabled \
    -Dintrospection=disabled -Dlibmount=disabled -Dselinux=disabled \
    -Dsysprof=disabled -Dnls=disabled -Dman-pages=disabled -Ddocumentation=false
meson_install glib

extract_source pixman "$sources/pixman"
meson_setup pixman -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled
meson_install pixman pixman/libpixman-1.a

extract_source slirp "$sources/slirp"
meson_setup slirp
meson_install slirp libslirp.a

"$PKG_CONFIG" --atleast-version=4.9.2 slirp || fail "libslirp must be >= 4.9.2"
"$PKG_CONFIG" --exists glib-2.0 pixman-1 libffi libucontext slirp

for name in ucontext ffi glib-2.0 pixman-1 slirp; do
    archive="$SYSROOT/lib/lib$name.a"
    [[ -f "$archive" ]] || fail "Missing installed archive $archive"
    [[ "$(xcrun lipo -archs "$archive")" == arm64 ]] || fail "$archive is not arm64"
done
if [[ -n "$(find "$SYSROOT" \( -name '*.dylib' -o -name '*.so' \) -print -quit)" ]]; then
    fail "Only static third-party libraries are allowed in the iOS sysroot"
fi
