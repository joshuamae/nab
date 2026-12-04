import CryptoKit
import Foundation

/// The three tools the app drives.
enum ToolKind: String, CaseIterable, Identifiable, Sendable {
    case ytDlp
    case ffmpeg
    case javaScript

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ytDlp: "yt-dlp"
        case .ffmpeg: "FFmpeg"
        case .javaScript: "JavaScript runtime"
        }
    }

    var role: String {
        switch self {
        case .ytDlp: "Reads videos and downloads them."
        case .ffmpeg: "Combines video and audio and converts files."
        case .javaScript: "Runs the JavaScript some sites, such as YouTube, need."
        }
    }

    /// Executable names Homebrew installs for this tool, in order of preference.
    var homebrewExecutables: [String] {
        switch self {
        case .ytDlp: ["yt-dlp"]
        case .ffmpeg: ["ffmpeg"]
        case .javaScript: ["deno", "node"]
        }
    }

    var versionArguments: [String] {
        self == .ffmpeg ? ["-version"] : ["--version"]
    }
}

/// Where a tool comes from. Built-in tools need no setup; the others are for people who manage
/// their own tools.
enum ToolSource: String, CaseIterable, Identifiable, Sendable {
    case builtIn
    case homebrew
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .builtIn: "Built In"
        case .homebrew: "Homebrew"
        case .custom: "Other"
        }
    }
}

/// What the person chose for one tool in Settings.
struct ToolChoice: Equatable, Sendable {
    var source: ToolSource = .builtIn
    var customPath: String?
}

/// A tool the app found, and where it came from.
struct ResolvedTool: Equatable, Sendable {
    let kind: ToolKind
    let source: ToolSource
    let url: URL
    /// The version, when it's known without running the tool (from a download folder's name or
    /// the list of bundled tools).
    let knownVersion: ToolVersion?
}

/// A version such as yt-dlp's `2026.10.26`, Deno's `2.9.8` or FFmpeg's `9.0.2`, compared number
/// by number.
struct ToolVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let components: [Int]
    let description: String

    /// Finds the first dotted number in the text, so `deno 2.9.8 (stable, release)`,
    /// `ffmpeg version 9.0.2 Copyright…`, `v2.9.8` and `2026.10.26_1` all work.
    init?(_ text: String) {
        guard let match = text.firstMatch(of: /\d+(?:\.\d+)+/) else { return nil }
        let version = String(match.output)
        description = version
        components = version.split(separator: ".").compactMap { Int($0) }
    }

    static func < (lhs: ToolVersion, rhs: ToolVersion) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = lhs.components.indices.contains(index) ? lhs.components[index] : 0
            let right = rhs.components.indices.contains(index) ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    static func == (lhs: ToolVersion, rhs: ToolVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    func hash(into hasher: inout Hasher) {
        var trimmed = components
        while trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
    }

    /// yt-dlp's nightly builds add the time to the date (`2026.11.20.232845`); stable releases
    /// are a date alone.
    var isNightlyYtDlp: Bool { components.count > 3 }
}

/// The JavaScript runtimes yt-dlp can use to read YouTube, and the oldest version of each it
/// accepts. yt-dlp quietly skips a runtime that's too old, so Nab checks first.
enum JavaScriptRuntime: String, CaseIterable, Sendable {
    case deno
    case node
    case bun
    case quickjs

    /// The runtime a file is, from its name: `deno`, `node`, `node22`, `bun`, `qjs`.
    init?(fileName: String) {
        let name = fileName.lowercased()
        if name.hasPrefix("deno") {
            self = .deno
        } else if name.hasPrefix("node") {
            self = .node
        } else if name.hasPrefix("bun") {
            self = .bun
        } else if name.hasPrefix("qjs") || name.hasPrefix("quickjs") {
            self = .quickjs
        } else {
            return nil
        }
    }

    var displayName: String {
        switch self {
        case .deno: "Deno"
        case .node: "Node"
        case .bun: "Bun"
        case .quickjs: "QuickJS"
        }
    }

    /// From yt-dlp's `utils/_jsruntime.py`. QuickJS names its versions by date and has no
    /// `--version`, so it isn't checked.
    var minimumVersion: ToolVersion? {
        switch self {
        case .deno: ToolVersion("2.3.0")
        case .node: ToolVersion("22.0.0")
        case .bun: ToolVersion("1.2.11")
        case .quickjs: nil
        }
    }

    private static let sitesThatNeedOne = ["youtube.com", "youtu.be", "youtube-nocookie.com"]

    /// Whether yt-dlp needs a JavaScript runtime to read a link fully: YouTube's, today.
    static func isNeeded(for link: String) -> Bool {
        guard let host = URL(string: link)?.host()?.lowercased() else { return false }
        return sitesThatNeedOne.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The same, from the extractor that read a link (`Youtube`, `YoutubeTab`).
    static func isNeeded(forExtractor extractor: String?) -> Bool {
        extractor?.lowercased().hasPrefix("youtube") == true
    }
}

/// What Nab needs from FFmpeg.
enum FFmpegRequirements {
    /// The encoders Nab's conversions (`VideoConversion`) and audio formats (`AudioOutput`) use.
    /// A minimal FFmpeg without them fails halfway through a download.
    static let encoders = ["h264_videotoolbox", "libvpx-vp9", "libopus", "libmp3lame", "aac", "alac", "flac"]

    /// The encoder names in what `ffmpeg -encoders` prints: a line such as
    /// ` V....D h264_videotoolbox    VideoToolbox H.264 Encoder` after a line of dashes.
    static func encoderNames(in listing: String) -> Set<String> {
        var names: Set<String> = []
        var isPastHeader = false
        for line in listing.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if !isPastHeader {
                isPastHeader = words.first.map { $0.allSatisfy { $0 == "-" } } ?? false
                continue
            }
            if words.count >= 2 { names.insert(String(words[1])) }
        }
        return names
    }
}

/// Which yt-dlp builds to follow.
enum UpdateChannel: String, CaseIterable, Identifiable, Sendable {
    case stable
    case nightly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stable: "Stable"
        case .nightly: "Nightly"
        }
    }

    var repository: String {
        switch self {
        case .stable: "yt-dlp/yt-dlp"
        case .nightly: "yt-dlp/yt-dlp-nightly-builds"
        }
    }

    var latestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }
}

/// The tool versions this copy of the app was built with: `BundledTools.json`, which the build
/// scripts read too. It pins each download to a SHA-256, so a download the app makes for a
/// pinned tool is checked against a hash shipped inside the signed app.
struct BundledToolManifest: Decodable, Sendable {
    struct Download: Decodable, Sendable {
        let url: URL
        let sha256: String
    }

    struct YtDlp: Decodable, Sendable {
        let version: String
        let url: URL
        let sha256: String
    }

    struct Deno: Decodable, Sendable {
        let version: String
        let arm64: Download
        let x86_64: Download

        /// The download for the processor this copy of the app runs on.
        var forThisMac: Download {
            #if arch(arm64)
            arm64
            #else
            x86_64
            #endif
        }
    }

    let ytDlp: YtDlp
    let deno: Deno

    static func load(from bundle: Bundle = .main) -> BundledToolManifest? {
        guard let url = bundle.url(forResource: "BundledTools", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BundledToolManifest.self, from: data)
    }
}

/// A release on GitHub, as the REST API describes it.
struct GitHubRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let browserDownloadURL: URL

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let assets: [Asset]
    let draft: Bool?
    let prerelease: Bool?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
        case draft
        case prerelease
    }

    /// A finished release: not a draft or a pre-release.
    var isStable: Bool {
        draft != true && prerelease != true
    }

    func asset(named name: String) -> Asset? {
        assets.first { $0.name == name }
    }
}

/// A formula as Homebrew's public API describes it.
struct HomebrewFormulaInfo: Decodable, Sendable {
    struct Versions: Decodable, Sendable {
        let stable: String
    }

    let name: String
    let versions: Versions
}

enum Checksums {
    /// Reads a `sha256sum`-style list (`<hex>  <file name>`, or `<hex> *<file name>`) into a
    /// dictionary from file name to lowercase hex.
    static func parse(_ text: String) -> [String: String] {
        var sums: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let hash = parts[0].lowercased()
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { continue }
            var name = parts[1].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            sums[name] = hash
        }
        return sums
    }

    /// The SHA-256 of a file, read in pieces so a large download doesn't sit in memory.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
