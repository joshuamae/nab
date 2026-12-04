import Foundation

/// The person's own yt-dlp config file, such as `~/.config/yt-dlp/config`.
///
/// Nab always runs yt-dlp with `--ignore-config`, so a config file can't change a download
/// without showing up in Nab. People who want its options can turn on "Use for new links" in
/// Settings ▸ Tools: each new link then starts with them, read the way a pasted command is, so
/// they appear in the choices and All Options.
struct YtDlpConfigFile: Equatable, Sendable {
    let url: URL
    let contents: String

    /// The config files yt-dlp reads for a person, in the order it looks (`yt_dlp/options.py`).
    /// yt-dlp uses the first that exists.
    static func candidates(home: URL, environment: [String: String]) -> [URL] {
        let configHome = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
            ?? home.appending(path: ".config")
        return [
            configHome.appending(path: "yt-dlp.conf"),
            configHome.appending(path: "yt-dlp/config"),
            configHome.appending(path: "yt-dlp/config.txt"),
            home.appending(path: "yt-dlp.conf"),
            home.appending(path: "yt-dlp.conf.txt"),
            home.appending(path: ".yt-dlp/config"),
            home.appending(path: ".yt-dlp/config.txt"),
        ]
    }

    /// The config file yt-dlp would read, if there is one.
    @concurrent
    static func find(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> YtDlpConfigFile? {
        for url in candidates(home: home, environment: environment) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                  let data = try? Data(contentsOf: url) else { continue }
            return YtDlpConfigFile(url: url, contents: String(decoding: data, as: UTF8.self))
        }
        return nil
    }

    /// The file's options, read against this yt-dlp's options like a pasted command. Links in
    /// it are dropped: the links come from the person.
    func command(options: [YtDlpOption]) -> PastedCommand? {
        guard var command = PastedCommand.parse("yt-dlp " + Self.removingComments(contents), options: options) else { return nil }
        command.origin = .configFile
        command.links = []
        return command
    }

    /// Removes comments the way yt-dlp's `shlex.split(…, comments=True)` does: from an unquoted
    /// `#` to the end of the line.
    static func removingComments(_ text: String) -> String {
        var result = ""
        var quote: Character?
        var isInComment = false
        var isEscaped = false
        for character in text {
            if isInComment {
                guard character.isNewline else { continue }
                isInComment = false
            } else if isEscaped {
                isEscaped = false
            } else if quote == "'" {
                if character == "'" { quote = nil }
            } else if quote == "\"" {
                if character == "\"" { quote = nil } else if character == "\\" { isEscaped = true }
            } else if character == "#" {
                isInComment = true
                continue
            } else if character == "\\" {
                isEscaped = true
            } else if character == "'" || character == "\"" {
                quote = character
            }
            result.append(character)
        }
        return result
    }
}
