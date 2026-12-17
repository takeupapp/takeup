// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Whether the card may come out, looking the same wherever it's said: marigold with a raised hand
/// while it has to stay in, fern with a check once it can come out.
struct CardStateView: View {
    let state: CardState
    var body: some View {
        Label {
            Text(state.sentence)
        } icon: {
            Image(systemName: state.symbol).foregroundStyle(state.tone.color)
        }
        .accessibilityElement(children: .combine)
    }
}

extension CardState.Tone {
    var color: Color {
        switch self {
        case .keep: .marigoldIcon
        case .safe: .fernIcon
        case .quiet: .secondary
        }
    }

}
