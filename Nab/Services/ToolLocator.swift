import Foundation

/// The command-line tools the app drives, and the environment to run them in.
struct ToolSet: Equatable, Sendable {
    let ytDlp: URL
    let ffmpeg: URL?
    let javaScriptRuntime: URL?
    let environment: [String: String]

    /// The runtime's name as yt-dlp's `--js-runtimes` spells it, from its file name.
    var javaScriptRuntimeName: String? {
        javaScriptRuntime.flatMap { JavaScriptRuntime(fileName: $0.lastPathComponent) }?.rawValue
    }

    /// Arguments that point yt-dlp at exactly these tools, so it never picks up a stray copy
    /// from somewhere else on the Mac. They come before everything else in a command.
    ///
    /// `--ignore-config` keeps yt-dlp's own config files (`~/.config/yt-dlp/config` and the
    /// like) out, so a download does only what Nab shows. Settings ▸ Tools can bring a config
    /// file's options in, where they're visible.
    var toolArguments: [String] {
        var arguments = ["--ignore-config"]
        if let ffmpeg { arguments += ["--ffmpeg-location", ffmpeg.path] }
        if let runtime = javaScriptRuntime, let name = javaScriptRuntimeName {
            // Only Deno is on by default; turning them all off first makes yt-dlp use this one.
            arguments += ["--no-js-runtimes", "--js-runtimes", "\(name):\(runtime.path)"]
        }
        return arguments
    }
}

/// Where tools can live on this Mac.
struct ToolLocations: Sendable {
    /// The yt-dlp inside the app, in `Contents/Resources/yt-dlp` (its folder mixes binaries
    /// with Python data files, which code signing doesn't allow in `Contents/Helpers`).
    var bundledYtDlp: URL?
    /// The FFmpeg inside the app, in `Contents/Helpers/ffmpeg` next to `ffprobe`.
    var bundledFFmpeg: URL?
    /// `~/Library/Application Support/Nab/tools`, where updates and Deno are downloaded.
    var downloads: URL
    /// Homebrew's prefixes: Apple silicon first, then Intel.
    var homebrewPrefixes: [URL]

    static var standard: ToolLocations {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return ToolLocations(
            bundledYtDlp: Bundle.main.resourceURL?.appending(path: "yt-dlp/yt-dlp_macos"),
            bundledFFmpeg: Bundle.main.bundleURL.appending(path: "Contents/Helpers/ffmpeg/ffmpeg"),
            downloads: support.appending(path: "Nab/tools"),
            homebrewPrefixes: [URL(filePath: "/opt/homebrew"), URL(filePath: "/usr/local")]
        )
    }
}

/// Finds each tool from the source the person chose. If that source has no copy, it falls back
/// to the built-in tool and then to Homebrew, so the app keeps working; the Tools settings say
/// when that happened.
struct ToolLocator: Sendable {
    let locations: ToolLocations
    let manifest: BundledToolManifest?

    init(locations: ToolLocations = .standard, manifest: BundledToolManifest? = .load()) {
        self.locations = locations
        self.manifest = manifest
    }

    var store: DownloadedToolStore { DownloadedToolStore(root: locations.downloads) }

    /// The copy to use. `skipping` holds copies that failed their check (`ToolCheck`), which
    /// are passed over like missing ones. `includesNightlies` is false on the Stable channel, so
    /// a nightly yt-dlp downloaded earlier is left aside.
    func resolve(_ kind: ToolKind, choice: ToolChoice, skipping: Set<URL> = [], includesNightlies: Bool = true) -> ResolvedTool? {
        func usable(_ tool: ResolvedTool?) -> ResolvedTool? {
            tool.flatMap { skipping.contains($0.url) ? nil : $0 }
        }
        let chosen: ResolvedTool? = switch choice.source {
        case .builtIn: builtIn(kind, includesNightlies: includesNightlies)
        case .homebrew: homebrew(kind)
        case .custom: choice.customPath.flatMap { custom(kind, path: $0) }
        }
        return usable(chosen) ?? builtIn(kind, includesNightlies: includesNightlies) ?? usable(homebrew(kind))
    }

    /// The built-in copy: the newer of the one inside the app and one downloaded by an update.
    func builtIn(_ kind: ToolKind, includesNightlies: Bool = true) -> ResolvedTool? {
        var candidates: [ResolvedTool] = []
        if let downloaded = store.installed(kind).first(where: { includesNightlies || !$0.version.isNightlyYtDlp }) {
            candidates.append(ResolvedTool(kind: kind, source: .builtIn, url: downloaded.executable, knownVersion: downloaded.version))
        }
        if let bundled = bundled(kind) { candidates.append(bundled) }
        return candidates.max { ($0.knownVersion ?? ToolVersion("0.0")!) < ($1.knownVersion ?? ToolVersion("0.0")!) }
    }

    private func bundled(_ kind: ToolKind) -> ResolvedTool? {
        let candidate: URL?
        let version: ToolVersion?
        switch kind {
        case .ytDlp:
            candidate = locations.bundledYtDlp
            version = manifest.flatMap { ToolVersion($0.ytDlp.version) }
        case .ffmpeg:
            candidate = locations.bundledFFmpeg
            version = nil
        case .javaScript:
            // Deno is downloaded on first launch rather than shipped inside the app.
            return nil
        }
        guard let candidate, FileManager.default.isExecutableFile(atPath: candidate.path) else { return nil }
        return ResolvedTool(kind: kind, source: .builtIn, url: candidate, knownVersion: version)
    }

    /// A copy Homebrew installed: an executable in a Homebrew `bin` folder that links into
    /// Homebrew's `Cellar`. Copies other installers put in `/usr/local/bin` don't count.
    func homebrew(_ kind: ToolKind) -> ResolvedTool? {
        for prefix in locations.homebrewPrefixes {
            for name in kind.homebrewExecutables {
                let link = prefix.appending(path: "bin/\(name)")
                guard FileManager.default.isExecutableFile(atPath: link.path),
                      let cellar = Homebrew.cellarVersion(of: link, prefix: prefix) else { continue }
                return ResolvedTool(kind: kind, source: .homebrew, url: link, knownVersion: ToolVersion(cellar))
            }
        }
        return nil
    }

    func custom(_ kind: ToolKind, path: String) -> ResolvedTool? {
        let url = URL(filePath: (path as NSString).expandingTildeInPath)
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return ResolvedTool(kind: kind, source: .custom, url: url, knownVersion: nil)
    }

    /// Everything needed to run yt-dlp, or nil when there's no yt-dlp at all.
    func toolSet(for tools: [ToolKind: ResolvedTool]) -> ToolSet? {
        guard let ytDlp = tools[.ytDlp] else { return nil }
        // A short, predictable PATH: the system folders, then the folders of the chosen tools.
        var directories = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        for tool in ToolKind.allCases.compactMap({ tools[$0] }) {
            let folder = tool.url.deletingLastPathComponent().path
            if !directories.contains(folder) { directories.append(folder) }
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = directories.joined(separator: ":")
        // Keep yt-dlp's output machine-readable regardless of the person's locale.
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["PYTHONUNBUFFERED"] = "1"
        return ToolSet(
            ytDlp: ytDlp.url,
            ffmpeg: tools[.ffmpeg]?.url,
            javaScriptRuntime: tools[.javaScript]?.url,
            environment: environment
        )
    }
}

/// Tools downloaded into Application Support, one folder per version:
/// `tools/yt-dlp/2026.11.05/yt-dlp_macos`, `tools/deno/2.9.8/deno`. The app never changes its
/// own bundle (that would break its signature), so updates live here.
struct DownloadedToolStore: Sendable {
    let root: URL

    static func folderName(for kind: ToolKind) -> String? {
        switch kind {
        case .ytDlp: "yt-dlp"
        case .javaScript: "deno"
        case .ffmpeg: nil
        }
    }

    static func executableName(for kind: ToolKind) -> String? {
        switch kind {
        case .ytDlp: "yt-dlp_macos"
        case .javaScript: "deno"
        case .ffmpeg: nil
        }
    }

    func folder(for kind: ToolKind) -> URL? {
        Self.folderName(for: kind).map { root.appending(path: $0) }
    }

    /// Where downloads are checked and unpacked before they're moved into place. Each download
    /// gets its own folder inside and removes it when it ends.
    var staging: URL { root.appending(path: ".staging") }

    /// Removes downloads that never finished because the app quit or crashed during them.
    /// Call it only before any download starts, as `ToolsViewModel.start()` does.
    func removeUnfinishedDownloads() {
        try? FileManager.default.removeItem(at: staging)
    }

    /// Installed versions that have a runnable executable, newest first.
    func installed(_ kind: ToolKind) -> [(version: ToolVersion, executable: URL)] {
        guard let folder = folder(for: kind), let name = Self.executableName(for: kind),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return entries.compactMap { entry -> (ToolVersion, URL)? in
            guard !entry.hasPrefix("."), let version = ToolVersion(entry) else { return nil }
            // Built from the root as given, so paths stay in the form the app was configured with.
            let executable = folder.appending(path: entry).appending(path: name)
            guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
            return (version, executable)
        }
        .sorted { $0.0 > $1.0 }
    }

    func newest(_ kind: ToolKind) -> (version: ToolVersion, executable: URL)? {
        installed(kind).first
    }

    /// Moves an unpacked, checked tool folder into place as `version`, replacing an existing
    /// copy of the same version. Returns the executable inside it.
    @discardableResult
    func install(_ kind: ToolKind, unpacked: URL, version: String) throws -> URL {
        guard let folder = folder(for: kind), let name = Self.executableName(for: kind) else {
            throw ToolInstallError.notDownloadable(kind)
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: version)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: unpacked, to: destination)
        return destination.appending(path: name)
    }

    /// Removes all but the newest `keeping` versions. Keeping one older copy means a bad
    /// release can be undone by deleting the newest folder.
    func prune(_ kind: ToolKind, keeping: Int = 2) {
        for old in installed(kind).dropFirst(keeping) {
            try? FileManager.default.removeItem(at: old.executable.deletingLastPathComponent())
        }
    }
}
