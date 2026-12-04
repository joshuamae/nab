import Foundation
import Testing
@testable import Nab

/// Link feedback and removal decisions, without starting the tools.
@MainActor
struct LibraryTests {
    private func makeLibrary() -> LibraryViewModel {
        // No tool locations are real, and start() is never called, so adding a link cannot
        // run analysis, write settings or start a tool download.
        let locations = ToolLocations(
            bundledYtDlp: nil,
            bundledFFmpeg: nil,
            downloads: URL(filePath: "/nab-library-tests/\(UUID().uuidString)/tools"),
            homebrewPrefixes: []
        )
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: locations, manifest: nil),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        return LibraryViewModel(toolbox: tools)
    }

    @Test(arguments: [
        (" \n ", "Paste or type a link first."),
        ("ftp://example.com/video", "Nab reads web links, starting with http:// or https://."),
        ("file:///tmp/video.mp4", "Nab reads web links, not files."),
        ("some plain words", "That doesn't look like a web link. Copy the address from your browser's address bar."),
        ("-o", "That doesn't look like a web link. Copy the address from your browser's address bar."),
    ])
    func explainsWhyALinkCannotBeRead(text: String, message: String) {
        #expect(LibraryViewModel.normalizedLink(text) == nil)
        #expect(LibraryViewModel.linkProblem(for: text) == message)
    }

    @Test func rejectsOptionLookingTextEvenWhenItContainsADot() {
        #expect(LibraryViewModel.normalizedLink("-oexample.com") == nil)
    }

    @Test func showsALinkProblemAndClearsItWhenALinkIsAdded() throws {
        let library = makeLibrary()
        #expect(library.toolbox.toolSet == nil)

        #expect(!library.addFromUser("not a link"))
        #expect(library.linkProblem == LibraryViewModel.linkProblem(for: "not a link"))
        #expect(library.linkFieldFocusRequest == 1)
        #expect(library.items.isEmpty)

        #expect(library.addFromUser("https://example.com/video"))
        #expect(library.linkProblem == nil)
        let item = try #require(library.items.first)
        #expect(library.items.count == 1)
        #expect(library.selectedItemID == item.id)
        #expect(item.url == "https://example.com/video")
        // With no tool set, LibraryViewModel.analyze does nothing.
        #expect(library.toolbox.toolSet == nil)
        #expect(item.phase == .analyzing)
    }

    @Test func removesAnIdleItemImmediately() throws {
        let library = makeLibrary()
        #expect(library.addFromUser("https://example.com/video"))
        let item = try #require(library.items.first)
        #expect(item.download.state == .idle)

        library.requestRemove(item)

        #expect(library.items.isEmpty)
        #expect(library.selectedItemID == nil)
        #expect(library.pendingRemoval == nil)
    }

    @Test func waitsForConfirmationBeforeRemovingARunningDownload() throws {
        let library = makeLibrary()
        #expect(library.addFromUser("https://example.com/video"))
        let item = try #require(library.items.first)
        item.download.begin(expectedStreams: [], isPlaylist: false)
        #expect(library.runningDownloadCount == 1)

        library.requestRemove(item)

        #expect(library.items.map(\.id) == [item.id])
        #expect(library.selectedItemID == item.id)
        #expect(library.pendingRemoval?.id == item.id)

        library.confirmPendingRemoval()

        #expect(library.items.isEmpty)
        #expect(library.selectedItemID == nil)
        #expect(library.pendingRemoval == nil)
        #expect(library.runningDownloadCount == 0)
    }

    // MARK: Updating yt-dlp after a failed download

    @Test func offersAnUpdateOnlyWhenItIsTheLikelyFixAndNabMayUpdateYtDlp() async throws {
        let refused = FriendlyError.explain(log: "ERROR: unable to download video data: HTTP Error 403: Forbidden")
        let unavailable = FriendlyError.explain(log: "ERROR: [youtube] abc123: Video unavailable")

        let library = makeLibrary()
        #expect(library.offersYtDlpUpdate(for: refused))
        #expect(!library.offersYtDlpUpdate(for: unavailable))

        let sandbox = try ToolSandbox()
        let mine = try sandbox.tool(at: sandbox.root.appending(path: "mine/yt-dlp"), printing: "2020.01.01")
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: nil), fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        tools.setCustomTool(mine, for: .ytDlp)
        await tools.start()
        // A file the person chose is never updated, so it isn't offered.
        #expect(!LibraryViewModel(toolbox: tools).offersYtDlpUpdate(for: refused))
    }

    @Test func updatesYtDlpAfterAFailedDownloadThenDownloadsAgain() async throws {
        let sandbox = try ToolSandbox()
        // The built-in yt-dlp reports its version but fails every download, as when a site changed.
        try failingYtDlp(at: sandbox.bundledYtDlp, version: "2026.10.26")
        // Deno is there, as it is once the app has run, so the failure isn't put down to a
        // missing JavaScript runtime (offersDenoWhenADownloadFailsWithoutARuntime covers that).
        try sandbox.tool(at: sandbox.downloads.appending(path: "deno/2.9.8/deno"), printing: "deno 2.9.8 (stable, release)")
        // The newer one succeeds.
        let zip = try sandbox.archive(named: "yt-dlp_macos.zip", executable: "yt-dlp_macos", printing: "2026.11.05")
        let zipURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/yt-dlp_macos.zip")!
        let sumsURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.11.05/SHA2-256SUMS")!
        let release = #"{"tag_name": "2026.11.05", "assets": [{"name": "yt-dlp_macos.zip", "browser_download_url": "\#(zipURL.absoluteString)"}, {"name": "SHA2-256SUMS", "browser_download_url": "\#(sumsURL.absoluteString)"}]}"#
        let fetcher = StubFetcher(
            data: [
                UpdateChannel.stable.latestReleaseURL: Data(release.utf8),
                sumsURL: Data("\(try Checksums.sha256(of: zip))  yt-dlp_macos.zip\n".utf8),
            ],
            files: [zipURL: zip]
        )
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")),
            fetcher: fetcher,
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        let library = LibraryViewModel(toolbox: tools)

        // Added before the tools load, so the stand-in yt-dlp isn't asked to read the link.
        #expect(library.addFromUser("https://www.youtube.com/watch?v=abc123"))
        let item = try #require(library.items.first)
        let report = try Fixtures.report()
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        item.options?.folder = sandbox.root.appending(path: "Downloads")
        await tools.start()

        library.startDownload(item)
        try await waitUntilStopped(item.download)
        guard case .failed(let error) = item.download.state else {
            Issue.record("Expected the download to fail, but it ended as \(item.download.state)")
            return
        }
        #expect(error.title == "The site refused the download")
        #expect(library.offersYtDlpUpdate(for: error))

        await library.updateYtDlpAndDownloadAgain(item)

        #expect(tools.ytDlpActivity == .updated("2026.11.05"))
        #expect(tools.toolSet?.ytDlp == sandbox.downloads.appending(path: "yt-dlp/2026.11.05/yt-dlp_macos"))
        #expect(item.download.isRunning)
        try await waitUntilStopped(item.download)
        #expect(item.download.state == .finished)

        // Already current: the failure stays, and the activity line says why nothing happened.
        item.download.begin(expectedStreams: [], isPlaylist: false)
        item.download.finish(.failed(error))
        await library.updateYtDlpAndDownloadAgain(item)
        #expect(tools.ytDlpActivity == .upToDate)
        #expect(item.download.state == .failed(error))
    }

    @Test func offersDenoWhenADownloadFailsWithoutARuntime() async throws {
        let sandbox = try ToolSandbox()
        try failingYtDlp(at: sandbox.bundledYtDlp, version: "2026.10.26")
        let denoURL = URL(string: "https://example.com/deno.zip")!
        let zip = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        // Offline at first, so the Deno download at launch fails.
        let network = SwitchableFetcher(StubFetcher(files: [denoURL: zip]))
        let tools = ToolsViewModel(
            locator: ToolLocator(
                locations: sandbox.locations,
                manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26", denoURL: denoURL.absoluteString, denoSHA: try Checksums.sha256(of: zip))
            ),
            fetcher: network,
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        let library = LibraryViewModel(toolbox: tools, settings: MemorySettings(), home: sandbox.root, environment: [:])

        // A page that embeds a YouTube video: yt-dlp hands it to YouTube's extractor. Added
        // before the tools load, so the stand-in yt-dlp isn't asked to read it.
        #expect(library.addFromUser("https://example.com/embed"))
        let item = try #require(library.items.first)
        let report = try Fixtures.report()
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        item.options?.folder = sandbox.root.appending(path: "Downloads")
        await tools.start()
        await tools.waitForSetup()
        #expect(tools.toolSet?.javaScriptRuntime == nil)

        library.startDownload(item)
        try await waitUntilStopped(item.download)
        guard case .failed(let error) = item.download.state else {
            Issue.record("Expected the download to fail, but it ended as \(item.download.state)")
            return
        }
        #expect(error.title == "YouTube needs one more download")
        #expect(error.fix == .getJavaScriptRuntime)
        // A newer yt-dlp wouldn't help without a runtime, so it isn't offered.
        #expect(!library.offersYtDlpUpdate(for: error))

        network.isOnline = true
        await library.getJavaScriptRuntimeAndDownloadAgain(item)
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(item.download.isRunning)
        try await waitUntilStopped(item.download)

        // With Deno there, the same failure is explained as what it is.
        guard case .failed(let again) = item.download.state else {
            Issue.record("Expected the download to fail again, but it ended as \(item.download.state)")
            return
        }
        #expect(again.title == "The site refused the download")
        #expect(library.offersYtDlpUpdate(for: again))
    }

    /// A stand-in yt-dlp that answers `--version` and fails anything else with a 403.
    private func failingYtDlp(at url: URL, version: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        case "$*" in *--version*) echo '\(version)'; exit 0 ;; esac
        echo 'ERROR: unable to download video data: HTTP Error 403: Forbidden' >&2
        exit 1

        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func waitUntilStopped(_ download: DownloadViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while download.isRunning {
            guard ContinuousClock.now < deadline else {
                Issue.record("The download didn't end within 10 seconds")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
