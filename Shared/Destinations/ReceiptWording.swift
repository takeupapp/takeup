// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated extension CardReceipt {
    var cardState: CardState { CardState(safety, cardName: cardName) }

    /// The card's state, which is what the receipt is for.
    var title: String { cardState.title }

    /// What became of the shots and the card, in a sentence or three.
    var detail: String {
        let shots = "\(self.shots) \(self.shots == 1 ? "shot" : "shots")"
        let are = self.shots == 1 && rejectsSetAside == 0 ? "is" : "are"
        let rejects = rejectsSetAside == 0 ? "" : " and \(rejectsSetAside) \(rejectsSetAside == 1 ? "reject" : "rejects")"
        let arrived = "\(self.shots == 1 ? "It's" : "Every shot is") \(destination.sent.lowercasedFirst)."
        let imported = if hasArrived {
            "\(shots)\(rejects) \(are) \(readsCard ? "read" : "copied to this \(Device.name)") and checked. \(arrived)"
        } else if readsCard {
            "\(shots) \(are) read and checked, and uploaded to \(destination.phrase) straight from the card."
        } else if destination.kind == .photos {
            "\(shots)\(rejects) \(are) copied to this \(Device.name) and checked, to be added to Photos from there."
        } else {
            "\(shots)\(rejects) \(are) copied to this \(Device.name) and checked. \(destination.sending) carries on in Imports."
        }
        let kept = "\(keptOnCard) \(keptOnCard == 1 ? "shot" : "shots")"
        let card: String? = switch (outcome, safety) {
        case (.erased?, _) where keptOnCard > 0: "\(cardName) is erased, except \(kept) that couldn't be confirmed elsewhere."
        case (.erased?, _): "\(cardName) is erased."
        case (.partlyErased?, _): "\(cardName) is only partly erased."
        case (_, .neededUntilErased): "It's erased once every shot is confirmed \(destination.located). Taking it out sooner leaves it as it is."
        case (.left?, _) where !readsCard: "Nothing on \(cardName) was changed."
        default: nil
        }
        return [imported, card].compactMap(\.self).joined(separator: " ")
    }

    /// Files the card wouldn't give up, which are still on it.
    var unreadWarning: String? {
        guard !unread.isEmpty else { return nil }
        let one = unread.count == 1
        return "\(one ? "1 file" : "\(unread.count) files") couldn't be read, so \(one ? "it's" : "they're") still on the card and \(one ? "wasn't" : "weren't") imported."
    }
}

nonisolated extension UploadReceipt {
    private var shots: Int { arrivals.reduce(0) { $0 + $1.shots } }

    /// The one destination every arrival went to; nil if they went to more than one.
    private var destination: Destination? {
        let destinations = arrivals.map(\.destination).reduce(into: [Destination]()) { if !$0.contains($1) { $0.append($1) } }
        return destinations.count == 1 ? destinations.first : nil
    }

    /// e.g. "All 42 shots from SANDCARD are on the NAS".
    var title: String {
        guard let first = arrivals.first else { return "" }
        guard destination != nil else { return "Shots from \(arrivals.count) cards have arrived" }
        return arrived(from: arrivals.count == 1 ? first.cardName : "\(arrivals.count) cards") ?? ""
    }

    /// The same in a few words, for the status bar, e.g. "All 42 shots on the NAS".
    var shortTitle: String { arrived(from: nil) ?? "\(arrivals.count) imports arrived" }

    private func arrived(from cards: String?) -> String? {
        guard let destination, let first = arrivals.first else { return nil }
        let place = if case .inCloudFolder = first.claim { "copied to \(destination.phrase)" } else { destination.located }
        let from = cards.map { " from \($0)" } ?? ""
        let be = cards == nil ? "" : shots == 1 ? " is" : " are"
        return shots == 1 ? "1 shot\(from)\(be) \(place)" : "All \(shots) shots\(from)\(be) \(place)"
    }

    var detail: String {
        var said: [String] = []
        for arrival in arrivals {
            let line = arrival.claim.detail(at: arrival.destination)
            if !said.contains(line) { said.append(line) }
        }
        return said.joined(separator: " ")
    }
}

nonisolated extension UploadReceipt.Claim {
    func detail(at destination: Destination) -> String {
        switch self {
        case .checked: "Read back from \(destination.phrase) and checked against the originals."
        case .addedToPhotos: "Photos took every shot, though Takeup can't read them back from Photos to check them."
        case .inCloudFolder(let service): "Copied into the folder \(service.uploader) keeps on this \(Device.name), and checked there. Sending them on is up to \(service.uploader), and Takeup can't tell when that's done."
        case .unchecked: "\(destination.sentenceStart) can't be read back, so they weren't checked there."
        }
    }
}
