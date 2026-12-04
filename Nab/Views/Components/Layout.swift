import SwiftUI

/// Shared measurements for the detail column, so the choices, the reading placeholder and the
/// action bar line up.
enum DetailLayout {
    /// A grouped form reads best at about this width. Wider windows get wider side margins
    /// instead of stretching labels and controls apart.
    static let maxContentWidth: CGFloat = 680
    static let minSideMargin: CGFloat = 20

    static func sideMargin(forWidth width: CGFloat) -> CGFloat {
        max(minSideMargin, ((width - maxContentWidth) / 2).rounded())
    }
}

extension View {
    /// Keeps a scrolling form's content at a readable width, centered in the column, while
    /// its scroll bar stays at the column's edge.
    func readableFormWidth() -> some View {
        modifier(ReadableFormWidth())
    }
}

private struct ReadableFormWidth: ViewModifier {
    @State private var margin = DetailLayout.minSideMargin

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                margin = DetailLayout.sideMargin(forWidth: width)
            }
    }
}
