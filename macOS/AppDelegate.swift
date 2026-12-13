// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Keeps the app running while there's uploading to do, whether or not its window is open, and
/// while it waits for cards (`CardWaiting`).
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) lazy var host = AppHost { [weak self] model in
        model.importer.onIdle = { self?.quitIfWindowless() }
    }
    private(set) lazy var undo = EditUndo(session: { [host] in host.model.session })
    let volumes = VolumeWatcher()
    let arrivals = CardArrivals()
    let mainWindow = MainWindow()
    private var importer: Importer { host.model.importer }
    private var waiting: CardWaiting { .shared }

    /// Read once, as it decides whether SwiftUI opens the window at launch; see `openWindowAtLaunch`.
    static let waitedForCardsAtLaunch = CardWaiting.shared.isOn

    func applicationWillFinishLaunching(_ notification: Notification) {
        // So a test run neither takes the keyboard nor puts the app in the Dock and menu bar.
        if ProcessInfo.isRunningTests { NSApp.setActivationPolicy(.prohibited) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ErrorReporting.start()
        ActivityLog.noteLaunch()
        Diagnostics.shared.start()
        importer.startWorking()
        volumes.onInsert = { [weak self] in self?.cardInserted($0) }
        openWindowAtLaunch()
    }

    /// While Takeup waits for cards, SwiftUI leaves the window closed at launch and it's opened
    /// here, unless Takeup was opened at login with no card in.
    private func openWindowAtLaunch() {
        guard Self.waitedForCardsAtLaunch, !ProcessInfo.isRunningTests else { return }
        if CardWaiting.startsWindowless(isOn: true, launchedAtLogin: CardWaiting.launchedAtLogin(), hasCard: !volumes.cards.isEmpty) {
            ActivityLog.note("app", "Opened at login to wait for cards")
            NSApp.setActivationPolicy(.accessory)
        } else {
            mainWindow.show()
        }
    }

    /// Opened again, as from Finder, while no window is open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows, mainWindow.canOpen { mainWindow.show() }
        return true
    }

    /// It may have been turned off in System Settings meanwhile.
    func applicationDidBecomeActive(_ notification: Notification) {
        waiting.refresh()
    }

    private func cardInserted(_ card: URL) {
        waiting.refresh()
        let model = host.model
        let state = CardArrivals.State(isWindowOpen: mainWindow.isOpen, isImporting: model.isImporting, waitsForCards: waiting.isOn)
        let response = arrivals.arrived(card, state)
        let name = CardScanner.name(of: card)
        switch response {
        case .open where mainWindow.isOpen:
            mainWindow.bringForward()
            Task { await model.open(card) }
        case .open:
            mainWindow.bringForward()
        case .wait:
            ActivityLog.note("card", "\(name) was inserted while importing, so it opens once the import is done with")
            Announcer.say("\(name) opens once this import is done.")
            if !mainWindow.isOpen { mainWindow.bringForward() }
        case .ignore:
            break
        }
    }

    /// Opens the card that came while importing or with the window closed, unless it's open already.
    func openWaitingCard() {
        let model = host.model
        guard let card = arrivals.takeWaiting(isImporting: model.isImporting, cards: volumes.cards),
              model.session.source?.isSameCard(as: card) != true else { return }
        Task { await model.open(card) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Diagnostics.shared.noteQuit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Tests open and close windows of their own, and run in the app.
        if ProcessInfo.isRunningTests { return false }
        if waiting.isOn {
            // In the menu bar alone, out of the Dock and the app switcher.
            NSApp.setActivationPolicy(.accessory)
            return false
        }
        return !importer.hasUnsentWork && !importer.hasUnsaved && !importer.hasTestFilesToRemove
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
        guard importer.canQuitUnasked, !waiting.isOn, !ProcessInfo.isRunningTests, !Self.hasWindow(NSApp.windows, isHidden: NSApp.isHidden) else { return }
        NSApp.terminate(nil)
    }

    /// Whether any window is open, if only in the Dock. While the app is hidden, its windows look
    /// the same as closed ones, so they count as open.
    static func hasWindow(_ windows: [NSWindow], isHidden: Bool) -> Bool {
        isHidden || windows.contains { ($0.isVisible && $0.canBecomeMain) || $0.isMiniaturized }
    }
}
