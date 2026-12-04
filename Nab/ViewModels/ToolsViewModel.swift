import Foundation
import Observation

/// Where `ToolsViewModel` keeps its choices: `UserDefaults` in the app. Tests pass a store kept
/// in memory, because every `UserDefaults` suite leaves a file in ~/Library/Preferences.
protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SettingsStore {}

/// Which copy of each tool the app uses, and keeping those copies current.
///
/// Out of the box everything is built in: yt-dlp and FFmpeg ship inside the app, Deno is
/// downloaded on first launch, and yt-dlp updates itself into Application Support. People who
/// manage their own tools can pick Homebrew's copy or any file instead, per tool.
@MainActor
@Observable
final class ToolsViewModel {
    enum Activity: Equatable {
        case idle
        case checking
        case downloading(Double?)
        case upToDate
        /// A newer version exists but needs a click (Homebrew copies).
        case updateAvailable(String)
        case updated(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .checking, .downloading: true
            default: false
            }
        }
    }

    enum Keys {
        static func source(_ kind: ToolKind) -> String { "toolSource.\(kind.rawValue)" }
        static func customPath(_ kind: ToolKind) -> String { "toolPath.\(kind.rawValue)" }
        static let keepsYtDlpUpdated = "keepsYtDlpUpdated"
        static let updateChannel = "ytDlpUpdateChannel"
        static let lastUpdateCheck = "ytDlpLastUpdateCheck"
    }

    private(set) var choices: [ToolKind: ToolChoice] = [:]
    private(set) var resolved: [ToolKind: ResolvedTool] = [:]
    /// Homebrew's copy of each tool, when it has one, for the source menus.
    private(set) var homebrewCopies: [ToolKind: ResolvedTool] = [:]
    /// What each tool in use reports with `--version`.
    private(set) var versions: [ToolKind: ToolVersion] = [:]
    private(set) var toolSet: ToolSet?
    private(set) var hasLoaded = false
    private(set) var ytDlpActivity: Activity = .idle
    private(set) var javaScriptActivity: Activity = .idle

    var keepsYtDlpUpdated: Bool {
        didSet { defaults.set(keepsYtDlpUpdated, forKey: Keys.keepsYtDlpUpdated) }
    }

    var channel: UpdateChannel {
        didSet {
            defaults.set(channel.rawValue, forKey: Keys.updateChannel)
            if channel != oldValue { ytDlpActivity = .idle }
        }
    }

    /// Called when the set of tools changes, with whether yt-dlp itself changed (which means
    /// the option list should be read again).
    @ObservationIgnored var onChange: (@MainActor (_ ytDlpChanged: Bool) -> Void)?

    @ObservationIgnored private let locator: ToolLocator
    @ObservationIgnored private let fetcher: any ToolFetching
    @ObservationIgnored private let defaults: any SettingsStore
    @ObservationIgnored private var javaScriptSetup: Task<Void, Never>?
    /// How often, while the app is open, it looks at whether the daily yt-dlp check is due.
    /// Hourly, so the check still happens about once a day when the app stays open, and soon
    /// after a check that couldn't reach GitHub.
    @ObservationIgnored private let updateCheckPollInterval: Duration
    @ObservationIgnored private var updateSchedule: Task<Void, Never>?

    init(
        locator: ToolLocator = ToolLocator(),
        fetcher: any ToolFetching = URLSessionToolFetcher(),
        defaults: any SettingsStore = UserDefaults.standard,
        updateCheckPollInterval: Duration = .seconds(60 * 60)
    ) {
        self.locator = locator
        self.fetcher = fetcher
        self.defaults = defaults
        self.updateCheckPollInterval = updateCheckPollInterval
        keepsYtDlpUpdated = defaults.object(forKey: Keys.keepsYtDlpUpdated) as? Bool ?? true
        channel = (defaults.object(forKey: Keys.updateChannel) as? String).flatMap(UpdateChannel.init(rawValue:)) ?? .stable
        for kind in ToolKind.allCases {
            choices[kind] = ToolChoice(
                source: (defaults.object(forKey: Keys.source(kind)) as? String).flatMap(ToolSource.init(rawValue:)) ?? .builtIn,
                customPath: defaults.object(forKey: Keys.customPath(kind)) as? String
            )
        }
    }

    // MARK: Finding the tools

    /// Finds the tools, then sets up and updates the built-in ones in the background.
    func start() async {
        locator.store.removeUnfinishedDownloads()
        refresh()
        hasLoaded = true
        if needsJavaScriptSetup { setUpJavaScript() }
        scheduleYtDlpUpdateChecks()
        Task { await loadVersions() }
    }

    /// Looks for every tool again, for example after an update or a change in Settings.
    func refresh() {
        let previous = resolved
        for kind in ToolKind.allCases {
            resolved[kind] = locator.resolve(kind, choice: choice(for: kind))
            homebrewCopies[kind] = locator.homebrew(kind)
        }
        toolSet = locator.toolSet(for: resolved)
        guard hasLoaded, previous != resolved else { return }
        for kind in ToolKind.allCases where previous[kind] != resolved[kind] {
            versions[kind] = nil
        }
        onChange?(previous[.ytDlp] != resolved[.ytDlp])
        Task { await loadVersions() }
    }

    func choice(for kind: ToolKind) -> ToolChoice {
        choices[kind] ?? ToolChoice()
    }

    func setSource(_ source: ToolSource, for kind: ToolKind) {
        choices[kind, default: ToolChoice()].source = source
        defaults.set(source.rawValue, forKey: Keys.source(kind))
        refresh()
        if kind == .javaScript, needsJavaScriptSetup { setUpJavaScript() }
    }

    func setCustomTool(_ url: URL, for kind: ToolKind) {
        choices[kind, default: ToolChoice()].customPath = url.path
        defaults.set(url.path, forKey: Keys.customPath(kind))
        setSource(.custom, for: kind)
    }

    /// Explains why the tool in use isn't the one the person chose.
    func fallbackNote(for kind: ToolKind) -> String? {
        let chosen = choice(for: kind).source
        guard let tool = resolved[kind] else { return nil }
        guard tool.source != chosen else { return nil }
        // While Deno downloads, its progress line already says what's happening.
        if kind == .javaScript, chosen == .builtIn, isSettingUpJavaScript { return nil }
        let missing = switch chosen {
        case .builtIn where kind == .javaScript: "Deno isn't downloaded yet"
        case .builtIn: "This copy of the app doesn't include \(kind.displayName)"
        case .homebrew: "Homebrew's \(kind.displayName) wasn't found"
        case .custom: "The chosen file can't be run"
        }
        return "\(missing), so \(tool.source == .builtIn ? "the built-in one" : "Homebrew's") is used."
    }

    /// The version line for a tool, such as "2026.10.26" or "Deno 2.9.8".
    func versionText(for kind: ToolKind) -> String? {
        guard let version = versions[kind] ?? resolved[kind]?.knownVersion else { return nil }
        if kind == .javaScript, let name = toolSet?.javaScriptRuntimeName {
            return name.prefix(1).uppercased() + name.dropFirst() + " " + version.description
        }
        return version.description
    }

    private func loadVersions() async {
        for kind in ToolKind.allCases {
            guard let tool = resolved[kind], versions[kind] == nil else { continue }
            let version = await Self.reportedVersion(of: tool.url, arguments: kind.versionArguments, environment: toolSet?.environment ?? [:])
            if resolved[kind] == tool { versions[kind] = version ?? tool.knownVersion }
        }
    }

    @concurrent
    private static func reportedVersion(of tool: URL, arguments: [String], environment: [String: String]) async -> ToolVersion? {
        guard let result = try? await ProcessRunner.run(tool, arguments: arguments, environment: environment),
              result.status == 0 else { return nil }
        let firstLine = String(decoding: result.output, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        return ToolVersion(firstLine)
    }

    // MARK: Deno

    private var needsJavaScriptSetup: Bool {
        choice(for: .javaScript).source == .builtIn && locator.builtIn(.javaScript) == nil && locator.manifest != nil
    }

    private(set) var isSettingUpJavaScript = false

    /// Downloads the pinned Deno for this Mac's processor, checked against the SHA-256 in the
    /// app's own list of tools.
    func setUpJavaScript() {
        guard javaScriptSetup == nil, let deno = locator.manifest?.deno else { return }
        let download = deno.forThisMac
        let installer = ToolInstaller(fetcher: fetcher, store: locator.store)
        isSettingUpJavaScript = true
        javaScriptActivity = .downloading(nil)
        let progress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.showJavaScriptProgress(fraction) }
        }
        javaScriptSetup = Task {
            do {
                _ = try await installer.install(.javaScript, version: deno.version, archive: download.url, sha256: download.sha256, progress: progress)
                javaScriptActivity = .updated(deno.version)
            } catch {
                javaScriptActivity = .failed(error.localizedDescription)
            }
            isSettingUpJavaScript = false
            javaScriptSetup = nil
            refresh()
        }
    }

    private func showJavaScriptProgress(_ fraction: Double) {
        if case .downloading = javaScriptActivity { javaScriptActivity = .downloading(fraction) }
    }

    /// Waits for a first-launch download that yt-dlp needs, so the first YouTube link isn't
    /// read without it.
    func waitForSetup() async {
        await javaScriptSetup?.value
    }

    // MARK: Updating yt-dlp

    private var isDueForUpdateCheck: Bool {
        guard let last = defaults.object(forKey: Keys.lastUpdateCheck) as? Date else { return true }
        return Date.now.timeIntervalSince(last) > 24 * 60 * 60
    }

    /// Runs the daily check now if it's due, then looks again every `updateCheckPollInterval`
    /// for as long as the app is open, so an app left open for days still updates yt-dlp.
    private func scheduleYtDlpUpdateChecks() {
        guard updateSchedule == nil else { return }
        let interval = updateCheckPollInterval
        // Holds `self` only while checking, so the schedule never keeps the model alive.
        updateSchedule = Task { [weak self] in
            repeat {
                await self?.updateYtDlpIfDue()
                try? await Task.sleep(for: interval)
            } while self != nil && !Task.isCancelled
        }
    }

    /// Updates the built-in yt-dlp in the background when the person keeps it updated and the
    /// last check was more than a day ago. A check that fails leaves it due, so the next one
    /// tries again.
    func updateYtDlpIfDue() async {
        guard keepsYtDlpUpdated, resolved[.ytDlp]?.source == .builtIn, isDueForUpdateCheck else { return }
        await updateYtDlp(automatically: true)
    }

    /// Whether the app can update the yt-dlp in use. It leaves files the person chose alone.
    var canUpdateYtDlp: Bool {
        switch resolved[.ytDlp]?.source {
        case .builtIn?, nil: true
        case .homebrew?: Homebrew.owning(resolved[.ytDlp]!.url, prefixes: locator.locations.homebrewPrefixes, fetcher: fetcher) != nil
        case .custom?: false
        }
    }

    var currentYtDlpVersion: ToolVersion? {
        versions[.ytDlp] ?? resolved[.ytDlp]?.knownVersion
    }

    /// Checks for a newer yt-dlp. The built-in copy is updated right away; for Homebrew's
    /// copy this only reports what's available, and `updateYtDlp()` runs `brew upgrade`.
    func checkForYtDlpUpdate() async {
        guard !ytDlpActivity.isBusy, let tool = resolved[.ytDlp] else { return }
        switch tool.source {
        case .builtIn:
            await updateYtDlp(automatically: false)
        case .homebrew:
            ytDlpActivity = .checking
            guard let (homebrew, formula) = Homebrew.owning(tool.url, prefixes: locator.locations.homebrewPrefixes, fetcher: fetcher) else {
                ytDlpActivity = .failed(ToolInstallError.homebrewMissing.localizedDescription)
                return
            }
            do {
                let latest = try await homebrew.latestVersion(of: formula)
                if let latest, let current = currentYtDlpVersion, latest > current {
                    ytDlpActivity = .updateAvailable(latest.description)
                } else {
                    ytDlpActivity = .upToDate
                }
            } catch {
                ytDlpActivity = .failed(error.localizedDescription)
            }
        case .custom:
            break
        }
    }

    /// Brings yt-dlp up to date from wherever it came from. Returns whether a newer version
    /// was installed.
    @discardableResult
    func updateYtDlp(automatically: Bool = false) async -> Bool {
        guard !ytDlpActivity.isBusy else { return false }
        let source = resolved[.ytDlp]?.source ?? .builtIn
        switch source {
        case .builtIn:
            return await updateBuiltInYtDlp(automatically: automatically)
        case .homebrew:
            guard let tool = resolved[.ytDlp],
                  let (homebrew, formula) = Homebrew.owning(tool.url, prefixes: locator.locations.homebrewPrefixes, fetcher: fetcher)
            else { return false }
            let before = currentYtDlpVersion
            ytDlpActivity = .downloading(nil)
            do {
                try await homebrew.upgrade(formula)
                versions[.ytDlp] = nil
                refresh()
                await loadVersions()
                let after = currentYtDlpVersion
                ytDlpActivity = after.map { $0 != before ? .updated($0.description) : .upToDate } ?? .upToDate
                if after != before { onChange?(true) }
                return after != before
            } catch {
                ytDlpActivity = .failed(error.localizedDescription)
                return false
            }
        case .custom:
            return false
        }
    }

    private func updateBuiltInYtDlp(automatically: Bool) async -> Bool {
        ytDlpActivity = .checking
        let releases = YtDlpReleases(fetcher: fetcher)
        do {
            let latest = try await releases.latest(channel)
            defaults.set(Date.now, forKey: Keys.lastUpdateCheck)
            let current = locator.builtIn(.ytDlp)?.knownVersion
            guard current.map({ latest.version > $0 }) ?? true else {
                ytDlpActivity = automatically ? .idle : .upToDate
                return false
            }
            ytDlpActivity = .downloading(nil)
            let installer = ToolInstaller(fetcher: fetcher, store: locator.store)
            let progress: @Sendable (Double) -> Void = { [weak self] fraction in
                Task { @MainActor in self?.showYtDlpProgress(fraction) }
            }
            _ = try await installer.install(.ytDlp, version: latest.version.description, archive: latest.archive, sha256: latest.sha256, progress: progress)
            ytDlpActivity = .updated(latest.version.description)
            refresh()
            return true
        } catch {
            // A failed check in the background shouldn't interrupt anyone; the next check retries.
            ytDlpActivity = automatically ? .idle : .failed(error.localizedDescription)
            return false
        }
    }

    private func showYtDlpProgress(_ fraction: Double) {
        if case .downloading = ytDlpActivity { ytDlpActivity = .downloading(fraction) }
    }
}
