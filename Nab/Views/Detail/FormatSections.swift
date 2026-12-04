import SwiftUI

/// Quality, frame rate, dynamic range and codec. Each later choice only offers what exists for
/// the earlier ones, and unavailable codecs stay in the menu with the reason.
struct VideoSection: View {
    @Bindable var format: FormatChoicesViewModel

    var body: some View {
        Section {
            Picker("Quality", selection: $format.tier) {
                ForEach(format.catalog.tiers) { tier in
                    Text(Self.label(for: tier, bytes: format.tierSizes[tier]))
                        .tag(Optional(tier))
                }
            }

            if format.frameRateOptions.count > 1 {
                Picker("Frame rate", selection: $format.highFrameRate) {
                    ForEach(format.frameRateOptions) { option in
                        Text(option.label).tag(option.isHigh)
                    }
                }
                .pickerStyle(.segmented)
            }

            if format.rangeOptions.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Dynamic range", selection: $format.range) {
                        ForEach(format.rangeOptions, id: \.self) { range in
                            Text(range.displayName).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)
                    if format.range == .hdr {
                        Caption(text: "HDR looks washed out in apps and displays that don't support it.")
                    }
                }
            }

            CodecPicker(format: format)
        } header: {
            Text("Video")
        } footer: {
            if let note = format.adjustmentNote {
                Caption(text: note, systemImage: "arrow.uturn.backward.circle", tint: .orange)
            } else if let note = format.tierNote {
                Caption(text: note, systemImage: "info.circle")
            }
        }
    }

    private static func label(for tier: QualityTier, bytes: Int64?) -> String {
        var label = tier.name.hasSuffix("p") ? tier.name : "\(tier.name) (\(tier.detail))"
        if let size = Formatting.bytes(bytes) { label += " — about \(size)" }
        return label
    }
}

private struct CodecPicker: View {
    @Bindable var format: FormatChoicesViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Codec", selection: $format.codec) {
                Text("Automatic (\(format.automaticCodec?.displayName ?? "best"))")
                    .tag(VideoCodec?.none)
                Divider()
                ForEach(format.codecChoices) { choice in
                    Text(Self.label(for: choice))
                        .tag(Optional(choice.codec))
                        .disabled(!choice.availability.isAvailable)
                }
            }
            if let codec = format.effectiveCodec {
                Caption(text: codec.plainSummary + Self.playbackNote(for: codec, support: format.support))
            }
        }
    }

    private static func label(for choice: CodecChoice) -> String {
        if let reason = choice.availability.reason {
            return "\(choice.codec.displayName) — \(reason)"
        }
        if let size = Formatting.bytes(choice.bytes) {
            return "\(choice.codec.displayName) — about \(size)"
        }
        return choice.codec.displayName
    }

    private static func playbackNote(for codec: VideoCodec, support: PlaybackSupport) -> String {
        guard codec == .av1 else { return "" }
        return support.decodesAV1
            ? " This Mac plays AV1 in QuickTime."
            : " This Mac can't play AV1 in QuickTime."
    }
}

/// Audio language and quality, or a note when audio comes muxed with the video.
struct AudioSection: View {
    @Bindable var format: FormatChoicesViewModel

    var body: some View {
        Section("Audio") {
            if format.audioIsIncludedWithVideo {
                LabeledContent("Audio") {
                    Text("Included with the video")
                        .foregroundStyle(.secondary)
                }
            } else if !format.catalog.hasSeparateAudio && format.kind == .audioOnly {
                LabeledContent("Audio") {
                    Text("Taken from the video stream")
                        .foregroundStyle(.secondary)
                }
            } else {
                if format.catalog.audioTracks.count > 1 {
                    Picker("Language", selection: $format.audioLanguage) {
                        ForEach(format.catalog.audioTracks) { track in
                            Text(track.isOriginal ? "\(track.name) (original)" : track.name)
                                .tag(Optional(track.language))
                        }
                    }
                }
                Picker("Quality", selection: $format.audioOptionID) {
                    Text("Automatic (\(format.automaticAudio?.title ?? "best"))")
                        .tag(String?.none)
                    Divider()
                    ForEach(format.audioOptions) { option in
                        Text(Self.label(for: option))
                            .tag(Optional(option.id))
                    }
                }
            }
        }
    }

    private static func label(for option: AudioOption) -> String {
        guard let size = Formatting.bytes(option.stream.bytes) else { return option.title }
        return "\(option.title) — about \(size)"
    }
}

/// The file format and whether it needs a quick repackage or a slow conversion.
struct OutputSection: View {
    @Bindable var format: FormatChoicesViewModel

    var body: some View {
        Section("File") {
            if format.kind == .audioOnly {
                Picker("Format", selection: $format.audioOutput) {
                    ForEach(AudioOutput.allCases) { output in
                        Text(Self.label(output.displayName, plan: format.audioOutputPlans[output]))
                            .tag(output)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Format", selection: $format.container) {
                        ForEach(Container.allCases) { container in
                            Text(Self.label(container.displayName, plan: format.containerPlans[container]))
                                .tag(container)
                        }
                    }
                    Caption(text: format.container.summary)
                }
            }

            if let plan = format.plan {
                PlanRow(plan: plan)
            }
        }
    }

    private static func label(_ name: String, plan: OutputPlan?) -> String {
        guard let plan else { return name }
        return "\(name) — \(plan.headline.lowercased())"
    }
}

struct PlanRow: View {
    let plan: OutputPlan

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.headline)
                    .fontWeight(.medium)
                Text(plan.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch plan.work {
        case .none: "checkmark.circle"
        case .repackage: "bolt.fill"
        case .convert: "hourglass"
        }
    }

    private var tint: Color {
        plan.work == .convert ? .orange : .green
    }
}
