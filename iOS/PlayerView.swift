// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import SwiftUI

/// The clip's picture alone, in a player layer: no controls, gestures or key commands of its own,
/// as AVKit's player view brings, whose key commands took the arrows to seek. See `ClipControls`.
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    /// Called once the clip's first frame is on screen.
    let onReady: () -> Void

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        // Cropped as the poster over it is (`scaledToFill`), so the picture doesn't move when it shows.
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        context.coordinator.watch(view.playerLayer)
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {
        context.coordinator.onReady = onReady
    }

    static func dismantleUIView(_ view: PlayerLayerView, coordinator: PlayerReadiness) {
        coordinator.stop()
    }

    func makeCoordinator() -> PlayerReadiness { PlayerReadiness(onReady: onReady) }
}

final class PlayerLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Touches go to full screen's own gestures: swipes, pinches and the tap that plays.
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
