// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Full screen over the window, while a shot is open in it. Its own view, so opening and closing
/// redraw this alone rather than the window and every tile in its grid, which, done as the photo
/// landed in its tile, stalled the end of its shrink.
struct FullScreenHost: View {
    let session: CardSession
    var topInset: CGFloat = 0

    var body: some View {
        if let item = session.item(session.fullScreenID) {
            FullScreenView(session: session, item: item, bucket: session.bucket(of: item), alreadyOnNAS: session.filesOnNAS(item), topInset: topInset)
                // A shot opened while another was closing gets a view of its own, so the other
                // can fade where it is.
                .id(session.fullScreenPresentation)
                // Landed on its tile, the photo fades off it, so the tile's buttons and badges
                // come through gradually rather than all at once.
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
        }
    }
}

/// Calls `action` with the shot full screen opens on, or nil as it closes. Its own view for the
/// same reason as `FullScreenHost`: watching the value where it's needed redrew all of that view.
struct FullScreenChange: View {
    let session: CardSession
    let action: (MediaItem.ID?) -> Void

    var body: some View {
        Color.clear
            .onChange(of: session.fullScreenID) { _, id in action(id) }
            .accessibilityHidden(true)
    }
}

struct FullScreenView: View {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]
    /// Which time full screen was opened from the grid that this view is for.
    let presentation: Int
    /// The status bar's height, when full screen extends under it.
    var topInset: CGFloat = 0

    /// Room at the top for the close button, and at the bottom for the filmstrip, the buttons
    /// under it and the line of keys under those.
    /// The top clears the buttons there, up to 44 points under a 12-point margin, by more than a
    /// reject's outline reaches past the photo.
    #if os(iOS)
    private static let insets = EdgeInsets(top: 62, leading: 12, bottom: Filmstrip.height + 104, trailing: 12)
    #else
    private static let insets = EdgeInsets(top: 54, leading: 12, bottom: Filmstrip.height + 92, trailing: 12)
    #endif
    /// The iPad's toolbar sits right behind the close button, so it's hidden entirely there.
    #if os(iOS)
    private static let backdrop = 1.0
    #else
    private static let backdrop = 0.97
    #endif
    #if os(iOS)
    static let burstGesturesKey = "burstGestureUses"
    /// How often a tap or pinch has gone into a burst or back out, until which a hint says they can.
    @AppStorage(burstGesturesKey) private var burstGestures = 0
    #endif

    /// How tall the filmstrip and the buttons under it are, which grow with larger text and
    /// stack on an iPhone, so the photo is fitted above them. Kept from the last time, as they
    /// come in only once the photo has grown, to the place fitted above them.
    @State private var bottomHeight: CGFloat
    /// Whether the controls are in yet: only once the photo has landed, as making them the first
    /// time takes long enough to hold up its growing.
    @State private var showsControls = false
    /// How far the photo has been pulled, following the finger.
    @State private var pull: CGSize = .zero
    /// The direction the swipe under way started in, which decides what it does.
    @State private var swipeAxis: Axis?
    /// How far a pinch has shrunk the photo toward closing.
    @State private var pinch: CGFloat = 1
    /// Where the last shot decided went, shown for a moment over the next one auto-advance brings.
    @State private var sent: SentShot?
    @State private var decisions = 0
    /// How far the photo is zoomed in, and where it's panned to. In the burst view, kept from frame
    /// to frame so focus can be compared at the same spot.
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    /// The photo's size fitted on screen, which panning keeps it covering.
    @State private var fittedSize: CGSize = .zero
    /// Pulling down closes, as in Photos.
    private var pullProgress: CGFloat {
        let closing = min(max(pull.height / 500, 0), 1)
        return max(closing, min(max((1 - pinch) / 0.5, 0), 1))
    }
    private var isBurstView: Bool { session.openBurst != nil }
    /// A stack pinches out into its frames instead, and a clip has its own controls to touch.
    private var isZoomable: Bool {
        #if os(iOS)
        isBurstView || (stack == nil && item.kind == .photo)
        #else
        isBurstView
        #endif
    }
    /// The stacked burst on screen, outside the burst view, which stands for all its frames.
    private var stack: CardSession.Stack? { isBurstView ? nil : session.stack(of: item.id) }
    /// What's on screen: a stack's frame on top.
    private var shown: MediaItem { stack?.cover ?? item }
    private var shownBucket: Bucket { stack.map { $0.kept == 0 ? .rejected : .selected } ?? bucket }
    /// In the burst view, the frame's own, though the first frame is also its stack's tile.
    private var route: CardSession.Route? { isBurstView ? session.route(of: item) : session.tileRoute(of: item) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    init(session: CardSession, item: MediaItem, bucket: Bucket, alreadyOnNAS: [CardFile], topInset: CGFloat = 0) {
        self.session = session
        self.item = item
        self.bucket = bucket
        self.alreadyOnNAS = alreadyOnNAS
        presentation = session.fullScreenPresentation
        self.topInset = topInset
        _bottomHeight = State(initialValue: session.layout.fullScreenControls)
        _showsControls = State(initialValue: session.fullScreenPhase == .open)
    }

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
            let phase = session.fullScreenPhase
            let presented = session.fullScreenPresented
            // A stack's tile includes the edges of the frames under its photo.
            let tile = session.fullScreenTile.map { stack == nil ? $0 : $0.inset(by: EdgeInsets(top: TileView.stackInset, leading: 0, bottom: 0, trailing: 0)) }
            // With Reduce Motion it only fades.
            let source = session.fullScreenClosesInPlace || reduceMotion ? nil : tile?.offsetBy(dx: -container.minX, dy: -container.minY)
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

                // Going into a burst comes forward and back out recedes, so the change of level
                // reads as one. The stack keeps the animation outside the shot's identity, which
                // changes too when a burst opens on a frame other than its top one.
                ZStack {
                    photo(presented: presented)
                        .frame(width: frame.width, height: frame.height)
                        // With no tile to shrink into, it sinks back slightly as it fades.
                        .scaleEffect((presented || source != nil || reduceMotion ? 1 : 0.94) * (1 - 0.4 * (presented ? pullProgress : 0)))
                        .position(x: frame.midX, y: frame.midY)
                        // Dropped in the same update that starts the shrink into the tile, so one
                        // animation carries the photo there from under the finger.
                        .offset(presented ? pull : .zero)
                        .opacity(presented || source != nil ? 1 : 0)
                        .onAppear {
                            // Next time round, once the photo is on screen over its tile.
                            Task { session.fullScreenPlaced(presentation) }
                        }
                }
                .keyframeAnimator(initialValue: 1.0, trigger: session.openBurst) { [reduceMotion, isBurstView, anchor = UnitPoint(x: frame.midX / geometry.size.width, y: frame.midY / geometry.size.height)] content, progress in
                    let depth = reduceMotion ? 0 : 0.08 * (1 - progress)
                    content
                        .scaleEffect(isBurstView ? 1 - depth : 1 + depth, anchor: anchor)
                        .opacity(0.35 + 0.65 * progress)
                } keyframes: { _ in
                    MoveKeyframe(0)
                    SpringKeyframe(1, duration: 0.35, spring: .snappy)
                }

                #if os(iOS)
                if presented, let touchHint {
                    HintCapsule { Label(touchHint, systemImage: "hand.pinch") }
                        // Below the close button where it would reach it.
                        .padding(.top, topInset + (Device.isPhone ? 64 : 14))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                #endif

                if let sent {
                    DecisionConfirmation(route: sent.route, destination: session.destination)
                        .padding(.top, topInset + 60)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                        .id(sent.id)
                }

                if showsControls {
                    controls(presented: presented)
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { session.closeFullScreen() }
            #if os(iOS)
            .contentShape(Rectangle())
            .gesture(swipe)
            .simultaneousGesture(isZoomable ? nil : pinchToClose)
            .simultaneousGesture(isZoomable ? zoomGesture : nil)
            .simultaneousGesture(isZoomable ? TapGesture(count: 2).onEnded { toggleZoom() } : nil)
            .gesture(TrackpadSwipe(moved: swipeMoved, ended: swipeEnded))
            #else
            .simultaneousGesture(isBurstView ? zoomGesture : nil)
            .background { TrackpadSwipeArea(monitor: trackpad).allowsHitTesting(false).accessibilityHidden(true) }
            .onAppear {
                trackpad.start(leavesAlone: { session.layout.filmstrip.contains($0) }, moved: swipeMoved, ended: swipeEnded)
            }
            .onDisappear { trackpad.stop() }
            #endif
            // On its way back, touches go to the grid under it: a tap on another shot opens that one.
            .allowsHitTesting(phase != .closing)
            .onChange(of: session.burstZoomToggles) { toggleZoom() }
            .onChange(of: target.size, initial: true) { _, size in fittedSize = size }
            .onChange(of: isBurstView) { resetZoom() }
            .onChange(of: item.id) {
                if !isBurstView { resetZoom() }
            }
            .onChange(of: presented) { _, presented in
                // Closing has already let go of these (see the photo's offset), so the next opening
                // starts afresh.
                guard !presented else { return }
                pull = .zero
                pinch = 1
                swipeAxis = nil
            }
            .onChange(of: session.fullScreenPhase == .open) { _, isOpen in
                guard isOpen, !showsControls else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { showsControls = true }
            }
        }
    }

    /// The photo itself, with the outline that marks a reject. Made afresh for each shot, so
    /// stepping swaps it at once rather than morphing one into the next.
    ///
    /// Cropped to its frame from the centre, as its tile is, so on its way to or from a tile of
    /// another shape, such as the iPhone's squares, it becomes the tile's crop. The frames take the
    /// room they're given (`minWidth: 0`) rather than the filled image's size, which crops nothing.
    private func photo(presented: Bool) -> some View {
        FullScreenImage(session: session, item: shown, rounded: !presented)
            .environment(\.clipControlsOpacity, 1 - min(pullProgress * 4, 1))
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(stack != nil ? TapGesture().onEnded { openBurst(byGesture: true) } : nil)
            .overlay {
                // Rejected shots keep their true colour so the decision can be judged
                // fairly; the outline marks them instead.
                if shownBucket == .rejected {
                    // Drawn smaller by as much as the zoom enlarges it, so it stays 3 points.
                    RoundedRectangle(cornerRadius: (presented ? 3 : 7) / zoomScale(presented))
                        .strokeBorder(Color.tomato, lineWidth: 3 / zoomScale(presented))
                        .padding(presented ? -3 / zoomScale(presented) : 0)
                        // Full screen's dark tomato, as on its Reject button.
                        .environment(\.colorScheme, .dark)
                        .opacity(presented ? 1 : 0)
                    // Fades in on the way back so the tile it lands on looks the same.
                    if !isBurstView {
                        RejectMark(showsGlyph: route == nil || session.isPicking)
                            .clipShape(RoundedRectangle(cornerRadius: Device.isPhone ? 0 : 7))
                            .opacity(presented ? 0 : 1)
                    }
                }
            }
            // Zoomed past its frame, under the controls, rather than cropped to it. Let go of as it
            // closes, so it lands on its tile as the tile shows it.
            .scaleEffect(zoomScale(presented))
            .offset(isZoomable && presented ? pan : .zero)
            // Fades off the tile as one picture: faded layer by layer, the shade over a reject
            // thinned out faster than the photo under it, and the tile lightened through it.
            .compositingGroup()
            .animation(.easeOut(duration: 0.2), value: shownBucket)
            .background(alignment: .top) {
                if stack != nil, presented {
                    FullScreenStackEdges()
                        .transition(.opacity)
                }
            }
            .id(item.id)
            .transition(.identity)
    }

    private func zoomScale(_ presented: Bool) -> CGFloat { isZoomable && presented ? zoom : 1 }

    /// As far as the zoomed photo can go with its edges still outside its fitted frame.
    private func clampedPan(_ offset: CGSize) -> CGSize {
        let x = fittedSize.width * (zoom - 1) / 2, y = fittedSize.height * (zoom - 1) / 2
        return CGSize(width: min(max(offset.width, -x), x), height: min(max(offset.height, -y), y))
    }

    /// The filmstrip, the buttons and the close button.
    @ViewBuilder
    private func controls(presented: Bool) -> some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 6) {
                Filmstrip(session: session, current: item.id)
                    // `FullScreenShot` steps through the shots instead.
                    .accessibilityHidden(true)
                    .keyframeAnimator(initialValue: 1.0, trigger: session.openBurst) { content, progress in
                        content.opacity(progress)
                    } keyframes: { _ in
                        MoveKeyframe(0)
                        LinearKeyframe(1, duration: 0.3)
                    }
                if isShort { Color.clear.frame(height: 6) } else { hud(showsKeys: true) }
            }
            .padding(.top, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                session.layout.fullScreenControls = height
                // The first time, the photo was fitted before they were measured, and makes room.
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { bottomHeight = height }
            }
            .environment(\.colorScheme, .dark)
            .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)

            if isShort {
                hud(showsKeys: false)
                    .padding(.top, topInset + 12)
                    .padding(.leading, 74)
                    .padding(.trailing, 14 + 36 + 10)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .environment(\.colorScheme, .dark)
                    .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)
            }

            FullScreenTopBar(session: session, item: item, isBurstView: isBurstView, isShort: isShort, showsAutoAdvance: route != nil)
                .equatable()
                .padding(.top, topInset + 12)
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity, alignment: .top)
                .environment(\.colorScheme, .dark)
                .opacity(presented ? 1 - min(pullProgress * 4, 1) : 0)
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
            .onChanged { value in
                guard isOpen else { return }
                pinch = min(value.magnification, 1)
            }
            .onEnded { value in
                if !isOpen {
                    pinch = 1
                } else if value.magnification > 1.25, stack != nil {
                    openBurst(byGesture: true)
                    pinch = 1
                } else if value.magnification < 0.8 {
                    // The shrink into the tile takes it from where the fingers left it.
                    if isBurstView { withAnimation(CardSession.closing) { pinch = 1 } }
                    session.closeFullScreen()
                } else {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { pinch = 1 }
                }
            }
    }
    #endif

    /// Pinching out zooms, up to 4×, to judge focus. Pinching in when it isn't zoomed goes back out
    /// to the stack from the burst view, and otherwise closes, as `pinchToClose` does.
    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard isOpen else { return }
                #if os(iOS)
                if !isBurstView, zoomBase == 1, value.magnification < 1 {
                    pinch = value.magnification
                    zoom = 1
                    return
                }
                pinch = 1
                #endif
                zoom = min(max(zoomBase * value.magnification, 1), 4)
                pan = clampedPan(panBase)
            }
            .onEnded { value in
                guard isOpen else { return }
                if zoomBase == 1, value.magnification < 0.8 {
                    #if os(iOS)
                    if !isBurstView {
                        session.closeFullScreen()
                        return
                    }
                    burstGestures += 1
                    #endif
                    session.closeBurstView()
                    return
                }
                #if os(iOS)
                if pinch < 1 { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { pinch = 1 } }
                #endif
                if zoom < 1.1 { toggleZoom(to: 1) }
                zoomBase = zoom
                panBase = pan
            }
    }

    private func resetZoom() {
        zoom = 1
        zoomBase = 1
        pan = .zero
        panBase = .zero
    }

    private func openBurst(byGesture: Bool) {
        guard isOpen else { return }
        #if os(iOS)
        if byGesture { burstGestures += 1 }
        #endif
        session.openBurstView(item.id)
    }

    #if os(iOS)
    /// At the top, until it's been done a few times: how to go into a burst and back out, which a
    /// pinch or tap does with nothing on screen to say so.
    private var touchHint: String? {
        guard burstGestures < 3 else { return nil }
        return stack.map { "Tap or pinch out to see its \($0.frames.count) frames" }
            ?? (isBurstView && zoom == 1 ? "Pinch in to go back to the stack" : nil)
    }
    #endif

    /// Double-tapping, or Z, zooms in to 2.5× or back out.
    private func toggleZoom(to scale: CGFloat? = nil) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            zoom = scale ?? (zoom > 1 ? 1 : 2.5)
            if zoom == 1 { pan = .zero }
        }
        zoomBase = zoom
        panBase = pan
    }

    /// Gestures act on the photo only once it has landed, so one that starts while it moves
    /// leaves nothing behind.
    private var isOpen: Bool { session.fullScreenPhase == .open }

    /// A swipe sideways steps to the next or previous shot, and pulling down closes, as in Photos.
    private func swipeMoved(_ translation: CGSize) {
        guard isOpen else { return }
        let x = translation.width, y = translation.height
        if zoom > 1 {
            pan = clampedPan(CGSize(width: panBase.width + x, height: panBase.height + y))
            return
        }
        if swipeAxis == nil {
            swipeAxis = abs(y) > abs(x) ? .vertical : .horizontal
        }
        if swipeAxis == .vertical {
            // Up does nothing, so it resists.
            pull = CGSize(width: x, height: y < 0 ? y / 4 : y)
        }
    }

    private func swipeEnded(_ translation: CGSize, predicted: CGSize) {
        let axis = swipeAxis
        swipeAxis = nil
        guard isOpen else {
            pull = .zero
            // A swipe sideways while the photo grows still steps, once it has landed.
            if session.fullScreenPhase == .opening, abs(translation.width) > max(50, abs(translation.height)) {
                session.stepFullScreen(translation.width < 0 ? 1 : -1, animated: true)
            }
            return
        }
        if zoom > 1 {
            panBase = pan
            return
        }
        let x = translation.width
        if axis == .vertical {
            if translation.height > 120 || predicted.height > 400 {
                // Left where the finger let go, for the shrink into the tile to start from there.
                if isBurstView { withAnimation(CardSession.closing) { pull = .zero } }
                session.closeFullScreen()
            } else {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { pull = .zero }
            }
        } else if abs(x) > 50 {
            session.stepFullScreen(x < 0 ? 1 : -1, animated: true)
        }
    }

    /// What full screen's buttons do: the session decides, and if that moved on, the shot's verdict
    /// shows for a moment over the next one, so it can be seen to land.
    private func decide(by decision: () -> Void) {
        let shot = item
        let inBurst = isBurstView
        decision()
        decisions += 1
        guard session.fullScreenID != shot.id,
              let route = inBurst ? session.route(of: shot) : session.tileRoute(of: shot)
        else { return }
        confirm(route)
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

    /// Fitted under the status bar, which full screen leaves showing.
    private func fittedFrame(in size: CGSize, below top: CGFloat, aspect: Double) -> CGRect {
        var insets = Self.insets
        // On its side, the HUD's own padding puts its buttons 10 points lower.
        insets.top += top + (isShort ? 10 : 0)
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

    private func hud(showsKeys: Bool) -> some View {
        FullScreenHUD(session: session, item: item, bucket: bucket, alreadyOnNAS: alreadyOnNAS, isBurstView: isBurstView,
                      isShort: isShort, showsKeys: showsKeys, decisions: decisions, decide: decide(by:))
            .equatable()
    }
}

private extension CGRect {
    func inset(by insets: EdgeInsets) -> CGRect {
        CGRect(x: minX + insets.leading, y: minY + insets.top,
               width: width - insets.leading - insets.trailing, height: height - insets.top - insets.bottom)
    }
}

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

private struct SentShot: Equatable {
    let id = UUID()
    let route: CardSession.Route
}

/// Where a decided shot went, shown for a moment as auto-advance brings in the next one.
private struct DecisionConfirmation: View {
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

