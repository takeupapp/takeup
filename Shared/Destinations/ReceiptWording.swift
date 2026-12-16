// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated extension CardReceipt {
    var title: String {
        switch safety {
        case .safeToRemove: "You can remove \(cardName)"
        case .notImported, .reading, .choosing, .erasing, .neededUntilUploaded, .neededUntilErased: "Leave \(cardName) in"
        }
    }

    var detail: String {
        let shots = "\(self.shots) \(self.shots == 1 ? "shot" : "shots")"
        let imported = switch safety {
        case .neededUntilUploaded: "\(shots) \(self.shots == 1 ? "is" : "are") read and checked."
        case _ where destination.kind == .photos: "\(shots) \(self.shots == 1 ? "is" : "are") copied to this \(Device.name) and checked, to be added to Photos from there."
        default: "\(shots) \(self.shots == 1 ? "is" : "are") copied to this \(Device.name) and checked, and \(destination.sending.lowercasedFirst) carries on from there."
        }
        let rejects = rejectsSetAside == 0 ? nil
            : "\(rejectsSetAside) \(rejectsSetAside == 1 ? "reject is" : "rejects are") set aside in the Rejected bin."
        let unread = unread == 0 ? nil
            : "\(unread) \(unread == 1 ? "file" : "files") couldn't be read, and \(unread == 1 ? "is" : "are") still on the card."
        let card: String? = switch safety {
        case .safeToRemove(isEjected: true): "It's ejected."
        case .safeToRemove(isEjected: false): nil
        case .neededUntilUploaded: "They're uploaded straight from the card, so it has to stay in until they're all \(destination.located)."
        case .neededUntilErased: "It's erased once its shots are confirmed \(destination.located). Taking it out sooner leaves it as it is."
        case .erasing: "It's being erased."
        case .reading: "It's still being read."
        case .choosing: "Choose whether to erase it."
        case .notImported: nil
        }
        return [imported, rejects, unread, card].compactMap(\.self).joined(separator: " ")
    }
}

nonisolated extension UploadReceipt {
    var title: String {
        guard let first = arrivals.first else { return "" }
        let destinations = arrivals.map(\.destination).reduce(into: [Destination]()) { if !$0.contains($1) { $0.append($1) } }
        guard destinations.count == 1 else { return "\(arrivals.count) imports have arrived" }
        let from = arrivals.count == 1 ? first.cardName : "\(arrivals.count) cards"
        return switch first.claim {
        case .inCloudFolder: "Shots from \(from) are copied to \(first.destination.phrase)"
        case .checked, .addedToPhotos, .unchecked: "Shots from \(from) are \(first.destination.located)"
        }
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
        case .checked: "Each file was read back from \(destination.phrase) and matches the original."
        case .addedToPhotos: "Photos took every shot. Takeup can't read them back from Photos to check them."
        case .inCloudFolder(let service): "Each file was copied into the folder \(service.uploader) keeps on this \(Device.name), and checked there. Sending it on is up to \(service.uploader), and Takeup can't tell when that's done."
        case .unchecked: "Every file was sent to \(destination.phrase), which can't be read back to check them."
        }
    }
}
