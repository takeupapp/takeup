import SwiftUI

struct StatusBar: View {
    let session: CardSession
    let library: NASIndex
    let importer: Importer
    @AppStorage(ImportsPanel.isShownKey) private var showsImports = false

    var body: some View {
        HStack(spacing: 14) {
            #if TEST_MODE
            if Sandbox.isOn, !SampleShots.isOn {
                Text(Sandbox.isTestMode ? "TEST MODE" : "SANDBOX").font(.caption.weight(.bold)).foregroundStyle(.paper)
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
            }
            Spacer()
            if session.source != nil { hint }
        }
        .font(.detail)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// Gives way to the rest where there isn't room for it.
    private var hint: some View {
        ViewThatFits(in: .horizontal) {
            #if os(macOS)
            if session.past == nil {
                if session.burst(of: session.focusedID) != nil {
                    Text("X reject or un-reject · B keep only this in the burst · Space full screen")
                }
                Text("X reject or un-reject · Space full screen")
            } else {
                Text("Pick rejects to upload them · Space full screen")
            }
            #else
            Text(session.past == nil
                 ? "Tap to view · Touch and hold to reject"
                 : "Select rejects to upload them")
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
        if session.isCheckingNAS {
            Label("Checking the card against \(library.destination.phrase)", systemImage: "arrow.triangle.2.circlepath")
        } else {
            libraryStatus
        }
    }

    @ViewBuilder
    private var libraryStatus: some View {
        switch library.status {
        case .refreshing:
            Label("Updating the index of \(library.destination.phrase)", systemImage: "arrow.triangle.2.circlepath")
        case .ready:
            Label("\(library.destination.displayName) connected", systemImage: "circle.fill").foregroundStyle(.fern)
        case .notConnected:
            Label("\(library.destination.displayName) not connected", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.marigold)
        case .idle:
            Label(updatedText.map { "\(library.destination.displayName) index from \($0)" } ?? "\(library.destination.displayName) not checked yet", systemImage: "circle")
        }
    }

    @ViewBuilder
    private var copyAheadStatus: some View {
        let copyAhead = CopyAhead.shared
        switch copyAhead.state {
        case .copying:
            Label("Copying to this \(Device.name) \(Int(copyAhead.progress * 100))%", systemImage: "arrow.down.circle")
                .help("Copied while you sort, so Import doesn't have to wait for the card")
        case .done where copyAhead.totalBytes > 0:
            Label("Copied to this \(Device.name)", systemImage: "checkmark.circle")
                .help("Import won't need to read the card")
        case .outOfRoom:
            Label("Low on space, copying stopped", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.marigold)
                .help("Copying ahead stops with \(CopyAhead.freeSpaceFloor.formatted(.byteCount(style: .file))) left free on this \(Device.name). Import copies the rest, if there's room.")
        case .idle, .done:
            EmptyView()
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
