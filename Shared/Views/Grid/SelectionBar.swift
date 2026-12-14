// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Floats over the grid while several shots are picked out: on the iPad in Select mode, on the
/// Mac once more than one is highlighted. Its buttons are full screen's, acting on every one of
/// them. On the iPad that ends Select mode, and the bar briefly becomes a note of what changed,
/// with Undo, as the shots changed may be off screen. On iOS it's the grid's bottom safe-area bar,
/// so the last row can scroll clear of it.
struct SelectionOverlay: View {
    let session: CardSession

    /// What the last button did, while it's shown.
    @State private var applied: Applied?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Up from the bottom edge; with Reduce Motion it only fades.
    private var slide: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    private struct Applied: Equatable {
        let id = UUID()
        let message: String
    }

    var body: some View {
        ZStack {
            if let applied {
                AppliedNote(message: applied.message) {
                    session.undo()
                    self.applied = nil
                }
                .padding(.bottom, 16)
                .padding(.horizontal, 16)
                .transition(slide)
                .task(id: applied.id) {
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    if self.applied == applied { withAnimation(.snappy) { self.applied = nil } }
                }
            } else if isShown {
                SelectionBar(session: session, picked: picked, done: done)
                    .padding(.bottom, 16)
                    .padding(.horizontal, 16)
                    .transition(slide)
            }
        }
        .animation(.snappy(duration: 0.25), value: isShown)
        .animation(.snappy(duration: 0.25), value: applied)
        .environment(\.colorScheme, .dark)
        #if os(macOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        #endif
    }

    private var picked: [MediaItem] {
        session.displayOrder.filter { session.highlighted.contains($0.id) }
    }

    private var isShown: Bool {
        guard session.past == nil, !session.showsFullScreen, session.tab != .onNAS else { return false }
        #if os(iOS)
        return session.isPicking && !session.highlighted.isEmpty
        #else
        return session.highlighted.count > 1
        #endif
    }

    /// On the iPad, ends Select mode once its shots are sent somewhere, saying what changed, as the
    /// shots may be off screen.
    private func done(_ message: String) {
        #if os(iOS)
        session.isPicking = false
        session.clearHighlight()
        withAnimation(.snappy) { applied = Applied(message: message) }
        #endif
    }
}

private struct SelectionBar: View {
    let session: CardSession
    let picked: [MediaItem]
    let done: (String) -> Void

    var body: some View {
        let cullable = picked.filter { session.route(of: $0) != nil }
        let ids = cullable.map(\.id)
        // A stack stands for a whole burst, so it has no one frame to keep.
        let inBursts = picked.filter { session.burst(of: $0.id) != nil && session.stack(of: $0.id) == nil }
        let rejects = session.wouldReject(cullable)
        let what = "\(cullable.count) \(cullable.count == 1 ? "shot" : "shots")"
        HStack(spacing: 14) {
            Text("\(picked.count) selected")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.leading, Device.isPhone ? 12 : 6)
                .fixedSize()
            // The iPhone's bar spans the screen, with its buttons at the far end.
            if Device.isPhone { Spacer(minLength: 0) }
            CullControls(
                rejects: rejects,
                isForPhotos: session.offersPhotos ? !cullable.isEmpty && cullable.allSatisfy { session.route(of: $0) == .destinationAndPhotos } : nil,
                burst: inBursts.isEmpty ? nil : .keepOnly(count: inBursts.count),
                reject: {
                    session.toggleRejected(ids)
                    done(rejects ? "\(what) rejected" : "\(what) kept")
                },
                photos: {
                    let adding = !cullable.allSatisfy { session.route(of: $0) == .destinationAndPhotos }
                    session.togglePhotos(ids)
                    done(adding ? "\(what) going to \(session.destination.displayName) and Photos" : "\(what) not going to Photos")
                },
                burstAction: {
                    session.keepOnly(inBursts.map(\.id))
                    done("Kept only \(inBursts.count == 1 ? "1 shot" : "\(inBursts.count) shots") in \(inBursts.count == 1 ? "its burst" : "their bursts")")
                },
                isCompact: Device.isPhone)
            .disabled(cullable.isEmpty)
            // The row has no room to grow with the largest text sizes.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .padding(8)
        // Tinted dark, so its white words read over any photo.
        .glassEffect(.regular.tint(.black.opacity(0.55)), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Send \(picked.count) selected")
    }
}

/// e.g. "12 shots rejected · Undo".
private struct AppliedNote: View {
    let message: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Button("Undo", action: undo)
                .font(.callout.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.lake)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.lake.opacity(0.18), in: Capsule())
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.black.opacity(0.55)), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Undo", undo)
        .onAppear { Announcer.say(message, .important) }
    }
}
