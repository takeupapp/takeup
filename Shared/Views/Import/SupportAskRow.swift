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
            Text(Self.pitch)
                .foregroundStyle(.secondary)
                // The Mac's sidebar lists cut each text to one line otherwise.
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: support) {
                // A label's icon stands a list row's width from its title here.
                HStack(spacing: 5) {
                    Image(systemName: "cup.and.saucer").accessibilityHidden(true)
                    Text(Self.title)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Color.accentColor)
            // Free, for anyone who can't tip now. Following it isn't a tip, so the asking goes on.
            Button { openURL(AboutSettings.repoURL) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "star").accessibilityHidden(true)
                    Text("Or Star Takeup on GitHub")
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .font(.detail)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    #if os(macOS)
    static let pitch = "👋 Takeup is a hobby project I work on in my spare time. Every coffee goes a long way toward keeping it maintained."
    private static let title = "Buy Me a Coffee"

    private func support() {
        openURL(AboutSettings.supportURL)
        SupportAsk.shared.tipped()
    }
    #else
    static let pitch = "👋 Takeup is a hobby project I work on in my spare time. Every tip goes a long way toward keeping it maintained."
    private static let title = "Leave a Tip"

    private func support() { showTips() }
    #endif
}
