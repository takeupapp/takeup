import ServiceManagement
import SwiftUI

/// Turns `CardWaiting` on and off, in Settings and during setup.
struct CardWaitingSection: View {
    let waiting: CardWaiting

    var body: some View {
        Section {
            Toggle("Open when a camera card is inserted", isOn: Binding(get: { waiting.isOn }, set: { waiting.set($0) }))
            if waiting.needsApproval {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Takeup is turned off in System Settings, under General → Login Items. Turn it on there for Takeup to open at login.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
        } footer: {
            VStack(alignment: .leading) {
                Text("Takeup opens at login and waits in the menu bar. When you insert a camera card, Takeup opens with it. It also finishes any uploads that were interrupted by quitting or shutting down.")
                if let problem = waiting.problem {
                    Text(problem).foregroundStyle(.red)
                }
            }
        }
        .onAppear { waiting.refresh() }
    }
}
