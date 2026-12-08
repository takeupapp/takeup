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
            let arrows = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow]
            let plain = (arrows + [UIKeyCommand.inputEscape, " ", "x", "b", "k"]).map { ($0, UIKeyModifierFlags()) }
            let modified = (arrows + ["x", "b"]).map { ($0, UIKeyModifierFlags.shift) } + [("a", .command)]
            return (plain + modified).map { input, modifiers in
                let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(pressed))
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
        }

        /// `onKey` asks the window's content to take the keyboard back. This keeps it until the
        /// content does, which can wait for an animation to end, so keys pressed meanwhile still land.
        @objc private func pressed(_ command: UIKeyCommand) {
            if let input = command.input { onKey(Self.key(for: input), command.modifierFlags) }
        }

        private static func key(for input: String) -> KeyEquivalent {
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
}
