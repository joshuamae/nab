import Foundation
import Observation

/// A subtitle track the video offers.
struct SubtitleTrack: Identifiable, Hashable, Sendable {
    let language: String
    let name: String
    let isAutomatic: Bool
    let isOriginal: Bool

    var id: String { (isAutomatic ? "auto:" : "subs:") + language }

    static func tracks(from report: MediaReport) -> (manual: [SubtitleTrack], automatic: [SubtitleTrack]) {
        func name(_ code: String, _ files: [SubtitleFile]) -> String {
            files.lazy.compactMap(\.name).first ?? Locale.current.localizedString(forIdentifier: code) ?? code
        }
        let manual = report.subtitles
            .filter { $0.key != "live_chat" }
            .map { SubtitleTrack(language: $0.key, name: name($0.key, $0.value), isAutomatic: false, isOriginal: false) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let automatic = report.automaticCaptions
            .map { code, files in
                let trackName = name(code, files)
                return SubtitleTrack(
                    language: code,
                    name: trackName,
                    isAutomatic: true,
                    isOriginal: code.hasSuffix("-orig") || trackName.localizedCaseInsensitiveContains("original")
                )
            }
            .sorted {
                if $0.isOriginal != $1.isOriginal { return $0.isOriginal }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        return (manual, automatic)
    }
}

/// Everyday choices that don't depend on the chosen streams: subtitles, chapters, extras and
/// where the file goes.
@MainActor
@Observable
final class DownloadOptionsViewModel {
    let manualSubtitles: [SubtitleTrack]
    let automaticSubtitles: [SubtitleTrack]
    let hasChapters: Bool
    let chapterCount: Int
    let supportsSponsorBlock: Bool
    let isLive: Bool

    var selectedSubtitleIDs: Set<String> = []
    var subtitleDelivery: CommandSpec.SubtitleDelivery = .embed
    var convertSubtitlesToSRT = false
    var embedChapters = true
    var splitChapters = false
    var embedThumbnail = Preferences.embedThumbnail
    var embedMetadata = Preferences.embedMetadata
    var sponsorBlock: CommandSpec.SponsorBlock = .off
    var liveFromStart = false
    var folder: URL = Preferences.downloadFolder
    var filenameStyle: FilenameStyle = Preferences.filenameStyle
    var customTemplate: String = Preferences.customTemplate

    init(report: MediaReport) {
        let tracks = SubtitleTrack.tracks(from: report)
        manualSubtitles = tracks.manual
        automaticSubtitles = tracks.automatic
        hasChapters = !report.chapters.isEmpty
        chapterCount = report.chapters.count
        supportsSponsorBlock = report.extractor?.lowercased().hasPrefix("youtube") == true
        isLive = report.isLive
    }

    var hasSubtitles: Bool { !manualSubtitles.isEmpty || !automaticSubtitles.isEmpty }

    /// Selected tracks, in display order, for the chips under the subtitle section.
    var selectedSubtitles: [SubtitleTrack] {
        (manualSubtitles + automaticSubtitles).filter { selectedSubtitleIDs.contains($0.id) }
    }

    /// Automatic captions that aren't machine translations: the ones worth showing up front.
    var originalAutomaticSubtitles: [SubtitleTrack] {
        automaticSubtitles.filter(\.isOriginal)
    }

    var translatedAutomaticSubtitles: [SubtitleTrack] {
        automaticSubtitles.filter { !$0.isOriginal }
    }

    func toggle(_ track: SubtitleTrack) {
        if selectedSubtitleIDs.contains(track.id) {
            selectedSubtitleIDs.remove(track.id)
        } else {
            selectedSubtitleIDs.insert(track.id)
        }
    }

    func isSelected(_ track: SubtitleTrack) -> Bool {
        selectedSubtitleIDs.contains(track.id)
    }

    var subtitleSpec: CommandSpec.Subtitles? {
        let selected = selectedSubtitles
        guard !selected.isEmpty else { return nil }
        var languages: [String] = []
        for track in selected where !languages.contains(track.language) { languages.append(track.language) }
        return CommandSpec.Subtitles(
            languages: languages,
            includesAutomatic: selected.contains(where: \.isAutomatic),
            includesManual: selected.contains { !$0.isAutomatic },
            delivery: subtitleDelivery,
            convertToSRT: convertSubtitlesToSRT
        )
    }

    // MARK: Between launches

    /// The choices as Nab saves them between launches.
    var saved: SavedOptionChoices {
        SavedOptionChoices(
            subtitleIDs: selectedSubtitles.map(\.id),
            subtitleDelivery: subtitleDelivery,
            convertSubtitlesToSRT: convertSubtitlesToSRT,
            embedChapters: embedChapters,
            splitChapters: splitChapters,
            embedThumbnail: embedThumbnail,
            embedMetadata: embedMetadata,
            sponsorBlock: sponsorBlock,
            liveFromStart: liveFromStart,
            folder: folder.path,
            filenameStyle: filenameStyle,
            customTemplate: customTemplate
        )
    }

    /// Puts back choices saved at the last launch. Subtitles the video no longer offers are
    /// left out.
    func restore(_ saved: SavedOptionChoices) {
        let offered = Set((manualSubtitles + automaticSubtitles).map(\.id))
        selectedSubtitleIDs = Set(saved.subtitleIDs).intersection(offered)
        subtitleDelivery = saved.subtitleDelivery
        convertSubtitlesToSRT = saved.convertSubtitlesToSRT
        embedChapters = saved.embedChapters
        splitChapters = saved.splitChapters
        embedThumbnail = saved.embedThumbnail
        embedMetadata = saved.embedMetadata
        sponsorBlock = saved.sponsorBlock
        liveFromStart = saved.liveFromStart
        folder = URL(filePath: saved.folder, directoryHint: .isDirectory)
        filenameStyle = saved.filenameStyle
        customTemplate = saved.customTemplate
    }

    /// The `-o` template. A custom template is used as written; an empty one falls back to the
    /// title, since yt-dlp can't name a file from nothing.
    func outputTemplate(isPlaylist: Bool) -> String {
        let custom = customTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if filenameStyle == .custom, !custom.isEmpty { return custom }
        let style = filenameStyle == .custom ? FilenameStyle.title : filenameStyle
        return (isPlaylist ? style.playlistTemplate : style.template) ?? "%(title)s.%(ext)s"
    }
}
