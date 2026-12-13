// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Undo and Redo in the Edit menu: the open card's own history in the card's window (see
/// `CardSession.undo()`), and what's being typed in any text field, as AppKit's own items do.
struct UndoCommands: Commands {
    let undo: EditUndo

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(undo.undoTitle) { undo.undo() }
                .keyboardShortcut("z")
                .disabled(!undo.canUndo)
            Button(undo.redoTitle) { undo.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!undo.canRedo)
        }
    }
}

/// Whose history Undo and Redo work on.
@Observable
final class EditUndo {
    private struct Titles: Equatable {
        var canUndo = false
        var canRedo = false
        var undo = "Undo"
        var redo = "Redo"
    }

    /// Copied from the `UndoManager` of what has the keyboard, which isn't observable; nil when it's the card's turn.
    private var typing: Titles?

    @ObservationIgnored fileprivate(set) weak var cardWindow: NSWindow?
    @ObservationIgnored private let session: () -> CardSession
    @ObservationIgnored private let keyWindow: () -> NSWindow?
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(session: @escaping () -> CardSession, keyWindow: @escaping () -> NSWindow? = { NSApp.keyWindow }) {
        self.session = session
        self.keyWindow = keyWindow
        // Posted after every event, so also once the keyboard has changed hands or a letter is typed.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    var canUndo: Bool { typing?.canUndo ?? session().canUndo }
    var canRedo: Bool { typing?.canRedo ?? session().canRedo }
    var undoTitle: String { typing?.undo ?? session().undoTitle }
    var redoTitle: String { typing?.redo ?? session().redoTitle }

    func undo() {
        guard let responder = typingResponder else { return session().undo() }
        if let manager = responder.undoManager, manager.canUndo {
            manager.undo()
            noteChange(in: responder)
        }
    }

    func redo() {
        guard let responder = typingResponder else { return session().redo() }
        if let manager = responder.undoManager, manager.canRedo {
            manager.redo()
            noteChange(in: responder)
        }
    }

    /// Undoing changes what a SwiftUI text field shows but not its binding (macOS 26), so the mistyped
    /// text would still be used.
    private func noteChange(in responder: NSResponder) {
        (responder as? NSTextView)?.didChangeText()
    }

    /// What has the keyboard, unless that's the card.
    private var typingResponder: NSResponder? {
        guard let window = keyWindow(), window !== cardWindow || (window.firstResponder as? NSText)?.isEditable == true else { return nil }
        return window.firstResponder ?? window
    }

    private func refresh() {
        let titles = typingResponder.map { responder in
            guard let manager = responder.undoManager else { return Titles() }
            return Titles(canUndo: manager.canUndo, canRedo: manager.canRedo, undo: manager.undoMenuItemTitle, redo: manager.redoMenuItemTitle)
        }
        if titles != typing { typing = titles }
    }
}

extension View {
    /// Has Undo and Redo work on the card while this view's window has the keyboard.
    func undoesCard(with undo: EditUndo) -> some View {
        background(WindowReader { undo.cardWindow = $0 })
    }
}

private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.found = found
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        var found: (NSWindow) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}
