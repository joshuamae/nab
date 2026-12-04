import AppKit
import SwiftUI

/// Keeps the reading and download controls aligned with the detail form.
struct BottomBar<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26, *) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .frame(maxWidth: DetailLayout.maxContentWidth + 40)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        } else {
            VStack(spacing: 0) {
                Divider()
                content
                    .frame(maxWidth: DetailLayout.maxContentWidth, alignment: .leading)
                    .padding(.horizontal, DetailLayout.minSideMargin)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
            }
            .background(.bar)
        }
    }
}

/// Makes yt-dlp's original message easy to read and share.
struct ErrorDetailsView: View {
    let details: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ScrollView {
                Text(details)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 220)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))

            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(details, forType: .string)
            }
            .controlSize(.small)
            .accessibilityLabel("Copy yt-dlp's message")
        }
        .padding(12)
        .frame(width: 460)
    }
}

/// A video thumbnail with a quiet placeholder while it loads or when there is none.
struct ThumbnailView: View {
    let url: URL?
    var cornerRadius: CGFloat = 6

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "play.rectangle")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

struct BadgeView: View {
    let badge: MediaSummary.Badge

    var body: some View {
        Text(badge.text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
    }

    private var foreground: Color {
        switch badge.tone {
        case .neutral: .secondary
        case .accent: .accentColor
        case .live: .white
        }
    }

    private var background: Color {
        switch badge.tone {
        case .neutral: Color.secondary.opacity(0.12)
        case .accent: Color.accentColor.opacity(0.14)
        case .live: .red
        }
    }
}

/// A secondary line of explanation under a control, with an optional symbol.
struct Caption: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            Text(text).foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Header for a selected video or playlist.
struct MediaHeader: View {
    let summary: MediaSummary

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ThumbnailView(url: summary.thumbnailURL, cornerRadius: 8)
                .frame(width: 192, height: 108)
            VStack(alignment: .leading, spacing: 6) {
                Text(summary.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                if !summary.byline.isEmpty {
                    Text(summary.byline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                FlowLayout(spacing: 5) {
                    ForEach(summary.badges, id: \.self) { badge in
                        BadgeView(badge: badge)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

/// Lays out badges left to right, wrapping onto new lines as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    /// Space between lines; `spacing` when `nil`.
    var lineSpacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = arrange(subviews, width: proposal.width)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    /// Frames for each subview, left to right, starting a new line when the next one won't fit.
    /// Each subview is offered the full width, so one too long for a line wraps inside itself.
    private func arrange(_ subviews: Subviews, width: CGFloat?) -> [CGRect] {
        let limit = width ?? .infinity
        let offer = ProposedViewSize(width: width, height: nil)
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(offer)
            if x > 0, x + size.width > limit {
                x = 0
                y += lineHeight + (lineSpacing ?? spacing)
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}
