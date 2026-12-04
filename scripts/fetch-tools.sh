#!/bin/bash
# Downloads the tools that ship inside the app into build/tools, checking each against the
# SHA-256 pinned in Nab/Resources/BundledTools.json. The Xcode build copies them from there.
#
#   scripts/fetch-tools.sh            # yt-dlp
#   scripts/fetch-tools.sh --ffmpeg   # also build FFmpeg from source (slow; see build-ffmpeg.sh)
#
# Nothing here is committed: build/ is ignored by git.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
manifest="$root/Nab/Resources/BundledTools.json"
downloads="$root/build/tools-download"
tools="$root/build/tools"

value() { plutil -extract "$1" raw -o - "$manifest"; }

fetch() { # url sha256 destination
    local url="$1" sha="$2" file="$3"
    if [[ -f "$file" ]] && [[ "$(shasum -a 256 "$file" | cut -d' ' -f1)" == "$sha" ]]; then
        echo "Already downloaded: $(basename "$file")"
        return
    fi
    echo "Downloading $url"
    curl --fail --location --silent --show-error --output "$file.partial" "$url"
    local actual
    actual="$(shasum -a 256 "$file.partial" | cut -d' ' -f1)"
    if [[ "$actual" != "$sha" ]]; then
        rm -f "$file.partial"
        echo "error: $(basename "$file") has SHA-256 $actual, expected $sha" >&2
        exit 1
    fi
    mv "$file.partial" "$file"
}

# yt-dlp: the official folder build (starts faster than the single file, and every library in
# it can be signed with the app's identity).
version="$(value ytDlp.version)"
mkdir -p "$downloads/yt-dlp" "$tools"
archive="$downloads/yt-dlp/yt-dlp_macos-$version.zip"
fetch "$(value ytDlp.url)" "$(value ytDlp.sha256)" "$archive"

rm -rf "$tools/yt-dlp" "$tools/yt-dlp.partial"
mkdir -p "$tools/yt-dlp.partial"
ditto -x -k "$archive" "$tools/yt-dlp.partial"

# The zip stores Python.framework's symlinks as four identical copies of the library. Put the
# links back: it saves about 44 MB and makes the framework a proper bundle that can be signed.
internal="$tools/yt-dlp.partial/_internal"
framework="$internal/Python.framework"
if [[ -d "$framework/Versions" ]]; then
    pyver="$(find "$framework/Versions" -mindepth 1 -maxdepth 1 -type d ! -name Current -exec basename {} \; | head -1)"
    real="$framework/Versions/$pyver/Python"
    same=1
    for copy in "$framework/Versions/Current/Python" "$framework/Python" "$internal/Python"; do
        if [[ -e "$copy" && ! -L "$copy" ]] && ! cmp -s "$real" "$copy"; then same=0; fi
    done
    if [[ -n "$pyver" && $same == 1 ]]; then
        rm -rf "$framework/Versions/Current" "$framework/Python" "$framework/Resources" "$internal/Python"
        ln -s "$pyver" "$framework/Versions/Current"
        ln -s Versions/Current/Python "$framework/Python"
        ln -s Versions/Current/Resources "$framework/Resources"
        ln -s "Python.framework/Versions/$pyver/Python" "$internal/Python"
    else
        echo "warning: Python.framework isn't laid out as expected; leaving it as unpacked." >&2
    fi
fi

"$tools/yt-dlp.partial/yt-dlp_macos" --version > /dev/null
mv "$tools/yt-dlp.partial" "$tools/yt-dlp"
mkdir -p "$tools/licenses/yt-dlp"
cp "$tools/yt-dlp/_internal/THIRD_PARTY_LICENSES.txt" "$tools/licenses/yt-dlp/THIRD_PARTY_LICENSES.txt" 2>/dev/null || true
curl --fail --location --silent --show-error --output "$tools/licenses/yt-dlp/LICENSE" \
    "https://raw.githubusercontent.com/yt-dlp/yt-dlp/$version/LICENSE"
echo "$version" > "$tools/yt-dlp.version"
echo "yt-dlp $version is in build/tools/yt-dlp ($(du -sh "$tools/yt-dlp" | cut -f1))"

# Deno isn't bundled: the app downloads the pinned build for the Mac's processor on first launch.
# Its license ships with the app so it's there before the download.
mkdir -p "$tools/licenses/Deno"
curl --fail --location --silent --show-error --output "$tools/licenses/Deno/LICENSE.md" \
    "https://raw.githubusercontent.com/denoland/deno/v$(value deno.version)/LICENSE.md"

# Sparkle is linked in by Swift Package Manager. Its license (MIT, with the notices for the code
# it includes) must ship with the app, so take it from the revision Package.resolved pins.
resolved="$root/Nab.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
sparkle=""
for i in 0 1 2 3 4 5 6 7 8 9; do
    identity="$(plutil -extract "pins.$i.identity" raw -o - "$resolved" 2>/dev/null)" || break
    if [[ "$identity" == "sparkle" ]]; then
        sparkle="$(plutil -extract "pins.$i.state.revision" raw -o - "$resolved")"
        break
    fi
done
[[ -n "$sparkle" ]] || { echo "error: Sparkle isn't pinned in $resolved" >&2; exit 1; }
mkdir -p "$tools/licenses/Sparkle"
curl --fail --location --silent --show-error --output "$tools/licenses/Sparkle/LICENSE" \
    "https://raw.githubusercontent.com/sparkle-project/Sparkle/$sparkle/LICENSE"

if [[ "${1:-}" == "--ffmpeg" ]]; then
    "$root/scripts/build-ffmpeg.sh"
fi
