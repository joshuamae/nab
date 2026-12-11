import SwiftUI

@main
struct NabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = LibraryViewModel()
    @State private var updater = AppUpdater()

    var body: some Scene {
        Window("Nab", id: "main") {
            MainWindow()
                .environment(library)
                // nab://add?url=… from a bookmarklet or another app. Links that arrive while
                // Nab is starting wait in the library until it's ready.
                .onOpenURL { library.open($0) }
                .task {
                    guard !AppEnvironment.isRunningTests else { return }
                    appDelegate.library = library
                    await library.start()
                }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified)
        .commands { AppCommands(library: library, updater: updater) }

        Settings {
            SettingsView()
                .environment(library)
                .environment(updater)
        }
    }
}
