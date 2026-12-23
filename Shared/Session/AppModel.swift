// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a window works with: the NAS index, the open card and the imports, and what the user is
/// being asked about them. Both apps' windows act through this, so they behave alike.
@Observable
final class AppModel {
    let library: NASIndex
    let session: CardSession
    let importer: Importer
    let destinations: Destinations
    /// Keeps the NAS the same on the user's devices.
    let sync: NASSync

    /// The import summary on screen, before anything happens.
    var plan: ImportPlan?
    /// From a plan being confirmed until its import starts.
    private(set) var isStartingImport = false
    /// Rejects the user has asked to upload from a past import, awaiting confirmation.
    var recovering: [MediaItem] = []
    var recoveryError: String?
    var showingLowSpace = false
    /// Setup was closed with Later. It shows again next launch, or when importing needs it.
    var setupPutOff = false

    /// A change to the NAS from another device to ask about, once nothing else is being asked.
    var sharedNASPrompt: SharedNAS? { showsSetup || plan != nil || importer.isBusy || importer.showsStatus || !recovering.isEmpty ? nil : sync.prompt }

    var showsSetup: Bool { destinations.needsSetup && !setupPutOff }

    /// Called with a title as an import or upload starts, so the iPad can ask to carry on in the
    /// background.
    @ObservationIgnored var keepRunning: (_ title: String) -> Void = { _ in }

    /// Asking the destination about itself, before its plan is shown.
    @ObservationIgnored private var planning: (card: URL?, key: String, task: Task<Void, Never>)? {
        didSet { isPlanning = planning != nil }
    }
    /// Import was pressed, and the destination is being asked about itself, which can take seconds.
    private(set) var isPlanning = false
    /// Except in tests.
    @ObservationIgnored var askPlace: (NAS.Target, URL?) async -> ImportPlan.Place = { await ImportPlan.Place.ask($0, card: $1) }
    /// Recovering rejects, which copies and records them as an import does.
    @ObservationIgnored private var recovery: Task<Void, Never>?
    private var isRecovering = false
    @ObservationIgnored private var hasStarted = false
    /// Until the index no longer lists test files just removed, they'd count as imported.
    private var refreshesAfterRemoval = 0

    /// Tests give their own `importer`.
    init(importer injected: Importer? = nil) {
        library = NASIndex()
        session = CardSession(library: library, rejects: RejectMemory())
        #if TEST_MODE
        importer = injected ?? (Sandbox.isTestMode ? Importer(copyFile: TestFaults.copyFile, addToPhotos: TestPhotos.add) : Importer())
        #else
        importer = injected ?? Importer()
        #endif
        destinations = Destinations()
        sync = NASSync(destinations: destinations)
        session.requestRecovery = { [weak self] in self?.recovering = $0 }
        importer.onRejectsErased = { [session] in session.rejects.forget($0) }
        destinations.openCard = { [session] in session.card }
        importer.openCard = destinations.openCard
        #if TEST_MODE
        if Sandbox.isTestMode {
            let cleaner = TestCleaner()
            cleaner.onRemoved = { [weak self] in
                self?.refreshesAfterRemoval += 1
                Task {
                    await self?.refreshLibrary()
                    self?.refreshesAfterRemoval -= 1
                }
            }
            importer.testCleaner = cleaner
            TestCards.shared.open = { [weak self] card in Task { await self?.open(card) } }
            #if os(macOS)
            TestCards.shared.letGo = { [weak self] card in await self?.letGo(of: card.url, volume: card.volume) ?? false }
            #endif
            Task { await TestCards.shared.refresh() }
            TestFaults.shared.onChange = { [weak self] in
                self?.importer.retryAll()
                Task { await self?.refreshLibrary() }
            }
            let launched = ContinuousClock.now
            importer.isPlanning = { [weak self] in
                guard let self else { return false }
                // A card that's in may be asked about again, going by the copies at the destination.
                let isStartingUp = !hasStarted && launched.duration(to: .now) < .seconds(15) || session.loading != nil || session.isCheckingNAS
                return isStartingUp || plan != nil || planning != nil || isStartingImport
            }
        }
        #endif
        destinations.isImporting = { [importer] in importer.holdsDestination }
        destinations.onChange = { [weak self] _ in
            self?.destinationChanged()
            self?.sync.refresh(edited: true)
        }
    }

    /// `Destination.key` of the destination the index lists.
    @ObservationIgnored private var indexedKey = NAS.target(for: nil).key

    /// Starts over with a new destination: its index, and the open card checked against it.
    /// Waiting uploads try again at once, and the index is refreshed, as the change may have been
    /// to reach the NAS. A change that leaves imports landing in the same place, such as the
    /// layout, keeps what the index already holds.
    private func destinationChanged() {
        let key = NAS.target(for: nil).key
        library.follow(destinations.current)
        if key != indexedKey {
            indexedKey = key
            library.reset()
            session.forgetNASCopies()
        }
        importer.destinationChanged()
        Task { await refreshLibrary() }
    }

    /// Closes the card and stops everything, finishing what's under way; see `AppHost`.
    func retire() async {
        planning?.task.cancel()
        plan = nil
        recovering = []
        session.close()
        await CopyAhead.shared.close()
        await recovery?.value
        await importer.retire()
    }

    /// Tidies up after earlier runs, opens `card` if there is one, and brings the index up to date.
    /// Asked again for each new window, which shows whatever the last one had open: on the Mac, the
    /// app carries on uploading with its window closed.
    func startUp(opening card: URL?) async {
        if !hasStarted {
            hasStarted = true
            RejectedBin.emptyOld()
            importer.refreshRejectBins()
            CopyAhead.removeStale()
            // Their folder is listed at once, so the card opens with its duplicates already known.
            if SampleShots.isOn { await refreshLibrary() }
        }
        if let shown = session.card {
            // Erased with no window to show what's left.
            if let erased = importer.erasedCard, shown.isSameCard(as: erased.card) { await session.open(shown) }
        } else if let card, session.source == nil {
            await session.open(card)
        }
        await refreshLibrary()
    }

    func open(_ card: URL) async {
        await session.open(card)
        await refreshLibrary()
    }

    #if TEST_MODE && os(macOS)
    /// Closes whatever is open, so that `card` can be erased. Not while it's needed, nor if imports go to it.
    func letGo(of card: URL, volume: String?) async -> Bool {
        func isNeeded() -> Bool {
            importer.holdsDestination || plan != nil || planning != nil || isStartingImport || importer.erasesWhenUploaded(card)
                || volume != nil && destinations.current.folder?.volume == volume
        }
        guard !isNeeded() else { return false }
        session.close()
        await CopyAhead.shared.close()
        return !isNeeded()
    }
    #endif

    func refreshLibrary() async {
        await ActivityLog.timed("library", "Updating the NAS index", expected: .seconds(20)) {
            await library.refresh()
        }
        await session.checkAgainstNAS()
    }

    /// Notices a folder destination going and coming back, as nothing says when one does: iPadOS
    /// doesn't tell of drives, nor any system of a folder moved or deleted. Runs until cancelled.
    func watchFolder() async {
        while (try? await Task.sleep(for: .seconds(15))) != nil {
            guard library.destination.kind == .folder, library.status != .refreshing else { continue }
            let isThere = await NAS.target(for: nil).store.checkConnected()
            if isThere != (library.status == .ready) { await refreshLibrary() }
        }
    }

    /// Why Takeup can't be reset now; nil when it can. Uploads need the destination and its password.
    var resetBlockedReason: String? {
        if Sandbox.isTestMode { return "Turn off Test Mode to reset Takeup." }
        let isWorking = importer.isBusy || !importer.pendingJobs.isEmpty || importer.hasUnsentWork || importer.hasUnsaved
            || plan != nil || planning != nil || isStartingImport || isRecovering
        return isWorking ? "You can reset Takeup when your imports have finished." : nil
    }

    // MARK: Importing

    /// What Import will do, for VoiceOver; the tabs show the counts on screen.
    var importSummary: String {
        let count = session.allShots(in: .selected).count
        let rejects = session.allShots(in: .rejected).count
        let importing = count > 0 ? "\(count) \(count == 1 ? "shot" : "shots") to import" : nil
        let rejecting = rejects > 0 ? "\(rejects) \(rejects == 1 ? "reject" : "rejects") to set aside" : nil
        return [importing, rejecting].compactMap(\.self).joined(separator: ", ")
    }

    /// What was picked out on the card when it was last imported.
    private struct Picks: Equatable {
        let card: URL?
        /// Cards often share a name.
        let volume: String?
        let selected: Set<MediaItem.ID>
        let rejected: Set<MediaItem.ID>

        init(_ session: CardSession) {
            card = session.card
            volume = session.visit.volume
            selected = Set(session.allShots(in: .selected).map(\.id))
            rejected = Set(session.allShots(in: .rejected).map(\.id))
        }
    }

    private var lastImported: (picks: Picks, date: Date)?

    /// The same shots are on their way already, and would be copied and sent twice.
    var isImportingPicks: Bool {
        guard let lastImported, importer.pendingJobs.contains(where: { $0.started >= lastImported.date && $0.recoveredFrom == nil }) else { return false }
        return lastImported.picks == Picks(session)
    }

    var canImport: Bool {
        !isImportingPicks && !importer.isBusy && !importer.isRemovingTestFiles && refreshesAfterRemoval == 0 && (!session.allShots(in: .selected).isEmpty || !session.allShots(in: .rejected).isEmpty)
    }

    /// An import keeps the destination it was planned for, so one is set up first.
    func planImport() {
        guard !destinations.needsSetup else {
            setupPutOff = false
            return
        }
        let target = NAS.target(for: nil), card = session.source
        if let planning, planning.card == card, planning.key == target.key { return }
        // A folder that never answers mustn't hold up another card or destination.
        planning?.task.cancel()
        planning = (card, target.key, Task {
            let place = await askPlace(target, card)
            guard !Task.isCancelled else { return }
            planning = nil
            // Another card, or a change to the destination, may have come while it was asked.
            guard session.source == card, !session.isScanning, canImport,
                  NAS.target(for: nil).key == target.key else { return }
            plan = ImportPlan(session: session, target: NAS.target(for: nil), place: place)
        })
    }

    func confirm(_ plan: ImportPlan) {
        isStartingImport = true
        lastImported = (Picks(session), .now)
        Task {
            defer { isStartingImport = false }
            // Wait for the sheet to finish closing, or what follows it is dropped.
            try? await Task.sleep(for: .milliseconds(350))
            importer.start(plan, eraseMode: importer.eraseSetting(), asks: false)
            keepRunning("Importing \(plan.card.map(CardScanner.name) ?? "card")")
        }
    }

    // MARK: Past imports

    /// Not while a card is copied or erased, as it would be closed, which on the iPad lets go of it.
    func openPast(_ job: ImportRecord) {
        guard !importer.isBusy else { return }
        Task {
            await ActivityLog.timed("card", "Opening the import from \(job.cardName) (\(job.id))", expected: .seconds(10)) {
                await session.open(past: job, bin: RejectedBin.folder(of: job), recoveries: importer.recoveries(of: job),
                                   earlierBins: importer.earlierRejectFolders(before: job))
            }
        }
    }

    /// Rejects picked out in a past import.
    var pickedRejects: [MediaItem] {
        session.allShots(in: .rejected).filter { session.highlighted.contains($0.id) }
    }

    func recover(_ shots: [MediaItem]) {
        guard !destinations.needsSetup else {
            setupPutOff = false
            return
        }
        guard let past = session.past, let bin = past.bin,
              let job = importer.history.first(where: { $0.id == past.job })
        else { return }
        isRecovering = true
        recovery = Task {
            defer { isRecovering = false }
            do {
                try await ActivityLog.timed("import", "Recovering \(shots.count) rejects from \(bin.lastPathComponent)", expected: .seconds(60)) {
                    try await importer.recover(shots, from: job, bin: bin)
                }
                keepRunning("Uploading \(shots.count) recovered \(shots.count == 1 ? "shot" : "shots")")
                session.rejects.set(shots, rejected: false)
                // The card, or another import, may have been opened while the shots were copied.
                guard session.past?.job == job.id, session.loading == nil else { return }
                session.isPicking = false
                openPast(job)
            } catch {
                recoveryError = error.localizedDescription
            }
        }
    }
}
