// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The buttons at the foot of a page or sheet: one prominent button for what the page is for,
/// with any other choices as plain buttons under it. On an iPhone the main button spans the
/// page, as in Apple's own setup screens; elsewhere it's no wider than it needs to read well.
struct PageActions<Secondary: View>: View {
    let title: String
    var isEnabled = true
    var isWorking = false
    var role: ButtonRole?
    let action: () -> Void
    @ViewBuilder var secondary: Secondary

    var body: some View {
        VStack(spacing: 6) {
            Button(role: role, action: action) {
                HStack {
                    if isWorking { ProgressView().controlSize(.small) }
                    Text(title)
                }
                // Not `.secondary`, which is a faint white on the Mac's button.
                .foregroundStyle(isEnabled && !isWorking ? Color.onAccent : Color.secondary)
                .frame(maxWidth: Device.isPhone ? .infinity : 360)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!isEnabled || isWorking)
            secondary
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
        }
        .controlSize(.large)
        .frame(maxWidth: .infinity)
    }
}

extension PageActions where Secondary == EmptyView {
    init(title: String, isEnabled: Bool = true, isWorking: Bool = false, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(title: title, isEnabled: isEnabled, isWorking: isWorking, role: role, action: action) { EmptyView() }
    }
}
