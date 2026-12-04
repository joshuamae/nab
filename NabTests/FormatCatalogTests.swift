import Foundation
import Testing
@testable import Nab

struct FormatCatalogTests {
    @Test func decodesLooselyTypedReport() throws {
        let report = try Fixtures.report()
        #expect(report.title == "Sample Film")
        #expect(report.kind == .video)
        #expect(report.chapters.count == 2)
        #expect(report.formats.count == 17)
        // fps arrives as both 60 and 60.0; both decode.
        #expect(report.formats.first { $0.id == "312" }?.fps == 60)
    }

    @Test func skipsStoryboardsAndUnnamedOrDRCAudio() throws {
        let catalog = try Fixtures.catalog()
        let audioIDs = Set(catalog.audioStreams.map(\.id))
        #expect(audioIDs == ["140", "251", "258"])
        #expect(!catalog.videoStreams.contains { $0.id == "sb0" })
    }

    @Test func listsTiersHighestFirst() throws {
        let catalog = try Fixtures.catalog()
        #expect(catalog.tiers.map(\.height) == [2160, 1080, 720, 360])
    }

    @Test(arguments: [
        (1920, 800, 1080),   // letterboxed film
        (1080, 1920, 1080),  // portrait short
        (1440, 1080, 1080),  // 4:3
        (426, 240, 240),
        (3840, 1608, 2160),
    ])
    func classifiesResolutionTiers(width: Int, height: Int, expected: Int) {
        #expect(QualityTier(width: width, height: height)?.height == expected)
    }

    @Test func explainsWhyACodecIsMissingAtAQuality() throws {
        let catalog = try Fixtures.catalog()
        let choices = catalog.codecChoices(tier: QualityTier(height: 2160), highFrameRate: true, range: .sdr)
        let h264 = try #require(choices.first { $0.codec == .h264 })
        #expect(h264.availability == .unavailable("Only up to 1080p"))
        #expect(choices.first { $0.codec == .vp9 }?.availability == .available)
        #expect(choices.first { $0.codec == .av1 }?.availability == .available)
    }

    @Test func explainsFrameRateLimits() throws {
        let catalog = try Fixtures.catalog()
        let choices = catalog.codecChoices(tier: QualityTier(height: 720), highFrameRate: false, range: .sdr)
        #expect(choices.first { $0.codec == .vp9 }?.availability == .unavailable("Only 60 fps at 720p"))
        #expect(choices.first { $0.codec == .h264 }?.availability == .available)
    }

    @Test func offersFrameRatesAndRangesOnlyWhereTheyExist() throws {
        let catalog = try Fixtures.catalog()
        #expect(catalog.frameRates(at: QualityTier(height: 720)).map(\.fps) == [60, 30])
        #expect(catalog.frameRates(at: QualityTier(height: 1080)).count == 1)
        #expect(catalog.dynamicRanges(at: QualityTier(height: 2160), highFrameRate: true) == [.hdr, .sdr])
        #expect(catalog.dynamicRanges(at: QualityTier(height: 1080), highFrameRate: true) == [.sdr])
    }

    @Test func prefersDirectStreamsOverHLS() throws {
        let catalog = try Fixtures.catalog()
        let h264At1080 = catalog.candidates(tier: QualityTier(height: 1080), highFrameRate: true, range: .sdr)
            .filter { $0.codec == .h264 }
        #expect(h264At1080.first?.id == "299")
    }

    @Test func summarisesTierCodecLimits() throws {
        let catalog = try Fixtures.catalog()
        #expect(catalog.codecNote(for: QualityTier(height: 2160)) != nil)
        #expect(catalog.codecNote(for: QualityTier(height: 1080)) == nil)
    }

    @Test func handlesSitesWithOnlyMuxedStreams() throws {
        let catalog = try Fixtures.catalog(Fixtures.muxedOnlyReportJSON)
        #expect(!catalog.hasSeparateAudio)
        #expect(catalog.hasAudio)
        #expect(catalog.tiers.map(\.height) == [720, 360])
    }

    @Test(arguments: [
        ("avc1.64002A", VideoCodec.h264), ("av01.0.13M.08", .av1), ("vp09.00.51.08", .vp9),
        ("vp9", .vp9), ("hvc1.2.4.L153", .hevc), ("weird", .other),
    ])
    func recognisesVideoCodecs(string: String, codec: VideoCodec) {
        #expect(VideoCodec(codecString: string) == codec)
    }

    @Test(arguments: [
        ("mp4a.40.2", AudioCodec.aac), ("mp4a.40.34", .mp3), ("opus", .opus), ("ec-3", .eac3), ("ac-3", .ac3),
    ])
    func recognisesAudioCodecs(string: String, codec: AudioCodec) {
        #expect(AudioCodec(codecString: string) == codec)
    }
}
