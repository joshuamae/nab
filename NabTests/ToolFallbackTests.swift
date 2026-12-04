import Foundation
import Testing
@testable import Nab

extension ToolSandbox {
    /// Writes a shell script with the given body, standing in for a tool that does more than
    /// print one line.
    @discardableResult
    func script(at url: URL, _ body: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// A stand-in FFmpeg that lists `encoders` for `-encoders`, with an ffprobe beside it
    /// unless `withFFprobe` is false.
    func ffmpeg(in folder: URL, encoders: [String] = FFmpegRequirements.encoders, withFFprobe: Bool = true) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let listing = folder.appending(path: "encoders.txt")
        try (["Encoders:", " V..... = Video", " ------"] + encoders.map { " A....D \($0)    An encoder" })
            .joined(separator: "\n")
            .write(to: listing, atomically: true, encoding: .utf8)
        let ffmpeg = try script(at: folder.appending(path: "ffmpeg"), """
        case "$*" in
        *-encoders*) cat '\(listing.path)' ;;
        *) echo 'ffmpeg version 9.0.2 Copyright (c) 2000-2026 the FFmpeg developers' ;;
        esac
        """)
        if withFFprobe { try tool(at: folder.appending(path: "ffprobe"), printing: "ffprobe version 9.0.2") }
        return ffmpeg
    }
}

/// A network that's offline until the test says otherwise.
final class SwitchableFetcher: ToolFetching, @unchecked Sendable {
    private let lock = NSLock()
    private let online: StubFetcher
    private var _isOnline = false
    private var _failedDownloads = 0

    init(_ online: StubFetcher) {
        self.online = online
    }

    var isOnline: Bool {
        get { lock.withLock { _isOnline } }
        set { lock.withLock { _isOnline = newValue } }
    }

    /// How many downloads failed because the network was off.
    var failedDownloads: Int { lock.withLock { _failedDownloads } }

    func data(from url: URL) async throws -> Data {
        guard isOnline else { throw URLError(.notConnectedToInternet) }
        return try await online.data(from: url)
    }

    func download(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard isOnline else {
            lock.withLock { _failedDownloads += 1 }
            throw URLError(.notConnectedToInternet)
        }
        try await online.download(from: url, to: destination, progress: progress)
    }
}

struct JavaScriptRuntimeTests {
    @Test(arguments: [
        ("deno", JavaScriptRuntime.deno),
        ("node", .node),
        ("node22", .node),
        ("bun", .bun),
        ("qjs", .quickjs),
        ("quickjs", .quickjs),
    ])
    func knowsARuntimeByItsFileName(name: String, runtime: JavaScriptRuntime) {
        #expect(JavaScriptRuntime(fileName: name) == runtime)
    }

    @Test func doesNotTakeOtherProgramsForARuntime() {
        #expect(JavaScriptRuntime(fileName: "python3") == nil)
        #expect(JavaScriptRuntime(fileName: "something") == nil)
    }

    @Test func knowsWhichLinksNeedOne() {
        #expect(JavaScriptRuntime.isNeeded(for: "https://www.youtube.com/watch?v=abc123"))
        #expect(JavaScriptRuntime.isNeeded(for: "https://youtu.be/abc123"))
        #expect(JavaScriptRuntime.isNeeded(for: "https://m.youtube.com/shorts/abc123"))
        #expect(JavaScriptRuntime.isNeeded(for: "https://www.youtube-nocookie.com/embed/abc123"))
        #expect(!JavaScriptRuntime.isNeeded(for: "https://archive.org/details/abc"))
        // Only the host counts, not a name that merely ends the same way.
        #expect(!JavaScriptRuntime.isNeeded(for: "https://notyoutube.com/watch?v=abc123"))
        #expect(!JavaScriptRuntime.isNeeded(for: "https://example.com/?next=youtube.com"))

        #expect(JavaScriptRuntime.isNeeded(forExtractor: "Youtube"))
        #expect(JavaScriptRuntime.isNeeded(forExtractor: "YoutubeTab"))
        #expect(!JavaScriptRuntime.isNeeded(forExtractor: "Generic"))
        #expect(!JavaScriptRuntime.isNeeded(forExtractor: nil))
    }
}

struct FFmpegRequirementsTests {
    @Test func readsEncoderNamesAfterTheHeader() {
        let listing = """
        Encoders:
         V..... = Video
         A..... = Audio
         ------
         V....D h264_videotoolbox    VideoToolbox H.264 Encoder (codec h264)
         V....D libvpx-vp9           libvpx VP9 (codec vp9)
         A....D aac                  AAC (Advanced Audio Coding)
        """
        // The key above the dashes isn't an encoder.
        #expect(FFmpegRequirements.encoderNames(in: listing) == ["h264_videotoolbox", "libvpx-vp9", "aac"])
        #expect(FFmpegRequirements.encoderNames(in: "") == [])
    }
}

struct ToolCheckTests {
    private let environment = ["PATH": "/usr/bin:/bin"]

    @Test func acceptsAYtDlpThatRunsAndReadsItsVersion() async throws {
        let sandbox = try ToolSandbox()
        let ytDlp = try sandbox.tool(at: sandbox.root.appending(path: "yt-dlp"), printing: "2026.11.05")
        let outcome = await ToolCheck.run(ResolvedTool(kind: .ytDlp, source: .custom, url: ytDlp, knownVersion: nil), environment: environment)
        #expect(outcome == .works(ToolVersion("2026.11.05")))
    }

    @Test func refusesAToolThatDoesNotRun() async throws {
        let sandbox = try ToolSandbox()
        // Executable, but fails, as a script without its Python or a blocked download would.
        let ytDlp = try sandbox.script(at: sandbox.root.appending(path: "yt-dlp"), "exit 1")
        let outcome = await ToolCheck.run(ResolvedTool(kind: .ytDlp, source: .custom, url: ytDlp, knownVersion: nil), environment: environment)
        #expect(outcome == .fails("didn't run"))
    }

    @Test func givesUpOnAToolThatHangs() async throws {
        let sandbox = try ToolSandbox()
        let ytDlp = try sandbox.script(at: sandbox.root.appending(path: "yt-dlp"), "exec sleep 30")
        let started = ContinuousClock.now
        let outcome = await ToolCheck.run(
            ResolvedTool(kind: .ytDlp, source: .custom, url: ytDlp, knownVersion: nil),
            environment: environment,
            timeout: .milliseconds(300)
        )
        #expect(outcome == .fails("didn't run"))
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func refusesARuntimeOlderThanYtDlpAccepts() async throws {
        let sandbox = try ToolSandbox()
        let old = try sandbox.tool(at: sandbox.root.appending(path: "old/node"), printing: "v20.11.0")
        let current = try sandbox.tool(at: sandbox.root.appending(path: "new/node"), printing: "v22.12.0")
        let deno = try sandbox.tool(at: sandbox.root.appending(path: "deno/deno"), printing: "deno 2.9.8 (stable, release, aarch64-apple-darwin)")
        let python = try sandbox.tool(at: sandbox.root.appending(path: "python3"), printing: "Python 3.13.0")

        func check(_ url: URL) async -> ToolCheck.Outcome {
            await ToolCheck.run(ResolvedTool(kind: .javaScript, source: .custom, url: url, knownVersion: nil), environment: environment)
        }
        #expect(await check(old) == .fails("is version 20.11.0, and yt-dlp needs 22.0.0 or later"))
        #expect(await check(current) == .works(ToolVersion("22.12.0")))
        #expect(await check(deno) == .works(ToolVersion("2.9.8")))
        #expect(await check(python) == .fails("isn't a JavaScript runtime yt-dlp can use (Deno, Node, Bun or QuickJS)"))
    }

    @Test func checksFFmpegForFFprobeAndEveryEncoderNabUses() async throws {
        let sandbox = try ToolSandbox()
        func check(_ url: URL) async -> ToolCheck.Outcome {
            await ToolCheck.run(ResolvedTool(kind: .ffmpeg, source: .custom, url: url, knownVersion: nil), environment: environment)
        }

        let complete = try sandbox.ffmpeg(in: sandbox.root.appending(path: "complete"))
        #expect(await check(complete) == .works(ToolVersion("9.0.2")))

        let alone = try sandbox.ffmpeg(in: sandbox.root.appending(path: "alone"), withFFprobe: false)
        #expect(await check(alone) == .fails("has no ffprobe next to it"))

        let minimal = try sandbox.ffmpeg(in: sandbox.root.appending(path: "minimal"), encoders: ["aac", "flac", "alac", "h264_videotoolbox"])
        #expect(await check(minimal) == .fails("can't make every format Nab offers (it has no libvpx-vp9, libopus, libmp3lame)"))
    }
}

@MainActor
struct ToolFallbackTests {
    @Test func replacesAChosenYtDlpThatDoesNotRun() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let mine = try sandbox.script(at: sandbox.root.appending(path: "mine/yt-dlp"), "exit 1")
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()), fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        tools.setCustomTool(mine, for: .ytDlp)
        await tools.start()
        // Until its check ends, the chosen copy is in use and links wait for the check.
        #expect(tools.resolved[.ytDlp]?.source == .custom)
        #expect(tools.hasUncheckedChoices)

        await tools.waitForToolChecks()

        #expect(!tools.hasUncheckedChoices)
        #expect(tools.resolved[.ytDlp]?.url == sandbox.bundledYtDlp)
        #expect(tools.fallbackNote(for: .ytDlp) == "The chosen file didn't run, so the built-in one is used.")
        // Nab's own copy is already the one in use, so it isn't offered separately.
        #expect(tools.toolSetWithNabsYtDlp == nil)

        // Choosing it again checks it again, and the person's choice is kept throughout.
        #expect(tools.choice(for: .ytDlp).source == .custom)
        try sandbox.tool(at: mine, printing: "2026.11.05")
        tools.setCustomTool(mine, for: .ytDlp)
        await tools.waitForToolChecks()
        #expect(tools.resolved[.ytDlp]?.url == mine)
        #expect(tools.versionText(for: .ytDlp) == "2026.11.05")
        #expect(tools.fallbackNote(for: .ytDlp) == nil)
        #expect(tools.toolSetWithNabsYtDlp?.ytDlp == sandbox.bundledYtDlp)
    }

    @Test func keepsTheBuiltInToolWhenItsCheckFails() async throws {
        // A built-in tool that fails once (a slow disk, say) stays in use: there's nothing
        // better to fall back to, and Settings shows the problem.
        let sandbox = try ToolSandbox()
        try sandbox.script(at: sandbox.bundledYtDlp, "exit 1")
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()), fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        await tools.start()
        await tools.waitForToolChecks()
        #expect(tools.resolved[.ytDlp]?.url == sandbox.bundledYtDlp)
        #expect(tools.problems[.ytDlp] == "didn't run")
        #expect(tools.fallbackNote(for: .ytDlp) == nil)
    }

    @Test func downloadsDenoInPlaceOfAHomebrewNodeThatIsTooOld() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        try sandbox.homebrewTool("node", formula: "node", version: "20.11.0")
        let denoURL = URL(string: "https://example.com/deno.zip")!
        let zip = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(denoURL: denoURL.absoluteString, denoSHA: try Checksums.sha256(of: zip))),
            fetcher: StubFetcher(files: [denoURL: zip]),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        tools.setSource(.homebrew, for: .javaScript)
        await tools.start()
        #expect(tools.resolved[.javaScript]?.source == .homebrew)

        // yt-dlp would quietly skip it, so Nab sets it aside and downloads Deno instead.
        await tools.waitForToolChecks()
        await tools.waitForSetup()
        await tools.waitForToolChecks()

        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(tools.fallbackNote(for: .javaScript) == "Homebrew's Node is version 20.11.0, and yt-dlp needs 22.0.0 or later, so the built-in one is used.")
        #expect(tools.choice(for: .javaScript).source == .homebrew)
    }

    @Test func replacesAnOldDownloadedDenoWithThePinnedOne() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        // Downloaded by an older Nab, and older than yt-dlp accepts.
        try sandbox.tool(at: sandbox.downloads.appending(path: "deno/2.2.0/deno"), printing: "deno 2.2.0 (stable, release)")
        let denoURL = URL(string: "https://example.com/deno.zip")!
        let zip = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(denoURL: denoURL.absoluteString, denoSHA: try Checksums.sha256(of: zip))),
            fetcher: StubFetcher(files: [denoURL: zip]),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        await tools.start()
        #expect(tools.isSettingUpJavaScript)
        // The old one stays in use meanwhile, so links don't wait for the download.
        #expect(!tools.isWaitingForJavaScriptRuntime)

        await tools.waitForSetup()
        await tools.waitForToolChecks()
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(tools.problems[.javaScript] == nil)
        #expect(tools.versionText(for: .javaScript) == "Deno 2.9.8")
    }

    @Test func triesTheDenoDownloadAgainAfterItFailed() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let denoURL = URL(string: "https://example.com/deno.zip")!
        let zip = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        let network = SwitchableFetcher(StubFetcher(files: [denoURL: zip]))
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(denoURL: denoURL.absoluteString, denoSHA: try Checksums.sha256(of: zip))),
            fetcher: network,
            defaults: MemorySettings(),
            updateCheckPollInterval: .milliseconds(20)
        )
        tools.keepsYtDlpUpdated = false

        // Offline at first launch: the download fails, and each round of the hourly schedule
        // tries again.
        await tools.start()
        var deadline = ContinuousClock.now + .seconds(10)
        while network.failedDownloads < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(network.failedDownloads >= 2)
        #expect(tools.toolSet?.javaScriptRuntime == nil)

        // Back online: the next round downloads it, without a click.
        network.isOnline = true
        deadline = ContinuousClock.now + .seconds(10)
        while tools.toolSet?.javaScriptRuntime == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(tools.javaScriptActivity == .updated("2.9.8"))

        // Once it's there, nothing more is downloaded.
        tools.setUpJavaScriptIfNeeded()
        #expect(!tools.isSettingUpJavaScript)
    }

    @Test func looksForANewerHomebrewYtDlpWithoutRunningBrew() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.10.20")
        // No brew in the sandbox: running it would fail the test.
        let formulaURL = URL(string: "https://formulae.brew.sh/api/formula/yt-dlp.json")!
        let store = MemorySettings()
        store.set(Date.now.addingTimeInterval(-25 * 60 * 60), forKey: ToolsViewModel.Keys.lastUpdateCheck)
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()),
            fetcher: StubFetcher(data: [formulaURL: Data(#"{"name": "yt-dlp", "versions": {"stable": "2026.11.05"}}"#.utf8)]),
            defaults: store
        )
        tools.setSource(.homebrew, for: .ytDlp)

        await tools.updateYtDlpIfDue()

        #expect(tools.ytDlpActivity == .updateAvailable("2026.11.05"))
        #expect(tools.resolved[.ytDlp]?.source == .homebrew)
        let checked = try #require(store.object(forKey: ToolsViewModel.Keys.lastUpdateCheck) as? Date)
        #expect(Date.now.timeIntervalSince(checked) < 60)

        // Checked today, so not again.
        let quiet = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()),
            fetcher: StubFetcher(),
            defaults: store
        )
        quiet.refresh()
        await quiet.updateYtDlpIfDue()
        #expect(quiet.ytDlpActivity == .idle)
    }

    @Test func saysNothingWhenTheDailyHomebrewCheckFindsNothingNew() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.homebrewTool("yt-dlp", formula: "yt-dlp", version: "2026.11.05")
        let formulaURL = URL(string: "https://formulae.brew.sh/api/formula/yt-dlp.json")!
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: nil),
            fetcher: StubFetcher(data: [formulaURL: Data(#"{"name": "yt-dlp", "versions": {"stable": "2026.11.05"}}"#.utf8)]),
            defaults: MemorySettings()
        )
        tools.setSource(.homebrew, for: .ytDlp)
        await tools.updateYtDlpIfDue()
        #expect(tools.ytDlpActivity == .idle)

        // Asked for in Settings, the answer is shown.
        await tools.checkForYtDlpUpdate()
        #expect(tools.ytDlpActivity == .upToDate)
    }

    @Test func goesBackToStableBuildsWhenTheChannelChanges() async throws {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        let nightly = try sandbox.tool(at: sandbox.downloads.appending(path: "yt-dlp/2026.11.20.232845/yt-dlp_macos"), printing: "2026.11.20.232845")
        let store = MemorySettings()
        store.set(UpdateChannel.nightly.rawValue, forKey: ToolsViewModel.Keys.updateChannel)
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(ytDlp: "2026.10.26")), fetcher: StubFetcher(), defaults: store)
        tools.keepsYtDlpUpdated = false
        await tools.start()
        #expect(tools.resolved[.ytDlp]?.url == nightly)

        var changes: [Bool] = []
        tools.onChange = { changes.append($0) }
        tools.channel = .stable

        #expect(tools.resolved[.ytDlp]?.url == sandbox.bundledYtDlp)
        #expect(changes == [true])
        // Left aside, not deleted: a download may still be running with it.
        #expect(FileManager.default.fileExists(atPath: nightly.path))

        tools.channel = .nightly
        #expect(tools.resolved[.ytDlp]?.url == nightly)
    }
}

struct YtDlpConfigFileTests {
    @Test func looksWhereYtDlpLooksInItsOrder() {
        let home = URL(filePath: "/Users/someone")
        let candidates = YtDlpConfigFile.candidates(home: home, environment: [:]).map(\.path)
        #expect(candidates == [
            "/Users/someone/.config/yt-dlp.conf",
            "/Users/someone/.config/yt-dlp/config",
            "/Users/someone/.config/yt-dlp/config.txt",
            "/Users/someone/yt-dlp.conf",
            "/Users/someone/yt-dlp.conf.txt",
            "/Users/someone/.yt-dlp/config",
            "/Users/someone/.yt-dlp/config.txt",
        ])
        let xdg = YtDlpConfigFile.candidates(home: home, environment: ["XDG_CONFIG_HOME": "/elsewhere"]).map(\.path)
        #expect(xdg.first == "/elsewhere/yt-dlp.conf")
        #expect(YtDlpConfigFile.candidates(home: home, environment: ["XDG_CONFIG_HOME": ""]).first?.path == "/Users/someone/.config/yt-dlp.conf")
    }

    @Test func findsTheFirstFileThatExists() async throws {
        let sandbox = try ToolSandbox()
        let home = sandbox.root.appending(path: "home")
        #expect(await YtDlpConfigFile.find(home: home, environment: [:]) == nil)

        // A folder with a config file's name isn't one.
        try FileManager.default.createDirectory(at: home.appending(path: ".config/yt-dlp.conf"), withIntermediateDirectories: true)
        let later = home.appending(path: ".yt-dlp/config")
        try FileManager.default.createDirectory(at: later.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "-x".write(to: later, atomically: true, encoding: .utf8)
        #expect(await YtDlpConfigFile.find(home: home, environment: [:]) == YtDlpConfigFile(url: later, contents: "-x"))

        let earlier = home.appending(path: ".config/yt-dlp/config")
        try FileManager.default.createDirectory(at: earlier.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "-f best".write(to: earlier, atomically: true, encoding: .utf8)
        #expect(await YtDlpConfigFile.find(home: home, environment: [:])?.url == earlier)
    }

    @Test func removesCommentsTheWayYtDlpDoes() {
        #expect(YtDlpConfigFile.removingComments("# Always audio\n-x  # as MP3\n--audio-format mp3") == "\n-x  \n--audio-format mp3")
        // A # inside quotes, or escaped, is part of the value.
        #expect(YtDlpConfigFile.removingComments(##"-o "#%(title)s.%(ext)s" # name"##) == ##"-o "#%(title)s.%(ext)s" "##)
        #expect(YtDlpConfigFile.removingComments("-o '#%(id)s'") == "-o '#%(id)s'")
        #expect(YtDlpConfigFile.removingComments(##"-o \#%(id)s"##) == ##"-o \#%(id)s"##)
    }

    @Test func readsItsOptionsLikeAPastedCommand() throws {
        let options = try Fixtures.realOptionGroups().flatMap(\.options)
        let file = YtDlpConfigFile(url: URL(filePath: "/Users/someone/.config/yt-dlp/config"), contents: """
        # Audio only
        -x
        --exec 'say done'   # runs another program
        https://example.com/ignored
        """)
        let command = try #require(file.command(options: options))
        #expect(command.origin == .configFile)
        #expect(command.settings.map(\.option.id) == ["--extract-audio"])
        #expect(command.leftOut.count == 1)
        #expect(command.leftOut.first?.words.hasPrefix("--exec") == true)
        // The links come from the person, never from the file.
        #expect(command.links.isEmpty)
    }
}

@MainActor
struct ConfigFileLibraryTests {
    private func makeLibrary(home: URL, settings: MemorySettings = MemorySettings()) -> LibraryViewModel {
        // No tool is real, so adding a link never runs anything.
        let locations = ToolLocations(bundledYtDlp: nil, bundledFFmpeg: nil, downloads: home.appending(path: "tools"), homebrewPrefixes: [])
        let tools = ToolsViewModel(locator: ToolLocator(locations: locations, manifest: nil), fetcher: StubFetcher(), defaults: MemorySettings())
        return LibraryViewModel(toolbox: tools, settings: settings, home: home, environment: [:])
    }

    @Test func startsNewLinksWithTheConfigFileOnlyWhenAskedTo() async throws {
        let sandbox = try ToolSandbox()
        let home = sandbox.root.appending(path: "home")
        let config = home.appending(path: ".config/yt-dlp/config")
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Audio only\n-x\n".write(to: config, atomically: true, encoding: .utf8)
        let settings = MemorySettings()
        let library = makeLibrary(home: home, settings: settings)
        library.optionBrowser.install(try Fixtures.realOptionGroups())
        await library.findConfigFile()
        #expect(library.configFile?.url == config)

        // Off at first: yt-dlp runs with --ignore-config, and new links start from Nab's defaults.
        #expect(!library.usesConfigFile)
        #expect(library.addFromUser("https://example.com/a"))
        #expect(library.items.first?.pastedCommand == nil)

        library.usesConfigFile = true
        #expect(settings.object(forKey: LibraryViewModel.usesConfigFileKey) as? Bool == true)
        #expect(library.addFromUser("https://example.com/b"))
        let fromConfig = try #require(library.items.first?.pastedCommand)
        #expect(fromConfig.origin == .configFile)
        #expect(fromConfig.settings.map(\.option.id) == ["--extract-audio"])

        // A pasted command's options follow the file's, so they win where the two differ.
        #expect(library.addFromUser("yt-dlp --audio-format mp3 https://example.com/c"))
        let combined = try #require(library.items.first?.pastedCommand)
        #expect(combined.origin == .configFileAndPasted)
        #expect(combined.settings.map(\.option.id) == ["--extract-audio", "--audio-format"])

        // A link already in the list is left as it is.
        #expect(library.addFromUser("https://example.com/a"))
        #expect(library.items.first { $0.url == "https://example.com/a" }?.pastedCommand == nil)

        // The choice is remembered.
        #expect(makeLibrary(home: home, settings: settings).usesConfigFile)
    }
}

@MainActor
struct NabsYtDlpTests {
    @Test func readsALinkAgainWithNabsYtDlpWhenTheChosenOneFails() async throws {
        let sandbox = try ToolSandbox()
        // Nab's yt-dlp reads the link.
        let report = sandbox.root.appending(path: "report.json")
        try Fixtures.muxedOnlyReportJSON.write(to: report, atomically: true, encoding: .utf8)
        try sandbox.script(at: sandbox.bundledYtDlp, """
        case "$*" in
        *--version*) echo '2026.11.05' ;;
        *--dump-single-json*) cat '\(report.path)' ;;
        *) exit 1 ;;
        esac
        """)
        // The person's own copy runs, but is too old for the site.
        let mine = try sandbox.script(at: sandbox.root.appending(path: "mine/yt-dlp"), """
        case "$*" in
        *--version*) echo '2025.01.01' ;;
        *) echo 'ERROR: [generic] v: Unable to extract data; please report this issue' >&2; exit 1 ;;
        esac
        """)
        let tools = ToolsViewModel(locator: ToolLocator(locations: sandbox.locations, manifest: nil), fetcher: StubFetcher(), defaults: MemorySettings())
        tools.keepsYtDlpUpdated = false
        tools.setCustomTool(mine, for: .ytDlp)
        await tools.start()
        await tools.waitForToolChecks()
        #expect(tools.resolved[.ytDlp]?.url == mine)
        let library = LibraryViewModel(toolbox: tools, settings: MemorySettings(), home: sandbox.root, environment: [:])

        #expect(library.addFromUser("https://example.com/v"))
        let item = try #require(library.items.first)
        try await waitUntilRead(item)
        guard case .failed(let error) = item.phase else {
            Issue.record("Expected reading with the chosen yt-dlp to fail, but it ended as \(item.phase)")
            return
        }
        #expect(error.title == "The site may have changed")
        #expect(library.offersNabsYtDlp(for: error, item: item))
        // Not for an error another yt-dlp can't fix.
        #expect(!library.offersNabsYtDlp(for: FriendlyError.explain(log: "ERROR: [youtube] abc123: Video unavailable"), item: item))

        library.useNabsYtDlp(for: item)
        try await waitUntilRead(item)

        #expect(item.phase == .ready)
        #expect(item.summary?.title == "Muxed")
        #expect(!library.offersNabsYtDlp(for: error, item: item))
        // Settings keep the person's choice.
        #expect(tools.choice(for: .ytDlp).source == .custom)
        #expect(tools.resolved[.ytDlp]?.url == mine)
    }

    private func waitUntilRead(_ item: MediaItemViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        // Reading may not have started yet, so wait a moment for it to begin.
        try await Task.sleep(for: .milliseconds(20))
        while item.phase == .analyzing {
            guard ContinuousClock.now < deadline else {
                Issue.record("The link wasn't read within 10 seconds")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

struct MissingRuntimeErrorTests {
    @Test func explainsAFailureAsTheMissingRuntimeOnlyWhenThatCanBeTheCause() {
        let missingFormat = YtDlpFailure(status: 1, log: "ERROR: [youtube] abc123: Requested format is not available. Use --list-formats for a list of available formats")
        let explained = FriendlyError.explain(missingFormat, lacksJavaScriptRuntime: true)
        #expect(explained.title == "YouTube needs one more download")
        #expect(explained.fix == .getJavaScriptRuntime)
        #expect(explained.details.contains("Requested format is not available"))

        // With a runtime, it's explained as usual.
        #expect(FriendlyError.explain(missingFormat, lacksJavaScriptRuntime: false).title == "That format isn't available any more")
        // A removed video is removed, runtime or not.
        let unavailable = YtDlpFailure(status: 1, log: "ERROR: [youtube] abc123: Video unavailable")
        #expect(FriendlyError.explain(unavailable, lacksJavaScriptRuntime: true).title == "This video is unavailable")
    }

    @Test func offersToChooseFFmpegWhenThereIsNone() {
        let error = FriendlyError.explain(log: "ERROR: Postprocessing: ffmpeg not found. Please install or provide the path using --ffmpeg-location")
        #expect(error.title == "FFmpeg is missing")
        #expect(error.fix == .chooseFFmpeg)
        #expect(!error.suggestsUpdate)
        #expect(!error.mayComeFromYtDlp)
    }
}

@MainActor
struct MissingRuntimeItemTests {
    @Test func notesWhenYouTubeWasReadWithoutARuntime() throws {
        let youtube = try Fixtures.realReport("youtube-short")
        let withoutRuntime = MediaItemViewModel(url: "https://www.youtube.com/shorts/abc123")
        withoutRuntime.apply(report: youtube, catalog: FormatCatalog(report: youtube), optionGroups: nil, readWithoutJavaScriptRuntime: true)
        #expect(withoutRuntime.phase == .ready)
        #expect(withoutRuntime.lacksJavaScriptRuntime)

        let withRuntime = MediaItemViewModel(url: "https://www.youtube.com/shorts/abc123")
        withRuntime.apply(report: youtube, catalog: FormatCatalog(report: youtube), optionGroups: nil)
        #expect(!withRuntime.lacksJavaScriptRuntime)

        // Other sites don't need one.
        let archive = try Fixtures.realReport("archive-org")
        let other = MediaItemViewModel(url: "https://archive.org/details/abc")
        other.apply(report: archive, catalog: FormatCatalog(report: archive), optionGroups: nil, readWithoutJavaScriptRuntime: true)
        #expect(!other.lacksJavaScriptRuntime)
    }

    @Test func explainsAYouTubeVideoWithNoStreamsAsTheMissingRuntime() throws {
        let report = try Fixtures.report(#"{"_type": "video", "id": "y1", "title": "No streams", "extractor_key": "Youtube", "formats": []}"#)
        let item = MediaItemViewModel(url: "https://www.youtube.com/watch?v=y1")
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil, readWithoutJavaScriptRuntime: true)
        guard case .failed(let error) = item.phase else {
            Issue.record("Expected the item to fail, but it is \(item.phase)")
            return
        }
        #expect(error.fix == .getJavaScriptRuntime)

        // With a runtime, there really is nothing to download.
        let read = MediaItemViewModel(url: "https://www.youtube.com/watch?v=y1")
        read.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: nil)
        guard case .failed(let nothing) = read.phase else {
            Issue.record("Expected the item to fail, but it is \(read.phase)")
            return
        }
        #expect(nothing.title == "Nothing to download")
    }
}
