import Foundation

/// Everything that decides the yt-dlp command, as plain values.
///
/// View models fill this in from the person's choices; `arguments` turns it into the
/// argument array. Keeping it a value type makes the command easy to test and cheap to
/// rebuild whenever a choice changes.
struct CommandSpec: Equatable, Sendable {
    enum ContainerHandling: Equatable, Sendable {
        /// Merge (and remux single files) into the container without re-encoding.
        case repackage(Container)
        /// Merge losslessly into MKV, then re-encode into the container.
        case convert(Container)
    }

    enum SubtitleDelivery: String, CaseIterable, Identifiable, Sendable {
        case embed, files, both

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .embed: "Embedded in the video"
            case .files: "Separate files"
            case .both: "Both"
            }
        }
    }

    enum SponsorBlock: String, CaseIterable, Identifiable, Sendable {
        case off, mark, remove

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .off: "Off"
            case .mark: "Mark as chapters"
            case .remove: "Remove sponsor segments"
            }
        }
    }

    struct Subtitles: Equatable, Sendable {
        var languages: [String]
        var includesAutomatic: Bool
        var includesManual: Bool
        var delivery: SubtitleDelivery
        var convertToSRT: Bool
    }

    struct ExtraArgument: Equatable, Sendable {
        var flag: String
        var value: String?
        var isSecret: Bool
    }

    var url: String
    var formatSelector: String?
    var formatSort: String?
    var container: ContainerHandling?
    /// The height of the video being converted, which sets the bitrate of a conversion.
    var conversionHeight: Int?
    var extractAudio: AudioOutput?
    var subtitles: Subtitles?
    var embedChapters = false
    var splitChapters = false
    var embedThumbnail = false
    var embedMetadata = false
    var sponsorBlock: SponsorBlock = .off
    var liveFromStart = false
    var playlistItems: String?
    var outputFolder: String?
    var outputTemplate: String?
    /// Options set in All Options. They come last so that, as with yt-dlp itself, the later
    /// spelling of an option wins over the everyday choice.
    var extra: [ExtraArgument] = []

    /// The `--compat-options` value that has yt-dlp delete subtitle files after embedding
    /// them, even when `--write-subs` asked for them.
    static let noKeepSubs = "no-keep-subs"

    /// Whether `--compat-options` values, in order, leave `no-keep-subs` on. They add up the
    /// way yt-dlp adds them up: `all` and the youtube-dl aliases include it, and a leading `-`
    /// takes a value away again.
    static func turnsOnNoKeepSubs(_ compatOptions: [String]) -> Bool {
        var isOn = false
        for value in compatOptions.flatMap({ $0.split(separator: ",") }) {
            var name = value.trimmingCharacters(in: .whitespaces).lowercased()
            let takesAway = name.hasPrefix("-")
            if takesAway { name.removeFirst() }
            if [noKeepSubs, "all", "youtube-dl", "youtube-dlc"].contains(name) { isOn = !takesAway }
        }
        return isOn
    }

    /// The arguments after `yt-dlp`, ending with the URL.
    var arguments: [String] {
        arguments(maskingSecrets: false)
    }

    func arguments(maskingSecrets: Bool) -> [String] {
        words(maskingSecrets: maskingSecrets).flatMap(\.arguments)
    }

    /// The arguments grouped as a person reads them: each option with its value, then the link.
    func words(maskingSecrets: Bool) -> [CommandWord] {
        var words: [CommandWord] = []
        func add(_ option: String, _ value: String? = nil) {
            words.append(CommandWord(option: option, value: value))
        }

        if let formatSelector { add("-f", formatSelector) }
        if let formatSort { add("-S", formatSort) }

        if let extractAudio {
            add("-x")
            if let format = extractAudio.ytDlpFormat {
                add("--audio-format", format)
                add("--audio-quality", "0")
            }
        } else {
            switch container {
            case .repackage(let container)?:
                add("--merge-output-format", container.rawValue)
                add("--remux-video", container.rawValue)
            case .convert(let container)?:
                add("--merge-output-format", "mkv")
                add("--recode-video", container.rawValue)
                add("--postprocessor-args", "VideoConvertor:" + VideoConversion.ffmpegArguments(for: container, height: conversionHeight))
            case nil:
                break
            }
        }

        if let subtitles, !subtitles.languages.isEmpty {
            // yt-dlp keeps the subtitle files --write-subs asked for, even after embedding them,
            // unless no-keep-subs is on. --embed-subs alone takes a language's own subtitles and
            // deletes them afterwards, but only while no-keep-subs is off: with it on (from All
            // Options), --embed-subs alone downloads no subtitles at all.
            let allOptionsDeleteFiles = Self.turnsOnNoKeepSubs(extra.filter { $0.flag == "--compat-options" }.compactMap(\.value))
            let embedsOnly = subtitles.delivery == .embed
            let writesManual = subtitles.includesManual && (!embedsOnly || subtitles.includesAutomatic || allOptionsDeleteFiles)
            if writesManual { add("--write-subs") }
            if subtitles.includesAutomatic { add("--write-auto-subs") }
            add("--sub-langs", subtitles.languages.joined(separator: ","))
            if subtitles.convertToSRT { add("--convert-subs", "srt") }
            if subtitles.delivery != .files { add("--embed-subs") }
            if embedsOnly, writesManual, !allOptionsDeleteFiles { add("--compat-options", Self.noKeepSubs) }
        }

        if embedChapters { add("--embed-chapters") }
        if splitChapters { add("--split-chapters") }
        if embedThumbnail { add("--embed-thumbnail") }
        if embedMetadata { add("--embed-metadata") }
        switch sponsorBlock {
        case .off: break
        case .mark: add("--sponsorblock-mark", "all")
        case .remove: add("--sponsorblock-remove", "sponsor,selfpromo,interaction")
        }
        if liveFromStart { add("--live-from-start") }
        if let playlistItems { add("-I", playlistItems) }
        if let outputFolder { add("-P", outputFolder) }
        if let outputTemplate { add("-o", outputTemplate) }

        for extra in self.extra {
            add(extra.flag, extra.value.map { maskingSecrets && extra.isSecret ? "••••••" : $0 })
        }

        words.append(CommandWord(option: nil, value: url))
        return words
    }

    /// The command as someone would type it in Terminal.
    func displayString(maskingSecrets: Bool = true) -> String {
        (["yt-dlp"] + arguments(maskingSecrets: maskingSecrets).map(ShellQuoting.quote)).joined(separator: " ")
    }
}

/// One option and its value, or the link on its own, so a command can be laid out without
/// separating an option from its value.
struct CommandWord: Hashable, Sendable {
    /// The option as written, such as `-f`; `nil` for the link.
    let option: String?
    let value: String?

    var arguments: [String] { [option, value].compactMap { $0 } }
}

/// Arguments the app adds when it runs yt-dlp itself, so it can show progress and find the
/// finished file. They are not part of the command shown to the person.
/// The encoder settings for a conversion. They're spelled out because the built-in FFmpeg
/// leaves out x264 to stay LGPL, and without it FFmpeg's default MP4 encoder is the old
/// MPEG-4 Part 2 one. VideoToolbox encodes H.264 in hardware instead; the bitrate follows the
/// video's height, roughly what YouTube recommends for uploads.
enum VideoConversion {
    static func ffmpegArguments(for container: Container, height: Int?) -> String {
        switch container {
        case .webm:
            "-c:v libvpx-vp9 -crf 32 -b:v 0 -row-mt 1 -c:a libopus -b:a 160k"
        case .mp4, .mov, .mkv:
            "-c:v h264_videotoolbox -b:v \(bitrate(forHeight: height)) -allow_sw 1 -c:a aac -b:a 192k"
        }
    }

    static func bitrate(forHeight height: Int?) -> String {
        switch height ?? 1080 {
        case 2160...: "40M"
        case 1440...: "16M"
        case 1080...: "8M"
        case 720...: "5M"
        case 480...: "2500k"
        default: "1500k"
        }
    }
}

enum AppPlumbing {
    static let progressMarker = "EZP"
    static let postprocessMarker = "EZPP"
    static let fileMarker = "EZFILE"

    static let arguments: [String] = [
        "--newline",
        "--progress",
        "--color", "never",
        "--no-simulate",
        "--progress-template",
        "download:\(progressMarker) %(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s|%(info.format_id)s|%(info.playlist_index)s|%(info.n_entries)s",
        "--progress-template",
        "postprocess:\(postprocessMarker) %(progress.status)s|%(progress.postprocessor)s",
        "--print", "after_move:\(fileMarker) %(filepath)s",
    ]
}

enum ShellQuoting {
    private static let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=,@%+"))

    /// Single-quotes an argument for display when the shell would otherwise split or expand it.
    static func quote(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        if argument.unicodeScalars.allSatisfy(safe.contains) { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
