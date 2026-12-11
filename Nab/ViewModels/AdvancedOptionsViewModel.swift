import Foundation
import Observation

/// The value of one yt-dlp option for one download.
///
/// Each option has its own observable object, so typing in one field only updates that row
/// and the command preview, not the hundreds of other rows.
@MainActor
@Observable
final class OptionEntry: Identifiable {
    let option: YtDlpOption
    var isOn = false
    var value = ""

    nonisolated var id: String { option.id }

    init(option: YtDlpOption) {
        self.option = option
    }

    var isActive: Bool {
        option.takesValue ? !value.trimmingCharacters(in: .whitespaces).isEmpty : isOn
    }

    func reset() {
        isOn = false
        value = ""
    }
}

/// Everything else: every yt-dlp option, for one download.
@MainActor
@Observable
final class AdvancedOptionsViewModel {
    /// Entries in yt-dlp's help order. Built once; never mutated, so no view depends on the
    /// collection itself changing.
    let entries: [OptionEntry]
    private let entriesByID: [String: OptionEntry]

    init(groups: [YtDlpOptionGroup]) {
        let entries = groups.flatMap(\.options).map(OptionEntry.init(option:))
        self.entries = entries
        self.entriesByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func entry(for option: YtDlpOption) -> OptionEntry? {
        entriesByID[option.id]
    }

    var activeEntries: [OptionEntry] {
        entries.filter(\.isActive)
    }

    var extraArguments: [CommandSpec.ExtraArgument] {
        activeEntries.map { entry in
            CommandSpec.ExtraArgument(
                flag: entry.option.flag,
                value: entry.option.takesValue ? entry.value.trimmingCharacters(in: .whitespaces) : nil,
                isSecret: entry.option.isSecret
            )
        }
    }

    func resetAll() {
        for entry in entries where entry.isActive { entry.reset() }
    }

    // MARK: Between launches

    /// The options that are set, as Nab saves them between launches. Options that can hold a
    /// sign-in are left out, because the file is plain text (`YtDlpOption.isKeptBetweenLaunches`).
    var saved: [SavedOption] {
        activeEntries.filter(\.option.isKeptBetweenLaunches).map { entry in
            SavedOption(flag: entry.option.id, value: entry.option.takesValue ? entry.option.keptValue(entry.value) : nil)
        }
    }

    /// Sets the options saved at the last launch. One this yt-dlp no longer has is left out.
    func restore(_ saved: [SavedOption]) {
        for option in saved {
            guard let entry = entriesByID[option.flag] else { continue }
            if entry.option.takesValue {
                entry.value = option.value ?? ""
            } else {
                entry.isOn = true
            }
        }
    }
}

/// Searching and browsing the option list. Shared by the window, since the search applies to
/// whichever download is selected.
@MainActor
@Observable
final class OptionBrowserViewModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private(set) var groups: [YtDlpOptionGroup] = []
    private(set) var loadState: LoadState = .loading
    /// Filtered results, recomputed when the search changes rather than in `body`.
    private(set) var visibleGroups: [YtDlpOptionGroup] = []
    var searchText = "" { didSet { refilter() } }
    var collapsedGroups: Set<String> = []

    var optionCount: Int { groups.reduce(0) { $0 + $1.options.count } }

    func install(_ groups: [YtDlpOptionGroup]) {
        self.groups = groups
        loadState = .loaded
        refilter()
    }

    func fail(_ message: String) {
        loadState = .failed(message)
    }

    private func refilter() {
        let terms = searchText.lowercased().split(separator: " ")
        guard !terms.isEmpty else {
            visibleGroups = groups
            return
        }
        visibleGroups = groups.compactMap { group in
            let matches = group.options.filter { option in
                terms.allSatisfy { option.searchText.contains($0) }
            }
            return matches.isEmpty ? nil : YtDlpOptionGroup(name: group.name, options: matches)
        }
    }

    /// Flags the everyday choices write. Setting one in All Options overrides that choice.
    nonisolated static let everydayFlags: Set<String> = [
        "--format", "--format-sort", "--extract-audio", "--audio-format", "--audio-quality",
        "--merge-output-format", "--remux-video", "--recode-video", "--write-subs", "--write-auto-subs",
        "--sub-langs", "--convert-subs", "--embed-subs", "--embed-chapters", "--split-chapters",
        "--embed-thumbnail", "--embed-metadata", "--sponsorblock-mark", "--sponsorblock-remove",
        "--live-from-start", "--playlist-items", "--paths", "--output",
    ]

    /// Flags the app relies on to follow a download. Changing them can hide progress.
    nonisolated static let plumbingFlags: Set<String> = [
        "--newline", "--progress", "--no-progress", "--progress-template", "--print", "--color",
        "--simulate", "--no-simulate", "--quiet", "--dump-json", "--dump-single-json",
        "--skip-download", "--print-to-file", "--no-quiet", "--verbose",
    ]
}
