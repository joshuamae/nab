import Foundation
import Testing
@testable import Nab

/// Splitting a pasted command into words the way a shell would.
struct ShellWordsTests {
    @Test func splitsLikeAShell() {
        let result = ShellWords.split(#"yt-dlp -f 'bv*+ba/b' -o "%(title)s [%(id)s].%(ext)s" a\ b "say \"hi\"""#)
        #expect(result.words == ["yt-dlp", "-f", "bv*+ba/b", "-o", "%(title)s [%(id)s].%(ext)s", "a b", #"say "hi""#])
        #expect(result.stoppedAt == nil)
        #expect(!result.hasUnclosedQuote)
    }

    @Test func joinsContinuedLinesEvenWithStraySpaces() {
        let result = ShellWords.split("yt-dlp \\\n  -x \\  \n  --embed-meta\\\ndata https://example.com/v")
        #expect(result.words == ["yt-dlp", "-x", "--embed-metadata", "https://example.com/v"])
    }

    @Test func readsCurlyQuotesAsStraightOnes() {
        let result = ShellWords.split("yt-dlp -o \u{201C}%(title)s.%(ext)s\u{201D} https://example.com/v")
        #expect(result.words == ["yt-dlp", "-o", "%(title)s.%(ext)s", "https://example.com/v"])
        // With straight quotes around them, curly quotes are just text.
        #expect(ShellWords.split("echo '\u{201C}x\u{201D}'").words == ["echo", "\u{201C}x\u{201D}"])
    }

    @Test(arguments: ["|", ";", "&", ">", "<"])
    func stopsAtAShellOperator(shellOperator: String) {
        let result = ShellWords.split("yt-dlp https://example.com/v \(shellOperator) rm -rf ~")
        #expect(result.words == ["yt-dlp", "https://example.com/v"])
        #expect(result.stoppedAt == shellOperator)
    }

    @Test func notesAnUnclosedQuote() {
        #expect(ShellWords.split("yt-dlp -o 'unfinished").hasUnclosedQuote)
    }
}

/// Reading a pasted command against the real option list of the bundled yt-dlp.
struct PastedCommandTests {
    private let options: [YtDlpOption]

    init() throws {
        options = try Fixtures.realOptionGroups().flatMap(\.options)
    }

    private func parse(_ text: String) throws -> PastedCommand {
        try #require(PastedCommand.parse(text, options: options))
    }

    @Test(arguments: [
        ("yt-dlp https://www.youtube.com/watch?v=abc", true),
        ("/opt/homebrew/bin/yt-dlp -x https://example.com/v", true),
        ("$ yt-dlp https://example.com/v", true),
        ("python3 -m yt_dlp https://example.com/v", true),
        ("youtube-dl https://example.com/v", true),
        ("-f 22 https://example.com/v", true),
        ("https://www.youtube.com/watch?v=abc", false),
        ("www.youtube.com/watch?v=abc", false),
        ("-o", false),
        ("some plain words", false),
    ])
    func recognizesACommand(text: String, isCommand: Bool) {
        #expect(PastedCommand.looksLikeCommand(text) == isCommand)
    }

    @Test func readsEverySpellingOfAnOption() throws {
        let command = try parse("yt-dlp -xk -f137+140 --format-sort=res:720 --sub-langs en,fr -P ~/Movies www.example.com/v")
        #expect(command.settings.map(\.option.id) == ["--extract-audio", "--keep-video", "--format", "--format-sort", "--sub-langs", "--paths"])
        #expect(command.settings.map(\.value) == [nil, nil, "137+140", "res:720", "en,fr", "~/Movies"])
        #expect(command.settings.map(\.spelling) == ["-x", "-k", "-f", "--format-sort", "--sub-langs", "-P"])
        #expect(command.links == ["https://www.example.com/v"])
        #expect(command.leftOut.isEmpty)
        #expect(command.notUnderstood.isEmpty)
    }

    @Test func readsDashesAWordProcessorChanged() throws {
        let command = try parse("yt-dlp \u{2014}embed-metadata \u{2013}x https://example.com/v")
        #expect(command.settings.map(\.option.id) == ["--embed-metadata", "--extract-audio"])
    }

    @Test func readsOnlyLinksAfterADoubleDash() throws {
        let command = try parse("yt-dlp -x -- https://example.com/a -f https://example.com/b")
        #expect(command.links == ["https://example.com/a", "https://example.com/b"])
        #expect(command.settings.map(\.option.id) == ["--extract-audio"])
        #expect(command.notUnderstood == ["-f"])
    }

    @Test func leavesOutWhatAPastedCommandShouldNeverDoOnItsOwn() throws {
        let command = try parse("""
        yt-dlp --exec 'rm -rf ~' --ffmpeg-location /tmp/ffmpeg -U --batch-file links.txt -F \
          --newline --replace-in-metadata title a b https://example.com/v
        """)
        #expect(command.leftOut.map(\.words) == [
            "--exec 'rm -rf ~'", "--ffmpeg-location /tmp/ffmpeg", "-U", "--batch-file links.txt", "-F",
            "--newline", "--replace-in-metadata title a b",
        ])
        let reasons = command.leftOut.map(\.reason)
        #expect(reasons[0].hasPrefix("Runs another program."))
        #expect(reasons[1] == "Nab uses the tools chosen in Settings ▸ Tools.")
        #expect(reasons[2] == "Nab keeps yt-dlp up to date itself.")
        #expect(reasons[3].hasPrefix("Reads options or links from somewhere else."))
        #expect(reasons[4].hasPrefix("Lists information instead of downloading."))
        #expect(reasons[5] == "Nab sets this itself to follow the download.")
        #expect(reasons[6] == "Takes several values, which All Options can't hold.")
        #expect(command.settings.isEmpty)
        #expect(command.links == ["https://example.com/v"])
    }

    @Test func listsWhatItDoesNotUnderstand() throws {
        let command = try parse("yt-dlp --no-such-option video.mp4 --embed-subs=yes -f https://example.com/v | tee log")
        // -f takes the link as its value, so the command has no link left.
        #expect(command.notUnderstood == ["--no-such-option", "video.mp4", "--embed-subs=yes"])
        #expect(command.settings.map(\.option.id) == ["--format"])
        #expect(command.links.isEmpty)
        #expect(command.stoppedAt == "|")
        #expect(try parse("yt-dlp https://example.com/v -o").notUnderstood == ["-o (its value is missing)"])
    }

    @Test func readsNabsOwnCommandBackWordForWord() throws {
        var spec = CommandSpec(url: "https://www.youtube.com/watch?v=abc123")
        spec.formatSelector = "303+251"
        spec.container = .convert(.mp4)
        spec.conversionHeight = 1080
        spec.subtitles = CommandSpec.Subtitles(languages: ["en", "fr"], includesAutomatic: true, includesManual: true, delivery: .both, convertToSRT: true)
        spec.sponsorBlock = .remove
        spec.outputFolder = "/Users/someone/Movies/My Videos"
        spec.outputTemplate = "%(channel,uploader)s – %(title)s.%(ext)s"
        spec.extra = [CommandSpec.ExtraArgument(flag: "--limit-rate", value: "2M", isSecret: false)]

        let command = try parse(spec.displayString(maskingSecrets: false))
        #expect(command.leftOut.isEmpty)
        #expect(command.notUnderstood.isEmpty)
        #expect(command.links == ["https://www.youtube.com/watch?v=abc123"])
        let written = spec.words(maskingSecrets: false).compactMap { word in word.option.map { ($0, word.value) } }
        #expect(command.settings.map(\.spelling) == written.map { $0.0 })
        #expect(command.settings.map(\.value) == written.map { $0.1 })
    }
}

/// Filling in an item's choices from a pasted command.
@MainActor
struct CommandImportTests {
    private let groups: [YtDlpOptionGroup]
    private let link = "https://www.youtube.com/watch?v=abc123"

    init() throws {
        groups = try Fixtures.realOptionGroups()
    }

    private func readyItem(_ report: MediaReport) -> MediaItemViewModel {
        let item = MediaItemViewModel(url: report.webpageURL ?? link)
        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: groups)
        return item
    }

    private func importing(_ text: String, into item: MediaItemViewModel) throws -> ImportReport {
        let command = try #require(PastedCommand.parse(text, options: groups.flatMap(\.options)))
        item.fill(from: command)
        return try #require(item.importReport)
    }

    private func video() throws -> MediaItemViewModel {
        readyItem(try Fixtures.report())
    }

    // MARK: Single videos

    @Test func choosesTheExactStreamsACommandNames() throws {
        let item = try video()
        let report = try importing("yt-dlp -f 299+140 --merge-output-format mp4 --remux-video mp4 \(link)", into: item)
        let format = try #require(item.format)
        #expect(format.kind == .videoAndAudio)
        #expect(format.tier == QualityTier(height: 1080))
        #expect(format.highFrameRate)
        #expect(format.range == .sdr)
        #expect(format.container == .mp4)
        #expect(format.formatSelector == "299+140")
        #expect(report.isClean)
        #expect(item.advanced?.activeEntries.isEmpty == true)
    }

    @Test func choosesAMuxedStreamOrVideoAlone() throws {
        let item = try video()
        #expect(try importing("yt-dlp -f 18 \(link)", into: item).isClean)
        #expect(item.format?.kind == .videoAndAudio)
        #expect(item.format?.formatSelector == "18")

        #expect(try importing("yt-dlp -f 302 \(link)", into: item).isClean)
        #expect(item.format?.kind == .videoOnly)
        #expect(item.format?.effectiveCodec == .vp9)
        #expect(item.format?.formatSelector == "302")
    }

    @Test func keepsAFormatItCanNotChooseExactlyInAllOptions() throws {
        let item = try video()
        let report = try importing("yt-dlp -f 'bv*[height<=720]+ba/b' \(link)", into: item)
        #expect(report.inAllOptions == ["-f 'bv*[height<=720]+ba/b'"])
        #expect(report.notes.count == 1)
        #expect(report.notes[0].contains("kept in All Options"))
        let extra = try #require(item.commandSpec?.extra.first)
        #expect(extra.flag == "--format")
        #expect(extra.value == "bv*[height<=720]+ba/b")
    }

    @Test func extractsAudio() throws {
        let item = try video()
        let report = try importing("yt-dlp -x --audio-format mp3 --audio-quality 0 \(link)", into: item)
        #expect(item.format?.kind == .audioOnly)
        #expect(item.format?.audioOutput == .mp3)
        #expect(report.isClean)

        let other = try importing("yt-dlp --audio-quality 5 -x --audio-format vorbis \(link)", into: item)
        #expect(item.format?.audioOutput == .original)
        #expect(other.inAllOptions == ["--audio-quality 5", "--audio-format vorbis"])
    }

    @Test func choosesSubtitlesTheWayYtDlpWould() throws {
        let item = try video()
        let options = try #require(item.options)

        // Own subtitles where a language has them, automatic captions otherwise.
        #expect(try importing("yt-dlp --write-subs --write-auto-subs --sub-langs en,fr --embed-subs \(link)", into: item).isClean)
        #expect(options.selectedSubtitleIDs == ["subs:en", "auto:fr"])
        // --write-subs keeps the files yt-dlp embedded.
        #expect(options.subtitleDelivery == .both)

        #expect(try importing("yt-dlp --sub-langs en --embed-subs \(link)", into: item).isClean)
        #expect(options.selectedSubtitleIDs == ["subs:en"])
        #expect(options.subtitleDelivery == .embed)

        #expect(try importing("yt-dlp --write-auto-subs --sub-langs en-orig --convert-subs srt \(link)", into: item).isClean)
        #expect(options.selectedSubtitleIDs == ["auto:en-orig"])
        #expect(options.subtitleDelivery == .files)
        #expect(options.convertSubtitlesToSRT)

        let missing = try importing("yt-dlp --write-subs --sub-langs de \(link)", into: item)
        #expect(options.selectedSubtitleIDs.isEmpty)
        #expect(missing.inAllOptions == ["--write-subs", "--sub-langs de"])
        #expect(missing.notes.contains { $0.contains("“de”") })
    }

    @Test func readsSubtitleFilesBeingDeletedAfterEmbedding() throws {
        let item = try video()
        let options = try #require(item.options)

        // no-keep-subs undoes the files --write-subs keeps, and Nab writes it itself.
        #expect(try importing("yt-dlp --write-subs --write-auto-subs --sub-langs en,fr --embed-subs --compat-options no-keep-subs \(link)", into: item).isClean)
        #expect(options.selectedSubtitleIDs == ["subs:en", "auto:fr"])
        #expect(options.subtitleDelivery == .embed)
        #expect(subtitleWords(of: item) == ["--write-subs", "--write-auto-subs", "--sub-langs", "en,fr", "--embed-subs", "--compat-options", "no-keep-subs"])

        // Another compat value that includes it stays as written.
        let alias = try importing("yt-dlp --write-subs --sub-langs en --embed-subs --compat-options youtube-dl \(link)", into: item)
        #expect(options.subtitleDelivery == .embed)
        #expect(alias.inAllOptions == ["--compat-options youtube-dl"])
        #expect(subtitleWords(of: item) == ["--write-subs", "--sub-langs", "en", "--embed-subs"])

        // With it on, --embed-subs alone downloads no subtitles, so nothing is chosen.
        let nothing = try importing("yt-dlp --sub-langs en --embed-subs --compat-options no-keep-subs \(link)", into: item)
        #expect(options.selectedSubtitleIDs.isEmpty)
        #expect(nothing.inAllOptions == ["--sub-langs en", "--embed-subs", "--compat-options no-keep-subs"])

        // Files that aren't embedded aren't deleted; the option stays as written.
        let files = try importing("yt-dlp --write-subs --sub-langs en --compat-options no-keep-subs \(link)", into: item)
        #expect(options.subtitleDelivery == .files)
        #expect(files.inAllOptions == ["--compat-options no-keep-subs"])
    }

    /// The subtitle options in the item's command, in order (All Options' come later).
    private func subtitleWords(of item: MediaItemViewModel) -> [String] {
        let subtitleFlags: Set = ["--write-subs", "--write-auto-subs", "--sub-langs", "--convert-subs", "--embed-subs", "--compat-options"]
        guard let spec = item.commandSpec else { return [] }
        // All Options' words and the link come last.
        let ownWords = spec.words(maskingSecrets: false).dropLast(spec.extra.count + 1)
        return ownWords.filter { $0.option.map(subtitleFlags.contains) == true }.flatMap(\.arguments)
    }

    @Test func readsBackEmbeddedSubtitlesOfBothKinds() throws {
        let original = try video()
        let options = try #require(original.options)
        options.selectedSubtitleIDs = ["subs:en", "auto:fr"]
        options.subtitleDelivery = .embed
        let spec = try #require(original.commandSpec)
        #expect(spec.arguments.contains("no-keep-subs"))

        let copy = try video()
        #expect(try importing(spec.displayString(maskingSecrets: false), into: copy).isClean)
        #expect(copy.commandSpec?.arguments == spec.arguments)
        #expect(copy.options?.subtitleDelivery == .embed)
    }

    @Test func setsEverydayExtrasOnlyWhenTheCommandAsksForThem() throws {
        let item = try video()
        let options = try #require(item.options)
        options.embedThumbnail = true
        options.embedMetadata = true
        options.sponsorBlock = .remove
        options.folder = URL(filePath: "/tmp/kept", directoryHint: .isDirectory)
        options.filenameStyle = .titleAndID

        #expect(try importing("yt-dlp \(link)", into: item).isClean)
        #expect(!options.embedChapters)
        #expect(!options.embedThumbnail)
        #expect(!options.embedMetadata)
        #expect(options.sponsorBlock == .off)
        // Every download has a folder and a file name, so the person's own are kept.
        #expect(options.folder.path == "/tmp/kept")
        #expect(options.filenameStyle == .titleAndID)

        let report = try importing("yt-dlp --embed-chapters --split-chapters --embed-thumbnail --sponsorblock-mark all -P Videos -o '%(id)s.%(ext)s' \(link)", into: item)
        #expect(options.embedChapters && options.splitChapters && options.embedThumbnail)
        #expect(options.sponsorBlock == .mark)
        #expect(options.folder.path == URL.homeDirectory.appending(path: "Videos").path)
        #expect(options.filenameStyle == .custom)
        #expect(options.customTemplate == "%(id)s.%(ext)s")
        #expect(report.notes == ["The folder “Videos” is read as one in your home folder."])
    }

    @Test func putsTheRestInAllOptionsAndHidesSecrets() throws {
        let item = try video()
        let report = try importing("yt-dlp --limit-rate 2M --no-mtime -u someone --password hunter2 -o 'thumbnail:%(id)s' \(link)", into: item)
        #expect(report.inAllOptions == ["--limit-rate 2M", "--no-mtime", "-u someone", "--password ••••••", "-o 'thumbnail:%(id)s'"])
        let shown = try #require(item.commandSpec?.displayString(maskingSecrets: true))
        #expect(!shown.contains("hunter2"))
        #expect(item.commandSpec?.arguments.contains("hunter2") == true)

        // A new command replaces everything an earlier one set.
        #expect(try importing("yt-dlp \(link)", into: item).isClean)
        #expect(item.advanced?.activeEntries.isEmpty == true)
    }

    @Test func reportsWhatItLeftOut() throws {
        let item = try video()
        let report = try importing("yt-dlp --exec 'say done' --no-such-option \(link) && open .", into: item)
        #expect(report.leftOut.map(\.words) == ["--exec 'say done'"])
        #expect(report.notUnderstood == ["--no-such-option"])
        #expect(report.notes.contains { $0.contains("“&”") })
        #expect(item.advanced?.activeEntries.isEmpty == true)
    }

    @Test func waitsForTheLinkToBeReadBeforeFillingIn() throws {
        let report = try Fixtures.report()
        let item = MediaItemViewModel(url: link)
        let command = try #require(PastedCommand.parse("yt-dlp -x --audio-format mp3 \(link)", options: groups.flatMap(\.options)))
        item.fill(from: command)
        #expect(item.pastedCommand != nil)
        #expect(item.importReport == nil)

        item.apply(report: report, catalog: FormatCatalog(report: report), optionGroups: groups)
        #expect(item.pastedCommand == nil)
        #expect(item.format?.audioOutput == .mp3)
        #expect(item.importReport?.isClean == true)
        item.dismissImportReport()
        #expect(item.importReport == nil)
    }

    /// Whatever Nab writes, Nab reads back to the same choices.
    @Test func readsBackTheCommandNabWrote() throws {
        let original = try video()
        let format = try #require(original.format)
        let options = try #require(original.options)
        format.container = .mp4
        format.tier = QualityTier(height: 2160)
        format.codec = .vp9
        format.audioOptionID = format.audioOptions.first { $0.stream.id == "251" }?.id
        options.selectedSubtitleIDs = ["subs:en"]
        options.subtitleDelivery = .files
        options.convertSubtitlesToSRT = true
        options.embedChapters = false
        options.splitChapters = true
        options.embedThumbnail = true
        options.sponsorBlock = .mark
        options.folder = URL(filePath: "/tmp/Nab Tests", directoryHint: .isDirectory)
        options.filenameStyle = .channelAndTitle
        let limitRate = try #require(groups.flatMap(\.options).first { $0.id == "--limit-rate" })
        original.advanced?.entry(for: limitRate)?.value = "2M"
        let spec = try #require(original.commandSpec)
        #expect(spec.container == .convert(.mp4))

        let copy = try video()
        let report = try importing(spec.displayString(maskingSecrets: false), into: copy)
        #expect(copy.commandSpec?.arguments == spec.arguments)
        #expect(report.inAllOptions == ["--limit-rate 2M"])
        #expect(report.notes.isEmpty && report.leftOut.isEmpty && report.notUnderstood.isEmpty)
        #expect(copy.format?.codec == .vp9)
        #expect(copy.options?.filenameStyle == .channelAndTitle)
    }

    // MARK: Playlists

    @Test func fillsInAPlaylist() throws {
        let item = readyItem(try Fixtures.realReport("youtube-playlist"))
        let playlist = try #require(item.playlist)
        let entries = playlist.entries
        let report = try importing("""
        yt-dlp -f ba/b -x --audio-format mp3 --audio-quality 0 -I 2 \
          -o '%(playlist_title,playlist_id)s/%(playlist_index)03d – %(title)s.%(ext)s' \(link)
        """, into: item)
        #expect(report.isClean)
        #expect(playlist.kind == .audioOnly)
        #expect(playlist.audioOutput == .mp3)
        #expect(playlist.selectedIDs == [entries[1].id])
        #expect(item.options?.filenameStyle == .title)
    }

    @Test func readsBackThePlaylistCommandNabWrote() throws {
        let original = readyItem(try Fixtures.realReport("youtube-playlist"))
        let playlist = try #require(original.playlist)
        playlist.maxHeight = 720
        playlist.container = .mkv
        playlist.toggle(playlist.entries[0])
        let spec = try #require(original.commandSpec)

        let copy = readyItem(try Fixtures.realReport("youtube-playlist"))
        #expect(try importing(spec.displayString(maskingSecrets: false), into: copy).isClean)
        #expect(copy.commandSpec?.arguments == spec.arguments)
        #expect(copy.playlist?.maxHeight == 720)
    }

    @Test func keepsWhatAPlaylistCanNotChooseInAllOptions() throws {
        let item = readyItem(try Fixtures.realReport("youtube-playlist"))
        let report = try importing("yt-dlp -f bv* -I -1 --embed-subs --sub-langs en -S res:900 \(link)", into: item)
        #expect(report.inAllOptions.contains("-f 'bv*'"))
        #expect(report.inAllOptions.contains("-I -1"))
        #expect(report.inAllOptions.contains("--embed-subs"))
        #expect(report.inAllOptions.contains("-S res:900"))
        #expect(item.playlist?.allSelected == true)
        #expect(item.playlist?.maxHeight == nil)
    }

    @Test(arguments: [
        ("1-3,7", [1, 2, 3, 7]),
        ("5", [5]),
        ("-1", nil),
        ("1:3", nil),
        ("4-2", nil),
        ("11", nil),
        ("", nil),
    ] as [(String, [Int]?)])
    func readsPlainPlaylistPositions(value: String, positions: [Int]?) {
        #expect(PastedCommandApplier.positions(value, count: 10) == positions)
    }
}

/// Pasting a command where a link goes.
@MainActor
struct CommandImportLibraryTests {
    private func makeLibrary() -> LibraryViewModel {
        let locations = ToolLocations(
            bundledYtDlp: nil,
            bundledFFmpeg: nil,
            downloads: URL(filePath: "/nab-import-tests/\(UUID().uuidString)/tools"),
            homebrewPrefixes: []
        )
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: locations, manifest: nil),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        return LibraryViewModel(toolbox: tools)
    }

    @Test func waitsForTheOptionListBeforeReadingACommand() {
        let library = makeLibrary()
        #expect(!library.addFromUser("yt-dlp -x https://example.com/v"))
        #expect(library.linkProblem == "yt-dlp's options are still loading. Paste the command again in a moment.")
        #expect(library.items.isEmpty)
    }

    @Test func addsEveryLinkInACommandInOrder() throws {
        let library = makeLibrary()
        library.optionBrowser.install(try Fixtures.realOptionGroups())

        #expect(!library.addFromUser("yt-dlp -x --audio-format mp3"))
        #expect(library.linkProblem == "That command has no web link in it. Add the link of the video or playlist to download.")

        #expect(library.addFromUser("yt-dlp -x https://example.com/a https://example.com/b"))
        #expect(library.linkProblem == nil)
        #expect(library.items.map(\.url) == ["https://example.com/a", "https://example.com/b"])
        #expect(library.selectedItem?.url == "https://example.com/a")
        #expect(library.items.allSatisfy { $0.pastedCommand?.settings.map(\.option.id) == ["--extract-audio"] })

        // A plain link still goes straight in.
        #expect(library.addFromUser("https://example.com/c"))
        #expect(library.items.first?.pastedCommand == nil)
    }
}
