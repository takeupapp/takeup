import AppKit

/// Keeps the app running while there's uploading to do, whether or not its window is open.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var host = AppHost { [weak self] model in
        model.importer.onIdle = { self?.quitIfWindowless() }
    }
    private(set) lazy var undo = EditUndo(session: { [host] in host.model.session })
    private var importer: Importer { host.model.importer }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ErrorReporting.start()
        ActivityLog.noteLaunch()
        Diagnostics.shared.start()
        importer.startWorking()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Diagnostics.shared.noteQuit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !importer.hasUnsentWork && !importer.hasUnsaved && !importer.hasTestFilesToRemove
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Sample shots don't carry on next time.
        guard importer.hasUnsentWork || importer.hasTestFilesToRemove, !SampleShots.isOn else {
            ActivityLog.note("app", "Quit")
            return .terminateNow
        }
        let alert = NSAlert()
        if importer.step == .copying {
            alert.messageText = "Quit while copying \(importer.cardName)?"
            alert.informativeText = "The import will be canceled. Nothing on the card has been changed."
        } else if importer.step == .cleaning {
            alert.messageText = "Quit while erasing \(importer.cardName)?"
            alert.informativeText = "Anything already deleted from it is safe on this Mac or \(importer.destination.located). The rest stays on the card until you choose to erase it."
        } else if importer.export != nil {
            alert.messageText = "Quit before the copies are exported?"
            alert.informativeText = "Your shots are safe on this Mac. Export again to copy the rest."
        } else if importer.waitsToErase {
            alert.messageText = "Quit before the card is erased?"
            alert.informativeText = "Your shots are safe. Takeup carries on next time you open it, and erases the card then if it's still in the reader."
        } else {
            alert.messageText = "Quit before uploads finish?"
            alert.informativeText = "Your shots are safe on this Mac. Takeup carries on uploading them next time you open it."
        }
        #if TEST_MODE
        if !importer.hasUnsentWork {
            alert.messageText = "Quit before test files are removed?"
            alert.informativeText = "Takeup removes the rest the next time it opens in Test Mode."
        }
        #endif
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit")
        let quits = alert.runModal() == .alertSecondButtonReturn
        ActivityLog.note("app", quits ? "Quit with uploads unfinished (\(alert.messageText))" : "Kept running instead of quitting")
        return quits ? .terminateNow : .terminateCancel
    }

    /// Once everything is done, an app whose window was closed has nothing left to do.
    private func quitIfWindowless() {
        guard importer.canQuitUnasked, !Self.hasWindow(NSApp.windows, isHidden: NSApp.isHidden) else { return }
        NSApp.terminate(nil)
    }

    /// Whether any window is open, if only in the Dock. While the app is hidden, its windows look
    /// the same as closed ones, so they count as open.
    static func hasWindow(_ windows: [NSWindow], isHidden: Bool) -> Bool {
        isHidden || windows.contains { ($0.isVisible && $0.canBecomeMain) || $0.isMiniaturized }
    }
}
