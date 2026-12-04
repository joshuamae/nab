#!/bin/bash
# check-tool-updates.sh – looks for updates to the tools Nab pins, and with --apply pins them.
#
# Followed:
#   FFmpeg, dav1d, Opus, libvpx   new point releases of the pinned X.Y (security and bug fixes),
#                                 pinned in scripts/build-ffmpeg.sh. A new X.Y is only reported:
#                                 it can need build changes, so a person moves to it.
#   Deno                          a new major version, pinned in Nab/Resources/BundledTools.json.
#                                 The app already follows the pinned major version on its own.
# Not followed: LAME, which releases years apart, and yt-dlp, which the app updates itself.
#
#   scripts/check-tool-updates.sh                            # report only; changes nothing
#   scripts/check-tool-updates.sh --apply [--summary FILE]   # check and pin what's new
#
# --apply downloads each new archive into a temporary folder and checks it before pinning it:
# FFmpeg's and dav1d's GPG signatures (by the release keys named below, when gpg is installed),
# dav1d's and Opus's published checksums, and for Deno its published checksums and, for this
# Mac's processor, that it runs and reports the new version. A signature or checksum that
# doesn't match stops the script. --summary writes a Markdown report for a pull request.
#
# In GitHub Actions it also sets the step outputs changed, ffmpeg-changed, branch and title.
# .github/workflows/tool-updates.yml runs it once a week. macOS only (plutil, shasum, BSD sed).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ffmpeg_script="$root/scripts/build-ffmpeg.sh"
manifest="$root/Nab/Resources/BundledTools.json"

# The keys that sign FFmpeg's and dav1d's releases (also listed in build-ffmpeg.sh).
readonly FFMPEG_KEY=FCF986EA15E6E293A5644F10B4322F04D67658D8
readonly VIDEOLAN_KEY=65F7C6B4206BD057A7EB73787180713BE58D1ADC

apply=false
summary=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --apply) apply=true ;;
        --summary) summary="${2:?--summary needs a file}"; shift ;;
        -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "error: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "error: $*" >&2; exit 1; }

fetch() {
    local headers=()
    if [[ "$1" == https://api.github.com/* && -n "${GH_TOKEN:-}" ]]; then
        headers=(-H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json")
    fi
    curl -fsSL --retry 3 --retry-delay 5 ${headers[@]+"${headers[@]}"} "$1"
}

download() { curl -fsSL --retry 3 --retry-delay 5 -o "$2" "$1"; }

sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }

# The versions on standard input, oldest first, compared number by number (9.0 is 9.0.0).
sort_versions() {
    awk -F. '{ printf "%d %d %d %d %s\n", $1, $2, $3, $4, $0 }' | sort -n -k1,1 -k2,2 -k3,3 -k4,4 | awk '{ print $5 }'
}

# The newest version on standard input in the same X.Y series as $1 and newer than it, if any.
newer_point_release() {
    local pinned="$1" series
    series="$(echo "$pinned" | cut -d. -f1-2)"
    { echo "$pinned"; grep -E "^${series//./\\.}(\.[0-9]+)?$" || true; } | sort_versions | tail -1 | grep -vxF "$pinned" || true
}

# Checks a detached GPG signature with a throwaway keyring, so the person's own keyring is never
# touched. The key comes from the project's own site when it publishes one, else a keyserver;
# either way only a signature by the pinned fingerprint counts. Prints how it went; a signature
# that doesn't verify stops the script.
gpg_check() { # file signature fingerprint who [key URL]
    local file="$1" signature="$2" key="$3" who="$4" key_url="${5:-}" home="$work/gnupg"
    if ! command -v gpg > /dev/null; then echo "signature not checked (no gpg)"; return; fi
    mkdir -p "$home" && chmod 700 "$home"
    if ! { [[ -n "$key_url" ]] && fetch "$key_url" | gpg --homedir "$home" --batch --quiet --import > /dev/null 2>&1; } \
        && ! gpg --homedir "$home" --batch --quiet --keyserver hkps://keyserver.ubuntu.com --recv-keys "$key" > /dev/null 2>&1; then
        echo "signature not checked ($who's key couldn't be fetched)"
        return
    fi
    gpg --homedir "$home" --batch --status-fd 1 --verify "$signature" "$file" 2> /dev/null | grep -q "^\[GNUPG:\] VALIDSIG .*$key" \
        || fail "$(basename "$file") isn't signed by $who's release key $key."
    echo "GPG signature by $who's release key"
}

pin() { sed -nE "s/^readonly $1=(.*)$/\1/p" "$ffmpeg_script"; }

rows=()          # summary table rows
not_followed=()  # newer series that a person decides on
branch_parts=()
title_parts=()
ffmpeg_changed=false

record() { # tool from to checked notes
    rows+=("| $1 | $2 | $3 | $4 | $5 |")
    branch_parts+=("$(echo "$1" | tr '[:upper:]' '[:lower:]')-$3")
    title_parts+=("$1 to $3")
}

# One library of the FFmpeg build. $2 lists every released version, one per line.
follow_ffmpeg_part() { # NAME_PREFIX display_name versions
    local prefix="$1" name="$2" versions="$3" pinned newer newest newer_series
    pinned="$(pin "${prefix}_VERSION")"
    [[ -n "$pinned" ]] || fail "No ${prefix}_VERSION in build-ffmpeg.sh."
    newer="$(newer_point_release "$pinned" <<< "$versions")"
    newest="$(sort_versions <<< "$versions" | tail -1)"
    if [[ -n "$newest" && "$newest" != "$pinned" && "$newest" != "$newer" ]]; then
        newer_series="$(sort_versions <<< "$(printf '%s\n%s\n' "$newest" "${newer:-$pinned}")" | tail -1)"
        [[ "$newer_series" == "$newest" ]] && not_followed+=("$name $newest")
    fi
    if [[ -z "$newer" ]]; then
        echo "$name $pinned is current in its series${newest:+ (newest release: $newest)}."
        return
    fi
    echo "$name $pinned → $newer"
    $apply || return 0

    local archive checked notes
    case "$prefix" in
        FFMPEG)
            archive="$work/ffmpeg-$newer.tar.xz"
            download "https://ffmpeg.org/releases/ffmpeg-$newer.tar.xz" "$archive"
            download "https://ffmpeg.org/releases/ffmpeg-$newer.tar.xz.asc" "$archive.asc"
            checked="$(gpg_check "$archive" "$archive.asc" "$FFMPEG_KEY" FFmpeg https://ffmpeg.org/ffmpeg-devel.asc)"
            notes="[Changelog](https://github.com/FFmpeg/FFmpeg/blob/n$newer/Changelog)"
            ;;
        DAV1D)
            local base="https://downloads.videolan.org/pub/videolan/dav1d/$newer/dav1d-$newer.tar.xz"
            archive="$work/dav1d-$newer.tar.xz"
            download "$base" "$archive"
            download "$base.asc" "$archive.asc"
            [[ "$(fetch "$base.sha256" | awk '{ print $1 }')" == "$(sha256 "$archive")" ]] \
                || fail "dav1d $newer doesn't match its published checksum."
            checked="published checksum; $(gpg_check "$archive" "$archive.asc" "$VIDEOLAN_KEY" VideoLAN)"
            notes="[Release](https://code.videolan.org/videolan/dav1d/-/tags/$newer)"
            ;;
        OPUS)
            archive="$work/opus-$newer.tar.gz"
            download "https://downloads.xiph.org/releases/opus/opus-$newer.tar.gz" "$archive"
            [[ "$(fetch https://downloads.xiph.org/releases/opus/SHA256SUMS.txt | awk -v n="opus-$newer.tar.gz" '$2 == n { print $1 }')" == "$(sha256 "$archive")" ]] \
                || fail "Opus $newer doesn't match its published checksum."
            checked="published checksum"
            notes="[Release](https://github.com/xiph/opus/releases/tag/v$newer)"
            ;;
        LIBVPX)
            archive="$work/libvpx-$newer.tar.gz"
            download "https://github.com/webmproject/libvpx/archive/refs/tags/v$newer.tar.gz" "$archive"
            checked="no published checksum; SHA-256 of GitHub's archive"
            notes="[Release](https://github.com/webmproject/libvpx/releases/tag/v$newer)"
            ;;
    esac
    local hash; hash="$(sha256 "$archive")"
    sed -i '' -E "s/^readonly ${prefix}_VERSION=.*/readonly ${prefix}_VERSION=$newer/; s/^readonly ${prefix}_SHA256=.*/readonly ${prefix}_SHA256=$hash/" "$ffmpeg_script"
    [[ "$(pin "${prefix}_VERSION")" == "$newer" && "$(pin "${prefix}_SHA256")" == "$hash" ]] || fail "Couldn't update ${prefix} in build-ffmpeg.sh."
    record "$name" "$pinned" "$newer" "$checked" "$notes"
    ffmpeg_changed=true
}

follow_ffmpeg_part FFMPEG FFmpeg \
    "$(fetch https://ffmpeg.org/releases/ | grep -oE 'ffmpeg-[0-9]+(\.[0-9]+)+\.tar\.xz"' | sed -E 's/^ffmpeg-(.*)\.tar\.xz"$/\1/' | sort -u)"
follow_ffmpeg_part DAV1D dav1d \
    "$(fetch https://downloads.videolan.org/pub/videolan/dav1d/ | grep -oE 'href="[0-9]+(\.[0-9]+)+/"' | sed -E 's/^href="(.*)\/"$/\1/' | sort -u)"
follow_ffmpeg_part OPUS Opus \
    "$(fetch https://downloads.xiph.org/releases/opus/ | grep -oE 'opus-[0-9]+(\.[0-9]+)+\.tar\.gz"' | sed -E 's/^opus-(.*)\.tar\.gz"$/\1/' | sort -u)"
follow_ffmpeg_part LIBVPX libvpx \
    "$(fetch "https://api.github.com/repos/webmproject/libvpx/tags?per_page=100" | grep -oE '"name": *"v[0-9]+(\.[0-9]+)+"' | sed -E 's/.*"v(.*)"$/\1/' | sort -u)"

# Deno: only a new major version needs a new pin.
deno_pinned="$(plutil -extract deno.version raw -o - "$manifest")"
deno_latest="$(fetch https://api.github.com/repos/denoland/deno/releases/latest | grep -oE '"tag_name": *"v[0-9]+(\.[0-9]+)+"' | grep -oE '[0-9]+(\.[0-9]+)+')"
[[ -n "$deno_latest" ]] || fail "Couldn't read Deno's latest release."
if (( ${deno_latest%%.*} <= ${deno_pinned%%.*} )); then
    echo "Deno $deno_pinned: no new major version (latest release: $deno_latest; the app updates within ${deno_pinned%%.*}.x itself)."
else
    echo "Deno $deno_pinned → $deno_latest (a new major version)"
    if $apply; then
        base="https://github.com/denoland/deno/releases/download/v$deno_latest"
        new_hashes=()
        for arch in aarch64 x86_64; do
            name="deno-$arch-apple-darwin.zip"
            hash="$(fetch "$base/$name.sha256sum" | awk -v n="$name" '$2 == n { print $1 }')"
            [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || fail "Deno $deno_latest has no checksum for $name."
            new_hashes+=("$hash")
        done
        # Download the build for this Mac and see that it runs and reports the new version.
        here="$([[ "$(uname -m)" == arm64 ]] && echo aarch64 || echo x86_64)"
        download "$base/deno-$here-apple-darwin.zip" "$work/deno.zip"
        expected="$([[ "$here" == aarch64 ]] && echo "${new_hashes[0]}" || echo "${new_hashes[1]}")"
        [[ "$(sha256 "$work/deno.zip")" == "$expected" ]] || fail "Deno $deno_latest doesn't match its published checksum."
        ditto -x -k "$work/deno.zip" "$work/deno"
        "$work/deno/deno" --version | head -1 | grep -qF "deno $deno_latest" || fail "Deno $deno_latest didn't run."
        old_arm="$(plutil -extract deno.arm64.sha256 raw -o - "$manifest")"
        old_x86="$(plutil -extract deno.x86_64.sha256 raw -o - "$manifest")"
        sed -i '' -E "s/\"version\": \"${deno_pinned//./\\.}\"/\"version\": \"$deno_latest\"/; s#/v${deno_pinned//./\\.}/#/v$deno_latest/#g; s/$old_arm/${new_hashes[0]}/; s/$old_x86/${new_hashes[1]}/" "$manifest"
        [[ "$(plutil -extract deno.version raw -o - "$manifest")" == "$deno_latest" && "$(plutil -extract deno.arm64.sha256 raw -o - "$manifest")" == "${new_hashes[0]}" ]] \
            || fail "Couldn't update Deno in BundledTools.json."
        record Deno "$deno_pinned" "$deno_latest" "published checksums; the $here build runs" \
            "[Release](https://github.com/denoland/deno/releases/tag/v$deno_latest). A new major version: check that yt-dlp still reads YouTube with it before releasing."
    fi
fi

(( ${#not_followed[@]} == 0 )) || echo "Newer series, not followed automatically: $(IFS=,; echo "${not_followed[*]}" | sed 's/,/, /g')."

changed=false
(( ${#rows[@]} == 0 )) || changed=true

if [[ -n "$summary" ]]; then
    {
        if $changed; then
            echo "Updates the tools Nab pins. Found and checked by \`scripts/check-tool-updates.sh\`."
            echo
            echo "| Tool | From | To | Checked | Notes |"
            echo "|---|---|---|---|---|"
            printf '%s\n' "${rows[@]}"
        else
            echo "Every pinned tool is current."
        fi
        if (( ${#not_followed[@]} > 0 )); then
            echo
            echo "Newer series, not followed automatically: $(IFS=,; echo "${not_followed[*]}" | sed 's/,/, /g'). Moving to one can need changes to \`scripts/build-ffmpeg.sh\`."
        fi
    } > "$summary"
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "changed=$changed"
        echo "ffmpeg-changed=$ffmpeg_changed"
        if $changed; then
            echo "branch=tool-updates/$(IFS=-; echo "${branch_parts[*]}")"
            title="$(IFS=,; echo "${title_parts[*]}" | sed 's/,/, /g')"
            echo "title=build(tools): update $title"
        fi
    } >> "$GITHUB_OUTPUT"
fi
