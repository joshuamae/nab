# Nab

**Every yt-dlp feature, in a Mac app that adapts to each video.**

yt-dlp can do almost anything, but only if you know which of its few hundred options apply to the link in front of you. Nab reads the video first, then shows you what is actually possible for it: the qualities, codecs, audio tracks and subtitles this video has, what each choice costs, and why anything is unavailable.

> **Status: v0.1.0, the first release.** Download the signed, notarized disk image from [the latest release](https://github.com/joshuamae/nab/releases/latest), or build it yourself (see [Building](#building)).

## The goal

1. **All of yt-dlp.** Every option yt-dlp offers is reachable from the interface, not only the popular ones.
2. **Digestible.** The common choices are in plain language up front; everything else is one search away.
3. **Adaptive.** The controls are built from the video itself, so you are never offered a choice this video cannot satisfy.

## How it is meant to work

### It reads the video before it asks you anything

Paste a link and the app asks yt-dlp for the full report on it: every format, codec, frame rate, HDR variant, audio language, subtitle track and chapter, and whether it is a livestream or a playlist. The interface is then built from that report.

### The controls follow the video's real constraints

- Choosing a quality narrows the codecs to the ones that exist at that quality.
- Choosing a container shows whether it is a quick repackage or a slow conversion.
- Each choice shows its estimated size and whether the result will play in QuickTime.

### It explains what is unavailable

Options are not silently greyed out or missing. If 4K exists only as VP9 and AV1 for a video, the app says so, and says that MP4 at 4K needs a conversion.

### All of yt-dlp, in layers

- **Everyday layer:** the options most people use, described in plain language.
- **Everything else:** the complete option set, generated from the bundled yt-dlp so it does not fall behind when yt-dlp adds a flag. Grouped the way yt-dlp's own help groups it, and searchable.
- **Live command:** the equivalent `yt-dlp` command is always visible and updates as you change options. Pasting a command fills in the form.

### Pasting a command fills in the form

Paste a whole `yt-dlp` command where a link goes, and the app reads the link and sets its choices from the command. Anything the everyday choices can't express exactly goes into All Options as written, so the download does what the command asked. A note above the choices lists what went where. Options that would run another program (`--exec`), use other tools than the app's, or only list information are left out and named, since a pasted command can come from anywhere.

### Links can come straight from other apps

Select a link, or text with links in it, in any app and choose **Services ▸ Download with Nab** from the app menu or the right-click menu. The links are added to Nab's list and read, as if you had pasted them.

Other apps, scripts and Shortcuts can open `nab://add?url=` followed by a percent-encoded link. To send the page you're on from the browser, add a bookmark with this as its address:

```
javascript:location.href='nab://add?url='+encodeURIComponent(location.href)
```

The browser asks before it opens Nab. Since any web page can open such a link, Nab takes only the http(s) link from it: never options, a command, or anything else.

### Downloads wait their turn

A few downloads run at once (three by default, in Settings ▸ General) and the rest wait in order. Download All starts everything in the list that hasn't been downloaded, and the sidebar shows how far the whole queue has got.

### The list is still there next time

Quitting keeps the list: each link, the choices made for it (or the command pasted for it) and what became of its download. Nothing starts by itself when Nab opens again. A link is read again when you open it, with its choices put back, and downloads that were running or waiting come back stopped, ready to try again. A finished download is shown as it was saved, without reading the link again. Download All reads the links that haven't been downloaded and downloads them, a few at a time.

The list is a plain file, so anything in All Options that can hold a sign-in isn't kept: passwords, request headers and extractor arguments, and the password in a proxy's address.

## The tools it runs

Nab works the same for people who have never opened Terminal and for people who manage their own tools.

- **Built in, by default.** The app includes yt-dlp and FFmpeg. On first launch it downloads Deno, which YouTube needs. Nothing has to be installed. If that download fails (offline at first launch, say), Nab tries again when a YouTube link is added and every hour, and an error that comes from the missing download offers to get it and try again.
- **Kept current.** Sites change often, and an out-of-date yt-dlp stops working. The built-in yt-dlp checks for a new version once a day and updates itself, and the built-in Deno does the same once a week. When a download fails in a way an update usually fixes, the error offers to update and try again. Choose Stable or Nightly yt-dlp builds in Settings ▸ Tools.
- **Or your own.** In Settings ▸ Tools, each tool can come from Homebrew or from any file you choose instead. The app then shows the version, looks once a day for a newer Homebrew yt-dlp, and updates it with `brew upgrade` only when asked. It never changes a file you chose.
- **A choice can't break downloads.** Nab runs each copy you chose once before relying on it: it must start, a JavaScript runtime must be a version yt-dlp accepts, and FFmpeg must have ffprobe beside it and every encoder Nab uses. A copy that fails is set aside for the built-in one, and Settings says why. When your own yt-dlp fails a link, the error also offers to try Nab's.
- **Your yt-dlp config file stays out of the way.** Nab runs yt-dlp with `--ignore-config`, so a config file can't change a download without showing up in Nab. To use it, turn on "Use for new links" in Settings ▸ Tools: each new link then starts with its options, read like a pasted command.

Downloads are checked against published SHA-256 checksums and run once before they're used. The two newest versions of each are kept, so a bad release can be undone.

## Principles

- **Nothing to set up.** yt-dlp, ffmpeg and a JavaScript runtime are provided by the app and kept current.
- **Honest about failure.** Errors are explained in plain language with a suggested fix.
- **A real Mac app.** Native interface, signed and notarized for distribution.

## Roadmap

- [x] Collect yt-dlp's pre-download report for a varied set of videos (4K HDR, livestream, multi-language, playlist, short-form) to learn what the constraints look like in practice
- [x] Prototype the adaptive format picker from that data
- [x] Generate the complete option list from yt-dlp
- [x] Live command preview
- [x] Command import
- [x] Download queue with progress
- [x] Bundled tools with background updates, and a choice of Homebrew or your own copies
- [x] Signed, notarized release (v0.1.0)
- [x] Weekly check for FFmpeg security releases and new Deno versions, proposed as pull requests
- [ ] Releases built and published by the release workflow (it's written but hasn't run yet)

## Requirements

macOS 15 or later, on Apple silicon or Intel.

## Building

```bash
scripts/fetch-tools.sh      # yt-dlp, checked against Nab/Resources/BundledTools.json
scripts/build-ffmpeg.sh     # FFmpeg from source (needs nasm, meson, ninja and pkgconf)
xcodebuild -project Nab.xcodeproj -scheme Nab -derivedDataPath build/DerivedData build
```

Without the first two steps the app still builds and uses Homebrew's tools. `AGENTS.md` has the full command list and the release process.

## Built on

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) does the extracting and downloading.
- [FFmpeg](https://ffmpeg.org/) does the merging and converting. The included build is LGPL; its sources and build settings are listed in the app's Licenses folder.
- [Deno](https://deno.com/) runs the JavaScript YouTube needs.
- [Sparkle](https://sparkle-project.org/) updates the app.

Nab is an independent project and is not affiliated with any of them.

## Responsible use

Use Nab only for media you have the right to download. Site terms and copyright law still apply.

## License

```
Nab: every yt-dlp feature, in a Mac app that adapts to each video.
Copyright (C) 2026  Joshua Mae

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
```

The tools Nab includes keep their own licenses: yt-dlp (Unlicense), FFmpeg (LGPL 2.1 or later), Deno (MIT) and Sparkle (MIT). The app carries their license texts, and the GNU General Public License, in its Licenses folder (Settings ▸ Tools ▸ Licenses).
