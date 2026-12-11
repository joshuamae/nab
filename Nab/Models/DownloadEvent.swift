import Foundation

/// A progress report parsed from the app's `--progress-template` line.
struct DownloadProgress: Equatable, Sendable {
    var status: String
    var downloadedBytes: Int64?
    var totalBytes: Int64?
    var bytesPerSecond: Double?
    var secondsRemaining: Double?
    var formatID: String?
    var playlistIndex: Int?
    var playlistCount: Int?

    var fraction: Double? {
        guard let downloadedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }
}

enum DownloadEvent: Equatable, Sendable {
    case progress(DownloadProgress)
    /// A post-processing step began, e.g. "Merger" or "VideoConvertor".
    case postprocessing(String)
    /// A finished file was moved into place.
    case file(URL)

    /// Parses one line of yt-dlp's standard output; returns `nil` for anything else.
    static func parse(_ line: Substring) -> DownloadEvent? {
        if line.hasPrefix(AppPlumbing.progressMarker + " ") {
            let fields = line.dropFirst(AppPlumbing.progressMarker.count + 1)
                .split(separator: "|", omittingEmptySubsequences: false)
                .map { $0 == "NA" || $0 == "None" ? nil : String($0) }
            guard fields.count >= 9 else { return nil }
            func number(_ index: Int) -> Double? { fields[index].flatMap(Double.init) }
            return .progress(DownloadProgress(
                status: fields[0] ?? "downloading",
                downloadedBytes: number(1).map { Int64($0) },
                totalBytes: (number(2) ?? number(3)).map { Int64($0) },
                bytesPerSecond: number(4),
                secondsRemaining: number(5),
                formatID: fields[6],
                playlistIndex: number(7).map { Int($0) },
                playlistCount: number(8).map { Int($0) }
            ))
        }
        if line.hasPrefix(AppPlumbing.postprocessMarker + " ") {
            let fields = line.dropFirst(AppPlumbing.postprocessMarker.count + 1).split(separator: "|")
            guard fields.count == 2, fields[0] == "started" else { return nil }
            return .postprocessing(String(fields[1]))
        }
        if line.hasPrefix(AppPlumbing.fileMarker + " ") {
            let path = line.dropFirst(AppPlumbing.fileMarker.count + 1)
            return .file(URL(filePath: String(path)))
        }
        return nil
    }

    /// Plain-language name for a yt-dlp post-processor.
    static func describe(postprocessor name: String) -> String {
        switch name {
        case "Merger": "Combining video and audio…"
        case "VideoConvertor": "Converting video… this can take a while"
        case "VideoRemuxer": "Repackaging…"
        case "ExtractAudio": "Extracting audio…"
        case "EmbedSubtitle": "Adding subtitles…"
        case "EmbedThumbnail": "Adding cover art…"
        case "Metadata": "Writing metadata…"
        case "FFmpegSplitChapters", "SplitChapters": "Splitting chapters…"
        case "SponsorBlock", "ModifyChapters": "Processing SponsorBlock segments…"
        case "SubtitlesConvertor": "Converting subtitles…"
        default: "Finishing up…"
        }
    }
}

/// yt-dlp exited with an error.
struct YtDlpFailure: Error, Sendable {
    let status: Int32
    let log: String
}

/// An error explained in plain language, with a suggested fix and yt-dlp's own words for
/// anyone who wants them.
struct FriendlyError: Equatable, Sendable, Codable {
    /// What fixes the error, so the failure view can offer it as a button.
    enum Fix: Equatable, Sendable, Codable {
        /// A newer yt-dlp.
        case updateYtDlp
        /// Downloading Deno: YouTube was read without the JavaScript runtime it needs.
        case getJavaScriptRuntime
        /// Choosing a copy of FFmpeg, when there's none at all.
        case chooseFFmpeg
    }

    let title: String
    let message: String
    let suggestion: String?
    let details: String
    var fix: Fix?
    /// Whether yt-dlp itself may be at fault (the site changed, or the error isn't one Nab
    /// knows), so a different copy of yt-dlp might do better.
    var mayComeFromYtDlp = false

    /// Whether a newer yt-dlp is the likely fix. The failure view then offers to update it.
    var suggestsUpdate: Bool { fix == .updateYtDlp }

    /// Explains an error. `lacksJavaScriptRuntime` says the link needed a JavaScript runtime
    /// and yt-dlp had none: then an error that could come from that is explained as that, with
    /// downloading Deno as the fix, instead of a suggestion that wouldn't help.
    static func explain(_ error: any Error, lacksJavaScriptRuntime: Bool) -> FriendlyError {
        let explained = explain(error)
        guard lacksJavaScriptRuntime, explained.mayComeFromYtDlp else { return explained }
        return .missingJavaScriptRuntime(details: explained.details)
    }

    /// YouTube needs Deno, and Nab hasn't been able to download it.
    static func missingJavaScriptRuntime(details: String) -> FriendlyError {
        FriendlyError(
            title: "YouTube needs one more download",
            message: "Nab reads YouTube videos with the help of Deno, a small download that hasn't finished yet.",
            suggestion: "Download it, then try again.",
            details: details,
            fix: .getJavaScriptRuntime
        )
    }

    static func explain(_ error: any Error) -> FriendlyError {
        if let failure = error as? YtDlpFailure { return explain(log: failure.log) }
        if error is DecodingError {
            return FriendlyError(
                title: "The video report couldn't be read",
                message: "yt-dlp answered, but not in the form the app expected.",
                suggestion: "Update yt-dlp, then try again.",
                details: String(describing: error),
                fix: .updateYtDlp,
                mayComeFromYtDlp: true
            )
        }
        return FriendlyError(
            title: "Something went wrong",
            message: error.localizedDescription,
            suggestion: nil,
            details: String(describing: error)
        )
    }

    static func explain(log: String) -> FriendlyError {
        let errorLines = log.split(separator: "\n").filter { $0.hasPrefix("ERROR:") }
        let details = (errorLines.isEmpty ? log : errorLines.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let text = details.lowercased()

        func make(_ title: String, _ message: String, _ suggestion: String?, suggestsUpdate: Bool = false, mayComeFromYtDlp: Bool = false) -> FriendlyError {
            FriendlyError(
                title: title, message: message, suggestion: suggestion, details: details,
                fix: suggestsUpdate ? .updateYtDlp : nil,
                mayComeFromYtDlp: suggestsUpdate || mayComeFromYtDlp
            )
        }

        switch true {
        case text.contains("unsupported url"):
            return make("This link isn't supported",
                        "yt-dlp doesn't know how to read videos from this page.",
                        "Check that the link opens a video page, not a search or home page.")
        case text.contains("is not a valid url"), text.contains("no such file"):
            return make("That doesn't look like a link",
                        "The text isn't a web address yt-dlp can open.",
                        "Copy the link from your browser's address bar and paste it again.")
        case text.contains("private video"):
            return make("This video is private",
                        "Only accounts the owner has invited can watch it.",
                        "If your account has access, add cookies from your browser in All Options (--cookies-from-browser).")
        case text.contains("confirm your age"), text.contains("age-restricted"), text.contains("inappropriate for some users"):
            return make("This video is age-restricted",
                        "The site requires a signed-in account to show it.",
                        "Add cookies from a browser where you're signed in, using --cookies-from-browser in All Options.")
        case text.contains("not a bot"), text.contains("sign in to confirm"):
            return make("The site asked for a sign-in",
                        "The site wants proof that a person, not a program, is asking.",
                        "Add cookies from a browser where you're signed in, using --cookies-from-browser in All Options.")
        case text.contains("video unavailable"), text.contains("this video is unavailable"), text.contains("has been removed"):
            return make("This video is unavailable",
                        "It may have been removed, made private, or blocked in your region.",
                        nil)
        case text.contains("not available in your country"), text.contains("geo restrict"), text.contains("geo-restrict"):
            return make("This video is blocked in your region",
                        "The site only offers it in some countries.",
                        "Options under Geo-restriction in All Options may help where allowed.")
        case text.contains("requested format is not available"):
            return make("That format isn't available any more",
                        "The site stopped offering the exact stream that was chosen.",
                        "Read the video again to get its current formats.",
                        mayComeFromYtDlp: true)
        case text.contains("ffmpeg") && (text.contains("not found") || text.contains("not installed")):
            return FriendlyError(
                title: "FFmpeg is missing",
                message: "FFmpeg is needed to combine video and audio and to convert files, and this copy of Nab doesn't have it.",
                suggestion: "Choose a copy of FFmpeg, or install Nab again.",
                details: details,
                fix: .chooseFFmpeg
            )
        case text.contains("http error 403"), text.contains("forbidden"):
            return make("The site refused the download",
                        "This often happens when the site changes how it serves video.",
                        "Update yt-dlp, then try again.",
                        suggestsUpdate: true)
        case text.contains("http error 429"), text.contains("too many requests"):
            return make("The site is limiting requests",
                        "Too many requests were made in a short time.",
                        "Wait a few minutes, then try again.")
        case text.contains("unable to download webpage"), text.contains("urlopen error"),
             text.contains("timed out"), text.contains("name or service not known"),
             text.contains("nodename nor servname"):
            return make("The site couldn't be reached",
                        "The connection failed before the video could be read.",
                        "Check your internet connection, then try again.")
        case text.contains("unable to extract"), text.contains("on the latest version"),
             text.contains("signature extraction failed"), text.contains("nsig extraction failed"):
            return make("The site may have changed",
                        "yt-dlp couldn't make sense of the page. Sites change often, and yt-dlp is updated to keep up.",
                        "Update yt-dlp, then try again.",
                        suggestsUpdate: true)
        case text.contains("drm"):
            return make("This video is protected by DRM",
                        "The site encrypts it so it can only be played in its own player.",
                        "It can't be downloaded.")
        case text.contains("no space left"):
            return make("The disk is full",
                        "There isn't enough free space to save the file.",
                        "Free up space or choose a different folder.")
        default:
            return make("yt-dlp reported an error",
                        details.isEmpty ? "yt-dlp stopped without saying why." : "yt-dlp stopped before finishing.",
                        "Show the details below for yt-dlp's exact message.",
                        mayComeFromYtDlp: true)
        }
    }
}
