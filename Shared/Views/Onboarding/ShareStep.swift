// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The share imports go to, from those the NAS offers.
struct ShareStep: View {
    @Bindable var flow: OnboardingFlow
    /// Wide enough for the symbol at any text size.
    @ScaledMetric private var symbolWidth: CGFloat = 24

    var body: some View {
        OnboardingPage(
            title: "Choose the share",
            message: message,
            canContinue: !flow.settings.share.isEmpty,
            onContinue: { flow.next(after: .share) }
        ) {
            Section {
                ForEach(flow.shares) { share in
                    Button {
                        flow.choose(share)
                    } label: {
                        HStack {
                            Image(systemName: "folder.badge.person.crop")
                                .foregroundStyle(.secondary)
                                .frame(width: symbolWidth)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(share.name).foregroundStyle(Color.primary)
                                if !share.comment.isEmpty {
                                    Text(share.comment).font(.detail).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if flow.settings.share == share.name {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(flow.settings.share == share.name ? .isSelected : [])
                }
            }
        }
        .onAppear {
            if !flow.shares.contains(where: { $0.name == flow.settings.share }) { flow.draft.smb.share = "" }
            if flow.settings.share.isEmpty, flow.shares.count == 1 { flow.choose(flow.shares[0]) }
        }
    }

    private var message: String {
        #if os(iOS)
        "A share is a top-level folder on the NAS that it offers over the network."
        #else
        "These are the shares from \(flow.address) connected to this Mac. To use another, connect it in the window the Mac showed, then go back and sign in again."
        #endif
    }
}
