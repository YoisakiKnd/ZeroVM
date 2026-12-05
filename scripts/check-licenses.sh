#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$root" "$@" <<'PY'
import hashlib
import pathlib
import re
import sys
import urllib.parse


def require(condition, message):
    if not condition:
        raise SystemExit(f"License gate: {message}")


root = pathlib.Path(sys.argv[1])
args = sys.argv[2:]
require(not args or len(args) == 2 and args[0] == "--archives",
        "usage: check-licenses.sh [--archives DIR]")
archive_dir = pathlib.Path(args[1]) if args else None

approved = {
    "libucontext": "LicenseRef-libucontext",
    "libffi": "MIT",
    "glib": "LGPL-2.1-or-later",
    "pcre2": "BSD-3-Clause",
    "pcre2-meson": "MIT",
    "proxy-libintl": "LGPL-2.0-or-later",
    "pixman": "MIT",
    "slirp": "BSD-3-Clause",
    "libfdt": "BSD-2-Clause",
    "qemu": "GPL-2.0-only",
}
versions = {}
filenames = set()
for line in (root / "scripts/sources.lock").read_text().splitlines():
    if not line or line.startswith("#"):
        continue
    fields = line.split("|")
    require(len(fields) == 6, f"malformed lock row: {line}")
    name, version, license_id, filename, checksum, url = fields
    require(name in approved and approved[name] == license_id, f"{name}: unapproved license {license_id}")
    require(name not in versions, f"duplicate entry for {name}")
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", filename) and filename not in filenames,
            f"{name}: invalid or duplicate archive filename")
    require(re.fullmatch(r"[0-9a-f]{64}", checksum), f"{name}: invalid SHA-256")
    require(urllib.parse.urlsplit(url).scheme == "https", f"{name}: HTTPS source required")
    versions[name] = version
    filenames.add(filename)
    if archive_dir:
        path = archive_dir / filename
        require(path.is_file(), f"missing source archive {path}")
        with path.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        require(digest == checksum, f"{name}: archive digest differs from the reviewed source")

require(versions.keys() == approved.keys(), f"missing sources: {sorted(approved.keys() - versions.keys())}")
require(versions["qemu"] == "10.0.12-utm", "QEMU release requires review")
for name, minimum in [("glib", (2, 84)), ("slirp", (4, 9, 2))]:
    version = versions[name]
    require(re.fullmatch(r"\d+(\.\d+){1,2}", version), f"{name}: invalid version")
    require(tuple(map(int, version.split("."))) >= minimum, f"{name}: version too old")

license_text = (root / "LICENSE").read_text()
require("Version 2, June 1991" in license_text and "END OF TERMS AND CONDITIONS" in license_text,
        "the complete GPLv2 text is required")

spdx = r"SPDX-License-Identifier: GPL-2\.0-or-later\b"
for directory in ["Sources", "Resources", "scripts", "patches", ".github/workflows"]:
    for path in (root / directory).rglob("*"):
        if not path.is_file() or path.name == ".gitkeep":
            continue
        require(re.search(spdx, path.read_text()[:1024]), f"{path.relative_to(root)}: missing GPL SPDX header")

project = (root / "project.yml").read_text()
require(re.search(spdx, project[:1024]), "project.yml: missing GPL SPDX header")
require(not re.search(r"(?m)^packages\s*:", project), "review Swift packages before adding dependencies")
require(not any((root / "Sources").rglob("*.framework")), "unreviewed bundled framework")
print("License gate passed")
PY
