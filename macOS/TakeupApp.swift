// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Sparkle
import SwiftUI

@main
struct TakeupApp: App {
    /// Owns the window's model, as uploading carries on with the window closed.
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let updaterController = Updates.makeController()

    private var model: AppModel { delegate.host.model }

    var body: some Scene {
        Window("Takeup", id: MainWindow.id) {
            HostedView(host: delegate.host) { ContentView(model: $0, volumes: delegate.volumes, arrivals: delegate.arrivals, mainWindow: delegate.mainWindow, openWaitingCard: delegate.openWaitingCard) }
                .frame(minWidth: 720, minHeight: 520)
                .undoesCard(with: delegate.undo)
        }
        .defaultSize(width: 1180, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        // The app delegate opens it, or not, once it knows whether Takeup was opened at login.
        // Tests make windows of their own.
        .defaultLaunchBehavior(AppDelegate.waitedForCardsAtLaunch || ProcessInfo.isRunningTests ? .suppressed : .automatic)
        .commands {
            if let updaterController {
                CommandGroup(after: .appInfo) {
                    CheckForUpdatesView(updater: updaterController.updater)
                }
            }
            UndoCommands(undo: delegate.undo)
            CommandGroup(replacing: .help) {
                Link("Takeup Help", destination: AboutSettings.helpURL)
                Link("Email Support", destination: SupportInfo.emailURL)
            }
        }

        MenuBarExtra(isInserted: .constant(model.importer.showsInMenuBar || CardWaiting.shared.isOn)) {
            UploadsMenu(importer: model.importer, waitsForCards: CardWaiting.shared.isOn)
                .defaultAppStorage(Sandbox.defaults)
        } label: {
            MenuBarLabel(importer: model.importer, mainWindow: delegate.mainWindow)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(destinations: model.destinations, sync: model.sync, importer: model.importer, updater: updaterController?.updater)
                .defaultAppStorage(Sandbox.defaults)
                .id(ObjectIdentifier(model))
                .environment(delegate.host)
        }
    }
}
