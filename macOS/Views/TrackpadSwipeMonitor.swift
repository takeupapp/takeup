import AppKit
import SwiftUI

/// A two-finger swipe on the trackpad, which AppKit delivers as scrolling, does what a swipe on
/// the iPad's screen does. Watched only while full screen is open, where only the filmstrip
/// scrolls. A swipe that starts over it, beside full screen or in another window is left to what's
/// there, as is its glide.
final class TrackpadSwipeMonitor {
    /// Fills full screen; see `TrackpadSwipeArea`.
    weak var area: NSView?
    private var monitor: Any?
    private var translation: CGSize = .zero
    private var velocity: CGSize = .zero
    private var lastEvent: TimeInterval = 0
    /// The swipe under way, glide included, belongs to what's under the pointer. Nil until one is seen.
    private var passingOn: Bool?

    /// `leavesAlone` says whether a point in the window, from its top left, is somewhere that
    /// scrolls by itself.
    func start(
        leavesAlone: @escaping (CGPoint) -> Bool,
        moved: @escaping (CGSize) -> Void,
        ended: @escaping (_ translation: CGSize, _ predicted: CGSize) -> Void
    ) {
        stop()
        passingOn = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return handle(event, leavesAlone: leavesAlone, moved: moved, ended: ended) ? nil : event
        }
    }

    /// Whether the event was taken as part of a swipe on the photo.
    func handle(
        _ event: NSEvent,
        leavesAlone: (CGPoint) -> Bool,
        moved: (CGSize) -> Void,
        ended: (_ translation: CGSize, _ predicted: CGSize) -> Void
    ) -> Bool {
        // A mouse wheel has no gesture to follow.
        guard event.hasPreciseScrollingDeltas else { return false }
        let carriesOn = !event.momentumPhase.isEmpty || !event.phase.isDisjoint(with: [.changed, .stationary, .ended, .cancelled])
        if !carriesOn || passingOn == nil {
            passingOn = !isOverArea(event) || leavesAlone(Self.location(of: event))
        }
        if passingOn == true { return false }
        // The glide after letting go would otherwise reach whatever is under full screen.
        guard event.momentumPhase.isEmpty else { return true }
        // Which way the fingers moved, whichever way the user's scrolling runs.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let step = CGSize(width: event.scrollingDeltaX * sign, height: event.scrollingDeltaY * sign)
        // Fingers rested and lifted end a swipe that never began.
        if !carriesOn {
            translation = .zero
            velocity = .zero
            lastEvent = event.timestamp
        }
        if event.phase.contains(.changed) {
            translation.width += step.width
            translation.height += step.height
            let elapsed = max(event.timestamp - lastEvent, 1.0 / 120)
            velocity = CGSize(width: step.width / elapsed, height: step.height / elapsed)
            lastEvent = event.timestamp
            moved(translation)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            // Roughly where a flick would carry on to, like a touch drag's predicted end.
            ended(translation, CGSize(width: translation.width + velocity.width / 4,
                                      height: translation.height + velocity.height / 4))
        }
        return true
    }

    /// A sheet, popover or menu over the photo is a window of its own.
    private func isOverArea(_ event: NSEvent) -> Bool {
        guard let area, let window = area.window, event.window === window else { return false }
        return area.bounds.contains(area.convert(event.locationInWindow, from: nil))
    }

    /// In the window, from its top left.
    private static func location(of event: NSEvent) -> CGPoint {
        guard let content = event.window?.contentView else { return event.locationInWindow }
        let location = content.convert(event.locationInWindow, from: nil)
        return CGPoint(x: location.x, y: content.isFlipped ? location.y : content.bounds.height - location.y)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Tells `monitor` where in which window full screen is.
struct TrackpadSwipeArea: NSViewRepresentable {
    let monitor: TrackpadSwipeMonitor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        monitor.area = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct KeyHint: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption)
                .padding(.horizontal, 5)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary))
            Text(label).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
