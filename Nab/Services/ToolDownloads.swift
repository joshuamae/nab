import Foundation

enum ToolInstallError: LocalizedError, Equatable {
    case notDownloadable(ToolKind)
    case missingAsset(String)
    case checksumMismatch(file: String)
    case brokenDownload(String)
    case homebrewMissing
    case homebrewFailed(String)

    var errorDescription: String? {
        switch self {
        case .notDownloadable(let kind):
            "\(kind.displayName) can't be downloaded by the app."
        case .missingAsset(let name):
            "The release doesn't include \(name)."
        case .checksumMismatch(let file):
            "\(file) didn't match its published checksum, so it wasn't used."
        case .brokenDownload(let detail):
            "The downloaded tool didn't run. \(detail)"
        case .homebrewMissing:
            "Homebrew wasn't found."
        case .homebrewFailed(let message):
            message.isEmpty ? "Homebrew couldn't update it." : message
        }
    }
}

/// Network access for tool downloads, behind a protocol so tests can stand in for it.
protocol ToolFetching: Sendable {
    func data(from url: URL) async throws -> Data
    func download(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws
}

struct URLSessionToolFetcher: ToolFetching {
    func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("Nab", forHTTPHeaderField: "User-Agent")
        if url.host() == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, url: url)
        return data
    }

    func download(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var request = URLRequest(url: url)
        request.setValue("Nab", forHTTPHeaderField: "User-Agent")
        let box = DownloadBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let task = URLSession.shared.downloadTask(with: request) { location, response, error in
                    defer { box.finish() }
                    do {
                        if let error { throw error }
                        try Self.check(response, url: url)
                        guard let location else { throw URLError(.cannotOpenFile) }
                        // The temporary file disappears when this handler returns, so move it now.
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.moveItem(at: location, to: destination)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.start(task, progress: progress)
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func check(_ response: URLResponse?, url: URL) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "\(url.host() ?? "The server") answered with HTTP \(http.statusCode).",
            ])
        }
    }
}

/// Holds a download task and its progress observation for as long as the download runs.
private final class DownloadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?
    private var isCancelled = false

    func start(_ task: URLSessionDownloadTask, progress: @escaping @Sendable (Double) -> Void) {
        lock.withLock {
            self.task = task
            observation = task.progress.observe(\.fractionCompleted) { value, _ in
                progress(value.fractionCompleted)
            }
            if isCancelled { task.cancel() }
        }
        task.resume()
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            task?.cancel()
        }
    }

    func finish() {
        lock.withLock {
            observation?.invalidate()
            observation = nil
        }
    }
}

/// Downloads a zipped tool, checks it, and installs it into Application Support.
///
/// Each step can stop the install: the SHA-256 must match, the archive must unpack, and the
/// tool must run and report the expected version. Only then does it replace anything.
struct ToolInstaller: Sendable {
    let fetcher: any ToolFetching
    let store: DownloadedToolStore

    @concurrent
    func install(
        _ kind: ToolKind,
        version: String,
        archive: URL,
        sha256: String,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        guard let executableName = DownloadedToolStore.executableName(for: kind) else {
            throw ToolInstallError.notDownloadable(kind)
        }
        let fileManager = FileManager.default
        let staging = store.staging.appending(path: UUID().uuidString)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        let zip = staging.appending(path: archive.lastPathComponent)
        try await fetcher.download(from: archive, to: zip, progress: progress)
        try Task.checkCancellation()
        guard try Checksums.sha256(of: zip) == sha256.lowercased() else {
            throw ToolInstallError.checksumMismatch(file: archive.lastPathComponent)
        }

        let unpacked = staging.appending(path: "unpacked")
        let unzip = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/ditto"),
            arguments: ["-x", "-k", zip.path, unpacked.path],
            environment: ["PATH": "/usr/bin:/bin"]
        )
        guard unzip.status == 0 else { throw ToolInstallError.brokenDownload(unzip.errorOutput) }

        let executable = unpacked.appending(path: executableName)
        guard fileManager.fileExists(atPath: executable.path) else {
            throw ToolInstallError.brokenDownload("\(executableName) wasn't in the download.")
        }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let check = try await ProcessRunner.run(executable, arguments: ["--version"], environment: ["PATH": "/usr/bin:/bin"])
        let reported = String(decoding: check.output, as: UTF8.self)
        guard check.status == 0, let expected = ToolVersion(version), ToolVersion(reported) == expected else {
            throw ToolInstallError.brokenDownload(check.errorOutput.isEmpty ? reported : check.errorOutput)
        }

        let installed = try store.install(kind, unpacked: unpacked, version: expected.description)
        store.prune(kind)
        return installed
    }
}

/// A tool release to install: its version, its download and the download's SHA-256.
struct ToolRelease: Equatable, Sendable {
    let version: ToolVersion
    let archive: URL
    let sha256: String
}

/// Finds yt-dlp's newest release for a channel and the checksum for its Mac download.
struct YtDlpReleases: Sendable {
    static let archiveName = "yt-dlp_macos.zip"
    static let checksumsName = "SHA2-256SUMS"

    typealias Release = ToolRelease

    let fetcher: any ToolFetching

    @concurrent
    func latest(_ channel: UpdateChannel) async throws -> Release {
        let data = try await fetcher.data(from: channel.latestReleaseURL)
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let version = ToolVersion(release.tagName) else {
            throw ToolInstallError.missingAsset("a version number")
        }
        guard let archive = release.asset(named: Self.archiveName) else {
            throw ToolInstallError.missingAsset(Self.archiveName)
        }
        guard let sums = release.asset(named: Self.checksumsName) else {
            throw ToolInstallError.missingAsset(Self.checksumsName)
        }
        let list = Checksums.parse(String(decoding: try await fetcher.data(from: sums.browserDownloadURL), as: UTF8.self))
        guard let sha256 = list[Self.archiveName] else {
            throw ToolInstallError.missingAsset("a checksum for \(Self.archiveName)")
        }
        return Release(version: version, archive: archive.browserDownloadURL, sha256: sha256)
    }
}

/// Finds Deno's newest release within one major version, and the checksum for this Mac's
/// download.
///
/// Only one major version is followed: a new one can change how Deno runs scripts, so it waits
/// for a Nab release that pins it.
struct DenoReleases: Sendable {
    /// Deno publishes a release every week or two, so the latest 30 reach back months.
    static let releasesURL = URL(string: "https://api.github.com/repos/denoland/deno/releases?per_page=30")!

    /// The download for the processor this copy of the app runs on.
    static var archiveName: String {
        #if arch(arm64)
        "deno-aarch64-apple-darwin.zip"
        #else
        "deno-x86_64-apple-darwin.zip"
        #endif
    }

    let fetcher: any ToolFetching

    @concurrent
    func latest(major: Int, archiveName: String = DenoReleases.archiveName) async throws -> ToolRelease {
        let checksumName = archiveName + ".sha256sum"
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: try await fetcher.data(from: Self.releasesURL))
        // The newest stable release of that major version with this Mac's download and its
        // checksum. One published moments ago may still be uploading its files.
        let newest = releases
            .filter(\.isStable)
            .compactMap { release in ToolVersion(release.tagName).map { (version: $0, release: release) } }
            .filter { $0.version.components.first == major }
            .sorted { $0.version > $1.version }
            .lazy
            .compactMap { candidate -> (version: ToolVersion, archive: URL, checksums: URL)? in
                guard let archive = candidate.release.asset(named: archiveName),
                      let checksums = candidate.release.asset(named: checksumName) else { return nil }
                return (candidate.version, archive.browserDownloadURL, checksums.browserDownloadURL)
            }
            .first
        guard let newest else { throw ToolInstallError.missingAsset(archiveName) }
        let list = Checksums.parse(String(decoding: try await fetcher.data(from: newest.checksums), as: UTF8.self))
        guard let sha256 = list[archiveName] else {
            throw ToolInstallError.missingAsset("a checksum for \(archiveName)")
        }
        return ToolRelease(version: newest.version, archive: newest.archive, sha256: sha256)
    }
}

/// The parts of Homebrew the app uses: which formula a tool came from, the newest version
/// Homebrew offers, and `brew upgrade`.
struct Homebrew: Sendable {
    let prefix: URL
    let fetcher: any ToolFetching

    var brew: URL { prefix.appending(path: "bin/brew") }

    /// The `Cellar/<formula>/<version>` folder a Homebrew link points into, read as the
    /// formula name and version.
    static func cellarEntry(of link: URL, prefix: URL) -> (formula: String, version: String)? {
        let resolved = link.resolvingSymlinksInPath().path
        let cellar = prefix.resolvingSymlinksInPath().appending(path: "Cellar").path + "/"
        guard resolved.hasPrefix(cellar) else { return nil }
        let parts = resolved.dropFirst(cellar.count).split(separator: "/")
        guard parts.count >= 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    static func cellarVersion(of link: URL, prefix: URL) -> String? {
        cellarEntry(of: link, prefix: prefix)?.version
    }

    /// The Homebrew install a tool belongs to.
    static func owning(_ tool: URL, prefixes: [URL], fetcher: any ToolFetching) -> (Homebrew, formula: String)? {
        for prefix in prefixes {
            if let entry = cellarEntry(of: tool, prefix: prefix) {
                return (Homebrew(prefix: prefix, fetcher: fetcher), entry.formula)
            }
        }
        return nil
    }

    /// The version Homebrew currently offers, from its public API. This can trail a GitHub
    /// release by hours, so comparing against it never offers an update brew can't install yet.
    @concurrent
    func latestVersion(of formula: String) async throws -> ToolVersion? {
        let url = URL(string: "https://formulae.brew.sh/api/formula/\(formula).json")!
        let info = try JSONDecoder().decode(HomebrewFormulaInfo.self, from: try await fetcher.data(from: url))
        return ToolVersion(info.versions.stable)
    }

    @concurrent
    func upgrade(_ formula: String) async throws {
        guard FileManager.default.isExecutableFile(atPath: brew.path) else { throw ToolInstallError.homebrewMissing }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "\(prefix.path)/bin:\(prefix.path)/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        let result = try await ProcessRunner.run(brew, arguments: ["upgrade", formula], environment: environment)
        guard result.status == 0 else {
            let message = result.errorOutput
                .split(separator: "\n")
                .first { $0.hasPrefix("Error:") }
                .map(String.init) ?? result.errorOutput
            throw ToolInstallError.homebrewFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
