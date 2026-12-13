// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A window's content, rebuilt from scratch whenever `AppHost` changes the model, with the sample
/// shots' notice below it. The notice has its own space, so full screen doesn't cover it.
struct HostedView<Content: View>: View {
    let host: AppHost
    @ViewBuilder let content: (AppModel) -> Content

    var body: some View {
        VStack(spacing: 0) {
            content(host.model)
                .id(ObjectIdentifier(host.model))
            if SampleShots.isOn {
                SampleShotsNotice(host: host)
            }
        }
        .defaultAppStorage(Sandbox.defaults)
        .environment(host)
    }
}

/// Says that these aren't the user's own shots, with the way back.
private struct SampleShotsNotice: View {
    @Bindable var host: AppHost

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                Text("\(Text("Sample shots").bold())  A folder on this \(Device.name) stands in for the NAS. Nothing leaves the \(Device.name).")
                Text("\(Text("Sample shots").bold())  Nothing leaves this \(Device.name).")
                Text("Sample shots").bold()
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if host.isSwitching { ProgressView().controlSize(.small) }
            Button("Start Over") { Task { await host.startOver() } }
                .help("Puts the sample card back as it was and clears its imports")
            Button("Leave") { Task { await host.leaveSampleShots() } }
                .help("Goes back to setting up Takeup")
        }
        .font(.callout)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(host.isSwitching)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.paper)
        .overlay(alignment: .top) { Divider() }
        .alert("Couldn't start over", isPresented: Binding(isSet: Bindable(host).problem)) {
            Button("OK") {}
        } message: {
            Text(host.problem ?? "")
        }
    }
}

/// Shown while sample shots are on with the card closed.
struct NoSampleCardView: View {
    let open: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Card Open", systemImage: "sdcard")
        } description: {
            Text("The sample card stands in for one from your camera.")
        } actions: {
            Button("Open Sample Card", action: open)
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.onAccent)
        }
    }
}
