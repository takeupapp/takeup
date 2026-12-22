// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Network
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
        /// Retried automatically after a while, and whenever the NAS might be back, unless every
        /// import it's about has given up; see `UploadTrouble`.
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

    var step: Step = .idle {
        didSet {
            refreshCardReceipt()
            if case .failed = step { showsStatus = true }
        }
    }
    /// Whether the status screen is open: see `openStatus(of:)`.
    var showsStatus = false
    /// The import it was opened on, rather than the last one.
    var pickedStatus: ImportRecord.ID?
    /// The import in hand is uploaded straight from the card, as this device had no room to copy it.
    var readsCard = false
    var copiedBytes: Int64 = 0
    var copyTotal: Int64 = 0
    var importedShots = 0
    var rejectedShots = 0
    /// Shots of the import in hand that are to be added to Photos as well.
    var shotsForPhotos = 0
    /// What was chosen for the card last asked about couldn't be saved.
    var couldNotSaveChoice = false
    /// The card the current step is about.
    var cardName = ""
    /// Every shot erasing the card could delete, rejects included.
    var shotsOnCard = 0
    /// Shots erasing would leave on the card, as their NAS copies couldn't be confirmed.
    var shotsStaying = 0
    /// What the user chose to happen to the current card; see `EraseMode`.
    var eraseMode = EraseMode.default
    /// Shots whose only copy off the card would be on this device until the upload finishes, or for
    /// good when that's where the destination is. Fewer as the upload goes on.
    var shotsOnlyHere = 0
    /// While erasing: card files checked against their copies, of how many.
    var filesChecked = 0
    var filesToCheck = 0
    /// Set each time a card that waited for its upload has been erased, so a window showing it
    /// can show what's left.
    var erasedCard: ErasedCard?

    struct ErasedCard: Equatable {
        let id = UUID()
        let card: URL
    }

    /// The card Takeup is done with last: copied and left, or erased. Nothing it holds is needed any
    /// more, so it can be removed, if it isn't ejected already.
    var doneCard: DoneCard? {
        didSet { refreshCardReceipt() }
    }
    /// The last card an import finished with or copied from, until another is opened; see `CardReceipt`.
    /// Only in memory, and nothing waits on it.
    var cardReceipt: CardReceipt?
    /// The latest imports to arrive, until they've been seen.
    var uploadReceipt: UploadReceipt?

    struct DoneCard: Equatable {
        let card: URL
        let name: String
        let isEjected: Bool
        /// `CardErase.volumeID(of:)` the card, to tell it from another put in its place under the same name.
        let volume: String?
        /// Whatever is in the reader where it was is another card, or this one put back.
        var hasLeftReader = false

        func isCard(_ card: URL, volume: String?) -> Bool {
            self.card.isSameCard(as: card) && self.volume == volume && (volume != nil || !hasLeftReader)
        }
    }

    private(set) var activity: Activity = .idle
    /// Every import, newest first; finished ones are history.
    var jobs: [ImportRecord] = [] {
        didSet {
            lookUpRejectBins()
            countShotsOnlyHere()
            refreshCardReceipt()
        }
    }
    /// Earlier imports whose records are missing or can't be read. Their copies here may be the only
    /// ones, so they're kept, but they can't be uploaded.
    var unreadableImports: Set<ImportRecord.ID> = []
    /// What imports that failed or were cut off had copied, kept until it's imported or removed.
    var keptCopies: [KeptCopies] = []
    /// Each finished import's folder in the Rejected bin while it has one, looked up once rather
    /// than every time the Imports panel draws.
    var rejectBins: [ImportRecord.ID: RejectBin] = [:]
    @ObservationIgnored private var rejectBinsLookedUp: Set<ImportRecord.ID> = []

    struct RejectBin {
        let folder: URL
        /// When the bin empties the folder.
        let expires: Date?
    }
    /// Of the file being uploaded now, which may yet be retried from the start.
    var fileBytes: Int64 = 0
    /// Where the import in hand goes.
    var destination: Destination { currentJob?.destination ?? choice?.destination ?? target(nil).destination }
    /// Where the import uploading now is headed.
    var uploadingTo: Destination? {
        guard case .uploading(let id) = activity else { return nil }
        return target(job(id)?.destination).destination
    }
    /// The destination in use, which imports headed elsewhere can be sent to instead.
    private(set) var destinationInUse: Destination
    /// The card open now, which nothing may be sent to.
    @ObservationIgnored var openCard: () -> URL? = { nil }
    /// Called when uploading, exporting or a card's import ends, so a windowless app can quit if it
    /// `canQuitUnasked`.
    @ObservationIgnored var onIdle: () -> Void = {}
    /// Called with `MediaItem.memoryKey` of the rejects erasing took off a card.
    @ObservationIgnored var onRejectsErased: (_ keys: [String]) -> Void = { _ in }

    #if TEST_MODE
    /// Takes test files away once they're no longer needed. Nil outside Test Mode.
    var testCleaner: TestCleaner?
    /// Whether an import is being planned, which goes by what's at the destination now.
    @ObservationIgnored var isPlanning: () -> Bool = { false }
    #endif

    /// What Erase Card works from: the card's shots, and the files of them it relies on the NAS for.
    struct CardChoice {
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

    @ObservationIgnored var choice: CardChoice?
    /// The share of the import's work that is reading the card, the rest being the upload; small
    /// when the card was copied ahead.
    var copyShare = 0.5
    /// Set once `choice` has where each file's copy is.
    @ObservationIgnored var currentJobID: ImportRecord.ID? {
        didSet { countShotsOnlyHere() }
    }
    /// Imports whose last change couldn't be saved. Saved again when there's a chance, as a choice
    /// to erase that's only called off in memory would come back at the next launch.
    @ObservationIgnored var unsaved: Set<ImportRecord.ID> = []
    /// The card files of imports waiting to erase their cards once uploaded, as they were when
    /// copied, while the card has stayed in the reader since. Only in memory, as nothing is seen of
    /// the card while Takeup isn't running.
    @ObservationIgnored var stampsSinceCopied: [ImportRecord.ID: [String: FileStamp]] = [:]
    @ObservationIgnored var worker: Task<Void, Never>?
    @ObservationIgnored var wake: CheckedContinuation<Void, Never>?
    /// Nudged while working rather than waiting, so the next wait is skipped.
    @ObservationIgnored var nudged = false
    @ObservationIgnored var alarm: Task<Void, Never>?
    @ObservationIgnored var failures = 0
    /// Why each import that stopped did, and how far retrying it has got. One stopped by something the
    /// user has to put right is tried again in its own time, so that one waiting for a folder, which is
    /// looked for often, doesn't send the same files over and over. Only in memory: a relaunch tries
    /// everything afresh.
    var troubles: [ImportRecord.ID: UploadTrouble] = [:]
    /// Bytes sent of the files of the import in hand this round, which say the destination was reached.
    @ObservationIgnored var bytesSent: Int64 = 0
    /// Checks in a row, before erasing, that a destination didn't answer though it was connected.
    @ObservationIgnored var unansweredChecks = UnansweredChecks()
    /// The entries whose uploads failed last, sent after the rest from then on.
    @ObservationIgnored var troubled: [ImportRecord.ID: Set<Int>] = [:]
    @ObservationIgnored private var keepAwake: NSObjectProtocol?
    @ObservationIgnored var reported: UploadProblem?
    /// The wait for the destination VoiceOver has been told of, as each retry ends in it again.
    @ObservationIgnored private var announcedWait: UploadProblem?
    @ObservationIgnored let network = NWPathMonitor()
    /// Counts each time the system may have cut an upload short: the Mac sleeping or waking, the app
    /// leaving or coming back to the foreground, or the network changing.
    @ObservationIgnored private(set) var interruptions = 0
    /// The imports whose cards are having files deleted from them, or are about to, which can't be
    /// called off, and whether each card has left the reader since. One can be erased after its upload
    /// while another is erased now.
    var deleting: [ImportRecord.ID: (card: URL, gone: Flag)] = [:] {
        didSet { refreshCardReceipt() }
    }
    @ObservationIgnored let eraseSetting: () -> EraseMode
    /// `NAS.target(for:)`, except in tests.
    @ObservationIgnored let target: (Destination?) -> NAS.Target
    /// The wait between quick retries of one file.
    @ObservationIgnored let retryDelay: Duration
    /// `backoff`, except in tests.
    @ObservationIgnored let retryWaits: [Duration]
    @ObservationIgnored private let notify: (_ title: String, _ body: String) -> Void
    typealias Deleting = @Sendable (CardEraser.Verdict, _ card: URL, _ volume: String?, _ gone: Flag) async -> CardEraser.Deletion
    typealias Copying = @Sendable (_ source: URL, _ destination: URL, _ progress: @escaping @Sendable (Int64) -> Void) async throws -> String
    /// `copyFile(_:to:progress:)`, except in tests.
    @ObservationIgnored let copyFile: Copying
    /// `CardEraser.delete`, except in tests.
    @ObservationIgnored let deleteFiles: Deleting
    /// `PhotosLibrary.add`, except in tests.
    @ObservationIgnored let addToPhotos: PhotosLibrary.Adding
    @ObservationIgnored let ejectsCard: () -> Bool
    /// Ejects a card and says whether it did, as one that's a folder can't be; throws if it can't be.
    typealias Ejecting = @MainActor (_ card: URL) throws -> Bool
    /// `ejectVolume(_:)`, except in tests.
    @ObservationIgnored let ejectCard: Ejecting
    @ObservationIgnored let copyAhead: CopyAhead
    @ObservationIgnored var observers: [NSObjectProtocol] = []
    /// The copying or erasing of a card under way.
    @ObservationIgnored var cardWork: Task<Void, Never>?
    @ObservationIgnored var isRetired = false
    /// `SampleShots.place` as it was: the records and copies this works with are only there.
    @ObservationIgnored let place = SampleShots.place

    init(
        target: @escaping (Destination?) -> NAS.Target = { [live = NAS.live] in live.target(for: $0) },
        retryDelay: Duration = .seconds(2),
        backoff: [Duration] = Importer.backoff,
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
        self.eraseSetting = eraseSetting
        self.target = target
        self.retryDelay = retryDelay
        retryWaits = backoff
        self.copyAhead = copyAhead
        self.notify = notify
        destinationInUse = target(nil).destination
    }

    /// How long confirming files on the NAS may take before they count as unconfirmed.
    static let checkPatience: Duration = .seconds(60)

    nonisolated static func note(_ message: LogMessage) { ActivityLog.note("import", message) }
    nonisolated static func problem(_ message: LogMessage) { ActivityLog.problem("import", message) }
    /// Quick retries of one file, for a blip on the network.
    static let attempts = 3
    /// Files failing in a row before it's put down to the destination rather than the files.
    static let failuresInARow = 3
    /// After so many files in a row that can't be read, the rest are left on the card without trying, as
    /// each can take a minute to fail.
    static let unreadableInARow = 10
    /// Waits between rounds of retries after a failure, longest last.
    static let backoff: [Duration] = [.seconds(15), .seconds(30), .seconds(60), .seconds(120), .seconds(300), .seconds(900)]
    /// Rounds in a row an import may fail in, with nothing arriving, before it's left until the user
    /// tries again: by something the user has to put right, or by the destination dropping partway.
    nonisolated static let roundsBeforeGivingUp = 3

    static let folderWait: Duration = .seconds(15)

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
    /// Those still tried by themselves.
    var activeJobs: [ImportRecord] { pendingJobs.filter { !hasGivenUp(on: $0.id) } }
    var history: [ImportRecord] { jobs.filter(\.isFinished) }
    /// Work a quit would interrupt: copying or erasing a card, exporting, or files not on the NAS yet.
    var hasUnsentWork: Bool { step == .copying || step == .cleaning || export != nil || jobs.contains(where: \.hasStaged) || waitsToErase }
    /// Whether there's more to do without the user. `activity` alone doesn't say: it stays idle while
    /// an import that's been copied waits for its destination to be connected to.
    /// Imports given up on until the user tries again don't count.
    var hasWorkLeft: Bool {
        step == .copying || step == .cleaning || isMoving || !activeJobs.isEmpty || !cardsToErase.isEmpty || hasTestFilesToRemove
    }

    private var isMoving: Bool {
        switch activity {
        case .uploading, .erasing: true
        case .idle, .stopped: false
        }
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
    var currentJob: ImportRecord? { currentJobID.flatMap(job) }

    func job(_ id: ImportRecord.ID) -> ImportRecord? { jobs.first { $0.id == id } }
    func jobIndex(_ id: ImportRecord.ID) -> Int? { jobs.firstIndex { $0.id == id } }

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

    var export: Export?
    @ObservationIgnored var exporting: Task<Exported, any Error>?

    /// The destination in use was changed, or how it's reached.
    func destinationChanged() {
        destinationInUse = target(nil).destination
        retryAll()
    }

    func noteStopped(_ problem: UploadProblem, _ error: any Error) {
        // Waiting for a folder looks for it every few seconds.
        if case .stopped(problem) = activity, !problem.needsUser { return }
        Self.problem("Uploading stopped (\(problem.message)): \(error)")
    }

    /// Waits until `duration` is up or `nudge()` is called; nil waits for the nudge alone.
    func pause(_ duration: Duration?) async {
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

    func set(_ activity: Activity) {
        guard activity != self.activity else { return }
        self.activity = activity
        updateKeepAwake()
        refreshCardReceipt()
        switch activity {
        case .stopped(let problem):
            // What needs the user is told of where it's found: see `runUploads()`.
            if !problem.needsUser, problem != announcedWait {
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
    func updateKeepAwake() {
        let moving = step == .copying || step == .cleaning || export != nil || isRemovingTestFiles || isMoving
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
    func watchForNAS() {
        network.pathUpdateHandler = { [weak self] path in
            let isSatisfied = path.status == .satisfied
            Task { @MainActor in
                self?.noteInterruption()
                if isSatisfied { self?.retrySoon() }
            }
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
        #if os(macOS)
        let interrupting = [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification]
        #else
        let interrupting = [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification]
        #endif
        for name in interrupting {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteInterruption() }
            })
        }
    }

    func noteInterruption() { interruptions += 1 }

    /// Waiting for a destination is cut short, and for a card, but not for something the user has to
    /// put right, which a network change says nothing of. Nothing given up on is tried again.
    private func retrySoon() {
        guard case .stopped = activity else {
            if hasTestFilesToRemove { nudge() }
            return
        }
        failures = 0
        for (id, trouble) in troubles where trouble.waitsForCard && !trouble.hasGivenUp { troubles[id]?.until = nil }
        nudge()
    }

    /// Tries every upload again now, given up on or not, as after the user changes something that may
    /// have stopped it. An erase given up on waits to be asked for, as its card is said to be free to
    /// come out, and the change may have come from another device.
    func retryAll() {
        failures = 0
        troubles = troubles.filter { $0.value.isErasing && $0.value.hasGivenUp }
        nudge()
    }

    /// Tries `id` again now, from the first of its rounds, as when the user asks to.
    func tryAgain(_ id: ImportRecord.ID) {
        guard troubles[id] != nil else { return nudge() }
        Self.note("Trying the import \(id) again, as asked")
        retry(id)
    }

    /// Tries `id` again now, leaving any other import given up on as it is.
    func retry(_ id: ImportRecord.ID) {
        troubles[id] = nil
        failures = 0
        nudge()
    }

    /// Why `id` stopped uploading, if it has, and whether it's still tried by itself.
    func trouble(with id: ImportRecord.ID) -> UploadTrouble? { troubles[id] }

    func hasGivenUp(on id: ImportRecord.ID) -> Bool { troubles[id]?.hasGivenUp == true }

    /// Unfinished imports left until the user tries them again.
    var givenUp: [ImportRecord.ID] { pendingJobs.map(\.id).filter(hasGivenUp(on:)) }

    func isHeaded(_ id: ImportRecord.ID, to destination: Destination?) -> Bool {
        job(id)?.destination == destination
    }

    func update(_ id: ImportRecord.ID, _ change: (inout ImportRecord) -> Void) throws {
        guard place == SampleShots.place, let index = jobIndex(id) else { return }
        change(&jobs[index])
        unsaved.insert(id)
        try jobs[index].save()
        unsaved.remove(id)
    }

    func saveUnsaved() {
        guard hasUnsaved else { return }
        for id in unsaved { try? update(id) { _ in } }
        // The app may have been waiting for this alone.
        if !hasUnsaved, activity == .idle { onIdle() }
    }

    /// With a notification, which the system doesn't show while Takeup is in front; there, VoiceOver
    /// says it, along with `spoken`. `onlyWhenAway` is for what the window shows anyway.
    func tell(_ title: String, _ body: String, onlyWhenAway: Bool = false, spoken: String? = nil) {
        if Self.isActive { Announcer.say(["\(title).", body, spoken].compactMap(\.self).joined(separator: " ")) }
        if !onlyWhenAway || !Self.isActive { notify(title, body) }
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
}
