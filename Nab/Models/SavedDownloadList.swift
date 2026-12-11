import Foundation

/// The download list as Nab keeps it between launches (`DownloadListStore`): each link, the
/// choices made for it and what became of its download.
///
/// `version` says how the rest is laid out. A change that files already saved can't be read
/// as raises `currentVersion`, and `DownloadListStore.decode` then reads the older layout (or
/// drops it) by its number.
struct SavedDownloadList: Equatable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    /// Newest first, as the sidebar lists them.
    var items: [SavedItem] = []
    var selectedItemID: UUID?

    /// The same list without the files that are no longer where they were saved, so "Show in
    /// Finder" is only offered for files that are still there.
    func keepingFiles(where exists: (String) -> Bool) -> SavedDownloadList {
        var list = self
        for index in list.items.indices {
            list.items[index].download.files.removeAll { !exists($0) }
        }
        return list
    }
}

/// One link in the saved list.
struct SavedItem: Equatable, Sendable {
    let id: UUID
    let link: String
    /// What the sidebar shows until the link is read again.
    var title: String?
    var thumbnailURL: URL?
    var statusLine: String?
    /// Why reading the link failed, when it did. It's shown again as it was, and Try Again
    /// reads the link again.
    var readingError: FriendlyError?
    /// `nil` when the link was never read, so nothing was chosen yet.
    var choices: SavedChoices?
    /// A pasted command, or the config file's options, waiting for the link to be read.
    var pendingCommand: SavedCommand?
    var download: SavedDownload
}

/// The person's choices for one link: the everyday ones and All Options.
struct SavedChoices: Codable, Equatable, Sendable {
    /// For a single video.
    var video: SavedVideoChoices?
    /// For a playlist.
    var playlist: SavedPlaylistChoices?
    var options: SavedOptionChoices
    /// What was set in All Options, except what can hold a sign-in, which would otherwise sit
    /// in a plain file (`YtDlpOption.isKeptBetweenLaunches`).
    var allOptions: [SavedOption]
}

/// `FormatChoicesViewModel`'s choices. They're checked against the formats the video offers
/// when it's read again, like any other change.
struct SavedVideoChoices: Codable, Equatable, Sendable {
    var kind: DownloadKind
    /// The quality's height, such as 1080.
    var quality: Int?
    var highFrameRate: Bool
    var range: DynamicRange
    /// `nil` means Automatic.
    var codec: VideoCodec?
    var audioLanguage: String?
    /// `nil` means Automatic.
    var audioOptionID: String?
    var container: Container
    var audioOutput: AudioOutput
}

/// `PlaylistChoicesViewModel`'s choices.
struct SavedPlaylistChoices: Codable, Equatable, Sendable {
    /// The included entries, in the playlist's order. `nil` when every entry was included, so
    /// entries added to the playlist since are included too.
    var selectedIDs: [String]?
    var kind: DownloadKind
    var maxHeight: Int?
    var container: Container
    var audioOutput: AudioOutput
}

/// `DownloadOptionsViewModel`'s choices.
struct SavedOptionChoices: Codable, Equatable, Sendable {
    var subtitleIDs: [String]
    var subtitleDelivery: CommandSpec.SubtitleDelivery
    var convertSubtitlesToSRT: Bool
    var embedChapters: Bool
    var splitChapters: Bool
    var embedThumbnail: Bool
    var embedMetadata: Bool
    var sponsorBlock: CommandSpec.SponsorBlock
    var liveFromStart: Bool
    /// The download folder's path.
    var folder: String
    var filenameStyle: FilenameStyle
    var customTemplate: String
}

/// One option set in All Options.
struct SavedOption: Codable, Equatable, Sendable {
    /// The long spelling, as `YtDlpOption.id`.
    var flag: String
    /// The option's value; `nil` for an on/off flag that is on.
    var value: String?
}

/// A command waiting for its link to be read: pasted, or the config file's options for a new
/// link. Its options are matched to the option list again when the link is read. What can hold
/// a sign-in is left out, and the note above the choices says so.
struct SavedCommand: Codable, Equatable, Sendable {
    enum Origin: String, Codable, Sendable {
        case pasted, configFile, configFileAndPasted
    }

    struct Setting: Codable, Equatable, Sendable {
        /// The long spelling, as `YtDlpOption.id`.
        var flag: String
        /// The option as written, such as `-f`.
        var spelling: String
        var value: String?
    }

    struct LeftOut: Codable, Equatable, Sendable {
        var words: String
        var reason: String
    }

    var origin: Origin
    var settings: [Setting]
    var leftOut: [LeftOut]
    var notUnderstood: [String]
    var stoppedAt: String?
}

/// What became of a download.
struct SavedDownload: Codable, Equatable, Sendable {
    enum State: Codable, Equatable, Sendable {
        case notStarted
        case waiting
        case downloading
        case finished
        case failed(error: FriendlyError)
        case stopped
    }

    var state: State
    /// Paths of the files it saved.
    var files: [String] = []
}

// MARK: Reading and writing

extension SavedDownloadList: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, items, selectedItemID
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        // An item that can't be read is left out, rather than the whole list.
        items = try container.decode([Lossy<SavedItem>].self, forKey: .items).compactMap(\.value)
        selectedItemID = try container.decodeIfPresent(UUID.self, forKey: .selectedItemID)
    }
}

extension SavedItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, link, title, thumbnailURL, statusLine, readingError, choices, pendingCommand, download
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        link = try container.decode(String.self, forKey: .link)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        thumbnailURL = try? container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        statusLine = try container.decodeIfPresent(String.self, forKey: .statusLine)
        readingError = try? container.decodeIfPresent(FriendlyError.self, forKey: .readingError)
        // Choices that can't be read are dropped; the link and its download are kept.
        choices = try? container.decodeIfPresent(SavedChoices.self, forKey: .choices)
        pendingCommand = try? container.decodeIfPresent(SavedCommand.self, forKey: .pendingCommand)
        download = try container.decode(SavedDownload.self, forKey: .download)
    }
}

extension SavedCommand {
    /// What a sign-in left out of the saved command says in the note above the choices.
    static let signInReason = "Not kept when Nab quit, since it can hold a sign-in. Set it again in All Options."

    /// A command as Nab keeps it, without what can hold a sign-in.
    init(keeping command: PastedCommand) {
        origin = switch command.origin {
        case .pasted: .pasted
        case .configFile: .configFile
        case .configFileAndPasted: .configFileAndPasted
        }
        var settings: [Setting] = []
        var leftOut = command.leftOut.map { LeftOut(words: $0.words, reason: $0.reason) }
        for setting in command.settings {
            if setting.option.isKeptBetweenLaunches {
                settings.append(Setting(flag: setting.option.id, spelling: setting.spelling, value: setting.value.map(setting.option.keptValue)))
            } else {
                leftOut.append(LeftOut(words: "\(setting.spelling) ••••••", reason: Self.signInReason))
            }
        }
        self.settings = settings
        self.leftOut = leftOut
        notUnderstood = command.notUnderstood
        stoppedAt = command.stoppedAt
    }

    /// The command read against the options this yt-dlp has. An option it no longer has is
    /// listed as not understood.
    func command(options: [YtDlpOption]) -> PastedCommand {
        let optionsByID = Dictionary(options.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var command = PastedCommand()
        command.origin = switch origin {
        case .pasted: .pasted
        case .configFile: .configFile
        case .configFileAndPasted: .configFileAndPasted
        }
        command.leftOut = leftOut.map { PastedCommand.LeftOut(words: $0.words, reason: $0.reason) }
        command.notUnderstood = notUnderstood
        command.stoppedAt = stoppedAt
        for setting in settings {
            if let option = optionsByID[setting.flag] {
                command.settings.append(PastedCommand.Setting(option: option, spelling: setting.spelling, value: setting.value))
            } else {
                command.notUnderstood.append(([setting.spelling] + [setting.value].compactMap { $0 }).joined(separator: " "))
            }
        }
        return command
    }
}

/// Decodes a value, or `nil` instead of failing the whole array it's in.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension DownloadKind: Codable {}
extension DynamicRange: Codable {}
extension VideoCodec: Codable {}
extension Container: Codable {}
extension AudioOutput: Codable {}
extension FilenameStyle: Codable {}
extension CommandSpec.SubtitleDelivery: Codable {}
extension CommandSpec.SponsorBlock: Codable {}
