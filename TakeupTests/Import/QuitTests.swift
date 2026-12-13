// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
#endif
import Foundation
import Testing
@testable import Takeup

extension ImporterEraseTests {
    /// What the importer was up to each time it said the app might quit.
    private final class Answers { var all: [Bool] = [] }

    /// What's headed to `elsewhere` goes there, and the rest to the NAS.
    private func importer(asking asked: Answers, elsewhere: NAS.Target? = nil, setting: EraseMode = .now) -> Importer {
        let importer = Importer(seesCards: true, target: { destination in
            if let elsewhere, destination == elsewhere.destination { elsewhere } else { NAS.target(for: destination) }
        }, eraseSetting: { setting }, notify: { _, _ in })
        importer.onIdle = { [weak importer] in if let importer { asked.all.append(importer.canQuitUnasked) } }
        return importer
    }

    /// Quitting would ask about the card being copied, and hold up the copying until it's answered.
    @Test func uploadsEndingWhileAnotherCardIsCopiedDoNotQuit() async throws {
        let held = try HeldNAS()
        defer { held.release() }
        let (plan, target) = try await planHeld(at: held)
        let asked = Answers()
        let importer = importer(asking: asked, elsewhere: target)
        importer.startWorking()
        try await copyCard(importer, .now, rejecting: false)
        importer.finish(.leave)
        asked.all = []
        importer.start(plan, eraseMode: .now)
        try connectNAS()
        importer.nudge()
        try await until("the first import is uploaded") { !asked.all.isEmpty || importer.step != .copying }
        try #require(importer.step == .copying)
        #expect(asked.all == [false])

        held.release()
        try await until("the second is copied") { importer.step != .copying }
        #expect(!importer.canQuitUnasked)
        importer.finish(.leave)
        try await until("the second is uploaded") { asked.all.last == true }
        #expect(importer.history.count == 2)
        await importer.retire()
    }

    /// The question is asked over the window, but the card can be pulled out without it.
    @Test func aCardPulledAfterItsUploadEndsLetsTheAppQuit() async throws {
        try connectNAS()
        let asked = Answers()
        let importer = importer(asking: asked)
        importer.startWorking()
        try await copyCard(importer, .now)
        try await until("it's uploaded") { !asked.all.isEmpty }
        #expect(importer.step == .choosing)
        #expect(asked.all == [false])
        importer.cardRemoved(card)
        #expect(asked.all == [false, true])
        await importer.retire()
    }

    /// As when this device is full. The next launch would carry out what was called off.
    @Test func anEraseCalledOffButNotSavedKeepsTheAppOpenUntilItIs() async throws {
        let asked = Answers()
        let importer = importer(asking: asked, setting: .afterUpload)
        importer.startWorking()
        try await copyCard(importer, .afterUpload)
        importer.finish(.eraseWhenUploaded)
        let records = ImportRecord.folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: records)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: records) }
        importer.cardRemoved(card)
        try #require(!importer.waitsToErase && ImportRecord.all().contains(where: \.erasesWhenUploaded))
        try connectNAS()
        asked.all = []
        importer.retryAll()
        try await until("the upload ends") { importer.pendingJobs.isEmpty && importer.activity == .idle && !asked.all.isEmpty }
        #expect(!asked.all.contains(true))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: records)
        importer.nudge()
        try await until("the app may quit") { asked.all.last == true }
        #expect(ImportRecord.all().filter(\.erasesWhenUploaded).isEmpty)
        await importer.retire()
    }
}

#if os(macOS)
struct WindowTests {
    private final class Window: NSWindow {
        var isShown = false, isInDock = false
        override var isVisible: Bool { isShown }
        override var isMiniaturized: Bool { isInDock }
        override var canBecomeMain: Bool { isShown }
    }

    private func window(visible: Bool = false, miniaturized: Bool = false) -> Window {
        let window = Window()
        window.isReleasedWhenClosed = false
        window.isShown = visible
        window.isInDock = miniaturized
        return window
    }

    @Test func onlyClosedWindowsAreGone() {
        #expect(AppDelegate.hasWindow([window(visible: true)], isHidden: false))
        #expect(AppDelegate.hasWindow([window(), window(miniaturized: true)], isHidden: false))
        #expect(AppDelegate.hasWindow([window()], isHidden: true))
        #expect(!AppDelegate.hasWindow([window()], isHidden: false))
        #expect(!AppDelegate.hasWindow([], isHidden: false))
    }
}
#endif
