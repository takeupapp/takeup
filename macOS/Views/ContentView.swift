// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct ContentView: View {
    let model: AppModel
    let volumes: VolumeWatcher
    let arrivals: CardArrivals
    let mainWindow: MainWindow
    /// Opens a card inserted while importing or with the window closed; see `CardArrivals`.
    let openWaitingCard: () -> Void

    @FocusState private var keyboardFocus: Bool
    @State private var choosingFolder = false
    @State private var cardReport = CardReportCopier()
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    private var session: CardSession { model.session }

    var body: some View {
        ZStack {
            CardWorkspace(session: session) {
                if let visit = SampleShots.visit {
                    NoSampleCardView { Task { await model.open(visit.card) } }
                } else {
                    NoCardView(importer: model.importer,
                               destination: model.destinations.needsSetup ? nil : model.destinations.current,
                               chooseFolder: { choosingFolder = true },
                               setUp: { model.setupPutOff = false })
                }
            }
            FullScreenHost(session: session)
                .zIndex(1)
        }
        .coordinateSpace(.named(LayoutTracker.space))
        .clipped()
        .containerBackground(Color.paper, for: .window)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            StatusBar(session: session, library: model.library, importer: model.importer)
        }
        // Paper reaches the window's edges, rather than the toolbar drawing the system's bar.
        .toolbarBackground(Color.paper, for: .windowToolbar)
        .toolbar { toolbar }
        .inspector(isPresented: $showsImports) {
            ImportsPanel(importer: model.importer, openJob: session.past?.job, library: model.library) { model.openPast($0) }
                .inspectorColumnWidth(min: 240, ideal: 290, max: 420)
                // Stays in the toolbar while the panel is hidden, too. The spacer keeps it at the
                // trailing edge with the panel open, where it is with the panel closed.
                .toolbar {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) { ImportsToggle() }
                }
        }
        .focusable()
        .focused($keyboardFocus)
        .focusEffectDisabled()
        // Nothing in full screen needs the keyboard, so anything that takes it, such as a clip's
        // controls, hands it back to the arrows that step through shots.
        .onChange(of: keyboardFocus) { _, focused in
            if !focused, session.fullScreenID != nil { keyboardFocus = true }
        }
        // Asking at launch is lost under the setup sheet, as when sample shots are opened from it.
        .onChange(of: session.source != nil && session.loading == nil) { _, ready in
            if ready, !keyboardFocus { keyboardFocus = true }
        }
        .background { FocusChange(session: session) { if !keyboardFocus { keyboardFocus = true } } }
        // ⌘A arrives through the Edit menu's Select All rather than as a key press.
        .onCommand(#selector(NSResponder.selectAll(_:))) {
            if session.fullScreenID == nil { session.highlightAll() }
        }
        .onKeyPress(keys: CardSession.navigationKeys) { press in
            handle(press)
        }
        .importFlow(model)
        .cardReportAlert(cardReport)
        .sheet(isPresented: Binding(get: { model.showsSetup }, set: { if !$0 { model.setupPutOff = true } })) {
            OnboardingView(destinations: model.destinations, sync: model.sync) { model.setupPutOff = true }
                .frame(width: 560, height: 600)
        }
        .sharedNASPrompt(model)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await session.open(url) } }
        }
        .task {
            keyboardFocus = true
            // Which cards may open changes with sample shots.
            volumes.refresh()
            // Ejected with no window to close it.
            if session.isCardMissing { session.close() }
            await model.startUp(opening: SampleShots.visit?.card ?? arrivals.waiting ?? volumes.cards.first)
            openWaitingCard()
            await model.watchFolder()
        }
        // The share may have been mounted or unmounted, e.g. by Finder or Settings' connection test.
        .onChange(of: volumes.mountChanges) {
            followSource()
            Task { await model.refreshLibrary() }
        }
        .onChange(of: model.isImporting) { _, importing in
            if !importing { openWaitingCard() }
        }
        .onAppear {
            mainWindow.viewAppeared()
            NSApp.setActivationPolicy(.regular)
        }
        .onDisappear { mainWindow.viewDisappeared() }
    }

    /// Closes the card or folder that's open once its volume has gone, or opens it where it went.
    private func followSource() {
        guard let source = session.source, source.path().hasPrefix("/Volumes/") || Sandbox.holds(source) else { return }
        switch volumes.whereabouts(of: source) {
        case .there, .renaming: break
        case .ejected: session.close()
        case .renamed(let place): Task { await session.open(place) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                ForEach(volumes.cards, id: \.self) { card in
                    Button(card.lastPathComponent) { Task { await session.open(card) } }
                }
                #if TEST_MODE
                ForEach(volumes.otherModeCards, id: \.self) { card in
                    Button("\(card.lastPathComponent) — \(Sandbox.isOn ? "turn off" : "turn on") Test Mode in Settings to open") {}
                        .disabled(true)
                }
                #endif
                if !volumes.cards.isEmpty || !volumes.otherModeCards.isEmpty { Divider() }
                if let visit = SampleShots.visit {
                    Button("Open Sample Card") { Task { await session.open(visit.card) } }
                } else {
                    Button("Open Folder…") { choosingFolder = true }
                }
                if let card = session.card {
                    Divider()
                    CardReportButtons(card: card, copier: cardReport)
                }
            } label: {
                // The card's icon even for a past import: the menu is for changing cards, and the
                // banner already says it's a past import.
                if let name = session.shownName, session.past != nil || session.loading == .openingPast(card: name) {
                    Label(name, systemImage: "sdcard")
                        .labelStyle(.titleAndIcon)
                        .accessibilityLabel("Import from, \(name)")
                } else {
                    Label(session.shownName ?? "No Card", systemImage: "sdcard")
                        .labelStyle(.titleAndIcon)
                        .accessibilityLabel(session.shownName.map { "Card, \($0)" } ?? "No Card")
                }
            }
        }
        ToolbarItemGroup(placement: .principal) {
            if session.source != nil {
                TabPicker(session: session)
                SortMenu()
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if session.past != nil, !session.isScanning {
                let picked = model.pickedRejects
                if picked.isEmpty {
                    // A disabled prominent button still looks pressable.
                    Button("Upload to \(model.library.destination.displayName)") {}
                        .disabled(true)
                        .help("Pick rejected shots to upload them to \(model.library.destination.phrase)")
                } else {
                    Button("Upload \(picked.count) to \(model.library.destination.displayName)") { model.recovering = picked }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.onAccent)
                        .help("Uploads the picked rejects to \(model.library.destination.phrase)")
                }
            } else if session.source != nil, !session.isScanning {
                ImportButton(model: model)
            }
        }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        let repeating = press.phase == .repeat
        if let direction = CardSession.Direction(press.key) {
            session.moveFocus(direction, animated: !repeating, extend: press.modifiers.contains(.shift))
            return .handled
        }
        if repeating { return .handled }
        return session.perform(press.key, command: press.modifiers.contains(.command), shift: press.modifiers.contains(.shift)) ? .handled : .ignored
    }
}

private struct NoCardView: View {
    let importer: Importer
    /// Where imports go; nil until that's set up.
    let destination: Destination?
    let chooseFolder: () -> Void
    let setUp: () -> Void

    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    /// The card Takeup ejected once it was done with it.
    private var ejected: CardState? {
        guard let done = importer.doneCard, done.isEjected else { return nil }
        return CardState(.safeToRemove(isEjected: true), cardName: done.name)
    }

    var body: some View {
        VStack(spacing: 28) {
            ContentUnavailableView {
                if let ejected {
                    Label(ejected.title, systemImage: "eject")
                } else {
                    Label("Insert a Camera Card", systemImage: "sdcard")
                }
            } description: {
                Text(ejected.map { "\($0.reason ?? "") Takeup opens the next card as soon as it's in." } ?? "Takeup opens it as soon as it's in.")
            } actions: {
                if destination == nil {
                    Button("Choose Where Imports Go…", action: setUp)
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(.onAccent)
                }
                Button("Open Folder…", action: chooseFolder)
            }
            .fixedSize(horizontal: false, vertical: true)
            UploadSummary(importer: importer, showsBar: !showsImports)
                .frame(maxWidth: 380)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What's on screen once a card is ejected: how its upload goes, and then that it all arrived.
private struct UploadSummary: View {
    let importer: Importer
    /// Off while Imports shows the same bar.
    let showsBar: Bool

    var body: some View {
        if case .idle = importer.activity, let receipt = importer.uploadReceipt {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.fern)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(receipt.title).font(.headline)
                    Text(receipt.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(.fernBadge.opacity(0.5), in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        } else if let status = importer.uploadStatus(showsPercent: false) {
            VStack(alignment: .leading, spacing: 8) {
                Label(status.text, systemImage: status.symbol)
                    .foregroundStyle(status.tone.color)
                    .font(.headline)
                if showsBar, !importer.pendingJobs.isEmpty {
                    ProgressView(value: importer.uploadProgress)
                    Text(importer.pendingJobs.map(\.cardName).formatted(.list(type: .and)))
                        .font(.callout).foregroundStyle(.secondary)
                } else if !importer.pendingJobs.isEmpty {
                    Text("Follow it in Imports.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .combine)
            .accessibilityValue(showsBar ? importer.uploadProgress.formatted(.percent.precision(.fractionLength(0))) : "")
        }
    }
}
