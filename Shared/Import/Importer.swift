#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Network
import Synchronization
import UserNotifications

/// Carries out imports. A card's picks are copied to this Mac and checked, and once they are
/// the card is left, erased or ejected as the user chose. Uploads to the NAS happen behind that,
/// one import after another, so the next card can be sorted while the last one is still uploading.
@Observable
final class Importer {
    /// The card being imported now.
    enum Step: Equatable {
        case idle
        case copying
        /// Everything is on this Mac; waiting for the user to say what happens to the card.
        case choosing
        case cleaning
        case failed(String)
    }

    /// What the uploads behind are doing.
    enum Activity: Equatable {
        case idle
        case uploading(ImportRecord.ID)
        /// Retried automatically: after a while, and whenever the NAS might be back.
        case stopped(UploadProblem)
        /// Erasing a card that waited for this import's upload.
        case erasing(ImportRecord.ID)
    }

    /// What happens to the card once its import is copied.
    enum CardAction {
        case leave
        /// Deletes what's confirmed now, while the upload may still rely on the copies here.
        case eraseNow
        /// Deletes each shot once it's verified on the destination, if the card is still there.
        case eraseWhenUploaded
    }

    private(set) var step: Step = .idle
    /// The import in hand is uploaded straight from the card, as this device had no room to copy it.
    private(set) var readsCard = false
    private(set) var copiedBytes: Int64 = 0
    private(set) var copyTotal: Int64 = 0
    private(set) var importedShots = 0
    private(set) var rejectedShots = 0
    /// What was chosen for the card last asked about couldn't be saved.
    private(set) var couldNotSaveChoice = false
    /// The card the current step is about.
    private(set) var cardName = ""
    /// Every shot erasing the card could delete, rejects included.
    private(set) var shotsOnCard = 0
    /// Shots erasing would leave on the card, as their NAS copies couldn't be confirmed.
    private(set) var shotsStaying = 0
    /// What the user chose to happen to the current card; see `EraseMode`.
    private(set) var eraseMode = EraseMode.default
    /// Shots whose only copy off the card would be on this device until the upload finishes, or for
    /// good when that's where the destination is. Fewer as the upload goes on.
    private(set) var shotsOnlyHere = 0
    /// While erasing: card files checked against their copies, of how many.
    private(set) var filesChecked = 0
    private(set) var filesToCheck = 0
    /// Set each time a card that waited for its upload has been erased, so a window showing it
    /// can show what's left.
    private(set) var erasedCard: ErasedCard?

    struct ErasedCard: Equatable {
        let id = UUID()
        let card: URL
    }

    /// The card Takeup is done with last: copied and left, or erased. Nothing it holds is needed any
    /// more, so it can be removed, if it isn't ejected already.
    private(set) var doneCard: DoneCard?

    struct DoneCard: Equatable {
        let card: URL
        let name: String
        let isEjected: Bool
    }

    private(set) var activity: Activity = .idle
    /// Every import, newest first; finished ones are history.
    private(set) var jobs: [ImportRecord] = [] {
        didSet {
            lookUpRejectBins()
            countShotsOnlyHere()
        }
    }
    /// Earlier imports whose records are missing or can't be read. Their copies here may be the only
    /// ones, so they're kept, but they can't be uploaded.
    private(set) var unreadableImports: Set<ImportRecord.ID> = []
    /// What imports that failed or were cut off had copied, kept until it's imported or removed.
    private(set) var keptCopies: [KeptCopies] = []
    /// Each finished import's folder in the Rejected bin while it has one, looked up once rather
    /// than every time the Imports panel draws.
    private(set) var rejectBins: [ImportRecord.ID: RejectBin] = [:]
    @ObservationIgnored private var rejectBinsLookedUp: Set<ImportRecord.ID> = []

    struct RejectBin {
        let folder: URL
        /// When the bin empties the folder.
        let expires: Date?
    }
    /// Of the file being uploaded now, which may yet be retried from the start.
    private(set) var fileBytes: Int64 = 0
    /// Where the import in hand goes.
    var destination: Destination { currentJob?.destination ?? choice?.destination ?? target(nil).destination }
    /// Where the import uploading now is headed.
    var uploadingTo: Destination? {
        guard case .uploading(let id) = activity else { return nil }
        return target(jobs.first { $0.id == id }?.destination).destination
    }
    /// The destination in use, which imports headed elsewhere can be sent to instead.
    private(set) var destinationInUse: Destination
    /// The card open now, which nothing may be sent to.
    @ObservationIgnored var openCard: () -> URL? = { nil }
    /// Called when uploading, exporting or a card's import ends, so a windowless app can quit if it
    /// `canQuitUnasked`.
    @ObservationIgnored var onIdle: () -> Void = {}

    #if TEST_MODE
    /// Takes test files away once they're no longer needed. Nil outside Test Mode.
    var testCleaner: TestCleaner?
    /// Whether an import is being planned, which goes by what's at the destination now.
    @ObservationIgnored var isPlanning: () -> Bool = { false }
    #endif

    /// What Erase Card works from: the card's shots, and the files of them it relies on the NAS for.
    private struct CardChoice {
        let card: URL
        /// `CardErase.volumeID(of:)` the card when it was opened to be imported, or when it was asked about again.
        let volume: String?
        /// Set once the card has left the reader, whatever is in it now.
        let gone = Flag()
        let shots: [[CardFile]]
        let filesToConfirm: [NASCheck.Request]
        /// Where `filesToConfirm` are confirmed.
        let destination: Destination
        /// Where each card file's copy is, set once the import is copied.
        var basis: [URL: CardErase.Basis] = [:]
        /// See `CardEraser.Copies.copied`.
        var copied: [String: FileStamp] = [:]
        /// Asked again after the import was interrupted, so the card may have left the reader since.
        var offeredAgain = false

        var isCardPresent: Bool { !gone.isSet && CardErase.isPresent(card, volume: volume) }

        func erase(_ mode: EraseMode) -> CardErase {
            CardErase(card: card, volume: volume, mode: mode, destination: destination, shots: shots, checksCardFiles: offeredAgain) {
                basis[$0.url] ?? .nowhere
            }
        }
    }

    @ObservationIgnored private var choice: CardChoice?
    /// The share of the import's work that is reading the card, the rest being the upload; small
    /// when the card was copied ahead.
    private(set) var copyShare = 0.5
    /// Set once `choice` has where each file's copy is.
    @ObservationIgnored private var currentJobID: ImportRecord.ID? {
        didSet { countShotsOnlyHere() }
    }
    /// Imports whose last change couldn't be saved. Saved again when there's a chance, as a choice
    /// to erase that's only called off in memory would come back at the next launch.
    @ObservationIgnored private var unsaved: Set<ImportRecord.ID> = []
    /// The card files of imports waiting to erase their cards once uploaded, as they were when
    /// copied, while the card has stayed in the reader since. Only in memory, as nothing is seen of
    /// the card while Takeup isn't running.
    @ObservationIgnored private var stampsSinceCopied: [ImportRecord.ID: [String: FileStamp]] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?
    /// Nudged while working rather than waiting, so the next wait is skipped.
    @ObservationIgnored private var nudged = false
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    /// Imports stopped by something the user has to put right, each tried again in its own time, so
    /// that one waiting for a folder, which is looked for often, doesn't send the same files over and over.
    @ObservationIgnored private var held: [ImportRecord.ID: (problem: UploadProblem, until: ContinuousClock.Instant, failures: Int)] = [:]
    /// Checks in a row, before erasing, that a destination didn't answer though it was connected.
    @ObservationIgnored private var unansweredChecks = UnansweredChecks()
    /// The entries whose uploads failed last, sent after the rest from then on.
    @ObservationIgnored private var troubled: [ImportRecord.ID: Set<Int>] = [:]
    @ObservationIgnored private var keepAwake: NSObjectProtocol?
    @ObservationIgnored private var reported: UploadProblem?
    /// The wait for the destination VoiceOver has been told of, as each retry ends in it again.
    @ObservationIgnored private var announcedWait: UploadProblem?
    @ObservationIgnored private let network = NWPathMonitor()
    /// The imports whose cards are having files deleted from them, or are about to, which can't be
    /// called off, and whether each card has left the reader since. One can be erased after its upload
    /// while another is erased now.
    private var deleting: [ImportRecord.ID: (card: URL, gone: Flag)] = [:]
    /// Whether a card that can't be found is really gone. At launch the iPad can't see any card
    /// until it's let back into the one picked last time.
    @ObservationIgnored private var seesCards: Bool
    @ObservationIgnored private let eraseSetting: () -> EraseMode
    /// `NAS.target(for:)`, except in tests.
    @ObservationIgnored private let target: (Destination?) -> NAS.Target
    /// The wait between quick retries of one file.
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let notify: (_ title: String, _ body: String) -> Void
    typealias Deleting = @Sendable (CardEraser.Verdict, _ card: URL, _ volume: String?, _ gone: Flag) async -> CardEraser.Deletion
    typealias Copying = @Sendable (_ source: URL, _ destination: URL, _ progress: @escaping @Sendable (Int64) -> Void) async throws -> String
    /// `copyFile(_:to:progress:)`, except in tests.
    @ObservationIgnored private let copyFile: Copying
    /// `CardEraser.delete`, except in tests.
    @ObservationIgnored private let deleteFiles: Deleting
    /// `PhotosLibrary.add`, except in tests.
    @ObservationIgnored private let addToPhotos: PhotosLibrary.Adding
    @ObservationIgnored private let ejectsCard: () -> Bool
    /// Ejects a card and says whether it did, as one that's a folder can't be; throws if it can't be.
    typealias Ejecting = @MainActor (_ card: URL) throws -> Bool
    /// `ejectVolume(_:)`, except in tests.
    @ObservationIgnored private let ejectCard: Ejecting
    @ObservationIgnored private let copyAhead: CopyAhead
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// The copying or erasing of a card under way.
    @ObservationIgnored private var cardWork: Task<Void, Never>?
    @ObservationIgnored private var isRetired = false
    /// `SampleShots.place` as it was: the records and copies this works with are only there.
    @ObservationIgnored private let place = SampleShots.place

    #if os(macOS)
    nonisolated static let seesCardsAtLaunch = true
    #else
    nonisolated static let seesCardsAtLaunch = false
    #endif

    init(
        seesCards: Bool = Importer.seesCardsAtLaunch,
        target: @escaping (Destination?) -> NAS.Target = { [live = NAS.live] in live.target(for: $0) },
        retryDelay: Duration = .seconds(2),
        copyFile: @escaping Copying = Importer.copyFile(_:to:progress:),
        deleteFiles: @escaping Deleting = CardEraser.delete(_:from:volume:gone:),
        eraseSetting: @escaping () -> EraseMode = { .saved() },
        copyAhead: CopyAhead = .shared,
        notify: @escaping (_ title: String, _ body: String) -> Void = Importer.postNotification,
        addToPhotos: @escaping PhotosLibrary.Adding = PhotosLibrary.add,
        ejectsCard: @escaping () -> Bool = { EjectOption.isOn() },
        eject: @escaping Ejecting = Importer.ejectVolume(_:)
    ) {
        self.copyFile = copyFile
        self.addToPhotos = addToPhotos
        self.ejectsCard = ejectsCard
        self.ejectCard = eject
        self.deleteFiles = deleteFiles
        self.seesCards = seesCards
        self.eraseSetting = eraseSetting
        self.target = target
        self.retryDelay = retryDelay
        self.copyAhead = copyAhead
        self.notify = notify
        destinationInUse = target(nil).destination
    }

    /// How long confirming files on the NAS may take before they count as unconfirmed.
    private static let checkPatience: Duration = .seconds(60)

    nonisolated private static func note(_ message: LogMessage) { ActivityLog.note("import", message) }
    nonisolated private static func problem(_ message: LogMessage) { ActivityLog.problem("import", message) }
    /// Quick retries of one file, for a blip on the network.
    private static let attempts = 3
    /// Files failing in a row before it's put down to the destination rather than the files.
    private static let failuresInARow = 3
    /// After so many files in a row that can't be read, the rest are left on the card without trying, as
    /// each can take a minute to fail.
    private static let unreadableInARow = 10
    /// Waits between rounds of retries after a failure, longest last.
    private static let backoff: [Duration] = [.seconds(15), .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(900)]

    private static let folderWait: Duration = .seconds(15)

    var isBusy: Bool { step != .idle }
    /// While a card is copied, decided on or erased, it relies on the destination it was planned
    /// for, which mustn't change meanwhile.
    var holdsDestination: Bool {
        switch step {
        case .copying, .choosing, .cleaning: true
        case .idle, .failed: false
        }
    }
    var pendingJobs: [ImportRecord] { jobs.filter { !$0.isFinished } }
    var history: [ImportRecord] { jobs.filter(\.isFinished) }
    /// Work a quit would interrupt: copying or erasing a card, exporting, or files not on the NAS yet.
    var hasUnsentWork: Bool { step == .copying || step == .cleaning || export != nil || jobs.contains(where: \.hasStaged) || waitsToErase }
    /// Whether there's more to do without the user. `activity` alone doesn't say: it stays idle while
    /// an import that's been copied waits for its destination to be connected to.
    var hasWorkLeft: Bool {
        step == .copying || step == .cleaning || activity != .idle || !pendingJobs.isEmpty || !cardsToErase.isEmpty || hasTestFilesToRemove
    }
    /// Never outside Test Mode.
    var hasTestFilesToRemove: Bool {
        #if TEST_MODE
        testCleaner?.hasWork == true
        #else
        false
        #endif
    }
    var isRemovingTestFiles: Bool {
        #if TEST_MODE
        testCleaner?.isRemoving == true
        #else
        false
        #endif
    }
    /// Whether there's nothing under way, unsaved, nor anything the user has yet to answer or see.
    var canQuitUnasked: Bool { step == .idle && !hasWorkLeft && !hasUnsentWork && !hasUnsaved }
    /// Whether quitting now would lose a change, which is saved as soon as it can be.
    var hasUnsaved: Bool { !unsaved.isEmpty }
    /// Whether a card is being erased, or waits to be, once its import is uploaded.
    var waitsToErase: Bool { jobs.contains(where: \.erasesWhenUploaded) }

    /// Looks up the bin folders of imports that have finished since last time. A folder only
    /// leaves the bin when `RejectedBin.emptyOld()` empties it, after which `refreshRejectBins()`
    /// looks them all up again.
    private func lookUpRejectBins() {
        for job in jobs where job.isFinished && !rejectBinsLookedUp.contains(job.id) {
            rejectBinsLookedUp.insert(job.id)
            if let folder = RejectedBin.folder(of: job) {
                rejectBins[job.id] = RejectBin(folder: folder, expires: RejectedBin.expiry(of: folder))
            }
        }
    }

    func refreshRejectBins() {
        rejectBinsLookedUp = []
        rejectBins = [:]
        lookUpRejectBins()
    }

    var copyProgress: Double {
        copyTotal > 0 ? min(1, Double(copiedBytes) / Double(copyTotal)) : 0
    }

    func uploadedBytes(of job: ImportRecord) -> Int64 {
        job.uploadedBytes + (activity == .uploading(job.id) ? fileBytes : 0)
    }

    func uploadProgress(of job: ImportRecord) -> Double {
        job.totalBytes > 0 ? min(1, Double(uploadedBytes(of: job)) / Double(job.totalBytes)) : 1
    }

    /// Across every import still uploading.
    var uploadProgress: Double {
        let pending = pendingJobs
        let total = pending.reduce(0) { $0 + $1.totalBytes }
        return total > 0 ? min(1, Double(pending.reduce(0) { $0 + uploadedBytes(of: $1) }) / Double(total)) : 1
    }

    /// The import that has just been copied, while its card is still being decided on.
    var currentJob: ImportRecord? { jobs.first { $0.id == currentJobID } }

    // MARK: Copying to this Mac

    /// With `asks` off, Import was the go-ahead for `eraseMode`, so the card is erased or left as
    /// chosen once it's copied, unless some files couldn't be read; then it's asked about. One whose
    /// shots are uploaded from it waits to be told it's left in.
    func start(_ plan: ImportPlan, eraseMode: EraseMode, asks: Bool = true) {
        guard step == .idle, !isRetired, let card = plan.card, SampleShots.allows(card) else { return }
        if isRemovingTestFiles {
            step = .failed("Test files from the last import are still being removed. Import once that's done.")
            return
        }
        if let job = jobs.first(where: { deleting[$0.id]?.card.isSameCard(as: card) == true }) {
            step = .failed("\(job.cardName) is being erased after its last import. Import the rest once that's done.")
            return
        }
        guard plan.visit.isCard(at: card) else {
            let name = CardScanner.name(of: card)
            Self.problem("\(name) isn't the card its import was planned for any more, so nothing was imported")
            step = .failed("\(name) was removed before it could be imported. Nothing on it was changed. Put it back in and import again.")
            return
        }
        // The plan says so too, unless the folder came to be on the card after it was made.
        if let problem = plan.destinationProblem {
            step = .failed("\(problem) Nothing on the card was changed.")
            return
        }
        // Found now, as it can't be once the card is out.
        let copiesFolder = CardCopies.folderName(card: card, key: CardSession.cardKey(for: card))
        if export?.kept == copiesFolder {
            step = .failed("Copies from this card are being exported. Import it once that's done.")
            return
        }
        #if TEST_MODE
        testCleaner?.dismissReports()
        #endif
        couldNotSaveChoice = false
        doneCard = nil
        choice = CardChoice(card: card, volume: plan.visit.volume, shots: plan.cardShots, filesToConfirm: plan.filesToConfirm, destination: plan.destination)
        readsCard = plan.readsCard
        // Nothing is ever only on this device, so nothing can be erased before it's uploaded.
        self.eraseMode = readsCard && eraseMode == .now ? .afterUpload : eraseMode
        let fromCard = readsCard ? plan.importBytes : max(0, plan.importBytes + plan.rejectBytes - plan.copiedAheadBytes)
        copyShare = Double(fromCard) / Double(max(fromCard + plan.importBytes, 1))
        cardName = CardScanner.name(of: card)
        // Rejects stay on the card when there's no room to set them aside.
        shotsOnCard = plan.cardShots.count - (readsCard ? plan.rejected.count : 0)
        importedShots = plan.shots
        rejectedShots = readsCard ? 0 : plan.rejectedShots
        copiedBytes = 0
        copyTotal = plan.importBytes + (readsCard ? 0 : plan.rejectBytes)
        shotsStaying = 0
        step = .copying
        updateKeepAwake()
        Self.note("Import from \(cardName) started: \(plan.shots) shots, \(plan.transfers.count) files (\(plan.importBytes.formatted(.byteCount(style: .file)))) to upload, \(plan.skipped.count) files already on the NAS, \(plan.rejectedShots) rejected shots (\(plan.rejectedFiles.count) files, \(plan.rejectBytes.formatted(.byteCount(style: .file)))) \(readsCard ? "left on the card" : "to the Rejected bin")")
        if readsCard {
            Self.note("Not enough room on this \(Device.name) to copy \(cardName) first (\((plan.macFreeBytes ?? 0).formatted(.byteCount(style: .file))) free of \(plan.macBytesRequired.formatted(.byteCount(style: .file))) needed), so it's uploaded straight from the card")
        }
        for request in plan.filesToConfirm {
            Self.note("Already on the NAS, not uploaded: \(request.file.url.path(within: card)) is \(request.candidates.joined(separator: ", "))")
        }
        // Reads the NAS while staging reads the card, so it costs no extra time.
        let precheck = Task { await NASCheck.run(plan.filesToConfirm, at: target(plan.destination)) }
        cardWork = Task {
            do {
                let record = try await ActivityLog.timed("import", readsCard ? "Reading \(cardName)" : "Copying \(cardName) to this \(Device.name)", expected: .seconds(120)) {
                    try await readsCard ? fingerprint(plan, from: card) : stage(plan, from: card)
                }
                let confirmed = await Concurrently.value(of: precheck, within: Self.checkPatience) ?? [:]
                // Nothing in Photos can be confirmed, and what an import to Photos leaves out has no copy.
                let leftOut = plan.leftOut.map { NASCheck.Request(file: $0, candidates: []) }
                shotsStaying = Self.staying(plan.cardShots, needing: plan.filesToConfirm + leftOut,
                                            confirmed: target(plan.destination).store.canReadBack ? confirmed : [:])
                choice?.basis = Self.basis(of: plan, on: card, imported: record)
                noteUnread(record.unread ?? [], of: plan, on: card)
                importedShots = record.shots
                Self.note("Everything from \(cardName) is \(readsCard ? "read and fingerprinted, to be uploaded from the card" : "copied to this \(Device.name) and verified") (import \(record.id)). Card relies on the NAS for \(plan.filesToConfirm.count) files; \(confirmed.count) confirmed there; \(shotsStaying) shots would stay on the card if erased")
                jobs.insert(record, at: 0)
                if choice?.isCardPresent == true {
                    currentJobID = record.id
                    step = .choosing
                    if !asks, record.unread == nil {
                        switch self.eraseMode {
                        // Uploading from the card keeps it in, which the user is told before it's left.
                        case .never where readsCard: break
                        case .never: finish(.leave)
                        case .now: finish(.eraseNow)
                        case .afterUpload: finish(.eraseWhenUploaded)
                        }
                    }
                } else {
                    // Left unrecorded, as when it's removed while being asked about.
                    Self.note("\(cardName) was removed before it could be erased")
                    if eraseMode != .never {
                        tell("\(cardName) wasn't erased", "It was removed before it could be, so everything is still on it. Put it back in to choose what happens to it.")
                    }
                    done()
                }
                nudge()
            } catch {
                Self.problem("Copying \(CardScanner.name(of: card)) to this \(Device.name) failed, so the import was cancelled; what it had copied is kept for another try: \(error)")
                let message = choice?.isCardPresent == true
                    ? error.localizedDescription
                    : "\(cardName) was removed while it was being copied. Nothing on the card was changed. Put it back in and import again."
                await refreshKeptCopies()
                let kept = keptCopies.first { $0.id == copiesFolder }
                step = .failed([message, kept.map(\.note)].compactMap(\.self).joined(separator: "\n\n"))
            }
            updateKeepAwake()
        }
    }

    private func stage(_ plan: ImportPlan, from card: URL) async throws -> ImportRecord {
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: CardScanner.name(of: card),
            shots: plan.shots, rejectedShots: plan.rejectedShots, entries: []
        )
        let binFolder = RejectedBin.newFolderName(card: card)
        if !plan.rejectedFiles.isEmpty { record.rejectFolder = binFolder }
        record.destination = plan.destination
        record.volume = choice?.volume
        var staged: [CopyAhead.Taken] = []
        var setAsideFiles: [CopyAhead.Taken] = []
        var unread = Unread()
        let areAheadSaved = await copyAhead.beginImport(of: card, key: CardSession.cardKey(for: card), taking: plan.transfers.map(\.file) + plan.rejectedFiles)
        await refreshKeptCopies()
        do {
            try record.beginStaging()
            if !areAheadSaved { record.markOnlyCopies() }
            let shots = Dictionary(grouping: plan.transfers, by: \.shot)
            var suffixes: [String: String] = [:]
            for transfer in plan.transfers {
                // Taking what was copied ahead waits for nothing, so without this the app would freeze until the end.
                await Task.yield()
                try noteCopying(transfer.file, from: card)
                let folder = (transfer.destination as NSString).deletingLastPathComponent
                let name = transfer.file.url.lastPathComponent
                let stem = (transfer.shot as NSString).lastPathComponent
                let suffix = suffixes[transfer.shot] ?? record.stagedSuffix(
                    for: (shots[transfer.shot] ?? []).map { ($0.file.url.lastPathComponent, ($0.destination as NSString).deletingLastPathComponent) }, shot: stem
                )
                suffixes[transfer.shot] = suffix
                let stagedName = record.stagedName(for: name, suffix: suffix, shot: stem, in: folder)
                let url = record.stagingFolder.appending(path: NASPath.join(folder, stagedName ?? name))
                guard let (copy, wasAhead) = try await take(transfer.file, from: card, to: url, for: record, unread: &unread) else { continue }
                staged.append(copy)
                Self.note("\(wasAhead ? "Already copied ahead" : "Copied to this \(Device.name)") and verified: \(transfer.file.url.path(within: card)) (\(transfer.file.size.formatted(.byteCount(style: .file))), SHA-256 \(copy.hash.prefix(16)))")
                record.entries.append(ImportRecord.Entry(
                    shot: transfer.shot,
                    folder: folder,
                    originalName: name,
                    size: transfer.file.size,
                    hash: copy.hash,
                    state: .staged,
                    stagedName: stagedName,
                    day: transfer.day,
                    beside: transfer.beside
                ))
            }
            let bin = RejectedBin.root.appending(path: binFolder, directoryHint: .isDirectory)
            let earlierBins = RejectedBin.folders(cardName: CardScanner.name(of: card))
            var setAside = 0
            var isAnySafeAlready = !plan.filesToConfirm.isEmpty
            for shot in plan.rejected {
                for file in shot { try noteCopying(file, from: card) }
                // One that can't be compared is copied, which says if it can't be read.
                if let kept = (try? await RejectedBin.folder(holding: shot, from: card, in: earlierBins)) ?? nil {
                    copiedBytes += shot.reduce(0) { $0 + $1.size }
                    isAnySafeAlready = true
                    Self.note("Already in the Rejected bin from an earlier import, so not copied again: \(shot.map { $0.url.path(within: card) }.joined(separator: " + ")) in \(kept.lastPathComponent)")
                    continue
                }
                var isSetAside = false
                for file in shot {
                    await Task.yield()
                    // Again, as the stamp must be from just before it's copied.
                    try noteCopying(file, from: card)
                    guard let (copy, _) = try await take(file, from: card, to: bin.appending(path: file.url.path(within: card)), for: record, unread: &unread) else { continue }
                    setAsideFiles.append(copy)
                    isSetAside = true
                    Self.note("Set aside in the Rejected bin: \(file.url.path(within: card))")
                }
                if isSetAside { setAside += 1 }
            }
            if let first = unread.first, staged.isEmpty, setAsideFiles.isEmpty, !isAnySafeAlready { throw first }
            if !unread.files.isEmpty {
                record.unread = unread.files.map { $0.url.path(within: card) }
                let missed = Set(plan.transfers.filter { unread.files.contains($0.file) }.map(\.shot))
                // An edit or a clip's extras alone aren't the shot.
                let whole = record.entries.filter { !CardScanner.isSideFile(($0.originalName as NSString).pathExtension.lowercased()) }
                record.shots -= missed.subtracting(whole.map(\.shot)).count
            }
            record.rejectedShots = setAside
            if setAside == 0 { record.rejectFolder = nil }
            record.requestPhotos(of: plan)
            try record.finishStaging()
            // Saved only now, so the upload never starts on a half-copied card.
            try record.save()
            try await record.settle()
            await copyAhead.endImport(succeeded: true, unread: unread.files)
            await refreshKeptCopies()
        } catch {
            await abandon(record, staged: staged, setAside: setAsideFiles, in: RejectedBin.root.appending(path: binFolder, directoryHint: .isDirectory))
            await copyAhead.endImport(succeeded: false)
            throw error
        }
        return record
    }

    /// Records the card's files to be uploaded straight from it, each read in full for the hash its
    /// upload is checked against. Nothing is copied, and the rejects stay on the card.
    private func fingerprint(_ plan: ImportPlan, from card: URL) async throws -> ImportRecord {
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: CardScanner.name(of: card),
            shots: plan.shots, rejectedShots: 0, entries: []
        )
        record.destination = plan.destination
        record.volume = choice?.volume
        record.readsCard = card
        var unread = Unread()
        for transfer in plan.transfers {
            try noteCopying(transfer.file, from: card)
            guard let hash = try await hash(transfer.file, from: card, unread: &unread) else { continue }
            Self.note("Read and fingerprinted, to upload from the card: \(transfer.file.url.path(within: card)) (\(transfer.file.size.formatted(.byteCount(style: .file))), SHA-256 \(hash.prefix(16)))")
            record.entries.append(ImportRecord.Entry(
                shot: transfer.shot,
                folder: (transfer.destination as NSString).deletingLastPathComponent,
                originalName: transfer.file.url.lastPathComponent,
                size: transfer.file.size,
                hash: hash,
                state: .staged,
                day: transfer.day,
                beside: transfer.beside
            ))
        }
        if let first = unread.first, record.entries.isEmpty { throw first }
        if !unread.files.isEmpty {
            record.unread = unread.files.map { $0.url.path(within: card) }
            let missed = Set(plan.transfers.filter { unread.files.contains($0.file) }.map(\.shot))
            let whole = record.entries.filter { !CardScanner.isSideFile(($0.originalName as NSString).pathExtension.lowercased()) }
            record.shots -= missed.subtracting(whole.map(\.shot)).count
        }
        record.requestPhotos(of: plan)
        try record.save()
        try await record.settle()
        return record
    }

    /// The hash of `file` read in full, or nil if it can't be read, which is noted in `unread`. Throws if
    /// the card has gone.
    private func hash(_ file: CardFile, from card: URL, unread: inout Unread) async throws -> String? {
        let read = copiedBytes
        for attempt in 1...2 {
            do {
                guard unread.inARow < Self.unreadableInARow else { throw FileTransfer.Unreadable(underlying: NotTried()) }
                let progress = ProgressBatch { [weak self] in self?.copiedBytes += $0 }
                defer { progress.flush() }
                let hash = try await Self.hashFile(file.url, progress: progress.add)
                unread.noteRead()
                return hash
            } catch let error as FileTransfer.Unreadable {
                copiedBytes = read
                let isWorthTrying = attempt == 1 && unread.inARow < Self.unreadableInARow
                if isWorthTrying { try await Task.sleep(for: retryDelay) }
                try noteCopying(file, from: card)
                if isWorthTrying { continue }
                Self.problem("Going on without \(file.url.path(within: card)), which couldn't be read: \(String(describing: error.underlying))")
                unread.add(file, error)
                copyTotal -= file.size
                return nil
            }
        }
        return nil
    }

    @concurrent
    private static func hashFile(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        try FileTransfer.hash(of: url, isSource: true, progress: progress)
    }

    /// The card's files an import couldn't read, and so goes on without.
    private struct Unread {
        private(set) var files: Set<CardFile> = []
        private(set) var first: (any Error)?
        private(set) var inARow = 0

        mutating func add(_ file: CardFile, _ error: any Error) {
            files.insert(file)
            first = first ?? error
            inARow += 1
        }

        mutating func noteRead() { inARow = 0 }
    }

    /// As `take(_:to:for:)`; nil if the card's file can't be read, which is noted in `unread`. Throws if it's
    /// the card that has gone, or if anything else is wrong.
    private func take(_ file: CardFile, from card: URL, to destination: URL, for record: ImportRecord, unread: inout Unread) async throws -> (copy: CopyAhead.Taken, wasAhead: Bool)? {
        let copied = copiedBytes
        for attempt in 1...2 {
            do {
                let taken = try await take(file, to: destination, for: record, isReading: unread.inARow < Self.unreadableInARow)
                if !taken.wasAhead { unread.noteRead() }
                return taken
            } catch let error as FileTransfer.Unreadable {
                copiedBytes = copied
                let isWorthTrying = attempt == 1 && unread.inARow < Self.unreadableInARow
                // A card that's pulled out can stop being read a moment before it's gone.
                if isWorthTrying { try await Task.sleep(for: retryDelay) }
                try noteCopying(file, from: card)
                if isWorthTrying { continue }
                Self.problem("Going on without \(file.url.path(within: card)), which couldn't be read: \(String(describing: error.underlying))")
                unread.add(file, error)
                copyTotal -= file.size
                return nil
            }
        }
        return nil
    }

    private struct NotTried: LocalizedError {
        var errorDescription: String? { "Too many files before it couldn't be read" }
    }

    /// The copy of `file` made ahead, or one made now, at `destination`. That is kept with those made
    /// ahead at once, for if the import fails or is cut off.
    private func take(_ file: CardFile, to destination: URL, for record: ImportRecord, isReading: Bool) async throws -> (copy: CopyAhead.Taken, wasAhead: Bool) {
        let modified = try FileTransfer.Unreadable.telling { try CardCopies.modificationDate(of: file.url) }
        if let hash = copyAhead.take(file, to: destination) {
            copiedBytes += file.size
            return (CopyAhead.Taken(file: file, url: destination, modified: modified, hash: hash), true)
        }
        guard isReading else { throw FileTransfer.Unreadable(underlying: NotTried()) }
        let hash = try await copy(file.url, to: destination)
        let made = CopyAhead.Taken(file: file, url: destination, modified: modified, hash: hash)
        if !(await copyAhead.keep([made])).isEmpty { record.markOnlyCopies() }
        return (made, false)
    }

    /// Removes what a failed import had copied, once all of it is with the card's copies made ahead:
    /// the card is untouched, but may never be read again. Anything that can't be kept there stays where it is.
    private func abandon(_ record: ImportRecord, staged: [CopyAhead.Taken], setAside: [CopyAhead.Taken], in bin: URL) async {
        func remove(_ copies: [CopyAhead.Taken], except left: [CopyAhead.Taken]) {
            let left = Set(left.map(\.url))
            for copy in copies where !left.contains(copy.url) { try? FileManager.default.removeItem(at: copy.url) }
        }
        let stagedLeft = await copyAhead.keep(staged)
        if stagedLeft.isEmpty {
            record.discard()
        } else {
            Self.problem("\(stagedLeft.count) of the files copied from \(record.cardName) couldn't be kept for another try, so they stay among the staged copies (import \(record.id))")
            record.markOnlyCopies()
            record.removeRecord()
            remove(staged, except: stagedLeft)
            unreadableImports.insert(record.id)
        }
        let setAsideLeft = await copyAhead.keep(setAside)
        if setAsideLeft.isEmpty {
            // It had a name of its own; any other folder without a record may hold the only copies.
            try? FileManager.default.removeItem(at: bin)
        } else {
            Self.problem("\(setAsideLeft.count) of the rejects copied from \(record.cardName) couldn't be kept for another try, so they stay in the Rejected bin (\(bin.lastPathComponent))")
            remove(setAside, except: setAsideLeft)
        }
    }

    /// Leaves the shots `files` are of out of what erasing is said to do. They're kept without this, as
    /// `basis(of:imported:)` has no copy of them.
    private func noteUnread(_ files: [String], of plan: ImportPlan, on card: URL) {
        let unread = Set(files)
        func isWhole(_ shot: [CardFile]) -> Bool { !shot.contains { unread.contains($0.url.path(within: card)) } }
        shotsOnCard = plan.cardShots.count(where: isWhole) - (readsCard ? plan.rejected.count(where: isWhole) : 0)
        if !readsCard { rejectedShots = plan.rejected.count(where: isWhole) }
    }

    private struct CardRemoved: LocalizedError {
        var errorDescription: String? { "The card was removed while it was being copied" }
    }

    /// Takes the file's stamp before it's copied. Throws if the card has gone, as the rest could
    /// then be read from another in its place.
    private func noteCopying(_ file: CardFile, from card: URL) throws {
        guard choice?.isCardPresent == true else { throw CardRemoved() }
        choice?.copied[file.url.path(within: card)] = FileStamp(of: file.url)
    }

    private func copy(_ source: URL, to destination: URL) async throws -> String {
        let progress = ProgressBatch { [weak self] in self?.copiedBytes += $0 }
        defer { progress.flush() }
        return try await copyFile(source, destination, progress.add)
    }

    @concurrent
    static func copyFile(_ source: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        try FileTransfer.copyVerified(source, to: destination, keepsDate: true, progress: progress)
    }

    // MARK: The card

    /// Leaves the card, or erases what's safe to, or leaves it in the reader to be erased once the
    /// upload is done, as the user chose. A card that's left, or erased with nothing left on it, is
    /// ejected if `ejectsCard`.
    func finish(_ action: CardAction) {
        guard step == .choosing, !isRetired, let choice else { return }
        let card = choice.card
        // Erasing only ever does what was offered.
        switch (action, eraseMode) {
        case (.leave, _), (.eraseNow, .now), (.eraseWhenUploaded, .afterUpload): break
        default: return
        }
        if action == .eraseNow, currentJob?.readsCard != nil { return }
        // The latest choice for a card is the one that counts.
        cancelErasing(card, because: .cancelled)
        saveUnsaved()
        couldNotSaveChoice = !unsaved.isEmpty
        guard unsaved.isEmpty else {
            step = .failed("Takeup couldn't save your choice for \(cardName), so it won't be erased.\(untouched) Check that this \(Device.name) has free space.")
            return
        }
        switch action {
        case .leave where currentJob?.readsCard != nil:
            Self.note("Leaving \(CardScanner.name(of: card)) in, as its shots are uploaded from it")
            record(.left, kept: nil)
            Announcer.say("Leave \(cardName) in until its shots are \(destination.located).", .important)
            done()
            nudge()
        case .leave:
            Self.note("Done with \(CardScanner.name(of: card)) without erasing it")
            record(currentJob?.eraseStarted == true ? .partlyErased : .left, kept: nil)
            eject(card)
        case .eraseNow:
            eraseNow(choice)
        case .eraseWhenUploaded:
            let erase = choice.erase(.afterUpload)
            guard let id = currentJobID else { return }
            do {
                try update(id) { $0.pendingErase = erase }
            } catch {
                // It's held in memory even so, where it would still be acted on.
                if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].pendingErase = nil }
                couldNotSaveChoice = true
                Self.problem("Couldn't save the choice to erase \(cardName) once it's uploaded, so it was left as it is: \(error)")
                step = .failed("\(cardName) won't be erased, as Takeup couldn't save that choice: \(error.localizedDescription).\(untouched)")
                return
            }
            #if os(macOS)
            // The Mac sees every unmount, which calls the erase off.
            if !choice.offeredAgain, choice.volume != nil { stampsSinceCopied[id] = choice.copied }
            #endif
            Self.note("\(cardName) will be erased once its import is uploaded and checked (import \(id)); it stays in the reader until then")
            Announcer.say("Leave \(cardName) in. It's erased once its shots are confirmed \(destination.located).", .important)
            done()
            nudge()
        }
    }

    /// Deletes every shot that has a confirmed copy, the copies on this device included. Shots
    /// relying on the NAS are compared there in full first; any that can't be stay on the card, whole.
    private func eraseNow(_ choice: CardChoice) {
        let card = choice.card
        let erase = choice.erase(.now)
        guard let job = currentJob else { return }
        step = .cleaning
        updateKeepAwake()
        filesChecked = 0
        filesToCheck = erase.fileCount
        cardWork = Task {
            defer { updateKeepAwake() }
            var copies = copies(for: job, erase: erase)
            copies.copied = choice.copied
            var verdict = await CardEraser.check(erase, against: copies) { checked in
                Task { @MainActor in self.filesChecked = checked }
            }
            guard !verdict.cardMissing, !choice.gone.isSet else { return cardRemovedBeforeErasing() }
            let deletion: CardEraser.Deletion
            do {
                deletion = try await delete(&verdict, of: erase, for: job, copies, gone: choice.gone)
            } catch {
                Self.problem("Couldn't save that \(cardName) was about to be erased, so nothing was deleted from it: \(error)")
                step = .failed("Takeup couldn't save your choice for \(cardName), so it won't be erased.\(untouched) Check that this \(Device.name) has free space.")
                return
            }
            if deletion.interrupted {
                if deletion.deleted == 0 { return cardRemovedBeforeErasing() }
                // Left unrecorded, so putting the card back asks again whether to erase the rest.
                step = .failed("\(cardName) was removed partway through erasing. \(deletion.deleted) \(deletion.deleted == 1 ? "file was" : "files were") deleted from it, all safe on this \(Device.name) or \(destination.located). Put the card back in to finish erasing it.")
                return
            }
            let report = EraseReport(erasedShots: deletion.erasedShots, kept: verdict.kept + deletion.kept, failed: deletion.failed, interrupted: false)
            saveErased(job.id, report)
            if !report.failed.isEmpty {
                step = .failed("\(report.failed.count) \(report.failed.count == 1 ? "file" : "files") couldn't be deleted from the card, so it wasn't fully erased. Every shot is safe on this \(Device.name) or \(destination.located); the card was left in the reader.")
                return
            }
            eject(card, after: report)
        }
    }

    /// Deletes what `verdict` found erasable, less any rejects whose import was removed meanwhile. Saves
    /// first that it will, on the disk itself; throws if it can't, having deleted nothing.
    private func delete(_ verdict: inout CardEraser.Verdict, of erase: CardErase, for job: ImportRecord, _ copies: CardEraser.Copies, gone: Flag) async throws -> CardEraser.Deletion {
        // From here on, no import whose rejects this may rely on can be removed.
        deleting[job.id] = (erase.card, gone)
        defer { deleting[job.id] = nil }
        let startedBefore = jobs.first { $0.id == job.id }?.eraseStarted
        if !verdict.erasable.isEmpty {
            do {
                try update(job.id) { $0.eraseStarted = true }
                try await job.settle()
                if erase.mode == .afterUpload, eraseSetting() == .never { throw CancellationError() }
            } catch {
                if let index = jobs.firstIndex(where: { $0.id == job.id }) {
                    jobs[index].eraseStarted = startedBefore
                    unsaved.insert(job.id)
                }
                throw error
            }
        }
        keepRejectsNoLongerOpened(&verdict, of: erase, copies)
        Self.note("Erasing \(job.cardName): deleting \(verdict.erasable.count) shots, leaving \(verdict.kept.count)")
        for kept in verdict.kept { Self.note("Stays on the card (\(kept.reason.rawValue)): \(kept.shot)") }
        let deletion = await deleteFiles(verdict, erase.card, erase.volume, gone)
        if deletion.deleted == 0 { try? update(job.id) { $0.eraseStarted = startedBefore } }
        return deletion
    }

    /// Nothing is said of a card an earlier try may have erased part of.
    private var untouched: String { currentJob?.eraseStarted == true ? "" : " Nothing on the card was changed." }

    private func cardRemovedBeforeErasing() {
        Self.problem("\(cardName) was removed before it could be erased; nothing was deleted")
        step = .failed(currentJob?.eraseStarted == true
            ? "\(cardName) was removed before the rest of it could be erased. Put it back in to choose again."
            : "\(cardName) was removed before it could be erased. Nothing on it was changed. Put it back in to choose again.")
    }

    /// The copies erasing the card of `job` relies on.
    private func copies(for job: ImportRecord, erase: CardErase) -> CardEraser.Copies {
        CardEraser.Copies(
            entries: job.entries, staging: job.stagingFolder,
            uploads: target(job.destination).store,
            destination: target(erase.destination).store,
            bins: RejectedBin.folders(cardName: CardScanner.name(of: erase.card))
        )
    }

    /// An import whose folder held rejects may have been removed during the check, which can take hours.
    private func keepRejectsNoLongerOpened(_ verdict: inout CardEraser.Verdict, of erase: CardErase, _ copies: CardEraser.Copies) {
        guard !copies.bins.isEmpty, !Set(copies.bins).isSubset(of: RejectedBin.folders(cardName: CardScanner.name(of: erase.card))) else { return }
        verdict.keepRejects(of: erase)
    }

    private func saveErased(_ id: ImportRecord.ID, _ report: EraseReport) {
        stampsSinceCopied[id] = nil
        // Erasing keeps the folders it relied on for longer.
        defer { refreshRejectBins() }
        do {
            try update(id) { record in
                record.card = report.outcome == .notErased && record.eraseStarted == true ? .partlyErased : report.outcome
                record.keptOnCard = report.kept.count
                record.eraseReport = report
                record.pendingErase = nil
            }
        } catch {
            Self.problem("Couldn't save what erasing did (import \(id)): \(error)")
        }
    }

    private func record(_ outcome: ImportRecord.CardOutcome, kept: Int?) {
        try? update(currentJobID ?? UUID()) { record in
            record.card = outcome
            record.keptOnCard = kept
        }
    }

    /// Where each of the card's files has its copy once `record` has staged the import.
    private static func basis(of plan: ImportPlan, on card: URL, imported record: ImportRecord) -> [URL: CardErase.Basis] {
        var basis: [URL: CardErase.Basis] = [:]
        for request in plan.filesToConfirm {
            if let path = request.candidates.first { basis[request.file.url] = .atDestination(path) }
        }
        let unread = Set(record.unread ?? [])
        // Left on the card, with no copy, when there was no room to set them aside.
        for file in plan.rejectedFiles where record.readsCard == nil && !unread.contains(file.url.path(within: card)) { basis[file.url] = .rejected }
        let entries = Dictionary(record.entries.indices.map { (record.entries[$0].cardPath, $0) }, uniquingKeysWith: { a, _ in a })
        for transfer in plan.transfers {
            if let index = entries[transfer.file.url.path(percentEncoded: false)] { basis[transfer.file.url] = .imported(entry: index) }
        }
        return basis
    }

    /// Shots with a file whose only copy off the card is on this device: staged, or at a destination
    /// that's here.
    nonisolated static func shotsOnlyHere(_ shots: [[CardFile]], basis: [URL: CardErase.Basis], entries: [ImportRecord.Entry], destinationIsHere: Bool = false) -> Int {
        shots.filter { shot in
            // One with a file that has no copy stays on the card.
            shot.allSatisfy { basis[$0.url] != nil } && shot.contains { file in
                switch basis[file.url] {
                case .imported(let index): entries.indices.contains(index) && (destinationIsHere || entries[index].state == .staged)
                case .atDestination: destinationIsHere
                case .rejected, .nowhere, nil: false
                }
            }
        }.count
    }

    /// Counted as files are uploaded rather than when shown, as the progress shown changes many times a second.
    private func countShotsOnlyHere() {
        var count = 0
        if let choice, let job = currentJob, job.readsCard == nil {
            let isHere = choice.destination.copiesStayHere || job.destination?.copiesStayHere == true
            count = Self.shotsOnlyHere(choice.shots, basis: choice.basis, entries: job.entries, destinationIsHere: isHere)
        }
        if count != shotsOnlyHere { shotsOnlyHere = count }
    }

    /// How many shots erasing would leave on the card, as far as can be told before `CardEraser`
    /// checks them: any with a file neither copied by this import nor found on the NAS.
    nonisolated static func staying(_ shots: [[CardFile]], needing: [NASCheck.Request], confirmed: [URL: String]) -> Int {
        let needed = Set(needing.map(\.file.url))
        return shots.count { shot in
            shot.contains { needed.contains($0.url) && confirmed[$0.url] == nil }
        }
    }

    /// Ends the card's part of the import. It's ejected if `ejectsCard`, unless erasing left shots on
    /// it, which it's then opened again to show.
    private func eject(_ card: URL, after report: EraseReport? = nil) {
        var news = report.map { "\(Self.outcome(of: $0, on: cardName, startedBefore: currentJob?.eraseStarted == true).title). " } ?? ""
        let keepsShots = report.map { !$0.kept.isEmpty } ?? false
        var isEjected = false
        if !keepsShots, ejectsCard() {
            do {
                isEjected = try ejectCard(card)
            } catch {
                Self.problem("Couldn't eject \(CardScanner.name(of: card)): \(error)")
                step = .failed("\(news)\(cardName) couldn't be ejected: \(error.localizedDescription)")
                return
            }
        }
        if isEjected {
            Self.note("Ejected \(CardScanner.name(of: card))")
            news += "\(cardName) is ejected. You can remove it now."
        } else {
            Self.note("Done with \(CardScanner.name(of: card)), which is left in\(keepsShots ? " with shots still on it" : "")")
            #if os(iOS)
            news += "You can remove \(cardName) now."
            #endif
        }
        doneCard = DoneCard(card: card, name: cardName, isEjected: isEjected)
        Announcer.say(news, .important)
        done()
    }

    /// Unmounts and ejects `card` if it's a volume of its own; false if it isn't, as with a folder.
    static func ejectVolume(_ card: URL) throws -> Bool {
        #if os(macOS)
        guard (try? card.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true else { return false }
        try NSWorkspace.shared.unmountAndEjectDevice(at: card)
        return true
        #else
        // iPadOS has no ejecting; the card can simply be pulled out.
        return false
        #endif
    }

    /// Takeup is done with no card now, as one has been opened since.
    func forgetDoneCard() { doneCard = nil }

    /// Closes the card's part of the import; the upload carries on.
    func dismiss() { done() }

    /// Stops asking what happens to `card` once it's been pulled out. Left unrecorded, so
    /// putting it back asks again. Whatever is being done with it won't go on to erase what's in
    /// its place, and a card waiting to be erased once uploaded no longer will be. True if it was
    /// waiting.
    @discardableResult
    func cardRemoved(_ card: URL) -> Bool {
        if let choice, choice.card.isSameCard(as: card) {
            choice.gone.set(true)
            if step == .choosing {
                Self.note("\(cardName) was removed before it was decided whether to erase it")
                done()
            }
        }
        for deletion in deleting.values where deletion.card.isSameCard(as: card) { deletion.gone.set(true) }
        return cancelErasing(card, because: .cardRemoved)
    }

    /// `card` was closed, which on the iPad lets go of it, so a card waiting to be erased once
    /// uploaded no longer will be. True if it was waiting.
    @discardableResult
    func cardClosed(_ card: URL) -> Bool {
        cancelErasing(card, because: .cardClosed)
    }

    /// The card, or a folder on it, went with `volume`, even if it's mounted again at once.
    func volumeUnmounted(_ volume: URL) {
        let gone = ([choice?.card] + deleting.values.map(\.card) + jobs.filter(\.erasesWhenUploaded).map { $0.pendingErase?.card }).compactMap(\.self)
        for card in gone where card.isOnVolume(volume) {
            cardRemoved(card)
        }
    }

    /// Whether `card` is waiting to be erased once its import is uploaded.
    func erasesWhenUploaded(_ card: URL) -> Bool {
        jobs.contains { $0.erasesWhenUploaded && $0.pendingErase?.card.isSameCard(as: card) == true }
    }

    /// Gives up erasing any card waiting for its upload that isn't in the reader any more.
    func checkWaitingCards() {
        guard seesCards else { return }
        for job in jobs where job.erasesWhenUploaded {
            if let erase = job.pendingErase, !erase.isCardPresent { cancelErasing(erase.card, because: .cardRemoved) }
        }
    }

    /// The card picked last time is open again if it's still there, so any other is gone.
    func cardsRestored() {
        guard !seesCards else { return }
        seesCards = true
        checkWaitingCards()
        if waitsToErase { nudge() }
    }

    /// Leaves `job`'s card as it is after all. Nothing has been deleted from it yet.
    func stopErasing(_ job: ImportRecord) {
        guard let job = jobs.first(where: { $0.id == job.id }), job.erasesWhenUploaded, deleting[job.id] == nil else { return }
        skipErasing(job, because: .cancelled)
    }

    @discardableResult
    private func cancelErasing(_ card: URL, because reason: ImportRecord.NotErased) -> Bool {
        var cancelled = false
        for job in jobs where job.erasesWhenUploaded && job.pendingErase?.card.isSameCard(as: card) == true {
            // Deleting stops by itself if the card goes, and says how far it got.
            if deleting[job.id] != nil { continue }
            skipErasing(job, because: reason)
            cancelled = true
        }
        return cancelled
    }

    private func skipErasing(_ job: ImportRecord, because reason: ImportRecord.NotErased) {
        unansweredChecks.forget(job.id)
        stampsSinceCopied[job.id] = nil
        // Cut short earlier, as by a crash.
        let partly = job.eraseStarted == true
        Self.note("\(job.cardName) won't be erased after its import (\(job.id)), and \(partly ? "some of it may have been already" : "nothing was deleted from it"): \(reason.rawValue)")
        do {
            try update(job.id) { record in
                record.card = partly ? .partlyErased : .notErased
                record.notErased = partly ? nil : reason
                record.pendingErase = nil
            }
        } catch {
            Self.problem("Couldn't save that \(job.cardName) won't be erased: \(error)")
        }
        switch reason {
        case .cardRemoved where partly: tell("\(job.cardName) was only partly erased", "It was removed before Takeup could finish erasing it.")
        case .cardClosed where partly: tell("\(job.cardName) was only partly erased", "It was closed before Takeup could finish erasing it.")
        case .cardRemoved: tell("\(job.cardName) wasn't erased", "It was removed before Takeup could erase it, so everything is still on it.")
        case .cardClosed: tell("\(job.cardName) wasn't erased", "It was closed before Takeup could erase it, so everything is still on it.")
        case .cancelled, .sentElsewhere: break
        }
    }

    private func done() {
        step = .idle
        readsCard = false
        choice = nil
        currentJobID = nil
        // A card waiting to be erased that this step held off.
        if !cardsToErase.isEmpty || hasUnsaved || hasTestFilesToRemove { nudge() }
        // The uploads may have ended while this step was still going on.
        if activity == .idle { onIdle() }
    }

    /// Asks again what happens to `card` when its last import was interrupted, as by quitting,
    /// before that was decided. Erasing relies only on the import's record: a file is safe to
    /// delete once its copy is in the import or the Rejected bin, or confirmed on the NAS, and
    /// each file the import copied is read again to make sure it's the same.
    /// `nasCopies` gives the NAS copy of card files believed to be there.
    func offerCardChoice(for card: URL, shots: [[CardFile]], nasCopies: [URL: String]) {
        let name = CardScanner.name(of: card)
        guard step == .idle, !isRetired,
              let job = jobs.filter({ $0.cardName == name && $0.recoveredFrom == nil }).max(by: { $0.started < $1.started }),
              job.card == nil, job.pendingErase == nil, !job.entries.isEmpty || job.rejectFolder != nil
        else { return }
        let current = target(nil).destination
        let mode = eraseSetting()
        guard mode != .never else { return }
        let imported = Dictionary(job.entries.indices.map { (job.entries[$0].fileKey, $0) }, uniquingKeysWith: { a, _ in a })
        // Two shots can have one name and size, so by path first; but the card may be mounted elsewhere now.
        let importedAt = Dictionary(job.entries.indices.map { ("\(job.entries[$0].cardPath)|\(job.entries[$0].size)", $0) }, uniquingKeysWith: { a, _ in a })
        let bins = RejectedBin.folders(cardName: name)
        var basis: [URL: CardErase.Basis] = [:]
        for file in shots.joined() {
            if let index = importedAt["\(file.url.path(percentEncoded: false))|\(file.size)"] ?? imported[ImportRecord.fileKey(file)] {
                basis[file.url] = .imported(entry: index)
            } else if RejectedBin.holdsCopy(of: file, from: card, in: bins) {
                basis[file.url] = .rejected
            } else if let path = nasCopies[file.url] {
                basis[file.url] = .atDestination(path)
            }
        }
        let volume = CardErase.volumeID(of: card)
        guard Self.isCard(of: job, volume: volume, holding: Array(basis.values)) else { return }
        // Anything else stays on the card unless the NAS has it; no candidates means it stays.
        let needing = shots.joined().filter { file in
            switch basis[file.url] {
            case .imported, .rejected: false
            default: true
            }
        }.map { file in
            NASCheck.Request(file: file, candidates: nasCopies[file.url].map { [$0] } ?? [])
        }
        // `nasCopies` were found at the destination in use.
        choice = CardChoice(card: card, volume: volume, shots: shots, filesToConfirm: needing, destination: current, basis: basis, offeredAgain: true)
        eraseMode = mode
        cardName = name
        shotsOnCard = shots.count
        importedShots = job.shots
        rejectedShots = shots.count { $0.contains { basis[$0.url] == .rejected } }
        let confirms = target(current).store.canReadBack
        shotsStaying = Self.staying(shots, needing: needing.filter { $0.candidates.isEmpty || !confirms }, confirmed: [:])
        currentJobID = job.id
        Self.note("Asking again what happens to \(name), as its import (\(job.id)) ended before that was decided; \(needing.count) files rely on the NAS")
        step = .choosing
    }

    /// Whether the card with `volume`, whose files with copies are `holding`, can be the one `job` is
    /// from. Two often share a name, and what's on the NAS says nothing of which it is; but an erase cut
    /// short can have left nothing else on the right one. Some cards have no ID.
    nonisolated static func isCard(of job: ImportRecord, volume: String?, holding: [CardErase.Basis]) -> Bool {
        if let known = job.volume, let volume, known != volume { return false }
        if holding.contains(where: { if case .atDestination = $0 { false } else { true } }) { return true }
        return !holding.isEmpty && job.eraseStarted == true && job.volume == volume
    }

    // MARK: Uploading

    /// Loads earlier imports and uploads whatever they left unfinished, as on launch.
    func startWorking() {
        guard worker == nil, !isRetired else { return }
        let saved = ImportRecord.saved()
        jobs = saved.records.reversed()
        unreadableImports = saved.unreadable
        for job in pendingJobs {
            Self.note("Unfinished import from \(job.cardName) (\(job.id)) found at launch: \(job.entries.filter { $0.state == .staged }.count) files to upload")
        }
        recordDestinations()
        removeAbandonedStaging(known: saved.known)
        removeOldStaging()
        Task { await refreshKeptCopies() }
        watchForNAS()
        worker = Task { await runUploads() }
    }

    #if TEST_MODE
    /// Takes up imports recorded elsewhere, as it does those found at launch.
    func add(_ records: [ImportRecord]) {
        guard !isRetired else { return }
        jobs = (jobs + records).sorted { $0.started > $1.started }
        refreshRejectBins()
        retryAll()
    }
    #endif

    /// Gives unfinished imports from before destinations were recorded the one in use, so a later
    /// change in Settings doesn't move them. One that isn't set up yet would strand them for good.
    private func recordDestinations() {
        let current = target(nil).destination
        guard current.isConfigured else { return }
        for job in pendingJobs where job.destination?.isConfigured != true {
            try? update(job.id) { $0.destination = current }
        }
    }

    /// Removes staged copies of an import that was quit while copying, and so never got a record, if all
    /// are also listed among a card's copies made ahead, for another try, or in the Rejected bin folder
    /// of a saved import, as after a quit while recovering them. Any others without a record may be the
    /// only copies, so they stay.
    private func removeAbandonedStaging(known: Set<ImportRecord.ID>?) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: ImportRecord.staging, includingPropertiesForKeys: nil)) ?? []
        lazy var listed = copyAhead.listed()
        lazy var binned = jobs.compactMap(RejectedBin.folder(of:)).reduce(into: [FileStamp: URL]()) { found, bin in
            for stamp in RejectedBin.stamps(in: bin) { found[stamp] = bin }
        }
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), known?.contains(id) != true else { continue }
            guard ImportRecord.isIncomplete(folder) else {
                Self.problem("Keeping copies that have no import record: \(folder.lastPathComponent)")
                unreadableImports.insert(id)
                continue
            }
            guard known != nil else { continue }
            let left = ImportRecord.clearIncomplete(folder) { file in
                guard let stamp = FileStamp(of: file) else { return false }
                // The bin is emptied at launch too.
                return listed.contains(stamp) || binned[stamp].map(RejectedBin.keep) ?? false
            }
            if left == 0 {
                Self.note("Removed copies left by an import that was quit while copying: \(folder.lastPathComponent)")
            } else {
                Self.problem("Keeping \(left) copies left by an import that was quit while copying, as not all are listed elsewhere: \(folder.lastPathComponent)")
                unreadableImports.insert(id)
            }
        }
    }

    /// Stops for good, before sample shots are entered or left. A copy, upload or erase under way is
    /// finished first, so nothing is still writing once the folders change; nothing new is started.
    func retire() async {
        isRetired = true
        network.cancel()
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        #else
        let center = NotificationCenter.default
        #endif
        observers.forEach(center.removeObserver)
        observers = []
        await cardWork?.value
        _ = await exporting?.result
        nudge()
        await worker?.value
    }

    /// Wakes the uploads if they're waiting, as when the NAS might be back.
    func nudge() {
        alarm?.cancel()
        alarm = nil
        if wake == nil { nudged = true }
        wake?.resume()
        wake = nil
    }

    /// Not while its card is decided on, or while files are deleted that may rely on its rejects.
    func canForget(_ job: ImportRecord) -> Bool {
        job.isFinished && (step == .idle || job.id != currentJobID) && !isDeleting(fromCardNamed: job.cardName)
            && export?.imports.contains(job.id) != true && place == SampleShots.place
    }

    private func isDeleting(fromCardNamed name: String) -> Bool {
        jobs.contains { $0.cardName == name && deleting[$0.id] != nil }
    }

    /// Removes a finished import from the history.
    func forget(_ job: ImportRecord) {
        guard canForget(job) else { return }
        Self.note("Removed the import from \(job.cardName) (\(job.id)) from the history")
        job.discard()
        jobs.removeAll { $0.id == job.id }
        unsaved.remove(job.id)
        rejectBins[job.id] = nil
    }

    /// Whether `job` can be given up on: anything of it is still to send, and nothing else needs it now.
    func canRemove(_ job: ImportRecord) -> Bool {
        !job.isFinished && job.hasStaged && job.id != currentJobID && export?.imports.contains(job.id) != true
            && !isDeleting(fromCardNamed: job.cardName) && !isRetired && place == SampleShots.place
    }

    /// Gives up on an unfinished import, deleting the copies of it on this device. What has arrived stays
    /// where it is, and its card is left as it is.
    func remove(_ id: ImportRecord.ID) {
        guard let job = jobs.first(where: { $0.id == id }), canRemove(job) else { return }
        Self.note("Removed the unfinished import from \(job.cardName) (\(id)), with the copies here of \(job.entries.filter { $0.state == .staged }.count) files that hadn't been sent")
        job.discard()
        jobs.removeAll { $0.id == id }
        unsaved.remove(id)
        rejectBins[id] = nil
        troubled[id] = nil
        retryAll()
    }

    /// The same for imports whose records can't be read.
    func removeUnreadable(_ ids: Set<ImportRecord.ID>) {
        guard !isRetired, place == SampleShots.place, export?.imports.isDisjoint(with: ids) != false else { return }
        for id in ids.intersection(unreadableImports) {
            Self.note("Removed the import \(id), whose record couldn't be read, with its copies here")
            ImportRecord.discard(id)
            unreadableImports.remove(id)
        }
    }

    private func runUploads() async {
        while !isRetired {
            nudged = false
            saveUnsaved()
            recordDestinations()
            let pending = Array(pendingJobs.reversed())
            guard !pending.isEmpty || !cardsToErase.isEmpty else {
                set(.idle)
                // Checked now and then too, for a Mac that stays open for days.
                let wait: Duration = unsaved.isEmpty ? .seconds(6 * 3600) : .seconds(60)
                await pause(min(wait, await removeTestFiles() ?? wait))
                removeOldStaging()
                continue
            }
            // Each import goes as far as it can, as one may wait for a drive another has no need of.
            var problems: [UploadProblem] = []
            var unreachable: Set<String> = []
            for id in pending.map(\.id) {
                if isRetired { return }
                // Read afresh, as it may have been sent elsewhere while another was uploading.
                guard let job = jobs.first(where: { $0.id == id }), job.hasStaged || job.waitsForPhotos else { continue }
                if let held = held[job.id], held.until > .now {
                    problems.append(held.problem)
                    continue
                }
                let target = self.target(job.destination)
                guard !job.hasStaged || !unreachable.contains(target.key) else { continue }
                do {
                    if job.hasStaged {
                        try await target.store.connectInBackground()
                        guard isHeaded(id, to: job.destination) else { continue }
                        Self.note("Uploading \(job.entries.filter { $0.state == .staged }.count) files from \(job.cardName) (\(job.id)) to \(target.key)")
                        set(.uploading(job.id))
                        if target.store is PhotosStore {
                            try await addToLibrary(job.id, at: target)
                        } else {
                            try await send(job.id, to: target)
                        }
                    } else if !job.isCardPresent {
                        // Only adding to Photos is left, from the card.
                        throw CardNeeded(cardName: job.cardName)
                    }
                    reported = nil
                    held[job.id] = nil
                } catch {
                    // Of no interest once it's headed elsewhere, which the nudge for that tries next.
                    guard isHeaded(id, to: job.destination) else { continue }
                    let problem = await UploadProblem.classify(error, at: target)
                    // Asking the destination can take a while.
                    guard isHeaded(id, to: job.destination) else { continue }
                    problems.append(problem)
                    if problem.needsUser {
                        let failures = held[job.id]?.failures ?? 0
                        held[job.id] = (problem, .now + Self.backoff[min(failures, Self.backoff.count - 1)], failures + 1)
                    } else {
                        unreachable.insert(target.key)
                    }
                    noteStopped(problem, error)
                }
                await addShotsToPhotos(of: id)
            }
            await NASCheck.saveRemembered()
            finishUploaded()
            problems += await eraseUploadedCards()
            if isRetired { return }
            let testFilesWait = await removeTestFiles()
            guard let problem = problems.first(where: \.needsUser) ?? problems.first else {
                failures = 0
                continue
            }
            set(.stopped(problem))
            let wait = min(Self.backoff[min(failures, Self.backoff.count - 1)], testFilesWait ?? .seconds(3600))
            // Nothing says when a folder is back, and looking for one costs next to nothing.
            let waitsForFolder = problems.contains { if case .waiting(let destination) = $0 { destination.kind == .folder } else { false } }
            await pause(waitsForFolder ? min(wait, Self.folderWait) : wait)
            failures += 1
        }
    }

    /// Removes test files wherever no import still needs them: not while one is being planned, copied or decided
    /// on, nor before its files have all arrived and its card has been erased, which relies on them. Returns
    /// when to try again, if there's more to do.
    private func removeTestFiles() async -> Duration? {
        #if TEST_MODE
        guard let testCleaner, testCleaner.hasWork else { return nil }
        func isFree(_ key: String) -> Bool {
            guard !isRetired, !holdsDestination, !isPlanning() else { return false }
            return !jobs.contains { job in
                guard !job.isFinished || job.erasesWhenUploaded else { return false }
                return ([job.destination, job.pendingErase?.destination].compactMap(\.self) + job.places).contains { target($0).key == key }
            }
        }
        let wait = await testCleaner.tidy(isFree: isFree)
        if activity == .idle { onIdle() }
        return wait ?? (testCleaner.hasWork && isPlanning() ? .seconds(5) : nil)
        #else
        return nil
        #endif
    }

    // MARK: Sending elsewhere

    struct CannotRedirect: LocalizedError {
        var errorDescription: String? { "This import can't be sent there anymore." }
    }

    /// The destination in use, when `job` is headed elsewhere and has files that aren't there yet. Not
    /// Photos, as what goes there was chosen when the import was copied.
    func alternative(for job: ImportRecord) -> Destination? {
        guard !SampleShots.isOn, !isRetired, job.hasStaged, job.id != currentJobID,
              destinationInUse.isConfigured, destinationInUse.kind != .photos, let destination = job.destination,
              target(destination).key != target(destinationInUse).key
        else { return nil }
        return destinationInUse
    }

    /// Sends the files of `id` that haven't arrived yet to `new`, the destination in use, instead. A
    /// file being uploaded now finishes where it was going, and counts as there. The card is then left
    /// as it is.
    func redirect(_ id: ImportRecord.ID, to new: Destination) async throws {
        if let place = new.folder, new.kind == .folder, let refusal = await Self.refusal(for: place, cards: cards) { throw refusal }
        guard place == SampleShots.place, let index = jobs.firstIndex(where: { $0.id == id }),
              alternative(for: jobs[index]) == new, target(nil).destination == new, let old = jobs[index].destination
        else { throw CannotRedirect() }
        var record = jobs[index]
        record.redirect(from: old, to: new)
        // Only once it's saved, or a launch would find it headed for the old place, erase and all.
        try record.save()
        jobs[index] = record
        unsaved.remove(id)
        troubled[id] = nil
        Self.note("Import from \(record.cardName) (\(id)): \(record.entries.filter { $0.state == .staged }.count) files now go to \(target(new).key) instead of \(target(old).key), where \(record.entries.filter { $0.sentTo != nil }.count) have gone\(record.notErased == .sentElsewhere ? "; its card won't be erased" : "")")
        retryAll()
    }

    /// Every card that's open, being imported or waiting to be erased.
    private var cards: [URL] {
        [openCard(), choice?.card].compactMap(\.self) + jobs.filter(\.erasesWhenUploaded).compactMap { $0.pendingErase?.card }
    }

    /// Why nothing may be sent to `place`, as when it has come to be on a card since it was chosen.
    @concurrent
    private static func refusal(for place: FolderPlace, cards: [URL]) async -> FolderPlace.Refusal? {
        guard let folder = FolderAccess.open(place) else { return nil }
        return ([nil] + cards).lazy.compactMap { FolderPlace.refusal(for: folder, card: $0) }.first
    }

    // MARK: Copies of failed imports

    func refreshKeptCopies() async {
        let place = place
        let found = await copyAhead.kept()
        guard place == SampleShots.place else { return }
        if found != keptCopies { keptCopies = found }
    }

    func canRemove(_ kept: KeptCopies) -> Bool { export?.kept != kept.id && !isRetired && place == SampleShots.place }

    func remove(_ kept: KeptCopies) async {
        guard canRemove(kept) else { return }
        _ = await copyAhead.remove(kept)
        await refreshKeptCopies()
    }

    // MARK: Exporting

    /// Copies being made of staged files, into a folder the user picked.
    struct Export: Equatable {
        var imports: Set<ImportRecord.ID> = []
        var kept: KeptCopies.ID?
        var done = 0
        var total = 0
    }

    struct Exported: Equatable, Sendable {
        /// Including any that were there already, from exporting before.
        var copied = 0
        var total = 0
        /// Why the first that wasn't copied wasn't.
        var problem: String?
        /// What the UI calls the folder.
        let folder: String
    }

    private(set) var export: Export?
    @ObservationIgnored private var exporting: Task<Exported, any Error>?

    func exportNote(for imports: Set<ImportRecord.ID>) -> String? {
        export.flatMap { $0.kept == nil && $0.imports == imports ? Self.note(on: $0) : nil }
    }

    func exportNote(for kept: KeptCopies) -> String? {
        export.flatMap { $0.kept == kept.id ? Self.note(on: $0) : nil }
    }

    private static func note(on export: Export) -> String {
        export.total > 0 ? "Exporting \(export.done) of \(export.total) files" : "Exporting"
    }

    /// Copies every file of `imports` that's still on this device into the folder at `url`, in the
    /// layout's subfolders, each read back and checked. Never replaces a file, and changes nothing about
    /// the imports. Ones whose records can't be read are copied as they were staged.
    func export(_ imports: Set<ImportRecord.ID>, to url: URL) async throws -> Exported {
        try await run(Export(imports: imports), to: url) {
            let records = self.jobs.filter { imports.contains($0.id) }
            var shots: [[StagedCopy]] = []
            for record in records { shots += await Self.stagedCopies(of: record) }
            for id in imports.subtracting(records.map(\.id)) { shots += await Self.copies(in: ImportRecord.stagingFolder(of: id)) }
            return shots
        }
    }

    /// The same for what a failed import left, in the card's own folders.
    func export(_ kept: KeptCopies, to url: URL) async throws -> Exported {
        try await run(Export(kept: kept.id), to: url) { await Self.copies(in: kept.folder) }
    }

    private func run(_ new: Export, to url: URL, _ shots: @escaping () async -> [[StagedCopy]]) async throws -> Exported {
        guard export == nil, !isRetired, place == SampleShots.place else { throw CancellationError() }
        export = new
        updateKeepAwake()
        let work = Task { try await copyOut(new, to: url, shots) }
        exporting = work
        defer {
            export = nil
            exporting = nil
            updateKeepAwake()
            if activity == .idle { onIdle() }
        }
        return try await work.value
    }

    private func copyOut(_ what: Export, to url: URL, _ list: () async -> [[StagedCopy]]) async throws -> Exported {
        let place = try await Self.place(at: url, cards: cards)
        let store = FolderStore(place: place)
        let shots = await list()
        var result = Exported(total: shots.joined().count, folder: place.phrase)
        export?.total = result.total
        Self.note("Exporting \(result.total) files of \(what.kept ?? what.imports.map(\.uuidString).sorted().joined(separator: ", ")) to \(url.path(percentEncoded: false))")
        var inARow = 0
        for shot in shots {
            guard !isRetired else { break }
            do {
                try await Self.export(shot, to: store) { self.export?.done += 1 }
                result.copied += shot.count
                inARow = 0
            } catch {
                result.copied += error.copied
                result.problem = result.problem ?? error.underlying.localizedDescription
                Self.problem("Couldn't export \(shot.map(\.entry.originalName).joined(separator: " + ")): \(String(describing: error.underlying))")
                inARow += 1
                guard inARow < Self.failuresInARow, await store.checkConnected() else { break }
            }
        }
        Self.note("Exported \(result.copied) of \(result.total) files")
        return result
    }

    /// A staged file, and the entry it's exported as: in its subfolder, and not sent anywhere yet.
    private struct StagedCopy: Sendable {
        let file: URL
        let entry: ImportRecord.Entry
    }

    private struct PartlyExported: Error {
        let copied: Int
        let underlying: any Error
    }

    @concurrent
    private static func place(at url: URL, cards: [URL]) async throws -> FolderPlace {
        let place = try FolderAccess.choose(url, card: cards.first)
        if let refusal = await refusal(for: place, cards: cards) { throw refusal }
        return place
    }

    /// Those sent already too, as where they went may be what's gone.
    @concurrent
    private static func stagedCopies(of record: ImportRecord) async -> [[StagedCopy]] {
        let copies = record.entries.compactMap { entry -> StagedCopy? in
            let file = record.stagedURL(of: entry)
            guard file.fileExists || entry.state == .staged else { return nil }
            return StagedCopy(file: file, entry: ImportRecord.Entry(
                shot: entry.shot, folder: record.subfolder(of: entry), originalName: entry.originalName, size: entry.size, hash: entry.hash, state: .staged
            ))
        }
        return Dictionary(grouping: copies, by: \.entry.shot).sorted { $0.key < $1.key }.map(\.value)
    }

    /// Whatever is in `folder`, as there's no record to go by.
    @concurrent
    private static func copies(in folder: URL) async -> [[StagedCopy]] {
        let files = CardCopies.files(in: folder)
        let copies = files.map { file -> StagedCopy in
            let path = file.path(within: folder)
            // An edit named for one file of its shot, as `DSCF0001.RAF.xmp`, goes with that file.
            let named = file.deletingPathExtension()
            let shot = SidecarName.isSidecar(path) && files.contains(named) ? named.deletingPathExtension() : named
            return StagedCopy(file: file, entry: ImportRecord.Entry(
                shot: shot.path(percentEncoded: false), folder: (path as NSString).deletingLastPathComponent,
                originalName: file.lastPathComponent, size: Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), hash: "", state: .staged
            ))
        }
        return Dictionary(grouping: copies, by: \.entry.shot).sorted { $0.key < $1.key }.map(\.value)
    }

    @concurrent
    private static func export(_ shot: [StagedCopy], to store: FolderStore, copied: @MainActor () -> Void) async throws(PartlyExported) {
        var done = 0
        do {
            var entries = shot.map(\.entry)
            for index in entries.indices where entries[index].hash.isEmpty {
                let entry = entries[index]
                entries[index] = ImportRecord.Entry(shot: entry.shot, folder: entry.folder, originalName: entry.originalName, size: entry.size,
                                                    hash: try FileTransfer.hash(of: shot[index].file), state: .staged)
            }
            let names = try await nasNames(for: entries, at: store)
            for (index, name) in names.enumerated() {
                let free = try await freeName(name, for: entries[index], at: store)
                if !free.holdsEntry {
                    try await store.upload(shot[index].file, to: NASPath.join(entries[index].folder, free.name), hash: entries[index].hash) { _ in }
                }
                done += 1
                await copied()
            }
        } catch {
            throw PartlyExported(copied: done, underlying: error)
        }
    }

    /// The destination in use was changed, or how it's reached.
    func destinationChanged() {
        destinationInUse = target(nil).destination
        retryAll()
    }

    private func noteStopped(_ problem: UploadProblem, _ error: any Error) {
        // Waiting for a folder looks for it every few seconds.
        if case .stopped(problem) = activity, !problem.needsUser { return }
        Self.problem("Uploading stopped (\(problem.message)): \(error)")
    }

    /// Waits until `duration` is up or `nudge()` is called; nil waits for the nudge alone.
    private func pause(_ duration: Duration?) async {
        guard !isRetired else { return }
        guard !nudged else { return }
        await withCheckedContinuation { continuation in
            wake = continuation
            if let duration {
                alarm = Task {
                    try? await Task.sleep(for: duration)
                    if !Task.isCancelled { nudge() }
                }
            }
        }
    }

    private func set(_ activity: Activity) {
        guard activity != self.activity else { return }
        self.activity = activity
        updateKeepAwake()
        switch activity {
        case .stopped(let problem):
            if problem.needsUser, problem != reported {
                reported = problem
                tell("Uploads have stopped", problem.message)
            } else if !problem.needsUser, problem != announcedWait {
                announcedWait = problem
                Announcer.say(problem.message)
            }
        case .erasing:
            reported = nil
            announcedWait = nil
        case .uploading:
            // Each retry starts by uploading; what stopped it was already reported.
            break
        case .idle:
            reported = nil
            announcedWait = nil
            onIdle()
        }
    }

    var isKeepingAwake: Bool { keepAwake != nil }

    /// Keeps the Mac awake, and App Nap away, while files are moving or a card is being erased.
    private func updateKeepAwake() {
        let moving = step == .copying || step == .cleaning || export != nil || isRemovingTestFiles || {
            switch activity {
            case .uploading, .erasing: true
            case .idle, .stopped: false
            }
        }()
        if moving, keepAwake == nil {
            keepAwake = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying photos")
        } else if !moving, let token = keepAwake {
            ProcessInfo.processInfo.endActivity(token)
            keepAwake = nil
        }
    }

    /// Retries as soon as the NAS might be back: the network changes, the Mac wakes, or the
    /// share is mounted.
    private func watchForNAS() {
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retrySoon() }
        }
        network.start(queue: .global(qos: .utility))
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification]
        #else
        let center = NotificationCenter.default
        let names = [UIApplication.willEnterForegroundNotification]
        #endif
        #if os(macOS)
        // Watched here rather than by the window, which may be closed while uploads go on.
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let volume { self?.volumeUnmounted(volume) } }
        })
        #endif
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.retrySoon() }
            })
        }
    }

    private func retrySoon() {
        guard case .stopped = activity else {
            if hasTestFilesToRemove { nudge() }
            return
        }
        retryAll()
    }

    /// Tries everything again now, as after the user changes something that may have stopped it.
    func retryAll() {
        failures = 0
        held = [:]
        nudge()
    }

    private func isHeaded(_ id: ImportRecord.ID, to destination: Destination?) -> Bool {
        jobs.first { $0.id == id }?.destination == destination
    }

    /// Stops when the import is sent elsewhere, once the file in hand has finished or failed.
    private func send(_ id: ImportRecord.ID, to target: NAS.Target) async throws {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
        var isHeadedHere: Bool { isHeaded(id, to: job.destination) }
        let shots = Dictionary(grouping: job.entries.indices) { job.entries[$0].shot }
        let last = troubled[id] ?? []
        let ordered = shots.sorted { $0.key < $1.key }
        var failed: [(index: Int, error: any Error)] = []
        var inARow = 0
        /// Returns if the rest may still get there, and otherwise throws `error`.
        func goOn(without index: Int, _ error: any Error) async throws {
            // Taken out partway, which says nothing of the file or the destination.
            if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
            troubled[id, default: []].insert(index)
            failed.append((index, error))
            // No retry will help it, and it says nothing of the destination.
            if error is FolderStore.TooBig { return }
            inARow += 1
            guard inARow < Self.failuresInARow, !(error is any NeedsUser),
                  await UploadProblem.classify(error, at: target).needsUser, await target.store.checkConnected()
            else { throw error }
            Self.problem("Going on without \(job.entries[index].originalName), which couldn't be uploaded: \(error)")
        }
        for (_, indices) in ordered.filter({ last.isDisjoint(with: $0.value) }) + ordered.filter({ !last.isDisjoint(with: $0.value) }) {
            guard isHeadedHere, let current = jobs.first(where: { $0.id == id }) else { return }
            // What went elsewhere has no say in the names here. Sidecars go last, by their shot's name.
            let here = indices.filter { current.entries[$0].sentTo == nil }
            let indices = here.filter { !current.entries[$0].isSidecar } + here.filter { current.entries[$0].isSidecar }
            let entries = indices.map { current.entries[$0] }
            guard let firstStaged = indices.first(where: { current.entries[$0].state == .staged }) else { continue }
            var names: [String] = []
            do {
                // The first request on a connection closed while it was idle fails.
                try await withRetries(at: target, while: { isHeadedHere }) {
                    names = try await Self.nasNames(for: entries, at: target.store)
                }
            } catch {
                guard isHeadedHere else { return }
                try await goOn(without: firstStaged, error)
                continue
            }
            for (index, plannedName) in zip(indices, names) where current.entries[index].state == .staged {
                guard isHeadedHere else { return }
                let entry = current.entries[index]
                var plannedName = plannedName
                if entry.isSidecar, let latest = jobs.first(where: { $0.id == id })?.entries {
                    let shot = indices.map { latest[$0] }.filter { !$0.isSidecar }
                    // Held until its shot is there, as the name that gets may yet change.
                    if shot.contains(where: { $0.state == .staged }) { continue }
                    if entry.beside == nil, let sent = shot.first { plannedName = Self.name(of: entry, with: sent) }
                }
                var name = plannedName
                // The name is chosen afresh each time, as something else may have taken it since.
                do {
                    try await withRetries(at: target, while: { isHeadedHere }) {
                        let free = try await Self.freeName(plannedName, for: entry, at: target.store)
                        name = free.name
                        let destination = NASPath.join(entry.folder, name)
                        if free.holdsEntry {
                            Self.note("Already on the NAS from an earlier attempt, checked the same: \(destination)")
                            return
                        }
                        try await ActivityLog.timed("upload", "Uploading \(destination)", expected: .seconds(60)) {
                            try await self.sendFile(current.sourceURL(of: entry), to: destination, in: target.store, hash: entry.hash)
                        }
                        Self.note("Uploaded and verified: \(destination) (\(entry.size.formatted(.byteCount(style: .file))))")
                    }
                } catch {
                    guard isHeadedHere else { return }
                    try await goOn(without: index, error)
                    continue
                }
                inARow = 0
                troubled[id]?.remove(index)
                do {
                    try update(id) { record in
                        record.entries[index].nasName = name
                        record.entries[index].state = .uploaded
                        record.entries[index].checkedWhole = true
                        if record.destination != job.destination {
                            // The rest was sent elsewhere meanwhile.
                            record.entries[index].folder = entry.folder
                            record.entries[index].sentTo = record.earlierDestinations?.lastIndex { $0 == job.destination }
                        }
                    }
                } catch {
                    // The file arrived, so this says nothing of the destination. It's saved again later,
                    // and after quitting before then the file there is compared whole.
                    Self.problem("Couldn't save that \(name) was uploaded: \(error)")
                }
                await Self.remember(NASPath.join(entry.folder, name), fingerprintOf: current.sourceURL(of: entry), at: target)
            }
        }
        guard let first = failed.first else { return }
        // It names the file itself.
        if failed.count == 1, first.error is FolderStore.TooBig { throw first.error }
        throw UploadProblem.FilesFailed(
            files: failed.map { job.entries[$0.index].originalName }, destination: target.destination,
            reason: await UploadProblem.classify(first.error, at: target)
        )
    }

    /// A shot of an import to Photos whose files aren't what its asset would be made of.
    struct NotTaken: NeedsUser {
        let name: String
        var errorDescription: String? { "Photos doesn't take \(name) as it was imported." }
    }

    /// Adds each shot of an import headed for Photos as one asset, from the copies here or the card.
    /// Its files count as there once Photos has taken it, which is all that can be known, as Takeup
    /// can't read the library back. A shot that fails is tried again later; the rest go on. Stops when
    /// the import is sent elsewhere, once the shot in hand is added or has failed.
    private func addToLibrary(_ id: ImportRecord.ID, at target: NAS.Target) async throws {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
        let shots = Dictionary(grouping: job.entries.indices) { job.entries[$0].shot }
        var failed: [(names: [String], error: any Error)] = []
        for (shot, indices) in shots.sorted(by: { $0.key < $1.key }) {
            guard isHeaded(id, to: job.destination), let current = jobs.first(where: { $0.id == id }) else { return }
            let staged = indices.filter { current.entries[$0].state == .staged && current.entries[$0].sentTo == nil }
            guard !staged.isEmpty else { continue }
            let name = (shot as NSString).lastPathComponent
            let files = staged.map { (name: current.entries[$0].originalName, url: current.sourceURL(of: current.entries[$0])) }
            // The plan imported only what goes into the asset, RAW files included only when chosen then.
            guard let asset = PhotosAsset(files: files, includesRaw: true), asset.resources.count == files.count else {
                Self.problem("Not added to Photos, as its files aren't what Photos takes: \(name) (\(files.map(\.name).joined(separator: " + ")))")
                failed.append((files.map(\.name), NotTaken(name: name)))
                continue
            }
            let added: String
            do {
                added = try await ActivityLog.timed("upload", "Adding \(name) to Photos", expected: .seconds(60)) {
                    try await self.addToPhotos(asset)
                }
            } catch let refusal as PhotosLibrary.NotAllowed {
                throw refusal
            } catch {
                if !job.isCardPresent { throw CardNeeded(cardName: job.cardName) }
                Self.problem("Couldn't add \(name) to Photos: \(error)")
                failed.append((files.map(\.name), error))
                continue
            }
            Self.note("Added to Photos: \(name) (\(files.map(\.name).joined(separator: " + ")))")
            do {
                try update(id) { record in
                    for index in staged {
                        record.entries[index].state = .uploaded
                        if record.destination != job.destination {
                            // The rest was sent elsewhere meanwhile.
                            record.entries[index].folder = current.entries[index].folder
                            record.entries[index].sentTo = record.earlierDestinations?.lastIndex { $0 == job.destination }
                        }
                    }
                    var photos = record.photos ?? PhotosRequest(waiting: [], includesRaw: true)
                    photos.settle(shot, added: added)
                    record.photos = photos
                }
            } catch {
                // Saved again later. After quitting before then, it would be added again.
                Self.problem("Couldn't save that \(name) was added to Photos: \(error)")
            }
        }
        guard let first = failed.first else { return }
        throw UploadProblem.FilesFailed(
            files: failed.flatMap(\.names), destination: target.destination,
            reason: UploadProblem.classify(first.error, at: target.destination)
        )
    }

    /// Adds each shot of the import marked for Photos whose files are all on the destination, from
    /// the copies here or the card. One that can't be added is given up on, so the import can finish:
    /// it's on the destination either way.
    private func addShotsToPhotos(of id: ImportRecord.ID) async {
        guard let job = jobs.first(where: { $0.id == id }), let request = job.photos, job.isCardPresent else { return }
        for shot in request.waiting {
            guard let current = jobs.first(where: { $0.id == id }), let files = current.photosFiles(of: shot) else { continue }
            let name = (shot as NSString).lastPathComponent
            guard let asset = PhotosAsset(files: files, includesRaw: request.includesRaw) else {
                Self.problem("Not added to Photos, as nothing imported of it is a photo or video: \(name)")
                settlePhotos(of: id) { $0.settle(shot, failed: "Nothing imported of it is a photo or video.") }
                continue
            }
            do {
                let asset = try await addToPhotos(asset)
                Self.note("Added to Photos: \(name) (\(files.map(\.name).joined(separator: " + ")))")
                settlePhotos(of: id) { $0.settle(shot, added: asset) }
            } catch let refusal as PhotosLibrary.NotAllowed {
                Self.problem("Couldn't add \(job.cardName)'s shots to Photos: \(refusal.localizedDescription)")
                settlePhotos(of: id) { request in
                    for shot in request.waiting { request.settle(shot, failed: refusal.localizedDescription) }
                }
                return
            } catch {
                Self.problem("Couldn't add \(name) to Photos: \(error)")
                settlePhotos(of: id) { $0.settle(shot, failed: error.localizedDescription) }
            }
        }
    }

    private func settlePhotos(of id: ImportRecord.ID, _ change: (inout PhotosRequest) -> Void) {
        do {
            try update(id) { record in
                guard var request = record.photos else { return }
                change(&request)
                record.photos = request
            }
        } catch {
            // Added again after a relaunch, if it's still waiting then.
            Self.problem("Couldn't save what was added to Photos: \(error)")
        }
    }

    @concurrent
    private static func remember(_ path: String, fingerprintOf staged: URL, at target: NAS.Target) async {
        await NASCheck.remember(path, fingerprintOf: staged, at: target)
    }

    private func update(_ id: ImportRecord.ID, _ change: (inout ImportRecord) -> Void) throws {
        guard place == SampleShots.place, let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        unsaved.insert(id)
        try jobs[index].save()
        unsaved.remove(id)
    }

    private func saveUnsaved() {
        guard hasUnsaved else { return }
        for id in unsaved { try? update(id) { _ in } }
        // The app may have been waiting for this alone.
        if !hasUnsaved, activity == .idle { onIdle() }
    }

    /// An import uploaded from its card can't go on while the card is out.
    struct CardNeeded: NeedsUser {
        let cardName: String
        var errorDescription: String? {
            "Put \(cardName) back in to finish uploading it. Its shots are uploaded straight from the card, as there wasn't room to copy them to this \(Device.name)."
        }
    }

    /// A card was opened: any import waiting to upload from it goes on at once.
    func cardAvailable() {
        let waiting = jobs.filter { $0.readsCard != nil && ($0.hasStaged || $0.waitsForPhotos) && held[$0.id] != nil && $0.isCardPresent }
        guard !waiting.isEmpty else { return }
        for job in waiting { held[job.id] = nil }
        nudge()
    }

    private func sendFile(_ source: URL, to destination: String, in store: any NASStore, hash: String) async throws {
        fileBytes = 0
        let progress = ProgressBatch { [weak self] in self?.fileBytes += $0 }
        defer {
            progress.flush()
            fileBytes = 0
        }
        try await store.upload(source, to: destination, hash: hash, progress: progress.add)
    }

    private func withRetries(at target: NAS.Target, while isWanted: () -> Bool, _ operation: () async throws -> Void) async throws {
        for attempt in 1...Self.attempts {
            do {
                return try await operation()
            } catch {
                guard attempt < Self.attempts, !(error is FolderStore.TooBig), isWanted() else { throw error }
                if !UploadProblem.classify(error, at: target.destination).needsUser {
                    guard await target.store.checkConnected(), isWanted() else { throw error }
                }
                Self.note("Attempt \(attempt) failed, retrying: \(error)")
                try await Task.sleep(for: retryDelay)
            }
        }
    }

    /// The name of `entry` that goes with the one another file of its shot was saved under.
    nonisolated private static func name(of entry: ImportRecord.Entry, with sent: ImportRecord.Entry) -> String {
        let stem = (entry.shot as NSString).lastPathComponent
        let suffix = SidecarName.suffix(from: sent.originalName, to: sent.nasName ?? sent.originalName, shot: stem)
        return SidecarName.adding(suffix, to: entry.originalName, shot: stem)
    }

    /// `_1` if the copy `entry` goes beside is `DSCF0001_1`, as another shot had its name; empty if it
    /// has its own.
    nonisolated private static func suffixBeside(_ entry: ImportRecord.Entry) -> String {
        guard let beside = entry.beside else { return "" }
        let saved = ((beside as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let stem = saved.range(of: (entry.shot as NSString).lastPathComponent, options: [.anchored, .caseInsensitive]) else { return "" }
        let suffix = saved[stem.upperBound...]
        return suffix.wholeMatch(of: /(_[0-9]+)+/) == nil ? "" : String(suffix)
    }

    /// The names a shot's files take on the NAS: their own, unless one is taken by a different
    /// file, when the whole shot gets the first free `_1`, `_2`… so its files stay paired. A name
    /// held by the same file (an interrupted earlier upload) counts as already sent. Files of the
    /// shot sent before an interruption keep the names they were given, and the rest of a shot that's
    /// partly there already goes by the name it has there.
    ///
    /// A different sidecar under the shot's name means a different shot, unless the shot itself is
    /// there. Then it has been edited, or was, and `freeName` keeps both edits.
    @concurrent
    private static func nasNames(for entries: [ImportRecord.Entry], at store: any NASStore) async throws -> [String] {
        // A sidecar goes beside the copy its shot already has there, and one sent without its shot has
        // nothing to be paired with.
        func isFixed(_ entry: ImportRecord.Entry) -> Bool { entry.isSidecar && entry.beside != nil }
        func adding(_ suffix: String, to entry: ImportRecord.Entry) -> String {
            SidecarName.adding(suffix, to: entry.originalName, shot: (entry.shot as NSString).lastPathComponent)
        }
        guard entries.contains(where: { !$0.isSidecar }) else { return entries.map { $0.nasName ?? adding(suffixBeside($0), to: $0) } }
        if let sent = entries.first(where: { $0.nasName != nil && !$0.isSidecar }) ?? entries.first(where: { $0.nasName != nil && !isFixed($0) }) {
            return entries.map { $0.nasName ?? (isFixed($0) ? adding(suffixBeside($0), to: $0) : name(of: $0, with: sent)) }
        }
        func suffixedNames(_ suffix: String) -> [String] {
            entries.map { adding(isFixed($0) ? suffixBeside($0) : suffix, to: $0) }
        }
        func clash(_ names: [String], shotIsThere: Bool) async throws -> Bool {
            var shotIsThere = shotIsThere, sidecarDiffers = false
            for (entry, name) in zip(entries, names) where !isFixed(entry) {
                let path = NASPath.join(entry.folder, name)
                // Each looked up, as listing the folder takes longer with every shot sent to it.
                guard try await store.item(at: path) != nil else { continue }
                let isSame = try await sameFile(entry, as: path, at: store)
                if entry.isSidecar {
                    if !isSame { sidecarDiffers = true }
                } else if isSame {
                    shotIsThere = true
                } else {
                    return true
                }
            }
            return sidecarDiffers && !shotIsThere
        }
        var names = suffixedNames(entries.first { !$0.isSidecar && $0.beside != nil }.map(suffixBeside) ?? "")
        guard try await clash(names, shotIsThere: entries.contains { !$0.isSidecar && $0.beside != nil }) else { return names }
        var n = 1
        repeat {
            names = suffixedNames("_\(n)")
            n += 1
        } while try await clash(names, shotIsThere: false)
        note("A different file already has the name \(entries.map(\.originalName).joined(separator: " + ")) on the NAS, so this shot is saved as \(names.joined(separator: " + "))")
        return names
    }

    /// `name`, or the first suffixed one, that is either free or held by `entry`'s own contents,
    /// and which of the two it is. Only a file compared whole here counts as already sent: one
    /// that turns up under a free name afterwards is something else's.
    /// A shot partly sent before an interruption keeps its name for the rest of its files, which
    /// something else may have taken since. A sidecar that differs from its shot's own keeps the
    /// shot's name, with a number after it.
    @concurrent
    private static func freeName(_ name: String, for entry: ImportRecord.Entry, at store: any NASStore) async throws -> (name: String, holdsEntry: Bool) {
        var candidate = name
        var n = 1
        while try await store.item(at: NASPath.join(entry.folder, candidate)) != nil {
            if try await sameFile(entry, as: NASPath.join(entry.folder, candidate), at: store) { return (candidate, true) }
            candidate = entry.isSidecar ? SidecarName.numbered(name, n + 1) : suffixed([name], from: n) { _ in false }[0]
            n += 1
        }
        return (candidate, false)
    }

    /// Whether `nas` holds `entry`'s contents, read whole: it then counts as uploaded, after which
    /// the copy here and the card's may both go.
    nonisolated private static func sameFile(_ entry: ImportRecord.Entry, as nas: String, at store: any NASStore) async throws -> Bool {
        // One that's online only isn't downloaded to compare: the copy goes beside it.
        guard let item = try await store.item(at: nas), item.size == entry.size, !item.isOnlineOnly else { return false }
        return try await store.hash(of: nas) == entry.hash
    }

    /// `names` with the first `_n` suffix under which none of them is taken.
    nonisolated static func suffixed(_ names: [String], from first: Int = 1, taken: (String) -> Bool) -> [String] {
        var n = first
        while true {
            let candidates = names.map { name in
                let url = URL(filePath: name)
                return "\(url.deletingPathExtension().lastPathComponent)_\(n).\(url.pathExtension)"
            }
            if !candidates.contains(where: taken) { return candidates }
            n += 1
        }
    }

    // MARK: Finishing

    /// How long an import's copies stay on this device once everything is on the NAS, in case
    /// anything happens to the NAS's copies early on.
    nonisolated static let keptDays = 3

    /// Finishes each import whose files are all on the NAS and checked.
    private func finishUploaded() {
        for job in pendingJobs where !job.hasStaged && !job.waitsForPhotos {
            try? update(job.id) { $0.finished = .now }
            for path in job.recoveredFiles ?? [] {
                try? FileManager.default.removeItem(at: RejectedBin.root.appending(path: path))
                Self.note("Recovered and on the NAS, so removed from the Rejected bin: \(path)")
            }
            Self.note("Import from \(job.cardName) (\(job.id)) finished: every file is on the NAS and checked; copies on this \(Device.name) kept for \(Self.keptDays) days")
            // Uploading from the card was all that kept it in, unless it's to be erased.
            let removable = job.readsCard != nil && !job.erasesWhenUploaded ? "You can remove \(job.cardName) now." : nil
            tell("Import from \(job.cardName) finished", ["\(job.shots) \(job.shots == 1 ? "shot is" : "shots are") \(job.located).", job.photosNote, job.unreadNote.map { "\($0)." }, removable].compactMap(\.self).joined(separator: " "), onlyWhenAway: removable == nil && job.photos == nil)
        }
    }

    /// Uploaded imports whose cards can be erased now. A card being imported or decided on again
    /// waits; `done()` comes back to it.
    private var cardsToErase: [ImportRecord] {
        guard seesCards else { return [] }
        return history.filter { job in
            guard job.erasesWhenUploaded, let card = job.pendingErase?.card else { return false }
            return step == .idle || choice?.card.isSameCard(as: card) != true
        }
    }

    nonisolated struct UnansweredChecks {
        struct Subject: Equatable {
            let card: URL
            let volume: String?
            /// `Destination.key(testMode:)` of each place its copies are.
            let uploads: String
            let confirmed: String

            init(_ erase: CardErase, uploads: String, confirmed: String) {
                card = erase.card
                volume = erase.volume
                self.uploads = uploads
                self.confirmed = confirmed
            }
        }

        private var rows: [ImportRecord.ID: (subject: Subject, count: Int)] = [:]

        /// How many there have been in a row, which ends here unless the next is noted too.
        mutating func take(_ id: ImportRecord.ID, of subject: Subject) -> Int {
            guard let row = rows.removeValue(forKey: id), row.subject == subject else { return 0 }
            return row.count
        }

        mutating func note(_ count: Int, _ id: ImportRecord.ID, of subject: Subject) { rows[id] = (subject, count) }
        mutating func forget(_ id: ImportRecord.ID) { rows[id] = nil }
    }

    /// Erases each card that waited for its import to be uploaded, if it's still in the reader:
    /// the shots whose files are all confirmed at the destination, and the rejects. Returns why any
    /// destination couldn't be reached to confirm them, to try again like an upload.
    private func eraseUploadedCards() async -> [UploadProblem] {
        var waiting: Set<ImportRecord.ID> = []
        var problems: [UploadProblem] = []
        func wait(_ job: ImportRecord, for target: NAS.Target, _ error: any Error) async {
            waiting.insert(job.id)
            let problem = await UploadProblem.classify(error, at: target)
            // Called off, or the card taken up again, meanwhile.
            guard cardsToErase.contains(where: { $0.id == job.id }) else { return }
            noteStopped(problem, error)
            problems.append(problem)
        }
        func waitToSave(_ job: ImportRecord) {
            waiting.insert(job.id)
            problems.append(.needsAttention("\(job.cardName) isn't being erased, as Takeup couldn't save that first. Check that this \(Device.name) has free space."))
        }
        // Looked up afresh each time, as any may be called off while another is erased.
        while let job = cardsToErase.first(where: { !waiting.contains($0.id) }), let erase = job.pendingErase {
            if eraseSetting() == .never {
                skipErasing(job, because: .cancelled)
                continue
            }
            guard erase.isCardPresent else {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            // It couldn't be saved last time, and the card needn't be read again to find that out.
            if unsaved.contains(job.id) {
                waitToSave(job)
                continue
            }
            var copies = copies(for: job, erase: erase)
            let stamps = stampsSinceCopied[job.id]
            if let stamps { copies.copied = stamps }
            // A file still as it was when copied needn't be read again.
            let erase = stamps == nil ? erase : erase.trustingStamps()
            let uploads = target(job.destination), confirmed = target(erase.destination)
            let subject = UnansweredChecks.Subject(erase, uploads: uploads.key, confirmed: confirmed.key)
            let unanswered = unansweredChecks.take(job.id, of: subject)
            do {
                if !job.entries.isEmpty { try await uploads.store.connectInBackground() }
            } catch {
                await wait(job, for: uploads, error)
                continue
            }
            do {
                if erase.reliesOnDestination { try await confirmed.store.connectInBackground() }
            } catch {
                await wait(job, for: confirmed, error)
                continue
            }
            set(.erasing(job.id))
            Self.note("Import from \(job.cardName) (\(job.id)) is uploaded, so checking \(erase.fileCount) files on the card against their copies before erasing it")
            filesChecked = 0
            filesToCheck = erase.fileCount
            var verdict = await CardEraser.check(erase, against: copies, keepsUnanswered: unanswered >= Self.failuresInARow) { checked in
                Task { @MainActor in self.filesChecked = checked }
            }
            // Called off, or the card taken up again, during the check.
            guard cardsToErase.contains(where: { $0.id == job.id }), eraseSetting() != .never else { continue }
            guard !verdict.cardMissing else {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            if verdict.lostDestination {
                // The iPad drops its connection to a NAS with each request that times out.
                if verdict.wentUnanswered, !job.entries.isEmpty { await uploads.store.connectForReading() }
                let reachesUploads = await uploads.store.checkConnected()
                var isConnected = reachesUploads || job.entries.isEmpty
                if verdict.wentUnanswered, isConnected, erase.reliesOnDestination {
                    await confirmed.store.connectForReading()
                    isConnected = await confirmed.store.checkConnected()
                }
                // Unless it was called off meanwhile.
                if verdict.wentUnanswered, isConnected, cardsToErase.contains(where: { $0.id == job.id }) { unansweredChecks.note(unanswered + 1, job.id, of: subject) }
                await wait(job, for: (reachesUploads || job.entries.isEmpty) && erase.reliesOnDestination ? confirmed : uploads, UploadProblem.NotConnected())
                continue
            }
            let deletion: CardEraser.Deletion
            do {
                deletion = try await delete(&verdict, of: erase, for: job, copies, gone: Flag())
            } catch is CancellationError {
                continue
            } catch {
                Self.problem("Couldn't save that \(job.cardName) was about to be erased, so nothing was deleted from it: \(error)")
                waitToSave(job)
                continue
            }
            if deletion.interrupted, deletion.deleted == 0 {
                skipErasing(job, because: .cardRemoved)
                continue
            }
            let report = EraseReport(erasedShots: deletion.erasedShots, kept: verdict.kept + deletion.kept, failed: deletion.failed, interrupted: deletion.interrupted)
            saveErased(job.id, report)
            Self.note("\(job.cardName) after its upload: \(report.erasedShots) shots erased, \(report.kept.count) left on it, \(report.failed.count) files couldn't be deleted\(report.interrupted ? ", and it was removed partway" : "")")
            let isEjected = !report.interrupted && report.failed.isEmpty && report.kept.isEmpty && ejectErased(erase.card, of: job)
            // What's left is shown while it's still in.
            if !isEjected { erasedCard = ErasedCard(card: erase.card) }
            if !report.interrupted { doneCard = DoneCard(card: erase.card, name: job.cardName, isEjected: isEjected) }
            announce(report, for: job, isEjected: isEjected)
        }
        return problems
    }

    /// Ejects a card erased after its upload, if `ejectsCard`. True if it did.
    private func ejectErased(_ card: URL, of job: ImportRecord) -> Bool {
        guard ejectsCard() else { return false }
        do {
            guard try ejectCard(card) else { return false }
            Self.note("Ejected \(job.cardName), erased after its upload")
            return true
        } catch {
            Self.problem("Couldn't eject \(job.cardName) after erasing it: \(error)")
            tell("\(job.cardName) couldn't be ejected", "It was erased, but couldn't be ejected: \(error.localizedDescription)")
            return false
        }
    }

    private func announce(_ report: EraseReport, for job: ImportRecord, isEjected: Bool) {
        #if os(macOS)
        let removable: String? = isEjected ? "You can remove it now." : nil
        #else
        let removable: String? = "You can remove \(job.cardName) now."
        #endif
        if report.interrupted {
            tell("\(job.cardName) was only partly erased", "It was removed partway through. The shots deleted from it are safe \(target(job.destination).destination.located) or in the Rejected bin.")
        } else if !report.failed.isEmpty {
            tell("\(job.cardName) was only partly erased", "\(report.failed.count) \(report.failed.count == 1 ? "file" : "files") couldn't be deleted from it.", spoken: removable)
        } else {
            let outcome = Self.outcome(of: report, on: job.cardName, startedBefore: jobs.first { $0.id == job.id }?.eraseStarted == true)
            tell(outcome.title, isEjected ? "\(outcome.detail) It's ejected." : outcome.detail, onlyWhenAway: report.kept.isEmpty, spoken: removable)
        }
    }

    /// How a card that was neither pulled out nor refused deleting came out of being erased.
    /// `startedBefore` matters only if nothing was erased this time.
    nonisolated static func outcome(of report: EraseReport, on cardName: String, startedBefore: Bool) -> (title: String, detail: String) {
        let kept = report.kept.count
        guard kept > 0 else { return ("\(cardName) was erased", "Every shot was confirmed first.") }
        let shots = "\(kept) \(kept == 1 ? "shot" : "shots")"
        return (report.erasedShots == 0 ? "\(startedBefore ? "The rest of \(cardName)" : cardName) wasn't erased" : "\(cardName) was erased, except \(shots)",
                "\(shots) couldn't be confirmed elsewhere, so \(kept == 1 ? "it's" : "they're") still on the card.")
    }

    /// With a notification, which the system doesn't show while Takeup is in front; there, VoiceOver
    /// says it, along with `spoken`. `onlyWhenAway` is for what the window shows anyway.
    private func tell(_ title: String, _ body: String, onlyWhenAway: Bool = false, spoken: String? = nil) {
        if Self.isActive { Announcer.say(["\(title).", body, spoken].compactMap(\.self).joined(separator: " ")) }
        if !onlyWhenAway || !Self.isActive { notify(title, body) }
    }

    /// Deletes the copies of imports finished more than `keptDays` ago.
    private func removeOldStaging() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.keptDays, to: .now) ?? .distantPast
        // A record that couldn't be saved may still count on its copies at the next launch.
        for job in history where !unsaved.contains(job.id) {
            guard let finished = job.finished, finished < cutoff,
                  job.stagingFolder.fileExists
            else { continue }
            job.removeStaging()
            Self.note("Removed the copies on this \(Device.name) of the import from \(job.cardName) (\(job.id)), \(Self.keptDays) days after it finished")
        }
    }

    private static var isActive: Bool {
        #if os(macOS)
        NSApp.isActive
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    // MARK: Notifications

    nonisolated static func postNotification(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    // MARK: The Rejected bin

    /// Bin folders of earlier imports from a card of the same name, still holding rejects.
    func earlierRejectFolders(before job: ImportRecord) -> [URL] {
        history
            .filter { $0.cardName == job.cardName && $0.started < job.started && $0.recoveredFrom == nil }
            .compactMap(RejectedBin.folder(of:))
    }

    /// Uploads of rejects recovered from `job`.
    func recoveries(of job: ImportRecord) -> [ImportRecord] {
        jobs.filter { $0.recoveredFrom == job.id }
    }

    /// Links to `reject` from `staged` and returns its hash. The one file then has two names, which is how
    /// what a quit leaves behind is known to be in the bin still.
    @concurrent
    private static func stage(_ reject: URL, at staged: URL) async throws -> String {
        do {
            try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: reject, to: staged)
        } catch {
            return try FileTransfer.copyVerified(reject, to: staged, keepsDate: true)
        }
        return try FileTransfer.hash(of: staged)
    }

    /// Uploads rejected shots from `job`'s bin folder like any import: put into staging, then
    /// sent to the NAS and checked there. They leave the bin once they're on the NAS.
    func recover(_ shots: [MediaItem], from job: ImportRecord, bin: URL) async throws {
        guard !isRetired else { throw CancellationError() }
        var record = ImportRecord(
            id: UUID(), started: .now, cardName: job.cardName,
            shots: shots.count, rejectedShots: 0, entries: []
        )
        record.recoveredFrom = job.id
        let destination = target(nil).destination
        record.destination = destination
        var recovered: [String] = []
        Self.note("Recovering \(shots.count) rejected \(shots.count == 1 ? "shot" : "shots") from \(bin.lastPathComponent)")
        do {
            try record.beginStaging()
            for shot in shots {
                let folder = destination.importFolder(for: shot.captureDate)
                let suffix = record.stagedSuffix(for: shot.files.map { ($0.url.lastPathComponent, folder) }, shot: shot.stem)
                for file in shot.files {
                    let name = file.url.lastPathComponent
                    let stagedName = record.stagedName(for: name, suffix: suffix, shot: shot.stem, in: folder)
                    let staged = record.stagingFolder.appending(path: NASPath.join(folder, stagedName ?? name))
                    let hash = try await Self.stage(file.url, at: staged)
                    recovered.append(file.url.path(within: RejectedBin.root))
                    record.entries.append(ImportRecord.Entry(
                        shot: shot.shotPath,
                        folder: folder,
                        originalName: name,
                        size: file.size,
                        hash: hash,
                        state: .staged,
                        stagedName: stagedName,
                        day: ImportLayout.day(of: shot.captureDate)
                    ))
                    Self.note("Recovered from the Rejected bin and staged: \(bin.lastPathComponent)/\(file.url.lastPathComponent) (SHA-256 \(hash.prefix(16)))")
                }
            }
            record.recoveredFiles = recovered
            try record.finishStaging()
            try record.save()
        } catch {
            Self.problem("Recovering rejects from \(bin.lastPathComponent) failed, so nothing was changed: \(error)")
            record.discard()
            throw error
        }
        jobs.insert(record, at: 0)
        nudge()
    }
}

/// Adds up the bytes a transfer reports, chunk by chunk from its own thread, and passes them to
/// the main actor at most ten times a second, as each change redraws the progress shown.
nonisolated final class ProgressBatch: Sendable {
    private struct State {
        var pending: Int64 = 0
        var scheduled = false
    }

    private let state = Mutex(State())
    private let deliver: @MainActor @Sendable (Int64) -> Void
    private static let interval: Duration = .milliseconds(100)

    init(_ deliver: @escaping @MainActor @Sendable (Int64) -> Void) {
        self.deliver = deliver
    }

    @Sendable func add(_ count: Int64) {
        let schedule = state.withLock { state in
            state.pending += count
            defer { state.scheduled = true }
            return !state.scheduled
        }
        guard schedule else { return }
        Task { @MainActor in
            try? await Task.sleep(for: Self.interval)
            flush()
        }
    }

    /// Passes on whatever is pending now, as when the transfer ends, so totals are whole.
    @MainActor func flush() {
        let count = state.withLock { state in
            defer { state = State() }
            return state.pending
        }
        if count != 0 { deliver(count) }
    }
}
