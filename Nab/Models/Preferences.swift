import Foundation

/// Filename patterns offered in plain language, each backed by a yt-dlp output template.
enum FilenameStyle: String, CaseIterable, Identifiable, Sendable {
    case title, titleAndID, channelAndTitle, dateAndTitle, custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .title: "Title"
        case .titleAndID: "Title [ID]"
        case .channelAndTitle: "Channel – Title"
        case .dateAndTitle: "Date – Title"
        case .custom: "Custom…"
        }
    }

    var template: String? {
        switch self {
        case .title: "%(title)s.%(ext)s"
        case .titleAndID: "%(title)s [%(id)s].%(ext)s"
        case .channelAndTitle: "%(channel,uploader)s – %(title)s.%(ext)s"
        case .dateAndTitle: "%(upload_date>%Y-%m-%d)s – %(title)s.%(ext)s"
        case .custom: nil
        }
    }

    /// Playlists go into a folder named after the playlist, numbered in order.
    var playlistTemplate: String? {
        template.map { "%(playlist_title,playlist_id)s/%(playlist_index)03d – " + $0 }
    }
}

/// Keys and defaults for settings people can change in Settings.
enum Preferences {
    static let downloadFolderKey = "downloadFolder"
    static let filenameStyleKey = "filenameStyle"
    static let customTemplateKey = "customTemplate"
    static let defaultContainerKey = "defaultContainer"
    static let embedMetadataKey = "embedMetadata"
    static let embedThumbnailKey = "embedThumbnail"
    static let downloadLimitKey = "downloadLimit"

    /// How many downloads run at once; the rest wait their turn.
    static let downloadLimitChoices = [1, 2, 3, 4, 6]
    static let defaultDownloadLimit = 3

    static func downloadLimit(in store: SettingsStore) -> Int {
        max(1, store.object(forKey: downloadLimitKey) as? Int ?? defaultDownloadLimit)
    }

    static var defaultDownloadFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Downloads")
    }

    static var downloadFolder: URL {
        UserDefaults.standard.string(forKey: downloadFolderKey).map { URL(filePath: $0) } ?? defaultDownloadFolder
    }

    static var filenameStyle: FilenameStyle {
        UserDefaults.standard.string(forKey: filenameStyleKey).flatMap(FilenameStyle.init(rawValue:)) ?? .title
    }

    static var customTemplate: String {
        UserDefaults.standard.string(forKey: customTemplateKey) ?? "%(title)s.%(ext)s"
    }

    static var defaultContainer: Container {
        UserDefaults.standard.string(forKey: defaultContainerKey).flatMap(Container.init(rawValue:)) ?? .mp4
    }

    static var embedMetadata: Bool {
        UserDefaults.standard.object(forKey: embedMetadataKey) as? Bool ?? true
    }

    static var embedThumbnail: Bool {
        UserDefaults.standard.object(forKey: embedThumbnailKey) as? Bool ?? true
    }
}

enum Formatting {
    static func bytes(_ value: Int64?) -> String? {
        value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    }

    /// A video's length the way players show it: "5:00", "1:02:05".
    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = total % 3600 / 60, remainder = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%d:%02d", minutes, remainder)
    }

    static func remaining(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : (seconds >= 60 ? [.minute, .second] : [.second])
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds).map { "\($0) left" }
    }

    static func speed(_ bytesPerSecond: Double?) -> String? {
        guard let bytesPerSecond, bytesPerSecond > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    /// yt-dlp's `YYYYMMDD` as a localized date.
    static func uploadDate(_ value: String?) -> String? {
        guard let value, value.count == 8 else { return nil }
        let parser = DateFormatter()
        parser.dateFormat = "yyyyMMdd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: value) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
