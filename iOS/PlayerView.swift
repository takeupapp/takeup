// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVKit
import SwiftUI

/// UIKit's player view, without its own controls; see `ClipControls`.
struct PlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    /// Called once the clip's first frame is on screen.
    let onReady: () -> Void

    func makeUIViewController(context: Context) -> KeylessPlayerController {
        let controller = KeylessPlayerController()
        controller.player.player = player
        controller.player.videoGravity = .resizeAspectFill
        context.coordinator.watch(controller.player, player: player)
        return controller
    }

    func updateUIViewController(_ controller: KeylessPlayerController, context: Context) {
        context.coordinator.onReady = onReady
    }

    static func dismantleUIViewController(_ controller: KeylessPlayerController, coordinator: PlayerReadiness) {
        coordinator.stop()
        controller.player.player = nil
    }

    func makeCoordinator() -> PlayerReadiness { PlayerReadiness(onReady: onReady) }
}

/// Holds the player with its own controls off, as they come with key commands of their own,
/// which take the arrows to seek whenever nothing else in the window holds the keyboard.
final class KeylessPlayerController: UIViewController {
    let player = AVPlayerViewController()

    override func viewDidLoad() {
        super.viewDidLoad()
        player.showsPlaybackControls = false
        addChild(player)
        player.view.frame = view.bounds
        player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(player.view)
        player.didMove(toParent: self)
    }
}
