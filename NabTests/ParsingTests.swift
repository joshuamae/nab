import Foundation
import Testing
@testable import Nab

struct HelpParserTests {
    private let help = """
    Usage: yt-dlp [OPTIONS] URL [URL...]

    Options:
      General Options:
        -h, --help                      Print this help text and exit
        -i, --ignore-errors             Ignore download and postprocessing errors.
                                        The download will be considered successful
                                        even if the postprocessing fails
        --no-abort-on-error             Continue with next video on download errors;
                                        e.g. to skip unavailable videos in a
                                        playlist (default)

      Subtitle Options:
        --sub-langs LANGS               Languages of the subtitles to download, e.g. --sub-
                                        langs "en.*,ja"
        --print-to-file [WHEN:]TEMPLATE FILE
                                        Append given template to the file
        -u, --username USERNAME         Login with this account ID
        -p, --password PASSWORD         Account password

      Preset Aliases:
        Predefined aliases for convenience and ease of use.

        -t mp3                          -f 'ba[acodec^=mp3]/ba/b' -x --audio-format
                                        mp3
    """

    @Test func readsGroupsAndOptions() {
        let groups = HelpParser.parse(help)
        #expect(groups.map(\.name) == ["General Options", "Subtitle Options"])
        #expect(groups[0].options.map(\.id) == ["--help", "--ignore-errors", "--no-abort-on-error"])
    }

    @Test func joinsWrappedDescriptionsAndMendsHyphenatedWords() throws {
        let groups = HelpParser.parse(help)
        let ignore = try #require(groups[0].options.first { $0.id == "--ignore-errors" })
        #expect(ignore.summary == "Ignore download and postprocessing errors. The download will be considered successful even if the postprocessing fails")
        let subLangs = try #require(groups[1].options.first { $0.id == "--sub-langs" })
        #expect(subLangs.summary.contains("--sub-langs \"en.*,ja\""))
        #expect(subLangs.metavar == "LANGS")
    }

    @Test func handlesSpecsTooLongForTheirColumn() throws {
        let groups = HelpParser.parse(help)
        let printToFile = try #require(groups[1].options.first { $0.id == "--print-to-file" })
        #expect(printToFile.metavar == "[WHEN:]TEMPLATE FILE")
        #expect(printToFile.summary == "Append given template to the file")
    }

    @Test func flagsDefaultsExitsAndSecrets() throws {
        let options = HelpParser.parse(help).flatMap(\.options)
        #expect(options.first { $0.id == "--help" }?.exitsWithoutDownloading == true)
        #expect(options.first { $0.id == "--no-abort-on-error" }?.isDefault == true)
        #expect(options.first { $0.id == "--password" }?.isSecret == true)
        #expect(options.first { $0.id == "--username" }?.isSecret == false)
        #expect(options.first { $0.id == "--username" }?.names == ["-u", "--username"])
    }
}

struct DownloadEventTests {
    @Test func parsesProgress() {
        let line = "EZP downloading|1048576|4194304|NA|524288.5|6|401|NA|NA"
        guard case .progress(let progress)? = DownloadEvent.parse(line[...]) else {
            Issue.record("Expected progress")
            return
        }
        #expect(progress.downloadedBytes == 1_048_576)
        #expect(progress.totalBytes == 4_194_304)
        #expect(progress.fraction == 0.25)
        #expect(progress.formatID == "401")
        #expect(progress.playlistIndex == nil)
    }

    @Test func fallsBackToEstimatedTotal() {
        guard case .progress(let progress)? = DownloadEvent.parse("EZP downloading|50|NA|200|NA|NA|18|2|5"[...]) else {
            Issue.record("Expected progress")
            return
        }
        #expect(progress.totalBytes == 200)
        #expect(progress.playlistIndex == 2)
        #expect(progress.playlistCount == 5)
    }

    @Test func parsesPostprocessingAndFiles() {
        #expect(DownloadEvent.parse("EZPP started|Merger"[...]) == .postprocessing("Merger"))
        #expect(DownloadEvent.parse("EZPP finished|Merger"[...]) == nil)
        #expect(DownloadEvent.parse("EZFILE /Users/me/Downloads/A b.mp4"[...]) == .file(URL(filePath: "/Users/me/Downloads/A b.mp4")))
        #expect(DownloadEvent.parse("[download] something else"[...]) == nil)
    }
}

struct FriendlyErrorTests {
    @Test(arguments: [
        ("ERROR: Unsupported URL: https://example.com", "This link isn't supported"),
        ("ERROR: [youtube] x: Sign in to confirm your age. This video may be inappropriate for some users.", "This video is age-restricted"),
        ("ERROR: [youtube] x: Sign in to confirm you’re not a bot", "The site asked for a sign-in"),
        ("ERROR: [youtube] x: Video unavailable", "This video is unavailable"),
        ("ERROR: unable to download video data: HTTP Error 403: Forbidden", "The site refused the download"),
        ("ERROR: [generic] Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>", "The site couldn't be reached"),
        ("WARNING: noise\nERROR: something new", "yt-dlp reported an error"),
    ])
    func explainsCommonFailures(log: String, title: String) {
        let error = FriendlyError.explain(log: log)
        #expect(error.title == title)
        #expect(!error.details.contains("WARNING"))
    }
}
