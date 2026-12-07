import Sparkle
import SwiftUI

@main
struct TakeupApp: App {
    @State private var volumes = VolumeWatcher()
    /// Owns the window's model, as uploading carries on with the window closed.
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let updaterController = Updates.makeController()

    private var model: AppModel { delegate.host.model }

    var body: some Scene {
        Window("Takeup", id: "main") {
            HostedView(host: delegate.host) { ContentView(model: $0, volumes: volumes) }
                .frame(minWidth: 720, minHeight: 520)
                .undoesCard(with: delegate.undo)
        }
        .defaultSize(width: 1180, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            if let updaterController {
                CommandGroup(after: .appInfo) {
                    CheckForUpdatesView(updater: updaterController.updater)
                }
            }
            UndoCommands(undo: delegate.undo)
        }

        MenuBarExtra(isInserted: .constant(model.importer.showsInMenuBar)) {
            UploadsMenu(importer: model.importer)
                .defaultAppStorage(Sandbox.defaults)
        } label: {
            Label("Takeup Uploads", systemImage: model.importer.menuBarSymbol)
                .accessibilityLabel("Takeup, \(model.importer.headline)")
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
