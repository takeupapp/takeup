// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// How shots are filed inside the import folder, each choice shown with where a shot would land.
struct LayoutPicker: View {
    @Binding var layout: ImportLayout
    /// The import folder the example paths start from.
    let folder: String

    var body: some View {
        ForEach(ImportLayout.presets, id: \.self) { preset in
            Button {
                layout = preset
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.title)
                            .foregroundStyle(Color.primary)
                        Text(preset.examplePath(folder: folder, date: .now))
                            .font(.detail.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer()
                    if preset == layout {
                        Image(systemName: "checkmark")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(preset == layout ? .isSelected : [])
        }
    }
}
