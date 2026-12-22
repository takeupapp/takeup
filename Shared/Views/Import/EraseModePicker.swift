// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// "After importing a card" as a section of a form, for Settings and onboarding: each choice
/// with what it does spelled out below, and on the Mac whether the card is ejected. Saved as soon
/// as it's changed.
struct EraseModeSection: View {
    let destination: Destination

    @AppStorage(EraseMode.key) private var mode = EraseMode.default
    #if os(macOS)
    @AppStorage(EjectOption.key) private var ejects = EjectOption.default
    #else
    private let ejects = false
    #endif

    var body: some View {
        Section {
            Picker("After importing a card", selection: $mode) {
                ForEach(EraseMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            #if os(macOS)
            Toggle("Eject the card when Takeup is done with it", isOn: $ejects)
            #endif
        } header: {
            Text("After Importing a Card")
        } footer: {
            VStack(alignment: .leading, spacing: Space.icon) {
                Text(mode.explanation(at: destination, ejects: ejects))
                if mode != .never { BetaEraseCaution() }
            }
        }
    }
}

/// The same choice as one row and its explanation, for the import sheet.
struct EraseModePicker: View {
    let destination: Destination
    /// Set when the import is uploaded straight from the card, so there's never a copy to erase it for
    /// before then. A saved `.now` then counts as Erase After Upload, and is kept for next time.
    var readsCard = false

    @AppStorage(EraseMode.key) private var mode = EraseMode.default
    #if os(macOS)
    @AppStorage(EjectOption.key) private var ejects = EjectOption.default
    #else
    private let ejects = false
    #endif

    private var choices: [EraseMode] { EraseMode.allCases.filter { !readsCard || $0 != .now } }
    private var shown: EraseMode { readsCard && mode == .now ? .afterUpload : mode }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.line) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    label
                    Spacer()
                    picker
                }
                VStack(alignment: .leading, spacing: 0) {
                    label
                    picker
                }
            }
            // A menu's title doesn't wrap.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            Text(shown.explanation(at: destination, ejects: ejects, readsCard: readsCard))
                .fixedSize(horizontal: false, vertical: true)
                .font(.detail)
                .foregroundStyle(.secondary)
            if shown != .never {
                BetaEraseCaution()
                    .font(.detail)
                    .padding(.top, Space.line)
            }
        }
    }

    /// Spelled out: iPadOS leaves a menu picker's own label out.
    private var label: some View { Text("After importing").font(.rowTitle) }

    private var picker: some View {
        Picker("The card after importing", selection: Binding(get: { shown }, set: { mode = $0 })) {
            ForEach(choices) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }
}

/// Said in a beta wherever erasing is chosen, and nowhere once Takeup is 1.0.
struct BetaEraseCaution: View {
    static let text = "Takeup is in beta. Keep your usual backup until you trust it."

    var body: some View {
        if AppVersion.isBeta {
            Label {
                Text(Self.text)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: Symbol.trouble).foregroundStyle(.marigoldIcon)
            }
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

extension EraseMode {
    /// `explanation(at:)`, followed by when the card is ejected if it `ejects`. One whose shots are
    /// uploaded from it stays in for that, unless it's erased.
    func explanation(at destination: Destination, ejects: Bool, readsCard: Bool = false) -> String {
        let explanation = explanation(at: destination)
        guard ejects else { return explanation }
        switch self {
        case .never where readsCard: return explanation
        case .never: return "\(explanation) It's ejected once they're copied."
        case .afterUpload, .now: return "\(explanation) It's ejected once nothing is left on it."
        }
    }
}
