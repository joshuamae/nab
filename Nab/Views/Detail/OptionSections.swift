import SwiftUI

/// Subtitle tracks the video really has. Human-made subtitles and original-language captions are
/// listed; machine translations are one menu away so they don't bury the useful ones.
struct SubtitlesSection: View {
    @Bindable var options: DownloadOptionsViewModel

    var body: some View {
        Section {
            ForEach(options.manualSubtitles) { track in
                SubtitleToggle(options: options, track: track, label: track.name)
            }
            ForEach(options.originalAutomaticSubtitles) { track in
                SubtitleToggle(options: options, track: track, label: "\(track.name), auto-generated")
            }
            ForEach(options.translatedAutomaticSubtitles.filter(options.isSelected)) { track in
                SubtitleToggle(options: options, track: track, label: "\(track.name), auto-translated")
            }

            if !options.translatedAutomaticSubtitles.isEmpty {
                LabeledContent("Auto-translated") {
                    Menu("Add Language") {
                        ForEach(options.translatedAutomaticSubtitles) { track in
                            Toggle(track.name, isOn: Binding(
                                get: { options.isSelected(track) },
                                set: { _ in options.toggle(track) }
                            ))
                        }
                    }
                    .fixedSize()
                }
            }

            if !options.selectedSubtitleIDs.isEmpty {
                Picker("Save as", selection: $options.subtitleDelivery) {
                    ForEach(CommandSpec.SubtitleDelivery.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Convert to SRT", isOn: $options.convertSubtitlesToSRT)
            }
        } header: {
            Text("Subtitles")
        } footer: {
            Caption(text: footer)
        }
    }

    private var footer: String {
        var parts: [String] = []
        if !options.manualSubtitles.isEmpty {
            parts.append(options.manualSubtitles.count == 1 ? "1 subtitle track" : "\(options.manualSubtitles.count) subtitle tracks")
        }
        if !options.automaticSubtitles.isEmpty {
            parts.append("auto-generated captions in \(options.automaticSubtitles.count) languages")
        }
        return parts.isEmpty ? "" : "This video has " + ListFormatter.localizedString(byJoining: parts) + "."
    }
}

private struct SubtitleToggle: View {
    let options: DownloadOptionsViewModel
    let track: SubtitleTrack
    let label: String

    var body: some View {
        Toggle(label, isOn: Binding(
            get: { options.isSelected(track) },
            set: { _ in options.toggle(track) }
        ))
    }
}

/// Chapters, cover art, metadata, SponsorBlock and live recording, shown only when they apply.
struct ExtrasSection: View {
    @AppStorage("detail.extrasExpanded") private var isExpanded = false
    let item: MediaItemViewModel
    @Bindable var options: DownloadOptionsViewModel

    var body: some View {
        Section {
            DisclosureRows(isExpanded: $isExpanded, title: "Extras", summary: summary) {
                if options.hasChapters && item.format?.kind != .audioOnly {
                    Toggle(isOn: $options.embedChapters) {
                        Text("Chapter markers")
                        Text("\(options.chapterCount) chapters, shown in QuickTime's chapter menu.")
                    }
                    Toggle(isOn: $options.splitChapters) {
                        Text("One file per chapter")
                        Text("Also saves each chapter as its own file.")
                    }
                }
                Toggle(isOn: $options.embedThumbnail) {
                    Text("Cover art")
                    Text(item.canEmbedThumbnail
                         ? "Uses the video's thumbnail as the file's icon and artwork."
                         : "WebM files can't hold cover art.")
                }
                .disabled(!item.canEmbedThumbnail)
                Toggle(isOn: $options.embedMetadata) {
                    Text("Title, channel and description")
                    Text("Written into the file so apps and Spotlight can show them.")
                }
                if options.supportsSponsorBlock {
                    Picker(selection: $options.sponsorBlock) {
                        ForEach(CommandSpec.SponsorBlock.allCases) { Text($0.displayName).tag($0) }
                    } label: {
                        Text("SponsorBlock")
                        Text("Community-marked sponsor segments.")
                    }
                }
                if options.isLive {
                    Toggle(isOn: $options.liveFromStart) {
                        Text("Record from the beginning")
                        Text("Otherwise recording starts now.")
                    }
                }
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if options.embedThumbnail && item.canEmbedThumbnail { parts.append("cover art") }
        if options.embedMetadata { parts.append("metadata") }
        if options.hasChapters && item.format?.kind != .audioOnly {
            if options.embedChapters { parts.append("chapter markers") }
            if options.splitChapters { parts.append("one file per chapter") }
        }
        if options.supportsSponsorBlock && options.sponsorBlock != .off {
            parts.append("SponsorBlock: \(options.sponsorBlock.displayName)")
        }
        if options.isLive && options.liveFromStart { parts.append("from the beginning") }
        guard !parts.isEmpty else { return "None" }
        let text = parts.joined(separator: ", ")
        return text.prefix(1).uppercased() + String(text.dropFirst())
    }
}

/// Where the file goes and what it's called, with a preview of the name.
struct SaveSection: View {
    @AppStorage("detail.saveToExpanded") private var isExpanded = false
    let item: MediaItemViewModel
    @Bindable var options: DownloadOptionsViewModel
    @State private var isChoosingFolder = false

    var body: some View {
        Section {
            DisclosureRows(isExpanded: $isExpanded, title: "Save To", summary: summary) {
                LabeledContent("Folder") {
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: options.folder.path))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: options.folder.path))
                        Button("Choose…") { isChoosingFolder = true }
                    }
                }
                .help(options.folder.path)
                .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
                    if case .success(let url) = result { options.folder = url }
                }

                Picker("File name", selection: $options.filenameStyle) {
                    ForEach(FilenameStyle.allCases) { style in
                        if style == .custom { Divider() }
                        Text(style.displayName).tag(style)
                    }
                }
                if options.filenameStyle == .custom {
                    TextField("Template", text: $options.customTemplate, prompt: Text("%(title)s.%(ext)s"))
                        .font(.system(.body, design: .monospaced))
                }
                if let preview = item.filenamePreview {
                    LabeledContent("Preview") {
                        Text(preview)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var summary: String {
        let folder = FileManager.default.displayName(atPath: options.folder.path)
        guard let preview = item.filenamePreview else { return folder }
        return "\(folder) · “\(preview)”"
    }
}

/// A header row that shows or hides the rows under it, with a summary of their values while
/// they're hidden. The header is a real button: SwiftUI's `DisclosureGroup` in a grouped form
/// doesn't respond to the accessibility press, so VoiceOver couldn't open it.
private struct DisclosureRows<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isExpanded: Bool
    let title: String
    let summary: String
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        if !isExpanded {
                            Text(summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : summary)
            .accessibilityHint(isExpanded ? "Hides these options." : "Shows these options.")

            if isExpanded {
                content
            }
        }
    }
}
