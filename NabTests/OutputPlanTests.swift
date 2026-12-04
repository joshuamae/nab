import Foundation
import Testing
@testable import Nab

/// What each container holds as it is, and how the app describes the work and the result.
struct OutputPlanTests {
    private let decodesAV1 = PlaybackSupport(decodesAV1: true)
    private let noAV1 = PlaybackSupport(decodesAV1: false)

    @Test(arguments: [
        (Container.mp4, VideoCodec.h264, true), (.mp4, .hevc, true), (.mp4, .av1, true), (.mp4, .vp9, false),
        (.mov, .h264, true), (.mov, .hevc, true), (.mov, .av1, false), (.mov, .vp9, false),
        (.webm, .vp9, true), (.webm, .av1, true), (.webm, .h264, false),
        (.mkv, .vp9, true), (.mkv, .h264, true), (.mkv, .other, true),
    ])
    func knowsWhichVideoCodecsEachContainerHolds(container: Container, codec: VideoCodec, accepts: Bool) {
        #expect(container.accepts(codec) == accepts)
    }

    @Test(arguments: [
        (Container.mp4, AudioCodec.aac, true), (.mp4, .eac3, true), (.mp4, .opus, false),
        (.mov, .aac, true), (.mov, .flac, false),
        (.webm, .opus, true), (.webm, .aac, false),
        (.mkv, .dts, true),
    ])
    func knowsWhichAudioCodecsEachContainerHolds(container: Container, codec: AudioCodec, accepts: Bool) {
        #expect(container.accepts(codec) == accepts)
    }

    @Test func repackagesStreamsTheContainerHolds() {
        let plan = OutputPlan.forVideo(container: .mp4, video: .h264, audio: .aac, support: noAV1)
        #expect(plan.work == .repackage)
        #expect(plan.headline == "Quick repackage")
        #expect(plan.playsInQuickTime)
    }

    @Test func convertsVideoTheContainerCannotHold() {
        let plan = OutputPlan.forVideo(container: .mp4, video: .vp9, audio: .aac, support: decodesAV1)
        #expect(plan.work == .convert)
        #expect(plan.headline == "Slow conversion")
        #expect(plan.detail.contains("VP9 video can't go into MP4"))
        #expect(plan.detail.contains("Choose Matroska"))
        // The conversion produces H.264 and AAC, which QuickTime plays.
        #expect(plan.playsInQuickTime)
    }

    @Test func convertsAudioTheContainerCannotHold() {
        let plan = OutputPlan.forVideo(container: .webm, video: .vp9, audio: .aac, support: decodesAV1)
        #expect(plan.work == .convert)
        #expect(plan.detail.contains("AAC audio can't go into WebM"))
        #expect(plan.detail.contains("different audio format"))
        #expect(!plan.playsInQuickTime)
    }

    @Test func av1InMP4PlaysOnlyOnMacsThatDecodeIt() {
        #expect(OutputPlan.forVideo(container: .mp4, video: .av1, audio: .aac, support: decodesAV1).playsInQuickTime)
        #expect(!OutputPlan.forVideo(container: .mp4, video: .av1, audio: .aac, support: noAV1).playsInQuickTime)
    }

    @Test func matroskaKeepsEverythingButNeedsAnotherPlayer() {
        let plan = OutputPlan.forVideo(container: .mkv, video: .h264, audio: .aac, support: decodesAV1)
        #expect(plan.work == .repackage)
        #expect(!plan.playsInQuickTime)
    }

    @Test func videoWithoutAudioOnlyChecksTheVideo() {
        let plan = OutputPlan.forVideo(container: .mov, video: .hevc, audio: nil, support: noAV1)
        #expect(plan.work == .repackage)
        #expect(plan.playsInQuickTime)
    }

    @Test func keepsOriginalAudioAsServed() {
        let opus = OutputPlan.forAudio(output: .original, source: .opus, support: decodesAV1)
        #expect(opus.work == .none)
        #expect(!opus.playsInQuickTime)
        #expect(OutputPlan.forAudio(output: .original, source: .aac, support: decodesAV1).playsInQuickTime)
    }

    @Test func copiesAudioAlreadyInTheChosenFormat() {
        let plan = OutputPlan.forAudio(output: .m4a, source: .aac, support: decodesAV1)
        #expect(plan.work == .repackage)
        #expect(plan.playsInQuickTime)
    }

    @Test func saysLosslessCannotImproveALossySource() {
        let plan = OutputPlan.forAudio(output: .flac, source: .opus, support: decodesAV1)
        #expect(plan.work == .convert)
        #expect(plan.detail.contains("can't sound better"))
    }

    @Test func warnsThatLossyToLossyLosesQuality() {
        let plan = OutputPlan.forAudio(output: .mp3, source: .aac, support: decodesAV1)
        #expect(plan.work == .convert)
        #expect(plan.detail.contains("loses a little quality"))
    }

    @Test func mapsAudioOutputsToYtDlpFormats() {
        #expect(AudioOutput.original.ytDlpFormat == nil)
        #expect(AudioOutput.m4a.ytDlpFormat == "m4a")
        #expect(AudioOutput.allCases.filter(\.isLossless) == [.flac, .alac, .wav])
    }
}

/// Reading yt-dlp's codec strings, and what this Mac plays.
struct CodecTests {
    @Test(arguments: [
        ("avc1.64002A", VideoCodec.h264), ("avc3.640028", .h264),
        ("av01.0.13M.08", .av1),
        ("vp09.02.51.10", .vp9), ("vp9", .vp9),
        ("hvc1.2.4.L153.B0", .hevc), ("hev1.1.6.L120.90", .hevc),
        ("vp8", .vp8),
        ("none", .other),
    ])
    func recognizesVideoCodecs(string: String, codec: VideoCodec) {
        #expect(VideoCodec(codecString: string) == codec)
    }

    @Test(arguments: [
        ("mp4a.40.2", AudioCodec.aac), ("mp4a.40.5", .aac), ("mp4a.40.34", .mp3), ("mp3", .mp3),
        ("opus", .opus), ("vorbis", .vorbis), ("ac-3", .ac3), ("ec-3", .eac3),
        ("flac", .flac), ("alac", .alac), ("dtsc", .dts), ("none", .other),
    ])
    func recognizesAudioCodecs(string: String, codec: AudioCodec) {
        #expect(AudioCodec(codecString: string) == codec)
    }

    @Test func treatsMissingCodecsAsOther() {
        #expect(VideoCodec(codecString: nil) == .other)
        #expect(AudioCodec(codecString: nil) == .other)
    }

    @Test func quickTimePlaysAV1OnlyWithHardwareDecoding() {
        #expect(PlaybackSupport(decodesAV1: true).quickTimePlays(VideoCodec.av1))
        #expect(!PlaybackSupport(decodesAV1: false).quickTimePlays(VideoCodec.av1))
        for support in [PlaybackSupport(decodesAV1: true), PlaybackSupport(decodesAV1: false)] {
            #expect(support.quickTimePlays(VideoCodec.h264))
            #expect(support.quickTimePlays(VideoCodec.hevc))
            #expect(!support.quickTimePlays(VideoCodec.vp9))
            #expect(support.quickTimePlays(AudioCodec.aac))
            #expect(!support.quickTimePlays(AudioCodec.vorbis))
        }
    }

    @Test func automaticPrefersAV1OnlyWhereItPlays() {
        let decodesAV1 = PlaybackSupport(decodesAV1: true), noAV1 = PlaybackSupport(decodesAV1: false)
        #expect(VideoCodec.av1.automaticRank(support: decodesAV1) < VideoCodec.h264.automaticRank(support: decodesAV1))
        #expect(VideoCodec.h264.automaticRank(support: noAV1) < VideoCodec.av1.automaticRank(support: noAV1))
        #expect(VideoCodec.hevc.automaticRank(support: noAV1) < VideoCodec.h264.automaticRank(support: noAV1))
    }

    @Test func listsCodecsMostEfficientFirst() {
        let sorted = VideoCodec.allCases.sorted { $0.displayRank < $1.displayRank }
        #expect(sorted == [.av1, .hevc, .vp9, .h264, .vp8, .other])
    }

    @Test(arguments: [
        (4320, "8K", "4320p"), (2160, "4K", "2160p"), (1440, "1440p", "QHD"),
        (1080, "1080p", "Full HD"), (720, "720p", "HD"), (480, "480p", "SD"),
    ])
    func namesQualities(height: Int, name: String, detail: String) {
        let tier = QualityTier(height: height)
        #expect(tier.name == name)
        #expect(tier.detail == detail)
    }

    @Test func snapsNearlyStandardHeights() {
        #expect(QualityTier(width: 1920, height: 1088)?.height == 1080)
        #expect(QualityTier(width: nil, height: 1076)?.height == 1080)
        #expect(QualityTier(width: nil, height: nil) == nil)
        #expect(QualityTier(width: 0, height: 0) == nil)
    }
}
