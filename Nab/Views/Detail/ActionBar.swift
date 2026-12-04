import AppKit
import SwiftUI

/// The bar under the choices: what you'll get, the Download button, and the live command.
struct ActionBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel

    var body: some View {
        BottomBar {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 16) {
                    DownloadStatus(item: item)
                        .id(item.id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    DownloadButtons(item: item)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: item.download.state)
                CommandPreview(item: item)
            }
        }
    }
}

/// The selection summary when idle; progress while downloading; the result afterwards.
/// Only this view and the sidebar row read the frequent progress updates.
private struct DownloadStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel
    @State private var finishedCount = 0

    var body: some View {
        let download = item.download
        HStack(alignment: .top, spacing: showsResult ? 8 : 0) {
            resultSymbol
                .frame(width: showsResult ? 16 : 0)
                .opacity(showsResult ? 1 : 0)
                .padding(.top, 2)
                .accessibilityHidden(true)
            status
                .transition(.opacity)
        }
        .onChange(of: download.state) { oldState, newState in
            if oldState != .finished, newState == .finished, !reduceMotion {
                finishedCount += 1
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        let download = item.download
        switch download.state {
        case .idle:
            SelectionSummary(item: item)
        case .queued:
            QueuedLine(item: item)
        case .running:
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(download.stage)
                        .fontWeight(.medium)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: download.stage)
                    Spacer()
                    Text(download.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: download.detail)
                }
                if let fraction = download.fraction {
                    ProgressView(value: fraction)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
        case .finished:
            VStack(alignment: .leading, spacing: 4) {
                Text(download.stage).fontWeight(.medium)
                if let url = download.files.last {
                    HStack(spacing: 6) {
                        SavedFileChip(url: url, download: download)
                        if download.files.count > 1 {
                            Text("and \(download.files.count - 1) more")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
        case .cancelled:
            ResultLine(
                title: download.stage, detail: download.detail
            )
        case .failed(let error):
            DownloadFailure(item: item, error: error)
        }
    }

    @ViewBuilder
    private var resultSymbol: some View {
        if reduceMotion {
            Image(systemName: symbol).foregroundStyle(symbolTint)
        } else {
            Image(systemName: symbol)
                .foregroundStyle(symbolTint)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: finishedCount)
        }
    }

    private var showsResult: Bool {
        switch item.download.state {
        case .idle, .queued, .running: false
        case .finished, .cancelled, .failed: true
        }
    }

    private var symbol: String {
        switch item.download.state {
        case .idle, .queued, .running: "arrow.down.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .cancelled: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var symbolTint: Color {
        switch item.download.state {
        case .finished: .green
        case .failed: .orange
        case .idle, .queued, .running, .cancelled: .secondary
        }
    }
}

/// A download waiting for a free place in the queue.
private struct QueuedLine: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(item.download.stage, systemImage: "clock")
                .fontWeight(.medium)
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var explanation: String {
        let limit = library.downloadLimit
        let running = limit == 1 ? "the download in progress finishes" : "one of the \(limit) downloads in progress finishes"
        return "Starts when \(running). Choices can still change until then."
    }
}

private struct ResultLine: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.medium)
            if !detail.isEmpty {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
    }
}

/// Keeps the saved file close to its next actions, including dragging it elsewhere.
private struct SavedFileChip: View {
    let url: URL
    let download: DownloadViewModel
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 5) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "doc")
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture(count: 2) { download.open() }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Open") { download.open() }
            Button("Show in Finder") { download.revealInFinder() }
        }
        .help("Double-click to open, or drag the file where you need it.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the saved file. You can also drag it to another app.")
        .accessibilityAction { download.open() }
        .accessibilityAction(named: Text("Show in Finder")) { download.revealInFinder() }
        .task(id: url) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        }
    }
}

private struct DownloadFailure: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel
    let error: FriendlyError
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ResultLine(
                title: error.title,
                detail: [error.message, error.suggestion].compactMap { $0 }.joined(separator: " ")
            )
            if error.fix == .getJavaScriptRuntime {
                ActivityLine(activity: library.toolbox.javaScriptActivity, busyText: "Downloading Deno…")
                    .font(.callout)
            } else if library.offersYtDlpUpdate(for: error) {
                ActivityLine(activity: library.toolbox.ytDlpActivity, busyText: "Updating yt-dlp…")
                    .font(.callout)
            }
            HStack(spacing: 12) {
                if library.offersNabsYtDlp(for: error, item: item) {
                    Button("Try with Nab's yt-dlp") { library.useNabsYtDlp(for: item) }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .help("Downloads with the yt-dlp built into Nab. Your choice in Settings stays as it is.")
                }
                if !error.details.isEmpty {
                    Button("Details") { showsDetails = true }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .accessibilityLabel("Show yt-dlp's message")
                        .popover(isPresented: $showsDetails) {
                            ErrorDetailsView(details: error.details)
                        }
                }
            }
        }
    }
}

private struct SelectionSummary: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let format = item.format {
                Text(format.summary)
                    .fontWeight(.medium)
                    .lineLimit(1)
                FlowLayout(spacing: 10, lineSpacing: 3) {
                    if let size = Formatting.bytes(format.estimatedBytes) {
                        Text("About \(size)")
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: format.estimatedBytes)
                    }
                    if let plan = format.plan {
                        Label(plan.headline, systemImage: plan.work == .convert ? "hourglass" : "bolt.fill")
                        // When the site doesn't name the codecs, the plan's detail says so instead.
                        if plan.isPlaybackKnown {
                            if plan.playsInQuickTime {
                                Label("Plays in QuickTime", systemImage: "checkmark.circle")
                            } else {
                                Label("Needs a player like IINA or VLC", systemImage: "play.slash")
                            }
                        }
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            } else if let playlist = item.playlist {
                Text(playlist.summary)
                    .fontWeight(.medium)
                Text("Videos download one after another.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DownloadButtons: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        let download = item.download
        HStack(spacing: 8) {
            switch download.state {
            case .queued:
                Button("Cancel") { library.stopDownload(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button("Start Now") { library.startNow(item) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .help("Start without waiting for the downloads in progress")
            case .running:
                Button("Stop") { library.stopDownload(item) }
                    .controlSize(.large)
            case .finished:
                Button("Download Again") { library.startDownload(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button("Show in Finder") { download.revealInFinder() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(download.files.isEmpty)
            case .failed(let error) where error.fix == .getJavaScriptRuntime:
                Button("Try Again") { library.startDownload(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button("Download Deno and Try Again") {
                    Task { await library.getJavaScriptRuntimeAndDownloadAgain(item) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(library.toolbox.isSettingUpJavaScript)
            case .failed(let error) where error.fix == .chooseFFmpeg:
                Button("Try Again") { library.startDownload(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button("Choose FFmpeg…") {
                    guard let url = ToolFilePanel.choose(.ffmpeg) else { return }
                    library.chooseFFmpeg(url)
                    library.startDownload(item)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            case .failed(let error) where library.offersYtDlpUpdate(for: error):
                Button("Try Again") { library.startDownload(item) }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Button("Update yt-dlp and Try Again") {
                    Task { await library.updateYtDlpAndDownloadAgain(item) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(library.toolbox.ytDlpActivity.isBusy)
            case .failed, .cancelled:
                Button("Try Again") { library.startDownload(item) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .idle:
                if #available(macOS 26, *) {
                    downloadButton.buttonStyle(.glassProminent)
                } else {
                    downloadButton.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var downloadButton: some View {
        Button {
            library.startDownload(item)
        } label: {
            Label("Download", systemImage: "arrow.down.circle.fill")
                .padding(.horizontal, 4)
        }
        .controlSize(.large)
        .disabled(!item.canDownload)
        .help("Download (⌘↩)")
    }
}

/// The equivalent yt-dlp command, always visible and updated with every choice. Secrets such
/// as passwords are masked here and in the copied text.
private struct CommandPreview: View {
    let item: MediaItemViewModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "terminal")
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            ScrollView(.vertical) {
                if let spec = item.commandSpec {
                    CommandText(words: spec.words(maskingSecrets: true))
                        .id(item.id)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Command")
                        .accessibilityValue(spec.displayString())
                }
            }
            // Four lines: enough for a typical command beside the All Options inspector.
            .frame(maxHeight: 60)
            .scrollIndicators(.automatic)
            .contextMenu {
                Button("Copy Command") { item.copyCommand() }
            }
            Button {
                item.copyCommand()
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy Command (⇧⌘C)")
            .accessibilityLabel("Copy command")
        }
        .padding(8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// The command laid out like Terminal would show it, but wrapping only between options:
/// the program in bold, options in the primary color and their values dimmed.
private struct CommandText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let words: [CommandWord]
    private let tokens: [CommandToken]
    @State private var flashingTokens: Set<CommandToken.ID> = []
    @State private var flashGeneration = 0

    init(words: [CommandWord]) {
        self.words = words
        tokens = CommandToken.tokens(for: words)
    }

    var body: some View {
        FlowLayout(spacing: 7, lineSpacing: 2) {
            Text("yt-dlp").fontWeight(.semibold)
            ForEach(tokens) { token in
                Self.text(for: token.word)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 1)
                    .background(
                        .tint.opacity(flashingTokens.contains(token.id) ? 0.22 : 0),
                        in: RoundedRectangle(cornerRadius: 3)
                    )
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: words) { oldWords, _ in
            let previousCounts = CommandToken.tokens(for: oldWords).reduce(into: [String: Int]()) { counts, token in
                counts[token.id.rendered, default: 0] += 1
            }
            let added = tokens.filter { token in
                token.id.occurrence >= previousCounts[token.id.rendered, default: 0]
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                flashingTokens = reduceMotion ? [] : Set(added.map(\.id))
            }
            flashGeneration += 1
        }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled {
                flashingTokens = []
                flashGeneration += 1
            }
        }
        .task(id: flashGeneration) {
            guard !reduceMotion, !flashingTokens.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(60))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 1)) {
                flashingTokens = []
            }
        }
    }

    private static func text(for word: CommandWord) -> Text {
        let value = word.value.map { Text(ShellQuoting.quote($0)).foregroundStyle(.secondary) }
        switch (word.option.map { Text($0).foregroundStyle(.primary) }, value) {
        case let (option?, value?): return Text("\(option) \(value)")
        case let (option?, nil): return option
        case let (nil, value?): return value
        case (nil, nil): return Text(verbatim: "")
        }
    }
}

/// A rendered option keeps its identity when nearby words move or repeat.
private struct CommandToken: Identifiable {
    struct ID: Hashable {
        let rendered: String
        let occurrence: Int
    }

    let id: ID
    let word: CommandWord

    static func tokens(for words: [CommandWord]) -> [CommandToken] {
        var counts: [String: Int] = [:]
        return words.map { word in
            let rendered = [word.option, word.value.map(ShellQuoting.quote)]
                .compactMap { $0 }
                .joined(separator: " ")
            let occurrence = counts[rendered, default: 0]
            counts[rendered] = occurrence + 1
            return CommandToken(id: ID(rendered: rendered, occurrence: occurrence), word: word)
        }
    }
}
