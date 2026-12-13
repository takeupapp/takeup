// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A NAS or a folder. Shown before anything looks on the network, so only a NAS asks for that.
struct KindStep: View {
    @Bindable var flow: OnboardingFlow
    /// Wide enough for the symbol at any text size.
    @ScaledMetric(relativeTo: .title3) private var symbolWidth: CGFloat = 28

    var body: some View {
        OnboardingPage(
            title: "Where should imports go?",
            message: "You can change this later in Settings.",
            onContinue: { flow.next(after: .kind) }
        ) {
            Section {
                choice(.smb, "externaldrive.connected.to.line.below", "A NAS", "Or any computer that shares files on your network.")
                choice(.folder, "externaldrive", "A folder", "On an external drive, or in the folder your Dropbox, Google Drive, OneDrive or iCloud Drive app keeps.")
                choice(.photos, "photo.on.rectangle", "Photos", "The Photos library on this \(Device.name), and iCloud Photos if it's on.")
            } footer: {
                switch flow.draft.kind {
                case .smb:
                    Text("Next, \(Device.system) asks to let Takeup find devices on your local network. Allow it, so Takeup can find the NAS and copy to it.")
                case .photos:
                    Text(Destination.photosNote)
                case .folder:
                    EmptyView()
                }
            }
        }
    }

    private func choice(_ kind: Destination.Kind, _ symbol: String, _ title: String, _ detail: String) -> some View {
        Button {
            flow.choose(kind)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: symbolWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if flow.draft.kind == kind {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(flow.draft.kind == kind ? .isSelected : [])
    }
}
