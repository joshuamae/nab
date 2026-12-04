import Foundation
import Testing
@testable import Nab

struct CommandTests {
    private let url = "https://www.youtube.com/watch?v=abc123"

    @Test func repackagesIntoTheChosenContainer() {
        var spec = CommandSpec(url: url)
        spec.formatSelector = "401+258"
        spec.container = .repackage(.mp4)
        #expect(spec.arguments == [
            "-f", "401+258", "--merge-output-format", "mp4", "--remux-video", "mp4", url,
        ])
    }

    @Test func convertsByMergingIntoMKVFirst() {
        // Recoding skips files already in the target extension, so merge losslessly first. The
        // encoder is spelled out: the built-in FFmpeg has no x264, and its MP4 default without
        // it is the old MPEG-4 Part 2 encoder.
        var spec = CommandSpec(url: url)
        spec.container = .convert(.mp4)
        spec.conversionHeight = 2160
        #expect(spec.arguments == [
            "--merge-output-format", "mkv", "--recode-video", "mp4",
            "--postprocessor-args", "VideoConvertor:-c:v h264_videotoolbox -b:v 40M -allow_sw 1 -c:a aac -b:a 192k",
            url,
        ])
    }

    @Test(arguments: [(2160, "40M"), (1440, "16M"), (1080, "8M"), (720, "5M"), (480, "2500k"), (360, "1500k")])
    func picksAConversionBitrateForTheHeight(height: Int, bitrate: String) {
        #expect(VideoConversion.bitrate(forHeight: height) == bitrate)
    }

    @Test func convertsToWebMWithVP9AndOpus() {
        #expect(VideoConversion.ffmpegArguments(for: .webm, height: 1080).hasPrefix("-c:v libvpx-vp9 -crf 32 -b:v 0"))
        #expect(VideoConversion.ffmpegArguments(for: .webm, height: 1080).contains("-c:a libopus"))
    }

    @Test func extractsAudio() {
        var spec = CommandSpec(url: url)
        spec.formatSelector = "251"
        spec.extractAudio = .mp3
        spec.container = .repackage(.mp4)
        #expect(spec.arguments == ["-f", "251", "-x", "--audio-format", "mp3", "--audio-quality", "0", url])

        spec.extractAudio = .original
        #expect(spec.arguments == ["-f", "251", "-x", url])
    }

    @Test func embedsHumanSubtitlesWithoutKeepingFiles() {
        var spec = CommandSpec(url: url)
        spec.subtitles = .init(languages: ["en"], includesAutomatic: false, includesManual: true, delivery: .embed, convertToSRT: false)
        #expect(spec.arguments == ["--sub-langs", "en", "--embed-subs", url])
    }

    @Test func writesAutomaticCaptionsAsFiles() {
        var spec = CommandSpec(url: url)
        spec.subtitles = .init(languages: ["en", "fr"], includesAutomatic: true, includesManual: true, delivery: .files, convertToSRT: true)
        #expect(spec.arguments == [
            "--write-subs", "--write-auto-subs", "--sub-langs", "en,fr", "--convert-subs", "srt", url,
        ])
    }

    @Test func embedsBothKindsAndDeletesTheirFiles() {
        var spec = CommandSpec(url: url)
        spec.subtitles = .init(languages: ["en", "fr"], includesAutomatic: true, includesManual: true, delivery: .embed, convertToSRT: false)
        // --write-subs alone would keep the files yt-dlp embedded.
        #expect(spec.arguments == [
            "--write-subs", "--write-auto-subs", "--sub-langs", "en,fr", "--embed-subs", "--compat-options", "no-keep-subs", url,
        ])

        spec.subtitles?.delivery = .both
        #expect(spec.arguments == ["--write-subs", "--write-auto-subs", "--sub-langs", "en,fr", "--embed-subs", url])

        // Automatic captions alone are deleted after embedding already.
        spec.subtitles = .init(languages: ["en"], includesAutomatic: true, includesManual: false, delivery: .embed, convertToSRT: false)
        #expect(spec.arguments == ["--write-auto-subs", "--sub-langs", "en", "--embed-subs", url])
    }

    @Test func asksForSubtitlesToEmbedWhenAllOptionsDeleteTheFiles() {
        var spec = CommandSpec(url: url)
        spec.subtitles = .init(languages: ["en"], includesAutomatic: false, includesManual: true, delivery: .embed, convertToSRT: false)
        spec.extra = [.init(flag: "--compat-options", value: "youtube-dl", isSecret: false)]
        // With no-keep-subs on, --embed-subs alone would download nothing to embed.
        #expect(spec.arguments == ["--write-subs", "--sub-langs", "en", "--embed-subs", "--compat-options", "youtube-dl", url])

        spec.extra = [.init(flag: "--compat-options", value: "filename", isSecret: false)]
        #expect(spec.arguments == ["--sub-langs", "en", "--embed-subs", "--compat-options", "filename", url])
    }

    @Test(arguments: [
        (["no-keep-subs"], true),
        (["filename, NO-KEEP-SUBS"], true),
        (["youtube-dl"], true),
        (["youtube-dlc"], true),
        (["all,-no-keep-subs"], false),
        (["no-keep-subs", "-all"], false),
        (["-youtube-dl", "no-keep-subs"], true),
        (["2021"], false),
        ([], false),
    ])
    func addsUpCompatOptionsTheWayYtDlpDoes(values: [String], turnsOn: Bool) {
        #expect(CommandSpec.turnsOnNoKeepSubs(values) == turnsOn)
    }

    @Test func putsAdvancedOptionsLastSoTheyWin() {
        var spec = CommandSpec(url: url)
        spec.formatSelector = "18"
        spec.outputFolder = "/Users/me/Downloads"
        spec.extra = [.init(flag: "--format", value: "best", isSecret: false), .init(flag: "--no-mtime", value: nil, isSecret: false)]
        #expect(spec.arguments == ["-f", "18", "-P", "/Users/me/Downloads", "--format", "best", "--no-mtime", url])
    }

    @Test func masksSecretsInTheVisibleCommand() {
        var spec = CommandSpec(url: url)
        spec.extra = [.init(flag: "--password", value: "hunter2", isSecret: true)]
        #expect(spec.arguments.contains("hunter2"))
        #expect(!spec.displayString().contains("hunter2"))
        #expect(spec.displayString().contains("--password '••••••'"))
    }

    @Test func keepsEachOptionWithItsValueForLayout() {
        var spec = CommandSpec(url: url)
        spec.formatSelector = "401+258"
        spec.embedMetadata = true
        spec.extra = [
            .init(flag: "--postprocessor-args", value: "-ss 10", isSecret: false),
            .init(flag: "--password", value: "hunter2", isSecret: true),
        ]
        let words = spec.words(maskingSecrets: true)
        #expect(words == [
            CommandWord(option: "-f", value: "401+258"),
            CommandWord(option: "--embed-metadata", value: nil),
            // A value that starts with a hyphen still belongs to its option.
            CommandWord(option: "--postprocessor-args", value: "-ss 10"),
            CommandWord(option: "--password", value: "••••••"),
            CommandWord(option: nil, value: url),
        ])
        #expect(spec.words(maskingSecrets: false).flatMap(\.arguments) == spec.arguments)
    }

    @Test func quotesForTheShell() {
        #expect(ShellQuoting.quote("401+258") == "401+258")
        #expect(ShellQuoting.quote("%(title)s.%(ext)s") == "'%(title)s.%(ext)s'")
        #expect(ShellQuoting.quote("it's") == "'it'\\''s'")
        #expect(ShellQuoting.quote("") == "''")
        #expect(ShellQuoting.quote("https://www.youtube.com/watch?v=abc&t=1") == "'https://www.youtube.com/watch?v=abc&t=1'")
    }

    @Test @MainActor func collapsesPlaylistSelectionsIntoRanges() throws {
        let json = """
        {"_type": "playlist", "id": "p", "title": "List", "entries": [
          {"id": "a", "title": "A"}, {"id": "b", "title": "B"}, {"id": "c", "title": "C"},
          {"id": "d", "title": "D"}, {"id": "e", "title": "E"}]}
        """
        let report = try Fixtures.report(json)
        #expect(report.kind == .playlist)
        let playlist = PlaylistChoicesViewModel(entries: report.entries)
        #expect(playlist.playlistItems == nil)
        playlist.selectedIDs = ["a", "b", "c", "e"]
        #expect(playlist.playlistItems == "1-3,5")
    }

    @Test @MainActor func acceptsOnlyWebLinks() {
        #expect(LibraryViewModel.normalizedLink("youtube.com/watch?v=x") == "https://youtube.com/watch?v=x")
        #expect(LibraryViewModel.normalizedLink("  https://vimeo.com/1 \n") == "https://vimeo.com/1")
        #expect(LibraryViewModel.normalizedLink("--exec rm") == nil)
        #expect(LibraryViewModel.normalizedLink("file:///etc/passwd") == nil)
        #expect(LibraryViewModel.normalizedLink("hello") == nil)
    }

    @Test func previewsFilenames() throws {
        let report = try Fixtures.report()
        #expect(FilenamePreview.render("%(title)s [%(id)s].%(ext)s", report: report, fileExtension: "mp4") == "Sample Film [abc123].mp4")
        #expect(FilenamePreview.render("%(upload_date>%Y-%m-%d)s – %(title)s.%(ext)s", report: report, fileExtension: "mkv") == "2014-11-10 – Sample Film.mkv")
        #expect(FilenamePreview.render("%(channel,uploader)s – %(title)s.%(ext)s", report: report, fileExtension: "mp4") == "Studio – Sample Film.mp4")
    }
}
