// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Takeup

/// Two fingers on the trackpad while a shot is open full screen beside the Imports panel.
@MainActor
struct TrackpadSwipeTests {
    /// AppKit offers no way to make a scroll event for a window.
    private nonisolated final class Scroll: NSEvent {
        var target: NSWindow?
        var point: CGPoint = .zero
        var fingers: NSEvent.Phase = []
        var glide: NSEvent.Phase = []
        var delta: CGSize = .zero

        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { target }
        override var locationInWindow: NSPoint { point }
        override var phase: NSEvent.Phase { fingers }
        override var momentumPhase: NSEvent.Phase { glide }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var isDirectionInvertedFromDevice: Bool { true }
        override var scrollingDeltaX: CGFloat { delta.width }
        override var scrollingDeltaY: CGFloat { delta.height }
        override var timestamp: TimeInterval { 1 }
    }

    private let monitor = TrackpadSwipeMonitor()
    private let window = Self.makeWindow()
    private static let photo = CGPoint(x: 200, y: 300)
    private static let panel = CGPoint(x: 700, y: 300)
    private static let filmstrip = CGPoint(x: 200, y: 20)

    private static func makeWindow() -> NSWindow { .forTesting(size: CGSize(width: 800, height: 600)) }

    init() {
        window.host(HStack(spacing: 0) {
            Color.black.background { TrackpadSwipeArea(monitor: monitor) }
            Color.gray.frame(width: 200)
        }.frame(width: 800, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// Whether each event of a swipe down was taken, glide included, and how far it was seen to go.
    private func swipe(from start: CGPoint, endingAt end: CGPoint? = nil, in window: NSWindow, skippingStart: Bool = false) -> (taken: [Bool], ended: CGSize?) {
        var ended: CGSize?
        var steps: [(NSEvent.Phase, NSEvent.Phase)] = [(.mayBegin, []), (.began, []), (.changed, []), (.ended, []), ([], .began), ([], .changed), ([], .ended)]
        if skippingStart { steps.removeFirst(2) }
        let taken = steps.enumerated().map { index, phases in
            let event = Scroll()
            event.target = window
            event.point = index < 2 ? start : end ?? start
            (event.fingers, event.glide) = phases
            event.delta = phases.0 == .changed ? CGSize(width: 0, height: 150) : .zero
            return monitor.handle(event, leavesAlone: { $0.y > 500 }, moved: { _ in }, ended: { translation, _ in ended = translation })
        }
        return (taken, ended)
    }

    @Test func aSwipeOnThePhotoIsFollowedWhereverItEnds() throws {
        try #require(monitor.area?.window === window)
        for end in [Self.photo, Self.panel, Self.filmstrip] {
            let swipe = swipe(from: Self.photo, endingAt: end, in: window)
            #expect(swipe.taken.allSatisfy { $0 })
            #expect(swipe.ended == CGSize(width: 0, height: 150))
        }
    }

    @Test func scrollingBesideThePhotoIsLeftAlone() {
        for start in [Self.panel, Self.filmstrip] {
            let swipe = swipe(from: start, endingAt: Self.photo, in: window)
            #expect(!swipe.taken.contains(true))
            #expect(swipe.ended == nil)
        }
    }

    /// Settings, a sheet or a popover, wherever it is over the photo.
    @Test func scrollingInAnotherWindowIsLeftAlone() {
        // After one on the photo, which mustn't decide for it.
        _ = swipe(from: Self.photo, in: window)
        let other = Self.makeWindow()
        let swipe = swipe(from: Self.photo, in: other)
        #expect(!swipe.taken.contains(true))
        #expect(swipe.ended == nil)
    }

    @Test func restingTwoFingersDoesNotRepeatTheLastSwipe() {
        _ = swipe(from: Self.photo, in: window)
        var ended: CGSize?
        for phase in [NSEvent.Phase.mayBegin, .cancelled] {
            let event = Scroll()
            event.target = window
            event.point = Self.photo
            event.fingers = phase
            _ = monitor.handle(event, leavesAlone: { _ in false }, moved: { _ in }, ended: { translation, _ in ended = translation })
        }
        #expect(ended == .zero)
    }

    /// Begun before full screen opened.
    @Test func aSwipeAlreadyUnderWayGoesByWhereItIs() {
        #expect(!swipe(from: Self.panel, in: window, skippingStart: true).taken.contains(true))
    }
}
#endif
