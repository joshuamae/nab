import Foundation
import Testing
@testable import Nab

/// A temporary folder laid out like a Mac with the app, its downloads and Homebrew.
struct ToolSandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "nab-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var bundledYtDlp: URL { root.appending(path: "App/Resources/yt-dlp/yt-dlp_macos") }
    var bundledFFmpeg: URL { root.appending(path: "App/Helpers/ffmpeg/ffmpeg") }
    var downloads: URL { root.appending(path: "Support/tools") }
    var homebrew: URL { root.appending(path: "homebrew") }

    var locations: ToolLocations {
        ToolLocations(bundledYtDlp: bundledYtDlp, bundledFFmpeg: bundledFFmpeg, downloads: downloads, homebrewPrefixes: [homebrew])
    }

    /// Writes a small shell script that prints `output`, standing in for a tool.
    @discardableResult
    func tool(at url: URL, printing output: String = "") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho '\(output)'\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// Installs a tool the way Homebrew does: the file in `Cellar`, a link in `bin`.
    @discardableResult
    func homebrewTool(_ name: String, formula: String, version: String) throws -> URL {
        let real = try tool(at: homebrew.appending(path: "Cellar/\(formula)/\(version)/bin/\(name)"), printing: version)
        let link = homebrew.appending(path: "bin/\(name)")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        return link
    }

    /// Zips a folder containing one stand-in tool, as a release download would be.
    func archive(named name: String, executable: String, printing output: String) throws -> URL {
        let folder = root.appending(path: "archive-src-\(UUID().uuidString)")
        try tool(at: folder.appending(path: executable), printing: output)
        try FileManager.default.createDirectory(at: folder.appending(path: "_internal"), withIntermediateDirectories: true)
        try "data".write(to: folder.appending(path: "_internal/data.txt"), atomically: true, encoding: .utf8)
        let zip = root.appending(path: name)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, zip.path]
        try process.run()
        process.waitUntilExit()
        return zip
    }

    static func manifest(ytDlp: String = "2026.10.26", denoURL: String = "https://example.com/deno.zip", denoSHA: String = String(repeating: "0", count: 64)) throws -> BundledToolManifest {
        let json = """
        {"ytDlp": {"version": "\(ytDlp)", "url": "https://example.com/yt-dlp_macos.zip", "sha256": "\(String(repeating: "0", count: 64))"},
         "deno": {"version": "2.9.8",
                  "arm64": {"url": "\(denoURL)", "sha256": "\(denoSHA)"},
                  "x86_64": {"url": "\(denoURL)", "sha256": "\(denoSHA)"}}}
        """
        return try JSONDecoder().decode(BundledToolManifest.self, from: Data(json.utf8))
    }
}

/// Stands in for the network: known answers for known URLs, nothing else.
struct StubFetcher: ToolFetching {
    var data: [URL: Data] = [:]
    var files: [URL: URL] = [:]

    func data(from url: URL) async throws -> Data {
        guard let data = data[url] else { throw URLError(.fileDoesNotExist) }
        return data
    }

    func download(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let file = files[url] else { throw URLError(.fileDoesNotExist) }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: file, to: destination)
        progress(1)
    }
}

struct ToolVersionTests {
    @Test(arguments: [
        ("2026.10.26", "2026.10.26"),
        ("deno 2.9.8 (stable, release, aarch64-apple-darwin)", "2.9.8"),
        ("ffmpeg version 9.0.2 Copyright (c) 2000-2026", "9.0.2"),
        ("v22.11.0", "22.11.0"),
        ("2026.10.26_1", "2026.10.26"),
    ])
    func findsTheVersionInWhatAToolPrints(text: String, version: String) {
        #expect(ToolVersion(text)?.description == version)
    }

    @Test func comparesNumberByNumber() throws {
        let older = try #require(ToolVersion("2026.9.30"))
        let newer = try #require(ToolVersion("2026.10.1"))
        let nightly = try #require(ToolVersion("2026.10.1.233412"))
        #expect(older < newer)
        #expect(newer < nightly)
        #expect(ToolVersion("2.9") == ToolVersion("2.9.0"))
        #expect(ToolVersion("no version here") == nil)
    }
}

struct ChecksumTests {
    @Test func readsAChecksumList() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "B", count: 64)
        let sums = Checksums.parse("""
        \(a)  yt-dlp_macos.zip
        \(b) *yt-dlp.exe
        not a checksum line
        1234  too-short.zip
        """)
        #expect(sums == ["yt-dlp_macos.zip": a, "yt-dlp.exe": b.lowercased()])
    }

    @Test func hashesAFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "nab-sha-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Checksums.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

struct ToolSetTests {
    private func tools(ffmpeg: String? = nil, runtime: String? = nil) -> ToolSet {
        ToolSet(
            ytDlp: URL(filePath: "/app/yt-dlp_macos"),
            ffmpeg: ffmpeg.map { URL(filePath: $0) },
            javaScriptRuntime: runtime.map { URL(filePath: $0) },
            environment: [:]
        )
    }

    @Test func pointsYtDlpAtExactlyTheChosenTools() {
        // --ignore-config comes first, so the person's yt-dlp config file can't change a
        // download without showing up in Nab.
        #expect(tools(ffmpeg: "/app/Helpers/ffmpeg/ffmpeg", runtime: "/support/deno/2.9.8/deno").toolArguments == [
            "--ignore-config",
            "--ffmpeg-location", "/app/Helpers/ffmpeg/ffmpeg",
            "--no-js-runtimes", "--js-runtimes", "deno:/support/deno/2.9.8/deno",
        ])
        #expect(tools(runtime: "/opt/homebrew/bin/node").toolArguments == ["--ignore-config", "--no-js-runtimes", "--js-runtimes", "node:/opt/homebrew/bin/node"])
        #expect(tools().toolArguments == ["--ignore-config"])
        #expect(tools(runtime: "/usr/local/bin/something").toolArguments == ["--ignore-config"])
    }

    @Test func passesToolArgumentsBeforeTheLink() async throws {
        let sandbox = try ToolSandbox()
        // The stand-in echoes its arguments to standard error and fails, so the failure log shows
        // exactly what yt-dlp was given.
        let script = try sandbox.tool(at: sandbox.root.appending(path: "yt-dlp"))
        try "#!/bin/sh\necho \"$@\" >&2\nexit 1\n".write(to: script, atomically: true, encoding: .utf8)
        let client = YtDlpClient(tools: ToolSet(
            ytDlp: script,
            ffmpeg: URL(filePath: "/app/ffmpeg"),
            javaScriptRuntime: URL(filePath: "/support/deno"),
            environment: ["PATH": "/usr/bin:/bin"]
        ))
        do {
            _ = try await client.analyze("https://example.com/video")
            Issue.record("Expected the stand-in to fail")
        } catch let failure as YtDlpFailure {
            let log = failure.log.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(log.hasPrefix("--ignore-config --ffmpeg-location /app/ffmpeg --no-js-runtimes --js-runtimes deno:/support/deno --dump-single-json"))
            #expect(log.hasSuffix("-- https://example.com/video"))
        }
    }
}

struct ToolLocatorTests {
    @Test func prefersTheNewerOfTheBundledAndDownloadedYtDlp() throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp)
        let locator = ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26"))

        #expect(locator.builtIn(.ytDlp)?.url == sandbox.bundledYtDlp)
        #expect(locator.builtIn(.ytDlp)?.knownVersion?.description == "2026.10.26")

        try sandbox.tool(at: sandbox.downloads.appending(path: "yt-dlp/2026.01.01/yt-dlp_macos"))
        #expect(locator.builtIn(.ytDlp)?.url == sandbox.bundledYtDlp)

        let newer = try sandbox.tool(at: sandbox.downloads.appending(path: "yt-dlp/2026.11.05/yt-dlp_macos"))
        #expect(locator.builtIn(.ytDlp)?.url == newer)
        #expect(locator.builtIn(.ytDlp)?.source == .builtIn)
    }

    @Test func findsHomebrewCopiesOnlyInsideItsCellar() throws {
        let sandbox = try ToolSandbox()
        let ytDlp = try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.10.20")
        try sandbox.homebrewTool("node", formula: "node", version: "22.11.0")
        // Another installer's file in the same bin folder isn't Homebrew's.
        try sandbox.tool(at: sandbox.homebrew.appending(path: "bin/ffmpeg"))
        let locator = ToolLocator(locations: sandbox.locations, manifest: nil)

        #expect(locator.homebrew(.ytDlp) == ResolvedTool(kind: .ytDlp, source: .homebrew, url: ytDlp, knownVersion: ToolVersion("2026.10.20")))
        #expect(locator.homebrew(.javaScript)?.url.lastPathComponent == "node")
        #expect(locator.homebrew(.ffmpeg) == nil)
    }

    @Test func fallsBackWhenTheChosenCopyIsMissing() throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp)
        try sandbox.tool(at: sandbox.bundledFFmpeg)
        let custom = try sandbox.tool(at: sandbox.root.appending(path: "mine/yt-dlp"))
        let locator = ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest())

        #expect(locator.resolve(.ytDlp, choice: ToolChoice(source: .homebrew))?.source == .builtIn)
        #expect(locator.resolve(.ytDlp, choice: ToolChoice(source: .custom, customPath: custom.path))?.url == custom)
        #expect(locator.resolve(.ytDlp, choice: ToolChoice(source: .custom, customPath: "/nonexistent/yt-dlp"))?.source == .builtIn)
        // No built-in Deno yet (it's downloaded on first launch) and no Homebrew: nothing.
        #expect(locator.resolve(.javaScript, choice: ToolChoice()) == nil)
    }

    @Test func fallsBackToHomebrewWhenTheAppHasNoTools() throws {
        // A development build before scripts/fetch-tools.sh has run.
        let sandbox = try ToolSandbox()
        try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.10.20")
        let locator = ToolLocator(locations: sandbox.locations, manifest: nil)
        #expect(locator.resolve(.ytDlp, choice: ToolChoice())?.source == .homebrew)
    }

    @Test func buildsAShortPathFromTheChosenTools() throws {
        let sandbox = try ToolSandbox()
        let locator = ToolLocator(locations: sandbox.locations, manifest: nil)
        let tools = try #require(locator.toolSet(for: [
            .ytDlp: ResolvedTool(kind: .ytDlp, source: .builtIn, url: URL(filePath: "/app/yt-dlp/yt-dlp_macos"), knownVersion: nil),
            .ffmpeg: ResolvedTool(kind: .ffmpeg, source: .homebrew, url: URL(filePath: "/opt/homebrew/bin/ffmpeg"), knownVersion: nil),
        ]))
        #expect(tools.environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin:/app/yt-dlp:/opt/homebrew/bin")
        #expect(tools.javaScriptRuntime == nil)
        #expect(locator.toolSet(for: [:]) == nil)
    }
}

struct DownloadedToolStoreTests {
    @Test func keepsTheNewestTwoVersions() throws {
        let sandbox = try ToolSandbox()
        let store = DownloadedToolStore(root: sandbox.downloads)
        for version in ["2026.08.01", "2026.10.26", "2026.09.15"] {
            try sandbox.tool(at: sandbox.downloads.appending(path: "yt-dlp/\(version)/yt-dlp_macos"))
        }
        // Folders that aren't versions, or have no tool in them, are ignored.
        try FileManager.default.createDirectory(at: sandbox.downloads.appending(path: "yt-dlp/.staging"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sandbox.downloads.appending(path: "yt-dlp/2027.01.01"), withIntermediateDirectories: true)

        #expect(store.installed(.ytDlp).map(\.version.description) == ["2026.10.26", "2026.09.15", "2026.08.01"])
        store.prune(.ytDlp)
        #expect(store.installed(.ytDlp).map(\.version.description) == ["2026.10.26", "2026.09.15"])
        #expect(store.installed(.ffmpeg).isEmpty)
    }

    @Test func removesUnfinishedDownloadsButKeepsInstalledTools() throws {
        let sandbox = try ToolSandbox()
        let store = DownloadedToolStore(root: sandbox.downloads)
        try sandbox.tool(at: sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        let partial = store.staging.appending(path: "\(UUID().uuidString)/deno.zip")
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("half a zip".utf8).write(to: partial)

        store.removeUnfinishedDownloads()
        #expect(!FileManager.default.fileExists(atPath: store.staging.path))
        #expect(store.newest(.javaScript)?.version.description == "2.9.8")
    }
}

struct ToolInstallerTests {
    private let archiveURL = URL(string: "https://example.com/yt-dlp_macos.zip")!

    private func installer(_ sandbox: ToolSandbox, serving zip: URL) -> ToolInstaller {
        ToolInstaller(fetcher: StubFetcher(files: [archiveURL: zip]), store: DownloadedToolStore(root: sandbox.downloads))
    }

    @Test func installsACheckedDownload() async throws {
        let sandbox = try ToolSandbox()
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2026.11.05")
        let installed = try await installer(sandbox, serving: zip)
            .install(.ytDlp, version: "2026.11.05", archive: archiveURL, sha256: try Checksums.sha256(of: zip))

        #expect(installed == sandbox.downloads.appending(path: "yt-dlp/2026.11.05/yt-dlp_macos"))
        #expect(FileManager.default.fileExists(atPath: sandbox.downloads.appending(path: "yt-dlp/2026.11.05/_internal/data.txt").path))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: sandbox.downloads.appending(path: ".staging").path)) ?? []
        #expect(leftovers.isEmpty)
    }

    @Test func refusesADownloadWithTheWrongChecksum() async throws {
        let sandbox = try ToolSandbox()
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2026.11.05")
        await #expect(throws: ToolInstallError.checksumMismatch(file: "yt-dlp_macos.zip")) {
            _ = try await installer(sandbox, serving: zip)
                .install(.ytDlp, version: "2026.11.05", archive: archiveURL, sha256: String(repeating: "0", count: 64))
        }
        #expect(DownloadedToolStore(root: sandbox.downloads).installed(.ytDlp).isEmpty)
    }

    @Test func refusesAToolThatReportsTheWrongVersion() async throws {
        let sandbox = try ToolSandbox()
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2025.01.01")
        await #expect(throws: (any Error).self) {
            _ = try await installer(sandbox, serving: zip)
                .install(.ytDlp, version: "2026.11.05", archive: archiveURL, sha256: try Checksums.sha256(of: zip))
        }
        #expect(DownloadedToolStore(root: sandbox.downloads).installed(.ytDlp).isEmpty)
    }
}

struct YtDlpReleasesTests {
    private let zipURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/yt-dlp_macos.zip")!
    private let sumsURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/SHA2-256SUMS")!

    private func releaseJSON(assets: [(String, URL)]) -> Data {
        let list = assets.map { #"{"name": "\#($0.0)", "browser_download_url": "\#($0.1.absoluteString)"}"# }
        return Data(#"{"tag_name": "2026.11.05", "assets": [\#(list.joined(separator: ","))]}"#.utf8)
    }

    @Test func findsTheMacDownloadAndItsChecksum() async throws {
        let hash = String(repeating: "c", count: 64)
        let fetcher = StubFetcher(data: [
            UpdateChannel.stable.latestReleaseURL: releaseJSON(assets: [("yt-dlp_macos.zip", zipURL), ("SHA2-256SUMS", sumsURL)]),
            sumsURL: Data("\(String(repeating: "d", count: 64))  yt-dlp.exe\n\(hash)  yt-dlp_macos.zip\n".utf8),
        ])
        let release = try await YtDlpReleases(fetcher: fetcher).latest(.stable)
        #expect(release == YtDlpReleases.Release(version: try #require(ToolVersion("2026.11.05")), archive: zipURL, sha256: hash))
    }

    @Test func refusesAReleaseWithoutChecksums() async throws {
        let fetcher = StubFetcher(data: [
            UpdateChannel.nightly.latestReleaseURL: releaseJSON(assets: [("yt-dlp_macos.zip", zipURL)]),
        ])
        await #expect(throws: ToolInstallError.missingAsset("SHA2-256SUMS")) {
            _ = try await YtDlpReleases(fetcher: fetcher).latest(.nightly)
        }
    }

    @Test func followsTheNightlyRepository() {
        #expect(UpdateChannel.nightly.latestReleaseURL.absoluteString == "https://api.github.com/repos/yt-dlp/yt-dlp-nightly-builds/releases/latest")
    }

    @Test func readsHomebrewsCellarPath() throws {
        let sandbox = try ToolSandbox()
        let link = try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.10.26_1")
        let entry = try #require(Homebrew.cellarEntry(of: link, prefix: sandbox.homebrew))
        #expect(entry.formula == "yt-dlp")
        #expect(entry.version == "2026.10.26_1")
        #expect(Homebrew.cellarEntry(of: URL(filePath: "/usr/bin/true"), prefix: sandbox.homebrew) == nil)
    }
}

/// Choosing sources and updating, through the view model, with the network stood in for.
@MainActor
struct ToolsViewModelTests {
    private let releaseURL = UpdateChannel.stable.latestReleaseURL
    private let zipURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/yt-dlp_macos.zip")!
    private let sumsURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/SHA2-256SUMS")!

    @Test func usesBuiltInToolsByDefaultAndRemembersAChoice() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.10.20")
        let store = MemorySettings()
        let locator = ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest())
        let tools = ToolsViewModel(locator: locator, fetcher: StubFetcher(), defaults: store)
        tools.keepsYtDlpUpdated = false
        await tools.start()

        #expect(tools.resolved[.ytDlp]?.source == .builtIn)
        #expect(tools.homebrewCopies[.ytDlp]?.knownVersion?.description == "2026.10.20")

        var changes: [Bool] = []
        tools.onChange = { changes.append($0) }
        tools.setSource(.homebrew, for: .ytDlp)
        #expect(tools.toolSet?.ytDlp == sandbox.homebrew.appending(path: "bin/yt-dlp"))
        #expect(changes == [true])
        #expect(tools.fallbackNote(for: .ytDlp) == nil)

        #expect(tools.canUpdateYtDlp)

        let reopened = ToolsViewModel(locator: locator, fetcher: StubFetcher(), defaults: store)
        #expect(reopened.choice(for: .ytDlp).source == .homebrew)
    }

    @Test func explainsAFallback() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let locator = ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest())
        let tools = ToolsViewModel(locator: locator, fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        await tools.start()
        tools.setSource(.homebrew, for: .ytDlp)
        #expect(tools.resolved[.ytDlp]?.source == .builtIn)
        #expect(tools.fallbackNote(for: .ytDlp) == "Homebrew's yt-dlp wasn't found, so the built-in one is used.")
    }

    @Test func updatesTheBuiltInYtDlp() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2026.11.05")
        let release = #"{"tag_name": "2026.11.05", "assets": [{"name": "yt-dlp_macos.zip", "browser_download_url": "\#(zipURL.absoluteString)"}, {"name": "SHA2-256SUMS", "browser_download_url": "\#(sumsURL.absoluteString)"}]}"#
        let fetcher = StubFetcher(
            data: [releaseURL: Data(release.utf8), sumsURL: Data("\(try Checksums.sha256(of: zip))  yt-dlp_macos.zip\n".utf8)],
            files: [zipURL: zip]
        )
        let locator = ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26"))
        let tools = ToolsViewModel(locator: locator, fetcher: fetcher, defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        await tools.start()

        var changes: [Bool] = []
        tools.onChange = { changes.append($0) }
        #expect(await tools.updateYtDlp())
        #expect(tools.ytDlpActivity == .updated("2026.11.05"))
        #expect(tools.resolved[.ytDlp]?.url == sandbox.downloads.appending(path: "yt-dlp/2026.11.05/yt-dlp_macos"))
        #expect(changes == [true])

        // Already current: nothing more to do.
        #expect(await tools.updateYtDlp() == false)
        #expect(tools.ytDlpActivity == .upToDate)
    }

    @Test func leavesAChosenFileAlone() async throws {
        let sandbox = try ToolSandbox()
        let mine = try sandbox.tool(at: sandbox.root.appending(path: "mine/yt-dlp"), printing: "2020.01.01")
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: nil), fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        tools.setCustomTool(mine, for: .ytDlp)
        await tools.start()
        #expect(tools.resolved[.ytDlp]?.source == .custom)
        #expect(!tools.canUpdateYtDlp)
        #expect(await tools.updateYtDlp() == false)
    }

    @Test func downloadsDenoOnFirstLaunch() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let denoURL = URL(string: "https://example.com/deno.zip")!
        let zip = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        let manifest = try ToolSandbox.manifest(denoURL: denoURL.absoluteString, denoSHA: try Checksums.sha256(of: zip))
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: manifest),
            fetcher: StubFetcher(files: [denoURL: zip]),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        await tools.start()
        #expect(tools.isSettingUpJavaScript)
        await tools.waitForSetup()

        #expect(!tools.isSettingUpJavaScript)
        #expect(tools.javaScriptActivity == .updated("2.9.8"))
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(tools.toolSet?.toolArguments.contains("deno:" + sandbox.downloads.appending(path: "deno/2.9.8/deno").path) == true)
    }

    @Test func explainsHomebrewsRuntimeOnlyOnceTheDenoDownloadEnds() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        try sandbox.homebrewTool("node", formula: "node", version: "24.1.0")
        // The stub network has no Deno, so the download fails.
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        await tools.start()
        #expect(tools.isSettingUpJavaScript)
        #expect(tools.resolved[.javaScript]?.source == .homebrew)
        #expect(tools.fallbackNote(for: .javaScript) == nil)

        await tools.waitForSetup()
        #expect(tools.fallbackNote(for: .javaScript) == "Deno isn't downloaded yet, so Homebrew's is used.")
    }

    @Test func startsByRemovingUnfinishedDownloads() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let store = DownloadedToolStore(root: sandbox.downloads)
        try FileManager.default.createDirectory(at: store.staging.appending(path: UUID().uuidString), withIntermediateDirectories: true)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: nil),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        await tools.start()
        #expect(!FileManager.default.fileExists(atPath: store.staging.path))
    }

    // MARK: The daily yt-dlp check

    /// A sandbox whose built-in yt-dlp is 2026.10.26, and a network that offers 2026.11.05.
    private func newerYtDlpOnline() throws -> (ToolSandbox, StubFetcher) {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2026.11.05")
        let release = #"{"tag_name": "2026.11.05", "assets": [{"name": "yt-dlp_macos.zip", "browser_download_url": "\#(zipURL.absoluteString)"}, {"name": "SHA2-256SUMS", "browser_download_url": "\#(sumsURL.absoluteString)"}]}"#
        let fetcher = StubFetcher(
            data: [releaseURL: Data(release.utf8), sumsURL: Data("\(try Checksums.sha256(of: zip))  yt-dlp_macos.zip\n".utf8)],
            files: [zipURL: zip]
        )
        return (sandbox, fetcher)
    }

    @Test func checksForANewYtDlpOnceADayWhileTheAppStaysOpen() async throws {
        let (sandbox, fetcher) = try newerYtDlpOnline()
        let store = MemorySettings()
        store.set(Date.now, forKey: ToolsViewModel.Keys.lastUpdateCheck)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")),
            fetcher: fetcher,
            defaults: store,
            updateCheckPollInterval: .milliseconds(20)
        )
        await tools.start()
        let updated = sandbox.downloads.appending(path: "yt-dlp/2026.11.05/yt-dlp_macos")

        // Checked moments ago, so several polls pass without a check.
        try await Task.sleep(for: .milliseconds(200))
        #expect(tools.ytDlpActivity == .idle)
        #expect(tools.resolved[.ytDlp]?.url != updated)

        // A day passes without the app being opened again.
        store.set(Date.now.addingTimeInterval(-25 * 60 * 60), forKey: ToolsViewModel.Keys.lastUpdateCheck)
        let deadline = ContinuousClock.now + .seconds(10)
        while tools.ytDlpActivity != .updated("2026.11.05"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(tools.ytDlpActivity == .updated("2026.11.05"))
        #expect(tools.resolved[.ytDlp]?.url == updated)
        let checked = try #require(store.object(forKey: ToolsViewModel.Keys.lastUpdateCheck) as? Date)
        #expect(Date.now.timeIntervalSince(checked) < 60)
    }

    @Test func leavesYtDlpAloneWhenAutomaticUpdatesAreOff() async throws {
        let (sandbox, fetcher) = try newerYtDlpOnline()
        let store = MemorySettings()
        store.set(Date.now.addingTimeInterval(-25 * 60 * 60), forKey: ToolsViewModel.Keys.lastUpdateCheck)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")),
            fetcher: fetcher,
            defaults: store
        )
        tools.keepsYtDlpUpdated = false
        tools.refresh()

        await tools.updateYtDlpIfDue()
        #expect(tools.ytDlpActivity == .idle)
        #expect(tools.resolved[.ytDlp]?.url == sandbox.bundledYtDlp)

        tools.keepsYtDlpUpdated = true
        await tools.updateYtDlpIfDue()
        #expect(tools.ytDlpActivity == .updated("2026.11.05"))
    }
}

struct AppEnvironmentTests {
    /// The tests run inside the app, so its startup (downloads, update checks) must stay off.
    @Test func knowsItIsHostingTests() {
        #expect(AppEnvironment.isRunningTests)
    }
}

struct UpdateSuggestionTests {
    @Test func offersAnUpdateWhenTheSiteMayHaveChanged() {
        let changed = FriendlyError.explain(log: "ERROR: [youtube] abc123: Unable to extract initial player response; please report this issue on https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template. Confirm you are on the latest version using yt-dlp -U")
        #expect(changed.title == "The site may have changed")
        #expect(changed.suggestsUpdate)
        #expect(FriendlyError.explain(log: "ERROR: unable to download video data: HTTP Error 403: Forbidden").suggestsUpdate)
        #expect(!FriendlyError.explain(log: "ERROR: [youtube] abc123: Video unavailable").suggestsUpdate)
        #expect(!FriendlyError.explain(log: "ERROR: [youtube] abc123: Private video. Sign in if you've been granted access").suggestsUpdate)
    }
}

/// Settings kept in memory. A `UserDefaults` suite would leave a file in ~/Library/Preferences
/// after every run, even after its domain is removed.
final class MemorySettings: SettingsStore {
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
