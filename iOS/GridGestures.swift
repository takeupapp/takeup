// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// A tap opens the shot full screen, or in Select mode picks it out; touching and holding
/// offers rejecting it, or selecting it again.
struct TilePress: ViewModifier {
    let item: MediaItem
    let bucket: Bucket
    let session: CardSession

    func body(content: Content) -> some View {
        content
            .gesture(TileTap { modifiers in
                if modifiers.isEmpty {
                    session.handleClick(on: item.id)
                } else {
                    session.isPicking = true
                    session.click(item.id, modifiers: modifiers)
                }
            })
            .contextMenu {
                ShotMenu(item: item, bucket: bucket, session: session)
                Button("View", systemImage: "arrow.up.left.and.arrow.down.right") {
                    session.isPicking = false
                    session.highlightOnly(item.id)
                    session.toggleFullScreen()
                }
                if bucket != .onNAS, !session.isPicking {
                    Button("Select Several", systemImage: "checkmark.circle.badge.plus") {
                        session.isPicking = true
                        session.highlightOnly(item.id)
                    }
                }
            } preview: {
                ShotPreview(item: session.stack(of: item.id)?.cover ?? item)
            }
    }
}

/// The whole shot, uncropped, over a touched-and-held tile's menu, as Photos shows one.
private struct ShotPreview: View {
    let item: MediaItem

    @State private var image: CGImage?

    init(item: MediaItem) {
        self.item = item
        _image = State(initialValue: Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize))
    }

    var body: some View {
        let width: CGFloat = Device.isPhone ? 340 : 480
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable()
            } else {
                Color.black
            }
        }
        .frame(width: width, height: width / CGFloat(max(item.aspectRatio, 0.1)))
        .task(id: item.id) {
            guard image == nil else { return }
            image = await Thumbnails.shared.image(for: item, maxPixelSize: Thumbnails.gridSize)
        }
    }
}

extension CardSession {
    /// A tap on a tile: opens it full screen, or in Select mode picks it out.
    func handleClick(on id: MediaItem.ID) {
        if isPicking {
            togglePicked(id)
        } else {
            highlightOnly(id)
            toggleFullScreen()
        }
    }
}

extension PickModifiers {
    init(_ flags: UIKeyModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
    }
}

/// In Select mode, a finger dragged sideways across shots picks them out, as in Photos (see
/// `CardSession.beginSweep(on:)`); held near the top or bottom of the grid, it scrolls the grid and
/// picks up the shots passing under it. A UIKit recognizer rather than a SwiftUI gesture, so the
/// grid's scroll view only waits on it for the moment it takes to see a drag isn't sideways.
struct SelectSweep: UIGestureRecognizerRepresentable {
    let session: CardSession
    let isEnabled: Bool

    /// A touch held this long before moving is left to the context menu.
    private static let holdLimit: TimeInterval = 0.35
    /// How close to the grid's top or bottom edge the finger scrolls it, and how fast at most.
    private static let edgeZone: CGFloat = 80
    private static let fastestScroll: CGFloat = 1200

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let session: CardSession
        var touchedAt: TimeInterval = 0
        weak var scrollView: UIScrollView?
        /// The finger, in the window.
        var finger: CGPoint = .zero
        private var autoscroll: CADisplayLink?
        /// Scrolling too slow to move a whole pixel in one frame, carried to the next.
        private var carried: CGFloat = 0

        init(session: CardSession) {
            self.session = session
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touchedAt = touch.timestamp
            return true
        }

        /// Sideways is judged from how far the finger has moved, which is steadier than its speed
        /// at the moment the recognizer asks.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer,
                  ProcessInfo.processInfo.systemUptime - touchedAt < SelectSweep.holdLimit
            else { return false }
            let moved = pan.translation(in: pan.view)
            return abs(moved.x) > abs(moved.y)
        }

        /// The grid's scroll view waits for a sweep to fail before it scrolls.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// The vertical scroll view under the finger: the grid's.
        func findScrollView(at point: CGPoint, in window: UIWindow) {
            var view = window.hitTest(point, with: nil)
            while let current = view, !(current is UIScrollView && current.bounds.height > SelectSweep.edgeZone * 3) {
                view = current.superview
            }
            scrollView = view as? UIScrollView
        }

        func startAutoscroll() {
            guard autoscroll == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            autoscroll = link
        }

        func stopAutoscroll() {
            autoscroll?.invalidate()
            autoscroll = nil
        }

        @objc private func step(_ link: CADisplayLink) {
            guard let scrollView, let window = scrollView.window else { return stopAutoscroll() }
            let frame = scrollView.convert(scrollView.bounds, to: window)
            let speed: CGFloat
            if finger.y < frame.minY + SelectSweep.edgeZone {
                speed = -SelectSweep.fastestScroll * min(1, (frame.minY + SelectSweep.edgeZone - finger.y) / SelectSweep.edgeZone)
            } else if finger.y > frame.maxY - SelectSweep.edgeZone {
                speed = SelectSweep.fastestScroll * min(1, (finger.y - frame.maxY + SelectSweep.edgeZone) / SelectSweep.edgeZone)
            } else {
                return
            }
            let insets = scrollView.adjustedContentInset
            let top = -insets.top
            let bottom = max(top, scrollView.contentSize.height + insets.bottom - scrollView.bounds.height)
            let y = min(max(scrollView.contentOffset.y + carried + speed * CGFloat(link.targetTimestamp - link.timestamp), top), bottom)
            let pixel = 1 / max(window.screen.scale, 1)
            guard abs(y - scrollView.contentOffset.y) >= pixel else {
                carried = y - scrollView.contentOffset.y
                return
            }
            scrollView.contentOffset.y = y
            carried = 0
            sweepToFinger()
        }

        /// Placed through the scroll view itself, as the grid's reported layout only catches up
        /// with the scrolling a frame or more later.
        func sweepToFinger() {
            guard let scrollView, session.isSweeping,
                  let id = session.sweepTile(atContent: scrollView.convert(finger, from: nil))
            else { return }
            session.sweep(to: id)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(session: session) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    /// Touches are placed from UIKit's window coordinates: the representable's converter put them
    /// about 12% short of the finger in `LayoutTracker.space` (iPadOS 27.2), further off the lower
    /// on screen.
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.finger = recognizer.location(in: nil)
        let location = session.layout.point(fromWindow: coordinator.finger)
        switch recognizer.state {
        case .began:
            let moved = recognizer.translation(in: nil)
            if let window = recognizer.view?.window {
                coordinator.findScrollView(at: coordinator.finger, in: window)
            }
            // Through the grid's scroll view, as the sweep goes on, rather than the window's
            // space, which the iPhone's tiles inside a navigation stack don't share an origin with.
            let start = CGPoint(x: coordinator.finger.x - moved.x, y: coordinator.finger.y - moved.y)
            let startTile = coordinator.scrollView.flatMap { session.tile(atContent: $0.convert(start, from: nil)) }
            guard let id = startTile ?? session.tile(at: location) else { return }
            session.beginSweep(on: id)
            coordinator.startAutoscroll()
        case .changed:
            coordinator.sweepToFinger()
        default:
            coordinator.stopAutoscroll()
            session.endSweep()
        }
    }
}

/// A tap that knows the keys held with it, so ⇧- and ⌘-clicking with a trackpad pick out shots as
/// on the Mac. SwiftUI's tap doesn't report them.
private struct TileTap: UIGestureRecognizerRepresentable {
    let action: (PickModifiers) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        UITapGestureRecognizer()
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        action(PickModifiers(recognizer.modifierFlags))
    }
}

/// Click-dragging across the grid's background with a trackpad or mouse draws a rectangle that
/// picks out every shot it touches, as on the Mac; ⇧ or ⌘ adds to what is already picked out.
/// Only pointer drags: a finger scrolls. A drag that starts on a shot is left alone.
struct PointerMarquee: UIGestureRecognizerRepresentable {
    let session: CardSession

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let session: CardSession

        init(session: CardSession) {
            self.session = session
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, session.past == nil else { return false }
            let location = pan.location(in: nil), moved = pan.translation(in: nil)
            let start = session.layout.point(fromWindow: CGPoint(x: location.x - moved.x, y: location.y - moved.y))
            return session.tile(at: start) == nil
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pan.delegate = context.coordinator
        return pan
    }

    /// Placed from window coordinates, as in `SelectSweep`.
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let location = session.layout.point(fromWindow: recognizer.location(in: nil))
        let moved = recognizer.translation(in: nil)
        let start = CGPoint(x: location.x - moved.x, y: location.y - moved.y)
        switch recognizer.state {
        case .began:
            session.isPicking = true
            session.beginMarquee(additive: !PickModifiers(recognizer.modifierFlags).isEmpty)
            fallthrough
        case .changed:
            session.updateMarquee(CGRect(x: min(start.x, location.x), y: min(start.y, location.y),
                                         width: abs(location.x - start.x), height: abs(location.y - start.y)))
        default:
            session.endMarquee()
        }
    }
}
