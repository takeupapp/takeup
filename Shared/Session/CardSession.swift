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
    /// What the grid shows: every shot up for culling, or those of them going to one place.
    /// Culling never changes which shots a tab holds while it's open, so the grid never reflows
    /// under the cursor.
    enum Tab: String, CaseIterable, Identifiable {
        /// Every shot that isn't already at the destination.
        case all
        /// Those going to the destination.
        case selected
        /// Those going to Photos as well.
        case photos
        case rejected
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
            itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            sortingRevision += 1
        }
    }
    @ObservationIgnored private var itemsByID: [MediaItem.ID: MediaItem] = [:]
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
    private(set) var openBurst: MediaItem.ID?
    /// The stack the burst view went into, which closing it goes back to.
    var openStack: Stack? { openBurst == nil ? nil : burstReturn.flatMap { stack(of: $0.tile) } }
    /// Bumped by Z, which zooms the burst view in or back out.
    private(set) var burstZoomToggles = 0
    /// Where full screen was when it opened the burst view, to go back to, and which way the user
    /// was stepping, to carry on that way once the burst is settled.
    @ObservationIgnored private var burstReturn: (order: [MediaItem.ID], tile: MediaItem.ID, direction: Int)?
    /// What each stack rejected whole had kept, when only some of its frames, so keeping it again
    /// keeps those.
    @ObservationIgnored private var stackKeepers: [MediaItem.ID: Set<MediaItem.ID>] = [:]
    /// The keyboard cursor: the shot arrows move from and full screen opens on.
    var focusedID: MediaItem.ID?
    /// Shots picked out in the grid by click, ⇧/⌘-click, ⇧-arrows or drag-select. Called
    /// "highlighted" to keep it apart from a shot selected to import.
    private(set) var highlighted: Set<MediaItem.ID> = []
    @ObservationIgnored private var anchorID: MediaItem.ID?
    /// The drag-select rectangle, in `LayoutTracker.space`.
    private(set) var marquee: CGRect?
    @ObservationIgnored private var marqueeBase: Set<MediaItem.ID> = []
    /// Bumped to ask the grid to scroll the focused shot into view.
    private(set) var scrollRequest = 0
    var fullScreenID: MediaItem.ID?
    /// On the iPad, while taps pick shots out instead of opening them (Select, as in Photos).
    var isPicking = false
    /// The order full screen steps through, fixed when it opens, as the NAS check can take a shot
    /// out of the grid meanwhile. Observed, as the filmstrip shows it: opening a stack's frames
    /// can change it without changing the shot on screen, which is the stack's first frame.
    private var fullScreenOrder: [MediaItem.ID] = []
    /// True while full screen closes onto a different shot than the one it shows, as when the
    /// NAS check took that one out of the grid; it then fades out over it instead of shrinking
    /// into a tile that isn't there.
    private(set) var fullScreenClosesInPlace = false
    /// From closing being asked for until the photo is back in its tile, when keys already act on the grid.
    @ObservationIgnored private var fullScreenIsClosing = false
    /// The shot full screen is on, and keys act on.
    private var viewedID: MediaItem.ID? { fullScreenIsClosing ? nil : fullScreenID }
    /// False while the full-screen image is growing out of, or shrinking back into, its tile.
    private(set) var fullScreenPresented = false
    /// How the full-screen image shrinks back into its tile: without a bounce, which would carry
    /// it past the tile it's settling into. The tile shows again once the spring has all but
    /// settled, a little after its nominal duration.
    static let closingTime = Duration.milliseconds(380)
    static let closing = Animation.smooth(duration: 0.3)
    /// Bumped whenever shots are rejected or selected, which moves the cursor VoiceOver follows.
    private(set) var sortingChanges = 0
    /// +1 when the user last moved forward through the shots, in the grid or full screen; -1 backward.
    private(set) var stepDirection = 1
    /// False while an arrow key is held, so the filmstrip keeps up instead of animating.
    private(set) var lastStepAnimated = true
    /// Bumped to ask the full-screen clip to play or pause.
    private(set) var playbackToggles = 0
    /// Width available to the grid's rows; the grid publishes it as the window resizes.
    var gridWidth: CGFloat = 900

    static let rowHeight: CGFloat = 250
    /// The iPhone's tiles are square, about this wide, so three fit across in portrait.
    static let squareSide: CGFloat = 120
    /// The iPhone's grid is edge to edge with hairline gaps, as in Photos, where room is short.
    static let spacing: CGFloat = Device.isPhone ? 2 : 20
    @ObservationIgnored let layout = LayoutTracker()
    @ObservationIgnored private var prefetch: Task<Void, Never>?
    @ObservationIgnored private var lookAhead: Task<Void, Never>?
    /// The full-screen clip whose first frame has been shown.
    @ObservationIgnored private var readyClip: MediaItem.ID?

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
        layout.tiles = [:]
        items = []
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
        if let first = displayOrder.first { placeCursor(on: first.id) }
        let shown = displayOrder + allShots(in: .onNAS)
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
        layout.tiles = [:]
        items = []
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
        tab = .all
        focusedID = nil
        highlighted = []
        endInteraction()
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

    /// Moves shots in and out of the Already on NAS tab as `copies` has them, while the grid is in use.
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

    /// Whether every file of a shot is on the NAS already, which puts it in the Already on NAS tab
    /// rather than up for culling. Doesn't depend on rejects, so neither does what a tab shows.
    private func isAlreadyThere(_ item: MediaItem) -> Bool {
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
        case .all: allShots(in: .selected).count + allShots(in: .rejected).count
        case .photos: allShots(in: .selected).count(where: forPhotos)
        case .selected, .rejected, .onNAS: allShots(in: tab.bucket ?? .selected).count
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
        case .all: { self.bucket(of: $0) != .onNAS }
        case .photos: forPhotos
        case .selected, .rejected, .onNAS: { self.bucket(of: $0) == tab.bucket }
        }
    }

    // Where each shot stands, what the grid shows and its rows are kept until something they're
    // worked out from changes, as one key press or drag-select step asks for them dozens of
    // times. The caches aren't observed, so each accessor reads what its result depends on for
    // SwiftUI to track.

    /// Bumped whenever what the grid shows, or in what order, could change.
    @ObservationIgnored private var sortingRevision = 0

    private struct StandingKey: Equatable {
        let revision: Int
        let rejects: Int
    }

    private var standingKey: StandingKey { StandingKey(revision: sortingRevision, rejects: rejects.revision) }

    @ObservationIgnored private var bucketCache: (key: StandingKey, buckets: [MediaItem.ID: Bucket], grouped: [Bucket: [MediaItem]])?
    @ObservationIgnored private var orderCache: (revision: Int, all: [MediaItem], shown: [MediaItem], tiles: [MediaItem])?
    @ObservationIgnored private var rowsCache: (revision: Int, width: CGFloat, rows: JustifiedLayout)?

    private var standings: (buckets: [MediaItem.ID: Bucket], grouped: [Bucket: [MediaItem]]) {
        _ = (items, nasCopies, past, rejects.keys)
        let key = standingKey
        if let bucketCache, bucketCache.key == key { return (bucketCache.buckets, bucketCache.grouped) }
        let buckets = Dictionary(uniqueKeysWithValues: items.map { ($0.id, standing(of: $0)) })
        let grouped = Dictionary(grouping: items.reversed()) { buckets[$0.id] ?? standing(of: $0) }
        bucketCache = (key, buckets, grouped)
        return (buckets, grouped)
    }

    private var buckets: [MediaItem.ID: Bucket] { standings.buckets }
    private var grouped: [Bucket: [MediaItem]] { standings.grouped }

    /// Every shot in the sort menu's order, those of them the tab shows, and the grid's tiles for
    /// those: a stacked burst's first frame there stands for all of them.
    private var ordered: (all: [MediaItem], shown: [MediaItem], tiles: [MediaItem]) {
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
    @ObservationIgnored private var stackCache: (revision: Int, frames: [MediaItem.ID: [MediaItem]])?

    private func isInTab(_ item: MediaItem) -> Bool {
        switch tab {
        case .all: !isAlreadyThere(item)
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

    // MARK: Picking out shots

    /// The grid's tiles, in order: every shot the tab shows, but a stacked burst's first.
    var displayOrder: [MediaItem] { ordered.tiles }

    /// Every shot the tab shows, in the grid's order, stacked bursts' frames included.
    var tabShots: [MediaItem] { ordered.shown }

    func highlightOnly(_ id: MediaItem.ID) {
        highlighted = [id]
        focusedID = id
        anchorID = id
    }

    /// Starts the keys' cursor on a shot as a card opens, showing it only when there are keys to
    /// move it: on a touch screen alone, a ring on the first shot reads as picking it out.
    private func placeCursor(on id: MediaItem.ID) {
        if Keyboard.isAttached {
            highlightOnly(id)
        } else {
            focusedID = id
            anchorID = id
        }
    }

    /// Takes what the grid no longer shows out of what's picked out, and moves the cursor on from
    /// it, so nothing is done to a shot the user can't see.
    private func keepToWhatIsShown() {
        let shown = Set(displayOrder.map(\.id))
        let picked = highlighted
        if !picked.isSubset(of: shown) { highlighted = picked.intersection(shown) }
        if let anchorID, !shown.contains(anchorID) { self.anchorID = nil }
        guard let focusedID, !shown.contains(focusedID) else { return }
        if highlighted.isEmpty, !picked.isEmpty, !isPicking,
           let next = nearestShown(to: focusedID) ?? displayOrder.first?.id {
            highlightOnly(next)
        } else {
            self.focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
            anchorID = self.focusedID
        }
    }

    /// The first shot shown after `id` in the grid's order, or failing that the last one before it.
    private func nearestShown(to id: MediaItem.ID) -> MediaItem.ID? {
        let (all, _, shown) = ordered
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        let ids = Set(shown.map(\.id))
        let isShown = { (item: MediaItem) in ids.contains(item.id) }
        return (all[(index + 1)...].first(where: isShown) ?? all[..<index].last(where: isShown))?.id
    }

    /// Finder conventions: ⇧ picks the range from the last clicked shot, ⌘ adds or removes one.
    func click(_ id: MediaItem.ID, modifiers: PickModifiers) {
        if modifiers.contains(.shift), let anchor = anchorID ?? focusedID {
            highlighted = range(from: anchor, to: id)
            focusedID = id
        } else if modifiers.contains(.command) {
            if highlighted.contains(id) { highlighted.remove(id) } else { highlighted.insert(id) }
            focusedID = id
            anchorID = id
        } else {
            highlightOnly(id)
        }
    }

    func clearHighlight() { highlighted = [] }

    /// A tap in Select mode: adds the shot or takes it out, as ⌘-click does.
    func togglePicked(_ id: MediaItem.ID) {
        click(id, modifiers: highlighted.isEmpty ? [] : .command)
    }

    /// In the iPad's Select mode, a finger dragged across shots, as in Photos: it picks out the
    /// run from the shot it started on to the one under the finger, or takes that run out if the
    /// first shot was already picked.
    func beginSweep(on id: MediaItem.ID) {
        guard let start = item(id), bucket(of: start) != .onNAS else { return }
        sweepStart = id
        sweepAdds = !highlighted.contains(id)
        sweepBase = highlighted
        sweep(to: id)
    }

    func sweep(to id: MediaItem.ID) {
        guard let sweepStart else { return }
        let run = range(from: sweepStart, to: id)
        let picked = sweepAdds ? sweepBase.union(run) : sweepBase.subtracting(run)
        if picked != highlighted { highlighted = picked }
        focusedID = id
        anchorID = sweepStart
    }

    func endSweep() { sweepStart = nil }

    var isSweeping: Bool { sweepStart != nil }

    @ObservationIgnored private var sweepStart: MediaItem.ID?
    @ObservationIgnored private var sweepAdds = true
    @ObservationIgnored private var sweepBase: Set<MediaItem.ID> = []

    func collapseHighlightToFocus() {
        if let focusedID { highlightOnly(focusedID) }
    }

    /// ⌘A picks out every shot the tab shows.
    func highlightAll() {
        let shown = displayOrder
        highlighted = Set(shown.map(\.id))
        anchorID = shown.first?.id
    }

    private func range(from start: MediaItem.ID, to end: MediaItem.ID) -> Set<MediaItem.ID> {
        let order = displayOrder.map(\.id)
        guard let a = order.firstIndex(of: start), let b = order.firstIndex(of: end) else { return [end] }
        return Set(order[min(a, b)...max(a, b)])
    }

    /// ⇧ or ⌘ keeps what is already picked out and adds to it.
    func beginMarquee(additive: Bool) {
        marqueeBase = additive ? highlighted : []
    }

    func updateMarquee(_ rect: CGRect) {
        marquee = rect
        // Not those scrolled out of sight, which the rectangle can be drawn over.
        let seen = rect.intersection(layout.viewport)
        let touched = Set(tileFrames().filter { $0.frame.intersects(seen) }.map(\.id))
        let hits = displayOrder.filter { touched.contains($0.id) }
        // Every visible tile redraws when these change, so they're only set when they do.
        let picked = marqueeBase.union(hits.map(\.id))
        if picked != highlighted { highlighted = picked }
        if let first = hits.first, let last = hits.last {
            anchorID = first.id
            if focusedID != last.id { focusedID = last.id }
        }
    }

    func endMarquee() { marquee = nil }

    /// The shot whose tile is under `point`, in `LayoutTracker.space`.
    func tile(at point: CGPoint) -> MediaItem.ID? {
        tileFrames().first { $0.frame.contains(point) }?.id
    }

    /// The shot whose tile is under `point`, in the grid's scrolling content (`LayoutTracker.content`).
    func tile(atContent point: CGPoint) -> MediaItem.ID? {
        guard let grid = layout.gridInContent else { return nil }
        let local = CGPoint(x: point.x - grid.minX, y: point.y - grid.minY)
        for row in rows.rows {
            if let hit = zip(row.items, row.frames).first(where: { $0.1.contains(local) }) { return hit.0.id }
        }
        return nil
    }

    /// The shot nearest `point` in the grid's scrolling content (`LayoutTracker.content`), which
    /// holds still while the grid scrolls: the row level with it, or the nearest, then the shot in
    /// that row nearest sideways. So the gaps between shots and the margins carry a sweep on
    /// rather than stopping it.
    func sweepTile(atContent point: CGPoint) -> MediaItem.ID? {
        guard sweepStart != nil, let grid = layout.gridInContent else { return nil }
        let local = CGPoint(x: point.x - grid.minX, y: point.y - grid.minY)
        let rows = rows.rows.filter { !$0.frames.isEmpty }
        func distance(_ row: JustifiedLayout.Row) -> CGFloat {
            let top = row.frames[0].minY, bottom = row.frames[0].maxY
            return local.y < top ? top - local.y : local.y > bottom ? local.y - bottom : 0
        }
        guard let row = rows.min(by: { distance($0) < distance($1) }) else { return nil }
        return zip(row.items, row.frames).min { abs($0.1.midX - local.x) < abs($1.1.midX - local.x) }?.0.id
    }

    /// Where every tile sits right now, worked out from the row layout and the grid's current
    /// position rather than from frames the tiles reported, which go stale once a tile scrolls
    /// away or is redrawn elsewhere.
    private func tileFrames() -> [(id: MediaItem.ID, frame: CGRect)] {
        guard let grid = layout.grid else { return [] }
        return rows.rows.flatMap { row in
            zip(row.items, row.frames).map { ($0.id, $1.offsetBy(dx: grid.minX, dy: grid.minY)) }
        }
    }

    // MARK: Rejecting

    /// X: in full screen it flips the shot on screen; in the grid it flips everything picked out,
    /// or the cursor's shot when nothing is: ⌘-clicking a shot out of the group leaves the cursor
    /// on it. In a past import, rejects can only be selected again by uploading them from the
    /// Rejected bin, so X offers that.
    func toggleRejected() {
        let targets = targets
        if let past {
            let rejects = targets.filter { bucket(of: $0) == .rejected }
            if past.bin != nil, !rejects.isEmpty { requestRecovery(rejects) }
            return
        }
        let rejecting = wouldReject(targets)
        toggleRejected(targets.map(\.id), movingOn: true)
        // As full screen's Reject; keeping a reject again stays to see it land.
        if rejecting { advanceAfterDeciding() }
    }

    /// Rejects the shots, or keeps them again as they were, as X does: a stacked burst all its
    /// frames, and keeping it again, those it had kept.
    func toggleRejected(_ ids: [MediaItem.ID], movingOn: Bool = false) {
        let rejecting = wouldReject(ids.compactMap(item))
        if rejecting { rememberKeepers(of: ids) }
        mark(frames(of: ids, keeping: !rejecting), rejected: rejecting, movingOn: movingOn, from: ids)
    }

    /// What a key acts on: the shot in full screen; in the grid, everything picked out, or the
    /// cursor's shot when nothing is.
    private var targets: [MediaItem] {
        let picked = viewedID == nil ? displayOrder.filter { highlighted.contains($0.id) } : []
        return picked.isEmpty ? item(viewedID ?? focusedID).map { [$0] } ?? [] : picked
    }

    /// ⇧X: rejects, never keeps, and moves on to the next shot, in full screen too, whether or not
    /// auto-advance is on. As Lightroom's ⇧X does.
    func rejectAndMoveOn() {
        guard past == nil else { return }
        let targets = targets.filter { bucket(of: $0) != .onNAS }
        let frames = frames(of: targets.map(\.id), keeping: false)
        let changes = frames.contains { item($0).map { bucket(of: $0) == .selected } ?? false }
        if changes {
            rememberKeepers(of: targets.map(\.id))
            mark(frames, rejected: true, from: targets.map(\.id))
        }
        if viewedID != nil {
            stepFullScreen(onwardStep(from: fullScreenID, in: fullScreenOrder), animated: true)
        } else if !changes, targets.count == 1, let next = shot(from: targets[0].id, step: onwardStep(from: targets[0].id, in: displayOrder.map(\.id))) {
            moveCursor(to: next)
        }
    }

    /// What flipping `shots` together does, as in Finder's and Lightroom's toggles: if any is
    /// selected they're all rejected, and only if all are rejects are they selected again.
    func wouldReject(_ shots: [MediaItem]) -> Bool {
        frames(of: shots.map(\.id), keeping: false).contains { item($0).map { bucket(of: $0) == .selected } ?? false }
    }

    /// Rejects shots, or selects them again, where they are: nothing in the grid moves. One shot
    /// flipped in the grid moves the cursor on to the next, so a card can be culled with X alone;
    /// several stay picked out, so the user can see what changed. Undo is how they get a mistake
    /// back.
    /// `tiles` are what the user acted on, when a stack's frames stand in for it.
    func mark(_ ids: [MediaItem.ID], rejected: Bool, movingOn: Bool = true, from tiles: [MediaItem.ID]? = nil) {
        guard past == nil else { return }
        let target: Bucket = rejected ? .rejected : .selected
        let changing = ids.compactMap(item).filter { bucket(of: $0) != .onNAS && bucket(of: $0) != target }
        guard !changing.isEmpty else { return }
        rejects.set(changing, rejected: rejected)
        #if os(iOS)
        if rejected { GridTip.culled() }
        #endif
        let tiles = tiles ?? ids
        if movingOn, viewedID == nil, tiles.count == 1, let next = shot(from: tiles[0], step: onwardStep(from: tiles[0], in: displayOrder.map(\.id))) {
            moveCursor(to: next)
        }
        announceMove(of: changing, to: target)
        registerUndo(changing.map(\.id), from: rejected ? .selected : .rejected, to: target)
    }

    /// Moves the grid's cursor on after culling.
    private func moveCursor(to next: MediaItem.ID) {
        if isPicking {
            // Only what's tapped is picked out.
            focusedID = next
            anchorID = next
        } else {
            highlightOnly(next)
        }
    }

    /// The next shot shown going `step`, which is the way the user last moved, so culling backwards
    /// carries on backwards.
    private func shot(from id: MediaItem.ID, step: Int) -> MediaItem.ID? {
        let shown = displayOrder
        guard let index = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(index + step) else { return nil }
        return shown[index + step].id
    }

    private func announceMove(of moved: [MediaItem], to bucket: Bucket) {
        let what = moved.count == 1 ? moved[0].stem : "\(moved.count) shots"
        Announcer.say(bucket == .rejected ? "\(what) rejected" : "\(what) kept", .important)
        sortingChanges += 1
    }

    // MARK: Bursts

    @ObservationIgnored private var burstCache: (revision: Int, index: BurstIndex)?

    /// Worked out from every shot up for culling, whichever tab is open, so a frame's place in its
    /// burst doesn't change with the tab.
    private var burstIndex: BurstIndex {
        _ = (items, nasCopies, past)
        if let burstCache, burstCache.revision == sortingRevision { return burstCache.index }
        let index = past == nil ? BurstIndex(Bursts.group(items.filter { !isAlreadyThere($0) })) : BurstIndex()
        burstCache = (sortingRevision, index)
        return index
    }

    /// Whether the grid shows bursts, and offers what's done to them. Only in capture-date
    /// order, the only one that keeps a burst's frames side by side.
    var showingBursts: Bool { shotOrder.key == .captureDate && past == nil }

    /// A shot's place in its burst, while bursts are shown.
    func burst(of id: MediaItem.ID?) -> BurstIndex.Place? {
        showingBursts ? burstIndex.place(of: id) : nil
    }

    /// The frames of the bursts `ids` are in that the tab shows, in the grid's order.
    func burstFrames(of ids: [MediaItem.ID]) -> [MediaItem] {
        let bursts = Set(ids.compactMap { burst(of: $0)?.id })
        guard !bursts.isEmpty else { return [] }
        return tabShots.filter { burst(of: $0.id).map { bursts.contains($0.id) } ?? false }
    }

    /// B: keeps what a key acts on and rejects the other frames of its burst, then moves on past
    /// the burst, so one key settles a burst. Whether there was a burst to do it to.
    @discardableResult
    func keepOnlyThis() -> Bool {
        if openBurst != nil {
            guard let id = viewedID, keepOnly([id]) else { return false }
            leaveBurstView(step: burstReturn?.direction)
            return true
        }
        let targets = targets
        // A stack keeps the frame on top of it.
        let ids = targets.map { openBurst == nil ? stack(of: $0.id)?.cover.id ?? $0.id : $0.id }
        return keepOnly(ids, movingOn: targets.count == 1)
    }

    /// Keeps `ids` and rejects every other frame of their bursts the tab shows; shots in no burst
    /// are left alone. Undone as one step.
    @discardableResult
    func keepOnly(_ ids: [MediaItem.ID], movingOn: Bool = false) -> Bool {
        guard past == nil else { return false }
        let chosen = Set(ids.filter { burst(of: $0) != nil })
        let frames = burstFrames(of: Array(chosen))
        guard !frames.isEmpty else { return false }
        var verdicts: [MediaItem.ID: Bool] = [:]
        for frame in frames where bucket(of: frame) != .onNAS {
            let rejected = !chosen.contains(frame.id)
            if (bucket(of: frame) == .rejected) != rejected { verdicts[frame.id] = rejected }
        }
        if !verdicts.isEmpty {
            setVerdicts(verdicts)
            announce(verdicts)
            registerUndo(of: verdicts, as: chosen.count == 1 ? "Keep Only This" : "Keep Only These")
        }
        if movingOn { moveOn(past: frames.map(\.id)) }
        return true
    }

    /// ⇧B: picks out every frame of the bursts of what's picked out, or of the cursor's shot, to
    /// be rejected or viewed together. Not in full screen, which steps through what it opened with.
    @discardableResult
    func highlightBurst() -> Bool {
        guard viewedID == nil else { return false }
        return highlightBurst(of: targets.map(\.id))
    }

    @discardableResult
    func highlightBurst(of ids: [MediaItem.ID]) -> Bool {
        // A stacked burst is picked out as its tile, which stands for every frame.
        let tiles = Set(displayOrder.map(\.id))
        let frames = burstFrames(of: ids).map(\.id).filter(tiles.contains)
        guard !frames.isEmpty else { return false }
        #if os(iOS)
        // Picking out shots on the iPad happens in Select mode.
        isPicking = true
        #endif
        highlighted.formUnion(frames)
        if focusedID.map({ !highlighted.contains($0) }) ?? true { focusedID = frames[0] }
        anchorID = frames[0]
        return true
    }

    // MARK: Stacks

    /// Whether bursts are stacked in the grid, each one tile.
    var stackingBursts: Bool { showingBursts && stacksBursts }

    /// A burst stacked in the grid, as its tile shows it.
    struct Stack: Equatable {
        /// The burst's first frame.
        let id: MediaItem.ID
        /// Those the tab shows, in the grid's order.
        let frames: [MediaItem]
        /// The frame on top: its first keeper, or its first frame if it has none.
        let cover: MediaItem
        let kept: Int
    }

    /// The stacked burst a tile stands for, if it stands for one.
    func stack(of id: MediaItem.ID?) -> Stack? {
        _ = ordered
        guard let id, let frames = stackCache?.frames[id], let burst = burstIndex.place(of: id)?.id else { return nil }
        let kept = frames.filter { bucket(of: $0) == .selected }
        return Stack(id: burst, frames: frames, cover: kept.first ?? frames[0], kept: kept.count)
    }

    /// Where a tile's shots go: a stack's frames all rejected, or kept, to Photos as well if every
    /// keeper goes there.
    func tileRoute(of item: MediaItem) -> Route? {
        guard let stack = stack(of: item.id) else { return route(of: item) }
        let kept = stack.frames.filter { bucket(of: $0) == .selected }
        if kept.isEmpty { return stack.frames.contains { route(of: $0) != nil } ? .nowhere : nil }
        return kept.allSatisfy(isForPhotos) ? .destinationAndPhotos : .destination
    }

    /// The frames that acting on `ids` changes, as a stack stands for its burst outside the burst
    /// view: every one of them when rejecting, and when keeping, its keepers, or failing those
    /// the ones it had before it was rejected whole, or failing those every one.
    private func frames(of ids: [MediaItem.ID], keeping: Bool) -> [MediaItem.ID] {
        var seen: Set<MediaItem.ID> = []
        return ids.flatMap { id -> [MediaItem.ID] in
            guard openBurst == nil, let stack = stack(of: id) else { return [id] }
            let all = stack.frames.map(\.id)
            guard keeping else { return all }
            let kept = stack.frames.filter { bucket(of: $0) == .selected }.map(\.id)
            if !kept.isEmpty { return kept }
            let before = stackKeepers[stack.id].map { keepers in all.filter(keepers.contains) } ?? []
            return before.isEmpty ? all : before
        }
        .filter { seen.insert($0).inserted }
    }

    /// Remembers which frames the stacks among `ids` keep, before they're rejected whole.
    private func rememberKeepers(of ids: [MediaItem.ID]) {
        guard openBurst == nil else { return }
        for id in ids {
            guard let stack = stack(of: id), stack.kept > 0 else { continue }
            let kept = stack.frames.filter { bucket(of: $0) == .selected }.map(\.id)
            stackKeepers[stack.id] = kept.count < stack.frames.count ? Set(kept) : nil
        }
    }

    /// The tiles `ids` are shown in: a stacked frame's stack, or the shot's own.
    private func tiles(of ids: some Sequence<MediaItem.ID>) -> Set<MediaItem.ID> {
        _ = ordered
        var tileOf: [MediaItem.ID: MediaItem.ID] = [:]
        for (tile, frames) in stackCache?.frames ?? [:] { for frame in frames { tileOf[frame.id] = tile } }
        return Set(ids.map { tileOf[$0] ?? $0 })
    }

    // MARK: Burst view

    /// Goes into a stack from full screen, or from the grid by way of full screen, to step
    /// through its frames, which X, P and swipes then act on one at a time. A burst that was
    /// settled before opens on its first keeper.
    func openBurstView(_ tile: MediaItem.ID) {
        guard past == nil, openBurst == nil, let stack = stack(of: tile) else { return }
        if fullScreenID == nil {
            highlightOnly(tile)
            present(displayOrder.map(\.id), at: tile)
        }
        let start = stack.frames.first { bucket(of: $0) == .selected }?.id ?? stack.frames[0].id
        openBurst = stack.id
        burstReturn = (fullScreenOrder, tile, stepDirection)
        fullScreenOrder = stack.frames.map(\.id)
        // Its frames are stepped through from the first.
        stepDirection = 1
        showInFullScreen(start, animated: false)
    }

    /// The frames of the burst open in the burst view.
    var burstViewFrames: [MediaItem] { openBurst == nil ? [] : fullScreenShots }

    /// Z: zooms the burst view in on the middle of the frame, or back out.
    func toggleBurstZoom() -> Bool {
        guard openBurst != nil else { return false }
        burstZoomToggles += 1
        return true
    }

    /// Back out to the stack in full screen.
    func closeBurstView() {
        leaveBurstView(step: nil)
    }

    /// Back to full screen at the stack, then on `step` from it, if there's a shot that way.
    private func leaveBurstView(step: Int?) {
        guard let burst = openBurst, let back = burstReturn else { return }
        openBurst = nil
        burstReturn = nil
        // Keepers chosen inside replace any the stack had before it was rejected whole.
        if stack(of: back.tile).map({ $0.kept > 0 }) ?? false { stackKeepers[burst] = nil }
        fullScreenOrder = back.order
        showInFullScreen(back.tile, animated: false)
        stepDirection = back.direction
        if let step { stepFullScreen(step, animated: true) }
    }

    /// To the first shot beyond `frames` the way the user was going, in full screen or the grid.
    private func moveOn(past frames: [MediaItem.ID]) {
        let order = viewedID == nil ? displayOrder.map(\.id) : fullScreenOrder
        let indices = frames.compactMap(order.firstIndex(of:))
        guard let first = indices.min(), let last = indices.max() else { return }
        let next = onwardStep(from: order[first], in: order) < 0 ? first - 1 : last + 1
        guard order.indices.contains(next) else { return }
        if viewedID != nil {
            showInFullScreen(order[next])
        } else {
            moveCursor(to: order[next])
        }
    }

    private func setVerdicts(_ verdicts: [MediaItem.ID: Bool]) {
        let rejecting = verdicts.filter(\.value).keys.compactMap(item)
        let keeping = verdicts.filter { !$0.value }.keys.compactMap(item)
        if !rejecting.isEmpty { rejects.set(rejecting, rejected: true) }
        if !keeping.isEmpty { rejects.set(keeping, rejected: false) }
    }

    /// e.g. "DSCF0412 kept, 7 shots rejected".
    private func announce(_ verdicts: [MediaItem.ID: Bool]) {
        func what(_ ids: [MediaItem.ID]) -> String {
            ids.count == 1 ? item(ids[0])?.stem ?? "1 shot" : "\(ids.count) shots"
        }
        let kept = verdicts.filter { !$0.value }.keys.sorted()
        let rejected = verdicts.filter(\.value).keys.sorted()
        let parts = [kept.isEmpty ? nil : "\(what(kept)) kept", rejected.isEmpty ? nil : "\(what(rejected)) rejected"]
        Announcer.say(parts.compactMap(\.self).joined(separator: ", "), .important)
        sortingChanges += 1
    }

    /// Undoing puts every shot back as it was, picked out and scrolled to as `restore` does.
    private func registerUndo(of verdicts: [MediaItem.ID: Bool], as name: String) {
        let before = verdicts.mapValues { !$0 }
        undoHistory.register(name) { [weak self] in
            guard let self else { return }
            setVerdicts(before)
            if viewedID == nil {
                highlighted = Set(displayOrder.map(\.id)).intersection(tiles(of: before.keys))
                focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
                anchorID = focusedID
                scrollRequest += 1
            }
            announce(before)
            registerUndo(of: before, as: name)
        }
        refreshUndoState()
    }

    // MARK: Routes

    /// Where a shot goes when it's imported, as its tile and full screen show it. Photos is only
    /// ever as well as the destination, never instead of it.
    enum Route: Hashable {
        /// Nowhere: it's a reject.
        case nowhere
        case destination
        case destinationAndPhotos
    }

    /// Whether shots can go to Photos as well as to the destination.
    var offersPhotos: Bool { past == nil && PhotosOption.shots(to: destination) != nil }

    /// Whether `item` is to be added to Photos once it's imported: a keeper the user sent there, or
    /// didn't take off when every keeper goes.
    func isForPhotos(_ item: MediaItem) -> Bool { forPhotos(item) }

    /// `isForPhotos` for many shots, with Settings read once for them all.
    private var forPhotos: (MediaItem) -> Bool {
        guard past == nil, let shots = PhotosOption.shots(to: destination) else { return { _ in false } }
        return { self.bucket(of: $0) == .selected && self.photos.decision(for: $0) ?? (shots == .every) }
    }

    /// Nil for a shot whose route can't change: one already at the destination, or in a past import.
    func route(of item: MediaItem) -> Route? {
        guard past == nil else { return nil }
        switch bucket(of: item) {
        case .onNAS: return nil
        case .rejected: return .nowhere
        case .selected: return isForPhotos(item) ? .destinationAndPhotos : .destination
        }
    }

    /// Sends shots to one place, as one step to undo. A reject keeps whether it was going to Photos,
    /// so keeping it again puts it back as it was.
    func send(_ ids: [MediaItem.ID], to route: Route) {
        guard past == nil else { return }
        if route == .nowhere { rememberKeepers(of: ids) }
        send(frames: frames(of: ids, keeping: route != .nowhere), to: route)
    }

    /// As `send`, for frames rather than tiles.
    private func send(frames ids: [MediaItem.ID], to route: Route) {
        let shots = ids.compactMap(item).filter { self.route(of: $0).map { $0 != route } ?? false }
        guard !shots.isEmpty else { return }
        let wasRejected = shots.contains { bucket(of: $0) == .rejected }
        let name = switch route {
        case .nowhere: "Reject"
        case .destination: wasRejected ? "Keep" : "Don't Add to Photos"
        case .destinationAndPhotos: "Add to Photos"
        }
        apply(Dictionary(uniqueKeysWithValues: shots.map { ($0.id, route) }), as: name)
        announce(shots, sentTo: route)
    }

    /// Sends each shot where `routes` says, as one step to undo.
    private func apply(_ routes: [MediaItem.ID: Route], as name: String) {
        let shots = routes.keys.compactMap(item).filter { shot in route(of: shot).map { $0 != routes[shot.id] } ?? false }
        guard !shots.isEmpty else { return }
        let before = Dictionary(uniqueKeysWithValues: shots.map { ($0.id, RouteState(rejected: bucket(of: $0) == .rejected, photos: photos.decision(for: $0))) })
        for (route, shots) in Dictionary(grouping: shots, by: { routes[$0.id] ?? .nowhere }) {
            switch route {
            case .nowhere:
                rejects.set(shots, rejected: true)
            case .destination:
                rejects.set(shots, rejected: false)
                if offersPhotos { photos.set(shots, to: false) }
            case .destinationAndPhotos:
                rejects.set(shots, rejected: false)
                photos.set(shots, to: true)
            }
        }
        registerUndo(of: before, as: name)
    }

    /// Whether a shot was rejected and what the user said about Photos, to put back.
    private struct RouteState {
        let rejected: Bool
        let photos: Bool?
    }

    private func registerUndo(of before: [MediaItem.ID: RouteState], as name: String) {
        undoHistory.register(name) { [weak self] in
            guard let self else { return }
            let shots = before.keys.compactMap(item)
            let after = Dictionary(uniqueKeysWithValues: shots.map { ($0.id, RouteState(rejected: bucket(of: $0) == .rejected, photos: photos.decision(for: $0))) })
            let rejecting = shots.filter { before[$0.id]?.rejected == true }
            let keeping = shots.filter { before[$0.id]?.rejected == false }
            if !rejecting.isEmpty { rejects.set(rejecting, rejected: true) }
            if !keeping.isEmpty { rejects.set(keeping, rejected: false) }
            photos.restore(Dictionary(uniqueKeysWithValues: shots.map { ($0.memoryKey, before[$0.id]?.photos) }))
            sortingChanges += 1
            Announcer.say("\(name) undone", .important)
            registerUndo(of: after, as: name)
        }
        refreshUndoState()
    }

    private func announce(_ shots: [MediaItem], sentTo route: Route) {
        let what = shots.count == 1 ? shots[0].stem : "\(shots.count) shots"
        let place = switch route {
        case .nowhere: "rejected"
        case .destination: "going to \(destination.phrase)"
        case .destinationAndPhotos: "going to \(destination.phrase) and Photos"
        }
        Announcer.say("\(what) \(place)", .important)
        sortingChanges += 1
    }

    /// Photos's button: sends the shots to Photos as well, rejects included, or takes them
    /// off it if they all go already.
    func togglePhotos(_ ids: [MediaItem.ID]) {
        guard offersPhotos else { return }
        let shots = frames(of: ids, keeping: true).compactMap(item).filter { route(of: $0) != nil }
        guard !shots.isEmpty else { return }
        send(frames: shots.map(\.id), to: shots.allSatisfy { route(of: $0) == .destinationAndPhotos } ? .destination : .destinationAndPhotos)
    }

    /// P: as the Photos button, for what X acts on. In full screen, adding a shot to Photos decides
    /// it, so auto-advance moves on; taking it off doesn't.
    func togglePhotos() {
        let ids = targets.map(\.id)
        let adding = offersPhotos && !ids.compactMap(item).allSatisfy { route(of: $0) == .destinationAndPhotos || route(of: $0) == nil }
        togglePhotos(ids)
        if adding { advanceAfterDeciding() }
    }

    static let autoAdvanceKey = "autoAdvances"
    /// Whether deciding on a shot in full screen moves on to the next, as Lightroom's Auto Advance.
    /// On to start with, since culling quickly is the point; off to look at each shot for longer.
    private(set) var autoAdvances = Sandbox.defaults.object(forKey: CardSession.autoAdvanceKey) as? Bool ?? true

    func setAutoAdvances(_ on: Bool, saving: Bool = true) {
        autoAdvances = on
        if saving { Sandbox.defaults.set(on, forKey: Self.autoAdvanceKey) }
        Announcer.say(on ? "Auto-advance on" : "Auto-advance off", .important)
    }

    /// Full screen's Keep: keeps the shot on screen again as it was, if it's a reject.
    func keepInFullScreen() {
        guard past == nil, let shot = item(viewedID) else { return }
        if !wouldReject([shot]) { toggleRejected([shot.id]) }
        advanceAfterDeciding()
    }

    /// Full screen's Reject: rejects the shot on screen, never keeps it.
    func rejectInFullScreen() {
        guard past == nil, let shot = item(viewedID) else { return }
        if wouldReject([shot]) { toggleRejected([shot.id]) }
        advanceAfterDeciding()
    }

    /// Moves on from the shot just decided in full screen, if auto-advance is on.
    private func advanceAfterDeciding() {
        guard viewedID != nil, autoAdvances else { return }
        stepFullScreen(onwardStep(from: fullScreenID, in: fullScreenOrder), animated: true)
    }

    /// Which way culling moves on from `id`: the way the user was going, except from the first
    /// shot, where going back has nowhere to go and they've most likely turned to work forward.
    /// The last shot stays put going forward, as the end of the card.
    private func onwardStep(from id: MediaItem.ID?, in order: [MediaItem.ID]) -> Int {
        if stepDirection < 0, order.count > 1, id != nil, order.first == id { stepDirection = 1 }
        return stepDirection
    }

    // MARK: Undo

    private let undoHistory = UndoHistory()

    var canUndo: Bool { undoHistory.canUndo }
    var canRedo: Bool { undoHistory.canRedo }
    var undoTitle: String { undoHistory.undoTitle }
    var redoTitle: String { undoHistory.redoTitle }

    private func refreshUndoState() {
        undoHistory.refresh(enabled: !isScanning)
    }

    func undo() {
        guard canUndo else { return }
        undoHistory.undo()
        refreshUndoState()
    }

    func redo() {
        guard canRedo else { return }
        undoHistory.redo()
        refreshUndoState()
    }

    /// A card is known by its volume, which keeps its identity when renamed; a folder opened
    /// from elsewhere, by its path.
    static func cardKey(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey])
        if let volume = values?.volume, volume.standardizedFileURL == url.standardizedFileURL,
           let uuid = values?.volumeUUIDString {
            return uuid
        }
        return url.standardizedFileURL.path(percentEncoded: false)
    }

    private func registerUndo(_ ids: [MediaItem.ID], from source: Bucket, to destination: Bucket) {
        undoHistory.register(destination == .rejected ? "Reject" : "Keep") { [weak self] in
            self?.restore(ids, to: source, from: destination)
        }
        refreshUndoState()
    }

    /// Undoes or redoes a reject. Unlike X, it picks the shots out and scrolls to them if they're
    /// out of sight, so the user can see what changed back.
    private func restore(_ ids: [MediaItem.ID], to bucket: Bucket, from other: Bucket) {
        let items = ids.compactMap(item)
        rejects.set(items, rejected: bucket == .rejected)
        if viewedID == nil {
            highlighted = Set(displayOrder.map(\.id)).intersection(tiles(of: ids))
            focusedID = displayOrder.first { highlighted.contains($0.id) }?.id
            anchorID = focusedID
            scrollRequest += 1
        }
        announceMove(of: items, to: bucket)
        // Registered while undoing, this becomes the redo, which sends the shots back to `other`.
        registerUndo(ids, from: other, to: bucket)
    }

    // MARK: Keyboard navigation

    enum Direction { case left, right, up, down }

    /// `animated` is false for key repeats, so holding an arrow flies through shots instead of
    /// starting a slide that never gets to finish. `extend` (⇧) grows the highlighted range.
    func moveFocus(_ direction: Direction, animated: Bool = true, extend: Bool = false) {
        if viewedID != nil {
            stepFullScreen(direction == .left || direction == .up ? -1 : 1, animated: animated)
            return
        }
        let shots = displayOrder
        guard !shots.isEmpty else { return }
        guard let index = shots.firstIndex(where: { $0.id == focusedID }) else {
            highlightOnly(shots[0].id)
            return
        }
        let start = focusedID
        stepDirection = direction == .left || direction == .up ? -1 : 1
        switch direction {
        case .left:
            if index > 0 { focusedID = shots[index - 1].id }
        case .right:
            if index < shots.count - 1 { focusedID = shots[index + 1].id }
        case .up, .down:
            focusedID = verticalNeighbor(going: direction == .down ? 1 : -1)?.id ?? focusedID
        }
        guard let focusedID else { return }
        if extend {
            anchorID = anchorID ?? start
            highlighted = range(from: anchorID ?? focusedID, to: focusedID)
        } else {
            highlightOnly(focusedID)
        }
    }

    /// The shot in the row above or below whose centre is closest to the focused shot's.
    private func verticalNeighbor(going step: Int) -> MediaItem? {
        let rows = rows
        guard let focusedID, let (row, _) = rows.position(of: focusedID), let x = rows.frame(of: focusedID)?.midX else { return nil }
        return rows.nearest(toX: x, inRow: row + step)
    }

    /// The big image switches instantly; only the filmstrip animates (see `lastStepAnimated`).
    private func stepFullScreen(_ step: Int, animated: Bool) {
        guard let index = fullScreenOrder.firstIndex(of: fullScreenID ?? "") else { return }
        guard fullScreenOrder.indices.contains(index + step) else {
            // Past either end of a burst, on to the shots around its stack.
            if openBurst != nil { leaveBurstView(step: step) }
            return
        }
        stepDirection = step
        showInFullScreen(fullScreenOrder[index + step], animated: animated)
    }

    /// Jumps full screen to a shot, e.g. one clicked in the filmstrip.
    func showInFullScreen(_ id: MediaItem.ID, animated: Bool = true) {
        // Not while closing: the filmstrip can still land a tap or a scroll then.
        guard viewedID != nil, fullScreenOrder.contains(id) else { return }
        lastStepAnimated = animated
        fullScreenID = id
        focusedID = id
        // Browsing a picked-out set keeps it intact; otherwise the grid follows along.
        if highlighted.count <= 1 { highlighted = [id] }
        prefetchNeighbors()
    }

    /// The shots full screen steps through, in order, for the filmstrip.
    var fullScreenShots: [MediaItem] { fullScreenOrder.compactMap(item) }

    /// The grid builds rows lazily, so a shot far off screen has no view to scroll to yet; its
    /// row always does.
    func rowKey(for id: MediaItem.ID?) -> String? {
        rows.position(of: id).map { Self.rowKey($0.row) }
    }

    static func rowKey(_ row: Int) -> String { "row#\(row)" }

    /// Opening puts the full-screen image over its tile first and grows it on the next frame;
    /// closing shrinks it back before removing it, so the photo appears to lift off the grid.
    ///
    /// With several shots picked out, full screen opens on the first and steps through only
    /// those, as Quick Look does in Finder. On close, the grid scrolls to the last shot viewed
    /// before it shrinks back into its tile.
    func toggleFullScreen() {
        if fullScreenID == nil {
            let order = displayOrder.map(\.id)
            let picked = order.filter(highlighted.contains)
            if picked.count > 1 {
                present(picked, at: picked[0])
            } else if let focusedID {
                present(order, at: focusedID)
            }
        } else if openBurst != nil, !fullScreenIsClosing {
            closeBurstView()
        } else if fullScreenPresented, !fullScreenIsClosing {
            fullScreenIsClosing = true
            lookAhead?.cancel()
            let last = focusedID
            keepToWhatIsShown()
            fullScreenClosesInPlace = focusedID != last
            if !fullScreenClosesInPlace, highlighted.count <= 1, let focusedID {
                highlightOnly(focusedID)
            }
            // Where the grid scrolls to the tile, even one only under a bar, the image waits to
            // shrink into it until it's where it will stay.
            let onScreen = focusedID.flatMap { layout.tiles[$0] }.map { layout.isClear($0, margin: 10) } ?? false
            scrollRequest += 1
            let close = { [self] in
                withAnimation(Self.closing) {
                    fullScreenPresented = false
                }
                // Timed rather than in the animation's completion, which on the iPhone's square
                // grid didn't arrive until the window closed. Whatever changed meanwhile, unless
                // full screen opened again: left in place, unseen, it took every touch.
                Task { [self] in
                    try? await Task.sleep(for: Self.closingTime)
                    if fullScreenIsClosing, !fullScreenPresented {
                        withAnimation(.easeOut(duration: 0.2)) { fullScreenID = nil }
                    }
                }
            }
            if onScreen {
                close()
            } else {
                // Let the scroll land so the shot has a tile on screen to shrink into. It isn't
                // animated, so that's usually the next frame or two; the photo hangs till then.
                let shot = focusedID
                Task {
                    for _ in 0..<8 {
                        try? await Task.sleep(for: .milliseconds(8))
                        if let tile = shot.flatMap({ layout.tiles[$0] }), layout.isClear(tile, margin: 0) { break }
                    }
                    close()
                }
            }
        }
    }

    /// Opens full screen stepping through `order`, on `start`.
    private func present(_ order: [MediaItem.ID], at start: MediaItem.ID) {
        fullScreenOrder = order
        focusedID = start
        fullScreenID = start
        fullScreenIsClosing = false
        prefetchNeighbors()
        Task {
            try? await Task.sleep(for: .milliseconds(16))
            guard fullScreenID != nil else { return }
            withAnimation(.snappy(duration: 0.32)) { fullScreenPresented = true }
        }
    }

    /// What the user was in the middle of goes with the shots it was about, as when the card is
    /// pulled: full screen, Select mode, and a drag-select or sweep, whose gesture may never end.
    private func endInteraction() {
        lookAhead?.cancel()
        fullScreenID = nil
        fullScreenPresented = false
        fullScreenClosesInPlace = false
        openBurst = nil
        burstReturn = nil
        isPicking = false
        marquee = nil
        marqueeBase = []
        endSweep()
    }

    /// Full-size images for the shots the user is likely to step to next: up to 8 ahead and 3
    /// behind in the direction they're moving, nearest first. Restarted on every step so the
    /// loader always works on what's closest.
    func prefetchNeighbors() {
        guard let id = fullScreenID else { return }
        lookAhead?.cancel()
        // Decoding the neighbours' HEIF photos shares the hardware HEVC decoder with the clip, so
        // they wait for its first frame (see `clipReady`).
        guard item(id)?.kind != .video || readyClip == id else { return }
        let flat = fullScreenOrder.compactMap(item)
        guard let index = flat.firstIndex(where: { $0.id == fullScreenID }) else { return }
        let ahead = (1...8).map { index + $0 * stepDirection }
        let behind = (1...3).map { index - $0 * stepDirection }
        var order: [Int] = []
        for i in 0..<8 {
            order.append(ahead[i])
            if i % 2 == 1, i / 2 < behind.count { order.append(behind[i / 2]) }
        }
        // The player draws clips at full size itself.
        let neighbors = order.filter(flat.indices.contains).map { flat[$0] }.filter { $0.kind == .photo }
        lookAhead = Task { await Thumbnails.shared.prefetch(neighbors, maxPixelSize: Thumbnails.fullSize) }
    }

    /// Plays or pauses the clip open in full screen; false if no clip is.
    func togglePlayback() -> Bool {
        guard item(fullScreenID)?.kind == .video else { return false }
        playbackToggles += 1
        return true
    }

    /// The full-screen clip has its first frame on screen.
    func clipReady(_ id: MediaItem.ID) {
        readyClip = id
        if id == fullScreenID { prefetchNeighbors() }
    }
}
