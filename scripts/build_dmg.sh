#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/DevStretch.app
codesign --verify --deep --strict "$app"
test -f "$app/Contents/Resources/DevStretch.icns"
name=DevStretch
if [[ -n "${RELEASE_TAG:-}" ]]; then
    python3 scripts/release.py validate "$RELEASE_TAG"
    version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
    [[ "v$version" == "$RELEASE_TAG" ]] || { echo "App version differs from release tag" >&2; exit 1; }
    name="$name-$RELEASE_TAG"
fi
python3 -m venv build/dmg-tools
build/dmg-tools/bin/python -m pip install --only-binary=:all: --require-hashes -r scripts/dmg-requirements.txt
swift scripts/InstallerBackground.swift
build/dmg-tools/bin/dmgbuild -s scripts/dmg_settings.py DevStretch "build/$name.dmg"
hdiutil verify "build/$name.dmg"
mountdir=$(mktemp -d)
trap 'hdiutil detach "$mountdir" >/dev/null || true; rmdir "$mountdir"' EXIT
hdiutil attach -nobrowse -readonly -mountpoint "$mountdir" "build/$name.dmg"
test "$(readlink "$mountdir/Applications")" = /Applications
codesign --verify --deep --strict "$mountdir/DevStretch.app"
cmp "$mountdir/DevStretch.app/Contents/Resources/DevStretch.icns" DevStretch/Resources/DevStretch.icns
cmp "$mountdir/DevStretch.app/Contents/MacOS/DevStretch" "$app/Contents/MacOS/DevStretch"
build/dmg-tools/bin/python - "$mountdir" <<'LAYOUT'
from ds_store import DSStore
from pathlib import Path
import runpy
import sys

layout = runpy.run_path("scripts/dmg_settings.py")
with DSStore.open(str(Path(sys.argv[1]) / ".DS_Store"), "r") as store:
    positions = {e.filename: e.value for e in store if e.code == b"Iloc"}
    if positions != layout["icon_locations"]:
        sys.exit("Finder icon positions differ from the installer layout")
LAYOUT
hdiutil detach "$mountdir"
trap - EXIT
rmdir "$mountdir"
(cd build && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "Built build/$name.dmg"
