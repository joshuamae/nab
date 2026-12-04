import SwiftUI

/// The single main window: downloads on the left, the selected download's choices in the
/// middle, and every yt-dlp option in the inspector on the right.
struct MainWindow: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        @Bindable var library = library

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 270, max: 380)
        } detail: {
            DetailView()
                .inspector(isPresented: $library.isInspectorPresented) {
                    AllOptionsInspector()
                        .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
                }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                LinkField()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    library.isInspectorPresented.toggle()
                } label: {
                    Label("All Options", systemImage: "slider.horizontal.3")
                }
                .help("Show every yt-dlp option for the selected download (⌥⌘I)")
            }
        }
        .navigationTitle("")
        .dropDestination(for: URL.self) { urls, _ in
            urls.reduce(false) { added, url in library.addFromUser(url.absoluteString) || added }
        }
        .confirmationDialog(
            library.pendingRemoval.map { "Stop downloading “\($0.title)” and remove it?" } ?? "Stop downloading and remove it?",
            isPresented: Binding(
                get: { library.pendingRemoval != nil },
                set: { if !$0 { library.pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: library.pendingRemoval
        ) { item in
            Button("Stop and Remove", role: .destructive) {
                // Keep the confirmed item if SwiftUI has already dismissed the dialog.
                library.pendingRemoval = item
                library.confirmPendingRemoval()
            }
            Button("Cancel", role: .cancel) { library.pendingRemoval = nil }
        } message: { _ in
            Text("Partial files are kept in the download folder.")
        }
    }
}

/// The address-bar-style field in the toolbar. Return reads the link.
struct LinkField: View {
    @Environment(LibraryViewModel.self) private var library
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var library = library

        HStack(spacing: 6) {
            Image(systemName: "link")
                .foregroundStyle(library.linkProblem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .accessibilityHidden(true)
            TextField("Paste a link or a yt-dlp command", text: $library.linkText)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .accessibilityLabel("Link or yt-dlp command")
                .onSubmit {
                    if library.addFromUser(library.linkText) {
                        library.linkText = ""
                    }
                }
            if !library.linkText.isEmpty {
                Button {
                    library.linkText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help("Clear")
                .accessibilityLabel("Clear link")
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 280, idealWidth: 480, maxWidth: 560, minHeight: 28)
        .modifier(ToolbarFieldBackground())
        .onChange(of: library.linkFieldFocusRequest) { isFocused = true }
        .onChange(of: library.linkText) { library.dismissLinkProblem() }
        .onExitCommand { library.dismissLinkProblem() }
        .popover(
            isPresented: Binding(
                get: { library.linkProblem != nil },
                set: { if !$0 { library.dismissLinkProblem() } }
            ),
            arrowEdge: .bottom
        ) {
            if let problem = library.linkProblem {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text(problem)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(14)
                .frame(maxWidth: 300, alignment: .leading)
            }
        }
        .task(id: library.linkFieldFocusRequest) {
            guard library.linkProblem != nil else { return }
            do {
                try await Task.sleep(for: .seconds(4))
                library.dismissLinkProblem()
            } catch {
                // A new submission starts its own dismissal delay.
            }
        }
    }
}

/// From macOS 26 the toolbar draws a glass capsule behind every item, so a field that drew its
/// own background would show two mismatched shapes. Earlier systems get a matching capsule.
private struct ToolbarFieldBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.contentShape(Capsule())
        } else {
            content.background(.quaternary.opacity(0.6), in: Capsule())
        }
    }
}

/// Chooses what fills the middle column.
struct DetailView: View {
    @Environment(LibraryViewModel.self) private var library

    var body: some View {
        switch library.toolState {
        case .searching:
            ProgressView()
        case .missing:
            ToolsMissingView()
        case .ready:
            if let item = library.selectedItem {
                ItemDetailView(item: item)
                    .id(item.id)
            } else {
                WelcomeView()
            }
        }
    }
}
