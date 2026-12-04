import Foundation
import Observation
import Sparkle

/// Updates to the app itself, through Sparkle.
///
/// Only release builds know where updates come from: the release workflow sets the feed address
/// and the public signing key (`SUFeedURL`, `SUPublicEDKey`). In any other build both are empty,
/// so the updater never starts and the menu item is hidden.
@MainActor
@Observable
final class AppUpdater {
    @ObservationIgnored private let controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }

    var checksAutomatically: Bool {
        didSet { controller?.updater.automaticallyChecksForUpdates = checksAutomatically }
    }

    init(bundle: Bundle = .main) {
        let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        let configured = URL(string: feed)?.scheme == "https" && !key.isEmpty
        controller = configured
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
        checksAutomatically = controller?.updater.automaticallyChecksForUpdates ?? false
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
