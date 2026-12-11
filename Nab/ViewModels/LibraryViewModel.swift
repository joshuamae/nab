import Foundation
import Observation

/// The window's model: the links added this session, which one is selected, and the shared
/// pieces (the tools and the option list).
@MainActor
@Observable
final class LibraryViewModel {
    enum ToolState: Equatable {
        case searching
        case ready
        case missing
    }

    private(set) var items: [MediaItemViewModel] = []
    var selectedItemID: MediaItemViewModel.ID?
    var linkText = ""
    var isInspectorPresented = false
    /// Incremented to ask the link field to take focus (File ▸ New Download).
    private(set) var linkFieldFocusRequest = 0

    let toolbox: ToolsViewModel
    let optionBrowser = OptionBrowserViewModel()
    @ObservationIgnored private let downloadAlerts = DownloadAlerts()
    @ObservationIgnored private let settings: SettingsStore
    /// Downloads waiting for a free place, oldest first.
    private var queue: [MediaItemViewModel.ID] = []
    /// Items the person asked to read and download with Nab's own yt-dlp instead of the one
    /// chosen in Settings, after it failed them.
    private var itemsUsingNabsYtDlp: Set<MediaItemViewModel.ID> = []

    /// The person's yt-dlp config file, if they have one. Nab ignores it unless they turn on
    /// `usesConfigFile`.
    private(set) var configFile: YtDlpConfigFile?
    /// Whether new links start with the config file's options (Settings ▸ Tools).
    var usesConfigFile: Bool {
        didSet { settings.set(usesConfigFile, forKey: Self.usesConfigFileKey) }
    }
    static let usesConfigFileKey = "usesYtDlpConfigFile"
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let environment: [String: String]

    /// `home` and `environment` are where to look for yt-dlp's config file; tests pass a
    /// temporary folder.
    init(
        toolbox: ToolsViewModel = ToolsViewModel(),
        settings: SettingsStore = UserDefaults.standard,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.toolbox = toolbox
        self.settings = settings
        self.home = home
        self.environment = environment
        usesConfigFile = settings.object(forKey: Self.usesConfigFileKey) as? Bool ?? false
    }

    var toolState: ToolState {
        guard toolbox.hasLoaded else { return .searching }
        return toolbox.toolSet == nil ? .missing : .ready
    }

    private var client: YtDlpClient? { toolbox.toolSet.map(YtDlpClient.init(tools:)) }

    /// The yt-dlp to use for an item: the one in use, or Nab's own once the person asked for it.
    private func client(for item: MediaItemViewModel) -> YtDlpClient? {
        if itemsUsingNabsYtDlp.contains(item.id), let tools = toolbox.toolSetWithNabsYtDlp {
            return YtDlpClient(tools: tools)
        }
        return client
    }

    // MARK: yt-dlp's config file

    /// Looks for the person's yt-dlp config file. Runs at launch and when Settings opens, so a
    /// file made since is found.
    func findConfigFile() async {
        configFile = await YtDlpConfigFile.find(home: home, environment: environment)
    }

    /// The config file's options, when the person chose to start new links with them.
    private var configCommand: PastedCommand? {
        guard usesConfigFile, let configFile, !optionBrowser.groups.isEmpty else { return nil }
        return configFile.command(options: optionBrowser.groups.flatMap(\.options))
    }

    var selectedItem: MediaItemViewModel? {
        guard let selectedItemID else { return nil }
        return items.first { $0.id == selectedItemID }
    }

    // MARK: Start-up

    func start() async {
        guard !toolbox.hasLoaded else { return }
        toolbox.onChange = { [weak self] ytDlpChanged in
            guard let self, ytDlpChanged else { return }
            Task { await self.loadOptionGroups() }
        }
        await toolbox.start()
        await findConfigFile()
        await loadOptionGroups()
        hasStarted = true
        let waiting = sentLinksWaiting
        sentLinksWaiting = []
        for links in waiting { addSent(links) }
    }

    /// Reads the option list from the yt-dlp in use. Runs again whenever yt-dlp changes, since
    /// a newer version can add options.
    private func loadOptionGroups() async {
        guard let client else {
            optionBrowser.fail("yt-dlp wasn't found.")
            return
        }
        do {
            let loaded = try await client.optionGroups()
            optionBrowser.install(loaded)
            for item in items { item.installOptionGroups(loaded) }
        } catch {
            optionBrowser.fail(error.localizedDescription)
        }
    }

    // MARK: Links

    /// Accepts http(s) links only, so pasted text can never be read as a yt-dlp option.
    nonisolated static func normalizedLink(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), host.contains(".") else { return nil }
        return url.absoluteString
    }

    /// Why the last link the person typed, pasted or dropped couldn't be read. The link field
    /// shows it; `nil` when there's nothing to say.
    private(set) var linkProblem: String?

    /// Adds a link, or a whole yt-dlp command, that came from the person. When it can't be
    /// read, says why next to the link field instead of only beeping.
    @discardableResult
    func addFromUser(_ text: String) -> Bool {
        if PastedCommand.looksLikeCommand(text) { return importCommand(text) }
        if add(link: text) {
            linkProblem = nil
            return true
        }
        reportLinkProblem(Self.linkProblem(for: text))
        return false
    }

    /// Adds the links in a pasted yt-dlp command and fills in each one's choices from the
    /// command's options once the link has been read.
    @discardableResult
    func importCommand(_ text: String) -> Bool {
        guard !optionBrowser.groups.isEmpty else {
            reportLinkProblem(optionBrowser.loadState == .loading
                ? "yt-dlp's options are still loading. Paste the command again in a moment."
                : "Nab couldn't read yt-dlp's options, so it can't read a command. Paste just the link instead.")
            return false
        }
        guard let command = PastedCommand.parse(text, options: optionBrowser.groups.flatMap(\.options)) else {
            reportLinkProblem(Self.linkProblem(for: text))
            return false
        }
        guard !command.links.isEmpty else {
            reportLinkProblem("That command has no web link in it. Add the link of the video or playlist to download.")
            return false
        }
        // Added last to first, so they're listed in the command's order with the first selected.
        for link in command.links.reversed() {
            addItem(for: link, command: command)
        }
        linkProblem = nil
        return true
    }

    private func reportLinkProblem(_ problem: String) {
        linkProblem = problem
        requestLinkFieldFocus()
    }

    func dismissLinkProblem() {
        linkProblem = nil
    }

    /// A plain-language reason that a text isn't a link Nab can read.
    static func linkProblem(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Paste or type a link first." }
        if let scheme = URL(string: trimmed)?.scheme?.lowercased(), trimmed.contains("://") {
            if scheme == "file" { return "Nab reads web links, not files." }
            if scheme != "http" && scheme != "https" { return "Nab reads web links, starting with http:// or https://." }
        }
        return "That doesn't look like a web link. Copy the address from your browser's address bar."
    }

    @discardableResult
    func add(link text: String) -> Bool {
        guard let link = Self.normalizedLink(text) else { return false }
        addItem(for: link)
        return true
    }

    /// Selects the item for a normalized link, adding it first if it's new, and fills in its
    /// choices from a pasted command and, when the person chose so, their yt-dlp config file.
    @discardableResult
    private func addItem(for link: String, command: PastedCommand? = nil) -> MediaItemViewModel {
        let config = configCommand
        // The config file's options come first, so the pasted command's win where they differ.
        let effective: PastedCommand? = switch (config, command) {
        case let (config?, command?): command.following(config)
        case let (nil, command?): command
        case let (config?, nil): config
        case (nil, nil): nil
        }
        if let existing = items.first(where: { $0.url == link }) {
            selectedItemID = existing.id
            // A link added again is left as it is, unless a command came with it.
            if command != nil, let effective { existing.fill(from: effective) }
            return existing
        }
        let item = MediaItemViewModel(url: link)
        item.download.onFinish = { [weak self, weak item] state in
            guard let self, let item else { return }
            self.downloadAlerts.downloadEnded(item, state: state, in: self)
            self.startQueuedDownloads()
        }
        items.insert(item, at: 0)
        selectedItemID = item.id
        if let effective { item.fill(from: effective) }
        analyze(item)
        return item
    }

    // MARK: Links from other apps

    /// Whether `start()` has found the tools and read yt-dlp's options.
    @ObservationIgnored private var hasStarted = false
    /// Links sent while Nab was starting (often what launched it). They wait for `start()`, so
    /// they're read with the tools and options in use, just as a pasted link is.
    @ObservationIgnored private var sentLinksWaiting: [[String]] = []

    /// Adds the link in a `nab://add?url=…` URL that a bookmarklet or another app opened. Only
    /// the link is taken (see `IncomingLink`); a URL Nab can't use says why in the link field.
    func open(_ url: URL) {
        do throws(IncomingLink.Problem) {
            addSent([try IncomingLink.link(from: url)])
        } catch {
            reportLinkProblem(error.message)
        }
    }

    /// Adds the links in text sent from the Services menu's "Download with Nab".
    func addLinks(fromService text: String) {
        let links = IncomingLink.links(inSelection: text)
        guard !links.isEmpty else {
            reportLinkProblem(IncomingLink.Problem.noLinkInSelection.message)
            return
        }
        addSent(links)
    }

    /// Adds links that `IncomingLink` has already checked, never a command or options. Only
    /// the config file, when the person chose to use it, fills in their choices.
    private func addSent(_ links: [String]) {
        guard !links.isEmpty else { return }
        guard hasStarted else {
            sentLinksWaiting.append(links)
            return
        }
        // Added last to first, so they're listed in the order sent with the first selected.
        for link in links.reversed() {
            addItem(for: link)
        }
        linkProblem = nil
    }

    func submitLinkField() {
        if addFromUser(linkText) { linkText = "" }
    }

    func requestLinkFieldFocus() {
        linkFieldFocusRequest += 1
    }

    func retry(_ item: MediaItemViewModel) {
        analyze(item)
    }

    /// Reads a link, first waiting for the checks of tools the person chose and for a Deno
    /// download it needs.
    private func analyze(_ item: MediaItemViewModel) {
        // A YouTube link is when Deno is needed, so it's also when a failed download tries again.
        if JavaScriptRuntime.isNeeded(for: item.url) { toolbox.setUpJavaScriptIfNeeded() }
        guard toolbox.hasUncheckedChoices || toolbox.isWaitingForJavaScriptRuntime else {
            read(item)
            return
        }
        Task {
            await toolbox.waitForToolChecks()
            if toolbox.isWaitingForJavaScriptRuntime { await toolbox.waitForSetup() }
            guard items.contains(where: { $0.id == item.id }) else { return }
            read(item)
        }
    }

    private func read(_ item: MediaItemViewModel) {
        guard let client = client(for: item) else { return }
        item.analyze(with: client, optionGroups: optionBrowser.groups.isEmpty ? nil : optionBrowser.groups)
    }

    /// Whether an error should offer "Update yt-dlp and Try Again": a newer yt-dlp is the likely
    /// fix, and the copy in use is one Nab may update.
    func offersYtDlpUpdate(for error: FriendlyError) -> Bool {
        error.suggestsUpdate && toolbox.canUpdateYtDlp
    }

    // MARK: Fixes offered on a failure

    /// Whether to offer "Try with Nab's yt-dlp": yt-dlp may be at fault, the copy in use is the
    /// person's own, and Nab has one. It always works without Homebrew or a Terminal.
    func offersNabsYtDlp(for error: FriendlyError, item: MediaItemViewModel) -> Bool {
        error.mayComeFromYtDlp && toolbox.toolSetWithNabsYtDlp != nil && !itemsUsingNabsYtDlp.contains(item.id)
    }

    /// Reads, or downloads, one item again with Nab's own yt-dlp. The choice in Settings stays
    /// as it is.
    func useNabsYtDlp(for item: MediaItemViewModel) {
        itemsUsingNabsYtDlp.insert(item.id)
        if case .failed = item.phase {
            retry(item)
        } else {
            startDownload(item)
        }
    }

    /// Downloads Deno, then reads the link again so YouTube shows every format.
    func getJavaScriptRuntimeAndReadAgain(_ item: MediaItemViewModel) async {
        guard await getJavaScriptRuntime(for: item) else { return }
        retry(item)
    }

    /// Downloads Deno, then downloads again with the same choices.
    func getJavaScriptRuntimeAndDownloadAgain(_ item: MediaItemViewModel) async {
        guard await getJavaScriptRuntime(for: item) else { return }
        startDownload(item)
    }

    /// Whether, after downloading Deno, there's a runtime for the item to use.
    private func getJavaScriptRuntime(for item: MediaItemViewModel) async -> Bool {
        if toolbox.toolSet?.javaScriptRuntime == nil { toolbox.setUpJavaScript() }
        await toolbox.waitForSetup()
        return toolbox.toolSet?.javaScriptRuntime != nil && items.contains { $0.id == item.id }
    }

    /// Lets the person choose a copy of FFmpeg when there's none at all.
    func chooseFFmpeg(_ url: URL) {
        toolbox.setCustomTool(url, for: .ffmpeg)
    }

    /// Updates yt-dlp, then reads the link again if a newer version was installed.
    func updateYtDlpAndRetry(_ item: MediaItemViewModel) {
        Task {
            if await toolbox.updateYtDlp() { retry(item) }
        }
    }

    /// Updates yt-dlp, then downloads again with the same choices if a newer version was
    /// installed. When yt-dlp was already current, the download stays failed and the activity
    /// line says so.
    func updateYtDlpAndDownloadAgain(_ item: MediaItemViewModel) async {
        guard await toolbox.updateYtDlp(), items.contains(where: { $0.id == item.id }) else { return }
        startDownload(item)
    }

    func remove(_ item: MediaItemViewModel) {
        item.cancelEverything()
        queue.removeAll { $0 == item.id }
        itemsUsingNabsYtDlp.remove(item.id)
        if pendingRemoval?.id == item.id { pendingRemoval = nil }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items.remove(at: index)
        if selectedItemID == item.id {
            selectedItemID = items.indices.contains(index) ? items[index].id : items.last?.id
        }
    }

    /// A downloading item the person asked to remove, waiting for them to confirm.
    var pendingRemoval: MediaItemViewModel?

    /// Removes an item the person asked to remove. A running download asks first.
    func requestRemove(_ item: MediaItemViewModel) {
        if item.download.isRunning {
            pendingRemoval = item
        } else {
            remove(item)
        }
    }

    func confirmPendingRemoval() {
        guard let item = pendingRemoval else { return }
        pendingRemoval = nil
        remove(item)
    }

    func removeFinished() {
        for item in items where item.download.state == .finished { remove(item) }
    }

    // MARK: Downloads and the queue

    var runningDownloadCount: Int {
        items.count { $0.download.isRunning }
    }

    var queuedDownloadCount: Int {
        items.count { $0.download.isQueued }
    }

    /// How many downloads run at once (Settings ▸ General). The rest wait their turn.
    var downloadLimit: Int { Preferences.downloadLimit(in: settings) }

    /// Starts a download, or queues it when as many are running as the limit allows.
    func startDownload(_ item: MediaItemViewModel) {
        guard item.canDownload, !item.download.isActive, client(for: item) != nil else { return }
        if runningDownloadCount < downloadLimit {
            launch(item)
        } else {
            item.download.enqueue()
            queue.append(item.id)
        }
    }

    /// Starts a waiting download now, whatever the limit.
    func startNow(_ item: MediaItemViewModel) {
        guard item.download.isQueued else { return }
        launch(item)
    }

    /// Stops a running download, or takes a waiting one out of the queue.
    func stopDownload(_ item: MediaItemViewModel) {
        queue.removeAll { $0 == item.id }
        item.download.cancel()
    }

    /// Items Download All would start: read, never downloaded, and with something chosen.
    var downloadableItems: [MediaItemViewModel] {
        items.filter { $0.download.state == .idle && $0.canDownload }
    }

    /// Downloads every item that hasn't been downloaded yet, top of the list first.
    func downloadAll() {
        for item in downloadableItems { startDownload(item) }
    }

    /// Empties the queue first, so stopping the running downloads doesn't start waiting ones.
    func stopAll() {
        let waiting = items.filter(\.download.isQueued)
        queue = []
        for item in waiting { item.download.cancel() }
        for item in items where item.download.isRunning { item.download.cancel() }
    }

    /// Starts waiting downloads, oldest first, while there's room. Runs whenever a download
    /// ends and when the limit changes.
    func startQueuedDownloads() {
        queue.removeAll { id in items.first { $0.id == id }?.download.isQueued != true }
        while runningDownloadCount < downloadLimit, !queue.isEmpty {
            let id = queue.removeFirst()
            guard let item = items.first(where: { $0.id == id }) else { continue }
            launch(item)
        }
    }

    /// Progress across everything running or waiting, for the sidebar. `nil` when idle.
    var queueProgress: QueueProgress? {
        let active = items.map(\.download).filter(\.isActive)
        guard !active.isEmpty else { return nil }
        let running = active.filter(\.isRunning)
        // A waiting download counts as not started, so the bar doesn't jump back when one starts.
        let done = running.reduce(0) { $0 + ($1.fraction ?? 0) }
        return QueueProgress(running: running.count, waiting: active.count - running.count, fraction: done / Double(active.count))
    }

    private func launch(_ item: MediaItemViewModel) {
        queue.removeAll { $0 == item.id }
        guard let client = client(for: item) else { return }
        item.startDownload(with: client)
        if item.download.isRunning {
            downloadAlerts.downloadStarted(in: self)
        } else if item.download.isQueued {
            // The choices no longer make a command (the link is being read again, say).
            item.download.cancel()
        }
    }
}

/// How the downloads in progress are doing together.
struct QueueProgress: Equatable {
    let running: Int
    let waiting: Int
    let fraction: Double

    var description: String {
        switch (running, waiting) {
        case (_, 0): running == 1 ? "1 downloading" : "\(running) downloading"
        case (0, _): "\(waiting) waiting"
        default: "\(running) downloading, \(waiting) waiting"
        }
    }
}
