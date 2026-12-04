import Foundation

/// Runs a tool once to see that it works and can do what Nab asks of it, before Nab relies on
/// it. A file can be executable and still not run: blocked by Gatekeeper, built for another
/// processor, or a script that needs a Python the Mac doesn't have.
enum ToolCheck {
    enum Outcome: Equatable, Sendable {
        /// The tool works, and reported this version when it said one.
        case works(ToolVersion?)
        /// What's wrong, worded to follow the tool's name: "didn't run".
        case fails(String)
    }

    @concurrent
    static func run(_ tool: ResolvedTool, environment: [String: String], timeout: Duration = .seconds(20)) async -> Outcome {
        switch tool.kind {
        case .ytDlp:
            guard let result = await run(tool.url, ["--version"], environment, timeout), result.status == 0 else {
                return .fails("didn't run")
            }
            return .works(version(in: result))

        case .ffmpeg:
            guard let result = await run(tool.url, ["-version"], environment, timeout), result.status == 0 else {
                return .fails("didn't run")
            }
            // yt-dlp looks for ffprobe next to the FFmpeg it's given.
            let ffprobe = tool.url.deletingLastPathComponent().appending(path: "ffprobe")
            guard FileManager.default.isExecutableFile(atPath: ffprobe.path) else {
                return .fails("has no ffprobe next to it")
            }
            guard let listing = await run(tool.url, ["-hide_banner", "-encoders"], environment, timeout), listing.status == 0 else {
                return .fails("didn't list its encoders")
            }
            let names = FFmpegRequirements.encoderNames(in: String(decoding: listing.output, as: UTF8.self))
            let missing = FFmpegRequirements.encoders.filter { !names.contains($0) }
            guard missing.isEmpty else {
                return .fails("can't make every format Nab offers (it has no \(missing.joined(separator: ", ")))")
            }
            return .works(version(in: result))

        case .javaScript:
            guard let runtime = JavaScriptRuntime(fileName: tool.url.lastPathComponent) else {
                return .fails("isn't a JavaScript runtime yt-dlp can use (Deno, Node, Bun or QuickJS)")
            }
            guard let minimum = runtime.minimumVersion else { return .works(nil) }
            guard let result = await run(tool.url, ["--version"], environment, timeout), result.status == 0 else {
                return .fails("didn't run")
            }
            let found = version(in: result)
            if let found, found < minimum {
                return .fails("is version \(found), and yt-dlp needs \(minimum) or later")
            }
            return .works(found)
        }
    }

    private static func version(in result: ProcessResult) -> ToolVersion? {
        let firstLine = String(decoding: result.output, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        return ToolVersion(firstLine)
    }

    /// Runs a tool, giving up after `timeout` so one that hangs can't hold up the app.
    private static func run(_ executable: URL, _ arguments: [String], _ environment: [String: String], _ timeout: Duration) async -> ProcessResult? {
        await withTaskGroup(of: ProcessResult?.self) { group in
            group.addTask { try? await ProcessRunner.run(executable, arguments: arguments, environment: environment) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
