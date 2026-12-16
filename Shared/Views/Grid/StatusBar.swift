// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Along the bottom of the window: the destination, the import, the card and a hint. On the
/// iPhone, `isCompact` gives the one line that matters most, over the tab bar.
struct StatusBar: View {
    let session: CardSession
    let library: NASIndex
    let importer: Importer
    var isCompact = false
    /// Shows imports, where they're a tab rather than a panel.
    var showImports: (() -> Void)?
    /// Shows settings, where they're a tab rather than a sheet.
    var showSettings: (() -> Void)?
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        if isCompact { compactBar } else { fullBar }
    }

    @ViewBuilder
    private var compactBar: some View {
        if let link = compactLink {
            Button(action: link.go) { compactLine(isLink: true) }
                .buttonStyle(.plain)
                .accessibilityHint(link.hint)
        } else {
            compactLine(isLink: false)
                .accessibilityElement(children: .combine)
        }
    }

    /// A chevron, as on a list row, marks the line as going somewhere when tapped.
    private func compactLine(isLink: Bool) -> some View {
        HStack(spacing: 10) {
            mostPressingLabel
                .frame(maxWidth: .infinity, alignment: .leading)
            if case .uploading = importer.activity {
                ProgressView(value: importer.uploadProgress)
                    .frame(width: 70)
            } else if case .copying = CopyAhead.shared.state, importer.activity == .idle {
                ProgressView(value: CopyAhead.shared.progress)
                    .frame(width: 70)
            }
            if isLink {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.footnote.weight(.medium))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }

    /// Where tapping the compact line goes: only where there's more to see about what it says.
    private var compactLink: (go: () -> Void, hint: String)? {
        switch mostPressing {
        case .upload:
            showImports.map { ($0, "Shows imports") }
        case .card(let card) where importer.erasesWhenUploaded(card) || importer.pendingJobs.contains(where: { $0.readsCard?.isSameCard(as: card) == true }):
            showImports.map { ($0, "Shows imports") }
        case .destination where library.status == .notConnected:
            showSettings.map { ($0, "Shows settings") }
        case .card, .copyAhead, .destination:
            nil
        }
    }

    private enum Subject {
        case upload, card(URL), copyAhead, destination
    }

    /// An import under way, then what to do with the card, then copying ahead, then the destination.
    private var mostPressing: Subject {
        if importer.activity != .idle { return .upload }
        if let card = session.card, session.past == nil, saysSomething(about: card) { return .card(card) }
        if session.source != nil, session.past == nil, [.copying, .outOfRoom].contains(CopyAhead.shared.state) { return .copyAhead }
        return .destination
    }

    @ViewBuilder
    private var mostPressingLabel: some View {
        switch mostPressing {
        case .upload: uploadLabel
        case .card(let card): cardStatus(card)
        case .copyAhead: copyAheadStatus
        case .destination: nasStatus
        }
    }

    /// Whether the compact line has more to say than that all is well, which is the only time
    /// the iPhone gives it room over the tabs.
    var hasNews: Bool {
        if case .destination = mostPressing { return library.destination.isConfigured && library.status == .notConnected }
        return true
    }

    private func saysSomething(about card: URL) -> Bool {
        importer.erasesWhenUploaded(card)
            || importer.pendingJobs.contains { $0.readsCard?.isSameCard(as: card) == true }
            || (importer.step == .idle && importer.doneCard.map { !$0.isEjected && $0.card.isSameCard(as: card) } == true)
    }

    private var fullBar: some View {
        HStack(spacing: 14) {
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
            nasStatus
            uploadStatus
            #if TEST_MODE
            testFilesStatus
            #endif
            if session.source != nil, session.loading == nil, session.past == nil {
                ViewThatFits(in: .horizontal) {
                    Text("\(session.items.count) \(session.items.count == 1 ? "shot" : "shots") on card")
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(-0.5)
                copyAheadStatus
                if let card = session.card { cardStatus(card) }
            }
            Spacer()
            if session.source != nil { hint }
        }
        .font(.detail)
        .lineLimit(1)
        #if os(iOS)
        // Floating over the grid in glass, as the iPhone's does over its tab bar.
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        #else
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        #endif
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
            Label("\(library.destination.displayName) connected", systemImage: "circle.fill").foregroundStyle(.fern)
        case .notConnected:
            Label("\(library.destination.displayName) not connected", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.marigold)
        case .idle:
            Label(updatedText.map { "\(library.destination.displayName) checked \($0)" } ?? "\(library.destination.displayName) not checked yet", systemImage: "circle")
        }
    }

    @ViewBuilder
    private var copyAheadStatus: some View {
        let copyAhead = CopyAhead.shared
        switch copyAhead.state {
        case .copying:
            Label("Copying to this \(Device.name) \(Int(copyAhead.progress * 100))%", systemImage: "arrow.down.circle")
                .help("Copied while you sort, so Import doesn't have to wait for the card. Leave the card in until it's imported.")
        case .done where copyAhead.totalBytes > 0:
            Label("Copied to this \(Device.name)", systemImage: "checkmark.circle")
                .help("Import won't have to wait for the card. Leave the card in until it's imported.")
        case .outOfRoom:
            Label("Low on space, copying stopped", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.marigold)
                .help("Copying ahead stops with \(CopyAhead.freeSpaceFloor.formatted(.byteCount(style: .file))) left free on this \(Device.name). Import copies the rest, if there's room.")
        case .idle, .done:
            EmptyView()
        }
    }

    /// Whether the card has to stay in, or can come out, once an import is done with it.
    @ViewBuilder
    private func cardStatus(_ card: URL) -> some View {
        let name = CardScanner.name(of: card)
        if importer.erasesWhenUploaded(card) {
            Label("Leave \(name) in until it's erased", systemImage: "sdcard")
        } else if importer.pendingJobs.contains(where: { $0.readsCard?.isSameCard(as: card) == true }) {
            Label("Leave \(name) in until it's uploaded", systemImage: "sdcard")
        } else if importer.step == .idle, let done = importer.doneCard, !done.isEjected, done.card.isSameCard(as: card) {
            #if os(iOS)
            Label("You can remove \(name)", systemImage: "checkmark.circle").foregroundStyle(.fern)
            #endif
        }
    }

    @ViewBuilder
    private var uploadStatus: some View {
        if importer.activity != .idle {
            Button { showsImports = true } label: { uploadLabel }
                .buttonStyle(.plain)
                .help("Show imports")
        }
    }

    @ViewBuilder
    private var uploadLabel: some View {
        switch importer.activity {
        case .uploading:
            Label("\(importer.uploadingTo?.sendingVerb ?? "Uploading") \(Int(importer.uploadProgress * 100))%", systemImage: "arrow.up.circle")
        case .erasing:
            Label("Erasing a card", systemImage: "sdcard")
        case .stopped(let problem):
            Label(problem.title, systemImage: problem.symbol)
                .foregroundStyle(problem.needsUser ? .marigold : .primary)
        case .idle:
            EmptyView()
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
