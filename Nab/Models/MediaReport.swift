import Foundation

/// yt-dlp's pre-download report for a link (`--dump-single-json --flat-playlist`),
/// reduced to the fields the app uses.
///
/// yt-dlp's JSON is loosely typed: numbers arrive as integers or floats, codecs can be
/// `null`, and `has_drm` can be `"maybe"`. Every field therefore decodes leniently, so one
/// odd value never fails the whole report.
struct MediaReport: Decodable, Sendable {
    enum Kind: Sendable, Equatable {
        case video
        case playlist
    }

    enum LiveStatus: String, Sendable {
        case notLive = "not_live"
        case isLive = "is_live"
        case isUpcoming = "is_upcoming"
        case wasLive = "was_live"
        case postLive = "post_live"
    }

    let id: String
    let title: String
    let kind: Kind
    let webpageURL: String?
    let extractor: String?
    let uploader: String?
    let channel: String?
    let duration: Double?
    let uploadDate: String?
    let liveStatus: LiveStatus?
    let thumbnail: String?
    let thumbnails: [Thumbnail]
    let formats: [MediaFormat]
    let subtitles: [String: [SubtitleFile]]
    let automaticCaptions: [String: [SubtitleFile]]
    let chapters: [Chapter]
    let entries: [PlaylistEntry]
    let playlistCount: Int?
    let viewCount: Int?

    var isLive: Bool { liveStatus == .isLive }
    var creator: String? { channel ?? uploader }

    private enum CodingKeys: String, CodingKey {
        case id, title, formats, subtitles, chapters, entries, thumbnail, thumbnails, duration, uploader, channel
        case type = "_type"
        case webpageURL = "webpage_url"
        case extractor = "extractor_key"
        case uploadDate = "upload_date"
        case liveStatus = "live_status"
        case automaticCaptions = "automatic_captions"
        case playlistCount = "playlist_count"
        case viewCount = "view_count"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(String.self, .id) ?? UUID().uuidString
        title = c.lossy(String.self, .title) ?? "Untitled"
        let type = c.lossy(String.self, .type) ?? "video"
        kind = (type == "playlist" || type == "multi_video") ? .playlist : .video
        webpageURL = c.lossy(String.self, .webpageURL)
        extractor = c.lossy(String.self, .extractor)
        uploader = c.lossy(String.self, .uploader)
        channel = c.lossy(String.self, .channel)
        duration = c.lossy(Double.self, .duration)
        uploadDate = c.lossy(String.self, .uploadDate)
        liveStatus = c.lossy(String.self, .liveStatus).flatMap(LiveStatus.init(rawValue:))
        thumbnail = c.lossy(String.self, .thumbnail)
        thumbnails = c.lossy([Thumbnail].self, .thumbnails) ?? []
        formats = c.lossy([MediaFormat].self, .formats) ?? []
        subtitles = c.lossy([String: [SubtitleFile]].self, .subtitles) ?? [:]
        automaticCaptions = c.lossy([String: [SubtitleFile]].self, .automaticCaptions) ?? [:]
        chapters = c.lossy([Chapter].self, .chapters) ?? []
        entries = c.lossy([PlaylistEntry].self, .entries) ?? []
        playlistCount = c.lossy(Double.self, .playlistCount).map { Int($0) }
        viewCount = c.lossy(Double.self, .viewCount).map { Int($0) }
    }

    /// A thumbnail around 640 pixels wide: sharp in the header, light on bandwidth.
    var preferredThumbnailURL: URL? {
        let sized = thumbnails.filter { ($0.width ?? 0) >= 480 && !$0.url.contains(".webp") }
            .sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        let candidate = sized.first?.url ?? thumbnail ?? thumbnails.last?.url
        return candidate.flatMap(URL.init(string:))
    }
}

/// One downloadable stream, as yt-dlp lists it in `formats`.
struct MediaFormat: Decodable, Sendable, Hashable, Identifiable {
    let id: String
    let ext: String?
    let vcodec: String?
    let acodec: String?
    let width: Int?
    let height: Int?
    let fps: Double?
    let dynamicRange: String?
    let tbr: Double?
    let vbr: Double?
    let abr: Double?
    let asr: Int?
    let audioChannels: Int?
    let filesize: Int64?
    let filesizeApprox: Int64?
    let transferProtocol: String?
    let formatNote: String?
    let language: String?
    let videoExt: String?
    let audioExt: String?
    let hasDRM: Bool

    private enum CodingKeys: String, CodingKey {
        case ext, vcodec, acodec, width, height, fps, tbr, vbr, abr, asr, filesize, language
        case id = "format_id"
        case dynamicRange = "dynamic_range"
        case audioChannels = "audio_channels"
        case filesizeApprox = "filesize_approx"
        case transferProtocol = "protocol"
        case formatNote = "format_note"
        case videoExt = "video_ext"
        case audioExt = "audio_ext"
        case hasDRM = "has_drm"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(String.self, .id) ?? UUID().uuidString
        ext = c.lossy(String.self, .ext)
        vcodec = c.lossy(String.self, .vcodec)
        acodec = c.lossy(String.self, .acodec)
        width = c.lossy(Double.self, .width).map { Int($0) }
        height = c.lossy(Double.self, .height).map { Int($0) }
        fps = c.lossy(Double.self, .fps)
        dynamicRange = c.lossy(String.self, .dynamicRange)
        tbr = c.lossy(Double.self, .tbr)
        vbr = c.lossy(Double.self, .vbr)
        abr = c.lossy(Double.self, .abr)
        asr = c.lossy(Double.self, .asr).map { Int($0) }
        audioChannels = c.lossy(Double.self, .audioChannels).map { Int($0) }
        filesize = c.lossy(Double.self, .filesize).map { Int64($0) }
        filesizeApprox = c.lossy(Double.self, .filesizeApprox).map { Int64($0) }
        transferProtocol = c.lossy(String.self, .transferProtocol)
        formatNote = c.lossy(String.self, .formatNote)
        language = c.lossy(String.self, .language)
        videoExt = c.lossy(String.self, .videoExt)
        audioExt = c.lossy(String.self, .audioExt)
        hasDRM = c.lossy(Bool.self, .hasDRM) ?? false
    }

    /// Whether the stream carries picture. Some sites omit `vcodec` but give dimensions.
    var hasVideo: Bool {
        if let vcodec { return vcodec != "none" }
        return width != nil || height != nil
    }

    /// Whether the stream carries sound. Some HLS audio omits `acodec`.
    var hasAudio: Bool {
        if let acodec { return acodec != "none" }
        if audioChannels != nil || asr != nil { return true }
        if let audioExt, audioExt != "none" { return videoExt == "none" || videoExt == nil }
        // A picture whose codecs aren't named at all, as on archive.org, is a whole file with
        // its sound. yt-dlp treats an unnamed codec the same way when it picks "best".
        return vcodec == nil && (width != nil || height != nil)
    }

    /// Storyboards and other image-only "formats" that are not media.
    var isMedia: Bool {
        guard ext != "mhtml", transferProtocol != "mhtml" else { return false }
        return hasVideo || hasAudio
    }

    /// Size from yt-dlp, or an estimate from bitrate and duration.
    func estimatedBytes(duration: Double?) -> Int64? {
        if let filesize { return filesize }
        if let filesizeApprox { return filesizeApprox }
        guard let tbr, let duration, tbr > 0 else { return nil }
        return Int64(tbr * 1000 / 8 * duration)
    }
}

struct Thumbnail: Decodable, Sendable, Hashable {
    let url: String
    let width: Int?
    let height: Int?

    private enum CodingKeys: String, CodingKey { case url, width, height }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = c.lossy(String.self, .url) ?? ""
        width = c.lossy(Double.self, .width).map { Int($0) }
        height = c.lossy(Double.self, .height).map { Int($0) }
    }
}

struct SubtitleFile: Decodable, Sendable, Hashable {
    let ext: String?
    let name: String?

    private enum CodingKeys: String, CodingKey { case ext, name }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ext = c.lossy(String.self, .ext)
        name = c.lossy(String.self, .name)
    }
}

struct Chapter: Decodable, Sendable, Hashable {
    let title: String
    let startTime: Double
    let endTime: Double

    private enum CodingKeys: String, CodingKey {
        case title
        case startTime = "start_time"
        case endTime = "end_time"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.lossy(String.self, .title) ?? ""
        startTime = c.lossy(Double.self, .startTime) ?? 0
        endTime = c.lossy(Double.self, .endTime) ?? 0
    }
}

/// A playlist entry from a flat (`--flat-playlist`) extraction: enough to list, not to pick formats.
struct PlaylistEntry: Decodable, Sendable, Hashable, Identifiable {
    let id: String
    let title: String
    let duration: Double?
    let uploader: String?
    /// Whether the entry is a playlist itself, as on a channel's Playlists tab. yt-dlp then
    /// downloads every video in it.
    let isPlaylist: Bool

    private enum CodingKeys: String, CodingKey {
        case id, title, duration, uploader, channel, url
        case extractorKey = "ie_key"
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(String.self, .id) ?? UUID().uuidString
        title = c.lossy(String.self, .title) ?? "Untitled"
        duration = c.lossy(Double.self, .duration)
        uploader = c.lossy(String.self, .channel) ?? c.lossy(String.self, .uploader)
        // YouTube hands nested playlists to its "tab" extractor; other sites name theirs.
        let extractor = c.lossy(String.self, .extractorKey) ?? ""
        let url = c.lossy(String.self, .url) ?? ""
        isPlaylist = extractor.hasSuffix("Tab")
            || extractor.localizedCaseInsensitiveContains("playlist")
            || url.contains("/playlist?")
    }
}

extension KeyedDecodingContainer {
    /// Decodes a value if present and of the expected type; returns `nil` instead of throwing.
    func lossy<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
