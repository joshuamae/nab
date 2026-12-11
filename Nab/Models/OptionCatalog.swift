import Foundation

/// One yt-dlp option, generated from the installed yt-dlp's `--help` so the list never
/// falls behind when yt-dlp adds a flag.
struct YtDlpOption: Identifiable, Hashable, Sendable {
    /// Every spelling, e.g. `["-f", "--format"]`.
    let names: [String]
    /// The argument placeholder, e.g. `FORMAT`; `nil` for on/off flags.
    let metavar: String?
    let summary: String
    let group: String

    /// The long spelling, used as the identity and when writing the command.
    var id: String { names.first(where: { $0.hasPrefix("--") }) ?? names[0] }
    var flag: String { id }
    var takesValue: Bool { metavar != nil }

    var displaySpec: String {
        ([names.joined(separator: ", ")] + [metavar].compactMap { $0 }).joined(separator: " ")
    }

    /// yt-dlp marks its own defaults with "(default)".
    var isDefault: Bool { summary.contains("(default)") }

    /// Prints information and quits, so it has no place in a download.
    var exitsWithoutDownloading: Bool {
        summary.localizedCaseInsensitiveContains("and exit")
    }

    /// Values that must never be shown in the visible command.
    var isSecret: Bool {
        guard let metavar else { return false }
        return metavar.contains("PASSWORD") || metavar == "TWOFACTOR"
    }

    // MARK: Between launches

    /// Whether Nab keeps the option in its list between launches. The list is a plain file,
    /// so options that can hold a sign-in are left out: passwords, and headers or extractor
    /// arguments, which can carry a cookie or a token.
    var isKeptBetweenLaunches: Bool {
        !isSecret && !Self.carriesSignIns.contains(id)
    }

    /// The value as Nab keeps it between launches: a proxy's address loses its password, so
    /// a proxy that needs one asks again rather than being skipped.
    func keptValue(_ value: String) -> String {
        Self.proxies.contains(id) ? Self.withoutPassword(value) : value
    }

    static let carriesSignIns: Set<String> = ["--add-headers", "--extractor-args"]
    static let proxies: Set<String> = ["--proxy", "--geo-verification-proxy"]

    /// `scheme://user:password@host` (or without the scheme) as `scheme://user@host`.
    static func withoutPassword(_ address: String) -> String {
        let start = address.range(of: "://")?.upperBound ?? address.startIndex
        guard let at = address[start...].lastIndex(of: "@"),
              let colon = address[start..<at].firstIndex(of: ":") else { return address }
        return String(address[..<colon] + address[at...])
    }

    /// Lowercased text searched by the option browser, built once.
    let searchText: String

    init(names: [String], metavar: String?, summary: String, group: String) {
        self.names = names
        self.metavar = metavar
        self.summary = summary
        self.group = group
        self.searchText = (names.joined(separator: " ") + " " + summary + " " + (metavar ?? "")).lowercased()
    }
}

struct YtDlpOptionGroup: Identifiable, Hashable, Sendable {
    let name: String
    let options: [YtDlpOption]

    var id: String { name }
}

/// Parses yt-dlp's `--help` text, which lays options out in two columns:
///
///     -f, --format FORMAT             Video format code, see "FORMAT SELECTION"
///                                     for more details
enum HelpParser {
    private static let descriptionColumn = 36

    static func parse(_ help: String) -> [YtDlpOptionGroup] {
        var groups: [YtDlpOptionGroup] = []
        var groupName: String?
        var options: [YtDlpOption] = []
        var pending: (names: [String], metavar: String?, lines: [String])?

        func flushOption() {
            guard let current = pending, let groupName else { pending = nil; return }
            options.append(YtDlpOption(
                names: current.names,
                metavar: current.metavar,
                summary: joinWrapped(current.lines),
                group: groupName
            ))
            pending = nil
        }

        func flushGroup() {
            flushOption()
            if let groupName, !options.isEmpty {
                groups.append(YtDlpOptionGroup(name: groupName, options: options))
            }
            options = []
        }

        for line in help.components(separatedBy: "\n") {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if indent == 2, trimmed.hasSuffix(":") {
                flushGroup()
                let name = String(trimmed.dropLast())
                // Preset aliases are documented as examples, not options; `-t` covers them.
                groupName = name == "Preset Aliases" ? nil : name
                continue
            }
            guard groupName != nil, !trimmed.isEmpty else { continue }

            if indent == 4, trimmed.hasPrefix("-") {
                flushOption()
                let (spec, description) = splitColumns(line)
                let (names, metavar) = parseSpec(spec)
                pending = (names, metavar, description.map { [$0] } ?? [])
            } else if indent >= descriptionColumn - 1, pending != nil {
                pending?.lines.append(trimmed)
            }
        }
        flushGroup()
        return groups
    }

    /// Splits an option line into its spec and the start of its description.
    private static func splitColumns(_ line: String) -> (String, String?) {
        let body = line.dropFirst(4)
        if let gap = body.range(of: "  ") {
            let spec = body[..<gap.lowerBound].trimmingCharacters(in: .whitespaces)
            let description = body[gap.upperBound...].trimmingCharacters(in: .whitespaces)
            return (spec, description.isEmpty ? nil : description)
        }
        return (body.trimmingCharacters(in: .whitespaces), nil)
    }

    /// `-f, --format FORMAT` → (["-f", "--format"], "FORMAT")
    static func parseSpec(_ spec: String) -> ([String], String?) {
        var names: [String] = []
        var rest: [Substring] = []
        for token in spec.split(separator: " ") {
            if rest.isEmpty, token.hasPrefix("-") {
                names.append(token.trimmingCharacters(in: CharacterSet(charactersIn: ",")))
            } else {
                rest.append(token)
            }
        }
        return (names, rest.isEmpty ? nil : rest.joined(separator: " "))
    }

    /// Re-joins help text that was wrapped at a fixed width, mending words split with a hyphen
    /// ("--sub-" + "langs").
    private static func joinWrapped(_ lines: [String]) -> String {
        var result = ""
        for line in lines {
            if result.isEmpty {
                result = line
            } else if result.hasSuffix("-"), let previous = result.dropLast().last, previous.isLetter,
                      line.first?.isLetter == true {
                result += line
            } else {
                result += " " + line
            }
        }
        return result
    }
}
