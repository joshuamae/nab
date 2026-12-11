import AppKit
import Foundation
import Observation

/// A stream the download is expected to fetch, for combining progress across streams.
struct ExpectedStream: Sendable {
    let formatID: String
    let bytes: Int64
    let label: String
}

/// One download's progress. Kept apart from the rest of the item so that the frequent
/// progress updates only redraw the progress views.
@MainActor
@Observable
final class DownloadViewModel {
    enum State: Equatable {
        case idle
        /// Waiting for a free place in the queue (Settings ▸ General ▸ Downloads at once).
        case queued
        case running
        case finished
        case failed(FriendlyError)
        case cancelled
    }

    private(set) var state: State = .idle
    private(set) var fraction: Double?
    private(set) var stage = ""
    private(set) var detail = ""
    private(set) var files: [URL] = []
    /// Called when a run ends: finished, failed or stopped.
    @ObservationIgnored var onFinish: (@MainActor (State) -> Void)?

    private var task: Task<Void, Never>?
    private var expected: [ExpectedStream] = []
    private var completedFormats: Set<String> = []
    private var currentFormat: String?

    var isRunning: Bool { state == .running }
    var isQueued: Bool { state == .queued }
    /// Running, or waiting in the queue to run.
    var isActive: Bool { isRunning || isQueued }

    /// `lacksJavaScriptRuntime` says the site needs a JavaScript runtime and there's none, so a
    /// failure is explained as that.
    func start(client: YtDlpClient, arguments: [String], expectedStreams: [ExpectedStream], isPlaylist: Bool, lacksJavaScriptRuntime: Bool = false) {
        guard !isRunning else { return }
        begin(expectedStreams: expectedStreams, isPlaylist: isPlaylist)

        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                for try await event in client.download(arguments: arguments) {
                    self?.apply(event)
                }
                try Task.checkCancellation()
                self?.finish(.finished)
            } catch is CancellationError {
                self?.finish(.cancelled)
            } catch {
                self?.finish(Task.isCancelled ? .cancelled : .failed(.explain(error, lacksJavaScriptRuntime: lacksJavaScriptRuntime)))
            }
        }
    }

    /// Waits for a free place. The library starts it, with the choices as they are then.
    func enqueue() {
        guard !isActive else { return }
        state = .queued
        fraction = nil
        stage = "Waiting to start"
        detail = ""
    }

    /// Stops a running download, or takes a waiting one out of the queue.
    func cancel() {
        if isQueued {
            state = .idle
            stage = ""
            detail = ""
            return
        }
        task?.cancel()
        task = nil
    }

    /// Clears the last run's progress. `start` calls this before running yt-dlp; tests call it
    /// directly and then feed events to `apply(_:)`.
    func begin(expectedStreams: [ExpectedStream], isPlaylist: Bool) {
        state = .running
        fraction = nil
        stage = isPlaylist ? "Starting playlist…" : "Starting…"
        detail = ""
        files = []
        expected = expectedStreams
        completedFormats = []
        currentFormat = nil
    }

    func reset() {
        guard !isRunning else { return }
        state = .idle
        fraction = nil
        stage = ""
        detail = ""
    }

    func revealInFinder() {
        guard !files.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(files)
    }

    func open() {
        guard let file = files.last else { return }
        NSWorkspace.shared.open(file)
    }

    func finish(_ state: State) {
        let wasRunning = isRunning
        task = nil
        show(state)
        if wasRunning { onFinish?(state) }
    }

    /// Sets the state and the lines that describe it.
    private func show(_ state: State) {
        self.state = state
        switch state {
        case .finished:
            fraction = 1
            stage = files.isEmpty ? "Done" : "Saved"
            detail = files.count > 1 ? "\(files.count) files" : (files.first?.lastPathComponent ?? "")
        case .cancelled:
            stage = "Stopped"
            detail = "Partial files were kept so the download can resume."
        case .failed(let error):
            stage = error.title
            detail = error.suggestion ?? error.message
        case .idle:
            fraction = nil
            stage = ""
            detail = ""
        case .queued, .running:
            break
        }
    }

    // MARK: Between launches

    /// The download as Nab saves it between launches.
    var saved: SavedDownload {
        let state: SavedDownload.State = switch self.state {
        case .idle: .notStarted
        case .queued: .waiting
        case .running: .downloading
        case .finished: .finished
        case .failed(let error): .failed(error: error)
        case .cancelled: .stopped
        }
        return SavedDownload(state: state, files: files.map(\.path))
    }

    /// Puts back a download saved at the last launch. Nothing starts by itself: one that was
    /// running or waiting when Nab quit comes back stopped.
    func restore(_ saved: SavedDownload) {
        guard !isActive else { return }
        files = saved.files.map { URL(filePath: $0) }
        switch saved.state {
        case .notStarted:
            show(.idle)
        case .waiting:
            show(.cancelled)
            detail = "It was waiting to start when Nab quit."
        case .downloading, .stopped:
            show(.cancelled)
        case .finished:
            show(.finished)
        case .failed(let error):
            show(.failed(error))
        }
    }

    func apply(_ event: DownloadEvent) {
        switch event {
        case .progress(let progress):
            updateProgress(progress)
        case .postprocessing(let name):
            stage = DownloadEvent.describe(postprocessor: name)
            detail = ""
            fraction = nil
        case .file(let url):
            if !files.contains(url) { files.append(url) }
        }
    }

    private func updateProgress(_ progress: DownloadProgress) {
        if let count = progress.playlistCount, let index = progress.playlistIndex, count > 1 {
            let within = progress.fraction ?? 0
            fraction = (Double(index - 1) + within) / Double(count)
            stage = "Downloading \(index) of \(count)"
        } else {
            if let format = progress.formatID, format != currentFormat {
                if let previous = currentFormat { completedFormats.insert(previous) }
                currentFormat = format
            }
            fraction = overallFraction(progress)
            stage = streamDescription(progress.formatID)
        }
        detail = [
            progress.fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) },
            Formatting.speed(progress.bytesPerSecond),
            Formatting.remaining(progress.secondsRemaining),
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// Progress across all streams of a merged download, weighted by their expected sizes.
    private func overallFraction(_ progress: DownloadProgress) -> Double? {
        let total = expected.reduce(0) { $0 + $1.bytes }
        guard total > 0, let format = progress.formatID, expected.contains(where: { $0.formatID == format }) else {
            return progress.fraction
        }
        let done = expected.filter { completedFormats.contains($0.formatID) }.reduce(0) { $0 + $1.bytes }
        let current = progress.downloadedBytes ?? 0
        return min(1, Double(done + current) / Double(total))
    }

    private func streamDescription(_ formatID: String?) -> String {
        guard expected.count > 1, let stream = expected.first(where: { $0.formatID == formatID }) else {
            return "Downloading…"
        }
        return "Downloading \(stream.label)…"
    }
}
