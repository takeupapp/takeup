// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The open card's grid, or `placeholder` with no card open, under a past import's banner.
struct CardWorkspace<Placeholder: View>: View {
    let session: CardSession
    @ViewBuilder let placeholder: Placeholder

    @AppStorage(ShotOrder.storageKey) private var order = ShotOrder()
    @AppStorage(Bursts.stackedKey) private var stacksBursts = true

    var body: some View {
        layout
            .environment(\.destination, session.destination)
            .onChange(of: order, initial: true) { session.shotOrder = order }
            .onChange(of: stacksBursts, initial: true) { session.stacksBursts = stacksBursts }
            // Photos's tab goes when Photos is turned off.
            .onChange(of: session.tabs) { _, tabs in
                if !tabs.contains(session.tab) { session.tab = .all }
            }
            .onChange(of: session.loading) { old, loading in
                if let news = news(of: loading, after: old) { Announcer.say(news) }
            }
    }

    /// On the Mac the banner sits above the grid. On iOS the grid runs on under the banner, the
    /// navigation bar and the tab bar, which float over it in glass.
    @ViewBuilder
    private var layout: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            banner
            work.clipped()
        }
        #else
        work.safeAreaInset(edge: .top, spacing: 0) { banner }
        #endif
    }

    @ViewBuilder
    private var banner: some View {
        // The iPhone's is above its tabs.
        if let past = session.past, !Device.isPhone {
            PastImportBanner(past: past, destination: session.library.destination) { Task { await session.closePast() } }
        }
    }

    private var work: some View {
        ZStack {
            if session.source == nil {
                placeholder
                    // Fills the window like the grid does, or what's below rises with it.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                #if os(macOS)
                CardGridView(session: session)
                SelectionOverlay(session: session)
                #else
                CardGridView(session: session)
                    .safeAreaBar(edge: .bottom, spacing: 0) { SelectionOverlay(session: session) }
                #endif
            }
            #if os(macOS)
            // The drag-select rectangle is placed in `LayoutTracker.space`, which this stack
            // shares an origin with on the Mac. The iPad's starts under the toolbar, so it
            // draws the rectangle over the whole window.
            MarqueeView(session: session)
            #endif
        }
    }

    /// A card being opened, and what's on it once it is, for VoiceOver.
    private func news(of loading: CardSession.Loading?, after old: CardSession.Loading?) -> String? {
        guard let name = session.shownName else { return nil }
        if loading != nil { return old == nil ? "Opening \(name)" : nil }
        let counts = [Bucket.selected, .rejected, .onNAS]
            .map { (bucket: $0, count: session.allShots(in: $0).count) }
            .filter { $0.count > 0 }
            .map { "\($0.count) \(session.title(of: $0.bucket))" }
        return "\(name), \(counts.isEmpty ? "no shots" : counts.joined(separator: ", "))"
    }
}

extension EnvironmentValues {
    /// Where the shots on screen go, or went.
    @Entry var destination = Destination()
}

/// All, then where shots go (the destination, Photos), Rejects and Already on NAS, each with its count. On the iPad it becomes a
/// menu where the toolbar hasn't room for every tab.
struct TabPicker: View {
    @Bindable var session: CardSession
    /// Always as a menu.
    var isCompact = false

    var body: some View {
        #if os(macOS)
        TabChoices(session: session).pickerStyle(.segmented).fixedSize()
        #else
        ViewThatFits(in: .horizontal) {
            if !isCompact { TabChoices(session: session).pickerStyle(.segmented).fixedSize() }
            menu
        }
        #endif
    }

    #if os(iOS)
    /// A menu's own label is a bare tinted title, which reads as a heading; this one looks like
    /// the segmented control it stands in for, showing the tab it's on.
    private var menu: some View {
        Menu {
            TabChoices(session: session).pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text("\(session.title(of: session.tab)) \(session.count(of: session.tab))")
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        // Behind the menu rather than in its label, which the toolbar clips to its own shorter
        // height while the menu closes.
        .background(.fill.tertiary, in: Capsule())
        .fixedSize()
        .disabled(session.showsFullScreen || session.isScanning)
        .accessibilityLabel("Show")
        .accessibilityValue(session.spokenTitle(of: session.tab))
    }
    #endif
}

/// The tabs to pick from, each with its count: `TabPicker`'s, and the iPhone's title menu.
struct TabChoices: View {
    @Bindable var session: CardSession

    var body: some View {
        Picker("Show", selection: $session.tab) {
            ForEach(session.tabs) { tab in
                let count = session.count(of: tab)
                Text("\(session.title(of: tab)) \(count)")
                    .monospacedDigit()
                    .accessibilityLabel("\(session.spokenTitle(of: tab)), \(count) \(count == 1 ? "shot" : "shots")")
                    .tag(tab)
            }
        }
        // Full screen steps through what it opened on.
        .disabled(session.showsFullScreen || session.isScanning)
        .help("Which shots to show")
    }
}

/// The grid's order, as in Finder: by capture date, name, type or size, either way round; and
/// whether bursts are stacked, which only capture date keeps together.
struct SortMenu: View {
    @AppStorage(ShotOrder.storageKey) private var order = ShotOrder()
    @AppStorage(Bursts.stackedKey) private var stacksBursts = true

    var body: some View {
        Menu {
            Picker("Sort By", selection: $order.key) {
                ForEach(ShotOrder.Key.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: $order.ascending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
            Section {
                Toggle("Stack Bursts", isOn: $stacksBursts)
                    .disabled(order.key != .captureDate)
                    .help("Shows each burst as one stack, to open and choose keepers from.")
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort shots by \(order.key.title.lowercased()), \(order.ascending ? "ascending" : "descending")")
        .accessibilityValue("\(order.key.title), \(order.ascending ? "ascending" : "descending")")
    }
}

/// Shows or hides the Imports panel.
struct ImportsToggle: View {
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        Button {
            showsImports.toggle()
        } label: {
            Label("Imports", systemImage: "sidebar.trailing")
        }
        .help(showsImports ? "Hide imports" : "Show imports and their uploads")
        .accessibilityValue(showsImports ? "Shown" : "Hidden")
    }
}

/// Opens the import summary for the card's shots.
struct ImportButton: View {
    let model: AppModel

    /// Shown once asking the destination takes long enough to notice, as a NAS can take seconds.
    @State private var showsWait = false

    var body: some View {
        if model.canImport {
            Button {
                model.planImport()
            } label: {
                Text("Import")
                    .opacity(showsWait ? 0 : 1)
                    .overlay {
                        if showsWait { ProgressView().controlSize(.small) }
                    }
            }
            .buttonStyle(.borderedProminent)
            .onAccentLabel()
            .help(showsWait ? "Checking \(model.library.destination.phrase)" : "Shows a summary of the import before anything happens")
            .accessibilityLabel("Import")
            .accessibilityValue(showsWait ? "Checking \(model.library.destination.phrase)" : model.importSummary)
            .task(id: model.isPlanning) {
                guard model.isPlanning else {
                    showsWait = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { showsWait = model.isPlanning }
            }
        } else {
            // A disabled prominent button still looks pressable.
            Button("Import") {}
                .disabled(true)
                .help(model.isImportingPicks ? "These shots are being imported" : model.importer.isBusy ? "A card is being imported" : "Nothing to import")
        }
    }
}
