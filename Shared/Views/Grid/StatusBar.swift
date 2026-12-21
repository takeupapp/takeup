// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Along the bottom of the window: how importing goes, which opens the status screen again wherever
/// it's tapped, or else the destination and how far copying the card ahead has got. On the iPhone,
/// `isCompact` gives the same over the tab bar, in two short lines.
struct StatusBar: View {
    let session: CardSession
    let library: NASIndex
    let importer: Importer
    var isCompact = false
    /// Says what running low on space means.
    var explainLowSpace: () -> Void = {}
    /// Shows settings, where they're a tab rather than a sheet.
    var showSettings: (() -> Void)?
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        if isCompact {
            compactBar
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Self.backing, in: .capsule)
        } else {
            fullBar
        }
    }

    /// Glass alone takes on the photos under it, which its words can't be read over.
    private static let backing = Color.paper.opacity(0.85)

    private var summary: StatusSummary? { importer.statusSummary(openCard: shownCardState) }
    private var lowSpace: StatusLine? { session.source == nil || session.past != nil ? nil : CopyAhead.status(of: CopyAhead.shared.state) }

    /// Whether the open card may come out, once that's worth saying: nothing while it hasn't been
    /// imported, and nothing once it's ejected, when it isn't open.
    private var shownCardState: CardState? {
        guard let card = session.card, session.past == nil else { return nil }
        let state = CardState(importer.safety(of: card), cardName: CardScanner.name(of: card))
        return state.tone == .quiet ? nil : state
    }

    // MARK: iPhone

    @ViewBuilder
    private var compactBar: some View {
        if let summary {
            if importer.hasStatus {
                Button { importer.openStatus() } label: { compactLine(summary) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows how the import goes")
            } else {
                compactLine(summary).accessibilityElement(children: .combine)
            }
        } else if let lowSpace {
            Button(action: explainLowSpace) {
                compactLine(StatusSummary(symbol: lowSpace.symbol, tone: .trouble, title: lowSpace.text))
            }
            .buttonStyle(.plain)
        } else if library.status == .notConnected, let showSettings {
            Button(action: showSettings) { compactDestination }
                .buttonStyle(.plain)
                .accessibilityHint("Shows settings")
        } else {
            compactDestination
        }
    }

    private var compactDestination: some View {
        nasStatus
            .font(.subheadline)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.tile)
            .contentShape(.rect)
    }

    private func compactLine(_ summary: StatusSummary) -> some View {
        HStack(spacing: Space.icon) {
            Image(systemName: summary.symbol)
                .font(.title3)
                .foregroundStyle(summary.tone.color)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(summary.title).font(.subheadline.weight(.semibold))
                if let detail = summary.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let percent = summary.percent {
                Text("\(percent)%").font(.subheadline.weight(.medium)).monospacedDigit()
            }
        }
        // The bar it's in has the one height.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, Space.tile)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.spoken)
    }

    /// Whether the compact line has more to say than that all is well, which is the only time
    /// the iPhone gives it room over the tabs.
    var hasNews: Bool {
        summary != nil || lowSpace != nil || library.destination.isConfigured && library.status == .notConnected
    }

    // MARK: Mac and iPad

    private var fullBar: some View {
        HStack(spacing: Space.tile) {
            #if TEST_MODE
            if Sandbox.isTestMode {
                Label("Test Mode", systemImage: "testtube.2").font(.caption.weight(.semibold)).foregroundStyle(.marigoldBadgeText)
                    .padding(.horizontal, 8).padding(.vertical, 1).background(.marigoldBadge, in: Capsule())
                    .help("Data, log and destination are in \(Sandbox.root?.path(percentEncoded: false) ?? "")")
            } else if Sandbox.isOn, !SampleShots.isOn {
                Text("SANDBOX").font(.caption.weight(.bold)).foregroundStyle(.paper)
                    .padding(.horizontal, 6).background(.ink, in: Capsule())
                    .help("Data, log and destination are in \(Sandbox.root?.path(percentEncoded: false) ?? "")")
            }
            #endif
            if let summary {
                if opensStatus {
                    Button { importer.openStatus() } label: { fullLine(summary) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows how the import goes")
                } else {
                    fullLine(summary)
                }
            } else if let lowSpace {
                Button(action: explainLowSpace) {
                    Label(lowSpace.text, systemImage: lowSpace.symbol).foregroundStyle(.marigold)
                }
                .buttonStyle(.plain)
            } else {
                nasStatus
                if let copyingAhead { copyAheadStatus(copyingAhead) }
            }
            #if TEST_MODE
            testFilesStatus
            #endif
            Spacer(minLength: 0)
            if session.source != nil { hint }
        }
        .font(.detail)
        .lineLimit(1)
        #if os(iOS)
        // Floating over the grid in glass, as the iPhone's does over its tab bar.
        .padding(.horizontal, 18)
        .padding(.vertical, Space.icon)
        .background(Self.backing, in: .capsule)
        .contentShape(.capsule)
        .hoverEffect(.highlight, isEnabled: opensStatus)
        .onTapGesture { if opensStatus { importer.openStatus() } }
        .glassEffect(in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        #else
        .padding(.horizontal, Space.tile)
        .padding(.vertical, 7)
        .contentShape(.rect)
        .onTapGesture { if opensStatus { importer.openStatus() } }
        .help(opensStatus ? "Show how the import goes" : "")
        #endif
    }

    private var opensStatus: Bool { summary != nil && importer.hasStatus }

    /// Copying the open card to this device while it's sorted, beside the destination. Not while it's
    /// imported, when the status says how that goes.
    private var copyingAhead: CopyAhead.State? {
        guard session.source != nil, session.past == nil, !importer.isBusy else { return nil }
        let state = CopyAhead.shared.state
        return state == .copying || state == .done ? state : nil
    }

    @ViewBuilder
    private func copyAheadStatus(_ state: CopyAhead.State) -> some View {
        HStack(spacing: Space.icon) {
            Divider().frame(height: 12)
            if state == .done {
                Label("Card copied to this \(Device.name)", systemImage: "checkmark.circle")
            } else {
                Label("Copying card to this \(Device.name)", systemImage: "square.and.arrow.down")
                Text("\(min(99, CopyAhead.shared.progress.wholePercent))%").monospacedDigit()
            }
        }
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Import only has to put these copies in place, so the card can come out sooner")
    }

    /// Less of it rather than cut off, down to its title.
    private func fullLine(_ summary: StatusSummary) -> some View {
        ViewThatFits(in: .horizontal) {
            fullLine(summary, showsDetail: true, showsBar: true)
            fullLine(summary, showsDetail: true, showsBar: false)
            // On its own, a percentage doesn't say of what.
            fullLine(summary, showsDetail: false, showsBar: false)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.spoken)
    }

    private func fullLine(_ summary: StatusSummary, showsDetail: Bool, showsBar: Bool) -> some View {
        HStack(spacing: Space.icon) {
            Label {
                Text(summary.title).fontWeight(.medium)
            } icon: {
                // Only the icon takes the colour, so the words stay legible over glass.
                Image(systemName: summary.symbol).foregroundStyle(summary.tone.color)
            }
            if showsDetail, let detail = summary.detail { Text(detail).foregroundStyle(.secondary) }
            if showsDetail || summary.detail == nil, let percent = summary.percent {
                if showsBar { ProgressView(value: Double(percent) / 100).frame(width: 72) }
                Text("\(percent)%").monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    /// Gives way to the rest where there isn't room for it.
    private var hint: some View {
        ViewThatFits(in: .horizontal) {
            #if os(macOS)
            if session.past == nil {
                let photos = session.offersPhotos ? " · V keep + Photos" : ""
                if session.burst(of: session.focusedID) != nil {
                    Text("X reject · C keep\(photos) · B keep only this in the burst · Space full screen")
                }
                Text("X reject · C keep\(photos) · Space full screen")
            } else {
                Text("Pick rejects to upload them · Space full screen")
            }
            #else
            if session.isPicking, session.past == nil {
                Text("Tap shots to select them, then choose where they go")
                Text("Tap shots to select them")
            } else if session.past != nil {
                Text("Select rejects to upload them")
            }
            // Otherwise `GridTip` says how to cull, until it's been done.
            #endif
            Color.clear.frame(width: 0, height: 0)
        }
        .foregroundStyle(.secondary)
        .layoutPriority(-1)
        #if os(iOS)
        // VoiceOver has actions on each shot instead of these gestures.
        .accessibilityHidden(true)
        #endif
    }

    @ViewBuilder
    private var nasStatus: some View {
        if !library.destination.isConfigured, !NAS.usesSandboxFolder {
            Label("Imports not set up yet", systemImage: "circle.dashed")
        } else if session.isCheckingNAS {
            Label("Looking for shots already \(library.destination.located)", systemImage: "arrow.triangle.2.circlepath")
        } else {
            libraryStatus
        }
    }

    @ViewBuilder
    private var libraryStatus: some View {
        switch library.status {
        case .refreshing:
            Label("Checking what's \(library.destination.located)", systemImage: "arrow.triangle.2.circlepath")
        case .ready:
            Label {
                Text("\(library.destination.displayName) connected")
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(.fernIcon).imageScale(.small)
            }
            .foregroundStyle(.secondary)
        case .notConnected:
            Label("\(library.destination.displayName) not connected", systemImage: Symbol.trouble).foregroundStyle(.marigold)
        case .idle:
            Label(updatedText.map { "\(library.destination.displayName) checked \($0)" } ?? "\(library.destination.displayName) not checked yet", systemImage: "circle")
        }
    }

    #if TEST_MODE
    @ViewBuilder
    private var testFilesStatus: some View {
        if let cleaner = importer.testCleaner, cleaner.state != .idle || !cleaner.reports.isEmpty {
            Button { showsImports = true } label: {
                switch cleaner.state {
                case .removing: Label("Removing test files \(Int(cleaner.progress * 100))%", systemImage: "trash")
                case .waiting: Label("Test files still to be removed", systemImage: "clock")
                case .idle where cleaner.reports.contains { !$0.notes.isEmpty }: Label("Some test files were left", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.marigold)
                case .idle: Label("Test files removed", systemImage: "checkmark.circle")
                }
            }
            .buttonStyle(.plain)
            .help("Show imports")
        }
    }
    #endif

    private var updatedText: String? {
        library.updatedAt?.formatted(.relative(presentation: .named))
    }
}
