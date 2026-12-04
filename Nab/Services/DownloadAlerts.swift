import AppKit
import SwiftUI
import UserNotifications

/// Keeps downloads visible when the window is in the background.
@MainActor
final class DownloadAlerts: NSObject {
    nonisolated static let itemIDKey = "itemID"
    nonisolated static let showInFinderActionIdentifier = "download.showInFinder"
    nonisolated static let finishedCategoryIdentifier = "download.finished"

    private weak var library: LibraryViewModel?
    private var progressTimer: Timer?
    private var authorizationTask: Task<Bool, Never>?
    private var unseenFinishedCount = 0

    func downloadStarted(in library: LibraryViewModel) {
        guard !AppEnvironment.isRunningTests else { return }
        self.library = library
        prepareNotifications()
        refreshDock()
        guard library.runningDownloadCount > 0, progressTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, target: self, selector: #selector(refreshDock), userInfo: nil, repeats: true)
        progressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func downloadEnded(_ item: MediaItemViewModel, state: DownloadViewModel.State, in library: LibraryViewModel) {
        guard !AppEnvironment.isRunningTests else { return }
        self.library = library
        refreshDock()
        guard !NSApp.isActive else { return }

        let title: String
        let body: String
        let finished: Bool
        switch state {
        case .finished:
            title = "Download Finished"
            body = item.title
            finished = true
            unseenFinishedCount += 1
            NSApp.dockTile.badgeLabel = String(unseenFinishedCount)
            NSApp.dockTile.display()
        case .failed(let error):
            title = "Download Failed"
            body = "\(item.title) — \(error.title)"
            finished = false
        case .idle, .queued, .running, .cancelled:
            return
        }

        NSApp.requestUserAttention(.informationalRequest)
        let itemID = item.id.uuidString
        Task { [weak self] in
            guard let self, await authorizationTask?.value == true, !NSApp.isActive else { return }
            postNotification(title: title, body: body, itemID: itemID, finished: finished)
        }
    }

    /// Asking here lets people see what Nab needs notifications for before macOS asks.
    private func prepareNotifications() {
        guard !AppEnvironment.isRunningTests, authorizationTask == nil else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appBecameActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )

        let center = UNUserNotificationCenter.current()
        let showInFinder = UNNotificationAction(
            identifier: Self.showInFinderActionIdentifier,
            title: "Show in Finder",
            options: [.foreground]
        )
        let finished = UNNotificationCategory(
            identifier: Self.finishedCategoryIdentifier,
            actions: [showInFinder],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([finished])
        authorizationTask = Task {
            (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
    }

    private func postNotification(title: String, body: String, itemID: String, finished: Bool) {
        guard !AppEnvironment.isRunningTests else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = [Self.itemIDKey: itemID]
        if finished { content.categoryIdentifier = Self.finishedCategoryIdentifier }
        let request = UNNotificationRequest(
            identifier: "download.\(itemID).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    @objc private func appBecameActive() {
        guard !AppEnvironment.isRunningTests else { return }
        unseenFinishedCount = 0
        NSApp.dockTile.badgeLabel = nil
        NSApp.dockTile.display()
    }

    /// The timer exists only while work is running, including while the window is hidden.
    @objc private func refreshDock() {
        guard !AppEnvironment.isRunningTests else { return }
        let running = library?.items.filter { $0.download.isRunning } ?? []
        let tile = NSApp.dockTile
        guard !running.isEmpty else {
            progressTimer?.invalidate()
            progressTimer = nil
            tile.contentView = nil
            tile.display()
            return
        }

        let known = running.compactMap { $0.download.fraction }.filter(\.isFinite)
        let fraction = known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        let icon = DownloadDockIcon(image: NSApp.applicationIconImage, fraction: fraction)
        if let host = tile.contentView as? NSHostingView<DownloadDockIcon> {
            host.rootView = icon
        } else {
            let host = NSHostingView(rootView: icon)
            host.frame = NSRect(origin: .zero, size: tile.size)
            tile.contentView = host
        }
        tile.display()
    }
}

/// A still progress bar stays legible at the Dock's smallest icon size.
private struct DownloadDockIcon: View {
    let image: NSImage
    let fraction: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.black.opacity(0.45))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: bar.size.width * min(1, max(0, fraction ?? 0)))
                    }
                    .overlay(Capsule().strokeBorder(.white.opacity(0.7), lineWidth: 1))
                }
                .frame(height: max(5, geometry.size.height * 0.075))
                .padding(.horizontal, geometry.size.width * 0.12)
                .padding(.bottom, geometry.size.height * 0.08)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Downloads in progress")
        .accessibilityValue(fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Starting")
    }
}
