import Foundation
import Observation

/// The adaptive format picker for one video.
///
/// Each choice is a separate stored property, so a view that shows one choice only updates
/// when that choice changes. After any change, `reconcile()` narrows the later choices to what
/// the video offers for the earlier ones, in the order quality → frame rate → range → codec,
/// and caches everything the pickers display: menu labels, sizes and output plans. Views never
/// compute any of this in `body`.
@MainActor
@Observable
final class FormatChoicesViewModel {
    let catalog: FormatCatalog
    let support: PlaybackSupport

    // MARK: Choices

    var kind: DownloadKind { didSet { reconcile() } }
    var tier: QualityTier? { didSet { reconcile() } }
    var highFrameRate: Bool { didSet { reconcile() } }
    var range: DynamicRange { didSet { reconcile() } }
    /// `nil` means Automatic.
    var codec: VideoCodec? { didSet { reconcile() } }
    var audioLanguage: String? { didSet { reconcile() } }
    /// `nil` means Automatic.
    var audioOptionID: String? { didSet { reconcile() } }
    var container: Container { didSet { reconcile() } }
    var audioOutput: AudioOutput { didSet { reconcile() } }

    // MARK: Derived, cached

    private(set) var frameRateOptions: [FrameRateOption] = []
    private(set) var rangeOptions: [DynamicRange] = []
    private(set) var codecChoices: [CodecChoice] = []
    private(set) var audioOptions: [AudioOption] = []
    private(set) var selectedVideo: VideoStream?
    private(set) var selectedAudio: AudioStream?
    private(set) var automaticCodec: VideoCodec?
    private(set) var automaticAudio: AudioOption?
    private(set) var plan: OutputPlan?
    private(set) var estimatedBytes: Int64?
    private(set) var summary = ""
    /// Estimated size at each quality, for the quality menu.
    private(set) var tierSizes: [QualityTier: Int64] = [:]
    /// What each container would mean for the current streams, for the format menu.
    private(set) var containerPlans: [Container: OutputPlan] = [:]
    private(set) var audioOutputPlans: [AudioOutput: OutputPlan] = [:]
    /// Explains a choice the app had to change, e.g. when a codec doesn't exist at a new quality.
    private(set) var adjustmentNote: String?
    private(set) var tierNote: String?

    private var isReconciling = false

    init(
        catalog: FormatCatalog,
        container: Container = Preferences.defaultContainer,
        support: PlaybackSupport = .current
    ) {
        self.catalog = catalog
        self.support = support
        self.kind = catalog.hasVideo ? .videoAndAudio : .audioOnly
        let initial = Self.initialChoice(catalog: catalog, container: container, support: support)
        self.tier = initial.tier
        self.highFrameRate = initial.highFrameRate
        self.range = initial.range
        self.codec = nil
        self.audioLanguage = catalog.defaultAudioTrack?.language
        self.audioOptionID = nil
        self.container = container
        self.audioOutput = .original
        reconcile()
    }

    /// The best quality whose file will play on this Mac when the container is one QuickTime
    /// opens. People choose MP4 to get a file that just plays; a 4K file that QuickTime can't
    /// open is still one choice away, with a note saying why it isn't the default.
    ///
    /// Frame rate and range count too, because codecs differ between them: YouTube often has
    /// 4K AV1 only in HDR, with SDR in VP9 alone. At each quality the higher frame rate and
    /// SDR are tried first, and the first combination that plays is chosen.
    private static func initialChoice(
        catalog: FormatCatalog,
        container: Container,
        support: PlaybackSupport
    ) -> (tier: QualityTier?, highFrameRate: Bool, range: DynamicRange) {
        let fallback = (tier: catalog.tiers.first, highFrameRate: true, range: DynamicRange.sdr)
        guard container.opensInQuickTime else { return fallback }
        for tier in catalog.tiers {
            for frameRate in catalog.frameRates(at: tier) {
                let ranges = catalog.dynamicRanges(at: tier, highFrameRate: frameRate.isHigh)
                for range in [DynamicRange.sdr, .hdr] where ranges.contains(range) {
                    let codecs = Set(catalog.candidates(tier: tier, highFrameRate: frameRate.isHigh, range: range).map(\.codec))
                    if let codec = automaticCodec(among: Array(codecs), for: container, support: support),
                       container.accepts(codec), support.quickTimePlays(codec) {
                        return (tier, frameRate.isHigh, range)
                    }
                }
            }
        }
        return fallback
    }

    var availableKinds: [DownloadKind] {
        catalog.hasVideo ? DownloadKind.allCases : [.audioOnly]
    }

    /// Audio is muxed into the chosen video stream, so there is nothing separate to pick.
    var audioIsIncludedWithVideo: Bool { kind == .videoAndAudio && selectedVideo?.includesAudio == true }

    var effectiveCodec: VideoCodec? { codec ?? automaticCodec }

    var formatSelector: String? {
        switch kind {
        case .videoAndAudio:
            guard let video = selectedVideo else { return selectedAudio?.id }
            if let audio = selectedAudio, !video.includesAudio { return "\(video.id)+\(audio.id)" }
            return video.id
        case .videoOnly:
            return selectedVideo?.id
        case .audioOnly:
            return selectedAudio?.id ?? selectedVideo?.id
        }
    }

    /// The streams that will be downloaded, with their expected sizes, for overall progress.
    var expectedStreams: [ExpectedStream] {
        var streams: [ExpectedStream] = []
        if kind != .audioOnly, let video = selectedVideo {
            streams.append(ExpectedStream(formatID: video.id, bytes: video.bytes ?? 0, label: "video"))
        }
        if let audio = selectedAudio {
            streams.append(ExpectedStream(formatID: audio.id, bytes: audio.bytes ?? 0, label: "audio"))
        }
        return streams
    }

    // MARK: Between launches

    /// The choices as Nab saves them between launches.
    var saved: SavedVideoChoices {
        SavedVideoChoices(
            kind: kind,
            quality: tier?.height,
            highFrameRate: highFrameRate,
            range: range,
            codec: codec,
            audioLanguage: audioLanguage,
            audioOptionID: audioOptionID,
            container: container,
            audioOutput: audioOutput
        )
    }

    /// Puts back choices saved at the last launch, all at once, then narrows them to what the
    /// video offers now, as after any change. A choice that's gone falls back as it would then.
    func restore(_ saved: SavedVideoChoices) {
        isReconciling = true
        if availableKinds.contains(saved.kind) { kind = saved.kind }
        tier = saved.quality.map(QualityTier.init(height:))
        highFrameRate = saved.highFrameRate
        range = saved.range
        codec = saved.codec
        audioLanguage = saved.audioLanguage
        audioOptionID = saved.audioOptionID
        container = saved.container
        audioOutput = saved.audioOutput
        isReconciling = false
        reconcile()
    }

    // MARK: Reconciliation

    private func reconcile() {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        adjustmentNote = nil
        resolveVideo()
        resolveAudio()
        resolvePlans()
        summary = makeSummary()
    }

    private var needsVideoStream: Bool { kind.includesVideo || !catalog.hasSeparateAudio }

    private func resolveVideo() {
        guard needsVideoStream, let first = catalog.tiers.first else {
            selectedVideo = nil
            frameRateOptions = []
            rangeOptions = []
            codecChoices = []
            tierNote = nil
            automaticCodec = nil
            return
        }
        if tier.map(catalog.tiers.contains) != true { tier = first }
        let tier = self.tier ?? first

        frameRateOptions = catalog.frameRates(at: tier)
        if !frameRateOptions.contains(where: { $0.isHigh == highFrameRate }), let fallback = frameRateOptions.first {
            highFrameRate = fallback.isHigh
        }
        rangeOptions = catalog.dynamicRanges(at: tier, highFrameRate: highFrameRate)
        if !rangeOptions.contains(range), let fallback = rangeOptions.last {
            range = fallback
        }
        codecChoices = catalog.codecChoices(tier: tier, highFrameRate: highFrameRate, range: range)
        tierNote = qualityNote(for: tier)

        let available = codecChoices.filter(\.availability.isAvailable).map(\.codec)
        automaticCodec = Self.automaticCodec(among: available, for: container, support: support)
        if let chosen = codec, !available.contains(chosen) {
            let reason = codecChoices.first { $0.codec == chosen }?.availability.reason ?? "Not offered"
            adjustmentNote = "\(chosen.displayName) isn't available here (\(reason.lowercased())), so Automatic is used."
            codec = nil
        }
        selectedVideo = stream(tier: tier, highFrameRate: highFrameRate, range: range, codec: effectiveCodec)
    }

    private func stream(tier: QualityTier, highFrameRate: Bool, range: DynamicRange, codec: VideoCodec?) -> VideoStream? {
        let candidates = catalog.candidates(tier: tier, highFrameRate: highFrameRate, range: range)
            .filter { $0.codec == codec }
        // When the person wants no audio, a video-only stream is better than a muxed one.
        return kind == .videoOnly
            ? (candidates.first { !$0.includesAudio } ?? candidates.first)
            : candidates.first
    }

    /// Codecs the container takes as they are come first, then the most efficient this Mac plays.
    private static func automaticCodec(
        among codecs: [VideoCodec],
        for container: Container,
        support: PlaybackSupport
    ) -> VideoCodec? {
        codecs.min { lhs, rhs in
            let lhsFits = container.accepts(lhs), rhsFits = container.accepts(rhs)
            if lhsFits != rhsFits { return lhsFits }
            return lhs.automaticRank(support: support) < rhs.automaticRank(support: support)
        }
    }

    /// Explains what the quality menu can't: which codecs a quality comes in, and why higher
    /// qualities aren't the default when QuickTime couldn't play them.
    private func qualityNote(for tier: QualityTier) -> String? {
        func names(_ codecs: Set<VideoCodec>) -> String {
            ListFormatter.localizedString(byJoining: catalog.codecs.filter(codecs.contains).map(\.displayName))
        }
        if container.opensInQuickTime {
            let higher = catalog.tiers.filter { $0 > tier }
            let higherCodecs = Set(higher.flatMap { catalog.streams(at: $0).map(\.codec) })
            if !higher.isEmpty, !higherCodecs.contains(where: support.quickTimePlays) {
                let list = ListFormatter.localizedString(byJoining: higher.map(\.name))
                return "\(list) \(higher.count == 1 ? "is" : "are") also offered, but only as \(names(higherCodecs)), which QuickTime on this Mac can't play."
            }
            let codecs = Set(catalog.streams(at: tier).map(\.codec))
            if !codecs.contains(where: support.quickTimePlays) {
                return "\(tier.name) is only offered as \(names(codecs)), which QuickTime on this Mac can't play."
            }
        }
        return catalog.codecNote(for: tier)
    }

    private func resolveAudio() {
        guard kind.includesAudio, !audioIsIncludedWithVideo, catalog.hasSeparateAudio else {
            selectedAudio = nil
            audioOptions = []
            automaticAudio = nil
            return
        }
        if let language = audioLanguage, !catalog.audioTracks.contains(where: { $0.language == language }) {
            audioLanguage = catalog.defaultAudioTrack?.language
        }
        audioOptions = catalog.audioOptions(language: catalog.audioTracks.count > 1 ? audioLanguage : nil)
        automaticAudio = automaticAudio(for: container)

        if let chosen = audioOptionID, !audioOptions.contains(where: { $0.id == chosen }) {
            adjustmentNote = "That audio format isn't offered for this language, so Automatic is used."
            audioOptionID = nil
        }
        selectedAudio = (audioOptions.first { $0.id == audioOptionID } ?? automaticAudio)?.stream
    }

    private func automaticAudio(for container: Container) -> AudioOption? {
        audioOptions.min { lhs, rhs in
            let lhsRank = rank(lhs.stream.codec, container: container)
            let rhsRank = rank(rhs.stream.codec, container: container)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return (lhs.stream.bitrate ?? 0) > (rhs.stream.bitrate ?? 0)
        }
    }

    /// For audio-only downloads, prefer a source that avoids conversion; otherwise suit the container.
    private func rank(_ codec: AudioCodec, container: Container) -> Int {
        guard kind == .audioOnly else { return codec.automaticRank(for: container) }
        if let target = audioOutput.codec { return codec == target ? 0 : 1 }
        return codec == .opus || codec == .aac ? 0 : 1
    }

    private func resolvePlans() {
        let audioBytes = kind == .videoAndAudio ? (selectedAudio?.bytes ?? 0) : 0

        switch kind {
        case .audioOnly:
            let source = selectedAudio?.codec ?? selectedVideo?.audioCodec ?? .other
            plan = .forAudio(output: audioOutput, source: source, support: support)
            estimatedBytes = selectedAudio?.bytes ?? selectedVideo?.bytes
            audioOutputPlans = Dictionary(uniqueKeysWithValues: AudioOutput.allCases.map {
                ($0, OutputPlan.forAudio(output: $0, source: source, support: support))
            })
            containerPlans = [:]
            tierSizes = [:]

        case .videoAndAudio, .videoOnly:
            audioOutputPlans = [:]
            guard let video = selectedVideo else {
                plan = nil
                estimatedBytes = nil
                containerPlans = [:]
                tierSizes = [:]
                break
            }
            plan = videoPlan(for: container)
            estimatedBytes = video.bytes.map { $0 + audioBytes }

            containerPlans = Dictionary(uniqueKeysWithValues: Container.allCases.compactMap { container in
                videoPlan(for: container).map { (container, $0) }
            })

            var sizes: [QualityTier: Int64] = [:]
            for tier in catalog.tiers {
                let rates = catalog.frameRates(at: tier)
                let high = rates.contains { $0.isHigh == highFrameRate } ? highFrameRate : (rates.first?.isHigh ?? false)
                let ranges = catalog.dynamicRanges(at: tier, highFrameRate: high)
                let range = ranges.contains(self.range) ? self.range : (ranges.last ?? .sdr)
                let codecs = Set(catalog.candidates(tier: tier, highFrameRate: high, range: range).map(\.codec))
                let codec = codec.flatMap { codecs.contains($0) ? $0 : nil }
                    ?? Self.automaticCodec(among: Array(codecs), for: container, support: support)
                if let bytes = stream(tier: tier, highFrameRate: high, range: range, codec: codec)?.bytes {
                    sizes[tier] = bytes + audioBytes
                }
            }
            tierSizes = sizes
        }
    }

    /// The plan if this container were chosen, re-choosing Automatic codecs for it.
    private func videoPlan(for container: Container) -> OutputPlan? {
        let available = codecChoices.filter(\.availability.isAvailable).map(\.codec)
        guard let videoCodec = codec ?? Self.automaticCodec(among: available, for: container, support: support) ?? selectedVideo?.codec else {
            return nil
        }
        // A single file whose codecs the site doesn't name is judged by its file type.
        if videoCodec == .other, let video = selectedVideo, kind == .videoOnly || selectedAudio == nil {
            return .forUnnamedCodecs(container: container, sourceExtension: video.format.ext)
        }
        let audioCodec: AudioCodec?
        switch kind {
        case .videoOnly:
            audioCodec = nil
        case .audioOnly, .videoAndAudio:
            if audioIsIncludedWithVideo {
                audioCodec = selectedVideo?.audioCodec
            } else if let chosen = audioOptions.first(where: { $0.id == audioOptionID }) {
                audioCodec = chosen.stream.codec
            } else {
                audioCodec = automaticAudio(for: container)?.stream.codec
            }
        }
        return .forVideo(container: container, video: videoCodec, audio: audioCodec, support: support)
    }

    private func makeSummary() -> String {
        var parts: [String] = []
        switch kind {
        case .audioOnly:
            let source = selectedAudio?.title ?? "Audio"
            parts.append(audioOutput == .original ? source : "\(audioOutput.displayName) from \(source)")
        case .videoAndAudio, .videoOnly:
            guard let video = selectedVideo else { return "No video stream matches these choices" }
            var videoPart = video.tier.name
            if frameRateOptions.count > 1 || video.isHighFrameRate { videoPart += " \(video.fps) fps" }
            if video.range == .hdr { videoPart += " HDR" }
            if video.codec != .other { videoPart += " \(video.codec.displayName)" }
            parts.append(videoPart)
            if kind == .videoAndAudio {
                if let audio = selectedAudio { parts.append(audio.title) }
                else if video.includesAudio { parts.append("with audio") }
            }
            parts.append(container.rawValue.uppercased())
        }
        return parts.joined(separator: " · ")
    }
}
