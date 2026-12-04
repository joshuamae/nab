import Foundation
import Testing
@testable import Nab

/// The download queue: how many run at once, the order the rest start in, and stopping.
///
/// A stand-in yt-dlp writes "start NAME" to a log and keeps running until the test creates
/// `release-NAME`, so each test decides exactly when each download ends. NAME is the last
/// part of the download's folder.
@MainActor
struct DownloadQueueTests {
    private let sandbox: ToolSandbox
    private let settings = MemorySettings()

    init() throws {
        sandbox = try ToolSandbox()
        try FileManager.default.createDirectory(at: sandbox.bundledYtDlp.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        case "$*" in *--version*) echo '2026.10.26'; exit 0 ;; esac
        # Stop is SIGINT, which a shell only acts on between commands unless it's trapped.
        trap 'exit 130' INT
        prev=""; name=""
        for arg in "$@"; do
          if [ "$prev" = "-P" ]; then name=$(basename "$arg"); fi
          prev="$arg"
        done
        echo "start $name" >> '\(log.path)'
        while [ ! -e '\(sandbox.root.path)/release-'"$name" ]; do sleep 0.02; done

        """
        try script.write(to: sandbox.bundledYtDlp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.bundledYtDlp.path)
    }

    private var log: URL { sandbox.root.appending(path: "log.txt") }

    /// A library with `names.count` read videos, each saving to a folder of its own name.
    /// The first name is added first, so it ends up at the bottom of the list.
    private func library(limit: Int, names: [String]) async throws -> (LibraryViewModel, [String: MediaItemViewModel]) {
        settings.set(limit, forKey: Preferences.downloadLimitKey)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        let library = LibraryViewModel(toolbox: tools, settings: settings)
        let report = try Fixtures.report()
        var items: [String: MediaItemViewModel] = [:]
        for name in names {
            // Added before the tools load, so the stand-in yt-dlp isn't asked to read the link.
            #expect(library.addFromUser("https://example.com/\(name)"))
            let item = try #require(library.items.first)
            item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
            item.options?.folder = sandbox.root.appending(path: name)
            items[name] = item
        }
        await tools.start()
        #expect(library.toolbox.toolSet != nil)
        return (library, items)
    }

    private func started() -> [String] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            line.hasPrefix("start ") ? String(line.dropFirst(6)) : nil
        }
    }

    private func release(_ names: String...) throws {
        for name in names {
            try Data().write(to: sandbox.root.appending(path: "release-\(name)"))
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Gave up waiting until \(what)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Lets every download end, so no stand-in keeps running after the test.
    private func finishAll(_ library: LibraryViewModel) async throws {
        library.stopAll()
        try await waitUntil("every download stopped") { library.runningDownloadCount == 0 }
    }

    @Test func runsUpToTheLimitAndStartsTheRestInOrder() async throws {
        let (library, items) = try await library(limit: 2, names: ["a", "b", "c"])
        let a = try #require(items["a"]), b = try #require(items["b"]), c = try #require(items["c"])

        library.startDownload(a)
        library.startDownload(b)
        library.startDownload(c)
        #expect(a.download.isRunning && b.download.isRunning)
        #expect(c.download.state == .queued)
        #expect(library.queueProgress == QueueProgress(running: 2, waiting: 1, fraction: 0))
        #expect(library.queueProgress?.description == "2 downloading, 1 waiting")
        try await waitUntil("a and b started") { started().count == 2 }
        #expect(Set(started()) == ["a", "b"])

        try release("b")
        try await waitUntil("b finished") { b.download.state == .finished }
        #expect(c.download.isRunning)
        #expect(a.download.isRunning)

        try release("a", "c")
        try await waitUntil("a and c finished") { a.download.state == .finished && c.download.state == .finished }
        #expect(started().last == "c")
        #expect(library.queueProgress == nil)
    }

    @Test func takesAWaitingDownloadOutOfTheQueueOrStartsItNow() async throws {
        let (library, items) = try await library(limit: 1, names: ["a", "b", "c"])
        let a = try #require(items["a"]), b = try #require(items["b"]), c = try #require(items["c"])

        library.startDownload(a)
        library.startDownload(b)
        library.startDownload(c)
        #expect(library.queuedDownloadCount == 2)

        library.stopDownload(b)
        #expect(b.download.state == .idle)
        try release("a")
        try await waitUntil("c started") { started().contains("c") }
        #expect(c.download.isRunning)
        #expect(b.download.state == .idle)

        // Start Now runs a waiting download beside the others, whatever the limit.
        library.startDownload(b)
        #expect(b.download.state == .queued)
        library.startNow(b)
        #expect(b.download.isRunning)
        #expect(library.runningDownloadCount == 2)

        try release("b", "c")
        try await waitUntil("b and c finished") { library.runningDownloadCount == 0 }
        #expect(started() == ["a", "c", "b"])
    }

    @Test func downloadAllStartsEveryUndownloadedItemTopFirst() async throws {
        let (library, items) = try await library(limit: 1, names: ["a", "b", "c"])
        let a = try #require(items["a"]), b = try #require(items["b"]), c = try #require(items["c"])
        // c was added last, so it's at the top of the list.
        #expect(library.downloadableItems.map(\.url) == ["https://example.com/c", "https://example.com/b", "https://example.com/a"])

        library.downloadAll()
        #expect(c.download.isRunning)
        #expect(b.download.isQueued && a.download.isQueued)
        #expect(library.downloadableItems.isEmpty)

        try release("c", "b", "a")
        try await waitUntil("all finished") { [a, b, c].allSatisfy { $0.download.state == .finished } }
        #expect(started() == ["c", "b", "a"])
        // Finished items aren't downloaded again.
        #expect(library.downloadableItems.isEmpty)
    }

    @Test func stopAllEmptiesTheQueueBeforeStoppingWhatsRunning() async throws {
        let (library, items) = try await library(limit: 1, names: ["a", "b"])
        let a = try #require(items["a"]), b = try #require(items["b"])

        library.startDownload(a)
        library.startDownload(b)
        try await waitUntil("a started") { started() == ["a"] }

        library.stopAll()
        #expect(b.download.state == .idle)
        try await waitUntil("a stopped") { !a.download.isRunning }
        #expect(a.download.state == .cancelled)
        #expect(b.download.state == .idle)
        #expect(started() == ["a"])
    }

    @Test func startsWaitingDownloadsWhenTheLimitGoesUp() async throws {
        let (library, items) = try await library(limit: 1, names: ["a", "b"])
        let a = try #require(items["a"]), b = try #require(items["b"])

        library.startDownload(a)
        library.startDownload(b)
        #expect(b.download.isQueued)
        #expect(library.downloadLimit == 1)

        settings.set(2, forKey: Preferences.downloadLimitKey)
        library.startQueuedDownloads()
        #expect(b.download.isRunning)

        try await finishAll(library)
    }

    @Test func removingAWaitingDownloadTakesItOutOfTheQueue() async throws {
        let (library, items) = try await library(limit: 1, names: ["a", "b", "c"])
        let a = try #require(items["a"]), b = try #require(items["b"]), c = try #require(items["c"])

        library.startDownload(a)
        library.startDownload(b)
        library.startDownload(c)
        library.requestRemove(b)
        #expect(library.pendingRemoval == nil)
        #expect(!library.items.contains { $0.id == b.id })

        try release("a")
        try await waitUntil("c started") { c.download.isRunning }
        try release("c")
        try await waitUntil("c finished") { c.download.state == .finished }
        #expect(started() == ["a", "c"])
    }
}

/// The queued state of one download, without running anything.
@MainActor
struct QueuedDownloadTests {
    @Test func waitsAndCanBeTakenOutOfTheQueue() {
        let download = DownloadViewModel()
        download.enqueue()
        #expect(download.state == .queued)
        #expect(download.isActive && !download.isRunning)
        #expect(download.stage == "Waiting to start")

        download.cancel()
        #expect(download.state == .idle)
        #expect(!download.isActive)

        // A running download isn't queued again.
        download.begin(expectedStreams: [], isPlaylist: false)
        download.enqueue()
        #expect(download.state == .running)
    }

    @Test func tellsTheLibraryWhenARunEndsHoweverItEnds() {
        let download = DownloadViewModel()
        var ends: [DownloadViewModel.State] = []
        download.onFinish = { ends.append($0) }
        for state in [DownloadViewModel.State.finished, .cancelled, .failed(FriendlyError.explain(log: "ERROR: boom"))] {
            download.begin(expectedStreams: [], isPlaylist: false)
            download.finish(state)
        }
        // Ending something that wasn't running isn't an end.
        download.finish(.cancelled)
        #expect(ends.count == 3)
        #expect(ends.first == .finished)
        #expect(ends[1] == .cancelled)
    }

    @Test(arguments: [
        (2, 0, "2 downloading"),
        (1, 0, "1 downloading"),
        (0, 3, "3 waiting"),
        (1, 2, "1 downloading, 2 waiting"),
    ])
    func describesTheQueue(running: Int, waiting: Int, description: String) {
        #expect(QueueProgress(running: running, waiting: waiting, fraction: 0).description == description)
    }
}
