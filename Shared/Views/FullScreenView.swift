import SwiftUI

struct FullScreenView: View {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]
    /// The status bar's height, when full screen extends under it.
    var topInset: CGFloat = 0

    /// Room at the top for the close button, and at the bottom for the filmstrip, the buttons
    /// under it and the line of keys under those.
    #if os(iOS)
    private static let insets = EdgeInsets(top: 56, leading: 12, bottom: Filmstrip.height + 104, trailing: 12)
    #else
    private static let insets = EdgeInsets(top: 48, leading: 12, bottom: Filmstrip.height + 92, trailing: 12)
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
    /// How far sideways a swipe up leans to reject, to the left, or add to Photos, to the right.
    private static let lean: CGFloat = 36

    #if os(iOS)
    static let knowsSwipesKey = "knowsFullScreenSwipes"
    static let knowsRejectSwipeKey = "knowsRejectSwipe"
    /// Set once a swipe has sent a shot to Photos, or where Photos isn't offered has kept one; and
    /// once one has rejected a shot. The hint at the top stays until both: leaning is the part not
    /// seen otherwise.
    @AppStorage(knowsSwipesKey) private var knowsSwipes = false
    @AppStorage(knowsRejectSwipeKey) private var knowsRejectSwipe = false
    static let burstGesturesKey = "burstGestureUses"
    /// How often a tap or pinch has gone into a burst or back out, until which a hint says they can.
    @AppStorage(burstGesturesKey) private var burstGestures = 0
    #endif

    /// How tall the filmstrip and the buttons under it are, which grow with larger text and
    /// stack on an iPhone, so the photo is fitted above them.
    @State private var bottomHeight: CGFloat = 0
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
    /// Pulling down closes, as in Photos.
    private var pullProgress: CGFloat {
        let closing = min(max(pull.height / 500, 0), 1)
        return max(closing, min(max((1 - pinch) / 0.5, 0), 1))
    }
    private var isBurstView: Bool { session.openBurst != nil }
    /// The stacked burst on screen, outside the burst view, which stands for all its frames.
    private var stack: CardSession.Stack? { isBurstView ? nil : session.stack(of: item.id) }
    /// What's on screen: a stack's frame on top.
    private var shown: MediaItem { stack?.cover ?? item }
    private var shownBucket: Bucket { stack.map { $0.kept == 0 ? .rejected : .selected } ?? bucket }
    /// In the burst view, the frame's own, though the first frame is also its stack's tile.
    private var route: CardSession.Route? { isBurstView ? session.route(of: item) : session.tileRoute(of: item) }
    /// What letting go now would do, while a swipe up is under way: straight up keeps, leaning
    /// left rejects and leaning right adds to Photos too, the same way round for every shot.
    private var swipeIntent: SwipeIntent? {
        guard swipeAxis == .vertical, let route, pull.height < 0 else { return nil }
        let target: CardSession.Route = if pull.width < -Self.lean {
            .nowhere
        } else if session.offersPhotos, pull.width > Self.lean {
            .destinationAndPhotos
        } else {
            .destination
        }
        return SwipeIntent(route: target, current: route, progress: min(-pull.height / Self.swipeDistance, 1))
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(macOS)
    @State private var trackpad = TrackpadSwipeMonitor()
    private let isShort = false
    #else
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// An iPhone on its side, where the buttons move up beside the close button so the photo
    /// keeps the height they took under the filmstrip.
    private var isShort: Bool { verticalSizeClass == .compact }
    #endif

    var body: some View {
        GeometryReader { geometry in
            // Where the tiles are measured: on iOS the grid is inside a navigation stack, which
            // the window's named space doesn't reach, so they fall back to the screen's.
            #if os(iOS)
            let container = geometry.frame(in: .global)
            #else
            let container = geometry.frame(in: .named(LayoutTracker.space))
            #endif
            let presented = session.fullScreenPresented
            // With Reduce Motion it only fades.
            let source = session.fullScreenClosesInPlace || reduceMotion ? nil : sourceFrame(in: container)
            // A stack sits a little lower, to show the frames under it.
            let target = fittedFrame(in: geometry.size, below: topInset + (stack == nil ? 0 : FullScreenStackEdges.height), aspect: shown.aspectRatio)
            let frame = presented ? target : (source ?? target)

            ZStack(alignment: .bottom) {
                // Pulling down in the burst view goes back to its stack, not the grid, so the grid
                // stays covered and the stack shows through instead.
                Color.black.opacity(presented ? (reduceTransparency ? 1 : Self.backdrop) * (isBurstView ? 1 : 1 - pullProgress) : 0)

                if isBurstView, let parent = session.openStack {
                    let under = fittedFrame(in: geometry.size, below: topInset + FullScreenStackEdges.height, aspect: parent.cover.aspectRatio)
                    FullScreenImage(session: session, item: parent.cover, rounded: false)
                        .frame(width: under.width, height: under.height)
                        .background(alignment: .top) { FullScreenStackEdges() }
                        .position(x: under.midX, y: under.midY)
                        .opacity(min(pullProgress * 3, 1))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                FullScreenShot(session: session, item: item, bucket: bucket, alreadyOnNAS: alreadyOnNAS)
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
                    .allowsHitTesting(false)

                SwipeWash(intent: swipeIntent)
                    .allowsHitTesting(false)

                // Going into a burst comes forward and back out recedes, so the change of level
                // reads as one. The stack keeps the animation outside the shot's identity, which
                // changes too when a burst opens on a frame other than its top one.
                ZStack {
                    FullScreenImage(session: session, item: shown, rounded: !presented)
                        .frame(width: frame.width, height: frame.height)
                        .scaleEffect(isBurstView ? zoom : 1)
                        .offset(isBurstView ? pan : .zero)
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                        .contentShape(Rectangle())
                        .simultaneousGesture(stack != nil ? TapGesture().onEnded { openBurst(byGesture: true) } : nil)
                        .overlay {
                            // Rejected shots keep their true colour so the decision can be judged
                            // fairly; the outline marks them instead.
                            if shownBucket == .rejected {
                                RoundedRectangle(cornerRadius: presented ? 3 : 7)
                                    .stroke(.red, lineWidth: 3)
                                    .padding(presented ? -6 : 0)
                            }
                        }
                        .animation(.easeOut(duration: 0.2), value: shownBucket)
                        .background(alignment: .top) {
                            if stack != nil, presented {
                                FullScreenStackEdges()
                                    .transition(.opacity)
                            }
                        }
                        // With no tile to shrink into, it sinks back slightly as it fades.
                        .scaleEffect((presented || source != nil || reduceMotion ? 1 : 0.94) * (1 - 0.4 * (presented ? pullProgress : 0)) * (1 - 0.06 * (swipeIntent?.progress ?? 0)))
                        .position(x: frame.midX, y: frame.midY)
                        // Dropped in the same update that starts the shrink into the tile, so one
                        // animation carries the photo there from under the finger.
                        .offset(!presented ? .zero : route == nil || pull.height > 0 ? pull : CGSize(width: pull.width * 0.5, height: pull.height * 0.7))
                        .opacity(presented || source != nil ? 1 : 0)
                        .id(item.id)
                        .transition(.identity)
                }
                .keyframeAnimator(initialValue: 1.0, trigger: session.openBurst) { content, progress in
                    let depth = reduceMotion ? 0 : 0.08 * (1 - progress)
                    content
                        .scaleEffect(isBurstView ? 1 - depth : 1 + depth, anchor: UnitPoint(x: frame.midX / geometry.size.width, y: frame.midY / geometry.size.height))
                        .opacity(0.35 + 0.65 * progress)
                } keyframes: { _ in
                    MoveKeyframe(0)
                    SpringKeyframe(1, duration: 0.35, spring: .snappy)
                }

                #if os(iOS)
                if presented, swipeIntent == nil, let hint = touchHint {
                    hint
                        // Below the close button where it would reach it.
                        .padding(.top, topInset + (Device.isPhone ? 64 : 14))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                #endif

                SwipeTargets(intent: swipeIntent, destination: session.destination, offersPhotos: session.offersPhotos)
                    .padding(.top, topInset + 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)

                if let sent {
                    // Where the target it was swiped to showed, so that target seems to confirm.
                    SwipeConfirmation(route: sent.route, destination: session.destination)
                        .padding(.top, topInset + 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                        .id(sent.id)
                }

                VStack(spacing: 6) {
                    Filmstrip(session: session)
                        // `FullScreenShot` steps through the shots instead.
                        .accessibilityHidden(true)
                        .keyframeAnimator(initialValue: 1.0, trigger: session.openBurst) { content, progress in
                            content.opacity(progress)
                        } keyframes: { _ in
                            MoveKeyframe(0)
                            LinearKeyframe(1, duration: 0.3)
                        }
                    if isShort { Color.clear.frame(height: 6) } else { hud }
                }
                .padding(.top, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
                .environment(\.colorScheme, .dark)
                .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)

                if isShort {
                    culledHUD
                        .padding(.top, topInset + 12)
                        .padding(.leading, 74)
                        .padding(.trailing, 14)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .environment(\.colorScheme, .dark)
                        .opacity(presented && swipeIntent == nil ? 1 - min(pullProgress * 4, 1) : 0)
                }

                closeButton
                    .padding(.top, topInset + 12)
                    .padding(.leading, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.colorScheme, .dark)
                    .opacity(presented && swipeIntent == nil ? 1 - min(pullProgress * 4, 1) : 0)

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
                // Closing has already let go of these (see the photo's offset), so the next opening
                // starts afresh.
                guard !presented else { return }
                pull = .zero
                pinch = 1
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
    /// small enough, or springs back. Pinching out on a stack goes into its frames.
    private var pinchToClose: some Gesture {
        MagnifyGesture()
            .onChanged { pinch = min($0.magnification, 1) }
            .onEnded { value in
                if value.magnification > 1.25, stack != nil {
                    openBurst(byGesture: true)
                    pinch = 1
                } else if value.magnification < 0.8 {
                    // The shrink into the tile takes it from where the fingers left it.
                    if isBurstView { withAnimation(CardSession.closing) { pinch = 1 } }
                    session.toggleFullScreen()
                } else {
                    withAnimation(.snappy(duration: 0.3)) { pinch = 1 }
                }
            }
    }
    #endif

    /// Pinching in the burst view zooms, up to 4×, to judge focus; pinching in when it isn't zoomed
    /// goes back out to the stack.
    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { zoom = min(max(zoomBase * $0.magnification, 1), 4) }
            .onEnded { value in
                if zoomBase == 1, value.magnification < 0.8 {
                    #if os(iOS)
                    burstGestures += 1
                    #endif
                    session.closeBurstView()
                    return
                }
                if zoom < 1.1 { toggleZoom(to: 1) }
                zoomBase = zoom
            }
    }

    private func openBurst(byGesture: Bool) {
        #if os(iOS)
        if byGesture { burstGestures += 1 }
        #endif
        session.openBurstView(item.id)
    }

    #if os(iOS)
    /// At the top, until each has been done: how to cull by swiping, and how to go into a burst
    /// and back out, which a pinch or tap does with nothing on screen to say so.
    private var touchHint: AnyView? {
        let swipes = !(knowsSwipes && knowsRejectSwipe) && route != nil
        let burst: String? = burstGestures >= 3 ? nil
            : stack.map { "Tap or pinch out to see its \($0.frames.count) frames" }
            ?? (isBurstView && zoom == 1 ? "Pinch in to go back to the stack" : nil)
        guard swipes || burst != nil else { return nil }
        return AnyView(VStack(spacing: 8) {
            if swipes { SwipeHint(offersPhotos: session.offersPhotos) }
            if let burst { HintCapsule { Label(burst, systemImage: "hand.pinch") } }
        })
    }
    #endif

    /// Double-tapping, or Z, zooms in to 2.5× or back out.
    private func toggleZoom(to scale: CGFloat? = nil) {
        withAnimation(.snappy(duration: 0.25)) {
            zoom = scale ?? (zoom > 1 ? 1 : 2.5)
            if zoom == 1 { pan = .zero }
        }
        zoomBase = zoom
        panBase = pan
    }

    /// A swipe sideways steps to the next or previous shot, and pulling down closes, as in Photos.
    /// Up culls the shot, leaning toward what it does, and moves on once let go far enough, or
    /// springs back.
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
            // Up only follows the finger where it culls; otherwise it resists.
            pull = CGSize(width: x, height: y < 0 && route == nil ? y / 4 : y)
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
            let far = -translation.height > Self.swipeDistance || -predicted.height > Self.flingDistance
            if let intent, far, predicted.height < 0 {
                pull = .zero
                #if os(iOS)
                if intent.route == .destinationAndPhotos || (intent.route == .destination && !session.offersPhotos) { knowsSwipes = true }
                if intent.route == .nowhere { knowsRejectSwipe = true }
                #endif
                confirm(intent.route)
                if intent.route == .nowhere {
                    session.rejectAndMoveOn()
                } else {
                    session.keepAndMoveOn(to: intent.route)
                }
            } else if translation.height > 120 || predicted.height > 400 {
                // Left where the finger let go until the shrink into the tile starts, which can
                // wait for the grid to scroll; letting go back sooner sent it to the middle first.
                if isBurstView { withAnimation(CardSession.closing) { pull = .zero } }
                session.toggleFullScreen()
            } else {
                withAnimation(.snappy(duration: 0.3)) { pull = .zero }
            }
        } else if abs(x) > 50 {
            session.moveFocus(x < 0 ? .right : .left)
        }
    }

    private func confirm(_ route: CardSession.Route) {
        let shot = SentShot(route: route)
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
        insets.bottom = isShort ? Filmstrip.height + 22 : max(insets.bottom, bottomHeight + 8)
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

    @ViewBuilder
    private var closeButton: some View {
        if isBurstView {
            backButton
        } else {
            xButton
        }
    }

    private var xButton: some View {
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

    /// Inside a burst, in place of the close button: back out to the stack, saying where in the
    /// burst and how many frames are kept.
    private var backButton: some View {
        let frames = session.burstViewFrames
        let index = (frames.firstIndex { $0.id == item.id } ?? 0) + 1
        let kept = frames.filter { session.bucket(of: $0) == .selected }.count
        return Button { session.closeBurstView() } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                Text("Burst · \(index) of \(frames.count)")
                    .monospacedDigit()
                Text(kept == frames.count ? "all kept" : "\(kept) kept")
                    .foregroundStyle(.white.opacity(0.6))
                    .monospacedDigit()
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(.white.opacity(0.16), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Back to the stack (Esc)")
        .accessibilityLabel("Back to the stack, burst, \(index) of \(frames.count), \(kept) kept")
        #if os(iOS)
        .keyboardShortcut(.cancelAction)
        #endif
    }

    private var hud: some View {
        VStack(spacing: 4) {
            culledHUD
            ShortcutLegend(items: shortcuts)
        }
        .padding(.bottom, 6)
    }

    /// What `ShortcutLegend` lists for the shot on screen.
    private var shortcuts: [(key: String, label: String)] {
        guard route != nil else { return [("← →", "step"), ("Esc", "close")] }
        var keys: [(key: String, label: String)] = [("X", "reject"), ("⇧X", "reject and next")]
        if session.offersPhotos { keys.append(("P", "Photos")) }
        if stack != nil {
            keys.append(("↩", "frames"))
        } else if burst != nil {
            keys.append(("B", "keep only this"))
        }
        if item.kind == .video { keys.append(("K", "play")) }
        keys.append(("← →", "step"))
        keys.append(("Esc", isBurstView ? "back to the stack" : "close"))
        return keys
    }

    private var culledHUD: some View {
        // Across one line where it fits, otherwise the shot's name above the buttons. An upright
        // iPhone always stacks them, so stepping to a shot with more buttons, like a burst's,
        // doesn't move them.
        ViewThatFits(in: .horizontal) {
            if !Device.isPhone || isShort {
                HStack(spacing: 14) {
                    controls
                    Spacer(minLength: 0)
                    about(alignment: .trailing)
                }
            }
            VStack(spacing: 8) {
                about(alignment: .center)
                HStack(spacing: 14) { controls }
            }
        }
        .font(.callout)
        .lineLimit(1)
        // One line over the photo, which larger text would cover.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var controls: some View {
        if let route {
            CullControls(rejects: route != .nowhere, isForPhotos: session.offersPhotos ? route == .destinationAndPhotos : nil,
                         burst: stack.map { .open(frames: $0.frames.count) } ?? (burst != nil ? .keepOnly(count: 1) : nil),
                         reject: { session.toggleRejected([item.id]) },
                         photos: { session.togglePhotos([item.id]) },
                         burstAction: {
                             if stack != nil { session.openBurstView(item.id) } else { session.keepOnlyThis() }
                         })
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
                    .help("Upload to \(session.library.destination.phrase) (X)")
            }
        }
    }

    /// The shot's name and when it was taken.
    private func about(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 10) {
                if let stack {
                    Label("Burst of \(stack.frames.count)", systemImage: "square.stack")
                        .monospacedDigit()
                } else if let burst, !isBurstView {
                    Label("\(burst.position) of \(burst.count)", systemImage: "square.stack")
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
        .clipShape(RoundedRectangle(cornerRadius: rounded && !Device.isPhone ? 7 : 0))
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

    #if os(iOS)
    static let height: CGFloat = 72
    #else
    static let height: CGFloat = 62
    #endif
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
                        let route = inBurstView ? session.route(of: shot) : session.tileRoute(of: shot)
                        FilmstripThumb(item: stack?.cover ?? shot,
                                       rejected: stack.map { $0.kept == 0 } ?? (session.bucket(of: shot) == .rejected),
                                       frames: stack?.frames.count,
                                       isForPhotos: session.offersPhotos && route == .destinationAndPhotos)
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
            // A new strip for each level, scrolled to the shot from the start: the shot's place can
            // be the same in both lists, so nothing above would see it change.
            .id(session.openBurst)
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
    /// A stack's frame count.
    var frames: Int?
    var isForPhotos = false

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
                if isForPhotos {
                    // As on a tile's Photos button when on.
                    PhotosGlyph(isOn: true, size: 11)
                        .frame(width: 20, height: 20)
                        .background(.white, in: Circle())
                        .shadow(color: .black.opacity(0.3), radius: 1.5)
                        .padding(3)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let frames {
                    Label("\(frames)", systemImage: "square.stack.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(3)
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

/// What letting go of a swipe up or down would do, and how far it has gone toward doing it.
private struct SwipeIntent: Equatable {
    let route: CardSession.Route
    /// Where the shot goes now, which letting go there leaves as it is and moves on.
    let current: CardSession.Route
    /// 1 once letting go does it.
    let progress: CGFloat

    var isReady: Bool { progress >= 1 }
    /// What's lit: where the shot goes now, until far enough that leaning picks what letting go does.
    var shown: CardSession.Route { isReady ? route : current }
}

/// Tints the screen from the top while a swipe up is under way, in the colour of what it would do.
/// The edges of the frames under a stack's top one, peeking out above it as in the grid, so
/// the photo reads as a pile to go into.
private struct FullScreenStackEdges: View {
    private static let edge: CGFloat = 7
    static let height = edge * 2 + 4

    var body: some View {
        ZStack(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5)
                .fill(.white.opacity(0.3))
                .padding(.horizontal, 32)
                .offset(y: -Self.edge * 2)
            UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5)
                .fill(.white.opacity(0.5))
                .padding(.horizontal, 16)
                .offset(y: -Self.edge)
        }
        .frame(height: 24)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SwipeWash: View {
    let intent: SwipeIntent?

    var body: some View {
        let progress = intent?.progress ?? 0
        // Reaches halfway down as the swipe completes.
        let reach = 0.15 + 0.35 * progress
        LinearGradient(colors: [(intent?.shown == .nowhere ? Color.tomato : Color.lake).opacity(0.55), .clear],
                       startPoint: .top, endPoint: UnitPoint(x: 0.5, y: reach))
            .opacity(intent == nil ? 0 : 0.4 + 0.6 * progress)
            .animation(.easeOut(duration: 0.12), value: intent)
            .accessibilityHidden(true)
    }
}

/// Where a swipe would send the shot, over the photo while it's under way: up, the destination
/// alone or with Photos, the one leant toward lit; down, Reject.
private struct SentShot: Equatable {
    let id = UUID()
    let route: CardSession.Route
}

/// Where a swiped shot went, shown for a moment as the next one comes in.
private struct SwipeConfirmation: View {
    let route: CardSession.Route
    let destination: Destination

    var body: some View {
        let isReject = route == .nowhere
        Label {
            Text(title)
        } icon: {
            Image(systemName: isReject ? "xmark" : "checkmark")
        }
        .font(.title3.weight(.bold))
        .foregroundStyle(isReject ? Color.white : Color.rejectShade)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(isReject ? AnyShapeStyle(Color.tomato) : AnyShapeStyle(.white), in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .accessibilityHidden(true)
    }

    private var title: String {
        switch route {
        case .nowhere: "Rejected"
        case .destination: destination.displayName
        case .destinationAndPhotos: "\(destination.displayName) + Photos"
        }
    }
}

/// How to cull by swiping, until leaning each way has been done.
private struct SwipeHint: View {
    let offersPhotos: Bool

    var body: some View {
        HintCapsule {
            HStack(spacing: 14) {
                Label("Keep", systemImage: "arrow.up")
                Label("Reject", systemImage: "arrow.up.left")
                if offersPhotos { Label("Photos", systemImage: "arrow.up.right") }
                Label("Close", systemImage: "arrow.down")
            }
            .labelStyle(SwipeHintLabel())
            .fixedSize()
        }
    }
}

private struct SwipeHintLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small).opacity(0.75)
            configuration.title
        }
    }
}

private struct HintCapsule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.subheadline.weight(.medium))
            // Over the photo, which larger text would cover.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            // A capsule on one line, with the same corners when the hint takes several.
            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 19))
            .accessibilityHidden(true)
    }
}

private struct SwipeTargets: View {
    let intent: SwipeIntent?
    let destination: Destination
    let offersPhotos: Bool

    var body: some View {
        ZStack {
            if let intent {
                HStack(spacing: Device.isPhone ? 8 : 12) {
                    target("Reject", detail: "Don't import", symbol: "xmark", route: .nowhere, intent: intent)
                    target(Device.isPhone ? "Keep" : destination.displayName, detail: "Keep", symbol: destination.symbol,
                           route: .destination, intent: intent)
                    if offersPhotos {
                        target(Device.isPhone ? "+ Photos" : "\(destination.displayName) + Photos", detail: "Keep and add to Photos",
                               symbol: "photo.on.rectangle", route: .destinationAndPhotos, intent: intent)
                    }
                }
                .padding(.horizontal, Device.isPhone ? 12 : 0)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.2), value: intent)
        .sensoryFeedback(.selection, trigger: intent?.isReady == true ? intent?.route : nil) { _, route in route != nil }
        .accessibilityHidden(true)
    }

    /// In the same place for every shot, so where to lean is learnt once. Until the swipe is far
    /// enough to do anything, the one the shot already has is outlined; then the one leant toward
    /// fills, and is what letting go does.
    private func target(_ title: String, detail: String, symbol: String, route: CardSession.Route, intent: SwipeIntent) -> some View {
        let isOn = intent.isReady && intent.route == route
        let isCurrent = !intent.isReady && intent.current == route
        let shape = RoundedRectangle(cornerRadius: Device.isPhone ? 18 : 30)
        return Group {
            if Device.isPhone {
                // Three across a phone's width, so a title alone, under its symbol.
                VStack(spacing: 3) {
                    Image(systemName: symbol).font(.title3)
                    Text(title).font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.headline)
                        Text(intent.current == route ? "As it is · next" : detail).font(.caption).opacity(0.75)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .foregroundStyle(isOn && route != .nowhere ? Color.rejectShade : .white)
        .background {
            if isOn {
                shape.fill(route == .nowhere ? Color.tomato : .white)
            } else {
                shape.fill(.black.opacity(isCurrent ? 0.5 : 0.35))
                    .overlay(shape.strokeBorder(.white.opacity(isCurrent ? 0.9 : 0.35), lineWidth: isCurrent ? 2 : 1.5))
            }
        }
        .scaleEffect(isOn ? 1.08 : isCurrent ? 1 : 0.96)
        .shadow(color: .black.opacity(isOn ? 0.3 : 0), radius: 8, y: 3)
    }
}
