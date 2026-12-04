import Foundation
import Testing
@testable import Nab

/// Searching the full option list and turning set options into arguments.
@MainActor
struct AllOptionsTests {
    private static let help = """
    Usage: yt-dlp [OPTIONS] URL [URL...]

    Options:
      General Options:
        -h, --help                      Print this help text and exit
        -i, --ignore-errors             Ignore download and postprocessing errors

      Filesystem Options:
        --cookies FILE                  Netscape formatted file to read cookies
                                        from and dump cookie jar in
        --no-cookies                    Do not read/dump cookies from/to file
                                        (default)
        --cookies-from-browser BROWSER  The name of the browser to load cookies
                                        from
        --no-cookies-from-browser       Do not load cookies from browser (default)

      Authentication Options:
        -u, --username USERNAME         Login with this account ID
        -p, --password PASSWORD         Account password
    """

    private let groups = HelpParser.parse(Self.help)

    private func makeBrowser() -> OptionBrowserViewModel {
        let browser = OptionBrowserViewModel()
        browser.install(groups)
        return browser
    }

    private func entry(_ flag: String, in advanced: AdvancedOptionsViewModel) throws -> OptionEntry {
        try #require(advanced.entries.first { $0.option.flag == flag })
    }

    @Test func showsEveryGroupUntilSearching() {
        let browser = makeBrowser()
        #expect(browser.loadState == .loaded)
        #expect(browser.optionCount == 8)
        #expect(browser.visibleGroups.map(\.name) == ["General Options", "Filesystem Options", "Authentication Options"])
    }

    @Test func matchesEveryWordInNamesAndDescriptions() {
        let browser = makeBrowser()
        browser.searchText = "cookies browser"
        #expect(browser.visibleGroups.map(\.name) == ["Filesystem Options"])
        #expect(browser.visibleGroups.first?.options.map(\.flag) == ["--cookies-from-browser", "--no-cookies-from-browser"])

        browser.searchText = "PASSWORD"
        #expect(browser.visibleGroups.flatMap(\.options).map(\.flag) == ["--password"])

        browser.searchText = "no option has this"
        #expect(browser.visibleGroups.isEmpty)

        browser.searchText = ""
        #expect(browser.visibleGroups.count == 3)
    }

    @Test func reportsWhenTheOptionListCannotBeRead() {
        let browser = OptionBrowserViewModel()
        #expect(browser.loadState == .loading)
        browser.fail("yt-dlp wasn't found")
        #expect(browser.loadState == .failed("yt-dlp wasn't found"))
    }

    @Test func passesOnlyOptionsThatAreSetInHelpOrder() throws {
        let advanced = AdvancedOptionsViewModel(groups: groups)
        let password = try entry("--password", in: advanced)
        let ignoreErrors = try entry("--ignore-errors", in: advanced)
        let cookies = try entry("--cookies-from-browser", in: advanced)

        cookies.value = "   "
        #expect(!cookies.isActive)

        password.value = "  hunter2 "
        ignoreErrors.isOn = true
        #expect(advanced.extraArguments == [
            .init(flag: "--ignore-errors", value: nil, isSecret: false),
            .init(flag: "--password", value: "hunter2", isSecret: true),
        ])
    }

    @Test func resetsEverythingAtOnce() throws {
        let advanced = AdvancedOptionsViewModel(groups: groups)
        try entry("--ignore-errors", in: advanced).isOn = true
        try entry("--username", in: advanced).value = "someone"
        #expect(advanced.activeEntries.count == 2)

        advanced.resetAll()
        #expect(advanced.activeEntries.isEmpty)
        #expect(try entry("--username", in: advanced).value.isEmpty)
    }

    @Test func findsTheEntryForAnOption() throws {
        let advanced = AdvancedOptionsViewModel(groups: groups)
        let option = try #require(groups.flatMap(\.options).first { $0.flag == "--no-cookies" })
        #expect(advanced.entry(for: option)?.option.flag == "--no-cookies")
    }
}
