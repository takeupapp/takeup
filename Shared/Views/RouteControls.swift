import SwiftUI

/// Where a shot can be sent from its tile.
enum TileAction {
    /// The reject button: rejects the shot, or keeps it again as it was.
    case reject
    /// The destination's chip: the same, from the other end.
    case destination
    /// Photos's chip: sends it there as well, or takes it off.
    case photos
}

/// A tile's destinations, each lit while the shot goes there: tapping one sends it there or takes
/// it off. Photos only ever goes as well as the destination, so a reject has every chip dark.
struct RouteStrip: View {
    let route: CardSession.Route
    let destination: Destination
    /// Whether Photos is a place shots go as well.
    let offersPhotos: Bool
    let act: (TileAction) -> Void

    #if os(iOS)
    private static let height: CGFloat = 30
    #else
    private static let height: CGFloat = 22
    #endif

    var body: some View {
        // Names where the tile is wide enough, icons alone where it isn't.
        ViewThatFits(in: .horizontal) {
            chips(named: true)
            chips(named: false)
        }
    }

    private func chips(named: Bool) -> some View {
        HStack(spacing: 2) {
            chip(destination.displayName, symbol: destination.symbol, isOn: route != .nowhere, named: named, action: .destination,
                 help: route == .nowhere ? "Keep: import to \(destination.phrase)" : "Reject: don't import it")
            if offersPhotos {
                chip("Photos", symbol: "photo.on.rectangle", isOn: route == .destinationAndPhotos, named: named, action: .photos,
                     help: route == .destinationAndPhotos ? "Don't add to Photos" : "Add to Photos as well")
            }
        }
        .padding(2)
        .background(.black.opacity(0.55), in: Capsule())
        .fixedSize()
    }

    private func chip(_ title: String, symbol: String, isOn: Bool, named: Bool, action: TileAction, help: String) -> some View {
        Button { act(action) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .imageScale(.small)
                if named {
                    Text(title)
                        .lineLimit(1)
                        .frame(maxWidth: 110)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(Self.font)
            .foregroundStyle(isOn ? Color.rejectShade : .white.opacity(0.7))
            .padding(.horizontal, named ? 9 : 7)
            .frame(minWidth: Self.height, minHeight: Self.height)
            .background {
                if isOn {
                    Capsule().fill(.white)
                } else {
                    Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .animation(.easeOut(duration: 0.15), value: isOn)
    }

    #if os(iOS)
    private static let font = Font.footnote.weight(.semibold)
    #else
    private static let font = Font.caption.weight(.semibold)
    #endif
}

/// The ✕ in a tile's corner: one tap rejects the shot, and the same spot keeps it again.
struct TileRejectButton: View {
    let isRejected: Bool
    let action: () -> Void

    #if os(iOS)
    private static let size: CGFloat = 32
    #else
    private static let size: CGFloat = 26
    #endif

    var body: some View {
        Button(action: action) {
            Image(systemName: isRejected ? "arrow.uturn.backward" : "xmark")
                .font(.system(size: Self.size * 0.42, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: Self.size, height: Self.size)
                .background(isRejected ? AnyShapeStyle(Color.tomato) : AnyShapeStyle(.black.opacity(0.55)), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(isRejected ? 0 : 0.25), lineWidth: 1) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isRejected ? "Keep it again" : "Reject: don't import it")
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

/// Every place a shot can be sent, as large buttons with the current one lit: in full screen, and
/// for everything picked out in Select mode. Nil `current` lights none, for a mixed selection.
struct RouteButtons: View {
    let current: CardSession.Route?
    let destination: Destination
    let offersPhotos: Bool
    /// Keys shown on each, on the Mac.
    var showsKeys = false
    let send: (CardSession.Route) -> Void

    var body: some View {
        HStack(spacing: 8) {
            button(.nowhere, "Reject", symbol: "xmark", key: "X")
            button(.destination, destination.displayName, symbol: destination.symbol, key: current == .nowhere ? "X" : nil)
            if offersPhotos {
                button(.destinationAndPhotos, "\(destination.displayName) + Photos", symbol: "photo.on.rectangle", key: "P")
            }
        }
    }

    private func button(_ route: CardSession.Route, _ title: String, symbol: String, key: String?) -> some View {
        let isOn = current == route
        let isReject = route == .nowhere
        return Button { send(route) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .imageScale(.medium)
                Text(title)
                    .lineLimit(1)
                if showsKeys, let key {
                    Text(key)
                        .font(.caption.weight(.semibold).monospaced())
                        .padding(.horizontal, 4)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.6), lineWidth: 1) }
                        .opacity(0.8)
                }
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minHeight: Self.height)
            .foregroundStyle(isOn ? (isReject ? Color.white : Color.rejectShade) : (isReject ? Color.tomato : Color.white.opacity(0.85)))
            .background {
                if isOn {
                    Capsule().fill(isReject ? AnyShapeStyle(Color.tomato) : AnyShapeStyle(.white))
                } else {
                    Capsule().strokeBorder(isReject ? Color.tomato.opacity(0.7) : .white.opacity(0.3), lineWidth: 1.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isOn)
    }

    #if os(iOS)
    private static let height: CGFloat = 44
    #else
    private static let height: CGFloat = 32
    #endif
}

extension CardSession {
    /// A tap on a tile's reject button or chip, which acts on everything picked out with the tile,
    /// as X does.
    func act(_ action: TileAction, on id: MediaItem.ID) {
        let ids = shotsActedOn(from: id).map(\.id)
        switch action {
        case .reject, .destination: toggleDestination(ids)
        case .photos: togglePhotos(ids)
        }
    }
}
