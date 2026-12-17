// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated extension CardReceipt {
    var cardState: CardState { CardState(safety, cardName: cardName) }
}

nonisolated extension UploadReceipt {
    private var shots: Int { arrivals.reduce(0) { $0 + $1.shots } }
    private var unread: Int { arrivals.reduce(0) { $0 + $1.unread } }

    /// Where every arrival went, if they all went to the same places, e.g. "on the NAS", or
    /// "copied to Dropbox"; nil if they went to different ones.
    private var located: String? {
        let placings = arrivals.map(\.located).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return placings.count == 1 ? placings.first : nil
    }

    /// e.g. "All 42 shots from SANDCARD are on the NAS".
    var title: String {
        guard let first = arrivals.first else { return "" }
        guard located != nil else { return "Shots from \(arrivals.count) cards have arrived" }
        return arrived(from: arrivals.count == 1 ? first.cardName : "\(arrivals.count) cards") ?? ""
    }

    /// The same in a few words, for the status bar, e.g. "All 42 shots on the NAS".
    var shortTitle: String {
        let title = arrived(from: nil) ?? "\(arrivals.count) imports arrived"
        return unread == 0 ? title : "\(title), \(unread) only on the card"
    }

    /// e.g. "All 42 shots are on the NAS.", of one card that's named already.
    var sentence: String? { arrived(from: nil, isSentence: true).map { "\($0)." } }

    private func arrived(from cards: String?, isSentence: Bool = false) -> String? {
        guard let located else { return nil }
        let from = cards.map { " from \($0)" } ?? ""
        let be = cards == nil && !isSentence ? "" : shots == 1 ? " is" : " are"
        // Not "all" while some of the card couldn't be read.
        let all = shots == 1 || unread > 0 ? "" : "All "
        return "\(all)\(shots) \(shots == 1 ? "shot" : "shots")\(from)\(be) \(located)"
    }

    var detail: String {
        var said: [String] = []
        for place in arrivals.flatMap(\.places) {
            let line = place.claim.detail(at: place.destination)
            if !said.contains(line) { said.append(line) }
        }
        if unread > 0 {
            said.append("\(unread) \(unread == 1 ? "file is" : "files are") still only on the card, as \(unread == 1 ? "it" : "they") couldn't be read.")
        }
        return said.joined(separator: " ")
    }
}

nonisolated extension UploadReceipt.Arrival {
    /// e.g. "on the NAS", or "on Samsung T7 or on the NAS" when part of it was sent elsewhere.
    var located: String {
        places.map { place in
            if case .inCloudFolder = place.claim { "copied to \(place.destination.phrase)" } else { place.destination.located }
        }
        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        .formatted(.list(type: .or))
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
