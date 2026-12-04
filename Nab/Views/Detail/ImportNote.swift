import SwiftUI

/// What became of a pasted yt-dlp command: shown above the choices it filled in, until the
/// person dismisses it.
struct ImportNoteSection: View {
    @Environment(LibraryViewModel.self) private var library
    let item: MediaItemViewModel
    let report: ImportReport

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Label(heading, systemImage: report.origin == .configFile ? "doc.text" : "terminal")
                        .font(.headline)
                    Spacer()
                    Button("Dismiss") { item.dismissImportReport() }
                        .buttonStyle(.link)
                        .controlSize(.small)
                }

                if !report.inAllOptions.isEmpty {
                    ImportNoteGroup(title: "Set in All Options") {
                        Text(report.inAllOptions.joined(separator: "\n"))
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Button("Show All Options") { library.isInspectorPresented = true }
                            .buttonStyle(.link)
                            .controlSize(.small)
                    }
                }

                ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                    Caption(text: note, systemImage: "info.circle")
                }

                if !report.leftOut.isEmpty {
                    ImportNoteGroup(title: "Left out") {
                        ForEach(Array(report.leftOut.enumerated()), id: \.offset) { _, part in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(part.words)
                                    .font(.callout.monospaced())
                                    .textSelection(.enabled)
                                Text(part.reason)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !report.notUnderstood.isEmpty {
                    ImportNoteGroup(title: "Not understood") {
                        Text(report.notUnderstood.joined(separator: "  "))
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Text("These aren't web links or options this version of yt-dlp has.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
        }
    }

    private var heading: String {
        let source = switch report.origin {
        case .pasted: "the pasted command"
        case .configFile: "your yt-dlp config file"
        case .configFileAndPasted: "your yt-dlp config file and the pasted command"
        }
        return report.isClean ? "Filled in from \(source)" : "Filled in from \(source), with some differences"
    }
}

private struct ImportNoteGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}
