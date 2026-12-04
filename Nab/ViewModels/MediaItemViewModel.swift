import AppKit
import Foundation
import Observation

/// One link the person added: reading it, the choices for it, and its download.
@MainActor
@Observable
final class MediaItemViewModel: Identifiable {
    enum Phase: Equatable {
        case analyzing
        case ready
        case failed(FriendlyError)
    }

    let id = UUID()
    let url: String
    private(set) var phase: Phase = .analyzing
    private(set) var report: MediaReport?
    private(set) var summary: MediaSummary?

    /// Set once the report arrives. Each is its own observable object so that, for example,
    /// toggling a subtitle doesn't redraw the format pickers.
    private(set) var format: FormatChoicesViewModel?
    private(set) var playlist: PlaylistChoicesViewModel?
    private(set) var options: DownloadOptionsViewModel?
    private(set) var advanced: AdvancedOptionsViewModel?
    let download = DownloadViewModel()

    /// A command pasted for this link, waiting for the report so its choices can be filled in.
    private(set) var pastedCommand: PastedCommand?
    /// What became of a pasted command's parts, shown above the choices until dismissed.
    private(set) var importReport: ImportReport?
    /// Set when YouTube was read without a JavaScript runtime, so some formats may be missing.
    /// The choices then offer to download Deno and read the link again.
    private(set) var lacksJavaScriptRuntime = false

    private var analysisTask: Task<Void, Never>?

    init(url: String) {
        self.url = url
    }

    var title: String { summary?.title ?? url }
    var thumbnailURL: URL? { summary?.thumbnailURL }
    var isPlaylist: Bool { report?.kind == .playlist }

    /// The line under the title in the sidebar when nothing is downloading.
    var statusLine: String {
        switch phase {
        case .analyzing: return "Reading…"
        case .failed(let error): return error.title
        case .ready:
            if let playlist { return playlist.summary }
            guard let format else { return "" }
            return [format.summary, Formatting.bytes(format.estimatedBytes)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    // MARK: Reading the link

    func analyze(with client: YtDlpClient, optionGroups: [YtDlpOptionGroup]?) {
        analysisTask?.cancel()
        phase = .analyzing
        let hasRuntime = client.tools.javaScriptRuntime != nil
        let lacksRuntime = !hasRuntime && JavaScriptRuntime.isNeeded(for: url)
        analysisTask = Task { [weak self, url] in
            do {
                let (report, catalog) = try await client.analyze(url)
                self?.apply(report: report, catalog: catalog, optionGroups: optionGroups, readWithoutJavaScriptRuntime: !hasRuntime)
            } catch is CancellationError {
                return
            } catch {
                self?.phase = .failed(.explain(error, lacksJavaScriptRuntime: lacksRuntime))
            }
        }
    }

    func cancelAnalysis() {
        analysisTask?.cancel()
        analysisTask = nil
    }

    /// Sets up the choices for a report. `analyze` calls this when yt-dlp answers; tests call it
    /// with a fixture.
    func apply(report: MediaReport, catalog: FormatCatalog, optionGroups: [YtDlpOptionGroup]?, readWithoutJavaScriptRuntime: Bool = false) {
        self.report = report
        lacksJavaScriptRuntime = readWithoutJavaScriptRuntime && JavaScriptRuntime.isNeeded(forExtractor: report.extractor)
        summary = MediaSummary(report: report, catalog: report.kind == .playlist ? nil : catalog)
        options = DownloadOptionsViewModel(report: report)
        if report.kind == .playlist {
            playlist = PlaylistChoicesViewModel(entries: report.entries)
        } else if catalog.hasVideo || catalog.hasAudio {
            format = FormatChoicesViewModel(catalog: catalog)
        } else if lacksJavaScriptRuntime {
            phase = .failed(.missingJavaScriptRuntime(details: ""))
            return
        } else {
            phase = .failed(FriendlyError(
                title: "Nothing to download",
                message: "yt-dlp read the page but found no video or audio streams.",
                suggestion: "If the page needs a sign-in, add cookies from your browser in All Options.",
                details: ""
            ))
            return
        }
        if advanced == nil, let optionGroups { advanced = AdvancedOptionsViewModel(groups: optionGroups) }
        phase = .ready
        applyPastedCommand()
    }

    func installOptionGroups(_ groups: [YtDlpOptionGroup]) {
        if advanced == nil, phase == .ready { advanced = AdvancedOptionsViewModel(groups: groups) }
    }

    // MARK: A pasted command

    /// Fills in the choices from a pasted yt-dlp command: now if the link has been read,
    /// otherwise as soon as it is.
    func fill(from command: PastedCommand) {
        pastedCommand = command
        applyPastedCommand()
    }

    func dismissImportReport() {
        importReport = nil
    }

    private func applyPastedCommand() {
        guard let command = pastedCommand, phase == .ready, let options else { return }
        pastedCommand = nil
        let applier = PastedCommandApplier(format: format, playlist: playlist, options: options, advanced: advanced)
        let report = applier.apply(command)
        // Every new link starts from the config file, so a note only appears when something in
        // it didn't go into the everyday choices.
        importReport = report.origin == .configFile && report.isClean ? nil : report
    }

    // MARK: The command

    /// The full yt-dlp command for the current choices. Reading it makes a view depend on
    /// every choice, so only the command bar reads it.
    var commandSpec: CommandSpec? {
        guard phase == .ready, let options else { return nil }
        var spec = CommandSpec(url: report?.webpageURL ?? url)

        if let playlist {
            spec.formatSelector = playlist.formatSelector
            spec.formatSort = playlist.formatSort
            spec.playlistItems = playlist.playlistItems
            if playlist.kind == .audioOnly {
                spec.extractAudio = playlist.audioOutput
            } else {
                spec.container = .repackage(playlist.container)
            }
        } else if let format {
            spec.formatSelector = format.formatSelector
            if format.kind == .audioOnly {
                spec.extractAudio = format.audioOutput
            } else if let plan = format.plan {
                spec.container = plan.work == .convert ? .convert(format.container) : .repackage(format.container)
                if plan.work == .convert { spec.conversionHeight = format.tier?.height }
            }
            if format.kind != .audioOnly { spec.subtitles = options.subtitleSpec }
            spec.embedChapters = options.hasChapters && options.embedChapters
            spec.splitChapters = options.hasChapters && options.splitChapters
            spec.liveFromStart = options.isLive && options.liveFromStart
        }

        spec.embedThumbnail = options.embedThumbnail && canEmbedThumbnail
        spec.embedMetadata = options.embedMetadata
        spec.sponsorBlock = options.supportsSponsorBlock ? options.sponsorBlock : .off
        spec.outputFolder = options.folder.path
        spec.outputTemplate = options.outputTemplate(isPlaylist: isPlaylist)
        spec.extra = advanced?.extraArguments ?? []
        return spec
    }

    /// The file name the current choices produce, as a preview.
    var filenamePreview: String? {
        guard let report, let options else { return nil }
        let fileExtension: String
        if let format, format.kind == .audioOnly {
            fileExtension = format.audioOutput == .original ? (format.selectedAudio?.format.ext ?? "m4a") : format.audioOutput.rawValue
        } else if let playlist, playlist.kind == .audioOnly {
            fileExtension = playlist.audioOutput == .original ? "m4a" : playlist.audioOutput.rawValue
        } else {
            fileExtension = (format?.container ?? playlist?.container ?? .mp4).fileExtension
        }
        return FilenamePreview.render(options.outputTemplate(isPlaylist: isPlaylist), report: report, fileExtension: fileExtension)
    }

    /// yt-dlp can't embed cover art in WebM.
    var canEmbedThumbnail: Bool {
        if let format, format.kind != .audioOnly { return format.container != .webm }
        if let playlist, playlist.kind != .audioOnly { return playlist.container != .webm }
        return true
    }

    // MARK: Downloading

    /// Whether the choices make a download: a stream chosen, or at least one playlist item.
    var canDownload: Bool {
        guard phase == .ready else { return false }
        if let playlist { return !playlist.selectedIDs.isEmpty }
        return format?.formatSelector != nil
    }

    func startDownload(with client: YtDlpClient) {
        guard let spec = commandSpec else { return }
        let needsRuntime = JavaScriptRuntime.isNeeded(for: url) || JavaScriptRuntime.isNeeded(forExtractor: report?.extractor)
        download.start(
            client: client,
            arguments: spec.arguments,
            expectedStreams: format?.expectedStreams ?? [],
            isPlaylist: isPlaylist,
            lacksJavaScriptRuntime: needsRuntime && client.tools.javaScriptRuntime == nil
        )
    }

    func copyCommand() {
        guard let spec = commandSpec else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(spec.displayString(maskingSecrets: true), forType: .string)
    }

    func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    func cancelEverything() {
        cancelAnalysis()
        download.cancel()
    }
}
