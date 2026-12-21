// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import GameController
import SwiftUI

/// The iPad's and iPhone's window: the Mac's grid and tabs with a touch toolbar. A card is picked
/// from the Files folder picker, as iOS doesn't tell apps when one is inserted. The iPad keeps
/// Imports in a panel beside the grid; the iPhone has no room for one, so Imports and Settings
/// are tabs, with the status bar's news above them.
struct PadContentView: View {
    enum PhoneTab: Hashable { case card, imports, settings }

    let model: AppModel
    let access: CardAccess

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var keyboardFocus: Bool
    /// The window takes focus for keys only with a keyboard attached: without one, a focused
    /// window brings up the on-screen keyboard whenever a menu or sheet moves focus.
    @State private var hasKeyboard = Keyboard.isAttached
    @State private var choosingCard = false
    /// Also opened with ⌘, (see `TakeupPadApp`).
    @Binding var showingSettings: Bool
    @State private var cardReport = CardReportCopier()
    @State private var refusal: CardAccess.Refusal?
    @State private var removedCard: String?
    @State private var removalMessage = ""
    /// The card last pulled out with nothing lost by it, which the window says without asking for an OK.
    @State private var lastRemoved: String?
    @State private var gridWidth: CGFloat = 0
    @State private var arrowRepeat: Task<Void, Never>?
    @State private var statusBarHeight: CGFloat = 0
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false
    @State private var phoneTab = PhoneTab.card

    private var session: CardSession { model.session }

    /// iPadOS restoring the window can set this to true without drawing the panel, so only
    /// Takeup's own buttons, which set `showsImports`, open it.
    private var importsShown: Binding<Bool> {
        Binding(get: { showsImports }, set: { if !$0 { showsImports = false } })
    }

    private var showingSetup: Bool { model.showsSetup && !showingSettings }

    /// The window and its keys; split from `body`, whose one long expression the compiler
    /// otherwise runs out of time to check.
    private var window: some View {
        ZStack {
            if Device.isPhone { phoneTabs } else { padLayout }
            // Over the whole window, Imports panel or tab bar included, as on the Mac.
            FullScreenHost(session: session, topInset: statusBarHeight)
                .ignoresSafeArea()
                .zIndex(1)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { statusBarHeight = $0 }
        .overlay { MarqueeView(session: session) }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { session.layout.windowOrigin = $0 }
        .coordinateSpace(.named(LayoutTracker.space))
        .background {
            KeyboardFallback(isEnabled: hasKeyboard && !showingSettings && !showingSetup && model.plan == nil && !model.importer.showsStatus && !choosingCard,
                             windowHasKeyboard: keyboardFocus, onKey: fallbackKey)
        }
        .environment(\.hasKeyboard, hasKeyboard)
        .focusable(hasKeyboard, interactions: .activate)
        .focused($keyboardFocus)
        .focusEffectDisabled()
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hasKeyboard = true
            keyboardFocus = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in hasKeyboard = Keyboard.isAttached }
        // Asking for the keyboard at launch can come before the window can take it; ask again on use.
        .background {
            FocusChange(session: session) { if !keyboardFocus { keyboardFocus = true } }
            FullScreenChange(session: session) { _ in if !keyboardFocus { keyboardFocus = true } }
        }
        // With a keyboard attached, the Mac's keys work too.
        .onKeyPress(keys: CardSession.navigationKeys, phases: .all) { press in
            handle(press)
        }
    }

    var body: some View {
        window
        .fileImporter(isPresented: $choosingCard, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                pick(url)
            case .failure(let error):
                ActivityLog.note("card", "Folder picker closed: \(localized: error)")
            }
        }
        .fileDialogDefaultDirectory(access.pickerStart)
        .importFlow(model, isBlocked: showingSettings || choosingCard, showImports: Device.isPhone ? { phoneTab = .imports } : nil)
        .cardReportAlert(cardReport)
        .sheet(isPresented: Device.isPhone ? .constant(false) : $showingSettings) {
            SettingsView(model: model)
        }
        // ⌘, with a keyboard: the iPhone has Settings as a tab rather than a sheet.
        .onChange(of: showingSettings) { _, showing in
            guard Device.isPhone, showing else { return }
            phoneTab = .settings
            showingSettings = false
        }
        .sheet(isPresented: Binding(get: { showingSetup }, set: { if !$0 { model.setupPutOff = true } })) {
            OnboardingView(destinations: model.destinations, sync: model.sync) { model.setupPutOff = true }
                .interactiveDismissDisabled()
        }
        .sharedNASPrompt(model, isBlocked: showingSettings || choosingCard)
        .alert("\(removedCard ?? "The card") was removed", isPresented: Binding(isSet: $removedCard)) {
            Button("OK") {}
        } message: {
            Text(removalMessage)
        }
        .alert(refusal?.title ?? "", isPresented: Binding(isSet: $refusal), presenting: refusal) { _ in
            Button("OK") {}
        } message: { refusal in
            Text(refusal.message)
        }
        .onChange(of: session.source) { _, source in
            if source != nil { lastRemoved = nil }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else {
                stopArrowRepeat()
                return
            }
            if !showingSettings, !showingSetup { keyboardFocus = true }
            BackgroundImport.shared.resume(model.importer)
            closeIfRemoved()
            Task { await reopenRemembered() }
            Task { await model.refreshLibrary() }
        }
        // iPadOS doesn't tell apps when a card is pulled out or put in, so look every so often.
        .task(id: session.source) {
            while (try? await Task.sleep(for: .seconds(2))) != nil {
                guard scenePhase == .active else { continue }
                if session.source != nil { closeIfRemoved() } else { await reopenRemembered() }
            }
        }
        .task {
            keyboardFocus = true
            let card = if let visit = SampleShots.visit { visit.card } else { await access.restore() }
            await model.startUp(opening: card)
            await model.watchFolder()
        }
    }

    private var padLayout: some View {
        NavigationStack {
            workspace
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    StatusBar(session: session, library: model.library, importer: model.importer, explainLowSpace: { model.showingLowSpace = true })
                }
                .toolbar { toolbar }
                .navigationBarTitleDisplayMode(.inline)
        }
        // Outside the grid's navigation stack, so the panel is a column of its own with its own
        // bar, and the grid's buttons stay over the grid.
        .inspector(isPresented: importsShown) {
            NavigationStack {
                importsPanel
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) { ImportsToggle() }
                    }
            }
            .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
        }
    }

    private var phoneTabs: some View {
        TabView(selection: $phoneTab) {
            Tab("Card", systemImage: "sdcard", value: PhoneTab.card) {
                NavigationStack {
                    workspace
                        .toolbar { phoneToolbar }
                        .navigationTitle(session.source == nil ? "" : session.title(of: session.tab))
                        .navigationBarTitleDisplayMode(.inline)
                        // As in Photos, Select's bar takes the tab bar's place.
                        .toolbar(session.isPicking ? .hidden : .automatic, for: .tabBar)
                }
            }
            Tab("Imports", systemImage: "arrow.up.circle", value: PhoneTab.imports) {
                NavigationStack { importsPanel }
            }
            Tab("Settings", systemImage: "gearshape", value: PhoneTab.settings) {
                SettingsView(model: model, isTab: true)
            }
        }
        // Not shrunk on scrolling: at the grid's end, its bounce back read as scrolling up and
        // brought the tabs straight back, every time.
        .tabBarMinimizeBehavior(.never)
        .modifier(BottomAccessory(isEnabled: !session.isPicking && (session.past != nil || phoneStatus.hasNews)) {
            if let past = session.past {
                // Past imports are opened from the Imports tab, so Done goes back there.
                PastImportAccessory(past: past) {
                    phoneTab = .imports
                    Task { await session.closePast() }
                }
            } else {
                phoneStatus
            }
        })
    }

    private var phoneStatus: StatusBar {
        StatusBar(session: session, library: model.library, importer: model.importer, isCompact: true,
                  explainLowSpace: { model.showingLowSpace = true }, showSettings: { phoneTab = .settings })
    }

    private var workspace: some View {
        CardWorkspace(session: session) {
            if let visit = SampleShots.visit {
                NoSampleCardView { open(visit.card) }
            } else {
                NoCardView(removed: lastRemoved, destination: model.destinations.needsSetup ? nil : model.destinations.current,
                           chooseCard: { choosingCard = true }, setUp: { model.setupPutOff = false },
                           testCards: testCards, open: open)
            }
        }
        .background(Color.paper)
    }

    private var importsPanel: some View {
        ImportsPanel(importer: model.importer, openJob: session.past?.job) {
            model.openPast($0)
            phoneTab = .card
        }
        .background(Color.paper)
        .navigationTitle("Imports")
        .navigationBarTitleDisplayMode(Device.isPhone ? .large : .inline)
    }

    /// The card's name and how many shots the tab shows, under the tab's name.
    private var phoneSubtitle: String {
        guard let name = session.shownName, session.source != nil else { return "" }
        return "\(name) · \(session.count(of: session.tab))"
    }

    /// The iPad's toolbar, less what moved: the tabs are the title's menu, the card's name is under
    /// the title, and Imports and Settings are tabs.
    @ToolbarContentBuilder
    private var phoneToolbar: some ToolbarContent {
        // Undo is in the card's menu: with it here too, a long card name sent Import into the
        // bar's overflow menu, and Import matters more.
        ToolbarItem(placement: .topBarLeading) {
            cardMenu(named: false, offersUndo: true)
        }
        ToolbarItem(placement: .title) {
            if session.source != nil { phoneTitleMenu }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if session.source != nil, !session.isScanning {
                if session.isPicking {
                    pickingButtons
                } else {
                    // An icon, as the bar hasn't room for its name beside Import's.
                    if session.hasShotsToPick {
                        Button("Select", systemImage: "checkmark.circle") {
                            session.clearHighlight()
                            session.isPicking = true
                        }
                    }
                    if session.past == nil { ImportButton(model: model) }
                }
            }
        }
    }

    /// The tabs and sorting, from a title tappable across its name, card and chevron, the bar's
    /// full height; the system's title menu was too small a target.
    private var phoneTitleMenu: some View {
        Menu {
            TabChoices(session: session)
            SortMenu()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.title(of: session.tab))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(phoneSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("\(session.title(of: session.tab)), \(phoneSubtitle)")
        .accessibilityHint("Shows tabs and sorting")
    }

    private func cardMenu(named: Bool, offersUndo: Bool = false) -> some View {
        Menu {
            if offersUndo, session.source != nil, session.past == nil {
                Section {
                    Button(session.undoTitle, systemImage: "arrow.uturn.backward") { session.undo() }
                        .disabled(!session.canUndo)
                    Button(session.redoTitle, systemImage: "arrow.uturn.forward") { session.redo() }
                        .disabled(!session.canRedo)
                }
            }
            if let visit = SampleShots.visit {
                Button("Open Sample Card", systemImage: "sdcard") { open(visit.card) }
            } else {
                Button("Open Card", systemImage: "sdcard") { choosingCard = true }
                    .disabled(model.importer.isBusy)
            }
            ForEach(testCards, id: \.self) { card in
                Button("Open \(card.lastPathComponent)", systemImage: "testtube.2") { open(card) }
            }
            if let card = session.card {
                Section { CardReportButtons(card: card, copier: cardReport) }
                Button("Close Card", systemImage: "xmark") {
                    if let card = access.card { model.importer.cardClosed(card) }
                    session.close()
                    access.close()
                }
                .disabled(model.importer.isBusy)
            }
        } label: {
            // Spelled out: a toolbar shows a `Label` as its icon alone.
            HStack(spacing: 6) {
                Image(systemName: "sdcard")
                    .accessibilityHidden(true)
                if named { Text(session.shownName ?? "No Card") }
            }
        }
        .accessibilityLabel(session.shownName.map { "\(session.past == nil ? "Card" : "Import from"), \($0)" } ?? "No Card")
    }

    /// With Imports open on an upright iPad, what's used least goes into the More menu, so that the
    /// tabs and Import always have room.
    private var isNarrow: Bool { gridWidth > 0 && gridWidth < 700 }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            cardMenu(named: !isNarrow)
        }
        ToolbarItem(placement: .principal) {
            if session.source != nil { TabPicker(session: session, isCompact: isNarrow).id(isNarrow) }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if session.source != nil, session.past == nil, !isNarrow {
                Button("Undo", systemImage: "arrow.uturn.backward") { session.undo() }
                    .disabled(!session.canUndo)
                    .help(session.undoTitle)
            }
            if session.source != nil, !session.isScanning {
                if session.isPicking {
                    pickingButtons
                } else {
                    if !isNarrow { SortMenu() }
                    // Shots already on the NAS are only there to look at.
                    if session.hasShotsToPick {
                        Button("Select") {
                            session.clearHighlight()
                            session.isPicking = true
                        }
                    }
                    if session.past == nil { ImportButton(model: model) }
                }
            }
            Menu {
                if isNarrow, session.source != nil {
                    Button("Undo", systemImage: "arrow.uturn.backward") { session.undo() }
                        .disabled(!session.canUndo)
                }
                Button("Redo", systemImage: "arrow.uturn.forward") { session.redo() }
                    .disabled(!session.canRedo)
                if isNarrow, session.source != nil { SortMenu() }
                Divider()
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            // Over the panel while it's open.
            if !showsImports { ImportsToggle() }
        }
    }

    /// Select mode: the bar over the grid acts on the shots picked out (see `SelectionOverlay`),
    /// and Done leaves. A past import's rejects can only be uploaded.
    @ViewBuilder
    private var pickingButtons: some View {
        if session.past != nil {
            let rejects = model.pickedRejects
            Button("Upload \(rejects.count) to \(model.library.destination.displayName)") { model.recovering = rejects }
                .disabled(rejects.isEmpty)
        }
        Button("Done") {
            session.isPicking = false
            session.clearHighlight()
        }
        .bold()
    }

    /// The sandbox's, which the simulator can't pick from Files, and those Takeup made.
    private var testCards: [URL] {
        #if TEST_MODE
        guard !SampleShots.isOn, let root = Sandbox.root else { return [] }
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix(Sandbox.cardPrefix) } + TestCards.shared.cards.compactMap(\.url)
        #else
        []
        #endif
    }

    private func pick(_ url: URL) {
        Task {
            // Picking a card lets go of the one before it, which then can't be erased any more.
            let before = access.card
            defer {
                if let before, access.card?.isSameCard(as: before) != true { model.importer.cardClosed(before) }
            }
            do throws(CardAccess.Refusal) {
                try await access.use(url)
                // Picked where it was: it may be another card under the same name.
                if let before, access.card?.isSameCard(as: before) == true { model.importer.cardLetGo(before) }
            } catch {
                refusal = error
                return
            }
            if let card = access.card { await model.open(card) }
        }
    }

    private func closeIfRemoved() {
        guard session.isCardMissing, let source = session.card else { return }
        let name = CardScanner.name(of: source)
        let unerased = model.importer.saysIfRemoved(source)
        let isDone = model.importer.doneCard?.card.isSameCard(as: source) == true
        removalMessage = switch model.importer.step {
        case .idle where unerased != nil: unerased ?? ""
        // The import says what became of the card itself, and one it's done with was told to be removed.
        case .copying, .cleaning: ""
        case .idle where isDone: ""
        case .choosing: "Nothing on it was changed. Put it back in to choose whether to erase it."
        default: ""
        }
        lastRemoved = model.importer.step == .idle && unerased == nil && !isDone ? name : nil
        ActivityLog.note("card", "\(name) was removed (import: \(model.importer.step)), so it's being closed")
        model.importer.cardRemoved(source)
        if isDone { model.importer.forgetDoneCard() }
        session.close()
        access.release()
        ActivityLog.note("card", "Closed \(name)")
        if !removalMessage.isEmpty { removedCard = name }
    }

    private func open(_ card: URL) {
        Task { await model.open(card) }
    }

    /// Opens the card picked last time once it's back in the reader, as after it was pulled out
    /// to take more shots. A card closed with Close Card isn't.
    private func reopenRemembered() async {
        guard session.source == nil, session.loading == nil, !choosingCard, access.remembersCard,
              let card = await access.restore(quietly: true) else { return }
        // Something else was opened meanwhile.
        guard session.source == nil else {
            access.release()
            return
        }
        await model.open(card)
    }

    /// A held arrow key didn't repeat on an M1 iPad Pro (iPadOS 27.2), so the app repeats it
    /// itself, at about the Mac's default key repeat rate, until the key comes up.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if let direction = CardSession.Direction(press.key) {
            let extend = press.modifiers.contains(.shift)
            switch press.phase {
            case .down:
                Keyboard.used()
                session.moveFocus(direction, extend: extend)
                stopArrowRepeat()
                let key = press.key
                arrowRepeat = Task {
                    try? await Task.sleep(for: .milliseconds(375))
                    // The key-up can go missing, e.g. when the keyboard changes hands, so the
                    // keyboard itself is asked whether the key is still down.
                    while !Task.isCancelled, Self.isHeld(key) != false {
                        session.moveFocus(direction, animated: false, extend: extend)
                        try? await Task.sleep(for: .milliseconds(33))
                    }
                }
            case .up:
                stopArrowRepeat()
            default:
                break
            }
            return .handled
        }
        guard press.phase == .down else { return press.phase == .repeat ? .handled : .ignored }
        return session.perform(press.key, command: press.modifiers.contains(.command), shift: press.modifiers.contains(.shift)) ? .handled : .ignored
    }

    /// A key that reached `KeyboardFallback`, done as `handle` would, with the window then asked
    /// to take the keyboard back so `handle` gets the keys once it has. A held arrow repeats
    /// through the key command itself.
    private func fallbackKey(_ key: KeyEquivalent, _ modifiers: UIKeyModifierFlags) {
        if let direction = CardSession.Direction(key) {
            Keyboard.used()
            session.moveFocus(direction, extend: modifiers.contains(.shift))
        } else {
            _ = session.perform(key, command: modifiers.contains(.command), shift: modifiers.contains(.shift))
        }
        keyboardFocus = true
    }

    private static func isHeld(_ key: KeyEquivalent) -> Bool? {
        let code: GCKeyCode = switch key {
        case .leftArrow: .leftArrow
        case .rightArrow: .rightArrow
        case .upArrow: .upArrow
        default: .downArrow
        }
        return GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: code)?.isPressed
    }

    private func stopArrowRepeat() {
        arrowRepeat?.cancel()
        arrowRepeat = nil
    }
}

private struct NoCardView: View {
    /// The card just pulled out, before anything was done with it.
    let removed: String?
    /// Where imports go; nil until that's set up.
    let destination: Destination?
    let chooseCard: () -> Void
    let setUp: () -> Void
    let testCards: [URL]
    let open: (URL) -> Void

    /// An iPhone on its side, where the tab bar covers the bottom third and there's only room
    /// for the title and buttons.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        ContentUnavailableView {
            Label("Open a Camera Card", systemImage: "sdcard")
        } description: {
            if let removed {
                Text("\(removed) was removed. How you sorted it is kept.")
            } else if verticalSizeClass != .compact {
                Text("Connect a card reader, then choose the card in Files.")
            }
        } actions: {
            VStack(spacing: 6) {
                Button(action: chooseCard) {
                    Text("Open Card")
                        .frame(minWidth: 200)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .onAccentLabel()
                if destination == nil {
                    Button("Choose Where Imports Go", action: setUp)
                        .frame(minHeight: 44)
                }
                if !testCards.isEmpty {
                    TestCardList(cards: testCards, open: open)
                        .padding(.top, 18)
                }
            }
        }
    }
}

/// The test cards that can be opened without Files, as rows that read as buttons.
private struct TestCardList: View {
    let cards: [URL]
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Test Cards")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.leading, 16)
            VStack(spacing: 0) {
                ForEach(Array(cards.enumerated()), id: \.element) { index, card in
                    if index > 0 {
                        Divider().padding(.leading, 56)
                    }
                    Button { open(card) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sdcard.fill")
                                .font(.body)
                                .foregroundStyle(.tint)
                                .frame(width: 28)
                            Text(card.lastPathComponent)
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 52)
                        .contentShape(.rect)
                    }
                    .buttonStyle(TestCardRowStyle())
                    .accessibilityLabel("Open \(card.lastPathComponent)")
                }
            }
            .background(Color.surface, in: .rect(cornerRadius: Radius.tile))
            .clipShape(.rect(cornerRadius: Radius.tile))
        }
        .frame(maxWidth: 340)
    }
}

private struct TestCardRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.08) : .clear)
    }
}

/// The tab bar's accessory, left out while it would sit under Select's bar. iOS 26.0 can only
/// show it always.
private struct BottomAccessory<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let accessory: Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) { accessory }
        } else {
            content.tabViewBottomAccessory { accessory }
        }
    }
}
