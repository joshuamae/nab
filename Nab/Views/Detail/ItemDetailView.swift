import SwiftUI

/// The selected download: reading, failed, or its choices with the action bar below.
struct ItemDetailView: View {
    let item: MediaItemViewModel

    var body: some View {
        switch item.phase {
        // A download that finished before Nab quit is shown as it was saved, without reading
        // the link again.
        case .restored where item.download.state == .finished:
            SavedDownloadView(item: item)
        // Any other link put back from the last launch is read a moment after it's opened.
        case .restored, .analyzing:
            AnalyzingView(item: item)
        case .failed(let error):
            FailureView(item: item, error: error)
        case .ready:
            ReadyView(item: item)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ActionBar(item: item)
                }
        }
    }
}

private struct ReadyView: View {
    let item: MediaItemViewModel

    var body: some View {
        if let options = item.options, let summary = item.summary {
            if let format = item.format {
                VideoChoicesForm(item: item, summary: summary, format: format, options: options)
            } else if let playlist = item.playlist {
                PlaylistChoicesForm(item: item, summary: summary, playlist: playlist, options: options)
            }
        }
    }
}

/// The everyday layer for a single video.
private struct VideoChoicesForm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel
    let summary: MediaSummary
    @Bindable var format: FormatChoicesViewModel
    let options: DownloadOptionsViewModel

    var body: some View {
        Form {
            Section {
                MediaHeader(summary: summary)
            }
            if let report = item.importReport {
                ImportNoteSection(item: item, report: report)
            }
            if item.lacksJavaScriptRuntime {
                MissingRuntimeSection(item: item)
            }

            if format.availableKinds.count > 1 {
                Section {
                    Picker("Download", selection: $format.kind) {
                        ForEach(format.availableKinds) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            if format.kind.includesVideo {
                VideoSection(format: format)
            }
            if format.kind.includesAudio {
                AudioSection(format: format)
            }
            OutputSection(format: format)
            if format.kind != .audioOnly, options.hasSubtitles {
                SubtitlesSection(options: options)
            }
            ExtrasSection(item: item, options: options)
            SaveSection(item: item, options: options)
            AllOptionsSection(item: item)
        }
        .formStyle(.grouped)
        .readableFormWidth()
        .modifier(ChoicesScrollEdgeEffect())
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: format.kind)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: format.range)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: options.filenameStyle)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: options.selectedSubtitleIDs.isEmpty)
        .disabled(item.download.isRunning)
    }
}

/// The everyday layer for a playlist.
private struct PlaylistChoicesForm: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel
    let summary: MediaSummary
    @Bindable var playlist: PlaylistChoicesViewModel
    let options: DownloadOptionsViewModel

    var body: some View {
        Form {
            Section {
                MediaHeader(summary: summary)
            }
            if let report = item.importReport {
                ImportNoteSection(item: item, report: report)
            }
            if item.lacksJavaScriptRuntime {
                MissingRuntimeSection(item: item)
            }
            Section {
                Picker("Download", selection: $playlist.kind) {
                    Text(DownloadKind.videoAndAudio.displayName).tag(DownloadKind.videoAndAudio)
                    Text(DownloadKind.audioOnly.displayName).tag(DownloadKind.audioOnly)
                }
                .pickerStyle(.segmented)
                if playlist.kind == .audioOnly {
                    Picker("Format", selection: $playlist.audioOutput) {
                        ForEach(AudioOutput.allCases) { Text($0.displayName).tag($0) }
                    }
                } else {
                    Picker("Quality", selection: $playlist.maxHeight) {
                        ForEach(PlaylistChoicesViewModel.ceilings, id: \.self) { height in
                            Text(PlaylistChoicesViewModel.ceilingName(height)).tag(height)
                        }
                    }
                    Picker("Format", selection: $playlist.container) {
                        ForEach(Container.allCases) { Text($0.displayName).tag($0) }
                    }
                }
            } footer: {
                Caption(
                    text: "Each video in a playlist can differ, so quality is a limit every video meets as closely as it can. Read a single video to see its exact formats.",
                    systemImage: "info.circle"
                )
            }

            PlaylistEntriesSection(playlist: playlist)
            ExtrasSection(item: item, options: options)
            SaveSection(item: item, options: options)
            AllOptionsSection(item: item)
        }
        .formStyle(.grouped)
        .readableFormWidth()
        .modifier(ChoicesScrollEdgeEffect())
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: playlist.kind)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: options.filenameStyle)
        .disabled(item.download.isRunning)
    }
}

/// Lets the form fade beneath the floating action bar on newer macOS versions.
private struct ChoicesScrollEdgeEffect: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content
        }
    }
}

private struct PlaylistEntriesSection: View {
    let playlist: PlaylistChoicesViewModel

    var body: some View {
        Section {
            Table(PlaylistRows(entries: playlist.entries)) {
                TableColumn("Include") { row in
                    Toggle("Include \(row.entry.title)", isOn: Binding(
                        get: { playlist.selectedIDs.contains(row.entry.id) },
                        set: { _ in playlist.toggle(row.entry) }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .accessibilityLabel("Include \(row.entry.title)")
                }
                .width(60)

                TableColumn("#") { row in
                    Text(row.position, format: .number)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityLabel("Video \(row.position)")
                }
                .width(min: 32, ideal: 44, max: 64)

                TableColumn("Title") { row in
                    Text(row.entry.title)
                        .lineLimit(1)
                }

                TableColumn("Duration") { row in
                    Text(Formatting.duration(row.entry.duration) ?? "—")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityLabel(Formatting.duration(row.entry.duration) ?? "Duration unknown")
                }
                .width(80)
            }
            .tableStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: min(CGFloat(playlist.entries.count) * 28 + 28, 320))
        } header: {
            HStack {
                Text(playlist.containsPlaylists ? "Playlists" : "Videos")
                Text("\(playlist.selectedIDs.count) of \(playlist.entries.count) selected")
                    .foregroundStyle(.secondary)
                    .fontWeight(.regular)
                Spacer()
                Button("Select All") { playlist.selectAll() }
                    .disabled(playlist.allSelected)
                Button("Select None") { playlist.selectNone() }
                    .disabled(playlist.selectedIDs.isEmpty)
            }
            .buttonStyle(.link)
            .controlSize(.small)
        } footer: {
            if playlist.containsPlaylists {
                Caption(
                    text: "This link lists playlists. Every video in each playlist you include is downloaded.",
                    systemImage: "info.circle"
                )
            }
        }
    }
}

private struct PlaylistRow: Identifiable {
    let position: Int
    let entry: PlaylistEntry

    var id: Int { position }
}

/// Adds playlist positions as the table asks for rows, without copying a long playlist.
private struct PlaylistRows: RandomAccessCollection {
    let entries: [PlaylistEntry]

    var startIndex: Int { entries.startIndex }
    var endIndex: Int { entries.endIndex }

    subscript(index: Int) -> PlaylistRow {
        PlaylistRow(position: index + 1, entry: entries[index])
    }
}

/// Points to the everything-else layer.
private struct AllOptionsSection: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        Section {
            Button {
                library.isInspectorPresented = true
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All yt-dlp Options")
                        Text("Every other option yt-dlp has, \(library.optionBrowser.optionCount) in all, grouped and searchable.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let count = item.advanced?.activeEntries.count, count > 0 {
                        Text("\(count) set")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.tint)
                    }
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show All Options (⌥⌘I)")
        }
    }
}
