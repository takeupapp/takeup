// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What erasing a card works from: every shot on it, each file with where its verified copy is.
/// Kept with the import while Erase When Uploaded waits for the upload, so it survives a quit.
///
/// Nothing is deleted on the strength of a sampled match, or of the one reading its copy was made
/// from. A card file goes only once it has been read in full again and found to be what a whole
/// copy of it is: one read back in full from the destination, or, when erasing now, the copy on
/// this device, read in full as well.
nonisolated struct CardErase: Codable, Sendable {
    enum Basis: Codable, Hashable, Sendable {
        /// Copied by the import, as `ImportRecord.entries[entry]`.
        case imported(entry: Int)
        /// Already at `destination`, at this path, before the import.
        case atDestination(String)
        /// Set aside in the Rejected bin on this device.
        case rejected
        /// Has no copy anywhere, so its shot stays on the card.
        case nowhere

        /// A basis a later version of Takeup recorded is no copy this one can check, so the shot stays.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let imported = try? container.nestedContainer(keyedBy: ImportedCodingKeys.self, forKey: .imported),
               let entry = try? imported.decode(Int.self, forKey: .entry) {
                self = .imported(entry: entry)
            } else if let there = try? container.nestedContainer(keyedBy: AtDestinationCodingKeys.self, forKey: .atDestination),
                      let path = try? there.decode(String.self, forKey: ._0) {
                self = .atDestination(path)
            } else if container.allKeys == [.rejected] {
                self = .rejected
            } else {
                self = .nowhere
            }
        }
    }

    struct File: Codable, Hashable, Sendable {
        /// Relative to the card, e.g. `DCIM/100_FUJI/DSCF0412.RAF`.
        let path: String
        let size: Int64
        let basis: Basis
    }

    let card: URL
    /// The card's `volumeID`, as another card can take its place and its name. Nil if it has none,
    /// or in an erase saved before this was.
    let volume: String?
    let mode: EraseMode
    /// Where `atDestination` copies are; an import's uploads go to its own destination.
    let destination: Destination
    let shots: [[File]]

    init(card: URL, volume: String? = nil, mode: EraseMode, destination: Destination, shots: [[CardFile]], basis: (CardFile) -> Basis) {
        self.card = card
        self.volume = volume
        self.mode = mode
        self.destination = destination
        self.shots = shots.map { shot in
            shot.map { File(path: $0.url.path(within: card), size: $0.size, basis: basis($0)) }
        }
    }

    /// Whether the card is there, and is the same one as far as its ID can tell.
    var isCardPresent: Bool { Self.isPresent(card, volume: volume) }

    static func isPresent(_ card: URL, volume: String?) -> Bool {
        card.fileExists && (volume == nil || volumeID(of: card) == volume)
    }

    /// Identifies the volume `card` is on, or is a folder of. Some cards have none on the iPad.
    static func volumeID(of card: URL) -> String? {
        try? card.freshValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    var fileCount: Int { shots.reduce(0) { $0 + $1.count } }
    var reliesOnDestination: Bool {
        shots.joined().contains { if case .atDestination = $0.basis { true } else { false } }
    }
}

/// One opening of a card, to tell whether what's in its place later is still the card that was listed.
nonisolated struct CardVisit: Sendable {
    /// `CardErase.volumeID(of:)` the card as it was opened.
    let volume: String?
    private let ended = Flag()

    init(volume: String?) { self.volume = volume }

    /// The card was closed, or another opened.
    func end() { ended.set(true) }

    /// A card without an ID can't be told from another, so it has to have stayed open throughout.
    func isCard(at card: URL) -> Bool {
        card.fileExists && CardErase.volumeID(of: card) == volume && (volume != nil || !ended.isSet)
    }
}

/// Why a shot stays on the card.
nonisolated enum KeepReason: String, Codable, Sendable {
    /// Neither imported, set aside nor found at the destination.
    case noCopy
    /// Erasing waits for the upload, which hasn't reached it.
    case notUploaded
    /// The copy it relies on couldn't be found or read: the destination was unreachable, say.
    case copyMissing
    /// The copy it relies on isn't the same, byte for byte.
    case copyDiffers
    /// The copy it relies on is online only, and wasn't downloaded to compare it.
    case copyOnlineOnly
    /// The card file isn't the one that was copied.
    case changedOnCard
    case unreadableOnCard
    /// A reason a later version of Takeup recorded.
    case unknown

    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

nonisolated struct KeptShot: Codable, Hashable, Sendable {
    /// The shot's path on the card without an extension, e.g. `DCIM/100_FUJI/DSCF0412`.
    let shot: String
    let reason: KeepReason
}

/// What erasing did to a card.
nonisolated struct EraseReport: Codable, Sendable {
    var erasedShots: Int
    var kept: [KeptShot]
    /// Card files that couldn't be deleted, relative to the card; their shots are partly erased.
    var failed: [String]
    /// The card was removed partway through.
    var interrupted: Bool

    var succeeded: Bool { failed.isEmpty && !interrupted }

    /// Erased only when nothing went wrong, and something was.
    var outcome: ImportRecord.CardOutcome {
        if !succeeded { return .partlyErased }
        return erasedShots == 0 && !kept.isEmpty ? .notErased : .erased
    }
}
