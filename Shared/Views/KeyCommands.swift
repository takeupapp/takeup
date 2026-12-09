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
    static let navigationKeys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, "x", "X", "b", "B", "p", "k", "a", "z", .escape]

    /// Space, X, ⇧X, B, ⇧B, P, K, ⌘A and Escape, as both apps take them. Whether the key did anything.
    func perform(_ key: KeyEquivalent, command: Bool, shift: Bool = false) -> Bool {
        if openBurst != nil, !command, let done = performInBurstView(key, shift: shift) { return done }
        switch key == "X" ? "x" : key == "B" ? "b" : key {
        case .space:
            toggleFullScreen()
        case "x":
            if shift { rejectAndMoveOn() } else { toggleRejected() }
        case "b":
            guard !command else { return false }
            return shift ? highlightBurst() : keepOnlyThis()
        case "p":
            guard !command, offersPhotos else { return false }
            togglePhotos()
        case "k":
            // Space would be the natural key, but it opens and closes full screen, as in Finder.
            return togglePlayback()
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
                toggleFullScreen()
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

    /// In the burst view K ticks the frame as a keeper and P as one for Photos as well, X unticks
    /// it, ⇧X moving on, B keeps only it, and Z zooms. Nil for the keys it leaves as they are.
    private func performInBurstView(_ key: KeyEquivalent, shift: Bool) -> Bool? {
        switch key == "X" ? "x" : key == "B" ? "b" : key {
        case "k": togglePick(.destination)
        case "p": togglePick(offersPhotos ? .destinationAndPhotos : .destination)
        case "x": if shift { pickAndMoveOn(nil) } else { pick(nil) }
        case "b": keepOnlyFrame()
        case "z": return toggleBurstZoom()
        default: return nil
        }
        return true
    }
}
