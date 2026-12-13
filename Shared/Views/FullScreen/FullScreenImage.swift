// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


import SwiftUI

/// Shows the best image already loaded for a shot, upgrading to the full-size one when it arrives.
/// A clip shows its grid thumbnail until the player has its first frame.
struct FullScreenImage: View {
    let session: CardSession
    let item: MediaItem
    let rounded: Bool

    @State private var image: CGImage?
    @State private var hasNone = false
    @State private var clipShowing = false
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
                Group {
                    if let playback {
                        PlayerView(player: playback.player, onReady: clipReady)
                            .accessibilityHidden(true)
                    } else {
                        Color.black
                    }
                }
                .overlay {
                    if !clipShowing, let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let playback, !rounded {
                        ZStack(alignment: .bottom) {
                            // Anywhere on the clip plays or pauses it, as K does.
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { playback.togglePlaying() }
                            ClipControls(playback: playback)
                        }
                    }
                }
                // After a pause, so stepping past clips with an arrow key held doesn't build a
                // player for each one.
                .task(id: item.id) {
                    guard playback == nil, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                    let url = CopyAhead.localCopy(of: item.displayFile.url) ?? item.displayFile.url
                    playback = Playback(url: url, duration: item.duration)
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

    private func clipReady() {
        clipShowing = true
        session.clipReady(item.id)
    }
}
