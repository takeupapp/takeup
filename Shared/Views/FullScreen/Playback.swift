// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVKit
import SwiftUI

/// A clip's player and where it has got to, for `ClipControls`.
@Observable
final class Playback {
    let player: AVPlayer
    private(set) var isPlaying = false
    private(set) var time: Double = 0
    private(set) var duration: Double = 0

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    /// `duration` is the clip's length as read from the card, shown until the player has its own.
    init(url: URL, duration: Double?) {
        self.duration = duration ?? 0
        player = AVPlayer(url: url)
        // As often as the slider needs: every tick redraws the controls and their times.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.update(time) }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in self?.isPlaying = playing }
        }
    }

    private func update(_ time: CMTime) {
        self.time = time.seconds.isFinite ? time.seconds : 0
        if let length = player.currentItem?.duration.seconds, length.isFinite { duration = length }
    }

    func togglePlaying() {
        if isPlaying {
            player.pause()
        } else {
            if duration > 0, time >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        }
    }

    func seek(to seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation?.invalidate()
    }
}

/// Play, pause and scrub, over the bottom of the clip.
struct ClipControls: View {
    let playback: Playback

    var body: some View {
        HStack(spacing: 12) {
            Button { playback.togglePlaying() } label: {
                Label(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                    #if os(iOS)
                    // Easier to touch, while taking up no more room.
                    .frame(width: 24)
                    .padding(14)
                    .contentShape(.rect)
                    #endif
            }
            .labelStyle(.iconOnly)
            #if os(iOS)
            .padding(-14)
            #else
            .frame(width: 24)
            #endif
            .focusable(false)
            Text(TileView.length(playback.time)).accessibilityHidden(true)
            Slider(value: Binding(get: { playback.time }, set: { playback.seek(to: $0) }), in: 0...max(playback.duration, 0.1))
                .focusable(false)
                .accessibilityLabel("Position in clip")
                .accessibilityValue("\(SpokenShot.length(playback.time)) of \(SpokenShot.length(playback.duration))")
            Text("-" + TileView.length(max(playback.duration - playback.time, 0))).accessibilityHidden(true)
        }
        .font(.callout.monospacedDigit())
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(in: Capsule())
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: 520)
        .padding(12)
    }
}
