// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// A sheet as tall as what's in it, growing and shrinking with it, with its buttons always in view.
/// It scrolls only where the screen is shorter than that, as with large text.
struct FittedSheet<Content: View, Buttons: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    private static var width: CGFloat { 400 }

    #if os(iOS)
    @State private var contentHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0

    private var height: CGFloat? { contentHeight > 0 && buttonsHeight > 0 ? contentHeight + buttonsHeight : nil }

    var body: some View {
        let scrolling = ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            buttons
                .padding(.horizontal, Space.sheet)
                .padding(.bottom, Device.isPhone ? Space.tile : Space.sheet)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
        }
        // A short sheet is otherwise glass, which the shots show through behind the words.
        .presentationBackground(Color.paper)
        if Device.isPhone {
            scrolling
                // One too tall for the screen is as tall as the screen allows.
                .presentationDetents([height.map { .height($0) } ?? .large])
        } else {
            scrolling
                .presentationSizing(HeightSizing(height: height))
        }
    }
    #else
    var body: some View {
        VStack(spacing: 0) {
            content
            buttons
                .padding(.horizontal, Space.sheet)
                .padding(.bottom, Space.sheet)
        }
        .frame(width: Self.width)
        .background(Color.paper)
    }
    #endif
}

#if os(iOS)
/// A form sheet's width, as the system's own sheets have. `.fitted` measures the iPad's sheet only as
/// it opens, so from then on it's told its height.
private struct HeightSizing: PresentationSizing {
    let height: CGFloat?

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        let width = FormPresentationSizing.form.proposedSize(for: root, context: context).width
        let size = root.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return ProposedViewSize(width: width, height: height ?? size.height)
    }
}
#endif
