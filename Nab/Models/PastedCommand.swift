import Foundation

/// Splits a command line into words the way a shell does for a plain command: spaces separate
/// words, single quotes keep text as it is, and double quotes and backslashes escape.
/// Nothing is expanded or run.
enum ShellWords {
    struct Result: Equatable {
        var words: [String] = []
        /// The shell operator where reading stopped (`|`, `;`, `&`, `>`, `<`), if any.
        var stoppedAt: String?
        var hasUnclosedQuote = false
    }

    static func split(_ text: String) -> Result {
        var result = Result()
        var word: String?
        var quote: Character?
        // Commands copied from web pages and chat apps often have curly quotes. They count as
        // straight ones, unless the text already uses straight quotes and the curly ones are text.
        let usesStraightQuotes = text.contains("'") || text.contains("\"")
        var characters = Array(text)
        if !usesStraightQuotes {
            characters = characters.map { character in
                switch character {
                case "\u{201C}", "\u{201D}": "\""
                case "\u{2018}", "\u{2019}": "'"
                default: character
                }
            }
        }

        var index = 0
        func endWord() {
            if let word { result.words.append(word) }
            word = nil
        }

        while index < characters.count {
            let character = characters[index]
            index += 1
            switch quote {
            case "'":
                if character == "'" { quote = nil } else { word!.append(character) }
            case "\"":
                if character == "\"" {
                    quote = nil
                } else if character == "\\", index < characters.count, "\"\\$`\n".contains(characters[index]) {
                    if characters[index] != "\n" { word!.append(characters[index]) }
                    index += 1
                } else {
                    word!.append(character)
                }
            default:
                if character == "\\" {
                    // A backslash before a line break joins the lines. Copied commands often
                    // have stray spaces after the backslash, which a shell would trip over.
                    var end = index
                    while end < characters.count, characters[end] == " " || characters[end] == "\t" { end += 1 }
                    if end < characters.count, characters[end] == "\n" || characters[end] == "\r\n" {
                        if end > index { endWord() }
                        index = end + 1
                        continue
                    }
                    guard index < characters.count else { continue }
                    let next = characters[index]
                    index += 1
                    word = (word ?? "") + String(next)
                } else if character == "'" || character == "\"" {
                    quote = character
                    word = word ?? ""
                } else if character.isWhitespace {
                    endWord()
                } else if "|;&<>".contains(character) {
                    endWord()
                    result.stoppedAt = String(character)
                    return result
                } else {
                    word = (word ?? "") + String(character)
                }
            }
        }
        if quote != nil { result.hasUnclosedQuote = true }
        endWord()
        return result
    }
}

/// A yt-dlp command someone pasted, read against the options the installed yt-dlp has.
///
/// Reading it never runs anything. Options that would run another program, change how Nab
/// follows a download, or replace the tools Nab chose are left out with a reason.
struct PastedCommand: Equatable, Sendable {
    struct Setting: Equatable, Sendable {
        let option: YtDlpOption
        /// The option as written, such as `-f` or `--format`.
        let spelling: String
        let value: String?

        /// The words as someone would read them in Terminal.
        var displayString: String {
            ([spelling] + [value].compactMap { $0 }.map(ShellQuoting.quote)).joined(separator: " ")
        }
    }

    struct LeftOut: Equatable, Sendable, Identifiable {
        let words: String
        let reason: String

        var id: String { words }
    }

    /// Where the options came from, for the note above the choices.
    enum Origin: Equatable, Sendable {
        case pasted
        /// yt-dlp's config file, which Settings ▸ Tools can apply to new links.
        case configFile
        /// The config file's options, then a pasted command's, which win where they differ.
        case configFileAndPasted
    }

    var origin: Origin = .pasted
    var links: [String] = []
    /// Options yt-dlp has, in the order they were written.
    var settings: [Setting] = []
    var leftOut: [LeftOut] = []
    /// Words that are neither links Nab reads nor options this yt-dlp has.
    var notUnderstood: [String] = []
    /// Set when the text went on to another command after a `|`, `;`, `&`, `>` or `<`.
    var stoppedAt: String?

    /// Whether text reads as a yt-dlp command rather than a link: it starts with `yt-dlp`
    /// (or `youtube-dl`, or `python -m yt_dlp`), or starts with an option and includes a link.
    static func looksLikeCommand(_ text: String) -> Bool {
        let words = Array(ShellWords.split(text).words.drop { $0 == "$" || $0 == "%" })
        guard let first = words.first else { return false }
        if executableWordCount(words) > 0 { return true }
        return first.hasPrefix("-") && words.contains { $0.lowercased().hasPrefix("http") }
    }

    /// How many leading words name the program, such as `yt-dlp` or `python3 -m yt_dlp`.
    private static func executableWordCount(_ words: [String]) -> Int {
        guard let first = words.first else { return 0 }
        let name = (first as NSString).lastPathComponent.lowercased()
        if name.hasPrefix("yt-dlp") || name.hasPrefix("youtube-dl") { return 1 }
        if name.hasPrefix("python"), words.count >= 3, words[1] == "-m", words[2] == "yt_dlp" { return 3 }
        return 0
    }

    /// Reads a command. Returns `nil` when the text isn't one.
    static func parse(_ text: String, options: [YtDlpOption]) -> PastedCommand? {
        guard looksLikeCommand(text) else { return nil }
        let split = ShellWords.split(text)
        // A text field that turns line breaks into spaces leaves "\ " words behind.
        var words = split.words.filter { $0.isEmpty || !$0.allSatisfy(\.isWhitespace) }
        words = Array(words.drop { $0 == "$" || $0 == "%" })
        words.removeFirst(executableWordCount(words))

        var byName: [String: YtDlpOption] = [:]
        for option in options {
            for name in option.names where byName[name] == nil { byName[name] = option }
        }

        var command = PastedCommand(stoppedAt: split.stoppedAt)
        var index = 0
        var onlyLinksFollow = false

        func take(_ option: YtDlpOption, spelling: String, attached: String?) {
            let count = valueCount(of: option)
            var values: [String] = []
            if let attached { values.append(attached) }
            while values.count < count, index < words.count {
                values.append(words[index])
                index += 1
            }
            guard values.count == count else {
                command.notUnderstood.append("\(spelling) (its value is missing)")
                return
            }
            let readable = ([spelling] + values.map(ShellQuoting.quote)).joined(separator: " ")
            if let reason = leftOutReason(for: option, valueCount: count) {
                command.leftOut.append(LeftOut(words: readable, reason: reason))
            } else {
                command.settings.append(Setting(option: option, spelling: spelling, value: values.first))
            }
        }

        while index < words.count {
            let word = normalizedDashes(words[index])
            index += 1

            if onlyLinksFollow || !word.hasPrefix("-") || word == "-" {
                // Only words written as links count, so a stray "video.mp4" isn't read as a site.
                let isWrittenAsLink = word.contains("://") || word.lowercased().hasPrefix("www.")
                if isWrittenAsLink, let link = LibraryViewModel.normalizedLink(word) {
                    if !command.links.contains(link) { command.links.append(link) }
                } else {
                    command.notUnderstood.append(word)
                }
                continue
            }
            if word == "--" {
                onlyLinksFollow = true
                continue
            }

            if word.hasPrefix("--") {
                // --name or --name=value
                let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
                guard let option = byName[parts[0]] else {
                    command.notUnderstood.append(word)
                    continue
                }
                if parts.count == 2, valueCount(of: option) == 0 {
                    command.notUnderstood.append(word)
                    continue
                }
                take(option, spelling: parts[0], attached: parts.count == 2 ? parts[1] : nil)
                continue
            }

            // A short option: -f, -fVALUE, or several on/off letters together (-xk).
            let short = String(word.prefix(2))
            if let option = byName[word] {
                take(option, spelling: word, attached: nil)
            } else if let option = byName[short], valueCount(of: option) == 1 {
                take(option, spelling: short, attached: String(word.dropFirst(2)))
            } else {
                let letters = word.dropFirst().map { "-\($0)" }
                let bundled = letters.compactMap { byName[$0] }
                if bundled.count == letters.count, bundled.allSatisfy({ valueCount(of: $0) == 0 }) {
                    for (letter, option) in zip(letters, bundled) { take(option, spelling: letter, attached: nil) }
                } else {
                    command.notUnderstood.append(word)
                }
            }
        }
        return command
    }

    /// How many words follow the option: none for on/off flags, one for most options, and
    /// more for a few such as `--replace-in-metadata FIELDS REGEX REPLACE`.
    static func valueCount(of option: YtDlpOption) -> Int {
        guard let metavar = option.metavar else { return 0 }
        return metavar.split(separator: " ").count
    }

    /// This command's options after those of an earlier one (the config file), so that, as in
    /// yt-dlp, the later spelling of an option wins.
    func following(_ earlier: PastedCommand) -> PastedCommand {
        var combined = self
        combined.origin = .configFileAndPasted
        combined.settings = earlier.settings + settings
        combined.leftOut = earlier.leftOut + leftOut
        combined.notUnderstood = earlier.notUnderstood + notUnderstood
        return combined
    }

    /// Word processors turn `--` into a dash; read them back as yt-dlp's hyphens.
    private static func normalizedDashes(_ word: String) -> String {
        if word.hasPrefix("\u{2014}") || word.hasPrefix("\u{2013}\u{2013}") {
            return "--" + word.drop { $0 == "\u{2014}" || $0 == "\u{2013}" }
        }
        if word.hasPrefix("\u{2013}") { return "-" + word.dropFirst() }
        return word
    }

    /// Options that run another program. A pasted command can come from anywhere, and a config
    /// file applies to every link, so these are only ever set on purpose, in All Options.
    static let runsOtherPrograms: Set<String> = [
        "--exec", "--exec-before-download", "--netrc-cmd", "--downloader", "--downloader-args",
        "--use-postprocessor", "--plugin-dirs",
    ]

    /// Options that point yt-dlp at other tools than the ones Nab chose.
    static let choosesTools: Set<String> = ["--ffmpeg-location", "--js-runtimes", "--no-js-runtimes"]

    /// Options that read other files of options or links in place of the command.
    static let readsOtherFiles: Set<String> = ["--config-locations", "--batch-file", "--load-info-json", "--alias"]

    static let updatesYtDlp: Set<String> = ["--update", "--update-to", "--no-update"]

    /// Options that list what a link offers and skip the download.
    static let listsInsteadOfDownloading: Set<String> = [
        "--list-formats", "--list-subs", "--list-thumbnails", "--list-impersonate-targets",
    ]

    static func leftOutReason(for option: YtDlpOption, valueCount: Int) -> String? {
        let flag = option.flag
        if runsOtherPrograms.contains(flag) {
            return "Runs another program. Nab never sets one from text it reads, so set this in All Options yourself if you mean it."
        }
        if choosesTools.contains(flag) { return "Nab uses the tools chosen in Settings ▸ Tools." }
        if updatesYtDlp.contains(flag) { return "Nab keeps yt-dlp up to date itself." }
        if readsOtherFiles.contains(flag) { return "Reads options or links from somewhere else. Paste the links and options themselves." }
        if option.exitsWithoutDownloading || listsInsteadOfDownloading.contains(flag) {
            return "Lists information instead of downloading. Nab shows what the link offers in its choices."
        }
        if OptionBrowserViewModel.plumbingFlags.contains(flag) { return "Nab sets this itself to follow the download." }
        if valueCount > 1 { return "Takes several values, which All Options can't hold." }
        return nil
    }
}

/// What became of a pasted command's parts, for the note above the item's choices.
struct ImportReport: Equatable, Sendable {
    var origin: PastedCommand.Origin = .pasted
    /// Options set in All Options, as written.
    var inAllOptions: [String] = []
    /// Plain-language notes on parts the everyday choices couldn't take exactly.
    var notes: [String] = []
    var leftOut: [PastedCommand.LeftOut] = []
    var notUnderstood: [String] = []

    /// Whether every part of the command went into the everyday choices.
    var isClean: Bool {
        inAllOptions.isEmpty && notes.isEmpty && leftOut.isEmpty && notUnderstood.isEmpty
    }
}
