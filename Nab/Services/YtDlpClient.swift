import Foundation

/// Runs yt-dlp. Each call starts its own process; nothing here touches the main actor, so
/// reading a report or parsing the option list never blocks the interface.
struct YtDlpClient: Sendable {
    let tools: ToolSet

    /// Everything yt-dlp knows about a link, plus the precomputed format catalog.
    ///
    /// `--flat-playlist` keeps playlists fast (entries without per-video formats) and has no
    /// effect on single videos.
    @concurrent
    func analyze(_ url: String) async throws -> (MediaReport, FormatCatalog) {
        let result = try await ProcessRunner.run(
            tools.ytDlp,
            arguments: tools.toolArguments + ["--dump-single-json", "--flat-playlist", "--no-warnings", "--color", "never", "--", url],
            environment: tools.environment
        )
        try Task.checkCancellation()
        guard result.status == 0, !result.output.isEmpty else {
            throw YtDlpFailure(status: result.status, log: result.errorOutput)
        }
        let report = try JSONDecoder().decode(MediaReport.self, from: result.output)
        return (report, FormatCatalog(report: report))
    }

    /// The complete option list, generated from this yt-dlp's own help.
    @concurrent
    func optionGroups() async throws -> [YtDlpOptionGroup] {
        let result = try await ProcessRunner.run(tools.ytDlp, arguments: ["--help"], environment: tools.environment)
        return HelpParser.parse(String(decoding: result.output, as: UTF8.self))
    }

    /// Starts a download and reports progress. Progress is throttled to about ten updates a
    /// second, so a fast download doesn't flood the interface with updates.
    func download(arguments: [String]) -> AsyncThrowingStream<DownloadEvent, any Error> {
        let child = ChildProcess(
            executable: tools.ytDlp,
            // The person's own options come last, so an option set in All Options wins.
            arguments: AppPlumbing.arguments + tools.toolArguments + arguments,
            environment: tools.environment
        )
        return AsyncThrowingStream { continuation in
            let reader = Task.detached {
                do {
                    try child.run()
                    let errorLog = Task.detached { () -> [String] in
                        var lines: [String] = []
                        for await line in child.standardError.lines() {
                            lines.append(line)
                            if lines.count > 400 { lines.removeFirst(200) }
                        }
                        return lines
                    }

                    var lastProgress = ContinuousClock.now - .seconds(1)
                    for await line in child.standardOutput.lines() {
                        guard let event = DownloadEvent.parse(line[...]) else { continue }
                        if case .progress(let progress) = event, progress.status == "downloading" {
                            let now = ContinuousClock.now
                            guard now - lastProgress >= .milliseconds(100) else { continue }
                            lastProgress = now
                        }
                        continuation.yield(event)
                    }

                    let status = await child.waitForExit()
                    let log = await errorLog.value.joined(separator: "\n")
                    if status == 0 {
                        continuation.finish()
                    } else if child.wasInterrupted {
                        continuation.finish(throwing: CancellationError())
                    } else {
                        continuation.finish(throwing: YtDlpFailure(status: status, log: log))
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    child.interrupt()
                    reader.cancel()
                }
            }
        }
    }
}
