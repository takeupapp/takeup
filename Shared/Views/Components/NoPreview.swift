import SwiftUI

/// Stands in for a shot this device can't show, which is imported like any other.
struct NoPreview: View {
    let item: MediaItem

    var body: some View {
        ViewThatFits {
            VStack(spacing: 6) {
                icon.font(.largeTitle)
                Text(item.displayFile.url.lastPathComponent).font(.callout.weight(.medium))
                Text("No preview").font(.caption).foregroundStyle(.white.opacity(0.7))
            }
            .lineLimit(1)
            .padding(8)
            icon
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.2))
    }

    private var icon: some View {
        Image(systemName: item.kind == .video ? "video" : "photo").accessibilityHidden(true)
    }
}
