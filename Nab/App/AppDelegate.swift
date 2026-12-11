import AppKit
import UserNotifications

/// Keeps downloads and the list safe at quit and brings their notifications back to the right
/// item.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var library: LibraryViewModel?
    private var terminationTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !AppEnvironment.isRunningTests else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !AppEnvironment.isRunningTests, let library else { return .terminateNow }
        if terminationTask != nil { return .terminateLater }
        let running = library.runningDownloadCount
        let waiting = library.queuedDownloadCount
        if running + waiting > 0 {
            guard confirmQuitting(running: running, waiting: waiting) else { return .terminateCancel }
        }

        // Saved before the downloads stop, so those that were running or waiting come back
        // stopped next time.
        let saving = library.saveBeforeQuitting()
        let downloads = library.items.map(\.download).filter { $0.isRunning }
        library.stopAll()

        // SIGINT and the process's exit handler need the run loop to keep moving.
        terminationTask = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(2)
            while downloads.contains(where: { $0.isRunning }), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            await saving.value
            self?.terminationTask = nil
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Asks before stopping downloads to quit.
    private func confirmQuitting(running: Int, waiting: Int) -> Bool {
        let alert = NSAlert()
        let waitingNote = waiting == 1 ? "1 download waiting to start won't start." : "\(waiting) downloads waiting to start won't start."
        if running > 0 {
            alert.messageText = running == 1 ? "Stop 1 download and quit?" : "Stop \(running) downloads and quit?"
            alert.informativeText = "Partial files are kept, so the downloads can resume next time."
                + (waiting > 0 ? " " + waitingNote : "")
        } else {
            alert.messageText = waiting == 1 ? "Quit with 1 download waiting?" : "Quit with \(waiting) downloads waiting?"
            alert.informativeText = waitingNote
        }
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard !AppEnvironment.isRunningTests,
              let value = response.notification.request.content.userInfo[DownloadAlerts.itemIDKey] as? String,
              let itemID = UUID(uuidString: value) else { return }
        let showInFinder = response.actionIdentifier == DownloadAlerts.showInFinderActionIdentifier

        await MainActor.run { [weak self] in
            guard let library = self?.library else { return }
            NSApp.activate()
            guard let item = library.items.first(where: { $0.id == itemID }) else { return }
            library.selectedItemID = itemID
            if showInFinder { item.download.revealInFinder() }
        }
    }
}
