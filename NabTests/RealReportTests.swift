import Foundation
import Testing
@testable import Nab

/// What yt-dlp reports for real links, and what the app makes of it. The reports are in
/// `NabTests/Reports`; `scripts/collect-reports.sh` collects them again.
@MainActor
struct RealReportTests {
    private let withoutAV1 = PlaybackSupport(decodesAV1: false)
    private let withAV1 = PlaybackSupport(decodesAV1: true)

    private func catalog(_ name: String) throws -> FormatCatalog {
        FormatCatalog(report: try Fixtures.realReport(name))
    }

    // MARK: 4K HDR

    @Test func readsA4KHDRVideo() throws {
        let catalog = try catalog("youtube-4k-hdr")
        let uhd = QualityTier(height: 2160)
        #expect(catalog.tiers.map(\.height) == [2160, 1440, 1080, 720, 480, 360, 240, 144])
        #expect(catalog.dynamicRanges(at: uhd, highFrameRate: true) == [.hdr, .sdr])
        // At 4K, AV1 comes only in HDR, and SDR is VP9 alone.
        #expect(Set(catalog.candidates(tier: uhd, highFrameRate: true, range: .hdr).map(\.codec)) == [.av1, .vp9])
        #expect(Set(catalog.candidates(tier: uhd, highFrameRate: true, range: .sdr).map(\.codec)) == [.vp9])
        // A DASH stream with an exact size is preferred over the HLS copy of the same codec.
        #expect(catalog.candidates(tier: uhd, highFrameRate: true, range: .hdr).first { $0.codec == .vp9 }?.id == "337")
    }

    @Test func startsAtTheBestQualityQuickTimePlaysWithoutAV1() throws {
        let format = FormatChoicesViewModel(catalog: try catalog("youtube-4k-hdr"), container: .mp4, support: withoutAV1)
        #expect(format.tier == QualityTier(height: 1080))
        #expect(format.range == .sdr)
        #expect(format.selectedVideo?.id == "299")
        #expect(format.plan?.work == .repackage)
        #expect(format.plan?.playsInQuickTime == true)
        #expect(format.tierNote == "4K and 1440p are also offered, but only as AV1 and VP9, which QuickTime on this Mac can't play.")
    }

    @Test func startsAt4KHDRWhenOnlyHDRPlaysOnThisMac() throws {
        let format = FormatChoicesViewModel(catalog: try catalog("youtube-4k-hdr"), container: .mp4, support: withAV1)
        // 4K SDR is VP9 only, which would need a slow conversion; 4K HDR has AV1.
        #expect(format.tier == QualityTier(height: 2160))
        #expect(format.range == .hdr)
        #expect(format.selectedVideo?.id == "701")
        #expect(format.plan?.work == .repackage)
        #expect(format.plan?.playsInQuickTime == true)
    }

    // MARK: Livestream

    @Test func readsALivestream() throws {
        let report = try Fixtures.realReport("youtube-live")
        #expect(report.isLive)
        let catalog = FormatCatalog(report: report)
        #expect(catalog.tiers.first == QualityTier(height: 1080))
        #expect(catalog.videoStreams.allSatisfy { $0.format.transferProtocol == "m3u8_native" && $0.bytes == nil })

        let format = FormatChoicesViewModel(catalog: catalog, container: .mp4, support: withoutAV1)
        // Neither audio stream names its codec or bitrate; yt-dlp lists the better one last.
        #expect(format.selectedAudio?.id == "234")
        #expect(format.formatSelector == "270+234")
        #expect(format.estimatedBytes == nil)

        let options = DownloadOptionsViewModel(report: report)
        #expect(options.isLive)
        // Live chat isn't a subtitle track.
        #expect(!options.hasSubtitles)
    }

    // MARK: Dubbed audio

    @Test func offersEveryAudioLanguageWithTheOriginalFirst() throws {
        let catalog = try catalog("youtube-dubbed")
        #expect(catalog.audioTracks.count == 24)
        #expect(catalog.audioTracks.first?.language == "en-US")
        #expect(catalog.audioTracks.filter(\.isOriginal).map(\.language) == ["en-US"])
        // HLS copies that don't name their codec aren't offered when DASH streams exist.
        #expect(catalog.audioStreams.allSatisfy { $0.codec != .other })

        let format = FormatChoicesViewModel(catalog: catalog, container: .mp4, support: withoutAV1)
        #expect(format.audioLanguage == "en-US")
        #expect(format.selectedAudio?.id == "140-23")
        format.audioLanguage = "ja"
        #expect(format.selectedAudio?.id == "140-13")
        #expect(format.formatSelector?.hasSuffix("+140-13") == true)
    }

    // MARK: Short

    @Test func placesVerticalVideoInTheQualityTheSiteNames() throws {
        let catalog = try catalog("youtube-short")
        // 608×1080 streams are what YouTube calls 480p; there's no "608p".
        #expect(catalog.tiers.map(\.height) == [1080, 720, 480, 360, 240, 144])
        #expect(Set(catalog.streams(at: QualityTier(height: 480)).map(\.id)).isSuperset(of: ["135", "779", "787"]))
        #expect(catalog.audioTracks.count == 21)
        #expect(catalog.audioTracks.first?.language == "en-US")
    }

    // MARK: Playlists

    @Test func readsAPlaylist() throws {
        let report = try Fixtures.realReport("youtube-playlist")
        #expect(report.kind == .playlist)
        #expect(report.entries.map(\.id) == ["T7g4y-lAL9w", "cTx-n4OZXYE"])
        #expect(!report.entries.contains { $0.isPlaylist })
        #expect(PlaylistChoicesViewModel(entries: report.entries).summary.hasPrefix("2 videos ·"))
    }

    @Test func recognizesAListOfPlaylists() throws {
        let report = try Fixtures.realReport("youtube-channel-playlists")
        #expect(report.kind == .playlist)
        #expect(report.entries.count == 15)
        #expect(report.entries.allSatisfy { $0.isPlaylist })
        let playlist = PlaylistChoicesViewModel(entries: report.entries)
        #expect(playlist.containsPlaylists)
        #expect(playlist.summary.hasPrefix("15 playlists ·"))
        playlist.toggle(report.entries[0])
        #expect(playlist.summary.hasPrefix("14 playlists ·"))
    }

    // MARK: A site that doesn't name codecs

    @Test func treatsAFileWithUnnamedCodecsAsVideoWithSound() throws {
        let catalog = try catalog("archive-org")
        #expect(catalog.videoStreams.count == 3)
        #expect(catalog.videoStreams.allSatisfy { $0.includesAudio })
        #expect(!catalog.hasSeparateAudio)
        #expect(catalog.hasAudio)

        let format = FormatChoicesViewModel(catalog: catalog, container: .mp4, support: withoutAV1)
        format.tier = QualityTier(height: 360)
        #expect(format.formatSelector == "1")
        #expect(format.summary == "360p · with audio · MP4")
        // Already an MP4, so yt-dlp leaves it as it is, and whether it plays can't be told.
        #expect(format.plan?.headline == "No conversion")
        #expect(format.plan?.isPlaybackKnown == false)

        // The 720p file is AVI: MP4 means converting it, Matroska means copying the streams.
        format.tier = QualityTier(height: 720)
        #expect(format.formatSelector == "2")
        #expect(format.plan?.work == .convert)
        #expect(format.plan?.detail.hasPrefix("The site doesn't say which codecs this AVI file uses") == true)
        #expect(format.containerPlans[.mkv]?.work == .repackage)
    }

    @Test func leavesAnUnnamedFileAloneWhenItsAlreadyInTheContainer() throws {
        let report = try Fixtures.realReport("archive-org")
        let item = MediaItemViewModel(url: "https://archive.org/details/BigBuckBunny_124")
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        let format = try #require(item.format)
        format.container = .mp4
        format.tier = QualityTier(height: 360)
        #expect(item.commandSpec?.container == .repackage(.mp4))
        format.tier = QualityTier(height: 720)
        #expect(item.commandSpec?.container == .convert(.mp4))
    }
}
