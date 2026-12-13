// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// What a tile's buttons do.
enum TileAction {
    /// Rejects the shot, or keeps it again as it was.
    case reject
    /// Sends it to Photos as well, or takes it off.
    case photos
}

/// A tile's corner: Photos and Reject, the marks full screen gives a shot. Shown where the shot can
/// be touched, or on the Mac under the pointer or the cursor; Photos stays lit, as what it is,
/// while the shot goes there.
struct TileMarks: View {
    let route: CardSession.Route
    let offersPhotos: Bool
    let showsButtons: Bool
    let act: (TileAction) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if offersPhotos, showsButtons || route == .destinationAndPhotos {
                TilePhotosButton(isOn: route == .destinationAndPhotos) { act(.photos) }
            }
            if showsButtons {
                TileRejectButton(isRejected: route == .nowhere) { act(.reject) }
            }
        }
    }
}

/// Photos's button in a tile's corner, filled with its colours while the shot goes there.
struct TilePhotosButton: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PhotosGlyph(isOn: isOn, size: TileRejectButton.size * 0.5)
                .foregroundStyle(.white)
                .frame(width: TileRejectButton.size, height: TileRejectButton.size)
                .background(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.55)), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(isOn ? 0 : 0.25), lineWidth: 1) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isOn ? "Don't add to Photos (P)" : "Add to Photos as well (P)")
        .animation(.easeOut(duration: 0.15), value: isOn)
    }
}

/// The ✕ in a tile's corner, red while the shot is rejected: one tap rejects it, and another keeps it again.
struct TileRejectButton: View {
    let isRejected: Bool
    let action: () -> Void

    #if os(iOS)
    static let size: CGFloat = 32
    #else
    static let size: CGFloat = 26
    #endif

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: Self.size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: Self.size, height: Self.size)
                .background(isRejected ? AnyShapeStyle(Color.tomato) : AnyShapeStyle(.black.opacity(0.55)), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(isRejected ? 0 : 0.25), lineWidth: 1) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isRejected ? "Keep it again (X)" : "Reject: don't import it (X)")
        .animation(.easeOut(duration: 0.15), value: isRejected)
    }
}

/// A tile's corner in Select mode: a ring, filled with a check once the shot is picked out.
struct PickMark: View {
    let isPicked: Bool

    var body: some View {
        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 26, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isPicked ? Color.lake : .clear)
            .background(isPicked ? .clear : .black.opacity(0.3), in: Circle())
            .shadow(color: .black.opacity(0.35), radius: 2)
            .contentTransition(.symbolEffect(.replace))
    }
}

extension CardSession {
    /// A tap on a tile's reject or Photos button, which acts on everything picked out with the tile,
    /// as X does.
    func act(_ action: TileAction, on id: MediaItem.ID) {
        let ids = shotsActedOn(from: id).map(\.id)
        switch action {
        case .reject: toggleRejected(ids)
        case .photos: togglePhotos(ids)
        }
    }
}
