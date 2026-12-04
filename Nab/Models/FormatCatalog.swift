import Foundation

/// A resolution class such as 1080p, derived from width and height so that
/// letterboxed (1920×800) and portrait (1080×1920) videos land in the tier people expect.
struct QualityTier: Hashable, Comparable, Identifiable, Sendable {
    let height: Int

    var id: Int { height }

    static func < (lhs: QualityTier, rhs: QualityTier) -> Bool { lhs.height < rhs.height }

    static let standardHeights = [144, 240, 360, 480, 720, 1080, 1440, 2160, 4320]

    init(height: Int) { self.height = height }

    /// The quality a site names in its own label, such as YouTube's "480p" or "2160p60 HDR".
    /// The label wins over the size: YouTube serves some 608×1080 Shorts streams as 480p.
    init?(label: String?) {
        guard let label else { return nil }
        let digits = label.prefix(while: \.isNumber)
        guard digits.count >= 3, label.dropFirst(digits.count).first == "p", let height = Int(digits) else {
            return nil
        }
        self.height = height
    }

    init?(width: Int?, height: Int?) {
        switch (width, height) {
        case let (w?, h?) where w > 0 && h > 0:
            let nominal = max(min(w, h), Int((Double(max(w, h)) * 9 / 16).rounded()))
            self.height = Self.snap(nominal)
        case let (_, h?) where h > 0:
            self.height = Self.snap(h)
        default:
            return nil
        }
    }

    private static func snap(_ value: Int) -> Int {
        standardHeights.first { abs(value - $0) <= $0 / 10 } ?? value
    }

    /// The everyday name: "4K", "1080p".
    var name: String {
        switch height {
        case 4320...: "8K"
        case 2160..<4320: "4K"
        default: "\(height)p"
        }
    }

    /// The secondary label shown next to the name.
    var detail: String {
        switch height {
        case 4320...: "4320p"
        case 2160..<4320: "2160p"
        case 1440..<2160: "QHD"
        case 1080..<1440: "Full HD"
        case 720..<1080: "HD"
        default: "SD"
        }
    }
}

enum DynamicRange: String, Hashable, Sendable {
    case sdr, hdr

    var displayName: String { self == .sdr ? "SDR" : "HDR" }
}

/// A frame-rate class at one resolution. Only "standard" and "high" matter for choosing.
struct FrameRateOption: Hashable, Identifiable, Sendable {
    let isHigh: Bool
    let fps: Int

    var id: Bool { isHigh }
    var label: String { "\(fps) fps" }
}

struct VideoStream: Identifiable, Hashable, Sendable {
    let format: MediaFormat
    let tier: QualityTier
    let codec: VideoCodec
    let isHighFrameRate: Bool
    let fps: Int
    let range: DynamicRange
    let includesAudio: Bool
    let bytes: Int64?

    var id: String { format.id }
    var audioCodec: AudioCodec? { includesAudio ? AudioCodec(codecString: format.acodec) : nil }

    /// DASH/HTTPS streams report exact sizes and download reliably; prefer them over HLS.
    fileprivate var rankKey: (Int, Double) {
        let direct = format.transferProtocol?.hasPrefix("http") == true ? 1 : 0
        return (direct, format.vbr ?? format.tbr ?? 0)
    }
}

struct AudioStream: Identifiable, Hashable, Sendable {
    let format: MediaFormat
    let codec: AudioCodec
    let channels: Int?
    let bitrate: Double?
    let language: String
    let isDRC: Bool
    let isOriginalTrack: Bool
    let bytes: Int64?

    var id: String { format.id }

    var channelLabel: String {
        switch channels {
        case 1: "Mono"
        case 2: "Stereo"
        case 6: "5.1"
        case 8: "7.1"
        case let n?: "\(n) channels"
        case nil: "Stereo"
        }
    }

    var title: String {
        var parts = [codec.displayName, channelLabel]
        if let bitrate { parts.append("\(Int(bitrate.rounded())) kbps") }
        return parts.joined(separator: " · ")
    }
}

struct AudioTrack: Identifiable, Hashable, Sendable {
    let language: String
    let name: String
    let isOriginal: Bool

    var id: String { language }
}

/// An audio choice: the best stream for one codec and channel layout.
struct AudioOption: Identifiable, Hashable, Sendable {
    let stream: AudioStream

    var id: String { "\(stream.codec.rawValue)-\(stream.channels ?? 2)" }
    var title: String { stream.title }
}

enum Availability: Hashable, Sendable {
    case available
    case unavailable(String)

    var isAvailable: Bool { self == .available }

    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

struct CodecChoice: Identifiable, Hashable, Sendable {
    let codec: VideoCodec
    let availability: Availability
    let bytes: Int64?

    var id: VideoCodec { codec }
}

/// Everything the format picker needs, computed once from a report and then only queried.
///
/// Building this walks every format, so it happens off the main actor when a report
/// arrives; views and view models only read the precomputed results.
struct FormatCatalog: Sendable {
    let duration: Double?
    /// Video-bearing streams, best first.
    let videoStreams: [VideoStream]
    /// Audio-only streams, best first, with DRC variants removed when a plain one exists.
    let audioStreams: [AudioStream]
    /// Resolutions on offer, highest first.
    let tiers: [QualityTier]
    /// Every codec this video is offered in, most efficient first.
    let codecs: [VideoCodec]
    let audioTracks: [AudioTrack]
    /// `true` when audio comes as separate streams (YouTube-style DASH), `false` when it is
    /// only ever muxed into the video (many smaller sites).
    let hasSeparateAudio: Bool

    private let highestTierByCodec: [VideoCodec: QualityTier]

    var hasVideo: Bool { !videoStreams.isEmpty }
    var hasAudio: Bool { !audioStreams.isEmpty || videoStreams.contains(where: \.includesAudio) }

    init(report: MediaReport) {
        duration = report.duration
        let media = report.formats.filter { $0.isMedia && !$0.hasDRM }

        let video: [VideoStream] = media.filter(\.hasVideo).compactMap { format in
            guard let tier = QualityTier(label: format.formatNote) ?? QualityTier(width: format.width, height: format.height) else {
                return nil
            }
            let fps = Int((format.fps ?? 30).rounded())
            let rangeName = (format.dynamicRange ?? "SDR").uppercased()
            return VideoStream(
                format: format,
                tier: tier,
                codec: VideoCodec(codecString: format.vcodec),
                isHighFrameRate: fps > 32,
                fps: fps,
                range: rangeName == "SDR" ? .sdr : .hdr,
                includesAudio: format.hasAudio,
                bytes: format.estimatedBytes(duration: report.duration)
            )
        }

        let rawAudio: [AudioStream] = media.filter { $0.hasAudio && !$0.hasVideo }.map { format in
            let note = (format.formatNote ?? "").lowercased()
            return AudioStream(
                format: format,
                codec: AudioCodec(codecString: format.acodec),
                channels: format.audioChannels,
                bitrate: format.abr ?? format.tbr,
                language: format.language ?? "und",
                isDRC: format.id.hasSuffix("-drc") || note.contains("drc"),
                isOriginalTrack: note.contains("original"),
                bytes: format.estimatedBytes(duration: report.duration)
            )
        }
        // Drop streams whose codec yt-dlp couldn't name, and DRC variants, when better ones exist.
        let known = rawAudio.filter { $0.codec != .other }
        let candidates = known.isEmpty ? rawAudio : known
        let plain = candidates.filter { !$0.isDRC }
        // yt-dlp lists formats worst first, so when bitrates are equal or unknown (as with a
        // livestream's HLS audio), the stream listed later is the better one.
        let position = Dictionary(report.formats.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let audio = (plain.isEmpty ? candidates : plain).sorted { lhs, rhs in
            let left = lhs.bitrate ?? 0, right = rhs.bitrate ?? 0
            if left != right { return left > right }
            return (position[lhs.format.id] ?? 0) > (position[rhs.format.id] ?? 0)
        }

        hasSeparateAudio = !audio.isEmpty
        let prefersVideoOnly = hasSeparateAudio
        videoStreams = video.sorted { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if prefersVideoOnly, lhs.includesAudio != rhs.includesAudio { return !lhs.includesAudio }
            return lhs.rankKey > rhs.rankKey
        }
        audioStreams = audio

        tiers = Array(Set(video.map(\.tier))).sorted(by: >)
        codecs = Array(Set(video.map(\.codec))).sorted { $0.displayRank < $1.displayRank }

        var highest: [VideoCodec: QualityTier] = [:]
        for stream in video where highest[stream.codec].map({ stream.tier > $0 }) ?? true {
            highest[stream.codec] = stream.tier
        }
        highestTierByCodec = highest

        var tracks: [String: AudioTrack] = [:]
        for stream in audio {
            let existing = tracks[stream.language]
            tracks[stream.language] = AudioTrack(
                language: stream.language,
                name: Self.languageName(stream.language),
                isOriginal: (existing?.isOriginal ?? false) || stream.isOriginalTrack
            )
        }
        audioTracks = tracks.values.sorted {
            if $0.isOriginal != $1.isOriginal { return $0.isOriginal }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Queries

    func streams(at tier: QualityTier) -> [VideoStream] {
        videoStreams.filter { $0.tier == tier }
    }

    /// Frame-rate classes at a resolution, highest first.
    func frameRates(at tier: QualityTier) -> [FrameRateOption] {
        let byClass = Dictionary(grouping: streams(at: tier), by: \.isHighFrameRate)
        return byClass.map { isHigh, streams in
            FrameRateOption(isHigh: isHigh, fps: streams.map(\.fps).max() ?? 30)
        }
        .sorted { $0.isHigh && !$1.isHigh }
    }

    func dynamicRanges(at tier: QualityTier, highFrameRate: Bool) -> [DynamicRange] {
        let ranges = Set(streams(at: tier).filter { $0.isHighFrameRate == highFrameRate }.map(\.range))
        return [.hdr, .sdr].filter(ranges.contains)
    }

    func candidates(tier: QualityTier, highFrameRate: Bool, range: DynamicRange) -> [VideoStream] {
        streams(at: tier).filter { $0.isHighFrameRate == highFrameRate && $0.range == range }
    }

    /// Every codec the video has, with whether it exists for this exact choice and, if not, why.
    func codecChoices(tier: QualityTier, highFrameRate: Bool, range: DynamicRange) -> [CodecChoice] {
        let atTier = streams(at: tier)
        let matching = candidates(tier: tier, highFrameRate: highFrameRate, range: range)
        return codecs.map { codec in
            if let best = matching.first(where: { $0.codec == codec }) {
                return CodecChoice(codec: codec, availability: .available, bytes: best.bytes)
            }
            let reason: String
            let atThisTier = atTier.filter { $0.codec == codec }
            if atThisTier.isEmpty {
                if let highest = highestTierByCodec[codec], highest < tier {
                    reason = "Only up to \(highest.name)"
                } else {
                    reason = "Not offered at \(tier.name)"
                }
            } else if !atThisTier.contains(where: { $0.isHighFrameRate == highFrameRate }) {
                let fps = atThisTier.map(\.fps).max() ?? 30
                reason = "Only \(fps) fps at \(tier.name)"
            } else {
                reason = range == .hdr ? "Not offered in HDR" : "Only offered in HDR"
            }
            return CodecChoice(codec: codec, availability: .unavailable(reason), bytes: nil)
        }
    }

    func audioOptions(language: String?) -> [AudioOption] {
        let pool = audioStreams.filter { language == nil || $0.language == language }
        var seen = Set<String>()
        var options: [AudioOption] = []
        for stream in pool {
            let option = AudioOption(stream: stream)
            if seen.insert(option.id).inserted { options.append(option) }
        }
        return options
    }

    var defaultAudioTrack: AudioTrack? { audioTracks.first }

    /// A plain-language note when the best resolutions are limited to some codecs,
    /// e.g. "4K is only offered as AV1 and VP9."
    func codecNote(for tier: QualityTier) -> String? {
        let offered = Set(streams(at: tier).map(\.codec))
        guard offered.count < codecs.count, !offered.isEmpty else { return nil }
        let names = codecs.filter(offered.contains).map(\.displayName)
        return "\(tier.name) is only offered as \(ListFormatter.localizedString(byJoining: names))."
    }

    private static func languageName(_ code: String) -> String {
        guard code != "und" else { return "Default" }
        return Locale.current.localizedString(forIdentifier: code) ?? code
    }
}
