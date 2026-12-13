// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The close button, or a burst's back button, and the auto-advance switch. Its own view for the same
/// reason as `FullScreenHUD`.
struct FullScreenTopBar: View, @MainActor Equatable {
    let session: CardSession
    let item: MediaItem
    let isBurstView: Bool
    let isShort: Bool
    let showsAutoAdvance: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.item == rhs.item && lhs.isBurstView == rhs.isBurstView
            && lhs.isShort == rhs.isShort && lhs.showsAutoAdvance == rhs.showsAutoAdvance
    }

    var body: some View {
        HStack(alignment: .top) {
            closeButton
            Spacer(minLength: 12)
            if showsAutoAdvance { autoAdvanceToggle }
        }
    }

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

    /// Whether deciding moves on to the next shot: on to cull quickly, off to look at each in turn.
    private var autoAdvanceToggle: some View {
        let on = session.autoAdvances
        // Beside the HUD on an iPhone on its side, or a burst's back button upright: its symbol alone.
        let iconOnly = isShort || (Device.isPhone && isBurstView)
        return Button { session.setAutoAdvances(!on) } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "forward.end.fill" : "forward.end")
                if !iconOnly { Text("Auto-Advance") }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(on ? Color.rejectShade : .white)
            .padding(.horizontal, iconOnly ? 0 : 14)
            .frame(minWidth: 36, minHeight: 36)
            .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.16)), in: Capsule())
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .help(on ? "Auto-advance is on: deciding moves on to the next shot" : "Auto-advance is off: deciding stays on the shot")
        .accessibilityLabel("Auto-advance")
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityHint("Whether deciding moves on to the next shot")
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
}

/// The shot's name and verdicts, with the keys under them unless they sit beside the close button on
/// an iPhone on its side. Its own view, so pulling or pinching the photo, which redraws full screen
/// every frame, leaves it be.
struct FullScreenHUD: View, @MainActor Equatable {
    let session: CardSession
    let item: MediaItem
    let bucket: Bucket
    let alreadyOnNAS: [CardFile]
    let isBurstView: Bool
    let isShort: Bool
    let showsKeys: Bool
    let decisions: Int
    /// Makes a decision, so full screen can show where the shot went.
    let decide: (() -> Void) -> Void

    /// Without `decide`, which SwiftUI can't compare.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.item == rhs.item && lhs.bucket == rhs.bucket && lhs.alreadyOnNAS == rhs.alreadyOnNAS
            && lhs.isBurstView == rhs.isBurstView && lhs.isShort == rhs.isShort && lhs.showsKeys == rhs.showsKeys
            && lhs.decisions == rhs.decisions
    }

    private var stack: CardSession.Stack? { isBurstView ? nil : session.stack(of: item.id) }
    private var shown: MediaItem { stack?.cover ?? item }
    private var route: CardSession.Route? { isBurstView ? session.route(of: item) : session.tileRoute(of: item) }
    private var burst: BurstIndex.Place? { session.burst(of: item.id) }

    /// A past import's reject that's still in the Rejected bin.
    private var canRecover: Bool { bucket == .rejected && session.past?.bin != nil }

    var body: some View {
        if showsKeys {
            VStack(spacing: 4) {
                culledHUD
                ShortcutLegend(items: shortcuts)
            }
            .padding(.bottom, 6)
        } else {
            culledHUD
        }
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

    /// The verdicts stay put from shot to shot, so the thumb learns them: along the bottom of an
    /// upright iPhone, sharing its width; elsewhere in the bottom right corner, with a burst's
    /// action to their left and the shot's name across from them.
    private var culledHUD: some View {
        ViewThatFits(in: .horizontal) {
            if !Device.isPhone || isShort {
                HStack(spacing: 14) {
                    about(alignment: .leading)
                    Spacer(minLength: 0)
                    burstControl
                    verdicts(fills: false)
                }
            }
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    about(alignment: .leading)
                    Spacer(minLength: 0)
                    burstControl
                }
                // As tall with a burst's button as without, so the photo above doesn't move.
                .frame(minHeight: 44)
                verdicts(fills: true)
            }
        }
        .font(.callout)
        .lineLimit(1)
        // One line over the photo, which larger text would cover.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: decisions)
        #endif
    }

    @ViewBuilder private var burstControl: some View {
        if route != nil, let action = stack.map({ CullControls.BurstAction.open(frames: $0.frames.count, kept: $0.kept) }) ?? (burst != nil ? .keepOnly(count: 1) : nil) {
            BurstButton(action: action) {
                if stack != nil { session.openBurstView(item.id) } else { session.keepOnlyThis() }
            }
            .font(.callout.weight(.semibold))
        }
    }

    /// The decision buttons, or for a shot that can't be decided here, what became of it.
    @ViewBuilder private func verdicts(fills: Bool) -> some View {
        if let route {
            DecisionButtons(route: route, offersPhotos: session.offersPhotos, fills: fills,
                            reject: { decide { session.rejectInFullScreen() } },
                            keep: { decide { session.keepInFullScreen() } },
                            photos: { decide { session.togglePhotos() } })
        } else {
            PastVerdict(outcome: outcome, upload: canRecover ? (
                title: "Upload to \(session.library.destination.displayName)",
                help: "Upload to \(session.library.destination.phrase) (X)",
                action: { session.toggleRejected() }
            ) : nil, fills: fills)
        }
    }

    /// The shot's name and when it was taken.
    private func about(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 10) {
                // On an iPhone, the stack's Frames button beside it says so.
                if let stack {
                    if !Device.isPhone {
                        Label("Burst of \(stack.frames.count)", systemImage: "square.stack")
                            .monospacedDigit()
                    }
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

    private var outcome: PastVerdict.Outcome {
        switch bucket {
        case .selected: return .imported
        case .rejected: return .rejected
        case .onNAS:
            let place = session.destination.locatedShort
            return .viewOnly(where: place.prefix(1).uppercased() + place.dropFirst())
        }
    }
}
