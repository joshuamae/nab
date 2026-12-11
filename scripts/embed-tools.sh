#!/bin/bash
# Xcode build phase ("Embed Tools"): copies the tools from build/tools into the app and signs
# every binary with the app's own identity and the hardened runtime, innermost first. Xcode signs
# the app itself afterwards.
#
#   FFmpeg  -> Contents/Helpers/ffmpeg/{ffmpeg,ffprobe}
#   yt-dlp  -> Contents/Resources/yt-dlp/  (its folder mixes binaries with Python data files, and
#              codesign only allows signed code in Helpers, so the folder lives in Resources;
#              each binary in it is still signed and checked by notarization)
#   licenses -> Contents/Resources/Licenses/  (with Nab's own LICENSE in Licenses/Nab/)
#   Sparkle  -> re-signs the helpers inside Contents/Frameworks/Sparkle.framework, which Xcode
#              leaves with Sparkle's ad hoc signature (notarization rejects them)
#
# Downloading happens elsewhere (scripts/fetch-tools.sh, scripts/build-ffmpeg.sh) so a build
# never reaches the network. Without the tools, a local build warns and the app falls back to
# Homebrew's copies; a CI build (CI=true) or NAB_REQUIRE_BUNDLED_TOOLS=YES fails instead.
set -euo pipefail

source_dir="$SRCROOT/build/tools"
contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
helpers="$contents/Helpers"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
yt_dlp="$resources/yt-dlp"
licenses="$resources/Licenses"
identity="${EXPANDED_CODE_SIGN_IDENTITY:-}"
[[ -n "$identity" ]] || identity="-"

missing() {
    if [[ "${CI:-}" == "true" || "${NAB_REQUIRE_BUNDLED_TOOLS:-}" == "YES" ]]; then
        echo "error: $1"
        exit 1
    fi
    echo "warning: $1"
}

# A release needs a secure timestamp for notarization; local builds skip the network round trip.
timestamp="--timestamp=none"
if [[ "$identity" != "-" && "$CONFIGURATION" == "Release" ]]; then
    timestamp="--timestamp"
fi

sign() { # path [more codesign options]
    local target="$1" output
    shift
    if ! output="$(codesign --force --options runtime "$timestamp" --sign "$identity" "$@" "$target" 2>&1)"; then
        echo "error: couldn't sign ${target#"$contents/"}: $output"
        exit 1
    fi
}

is_macho() {
    [[ -f "$1" && ! -L "$1" ]] && file -b "$1" | grep -q "Mach-O"
}

# Sparkle ships its helpers (Installer.xpc, Downloader.xpc, Autoupdate, Updater.app) with an ad
# hoc signature. Xcode re-signs Sparkle.framework when it embeds it, but not the helpers inside it,
# so sign them the way Sparkle's documentation lists, innermost first, then the framework again.
# Not with --deep: Downloader.xpc keeps an entitlement the others must not get. This runs on every
# build, before the check below, because Xcode copies the framework again whenever it changes.
sparkle="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
if [[ -d "$sparkle/Versions/Current" ]]; then
    sparkle_code="$(cd "$sparkle/Versions/Current" && pwd -P)"
    for helper in XPCServices/Installer.xpc XPCServices/Downloader.xpc Autoupdate Updater.app; do
        if [[ ! -e "$sparkle_code/$helper" ]]; then
            continue
        elif [[ "$helper" == XPCServices/Downloader.xpc ]]; then
            sign "$sparkle_code/$helper" --preserve-metadata=entitlements
        else
            sign "$sparkle_code/$helper"
        fi
    done
    sign "$sparkle"
    echo "Signed Sparkle's helpers"
fi

# Skip the copy and signing when nothing changed since the last build.
stamp_file="$DERIVED_FILE_DIR/embed-tools.stamp"
stamp="$(cat "$source_dir/yt-dlp.version" 2>/dev/null || true)|$(stat -f %m "$source_dir/ffmpeg/ffmpeg" 2>/dev/null || true)|$(stat -f %m "$source_dir/licenses" 2>/dev/null || true)|$(stat -f %m "$SRCROOT/LICENSE" 2>/dev/null || true)|$identity|$timestamp"
if [[ -f "$stamp_file" && "$(cat "$stamp_file")" == "$stamp" ]] \
    && { [[ -d "$yt_dlp" ]] || [[ ! -d "$source_dir/yt-dlp" ]]; } \
    && { [[ -d "$helpers" ]] || [[ ! -d "$source_dir/ffmpeg" ]]; }; then
    echo "Tools unchanged."
    exit 0
fi

rm -rf "$helpers" "$yt_dlp" "$licenses"

if [[ -x "$source_dir/yt-dlp/yt-dlp_macos" ]]; then
    ditto "$source_dir/yt-dlp" "$yt_dlp"
    internal="$yt_dlp/_internal"
    if [[ -d "$internal/Python.framework" ]]; then
        sign "$internal/Python.framework"
    fi
    while IFS= read -r -d '' file; do
        if is_macho "$file"; then sign "$file"; fi
    done < <(find "$internal" -type f ! -path "*/Python.framework/*" -print0)
    sign "$yt_dlp/yt-dlp_macos"
    echo "Embedded yt-dlp $(cat "$source_dir/yt-dlp.version" 2>/dev/null || echo "")"
else
    missing "yt-dlp isn't in build/tools. Run scripts/fetch-tools.sh to include it; until then the app uses Homebrew's copy."
fi

if [[ -x "$source_dir/ffmpeg/ffmpeg" ]]; then
    mkdir -p "$helpers/ffmpeg"
    for tool in ffmpeg ffprobe; do
        ditto "$source_dir/ffmpeg/$tool" "$helpers/ffmpeg/$tool"
        sign "$helpers/ffmpeg/$tool"
    done
    echo "Embedded FFmpeg"
else
    missing "FFmpeg isn't in build/tools. Run scripts/build-ffmpeg.sh to include it; until then the app uses Homebrew's copy."
fi

if [[ -d "$source_dir/licenses" ]]; then
    ditto "$source_dir/licenses" "$licenses"
fi

# Nab's own license travels with every copy of the app, with or without the tools.
mkdir -p "$licenses/Nab"
cp "$SRCROOT/LICENSE" "$licenses/Nab/LICENSE"

mkdir -p "$DERIVED_FILE_DIR"
echo "$stamp" > "$stamp_file"
