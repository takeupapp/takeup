// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The ask for a tip, as a last line under the day's imports rather than anything to dismiss. See `SupportAsk`.
struct SupportAskRow: View {
    /// On the iPhone and iPad, where the App Store takes tips only through In-App Purchase.
    let showTips: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Takeup is free and made by one person.")
                .foregroundStyle(.secondary)
                // The Mac's sidebar lists cut each text to one line otherwise.
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: support) {
                Label(Self.title, systemImage: "cup.and.saucer")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
        }
        .font(.detail)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    #if os(macOS)
    private static let title = "Buy Me a Coffee"

    private func support() {
        openURL(AboutSettings.supportURL)
        SupportAsk.shared.tipped()
    }
    #else
    private static let title = "Leave a Tip"

    private func support() { showTips() }
    #endif
}
