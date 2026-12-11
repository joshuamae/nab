import AppKit
import Foundation
import Observation

/// One link the person added: reading it, the choices for it, and its download.
@MainActor
@Observable
final class MediaItemViewModel: Identifiable {
    enum Phase: Equatable {
        /// Put back from the last launch and not read since. The library reads it when it's
        /// opened.
        case restored
        case analyzing
        case ready
        case failed(FriendlyError)
    }

    let id: UUID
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

    /// The item as it was saved at the last launch, until the link is read again: its title
    /// and status for the sidebar, and the choices to put back when the report arrives.
    private var restoredItem: SavedItem?
    /// Options saved in All Options, waiting for the option list.
    private var pendingAllOptions: [SavedOption]?
    /// A command saved at the last launch before the link was read, waiting for the report
    /// and the option list.
    private var restoredCommand: SavedCommand?

    private var analysisTask: Task<Void, Never>?
    /// Called when reading the link ends, read or failed, but not when it's cancelled.
    @ObservationIgnored var onReadEnded: (@MainActor () -> Void)?

    init(id: UUID = UUID(), url: String) {
        self.id = id
        self.url = url
    }

    /// An item saved at the last launch. Its link isn't read until it's opened.
    init(restoring saved: SavedItem) {
        id = saved.id
        url = saved.link
        restoredItem = saved
        restoredCommand = saved.pendingCommand
        phase = saved.readingError.map(Phase.failed) ?? .restored
        download.restore(saved.download)
    }

    /// Put back from the last launch and not read since, so its choices are still the saved ones.
    var isAwaitingFirstRead: Bool { restoredItem != nil }

    var title: String { summary?.title ?? restoredItem?.title ?? url }
    var thumbnailURL: URL? { summary?.thumbnailURL ?? restoredItem?.thumbnailURL }
    var isPlaylist: Bool { report?.kind == .playlist }

    /// The line under the title in the sidebar when nothing is downloading.
    var statusLine: String {
        switch phase {
        case .restored: return restoredItem?.statusLine ?? "Not read yet"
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
            self?.onReadEnded?()
        }
    }

    /// Shows the item as being read while the library waits for its tools.
    func markAsReading() {
        if phase == .restored { phase = .analyzing }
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
        applyRestoredChoices()
        applyRestoredCommand(optionGroups)
        applyPastedCommand()
    }

    func installOptionGroups(_ groups: [YtDlpOptionGroup]) {
        guard phase == .ready else { return }
        if advanced == nil {
            advanced = AdvancedOptionsViewModel(groups: groups)
            applyPendingAllOptions()
        }
        applyRestoredCommand(groups)
    }

    // MARK: Between launches

    /// The item as Nab saves it between launches.
    var saved: SavedItem {
        var readingError: FriendlyError?
        if case .failed(let error) = phase { readingError = error }
        return SavedItem(
            id: id,
            link: url,
            title: summary?.title ?? restoredItem?.title,
            thumbnailURL: summary?.thumbnailURL ?? restoredItem?.thumbnailURL,
            statusLine: phase == .ready ? statusLine : restoredItem?.statusLine,
            readingError: readingError,
            choices: currentChoices ?? restoredItem?.choices,
            pendingCommand: pastedCommand.map(SavedCommand.init(keeping:)) ?? restoredCommand,
            download: download.saved
        )
    }

    /// The choices made since the link was read; `nil` before then.
    private var currentChoices: SavedChoices? {
        guard phase == .ready, let options else { return nil }
        return SavedChoices(
            video: format?.saved,
            playlist: playlist?.saved,
            options: options.saved,
            allOptions: advanced?.saved ?? pendingAllOptions ?? []
        )
    }

    /// Puts back the choices saved at the last launch, once the link has been read again.
    private func applyRestoredChoices() {
        guard let restored = restoredItem else { return }
        restoredItem = nil
        guard let choices = restored.choices else { return }
        if let video = choices.video { format?.restore(video) }
        if let saved = choices.playlist { playlist?.restore(saved) }
        options?.restore(choices.options)
        pendingAllOptions = choices.allOptions.isEmpty ? nil : choices.allOptions
        applyPendingAllOptions()
    }

    private func applyPendingAllOptions() {
        guard let saved = pendingAllOptions, let advanced else { return }
        pendingAllOptions = nil
        advanced.restore(saved)
    }

    /// Fills in the choices from a command saved before the link was read, once there's an
    /// option list to match its options to.
    private func applyRestoredCommand(_ groups: [YtDlpOptionGroup]?) {
        guard let saved = restoredCommand, phase == .ready, let groups else { return }
        fill(from: saved.command(options: groups.flatMap(\.options)))
    }

    // MARK: A pasted command

    /// Fills in the choices from a pasted yt-dlp command: now if the link has been read,
    /// otherwise as soon as it is.
    func fill(from command: PastedCommand) {
        // A newer command replaces one saved at the last launch.
        restoredCommand = nil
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
