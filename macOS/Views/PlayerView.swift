// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVKit
import SwiftUI

/// AppKit's player rather than SwiftUI's `VideoPlayer`, which aborted the app on macOS 26.6
/// (Xcode 27.2 build) while loading its type metadata, before any of our code ran. Its own
/// controls are off: clicking them took the keyboard, so the arrows stopped stepping through
/// shots. `ClipControls` stands in for them, as on the iPad.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    /// Called once the clip's first frame is on screen.
    let onReady: () -> Void

    func makeNSView(context: Context) -> KeylessPlayerView {
        let view = KeylessPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspectFill
        view.player = player
        context.coordinator.watch(view)
        return view
    }

    func updateNSView(_ view: KeylessPlayerView, context: Context) {
        context.coordinator.onReady = onReady
    }

    static func dismantleNSView(_ view: KeylessPlayerView, coordinator: PlayerReadiness) {
        coordinator.stop()
        view.player = nil
    }

    func makeCoordinator() -> PlayerReadiness { PlayerReadiness(onReady: onReady) }
}

/// Leaves the keyboard to the window's SwiftUI content, whose arrow keys step through shots.
/// A player holding the keyboard when it's removed would leave nothing to receive key presses
/// until the user clicked.
final class KeylessPlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { false }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
            window.makeFirstResponder(window.contentView)
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
