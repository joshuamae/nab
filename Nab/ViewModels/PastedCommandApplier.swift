import Foundation

/// Fills in one item's choices from a pasted yt-dlp command.
///
/// The command decides the download. An everyday option it doesn't mention is set the way
/// yt-dlp behaves without it (no embedded thumbnail, no SponsorBlock); only the folder, the
/// file name and the container keep the person's own settings, since every Nab download has
/// them. Whatever the everyday choices can't express exactly goes into All Options as
/// written, so yt-dlp still gets what the command asked for.
@MainActor
struct PastedCommandApplier {
    let format: FormatChoicesViewModel?
    let playlist: PlaylistChoicesViewModel?
    let options: DownloadOptionsViewModel
    let advanced: AdvancedOptionsViewModel?

    typealias Setting = PastedCommand.Setting

    /// The everyday options in a command. As in yt-dlp, a later spelling wins over an earlier
    /// one, so `--embed-chapters --no-embed-chapters` leaves chapters out.
    private struct Everyday {
        var format: Setting?
        var formatSort: Setting?
        var extractAudio = false
        var audioFormat: Setting?
        var audioQuality: Setting?
        var containers: [Setting] = []
        var postprocessorArgs: [Setting] = []
        var subtitles: [Setting] = []
        var writeSubs = false
        var writeAutoSubs = false
        var embedSubs = false
        var subLangs: String?
        var convertSubs: String?
        var chapters: [Setting] = []
        var embedChapters = false
        var splitChapters = false
        var live: [Setting] = []
        var liveFromStart = false
        var embedThumbnail = false
        var embedMetadata = false
        var sponsorBlock: [Setting] = []
        var playlistItems: Setting?
        var paths: [Setting] = []
        var outputs: [Setting] = []
        /// Also in `others`: only the subtitle choices can take one in.
        var compatOptions: [Setting] = []
        var others: [Setting] = []

        /// Whether yt-dlp deletes the subtitle files it embedded, even those --write-subs asked for.
        var deletesEmbeddedSubtitles: Bool {
            CommandSpec.turnsOnNoKeepSubs(compatOptions.compactMap(\.value))
        }

        init(_ settings: [Setting]) {
            for setting in settings {
                let id = setting.option.id
                switch id {
                case "--format": format = setting
                case "--format-sort": formatSort = setting
                case "--extract-audio": extractAudio = true
                case "--audio-format": audioFormat = setting
                case "--audio-quality": audioQuality = setting
                case "--merge-output-format", "--remux-video", "--recode-video": containers.append(setting)
                case "--postprocessor-args": postprocessorArgs.append(setting)
                case "--write-subs", "--no-write-subs":
                    writeSubs = id == "--write-subs"
                    subtitles.append(setting)
                case "--write-auto-subs", "--no-write-auto-subs":
                    writeAutoSubs = id == "--write-auto-subs"
                    subtitles.append(setting)
                case "--embed-subs", "--no-embed-subs":
                    embedSubs = id == "--embed-subs"
                    subtitles.append(setting)
                case "--sub-langs":
                    subLangs = setting.value
                    subtitles.append(setting)
                case "--convert-subs":
                    convertSubs = setting.value
                    subtitles.append(setting)
                case "--embed-chapters", "--no-embed-chapters":
                    embedChapters = id == "--embed-chapters"
                    chapters.append(setting)
                case "--split-chapters", "--no-split-chapters":
                    splitChapters = id == "--split-chapters"
                    chapters.append(setting)
                case "--live-from-start", "--no-live-from-start":
                    liveFromStart = id == "--live-from-start"
                    live.append(setting)
                case "--embed-thumbnail", "--no-embed-thumbnail": embedThumbnail = id == "--embed-thumbnail"
                case "--embed-metadata", "--no-embed-metadata": embedMetadata = id == "--embed-metadata"
                case "--sponsorblock-mark", "--sponsorblock-remove", "--no-sponsorblock": sponsorBlock.append(setting)
                case "--playlist-items": playlistItems = setting
                case "--paths": paths.append(setting)
                case "--output": outputs.append(setting)
                case "--compat-options":
                    compatOptions.append(setting)
                    others.append(setting)
                default: others.append(setting)
                }
            }
        }
    }

    func apply(_ command: PastedCommand) -> ImportReport {
        var report = ImportReport(origin: command.origin, leftOut: command.leftOut, notUnderstood: command.notUnderstood)
        if let stoppedAt = command.stoppedAt {
            report.notes.append("Only the yt-dlp command was read. What came after “\(stoppedAt)” is for the shell, so it was left out.")
        }
        let everyday = Everyday(command.settings)
        var keep = everyday.others

        advanced?.resetAll()
        options.embedThumbnail = everyday.embedThumbnail
        options.embedMetadata = everyday.embedMetadata
        applySponsorBlock(everyday.sponsorBlock, keep: &keep)
        applySaving(everyday, keep: &keep, report: &report)

        if let playlist {
            applyPlaylist(everyday, to: playlist, keep: &keep, report: &report)
            // Nab sets these for single videos only.
            keep += everyday.subtitles + everyday.chapters + everyday.live
        } else if let format {
            applyFormat(everyday, to: format, keep: &keep, report: &report)
            applySubtitles(everyday, kind: format.kind, keep: &keep, report: &report)
            if options.hasChapters {
                options.embedChapters = everyday.embedChapters
                options.splitChapters = everyday.splitChapters
            } else {
                keep += everyday.chapters
            }
            if options.isLive {
                options.liveFromStart = everyday.liveFromStart
            } else {
                keep += everyday.live
            }
            if let items = everyday.playlistItems { keep.append(items) }
        }

        // Listed in the command's order, so the note reads like the command.
        func position(_ setting: Setting) -> Int { command.settings.firstIndex(of: setting) ?? command.settings.count }
        let ordered = keep.enumerated().sorted { (position($0.element), $0.offset) < (position($1.element), $1.offset) }
        for (_, setting) in ordered {
            setInAllOptions(setting, report: &report)
        }
        return report
    }

    // MARK: Everyday choices

    private func applySponsorBlock(_ settings: [Setting], keep: inout [Setting]) {
        options.sponsorBlock = .off
        guard options.supportsSponsorBlock else {
            keep += settings
            return
        }
        for setting in settings {
            switch (setting.option.id, setting.value) {
            case ("--no-sponsorblock", _): options.sponsorBlock = .off
            case ("--sponsorblock-mark", "all"): options.sponsorBlock = .mark
            case ("--sponsorblock-remove", "sponsor,selfpromo,interaction"): options.sponsorBlock = .remove
            default: keep.append(setting)
            }
        }
    }

    /// `-P` and `-o` set the folder and the file name. With a type prefix other than
    /// `home:`, such as `-o "thumbnail:%(title)s.%(ext)s"`, they only make sense as written.
    private func applySaving(_ everyday: Everyday, keep: inout [Setting], report: inout ImportReport) {
        for setting in everyday.paths {
            guard let path = Self.withoutHomePrefix(setting.value) else {
                keep.append(setting)
                continue
            }
            let expanded = (path as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                options.folder = URL(filePath: expanded, directoryHint: .isDirectory)
            } else {
                // Terminal starts in the home folder, so that's where a relative folder was meant.
                options.folder = URL.homeDirectory.appending(path: expanded, directoryHint: .isDirectory)
                report.notes.append("The folder “\(path)” is read as one in your home folder.")
            }
        }
        for setting in everyday.outputs {
            guard let template = Self.withoutHomePrefix(setting.value) else {
                keep.append(setting)
                continue
            }
            let isPlaylist = playlist != nil
            if let style = FilenameStyle.allCases.first(where: { (isPlaylist ? $0.playlistTemplate : $0.template) == template }) {
                options.filenameStyle = style
            } else {
                options.filenameStyle = .custom
                options.customTemplate = template
            }
        }
    }

    private static let outputTypes: Set<String> = [
        "home", "temp", "subtitle", "thumbnail", "description", "annotation", "infojson", "link",
        "chapter", "pl_thumbnail", "pl_description", "pl_infojson", "pl_video", "video",
    ]

    /// The value without a `home:` prefix, or `nil` when it's for another type of file.
    private static func withoutHomePrefix(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard let colon = value.firstIndex(of: ":"), outputTypes.contains(String(value[..<colon])) else {
            return value
        }
        return value.hasPrefix("home:") ? String(value.dropFirst("home:".count)) : nil
    }

    /// The container named by `--recode-video`, then `--remux-video`, then
    /// `--merge-output-format`, when every one of them names a single container Nab offers.
    private func container(from settings: [Setting]) -> Container? {
        func named(_ setting: Setting) -> Container? { setting.value.flatMap { Container(rawValue: $0.lowercased()) } }
        guard !settings.isEmpty, settings.allSatisfy({ named($0) != nil }) else { return nil }
        let final = settings.last { $0.option.id == "--recode-video" }
            ?? settings.last { $0.option.id == "--remux-video" }
            ?? settings.last
        return final.flatMap(named)
    }

    /// The `--postprocessor-args` Nab writes itself for a conversion, which it writes again.
    private static func isNabConversion(_ value: String?) -> Bool {
        guard let value, value.hasPrefix("VideoConvertor:") else { return false }
        let arguments = String(value.dropFirst("VideoConvertor:".count))
        let heights: [Int?] = [nil] + QualityTier.standardHeights.map { Optional($0) }
        return Container.allCases.contains { container in
            heights.contains { VideoConversion.ffmpegArguments(for: container, height: $0) == arguments }
        }
    }

    private func audioOutput(_ everyday: Everyday, keep: inout [Setting]) -> AudioOutput {
        var output = AudioOutput.original
        if let setting = everyday.audioFormat {
            if let value = setting.value?.lowercased(), value == "best" {
                output = .original
            } else if let value = setting.value?.lowercased(), let named = AudioOutput(rawValue: value), named != .original {
                output = named
            } else {
                keep.append(setting)
            }
        }
        // Nab writes --audio-quality 0 with every conversion; any other quality is kept as written.
        if let quality = everyday.audioQuality, !(quality.value == "0" && output != .original) {
            keep.append(quality)
        }
        return output
    }

    private func applyFormat(_ everyday: Everyday, to format: FormatChoicesViewModel, keep: inout [Setting], report: inout ImportReport) {
        // The container comes first, because Automatic codecs depend on it.
        if !everyday.containers.isEmpty {
            if let container = container(from: everyday.containers) {
                format.container = container
            } else {
                keep += everyday.containers
            }
        }
        keep += everyday.postprocessorArgs.filter { !Self.isNabConversion($0.value) }

        if everyday.extractAudio {
            format.kind = .audioOnly
            format.audioOutput = audioOutput(everyday, keep: &keep)
        } else {
            // yt-dlp ignores these without -x.
            keep += [everyday.audioFormat, everyday.audioQuality].compactMap { $0 }
        }

        if let setting = everyday.format, let value = setting.value, !selectStreams(value, in: format, extractAudio: everyday.extractAudio) {
            keep.append(setting)
            report.notes.append("The command's format, \(setting.displayString), is kept in All Options, so yt-dlp picks the streams exactly as written, whatever is chosen here.")
        }
        if let sort = everyday.formatSort {
            keep.append(sort)
        }
    }

    /// Chooses the exact streams a selector such as `137+140` names. Returns whether the
    /// choices now produce that same selector.
    private func selectStreams(_ selector: String, in format: FormatChoicesViewModel, extractAudio: Bool) -> Bool {
        let ids = selector.split(separator: "+").map(String.init)
        guard (1...2).contains(ids.count) else { return false }
        let catalog = format.catalog
        let videos = ids.compactMap { id in catalog.videoStreams.first { $0.id == id } }
        let audios = ids.compactMap { id in catalog.audioStreams.first { $0.id == id } }
        guard videos.count + audios.count == ids.count, videos.count <= 1, audios.count <= 1 else { return false }

        if let video = videos.first {
            if extractAudio {
                format.kind = .audioOnly
            } else {
                format.kind = audios.isEmpty && !video.includesAudio ? .videoOnly : .videoAndAudio
            }
            // Automatic first, so moving to the new quality can't trip over an earlier codec.
            format.codec = nil
            format.tier = video.tier
            format.highFrameRate = video.isHighFrameRate
            format.range = video.range
            if format.automaticCodec != video.codec { format.codec = video.codec }
        } else {
            format.kind = .audioOnly
        }
        if let audio = audios.first {
            format.audioLanguage = audio.language
            let option = AudioOption(stream: audio).id
            format.audioOptionID = format.automaticAudio?.id == option ? nil : option
        }
        return format.formatSelector == selector
    }

    private func applySubtitles(_ everyday: Everyday, kind: DownloadKind, keep: inout [Setting], report: inout ImportReport) {
        options.selectedSubtitleIDs = []
        options.subtitleDelivery = .embed
        options.convertSubtitlesToSRT = false
        guard !everyday.subtitles.isEmpty else { return }

        func keepAsWritten(_ note: String?) {
            keep += everyday.subtitles
            if let note { report.notes.append(note) }
        }
        // With no-keep-subs on, --embed-subs alone downloads no subtitles to embed.
        let embedAsks = everyday.embedSubs && !everyday.deletesEmbeddedSubtitles
        guard kind != .audioOnly, everyday.writeSubs || everyday.writeAutoSubs || embedAsks else {
            return keepAsWritten(nil)
        }
        guard let languages = everyday.subLangs?.split(separator: ",").map(String.init), !languages.isEmpty else {
            return keepAsWritten("The subtitle options are kept in All Options as written, because they don't name the languages.")
        }
        guard everyday.convertSubs == nil || everyday.convertSubs == "srt" else {
            return keepAsWritten("The subtitle options are kept in All Options as written, because Nab only converts subtitles to SRT.")
        }

        // yt-dlp takes a language's own subtitles when it was asked for them (--embed-subs
        // alone asks for them too), and automatic captions otherwise.
        let wantsManual = everyday.writeSubs || !everyday.writeAutoSubs
        var ids: Set<String> = []
        for language in languages {
            let manual = options.manualSubtitles.first { $0.language == language }
            let automatic = options.automaticSubtitles.first { $0.language == language }
            if let manual, wantsManual {
                ids.insert(manual.id)
            } else if let automatic, everyday.writeAutoSubs {
                ids.insert(automatic.id)
            } else {
                return keepAsWritten("The subtitle options are kept in All Options as written, because “\(language)” isn't one of this video's subtitle tracks.")
            }
        }
        options.selectedSubtitleIDs = ids
        // With --write-subs, yt-dlp keeps the files it embedded, unless no-keep-subs is on.
        let keepsEmbeddedFiles = everyday.writeSubs && !everyday.deletesEmbeddedSubtitles
        options.subtitleDelivery = everyday.embedSubs ? (keepsEmbeddedFiles ? .both : .embed) : .files
        options.convertSubtitlesToSRT = everyday.convertSubs == "srt"
        // Nab writes no-keep-subs itself when the subtitles are only embedded. Other compat
        // values stay in All Options as written.
        if options.subtitleDelivery == .embed {
            keep.removeAll { setting in
                setting.option.id == "--compat-options"
                    && setting.value?.trimmingCharacters(in: .whitespaces).lowercased() == CommandSpec.noKeepSubs
            }
        }
    }

    private func applyPlaylist(_ everyday: Everyday, to playlist: PlaylistChoicesViewModel, keep: inout [Setting], report: inout ImportReport) {
        if !everyday.containers.isEmpty {
            if let container = container(from: everyday.containers) {
                playlist.container = container
            } else {
                keep += everyday.containers
            }
        }
        keep += everyday.postprocessorArgs

        let selector = everyday.format?.value
        let matches: Bool
        if everyday.extractAudio {
            playlist.kind = .audioOnly
            playlist.audioOutput = audioOutput(everyday, keep: &keep)
            matches = selector == nil || selector == "ba/b"
        } else {
            keep += [everyday.audioFormat, everyday.audioQuality].compactMap { $0 }
            // The playlist choices offer video with audio, or audio alone.
            playlist.kind = selector == "ba/b" ? .audioOnly : .videoAndAudio
            matches = selector == nil || selector == playlist.formatSelector
        }
        if !matches, let setting = everyday.format {
            keep.append(setting)
            report.notes.append("The command's format, \(setting.displayString), is kept in All Options, so yt-dlp picks each video's streams exactly as written.")
        }

        // Nab writes the quality limit as part of a sort order; read Nab's own back.
        playlist.maxHeight = nil
        if let sort = everyday.formatSort {
            let resolution = sort.value?.split(separator: ",").first { $0.hasPrefix("res:") }
            if let resolution, let height = Int(resolution.dropFirst(4)), PlaylistChoicesViewModel.ceilings.contains(height) {
                playlist.maxHeight = height
            }
            if playlist.formatSort != sort.value {
                playlist.maxHeight = nil
                keep.append(sort)
            }
        }

        if let items = everyday.playlistItems {
            if let positions = Self.positions(items.value, count: playlist.entries.count) {
                playlist.selectedIDs = Set(positions.map { playlist.entries[$0 - 1].id })
            } else {
                playlist.selectAll()
                keep.append(items)
            }
        } else {
            playlist.selectAll()
        }
    }

    /// Positions from a plain `-I` value such as `1-3,7`. Anything fancier (negative indexes,
    /// steps, positions past the end) returns `nil` and is kept as written.
    static func positions(_ value: String?, count: Int) -> [Int]? {
        guard let value, !value.isEmpty, count > 0 else { return nil }
        var positions: [Int] = []
        for part in value.split(separator: ",") {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            switch bounds.count {
            case 1:
                guard let index = bounds[0], (1...count).contains(index) else { return nil }
                positions.append(index)
            case 2:
                guard let start = bounds[0], let end = bounds[1], 1 <= start, start <= end, end <= count else { return nil }
                positions += Array(start...end)
            default:
                return nil
            }
        }
        return positions
    }

    // MARK: All Options

    private func setInAllOptions(_ setting: Setting, report: inout ImportReport) {
        guard let advanced, let entry = advanced.entry(for: setting.option) else {
            report.leftOut.append(PastedCommand.LeftOut(
                words: setting.displayString,
                reason: "All Options wasn't ready. Paste the command again in a moment."
            ))
            return
        }
        let shown = setting.option.isSecret ? "\(setting.spelling) ••••••" : setting.displayString
        if setting.option.takesValue {
            if entry.isActive, !report.notes.contains(where: { $0.hasPrefix(setting.spelling + " ") }) {
                report.notes.append("\(setting.spelling) appears more than once. All Options holds one value for each option, so the last one is used.")
            }
            entry.value = setting.value ?? ""
        } else {
            entry.isOn = true
        }
        report.inAllOptions.append(shown)
    }
}
