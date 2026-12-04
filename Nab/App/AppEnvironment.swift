import Foundation

enum AppEnvironment {
    /// True when the app is only hosting unit tests. Xcode launches the app to load the test
    /// bundle, and the app's own startup would then download tools and check for updates.
    static let isRunningTests = ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("XCTest") }
}
