import Foundation
import VideoToolbox

/// Video codecs the app tells apart. yt-dlp reports RFC 6381 strings such as `avc1.64002A`.
enum VideoCodec: String, CaseIterable, Sendable, Hashable, Identifiable {
    case av1, hevc, vp9, h264, vp8, other

    var id: String { rawValue }

    init(codecString: String?) {
        let value = (codecString ?? "").lowercased()
        switch true {
        case value.hasPrefix("av01"), value == "av1": self = .av1
        case value.hasPrefix("hvc1"), value.hasPrefix("hev1"), value.hasPrefix("hevc"), value.hasPrefix("h265"): self = .hevc
        case value.hasPrefix("vp09"), value.hasPrefix("vp9"): self = .vp9
        case value.hasPrefix("avc1"), value.hasPrefix("avc3"), value.hasPrefix("h264"): self = .h264
        case value.hasPrefix("vp08"), value.hasPrefix("vp8"): self = .vp8
        default: self = .other
        }
    }

    var displayName: String {
        switch self {
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .vp9: "VP9"
        case .h264: "H.264"
        case .vp8: "VP8"
        case .other: "Other"
        }
    }

    /// One plain-language line about what the codec means for the person downloading.
    var plainSummary: String {
        switch self {
        case .av1: "Smallest files for the quality. Newest codec."
        case .hevc: "Small files. Apple's preferred codec."
        case .vp9: "Small files. Google's codec; Apple apps can't play it."
        case .h264: "Plays everywhere. Larger files."
        case .vp8: "Older web codec."
        case .other: "An uncommon codec."
        }
    }

    /// Order used for "Automatic": efficient codecs this Mac can play come first.
    func automaticRank(support: PlaybackSupport) -> Int {
        switch self {
        case .hevc: 0
        case .av1: support.decodesAV1 ? 1 : 4
        case .h264: 2
        case .vp9: 3
        case .vp8: 5
        case .other: 6
        }
    }

    /// Display order: most efficient first.
    var displayRank: Int {
        switch self {
        case .av1: 0
        case .hevc: 1
        case .vp9: 2
        case .h264: 3
        case .vp8: 4
        case .other: 5
        }
    }
}

/// Audio codecs the app tells apart.
enum AudioCodec: String, CaseIterable, Sendable, Hashable {
    case aac, opus, vorbis, mp3, ac3, eac3, flac, alac, dts, other

    init(codecString: String?) {
        let value = (codecString ?? "").lowercased()
        switch true {
        case value == "mp4a.40.34", value.hasPrefix("mp4a.6b"), value.hasPrefix("mp4a.69"), value.hasPrefix("mp3"): self = .mp3
        case value.hasPrefix("mp4a"), value.hasPrefix("aac"): self = .aac
        case value.hasPrefix("opus"): self = .opus
        case value.hasPrefix("vorbis"): self = .vorbis
        case value.hasPrefix("ac-3"), value.hasPrefix("ac3"): self = .ac3
        case value.hasPrefix("ec-3"), value.hasPrefix("eac3"): self = .eac3
        case value.hasPrefix("flac"): self = .flac
        case value.hasPrefix("alac"): self = .alac
        case value.hasPrefix("dts"): self = .dts
        default: self = .other
        }
    }

    var displayName: String {
        switch self {
        case .aac: "AAC"
        case .opus: "Opus"
        case .vorbis: "Vorbis"
        case .mp3: "MP3"
        case .ac3: "Dolby Digital"
        case .eac3: "Dolby Digital Plus"
        case .flac: "FLAC"
        case .alac: "Apple Lossless"
        case .dts: "DTS"
        case .other: "Other"
        }
    }

    /// Preference when choosing audio automatically for a container.
    func automaticRank(for container: Container) -> Int {
        switch container {
        case .mp4, .mov:
            switch self {
            case .aac: 0
            case .eac3: 1
            case .ac3: 2
            case .alac: 3
            case .mp3: 4
            default: 10
            }
        case .webm:
            self == .opus ? 0 : (self == .vorbis ? 1 : 10)
        case .mkv:
            switch self {
            case .opus: 0
            case .aac: 1
            default: 2
            }
        }
    }
}

/// What this Mac can play natively, measured once at launch.
struct PlaybackSupport: Sendable {
    let decodesAV1: Bool

    static let current = PlaybackSupport(decodesAV1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))

    func quickTimePlays(_ codec: VideoCodec) -> Bool {
        switch codec {
        case .h264, .hevc: true
        case .av1: decodesAV1
        case .vp9, .vp8, .other: false
        }
    }

    func quickTimePlays(_ codec: AudioCodec) -> Bool {
        switch codec {
        case .aac, .mp3, .alac, .ac3, .eac3, .flac: true
        case .opus, .vorbis, .dts, .other: false
        }
    }
}
