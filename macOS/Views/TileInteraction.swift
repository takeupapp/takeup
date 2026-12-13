// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Picks a tile out on mouse down rather than up, as Finder does. Every click is handled the
/// moment it lands; the second click of a double-click opens full screen. A separate double-tap
/// gesture would hold each single click back for the system's double-click interval (about half
/// a second) while it waited to see if another followed.
struct TilePress: ViewModifier {
    let item: MediaItem
    let bucket: Bucket
    let session: CardSession

    @GestureState private var isPressed = false

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 0)
                .updating($isPressed) { _, isPressed, _ in
                    guard !isPressed else { return }
                    isPressed = true
                    session.handleClick(on: item.id)
                }
        )
        .contextMenu {
            ShotMenu(item: item, bucket: bucket, session: session)
            Button("View", systemImage: "arrow.up.left.and.arrow.down.right") {
                session.highlightOnly(item.id)
                session.toggleFullScreen()
            }
        }
    }
}

extension PickModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}

extension CardSession {
    /// A click on a tile.
    func handleClick(on id: MediaItem.ID) {
        if NSApp.currentEvent?.clickCount ?? 1 >= 2 {
            highlightOnly(id)
            toggleFullScreen()
        } else {
            click(id, modifiers: PickModifiers(NSEvent.modifierFlags))
        }
    }
}
