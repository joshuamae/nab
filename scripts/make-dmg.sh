#!/bin/bash
# Packs an app into a compressed disk image with an Applications shortcut, the usual
# drag-to-install layout.
#
#   scripts/make-dmg.sh build/export/Nab.app build/Nab-1.2.0.dmg
set -euo pipefail

app="${1:?usage: make-dmg.sh <path to .app> <output .dmg>}"
dmg="${2:?usage: make-dmg.sh <path to .app> <output .dmg>}"
volume="$(basename "$app" .app)"

staging="$(mktemp -d "${TMPDIR:-/tmp}/nab-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

ditto "$app" "$staging/$(basename "$app")"
ln -s /Applications "$staging/Applications"

rm -f "$dmg"
hdiutil create -volname "$volume" -srcfolder "$staging" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$dmg" > /dev/null
echo "$dmg ($(du -h "$dmg" | cut -f1))"
