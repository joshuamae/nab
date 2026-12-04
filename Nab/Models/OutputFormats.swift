import Foundation

/// What the person wants out of the link.
enum DownloadKind: String, CaseIterable, Identifiable, Sendable {
    case videoAndAudio, videoOnly, audioOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .videoAndAudio: "Video"
        case .videoOnly: "Video Only"
        case .audioOnly: "Audio Only"
        }
    }

    var includesVideo: Bool { self != .audioOnly }
    var includesAudio: Bool { self != .videoOnly }
}

/// Containers yt-dlp can merge into (`--merge-output-format`).
enum Container: String, CaseIterable, Identifiable, Sendable {
    case mp4, mov, mkv, webm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mp4: "MP4"
        case .mov: "QuickTime Movie"
        case .mkv: "Matroska (MKV)"
        case .webm: "WebM"
        }
    }

    var fileExtension: String { rawValue }

    var summary: String {
        switch self {
        case .mp4: "Opens in QuickTime, Photos and almost every app."
        case .mov: "Apple's movie format. Opens in QuickTime and Final Cut Pro."
        case .mkv: "Holds any codec without conversion. Needs a player like IINA or VLC."
        case .webm: "Web format for VP9 and AV1. Needs a player like IINA or VLC."
        }
    }

    var opensInQuickTime: Bool { self == .mp4 || self == .mov }

    /// Codecs this container takes as they are, in a file Apple's apps can open where applicable.
    func accepts(_ codec: VideoCodec) -> Bool {
        switch self {
        case .mp4: [.h264, .hevc, .av1].contains(codec)
        case .mov: [.h264, .hevc].contains(codec)
        case .mkv: true
        case .webm: [.vp9, .av1, .vp8].contains(codec)
        }
    }

    func accepts(_ codec: AudioCodec) -> Bool {
        switch self {
        case .mp4: [.aac, .mp3, .alac, .ac3, .eac3, .flac].contains(codec)
        case .mov: [.aac, .mp3, .alac].contains(codec)
        case .mkv: true
        case .webm: [.opus, .vorbis].contains(codec)
        }
    }

    /// What ffmpeg re-encodes to when yt-dlp converts into this container.
    var conversionTarget: String {
        switch self {
        case .mp4, .mov: "H.264 and AAC"
        case .webm: "VP9 and Opus"
        case .mkv: "its default codecs"
        }
    }
}

/// Audio-only results (`-x --audio-format`).
enum AudioOutput: String, CaseIterable, Identifiable, Sendable {
    case original, m4a, mp3, flac, alac, wav, opus

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: "Original"
        case .m4a: "AAC (M4A)"
        case .mp3: "MP3"
        case .flac: "FLAC"
        case .alac: "Apple Lossless"
        case .wav: "WAV"
        case .opus: "Opus"
        }
    }

    /// Value for `--audio-format`; `nil` keeps the source codec.
    var ytDlpFormat: String? { self == .original ? nil : rawValue }

    var codec: AudioCodec? {
        switch self {
        case .original, .wav: nil
        case .m4a: .aac
        case .mp3: .mp3
        case .flac: .flac
        case .alac: .alac
        case .opus: .opus
        }
    }

    var isLossless: Bool { self == .flac || self == .alac || self == .wav }
}

/// How the chosen streams become the final file, in the terms the README promises:
/// a quick repackage or a slow conversion, and whether QuickTime opens the result.
struct OutputPlan: Hashable, Sendable {
    enum Work: Hashable, Sendable {
        case none
        case repackage
        case convert
    }

    let work: Work
    let headline: String
    let detail: String
    let playsInQuickTime: Bool
    /// `false` when the site doesn't name the codecs, so whether QuickTime plays the file
    /// can't be told before it's downloaded.
    var isPlaybackKnown = true

    /// A single file whose codecs the site doesn't name, judged by its file type. yt-dlp leaves
    /// a file that's already in the container as it is, and Matroska takes any codec.
    static func forUnnamedCodecs(container: Container, sourceExtension: String?) -> OutputPlan {
        let fileType = sourceExtension?.lowercased()
        if fileType == container.fileExtension {
            return OutputPlan(
                work: .none,
                headline: "No conversion",
                detail: "The site doesn't say which codecs this file uses. It's already \(container.displayName), so it's saved as it is.",
                playsInQuickTime: false,
                isPlaybackKnown: false
            )
        }
        if container == .mkv {
            return OutputPlan(
                work: .repackage,
                headline: "Quick repackage",
                detail: "The site doesn't say which codecs this file uses. Matroska holds any codec, so the streams are copied as they are.",
                playsInQuickTime: false,
                isPlaybackKnown: false
            )
        }
        let file = fileType.map { "\($0.uppercased()) file" } ?? "file"
        return OutputPlan(
            work: .convert,
            headline: "Slow conversion",
            detail: "The site doesn't say which codecs this \(file) uses, so FFmpeg re-encodes it to \(container.conversionTarget) for \(container.displayName). This takes a while and loses a little quality. Choose Matroska to keep the streams as they are.",
            playsInQuickTime: container.opensInQuickTime
        )
    }

    static func forVideo(
        container: Container,
        video: VideoCodec,
        audio: AudioCodec?,
        support: PlaybackSupport = .current
    ) -> OutputPlan {
        let videoFits = container.accepts(video)
        let audioFits = audio.map(container.accepts) ?? true

        if videoFits && audioFits {
            let playable = container.opensInQuickTime
                && support.quickTimePlays(video)
                && (audio.map(support.quickTimePlays) ?? true)
            return OutputPlan(
                work: .repackage,
                headline: "Quick repackage",
                detail: "The streams are copied into \(container.displayName) as they are. No quality is lost.",
                playsInQuickTime: playable
            )
        }

        let reason: String
        if !videoFits {
            reason = "\(video.displayName) video can't go into \(container.displayName)"
        } else {
            reason = "\(audio?.displayName ?? "This") audio can't go into \(container.displayName)"
        }
        let advice = !videoFits
            ? "Choose Matroska to keep \(video.displayName) without converting."
            : "Choose a different audio format to avoid converting."
        return OutputPlan(
            work: .convert,
            headline: "Slow conversion",
            detail: "\(reason), so FFmpeg re-encodes the file to \(container.conversionTarget). This takes a while and loses a little quality. \(advice)",
            playsInQuickTime: container.opensInQuickTime
        )
    }

    static func forAudio(output: AudioOutput, source: AudioCodec, support: PlaybackSupport = .current) -> OutputPlan {
        switch output {
        case .original:
            return OutputPlan(
                work: .none,
                headline: "No conversion",
                detail: "The \(source.displayName) audio is saved exactly as the site serves it.",
                playsInQuickTime: support.quickTimePlays(source)
            )
        case _ where output.codec == source:
            return OutputPlan(
                work: .repackage,
                headline: "Quick repackage",
                detail: "The audio is already \(source.displayName), so it is copied without re-encoding.",
                playsInQuickTime: output != .opus
            )
        case _ where output.isLossless:
            return OutputPlan(
                work: .convert,
                headline: "Conversion",
                detail: "Converted to \(output.displayName). The file is much larger, but it can't sound better than the \(source.displayName) source.",
                playsInQuickTime: output != .opus
            )
        default:
            return OutputPlan(
                work: .convert,
                headline: "Conversion",
                detail: "Re-encoded from \(source.displayName) to \(output.displayName). Converting between lossy formats loses a little quality.",
                playsInQuickTime: output != .opus
            )
        }
    }
}
