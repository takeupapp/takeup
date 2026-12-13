// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A short status in a capsule, such as "On NAS" or "Keeper".
struct StatusBadge: View {
    enum Tone {
        case fern, marigold, lake

        var fill: Color {
            switch self {
            case .fern: .fernBadge
            case .marigold: .marigoldBadge
            case .lake: .lakeBadge
            }
        }

        var text: Color {
            switch self {
            case .fern: .fernBadgeText
            case .marigold: .marigoldBadgeText
            case .lake: .lakeBadgeText
            }
        }
    }

    let title: Text
    let tone: Tone

    init(_ title: LocalizedStringKey, tone: Tone) {
        self.title = Text(title)
        self.tone = tone
    }

    init(_ title: some StringProtocol, tone: Tone) {
        self.title = Text(title)
        self.tone = tone
    }

    var body: some View {
        title
            .font(.caption.weight(.semibold))
            .foregroundStyle(tone.text)
            .padding(.horizontal, 9)
            .padding(.vertical, 2)
            .background(tone.fill, in: Capsule())
    }
}
