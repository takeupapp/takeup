import SwiftUI

/// Floats over the grid while several shots are picked out: on the iPad in Select mode, on the
/// Mac once more than one is highlighted. Its buttons send every one of them to the same place, as
/// full screen's do for one shot. On the iPad that ends Select mode, and the bar briefly becomes a
/// note of what changed, with Undo, as the shots changed may be off screen.
struct SelectionOverlay: View {
    let session: CardSession

    /// What the last button did, while it's shown.
    @State private var applied: Applied?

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
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: applied.id) {
                    try? await Task.sleep(for: .seconds(4))
                    if self.applied == applied { withAnimation(.snappy) { self.applied = nil } }
                }
            } else if isShown {
                SelectionBar(session: session, picked: picked, sent: sent)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: isShown)
        .animation(.snappy(duration: 0.25), value: applied)
        .environment(\.colorScheme, .dark)
        .padding(.bottom, 16)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var picked: [MediaItem] {
        session.displayOrder.filter { session.highlighted.contains($0.id) }
    }

    private var isShown: Bool {
        guard session.past == nil, session.fullScreenID == nil, session.tab != .onNAS else { return false }
        #if os(iOS)
        return session.isPicking && !session.highlighted.isEmpty
        #else
        return session.highlighted.count > 1
        #endif
    }

    private func sent(_ shots: [MediaItem], to route: CardSession.Route) {
        session.send(shots.map(\.id), to: route)
        #if os(iOS)
        session.isPicking = false
        session.clearHighlight()
        let what = "\(shots.count) \(shots.count == 1 ? "shot" : "shots")"
        let message = switch route {
        case .nowhere: "\(what) rejected"
        case .destination: "\(what) going to \(session.destination.displayName)"
        case .destinationAndPhotos: "\(what) going to \(session.destination.displayName) and Photos"
        }
        withAnimation(.snappy) { applied = Applied(message: message) }
        #endif
    }
}

private struct SelectionBar: View {
    let session: CardSession
    let picked: [MediaItem]
    let sent: ([MediaItem], CardSession.Route) -> Void

    var body: some View {
        let cullable = picked.filter { session.route(of: $0) != nil }
        let inBursts = picked.filter { session.burst(of: $0.id) != nil }
        HStack(spacing: 14) {
            Text("\(picked.count) selected")
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.leading, 6)
                .fixedSize()
            RouteButtons(current: session.sharedRoute(of: cullable), destination: session.destination,
                         offersPhotos: session.offersPhotos) { route in
                sent(cullable, route)
            }
            .disabled(cullable.isEmpty)
            if !inBursts.isEmpty {
                Menu {
                    Button(inBursts.count > 1 ? "Keep Only These" : "Keep Only This", systemImage: "checkmark.rectangle.stack") {
                        session.keepOnly(inBursts.map(\.id))
                        #if os(iOS)
                        session.isPicking = false
                        session.clearHighlight()
                        #endif
                    }
                    Button("Select Burst", systemImage: "rectangle.stack.badge.plus") {
                        session.highlightBurst(of: inBursts.map(\.id))
                    }
                } label: {
                    Image(systemName: "photo.stack")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .help("Burst")
                .accessibilityLabel("Burst actions")
            }
        }
        .padding(8)
        .background(.black.opacity(0.78), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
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
        .background(.black.opacity(0.8), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Undo", undo)
        .onAppear { Announcer.say(message, .important) }
    }
}
