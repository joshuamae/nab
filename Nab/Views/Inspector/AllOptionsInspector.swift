import SwiftUI

/// Everything else: every option the installed yt-dlp has, grouped as its help groups them,
/// searchable, and applied to the selected download.
struct AllOptionsInspector: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        let browser = library.optionBrowser
        let item = library.selectedItem
        let advanced = item?.phase == .ready ? item?.advanced : nil
        switch browser.loadState {
        case .loading:
            ProgressView("Reading yt-dlp's options…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView(
                "Options Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        case .loaded:
            OptionBrowser(browser: browser, advanced: advanced)
        }
    }
}

private struct OptionBrowser: View {
    @Bindable var browser: OptionBrowserViewModel
    let advanced: AdvancedOptionsViewModel?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                SearchField(text: $browser.searchText, prompt: "Search \(browser.optionCount) options")
                if let advanced {
                    ChangedOptionsBar(advanced: advanced)
                } else {
                    Label("Read a video to set options for it.", systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            if browser.visibleGroups.isEmpty {
                ContentUnavailableView.search(text: browser.searchText)
            } else {
                List {
                    ForEach(browser.visibleGroups) { group in
                        Section(isExpanded: expansion(for: group)) {
                            ForEach(group.options) { option in
                                OptionRow(option: option, entry: advanced?.entry(for: option))
                            }
                        } header: {
                            HStack {
                                Text(group.name)
                                Spacer()
                                Text("\(group.options.count)")
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }

    /// Groups start expanded; searching always shows the matches.
    private func expansion(for group: YtDlpOptionGroup) -> Binding<Bool> {
        Binding(
            get: { !browser.searchText.isEmpty || !browser.collapsedGroups.contains(group.id) },
            set: { expanded in
                if expanded { browser.collapsedGroups.remove(group.id) } else { browser.collapsedGroups.insert(group.id) }
            }
        )
    }
}

/// How many options are set for this download, with a way to clear them.
private struct ChangedOptionsBar: View {
    let advanced: AdvancedOptionsViewModel

    var body: some View {
        let count = advanced.activeEntries.count
        HStack {
            Text(count == 0 ? "Nothing changed from yt-dlp's defaults" : (count == 1 ? "1 option set" : "\(count) options set"))
                .font(.callout)
                .foregroundStyle(count == 0 ? .secondary : .primary)
            Spacer()
            if count > 0 {
                Button("Reset All") { advanced.resetAll() }
                    .buttonStyle(.link)
                    .controlSize(.small)
            }
        }
    }
}

/// One option, with controls only after a video has been read.
private struct OptionRow: View {
    let option: YtDlpOption
    let entry: OptionEntry?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(option.displaySpec)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .foregroundStyle(entry?.isActive == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                if let entry, !option.takesValue, !option.exitsWithoutDownloading {
                    @Bindable var entry = entry
                    Toggle(option.flag, isOn: $entry.isOn)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }
            }
            Text(option.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(option.summary)
            if let entry, option.takesValue, !option.exitsWithoutDownloading {
                @Bindable var entry = entry
                Group {
                    if option.isSecret {
                        SecureField(option.metavar ?? "Value", text: $entry.value)
                    } else {
                        TextField(option.metavar ?? "Value", text: $entry.value)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .controlSize(.small)
                .accessibilityLabel(option.flag)
            }
            OptionNotes(option: option)
        }
        .padding(.vertical, 4)
    }
}

private struct OptionNotes: View {
    let option: YtDlpOption

    var body: some View {
        if option.exitsWithoutDownloading {
            note("Prints information and quits, so it isn't used for downloads.", "nosign")
        } else if OptionBrowserViewModel.plumbingFlags.contains(option.flag) {
            note("The app uses this to follow progress. Changing it may hide progress.", "exclamationmark.triangle")
        } else if OptionBrowserViewModel.everydayFlags.contains(option.flag) {
            note("Also set by the choices in the main form. A value here wins.", "arrow.triangle.branch")
        }
    }

    /// Sidebar-style lists limit their rows' text to one line, so the note lifts that limit.
    private func note(_ text: String, _ symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
            Text(text)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
