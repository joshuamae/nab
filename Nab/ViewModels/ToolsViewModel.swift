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
/// downloaded on first launch, and yt-dlp (daily) and Deno (weekly) update themselves into
/// Application Support. People who
/// manage their own tools can pick Homebrew's copy or any file instead, per tool.
///
/// A choice can't break downloads: each copy in use is run once (`ToolCheck`), and one the
/// person chose that fails is set aside for the built-in copy, with a note in Settings saying why.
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
        static let keepsDenoUpdated = "keepsDenoUpdated"
        static let lastDenoUpdateCheck = "denoLastUpdateCheck"
    }

    private(set) var choices: [ToolKind: ToolChoice] = [:]
    private(set) var resolved: [ToolKind: ResolvedTool] = [:]
    /// Homebrew's copy of each tool, when it has one, for the source menus.
    private(set) var homebrewCopies: [ToolKind: ResolvedTool] = [:]
    /// What each tool in use reports with `--version`.
    private(set) var versions: [ToolKind: ToolVersion] = [:]
    /// What's wrong with a built-in tool in use that failed its check. It stays in use, since
    /// there's nothing better, and Settings shows the problem.
    private(set) var problems: [ToolKind: String] = [:]
    /// Copies the person chose that failed their check, with what's wrong. They're passed over
    /// until the person chooses again.
    private(set) var rejected: [ToolKind: [URL: String]] = [:]
    /// The copy of each tool whose check has finished.
    private(set) var checkedTools: [ToolKind: ResolvedTool] = [:]
    private(set) var toolSet: ToolSet?
    /// The tools in use with Nab's own yt-dlp in place of the person's, for "Try with Nab's
    /// yt-dlp". `nil` when Nab's yt-dlp is the one in use, or there isn't one.
    private(set) var toolSetWithNabsYtDlp: ToolSet?
    private(set) var hasLoaded = false
    private(set) var ytDlpActivity: Activity = .idle
    private(set) var javaScriptActivity: Activity = .idle

    var keepsYtDlpUpdated: Bool {
        didSet { defaults.set(keepsYtDlpUpdated, forKey: Keys.keepsYtDlpUpdated) }
    }

    /// Whether the built-in Deno is updated in the background, once a week.
    var keepsDenoUpdated: Bool {
        didSet { defaults.set(keepsDenoUpdated, forKey: Keys.keepsDenoUpdated) }
    }

    var channel: UpdateChannel {
        didSet {
            defaults.set(channel.rawValue, forKey: Keys.updateChannel)
            guard channel != oldValue else { return }
            ytDlpActivity = .idle
            // Stable leaves nightly builds aside, so switching back really goes back.
            refresh()
            // Follow the new channel now rather than at tomorrow's check.
            if hasLoaded, keepsYtDlpUpdated, resolved[.ytDlp]?.source == .builtIn {
                Task { await updateYtDlp(automatically: true) }
            }
        }
    }

    /// Called when the set of tools changes, with whether yt-dlp itself changed (which means
    /// the option list should be read again).
    @ObservationIgnored var onChange: (@MainActor (_ ytDlpChanged: Bool) -> Void)?

    @ObservationIgnored private let locator: ToolLocator
    @ObservationIgnored private let fetcher: any ToolFetching
    @ObservationIgnored private let defaults: any SettingsStore
    @ObservationIgnored private var javaScriptSetup: Task<Void, Never>?
    @ObservationIgnored private var toolCheck: Task<Void, Never>?
    @ObservationIgnored private var checksAgain = false
    /// How often, while the app is open, it looks at whether the daily yt-dlp check or the
    /// weekly Deno check is due and whether Deno still needs downloading. Hourly, so the check still happens about once a
    /// day when the app stays open, and soon after one that couldn't reach the network.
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
        keepsDenoUpdated = defaults.object(forKey: Keys.keepsDenoUpdated) as? Bool ?? true
        channel = (defaults.object(forKey: Keys.updateChannel) as? String).flatMap(UpdateChannel.init(rawValue:)) ?? .stable
        for kind in ToolKind.allCases {
            choices[kind] = ToolChoice(
                source: (defaults.object(forKey: Keys.source(kind)) as? String).flatMap(ToolSource.init(rawValue:)) ?? .builtIn,
                customPath: defaults.object(forKey: Keys.customPath(kind)) as? String
            )
        }
    }

    // MARK: Finding the tools

    /// Finds the tools, then checks them and sets up and updates the built-in ones in the
    /// background.
    func start() async {
        locator.store.removeUnfinishedDownloads()
        refresh()
        hasLoaded = true
        setUpJavaScriptIfNeeded()
        scheduleYtDlpUpdateChecks()
        scheduleToolChecks()
    }

    /// Looks for every tool again, for example after an update or a change in Settings.
    func refresh() {
        let previous = resolved
        let includesNightlies = channel == .nightly
        for kind in ToolKind.allCases {
            let skipping = Set((rejected[kind] ?? [:]).keys)
            resolved[kind] = locator.resolve(kind, choice: choice(for: kind), skipping: skipping, includesNightlies: includesNightlies)
            homebrewCopies[kind] = locator.homebrew(kind)
        }
        toolSet = locator.toolSet(for: resolved)
        if resolved[.ytDlp]?.source != .builtIn, let nabs = locator.builtIn(.ytDlp, includesNightlies: includesNightlies) {
            var tools = resolved
            tools[.ytDlp] = nabs
            toolSetWithNabsYtDlp = locator.toolSet(for: tools)
        } else {
            toolSetWithNabsYtDlp = nil
        }
        guard hasLoaded else { return }
        if previous != resolved {
            for kind in ToolKind.allCases where previous[kind] != resolved[kind] {
                versions[kind] = nil
                problems[kind] = nil
            }
            onChange?(previous[.ytDlp] != resolved[.ytDlp])
        }
        scheduleToolChecks()
    }

    func choice(for kind: ToolKind) -> ToolChoice {
        choices[kind] ?? ToolChoice()
    }

    func setSource(_ source: ToolSource, for kind: ToolKind) {
        choices[kind, default: ToolChoice()].source = source
        defaults.set(source.rawValue, forKey: Keys.source(kind))
        // A choice made again gets a fresh check, even of a copy that failed before.
        rejected[kind] = nil
        checkedTools[kind] = nil
        refresh()
        if kind == .javaScript { setUpJavaScriptIfNeeded() }
    }

    func setCustomTool(_ url: URL, for kind: ToolKind) {
        choices[kind, default: ToolChoice()].customPath = url.path
        defaults.set(url.path, forKey: Keys.customPath(kind))
        setSource(.custom, for: kind)
    }

    /// Explains why the tool in use isn't the one the person chose.
    func fallbackNote(for kind: ToolKind) -> String? {
        let chosen = choice(for: kind).source
        let tool = resolved[kind]
        guard tool?.source != chosen else { return nil }
        // While Deno downloads, its progress line already says what's happening.
        if kind == .javaScript, chosen == .builtIn, isSettingUpJavaScript { return nil }
        let replacement = tool.map { $0.source == .builtIn ? "the built-in one" : "Homebrew's" }
        if let url = chosenURL(for: kind), let problem = rejected[kind]?[url] {
            let sentence = "\(chosenName(for: kind)) \(problem)"
            return replacement.map { "\(sentence), so \($0) is used." } ?? "\(sentence)."
        }
        guard let replacement else { return nil }
        let missing = switch chosen {
        case .builtIn where kind == .javaScript: "Deno isn't downloaded yet"
        case .builtIn: "This copy of the app doesn't include \(kind.displayName)"
        case .homebrew: "Homebrew's \(kind.displayName) wasn't found"
        case .custom: "The chosen file can't be run"
        }
        return "\(missing), so \(replacement) is used."
    }

    /// The copy the person chose, when it isn't the built-in one.
    private func chosenURL(for kind: ToolKind) -> URL? {
        let choice = choice(for: kind)
        switch choice.source {
        case .builtIn: return nil
        case .homebrew: return homebrewCopies[kind]?.url
        case .custom: return choice.customPath.map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
        }
    }

    private func chosenName(for kind: ToolKind) -> String {
        switch choice(for: kind).source {
        case .builtIn:
            return "The built-in \(kind.displayName)"
        case .homebrew:
            let runtime = homebrewCopies[kind].flatMap { JavaScriptRuntime(fileName: $0.url.lastPathComponent) }
            return "Homebrew's \(kind == .javaScript ? runtime?.displayName ?? kind.displayName : kind.displayName)"
        case .custom:
            return "The chosen file"
        }
    }

    /// The version line for a tool, such as "2026.10.26" or "Deno 2.9.8".
    func versionText(for kind: ToolKind) -> String? {
        guard let version = versions[kind] ?? resolved[kind]?.knownVersion else { return nil }
        if kind == .javaScript, let name = toolSet?.javaScriptRuntimeName {
            return name.prefix(1).uppercased() + name.dropFirst() + " " + version.description
        }
        return version.description
    }

    /// Whether the check of the tool in use has finished.
    func hasChecked(_ kind: ToolKind) -> Bool {
        resolved[kind] != nil && checkedTools[kind] == resolved[kind]
    }

    // MARK: Checking the tools

    /// Whether a copy the person chose is still waiting for its check. A link waits for it, so
    /// it isn't read with a copy about to be replaced.
    var hasUncheckedChoices: Bool {
        resolved.values.contains { $0.source != .builtIn && checkedTools[$0.kind] != $0 }
    }

    /// Checks every tool in use that hasn't been checked, in the background.
    private func scheduleToolChecks() {
        guard hasLoaded else { return }
        guard toolCheck == nil else {
            checksAgain = true
            return
        }
        toolCheck = Task {
            repeat {
                checksAgain = false
                await checkTools()
            } while checksAgain
            toolCheck = nil
        }
    }

    /// Waits for the checks in progress, if any.
    func waitForToolChecks() async {
        while let check = toolCheck { await check.value }
    }

    private func checkTools() async {
        let environment = toolSet?.environment ?? [:]
        for kind in ToolKind.allCases {
            guard let tool = resolved[kind], checkedTools[kind] != tool else { continue }
            let outcome = await ToolCheck.run(tool, environment: environment)
            // Another copy came into use meanwhile; the next round checks that one.
            guard resolved[kind] == tool else { continue }
            checkedTools[kind] = tool
            switch outcome {
            case .works(let version):
                versions[kind] = version ?? tool.knownVersion
                problems[kind] = nil
            case .fails(let problem) where tool.source == .builtIn:
                versions[kind] = tool.knownVersion
                problems[kind] = problem
            case .fails(let problem):
                rejected[kind, default: [:]][tool.url] = problem
                refresh()
                if kind == .javaScript { setUpJavaScriptIfNeeded() }
            }
        }
    }

    // MARK: Deno

    /// Whether the built-in Deno should be downloaded: it's chosen and missing or older than
    /// the version this copy of Nab pins, or it's needed because no other runtime can be used.
    private var needsJavaScriptSetup: Bool {
        guard let pinned = locator.manifest.flatMap({ ToolVersion($0.deno.version) }) else { return false }
        let installed = locator.builtIn(.javaScript)?.knownVersion
        if choice(for: .javaScript).source == .builtIn {
            return installed.map { $0 < pinned } ?? true
        }
        return resolved[.javaScript] == nil && installed == nil
    }

    private(set) var isSettingUpJavaScript = false

    /// Whether reading a link should wait for Deno: it's downloading, and there's no other
    /// runtime to use meanwhile.
    var isWaitingForJavaScriptRuntime: Bool {
        isSettingUpJavaScript && resolved[.javaScript] == nil
    }

    /// Downloads Deno when it's needed and isn't already downloading. Called at launch, when
    /// the runtime choice changes, when a YouTube link is added and every hour, so a download
    /// that failed (offline at first launch, say) mends itself.
    func setUpJavaScriptIfNeeded() {
        guard javaScriptSetup == nil, needsJavaScriptSetup else { return }
        setUpJavaScript()
    }

    /// Downloads the pinned Deno for this Mac's processor, checked against the SHA-256 in the
    /// app's own list of tools.
    func setUpJavaScript() {
        guard let deno = locator.manifest?.deno else { return }
        let download = deno.forThisMac
        installDeno(deno.version, archive: download.url, sha256: download.sha256, quietly: false)
    }

    /// Downloads and installs a Deno, unless one is already downloading. A quiet install (the
    /// weekly update) goes back to idle if it fails, instead of showing the failure, and the
    /// next round tries again. Returns whether the download started.
    @discardableResult
    private func installDeno(_ version: String, archive: URL, sha256: String, quietly: Bool) -> Bool {
        guard javaScriptSetup == nil else { return false }
        let installer = ToolInstaller(fetcher: fetcher, store: locator.store)
        isSettingUpJavaScript = true
        javaScriptActivity = .downloading(nil)
        let progress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.showJavaScriptProgress(fraction) }
        }
        javaScriptSetup = Task {
            do {
                _ = try await installer.install(.javaScript, version: version, archive: archive, sha256: sha256, progress: progress)
                javaScriptActivity = .updated(version)
                // Just installed, so the weekly check can wait a week; a new Mac doesn't
                // download Deno twice on its first day.
                defaults.set(Date.now, forKey: Keys.lastDenoUpdateCheck)
            } catch {
                javaScriptActivity = quietly ? .idle : .failed(error.localizedDescription)
            }
            isSettingUpJavaScript = false
            javaScriptSetup = nil
            refresh()
        }
        return true
    }

    private func showJavaScriptProgress(_ fraction: Double) {
        if case .downloading = javaScriptActivity { javaScriptActivity = .downloading(fraction) }
    }

    /// Waits for a Deno download in progress, so a YouTube link isn't read without it.
    func waitForSetup() async {
        await javaScriptSetup?.value
    }

    /// The weekly Deno check, when the built-in Deno is in use and kept updated. A check that
    /// fails leaves it due, so the next round tries again.
    func updateDenoIfDue() async {
        guard keepsDenoUpdated, resolved[.javaScript]?.source == .builtIn,
              isDue(Keys.lastDenoUpdateCheck, every: 7 * 24 * 60 * 60) else { return }
        await updateDeno()
    }

    /// Installs Deno's newest release within the major version this copy of Nab pins, checked
    /// against the SHA-256 Deno publishes with it, when it's newer than the built-in Deno.
    /// Returns whether a newer Deno was installed.
    @discardableResult
    func updateDeno() async -> Bool {
        guard javaScriptSetup == nil,
              let major = locator.manifest.flatMap({ ToolVersion($0.deno.version) })?.components.first else { return false }
        do {
            let latest = try await DenoReleases(fetcher: fetcher).latest(major: major)
            defaults.set(Date.now, forKey: Keys.lastDenoUpdateCheck)
            if let current = locator.builtIn(.javaScript)?.knownVersion, latest.version <= current { return false }
            guard installDeno(latest.version.description, archive: latest.archive, sha256: latest.sha256, quietly: true) else { return false }
            await waitForSetup()
            return locator.builtIn(.javaScript)?.knownVersion == latest.version
        } catch {
            return false
        }
    }

    // MARK: Updating yt-dlp

    private var isDueForUpdateCheck: Bool {
        isDue(Keys.lastUpdateCheck, every: 24 * 60 * 60)
    }

    /// Whether more than `interval` seconds have passed since the check saved under `key`, or
    /// it never ran.
    private func isDue(_ key: String, every interval: TimeInterval) -> Bool {
        guard let last = defaults.object(forKey: key) as? Date else { return true }
        return Date.now.timeIntervalSince(last) > interval
    }

    /// Runs the daily yt-dlp check and the weekly Deno check now if they're due, then looks
    /// again every `updateCheckPollInterval` for as long as the app is open, so an app left
    /// open for days still updates them. Each round also retries a Deno download that failed.
    private func scheduleYtDlpUpdateChecks() {
        guard updateSchedule == nil else { return }
        let interval = updateCheckPollInterval
        // Holds `self` only while checking, so the schedule never keeps the model alive.
        updateSchedule = Task { [weak self] in
            repeat {
                await self?.updateYtDlpIfDue()
                await self?.updateDenoIfDue()
                try? await Task.sleep(for: interval)
                self?.setUpJavaScriptIfNeeded()
            } while self != nil && !Task.isCancelled
        }
    }

    /// The daily check, when the person keeps yt-dlp updated and the last check was more than
    /// a day ago. The built-in yt-dlp is updated in the background; for Homebrew's copy Nab only
    /// looks, and offers Update with Homebrew. A check that fails leaves it due, so the next one
    /// tries again.
    func updateYtDlpIfDue() async {
        guard keepsYtDlpUpdated, isDueForUpdateCheck, let source = resolved[.ytDlp]?.source else { return }
        switch source {
        case .builtIn: await updateYtDlp(automatically: true)
        case .homebrew: await checkHomebrewYtDlp(automatically: true)
        case .custom: break
        }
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
        case .builtIn: await updateYtDlp(automatically: false)
        case .homebrew: await checkHomebrewYtDlp(automatically: false)
        case .custom: break
        }
    }

    /// Asks Homebrew's public API whether it has a newer yt-dlp. It never runs brew, which
    /// changes the person's system, so updating stays a click on Update with Homebrew.
    private func checkHomebrewYtDlp(automatically: Bool) async {
        guard !ytDlpActivity.isBusy, let tool = resolved[.ytDlp], tool.source == .homebrew else { return }
        guard let (homebrew, formula) = Homebrew.owning(tool.url, prefixes: locator.locations.homebrewPrefixes, fetcher: fetcher) else {
            if !automatically { ytDlpActivity = .failed(ToolInstallError.homebrewMissing.localizedDescription) }
            return
        }
        ytDlpActivity = .checking
        do {
            let latest = try await homebrew.latestVersion(of: formula)
            defaults.set(Date.now, forKey: Keys.lastUpdateCheck)
            if let latest, let current = currentYtDlpVersion, latest > current {
                ytDlpActivity = .updateAvailable(latest.description)
            } else {
                ytDlpActivity = automatically ? .idle : .upToDate
            }
        } catch {
            ytDlpActivity = automatically ? .idle : .failed(error.localizedDescription)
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
                // The upgraded copy gets a fresh check, even if the old one failed it.
                versions[.ytDlp] = nil
                checkedTools[.ytDlp] = nil
                rejected[.ytDlp] = nil
                refresh()
                await waitForToolChecks()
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
            let current = locator.builtIn(.ytDlp, includesNightlies: channel == .nightly)?.knownVersion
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
