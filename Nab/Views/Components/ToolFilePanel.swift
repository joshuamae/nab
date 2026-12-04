import AppKit

/// The open panel for choosing a tool's program, used by Settings ▸ Tools and by the failure
/// view when FFmpeg is missing.
@MainActor
enum ToolFilePanel {
    /// The program the person chose, or `nil` if they cancelled. A file that can't be run is
    /// refused with a beep.
    static func choose(_ kind: ToolKind) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose \(kind.displayName)"
        panel.message = "Choose the \(kind.displayName) program to use. Press Shift-Command-G to type a folder such as /usr/local/bin."
        panel.prompt = "Use"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            NSSound.beep()
            return nil
        }
        return url
    }
}
