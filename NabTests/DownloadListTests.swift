import Foundation
import Testing
@testable import Nab

/// Keeping the download list between launches: the saved file's layout, what each download
/// comes back as, and files that can't be read.
///
/// Every test keeps its list in a temporary folder, never in the real Application Support.
@MainActor
struct DownloadListTests {
    private let folder: URL
    private let store: DownloadListStore

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "nab-list-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = DownloadListStore(file: folder.appending(path: "Support/Nab/download-list.json"))
    }

    /// A library without tools, so adding a link reads nothing and nothing downloads.
    private func makeLibrary() -> LibraryViewModel {
        let locations = ToolLocations(
            bundledYtDlp: nil,
            bundledFFmpeg: nil,
            downloads: folder.appending(path: "no-tools"),
            homebrewPrefixes: []
        )
        let tools = ToolsViewModel(locator: ToolLocator(locations: locations, manifest: nil), fetcher: StubFetcher(), defaults: MemorySettings())
        let library = LibraryViewModel(toolbox: tools, settings: MemorySettings(), home: folder, environment: [:], listStore: store)
        library.saveDelay = .milliseconds(20)
        return library
    }

    /// Adds a link and reads it with the fixture report, as if yt-dlp had answered.
    @discardableResult
    private func addRead(_ link: String, to library: LibraryViewModel, optionGroups: [YtDlpOptionGroup]? = nil) throws -> MediaItemViewModel {
        #expect(library.addFromUser(link))
        let item = try #require(library.items.first)
        let report = try Fixtures.report()
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: optionGroups)
        return item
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

    private func savedFile() -> SavedDownloadList? {
        guard let data = try? Data(contentsOf: store.file) else { return nil }
        return try? DownloadListStore.decode(data)
    }

    private static let refused = FriendlyError.explain(log: "ERROR: unable to download video data: HTTP Error 403: Forbidden")

    // MARK: The saved layout

    @Test func savedLayoutReadsBackAsItWasWritten() throws {
        let choices = SavedChoices(
            video: SavedVideoChoices(
                kind: .videoAndAudio, quality: 1080, highFrameRate: true, range: .hdr, codec: .vp9,
                audioLanguage: "en", audioOptionID: "251", container: .mkv, audioOutput: .original
            ),
            playlist: nil,
            options: SavedOptionChoices(
                subtitleIDs: ["subs:en", "auto:fr"], subtitleDelivery: .embed, convertSubtitlesToSRT: true,
                embedChapters: false, splitChapters: true, embedThumbnail: false, embedMetadata: true,
                sponsorBlock: .off, liveFromStart: false, folder: "/Users/someone/Movies",
                filenameStyle: .custom, customTemplate: "%(id)s.%(ext)s"
            ),
            allOptions: [SavedOption(flag: "--limit-rate", value: "1M"), SavedOption(flag: "--no-mtime", value: nil)]
        )
        let playlist = SavedChoices(
            video: nil,
            playlist: SavedPlaylistChoices(selectedIDs: ["a", "c"], kind: .audioOnly, maxHeight: nil, container: .mp4, audioOutput: .mp3),
            options: choices.options,
            allOptions: []
        )
        let states: [SavedDownload.State] = [.notStarted, .waiting, .downloading, .finished, .failed(error: Self.refused), .stopped]
        var items = states.map { state in
            SavedItem(
                id: UUID(), link: "https://example.com/\(state)", title: "A title",
                thumbnailURL: URL(string: "https://example.com/thumb.jpg"), statusLine: "1080p60 · MKV",
                readingError: nil, choices: choices,
                download: SavedDownload(state: state, files: ["/Users/someone/Movies/A title.mkv"])
            )
        }
        items.append(SavedItem(id: UUID(), link: "https://example.com/list", choices: playlist, download: SavedDownload(state: .notStarted)))
        items.append(SavedItem(id: UUID(), link: "https://example.com/gone", readingError: Self.refused, download: SavedDownload(state: .notStarted)))
        let command = SavedCommand(
            origin: .configFileAndPasted,
            settings: [SavedCommand.Setting(flag: "--extract-audio", spelling: "-x", value: nil), SavedCommand.Setting(flag: "--audio-format", spelling: "--audio-format", value: "mp3")],
            leftOut: [SavedCommand.LeftOut(words: "--password ••••••", reason: SavedCommand.signInReason)],
            notUnderstood: ["--made-up"],
            stoppedAt: "| tee log"
        )
        items.append(SavedItem(id: UUID(), link: "https://example.com/pasted", pendingCommand: command, download: SavedDownload(state: .notStarted)))
        let list = SavedDownloadList(items: items, selectedItemID: items[2].id)

        let data = try DownloadListStore.encode(list)
        #expect(try DownloadListStore.decode(data) == list)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == SavedDownloadList.currentVersion)
    }

    @Test func listSurvivesAReopenedLibrary() async throws {
        let movie = folder.appending(path: "Movies/Sample Film.mp4")
        try FileManager.default.createDirectory(at: movie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("movie".utf8).write(to: movie)
        let groups = try Fixtures.realOptionGroups()

        let first = makeLibrary()
        await first.restoreList()
        #expect(first.items.isEmpty)

        // Never read: there's nothing chosen for it yet.
        #expect(first.addFromUser("https://example.com/unread"))
        let finished = try addRead("https://example.com/finished", to: first, optionGroups: groups)
        let format = try #require(finished.format)
        format.tier = QualityTier(height: 720)
        format.codec = .vp9
        format.container = .mkv
        let options = try #require(finished.options)
        options.selectedSubtitleIDs = ["subs:en"]
        options.folder = folder.appending(path: "Movies")
        options.filenameStyle = .titleAndID
        let advanced = try #require(finished.advanced)
        let limitRate = try #require(advanced.entries.first { $0.id == "--limit-rate" })
        limitRate.value = "1M"
        let noMtime = try #require(advanced.entries.first { $0.id == "--no-mtime" })
        noMtime.isOn = true
        // A password stays out of the file.
        let password = try #require(advanced.entries.first { $0.id == "--password" })
        password.value = "hunter2"
        finished.download.begin(expectedStreams: [], isPlaylist: false)
        finished.download.apply(.file(movie))
        finished.download.finish(.finished)

        let failed = try addRead("https://example.com/failed", to: first)
        failed.download.begin(expectedStreams: [], isPlaylist: false)
        failed.download.finish(.failed(Self.refused))
        let running = try addRead("https://example.com/running", to: first)
        running.download.begin(expectedStreams: [], isPlaylist: false)
        let waiting = try addRead("https://example.com/waiting", to: first)
        waiting.download.enqueue()
        first.selectedItemID = finished.id

        await first.saveList()
        let second = makeLibrary()
        await second.restoreList()

        #expect(second.items.map(\.id) == first.items.map(\.id))
        #expect(second.items.map(\.url) == first.items.map(\.url))
        #expect(second.selectedItemID == finished.id)
        #expect(second.items.allSatisfy { $0.phase == .restored })
        #expect(second.runningDownloadCount == 0 && second.queuedDownloadCount == 0)

        let restored = try #require(second.items.first { $0.id == finished.id })
        #expect(restored.title == "Sample Film")
        #expect(restored.statusLine == finished.statusLine)
        #expect(restored.download.state == .finished)
        #expect(restored.download.files.map(\.path) == [movie.path])
        #expect(second.items.first { $0.id == failed.id }?.download.state == .failed(Self.refused))
        #expect(second.items.first { $0.id == running.id }?.download.state == .cancelled)
        #expect(second.items.first { $0.id == waiting.id }?.download.state == .cancelled)

        // Saved again before it's opened, an item keeps its choices.
        let firstChoices = try #require(finished.saved.choices)
        #expect(restored.saved.choices == firstChoices)
        #expect(!firstChoices.allOptions.contains { $0.flag == "--password" })

        // Opened, the link is read again and the choices go back in.
        let report = try Fixtures.report()
        restored.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: groups)
        #expect(restored.phase == .ready)
        #expect(restored.format?.tier == QualityTier(height: 720))
        #expect(restored.format?.codec == .vp9)
        #expect(restored.format?.container == .mkv)
        #expect(restored.options?.selectedSubtitleIDs == ["subs:en"])
        #expect(restored.options?.folder.path == folder.appending(path: "Movies").path)
        #expect(restored.options?.filenameStyle == .titleAndID)
        #expect(restored.advanced?.entries.first { $0.id == "--limit-rate" }?.value == "1M")
        #expect(restored.advanced?.entries.first { $0.id == "--no-mtime" }?.isOn == true)
        #expect(restored.advanced?.entries.first { $0.id == "--password" }?.value == "")
        #expect(restored.saved.choices == firstChoices)
        #expect(restored.download.state == .finished)
    }

    @Test func playlistChoicesComeBack() throws {
        let entries = (1...4).map { #"{"id": "v\#($0)", "title": "Video \#($0)", "url": "https://example.com/v\#($0)"}"# }
        let report = try Fixtures.report(#"{"_type": "playlist", "id": "pl", "title": "A Playlist", "entries": [\#(entries.joined(separator: ","))]}"#)
        let item = MediaItemViewModel(url: "https://example.com/list")
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        let playlist = try #require(item.playlist)
        playlist.toggle(playlist.entries[1])
        playlist.kind = .audioOnly
        playlist.audioOutput = .mp3
        playlist.maxHeight = 720

        let restored = MediaItemViewModel(restoring: item.saved)
        restored.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        #expect(restored.playlist?.selectedIDs == ["v1", "v3", "v4"])
        #expect(restored.playlist?.kind == .audioOnly)
        #expect(restored.playlist?.audioOutput == .mp3)
        #expect(restored.playlist?.maxHeight == 720)

        // Everything included is saved as "everything", so videos added later are included too.
        playlist.selectAll()
        #expect(item.saved.choices?.playlist?.selectedIDs == nil)
    }

    // MARK: What each download comes back as

    @Test func nothingStartsAgainByItself() {
        func restored(_ state: SavedDownload.State) -> DownloadViewModel {
            let download = DownloadViewModel()
            download.restore(SavedDownload(state: state, files: ["/Movies/A.mp4"]))
            return download
        }
        #expect(restored(.notStarted).state == .idle)
        #expect(restored(.waiting).state == .cancelled)
        #expect(restored(.waiting).detail == "It was waiting to start when Nab quit.")
        #expect(restored(.downloading).state == .cancelled)
        #expect(restored(.downloading).detail == "Partial files were kept so the download can resume.")
        #expect(restored(.stopped).state == .cancelled)
        #expect(restored(.finished).state == .finished)
        #expect(restored(.finished).stage == "Saved")
        #expect(restored(.finished).files == [URL(filePath: "/Movies/A.mp4")])
        #expect(restored(.failed(error: Self.refused)).state == .failed(Self.refused))
        #expect(restored(.failed(error: Self.refused)).stage == Self.refused.title)
    }

    @Test func filesThatAreGoneAreLeftOut() async throws {
        let kept = folder.appending(path: "kept.mp4")
        try Data().write(to: kept)
        let list = SavedDownloadList(items: [
            SavedItem(id: UUID(), link: "https://example.com/a", download: SavedDownload(state: .finished, files: [kept.path, folder.appending(path: "moved.mp4").path])),
            SavedItem(id: UUID(), link: "https://example.com/b", download: SavedDownload(state: .finished, files: [folder.appending(path: "deleted.mp4").path])),
        ])
        try await store.save(list)

        let loaded = try #require(await store.load())
        #expect(loaded.items.map(\.download.files) == [[kept.path], []])
        // Downloaded, but the file is gone: still finished, with nothing to show in Finder.
        let item = MediaItemViewModel(restoring: loaded.items[1])
        #expect(item.download.state == .finished)
        #expect(item.download.stage == "Done")
        #expect(item.download.files.isEmpty)
    }

    @Test func aFailedReadComesBackFailed() {
        let saved = SavedItem(id: UUID(), link: "https://example.com/gone", readingError: Self.refused, download: SavedDownload(state: .notStarted))
        let item = MediaItemViewModel(restoring: saved)
        #expect(item.phase == .failed(Self.refused))
        #expect(item.saved == saved)
    }

    // MARK: Files that can't be read

    @Test func aDamagedFileIsSetAsideAndTheListStartsEmpty() async throws {
        try FileManager.default.createDirectory(at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data(#"{"version": 1, "items": [{"id": "#.utf8)
        try damaged.write(to: store.file)

        let library = makeLibrary()
        await library.restoreList()
        #expect(library.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        #expect(try Data(contentsOf: store.setAsideFile) == damaged)

        // The next save writes a good file.
        #expect(library.addFromUser("https://example.com/new"))
        await library.saveList()
        #expect(savedFile()?.items.map(\.link) == ["https://example.com/new"])
    }

    @Test func aFileInAnUnknownLayoutIsSetAside() async throws {
        let newer = Data(#"{"version": 99, "downloads": []}"#.utf8)
        #expect(throws: DownloadListStore.ReadError.unknownVersion(99)) {
            try DownloadListStore.decode(newer)
        }
        try FileManager.default.createDirectory(at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try newer.write(to: store.file)

        #expect(await store.load() == SavedDownloadList())
        #expect(try Data(contentsOf: store.setAsideFile) == newer)
    }

    @Test func anItemThatCannotBeReadIsLeftOutAndBadChoicesAreDropped() throws {
        let good = UUID(), oddChoices = UUID()
        let json = """
        {"version": 1, "selectedItemID": "\(good.uuidString)", "items": [
          {"id": "\(good.uuidString)", "link": "https://example.com/good", "download": {"state": {"finished": {}}, "files": []}},
          {"id": "not a uuid", "link": "https://example.com/bad", "download": {"state": {"notStarted": {}}, "files": []}},
          {"id": "\(UUID().uuidString)", "link": "https://example.com/odd-state", "download": {"state": {"exploded": {}}, "files": []}},
          {"id": "\(oddChoices.uuidString)", "link": "https://example.com/odd-choices", "choices": {"container": "avi"},
           "download": {"state": {"notStarted": {}}, "files": []}}
        ]}
        """
        let list = try DownloadListStore.decode(Data(json.utf8))
        #expect(list.items.map(\.id) == [good, oddChoices])
        #expect(list.items[1].choices == nil)
        #expect(list.selectedItemID == good)
    }

    @Test func aFileThatCannotBeOpenedIsNeverSavedOver() async throws {
        try await store.save(SavedDownloadList(items: [
            SavedItem(id: UUID(), link: "https://example.com/older", download: SavedDownload(state: .notStarted)),
        ]))
        let saved = try Data(contentsOf: store.file)
        let path = store.file.path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }

        #expect(await store.load() == nil)
        let library = makeLibrary()
        await library.restoreList()
        #expect(!library.isKeepingList)
        #expect(library.addFromUser("https://example.com/new"))
        await library.saveList()
        await library.saveBeforeQuitting().value

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        #expect(try Data(contentsOf: store.file) == saved)
        #expect(!FileManager.default.fileExists(atPath: store.setAsideFile.path))
    }

    @Test func noFileStartsAnEmptyList() async {
        #expect(await store.load() == SavedDownloadList())
        let library = makeLibrary()
        await library.restoreList()
        #expect(library.items.isEmpty)
        #expect(library.isKeepingList)
    }

    // MARK: Sign-ins and pasted commands

    @Test func optionsThatCanHoldASignInAreNotKept() throws {
        let advanced = AdvancedOptionsViewModel(groups: try Fixtures.realOptionGroups())
        func set(_ flag: String, _ value: String) throws {
            try #require(advanced.entries.first { $0.id == flag }).value = value
        }
        try set("--limit-rate", "2M")
        try set("--username", "someone")
        try set("--password", "hunter2")
        try set("--add-headers", "Cookie: SID=abc")
        try set("--extractor-args", "youtube:po_token=web+xyz")
        try set("--proxy", "socks5://someone:secret@127.0.0.1:1080")

        let saved = advanced.saved
        #expect(Set(saved.map(\.flag)) == ["--limit-rate", "--username", "--proxy"])
        #expect(saved.first { $0.flag == "--proxy" }?.value == "socks5://someone@127.0.0.1:1080")
    }

    @Test(arguments: [
        ("socks5://someone:secret@127.0.0.1:1080", "socks5://someone@127.0.0.1:1080"),
        ("http://someone:p@ss@proxy.example:8080/", "http://someone@proxy.example:8080/"),
        ("someone:secret@proxy.example:8080", "someone@proxy.example:8080"),
        ("http://someone@proxy.example:8080", "http://someone@proxy.example:8080"),
        ("http://proxy.example:8080", "http://proxy.example:8080"),
    ])
    func aProxyLosesOnlyItsPassword(address: String, kept: String) {
        #expect(YtDlpOption.withoutPassword(address) == kept)
    }

    @Test func aCommandWaitingForItsLinkIsKeptWithoutSignIns() async throws {
        let groups = try Fixtures.realOptionGroups()
        let first = makeLibrary()
        first.optionBrowser.install(groups)
        await first.restoreList()
        // Nothing reads the link here, so the command is still waiting when Nab quits.
        #expect(first.addFromUser("yt-dlp -x --audio-format mp3 --password hunter2 --add-headers 'Cookie: SID=abc' https://example.com/a"))
        await first.saveBeforeQuitting().value

        let file = try String(contentsOf: store.file, encoding: .utf8)
        #expect(!file.contains("hunter2"))
        #expect(!file.contains("SID=abc"))
        let pending = try #require(savedFile()?.items.first?.pendingCommand)
        #expect(pending.settings.map(\.flag) == ["--extract-audio", "--audio-format"])
        #expect(pending.leftOut.map(\.words) == ["--password ••••••", "--add-headers ••••••"])

        let next = makeLibrary()
        await next.restoreList()
        let item = try #require(next.items.first)
        let report = try Fixtures.report()
        // Read before the option list is ready: the command waits for it.
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        #expect(item.format?.kind == .videoAndAudio)
        #expect(item.saved.pendingCommand == pending)
        item.installOptionGroups(groups)
        #expect(item.format?.kind == .audioOnly)
        #expect(item.format?.audioOutput == .mp3)
        #expect(item.importReport?.leftOut.map(\.words) == ["--password ••••••", "--add-headers ••••••"])
        #expect(item.saved.pendingCommand == nil)
    }

    // MARK: Saving

    @Test func savesAMomentAfterAChange() async throws {
        let library = makeLibrary()
        await library.restoreList()

        #expect(library.addFromUser("https://example.com/a"))
        try await waitUntil("the new link is saved") { savedFile()?.items.map(\.link) == ["https://example.com/a"] }

        let item = try #require(library.items.first)
        let report = try Fixtures.report()
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        try await waitUntil("the read link is saved") { savedFile()?.items.first?.title == "Sample Film" }

        item.format?.container = .mkv
        try await waitUntil("the new container is saved") { savedFile()?.items.first?.choices?.video?.container == .mkv }

        library.remove(item)
        try await waitUntil("the removal is saved") { savedFile()?.items.isEmpty == true }
    }

    @Test func progressDoesNotCauseSaves() async throws {
        let library = makeLibrary()
        await library.restoreList()
        let item = try addRead("https://example.com/a", to: library)
        item.download.begin(expectedStreams: [], isPlaylist: false)
        try await waitUntil("the running download is saved") { savedFile()?.items.first?.download.state == .downloading }

        try FileManager.default.removeItem(at: store.file)
        item.download.apply(.progress(DownloadProgress(status: "downloading", downloadedBytes: 50, totalBytes: 100)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
        item.download.finish(.cancelled)
    }

    @Test func savesBeforeQuittingAndThenStops() async throws {
        let library = makeLibrary()
        await library.restoreList()
        let running = try addRead("https://example.com/running", to: library)
        running.download.begin(expectedStreams: [], isPlaylist: false)
        let waiting = try addRead("https://example.com/waiting", to: library)
        waiting.download.enqueue()

        let saving = library.saveBeforeQuitting()
        // Stopping happens after the list was taken, so it doesn't change what's saved.
        library.stopAll()
        running.download.finish(.cancelled)
        await saving.value

        #expect(savedFile()?.items.map(\.download.state) == [.waiting, .downloading])
        try await Task.sleep(for: .milliseconds(200))
        #expect(savedFile()?.items.map(\.download.state) == [.waiting, .downloading])

        let next = makeLibrary()
        await next.restoreList()
        #expect(next.items.map(\.download.state) == [.cancelled, .cancelled])
    }

    @Test func aLinkAddedBeforeTheListIsBackStaysOnTop() async throws {
        let older = SavedItem(id: UUID(), link: "https://example.com/older", download: SavedDownload(state: .notStarted))
        let duplicate = SavedItem(id: UUID(), link: "https://example.com/new", download: SavedDownload(state: .notStarted))
        try await store.save(SavedDownloadList(items: [duplicate, older], selectedItemID: older.id))

        let library = makeLibrary()
        #expect(library.addFromUser("https://example.com/new"))
        let added = try #require(library.items.first)
        await library.restoreList()

        #expect(library.items.map(\.url) == ["https://example.com/new", "https://example.com/older"])
        #expect(library.items.first?.id == added.id)
        // The link the person just added stays selected.
        #expect(library.selectedItemID == added.id)
    }
}

/// A restored link is read when it's opened, not at launch.
@MainActor
struct RestoredReadingTests {
    private struct Setup {
        let sandbox: ToolSandbox
        let log: URL
        let library: LibraryViewModel
    }

    /// A started library with the list given, whose yt-dlp is a stand-in: it answers
    /// --version and --help, reads every link as the fixture video and downloads nothing. It
    /// logs each read ("read <link>") and download ("download <link>").
    private func start(restoring list: SavedDownloadList) async throws -> Setup {
        let sandbox = try ToolSandbox()
        let log = sandbox.root.appending(path: "calls.txt")
        let reportFile = sandbox.root.appending(path: "report.json")
        try Data(Fixtures.videoReportJSON.utf8).write(to: reportFile)
        let help = try #require(Bundle(for: BundleMarker.self).url(forResource: "yt-dlp-help", withExtension: "txt"))
        let script = """
        #!/bin/sh
        for last; do :; done
        case "$*" in
          *--version*) echo '2026.10.26'; exit 0 ;;
          *--help*) cat '\(help.path)'; exit 0 ;;
          *--dump-single-json*) echo "read $last" >> '\(log.path)'; cat '\(reportFile.path)'; exit 0 ;;
          *--no-simulate*) echo "download $last" >> '\(log.path)'; exit 0 ;;
        esac
        exit 1

        """
        try FileManager.default.createDirectory(at: sandbox.bundledYtDlp.deletingLastPathComponent(), withIntermediateDirectories: true)
        try script.write(to: sandbox.bundledYtDlp, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.bundledYtDlp.path)

        let store = DownloadListStore(file: sandbox.root.appending(path: "Support/download-list.json"))
        try await store.save(list)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        let library = LibraryViewModel(toolbox: tools, settings: MemorySettings(), home: sandbox.root, environment: [:], listStore: store)
        await library.start()
        return Setup(sandbox: sandbox, log: log, library: library)
    }

    private func notStarted(_ id: UUID, _ name: String) -> SavedItem {
        SavedItem(id: id, link: "https://example.com/\(name)", download: SavedDownload(state: .notStarted))
    }

    @Test func readsOnlyTheOpenLinkAndPutsItsChoicesBack() async throws {
        let opened = UUID(), other = UUID()
        let options = SavedOptionChoices(
            subtitleIDs: [], subtitleDelivery: .embed, convertSubtitlesToSRT: false, embedChapters: true,
            splitChapters: false, embedThumbnail: true, embedMetadata: true, sponsorBlock: .off,
            liveFromStart: false, folder: "/Users/someone/Movies", filenameStyle: .title, customTemplate: ""
        )
        let choices = SavedChoices(
            video: SavedVideoChoices(
                kind: .videoAndAudio, quality: 1080, highFrameRate: true, range: .sdr, codec: .vp9,
                audioLanguage: nil, audioOptionID: nil, container: .mkv, audioOutput: .original
            ),
            playlist: nil,
            options: options,
            allOptions: [SavedOption(flag: "--limit-rate", value: "2M")]
        )
        let setup = try await start(restoring: SavedDownloadList(items: [
            SavedItem(id: opened, link: "https://example.com/opened", title: "Sample Film", choices: choices, download: SavedDownload(state: .stopped)),
            notStarted(other, "other"),
        ], selectedItemID: opened))
        let library = setup.library

        let item = try #require(library.items.first { $0.id == opened })
        try await waitUntil("the open link is read") { item.phase == .ready }
        #expect(calls(setup.log) == ["read https://example.com/opened"])
        #expect(library.items.first { $0.id == other }?.phase == .restored)
        #expect(item.format?.tier == QualityTier(height: 1080))
        #expect(item.format?.codec == .vp9)
        #expect(item.format?.container == .mkv)
        #expect(item.advanced?.entries.first { $0.id == "--limit-rate" }?.value == "2M")
        // Stopped downloads stay stopped.
        #expect(item.download.state == .cancelled)

        library.selectedItemID = other
        let next = try #require(library.items.first { $0.id == other })
        try await waitUntil("the other link is read") { next.phase == .ready }
        #expect(calls(setup.log) == ["read https://example.com/opened", "read https://example.com/other"])
    }

    @Test func readsOnlyTheLinkTheSelectionStopsAt() async throws {
        let first = UUID(), passed = UUID(), last = UUID()
        let setup = try await start(restoring: SavedDownloadList(
            items: [notStarted(first, "first"), notStarted(passed, "passed"), notStarted(last, "last")],
            selectedItemID: first
        ))
        let library = setup.library

        // Down through the list, as with the arrow keys, and removing the last one passed.
        library.selectedItemID = passed
        library.remove(try #require(library.selectedItem))
        #expect(library.selectedItemID == last)

        let item = try #require(library.selectedItem)
        try await waitUntil("the link the selection stopped at is read") { item.phase == .ready }
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls(setup.log) == ["read https://example.com/last"])
        #expect(library.items.first { $0.id == first }?.phase == .restored)
    }

    @Test func aFinishedDownloadIsShownWithoutReadingItsLink() async throws {
        let done = UUID()
        let setup = try await start(restoring: SavedDownloadList(items: [
            SavedItem(id: done, link: "https://example.com/done", title: "Sample Film", download: SavedDownload(state: .finished)),
        ], selectedItemID: done))
        let library = setup.library
        let item = try #require(library.selectedItem)

        try await Task.sleep(for: library.openingReadDelay + .milliseconds(300))
        #expect(item.phase == .restored)
        #expect(calls(setup.log).isEmpty)

        // Read Again brings back its choices, so it can be downloaded again.
        library.readRestored(item)
        try await waitUntil("the link is read") { item.phase == .ready }
        #expect(item.download.state == .finished)
        #expect(calls(setup.log) == ["read https://example.com/done"])
    }

    @Test func downloadAllReadsRestoredLinksThenDownloadsThem() async throws {
        let first = UUID(), second = UUID(), done = UUID()
        let setup = try await start(restoring: SavedDownloadList(items: [
            notStarted(first, "first"),
            notStarted(second, "second"),
            SavedItem(id: done, link: "https://example.com/done", download: SavedDownload(state: .finished)),
        ]))
        let library = setup.library
        #expect(library.downloadableItems.map(\.id) == [first, second])

        library.downloadAll()
        // Waiting while they're read, as they would be in the queue.
        #expect(library.queuedDownloadCount == 2)
        let items = library.items.filter { [first, second].contains($0.id) }
        try await waitUntil("both are downloaded") { items.allSatisfy { $0.download.state == .finished } }
        let log = calls(setup.log)
        #expect(log.filter { $0.hasPrefix("read ") }.sorted() == ["read https://example.com/first", "read https://example.com/second"])
        // The download goes to the page the report names, which is the fixture's for both.
        #expect(log.filter { $0.hasPrefix("download ") }.count == 2)
        #expect(library.items.first { $0.id == done }?.phase == .restored)
        #expect(library.downloadableItems.isEmpty)
    }

    private func calls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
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

    private final class BundleMarker {}
}
