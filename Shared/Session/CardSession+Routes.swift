// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension CardSession {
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
    var offersPhotos: Bool { past == nil && PhotosOption.isOn(to: destination) }

    /// Whether `item` is to be added to Photos once it's imported: a keeper the user sent there.
    func isForPhotos(_ item: MediaItem) -> Bool { forPhotos(item) }

    /// `isForPhotos` for many shots, with Settings read once for them all.
    var forPhotos: (MediaItem) -> Bool {
        guard offersPhotos else { return { _ in false } }
        return { self.bucket(of: $0) == .selected && self.photos.decision(for: $0) == true }
    }

    /// Nil for a shot whose route can't change: one already at the destination, or in a past import.
    func route(of item: MediaItem) -> Route? { route(of: item, forPhotos: isForPhotos) }

    /// `route(of:)` for many shots, given `forPhotos` to read Settings once for them all.
    func route(of item: MediaItem, forPhotos: (MediaItem) -> Bool) -> Route? {
        guard past == nil else { return nil }
        switch bucket(of: item) {
        case .onNAS: return nil
        case .rejected: return .nowhere
        case .selected: return forPhotos(item) ? .destinationAndPhotos : .destination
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
        apply(Dictionary(shots.map { ($0.id, route) }, uniquingKeysWith: { first, _ in first }), as: name)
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
            photos.restore(Dictionary(shots.map { ($0.memoryKey, before[$0.id]?.photos) }, uniquingKeysWith: { first, _ in first }))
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

    /// The Photos action for what the keys act on, as VoiceOver offers it: a toggle, which moves on
    /// in full screen only when it adds.
    func togglePhotos() {
        let ids = targets.map(\.id)
        let adding = offersPhotos && !ids.compactMap(item).allSatisfy { route(of: $0) == .destinationAndPhotos || route(of: $0) == nil }
        togglePhotos(ids)
        if adding { advanceAfterDeciding(showing: .destinationAndPhotos) }
    }

    func setAutoAdvances(_ on: Bool, saving: Bool = true) {
        autoAdvances = on
        if saving { Sandbox.defaults.set(on, forKey: Self.autoAdvanceKey) }
        Announcer.say(on ? "Auto-advance on" : "Auto-advance off", .important)
    }

    /// X, C and V, and full screen's Reject, Keep and Keep + Photos: sends what the keys act on to
    /// `route`, whatever it was before, and moves on, so each is one choice of three rather than a
    /// toggle. Deciding what a shot already is still moves on. Whether there was anything to decide.
    @discardableResult
    func decide(_ route: Route) -> Bool {
        if let past {
            // A past import's rejects can only be kept by uploading them from the Rejected bin.
            let rejects = targets.filter { bucket(of: $0) == .rejected }
            guard route == .destination, past.bin != nil, !rejects.isEmpty else { return false }
            requestRecovery(rejects)
            return true
        }
        guard route != .destinationAndPhotos || offersPhotos else { return false }
        finishAdvancing()
        let tiles = targets.filter { bucket(of: $0) != .onNAS }.map(\.id)
        guard !tiles.isEmpty else { return false }
        send(tiles, to: route)
        #if os(iOS)
        if route == .nowhere { GridTip.culled() }
        #endif
        if viewedID != nil {
            fullScreenDecisions += 1
            advanceAfterDeciding(showing: route)
        } else if tiles.count == 1, let next = shot(from: tiles[0], step: onwardStep(from: tiles[0], in: displayOrder.map(\.id))) {
            moveCursor(to: next)
        }
        return true
    }

    /// Moves on from the shot just decided in full screen, if auto-advance is on or `always`, once
    /// its verdict has shown over it for a moment: shown over the next shot, it read as that one's.
    func advanceAfterDeciding(showing route: Route, always: Bool = false) {
        guard let shot = fullScreenID, viewedID != nil, autoAdvances || always else { return }
        guard verdictPause > .zero else { return moveOn(from: shot) }
        let verdict = Verdict(shot: shot, route: route)
        verdictShown = verdict
        advancing = Task { [weak self] in
            try? await Task.sleep(for: self?.verdictPause ?? .zero)
            guard let self, verdictShown == verdict else { return }
            finishAdvancing()
        }
    }

    /// Moves on now from a shot whose verdict is still showing, as the next decision does, so
    /// deciding quickly never lands twice on one shot.
    func finishAdvancing() {
        advancing?.cancel()
        advancing = nil
        guard let verdict = verdictShown else { return }
        verdictShown = nil
        moveOn(from: verdict.shot)
    }

    /// Unless the user has moved off the shot themselves in the meantime.
    private func moveOn(from shot: MediaItem.ID) {
        guard viewedID != nil, fullScreenID == shot else { return }
        advanceFullScreen(onwardStep(from: shot, in: fullScreenOrder))
    }

    /// A verdict given in full screen, while it shows over its shot.
    struct Verdict: Equatable {
        let id = UUID()
        let shot: MediaItem.ID
        let route: Route
    }

    /// Which way culling moves on from `id`, just decided: the way from the shot decided before it,
    /// when that's this shot or next to it, so looking at a neighbour and coming back to decide
    /// doesn't turn culling round. Deciding the same shot again keeps the way it went; otherwise
    /// it's the way the user was going. From the first shot, where going back has nowhere to go, it turns forward. The
    /// last shot stays put going forward, as the end of the card.
    func onwardStep(from id: MediaItem.ID?, in order: [MediaItem.ID]) -> Int {
        var step = stepDirection
        if let id, let last = lastDecision, let here = order.firstIndex(of: id), let there = order.firstIndex(of: last.shot), abs(here - there) <= 1 {
            step = here == there ? last.step : (here > there ? 1 : -1)
        }
        if step < 0, order.count > 1, id != nil, order.first == id { step = 1 }
        if let id { lastDecision = (id, step) }
        stepDirection = step
        return step
    }
}
