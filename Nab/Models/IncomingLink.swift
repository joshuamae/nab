import Foundation

/// Links that other apps hand to Nab: a `nab://add?url=<percent-encoded link>` URL, opened by a
/// bookmarklet, a web page, Shortcuts or the `open` command, and text sent from the Services
/// menu's "Download with Nab".
///
/// Any web page can open a `nab://` URL, so it's read with more care than a paste: it carries one
/// link written with `http://` or `https://`, and nothing else in it is used. Other query items
/// are ignored, and no yt-dlp option or command is ever read from it.
enum IncomingLink {
    static let scheme = "nab"

    /// Why a `nab://` URL, or text from the Services menu, added nothing.
    enum Problem: Error, Equatable {
        /// Not `nab://add`. A newer Nab may know it.
        case unknownRequest
        /// No `url` item, or an empty one.
        case missingLink
        /// The `url` item isn't a web link.
        case notAWebLink
        /// The text sent from the Services menu has no web link in it.
        case noLinkInSelection

        /// What the link field says. It never repeats what was sent, since a web page wrote it.
        var message: String {
            switch self {
            case .unknownRequest:
                "Another app asked Nab for something it doesn't know. Paste the link instead."
            case .missingLink:
                "Another app opened Nab without a link. Paste the link instead."
            case .notAWebLink:
                "Another app sent Nab something that isn't a web link. Nab reads links starting with http:// or https://."
            case .noLinkInSelection:
                "There's no web link in the selected text. Select the link itself, or paste it here."
            }
        }
    }

    /// The link in `nab://add?url=<percent-encoded link>`, normalized as a pasted link is. The
    /// first `url` item counts; every other item is ignored.
    static func link(from url: URL) throws(Problem) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == "add",
              components.path.isEmpty || components.path == "/" else { throw .unknownRequest }
        guard let text = components.queryItems?.first(where: { $0.name == "url" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw .missingLink }
        // Unlike a paste, "example.com" alone isn't taken as https://example.com.
        guard isWrittenAsWebLink(text), let link = LibraryViewModel.normalizedLink(text) else { throw .notAWebLink }
        return link
    }

    /// The web links in text sent from the Services menu, in order and without repeats.
    ///
    /// A selection that is one link alone is read as a paste would be, so "youtu.be/abc" works.
    /// In longer text only links written with `http://` or `https://` count, so a file name such
    /// as "notes.md" isn't taken for a site. The words around the links, yt-dlp options
    /// included, are left out.
    static func links(inSelection text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains(where: \.isWhitespace), let link = LibraryViewModel.normalizedLink(trimmed) {
            return [link]
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var links: [String] = []
        // The detector leaves out punctuation around a link, such as a closing bracket or full stop.
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let word = String(text[range])
            guard isWrittenAsWebLink(word), let link = LibraryViewModel.normalizedLink(word),
                  !links.contains(link) else { continue }
            links.append(link)
        }
        return links
    }

    private static func isWrittenAsWebLink(_ text: String) -> Bool {
        let lowercased = text.lowercased()
        return lowercased.hasPrefix("https://") || lowercased.hasPrefix("http://")
    }
}
