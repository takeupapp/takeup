// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import SwiftUI

/// The clip's picture alone, in a player layer. Not SwiftUI's `VideoPlayer`, which aborted the
/// app on macOS 26.6 (Xcode 27.2 build) while loading its type metadata, before any of our code
/// ran. Nor AVKit's player view: clicking its controls took the keyboard, so the arrows stopped
/// stepping through shots. `ClipControls` stands in for them, as on the iPad.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    /// Called once the clip's first frame is on screen.
    let onReady: () -> Void

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        // Cropped as the poster over it is (`scaledToFill`), so the picture doesn't move when it shows.
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        context.coordinator.watch(view.playerLayer)
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        context.coordinator.onReady = onReady
    }

    static func dismantleNSView(_ view: PlayerLayerView, coordinator: PlayerReadiness) {
        coordinator.stop()
    }

    func makeCoordinator() -> PlayerReadiness { PlayerReadiness(onReady: onReady) }
}

/// Never takes the keyboard or a click, which stay with the window's SwiftUI content, whose arrow
/// keys step through shots.
final class PlayerLayerView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer { playerLayer }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
