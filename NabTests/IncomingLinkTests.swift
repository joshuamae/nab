import Foundation
import Testing
@testable import Nab

/// Links sent by other apps: `nab://add?url=…` and the Services menu. Any web page can open a
/// `nab://` URL, so only the http(s) link in it may be used.
struct IncomingLinkTests {
    private func link(from text: String) throws -> String {
        try IncomingLink.link(from: try #require(URL(string: text)))
    }

    private func problem(from text: String) throws -> IncomingLink.Problem? {
        let url = try #require(URL(string: text))
        do throws(IncomingLink.Problem) {
            _ = try IncomingLink.link(from: url)
            return nil
        } catch {
            return error
        }
    }

    // MARK: nab://add?url=

    @Test(arguments: [
        // What the bookmarklet sends: the page's address, percent-encoded.
        ("nab://add?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabc123%26t%3D42", "https://www.youtube.com/watch?v=abc123&t=42"),
        ("nab://add?url=http://example.com/video", "http://example.com/video"),
        ("NAB://Add?url=HTTPS%3A%2F%2Fexample.com%2Fv", "HTTPS://example.com/v"),
        ("nab://add/?url=https%3A%2F%2Fexample.com%2Fv", "https://example.com/v"),
        ("nab://add?url=%20https%3A%2F%2Fexample.com%2Fv%0A", "https://example.com/v"),
    ])
    func readsTheLinkInAnAddURL(url: String, expected: String) throws {
        #expect(try link(from: url) == expected)
    }

    @Test func ignoresEveryOtherQueryItem() throws {
        let url = "nab://add?format=mp3&exec=rm%20-rf%20~&url=https%3A%2F%2Fexample.com%2Fv&-x&url=https%3A%2F%2Fother.example.com%2Fw"
        #expect(try link(from: url) == "https://example.com/v")
    }

    @Test func takesALinkWithoutItsQueryWhenTheLinkWasNotEncoded() throws {
        // "&t=42" becomes an item of Nab's URL, which is ignored. The bookmarklet encodes the link.
        #expect(try link(from: "nab://add?url=https://example.com/watch?v=abc&t=42") == "https://example.com/watch?v=abc")
    }

    @Test(arguments: [
        "nab://add?url=file%3A%2F%2F%2Fetc%2Fpasswd",
        "nab://add?url=javascript%3Aalert(1)",
        "nab://add?url=ftp%3A%2F%2Fexample.com%2Fv",
        "nab://add?url=nab%3A%2F%2Fadd%3Furl%3Dhttps%253A%252F%252Fexample.com",
        "nab://add?url=data%3Atext%2Fplain%2Chello",
        // yt-dlp options are never links, even ones that name a site.
        "nab://add?url=--exec%3Dtouch%20%2Ftmp%2Fx",
        "nab://add?url=-oexample.com",
        // A paste may leave out https://, a sent link may not.
        "nab://add?url=example.com%2Fvideo",
        "nab://add?url=https%3A%2F%2F",
        "nab://add?url=https%3A%2F%2Flocalhost%2Fv",
    ])
    func refusesAnythingButAWebLink(url: String) throws {
        #expect(try problem(from: url) == .notAWebLink)
    }

    @Test(arguments: [
        "nab://add",
        "nab://add?",
        "nab://add?url",
        "nab://add?url=",
        "nab://add?url=%20%0A",
        "nab://add?link=https%3A%2F%2Fexample.com%2Fv",
        "nab://add?URL=https%3A%2F%2Fexample.com%2Fv",
    ])
    func explainsAMissingLink(url: String) throws {
        #expect(try problem(from: url) == .missingLink)
    }

    @Test(arguments: [
        "nab://download?url=https%3A%2F%2Fexample.com%2Fv",
        "nab://add/now?url=https%3A%2F%2Fexample.com%2Fv",
        "nab://?url=https%3A%2F%2Fexample.com%2Fv",
        "nab:add?url=https%3A%2F%2Fexample.com%2Fv",
        "https://add?url=https%3A%2F%2Fexample.com%2Fv",
    ])
    func refusesARequestItDoesNotKnow(url: String) throws {
        #expect(try problem(from: url) == .unknownRequest)
    }

    // MARK: Services menu

    @Test(arguments: [
        ("https://youtu.be/abc", ["https://youtu.be/abc"]),
        // One link alone is read like a paste, so it may leave out https://.
        ("  youtu.be/abc \n", ["https://youtu.be/abc"]),
        ("https://example.com/a\nhttps://example.com/b\n", ["https://example.com/a", "https://example.com/b"]),
        (
            "Watch this (https://youtu.be/abc). Also https://example.com/v, and https://youtu.be/abc again.",
            ["https://youtu.be/abc", "https://example.com/v"]
        ),
        // Options around a link are left out, never applied.
        ("yt-dlp -x --exec 'touch /tmp/x' https://example.com/v", ["https://example.com/v"]),
    ])
    func findsTheLinksInSelectedText(text: String, expected: [String]) {
        #expect(IncomingLink.links(inSelection: text) == expected)
    }

    @Test(arguments: [
        "",
        " \n ",
        "some plain words",
        "-x",
        // In longer text, only links written with http:// or https:// count.
        "See notes.md and example.com/video",
        "mailto:someone@example.com file:///tmp/a.mp4 ftp://example.com/v",
        "file:///tmp/a.mp4",
    ])
    func findsNoLinkInOtherText(text: String) {
        #expect(IncomingLink.links(inSelection: text).isEmpty)
    }
}

/// How the window's model adds links sent by other apps.
@MainActor
struct SentLinkTests {
    private func makeLibrary() -> LibraryViewModel {
        // No tool exists, so start() finds nothing, and no link is ever read.
        let root = URL(filePath: "/nab-sent-link-tests/\(UUID().uuidString)")
        let locations = ToolLocations(
            bundledYtDlp: nil,
            bundledFFmpeg: nil,
            downloads: root.appending(path: "tools"),
            homebrewPrefixes: []
        )
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: locations, manifest: nil),
            fetcher: StubFetcher(),
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        return LibraryViewModel(toolbox: tools, settings: MemorySettings(), home: root.appending(path: "home"), environment: [:])
    }

    @Test func waitsUntilNabHasStartedThenAddsLinksInTheOrderSent() async throws {
        let library = makeLibrary()

        library.open(try #require(URL(string: "nab://add?url=https%3A%2F%2Fexample.com%2Fa")))
        library.addLinks(fromService: "https://example.com/b https://example.com/c")
        #expect(library.items.isEmpty)
        #expect(library.linkProblem == nil)

        await library.start()

        // The later send is on top, as if each had been pasted then.
        #expect(library.items.map(\.url) == ["https://example.com/b", "https://example.com/c", "https://example.com/a"])
        #expect(library.selectedItem?.url == "https://example.com/b")
    }

    @Test func addsASentLinkWithoutAnyOptions() async throws {
        let library = makeLibrary()
        await library.start()

        library.open(try #require(URL(string: "nab://add?url=https%3A%2F%2Fexample.com%2Fv&format=mp3&exec=touch")))
        library.addLinks(fromService: "yt-dlp -x --audio-format mp3 https://example.com/w")

        #expect(library.items.map(\.url) == ["https://example.com/w", "https://example.com/v"])
        #expect(library.items.allSatisfy { $0.pastedCommand == nil })
        #expect(library.linkProblem == nil)
    }

    @Test func saysWhyASentLinkWasNotAdded() async throws {
        let library = makeLibrary()
        await library.start()

        library.open(try #require(URL(string: "nab://add?url=javascript%3Aalert(1)")))
        #expect(library.linkProblem == IncomingLink.Problem.notAWebLink.message)

        library.addLinks(fromService: "nothing to see here")
        #expect(library.linkProblem == IncomingLink.Problem.noLinkInSelection.message)

        #expect(library.items.isEmpty)
        #expect(library.linkFieldFocusRequest == 2)
    }
}
