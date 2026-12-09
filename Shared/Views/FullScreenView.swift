import SwiftUI

struct FullScreenView: View {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]
    /// The status bar's height, when full screen extends under it.
    var topInset: CGFloat = 0

    /// Room at the top for the close button, and at the bottom for the filmstrip and the buttons
    /// under it.
    #if os(iOS)
    private static let insets = EdgeInsets(top: 56, leading: 12, bottom: Filmstrip.height + 84, trailing: 12)
    #else
    private static let insets = EdgeInsets(top: 48, leading: 12, bottom: Filmstrip.height + 70, trailing: 12)
    #endif
    /// The iPad's toolbar sits right behind the close button, so it's hidden entirely there.
    #if os(iOS)
    private static let backdrop = 1.0
    #else
    private static let backdrop = 0.97
    #endif
    /// How far a swipe up or down has to go, or be flung, to keep or reject the shot.
    private static let swipeDistance: CGFloat = 110
    private static let flingDistance: CGFloat = 420
    /// How far sideways a swipe up leans to choose between the destination alone and with Photos.
    private static let lean: CGFloat = 36

    #if os(iOS)
    static let knowsSwipesKey = "knowsFullScreenSwipes"
    /// Set once a swipe has kept or rejected a shot, after which the hint at the top goes.
    @AppStorage(knowsSwipesKey) private var knowsSwipes = false
    #endif

    /// How far the photo has been pulled, following the finger.
    @State private var pull: CGSize = .zero
    /// The direction the swipe under way started in, which decides what it does.
    @State private var swipeAxis: Axis?
    /// How far a pinch has shrunk the photo toward closing.
    @State private var pinch: CGFloat = 1
    /// Where the last swipe sent its shot, shown for a moment over the next one.
    @State private var sent: SentShot?
    /// In the burst view, how far the photo is zoomed in, kept from frame to frame so focus can be
    /// compared at the same spot; and where it's panned to.
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    /// Pulling down closes a shot that can't be culled, and rejects one that can.
    private var pullProgress: CGFloat {
        let closing = route == nil ? min(max(pull.height / 500, 0), 1) : 0
        return max(closing, min(max((1 - pinch) / 0.5, 0), 1))
    }
    private var isBurstView: Bool { session.openBurst != nil }
    /// The stacked burst on screen, outside the burst view, which stands for all its frames.
    private var stack: CardSession.Stack? { isBurstView ? nil : session.stack(of: item.id) }
    /// What's on screen: a stack's frame on top.
    private var shown: MediaItem { stack?.cover ?? item }
    private var shownBucket: Bucket { stack.map { $0.kept == 0 ? .rejected : .selected } ?? bucket }
    private var route: CardSession.Route? { session.tileRoute(of: item) }
    /// Where the frame on screen goes if ticked, in the burst view.
    private var pick: CardSession.Route? { session.burstPicks[item.id] }
    /// What letting go now would do, while a swipe up or down is under way.
    private var swipeIntent: SwipeIntent? {
        guard swipeAxis == .vertical, let route, pull.height != 0 else { return nil }
        let progress = min(abs(pull.height) / Self.swipeDistance, 1)
        if pull.height > 0 { return SwipeIntent(route: .nowhere, progress: progress) }
        let target: CardSession.Route = if !session.offersPhotos {
            .destination
        } else if pull.width > Self.lean {
            .destinationAndPhotos
        } else if pull.width < -Self.lean {
            .destination
        } else {
            (isBurstView ? pick : route) == .destinationAndPhotos ? .destinationAndPhotos : .destination
        }
        return SwipeIntent(route: target, progress: progress)
    }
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
            let target = fittedFrame(in: geometry.size, below: topInset, aspect: shown.aspectRatio)
            let frame = presented ? target : (source ?? target)

            ZStack(alignment: .bottom) {
                Color.black.opacity(presented ? (reduceTransparency ? 1 : Self.backdrop) * (1 - pullProgress) : 0)

                FullScreenShot(session: session, item: item, bucket: bucket, alreadyOnNAS: alreadyOnNAS)
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
                    .allowsHitTesting(false)

                SwipeWash(intent: swipeIntent, isBurstView: isBurstView)
                    .allowsHitTesting(false)

                FullScreenImage(session: session, item: shown, rounded: !presented)
                    .frame(width: frame.width, height: frame.height)
                    .scaleEffect(isBurstView ? zoom : 1)
                    .offset(isBurstView ? pan : .zero)
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    .overlay {
                        // Rejected shots keep their true colour so the decision can be judged
                        // fairly; the outline marks them instead. In the burst view, ticks do.
                        if isBurstView, pick != nil {
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(.white, lineWidth: 3)
                                .padding(-6)
                        } else if !isBurstView, shownBucket == .rejected {
                            RoundedRectangle(cornerRadius: presented ? 3 : 7)
                                .stroke(.red, lineWidth: 3)
                                .padding(presented ? -6 : 0)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isBurstView, let pick {
                            Label(pick == .destinationAndPhotos ? "Keeper + Photos" : "Keeper", systemImage: "checkmark.circle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Color.rejectShade)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.white, in: Capsule())
                                .padding(12)
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: shownBucket)
                    .animation(.snappy(duration: 0.2), value: pick)
                    // With no tile to shrink into, it sinks back slightly as it fades.
                    .scaleEffect((presented || source != nil || reduceMotion ? 1 : 0.94) * (1 - 0.4 * pullProgress) * (1 - 0.06 * (swipeIntent?.progress ?? 0)))
                    .position(x: frame.midX, y: frame.midY)
                    .offset(route == nil ? pull : CGSize(width: pull.width * 0.5, height: pull.height * 0.7))
                    .opacity(presented || source != nil ? 1 : 0)
                    .id(item.id)
                    .transition(.identity)

                #if os(iOS)
                if presented, !knowsSwipes, route != nil, swipeIntent == nil {
                    SwipeHint(offersPhotos: session.offersPhotos, isBurstView: isBurstView)
                        // Below the burst view's title.
                        .padding(.top, topInset + (isBurstView ? 62 : 14))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                #endif

                SwipeTargets(intent: swipeIntent, destination: session.destination, offersPhotos: session.offersPhotos, isBurstView: isBurstView)
                    .padding(.top, topInset + 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)

                if let sent {
                    // Where the target it was swiped to showed, so that target seems to confirm.
                    SwipeConfirmation(route: sent.route, destination: session.destination, isBurstView: sent.inBurstView)
                        .padding(sent.route == .nowhere ? .bottom : .top, sent.route == .nowhere ? Filmstrip.height + 110 : topInset + 12)
                        .frame(maxHeight: .infinity, alignment: sent.route == .nowhere ? .bottom : .top)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                        .id(sent.id)
                }

                VStack(spacing: 6) {
                    Filmstrip(session: session)
                        // `FullScreenShot` steps through the shots instead.
                        .accessibilityHidden(true)
                    hud
                }
                .padding(.top, 10)
                .environment(\.colorScheme, .dark)
                .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)

                closeButton
                    .padding(.top, topInset + 12)
                    .padding(.leading, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.colorScheme, .dark)
                    .opacity(presented && swipeIntent == nil ? 1 - min(pullProgress * 4, 1) : 0)

                if isBurstView, presented, swipeIntent == nil {
                    burstTitle
                        .padding(.top, topInset + 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .environment(\.colorScheme, .dark)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { session.toggleFullScreen() }
            #if os(iOS)
            .contentShape(Rectangle())
            .gesture(swipe)
            .simultaneousGesture(isBurstView ? nil : pinchToClose)
            .simultaneousGesture(isBurstView ? zoomGesture : nil)
            .simultaneousGesture(isBurstView ? TapGesture(count: 2).onEnded { toggleZoom() } : nil)
            .gesture(TrackpadSwipe(moved: swipeMoved, ended: swipeEnded))
            #else
            .simultaneousGesture(isBurstView ? zoomGesture : nil)
            .background { TrackpadSwipeArea(monitor: trackpad).allowsHitTesting(false).accessibilityHidden(true) }
            .onAppear {
                trackpad.start(leavesAlone: { session.layout.filmstrip.contains($0) }, moved: swipeMoved, ended: swipeEnded)
            }
            .onDisappear { trackpad.stop() }
            #endif
            .onChange(of: session.burstZoomToggles) { toggleZoom() }
            .onChange(of: isBurstView) {
                zoom = 1
                zoomBase = 1
                pan = .zero
                panBase = .zero
            }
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

    /// Pinching in closes, as in Photos: the photo shrinks with the fingers, and closes once let go
    /// small enough, or springs back.
    private var pinchToClose: some Gesture {
        MagnifyGesture()
            .onChanged { pinch = min($0.magnification, 1) }
            .onEnded { value in
                if value.magnification < 0.8 {
                    session.toggleFullScreen()
                    withAnimation(CardSession.closing) { pinch = 1 }
                } else {
                    withAnimation(.snappy(duration: 0.3)) { pinch = 1 }
                }
            }
    }
    #endif

    /// Pinching in the burst view zooms, up to 4×, to judge focus.
    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { zoom = min(max(zoomBase * $0.magnification, 1), 4) }
            .onEnded { _ in
                if zoom < 1.1 { toggleZoom(to: 1) }
                zoomBase = zoom
            }
    }

    /// Double-tapping, or Z, zooms in to 2.5× or back out.
    private func toggleZoom(to scale: CGFloat? = nil) {
        withAnimation(.snappy(duration: 0.25)) {
            zoom = scale ?? (zoom > 1 ? 1 : 2.5)
            if zoom == 1 { pan = .zero }
        }
        zoomBase = zoom
        panBase = pan
    }

    /// A swipe sideways steps to the next or previous shot, as in Photos. Up keeps the shot, leaning
    /// toward where it goes, and down rejects it; either moves on once let go far enough, or springs
    /// back. A shot that can't be culled is pulled down to close instead.
    private func swipeMoved(_ translation: CGSize) {
        let x = translation.width, y = translation.height
        if isBurstView, zoom > 1 {
            pan = CGSize(width: panBase.width + x, height: panBase.height + y)
            return
        }
        if swipeAxis == nil {
            swipeAxis = abs(y) > abs(x) ? .vertical : .horizontal
        }
        if swipeAxis == .vertical {
            if route != nil {
                pull = translation
            } else {
                // Above where it started, it resists rather than following.
                pull = CGSize(width: x, height: y > 0 ? y : y / 4)
            }
        }
    }

    private func swipeEnded(_ translation: CGSize, predicted: CGSize) {
        if isBurstView, zoom > 1 {
            panBase = pan
            return
        }
        let axis = swipeAxis
        let intent = swipeIntent
        swipeAxis = nil
        let x = translation.width
        if axis == .vertical {
            let far = abs(translation.height) > Self.swipeDistance || abs(predicted.height) > Self.flingDistance
            let sameWay = (predicted.height > 0) == (translation.height > 0)
            if let intent, far, sameWay {
                pull = .zero
                #if os(iOS)
                knowsSwipes = true
                #endif
                confirm(intent.route)
                if isBurstView {
                    session.pickAndMoveOn(intent.route == .nowhere ? nil : intent.route)
                } else if intent.route == .nowhere {
                    session.rejectAndMoveOn()
                } else {
                    session.keepAndMoveOn(to: intent.route)
                }
            } else if route == nil, translation.height > 120 || predicted.height > 400 {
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

    private func confirm(_ route: CardSession.Route) {
        let shot = SentShot(route: route, inBurstView: isBurstView)
        withAnimation(.snappy(duration: 0.18)) { sent = shot }
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard sent?.id == shot.id else { return }
            withAnimation(.easeOut(duration: 0.25)) { sent = nil }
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
    private func fittedFrame(in size: CGSize, below top: CGFloat, aspect: Double) -> CGRect {
        var insets = Self.insets
        insets.top += top
        let available = CGRect(origin: .zero, size: size).inset(by: insets)
        let aspect = CGFloat(aspect)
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

    /// A past import's reject that's still in the Rejected bin.
    private var canRecover: Bool { bucket == .rejected && session.past?.bin != nil }

    private var closeButton: some View {
        Button { session.toggleFullScreen() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.16), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Close (Space)")
        .accessibilityLabel("Close")
        #if os(iOS)
        // Adds ⌘., for iPad keyboards without an Escape key.
        .keyboardShortcut(.cancelAction)
        #endif
    }

    /// At the top of the burst view: where in the burst, and how many frames are ticked.
    private var burstTitle: some View {
        let frames = session.burstViewFrames
        let index = (frames.firstIndex { $0.id == item.id } ?? 0) + 1
        let ticked = session.burstPicks.count
        return HStack(spacing: 8) {
            Label("Burst · \(index) of \(frames.count)", systemImage: "square.stack")
                .monospacedDigit()
            if ticked > 0 {
                Text("\(ticked) ticked")
                    .foregroundStyle(Color.rejectShade)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.white, in: Capsule())
            }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.white.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    /// The burst view's: tick the frame on screen as a keeper, with Photos as well; then keep the
    /// ticked frames and reject the rest, or reject the whole burst.
    private var burstHUD: some View {
        let frames = session.burstViewFrames.count
        let ticked = session.burstPicks.count
        return HStack(spacing: 10) {
            keeperButton("Keeper", route: .destination, key: "K")
            if session.offersPhotos {
                keeperButton("Keeper + Photos", route: .destinationAndPhotos, key: "P")
            }
            Spacer(minLength: 8)
            Button(role: .destructive) { session.rejectBurst() } label: {
                Label("Reject Burst", systemImage: "xmark")
            }
            .buttonStyle(.bordered)
            .tint(.tomato)
            .controlSize(.large)
            Button { session.finishBurst() } label: {
                HStack(spacing: 6) {
                    Text(ticked == 0 ? "Keep All \(frames)" : "Done · Keep \(ticked), Reject \(frames - ticked)")
                    #if os(macOS)
                    KeyHint(key: "↩", label: "")
                    #endif
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.lake)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .font(.callout.weight(.semibold))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func keeperButton(_ title: String, route: CardSession.Route, key: String) -> some View {
        let isOn = pick == route
        return Button { session.togglePick(route) } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(title)
                if showsKeys {
                    Text(key)
                        .font(.caption.weight(.semibold).monospaced())
                        .padding(.horizontal, 4)
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.6), lineWidth: 1) }
                        .opacity(0.8)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: Self.buttonHeight)
            .foregroundStyle(isOn ? Color.rejectShade : .white.opacity(0.9))
            .background {
                if isOn {
                    Capsule().fill(.white)
                } else {
                    Capsule().strokeBorder(.white.opacity(0.3), lineWidth: 1.5)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: isOn)
    }

    #if os(iOS)
    private static let buttonHeight: CGFloat = 44
    #else
    private static let buttonHeight: CGFloat = 32
    #endif

    @ViewBuilder
    private var hud: some View {
        if isBurstView {
            burstHUD
        } else {
            culledHUD
        }
    }

    private var culledHUD: some View {
        HStack(spacing: 14) {
            if let stack, let route {
                RouteButtons(current: route, destination: session.destination, offersPhotos: session.offersPhotos, showsKeys: showsKeys) { chosen in
                    session.send([item.id], to: chosen)
                }
                Button { session.openBurstView(item.id) } label: {
                    HStack(spacing: 6) {
                        Label(stack.kept > 0 && stack.kept < stack.frames.count ? "Open Burst · \(stack.kept) of \(stack.frames.count) Kept" : "Open Burst of \(stack.frames.count)",
                              systemImage: "square.stack")
                        #if os(macOS)
                        KeyHint(key: "↩", label: "")
                        #endif
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.lake)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            } else if let route {
                RouteButtons(current: route, destination: session.destination, offersPhotos: session.offersPhotos, showsKeys: showsKeys) { chosen in
                    session.send([item.id], to: chosen)
                }
                if burst != nil {
                    Button { session.keepOnlyThis() } label: {
                        HStack(spacing: 6) {
                            Label("Keep Only This", systemImage: "checkmark.rectangle.stack")
                            #if os(macOS)
                            KeyHint(key: "B", label: "")
                            #endif
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel("Keep Only This in Burst")
                }
            } else {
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
                if canRecover {
                    Button("Upload to \(session.library.destination.displayName)", systemImage: "arrow.up.circle") { session.toggleRejected() }
                        .buttonStyle(.bordered)
                        .tint(.lake)
                    #if os(macOS)
                    KeyHint(key: "X", label: "")
                    #endif
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 10) {
                    if let stack {
                        Label("Burst of \(stack.frames.count)", systemImage: "square.stack")
                            .monospacedDigit()
                    } else if let burst {
                        Label("\(burst.position) of \(burst.count)", systemImage: "photo.stack")
                            .monospacedDigit()
                            .help("Burst: \(burst.count) shots taken in quick succession")
                    }
                    Text("\(shown.stem) · \(shown.label)")
                }
                if let partialNote {
                    Text(partialNote).foregroundStyle(.fern)
                } else {
                    Text(shown.captureDate.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .layoutPriority(-1)
            #if os(macOS)
            HStack(spacing: 10) {
                if item.kind == .video { KeyHint(key: "K", label: "play") }
                KeyHint(key: "← →", label: "next")
            }
            .layoutPriority(-2)
            #endif
        }
        .font(.callout)
        .lineLimit(1)
        // One line over the photo, which larger text would cover.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var showsKeys: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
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
                        let inBurstView = session.openBurst != nil
                        let stack = inBurstView ? nil : session.stack(of: shot.id)
                        FilmstripThumb(item: stack?.cover ?? shot,
                                       rejected: !inBurstView && (stack.map { $0.kept == 0 } ?? (session.bucket(of: shot) == .rejected)),
                                       picked: inBurstView && session.burstPicks[shot.id] != nil, isStack: stack != nil)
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
    /// Ticked as a keeper, in the burst view.
    var picked = false
    var isStack = false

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
            .overlay(alignment: .topTrailing) {
                if picked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.lake)
                        .padding(3)
                } else if isStack {
                    Image(systemName: "square.stack.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay {
                if rejected {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(.red, lineWidth: 1.5)
                } else if picked {
                    RoundedRectangle(cornerRadius: 3).strokeBorder(.white, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
    }
}

/// What letting go of a swipe up or down would do, and how far it has gone toward doing it.
private struct SwipeIntent: Equatable {
    let route: CardSession.Route
    /// 1 once letting go does it.
    let progress: CGFloat
}

/// Tints the screen from the edge the swipe heads for: the destination's colour above, a reject's below.
private struct SwipeWash: View {
    let intent: SwipeIntent?
    /// Down passes a frame over in the burst view, rather than rejecting it.
    let isBurstView: Bool

    var body: some View {
        let rejecting = intent?.route == .nowhere
        let below = isBurstView ? Color.gray : Color.tomato
        LinearGradient(colors: [(rejecting ? below : Color.lake).opacity(0.55), .clear],
                       startPoint: rejecting ? .bottom : .top, endPoint: .center)
            .opacity(intent.map { 0.25 + 0.75 * $0.progress } ?? 0)
            .animation(.easeOut(duration: 0.12), value: intent)
            .accessibilityHidden(true)
    }
}

/// Where a swipe would send the shot, over the photo while it's under way: up, the destination
/// alone or with Photos, the one leant toward lit; down, Reject.
private struct SentShot: Equatable {
    let id = UUID()
    let route: CardSession.Route
    /// Ticked or passed over, rather than sent.
    let inBurstView: Bool
}

/// Where a swiped shot went, shown for a moment as the next one comes in.
private struct SwipeConfirmation: View {
    let route: CardSession.Route
    let destination: Destination
    /// Ticked as a keeper or passed over, rather than sent.
    let isBurstView: Bool

    var body: some View {
        let isReject = route == .nowhere
        Label {
            Text(title)
        } icon: {
            Image(systemName: isReject ? (isBurstView ? "arrow.down" : "xmark") : "checkmark")
        }
        .font(.title3.weight(.bold))
        .foregroundStyle(isReject ? Color.white : Color.rejectShade)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(isReject ? AnyShapeStyle(isBurstView ? Color.gray : Color.tomato) : AnyShapeStyle(.white), in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .accessibilityHidden(true)
    }

    private var title: String {
        switch route {
        case .nowhere: isBurstView ? "Not a Keeper" : "Rejected"
        case .destination: isBurstView ? "Keeper" : destination.displayName
        case .destinationAndPhotos: isBurstView ? "Keeper + Photos" : "\(destination.displayName) + Photos"
        }
    }
}

/// How to keep or reject by swiping, until it has been done once.
private struct SwipeHint: View {
    let offersPhotos: Bool
    let isBurstView: Bool

    var body: some View {
        HStack(spacing: 14) {
            if isBurstView {
                Label("Swipe up to tick a keeper", systemImage: "arrow.up")
                Label("Down to pass", systemImage: "arrow.down")
            } else {
                Label(offersPhotos ? "Swipe up to keep, leaning right for Photos too" : "Swipe up to keep", systemImage: "arrow.up")
                Label("Down to reject", systemImage: "arrow.down")
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.white.opacity(0.12), in: Capsule())
        .accessibilityHidden(true)
    }
}

private struct SwipeTargets: View {
    let intent: SwipeIntent?
    let destination: Destination
    let offersPhotos: Bool
    /// Up ticks a keeper and down passes the frame over, in the burst view.
    let isBurstView: Bool

    var body: some View {
        ZStack {
            if let intent, intent.route != .nowhere {
                HStack(spacing: 12) {
                    target(isBurstView ? "Keeper" : destination.displayName, detail: isBurstView ? "To \(destination.displayName)" : "Keep",
                           symbol: isBurstView ? "checkmark.circle" : destination.symbol, isOn: intent.route == .destination, ready: intent.progress >= 1)
                    if offersPhotos {
                        target(isBurstView ? "Keeper + Photos" : "\(destination.displayName) + Photos",
                               detail: isBurstView ? "To \(destination.displayName) and Photos" : "Keep and add to Photos", symbol: "photo.on.rectangle",
                               isOn: intent.route == .destinationAndPhotos, ready: intent.progress >= 1)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let intent, intent.route == .nowhere {
                Label(isBurstView ? "Not a Keeper" : "Reject", systemImage: isBurstView ? "arrow.down" : "xmark")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background((isBurstView ? Color.gray : Color.tomato).opacity(intent.progress >= 1 ? 1 : 0.6), in: Capsule())
                    .scaleEffect(intent.progress >= 1 ? 1.08 : 1)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Filmstrip.height + 110)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: intent)
        .accessibilityHidden(true)
    }

    private func target(_ title: String, detail: String, symbol: String, isOn: Bool, ready: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.caption).opacity(0.75)
            }
        }
        .lineLimit(1)
        .foregroundStyle(isOn ? Color.rejectShade : .white)
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background {
            if isOn {
                Capsule().fill(.white)
            } else {
                Capsule().fill(.black.opacity(0.35)).overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1.5))
            }
        }
        .scaleEffect(isOn ? (ready ? 1.08 : 1.02) : 0.96)
        .shadow(color: .black.opacity(isOn ? 0.3 : 0), radius: 8, y: 3)
    }
}
