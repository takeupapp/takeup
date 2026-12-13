// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVKit

/// Reports when the player shows the clip's first frame, and logs a clip that is slow to show
/// or can't be played.
final class PlayerReadiness {
    var onReady: () -> Void
    private var observations: [NSKeyValueObservation] = []

    init(onReady: @escaping () -> Void) { self.onReady = onReady }

    #if os(macOS)
    func watch(_ view: AVPlayerView) { watch(view, \.isReadyForDisplay, player: view.player) }
    #else
    func watch(_ controller: AVPlayerViewController, player: AVPlayer) {
        watch(controller, \.isReadyForDisplay, player: player)
    }
    #endif

    private func watch<Player: NSObject>(_ player: Player, _ ready: KeyPath<Player, Bool>, player avPlayer: AVPlayer?) {
        stop()
        let opened = ContinuousClock.now
        let name = (avPlayer?.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent ?? "a clip"
        observations.append(player.observe(ready, options: [.initial, .new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            Task { @MainActor in
                let waited = opened.duration(to: .now)
                if waited > .seconds(2) {
                    ActivityLog.note("video", "Slow start for \(name): first frame after \(waited.formattedSeconds)")
                }
                self?.onReady()
            }
        })
        if let item = avPlayer?.currentItem {
            observations.append(item.observe(\.status, options: [.new]) { item, _ in
                guard item.status == .failed else { return }
                let message: LogMessage = item.error.map { "Couldn't play \(name): \(localized: $0)" } ?? "Couldn't play \(name): unknown error"
                Task { @MainActor in ActivityLog.problem("video", message) }
            })
        }
    }

    func stop() {
        observations.forEach { $0.invalidate() }
        observations = []
    }
}
