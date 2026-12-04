import Foundation
import Testing
@testable import Nab

/// Subtitles, extras and file names for a single video.
@MainActor
struct DownloadOptionsTests {
    private func makeOptions(_ json: String = Fixtures.videoReportJSON) throws -> DownloadOptionsViewModel {
        DownloadOptionsViewModel(report: try Fixtures.report(json))
    }

    @Test func separatesOriginalCaptionsFromTranslations() throws {
        let options = try makeOptions()
        #expect(options.hasSubtitles)
        #expect(options.manualSubtitles.map(\.language) == ["en"])
        #expect(options.originalAutomaticSubtitles.map(\.language) == ["en-orig"])
        #expect(options.translatedAutomaticSubtitles.map(\.language) == ["fr"])
    }

    @Test func leavesOutLiveChatReplays() throws {
        let options = try makeOptions("""
        {"_type": "video", "id": "s", "title": "Stream", "extractor_key": "Youtube",
         "subtitles": {"live_chat": [{"ext": "json"}], "de": [{"ext": "vtt", "name": "German"}]}}
        """)
        #expect(options.manualSubtitles.map(\.language) == ["de"])
    }

    @Test func buildsTheSubtitleRequestFromTheSelection() throws {
        let options = try makeOptions()
        #expect(options.subtitleSpec == nil)

        let english = try #require(options.manualSubtitles.first)
        let original = try #require(options.originalAutomaticSubtitles.first)
        options.toggle(english)
        options.toggle(original)
        #expect(options.isSelected(english))

        let spec = try #require(options.subtitleSpec)
        #expect(spec.languages == ["en", "en-orig"])
        #expect(spec.includesManual)
        #expect(spec.includesAutomatic)

        options.toggle(english)
        #expect(!options.isSelected(english))
        #expect(options.subtitleSpec?.includesManual == false)
    }

    @Test func offersSponsorBlockOnlyForYouTube() throws {
        #expect(try makeOptions().supportsSponsorBlock)
        #expect(try !makeOptions(Fixtures.muxedOnlyReportJSON).supportsSponsorBlock)
    }

    @Test func countsChapters() throws {
        let options = try makeOptions()
        #expect(options.hasChapters)
        #expect(options.chapterCount == 2)
        #expect(try !makeOptions(Fixtures.muxedOnlyReportJSON).hasChapters)
    }

    @Test func putsPlaylistsInANumberedFolder() throws {
        let options = try makeOptions()
        options.filenameStyle = .titleAndID
        #expect(options.outputTemplate(isPlaylist: false) == "%(title)s [%(id)s].%(ext)s")
        #expect(options.outputTemplate(isPlaylist: true) == "%(playlist_title,playlist_id)s/%(playlist_index)03d – %(title)s [%(id)s].%(ext)s")
    }

    @Test func usesACustomTemplateAsWritten() throws {
        let options = try makeOptions()
        options.filenameStyle = .custom
        options.customTemplate = "%(id)s.%(ext)s"
        #expect(options.outputTemplate(isPlaylist: false) == "%(id)s.%(ext)s")
        #expect(options.outputTemplate(isPlaylist: true) == "%(id)s.%(ext)s")
    }

    @Test func fallsBackToTheTitleWhenTheCustomTemplateIsEmpty() throws {
        let options = try makeOptions()
        options.filenameStyle = .custom
        options.customTemplate = "  "
        #expect(options.outputTemplate(isPlaylist: false) == "%(title)s.%(ext)s")
        #expect(options.outputTemplate(isPlaylist: true) == FilenameStyle.title.playlistTemplate)
    }
}

/// Choices for a whole playlist, where quality is a ceiling rather than an exact stream.
@MainActor
struct PlaylistChoicesTests {
    private func makePlaylist() throws -> PlaylistChoicesViewModel {
        let report = try Fixtures.report("""
        {"_type": "playlist", "id": "p", "title": "List", "entries": [
          {"id": "a", "title": "A"}, {"id": "b", "title": "B"}, {"id": "c", "title": "C"}]}
        """)
        let playlist = PlaylistChoicesViewModel(entries: report.entries)
        playlist.container = .mp4
        playlist.maxHeight = 1080
        return playlist
    }

    @Test func picksTheBestStreamsForEachVideo() throws {
        let playlist = try makePlaylist()
        #expect(playlist.formatSelector == "bv*+ba/b")
        playlist.kind = .videoOnly
        #expect(playlist.formatSelector == "bv*")
        playlist.kind = .audioOnly
        #expect(playlist.formatSelector == "ba/b")
    }

    @Test func sortsTowardTheCeilingAndCodecsTheContainerHolds() throws {
        let playlist = try makePlaylist()
        #expect(playlist.formatSort == "res:1080,vcodec:h264,acodec:aac")
        playlist.container = .webm
        #expect(playlist.formatSort == "res:1080,vcodec:vp9,acodec:opus")
        playlist.container = .mkv
        playlist.maxHeight = nil
        #expect(playlist.formatSort == nil)
        playlist.maxHeight = 720
        playlist.kind = .audioOnly
        #expect(playlist.formatSort == nil)
    }

    @Test func selectsEveryVideoAtFirst() throws {
        let playlist = try makePlaylist()
        #expect(playlist.allSelected)
        #expect(playlist.playlistItems == nil)

        playlist.selectNone()
        #expect(playlist.selectedIDs.isEmpty)
        playlist.toggle(playlist.entries[2])
        #expect(playlist.playlistItems == "3")
        playlist.selectAll()
        #expect(playlist.playlistItems == nil)
    }

    @Test func summarisesTheSelection() throws {
        let playlist = try makePlaylist()
        #expect(playlist.summary == "3 videos · up to 1080p · MP4")
        playlist.selectNone()
        playlist.toggle(playlist.entries[0])
        playlist.kind = .audioOnly
        playlist.audioOutput = .mp3
        #expect(playlist.summary == "1 video · audio MP3")
    }

    @Test func namesQualityCeilings() {
        #expect(PlaylistChoicesViewModel.ceilingName(nil) == "Best available")
        #expect(PlaylistChoicesViewModel.ceilingName(2160) == "Up to 4K")
        #expect(PlaylistChoicesViewModel.ceilingName(720) == "Up to 720p")
    }
}
