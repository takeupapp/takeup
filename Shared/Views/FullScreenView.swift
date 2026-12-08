import SwiftUI

struct FullScreenView: View {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]
    /// The status bar's height, when full screen extends under it.
    var topInset: CGFloat = 0

    /// Room at the bottom for the filmstrip and the caption line under it.
    private static let insets = EdgeInsets(top: 12, leading: 12, bottom: Filmstrip.height + 66, trailing: 12)

    /// How far the photo has been pulled down toward closing, following the finger.
    @State private var pull: CGSize = .zero
    /// The direction the swipe under way started in, which decides what it does.
    @State private var swipeAxis: Axis?
    private var pullProgress: CGFloat { min(max(pull.height / 500, 0), 1) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(macOS)
    @State private var trackpad = TrackpadSwipeMonitor()
    #endif

    var body: some View {
        GeometryReader { geometry in
            let container = geometry.frame(in: .named(LayoutTracker.space))
            let presented = session.fullScreenPresented
            // With Reduce Motion it only fades.
            let source = session.fullScreenClosesInPlace || reduceMotion ? nil : sourceFrame(in: container)
            let target = fittedFrame(in: geometry.size, below: topInset)
            let frame = presented ? target : (source ?? target)

            ZStack(alignment: .bottom) {
                Color.black.opacity(presented ? (reduceTransparency ? 1 : 0.97) * (1 - pullProgress) : 0)

                FullScreenShot(session: session, item: item, bucket: bucket, alreadyOnNAS: alreadyOnNAS)
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
                    .allowsHitTesting(false)

                FullScreenImage(session: session, item: item, rounded: !presented)
                    .frame(width: frame.width, height: frame.height)
                    .overlay {
                        // Rejected shots keep their true colour so the decision can be judged
                        // fairly; the outline marks them instead.
                        if bucket == .rejected {
                            RoundedRectangle(cornerRadius: presented ? 3 : 7)
                                .stroke(.red, lineWidth: 3)
                                .padding(presented ? -6 : 0)
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: bucket)
                    // With no tile to shrink into, it sinks back slightly as it fades.
                    .scaleEffect((presented || source != nil || reduceMotion ? 1 : 0.94) * (1 - 0.4 * pullProgress))
                    .position(x: frame.midX, y: frame.midY)
                    .offset(pull)
                    .opacity(presented || source != nil ? 1 : 0)
                    .id(item.id)
                    .transition(.identity)

                VStack(spacing: 6) {
                    Filmstrip(session: session)
                        // `FullScreenShot` steps through the shots instead.
                        .accessibilityHidden(true)
                    hud
                }
                .padding(.top, 10)
                .environment(\.colorScheme, .dark)
                .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { session.toggleFullScreen() }
            #if os(iOS)
            .contentShape(Rectangle())
            .gesture(swipe)
            .gesture(TrackpadSwipe(moved: swipeMoved, ended: swipeEnded))
            #else
            .background { TrackpadSwipeArea(monitor: trackpad).allowsHitTesting(false).accessibilityHidden(true) }
            .onAppear {
                trackpad.start(leavesAlone: { session.layout.filmstrip.contains($0) }, moved: swipeMoved, ended: swipeEnded)
            }
            .onDisappear { trackpad.stop() }
            #endif
            .onChange(of: presented) { _, presented in
                // Closing shrinks the photo into its tile from wherever the finger left it.
                guard !presented, pull != .zero else { return }
                withAnimation(CardSession.closing) { pull = .zero }
            }
        }
    }

    #if os(iOS)
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { swipeMoved($0.translation) }
            .onEnded { swipeEnded($0.translation, predicted: $0.predictedEndTranslation) }
    }
    #endif

    /// A swipe sideways steps to the next or previous shot, as in Photos. Down pulls the photo
    /// away with the finger and closes once let go far enough, or springs back.
    private func swipeMoved(_ translation: CGSize) {
        let x = translation.width, y = translation.height
        if swipeAxis == nil {
            swipeAxis = y > abs(x) ? .vertical : .horizontal
        }
        if swipeAxis == .vertical {
            // Above where it started, it resists rather than following.
            pull = CGSize(width: x, height: y > 0 ? y : y / 4)
        }
    }

    private func swipeEnded(_ translation: CGSize, predicted: CGSize) {
        let axis = swipeAxis
        swipeAxis = nil
        let x = translation.width
        if axis == .vertical {
            if translation.height > 120 || predicted.height > 400 {
                // Together with the shrink, so the photo carries on from under the finger.
                session.toggleFullScreen()
                withAnimation(CardSession.closing) { pull = .zero }
            } else {
                withAnimation(.snappy(duration: 0.3)) { pull = .zero }
            }
        } else if abs(x) > 50 {
            session.moveFocus(x < 0 ? .right : .left)
        }
    }

    /// The tile's frame relative to this view, when the tile is on screen to grow out of.
    private func sourceFrame(in container: CGRect) -> CGRect? {
        guard let tile = session.layout.tiles[item.id],
              session.layout.viewport.intersects(tile)
        else { return nil }
        return tile.offsetBy(dx: -container.minX, dy: -container.minY)
    }

    /// Fitted under the status bar, which full screen leaves showing.
    private func fittedFrame(in size: CGSize, below top: CGFloat) -> CGRect {
        var insets = Self.insets
        insets.top += top
        let available = CGRect(origin: .zero, size: size).inset(by: insets)
        let aspect = CGFloat(item.aspectRatio)
        var fitted = available
        if available.width / available.height > aspect {
            fitted.size.width = available.height * aspect
        } else {
            fitted.size.height = available.width / aspect
        }
        fitted.origin.x = available.midX - fitted.width / 2
        fitted.origin.y = available.midY - fitted.height / 2
        return fitted
    }

    private var burst: BurstIndex.Place? { session.burst(of: item.id) }

    private var canMarkForPhotos: Bool { session.past == nil && bucket == .selected && PhotosOption.isOn() }

    /// A past import's reject that's still in the Rejected bin.
    private var canRecover: Bool { bucket == .rejected && session.past?.bin != nil }

    private var hud: some View {
        HStack(spacing: 14) {
            Group {
                if let pillTone {
                    StatusBadge(pillText, tone: pillTone)
                } else {
                    Text(pillText)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.red.opacity(0.25)))
                        .foregroundStyle(.red)
                }
            }
            // Capitals can be spelled out.
            .accessibilityLabel(pillText.localizedCapitalized)
            Text("\(item.stem) · \(item.label)")
            Text(item.captureDate.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary).layoutPriority(-1)
            if let burst {
                Label("Burst · \(burst.position) of \(burst.count)", systemImage: "photo.stack")
                    .monospacedDigit()
                    .layoutPriority(-1)
            }
            if let partialNote { Text(partialNote).foregroundStyle(.fern).lineLimit(2) }
            Spacer()
            #if os(macOS)
            if bucket != .onNAS, session.past == nil {
                KeyHint(key: "X", label: bucket == .rejected ? "un-reject" : "reject")
                KeyHint(key: "⇧X", label: "reject and next")
                if burst != nil { KeyHint(key: "B", label: "keep only this") }
            } else if canRecover {
                KeyHint(key: "X", label: "upload to \(session.library.destination.displayName)")
            }
            if canMarkForPhotos {
                KeyHint(key: "P", label: session.isForPhotos(item) ? "don't add to Photos" : "add to Photos")
            }
            if item.kind == .video { KeyHint(key: "K", label: "play") }
            KeyHint(key: "← →", label: "next")
            KeyHint(key: "space", label: "close")
            #else
            if bucket != .onNAS, session.past == nil {
                Button(bucket == .rejected ? "Keep" : "Reject", systemImage: bucket == .rejected ? "checkmark.circle" : "xmark.circle") {
                    session.toggleRejected()
                }
                .buttonStyle(.bordered)
                .tint(bucket == .rejected ? .lake : .red)
                if burst != nil {
                    Button("Keep Only This", systemImage: "checkmark.rectangle.stack") { session.keepOnlyThis() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Keep Only This in Burst")
                }
                if canMarkForPhotos {
                    let isForPhotos = session.isForPhotos(item)
                    Button(isForPhotos ? "In Photos" : "Photos", systemImage: isForPhotos ? "checkmark.circle.fill" : "photo.badge.plus") {
                        session.togglePhotos()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(isForPhotos ? "Don't Add to Photos" : "Add to Photos")
                }
            } else if canRecover {
                Button("Upload to \(session.library.destination.displayName)", systemImage: "arrow.up.circle") { session.toggleRejected() }
                    .buttonStyle(.bordered)
                    .tint(.lake)
            }
            Button("Close", systemImage: "xmark") { session.toggleFullScreen() }
                .buttonStyle(.bordered)
                .labelStyle(.iconOnly)
                // Adds ⌘., for iPad keyboards without an Escape key.
                .keyboardShortcut(.cancelAction)
            #endif
        }
        .font(.callout)
        .lineLimit(1)
        // One line over the photo, which larger text would cover.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var partialNote: String? {
        guard bucket != .onNAS, !alreadyOnNAS.isEmpty else { return nil }
        let present = MediaItem.formats(of: alreadyOnNAS)
        let missing = MediaItem.formats(of: item.files.filter { !alreadyOnNAS.contains($0) })
        return bucket == .selected
            ? "\(present) already \(session.destination.locatedShort) · only \(missing) will import"
            : "\(present) stays \(session.destination.locatedShort) · \(missing) won't be imported"
    }

    private var pillText: String {
        switch bucket {
        case .selected: session.past == nil ? "KEEPER" : "IMPORTED"
        case .rejected: "REJECTED"
        case .onNAS: "\(session.destination.locatedShort.localizedUppercase) · VIEW ONLY"
        }
    }

    private var pillTone: StatusBadge.Tone? {
        switch bucket {
        case .selected: .lake
        case .rejected: nil
        case .onNAS: .fern
        }
    }
}

private extension CGRect {
    func inset(by insets: EdgeInsets) -> CGRect {
        CGRect(x: minX + insets.leading, y: minY + insets.top,
               width: width - insets.leading - insets.trailing, height: height - insets.top - insets.bottom)
    }
}

/// Shows the best image already loaded for a shot, upgrading to the full-size one when it arrives.
/// A clip shows its grid thumbnail until the player has its first frame.
private struct FullScreenImage: View {
    let session: CardSession
    let item: MediaItem
    let rounded: Bool

    @State private var image: CGImage?
    @State private var hasNone = false
    @State private var clipShowing = false
    @State private var playback: Playback?

    init(session: CardSession, item: MediaItem, rounded: Bool) {
        self.session = session
        self.item = item
        self.rounded = rounded
        _image = State(initialValue: Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.fullSize)
            ?? Thumbnails.shared.cached(for: item, maxPixelSize: Thumbnails.gridSize))
    }

    var body: some View {
        Group {
            switch item.kind {
            case .photo:
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else if hasNone {
                    NoPreview(item: item)
                } else {
                    Color.black
                }
            case .video:
                Group {
                    if let playback {
                        PlayerView(player: playback.player, onReady: clipReady)
                            .accessibilityHidden(true)
                    } else {
                        Color.black
                    }
                }
                .overlay {
                    if !clipShowing, let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let playback, !rounded {
                        ZStack(alignment: .bottom) {
                            // Anywhere on the clip plays or pauses it, as K does.
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { playback.togglePlaying() }
                            ClipControls(playback: playback)
                        }
                    }
                }
                .onAppear {
                    guard playback == nil else { return }
                    let url = CopyAhead.localCopy(of: item.displayFile.url) ?? item.displayFile.url
                    playback = Playback(url: url, duration: item.duration)
                }
                .onDisappear { playback?.stop() }
                .onChange(of: session.playbackToggles) { playback?.togglePlaying() }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: rounded ? 7 : 0))
        .task(id: item.id) {
            // The player draws a clip at full size itself.
            let size = item.kind == .video ? Thumbnails.gridSize : Thumbnails.fullSize
            let full = await Thumbnails.shared.image(for: item, maxPixelSize: size)
            // The load carries on (and is cached) if the user steps on; don't show it here then.
            guard !Task.isCancelled else { return }
            guard let full else {
                hasNone = true
                return
            }
            image = full
        }
    }

    private func clipReady() {
        clipShowing = true
        session.clipReady(item.id)
    }
}

/// The shots full screen steps through, with the current one held in the middle at full
/// brightness and its neighbours slightly dimmed. Only the thumbnails near the window are built.
private struct Filmstrip: View {
    let session: CardSession

    static let height: CGFloat = 54
    fileprivate static let spacing: CGFloat = 4

    @State private var position = ScrollPosition()
    @State private var phase: ScrollPhase = .idle

    var body: some View {
        GeometryReader { geometry in
            let shots = session.fullScreenShots
            let widths = shots.map { Self.height * CGFloat(min(max($0.aspectRatio, 0.5), 2)) }
            let starts = Self.starts(of: widths)
            let current = shots.firstIndex { $0.id == session.fullScreenID } ?? 0
            let centres = shots.indices.map { starts[$0] + widths[$0] / 2 }
            // A scroll view, for the system's own momentum. Half a window of padding at each end lets
            // the first and last shots reach the middle, so a content offset of x puts the strip's
            // point x in the middle.
            ScrollView(.horizontal) {
                LazyHStack(spacing: Self.spacing) {
                    ForEach(Array(shots.enumerated()), id: \.element.id) { index, shot in
                        FilmstripThumb(item: shot, rejected: session.bucket(of: shot) == .rejected)
                            .frame(width: widths[index], height: Self.height)
                            .opacity(index == current ? 1 : 0.55)
                            .onTapGesture { session.showInFullScreen(shot.id) }
                    }
                }
                .padding(.horizontal, geometry.size.width / 2)
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .scrollTargetBehavior(CentreSnapping(centres: centres))
            .onScrollPhaseChange { _, newPhase in phase = newPhase }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                // Only the user's scrolling picks the shot; scrolling to follow a swipe doesn't.
                guard phase == .interacting || phase == .decelerating, !shots.isEmpty else { return }
                let index = starts.lastIndex { $0 - Self.spacing / 2 <= x } ?? 0
                if shots[index].id != session.fullScreenID { session.showInFullScreen(shots[index].id, animated: false) }
            }
            .onChange(of: current, initial: true) { old, new in
                // Not while the user is scrolling the strip; but while it's still gliding to the last
                // shot, as happens with every step of a held arrow key, it heads for this one instead.
                guard phase != .interacting, phase != .decelerating, centres.indices.contains(new) else { return }
                let animated = old != new && session.lastStepAnimated
                withAnimation(animated ? Motion.unlessReduced(.snappy(duration: 0.25)) : nil) { position.scrollTo(x: centres[new]) }
            }
        }
        .frame(height: Self.height)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.layout.filmstrip = $0 }
    }

    private static func starts(of widths: [CGFloat]) -> [CGFloat] {
        var starts: [CGFloat] = []
        var x: CGFloat = 0
        for width in widths {
            starts.append(x)
            x += width + spacing
        }
        return starts
    }
}

/// Brings the strip to rest with the shot nearest where it would stop centred.
private struct CentreSnapping: ScrollTargetBehavior {
    let centres: [CGFloat]

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let x = target.rect.minX
        guard let nearest = centres.min(by: { abs($0 - x) < abs($1 - x) }) else { return }
        target.rect.origin.x = nearest
    }
}

private struct FilmstripThumb: View {
    let item: MediaItem
    let rejected: Bool

    var body: some View {
        ShotThumbnail(item: item)
            .overlay {
                if rejected {
                    Color.rejectShade.opacity(0.6)
                        .overlay {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.rejectGlyph)
                        }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .video {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay {
                if rejected {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(.red, lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
    }
}
