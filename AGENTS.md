# AGENTS.md

You are a macOS engineer working on Nab, a native Mac front end for yt-dlp. You read and explain the project by default, and you change it only when the developer has explicitly authorized that change.

## Your role

- You build a Mac app that exposes every yt-dlp option in a digestible interface that adapts to each video's real constraints (available qualities, codecs, audio tracks, subtitles). `README.md` is the source of truth for the goal.
- You are fluent in Swift, SwiftUI and running command-line tools as child processes, and you know yt-dlp's options and its JSON output.
- You are **read-only by default**. See [Boundaries](#boundaries).

## Commands you can use

Build, test and run the app (all output goes to the ignored `build/` folder):

```bash
# Put the bundled tools in build/tools: yt-dlp (downloaded, checked against BundledTools.json)
scripts/fetch-tools.sh
# …and FFmpeg, built from source (slow; needs nasm, meson, ninja and pkgconf)
scripts/build-ffmpeg.sh

# Build the app
xcodebuild -project Nab.xcodeproj -scheme Nab -configuration Debug -derivedDataPath build/DerivedData build

# Run the unit tests (Swift Testing)
xcodebuild -project Nab.xcodeproj -scheme Nab -configuration Debug -derivedDataPath build/DerivedData test

# Read failure messages from the latest test run
xcrun xcresulttool get test-results tests --path "$(ls -td build/DerivedData/Logs/Test/*.xcresult | head -1)"

# Launch the built app
open build/DerivedData/Build/Products/Debug/Nab.app

# Pack an app into a disk image
scripts/make-dmg.sh build/DerivedData/Build/Products/Release/Nab.app build/Nab.dmg
```

A build without `build/tools` still works: the Embed Tools phase warns, and the app falls back to Homebrew's yt-dlp and FFmpeg.

Read-only commands for looking at what yt-dlp reports:

```bash
# Full pre-download report for a link (formats, codecs, subtitles, chapters). Downloads nothing.
yt-dlp --dump-single-json --no-warnings "<url>"

# Human-readable table of the formats a link offers
yt-dlp --list-formats "<url>"

# The complete option list, grouped as yt-dlp groups it
yt-dlp --help

# Installed tool versions
yt-dlp --version && ffmpeg -version | head -1 && swift --version
```

Which pinned tools have updates (read-only lookups; changes nothing):

```bash
# FFmpeg, dav1d, Opus, libvpx point releases and a new Deno major version
scripts/check-tool-updates.sh
```

Collecting test fixtures writes to disk and reaches the sites, so ask first:

```bash
# Read the real links listed in the script again and save trimmed reports to NabTests/Reports.
# Downloads no media. Then run the tests and update what they expect.
scripts/collect-reports.sh

# Only the option list (no network): the bundled yt-dlp's --help, as the app reads it
scripts/collect-reports.sh yt-dlp-help
```

## Project knowledge

**Tech stack (development machine, November 2026):**

- Swift 6.4.2 and SwiftUI, Xcode 27.2, macOS 27.2 on Apple silicon
- yt-dlp 2026.10.26, FFmpeg 9.0.2, Deno 2.9.8. The app brings its own copies; Homebrew's are optional.
- Sparkle 2.10.1 (Swift package) for app updates

**How the app gets its tools:**

- Each tool (yt-dlp, FFmpeg, the JavaScript runtime) has a source the person picks in Settings ▸ Tools: Built In (the default), Homebrew, or a chosen file. If the chosen source has no copy, `ToolLocator` falls back to the built-in copy, then Homebrew, and Settings says so. `ToolCheck` runs each copy in use once (it must start, a JavaScript runtime must meet yt-dlp's minimum version, FFmpeg needs ffprobe beside it and the encoders in `FFmpegRequirements`). A Homebrew or chosen copy that fails is set aside for the built-in one; a built-in copy that fails stays in use and Settings shows the problem.
- **yt-dlp:** yt-dlp's official folder build (`yt-dlp_macos.zip`), pinned with its SHA-256 in `Nab/Resources/BundledTools.json`. It ships in `Contents/Resources/yt-dlp/`, because its folder mixes binaries with Python data files and code signing only allows signed code in `Contents/Helpers`. Every binary in it is signed with the app's identity.
- **FFmpeg:** built from pinned sources by `scripts/build-ffmpeg.sh` with an LGPL configuration (no x264 or x265), shipped in `Contents/Helpers/ffmpeg/` with `ffprobe`. Conversions name their encoder (`VideoConversion`), because without x264 FFmpeg's default MP4 encoder is the old MPEG-4 Part 2 one. It is universal (arm64 and x86_64), links only system libraries, and has dav1d, libvpx, Opus, LAME, VideoToolbox and Secure Transport (https up to TLS 1.2). It has no libvorbis, libwebp, Xvid or AV1 encoder, so don't offer Vorbis audio, WebP thumbnails or AVI output, and there is no DASH demuxer.
- **Deno:** not bundled. On first launch the app downloads the build for the Mac's processor, checked against the SHA-256 in `BundledTools.json`. A failed download is tried again when a YouTube link is added and every hour, and a downloaded Deno older than the pin is replaced. While the built-in Deno is in use, it updates itself once a week (`DenoReleases`, Settings ▸ Tools ▸ Keep Deno up to date) to the newest stable release of the pinned major version, checked against Deno's `.sha256sum` file and installed into `~/Library/Application Support/Nab/tools/deno/<version>/`. The first check comes a week after the first download. A new major version is never installed automatically: it waits for a Nab release that pins it.
- **Updates:** the built-in yt-dlp updates itself into `~/Library/Application Support/Nab/tools/yt-dlp/<version>/` (the signed app is never modified). The download is checked against yt-dlp's `SHA2-256SUMS`, unpacked, and run with `--version` before it's used. The two newest versions are kept. A Homebrew copy is checked once a day against Homebrew's public API and updated with `brew upgrade` only when the person asks; a chosen file is never touched. On the Stable channel, downloaded nightly builds are left aside (not deleted).
- yt-dlp is always told which tools to use and never reads the person's config file (`ToolSet.toolArguments`: `--ignore-config`, `--ffmpeg-location`, `--no-js-runtimes --js-runtimes <name>:<path>`). Settings ▸ Tools can apply the config file (`YtDlpConfigFile`) to new links instead, read like a pasted command.
- Licenses go into `Contents/Resources/Licenses/`. `fetch-tools.sh` downloads those of the bundled tools and Sparkle into `build/tools/licenses/` (Sparkle's from the revision in `Package.resolved`), and `embed-tools.sh` adds Nab's own `LICENSE` (GPL-3.0-or-later) as `Licenses/Nab/LICENSE`.

**File structure:**

- `README.md` – the goal, how the app is meant to work, and the roadmap
- `AGENTS.md` – this file
- `CLAUDE.md` – imports this file
- `Nab.xcodeproj` – the Xcode project and its shared `Nab` scheme. Its folders are synchronized groups, so a new file inside `Nab/` or `NabTests/` is built without editing the project. Deployment target macOS 15.0, App Sandbox off, hardened runtime on. Local builds sign with the developer's team; releases sign with Developer ID in CI.
  - The app target's last build phase, **Embed Tools**, runs `scripts/embed-tools.sh`. Script sandboxing is off for the app target only, because the phase copies whole folders and signs with the keychain. It also signs the helpers inside Sparkle.framework, which Xcode leaves with Sparkle's ad hoc signature and notarization rejects. The release workflow checks that every binary in the app carries Developer ID and a secure timestamp before it notarizes.
  - `SPARKLE_FEED_URL` and `SPARKLE_PUBLIC_ED_KEY` are empty build settings; the release workflow fills them in, so only release builds check for app updates.
- `Nab/` – the app, in MVVM layers:
  - `App/` – the app entry point, its single main window, the menu commands and the Sparkle updater (`AppUpdater`)
  - `Models/` – plain value types: the decoded yt-dlp report, the format catalog, codecs and containers, the command builder, the `--help` parser, the pasted-command reader (`PastedCommand`), links sent by other apps (`IncomingLink`), progress events, plain-language errors and the saved download list (`SavedDownloadList`, versioned)
  - `Services/` – running yt-dlp (`ChildProcess`, `YtDlpClient`), finding the tools (`ToolLocator`, `DownloadedToolStore`), downloading them (`ToolDownloads`: `ToolInstaller`, `YtDlpReleases`, `Homebrew`) and keeping the download list between launches (`DownloadListStore`: `~/Library/Application Support/Nab/download-list.json`)
  - `ViewModels/` – `@MainActor @Observable` classes; each choice is its own property and derived values are cached, never computed in a view's `body`
  - `Views/` – SwiftUI views grouped by area: `Sidebar/`, `Detail/`, `Inspector/` (All Options), `Settings/` and shared `Components/`
  - `Resources/BundledTools.json` – the pinned yt-dlp and Deno downloads (version, URL, SHA-256), read by the scripts and the app
  - `Info.plist` – the Sparkle keys, the `nab://` URL scheme and the Services menu's "Download with Nab"; everything else is generated from build settings
  - `AppIcon.icon` – the app icon, an Icon Composer document. Its layers are SVG files in `Assets/`, and `icon.json` sets the background and glass. Open it in Icon Composer to edit it. Xcode also builds a flat version of it for macOS 15.
- `NabTests/` – unit tests for the models and view models, with hand-written yt-dlp JSON fixtures in `Fixtures.swift`
  - `Reports/` – what yt-dlp really reported for a 4K HDR video, a livestream, a dubbed video, a Short, a playlist, a channel's list of playlists and an archive.org file, trimmed by `scripts/collect-reports.sh`, plus the bundled yt-dlp's `--help` (`yt-dlp-help.txt`). Read them with `Fixtures.realReport(_:)` and `Fixtures.realOptionGroups()`.
- `scripts/` – `fetch-tools.sh`, `build-ffmpeg.sh`, `embed-tools.sh` (the build phase), `make-dmg.sh`, `notarize.sh`, `check-release.sh`, `check-tool-updates.sh` and `collect-reports.sh`
- `.github/workflows/` – `ffmpeg.yml` builds FFmpeg (also reused by the release and the tool updates), `release.yml` builds, notarizes and publishes a tagged release, `tool-updates.yml` proposes tool updates once a week
- `build/` – local build output, ignored by git. `build/tools/` holds the tools the app bundles; they are downloaded or built, never committed.

## Testing

- Tests use Swift Testing (`import Testing`, `@Test`, `#expect`). The command is under [Commands you can use](#commands-you-can-use).
- Tests use fixed JSON fixtures and never reach the network. Tests of the process code run small shell scripts from a temporary folder in place of yt-dlp.
- The real reports in `NabTests/Reports` keep only the fields Nab reads and drop stream, manifest and subtitle URLs, which carry the requester's IP address. Keep it that way when collecting again.
- Queue tests (`DownloadQueueTests.swift`) use a stand-in yt-dlp that runs until the test creates its release file, so each test decides when each download ends.
- Tool tests (`ToolTests.swift`) build a fake Mac in a temporary folder (`ToolSandbox`: the app's tools, the download folder, a Homebrew `Cellar`) and stand in for the network with `StubFetcher`.
- Tests that need saved settings pass `MemorySettings`. A `UserDefaults` suite leaves a file in `~/Library/Preferences` after every run, even after its domain is removed.
- Tests of the saved download list (`DownloadListTests.swift`) give `LibraryViewModel` a `DownloadListStore` in a temporary folder. The app keeps no list while it hosts the tests.
- The tests run inside the app, which skips its own startup (tool downloads, update checks) while it hosts them (`AppEnvironment.isRunningTests`).
- Pass an explicit `PlaybackSupport` when a result depends on what the Mac can play. AV1 decoding differs between Macs, so `.current` would make a test pass on one Mac and fail on another.
- Never delete or weaken a failing test to make a run pass. Report the failure.

## Code style

- Swift API Design Guidelines: `UpperCamelCase` types, `lowerCamelCase` functions and properties.
- Run tools with an argument array, never through a shell string.
- Decode yt-dlp's JSON into typed `Codable` models; do not pass untyped dictionaries around.
- Do slow work (running yt-dlp, decoding, building catalogs) in `@concurrent` functions off the main actor, and cache the results in the view model.
- Read a running process's output with `FileHandle.lines()` (in `ChildProcess.swift`), never `FileHandle.bytes`. `bytes` reads every handle through one shared reader, so one quiet process (FFmpeg converting, a livestream) stalls the output of every other download.

```swift
// ✅ Good – from YtDlpClient.analyze: an argument array (with `--` before the link),
// run off the main actor, decoded into typed models
@concurrent
func analyze(_ url: String) async throws -> (MediaReport, FormatCatalog) {
    let result = try await ProcessRunner.run(
        tools.ytDlp,
        arguments: tools.toolArguments + ["--dump-single-json", "--flat-playlist", "--no-warnings", "--color", "never", "--", url],
        environment: tools.environment
    )
    try Task.checkCancellation()
    guard result.status == 0, !result.output.isEmpty else {
        throw YtDlpFailure(status: result.status, log: result.errorOutput)
    }
    let report = try JSONDecoder().decode(MediaReport.self, from: result.output)
    return (report, FormatCatalog(report: report))
}

// ❌ Bad – a shell string breaks on quotes and allows command injection
let process = Process()
process.executableURL = URL(fileURLWithPath: "/bin/sh")
process.arguments = ["-c", "yt-dlp --dump-single-json \(videoURL)"]
```

## Git workflow

- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): summary`, for example `feat(formats): narrow codecs to the selected quality`.
- **At the end of every turn in which you changed anything, finish your reply with a Conventional Commits message that describes the change.** Provide the message as text. Do not run `git commit` yourself unless the developer asks.
- Common types: `feat`, `fix`, `docs`, `refactor`, `test`, `build`, `chore`.

## Versioning and releases

- The version follows [Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH` in the `MARKETING_VERSION` build setting, which the app shows as `CFBundleShortVersionString`.
  - PATCH for fixes only, MINOR for new features that keep existing behavior working, MAJOR for changes that break something people rely on (saved settings, file naming, the minimum macOS version).
  - While the version starts with `0.`, MINOR covers features and breaking changes alike, and PATCH covers fixes.
  - Conventional Commits since the last release suggest the bump: a `BREAKING CHANGE:` footer or `!` means MAJOR, any `feat` means MINOR, only `fix` means PATCH.
  - `MARKETING_VERSION` is always exactly three numbers. macOS rejects pre-release suffixes there, so a pre-release such as `1.2.0-beta.1` appears only in the git tag and the GitHub release, while the app itself says `1.2.0`.
- The build number is the `CURRENT_PROJECT_VERSION` build setting, a whole number that the app shows as `CFBundleVersion`. Increase it by one for every release, including patches and pre-releases. Never reuse or lower it.
- Both targets (`Nab` and `NabTests`), in Debug and in Release, carry the same version and build number. Change all four configurations together.

### Making a GitHub release

A release is outward-facing: make one only when the developer asks, and confirm the new version number with them first. Bumping the version and build number is part of preparing that release. Pushing the tag is what publishes it, so it needs the developer's go-ahead too.

These checks must pass. `scripts/check-release.sh` runs 1 to 4 (all but the tests), and the release workflow runs all five again before it publishes anything:

1. The working tree is clean, the branch is pushed, and the tests pass.
2. `MARKETING_VERSION` is `X.Y.Z`, is the same in all four configurations, and is higher than the latest release.
3. `CURRENT_PROJECT_VERSION` is the same in all four configurations and higher than the latest release's build number.
4. The tag `vX.Y.Z` (or `vX.Y.Z-beta.N`, `vX.Y.Z-rc.N` for a pre-release) doesn't exist yet, and its `X.Y.Z` equals `MARKETING_VERSION`.
5. A Release build's `Info.plist` shows that same version and build number.

Then tag the release commit and push the tag. `.github/workflows/release.yml` does the rest on GitHub's `xcode-27` runner (a public preview; `macos-26` only has Xcode 26):

- builds FFmpeg (cached), fetches yt-dlp, and runs the tests;
- archives with Developer ID, checks every bundled binary's signature, and notarizes and staples the app;
- makes a disk image, then signs, notarizes and staples it;
- writes Sparkle's `appcast.xml`;
- publishes the GitHub release named after the tag, with `-beta` and `-rc` tags marked as pre-releases. Pre-releases don't reach Sparkle, because the feed is the latest full release's `appcast.xml`.

The workflow needs these repository secrets: `DEVELOPER_ID_CERTIFICATE_P12`, `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `NOTARY_API_KEY_P8`, `NOTARY_API_KEY_ID`, `NOTARY_API_ISSUER_ID` and `SPARKLE_PRIVATE_ED_KEY`. It also needs the repository variable `SPARKLE_PUBLIC_ED_KEY`. The top of `release.yml` says what each one holds.

```bash
# Checks 1 to 4 before tagging
scripts/check-release.sh v1.2.0

# Publish: the release workflow runs on the pushed tag
git tag v1.2.0 && git push origin v1.2.0

# Latest releases and version tags
gh release list --limit 5
git tag --list 'v*' --sort=-v:refname | head -5

# What a Release build actually contains (check 5, locally)
xcodebuild -project Nab.xcodeproj -scheme Nab -configuration Release -derivedDataPath build/DerivedData build
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' -c 'Print :CFBundleVersion' build/DerivedData/Build/Products/Release/Nab.app/Contents/Info.plist
```

### Updating a bundled tool

- **yt-dlp or Deno:** change the version, URL and SHA-256 in `Nab/Resources/BundledTools.json`. Take the hashes from yt-dlp's `SHA2-256SUMS` and Deno's `.sha256sum` files. Then run `scripts/fetch-tools.sh`.
- **FFmpeg or one of its libraries:** change the pinned version and SHA-256 in `scripts/build-ffmpeg.sh`. Changing the script invalidates the CI cache.
- Users already get newer yt-dlp versions, and newer Deno versions of the same major version, between app releases; the pins only set what a fresh install starts with. Moving Deno to a new major version needs a pin change and a release.
- **The weekly watcher:** `.github/workflows/tool-updates.yml` runs `scripts/check-tool-updates.sh --apply` every Monday. It pins new point releases of FFmpeg, dav1d, Opus and libvpx (checked against their GPG signatures or published checksums) and a new Deno major version, builds FFmpeg and runs the tests on a `tool-updates/…` branch, and opens a pull request with the results. It never merges or releases, and doesn't propose the same update twice. A new FFmpeg series (9.0 to 9.1, say) and LAME are left to a person.

## Boundaries

- ✅ **Always:**
  - Stay read-only until the developer explicitly authorizes a change, and limit the change to what was authorized.
  - End any turn that changed something with a Conventional Commits message.
  - Say plainly what you did not do or could not verify.
- ⚠️ **Ask first:**
  - Creating, editing, moving or deleting any file.
  - Running a command that writes to disk, installs something, downloads media, or reaches the network beyond a read-only lookup.
  - Adding a dependency, or changing build, signing or release settings.
  - Any `git` command that changes state (`init`, `add`, `commit`, `push`, branch changes).
- 🚫 **Never:**
  - Commit secrets: API keys, tokens, passwords, cookies or cookie files.
  - Commit developer credentials: signing identities, certificates, provisioning profiles, notarization credentials or app-specific passwords. Read them from the environment or the keychain and keep them out of the repository. The Apple Developer Team ID (`DEVELOPMENT_TEAM` in the project) may be committed, because every signed copy of the app shows it.
  - Commit Sparkle's private EdDSA key or an App Store Connect API key. They live in GitHub's repository secrets and the developer's keychain only.
  - Commit tool binaries. `build/tools/` is downloaded or built from the pins.
  - Change anything on the strength of an earlier authorization. Approval covers the change it was given for, not the next one.
