// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What the UI says of whether a card may come out, wherever it speaks of the card: from
/// `CardSafety` alone, so the sheet, the status bar, Imports and the receipt never disagree.
nonisolated struct CardState: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        /// The card has to stay in.
        case keep
        /// Takeup is done with it.
        case safe
        /// Nothing has been imported from it; nothing urges either way.
        case quiet
    }

    let tone: Tone
    /// e.g. "Keep SANDCARD in", "Safe to remove SANDCARD" or "SANDCARD is ejected".
    let title: String
    /// What follows the title, e.g. "until it's uploaded" or "You can take it out."
    let reason: String?

    init(_ safety: CardSafety, cardName name: String) {
        switch safety {
        case .notImported:
            self.init(.quiet, "\(name) not imported yet", nil)
        case .reading:
            self.init(.keep, "Keep \(name) in", "while it's read")
        case .choosing:
            self.init(.keep, "Keep \(name) in", "until you choose")
        case .erasing:
            self.init(.keep, "Keep \(name) in", "while it's erased")
        case .neededUntilUploaded:
            self.init(.keep, "Keep \(name) in", "until it's uploaded")
        case .neededUntilErased:
            self.init(.keep, "Keep \(name) in", "until it's erased")
        case .eraseStopped:
            #if os(macOS)
            self.init(.safe, "Safe to eject \(name)", "It won't be erased then.")
            #else
            self.init(.safe, "\(name) can come out", "It won't be erased then.")
            #endif
        case .safeToRemove(isEjected: true):
            self.init(.safe, "\(name) is ejected", "You can take it out.")
        case .safeToRemove(isEjected: false):
            #if os(macOS)
            // Pulled out without ejecting, a card can lose what was last written to it.
            self.init(.safe, "Safe to eject \(name)", nil)
            #else
            self.init(.safe, "Safe to remove \(name)", nil)
            #endif
        }
    }

    private init(_ tone: Tone, _ title: String, _ reason: String?) {
        self.tone = tone
        self.title = title
        self.reason = reason
    }

    /// Title and reason as one line, as the status bar and VoiceOver have it.
    var sentence: String {
        guard let reason else { return title }
        return reason.first?.isUppercase == true ? "\(title). \(reason)" : "\(title) \(reason)"
    }

    /// `sentence` with its full stop, for a notification or VoiceOver.
    var spoken: String { sentence.hasSuffix(".") ? sentence : sentence + "." }

    var symbol: String {
        switch tone {
        case .keep: "hand.raised.fill"
        case .safe: "checkmark.circle.fill"
        case .quiet: "sdcard"
        }
    }
}
