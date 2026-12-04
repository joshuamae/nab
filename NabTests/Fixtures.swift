import Foundation
@testable import Nab

/// A trimmed report modelled on yt-dlp's real output for a 4K60 YouTube video: DASH video in
/// three codecs, separate audio (including DRC variants and an unnamed IAMF stream), a muxed
/// 360p stream and storyboards that aren't media.
enum Fixtures {
    static let videoReportJSON = """
    {
      "_type": "video", "id": "abc123", "title": "Sample Film", "channel": "Studio",
      "duration": 600, "upload_date": "20141110", "extractor_key": "Youtube",
      "webpage_url": "https://www.youtube.com/watch?v=abc123", "live_status": "not_live",
      "chapters": [{"title": "Intro", "start_time": 0, "end_time": 60}, {"title": "Main", "start_time": 60, "end_time": 600}],
      "subtitles": {"en": [{"ext": "vtt", "name": "English"}]},
      "automatic_captions": {"en-orig": [{"ext": "vtt", "name": "English (Original)"}], "fr": [{"ext": "vtt", "name": "French"}]},
      "formats": [
        {"format_id": "sb0", "ext": "mhtml", "vcodec": "none", "acodec": "none", "width": 320, "height": 180, "protocol": "mhtml"},
        {"format_id": "139-drc", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.5", "abr": 48.7, "audio_channels": 2, "filesize": 3800000, "protocol": "https", "format_note": "low, DRC"},
        {"format_id": "140", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "abr": 129.4, "audio_channels": 2, "filesize": 10000000, "protocol": "https", "format_note": "medium"},
        {"format_id": "251", "ext": "webm", "vcodec": "none", "acodec": "opus", "abr": 128.6, "audio_channels": 2, "filesize": 9900000, "protocol": "https", "format_note": "medium"},
        {"format_id": "258", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "abr": 387.8, "audio_channels": 6, "filesize": 30000000, "protocol": "https", "format_note": "high"},
        {"format_id": "773", "ext": "m4a", "vcodec": null, "acodec": null, "tbr": 336.6, "audio_channels": 6, "protocol": "https", "video_ext": "m4a", "audio_ext": "none"},
        {"format_id": "18", "ext": "mp4", "vcodec": "avc1.42001E", "acodec": "mp4a.40.2", "width": 640, "height": 360, "fps": 30, "tbr": 359.6, "filesize_approx": 28000000, "protocol": "https"},
        {"format_id": "136", "ext": "mp4", "vcodec": "avc1.4D401F", "acodec": "none", "width": 1280, "height": 720, "fps": 30, "vbr": 1100, "filesize": 87000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "298", "ext": "mp4", "vcodec": "avc1.4D4020", "acodec": "none", "width": 1280, "height": 720, "fps": 60, "vbr": 1897, "filesize": 150000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "302", "ext": "webm", "vcodec": "vp9", "acodec": "none", "width": 1280, "height": 720, "fps": 60, "vbr": 1420, "filesize": 112000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "299", "ext": "mp4", "vcodec": "avc1.64002A", "acodec": "none", "width": 1920, "height": 1080, "fps": 60, "vbr": 3247, "filesize": 257000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "312", "ext": "mp4", "vcodec": "avc1.64002A", "acodec": "none", "width": 1920, "height": 1080, "fps": 60.0, "vbr": 7417, "protocol": "m3u8_native", "dynamic_range": "SDR"},
        {"format_id": "303", "ext": "webm", "vcodec": "vp9", "acodec": "none", "width": 1920, "height": 1080, "fps": 60, "vbr": 2127, "filesize": 168000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "399", "ext": "mp4", "vcodec": "av01.0.09M.08", "acodec": "none", "width": 1920, "height": 1080, "fps": 60, "vbr": 1568, "filesize": 124000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "315", "ext": "webm", "vcodec": "vp9", "acodec": "none", "width": 3840, "height": 2160, "fps": 60, "vbr": 17174, "filesize": 1362000000, "protocol": "https", "dynamic_range": "SDR"},
        {"format_id": "337", "ext": "webm", "vcodec": "vp09.02.51.10", "acodec": "none", "width": 3840, "height": 2160, "fps": 60, "vbr": 24000, "filesize": 1800000000, "protocol": "https", "dynamic_range": "HDR10"},
        {"format_id": "401", "ext": "mp4", "vcodec": "av01.0.13M.08", "acodec": "none", "width": 3840, "height": 2160, "fps": 60, "vbr": 8981, "filesize": 712000000, "protocol": "https", "dynamic_range": "SDR"}
      ]
    }
    """

    /// A site that only serves muxed progressive files, like many smaller sites.
    static let muxedOnlyReportJSON = """
    {
      "_type": "video", "id": "m1", "title": "Muxed", "duration": 100, "extractor_key": "Generic",
      "formats": [
        {"format_id": "sd", "ext": "mp4", "vcodec": "avc1.4d401e", "acodec": "mp4a.40.2", "width": 640, "height": 360, "tbr": 800, "protocol": "https"},
        {"format_id": "hd", "ext": "mp4", "vcodec": "avc1.64001f", "acodec": "mp4a.40.2", "width": 1280, "height": 720, "tbr": 2500, "protocol": "https"}
      ]
    }
    """

    static func report(_ json: String = videoReportJSON) throws -> MediaReport {
        try JSONDecoder().decode(MediaReport.self, from: Data(json.utf8))
    }

    /// A real report from `NabTests/Reports`, as yt-dlp gave it for a real link and
    /// `scripts/collect-reports.sh` trimmed it. The script's list says what each one is for.
    static func realReport(_ name: String) throws -> MediaReport {
        guard let url = Bundle(for: BundleMarker.self).url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "NabTests/Reports/\(name).json"])
        }
        return try JSONDecoder().decode(MediaReport.self, from: Data(contentsOf: url))
    }

    /// The options of the yt-dlp the app bundles, from its `--help` as the app reads it.
    /// `scripts/collect-reports.sh yt-dlp-help` saves it again.
    static func realOptionGroups() throws -> [YtDlpOptionGroup] {
        guard let url = Bundle(for: BundleMarker.self).url(forResource: "yt-dlp-help", withExtension: "txt") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "NabTests/Reports/yt-dlp-help.txt"])
        }
        return HelpParser.parse(try String(contentsOf: url, encoding: .utf8))
    }

    private final class BundleMarker {}

    static func catalog(_ json: String = videoReportJSON) throws -> FormatCatalog {
        FormatCatalog(report: try report(json))
    }
}
