// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Takeup

/// Undo and Redo as the Edit menu has them, with each window in turn given the keyboard.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
final class UndoCommandsTests {
    @Observable
    final class Typed { var text = "nas" }

    private struct Field: View {
        @Bindable var typed: Typed
        var body: some View { Form { SettingsField("Server", text: $typed.text, prompt: "") }.formStyle(.grouped) }
    }

    private let session: CardSession
    private let typed = Typed()
    private let cardWindow: NSWindow
    private let otherWindow: NSWindow
    private var keyWindow: NSWindow?
    private var undo: EditUndo!

    /// One shot of two has been rejected.
    init() async throws {
        let root = try makeCard(["DCIM/100_UNDO/UNDO0001.JPG": 101, "DCIM/100_UNDO/UNDO0002.JPG": 102])
        session = CardSession(library: NASIndex(), rejects: RejectMemory(fileURL: root.appending(path: "rejects.json")))
        await session.open(root)
        session.mark([try #require(session.items.first).id], rejected: true)

        let size = CGSize(width: 400, height: 200)
        cardWindow = .forTesting(size: size, styleMask: .titled)
        otherWindow = .forTesting(size: size, styleMask: .titled)
        undo = EditUndo(session: { [session] in session }, keyWindow: { [weak self] in self?.keyWindow })
        cardWindow.host(Color.clear.undoesCard(with: undo))
        otherWindow.host(Field(typed: typed))
        cardWindow.orderFrontOffScreen()
        otherWindow.orderFrontOffScreen()
        try await settle()
    }

    isolated deinit {
        cardWindow.close()
        otherWindow.close()
    }

    /// Long enough to show that nothing came of what was done.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(300))
        // As AppKit does after each event.
        NSApp.updateWindows()
    }

    private func settle(until outcome: () -> Bool) async throws {
        // A few turns of the run loop first, in which AppKit closes the undo group of what was typed.
        try await Task.sleep(for: .milliseconds(50))
        try await until("the field shows the change", timeout: .seconds(5), outcome)
        NSApp.updateWindows()
    }

    private func type(_ text: String, in window: NSWindow) async throws {
        func field(in view: NSView) -> NSTextField? { (view as? NSTextField) ?? view.subviews.lazy.compactMap(field).first }
        let found: NSTextField = try #require(window.contentView.flatMap(field))
        window.makeFirstResponder(found)
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: editor.string.count, length: 0))
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await settle { typed.text.hasSuffix(text) }
    }

    @Test func typingInAnotherWindowIsUndoneRatherThanTheCard() async throws {
        keyWindow = otherWindow
        try await settle()
        #expect(!undo.canUndo)
        undo.undo()
        #expect(session.allShots(in: .rejected).count == 1)

        try await type(".local", in: otherWindow)
        #expect(typed.text == "nas.local")
        #expect(undo.canUndo && !undo.canRedo)
        #expect(undo.undoTitle != session.undoTitle)
        undo.undo()
        try await settle { typed.text == "nas" }
        #expect(typed.text == "nas")
        #expect(undo.canRedo)
        undo.redo()
        try await settle { typed.text == "nas.local" }
        #expect(typed.text == "nas.local")
        #expect(session.allShots(in: .rejected).count == 1)
    }

    @Test func theCardIsUndoneInItsOwnWindow() async throws {
        keyWindow = otherWindow
        try await type(".local", in: otherWindow)
        keyWindow = cardWindow
        // As when nothing in it has been given the keyboard.
        cardWindow.makeFirstResponder(nil)
        try await settle()
        #expect(undo.canUndo && !undo.canRedo)
        #expect(undo.undoTitle == "Undo Reject")
        undo.undo()
        #expect(session.allShots(in: .rejected).isEmpty)
        #expect(undo.canRedo)
        #expect(undo.redoTitle == session.redoTitle)
        undo.redo()
        #expect(session.allShots(in: .rejected).count == 1)
        #expect(typed.text == "nas.local")
    }

    @Test func typingInTheCardsWindowIsUndoneFirst() async throws {
        cardWindow.host(Field(typed: typed).undoesCard(with: undo))
        keyWindow = cardWindow
        try await settle()
        try await type(".local", in: cardWindow)
        undo.undo()
        try await settle { typed.text == "nas" }
        #expect(typed.text == "nas")
        #expect(session.allShots(in: .rejected).count == 1)
    }
}
#endif
