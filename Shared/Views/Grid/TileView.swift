// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Compared without `act`, which the grid makes afresh each time and which SwiftUI can't compare,
/// so a change to one tile, such as the highlight moving, doesn't redraw every tile in view.
extension TileView: @MainActor Equatable {
    static func == (lhs: TileView, rhs: TileView) -> Bool {
        lhs.item == rhs.item && lhs.bucket == rhs.bucket && lhs.isFocused == rhs.isFocused
            && lhs.alreadyOnNAS == rhs.alreadyOnNAS && lhs.note == rhs.note && lhs.isPast == rhs.isPast
            && lhs.route == rhs.route && lhs.offersPhotos == rhs.offersPhotos && lhs.burst == rhs.burst
            && lhs.isPicking == rhs.isPicking && lhs.stack == rhs.stack && lhs.isDimmed == rhs.isDimmed
    }
}

struct TileView: View {
    let item: MediaItem
    let bucket: Bucket
    let isFocused: Bool
    /// Set for a shot that is only partly backed up.
    let alreadyOnNAS: [CardFile]
    @Environment(\.destination) private var destination
    #if os(iOS)
    @Environment(\.hasKeyboard) private var hasKeyboard
    #endif
    /// A word on where the shot stands, e.g. "Recovered" in a past import.
    var note: String? = nil
    /// Whether it's shown as part of a finished import.
    var isPast = false
    /// Where it goes, while that can be changed from the tile; nil in a past import or once it's
    /// at the destination.
    var route: CardSession.Route? = nil
    /// Whether Photos is a place it can go as well.
    var offersPhotos = false
    /// What its reject and Photos buttons do.
    var act: (TileAction) -> Void = { _ in }
    /// Its place in a burst, while the grid shows bursts.
    var burst: BurstBand? = nil
    /// Whether the grid is in Select mode, where a tap picks shots out.
    var isPicking = false
    /// The burst it stands for, stacked; `item` is the frame on top.
    var stack: CardSession.Stack? = nil
    /// Whether it's already at the destination, among shots that aren't.
    var isDimmed = false

    @State private var hovering = false
    /// Set when the shot under the pointer is rejected, so the reject shows until the pointer
    /// leaves rather than being lifted away the moment it's made.
    @State private var liftHeld = false

    /// Square on the iPhone, whose tiles meet with hairline gaps as in Photos.
    private let cornerRadius: CGFloat = Device.isPhone ? 0 : 7

    /// e.g. `0:14`, or `1:02:07` for an hour or more.
    static func length(_ seconds: Double) -> String {
        let duration = Duration.seconds(seconds.rounded())
        return seconds >= 3600
            ? duration.formatted(.time(pattern: .hourMinuteSecond))
            : duration.formatted(.time(pattern: .minuteSecond))
    }

    /// Not on the iPhone, where it would cover much of a small tile.
    @ViewBuilder
    private var name: some View {
        if hovering || showsFocus, !Device.isPhone {
            Text(item.stem)
                .font(.caption2)
                .foregroundStyle(.white)
                .tileBadge(in: RoundedRectangle(cornerRadius: 4))
        }
    }

    /// "3 of 8", where the name shows.
    @ViewBuilder
    private var burstPlace: some View {
        if let burst, hovering || showsFocus {
            Label("\(burst.position) of \(burst.count)", systemImage: "square.stack")
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.white)
                .tileBadge()
                .help("Burst: \(burst.count) shots taken in quick succession")
        }
    }

    /// The shot's formats, or a clip's length; for a stack, how many frames and how many are kept.
    @ViewBuilder
    private var badge: some View {
        if let stack {
            Label(stackCount(stack), systemImage: "square.stack")
                .labelStyle(.titleAndIcon)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .tileBadge()
                .help("Burst of \(stack.frames.count)")
                .accessibilityHidden(true)
        } else {
            formats
        }
    }

    private func stackCount(_ stack: CardSession.Stack) -> String {
        stack.kept == 0 || stack.kept == stack.frames.count ? "\(stack.frames.count)" : "\(stack.kept) of \(stack.frames.count) kept"
    }

    private var formats: some View {
        Group {
            if item.kind == .video {
                Label(item.duration.map(Self.length) ?? "", systemImage: "play.fill")
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
            } else {
                Text(item.label)
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.white)
        .tileBadge()
    }

    private var spoken: SpokenShot {
        SpokenShot(item: item, bucket: bucket, isPast: isPast, alreadyOnNAS: alreadyOnNAS, destination: destination, isForPhotos: route == .destinationAndPhotos)
    }

    /// e.g. "Burst of 24, 2 kept".
    private var stackStanding: String? {
        guard let stack else { return nil }
        let kept = stack.kept == stack.frames.count ? "all kept" : stack.kept == 0 ? "all rejected" : "\(stack.kept) kept"
        return "Burst of \(stack.frames.count), \(kept)"
    }

    /// Always on the iPad, where they're how a shot is culled by touch; on the Mac under the
    /// pointer, and on the cursor's shot.
    private var showsButtons: Bool {
        #if os(iOS)
        true
        #else
        hovering || isFocused
        #endif
    }

    /// The cursor's ring, where there's a cursor: on the Mac, or with a keyboard attached. By touch
    /// alone it marks nothing a finger acts on, so only Select mode's picks show it.
    private var showsFocus: Bool {
        guard isFocused else { return false }
        #if os(iOS)
        return isPicking || hasKeyboard
        #else
        return true
        #endif
    }

    /// The shot under the pointer is shown in its true colour even when rejected, so it can be
    /// judged against its neighbours. The cursor's stays shaded, so moving onto a reject still shows it.
    private var isLifted: Bool { hovering && !liftHeld }

    var body: some View {
        // The iPhone's tiles stay one size, the badge alone marking a stack.
        if stack != nil, !Device.isPhone {
            tile
                .padding(.top, Self.stackInset)
                .background(alignment: .top) { stackEdges }
        } else {
            tile
        }
    }

    /// How far each frame under a stack's top one shows above it.
    private static let stackEdge: CGFloat = 3
    /// How far a stack's top frame sits below the top of its tile, under the edges of the others.
    static let stackInset: CGFloat = Device.isPhone ? 0 : stackEdge * 2

    /// The edges of the frames under a stack's top one.
    private var stackEdges: some View {
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: cornerRadius, topTrailingRadius: cornerRadius)
                .fill(.secondary.opacity(0.35))
                .padding(.horizontal, 12)
                .frame(height: cornerRadius * 2)
            UnevenRoundedRectangle(topLeadingRadius: cornerRadius, topTrailingRadius: cornerRadius)
                .fill(.secondary.opacity(0.6))
                .padding(.horizontal, 6)
                .frame(height: cornerRadius * 2)
                .offset(y: Self.stackEdge)
        }
        .accessibilityHidden(true)
    }

    private var tile: some View {
        ShotThumbnail(item: item)
            .overlay {
                if bucket == .rejected, !isLifted {
                    // Where its reject button shows, filled, the shade is enough.
                    RejectMark(showsGlyph: !(showsButtons && route != nil && !isPicking))
                } else if isDimmed, !isLifted {
                    ImportedShade()
                }
            }
            .overlay(alignment: .topTrailing) {
                if isDimmed {
                    ImportedCheck()
                        .help("Already \(destination.located)")
                } else if isPicking {
                    PickMark(isPicked: isFocused)
                        .padding(6)
                        .accessibilityHidden(true)
                } else if let route {
                    TileMarks(route: route, offersPhotos: offersPhotos, showsButtons: showsButtons, act: act)
                        .padding(6)
                        // The tile's own actions say the same for VoiceOver.
                        .accessibilityHidden(true)
                } else if bucket == .rejected, isLifted {
                    Image(systemName: "xmark.circle.fill")
                        .font(.largeTitle.weight(.semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .tomato)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                        .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                if let note {
                    Label(note, systemImage: "arrow.uturn.up.circle.fill")
                        .font(.caption2.weight(.medium))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.lake, .white)
                        .tileBadge()
                        .padding(6)
                } else if !alreadyOnNAS.isEmpty, bucket != .onNAS {
                    let present = MediaItem.formats(of: alreadyOnNAS)
                    Label(bucket == .rejected ? "\(present) stays \(destination.locatedShort)" : "\(present) \(destination.locatedShort)", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.medium))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.fern, .white)
                        .tileBadge()
                        .padding(6)
                        .help(bucket == .rejected
                              ? "Rejecting never removes anything from \(destination.phrase). Delete it there if you don't want it."
                              : "Only the other files in this shot will be imported")
                }
            }
            .overlay(alignment: .bottom) {
                // Side by side where the tile is wide enough, otherwise the name above the badge.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 4) {
                        name
                        burstPlace
                        Spacer(minLength: 0)
                        badge
                    }
                    HStack(alignment: .bottom, spacing: 4) {
                        burstPlace
                        Spacer(minLength: 0)
                        badge
                    }
                    HStack(alignment: .bottom, spacing: 4) {
                        Spacer(minLength: 0)
                        badge
                    }
                }
                .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(alignment: .bottom) {
                if let burst { BurstLine(band: burst) }
            }
            .overlay {
                if showsFocus {
                    // Inside the iPhone's tiles, which leave no room between them for a ring.
                    RoundedRectangle(cornerRadius: Device.isPhone ? 0 : cornerRadius + 4)
                        .strokeBorder(bucket.highlight, lineWidth: 3)
                        .padding(Device.isPhone ? 0 : -5)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(stack == nil ? spoken.name : "\(spoken.name), \(stackStanding ?? "")")
            // Not `.isSelected`, which would call a highlighted reject "selected".
            .accessibilityValue([spoken.standing, burst.map { "Burst, \($0.position) of \($0.count)" }, note, isFocused ? "Highlighted" : nil]
                .compactMap(\.self).joined(separator: ", "))
            .accessibilityIdentifier(item.stem)
            // As an image too, so VoiceOver can describe it.
            .accessibilityAddTraits([.isButton, .isImage])
            .onHover { inside in
                hovering = inside
                if !inside { liftHeld = false }
            }
            .onChange(of: bucket) { _, bucket in
                liftHeld = hovering && bucket == .rejected
            }
            .animation(.easeOut(duration: 0.15), value: bucket)
            .animation(.easeOut(duration: 0.15), value: isLifted)
            // The tile keeps its size, so larger text would cover the shot; full screen and
            // VoiceOver say the same at any size.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

extension Color {
    /// The website's ink, in both appearances, so a reject reads the same on any background.
    static let rejectShade = Color(red: 0x1B / 255, green: 0x22 / 255, blue: 0x2B / 255)
    /// The website's paper, for the ✕ over the shade.
    static let rejectGlyph = Color(red: 0xF7 / 255, green: 0xF3 / 255, blue: 0xEB / 255)
}

/// What lies over a rejected shot: a dark shade with a large ✕, a shape as well as a colour so
/// it doesn't depend on telling colours apart. As on the website.
struct RejectMark: View {
    var showsGlyph = true

    var body: some View {
        // A shape rather than a GeometryReader, so it resizes with the full-screen photo shrinking
        // into its tile without being rebuilt every frame.
        Color.rejectShade.opacity(0.72)
            .overlay {
                if showsGlyph { RejectGlyph().fill(Color.rejectGlyph) }
            }
            .allowsHitTesting(false)
    }
}

/// What lies over a shot that's already at the destination, where it's among shots still to cull:
/// it fades into the page, where a reject is darkened.
struct ImportedShade: View {
    var body: some View {
        Color.paper.opacity(0.6).allowsHitTesting(false)
    }
}

/// The check in an imported shot's corner, where the others have their reject button.
struct ImportedCheck: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 22, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .fern)
            .padding(6)
            .accessibilityHidden(true)
    }
}

nonisolated private struct RejectGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        // The website's glyph: 34% of a landscape tile's width, of which the ✕ fills ten
        // 24ths. A portrait tile's is as big as a landscape one of its height would have.
        let arm = min(rect.width, rect.height * 1.5) * 0.34 * 10 / 24
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        var cross = Path()
        cross.move(to: CGPoint(x: centre.x - arm / 2, y: centre.y - arm / 2))
        cross.addLine(to: CGPoint(x: centre.x + arm / 2, y: centre.y + arm / 2))
        cross.move(to: CGPoint(x: centre.x + arm / 2, y: centre.y - arm / 2))
        cross.addLine(to: CGPoint(x: centre.x - arm / 2, y: centre.y + arm / 2))
        return cross.strokedPath(StrokeStyle(lineWidth: max(arm * 0.32, 2), lineCap: .round))
    }
}

/// A shot's place in a burst, as the grid draws it.
struct BurstBand: Equatable {
    let position: Int
    let count: Int
    /// Whether the shots either side of it, wrapping across rows, are frames of the same burst.
    let joinsLeading: Bool
    let joinsTrailing: Bool
}

/// The line under a burst's frames, reaching across the gaps between them so a burst reads as one
/// run: a shape, so it doesn't depend on telling colours apart. The iPhone's grid has no room
/// between rows, so there it runs along the frames' bottom edge instead.
private struct BurstLine: View {
    let band: BurstBand

    /// Below the focus ring, which reaches 5 points past the tile, and clear of the next row's.
    private static let gap: CGFloat = Device.isPhone ? 0 : 9
    private static let thickness: CGFloat = 3
    private static let endInset: CGFloat = Device.isPhone ? 8 : 0

    var body: some View {
        let reach = CardSession.spacing / 2
        let leading = band.joinsLeading ? 0 : Self.thickness / 2
        let trailing = band.joinsTrailing ? 0 : Self.thickness / 2
        UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                               bottomTrailingRadius: trailing, topTrailingRadius: trailing)
            .fill(Device.isPhone ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(.secondary))
            .frame(height: Self.thickness)
            // Over the photo on the iPhone, so it needs an edge on bright frames.
            .shadow(color: .black.opacity(Device.isPhone ? 0.45 : 0), radius: 1.5)
            // Ends short of the tile on the iPhone, so two bursts side by side read as two.
            .padding(.leading, band.joinsLeading ? -reach : Self.endInset)
            .padding(.trailing, band.joinsTrailing ? -reach : Self.endInset)
            .offset(y: Device.isPhone ? 0 : Self.gap + Self.thickness)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension Bucket {
    /// Outlines its highlighted shots.
    var highlight: Color { self == .rejected ? .tomato : .lake }
}

/// A shot's grid thumbnail over black: from the cache at once if it's there, otherwise as soon as
/// it loads, or a placeholder once it can't.
struct ShotThumbnail: View {
    let item: MediaItem

    @State private var image: CGImage?
    @State private var hasNone = false

    init(item: MediaItem) {
        self.item = item
        _image = State(initialValue: Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize))
    }

    var body: some View {
        Color.black
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else if hasNone {
                    NoPreview(item: item)
                }
            }
            .task(id: item.id) {
                // A view that outlives its shot, as a stack's tile does when the cover changes,
                // still holds the last one's image.
                image = Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize)
                hasNone = false
                guard image == nil else { return }
                let loaded = await Thumbnails.shared.image(for: item, maxPixelSize: Thumbnails.gridSize)
                guard !Task.isCancelled else { return }
                image = loaded
                hasNone = loaded == nil
            }
    }
}

private extension View {
    /// The dark backing that keeps a tile's labels legible over any photo.
    func tileBadge(in shape: some Shape = Capsule()) -> some View {
        modifier(TileBadge(shape: shape))
    }
}

private struct TileBadge<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.black.opacity(isOpaque ? 1 : 0.6), in: shape)
    }
}
