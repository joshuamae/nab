import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            ToolSettings()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 540)
        .scenePadding()
    }
}

private struct GeneralSettings: View {
    @Environment(AppUpdater.self) private var updater
    @Environment(LibraryViewModel.self) private var library
    @AppStorage(Preferences.downloadFolderKey) private var folderPath = Preferences.defaultDownloadFolder.path
    @AppStorage(Preferences.filenameStyleKey) private var filenameStyle = FilenameStyle.title
    @AppStorage(Preferences.customTemplateKey) private var customTemplate = "%(title)s.%(ext)s"
    @AppStorage(Preferences.defaultContainerKey) private var container = Container.mp4
    @AppStorage(Preferences.embedMetadataKey) private var embedMetadata = true
    @AppStorage(Preferences.embedThumbnailKey) private var embedThumbnail = true
    @AppStorage(Preferences.downloadLimitKey) private var downloadLimit = Preferences.defaultDownloadLimit
    @State private var isChoosingFolder = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Save downloads to") {
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: folderPath))
                            .resizable()
                            .frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: folderPath))
                        Button("Choose…") { isChoosingFolder = true }
                    }
                }
                .help(folderPath)
                .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
                    if case .success(let url) = result { folderPath = url.path }
                }
                Picker("File name", selection: $filenameStyle) {
                    ForEach(FilenameStyle.allCases) { Text($0.displayName).tag($0) }
                }
                if filenameStyle == .custom {
                    TextField("Template", text: $customTemplate)
                        .font(.system(.body, design: .monospaced))
                }
            }
            Section {
                Picker("Preferred format", selection: $container) {
                    ForEach(Container.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Embed cover art", isOn: $embedThumbnail)
                Toggle("Embed title, channel and description", isOn: $embedMetadata)
            } footer: {
                Text("Changes apply to links you add from now on.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Downloads at once", selection: $downloadLimit) {
                    ForEach(Preferences.downloadLimitChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .onChange(of: downloadLimit) { library.startQueuedDownloads() }
            } footer: {
                Text("More downloads wait their turn and start as others finish.")
                    .foregroundStyle(.secondary)
            }
            if updater.isAvailable {
                Section {
                    @Bindable var updater = updater
                    Toggle("Check for updates to Nab automatically", isOn: $updater.checksAutomatically)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ToolSettings: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        let toolbox = library.toolbox
        Form {
            Section {
                ForEach(ToolKind.allCases) { kind in
                    ToolRow(toolbox: toolbox, kind: kind)
                }
            } footer: {
                Text("Built-in tools work without installing anything. If you manage your own tools, choose Homebrew's copy or any other file.")
                    .foregroundStyle(.secondary)
            }

            Section("Updates") {
                @Bindable var toolbox = toolbox
                if toolbox.resolved[.ytDlp]?.source == .builtIn {
                    Toggle(isOn: $toolbox.keepsYtDlpUpdated) {
                        Text("Keep yt-dlp up to date automatically")
                        Text("Sites change often. The app checks once a day and installs new versions of the built-in yt-dlp in the background.")
                    }
                    Picker(selection: $toolbox.channel) {
                        ForEach(UpdateChannel.allCases) { Text($0.displayName).tag($0) }
                    } label: {
                        Text("yt-dlp releases")
                        Text("Nightly builds get fixes for sites days before a stable release.")
                    }
                }
                YtDlpUpdateRow(toolbox: toolbox)
            }

            Section {
                LabeledContent("Licenses") {
                    Button("Show in Finder") {
                        if let licenses = Bundle.main.resourceURL?.appending(path: "Licenses"),
                           FileManager.default.fileExists(atPath: licenses.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([licenses])
                        } else {
                            NSSound.beep()
                        }
                    }
                }
            } footer: {
                // The GPL's "Appropriate Legal Notices": copyright, no warranty, may be shared
                // under the GPL, and where the license is. Modified copies must keep showing them.
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.copyright)
                    Text("Nab is free software under the GNU GPL, with no warranty. The licenses of Nab, yt-dlp, FFmpeg, Deno and Sparkle, and the source of the included FFmpeg, are listed there.")
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The same copyright line the About window shows.
    private static let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
}

/// One tool: where it comes from, its version, and where it is.
private struct ToolRow: View {
    let toolbox: ToolsViewModel
    let kind: ToolKind

    var body: some View {
        let tool = toolbox.resolved[kind]
        LabeledContent {
            VStack(alignment: .trailing, spacing: 3) {
                Picker(kind.displayName, selection: sourceBinding) {
                    Text("Built In").tag(ToolSource.builtIn)
                    Text(homebrewLabel).tag(ToolSource.homebrew)
                        .selectionDisabled(toolbox.homebrewCopies[kind] == nil)
                    Divider()
                    Text(customLabel).tag(ToolSource.custom)
                }
                .labelsHidden()
                .fixedSize()

                status(for: tool)
            }
        } label: {
            Text(kind.displayName)
            Text(kind.role)
            if let note = toolbox.fallbackNote(for: kind) {
                Label(note, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func status(for tool: ResolvedTool?) -> some View {
        if kind == .javaScript, toolbox.isSettingUpJavaScript {
            ActivityLine(activity: toolbox.javaScriptActivity, busyText: "Downloading Deno…")
        } else if let tool {
            Text(toolbox.versionText(for: kind) ?? "Checking…")
                .foregroundStyle(.secondary)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([tool.url])
            } label: {
                Text(displayPath(tool))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.link)
            .font(.caption)
            .frame(maxWidth: 220, alignment: .trailing)
            .help(tool.url.path)
        } else if kind == .javaScript, case .failed(let message) = toolbox.javaScriptActivity {
            Text(message).foregroundStyle(.red).font(.caption)
            Button("Try Again") { toolbox.setUpJavaScript() }
        } else {
            Label("Not found", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    private var homebrewLabel: String {
        guard let copy = toolbox.homebrewCopies[kind] else { return "Homebrew (not installed)" }
        let name = copy.url.lastPathComponent
        let version = copy.knownVersion.map { " \($0)" } ?? ""
        return kind == .javaScript ? "Homebrew (\(name)\(version))" : "Homebrew\(version.isEmpty ? "" : " (\(version.dropFirst()))")"
    }

    private var customLabel: String {
        if toolbox.choice(for: kind).source == .custom, let path = toolbox.choice(for: kind).customPath {
            return (path as NSString).lastPathComponent + "…"
        }
        return "Choose File…"
    }

    private var sourceBinding: Binding<ToolSource> {
        Binding {
            toolbox.choice(for: kind).source
        } set: { source in
            if source == .custom {
                chooseFile()
            } else {
                toolbox.setSource(source, for: kind)
            }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose \(kind.displayName)"
        panel.message = "Choose the \(kind.displayName) program to use. Press Shift-Command-G to type a folder such as /usr/local/bin."
        panel.prompt = "Use"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            guard FileManager.default.isExecutableFile(atPath: url.path) else {
                NSSound.beep()
                return
            }
            toolbox.setCustomTool(url, for: kind)
        }
    }

    /// Where the tool lives, short enough for one line. The full path is in the tooltip.
    private func displayPath(_ tool: ResolvedTool) -> String {
        if tool.url.path.hasPrefix(Bundle.main.bundlePath) { return "Inside Nab" }
        if tool.source == .builtIn { return "Downloaded by Nab" }
        return (tool.url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// The yt-dlp update status and the button that fits where yt-dlp came from.
private struct YtDlpUpdateRow: View {
    let toolbox: ToolsViewModel

    var body: some View {
        let source = toolbox.resolved[.ytDlp]?.source
        LabeledContent {
            HStack(spacing: 8) {
                ActivityLine(activity: toolbox.ytDlpActivity, busyText: source == .homebrew ? "Updating with Homebrew…" : "Updating…")
                switch (source, toolbox.ytDlpActivity) {
                case (.homebrew?, .updateAvailable):
                    Button("Update with Homebrew") { Task { await toolbox.updateYtDlp() } }
                case (.custom?, _), (nil, _):
                    EmptyView()
                default:
                    Button("Check Now") { Task { await toolbox.checkForYtDlpUpdate() } }
                        .disabled(toolbox.ytDlpActivity.isBusy)
                }
            }
        } label: {
            Text("yt-dlp \(toolbox.currentYtDlpVersion?.description ?? "")")
            switch source {
            case .homebrew?: Text("Homebrew's copy is updated with brew upgrade.")
            case .custom?: Text("The app doesn't update a file you chose.")
            default: EmptyView()
            }
        }
    }
}

/// A short status line for a check, download or update.
struct ActivityLine: View {
    let activity: ToolsViewModel.Activity
    let busyText: String

    var body: some View {
        switch activity {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .downloading(let fraction):
            HStack(spacing: 6) {
                if let fraction {
                    ProgressView(value: fraction).frame(width: 80)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(busyText).foregroundStyle(.secondary)
            }
        case .upToDate:
            Text("Up to date").foregroundStyle(.secondary)
        case .updateAvailable(let version):
            Text("\(version) is available").foregroundStyle(.secondary)
        case .updated(let version):
            Label("Updated to \(version)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(2)
                .help(message)
        }
    }
}
