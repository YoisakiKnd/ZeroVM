#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/ios-build-common.sh"

if [[ $# != 2 || "$1" != --flavor ]]; then
    fail "Usage: $0 --flavor jit|tcti"
fi
flavor="$2"
jobs=$(getconf _NPROCESSORS_ONLN)
case "$flavor" in
    jit) flavor_flags=(--disable-tcg-threaded-interpreter) ;;
    tcti)
        # Generated interpreter sources can exceed 100 MiB per translation unit.
        jobs=2
        flavor_flags=(
            --enable-tcg-threaded-interpreter
            --extra-ldflags=-Wl,-no_deduplicate
            --extra-ldflags=-Wl,-random_uuid
            --extra-ldflags=-Wl,-no_compact_unwind
        )
        ;;
    *) fail "Unsupported QEMU flavor: $flavor" ;;
esac

"$ROOT/scripts/check-licenses.sh"
prepare_ios_tools
python_meson=$(python3 -m mesonbuild.mesonmain --version) ||
    fail "Install Meson >= 1.6.0 in the Python environment used by QEMU"
check_meson_version "$python_meson"
"$TOOL_DIR/pkg-config" --exists glib-2.0 pixman-1 libffi libucontext slirp ||
    fail "Run scripts/build-deps-ios.sh on this runner before building QEMU"
"$TOOL_DIR/pkg-config" --atleast-version=4.9.2 slirp || fail "libslirp must be >= 4.9.2"

source_dir="$WORK/qemu-$flavor-src"
build_dir="$WORK/qemu-$flavor-build"
output_dir="$DIST/core/$flavor"
extract_source qemu "$source_dir"
extract_source libfdt "$source_dir/subprojects/dtc"
cp "$ROOT/patches/aarch64-virt-minimal.mak" \
    "$source_dir/configs/devices/aarch64-softmmu/zerovm.mak"
# This QEMU release loads a platform machine file after its generated cross file.
write_cross_properties > "$source_dir/configs/meson/darwin.txt"
"$ROOT/scripts/check-licenses.sh" --archives "$DOWNLOADS"

rm -rf "$build_dir" "$output_dir"
mkdir -p "$build_dir" "$output_dir"
(
    cd "$build_dir"
    export CC="$TOOL_DIR/cc" CXX="$TOOL_DIR/cxx"
    export AR NM RANLIB STRIP PKG_CONFIG="$TOOL_DIR/pkg-config"
    export PKG_CONFIG_LIBDIR="$SYSROOT/lib/pkgconfig:$SYSROOT/share/pkgconfig"
    unset PKG_CONFIG_PATH PKG_CONFIG_SYSROOT_DIR

    "$source_dir/configure" \
        --cross-prefix= --host-cc="$HOST_CC" --objcc="$TOOL_DIR/cc" --cpu=aarch64 \
        --python="$(command -v python3)" \
        --target-list=aarch64-softmmu --with-devices-aarch64=zerovm \
        --without-default-features --without-default-devices --disable-download \
        --enable-shared-lib --enable-tcg --enable-fdt=internal \
        --enable-ucontext --with-coroutine=libucontext \
        --enable-pixman --enable-slirp --enable-virtfs \
        --audio-drv-list= --disable-coreaudio --disable-opengl --disable-cocoa \
        --disable-sdl --disable-gtk --disable-spice --disable-spice-protocol \
        --disable-usb-redir --disable-tpm --disable-tools --disable-guest-agent \
        --disable-plugins --disable-modules --disable-slirp-smbd --disable-hvf \
        --disable-docs --disable-debug-info --disable-rust --disable-containers \
        --extra-ldflags=-Wl,-headerpad_max_install_names \
        --extra-ldflags=-Wl,-dead_strip_dylibs \
        "${flavor_flags[@]}"
    check_meson_version "$("$PWD/pyvenv/bin/meson" --version)"

    for macro in CONFIG_SHARED_LIBRARY_BUILD CONFIG_PTHREAD_FCHDIR_NP; do
        grep -Eq "^#define[[:space:]]+$macro([[:space:]]+1)?$" config-host.h ||
            fail "$macro was not detected"
    done
    for device in ARM_VIRT PL011 ARM_GIC VIRTIO_PCI VIRTIO_BLK VIRTIO_NET VIRTIO_RNG VIRTIO_9P; do
        grep -qx "CONFIG_$device=y" aarch64-softmmu-config-devices.mak ||
            fail "Kconfig did not enable $device"
    done
    if grep -Eq '^CONFIG_(USB|TPM|VGA|SPICE)(_|=)' aarch64-softmmu-config-devices.mak; then
        fail "Unexpected peripheral in minimal target Kconfig"
    fi
    if [[ "$flavor" == tcti ]]; then
        grep -Eq '^#define[[:space:]]+CONFIG_TCG_THREADED_INTERPRETER([[:space:]]+1)?$' config-host.h ||
            fail "Threaded TCG interpreter was not enabled"
    fi

    ninja -j "$jobs" libqemu-aarch64-softmmu.dylib
)

library="$output_dir/libqemu-aarch64-softmmu.dylib"
cp "$build_dir/libqemu-aarch64-softmmu.dylib" "$library"
report="$output_dir/audit.txt"
printf 'QEMU flavor: %s\niOS deployment target: %s\n' "$flavor" "$MIN_IOS" > "$report"
audit_ios_dylib "$library" "$report"
xcrun nm -gUj "$library" > "$build_dir/exports.txt"
for symbol in qemu_init qemu_main_loop qemu_cleanup; do
    grep -qx "_$symbol" "$build_dir/exports.txt" || fail "Missing QEMU symbol $symbol"
    printf 'Export: %s\n' "$symbol" >> "$report"
done
if [[ "$flavor" == tcti ]]; then
    grep -qx "_bql_unlock" "$build_dir/exports.txt" || fail "Missing embedding shutdown symbol bql_unlock"
    printf 'Export: bql_unlock\n' >> "$report"
fi
printf '%s\n' "$flavor" > "$output_dir/flavor.txt"
echo "Built $library"

notices="$output_dir/Notices"
deps="$WORK/deps-src"
mkdir -p "$notices"
cp "$ROOT/LICENSE" "$notices/ZeroVM-GPL-2.0.txt"
cp "$ROOT/scripts/sources.lock" "$notices/sources.lock"
cp "$source_dir/COPYING" "$notices/QEMU-COPYING.txt"
cp "$source_dir/COPYING.LIB" "$notices/QEMU-COPYING.LIB.txt"
cp "$source_dir/subprojects/dtc/BSD-2-Clause" "$notices/libfdt-BSD-2-Clause.txt"
cp "$deps/libucontext/LICENSE" "$notices/libucontext-LICENSE.txt"
cp "$deps/libffi/LICENSE" "$notices/libffi-LICENSE.txt"
cp "$deps/glib/COPYING" "$notices/GLib-COPYING.txt"
cp "$deps/glib/subprojects/gvdb/COPYING" "$notices/GVDB-COPYING.txt"
cp "$deps/glib/subprojects/pcre2-10.44/LICENCE" "$notices/PCRE2-LICENCE.txt"
cp "$deps/glib/subprojects/pcre2-10.44/LICENSE.build" "$notices/PCRE2-Meson-LICENSE.txt"
cp "$deps/glib/subprojects/proxy-libintl/COPYING" "$notices/proxy-libintl-COPYING.txt"
cp "$deps/pixman/COPYING" "$notices/Pixman-COPYING.txt"
cp "$deps/slirp/COPYRIGHT" "$notices/libslirp-COPYRIGHT.txt"
cp "$deps/slirp/LICENSE" "$notices/libslirp-LICENSE.txt"
