// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import OSLog
import SwiftUI
#if os(iOS)
import TipKit
#endif

/// The open tab's shots in one grid, which culling never reorders: a reject is marked where it is.
struct CardGridView: View {
    let session: CardSession

    fileprivate static let rejectedHint = "Kept \(RejectedBin.keepDays) days in the \(Device.name)'s Rejected bin"
    /// How far the grid's rows sit from its sides and bottom.
    nonisolated static let inset: CGFloat = Device.isPhone ? 0 : 26
    /// How far the line above the grid sits from the sides, where the grid itself runs to them.
    fileprivate static let captionInset: CGFloat = Device.isPhone ? 16 : 0

    @State private var position = ScrollPosition()
    /// Whether the line above the grid is scrolled out of sight.
    @State private var isCaptionHidden = false
    @State private var catchUp = GridCatchUp()

    fileprivate static let log = Logger(category: "grid")

    /// Dragging across the background draws a rectangle that picks out every shot it touches;
    /// ⇧ or ⌘ adds to what is already picked out. Drags that start on a tile are left alone.
    #if os(macOS)
    private var marqueeDrag: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(LayoutTracker.space))
            .onChanged { drag in
                if session.marquee == nil {
                    if let id = session.tile(at: drag.startLocation) {
                        Self.log.debug("Drag-select not started: began on \(id, privacy: .public)")
                        return
                    }
                    let flags = NSEvent.modifierFlags
                    session.beginMarquee(additive: flags.contains(.shift) || flags.contains(.command))
                }
                session.updateMarquee(CGRect(
                    x: min(drag.startLocation.x, drag.location.x),
                    y: min(drag.startLocation.y, drag.location.y),
                    width: abs(drag.location.x - drag.startLocation.x),
                    height: abs(drag.location.y - drag.startLocation.y)
                ))
            }
            .onEnded { _ in session.endMarquee() }
    }
    #endif

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width - 2 * Self.inset
            ScrollViewReader { proxy in
                ScrollView {
                    GridContent(session: session, isCaptionHidden: isCaptionHidden)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { session.layout.scroll = $1 }
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 30 } action: { isCaptionHidden = $1 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LayoutTracker.space)) } action: { session.layout.viewport = $0 }
                #if os(macOS)
                .contentShape(Rectangle())
                // Around the scroll view, so they also start below the last row.
                .gesture(marqueeDrag)
                .onTapGesture { session.clearHighlight() }
                #endif
                .overlay(alignment: .top) {
                    // Scrolled down, it floats over the grid so it isn't missed.
                    if session.changedInTab > 0, isCaptionHidden {
                        RefreshTab(session: session)
                            .padding(.leading, 14)
                            .padding(.trailing, 6)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                            .padding(.top, 10)
                    }
                }
                .background {
                    FocusChange(session: session) {
                        // A sweep scrolls the grid itself, near the edges; following the cursor would
                        // run away from the finger.
                        guard let id = session.focusedID, session.marquee == nil, !session.isSweeping else { return }
                        catchUp.task?.cancel()
                        if session.viewedID != nil {
                            // Under full screen, only once the user stops stepping through it: the
                            // rows scrolling in took long enough to hold up a step.
                            catchUp.task = Task {
                                try? await Task.sleep(for: .milliseconds(400))
                                guard !Task.isCancelled, session.viewedID != nil, session.focusedID == id else { return }
                                scrollIntoView(id, proxy)
                            }
                            return
                        }
                        // Instant, as in Finder: an animated scroll per key press piles up while an
                        // arrow is held, and rows built mid-animation briefly flash stale layouts.
                        scrollIntoView(id, proxy)
                    }
                    ScrollRequest(session: session) {
                        catchUp.task?.cancel()
                        // Only as far as needed, so a closing shot heads back to where it sat.
                        guard let id = session.focusedID else {
                            position.scrollTo(edge: .top)
                            return
                        }
                        scrollIntoView(id, proxy)
                    }
                }
            }
            // An empty grid would only flash before the card's shots arrive.
            .opacity(session.loading == nil ? 1 : 0)
            .onAppear {
                session.gridWidth = width
            }
            .onChange(of: width) { _, width in session.gridWidth = width }
        }
        .overlay {
            if let loading = session.loading {
                ProgressView(loadingMessage(loading))
            }
        }
    }
}

/// What the grid scrolls: the line above it, the tip and the tiles. A view of its own, so the grid
/// redrawing as it scrolls leaves it be: laying out a large card's lazy stack of rows again took the
/// main thread for 20 to 40 ms.
private struct GridContent: View {
    let session: CardSession
    let isCaptionHidden: Bool

    #if os(iOS)
    /// An iPhone on its side, where the tip would leave no room for the shots.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    /// The iPhone leaves out what the title above already says, keeping the line only for a past
    /// import's note or a tab to refresh.
    private var showsCaption: Bool {
        !Device.isPhone || session.past != nil || session.changedInTab > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsCaption {
                HStack(alignment: .firstTextBaseline) {
                    if !Device.isPhone || session.past != nil {
                        Text(session.hint(of: session.tab))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 12)
                    if session.changedInTab > 0, !isCaptionHidden { RefreshTab(session: session) }
                }
                // As tall as with the button, so it coming and going moves no row.
                .frame(minHeight: 32)
                .padding(.horizontal, CardGridView.captionInset)
            }
            #if os(iOS)
            if session.past == nil, session.tab != .onNAS, !session.isPicking, !session.displayOrder.isEmpty, verticalSizeClass != .compact {
                TipView(GridTip(offersPhotos: session.offersPhotos))
                    .tipBackground(Color.surface)
                    .padding(.horizontal, CardGridView.captionInset)
            }
            #endif
            GridRows(session: session)
        }
        .padding(.horizontal, CardGridView.inset)
        .padding(.top, 12)
        // The iPhone's grid runs to the sides, but not right up to the bars below it.
        .padding(.bottom, Device.isPhone ? 12 : CardGridView.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        #if os(iOS)
        .gesture(SelectSweep(session: session, isEnabled: session.isPicking && session.past == nil && session.tab != .onNAS))
        .gesture(PointerMarquee(session: session))
        .onTapGesture { if !session.isPicking { session.clearHighlight() } }
        #endif
        .coordinateSpace(.named(LayoutTracker.content))
    }
}

/// Calls `action` when the grid is asked to scroll to the cursor. Its own view for the same reason
/// as `FocusChange`.
private struct ScrollRequest: View {
    let session: CardSession
    let action: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: session.scrollRequest) { action() }
            .accessibilityHidden(true)
    }
}

/// Where the grid is, and which time on screen that was measured in.
nonisolated private struct Placed: Equatable {
    let frame: CGRect
    let appearance: Int
}

/// The grid's tiles.
private struct GridRows: View {
    let session: CardSession

    /// Read for the tiles through the session; here so changing it in Settings redraws them.
    @AppStorage(PhotosOption.key) private var addsToPhotos = false

    @State private var appearances = 0
    @AccessibilityFocusState private var spokenShot: MediaItem.ID?
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    var body: some View {
        Group {
            if session.displayOrder.isEmpty {
                Text(session.emptyHint)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .padding(.horizontal, 12)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5])).foregroundStyle(.quaternary))
                    .padding(.horizontal, CardGridView.captionInset)
            } else {
                let offersPhotos = session.offersPhotos
                let forPhotos = session.forPhotos
                let isPicking = session.isPicking
                RowsView(rows: session.rows, spacing: CardSession.spacing) { item in
                    let isHighlighted = session.highlightedTiles.isOn(item.id)
                    let bucket = session.bucket(of: item)
                    let stack = session.stack(of: item.id)
                    TileView(item: stack?.cover ?? item, bucket: stack.map { $0.kept == 0 ? .rejected : .selected } ?? bucket, isFocused: isHighlighted,
                             alreadyOnNAS: bucket == .onNAS || stack != nil ? [] : session.filesOnNAS(item), note: session.past?.notes[item.id], isPast: session.past != nil,
                             route: session.tileRoute(of: item, forPhotos: forPhotos), offersPhotos: offersPhotos, act: { session.act($0, on: item.id) },
                             burst: stack == nil ? session.burstBand(of: item.id) : nil, isPicking: isPicking,
                             stack: stack)
                        .equatable()
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LayoutTracker.space)) } action: { session.layout.tiles[item.id] = $0 }
                        .id(item.id)
                        .modifier(HiddenUnderFullScreen(hidden: session.hiddenTiles, id: item.id))
                        .modifier(TilePress(item: item, bucket: bucket, session: session))
                        .modifier(ShotActions(item: item, bucket: bucket, session: session, isHighlighted: isHighlighted))
                        .modifier(SpokenShotFocus(spokenShot: $spokenShot, id: item.id, isVoiceOverOn: isVoiceOverOn))
                }
                // With how often the grid has come on screen, so they're told again when it comes
                // back where it was, as from another of the iPhone's tabs, having been cleared.
                .onGeometryChange(for: Placed.self) { Placed(frame: $0.frame(in: .named(LayoutTracker.space)), appearance: appearances) } action: { session.layout.grid = $0.frame }
                .onGeometryChange(for: Placed.self) { Placed(frame: $0.frame(in: .named(LayoutTracker.content)), appearance: appearances) } action: { session.layout.gridInContent = $0.frame }
                .onAppear { appearances += 1 }
                .onDisappear {
                    session.layout.grid = nil
                    session.layout.gridInContent = nil
                }
            }
        }
        // VoiceOver goes along with the cursor: to the next shot once one is culled, with the
        // arrow keys, and to the shot last viewed when full screen closes.
        .background {
            SortingChange(session: session) { speakFocusedShot() }
            FocusChange(session: session) { speakFocusedShot() }
            FullScreenChange(session: session) { if $0 == nil { speakFocusedShot() } }
        }
    }

    private func speakFocusedShot() {
        guard isVoiceOverOn, session.fullScreenID == nil, session.marquee == nil else { return }
        Task {
            // The shot may be in a row that's only now being scrolled to.
            try? await Task.sleep(for: .milliseconds(100))
            guard session.fullScreenID == nil else { return }
            spokenShot = session.focusedID
        }
    }
}

/// Lets VoiceOver be moved to the tile, only while it runs: each tile's focus binding is a
/// preference the grid gathers again whenever a row is built.
private struct SpokenShotFocus: ViewModifier {
    let spokenShot: AccessibilityFocusState<MediaItem.ID?>.Binding
    let id: MediaItem.ID
    let isVoiceOverOn: Bool

    func body(content: Content) -> some View {
        if isVoiceOverOn {
            content.accessibilityFocused(spokenShot, equals: id)
        } else {
            content
        }
    }
}

/// Calls `action` when shots are rejected or selected. Its own view for the same reason as
/// `FocusChange`.
private struct SortingChange: View {
    let session: CardSession
    let action: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: session.sortingChanges) { action() }
            .accessibilityHidden(true)
    }
}

/// Says how many shots the Keepers or Rejects tab would show differently, as one culled there
/// stays until the tab is shown again.
private struct RefreshTab: View {
    let session: CardSession

    var body: some View {
        let changed = session.changedInTab
        HStack(spacing: 8) {
            Text("\(changed) changed")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Button("Refresh", systemImage: "arrow.clockwise") { session.refreshTab() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Shows the tab's shots as they stand now")
                .accessibilityLabel("Refresh, \(changed) changed")
        }
        .font(.callout)
    }
}

extension CardSession {
    /// A past import holds what it imported and what it rejected.
    func title(of bucket: Bucket) -> String {
        switch bucket {
        case .selected: past == nil ? "Keepers" : "Imported"
        case .rejected: "Rejects"
        case .onNAS: "Already \(destination.locatedShort)"
        }
    }

    /// Named for where its shots go: e.g. "All", "NAS", "Photos", "Rejects".
    func title(of tab: Tab) -> String {
        switch tab {
        case .all: "All"
        case .selected: past == nil ? destination.displayName : "Imported"
        case .photos: "Photos"
        case .rejected, .onNAS: tab.bucket.map(title(of:)) ?? ""
        }
    }

    /// What VoiceOver says for a tab, e.g. "Going to the NAS".
    func spokenTitle(of tab: Tab) -> String {
        switch tab {
        case .selected where past == nil: "Going to \(destination.phrase)"
        case .photos: "Going to Photos as well"
        default: title(of: tab)
        }
    }

    /// Where keepers go, e.g. "the Camera folder on the NAS".
    private var keepersPlace: String {
        let destination = library.destination
        #if TEST_MODE
        if Sandbox.isTestMode { return destination.testPlace }
        #endif
        return destination.importFolder.isEmpty ? destination.phrase : "the \(destination.importFolder) folder \(destination.located)"
    }

    /// e.g. "212 going to the Camera folder on the NAS · 3 also to Photos".
    private var routeHint: String {
        let keepers = allShots(in: .selected).count
        var parts = ["\(keepers) going to \(keepersPlace)"]
        if offersPhotos {
            let photos = count(of: .photos)
            #if os(iOS)
            let verb = "Tap"
            #else
            let verb = "Click"
            #endif
            parts.append(photos > 0 || keepers == 0 ? "\(photos) also to Photos" : "\(verb) a shot's Photos button to add it there too")
        }
        return parts.joined(separator: " · ")
    }

    /// What the tab's shots are, or where they go, above them.
    func hint(of tab: Tab) -> String {
        guard let past else {
            switch tab {
            case .all, .selected: return routeHint
            case .photos: return "Added to Photos once \(count(of: .photos) == 1 ? "it's" : "they're") \(destination.located)\(PhotosOption.includesRaw() ? ", with RAW files" : "")"
            case .rejected: return CardGridView.rejectedHint
            case .onNAS: return nasSummary
            }
        }
        if tab == .rejected {
            guard !past.rejected.isEmpty else { return "Nothing was rejected" }
            let until = past.expires.map { " until \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? ""
            return "Rejects are in the Rejected bin\(until) · Pick any to upload to \(library.destination.phrase)"
        }
        guard past.hiddenShots > 0 else { return past.located.capitalizedFirst }
        if destination.kind == .photos { return "\(past.located.capitalizedFirst) · \(past.hiddenShots) not shown, as this \(Device.name)'s copies are gone" }
        #if os(macOS)
        return destination.kind == .folder || past.wentToSeveral
            ? "\(past.hiddenShots) not shown, as \(past.hiddenShots == 1 ? "it isn't" : "they aren't") \(past.located) right now"
            : "Connect \(destination.phrase) to see \(past.hiddenShots == 1 ? "it" : "them")"
        #else
        return "\(past.located.capitalizedFirst) · \(past.hiddenShots) not shown, as this \(Device.name)'s copies are gone"
        #endif
    }

    /// "1.3 GB · Oct 2 – 12 · already backed up · view only"
    private var nasSummary: String {
        let shots = allShots(in: .onNAS)
        let size = shots.reduce(0) { $0 + $1.totalSize }.formatted(.byteCount(style: .file))
        let dates = shots.map(\.captureDate)
        guard let first = dates.min(), let last = dates.max() else { return "Shots already \(destination.located) show here, view only" }
        let range = (first..<max(last, first)).formatted(.interval.month(.abbreviated).day())
        // Takeup can't look in Photos, so it only knows what it added there itself.
        let backedUp = destination.kind == .photos ? " · added by Takeup earlier" : destination.copiesStayHere ? "" : " · already backed up"
        return "\(size) · \(range)\(backedUp) · View only: these aren't imported or rejected"
    }

    /// What an empty tab says, which for Rejected is how to reject a shot.
    var emptyHint: String {
        switch tab {
        case .all:
            return count(of: .onNAS) > 0 ? "Every shot is already \(destination.located)" : "No shots"
        case .selected:
            return past == nil ? "Every shot is rejected" : "Nothing imported"
        case .photos:
            #if os(macOS)
            return "Nothing is going to Photos yet. Click the Photos button on a shot, or press V, to add it."
            #else
            return "Nothing is going to Photos yet. Tap the Photos button on a shot to add it."
            #endif
        case .rejected:
            guard past == nil else { return "Nothing was rejected" }
            #if os(macOS)
            return "Click ✕ on a shot, or press X, to reject it"
            #else
            return "Tap ✕ on a shot to reject it"
            #endif
        case .onNAS:
            return "Nothing on this card is \(destination.located) yet"
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

extension CardGridView {
    private func loadingMessage(_ loading: CardSession.Loading) -> String {
        let card = session.source.map(CardScanner.name) ?? "card"
        switch loading {
        case .opening: return "Opening \(card)"
        case .reading(let shots): return "Reading \(shots) \(shots == 1 ? "shot" : "shots")"
        case .checkingNAS: return "Looking for shots already \(session.library.destination.located)"
        case .openingPast(let card): return "Opening the import from \(card)"
        }
    }

    /// Scrolls just far enough to show a shot's row, focus ring and all, as
    /// `LayoutTracker.scrollDelta` works out, which closing full screen counts on to know where
    /// the tile will be. Only up or down: scrolling to the row's view also lined it up sideways
    /// for a frame.
    private func scrollIntoView(_ id: MediaItem.ID, _ proxy: ScrollViewProxy) {
        guard let frame = session.rows.frame(of: id), let delta = session.layout.scrollDelta(toShow: frame, margin: CardSession.ringMargin) else {
            if let row = session.rowKey(for: id) { proxy.scrollTo(row) }
            return
        }
        guard delta != 0 else { return }
        let scroll = session.layout.scroll
        if frame.minY == 0 {
            position.scrollTo(edge: .top)
        } else {
            // `scrollTo(y:)` counts from where the content rests, below the top inset, while
            // `contentOffset` counts from the scroll view's top.
            position.scrollTo(y: scroll.contentOffset.y + scroll.contentInsets.top + delta)
        }
        // A held arrow can step again before the scroll view reports where it went.
        session.layout.scroll.contentOffset.y += delta
    }
}

/// Lays out justified rows lazily, so a card with thousands of shots only builds what is on screen.
struct RowsView<Tile: View>: View {
    let rows: JustifiedLayout
    let spacing: CGFloat
    @ViewBuilder let tile: (MediaItem) -> Tile

    var body: some View {
        LazyVStack(alignment: .leading, spacing: spacing) {
            // Identified as `CardSession.rowKey(for:)` has it, so the grid can scroll to a row before it
            // is built.
            ForEach(rows.rows, id: \.index) { row in
                HStack(spacing: spacing) {
                    ForEach(Array(zip(row.items, row.frames)), id: \.0.id) { item, frame in
                        tile(item).frame(width: frame.width, height: frame.height)
                    }
                }
            }
        }
    }
}

/// The scroll that brings the grid to the cursor once the user stops stepping through full screen.
/// A reference, so setting it redraws nothing.
@MainActor
private final class GridCatchUp {
    var task: Task<Void, Never>?
}

/// The full-screen image stands in for the tile while it's open. Read here rather than where the
/// tiles are made, so opening or closing a shot redraws this alone and not every tile.
private struct HiddenUnderFullScreen: ViewModifier {
    let hidden: TileFlags
    let id: MediaItem.ID

    func body(content: Content) -> some View {
        let hidden = hidden.isOn(id)
        // At once, under the photo fading off it; fading in too, the two would thin out together.
        content.opacity(hidden ? 0 : 1).animation(nil, value: hidden)
    }
}
