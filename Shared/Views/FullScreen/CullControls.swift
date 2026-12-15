// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
#if os(iOS)
import GameController
#endif

/// The same two marks wherever a shot is judged: Reject, which keeps it again once it's a reject,
/// and Photos, which sends it there as well as to the destination. With a burst's action after
/// them. In full screen, inside a burst, and over shots picked out in the grid.
struct CullControls: View {
    /// Whether Reject rejects: false once every shot it acts on is a reject, when it keeps them.
    let rejects: Bool
    /// Whether every shot it acts on goes to Photos as well; nil where Photos isn't offered.
    let isForPhotos: Bool?
    var burst: BurstAction?
    let reject: () -> Void
    let photos: () -> Void
    var burstAction: () -> Void = {}
    /// Each button's icon above a short title, where a row of full titles wouldn't fit.
    var isCompact = false

    enum BurstAction: Equatable {
        /// Keeps only these frames, rejecting the rest of their bursts.
        case keepOnly(count: Int)
        /// Goes into a stack's frames, saying how many are kept when it's some but not all.
        case open(frames: Int, kept: Int)
    }

    var body: some View {
        HStack(spacing: 8) {
            CullButton(rejects ? "Reject" : "Keep", isOn: !rejects, tint: .tomato, isCompact: isCompact,
                       help: rejects ? "Reject: don't import it (X)" : "Keep it again", action: reject) {
                Image(systemName: rejects ? "xmark" : "arrow.uturn.backward")
            }
            if let isForPhotos {
                CullButton("Photos", isOn: isForPhotos, tint: .white, isCompact: isCompact,
                           help: isForPhotos ? "Don't add to Photos (C)" : "Add to Photos as well (V)", action: photos) {
                    PhotosGlyph(isOn: isForPhotos)
                }
            }
            if let burst { BurstButton(action: burst, isCompact: isCompact, perform: burstAction) }
        }
        .font(.callout.weight(.semibold))
        .lineLimit(1)
    }
}

/// A burst's action, after the marks: keep only the frames picked out, or go into a stack.
struct BurstButton: View {
    let action: CullControls.BurstAction
    var isCompact = false
    let perform: () -> Void

    var body: some View {
        switch action {
        case .keepOnly(let count):
            CullButton(isCompact ? "Keep Only" : count > 1 ? "Keep Only These" : "Keep Only This", isOn: false, tint: .white, isCompact: isCompact,
                       help: "Keep \(count > 1 ? "these" : "this") and reject the rest of the burst (B)", action: perform) {
                Image(systemName: "checkmark.rectangle.stack")
            }
            .modifier(KeyHint(key: "B"))
        case .open(let frames, let kept):
            // As the stack's badge in the grid says it.
            CullButton(kept == 0 || kept == frames ? "\(frames) Frames" : "\(kept) of \(frames) Kept", isOn: false, tint: .white, isCompact: isCompact, help: "See the burst's frames (Return)", action: perform) {
                Image(systemName: "square.stack")
            }
            .modifier(KeyHint(key: "↩"))
        }
    }
}

/// Full screen's verdicts as one choice: Reject, Keep, and Keep + Photos where Photos is offered,
/// with the shot's own filled. Each sends the shot there whatever it was, so taking a shot off
/// Photos is choosing Keep. Always all there, so each stays where the thumb learnt it.
///
/// Not a segmented `Picker`, which says nothing when the shot's own verdict is chosen again, as
/// culling does to move on, and can't fill Reject in its own colour.
struct DecisionButtons: View {
    let route: CardSession.Route
    let offersPhotos: Bool
    /// Shares out the width between them, along the bottom of an iPhone.
    var fills = false
    let decide: (CardSession.Route) -> Void

    var body: some View {
        HStack(spacing: 2) {
            segment(.nowhere, "Reject", key: "X", tint: .tomato, help: "Reject: don't import it (X)") {
                Image(systemName: "xmark")
            }
            segment(.destination, "Keep", key: "C", tint: .white, help: offersPhotos ? "Keep it, without adding it to Photos (C)" : "Keep it (C)") {
                Image(systemName: "checkmark")
            }
            if offersPhotos {
                // Short where the three share an iPhone's width.
                segment(.destinationAndPhotos, fills ? "+ Photos" : "Keep + Photos", key: "V", tint: .white, help: "Keep it and add it to Photos as well (V)") {
                    PhotosGlyph(isOn: route == .destinationAndPhotos)
                }
                .accessibilityLabel("Keep and add to Photos")
            }
        }
        .padding(3)
        .background(.white.opacity(0.14), in: Capsule())
        .font(.callout.weight(.semibold))
        .lineLimit(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Verdict")
    }

    private func segment<Icon: View>(_ choice: CardSession.Route, _ title: String, key: String, tint: Color, help: String, @ViewBuilder icon: () -> Icon) -> some View {
        CullButton(title, isOn: route == choice, tint: tint, fills: fills, isSegment: true, help: help, action: { decide(choice) }, icon: icon)
            // Under the track the segment sits in.
            .modifier(KeyHint(key: key, gap: 8))
    }
}

/// A past import's verdict in full screen, where nothing can be decided: what became of the shot,
/// filled as its button would be, and uploading a reject after all. The same capsules as
/// `DecisionButtons`, so the row is the same height from shot to shot.
struct PastVerdict: View {
    enum Outcome {
        case imported
        case rejected
        case viewOnly(where: String)
    }

    let outcome: Outcome
    /// Offered for a reject that can still be uploaded.
    let upload: (title: String, help: String, action: () -> Void)?
    var fills = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch outcome {
                case .imported:
                    CullCapsule("Imported", isOn: true, tint: .white, fills: fills) { Image(systemName: "checkmark") }
                case .rejected:
                    CullCapsule("Rejected", isOn: true, tint: .tomato, fills: fills) { Image(systemName: "xmark") }
                case .viewOnly(let place):
                    CullCapsule("\(place) · View Only", isOn: false, tint: .white, fills: fills) { Image(systemName: "eye") }
                }
            }
            .accessibilityElement(children: .combine)
            if let upload {
                CullButton(upload.title, isOn: false, tint: .white, fills: fills, help: upload.help, action: upload.action) {
                    Image(systemName: "arrow.up.circle")
                }
            }
        }
        .font(.callout.weight(.semibold))
        .lineLimit(1)
    }
}

/// One of `CullControls`'s buttons: quiet until it's on, when it fills with `tint`.
private struct CullButton<Icon: View>: View {
    let title: String
    let isOn: Bool
    let tint: Color
    let isCompact: Bool
    let fills: Bool
    let isSegment: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let icon: Icon

    init(_ title: String, isOn: Bool, tint: Color, isCompact: Bool = false, fills: Bool = false, isSegment: Bool = false, help: String,
         action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.isOn = isOn
        self.tint = tint
        self.isCompact = isCompact
        self.fills = fills
        self.isSegment = isSegment
        self.help = help
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            CullCapsule(title, isOn: isOn, tint: tint, isCompact: isCompact, fills: fills, isSegment: isSegment) { icon }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isOn)
    }
}

/// The capsule every full-screen control is drawn in, button or not, so they share a height.
private struct CullCapsule<Icon: View>: View {
    let title: String
    let isOn: Bool
    let tint: Color
    let isCompact: Bool
    let fills: Bool
    /// One choice in `DecisionButtons`'s track, which is the height of a button on its own.
    let isSegment: Bool
    @ViewBuilder let icon: Icon

    init(_ title: String, isOn: Bool, tint: Color, isCompact: Bool = false, fills: Bool = false, isSegment: Bool = false, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.isOn = isOn
        self.tint = tint
        self.isCompact = isCompact
        self.fills = fills
        self.isSegment = isSegment
        self.icon = icon()
    }

    private var height: CGFloat {
        #if os(iOS)
        44
        #else
        32
        #endif
    }

    var body: some View {
        Group {
            if isCompact {
                VStack(spacing: 3) {
                    icon.frame(height: 20)
                    Text(title).font(.caption2.weight(.semibold))
                }
                .frame(minWidth: 58, minHeight: 50)
                .padding(.horizontal, 5)
            } else {
                HStack(spacing: 6) {
                    icon
                    Text(title)
                }
                .padding(.horizontal, isSegment ? 12 : 14)
                .frame(maxWidth: fills ? .infinity : nil, minHeight: (fills ? 50 : height) - (isSegment ? 6 : 0))
            }
        }
        .foregroundStyle(isOn ? (tint == .white ? Color.rejectShade : .white) : .white.opacity(0.9))
        .background(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.white.opacity(isSegment ? 0 : 0.14)), in: Capsule())
    }
}

/// Photos's mark: a photo, outlined while a shot isn't going there and filled with colours like
/// Photos's own once it is. Takeup's own drawing, as Apple's app icons can't be used in other apps.
struct PhotosGlyph: View {
    let isOn: Bool
    @ScaledMetric private var size: CGFloat

    init(isOn: Bool, size: CGFloat = 16) {
        self.isOn = isOn
        _size = ScaledMetric(wrappedValue: size, relativeTo: .callout)
    }

    static let colours: [Color] = [
        Color(red: 0.97, green: 0.71, blue: 0), Color(red: 0.95, green: 0.33, blue: 0.36),
        Color(red: 0.56, green: 0.42, blue: 0.94), Color(red: 0.18, green: 0.71, blue: 0.91),
    ]

    var body: some View {
        let frame = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        let inside = isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.foreground)
        ZStack {
            if isOn {
                frame.fill(LinearGradient(colors: Self.colours, startPoint: .topLeading, endPoint: .bottomTrailing))
            } else {
                frame.strokeBorder(.foreground, lineWidth: max(1.25, size * 0.09))
            }
            Circle()
                .fill(inside)
                .frame(width: size * 0.2, height: size * 0.2)
                .offset(x: -size * 0.17, y: -size * 0.12)
            Hills()
                .fill(inside)
                .padding(size * 0.12)
        }
        .frame(width: size, height: size * 0.84)
        .accessibilityHidden(true)
    }

    nonisolated private struct Hills: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y) }
                path.move(to: point(0, 1))
                path.addLine(to: point(0.38, 0.5))
                path.addLine(to: point(0.6, 0.74))
                path.addLine(to: point(0.76, 0.58))
                path.addLine(to: point(1, 1))
                path.closeSubpath()
            }
        }
    }
}

/// A button's key, shown under it where `showsKeyHints` is set. Drawn outside the button's own
/// frame, so the row of buttons is laid out the same with it or without; whoever sets
/// `showsKeyHints` leaves `KeyHint.height` under the row.
struct KeyHint: ViewModifier {
    let key: String?
    /// How far under the button, as when it sits inside a track.
    var gap: CGFloat = 5
    @Environment(\.showsKeyHints) private var shows

    /// The room a row of hints takes under its buttons.
    static let height: CGFloat = 24

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if shows, let key {
                Text(key)
                    .font(.caption2.weight(.semibold).monospaced())
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.3), lineWidth: 1) }
                    .fixedSize()
                    .frame(height: 16)
                    .offset(y: 16 + gap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
    }
}

enum Keyboard {
    static let inUseKey = "keyboardInUse"

    /// A key was pressed, so the buttons' keys are worth showing.
    static func used() {
        if !Sandbox.defaults.bool(forKey: inUseKey) { Sandbox.defaults.set(true, forKey: inUseKey) }
    }

    /// A button was tapped where a key would have done, so the user is working by touch.
    static func touched() {
        if Sandbox.defaults.bool(forKey: inUseKey) { Sandbox.defaults.set(false, forKey: inUseKey) }
    }

    /// Whether keys can be pressed: on the iPad, once a keyboard is attached.
    static var isAttached: Bool {
        #if os(iOS)
        GCKeyboard.coalesced != nil
        #else
        true
        #endif
    }
}

extension EnvironmentValues {
    /// `Keyboard.isAttached`, kept up to date by the iPad's window as keyboards come and go.
    @Entry var hasKeyboard = Keyboard.isAttached
    /// Whether buttons show their keys under them: see `KeyHint`.
    @Entry var showsKeyHints = false
}
