import SwiftUI

/// Shown before any link is added.
struct WelcomeView: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.tint)
                .symbolRenderingMode(.hierarchical)
            VStack(spacing: 6) {
                Text("Paste a link to get started")
                    .font(.title2.weight(.semibold))
                Text("Nab reads the video first, then shows only the choices it actually offers: its qualities, codecs, audio tracks and subtitles.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                library.addFromUser(text)
            }
            .controlSize(.large)
            Text("You can also type a link in the toolbar, drop one anywhere in this window, or paste a whole yt-dlp command to fill in its choices.")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown when there's no yt-dlp at all: a build without its tools, or a removed download.
/// One click downloads it; people who manage their own tools can point at a copy instead.
struct ToolsMissingView: View {
    @Environment(LibraryViewModel.self) private var library
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let toolbox = library.toolbox
        ContentUnavailableView {
            Label("yt-dlp Isn't Available", systemImage: "wrench.and.screwdriver")
        } description: {
            Text("Nab needs yt-dlp to read and download videos. It can download it now; this takes a moment.")
        } actions: {
            VStack(spacing: 10) {
                HStack {
                    Button("Download yt-dlp") { Task { await toolbox.updateYtDlp() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(toolbox.ytDlpActivity.isBusy)
                    Button("Choose a Copy…") { openSettings() }
                }
                ActivityLine(activity: toolbox.ytDlpActivity, busyText: "Downloading yt-dlp…")
            }
        }
    }
}

/// Shown while yt-dlp reads the link.
struct AnalyzingView: View {
    @Environment(LibraryViewModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: MediaItemViewModel

    var body: some View {
        Group {
            if reduceMotion {
                ReadingPlaceholderForm()
                    .opacity(0.8)
            } else {
                ReadingPlaceholderForm()
                    .phaseAnimator([0.55, 1.0]) { content, opacity in
                        content.opacity(opacity)
                    } animation: { _ in
                        .easeInOut(duration: 1.1)
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Reading the video…")
                                .fontWeight(.medium)
                                .accessibilityHidden(true)
                            Text(item.url)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Cancel") { library.requestRemove(item) }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .keyboardShortcut(.cancelAction)
                    }
                    if library.toolbox.isWaitingForJavaScriptRuntime {
                        firstRunExplanation
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Reading the video")
            }
        }
    }

    private var firstRunExplanation: some View {
        VStack(alignment: .leading, spacing: 6) {
            ActivityLine(activity: library.toolbox.javaScriptActivity, busyText: "Getting ready for YouTube…")
            Text("The first time only, Nab downloads Deno, which YouTube videos need.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keeps the reading screen close to the choices that will replace it.
private struct ReadingPlaceholderForm: View {
    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: 192, height: 108)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("A video title goes here")
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                        Text("Channel or creator")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            Text("1080p")
                            Text("12:34")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
            }
            Section("Video") {
                LabeledContent("Quality", value: "1080p — about 120 MB")
                LabeledContent("Codec", value: "Automatic (VP9)")
            }
            Section("File") {
                LabeledContent("Format", value: "MP4 — quick repackage")
            }
            Section("Save To") {
                LabeledContent("Folder", value: "Downloads")
            }
        }
        .formStyle(.grouped)
        .readableFormWidth()
        .redacted(reason: .placeholder)
        .disabled(true)
        .accessibilityHidden(true)
    }
}

/// Shown above the choices when YouTube was read without a JavaScript runtime, since some of
/// its formats may be missing.
struct MissingRuntimeSection: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        let toolbox = library.toolbox
        let hasRuntime = toolbox.toolSet?.javaScriptRuntime != nil
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Some formats may be missing", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .symbolRenderingMode(.multicolor)
                Text(hasRuntime
                    ? "This link was read before Deno, which YouTube needs to show every format, was ready."
                    : "YouTube needs Deno, a small download, to show every format, and Nab doesn't have it yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(hasRuntime ? "Read Again" : "Download and Read Again") {
                        Task { await library.getJavaScriptRuntimeAndReadAgain(item) }
                    }
                    .disabled(toolbox.isSettingUpJavaScript || item.download.isActive)
                    ActivityLine(activity: toolbox.javaScriptActivity, busyText: "Downloading Deno…")
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// A download that finished before Nab last quit. The link isn't read again just to show it,
/// so a video taken down since doesn't hide the file; Read Again brings back its choices.
struct SavedDownloadView: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel

    var body: some View {
        let download = item.download
        ContentUnavailableView {
            Label(item.title, systemImage: "checkmark.circle")
        } description: {
            if download.files.isEmpty {
                Text("Downloaded before Nab last quit. The file is no longer where it was saved.")
            } else {
                Text("Downloaded before Nab last quit: \(download.detail)")
            }
        } actions: {
            HStack {
                Button("Show in Finder") { download.revealInFinder() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(download.files.isEmpty)
                Button("Read Again") { library.readRestored(item) }
                    .help("Reads the link again with the choices it had, so you can download it again.")
                Button("Remove") { library.requestRemove(item) }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown when reading the link failed, in plain language, with a way forward.
struct FailureView: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel
    let error: FriendlyError

    private var offersUpdate: Bool {
        library.offersYtDlpUpdate(for: error)
    }

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label(error.title, systemImage: "exclamationmark.triangle")
            } description: {
                VStack(spacing: 6) {
                    Text(error.message)
                    if let suggestion = error.suggestion {
                        Text(suggestion).foregroundStyle(.primary)
                    }
                }
            } actions: {
                VStack(spacing: 10) {
                    HStack {
                        switch error.fix {
                        case .getJavaScriptRuntime?:
                            Button("Download and Try Again") {
                                Task { await library.getJavaScriptRuntimeAndReadAgain(item) }
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(library.toolbox.isSettingUpJavaScript)
                            Button("Try Again") { library.retry(item) }
                        case .chooseFFmpeg?:
                            Button("Choose FFmpeg…") {
                                guard let url = ToolFilePanel.choose(.ffmpeg) else { return }
                                library.chooseFFmpeg(url)
                                library.retry(item)
                            }
                            .keyboardShortcut(.defaultAction)
                            Button("Try Again") { library.retry(item) }
                        case .updateYtDlp? where offersUpdate:
                            Button("Update yt-dlp and Try Again") { library.updateYtDlpAndRetry(item) }
                                .keyboardShortcut(.defaultAction)
                                .disabled(library.toolbox.ytDlpActivity.isBusy)
                            Button("Try Again") { library.retry(item) }
                        default:
                            Button("Try Again") { library.retry(item) }
                                .keyboardShortcut(.defaultAction)
                        }
                        Button("Remove") { library.requestRemove(item) }
                    }
                    if library.offersNabsYtDlp(for: error, item: item) {
                        Button("Try with Nab's yt-dlp") { library.useNabsYtDlp(for: item) }
                            .buttonStyle(.link)
                            .help("Reads this link with the yt-dlp built into Nab. Your choice in Settings stays as it is.")
                    }
                    if error.fix == .getJavaScriptRuntime {
                        ActivityLine(activity: library.toolbox.javaScriptActivity, busyText: "Downloading Deno…")
                    } else if offersUpdate {
                        ActivityLine(activity: library.toolbox.ytDlpActivity, busyText: "Updating yt-dlp…")
                    }
                }
            }
            .frame(maxHeight: 320)

            if !error.details.isEmpty {
                DisclosureGroup("yt-dlp's message") {
                    ErrorDetailsView(details: error.details)
                }
                .frame(maxWidth: 520)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
