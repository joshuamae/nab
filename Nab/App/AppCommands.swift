import AppKit
import SwiftUI

/// Menu bar commands. Every action in the window is also reachable from the menus, with the
/// shortcuts Mac users expect.
struct AppCommands: Commands {
    let library: LibraryViewModel
    let updater: AppUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
            }
        }

        CommandGroup(replacing: .newItem) {
            Button("New Download…") { library.requestLinkFieldFocus() }
                .keyboardShortcut("n")
            Button("Open Location…") { library.requestLinkFieldFocus() }
                .keyboardShortcut("l")
            Button("Add Link from Clipboard") {
                library.addFromUser(NSPasteboard.general.string(forType: .string) ?? "")
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
        }

        CommandGroup(after: .sidebar) {
            Button(library.isInspectorPresented ? "Hide All Options" : "Show All Options") {
                library.isInspectorPresented.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
        }

        CommandMenu("Download") {
            let item = library.selectedItem
            let isReady = item?.phase == .ready
            let isActive = item?.download.isActive == true

            Button("Download") { if let item { library.startDownload(item) } }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(item?.canDownload != true || isActive)
            Button("Stop") { if let item { library.stopDownload(item) } }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!isActive)
            Button("Download All") { library.downloadAll() }
                .keyboardShortcut(.return, modifiers: [.command, .option])
                .disabled(library.downloadableItems.isEmpty)
            Button("Stop All") { library.stopAll() }
                .keyboardShortcut(".", modifiers: [.command, .option])
                .disabled(library.queueProgress == nil)

            Divider()

            Button("Show in Finder") { item?.download.revealInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(item?.download.files.isEmpty ?? true)
            Button("Copy Command") { item?.copyCommand() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!isReady)
            Button("Copy Link") { item?.copyLink() }
                .disabled(item == nil)

            Divider()

            Button("Read Video Again") { if let item { library.retry(item) } }
                .keyboardShortcut("r")
                .disabled(item == nil || isActive)
            Button("Remove from List") { if let item { library.requestRemove(item) } }
                .keyboardShortcut(.delete)
                .disabled(item == nil)
        }
    }
}
