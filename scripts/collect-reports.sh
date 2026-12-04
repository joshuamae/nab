#!/bin/bash
# Collects yt-dlp's pre-download report for a varied set of real links and saves each,
# trimmed, as a test fixture in NabTests/Reports. Downloads no media, but does reach the sites.
#
#   scripts/collect-reports.sh                 # every link below
#   scripts/collect-reports.sh youtube-short   # just the named fixtures
#   scripts/collect-reports.sh yt-dlp-help     # just the option list (no network)
#
# Each fixture keeps only the fields Nab reads (see MediaReport). Stream, manifest and
# subtitle URLs are dropped: they carry the requester's IP address and expire within hours.
# Sites change, so after collecting again, run the tests and update what they expect.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/NabTests/Reports"

# name  link  (what it's for)
links=(
    "youtube-4k-hdr https://www.youtube.com/watch?v=LXb3EKWsInQ"            # 4K60 in SDR and HDR10, VP9 and AV1
    "youtube-live https://www.youtube.com/@LofiGirl/live"                   # a livestream: HLS only, no sizes
    "youtube-dubbed https://www.youtube.com/watch?v=0e3GPea1Tyg"            # the original audio and 23 dubs
    "youtube-short https://www.youtube.com/shorts/k5Z7sFwFF7Q"              # vertical, with automatic dubs
    "youtube-playlist https://www.youtube.com/playlist?list=PLav47HAVZMjlPZSKtsGMQItVVAjaq-WQe"
    "youtube-channel-playlists https://www.youtube.com/@BlenderStudio/playlists"  # a list of playlists
    "archive-org https://archive.org/details/BigBuckBunny_124"              # progressive files, codecs unnamed
)

# The app's own yt-dlp when it's been fetched, otherwise whichever is on PATH.
ytdlp="$root/build/tools/yt-dlp/yt-dlp_macos"
[[ -x "$ytdlp" ]] || ytdlp="$(command -v yt-dlp || true)"
if [[ -z "$ytdlp" ]]; then
    echo "error: no yt-dlp. Run scripts/fetch-tools.sh or install it with Homebrew." >&2
    exit 1
fi
runtime=()
if deno="$(command -v deno)"; then runtime=(--no-js-runtimes --js-runtimes "deno:$deno"); fi
version="$("$ytdlp" --version)"

work="$(mktemp -d "${TMPDIR:-/tmp}/nab-reports.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"

for entry in "${links[@]}"; do
    name="${entry%% *}"
    url="${entry#* }"
    if (($# > 0)) && [[ " $* " != *" $name "* ]]; then continue; fi

    echo "Reading $name: $url"
    "$ytdlp" "${runtime[@]}" --dump-single-json --flat-playlist --no-warnings --color never -- "$url" > "$work/$name.json"
    python3 -I - "$work/$name.json" "$out/$name.json" "$url" "$version" <<'PYTHON'
import datetime, json, sys

source, destination, url, version = sys.argv[1:]
report = json.load(open(source))

def pick(item, keys):
    return {key: item[key] for key in keys if key in item}

trimmed = pick(report, [
    "_type", "id", "title", "webpage_url", "extractor_key", "uploader", "channel", "duration",
    "upload_date", "live_status", "thumbnail", "playlist_count", "view_count",
])
trimmed["_fixture"] = {"source": url, "collected": datetime.date.today().isoformat(), "yt_dlp": version}
if report.get("thumbnails"):
    trimmed["thumbnails"] = [pick(t, ["url", "width", "height"]) for t in report["thumbnails"]]
if report.get("formats"):
    trimmed["formats"] = [pick(f, [
        "format_id", "ext", "vcodec", "acodec", "width", "height", "fps", "dynamic_range", "tbr",
        "vbr", "abr", "asr", "audio_channels", "filesize", "filesize_approx", "protocol",
        "format_note", "language", "language_preference", "video_ext", "audio_ext", "has_drm",
    ]) for f in report["formats"]]
for key in ("subtitles", "automatic_captions"):
    if report.get(key):
        # One file per language is enough: Nab reads the language and the track's name.
        trimmed[key] = {lang: [pick(files[0], ["ext", "name"])] for lang, files in report[key].items() if files}
if report.get("chapters"):
    trimmed["chapters"] = [pick(c, ["title", "start_time", "end_time"]) for c in report["chapters"]]
if report.get("entries") is not None:
    trimmed["entries"] = [pick(e, [
        "_type", "ie_key", "id", "title", "duration", "channel", "uploader", "url",
    ]) for e in report["entries"]]

with open(destination, "w") as file:
    json.dump(trimmed, file, ensure_ascii=False, indent=1)
    file.write("\n")
PYTHON
done

# The option list, as the app reads it: no terminal, so yt-dlp wraps at 80 columns.
if (($# == 0)) || [[ " $* " == *" yt-dlp-help "* ]]; then
    echo "Reading yt-dlp --help"
    COLUMNS=80 "$ytdlp" --help < /dev/null > "$out/yt-dlp-help.txt"
fi

echo "Saved to $out (yt-dlp $version)"
