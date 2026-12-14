// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import SwiftUI

/// Shows the best image already loaded for a shot, upgrading to the full-size one when it arrives.
/// A clip shows its grid thumbnail, as its tile does, until full screen is open and the player
/// has its first frame.
struct FullScreenImage: View {
    let session: CardSession
    let item: MediaItem
    let rounded: Bool

    @State private var image: CGImage?
    @State private var hasNone = false
    @State private var clipShowing = false
    @State private var asset: AVURLAsset?
    @State private var playback: Playback?

    init(session: CardSession, item: MediaItem, rounded: Bool) {
        self.session = session
        self.item = item
        self.rounded = rounded
        _image = State(initialValue: Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.fullSize)
            ?? Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize))
    }

    var body: some View {
        Group {
            switch item.kind {
            case .photo:
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if hasNone {
                    NoPreview(item: item)
                } else {
                    Color.black
                }
            case .video:
                ZStack {
                    Color.black
                    if let playback {
                        PlayerView(player: playback.player, onReady: clipReady)
                            .accessibilityHidden(true)
                    }
                    // Over the player until its first frame is up, and back over it from the
                    // moment closing starts, so the clip lands looking just as its tile does.
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .animation(.easeOut(duration: 0.2)) { $0.opacity(showsPicture ? 0 : 1) }
                            .allowsHitTesting(false)
                    }
                }
                // Faded as one picture as full screen fades off the tile: faded layer by layer, the
                // black under the poster darkened the tile through it.
                .compositingGroup()
                .overlay(alignment: .bottom) {
                    if let playback {
                        ClipOverlay(playback: playback, shows: isOpen)
                    }
                }
                .task(id: item.id) {
                    // Stepped onto in full screen, rather than opened from the grid, it waits a
                    // moment, so stepping past clips with an arrow key held doesn't open each one.
                    if isOpen, (try? await Task.sleep(for: .milliseconds(150))) == nil { return }
                    let url = CopyAhead.localCopy(of: item.displayFile.url) ?? item.displayFile.url
                    let loaded = await Playback.load(url)
                    guard !Task.isCancelled else { return }
                    asset = loaded
                }
                // Only once the photo has come to rest: making the player and its view, and the
                // controls, took the main thread for a good part of the zoom.
                .onChange(of: asset != nil && session.fullScreenSettled, initial: true) { _, wanted in
                    guard wanted, playback == nil, let asset else { return }
                    playback = Playback(asset: asset, duration: item.duration)
                }
                .onChange(of: isOpen) { _, open in
                    if !open { playback?.pause() }
                }
                .onDisappear { playback?.stop() }
                .onChange(of: session.playbackToggles) { playback?.togglePlaying() }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: rounded && !Device.isPhone ? 7 : 0))
        .task(id: item.id) {
            // The player draws a clip at full size itself.
            let size = item.kind == .video ? Thumbnails.gridSize : Thumbnails.fullSize
            // A stack's cover can change while its view stays, still holding the last one's image.
            image = Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.fullSize)
                ?? Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize)
            hasNone = false
            let full = await Thumbnails.shared.image(for: item, maxPixelSize: size)
            // The load carries on (and is cached) if the user steps on; don't show it here then.
            guard !Task.isCancelled else { return }
            guard let full else {
                hasNone = true
                return
            }
            image = full
        }
    }

    private var isOpen: Bool { session.fullScreenPhase == .open }

    /// The clip's own picture, rather than its poster.
    private var showsPicture: Bool { clipShowing && isOpen }

    private func clipReady() {
        clipShowing = true
        session.clipReady(item.id)
    }
}
