import Foundation
import Testing
@testable import Nab

/// How one download's progress bar and status text follow yt-dlp's output.
@MainActor
struct DownloadProgressTests {
    private func event(_ line: String) throws -> DownloadEvent {
        try #require(DownloadEvent.parse(Substring(line)))
    }

    @Test func weighsVideoAndAudioByTheirSizes() throws {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [
            ExpectedStream(formatID: "401", bytes: 900, label: "video"),
            ExpectedStream(formatID: "258", bytes: 100, label: "audio"),
        ], isPlaylist: false)
        #expect(download.isRunning)
        #expect(download.stage == "Starting…")

        download.apply(try event("EZP downloading|450|900|NA|NA|NA|401|NA|NA"))
        #expect(download.fraction == 0.45)
        #expect(download.stage == "Downloading video…")

        // Once audio starts, the finished video counts in full.
        download.apply(try event("EZP downloading|50|100|NA|NA|NA|258|NA|NA"))
        #expect(download.fraction == 0.95)
        #expect(download.stage == "Downloading audio…")
    }

    @Test func spreadsPlaylistProgressAcrossItsVideos() throws {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [], isPlaylist: true)
        #expect(download.stage == "Starting playlist…")

        download.apply(try event("EZP downloading|50|100|NA|NA|NA|18|2|4"))
        #expect(download.fraction == 0.375)
        #expect(download.stage == "Downloading 2 of 4")
    }

    @Test func usesTheStreamsOwnProgressForAnUnexpectedStream() throws {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [ExpectedStream(formatID: "401", bytes: 900, label: "video")], isPlaylist: false)
        download.apply(try event("EZP downloading|25|100|NA|NA|NA|999|NA|NA"))
        #expect(download.fraction == 0.25)
        #expect(download.stage == "Downloading…")
    }

    @Test func showsWhatFFmpegIsDoingWithoutAPercentage() {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [], isPlaylist: false)
        download.apply(.postprocessing("Merger"))
        #expect(download.fraction == nil)
        #expect(download.stage == "Combining video and audio…")
        download.apply(.postprocessing("SomethingNew"))
        #expect(download.stage == "Finishing up…")
    }

    @Test func namesTheSavedFileOnce() {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [], isPlaylist: false)
        let file = URL(filePath: "/Users/me/Downloads/Sample Film.mp4")
        download.apply(.file(file))
        download.apply(.file(file))
        download.finish(.finished)

        #expect(download.files == [file])
        #expect(download.state == .finished)
        #expect(download.fraction == 1)
        #expect(download.stage == "Saved")
        #expect(download.detail == "Sample Film.mp4")
    }

    @Test func countsFilesFromAPlaylist() {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [], isPlaylist: true)
        download.apply(.file(URL(filePath: "/tmp/1.mp4")))
        download.apply(.file(URL(filePath: "/tmp/2.mp4")))
        download.finish(.finished)
        #expect(download.detail == "2 files")
    }

    @Test func explainsAStopAndAFailure() {
        let stopped = DownloadViewModel()
        stopped.begin(expectedStreams: [], isPlaylist: false)
        stopped.finish(.cancelled)
        #expect(stopped.stage == "Stopped")
        #expect(stopped.detail.contains("resume"))

        let failed = DownloadViewModel()
        failed.begin(expectedStreams: [], isPlaylist: false)
        let error = FriendlyError.explain(log: "ERROR: [youtube] abc123: Video unavailable")
        failed.finish(.failed(error))
        #expect(failed.state == .failed(error))
        #expect(failed.stage == "This video is unavailable")
        #expect(!failed.isRunning)
    }

    @Test func resetsOnlyWhenNotRunning() {
        let download = DownloadViewModel()
        download.begin(expectedStreams: [], isPlaylist: false)
        download.reset()
        #expect(download.isRunning)

        download.finish(.cancelled)
        download.reset()
        #expect(download.state == .idle)
        #expect(download.stage.isEmpty)
    }
}
