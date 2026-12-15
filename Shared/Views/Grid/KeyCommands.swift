// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

extension CardSession.Direction {
    init?(_ key: KeyEquivalent) {
        switch key {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .up
        case .downArrow: self = .down
        default: return nil
        }
    }
}

extension CardSession {
    /// The keys a window handles: the arrows (see `moveFocus`) and those `perform` takes. With ⇧
    /// a letter can arrive as a capital.
    static let navigationKeys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return, "x", "X", "c", "v", "b", "B", "k", "a", "z", .escape]

    /// Space, Return, X, ⇧X, C, V, B, ⇧B, K, Z, ⌘A and Escape, as both apps take them, with the same
    /// meaning in the grid, full screen and a burst. Whether the key did anything.
    func perform(_ key: KeyEquivalent, command: Bool, shift: Bool = false) -> Bool {
        let done = performKey(key, command: command, shift: shift)
        if done, !command, ["x", "X", "c", "v", "b", "B", .return].contains(key) { ShortcutLegend.used() }
        return done
    }

    private func performKey(_ key: KeyEquivalent, command: Bool, shift: Bool) -> Bool {
        switch key == "X" ? "x" : key == "B" ? "b" : key {
        case .space:
            toggleFullScreen()
        case .return:
            // Into a stack's frames, from full screen or the grid.
            guard !command, openBurst == nil, let tile = fullScreenID ?? (highlighted.count <= 1 ? focusedID : nil),
                  stack(of: tile) != nil
            else { return false }
            openBurstView(tile)
        case "x":
            guard !command else { return false }
            if shift { rejectAndMoveOn() } else { return decide(.nowhere) }
        // Beside X, in the order of full screen's buttons.
        case "c":
            guard !command else { return false }
            return decide(.destination)
        case "v":
            guard !command else { return false }
            return decide(.destinationAndPhotos)
        case "b":
            guard !command else { return false }
            return shift ? highlightBurst() : keepOnlyThis()
        case "k":
            // Space would be the natural key, but it opens and closes full screen, as in Finder.
            return togglePlayback()
        case "z":
            guard !command else { return false }
            return toggleBurstZoom()
        case "a":
            guard command, fullScreenID == nil else { return false }
            #if os(iOS)
            // Picking out shots on the iPad happens in Select mode, which ⌘A starts.
            guard past == nil else { return false }
            if focusedID == nil, let first = displayOrder.first { highlightOnly(first.id) }
            isPicking = true
            #endif
            highlightAll()
        case .escape:
            if fullScreenID != nil {
                closeFullScreen()
            } else if past != nil, highlighted.count <= 1, !isPicking {
                // Nothing left to collapse, so it leaves, as Done does.
                Task { await closePast() }
            } else {
                collapseHighlightToFocus()
            }
        default:
            return false
        }
        return true
    }
}
