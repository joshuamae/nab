import SwiftUI
import UniformTypeIdentifiers

/// The downloads added, newest first, including those kept from earlier launches.
struct SidebarView: View {
    @Environment(LibraryViewModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var library = library

        List(selection: $library.selectedItemID) {
            Section("Downloads") {
                ForEach(library.items) { item in
                    ItemRow(item: item)
                        .tag(item.id)
                }
            }
        }
        .listStyle(.sidebar)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: library.items.map(\.id))
        .contextMenu(forSelectionType: MediaItemViewModel.ID.self) { selection in
            if let id = selection.first, let item = library.items.first(where: { $0.id == id }) {
                ItemContextMenu(item: item)
            }
        } primaryAction: { selection in
            guard let id = selection.first,
                  let item = library.items.first(where: { $0.id == id }),
                  item.download.state == .finished else { return }
            item.download.open()
        }
        .overlay {
            if library.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text("No Downloads")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("Links you add appear here.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
                .padding()
            }
        }
        .onDeleteCommand {
            if let item = library.selectedItem { library.requestRemove(item) }
        }
        .onPasteCommand(of: [.url, .plainText]) { providers in
            let library = self.library
            for provider in providers {
                _ = provider.loadObject(ofClass: NSString.self) { text, _ in
                    guard let text = text as? String else { return }
                    Task { @MainActor in library.addFromUser(text) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            SidebarFooter()
        }
    }
}

/// Overall progress while anything is downloading or waiting, and the list-wide actions.
private struct SidebarFooter: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        let progress = library.queueProgress
        let hasFinished = library.items.contains { $0.download.state == .finished }
        let downloadable = library.downloadableItems.count
        if progress != nil || hasFinished || downloadable > 1 {
            VStack(alignment: .leading, spacing: 8) {
                if let progress {
                    QueueProgressView(progress: progress)
                }
                HStack {
                    if hasFinished {
                        Button("Clear Finished") { library.removeFinished() }
                    }
                    Spacer()
                    if downloadable > 1 {
                        Button("Download All (\(downloadable))") { library.downloadAll() }
                            .help("Download every item that hasn't been downloaded yet (⌥⌘↩)")
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

private struct QueueProgressView: View {
    @Environment(LibraryViewModel.self) private var library
    let progress: QueueProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(progress.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Stop All") { library.stopAll() }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
            ProgressView(value: progress.fraction)
                .progressViewStyle(.linear)
                .controlSize(.small)
                .accessibilityLabel("All downloads")
                .accessibilityValue("\(progress.fraction.formatted(.percent.precision(.fractionLength(0)))), \(progress.description)")
        }
    }
}

struct ItemRow: View {
    let item: MediaItemViewModel

    var body: some View {
        HStack(spacing: 10) {
            ThumbnailView(url: item.thumbnailURL, cornerRadius: 4)
                .frame(width: 64, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                ItemStatusView(item: item)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .onDrag {
            if item.download.state == .finished, let url = item.download.files.last {
                return NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
            }
            if let url = URL(string: item.url) {
                return NSItemProvider(object: url as NSURL)
            }
            return NSItemProvider(object: item.url as NSString)
        }
    }
}

/// The status line under a row's title. It reads the download's state separately so that
/// progress updates redraw only this line.
private struct ItemStatusView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel

    var body: some View {
        let download = item.download
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let symbol = statusSymbol {
                Image(systemName: symbol)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: symbol)
                    .accessibilityHidden(true)
            }
            Group {
                switch download.state {
                case .running:
                    VStack(alignment: .leading, spacing: 3) {
                        ProgressView(value: download.fraction ?? 0)
                            .progressViewStyle(.linear)
                            .controlSize(.mini)
                            .padding(.top, 2)
                        Text(download.detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: download.detail)
                    }
                case .queued:
                    Text("Waiting to start")
                case .finished:
                    Text("Saved")
                case .failed(let error):
                    Text(error.title)
                case .cancelled:
                    Text("Stopped")
                case .idle:
                    switch item.phase {
                    case .restored:
                        Text(item.statusLine)
                    case .analyzing:
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("Reading…")
                        }
                    case .failed(let error):
                        Text(error.title)
                    case .ready:
                        Text(item.statusLine)
                    }
                }
            }
        }
        .font(.caption)
        .lineLimit(1)
        .foregroundStyle(statusColor)
    }

    private var statusSymbol: String? {
        switch item.download.state {
        case .queued: "clock"
        case .running: "arrow.down.circle"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "stop.circle"
        case .idle:
            if case .failed = item.phase { "exclamationmark.triangle.fill" } else { nil }
        }
    }

    private var statusColor: Color {
        switch item.download.state {
        case .finished: .green
        case .failed: .orange
        case .idle:
            if case .failed = item.phase { .orange } else { .secondary }
        default: .secondary
        }
    }
}

struct ItemContextMenu: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        if item.download.state == .finished, !item.download.files.isEmpty {
            Button("Open") { item.download.open() }
        }
        if item.download.isQueued {
            Button("Start Now") { library.startNow(item) }
            Button("Cancel Download") { library.stopDownload(item) }
        } else if item.download.isRunning {
            Button("Stop") { library.stopDownload(item) }
        } else if item.canDownload {
            Button("Download") { library.startDownload(item) }
        }
        if !item.download.files.isEmpty {
            Button("Show in Finder") { item.download.revealInFinder() }
        }
        Divider()
        Button("Copy Link") { item.copyLink() }
        if item.phase == .ready {
            Button("Copy Command") { item.copyCommand() }
        }
        Divider()
        Button("Read Video Again") { library.retry(item) }
            .disabled(item.download.isActive)
        Button("Remove from List") { library.requestRemove(item) }
    }
}
