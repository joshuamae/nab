import Foundation
import os

/// Keeps the download list in a file between launches:
/// `~/Library/Application Support/Nab/download-list.json`.
///
/// Reading and writing happen off the main actor. A file Nab can't read (damaged, or written
/// by a newer Nab in a layout this one doesn't know) is set aside as
/// `download-list.unreadable.json`, so the list starts empty without losing it. A file that
/// can't be opened at all, or set aside, is left where it is and never saved over.
struct DownloadListStore: Sendable {
    let file: URL

    static var standard: DownloadListStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return DownloadListStore(file: support.appending(path: "Nab/download-list.json"))
    }

    /// Where an unreadable file is moved.
    var setAsideFile: URL {
        file.deletingLastPathComponent().appending(path: "download-list.unreadable.json")
    }

    private static let log = Logger(subsystem: "com.joshuamae.nab", category: "DownloadList")

    /// The saved list, without the files that are no longer there. Empty when nothing was
    /// saved yet, or when the file couldn't be read and was set aside. `nil` when the file is
    /// there but couldn't be opened or set aside: it may still hold the list, so it must not be
    /// saved over.
    @concurrent
    func load() async -> SavedDownloadList? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return SavedDownloadList()
        } catch {
            Self.log.error("The download list couldn't be opened, so it won't be saved over: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        do {
            return try Self.decode(data).keepingFiles { FileManager.default.fileExists(atPath: $0) }
        } catch {
            do {
                try setAside()
            } catch let setAsideError {
                Self.log.error("The download list couldn't be read or set aside, so it won't be saved over: \(String(describing: error), privacy: .public); \(setAsideError.localizedDescription, privacy: .public)")
                return nil
            }
            Self.log.error("The download list couldn't be read, so it was set aside: \(String(describing: error), privacy: .public)")
            return SavedDownloadList()
        }
    }

    /// Writes the list in place of the last one, all at once, so a crash never leaves half a file.
    @concurrent
    func save(_ list: SavedDownloadList) async throws {
        let data = try Self.encode(list)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Saves, noting a failure in the log: there's nothing the person could do about it, and
    /// the list is still in the window.
    func saveLoggingFailure(_ list: SavedDownloadList) async {
        do {
            try await save(list)
        } catch {
            Self.log.error("The download list couldn't be saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func setAside() throws {
        try? FileManager.default.removeItem(at: setAsideFile)
        try FileManager.default.moveItem(at: file, to: setAsideFile)
    }

    // MARK: The file's layout

    enum ReadError: Error, Equatable {
        /// Written in a layout this version of Nab doesn't know, by a newer Nab or a much older one.
        case unknownVersion(Int)
    }

    static func encode(_ list: SavedDownloadList) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(list)
    }

    /// Reads a saved list by its version. A later layout adds a case here that reads the older
    /// one and converts it; a layout that can't be converted falls to `unknownVersion`.
    static func decode(_ data: Data) throws -> SavedDownloadList {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: data)
        switch header.version {
        case SavedDownloadList.currentVersion:
            return try decoder.decode(SavedDownloadList.self, from: data)
        default:
            throw ReadError.unknownVersion(header.version)
        }
    }
}
