import Foundation
import Testing
@testable import Nab

@MainActor
struct FormatChoicesTests {
    /// A Mac with AV1 hardware decoding (M3 or later), and one without (M1, M2, Intel).
    private static let decodesAV1 = PlaybackSupport(decodesAV1: true)
    private static let noAV1 = PlaybackSupport(decodesAV1: false)

    private func makeChoices(
        _ container: Container = .mp4,
        json: String = Fixtures.videoReportJSON,
        support: PlaybackSupport = decodesAV1
    ) throws -> FormatChoicesViewModel {
        FormatChoicesViewModel(catalog: try Fixtures.catalog(json), container: container, support: support)
    }

    @Test func defaultsToBestQualityInACodecMP4Takes() throws {
        let choices = try makeChoices()
        #expect(choices.tier?.height == 2160)
        #expect(choices.range == .sdr)
        // At 4K the video only has AV1 and VP9; MP4 takes AV1 as it is.
        #expect(choices.automaticCodec == .av1)
        #expect(choices.selectedVideo?.id == "401")
        #expect(choices.plan?.work == .repackage)
        #expect(choices.plan?.playsInQuickTime == true)
        #expect(choices.tierNote == "4K is only offered as AV1 and VP9.")
    }

    @Test func defaultsToTheBestQualityQuickTimePlaysWithoutAV1() throws {
        let choices = try makeChoices(support: Self.noAV1)
        #expect(choices.tier?.height == 1080)
        #expect(choices.automaticCodec == .h264)
        #expect(choices.selectedVideo?.id == "299")
        #expect(choices.plan?.playsInQuickTime == true)
        #expect(choices.tierNote?.hasPrefix("4K is also offered") == true)
        #expect(choices.tierNote?.contains("AV1 and VP9") == true)
    }

    @Test func explainsWhenTheChosenQualityWontPlayInQuickTime() throws {
        let choices = try makeChoices(support: Self.noAV1)
        choices.tier = QualityTier(height: 2160)
        #expect(choices.automaticCodec == .av1)
        #expect(choices.plan?.playsInQuickTime == false)
        #expect(choices.tierNote?.contains("QuickTime on this Mac can't play") == true)
    }

    @Test func keepsTheHighestQualityForContainersQuickTimeDoesNotOpen() throws {
        #expect(try makeChoices(.mkv, support: Self.noAV1).tier?.height == 2160)
        #expect(try makeChoices(.webm, support: Self.noAV1).tier?.height == 2160)
    }

    @Test func picksAACForMP4AndOpusForWebM() throws {
        #expect(try makeChoices(.mp4).selectedAudio?.id == "258")
        #expect(try makeChoices(.webm).selectedAudio?.id == "251")
    }

    @Test func buildsAnExactFormatSelector() throws {
        let choices = try makeChoices()
        #expect(choices.formatSelector == "401+258")
        choices.kind = .videoOnly
        #expect(choices.formatSelector == "401")
        choices.kind = .audioOnly
        #expect(choices.formatSelector == "258")
    }

    @Test func choosingVP9ForMP4MeansAConversion() throws {
        let choices = try makeChoices()
        choices.codec = .vp9
        #expect(choices.selectedVideo?.id == "315")
        #expect(choices.plan?.work == .convert)
        #expect(choices.containerPlans[.mkv]?.work == .repackage)
    }

    @Test func resetsACodecTheNewQualityDoesNotOffer() throws {
        let choices = try makeChoices()
        choices.tier = QualityTier(height: 1080)
        choices.codec = .h264
        #expect(choices.selectedVideo?.id == "299")

        choices.tier = QualityTier(height: 2160)
        #expect(choices.codec == nil)
        #expect(choices.adjustmentNote?.contains("H.264") == true)
        #expect(choices.selectedVideo?.codec == choices.automaticCodec)
    }

    @Test func narrowsFrameRateWhenAQualityHasOnlyOne() throws {
        let choices = try makeChoices()
        choices.tier = QualityTier(height: 720)
        choices.highFrameRate = false
        #expect(choices.selectedVideo?.fps == 30)
        choices.tier = QualityTier(height: 1080)
        #expect(choices.highFrameRate == true)
    }

    @Test func fallsBackToSDRWhereHDRIsMissing() throws {
        let choices = try makeChoices(.mkv)
        choices.range = .hdr
        #expect(choices.selectedVideo?.id == "337")
        choices.tier = QualityTier(height: 1080)
        #expect(choices.range == .sdr)
    }

    @Test func estimatesSizeFromVideoAndAudio() throws {
        let choices = try makeChoices()
        #expect(choices.estimatedBytes == Int64(712_000_000 + 30_000_000))
        #expect(choices.tierSizes[QualityTier(height: 1080)] != nil)
    }

    @Test func muxedSitesNeedNoSeparateAudio() throws {
        let choices = try makeChoices(json: Fixtures.muxedOnlyReportJSON)
        #expect(choices.audioIsIncludedWithVideo)
        #expect(choices.formatSelector == "hd")
        #expect(choices.plan?.work == .repackage)
        choices.kind = .audioOnly
        #expect(choices.formatSelector == "hd")
    }
}
