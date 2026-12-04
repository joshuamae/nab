import Foundation
import Testing
@testable import Nab

/// Running tools as child processes. These run real processes but never reach the network:
/// a short shell script stands in for yt-dlp.
struct ProcessRunnerTests {
    private let environment = ["PATH": "/usr/bin:/bin"]

    @Test func passesArgumentsWithoutAShell() async throws {
        // A shell would expand or split every one of these.
        let arguments = ["$(whoami)", "`id`", "a b; echo injected", "'quoted'", "*"]
        let result = try await ProcessRunner.run(URL(filePath: "/bin/echo"), arguments: arguments, environment: environment)
        #expect(result.status == 0)
        #expect(String(decoding: result.output, as: UTF8.self) == arguments.joined(separator: " ") + "\n")
    }

    @Test func collectsTheExitStatusAndErrorOutput() async throws {
        let result = try await ProcessRunner.run(
            URL(filePath: "/bin/ls"),
            arguments: ["/nonexistent-nab-test-path"],
            environment: environment
        )
        #expect(result.status != 0)
        #expect(result.errorOutput.contains("No such file"))
    }

    @Test func readsOutputLargerThanAPipeHolds() async throws {
        // A pipe holds 64 KB; a full report is often larger.
        let result = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/head"),
            arguments: ["-c", "1000000", "/dev/zero"],
            environment: environment
        )
        #expect(result.status == 0)
        #expect(result.output.count == 1_000_000)
    }

    @Test func readsEachProcessesLinesOnItsOwn() async throws {
        // A quiet process, like FFmpeg converting a long video, keeps its pipe open…
        let quiet = ChildProcess(executable: URL(filePath: "/bin/sleep"), arguments: ["5"], environment: environment)
        try quiet.run()
        let quietReader = Task.detached { for await _ in quiet.standardOutput.lines() {} }
        defer { quiet.terminate(); quietReader.cancel() }
        try await Task.sleep(for: .milliseconds(100))

        // …and another process's lines and end of output still arrive straight away.
        let chatty = ChildProcess(executable: URL(filePath: "/usr/bin/printf"), arguments: ["one\\ntwo\\r\\nthree"], environment: environment)
        let start = ContinuousClock.now
        try chatty.run()
        var lines: [String] = []
        for await line in chatty.standardOutput.lines() { lines.append(line) }
        #expect(lines == ["one", "two", "three"])
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func throwsWhenTheToolIsMissing() async {
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner.run(URL(filePath: "/nonexistent/yt-dlp"), arguments: [], environment: environment)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingStopsTheTool() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let run = Task { [environment] in
            try await ProcessRunner.run(URL(filePath: "/bin/sleep"), arguments: ["30"], environment: environment)
        }
        try await Task.sleep(for: .milliseconds(300))
        run.cancel()
        let result = try await run.value
        #expect(result.status != 0)
        #expect(clock.now - started < .seconds(10))
    }
}

/// `YtDlpClient` against a stand-in yt-dlp script, end to end through the real process code.
struct YtDlpClientTests {
    private func client(running script: String) throws -> YtDlpClient {
        let directory = FileManager.default.temporaryDirectory.appending(path: "nab-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tool = directory.appending(path: "yt-dlp")
        try ("#!/bin/sh\n" + script).write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return YtDlpClient(tools: ToolSet(ytDlp: tool, ffmpeg: nil, javaScriptRuntime: nil, environment: ["PATH": "/usr/bin:/bin"]))
    }

    @Test func readsAReportAndPutsTheLinkAfterDoubleDash() async throws {
        // The script refuses to answer unless `--` comes right before the link, so a link can
        // never be read as an option.
        let client = try client(running: """
        for arg; do previous="$last"; last="$arg"; done
        [ "$previous" = "--" ] || { echo "ERROR: missing -- before the link" >&2; exit 2; }
        cat <<'JSON'
        \(Fixtures.muxedOnlyReportJSON)
        JSON
        """)
        let (report, catalog) = try await client.analyze("https://example.com/video")
        #expect(report.title == "Muxed")
        #expect(catalog.tiers.map(\.height) == [720, 360])
    }

    @Test func explainsAFailedRead() async throws {
        let client = try client(running: """
        echo "ERROR: [generic] Unsupported URL: https://example.com/video" >&2
        exit 1
        """)
        do {
            _ = try await client.analyze("https://example.com/video")
            Issue.record("Expected reading the link to fail")
        } catch {
            #expect(FriendlyError.explain(error).title == "This link isn't supported")
        }
    }

    @Test func streamsDownloadEvents() async throws {
        let client = try client(running: """
        echo "[youtube] abc123: Downloading webpage"
        echo "EZP downloading|10|100|NA|NA|NA|18|NA|NA"
        echo "EZPP started|Merger"
        echo "EZFILE /tmp/Sample Film.mp4"
        """)
        var events: [DownloadEvent] = []
        for try await event in client.download(arguments: ["https://example.com/video"]) {
            events.append(event)
        }
        #expect(events.count == 3)
        guard case .progress(let progress)? = events.first else {
            Issue.record("Expected progress first")
            return
        }
        #expect(progress.fraction == 0.1)
        #expect(Array(events.dropFirst()) == [.postprocessing("Merger"), .file(URL(filePath: "/tmp/Sample Film.mp4"))])
    }

    @Test func explainsAFailedDownload() async throws {
        let client = try client(running: """
        echo "WARNING: something minor" >&2
        echo "ERROR: [youtube] abc123: Video unavailable" >&2
        exit 1
        """)
        do {
            for try await _ in client.download(arguments: ["https://example.com/video"]) {}
            Issue.record("Expected the download to fail")
        } catch {
            let explained = FriendlyError.explain(error)
            #expect(explained.title == "This video is unavailable")
            #expect(!explained.details.contains("WARNING"))
        }
    }

    @Test func readsTheOptionListFromHelp() async throws {
        let client = try client(running: """
        cat <<'HELP'
        Usage: yt-dlp [OPTIONS] URL [URL...]

        Options:
          General Options:
            -h, --help                      Print this help text and exit
            -U, --update                    Update this program to the latest version
        HELP
        """)
        let groups = try await client.optionGroups()
        #expect(groups.map(\.name) == ["General Options"])
        #expect(groups.first?.options.map(\.flag) == ["--help", "--update"])
    }
}
