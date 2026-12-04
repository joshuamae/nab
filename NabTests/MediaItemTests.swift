import Foundation
import Testing
@testable import Nab

/// The whole command for one link, built from every view model's choices together.
@MainActor
struct MediaItemTests {
    private func makeItem(_ json: String = Fixtures.videoReportJSON, optionGroups: [YtDlpOptionGroup]? = nil) throws -> MediaItemViewModel {
        let report = try Fixtures.report(json)
        let item = MediaItemViewModel(url: "https://www.youtube.com/watch?v=abc123")
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: optionGroups)
        // Settings come from the app's preferences; pin the ones the command shows.
        item.options?.folder = URL(filePath: "/Users/me/Movies")
        item.options?.filenameStyle = .title
        item.options?.embedThumbnail = true
        item.options?.embedMetadata = true
        return item
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    @Test func buildsTheCommandFromEveryChoice() throws {
        let item = try makeItem()
        let format = try #require(item.format)
        let options = try #require(item.options)
        format.container = .mp4
        format.tier = QualityTier(height: 1080)
        format.codec = .h264
        options.toggle(try #require(options.manualSubtitles.first))

        #expect(item.phase == .ready)
        #expect(item.commandSpec?.arguments == [
            "-f", "299+258",
            "--merge-output-format", "mp4", "--remux-video", "mp4",
            "--sub-langs", "en", "--embed-subs",
            "--embed-chapters",
            "--embed-thumbnail", "--embed-metadata",
            "-P", "/Users/me/Movies",
            "-o", "%(title)s.%(ext)s",
            "https://www.youtube.com/watch?v=abc123",
        ])
    }

    @Test func convertsWhenTheContainerCannotHoldTheCodec() throws {
        let item = try makeItem()
        let format = try #require(item.format)
        format.container = .mp4
        format.tier = QualityTier(height: 2160)
        format.codec = .vp9
        let arguments = try #require(item.commandSpec?.arguments)
        #expect(value(after: "--merge-output-format", in: arguments) == "mkv")
        #expect(value(after: "--recode-video", in: arguments) == "mp4")
        #expect(value(after: "--postprocessor-args", in: arguments)?.contains("-b:v 40M") == true)
    }

    @Test func audioOnlyExtractsAudioAndSkipsSubtitles() throws {
        let item = try makeItem()
        let format = try #require(item.format)
        let options = try #require(item.options)
        options.toggle(try #require(options.manualSubtitles.first))
        format.kind = .audioOnly
        format.audioOutput = .mp3

        let arguments = try #require(item.commandSpec?.arguments)
        #expect(arguments.contains("-x"))
        #expect(value(after: "--audio-format", in: arguments) == "mp3")
        #expect(!arguments.contains("--sub-langs"))
        #expect(!arguments.contains("--remux-video"))
    }

    @Test func leavesOutCoverArtWebMCannotHold() throws {
        let item = try makeItem()
        try #require(item.format).container = .webm
        #expect(!item.canEmbedThumbnail)
        #expect(item.commandSpec?.arguments.contains("--embed-thumbnail") == false)
    }

    @Test func putsAllOptionsLastSoTheyWin() throws {
        let groups = HelpParser.parse("""
        Usage: yt-dlp [OPTIONS] URL [URL...]

        Options:
          Video Format Options:
            -f, --format FORMAT             Video format code, see "FORMAT SELECTION"
                                            for more details
        """)
        let item = try makeItem(optionGroups: groups)
        let advanced = try #require(item.advanced)
        try #require(advanced.entries.first).value = "best"

        let arguments = try #require(item.commandSpec?.arguments)
        #expect(Array(arguments.suffix(3)) == ["--format", "best", "https://www.youtube.com/watch?v=abc123"])
    }

    @Test func downloadsPlaylistsWithSelectorsAndAnItemList() throws {
        let item = try makeItem("""
        {"_type": "playlist", "id": "p", "title": "List", "webpage_url": "https://www.youtube.com/playlist?list=p",
         "entries": [{"id": "a", "title": "A"}, {"id": "b", "title": "B"}, {"id": "c", "title": "C"}]}
        """)
        let playlist = try #require(item.playlist)
        #expect(item.format == nil)
        playlist.container = .mp4
        playlist.maxHeight = 720
        playlist.selectedIDs = ["a", "c"]

        let arguments = try #require(item.commandSpec?.arguments)
        #expect(value(after: "-f", in: arguments) == "bv*+ba/b")
        #expect(value(after: "-S", in: arguments) == "res:720,vcodec:h264,acodec:aac")
        #expect(value(after: "-I", in: arguments) == "1,3")
        #expect(value(after: "-o", in: arguments) == FilenameStyle.title.playlistTemplate)
        #expect(arguments.last == "https://www.youtube.com/playlist?list=p")
        #expect(item.statusLine == "2 videos · up to 720p · MP4")
    }

    @Test func explainsAPageWithNothingToDownload() throws {
        let item = try makeItem(#"{"_type": "video", "id": "x", "title": "Empty", "formats": []}"#)
        guard case .failed(let error) = item.phase else {
            Issue.record("Expected the item to fail")
            return
        }
        #expect(error.title == "Nothing to download")
        #expect(item.commandSpec == nil)
    }
}

/// Header text and small formatting helpers.
struct FormattingTests {
    @Test func summarisesAVideoForTheHeader() throws {
        let report = try Fixtures.report()
        let summary = MediaSummary(report: report, catalog: FormatCatalog(report: report))
        #expect(summary.title == "Sample Film")
        #expect(summary.byline.hasPrefix("Studio · 10:00 · "))
        #expect(summary.badges.map(\.text) == ["YouTube", "4K", "HDR", "60 fps", "2 chapters", "Subtitles"])
    }

    @Test func formatsDurationsLikeAClock() {
        #expect(Formatting.duration(600) == "10:00")
        #expect(Formatting.duration(65) == "1:05")
        #expect(Formatting.duration(3725) == "1:02:05")
        #expect(Formatting.duration(.infinity) == nil)
        #expect(Formatting.duration(nil) == nil)
        #expect(Formatting.duration(0) == nil)
    }

    @Test func readsYtDlpDates() {
        #expect(Formatting.isoDate("20141110") == "2014-11-10")
        #expect(Formatting.isoDate("2014") == nil)
        #expect(Formatting.isoDate(nil) == nil)
        #expect(Formatting.uploadDate("20141110") != nil)
        #expect(Formatting.uploadDate("notadate") == nil)
    }

    @Test func leavesOutUnknownSpeedsAndTimes() {
        #expect(Formatting.speed(nil) == nil)
        #expect(Formatting.speed(0) == nil)
        #expect(Formatting.speed(1_000_000)?.hasSuffix("/s") == true)
        #expect(Formatting.remaining(nil) == nil)
        #expect(Formatting.remaining(.infinity) == nil)
        #expect(Formatting.remaining(90)?.hasSuffix(" left") == true)
        #expect(Formatting.bytes(nil) == nil)
    }

    @Test func previewsPlaylistFoldersAndUnknownFields() throws {
        let report = try Fixtures.report()
        let playlistTemplate = try #require(FilenameStyle.title.playlistTemplate)
        #expect(FilenamePreview.render(playlistTemplate, report: report, fileExtension: "mp4") == "Sample Film ▸ 001 – Sample Film.mp4")
        #expect(FilenamePreview.render("%(like_count)s.%(ext)s", report: report, fileExtension: "mp4") == "….mp4")
    }
}
