// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import ServiceManagement
import SwiftUI

/// Waiting in the menu bar for a camera card: Takeup opens at login, keeps running with its window
/// closed, and brings the window up with a card when one is inserted. It's on while Takeup is a
/// login item that macOS lets open, so turning Takeup off in System Settings' Login Items turns
/// this off too.
@Observable
final class CardWaiting {
    static let shared = CardWaiting(service: defaultService)

    private(set) var status: SMAppService.Status
    /// Why it couldn't be turned on or off.
    private(set) var problem: String?

    @ObservationIgnored private let service: any LoginItemService

    init(service: any LoginItemService) {
        self.service = service
        status = service.status
    }

    var isOn: Bool { status == .enabled }
    /// Takeup is a login item, but turned off in System Settings, where only the user can allow it.
    var needsApproval: Bool { status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            if on { try service.register() } else { try service.unregister() }
            problem = nil
        } catch {
            refresh()
            // Already as asked, or left to the user in System Settings, which `needsApproval` explains.
            problem = isOn == on || on && needsApproval ? nil : error.localizedDescription
        }
        refresh()
        ActivityLog.note("settings", "\(on ? "Turned on" : "Turned off") opening when a card is inserted: \(isOn ? "on" : needsApproval ? "needs approval" : "off")")
    }

    /// Asks again, as it can be changed in System Settings.
    func refresh() {
        let now = service.status
        if now != status { status = now }
    }

    private static var defaultService: any LoginItemService {
        #if TEST_MODE
        // The sandbox and tests never register the app they run from.
        if Sandbox.folder != nil { return SandboxLoginItem() }
        #endif
        return SMAppService.mainApp
    }

    /// The window stays closed when Takeup was opened at login to wait for cards, unless one is in
    /// already.
    static func startsWindowless(isOn: Bool, launchedAtLogin: Bool, hasCard: Bool) -> Bool {
        isOn && launchedAtLogin && !hasCard
    }

    /// Whether the app was opened as a login item. Only known in `applicationDidFinishLaunching`,
    /// while the event that opened the app is the current one.
    static func launchedAtLogin(by event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent) -> Bool {
        #if TEST_MODE
        if Sandbox.folder != nil, ProcessInfo.processInfo.environment["TAKEUP_AT_LOGIN"] != nil { return true }
        #endif
        guard let event, event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

/// `SMAppService.mainApp`, or a stand-in for it.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

#if TEST_MODE
/// A login item kept in the sandbox's settings.
final class SandboxLoginItem: LoginItemService {
    private static let key = "sandboxLoginItem"
    private var defaults: UserDefaults { Sandbox.defaults }

    var status: SMAppService.Status {
        SMAppService.Status(rawValue: defaults.integer(forKey: Self.key)) ?? .notRegistered
    }

    func register() throws { defaults.set(SMAppService.Status.enabled.rawValue, forKey: Self.key) }
    func unregister() throws { defaults.removeObject(forKey: Self.key) }
}
#endif

/// Opens the main window from outside it: at launch, when a card is inserted, and when Takeup is
/// opened again from Finder. SwiftUI only opens a window through a view's `openWindow`, which the
/// menu bar icon hands over as it appears.
final class MainWindow {
    static let id = "main"
    /// Counted, as the view is rebuilt when sample shots are entered or left, and the new one can
    /// appear before the old one goes.
    private var views = 0
    var isOpen: Bool { views > 0 }
    private var openWindow: OpenWindowAction?
    /// Asked to open before the menu bar icon appeared.
    private var isPending = false

    var canOpen: Bool { openWindow != nil }

    func viewAppeared() { views += 1 }
    func viewDisappeared() { views = max(0, views - 1) }

    func use(_ action: OpenWindowAction?) {
        openWindow = action
        if isPending, action != nil {
            isPending = false
            show()
        }
    }

    func show() {
        guard let openWindow else {
            isPending = true
            return
        }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: Self.id)
        NSApp.activate()
    }

    /// For a card inserted. macOS may not let Takeup take over from the app in use, as activating
    /// is only a request since macOS 14, so the window is put in front of that app's anyway.
    func bringForward() {
        if isOpen { NSApp.activate() } else { show() }
        NSApp.windows.first { $0.identifier?.rawValue == Self.id }?.orderFrontRegardless()
    }
}
