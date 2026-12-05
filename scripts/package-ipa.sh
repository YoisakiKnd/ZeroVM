#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/ios-build-common.sh"

if [[ $# != 2 ]]; then
    fail "Usage: $0 /path/to/ZeroVM.app jit|tcti"
fi
source_app="$1"
flavor="$2"
case "$flavor" in
    jit|tcti) ;;
    *) fail "Unsupported QEMU flavor: $flavor" ;;
esac

"$ROOT/scripts/check-licenses.sh"
core="$DIST/core/$flavor"
library="$core/libqemu-aarch64-softmmu.dylib"
[[ -f "$library" && -f "$core/flavor.txt" ]] || fail "Missing core for $flavor"
[[ "$(cat "$core/flavor.txt")" == "$flavor" ]] || fail "Core and IPA flavors differ"
[[ -d "$source_app" && -f "$source_app/Info.plist" ]] || fail "The compiled ZeroVM.app is missing"

staging=$(mktemp -d "${TMPDIR:-/tmp}/zerovm-ipa.XXXXXX")
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/Payload"
app="$staging/Payload/ZeroVM.app"
ditto "$source_app" "$app"

plist="$app/Info.plist"
executable=$(plutil -extract CFBundleExecutable raw -o - "$plist")
identifier=$(plutil -extract CFBundleIdentifier raw -o - "$plist")
[[ "$executable" == ZeroVM && -x "$app/$executable" ]] || fail "Invalid main executable"
[[ "$(xcrun lipo -archs "$app/$executable")" == arm64 ]] || fail "App must be thin arm64"
[[ "$(plutil -extract MinimumOSVersion raw -o - "$plist")" == "$MIN_IOS" ]] ||
    fail "App must deploy to iOS $MIN_IOS"
if [[ -n "$(find "$app" \( -name '*.appex' -o -name '*.app' ! -path "$app" \) -print -quit)" ]]; then
    fail "An IPA must contain only the ZeroVM app"
fi
if [[ -e "$app/embedded.mobileprovision" ]]; then
    fail "An unsigned app product is required before placeholder signing"
fi
plutil -insert ZeroVMCoreFlavor -string "$flavor" "$plist"

framework="$app/Frameworks/ZeroVMQEMU.framework"
mkdir -p "$framework"
cp "$library" "$framework/ZeroVMQEMU"
xcrun install_name_tool -id '@rpath/ZeroVMQEMU.framework/ZeroVMQEMU' "$framework/ZeroVMQEMU"
python3 - "$framework/Info.plist" "$identifier" "$MIN_IOS" <<'PY'
import plistlib
import sys

path, app_id, min_os = sys.argv[1:]
with open(path, "wb") as stream:
    plistlib.dump({
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": "ZeroVMQEMU",
        "CFBundleIdentifier": f"{app_id}.qemu",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "ZeroVMQEMU",
        "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": "10.0.12",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundleVersion": "1",
        "MinimumOSVersion": min_os,
    }, stream)
PY

ditto "$core/Notices" "$app/Notices"
audit="$staging/core-audit.txt"
: > "$audit"
audit_ios_dylib "$framework/ZeroVMQEMU" "$audit"

codesign --force --sign - --timestamp=none "$framework"
entitlements="$ROOT/Resources/ZeroVM.entitlements"
codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$app"
codesign --verify --deep --strict --verbose=2 "$app"

codesign --display --xml --entitlements - "$app/$executable" > "$staging/signed-entitlements.plist"
python3 - "$entitlements" "$staging/signed-entitlements.plist" <<'PY'
import pathlib
import plistlib
import sys

expected = {
    "get-task-allow": True,
    "com.apple.developer.kernel.increased-memory-limit": True,
}
for path in sys.argv[1:]:
    actual = plistlib.loads(pathlib.Path(path).read_bytes())
    if actual.keys() != expected.keys() or not all(value is True for value in actual.values()):
        raise SystemExit(f"{path}: signing entitlements differ from the required minimal set")
PY

package_dir="$DIST/ipa/$flavor"
mkdir -p "$package_dir"
ipa="ZeroVM-$flavor.ipa"
(
    cd "$staging"
    zip -qry "$ipa" Payload
    unzip -tq "$ipa"
)
mv -f "$staging/$ipa" "$package_dir/$ipa"
(
    cd "$package_dir"
    shasum -a 256 "$ipa" > "$ipa.sha256"
)
echo "Packaged $package_dir/$ipa"
