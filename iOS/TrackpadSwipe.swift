// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// A two-finger swipe on a trackpad, which reaches the app as scrolling rather than as a drag,
/// does what a one-finger swipe on the screen does.
struct TrackpadSwipe: UIGestureRecognizerRepresentable {
    let moved: (CGSize) -> Void
    let ended: (_ translation: CGSize, _ predicted: CGSize) -> Void

    /// Scrolling over the filmstrip scrolls the filmstrip.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.allowedTouchTypes = []
        pan.allowedScrollTypesMask = .continuous
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let moved = recognizer.translation(in: nil)
        let translation = CGSize(width: moved.x, height: moved.y)
        switch recognizer.state {
        case .began, .changed:
            self.moved(translation)
        case .ended:
            // Roughly where a flick would carry on to, like a drag's predicted end.
            let velocity = recognizer.velocity(in: nil)
            ended(translation, CGSize(width: moved.x + velocity.x / 4, height: moved.y + velocity.y / 4))
        default:
            ended(translation, translation)
        }
    }
}
