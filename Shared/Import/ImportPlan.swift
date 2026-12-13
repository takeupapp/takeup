// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What an import of the current selection would do. Computing it touches nothing; the plan
/// sheet shows it, and the import carries it out.
struct ImportPlan: Identifiable {
    let id = UUID()
    struct Transfer: Identifiable {
        let file: CardFile
        /// Relative to the NAS's Media share, e.g. `Camera/2026/11/DSCF0412.RAF`.
        let destination: String
        let nameTaken: Bool
        let day: DateComponents
        /// `MediaItem.shotPath` of its shot.
        let shot: String
        /// See `ImportRecord.Entry.beside`.
        let beside: String?
        var id: URL { file.url }
    }

    /// The card (or folder) the shots come from.
    let card: URL?
    /// Which card that was: another can take its place while the plan is on screen.
    let visit: CardVisit
    /// Where the transfers go, and where the files Erase Card relies on are confirmed.
    let destination: Destination
    let shots: Int
    /// When the newest shot being imported was taken, to show where shots will go.
    let newestShotDate: Date?
    let transfers: [Transfer]
    let skipped: [CardFile]
    let rejectedShots: Int
    let rejected: [[CardFile]]
    var rejectedFiles: [CardFile] { Array(rejected.joined()) }
    /// Files of the shots in Already on NAS.
    let nasFiles: [CardFile]
    /// Every shot on the card, as the files Erase Card would delete. Each file is either copied
    /// to this Mac by the import or, per `nasCopies`, already on the NAS.
    let cardShots: [[CardFile]]
    /// The NAS copy of each card file that isn't copied because the NAS has it.
    let nasCopies: [URL: String]
    /// `MediaItem.shotPath` of each shot to add to Photos once it's imported: those going there
    /// that have something to import.
    let photosShots: Set<String>
    /// Shots sent to Photos that aren't added, as everything of them is at the destination already.
    let photosSkipped: Int
    /// Whether every keeper imported is added to Photos, as Settings has them go unless taken off.
    let photosTakesEvery: Bool
    let photosIncludesRaw: Bool
    /// Files of the selected shots that aren't imported to Photos as the destination, so stay on the
    /// card, and so do their shots when it's erased: what Photos doesn't take, and the rest of a shot
    /// partly there already, which isn't added again.
    let leftOut: [CardFile]

    /// The files Erase Card relies on the NAS for, to be confirmed there before it does.
    var filesToConfirm: [NASCheck.Request] {
        (skipped + nasFiles).compactMap { file in nasCopies[file.url].map { NASCheck.Request(file: file, candidates: [$0]) } }
    }
    var macFreeBytes: Int64?
    let nasMounted: Bool
    /// Why this can't be imported to the folder chosen: it's on the card, say, or its drive's format
    /// has no room for a clip this long.
    let destinationProblem: String?
    /// What's free at a folder destination on another drive; nil for a NAS.
    let destinationFreeBytes: Int64?

    var importBytes: Int64 { transfers.reduce(0) { $0 + $1.file.size } }
    var rejectBytes: Int64 { rejectedFiles.reduce(0) { $0 + $1.size } }
    /// Everything is staged on the Mac before upload, rejects included (they wait in the bin).
    /// Copies made ahead are linked into place, so they need no more room.
    /// A destination on this device takes as much again, until the staged copies go.
    var macBytesNeeded: Int64 { importBytes + rejectBytes - copiedAheadBytes + (destination.copiesStayHere ? importBytes : 0) }
    var hasRoomAtDestination: Bool { destinationFreeBytes.map { $0 > importBytes } ?? true }
    let copiedAheadBytes: Int64
    /// What staging needs free, leaving some to spare so the device keeps working.
    var macBytesRequired: Int64 { macBytesNeeded + 5_000_000_000 }
    /// Without room to stage, the import is uploaded straight from the card, which needs room only
    /// for a destination on this device.
    var readsCard: Bool { macFreeBytes.map { $0 <= macBytesRequired } ?? false }
    /// What reading straight from the card needs free.
    var cardReadingBytesRequired: Int64 { (destination.copiesStayHere ? importBytes : 0) + 1_000_000_000 }
    var hasRoomOnMac: Bool { !readsCard || macFreeBytes.map { $0 > cardReadingBytesRequired } ?? true }
    var conflicts: [Transfer] { transfers.filter(\.nameTaken) }
    /// Rejected shots an earlier import from this card already set aside, which aren't copied
    /// again. Their size and place on the card match; Import confirms the contents.
    let rejectsKeptEarlier: Int

    /// What's known of the destination before a plan is made.
    nonisolated struct Place: Sendable {
        var isConnected = false
        var room: FolderStore.Room?
        var refusal: FolderPlace.Refusal?

        /// Waits for the destination: a drive spinning up, or a share whose server has gone, can take
        /// many seconds to answer.
        init(at target: NAS.Target, card: URL?) {
            isConnected = target.store.isConnected
            room = target.store.folder?.room
            if target.destination.kind == .folder, let folder = (target.store.folder ?? target.store).fileURL(of: "") {
                refusal = FolderPlace.refusal(for: folder, card: card)
            }
        }

        private init() {}

        /// Off the main actor. A NAS that takes over `limit` to answer counts as not there, but a
        /// folder is waited for, as it may be on the card.
        static func ask(_ target: NAS.Target, card: URL?, limit: Duration = .seconds(5)) async -> Place {
            let asking = Task.detached { Place(at: target, card: card) }
            if target.destination.kind == .folder { return await asking.value }
            return await Concurrently.value(of: asking, within: limit) ?? Place()
        }
    }

    /// Asks the destination there and then without a `place`, so the app always gives one.
    init(session: CardSession, target: NAS.Target = NAS.target(for: nil), place: Place? = nil) {
        let calendar = Calendar.filing
        let place = place ?? Place(at: target, card: session.source)
        var transfers: [Transfer] = []
        var skipped: [CardFile] = []
        var leftOut: [CardFile] = []
        // The filter only changes what's shown; every shot on the card is imported or set aside.
        let selected = session.allShots(in: .selected)
        let rejected = session.allShots(in: .rejected)
        let includesRaw = PhotosOption.includesRaw()
        let toPhotos = target.store is PhotosStore
        for item in selected {
            let folder = target.destination.importFolder(for: item.captureDate, calendar: calendar)
            // Each shot is one asset in Photos, which isn't added again once any of it is there.
            let taken = toPhotos ? Set(item.files.contains(where: session.isOnNAS) ? [] : PhotosAsset.files(of: item.files, includesRaw: includesRaw)) : nil
            for file in item.files {
                if session.isOnNAS(file) {
                    skipped.append(file)
                    continue
                }
                if let taken, !taken.contains(file) {
                    leftOut.append(file)
                    continue
                }
                let beside = Self.copy(of: item, for: file, importedInto: folder, copies: session.nasCopies)
                let folder = file.isSidecar ? beside.map { ($0 as NSString).deletingLastPathComponent } ?? folder : folder
                let destination = NASPath.join(folder, file.url.lastPathComponent)
                let taken = session.library.hasFile(at: destination)
                transfers.append(Transfer(file: file, destination: destination, nameTaken: taken, day: ImportLayout.day(of: item.captureDate, calendar: calendar), shot: item.shotPath, beside: beside))
            }
        }
        card = session.source
        visit = session.visit
        destination = target.destination
        // A shot of which nothing more goes to Photos isn't imported.
        self.shots = toPhotos ? Set(transfers.map(\.shot)).count : selected.count
        newestShotDate = selected.first?.captureDate
        self.transfers = transfers
        self.skipped = skipped
        self.leftOut = leftOut
        nasMounted = place.isConnected
        let room = place.room
        destinationFreeBytes = target.destination.copiesStayHere ? nil : room?.free
        destinationProblem = Self.problem(at: target, refusal: place.refusal, files: transfers.map(\.file), largestFile: room?.largestFile)
        rejectedShots = rejected.count
        if let card = session.source {
            let bins = RejectedBin.folders(cardName: CardScanner.name(of: card))
            rejectsKeptEarlier = rejected.filter { shot in
                bins.contains { bin in shot.files.allSatisfy { RejectedBin.holdsCopy(of: $0, from: card, in: [bin]) } }
            }.count
        } else {
            rejectsKeptEarlier = 0
        }
        self.rejected = rejected.map(\.files)
        let onNAS = session.allShots(in: .onNAS)
        nasFiles = onNAS.flatMap(\.files)
        cardShots = (selected + rejected + onNAS).map(\.files)
        nasCopies = session.nasCopies
        let alsoToPhotos = PhotosOption.shots(to: target.destination)
        let forPhotos = alsoToPhotos == nil ? [] : selected.filter(session.isForPhotos)
        // Those of which only an edit or a clip's extras are imported have nothing for Photos.
        let photosTransfers = transfers.filter { !CardScanner.isSideFile($0.file.ext) }
        photosShots = Set(forPhotos.map(\.shotPath)).intersection(photosTransfers.map(\.shot))
        // Only those already wholly there, which with every keeper going is nothing to mention.
        let importing = Set(transfers.map(\.shot))
        photosSkipped = alsoToPhotos == .every ? 0 : forPhotos.count { !importing.contains($0.shotPath) }
        photosTakesEvery = alsoToPhotos == .every && forPhotos.count == selected.count
        photosIncludesRaw = includesRaw
        copiedAheadBytes = CopyAhead.shared.copiedBytes(of: transfers.map(\.file) + rejected.flatMap(\.files))
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        macFreeBytes = values?.volumeAvailableCapacityForImportantUsage
    }

    /// The copy of `item` already at the destination that `file` belongs with: for a sidecar, of what
    /// it's about, wherever that is; for the rest, one in the folder they're going into.
    private static func copy(of item: MediaItem, for file: CardFile, importedInto folder: String, copies: [URL: String]) -> String? {
        if file.isSidecar { return item.owners(of: file).lazy.compactMap { copies[$0.url] }.first }
        return item.files.lazy.filter { !CardScanner.isSideFile($0.ext) }.compactMap { copies[$0.url] }
            .first { ($0 as NSString).deletingLastPathComponent == folder }
    }

    private static func problem(at target: NAS.Target, refusal: FolderPlace.Refusal?, files: [CardFile], largestFile: Int64?) -> String? {
        guard target.destination.kind == .folder else { return nil }
        if let refusal { return refusal.localizedDescription }
        guard let largestFile else { return nil }
        let tooBig = files.filter { $0.size > largestFile }
        guard let first = tooBig.first else { return nil }
        let limit = largestFile.formatted(.byteCount(style: .binary))
        let what = tooBig.count == 1 ? "\(first.url.lastPathComponent) is" : "\(tooBig.count) files are"
        return "\(what) over \(limit), which is more than the format of \(target.destination.phrase) can hold. Reformat that drive as exFAT or APFS, or choose another destination in Settings."
    }
}
