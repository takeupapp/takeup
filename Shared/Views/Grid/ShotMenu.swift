// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What a shot's context menu offers to do to it, or to everything picked out with it: on the Mac
/// a secondary click, on the iPad touching and holding.
struct ShotMenu: View {
    let item: MediaItem
    let bucket: Bucket
    let session: CardSession

    var body: some View {
        if session.past == nil, bucket != .onNAS {
            let shots = session.shotsActedOn(from: item.id)
            let rejects = session.wouldReject(shots)
            let count = shots.count > 1 ? " \(shots.count) Shots" : ""
            Button(rejects ? "Reject\(count)" : "Keep\(count)", systemImage: rejects ? "xmark.circle" : "checkmark.circle") {
                session.toggleRejected(shots.map(\.id))
            }
            .menuKey("x", shows: rejects)
            if session.offersPhotos {
                let toPhotos = shots.allSatisfy { session.tileRoute(of: $0) == .destinationAndPhotos }
                Button(toPhotos ? "Don't Add\(count) to Photos" : "Add\(count) to Photos", systemImage: "photo") {
                    session.togglePhotos(shots.map(\.id))
                }
                .menuKey(toPhotos ? "c" : "v")
            }
            if let stack = session.stack(of: item.id) {
                Section("Burst · \(stack.frames.count) Frames") {
                    Button("Open Burst", systemImage: "square.stack") { session.openBurstView(item.id) }
                        .menuKey(.return)
                }
            } else if let place = session.burst(of: item.id) {
                Section("Burst · \(place.position) of \(place.count)") {
                    BurstButtons(item: item, session: session, inBurst: false, showsKeys: true)
                }
            }
        }
    }
}

/// Keep Only This, Reject or Keep Burst, and Select Burst, for a shot in a burst. `inBurst` names
/// the burst in each title, where there's no heading to say what they act on.
struct BurstButtons: View {
    let item: MediaItem
    let session: CardSession
    var inBurst = true
    /// Off for accessibility actions, which aren't a menu that can show them.
    var showsKeys = false

    var body: some View {
        let chosen = session.shotsActedOn(from: item.id).filter { session.burst(of: $0.id) != nil }
        let frames = session.burstFrames(of: [item.id])
        let rejects = session.wouldReject(frames)
        let suffix = inBurst ? " in Burst" : ""
        Button("\(chosen.count > 1 ? "Keep Only These" : "Keep Only This")\(suffix)", systemImage: "checkmark.rectangle.stack") {
            session.keepOnly(chosen.map(\.id))
        }
        .menuKey("b", shows: showsKeys)
        Button(rejects ? "Reject Burst" : "Keep Burst", systemImage: rejects ? "xmark.circle" : "checkmark.circle") {
            session.mark(frames.map(\.id), rejected: rejects)
        }
        Button("Select Burst", systemImage: "rectangle.stack.badge.plus") {
            if !session.highlighted.contains(item.id) { session.highlightOnly(item.id) }
            session.highlightBurst(of: [item.id])
        }
        .menuKey("b", .shift, shows: showsKeys)
    }
}

extension CardSession {
    /// What an action on a shot acts on: every highlighted shot if it's among them, as X does.
    func shotsActedOn(from id: MediaItem.ID) -> [MediaItem] {
        let ids = highlighted.contains(id) ? highlighted : [id]
        return displayOrder.filter { ids.contains($0.id) }
    }

    /// The shot's place in its burst and whether the burst's line reaches the shots beside it.
    func burstBand(of id: MediaItem.ID) -> BurstBand? {
        guard let place = burst(of: id) else { return nil }
        let rows = rows
        var joinsLeading = false, joinsTrailing = false
        if let (row, column) = rows.position(of: id) {
            let items = rows.rows[row].items
            let isSameBurst = { (item: MediaItem?) in item.map { self.burst(of: $0.id)?.id == place.id } ?? false }
            // Across a row break too, so a burst that wraps still reads as one run.
            let before = column > 0 ? items[column - 1] : (row > 0 ? rows.rows[row - 1].items.last : nil)
            let after = column + 1 < items.count ? items[column + 1] : (row + 1 < rows.rows.count ? rows.rows[row + 1].items.first : nil)
            joinsLeading = isSameBurst(before)
            joinsTrailing = isSameBurst(after)
        }
        return BurstBand(position: place.position, count: place.count, joinsLeading: joinsLeading, joinsTrailing: joinsTrailing)
    }
}

extension View {
    /// On the Mac, shows the key that does the same as a menu item, so the menu teaches the shortcuts
    /// the buttons don't carry. The iPad's context menus don't show keys.
    @ViewBuilder
    func menuKey(_ key: KeyEquivalent, _ modifiers: EventModifiers = [], shows: Bool = true) -> some View {
        #if os(macOS)
        keyboardShortcut(shows ? KeyboardShortcut(key, modifiers: modifiers) : nil)
        #else
        self
        #endif
    }
}
