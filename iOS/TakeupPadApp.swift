// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

@main
struct TakeupPadApp: App {
    @State private var host: AppHost
    @State private var access: CardAccess
    @State private var showingSettings = false

    init() {
        ErrorReporting.start()
        ActivityLog.noteLaunch()
        Diagnostics.shared.start()
        GridTip.configure()
        if !Sandbox.isOn { TipJar.shared.start() }
        let access = CardAccess()
        _access = State(initialValue: access)
        _host = State(initialValue: AppHost { model in
            access.release()
            let importer = model.importer
            model.keepRunning = { BackgroundImport.shared.begin(importer, title: $0) }
        })
    }

    private var model: AppModel { host.model }

    var body: some Scene {
        WindowGroup {
            HostedView(host: host) { model in
                PadContentView(model: model, access: access, showingSettings: $showingSettings)
                    .task { model.importer.startWorking() }
                    #if TEST_MODE
                    .task { await TransitionScript.runIfAsked(model: model) }
                    #endif
            }
        }
        .commands {
            // In place of the menu bar's own item, which opens the system Settings app.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { showingSettings = true }
                    .keyboardShortcut(",")
                    // Another sheet is up.
                    .disabled(model.showsSetup || model.plan != nil || model.importer.isBusy)
            }
        }
    }
}
