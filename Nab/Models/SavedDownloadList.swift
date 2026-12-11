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
    var download: SavedDownload
}

/// The person's choices for one link: the everyday ones and All Options.
struct SavedChoices: Codable, Equatable, Sendable {
    /// For a single video.
    var video: SavedVideoChoices?
    /// For a playlist.
    var playlist: SavedPlaylistChoices?
    var options: SavedOptionChoices
    /// What was set in All Options, except passwords, which would otherwise sit in a plain file.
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
        case id, link, title, thumbnailURL, statusLine, readingError, choices, download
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
        download = try container.decode(SavedDownload.self, forKey: .download)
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
