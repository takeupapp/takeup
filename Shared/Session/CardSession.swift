// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// ⇧ and ⌘ as they change a click; the iPad has its own way to pick several.
struct PickModifiers: OptionSet {
    let rawValue: Int
    static let shift = PickModifiers(rawValue: 1)
    static let command = PickModifiers(rawValue: 2)
}

/// The card (or folder) currently open, where each shot stands, what the user has picked out,
/// and keyboard focus.
@Observable
final class CardSession {
    /// What the grid shows: every shot, or those that stand one way.
    /// Culling never changes which shots a tab holds while it's open, so the grid never reflows
    /// under the cursor.
    enum Tab: String, CaseIterable, Identifiable {
        /// Every shot on the card, those already at the destination included.
        case all
        /// Keepers.
        case selected
        /// Those going to Photos as well.
        case photos
        case rejected
        /// Those already at the destination.
        case onNAS
        var id: Self { self }

        /// The standing every shot in the tab has, or had when the tab was opened; nil for All and
        /// Photos, which hold shots of more than one.
        var bucket: Bucket? {
            switch self {
            case .all, .photos: nil
            case .selected: .selected
            case .rejected: .rejected
            case .onNAS: .onNAS
            }
        }

        /// Whether the tab holds the shots it had when it was opened, until it's refreshed.
        var keepsItsShots: Bool { self == .selected || self == .photos || self == .rejected }
    }

    let library: NASIndex
    let rejects: RejectMemory
    let photos: PhotosPicks
    /// The destination in use, except in tests.
    @ObservationIgnored private let target: () -> NAS.Target
    /// How long a card waits for the NAS check before it's shown anyway. A cold check takes a
    /// few seconds; a NAS waking its disks or busy with a backup has taken minutes.
    @ObservationIgnored private let checkPatience: Duration
    /// The app's one, except in tests.
    @ObservationIgnored private let copier: CopyAhead

    private(set) var source: URL?
    /// Moves on whenever something else is opened, or nothing. Work that outlasts what it was begun
    /// for is told by this rather than by `source`: another card can have the same path, and one
    /// opened again can hold something else.
    @ObservationIgnored private var opening = 0
    private(set) var items: [MediaItem] = [] {
        didSet {
            itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            sortingRevision += 1
        }
    }
    @ObservationIgnored private var itemsByID: [MediaItem.ID: MediaItem] = [:]
    /// The open card's files that are no shot's, which stay on it whatever is imported or erased.
    private(set) var otherFiles = OtherFiles()
    enum Loading: Equatable {
        /// Finding the files on the card.
        case opening
        case reading(shots: Int)
        /// Looking for shots the NAS already has, so the grid opens with them sorted.
        case checkingNAS
        /// Reading a finished import's shots from the NAS and the Rejected bin.
        case openingPast(card: String)
    }

    /// Set while a card is being opened; the grid shows once it's nil.
    private(set) var loading: Loading?
    var isScanning: Bool { loading != nil }
    /// The NAS copy of each card file the NAS holds, relative to the share (see `NASCheck`).
    private(set) var nasCopies: [URL: String] = [:] {
        didSet { sortingRevision += 1 }
    }
    /// True while an open card is being checked against the NAS again.
    private(set) var isCheckingNAS = false
    /// Set while a finished import is open instead of a card. Nothing can be culled then.
    private(set) var past: PastImport? {
        didSet { sortingRevision += 1 }
    }
    /// The card that was open before the past import, to go back to.
    @ObservationIgnored private var cardBeforePast: URL?
    /// The open card, as opposed to any other there before or after it.
    @ObservationIgnored private(set) var visit = CardVisit(volume: nil)
    /// The finished import being opened, while it loads.
    @ObservationIgnored private var openingPast: ImportRecord.ID?
    /// Asks whether to upload rejects from the past import's Rejected bin to the NAS.
    @ObservationIgnored var requestRecovery: (_ rejects: [MediaItem]) -> Void = { _ in }

    var tab: Tab = .all {
        didSet {
            guard tab != oldValue else { return }
            refreshTab()
            scrollRequest += 1
        }
    }
    /// The shots a tab that keeps its shots held when it was opened. One culled there stays,
    /// marked, until the tab is opened again or refreshed.
    private(set) var tabMembers: Set<MediaItem.ID> = []
    /// From the sort menu's setting.
    var shotOrder = ShotOrder() {
        didSet {
            guard shotOrder != oldValue else { return }
            sortingRevision += 1
            scrollRequest += 1
        }
    }
    /// From the sort menu's setting: a burst shows as one stacked tile.
    var stacksBursts = true {
        didSet { if stacksBursts != oldValue { sortingRevision += 1 } }
    }
    /// The burst open in the burst view, by its first frame, where its frames are judged against
    /// each other in full screen.
    var openBurst: MediaItem.ID?
    /// The stack the burst view went into, which closing it goes back to.
    var openStack: Stack? { openBurst == nil ? nil : burstReturn.flatMap { stack(of: $0.tile) } }
    /// Bumped by Z, which zooms the burst view in or back out.
    var burstZoomToggles = 0
    /// Where full screen was when it opened the burst view, to go back to, and which way the user
    /// was stepping, to carry on that way once the burst is settled.
    @ObservationIgnored var burstReturn: (order: [MediaItem.ID], tile: MediaItem.ID, direction: Int)?
    /// What each stack rejected whole had kept, when only some of its frames, so keeping it again
    /// keeps those.
    @ObservationIgnored var stackKeepers: [MediaItem.ID: Set<MediaItem.ID>] = [:]
    /// The keyboard cursor: the shot arrows move from and full screen opens on.
    var focusedID: MediaItem.ID?
    /// Shots picked out in the grid by click, ⇧/⌘-click, ⇧-arrows or drag-select. Called
    /// "highlighted" to keep it apart from a shot selected to import.
    var highlighted: Set<MediaItem.ID> = [] {
        didSet { if fullScreenPhase != .open { highlightedTiles.show(highlighted) } }
    }
    /// What the grid's tiles show of `highlighted`, tile by tile. While full screen is open over
    /// the grid it keeps the highlight the grid had rather than following each step; the grid
    /// catches up as full screen closes.
    @ObservationIgnored let highlightedTiles = TileFlags()
    @ObservationIgnored var anchorID: MediaItem.ID?
    /// The drag-select rectangle, in `LayoutTracker.space`.
    var marquee: CGRect?
    @ObservationIgnored var marqueeBase: Set<MediaItem.ID> = []
    @ObservationIgnored var sweepStart: MediaItem.ID?
    @ObservationIgnored var sweepAdds = true
    @ObservationIgnored var sweepBase: Set<MediaItem.ID> = []
    /// Bumped to ask the grid to scroll the focused shot into view.
    var scrollRequest = 0
    /// The shot full screen shows, from the moment it's opened until the photo is back in its tile.
    var fullScreenID: MediaItem.ID? {
        didSet {
            guard fullScreenID != oldValue else { return }
            hiddenTiles.show(fullScreenID.map { [$0] } ?? [])
            if showsFullScreen != (fullScreenID != nil) { showsFullScreen = fullScreenID != nil }
        }
    }
    /// The tile full screen's photo stands in for, tile by tile, so a step redraws the two tiles it
    /// leaves and reaches rather than every tile in view.
    @ObservationIgnored let hiddenTiles = TileFlags()
    /// Whether full screen is up, for what changes only as it opens and closes, so a step from shot
    /// to shot doesn't redraw it.
    private(set) var showsFullScreen = false
    /// On the iPad, while taps pick shots out instead of opening them (Select, as in Photos).
    var isPicking = false
    /// The order full screen steps through, fixed when it opens, as the NAS check can take a shot
    /// out of the grid meanwhile. Observed, as the filmstrip shows it: opening a stack's frames
    /// can change it without changing the shot on screen, which is the stack's first frame.
    var fullScreenOrder: [MediaItem.ID] = []
    /// `fullScreenShots` and where each is in it, for the `fullScreenOrder` and `items` they came from.
    @ObservationIgnored var fullScreenCache: (order: [MediaItem.ID], items: [MediaItem], shots: [MediaItem], index: [MediaItem.ID: Int])?
    /// True while full screen closes onto a different shot than the one it shows, as when the
    /// NAS check took that one out of the grid; it then fades out over it instead of shrinking
    /// into a tile that isn't there.
    var fullScreenClosesInPlace = false
    /// The shot full screen is on, and keys act on: none while it closes, when keys already act on the grid.
    var viewedID: MediaItem.ID? { fullScreenPhase == .opening || fullScreenPhase == .open ? fullScreenID : nil }
    /// Where full screen is between the grid and a shot at full size. `open` only once the photo
    /// has landed, which is when a clip's player and controls can come in without slowing its way
    /// there; `closing` from the moment closing is asked for. Changed only by the methods in
    /// CardSession+Navigation, which say what each gesture does in each phase.
    enum FullScreenPhase { case closed, opening, open, closing }
    var fullScreenPhase = FullScreenPhase.closed {
        didSet {
            guard oldValue == .open, fullScreenPhase != .open else { return }
            highlightedTiles.show(highlighted)
            fullScreenSettled = false
        }
    }
    /// Whether the photo has come to rest in full screen, a little after it turned `open` as its
    /// spring all but settled. A clip's player waits for it: the controls fade in from `open`, and
    /// making the player takes the main thread for long enough to drop frames of that.
    var fullScreenSettled = false
    /// Whether the photo is at full size or on its way there, as opposed to in its tile or on its
    /// way back. Only ever changed inside the animation that takes it there.
    var fullScreenPresented = false
    /// The tile the photo grows out of or shrinks back into, in `LayoutTracker.space`: where the
    /// tile was when it was tapped, and where it will be once the grid has scrolled to it on the
    /// way back. Nil when there's no tile on screen, and the photo fades instead.
    var fullScreenTile: CGRect?
    /// Counts photos put up over the grid: a new one each time a shot opens from the grid, but
    /// not when one turns back halfway, which carries on from where it is.
    var fullScreenPresentation = 0
    /// Steps asked for while the photo grows, taken once it has landed: forward less back.
    @ObservationIgnored var fullScreenStepsWaiting = 0
    /// Counts the animations full screen has started, so the completion of one overtaken by
    /// another does nothing.
    @ObservationIgnored var fullScreenGeneration = 0
    /// Runs `change` in `animation`, then `completion` once the animation has all but settled and
    /// `settled` once it has stopped. Tests stand in for it, to finish an animation when they choose.
    @ObservationIgnored var animateFullScreen: (Animation?, () -> Void, @escaping () -> Void, @escaping () -> Void) -> Void = { animation, change, completion, settled in
        // SwiftUI's completion has failed to arrive on the iPhone's grid before, which would leave
        // full screen between phases for good; the limit is well after any of its animations settles.
        let completion = Once(completion, orAfter: .milliseconds(700))
        let settled = Once(settled, orAfter: .milliseconds(1000))
        var transaction = Transaction(animation: animation)
        transaction.addAnimationCompletion(criteria: .logicallyComplete) { completion.run() }
        transaction.addAnimationCompletion(criteria: .removed) { settled.run() }
        withTransaction(transaction, change)
    }
    static let opening = Animation.snappy(duration: 0.32)
    /// How the full-screen image shrinks back into its tile: without a bounce, which would carry
    /// it past the tile it's settling into, and over only once it has all but reached it.
    static let closing = Animation(Landing(duration: 0.3, within: 0.003))
    /// Bumped whenever shots are rejected or selected, which moves the cursor VoiceOver follows.
    var sortingChanges = 0
    /// +1 when the user last moved forward through the shots, in the grid or full screen; -1 backward.
    var stepDirection = 1
    /// The shot last decided and which way culling moved on from it.
    @ObservationIgnored var lastDecision: (shot: MediaItem.ID, step: Int)?
    /// False while an arrow key is held, so the filmstrip keeps up instead of animating.
    var lastStepAnimated = true
    /// Bumped to ask the full-screen clip to play or pause.
    var playbackToggles = 0
    /// The verdict just given in full screen, until auto-advance moves on from its shot.
    var verdictShown: Verdict?
    /// How long a verdict shows over its shot before auto-advance moves on.
    @ObservationIgnored var verdictPause: Duration = ProcessInfo.isRunningTests ? .zero : .milliseconds(350)
    @ObservationIgnored var advancing: Task<Void, Never>?
    /// Bumped by each decision made in full screen, for its haptic.
    var fullScreenDecisions = 0
    static let autoAdvanceKey = "autoAdvances"
    /// Whether deciding on a shot in full screen moves on to the next, as Lightroom's Auto Advance.
    /// On to start with, since culling quickly is the point; off to look at each shot for longer.
    var autoAdvances = Sandbox.defaults.object(forKey: CardSession.autoAdvanceKey) as? Bool ?? true
    /// Width available to the grid's rows; the grid publishes it as the window resizes.
    var gridWidth: CGFloat = 900

    static let rowHeight: CGFloat = 250
    /// The iPhone's tiles are square, about this wide, so three fit across in portrait.
    static let squareSide: CGFloat = 120
    /// The iPhone's grid is edge to edge with hairline gaps, as in Photos, where room is short.
    static let spacing: CGFloat = Device.isPhone ? 2 : 20
    @ObservationIgnored let layout = LayoutTracker()
    @ObservationIgnored private var prefetch: Task<Void, Never>?
    @ObservationIgnored var lookAhead: Task<Void, Never>?
    /// The full-screen clip whose first frame has been shown.
    @ObservationIgnored var readyClip: MediaItem.ID?
    let undoHistory = UndoHistory()

    /// Where the shots shown go, or went.
    var destination: Destination { past?.destination ?? library.destination }

    init(
        library: NASIndex, rejects: RejectMemory, photos: PhotosPicks = PhotosPicks(), checkPatience: Duration = .seconds(10),
        copier: CopyAhead = .shared, target: @escaping () -> NAS.Target = { [live = NAS.live] in live.current }
    ) {
        self.library = library
        self.rejects = rejects
        self.photos = photos
        self.checkPatience = checkPatience
        self.copier = copier
        self.target = target
    }

    func open(_ url: URL) async {
        guard SampleShots.allows(url) else { return }
        await ActivityLog.timed("card", "Opening \(CardScanner.name(of: url))", expected: .seconds(15)) {
            await load(url)
        }
    }

    private func load(_ url: URL) async {
        self.opening += 1
        let opening = self.opening
        past = nil
        cardBeforePast = nil
        openingPast = nil
        // From before it's listed, so a card swapped meanwhile counts as another.
        visit.end()
        visit = CardVisit(volume: CardErase.volumeID(of: url))
        source = url
        undoHistory.select(Self.cardKey(for: url))
        forgetTiles()
        items = []
        otherFiles = OtherFiles()
        focusedID = nil
        highlighted = []
        endInteraction()
        loading = .opening
        isCheckingNAS = false
        refreshUndoState()
        // Another card may be opened during any of these steps.
        let started = ContinuousClock.now
        let listing = await Self.list(url)
        guard opening == self.opening else { return }
        otherFiles = listing.others
        let listed = ContinuousClock.now
        loading = .reading(shots: listing.groups.count)
        let (scanned, fresh) = await Self.read(listing)
        guard opening == self.opening else { return }
        ActivityLog.note("card", "Read \(CardScanner.name(of: url)): listed in \(started.duration(to: listed).formattedSeconds), then \(fresh) of \(scanned.count) shots read from the card in \(listed.duration(to: .now).formattedSeconds)")
        loading = .checkingNAS
        let check = Task { await checkCard(url, scanned, opening: opening) }
        if let found = await Concurrently.value(of: check, within: checkPatience) {
            guard opening == self.opening else { return }
            nasCopies = current(found)
        } else {
            guard opening == self.opening else { return }
            ActivityLog.note("card", "The NAS is slow to answer, so \(CardScanner.name(of: url)) is shown before the check finishes")
            nasCopies = [:]
            isCheckingNAS = true
            Task {
                let found = await check.value
                guard opening == self.opening else { return }
                // Being checked against the new destination instead.
                guard found.destination == target().key else { return }
                isCheckingNAS = false
                show(found.copies)
                await copyAhead(url, opening: opening)
            }
        }
        items = scanned
        tab = .all
        loading = nil
        refreshUndoState()
        let toCull = displayOrder.filter { !isAlreadyThere($0) }
        if let first = toCull.first ?? displayOrder.first {
            placeCursor(on: first.id)
            if first.id != displayOrder.first?.id { scrollRequest += 1 }
        }
        let shown = toCull + allShots(in: .onNAS)
        prefetch?.cancel()
        prefetch = Task { await Thumbnails.shared.prefetch(shown) }
        if !isCheckingNAS { await copyAhead(url, opening: opening) }
    }

    /// Once the card has been checked against the NAS, so shots already there aren't copied.
    private func copyAhead(_ url: URL, opening: Int) async {
        guard opening == self.opening else { return }
        let (keptEarlier, imported) = await Self.alreadyKept(from: CardScanner.name(of: url))
        guard opening == self.opening else { return }
        await copier.start(card: url, key: Self.cardKey(for: url)) { [weak self] in
            guard let self, opening == self.opening else { return [] }
            let selected = allShots(in: .selected).flatMap { item in item.files.filter { !self.isOnNAS($0) } }
                .filter { !imported.contains(ImportRecord.fileKey($0)) }
            let rejected = allShots(in: .rejected).flatMap { item in item.files.filter { !self.isOnNAS($0) } }
                .filter { !keptEarlier.contains(RejectedBin.fileKey($0, in: url)) }
            return selected + rejected
        }
    }

    /// Files of the card that needn't be copied ahead, read from disk away from the main actor.
    @concurrent
    private static func alreadyKept(from cardName: String) async -> (inBin: Set<String>, imported: Set<String>) {
        // Rejects an earlier import from this card already set aside aren't copied again.
        let inBin = RejectedBin.fileKeys(in: RejectedBin.folders(cardName: cardName))
        // Nor are shots an unfinished import from it holds, waiting to upload.
        let imported = ImportRecord.all()
            .filter { $0.cardName == cardName && !$0.isFinished }
            .reduce(into: Set<String>()) { $0.formUnion($1.fileKeys) }
        return (inBin, imported)
    }

    /// The card or folder open to be sorted; nil while a finished import is open in its place, or
    /// being opened.
    var card: URL? {
        if case .openingPast = loading { return nil }
        return past == nil ? source : nil
    }

    /// Whether the open card has been pulled out, or its folder deleted.
    var isCardMissing: Bool { card.map { !$0.fileExists } ?? false }

    /// The card or finished import shown, by name; nil with neither.
    var shownName: String? {
        if let past { return past.cardName }
        if case .openingPast(let card) = loading { return card }
        return source.map(CardScanner.name)
    }

    /// Shows a finished import in place of the card, which comes back with `closePast()`.
    func open(past job: ImportRecord, bin: URL?, recoveries: [ImportRecord], earlierBins: [URL]) async {
        // Tapping the import again while it loads would only start it over.
        guard openingPast != job.id else { return }
        // Until the first has loaded, `source` can already be its folder.
        if past == nil, openingPast == nil { cardBeforePast = source }
        openingPast = job.id
        self.opening += 1
        let opening = self.opening
        defer { if opening == self.opening { openingPast = nil } }
        // Shown at once; stopping the copying under way can take a moment.
        loading = .openingPast(card: job.cardName)
        await copier.stop()
        guard opening == self.opening else { return }
        prefetch?.cancel()
        visit.end()
        // An import that set nothing aside has no bin folder; its would-be place stands in.
        let place = bin ?? RejectedBin.root.appending(path: job.id.uuidString, directoryHint: .isDirectory)
        source = place
        undoHistory.select(Self.cardKey(for: place))
        forgetTiles()
        items = []
        otherFiles = OtherFiles()
        nasCopies = [:]
        focusedID = nil
        highlighted = []
        endInteraction()
        isCheckingNAS = false
        refreshUndoState()
        let started = ContinuousClock.now
        let (loaded, shots) = await PastImport.load(job, bin: bin, recoveries: recoveries, earlierBins: earlierBins)
        guard opening == self.opening else { return }
        ActivityLog.note("card", "Opened the import from \(job.cardName) (\(job.id)): \(shots.count - loaded.rejected.count) imported shots, \(loaded.rejected.count) rejects in the bin (in \((ContinuousClock.now - started).formattedSeconds))")
        // The first screenful of thumbnails comes in behind the spinner rather than as black
        // tiles; the rest follows once the shots are shown.
        let firstScreen = Array(shotOrder.sorted(shots).prefix(Self.firstScreenful))
        _ = await Concurrently.value(of: Task { await Thumbnails.shared.prefetch(firstScreen) }, within: .seconds(3))
        guard opening == self.opening else { return }
        past = loaded
        items = shots
        tab = .all
        loading = nil
        if let first = displayOrder.first { placeCursor(on: first.id) }
        let shown = displayOrder
        prefetch = Task { await Thumbnails.shared.prefetch(shown) }
    }

    /// About as many shots as a window shows at once.
    private static let firstScreenful = 16

    /// Leaves a past import for the card open before it, if it's still there.
    func closePast() async {
        guard past != nil else { return }
        let card = cardBeforePast
        if let card, card.fileExists {
            await open(card)
        } else {
            close()
        }
    }

    func close() {
        opening += 1
        visit.end()
        past = nil
        cardBeforePast = nil
        openingPast = nil
        prefetch?.cancel()
        if let source { Task { await copier.close(source) } }
        loading = nil
        isCheckingNAS = false
        source = nil
        undoHistory.select(nil)
        refreshUndoState()
        items = []
        otherFiles = OtherFiles()
        forgetTiles()
        tab = .all
        focusedID = nil
        highlighted = []
        endInteraction()
    }

    /// The last card's tiles go with it.
    private func forgetTiles() {
        layout.tiles = [:]
        highlightedTiles.forgetTiles()
        hiddenTiles.forgetTiles()
    }

    @concurrent
    private static func list(_ url: URL) async -> CardScanner.Listing { CardScanner.list(volume: url) }

    /// What a check found, and at which destination, as that can change during the check. The same
    /// path at another destination may hold something else.
    private struct Found {
        var copies: [URL: String]
        /// `Destination.key(testMode:)`.
        let destination: String
    }

    private func current(_ found: Found) -> [URL: String] {
        found.destination == target().key ? found.copies : [:]
    }

    /// The NAS copy of each of the card's files. Checks again if the index is refreshed, or the
    /// destination changes, meanwhile.
    private func checkCard(_ url: URL, _ scanned: [MediaItem], opening: Int) async -> Found {
        var found: Found
        var indexUsed: Date?
        repeat {
            indexUsed = library.updatedAt
            let target = target()
            let started = ContinuousClock.now
            found = Found(copies: await NASCheck.run(nasRequests(for: scanned), at: target), destination: target.key)
            ActivityLog.note("card", "Checked \(CardScanner.name(of: url)): \(scanned.count) shots, \(scanned.flatMap(\.files).count) files; \(found.copies.count) found on the NAS (in \((ContinuousClock.now - started).formattedSeconds))")
        } while (library.updatedAt != indexUsed || found.destination != target().key) && opening == self.opening
        return found
    }

    /// Shots read before come from `ShotMetadata`: opening a card that had sat idle took up to
    /// 104 s for 44 shots on an M1 iPad Pro, and under a second soon after the last open.
    @concurrent
    private static func read(_ listing: CardScanner.Listing) async -> (items: [MediaItem], fresh: Int) {
        let (read, fresh) = await CardScanner.items(listing.groups, base: listing.base, remembering: .shared, width: 4)
        let items = read.map(\.item).sorted { ($0.captureDate, $0.stem) < ($1.captureDate, $1.stem) }
        return (items, fresh)
    }

    /// Sorts the card against the NAS itself, as on opening a card and after the index is
    /// refreshed.
    func checkAgainstNAS() async {
        guard let url = source, !isScanning, past == nil else { return }
        isCheckingNAS = true
        let opening = opening
        let target = target()
        let started = ContinuousClock.now
        let found = await ActivityLog.timed("card", "Checking \(CardScanner.name(of: url)) against the NAS", expected: .seconds(15)) {
            await NASCheck.run(nasRequests(for: items), at: target)
        }
        // A change of destination checks again, and that check says when it's done.
        guard opening == self.opening, target.key == self.target().key else { return }
        isCheckingNAS = false
        ActivityLog.note("card", "Checked \(CardScanner.name(of: url)) against the NAS again: \(found.count) of \(self.items.flatMap(\.files).count) files there (in \((ContinuousClock.now - started).formattedSeconds))")
        if found != nasCopies {
            show(found)
        }
    }

    /// Marks shots as imported, or not, as `copies` has them, while the grid is in use.
    private func show(_ copies: [URL: String]) {
        nasCopies = copies
        if fullScreenID == nil { keepToWhatIsShown() }
    }

    /// Forgets which files the NAS holds, as after the destination changes, until checked again.
    func forgetNASCopies() {
        nasCopies = [:]
    }

    private func nasRequests(for items: [MediaItem]) -> [NASCheck.Shot] {
        items.map { item in
            NASCheck.Shot(item: item, candidates: Dictionary(item.files.map { ($0.url, library.candidates(for: $0)) }, uniquingKeysWith: { a, _ in a }))
        }
    }

    // MARK: Standing

    func isOnNAS(_ file: CardFile) -> Bool { nasCopies[file.url] != nil }

    func bucket(of item: MediaItem) -> Bucket { buckets[item.id] ?? standing(of: item) }

    /// Whether every file of a shot is on the NAS already, so it's shown as imported
    /// rather than up for culling. Doesn't depend on rejects, so neither does what a tab shows.
    func isAlreadyThere(_ item: MediaItem) -> Bool {
        past == nil && item.files.allSatisfy { isOnNAS($0) }
    }

    private func standing(of item: MediaItem) -> Bucket {
        if let past { return past.rejected.contains(item.id) ? .rejected : .selected }
        if isAlreadyThere(item) { return .onNAS }
        return rejects.contains(item) ? .rejected : .selected
    }

    /// Every shot in `bucket`, whatever the tab shows; newest first.
    func allShots(in bucket: Bucket) -> [MediaItem] { grouped[bucket] ?? [] }

    /// How many shots a tab holds now, whichever tab is open.
    func count(of tab: Tab) -> Int {
        switch tab {
        case .all: items.count
        case .photos: allShots(in: .selected).count(where: forPhotos)
        case .selected, .rejected, .onNAS: allShots(in: tab.bucket ?? .selected).count
        }
    }

    /// Whether the open tab has shots to pick out and decide on.
    var hasShotsToPick: Bool {
        switch tab {
        case .onNAS: false
        case .all: !allShots(in: .selected).isEmpty || !allShots(in: .rejected).isEmpty
        case .selected, .photos, .rejected: true
        }
    }

    /// A past import has nothing already on the NAS to show, and Photos has a tab only while shots
    /// can go there as well.
    var tabs: [Tab] {
        guard past == nil else { return [.all, .selected, .rejected] }
        return offersPhotos ? Tab.allCases : Tab.allCases.filter { $0 != .photos }
    }

    /// Whether a shot is one the tab would show now.
    private func belonging(in tab: Tab) -> (MediaItem) -> Bool {
        switch tab {
        case .all: { _ in true }
        case .photos: forPhotos
        case .selected, .rejected, .onNAS: { self.bucket(of: $0) == tab.bucket }
        }
    }

    // Where each shot stands, what the grid shows and its rows are kept until something they're
    // worked out from changes, as one key press or drag-select step asks for them dozens of
    // times. The caches aren't observed, so each accessor reads what its result depends on for
    // SwiftUI to track.

    /// Bumped whenever what the grid shows, or in what order, could change.
    @ObservationIgnored var sortingRevision = 0

    private struct StandingKey: Equatable {
        let revision: Int
        let rejects: Int
    }

    private var standingKey: StandingKey { StandingKey(revision: sortingRevision, rejects: rejects.revision) }

    @ObservationIgnored private var bucketCache: (key: StandingKey, buckets: [MediaItem.ID: Bucket], grouped: [Bucket: [MediaItem]])?
    @ObservationIgnored private var orderCache: (revision: Int, all: [MediaItem], shown: [MediaItem], tiles: [MediaItem])?
    @ObservationIgnored private var rowsCache: (revision: Int, width: CGFloat, rows: JustifiedLayout)?
    @ObservationIgnored var burstCache: (revision: Int, index: BurstIndex)?

    private var standings: (buckets: [MediaItem.ID: Bucket], grouped: [Bucket: [MediaItem]]) {
        _ = (items, nasCopies, past, rejects.keys)
        let key = standingKey
        if let bucketCache, bucketCache.key == key { return (bucketCache.buckets, bucketCache.grouped) }
        let buckets = Dictionary(items.map { ($0.id, standing(of: $0)) }, uniquingKeysWith: { first, _ in first })
        let grouped = Dictionary(grouping: items.reversed()) { buckets[$0.id] ?? standing(of: $0) }
        bucketCache = (key, buckets, grouped)
        return (buckets, grouped)
    }

    private var buckets: [MediaItem.ID: Bucket] { standings.buckets }
    private var grouped: [Bucket: [MediaItem]] { standings.grouped }

    /// Every shot in the sort menu's order, those of them the tab shows, and the grid's tiles for
    /// those: a stacked burst's first frame there stands for all of them.
    var ordered: (all: [MediaItem], shown: [MediaItem], tiles: [MediaItem]) {
        _ = (items, nasCopies, past, tab, tabMembers, shotOrder, stacksBursts)
        if let orderCache, orderCache.revision == sortingRevision { return (orderCache.all, orderCache.shown, orderCache.tiles) }
        let all = shotOrder.sorted(items)
        let shown = all.filter(isInTab)
        let stacks = stacks(in: shown)
        let tiles = stacks.isEmpty ? shown : shown.filter { shot in
            guard let burst = burstIndex.place(of: shot.id)?.id, let frames = stacks[burst] else { return true }
            return frames[0].id == shot.id
        }
        orderCache = (sortingRevision, all, shown, tiles)
        stackCache = (sortingRevision, Dictionary(uniqueKeysWithValues: stacks.map { ($1[0].id, $1) }))
        return (all, shown, tiles)
    }

    /// The frames of each burst stacked in the grid, by burst: those the tab shows, when it shows
    /// more than one.
    private func stacks(in shown: [MediaItem]) -> [MediaItem.ID: [MediaItem]] {
        guard stackingBursts else { return [:] }
        let index = burstIndex
        var frames: [MediaItem.ID: [MediaItem]] = [:]
        for shot in shown {
            if let burst = index.place(of: shot.id)?.id { frames[burst, default: []].append(shot) }
        }
        return frames.filter { $0.value.count > 1 }
    }

    /// Each stack's frames, by its tile.
    @ObservationIgnored var stackCache: (revision: Int, frames: [MediaItem.ID: [MediaItem]])?

    private func isInTab(_ item: MediaItem) -> Bool {
        switch tab {
        case .all: true
        case .onNAS: isAlreadyThere(item)
        case .selected, .photos, .rejected: tabMembers.contains(item.id) && !isAlreadyThere(item)
        }
    }

    /// Shows the tab's shots as they stand now: what was culled in it goes, and what joined it
    /// comes in.
    func refreshTab() {
        if tab.keepsItsShots {
            tabMembers = Set(items.filter(belonging(in: tab)).map(\.id))
        } else if !tabMembers.isEmpty {
            tabMembers = []
        }
        sortingRevision += 1
        // Full screen steps through what it opened with, so this waits until it closes.
        if fullScreenID == nil { keepToWhatIsShown() }
    }

    /// Shots the open tab would show differently if refreshed: those culled since it opened, and
    /// those that joined it.
    var changedInTab: Int {
        guard tab.keepsItsShots else { return 0 }
        _ = (items, nasCopies, past, tabMembers, rejects.keys)
        // Not for Photos, whose shots also turn on Settings and on what was said of each shot,
        // which no revision counts.
        let key = tab == .photos ? nil : standingKey
        if let key, let changedCache, changedCache.key == key { return changedCache.changed }
        let belongs = belonging(in: tab)
        let left = tabShots.count { !belongs($0) }
        let joined = items.count { belongs($0) && !tabMembers.contains($0.id) && !isAlreadyThere($0) }
        if let key { changedCache = (key, left + joined) }
        return left + joined
    }

    @ObservationIgnored private var changedCache: (key: StandingKey, changed: Int)?

    /// The grid's rows.
    var rows: JustifiedLayout {
        let shown = displayOrder
        let width = gridWidth
        if let rowsCache, rowsCache.revision == sortingRevision, rowsCache.width == width { return rowsCache.rows }
        let rows = Device.isPhone
            ? JustifiedLayout(squares: shown, width: width, side: Self.squareSide, spacing: Self.spacing)
            : JustifiedLayout(items: shown, width: width, rowHeight: Self.rowHeight, spacing: Self.spacing)
        rowsCache = (sortingRevision, width, rows)
        return rows
    }

    func item(_ id: MediaItem.ID?) -> MediaItem? { id.flatMap { itemsByID[$0] } }

    /// Files of a shot the NAS already has. Non-empty for a keeper or reject means it is
    /// only partly backed up, e.g. the HIF arrived through iCloud but the RAF never did.
    func filesOnNAS(_ item: MediaItem) -> [CardFile] { item.files.filter { isOnNAS($0) } }
}

/// Runs an action the first time it's asked to, or once `limit` has passed if it never is.
private final class Once {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void, orAfter limit: Duration) {
        self.action = action
        Task {
            try? await Task.sleep(for: limit)
            run()
        }
    }

    func run() {
        let action = action
        self.action = nil
        action?()
    }
}

/// `.smooth(duration:)`'s spring, logically complete only once it's within `within` of the way
/// to go, where the photo hands over to its tile. At `duration` it would still have 1.4% to go,
/// 3 to 6 points of a photo shrinking from full screen to a tile, which showed as a double image
/// as the photo faded off the tile.
nonisolated struct Landing: CustomAnimation {
    let spring: Spring
    /// When it's within `within` of the way.
    let landed: TimeInterval

    init(duration: TimeInterval, within fraction: Double) {
        spring = Spring(duration: duration, bounce: 0)
        var time = duration
        while time < spring.settlingDuration, 1 - spring.value(target: 1.0, time: time) > fraction {
            time += 0.001
        }
        landed = time
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        if time >= landed { context.isLogicallyComplete = true }
        guard time < spring.settlingDuration else { return nil }
        return spring.value(target: value, time: time)
    }

    func velocity<V: VectorArithmetic>(value: V, time: TimeInterval, context: AnimationContext<V>) -> V? {
        spring.velocity(target: value, time: time)
    }
}
