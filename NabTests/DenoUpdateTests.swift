import Foundation
import Testing
@testable import Nab

/// A release in the list GitHub's API gives for `denoland/deno`.
private func denoRelease(_ tag: String, draft: Bool = false, prerelease: Bool = false, assets: [String]) -> String {
    let list = assets.map { name in
        #"{"name": "\#(name)", "browser_download_url": "\#(denoDownload(tag, name).absoluteString)"}"#
    }
    return #"{"tag_name": "\#(tag)", "draft": \#(draft), "prerelease": \#(prerelease), "assets": [\#(list.joined(separator: ", "))]}"#
}

private func denoDownload(_ tag: String, _ name: String) -> URL {
    URL(string: "https://github.com/denoland/deno/releases/download/\(tag)/\(name)")!
}

private let archiveName = DenoReleases.archiveName
private let checksumName = DenoReleases.archiveName + ".sha256sum"

struct DenoReleasesTests {
    @Test func findsTheNewestFinishedReleaseOfTheSameMajorVersion() async throws {
        let hash = String(repeating: "ab", count: 32)
        let list = "[" + [
            denoRelease("v2.9.8", assets: [archiveName, checksumName]),
            // A new major version waits for a Nab release.
            denoRelease("v3.0.0", assets: [archiveName, checksumName]),
            denoRelease("v2.10.0-rc.1", prerelease: true, assets: [archiveName, checksumName]),
            denoRelease("v2.9.12", draft: true, assets: [archiveName, checksumName]),
            // Published moments ago, and still uploading its files.
            denoRelease("v2.9.11", assets: [archiveName]),
            denoRelease("v2.9.10", assets: ["deno-x86_64-unknown-linux-gnu.zip", archiveName, checksumName]),
        ].joined(separator: ", ") + "]"
        let fetcher = StubFetcher(data: [
            DenoReleases.releasesURL: Data(list.utf8),
            denoDownload("v2.9.10", checksumName): Data("\(hash)  \(archiveName)\n".utf8),
        ])

        let release = try await DenoReleases(fetcher: fetcher).latest(major: 2)

        #expect(release == ToolRelease(version: try #require(ToolVersion("2.9.10")), archive: denoDownload("v2.9.10", archiveName), sha256: hash))
    }

    @Test func refusesAReleaseWithoutAChecksumForThisMac() async throws {
        let list = "[" + denoRelease("v2.9.10", assets: [archiveName, checksumName]) + "]"
        let fetcher = StubFetcher(data: [
            DenoReleases.releasesURL: Data(list.utf8),
            denoDownload("v2.9.10", checksumName): Data("\(String(repeating: "0", count: 64))  some-other-file.zip\n".utf8),
        ])
        await #expect(throws: ToolInstallError.missingAsset("a checksum for \(archiveName)")) {
            try await DenoReleases(fetcher: fetcher).latest(major: 2)
        }
        await #expect(throws: ToolInstallError.missingAsset(archiveName)) {
            try await DenoReleases(fetcher: fetcher).latest(major: 4)
        }
    }
}

@MainActor
struct DenoUpdateTests {
    /// A sandbox with the pinned Deno 2.9.8 already downloaded, and a network offering 2.9.9.
    private func newerDenoOnline() throws -> (ToolSandbox, StubFetcher) {
        let sandbox = try ToolSandbox()
        try sandbox.tool(at: sandbox.bundledYtDlp, printing: "2026.10.26")
        try sandbox.tool(at: sandbox.downloads.appending(path: "deno/2.9.8/deno"), printing: "deno 2.9.8 (stable, release)")
        let zip = try sandbox.archive(named: archiveName, executable: "deno", printing: "deno 2.9.9 (stable, release)")
        let list = "[" + denoRelease("v2.9.9", assets: [archiveName, checksumName]) + "]"
        let fetcher = StubFetcher(
            data: [
                DenoReleases.releasesURL: Data(list.utf8),
                denoDownload("v2.9.9", checksumName): Data("\(try Checksums.sha256(of: zip))  \(archiveName)\n".utf8),
            ],
            files: [denoDownload("v2.9.9", archiveName): zip]
        )
        return (sandbox, fetcher)
    }

    private func makeTools(_ sandbox: ToolSandbox, _ fetcher: any ToolFetching, _ store: MemorySettings) throws -> ToolsViewModel {
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest()),
            fetcher: fetcher,
            defaults: store
        )
        tools.keepsYtDlpUpdated = false
        return tools
    }

    @Test func updatesTheBuiltInDenoOnceAWeek() async throws {
        let (sandbox, fetcher) = try newerDenoOnline()
        let store = MemorySettings()
        store.set(Date.now.addingTimeInterval(-8 * 24 * 60 * 60), forKey: ToolsViewModel.Keys.lastDenoUpdateCheck)
        let tools = try makeTools(sandbox, fetcher, store)
        tools.refresh()
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))

        await tools.updateDenoIfDue()

        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.9/deno"))
        #expect(tools.javaScriptActivity == .updated("2.9.9"))
        let checked = try #require(store.object(forKey: ToolsViewModel.Keys.lastDenoUpdateCheck) as? Date)
        #expect(Date.now.timeIntervalSince(checked) < 60)
        // The older one stays, in case a download is still using it.
        #expect(FileManager.default.fileExists(atPath: sandbox.downloads.appending(path: "deno/2.9.8/deno").path))

        // Already current.
        #expect(await tools.updateDeno() == false)
    }

    @Test func waitsAWeekBetweenChecks() async throws {
        let (sandbox, fetcher) = try newerDenoOnline()
        let store = MemorySettings()
        store.set(Date.now.addingTimeInterval(-2 * 24 * 60 * 60), forKey: ToolsViewModel.Keys.lastDenoUpdateCheck)
        let tools = try makeTools(sandbox, fetcher, store)
        tools.refresh()

        await tools.updateDenoIfDue()

        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
        #expect(tools.javaScriptActivity == .idle)
    }

    @Test func doesNotDownloadDenoTwiceOnTheFirstDay() async throws {
        // First launch: Deno isn't there yet, and Deno has already released a newer one.
        let (sandbox, offered) = try newerDenoOnline()
        try FileManager.default.removeItem(at: sandbox.downloads.appending(path: "deno"))
        let pinnedURL = URL(string: "https://example.com/deno.zip")!
        let pinned = try sandbox.archive(named: "deno.zip", executable: "deno", printing: "deno 2.9.8 (stable, release)")
        var fetcher = offered
        fetcher.files[pinnedURL] = pinned
        let tools = ToolsViewModel(
            locator: ToolLocator(locations: sandbox.locations, manifest: try ToolSandbox.manifest(denoURL: pinnedURL.absoluteString, denoSHA: try Checksums.sha256(of: pinned))),
            fetcher: fetcher,
            defaults: MemorySettings()
        )
        tools.keepsYtDlpUpdated = false
        await tools.start()
        await tools.waitForSetup()
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))

        // The weekly check starts counting from the first download.
        await tools.updateDenoIfDue()
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
    }

    @Test func leavesDenoAloneWhenUpdatesAreOffOrItIsNotInUse() async throws {
        let (sandbox, fetcher) = try newerDenoOnline()
        let tools = try makeTools(sandbox, fetcher, MemorySettings())
        tools.keepsDenoUpdated = false
        tools.refresh()
        await tools.updateDenoIfDue()
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))

        // Homebrew's Node is in use, so the built-in Deno isn't worth a download.
        let node = try sandbox.homebrewTool("node", formula: "node", version: "24.1.0")
        tools.keepsDenoUpdated = true
        tools.setSource(.homebrew, for: .javaScript)
        await tools.updateDenoIfDue()
        #expect(tools.toolSet?.javaScriptRuntime == node)
        #expect(locatorDenoVersion(sandbox) == "2.9.8")
    }

    @Test func aFailedUpdateStaysQuiet() async throws {
        let (sandbox, offered) = try newerDenoOnline()
        // The release is listed, but its download fails.
        var fetcher = offered
        fetcher.files = [:]
        let tools = try makeTools(sandbox, fetcher, MemorySettings())
        tools.refresh()

        #expect(await tools.updateDeno() == false)

        #expect(tools.javaScriptActivity == .idle)
        #expect(!tools.isSettingUpJavaScript)
        #expect(tools.toolSet?.javaScriptRuntime == sandbox.downloads.appending(path: "deno/2.9.8/deno"))
    }

    private func locatorDenoVersion(_ sandbox: ToolSandbox) -> String? {
        ToolLocator(locations: sandbox.locations, manifest: nil).builtIn(.javaScript)?.knownVersion?.description
    }
}
