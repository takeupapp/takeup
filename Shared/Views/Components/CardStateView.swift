// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Whether the card may come out, looking the same wherever it's said: marigold with a raised hand
/// while it has to stay in, fern with a check once it can come out.
struct CardStateView: View {
    enum Style {
        /// An icon and a line, as in the status bar.
        case inline
        /// The same over glass, where only the icon takes the colour so the words stay legible.
        case onGlass
        /// A tinted box, as in the import sheet and on a row in Imports.
        case banner
        /// Large, heading the card's receipt.
        case hero
    }

    let state: CardState
    var style = Style.banner

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        switch style {
        case .inline: inline(tintsText: true)
        case .onGlass: inline(tintsText: false)
        case .banner: banner
        case .hero: hero
        }
    }

    private func inline(tintsText: Bool) -> some View {
        Label {
            Text(state.sentence)
        } icon: {
            Image(systemName: state.symbol).foregroundStyle(state.tone.color)
        }
        .foregroundStyle(tintsText ? AnyShapeStyle(state.tone.color) : AnyShapeStyle(.primary))
        .accessibilityElement(children: .combine)
    }

    private var banner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: state.symbol)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.title).fontWeight(.semibold)
                if let reason = state.reason {
                    Text(reason.capitalizedFirst)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(state.tone.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(state.tone.fill, in: .rect(cornerRadius: 10))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 10).strokeBorder(state.tone.text, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.sentence)
    }

    private var hero: some View {
        VStack(spacing: 6) {
            Image(systemName: state.tone == .keep ? "hand.raised.circle.fill" : state.symbol)
                .font(.system(size: 52))
                .foregroundStyle(state.tone.color)
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(state.title)
                .font(.title2.weight(.semibold))
            if let reason = state.reason {
                Text(reason.capitalizedFirst)
                    .font(.title3)
                    .foregroundStyle(state.tone == .keep ? AnyShapeStyle(.marigoldBadgeText) : AnyShapeStyle(.secondary))
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.sentence)
        .accessibilityAddTraits(.isHeader)
    }
}

extension CardState.Tone {
    var color: Color {
        switch self {
        case .keep: .marigold
        case .safe: .fern
        case .quiet: .secondary
        }
    }

    var fill: Color {
        switch self {
        case .keep: .marigoldBadge
        case .safe: .fernBadge
        case .quiet: .primary.opacity(0.06)
        }
    }

    var text: Color {
        switch self {
        case .keep: .marigoldBadgeText
        case .safe: .fernBadgeText
        case .quiet: .secondary
        }
    }
}

extension StatusLine.Tone {
    var color: Color {
        switch self {
        case .plain: .primary
        case .attention: .marigold
        case .done: .fern
        }
    }
}
