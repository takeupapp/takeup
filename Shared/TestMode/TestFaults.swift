// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if TEST_MODE
import Foundation
import Synchronization

/// Things made to go wrong in Test Mode, to see what Takeup does about them. They're forgotten when it quits.
@Observable
final class TestFaults {
    static let shared = TestFaults()

    nonisolated enum Card: String, CaseIterable, Identifiable, Sendable {
        case unreadable, pulled
        var id: Self { self }
        var title: String {
            switch self {
            case .unreadable: "Some files can't be read"
            case .pulled: "Pulled out while copying"
            }
        }
    }

    nonisolated enum Place: String, CaseIterable, Identifiable, Sendable {
        case away, full, refused, damaged
        var id: Self { self }
        var title: String {
            switch self {
            case .away: "Vanishes partway"
            case .full: "Fills up partway"
            case .refused: "Wrong password"
            case .damaged: "Files arrive damaged"
            }
        }
    }

    nonisolated struct State: Equatable, Sendable {
        var card: Card?
        var place: Place?
        var isSlow = false
        var refusesPhotos = false
        /// How many more files are let through before what happens partway.
        var filesLeft = TestFaults.filesFirst
    }

    nonisolated static let filesFirst = 3

    private(set) var state = State()

    var card: Card? {
        get { state.card }
        set { change { $0.card = newValue } }
    }
    var place: Place? {
        get { state.place }
        set { change { $0.place = newValue } }
    }
    var isSlow: Bool {
        get { state.isSlow }
        set { change { $0.isSlow = newValue } }
    }
    var refusesPhotos: Bool {
        get { state.refusesPhotos }
        set { change { $0.refusesPhotos = newValue } }
    }

    /// What's on, in a few words each.
    var titles: [String] { [state.card?.title, state.place?.title, state.isSlow ? "Everything is slow" : nil, state.refusesPhotos ? "Photos refuses access" : nil].compactMap(\.self) }

    /// Called once something has changed, as what was stopped may go on.
    @ObservationIgnored var onChange: () -> Void = {}

    func clear() { change { $0 = State() } }

    private func change(_ change: (inout State) -> Void) {
        change(&state)
        state.filesLeft = Self.filesFirst
        let state = state
        Self.current.withLock { $0 = state }
        onChange()
    }

    nonisolated private static let current = Mutex(State())

    /// Sample shots are left alone, as they can be on with Test Mode behind them.
    nonisolated static var now: State { TestFiles.mayBeRemoved && !SampleShots.isOn ? current.withLock(\.self) : State() }

    /// Whether it's time for what happens partway, having let this file through if not.
    nonisolated private static func isPartway() -> Bool {
        current.withLock {
            if $0.filesLeft == 0 { return true }
            $0.filesLeft -= 1
            return false
        }
    }

    // MARK: The card

    /// `Importer.copyFile(_:to:progress:)`, unless something is to go wrong.
    nonisolated static func copyFile(_ source: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> String {
        let now = now
        if now.isSlow { try await Task.sleep(for: .milliseconds(400)) }
        switch now.card {
        case .unreadable where isUnreadable(source.lastPathComponent): throw FileTransfer.Unreadable(underlying: POSIXError(.EIO))
        // What's read after this fails as it would from any card that's gone.
        case .pulled: if isPartway() { await pullCard(holding: source) }
        default: break
        }
        return try await Importer.copyFile(source, to: destination, progress: progress)
    }

    /// Always the same ones, so trying again doesn't help.
    nonisolated static func isUnreadable(_ name: String) -> Bool {
        name.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0xFFFF } % 5 == 0
    }

    private static func pullCard(holding file: URL) async {
        let cards = TestCards.shared
        await cards.refresh()
        guard let card = cards.cards.first(where: { $0.url.map(file.isInside) ?? false }) else { return }
        // Put in again, it's copied from as before until it's pulled out again.
        current.withLock { $0.filesLeft = filesFirst }
        await cards.pull(card.contents)
    }

    // MARK: The destination

    nonisolated static var isAway: Bool {
        let now = now
        return now.place == .away && now.filesLeft == 0
    }

    /// Before anything is asked of the destination.
    nonisolated static func asking() throws {
        if isAway { throw UploadProblem.NotConnected() }
        if now.place == .refused { throw Refused() }
    }

    /// Before a file is sent there. Returns where its progress goes from then on, if it was shown already.
    nonisolated static func sending(_ name: String, size: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws -> @Sendable (Int64) -> Void {
        try asking()
        switch now.place {
        case .away: if isPartway() { throw UploadProblem.NotConnected() }
        case .full: if isPartway() { throw POSIXError(.ENOSPC) }
        case .damaged: throw FileTransfer.Failure.mismatch(name)
        case .refused, nil: break
        }
        guard now.isSlow else { return progress }
        let steps: Int64 = 10
        for step in 0..<steps {
            try await Task.sleep(for: .milliseconds(100))
            progress(size * (step + 1) / steps - size * step / steps)
        }
        return { _ in }
    }

    /// Before a test file is removed from there.
    nonisolated static func removing() async throws {
        try asking()
        if now.place == .away, isPartway() { throw UploadProblem.NotConnected() }
        if now.isSlow { try await Task.sleep(for: .milliseconds(400)) }
    }

    struct Refused: NeedsUser {
        var errorDescription: String? { "The NAS didn't accept the user name and password. Check them in Settings." }
    }
}
#endif
