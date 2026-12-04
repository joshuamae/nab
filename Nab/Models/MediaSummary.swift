import Foundation

/// The header's text, formatted once when the report arrives rather than on every redraw.
struct MediaSummary: Equatable, Sendable {
    struct Badge: Hashable, Sendable {
        enum Tone: Sendable { case neutral, accent, live }
        let text: String
        let tone: Tone
    }

    let title: String
    let byline: String
    let badges: [Badge]
    let thumbnailURL: URL?

    init(report: MediaReport, catalog: FormatCatalog?) {
        title = report.title
        thumbnailURL = report.preferredThumbnailURL

        var parts: [String] = []
        if let creator = report.creator { parts.append(creator) }
        if report.kind == .playlist {
            let count = report.playlistCount ?? report.entries.count
            let isListOfPlaylists = !report.entries.isEmpty && report.entries.allSatisfy(\.isPlaylist)
            let noun = isListOfPlaylists ? (count == 1 ? "playlist" : "playlists") : (count == 1 ? "video" : "videos")
            parts.append("\(count) \(noun)")
        } else if let duration = Formatting.duration(report.duration) {
            parts.append(duration)
        }
        if let date = Formatting.uploadDate(report.uploadDate) { parts.append(date) }
        if let views = report.viewCount { parts.append("\(views.formatted(.number.notation(.compactName))) views") }
        byline = parts.joined(separator: " · ")

        var badges: [Badge] = []
        if let site = report.extractor { badges.append(Badge(text: Self.siteName(site), tone: .neutral)) }
        if report.isLive { badges.append(Badge(text: "LIVE", tone: .live)) }
        if report.kind == .playlist { badges.append(Badge(text: "Playlist", tone: .accent)) }
        if let catalog {
            if let best = catalog.tiers.first { badges.append(Badge(text: best.name, tone: .accent)) }
            if catalog.videoStreams.contains(where: { $0.range == .hdr }) { badges.append(Badge(text: "HDR", tone: .accent)) }
            if catalog.videoStreams.contains(where: \.isHighFrameRate) {
                let fps = catalog.videoStreams.filter(\.isHighFrameRate).map(\.fps).max() ?? 60
                badges.append(Badge(text: "\(fps) fps", tone: .neutral))
            }
            if catalog.audioTracks.count > 1 { badges.append(Badge(text: "\(catalog.audioTracks.count) audio languages", tone: .neutral)) }
        }
        if !report.chapters.isEmpty { badges.append(Badge(text: "\(report.chapters.count) chapters", tone: .neutral)) }
        if !report.subtitles.isEmpty { badges.append(Badge(text: "Subtitles", tone: .neutral)) }
        self.badges = badges
    }

    private static func siteName(_ extractor: String) -> String {
        let base = extractor.replacingOccurrences(of: "Tab", with: "")
        switch base.lowercased() {
        case let name where name.hasPrefix("youtube"): return "YouTube"
        case "vimeo": return "Vimeo"
        case "generic": return "Web Page"
        default: return base
        }
    }
}

/// Renders an output template for the preview, substituting the fields the report knows.
/// It's a preview, not yt-dlp's full template engine; yt-dlp produces the real name.
enum FilenamePreview {
    static func render(_ template: String, report: MediaReport, fileExtension: String) -> String {
        let fields: [String: String] = [
            "title": report.title,
            "id": report.id,
            "channel": report.channel ?? report.uploader ?? "Channel",
            "uploader": report.uploader ?? report.channel ?? "Uploader",
            "ext": fileExtension,
            "playlist_title": report.title,
            "playlist_id": report.id,
            "playlist_index": "001",
            "upload_date": Formatting.isoDate(report.uploadDate) ?? "Date",
        ]
        var result = ""
        var rest = Substring(template)
        while let start = rest.range(of: "%(") {
            result += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].range(of: ")") else { break }
            let expression = rest[start.upperBound..<end.lowerBound]
            // Fields can have alternatives ("channel,uploader") and formatting ("upload_date>%Y").
            let names = expression.split(separator: ">").first?.split(separator: ",") ?? []
            let value = names.lazy.compactMap { fields[String($0)] }.first ?? "…"
            result += value
            rest = rest[end.upperBound...]
            // Skip the conversion type, e.g. the "s" in "%(title)s" or "03d".
            rest = rest.drop(while: { $0.isNumber })
            if let first = rest.first, first.isLetter { rest = rest.dropFirst() }
        }
        result += rest
        return result.replacingOccurrences(of: "/", with: " ▸ ")
    }
}

extension Formatting {
    /// yt-dlp's `YYYYMMDD` as `YYYY-MM-DD`.
    static func isoDate(_ value: String?) -> String? {
        guard let value, value.count == 8 else { return nil }
        let chars = Array(value)
        return "\(String(chars[0..<4]))-\(String(chars[4..<6]))-\(String(chars[6..<8]))"
    }
}
