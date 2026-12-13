// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// Takeup's keys for when the window's content doesn't hold the keyboard, as after some menus
/// and sheets close: while `isEnabled` and the window lacks the keyboard, this takes it itself.
/// Otherwise `onKeyPress` handles the keys and these aren't reached.
struct KeyboardFallback: UIViewControllerRepresentable {
    /// Whether Takeup's keys apply, i.e. no sheet or picker is up.
    let isEnabled: Bool
    let windowHasKeyboard: Bool
    let onKey: (_ key: KeyEquivalent, _ modifiers: UIKeyModifierFlags) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onKey = onKey
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onKey = onKey
        controller.isEnabled = isEnabled
        controller.windowHasKeyboard = windowHasKeyboard
    }

    final class Controller: UIViewController {
        var onKey: (KeyEquivalent, UIKeyModifierFlags) -> Void = { _, _ in }
        var isEnabled = false {
            didSet {
                guard isEnabled != oldValue else { return }
                if isEnabled { takeKeyboardSoon() } else if isFirstResponder { resignFirstResponder() }
            }
        }
        var windowHasKeyboard = true {
            didSet { if !windowHasKeyboard, oldValue { takeKeyboardSoon() } }
        }
        private var wantsKeyboard: Bool { isEnabled && !windowHasKeyboard }

        override var canBecomeFirstResponder: Bool { wantsKeyboard }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            takeKeyboardSoon()
        }

        /// After a moment, so the window's content gets the first chance at the keyboard.
        private func takeKeyboardSoon() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, wantsKeyboard, view.window != nil, !isFirstResponder else { return }
                if becomeFirstResponder() { ActivityLog.note("keyboard", "The window lost the keyboard, so Takeup's fallback took it") }
            }
        }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override var keyCommands: [UIKeyCommand]? {
            guard isEnabled else { return nil }
            return Self.bindings.map { binding in
                let command = UIKeyCommand(input: binding.input, modifierFlags: binding.modifiers, action: #selector(pressed))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        /// `onKey` asks the window's content to take the keyboard back. This keeps it until the
        /// content does, which can wait for an animation to end, so keys pressed meanwhile still land.
        @objc private func pressed(_ command: UIKeyCommand) {
            if let input = command.input { onKey(KeyboardFallback.key(for: input), command.modifierFlags) }
        }

        private static let bindings = KeyboardFallback.bindings(for: CardSession.navigationKeys)
    }

    struct KeyBinding: Equatable {
        let input: String
        let modifiers: UIKeyModifierFlags
    }

    /// The window's keys that only mean something with ⌘. The rest are left to the system with
    /// it, ⌘Z among them.
    private static let commandKeys: Set<KeyEquivalent> = ["a"]

    /// A key command for each of the window's keys, so the fallback takes whatever the window
    /// does: with ⇧ as well for the arrows, which extend, and for a letter listed as a capital.
    static func bindings(for keys: Set<KeyEquivalent>) -> [KeyBinding] {
        keys.flatMap { key -> [KeyBinding] in
            let input = input(for: key)
            if commandKeys.contains(key) { return [KeyBinding(input: input, modifiers: .command)] }
            if key.character.isUppercase { return [KeyBinding(input: input.lowercased(), modifiers: .shift)] }
            if CardSession.Direction(key) != nil { return [KeyBinding(input: input, modifiers: []), KeyBinding(input: input, modifiers: .shift)] }
            return [KeyBinding(input: input, modifiers: [])]
        }
    }

    private static func input(for key: KeyEquivalent) -> String {
        switch key {
        case .leftArrow: UIKeyCommand.inputLeftArrow
        case .rightArrow: UIKeyCommand.inputRightArrow
        case .upArrow: UIKeyCommand.inputUpArrow
        case .downArrow: UIKeyCommand.inputDownArrow
        case .escape: UIKeyCommand.inputEscape
        default: String(key.character)
        }
    }

    static func key(for input: String) -> KeyEquivalent {
        switch input {
        case UIKeyCommand.inputLeftArrow: .leftArrow
        case UIKeyCommand.inputRightArrow: .rightArrow
        case UIKeyCommand.inputUpArrow: .upArrow
        case UIKeyCommand.inputDownArrow: .downArrow
        case UIKeyCommand.inputEscape: .escape
        default: KeyEquivalent(Character(input))
        }
    }
}
