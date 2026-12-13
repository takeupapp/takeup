// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What erasing a card works from: every shot on it, each file with where its verified copy is.
/// Kept with the import while Erase When Uploaded waits for the upload, so it survives a quit.
///
/// Nothing is deleted on the strength of a sampled match. A card file goes only once a whole
/// copy of it is confirmed: read back in full from the destination, compared in full with the
/// card file there, or, when erasing now, copied to this device and checked.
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
    /// Whether each imported card file is read in full again to make sure it's the one that was
    /// copied, as when the card may have left the reader since.
    private(set) var checksCardFiles: Bool

    init(card: URL, volume: String? = nil, mode: EraseMode, destination: Destination, shots: [[CardFile]], checksCardFiles: Bool, basis: (CardFile) -> Basis) {
        self.card = card
        self.volume = volume
        self.mode = mode
        self.destination = destination
        // Uploads can take long enough for the card to have been out and used again, and a card
        // without an ID can't be told from another, so only its files' contents count.
        self.checksCardFiles = checksCardFiles || mode == .afterUpload || volume == nil
        self.shots = shots.map { shot in
            shot.map { File(path: $0.url.path(within: card), size: $0.size, basis: basis($0)) }
        }
    }

    /// This erase, for a card seen to stay in the reader since its files were copied, so that a
    /// file still as it was then needn't be read again.
    func trustingStamps() -> CardErase {
        var erase = self
        erase.checksCardFiles = false
        return erase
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
