// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Above a finished import's grid, in marigold so it can't be taken for the card in the reader.
struct PastImportBanner: View {
    let past: PastImport
    /// Where rejects go now, which may not be where the import went.
    let destination: Destination
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Past import from \(past.cardName), \(past.started.formatted(date: .abbreviated, time: .shortened))")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("View only. Shots can't be rejected or kept, but rejects can be uploaded to \(destination.phrase).")
                    .font(.detail)
                    .opacity(0.85)
            }
            Spacer()
            if let days = past.daysLeft {
                Text(days == 0 ? "Rejects deleted today" : "Rejects kept \(days) more \(days == 1 ? "day" : "days")")
                    .font(.callout.weight(days <= 7 ? .semibold : .medium))
            }
            Button("Done", action: close)
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .help("Back to the card in the reader (Esc)")
        }
        .foregroundStyle(.marigoldBadgeText)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.marigoldBadge)
        .overlay(alignment: .bottom) { Divider() }
    }
}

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
