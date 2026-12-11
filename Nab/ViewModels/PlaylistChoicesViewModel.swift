import Foundation
import Observation

/// Choices for a playlist. A flat playlist report has no per-video formats, so quality is a
/// ceiling that each video meets as closely as it can, not a promise.
@MainActor
@Observable
final class PlaylistChoicesViewModel {
    static let ceilings: [Int?] = [nil, 2160, 1440, 1080, 720, 480, 360]

    let entries: [PlaylistEntry]
    /// Whether every entry is a playlist itself, as on a channel's Playlists tab. Each one
    /// that's included is downloaded in full.
    let containsPlaylists: Bool
    var selectedIDs: Set<String>
    var kind: DownloadKind = .videoAndAudio
    var maxHeight: Int? = 1080
    var container: Container = Preferences.defaultContainer
    var audioOutput: AudioOutput = .original

    init(entries: [PlaylistEntry]) {
        self.entries = entries
        self.containsPlaylists = !entries.isEmpty && entries.allSatisfy(\.isPlaylist)
        self.selectedIDs = Set(entries.map(\.id))
    }

    /// "3 videos", "1 playlist", or "5 items" when the list mixes both.
    func count(_ count: Int) -> String {
        let (one, many) = containsPlaylists
            ? ("playlist", "playlists")
            : (entries.contains(where: \.isPlaylist) ? ("item", "items") : ("video", "videos"))
        return "\(count) \(count == 1 ? one : many)"
    }

    var allSelected: Bool { selectedIDs.count == entries.count }

    func selectAll() { selectedIDs = Set(entries.map(\.id)) }
    func selectNone() { selectedIDs = [] }

    func binding(for entry: PlaylistEntry) -> Bool {
        selectedIDs.contains(entry.id)
    }

    func toggle(_ entry: PlaylistEntry) {
        if selectedIDs.contains(entry.id) { selectedIDs.remove(entry.id) } else { selectedIDs.insert(entry.id) }
    }

    static func ceilingName(_ height: Int?) -> String {
        guard let height else { return "Best available" }
        return "Up to " + QualityTier(height: height).name
    }

    /// `-I` value: 1-based positions, with runs collapsed ("1-3,7").
    var playlistItems: String? {
        guard !allSelected else { return nil }
        let positions = entries.enumerated().filter { selectedIDs.contains($0.element.id) }.map { $0.offset + 1 }
        var parts: [String] = []
        var index = 0
        while index < positions.count {
            var end = index
            while end + 1 < positions.count, positions[end + 1] == positions[end] + 1 { end += 1 }
            parts.append(end > index ? "\(positions[index])-\(positions[end])" : "\(positions[index])")
            index = end + 1
        }
        return parts.joined(separator: ",")
    }

    var formatSelector: String {
        kind == .audioOnly ? "ba/b" : (kind == .videoOnly ? "bv*" : "bv*+ba/b")
    }

    /// Sort order that respects the ceiling and prefers codecs the container takes as they are.
    var formatSort: String? {
        guard kind != .audioOnly else { return nil }
        var fields: [String] = []
        if let maxHeight { fields.append("res:\(maxHeight)") }
        switch container {
        case .mp4, .mov: fields += ["vcodec:h264", "acodec:aac"]
        case .webm: fields += ["vcodec:vp9", "acodec:opus"]
        case .mkv: break
        }
        return fields.isEmpty ? nil : fields.joined(separator: ",")
    }

    // MARK: Between launches

    /// The choices as Nab saves them between launches.
    var saved: SavedPlaylistChoices {
        SavedPlaylistChoices(
            selectedIDs: allSelected ? nil : entries.map(\.id).filter(selectedIDs.contains),
            kind: kind,
            maxHeight: maxHeight,
            container: container,
            audioOutput: audioOutput
        )
    }

    /// Puts back choices saved at the last launch. Entries no longer in the playlist are
    /// left out; when every entry was included, entries added since are included too.
    func restore(_ saved: SavedPlaylistChoices) {
        if let ids = saved.selectedIDs {
            selectedIDs = Set(ids).intersection(entries.map(\.id))
        } else {
            selectAll()
        }
        kind = saved.kind
        maxHeight = saved.maxHeight
        container = saved.container
        audioOutput = saved.audioOutput
    }

    var summary: String {
        let videos = count(selectedIDs.count)
        switch kind {
        case .audioOnly:
            return "\(videos) · audio \(audioOutput == .original ? "as served" : audioOutput.displayName)"
        case .videoAndAudio, .videoOnly:
            return "\(videos) · \(Self.ceilingName(maxHeight).lowercased()) · \(container.rawValue.uppercased())"
        }
    }
}
