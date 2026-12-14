// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE && os(iOS)
import Foundation

/// Opens a test card and runs a scripted sequence of full-screen transitions on it, on timers
/// a UI test can't keep, as XCTest waits for the app to go idle before each event. Each step calls
/// what a tap, swipe or key reaches, and `FrameProbe` measures what follows. Driven by
/// `TakeupPadUITests/TransitionBench.swift`; see `Tools/bench-transitions.sh`.
///
/// In the sandbox only:
///   TAKEUP_BENCH_CARD=mixed|large   the test card to open, made once in TAKEUP_BENCH_CARDS (or the sandbox)
///   TAKEUP_SCRIPT=<sequence>        what to run once it has opened; without one, `ready` is written
///                                   for a UI test's own gestures
/// `script-done` is written in the sandbox at the end.
final class TransitionScript {
    /// The task asking is the window's, which a new window would start again.
    private static var hasRun = false

    static func runIfAsked(model: AppModel) async {
        let environment = ProcessInfo.processInfo.environment
        guard !hasRun, let sandbox = Sandbox.folder, let name = environment["TAKEUP_BENCH_CARD"],
              let contents = TestCardContents(rawValue: name)
        else { return }
        hasRun = true
        let session = model.session
        let probe = FrameProbe.startIfAsked(session: session)
        let cards = environment["TAKEUP_BENCH_CARDS"].map { URL(filePath: $0, directoryHint: .isDirectory) } ?? sandbox
        do {
            let card = try await Self.card(contents, in: cards)
            await model.open(card)
        } catch {
            probe?.violation("The test card couldn't be made: \(error)")
            return
        }
        let script = TransitionScript(session: session, probe: probe, sandbox: sandbox)
        guard await script.waitForGrid() else {
            probe?.violation("The card's grid didn't appear")
            script.write("script-done")
            return
        }
        guard let sequence = environment["TAKEUP_SCRIPT"] else {
            probe?.label = "gesture"
            script.write("ready")
            return
        }
        await script.run(sequence)
        probe?.label = "ui-check"
        script.write("script-done")
    }

    /// Made once and kept, as the large card takes a while; nothing opening it changes it.
    private static func card(_ contents: TestCardContents, in folder: URL) async throws -> URL {
        let card = folder.appending(path: contents.cardName, directoryHint: .isDirectory)
        if card.fileExists { return card }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unfinished = folder.appending(path: ".unfinished-\(UUID().uuidString)", directoryHint: .isDirectory)
        try await contents.fill(unfinished)
        // Another run may have finished making it meanwhile.
        if card.fileExists {
            try? FileManager.default.removeItem(at: unfinished)
        } else {
            try FileManager.default.moveItem(at: unfinished, to: card)
        }
        return card
    }

    private let session: CardSession
    private let probe: FrameProbe?
    private let sandbox: URL
    private static let settle = 900

    private init(session: CardSession, probe: FrameProbe?, sandbox: URL) {
        self.session = session
        self.probe = probe
        self.sandbox = sandbox
    }

    private func write(_ name: String) {
        FileManager.default.createFile(atPath: sandbox.appending(path: name).path(percentEncoded: false), contents: Data())
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: sandbox.appending(path: name).path(percentEncoded: false))
    }

    private func run(_ sequence: String) async {
        probe?.label = sequence
        probe?.begin(sequence)
        defer { probe?.end(sequence) }
        switch sequence {
        case "open-close": await openClose()
        case "landing": await landing()
        case "interrupt": await interrupt()
        case "clip": await clips()
        case "step": await steps()
        case "step-during-open": await stepDuringOpen()
        case "end-of-card": await endOfCard()
        case "big": await big()
        case "grid-step": await gridSteps()
        case "grid-scroll": await gridScroll()
        default: probe?.violation("No sequence \(sequence)")
        }
    }

    // MARK: Sequences

    private func openClose() async {
        let photos = visible(kind: .photo)
        guard !photos.isEmpty else { probe?.violation("No photos on screen"); return }
        // The first open since launch, which on the phone showed no zoom.
        await openAndClose(photos[0], label: "open-close/cold")
        for index in 0..<10 {
            await openAndClose(photos[(index + 1) % photos.count], label: "open-close/warm")
        }
    }

    /// A shot of each shape and kind the card has opened and closed, for the frames as the photo
    /// lands to be compared with its tile's: a landscape and a portrait photo, a clip and a stack,
    /// and all but the clip again once rejected, which are then kept again.
    private func landing() async {
        let shots = session.displayOrder
        let kinds: [(String, (MediaItem) -> Bool)] = [
            ("landscape", { $0.kind == .photo && $0.aspectRatio > 1 && self.session.stack(of: $0.id) == nil }),
            ("portrait", { $0.kind == .photo && $0.aspectRatio < 1 && self.session.stack(of: $0.id) == nil }),
            ("clip", { $0.kind == .video }),
            ("stack", { self.session.stack(of: $0.id) != nil }),
        ]
        let cases = kinds.compactMap { name, matches in
            (shots.first { matches($0) && isClear($0.id) } ?? shots.first(where: matches)).map { ($0.id, name) }
        }
        guard let first = cases.first else { probe?.violation("The card has no shots"); return }
        await openAndClose(first.0, label: "landing/warmup")
        for _ in 0..<2 {
            for (shot, name) in cases { await openAndClose(shot, label: "landing/\(name)") }
        }
        let rejected = cases.filter { $0.1 != "clip" }
        session.toggleRejected(rejected.map(\.0))
        await wait(Self.settle)
        for _ in 0..<2 {
            for (shot, name) in rejected { await openAndClose(shot, label: "landing/rejected-\(name)") }
        }
        session.toggleRejected(rejected.map(\.0))
    }

    /// Each gesture arriving in each phase of full screen, as `CardSession.toggleFullScreen` and
    /// the methods by it say it should go.
    private func interrupt() async {
        let photos = visible(kind: .photo)
        guard photos.count >= 4 else { probe?.violation("Too few photos on screen"); return }
        await openAndClose(photos[0], label: "interrupt/warmup")
        var turn = 0
        func next() -> MediaItem.ID {
            turn += 1
            return photos[turn % photos.count]
        }
        // Closing as the photo grows turns it back from wherever it is, even before it has begun.
        for delay in [0, 80, 150, 250] {
            for _ in 0..<3 {
                label("interrupt/open-then-close-\(delay)")
                tap(next())
                if delay > 0 { await wait(delay) }
                close()
                // Asked for before the photo is even up, it's gone at once, and never grows.
                if delay == 0, session.fullScreenPhase != .closed || session.fullScreenPresented {
                    probe?.violation("Closing as full screen was opened left it \(session.fullScreenPhase), presented \(session.fullScreenPresented)")
                }
                await settleClosed()
            }
        }
        // A tap on another shot as one shrinks back opens that one.
        for delay in [80, 150, 250] {
            for _ in 0..<3 {
                label("interrupt/close-then-open-\(delay)")
                let first = next(), second = next()
                tap(first)
                await wait(Self.settle)
                close()
                await wait(delay)
                tap(second)
                await expectOpen(second)
                await wait(Self.settle)
                close()
                await settleClosed()
            }
        }
        // The same shot tapped as it shrinks back turns back, and Space does the same.
        for delay in [80, 150] {
            for again in ["tap", "toggle"] {
                label("interrupt/close-then-\(again)-same-\(delay)")
                let shot = next()
                tap(shot)
                await wait(Self.settle)
                close()
                let presentation = session.fullScreenPresentation
                await wait(delay)
                if again == "tap" { tap(shot) } else { toggle() }
                await expectOpen(shot)
                if session.fullScreenPresentation != presentation {
                    probe?.violation("Opening \(shot) again as it closed put up another photo rather than turning it back")
                }
                await wait(Self.settle)
                close()
                await settleClosed()
            }
        }
        // A step as the photo grows is taken once it has landed.
        for delay in [0, 60, 150] {
            label("interrupt/step-during-open-\(delay)")
            let shot = next()
            tap(shot)
            if delay > 0 { await wait(delay) }
            step(.right, animated: true)
            let order = session.fullScreenOrder
            if let at = order.firstIndex(of: shot), order.indices.contains(at + 1) { await expectOpen(order[at + 1]) }
            await wait(Self.settle)
            close()
            await settleClosed()
        }
        // A swipe sideways as the photo shrinks back moves neither full screen nor the grid's cursor.
        for _ in 0..<3 {
            label("interrupt/swipe-while-closing")
            let shot = next()
            tap(shot)
            await wait(Self.settle)
            close()
            await wait(60)
            let focus = session.focusedID
            probe?.trigger()
            session.stepFullScreen(1, animated: true)
            if session.focusedID != focus || session.fullScreenPhase != .closing {
                probe?.violation("A swipe as \(shot) closed moved the cursor to \(session.focusedID ?? "nothing"), phase \(session.fullScreenPhase)")
            }
            await settleClosed()
        }
        for _ in 0..<3 {
            label("interrupt/double-open")
            let shot = next()
            tap(shot)
            tap(shot)
            await expectOpen(shot)
            await wait(Self.settle)
            close()
            await settleClosed()

            label("interrupt/double-close")
            tap(shot)
            await wait(Self.settle)
            close()
            close()
            await settleClosed()
        }
    }

    private func clips() async {
        let clips = session.displayOrder.filter { $0.kind == .video }.map(\.id)
        guard !clips.isEmpty else { probe?.violation("No clips on the card"); return }
        if let photo = visible(kind: .photo).first { await openAndClose(photo, label: "clip/warmup") }
        for round in 0..<3 {
            for (index, clip) in clips.enumerated() {
                // The first clip since launch is the one the phone froze on.
                label(round == 0 && index == 0 ? "clip/first-open-play-close" : "clip/open-play-close")
                await show(clip)
                tap(clip)
                if await !until(seconds: 5, { self.session.readyClip == clip }) {
                    probe?.violation("Clip \(clip) didn't show its first frame within 5 s")
                }
                await wait(1000)
                close()
                await settleClosed()
            }
        }
        for _ in 0..<3 {
            for clip in clips {
                label("clip/open-close-200")
                tap(clip)
                await wait(200)
                close()
                await settleClosed()
            }
        }
    }

    private func steps() async {
        let order = session.displayOrder.map(\.id)
        guard let first = order.first, let last = order.last, order.count > 2 else { return }
        if let photo = visible(kind: .photo).first { await openAndClose(photo, label: "step/warmup") }
        for _ in 0..<2 {
            await show(first)
            label("step/open")
            tap(first)
            await wait(Self.settle)
            for (pace, animated) in [(120, true), (33, false)] {
                label("step/right-\(pace)ms")
                for _ in 1..<order.count {
                    step(.right, animated: animated)
                    await wait(pace)
                }
                await expectOpen(last)
                await wait(Self.settle)
                label("step/left-\(pace)ms")
                for _ in 1..<order.count {
                    step(.left, animated: animated)
                    await wait(pace)
                }
                await expectOpen(first)
                await wait(Self.settle)
            }
            label("step/close")
            close()
            await settleClosed()
        }
    }

    private func stepDuringOpen() async {
        let photos = visible(kind: .photo)
        guard photos.count > 1 else { return }
        await openAndClose(photos[0], label: "step-during-open/warmup")
        for index in 0..<6 {
            let shot = photos[index % (photos.count - 1)]
            label("step-during-open/60ms")
            tap(shot)
            await wait(60)
            step(.right, animated: true)
            let order = session.fullScreenOrder
            if let at = order.firstIndex(of: shot), order.indices.contains(at + 1) { await expectOpen(order[at + 1]) }
            await wait(Self.settle)
            close()
            await settleClosed()
        }
    }

    private func endOfCard() async {
        let order = session.displayOrder.map(\.id)
        guard let last = order.last, order.count > 4 else { return }
        if let photo = visible(kind: .photo).first { await openAndClose(photo, label: "end-of-card/warmup") }
        for _ in 0..<3 {
            await show(last)
            label("end-of-card/open-last")
            tap(last)
            await wait(Self.settle)
            label("end-of-card/back-3")
            for _ in 0..<3 {
                step(.left, animated: true)
                await wait(300)
            }
            await expectOpen(order[order.count - 4])
            label("end-of-card/forward-3")
            for _ in 0..<3 {
                step(.right, animated: true)
                await wait(300)
            }
            label("end-of-card/past-end")
            step(.right, animated: true)
            await wait(300)
            await expectOpen(last)
            label("end-of-card/close")
            close()
            await settleClosed()
        }
    }

    private func big() async {
        let order = session.displayOrder.map(\.id)
        guard order.count > 1700 else { probe?.violation("The large card has only \(order.count) shots"); return }
        if let photo = visible(kind: .photo).first { await openAndClose(photo, label: "big/warmup") }
        for start in [1500, 1540, 1580] {
            let shot = order[start]
            await show(shot)
            label("big/open")
            tap(shot)
            await wait(Self.settle)
            label("big/step-120ms")
            for _ in 0..<20 {
                step(.right, animated: true)
                await wait(120)
            }
            await expectOpen(order[start + 20])
            await wait(Self.settle)
            label("big/close")
            close()
            await settleClosed()
        }
    }

    /// Arrow keys in the grid of the large card, along rows and down columns, each pace measured
    /// as a span of its own, as the probe tells transitions apart only in full screen.
    private func gridSteps() async {
        let order = session.displayOrder.map(\.id)
        guard order.count > 1700 else { probe?.violation("The large card has only \(order.count) shots"); return }
        for start in [1500, 1580] {
            await show(order[start])
            for (pace, animated) in [(120, true), (33, false)] {
                for (direction, name) in [(CardSession.Direction.right, "right"), (.down, "down"), (.left, "left"), (.up, "up")] {
                    let span = "grid-step/\(name)-\(pace)ms"
                    label(span)
                    probe?.begin(span)
                    for _ in 0..<15 {
                        step(direction, animated: animated)
                        await wait(pace)
                    }
                    probe?.end(span)
                    await wait(Self.settle)
                }
            }
        }
    }

    /// Flinging the large card's grid with a finger, down then back up, each direction a span of
    /// its own. The UI test makes the gestures, which the script can't: each span starts as the
    /// script writes `ready-<direction>`, and ends once the test writes `flung-<direction>`.
    private func gridScroll() async {
        let order = session.displayOrder.map(\.id)
        guard order.count > 1700 else { probe?.violation("The large card has only \(order.count) shots"); return }
        await show(order[800])
        for direction in ["down", "up"] {
            let span = "grid-scroll/\(direction)"
            label(span)
            probe?.begin(span, whileScrolling: true)
            write("ready-\(direction)")
            let flung = await until(seconds: 60) { self.exists("flung-\(direction)") }
            probe?.end(span)
            if !flung { probe?.violation("The test didn't fling the grid \(direction)") }
            await wait(Self.settle)
        }
    }

    // MARK: Steps

    private func label(_ text: String) {
        probe?.label = text
    }

    /// As a tap on its tile.
    private func tap(_ id: MediaItem.ID) {
        probe?.trigger()
        session.handleClick(on: id)
    }

    /// As the Close button, or a swipe down.
    private func close() {
        probe?.trigger()
        session.closeFullScreen()
    }

    /// As Space.
    private func toggle() {
        probe?.trigger()
        session.toggleFullScreen()
    }

    /// As a swipe sideways, or an arrow key (held, without animation).
    private func step(_ direction: CardSession.Direction, animated: Bool) {
        probe?.trigger()
        session.moveFocus(direction, animated: animated)
    }

    private func openAndClose(_ id: MediaItem.ID, label text: String) async {
        label(text)
        await show(id)
        tap(id)
        await expectOpen(id)
        await wait(Self.settle)
        close()
        await settleClosed()
    }

    /// Scrolls the grid to the shot, as a finger would before tapping it. The grid scrolls only
    /// as far as it needs to, which on the iPhone can leave the tile under a bar; it's tapped
    /// wherever it lands, as long as it's on screen.
    private func show(_ id: MediaItem.ID) async {
        guard !isClear(id) else { return }
        session.highlightOnly(id)
        if await !until(seconds: 3, { self.isOnScreen(id) }) {
            probe?.violation("The grid didn't scroll to \(id)")
        }
        await wait(600)
    }

    private func isOnScreen(_ id: MediaItem.ID) -> Bool {
        session.layout.tiles[id].map { session.layout.viewport.contains($0) } ?? false
    }

    private func isClear(_ id: MediaItem.ID) -> Bool {
        session.layout.tiles[id].map { session.layout.isClear($0, margin: 10) } ?? false
    }

    private func visible(kind: MediaKind) -> [MediaItem.ID] {
        session.displayOrder.filter { $0.kind == kind && isClear($0.id) }.map(\.id)
    }

    private func waitForGrid() async -> Bool {
        let opened = await until(seconds: 120) {
            self.session.loading == nil && self.session.displayOrder.first.map { self.session.layout.tiles[$0.id] != nil } == true
        }
        // For the thumbnails to load, as they would before anyone tapped one.
        await wait(1500)
        return opened
    }

    // MARK: Checks

    private func expectOpen(_ id: MediaItem.ID) async {
        let open = await until(seconds: 1) { self.session.fullScreenPhase == .open && self.session.fullScreenID == id }
        guard !open else { return }
        probe?.violation("Expected \(id) open in full screen; found \(session.fullScreenID ?? "nothing"), \(session.fullScreenPhase)")
    }

    /// Waits for full screen to close, and puts it right if it didn't, so the next step starts afresh.
    private func settleClosed() async {
        let closed = await until(seconds: 1.5) { self.session.fullScreenPhase == .closed }
        if closed, session.fullScreenID == nil, !session.fullScreenPresented {
            await wait(Self.settle)
            return
        }
        probe?.violation("Full screen didn't close: shot \(session.fullScreenID ?? "none"), \(session.fullScreenPhase), presented \(session.fullScreenPresented)")
        session.closeFullScreen()
        if await !until(seconds: 1.5, { self.session.fullScreenPhase == .closed }) { session.endInteraction() }
        await wait(Self.settle)
    }

    private func wait(_ milliseconds: Int) async {
        try? await Task.sleep(for: .milliseconds(milliseconds), tolerance: .milliseconds(1))
    }

    private func until(seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(8), tolerance: .milliseconds(1))
        }
        return true
    }
}
#endif
