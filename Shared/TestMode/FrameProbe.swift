// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE && os(iOS)
import OSLog
import QuartzCore
import UIKit

/// Measures full screen's transitions for `Tools/bench-transitions.sh`: every frame the display
/// link sees, how long the main thread stays busy, and the open, close and step transitions told
/// apart by watching the session from outside, so that the navigation code it measures stays as
/// it ships. Each transition is one JSON line in `<sandbox>/frames.jsonl`, and an animation
/// signpost of the same name (category `transitions`) for Instruments on a device.
///
/// On only in the sandbox with `TAKEUP_FRAME_PROBE` set.
final class FrameProbe: NSObject {
    static private(set) var shared: FrameProbe?

    static func startIfAsked(session: CardSession) -> FrameProbe? {
        guard shared == nil, let folder = Sandbox.folder, ProcessInfo.processInfo.environment["TAKEUP_FRAME_PROBE"] != nil else { return shared }
        let probe = FrameProbe(session: session, file: folder.appending(path: "frames.jsonl"))
        shared = probe
        probe.start()
        return probe
    }

    /// What the script is doing, recorded with each transition that starts meanwhile.
    var label = "launch"

    /// From `CardSession.opening`, a `.snappy(duration: 0.32)`, with time for the spring's tail.
    private static let openSettle = 0.45
    /// The 0.2 s fade once the photo is back in its tile.
    private static let closeFade = 0.25
    private static let stepWindow = 0.4
    /// Long enough for any transition that hasn't stalled outright.
    private static let giveUp = 3.0

    private let session: CardSession
    private let file: URL
    private let signposter = OSSignposter(subsystem: Logger.subsystem, category: "transitions")
    private let began = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var busyObserver: CFRunLoopObserver?

    private struct Frame {
        /// When the frame before it was shown, and when this one will be.
        let timestamp: CFTimeInterval
        let target: CFTimeInterval
        /// Where the grid was scrolled to.
        let scroll: CGFloat
    }
    private var frames: [Frame] = []
    /// Spans the main thread worked without waiting for an event, of 4 ms or more.
    private var busy: [(start: CFTimeInterval, end: CFTimeInterval)] = []
    private var busySince: CFTimeInterval?

    private final class Transition {
        var name: String
        let label: String
        let shot: String?
        let start: CFTimeInterval
        let trigger: CFTimeInterval?
        var end: CFTimeInterval?
        /// When the change the transition waits on happened: presented for an open, unpresented
        /// for a close, the shot for a step.
        var changed: CFTimeInterval?
        var presentedFlips = 0
        var offsetStart: Double
        var interrupted = false
        /// Counts only frames late as the grid scrolled, for a span of a UI test's gestures: XCTest
        /// holds the main thread before each, while nothing moves.
        var whileScrolling = false
        var facts: [String: Any] = [:]
        let signpostName: StaticString
        let signpost: OSSignpostIntervalState

        init(name: StaticString, label: String, shot: String?, start: CFTimeInterval, trigger: CFTimeInterval?, offset: Double, signpost: OSSignpostIntervalState) {
            self.name = "\(name)"
            self.signpostName = name
            self.label = label
            self.shot = shot
            self.start = start
            self.trigger = trigger
            self.offsetStart = offset
            self.signpost = signpost
        }
    }
    private var open: Transition?
    private var close: Transition?
    private var step: Transition?
    private var spans: [String: Transition] = [:]
    private var pendingTrigger: CFTimeInterval?

    /// What's watched in the session, as it last was.
    private struct State: Equatable {
        var id: MediaItem.ID?
        var presented = false
        var phase = CardSession.FullScreenPhase.closed
        var presentation = 0
        var tile: CGRect?
    }
    private var last = State()

    private init(session: CardSession, file: URL) {
        self.session = session
        self.file = file
    }

    private func start() {
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil)
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, activity in
            let now = CACurrentMediaTime()
            MainActor.assumeIsolated { self?.mainThread(activity, at: now) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        busyObserver = observer
        // For finding each transition in a screen recording, whose clock is the Mac's.
        write(["kind": "start", "wall": Date.now.timeIntervalSince1970])
        last = track()
    }

    private func mainThread(_ activity: CFRunLoopActivity, at now: CFTimeInterval) {
        if activity == .afterWaiting {
            busySince = now
        } else if let since = busySince {
            if now - since >= 0.004 { busy.append((since, now)) }
            busySince = nil
        }
    }

    // MARK: What the script says

    /// The script is about to tap, close or step; the transition that follows is timed from here.
    func trigger() {
        pendingTrigger = CACurrentMediaTime()
    }

    /// A span of the script's own, such as a whole sequence, measured as transitions are.
    func begin(_ name: String, whileScrolling: Bool = false) {
        let now = CACurrentMediaTime()
        spans[name] = Transition(name: "script", label: label, shot: nil, start: now, trigger: nil, offset: offset, signpost: signposter.beginAnimationInterval("script", id: signposter.makeSignpostID()))
        spans[name]?.name = name
        spans[name]?.whileScrolling = whileScrolling
        spans[name]?.facts["span"] = true
    }

    func end(_ name: String) {
        guard let span = spans.removeValue(forKey: name) else { return }
        span.end = CACurrentMediaTime()
        finish(span)
    }

    func violation(_ message: String) {
        ActivityLog.problem("test", "Transition bench: \(message)")
        write(["kind": "violation", "label": label, "start": round(CACurrentMediaTime() - began), "message": message])
    }

    // MARK: Watching the session

    /// Reads what's watched, and asks to hear of the next change to it. The change is noted at the
    /// moment it's about to happen and read once the code making it has finished.
    private func track() -> State {
        withObservationTracking {
            State(id: session.fullScreenID, presented: session.fullScreenPresented, phase: session.fullScreenPhase,
                  presentation: session.fullScreenPresentation, tile: session.fullScreenTile)
        } onChange: { [weak self] in
            let now = CACurrentMediaTime()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed(at: now) } }
        }
    }

    private func changed(at now: CFTimeInterval) {
        let state = track()
        defer { last = state }
        if state.presented != last.presented {
            open?.presentedFlips += 1
            close?.presentedFlips += 1
        }

        if state.phase == .opening, last.phase != .opening {
            if let close { end(close, at: now, interrupted: true) }
            begin(open: state.id, at: now)
            // Turned back on its way into its tile, rather than a new photo from the grid.
            if last.phase == .closing, state.presentation == last.presentation { open?.facts["reversed"] = true }
        } else if let id = state.id, let lastID = last.id, id != lastID, state.phase == .opening || state.phase == .open {
            if let open { open.facts["steppedDuringOpen"] = true }
            beginStep(to: id, at: now)
        }

        if state.presented, !last.presented, let open, open.changed == nil {
            open.changed = now
            open.facts["framesBeforePresent"] = frames.filter { $0.timestamp > open.start && $0.timestamp < now }.count
            open.end = now + Self.openSettle
        }
        if state.phase == .open, last.phase != .open, let open {
            open.facts["landedMs"] = ms(now - open.start)
        }

        if state.phase == .closing, last.phase != .closing, let id = state.id {
            if let open { end(open, at: now, interrupted: open.end.map { now < $0 } ?? true) }
            if let step { end(step, at: now, interrupted: true) }
            beginClose(of: id, at: now)
        }
        if !state.presented, last.presented, let close, close.changed == nil {
            close.changed = now
        }
        if state.phase == .closing, last.phase == .closing, state.tile != last.tile, let close {
            close.facts["retargets"] = (close.facts["retargets"] as? Int ?? 0) + 1
        }
        if state.phase == .closed, last.phase != .closed {
            if let open { end(open, at: now, interrupted: true) }
            if let step { end(step, at: now, interrupted: true) }
            if let close {
                // Closed before the photo had grown, which it then never had to shrink from.
                if close.changed == nil { close.changed = now }
                close.facts["closeToNilMs"] = ms(now - close.start)
                if let shot = close.shot, let tile = session.layout.tiles[shot], let headed = last.tile {
                    close.facts["landingErrorPt"] = Double(abs(tile.minX - headed.minX) + abs(tile.minY - headed.minY) + abs(tile.width - headed.width) + abs(tile.height - headed.height)).rounded()
                }
                close.end = now + Self.closeFade
            }
        }
    }

    private var offset: Double { session.layout.scroll.contentOffset.y }

    private func takeTrigger(_ now: CFTimeInterval) -> CFTimeInterval? {
        defer { pendingTrigger = nil }
        // A trigger with nothing following it soon was for something else.
        return pendingTrigger.flatMap { now - $0 < 0.5 ? $0 : nil }
    }

    private func begin(open id: MediaItem.ID?, at now: CFTimeInterval) {
        let transition = Transition(name: "open", label: label, shot: id, start: now, trigger: takeTrigger(now), offset: offset,
                                    signpost: signposter.beginAnimationInterval("open", id: signposter.makeSignpostID()))
        // Without a tile on screen the photo can only fade in, not grow out of it.
        transition.facts["sourceTile"] = session.fullScreenTile != nil
        transition.facts["shotKind"] = session.item(id)?.kind == .video ? "clip" : "photo"
        open = transition
    }

    private func beginClose(of id: MediaItem.ID, at now: CFTimeInterval) {
        let transition = Transition(name: "close", label: label, shot: id, start: now, trigger: takeTrigger(now), offset: offset,
                                    signpost: signposter.beginAnimationInterval("close", id: signposter.makeSignpostID()))
        // Whether the tile was where it shows clear of the bars before the grid scrolled to it.
        let layout = session.layout
        transition.facts["tileClear"] = session.focusedID.flatMap { layout.tiles[$0] }.map { layout.isClear($0, margin: 0) } ?? false
        transition.facts["closesInPlace"] = session.fullScreenClosesInPlace
        func tenths(_ value: CGFloat) -> Double { (Double(value) * 10).rounded() / 10 }
        func rect(_ rect: CGRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height].map(tenths) }
        if let tile = session.fullScreenTile { transition.facts["headedFor"] = rect(tile) }
        transition.facts["viewport"] = rect(layout.viewport)
        let insets = layout.scroll.contentInsets
        transition.facts["insets"] = [insets.top, insets.bottom].map(tenths)
        transition.facts["container"] = [layout.scroll.containerSize.width, layout.scroll.containerSize.height].map(tenths)
        close = transition
    }

    private func beginStep(to id: MediaItem.ID, at now: CFTimeInterval) {
        if let step { end(step, at: now, interrupted: true) }
        let transition = Transition(name: "step", label: label, shot: id, start: now, trigger: takeTrigger(now), offset: offset,
                                    signpost: signposter.beginAnimationInterval("step", id: signposter.makeSignpostID()))
        transition.changed = now
        transition.end = now + Self.stepWindow
        step = transition
    }

    private func end(_ transition: Transition, at now: CFTimeInterval, interrupted: Bool) {
        transition.end = now
        transition.interrupted = interrupted
        finish(transition)
    }

    // MARK: Frames

    @objc private func tick(_ link: CADisplayLink) {
        frames.append(Frame(timestamp: link.timestamp, target: link.targetTimestamp, scroll: session.layout.scroll.contentOffset.y))
        let now = CACurrentMediaTime()
        if let open, open.facts["shotKind"] as? String == "clip", open.facts["clipReadyMs"] == nil, let shot = open.shot, session.readyClip == shot {
            open.facts["clipReadyMs"] = ms(now - open.start)
        }
        for transition in [open, close, step].compactMap(\.self) {
            if let end = transition.end, end <= now {
                finish(transition)
            } else if now - transition.start > Self.giveUp {
                transition.end = now
                transition.facts["gaveUp"] = true
                finish(transition)
            }
        }
    }

    private func finish(_ transition: Transition) {
        if transition === open { open = nil }
        if transition === close { close = nil }
        if transition === step { step = nil }
        let start = transition.start, end = transition.end ?? CACurrentMediaTime()
        signposter.endInterval(transition.signpostName, transition.signpost)

        let shown = frames.indices.filter { frames[$0].timestamp >= start && frames[$0].timestamp <= end }
        let counted = shown.filter { $0 > 0 && (!transition.whileScrolling || frames[$0].scroll != frames[$0 - 1].scroll) }
        let gaps = counted.map { frames[$0].timestamp - frames[$0 - 1].timestamp }
        // The display's own frame time: the shortest gap the link has seen lately.
        let period = frames.suffix(240).indices.dropFirst().map { frames[$0].target - frames[$0].timestamp }.filter { $0 > 0.004 }.min() ?? 1.0 / 60
        let hitches = gaps.filter { $0 > period * 1.5 }
        let longestBusy = busy.filter { $0.end > start && $0.start < end }.map { min($0.end, end) - max($0.start, start) }.max() ?? 0

        var line: [String: Any] = [
            "kind": "interval", "name": transition.name, "label": transition.label,
            "start": round(start - began), "durationMs": ms(end - start),
            "frames": shown.count, "expectedFrames": Int(((end - start) / period).rounded()),
            "hitches": hitches.count, "hitchMs": ms(hitches.reduce(0) { $0 + $1 - period }),
            "longestFrameMs": ms(gaps.max() ?? 0), "mainLongestMs": ms(longestBusy), "periodMs": ms(period),
            "presentedFlips": transition.presentedFlips,
            "offsetStart": round(transition.offsetStart), "offsetEnd": round(offset),
            "interrupted": transition.interrupted,
        ]
        // When in the transition the main thread stalled and frames came late, to tell work done
        // before an animation starts from work done during it or as it lands.
        line["stalls"] = busy.filter { $0.end > start && $0.start < end && $0.end - $0.start >= 0.008 }
            .map { [ms($0.start - start), ms($0.end - $0.start)] }
        line["lateFrames"] = counted.filter { frames[$0].timestamp - frames[$0 - 1].timestamp > period * 1.5 }
            .map { [ms(frames[$0 - 1].timestamp - start), ms(frames[$0].timestamp - frames[$0 - 1].timestamp)] }
        if let shot = transition.shot { line["shot"] = shot }
        if let changed = transition.changed {
            let from = transition.trigger ?? transition.start
            line["triggerToChangeMs"] = ms(changed - from)
            if let first = frames.first(where: { $0.timestamp > changed }) {
                line["firstFrameAfterChangeMs"] = ms(first.target - from)
            }
        }
        for (key, value) in transition.facts { line[key] = value }
        write(line)
        // Only the last few seconds are ever looked at.
        if frames.count > 4000 { frames.removeFirst(frames.count - 2000) }
        if busy.count > 4000 { busy.removeFirst(busy.count - 2000) }
    }

    private func write(_ line: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
              let handle = try? FileHandle(forWritingTo: file)
        else { return }
        data.append(0x0A)
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    }

    private func ms(_ seconds: CFTimeInterval) -> Double { (seconds * 10_000).rounded() / 10 }
    private func round(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
}
#endif
