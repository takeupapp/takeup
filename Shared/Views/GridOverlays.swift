import SwiftUI

/// Above a finished import's grid, in marigold so it can't be taken for the card in the reader.
struct PastImportBanner: View {
    let past: PastImport
    /// Where rejects go now, which may not be where the import went.
    let destination: Destination
    let close: () -> Void

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            if sizeClass == .compact { stacked } else { inLine }
            #else
            inLine
            #endif
        }
        .foregroundStyle(.marigoldBadgeText)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.marigoldBadge)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var inLine: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text("Past import from \(past.cardName), \(when)")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                detail
            }
            Spacer()
            daysLeft
            doneButton
        }
    }

    /// For an iPad's narrow split view, where one line left each part a sliver to wrap in.
    private var stacked: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 0) {
                    Text("Past Import")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("\(past.cardName) · \(past.started.formatted(.dateTime.month().day().hour().minute()))")
                        .font(.subheadline)
                }
                Spacer(minLength: 0)
                doneButton
            }
            detail
            daysLeft
        }
    }

    private var when: String { past.started.formatted(date: .abbreviated, time: .shortened) }

    private var icon: some View {
        Image(systemName: "clock.arrow.circlepath")
            .font(.title2)
            .accessibilityHidden(true)
    }

    private var detail: some View {
        Text("View only. Shots can't be rejected or kept, but rejects can be uploaded to \(destination.phrase).")
            .font(.detail)
            .opacity(0.85)
    }

    @ViewBuilder
    private var daysLeft: some View {
        if let days = past.daysLeft {
            Text(Self.daysLeft(days))
                .font(.callout.weight(days <= 7 ? .semibold : .medium))
        }
    }

    static func daysLeft(_ days: Int) -> String {
        days == 0 ? "Rejects deleted today" : "Rejects kept \(days) more \(days == 1 ? "day" : "days")"
    }

    private var doneButton: some View {
        Button("Done", action: close)
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .help("Back to the card in the reader (Esc)")
    }
}

#if os(iOS)
/// The iPhone's banner, in the glass above the tabs, as the grid has no room for one over it.
struct PastImportAccessory: View {
    let past: PastImport
    let close: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.marigold)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                // Beside the shrunken tab bar there's room for less than the date.
                Text(placement == .inline ? "Past Import" : "Past Import · \(past.started.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.subheadline.weight(.semibold))
                Text(placement == .inline ? "View only" : ["View only", past.daysLeft.map(PastImportBanner.daysLeft)].compactMap(\.self).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Button("Done", action: close)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}
#endif

/// Its own view, so redrawing the rectangle on every mouse move doesn't rebuild the window's.
struct MarqueeView: View {
    let session: CardSession

    var body: some View {
        if let marquee = session.marquee {
            Rectangle()
                .fill(Color.lake.opacity(0.15))
                .stroke(Color.lake.opacity(0.8), lineWidth: 1)
                .frame(width: marquee.width, height: marquee.height)
                .position(x: marquee.midX, y: marquee.midY)
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }
    }
}
