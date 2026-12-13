// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The card folder the user picked. iPadOS only lets the app into a folder the user chose, and
/// only while it holds the folder's security scope; a bookmark lets it back in after a relaunch,
/// for as long as the same card stays in the reader.
@Observable
final class CardAccess {
    private(set) var card: URL?

    /// Test Mode remembers its own card, so the real app never reopens a test card or the reverse.
    static let bookmarkKey = Sandbox.isOn ? "sandboxCardBookmark" : "cardBookmark"
    /// The folder the last card was picked from, where iPadOS lists the drives plugged in.
    static let pickedFromKey = Sandbox.isOn ? "sandboxCardPickedFrom" : "cardPickedFrom"

    /// Where the folder picker starts, so the card is a tap away.
    var pickerStart: URL? {
        Sandbox.defaults.string(forKey: Self.pickedFromKey).map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// A card was picked and not closed since, so it can be opened again when it's back.
    var remembersCard: Bool {
        !SampleShots.isOn && Sandbox.defaults.data(forKey: Self.bookmarkKey) != nil
    }

    /// Why a picked card wasn't opened.
    enum Refusal: Error {
        #if TEST_MODE
        /// A real card in Test Mode, or a test card outside it; see `Sandbox.allowsPicked`.
        case wrongMode(name: String)
        #endif
        /// iPadOS couldn't read the card, as when its connection had gone bad overnight.
        case unreadable

        var title: String {
            switch self {
            #if TEST_MODE
            case .wrongMode: Sandbox.isOn ? "Test Mode only opens test cards" : "Test cards only open in Test Mode"
            #endif
            case .unreadable: "Takeup can't read this card"
            }
        }

        var message: String {
            switch self {
            #if TEST_MODE
            case .wrongMode(let name) where Sandbox.isOn:
                "“\(name)” isn't on a card whose name starts with \(Sandbox.cardPrefix). Rename the card, or turn off Test Mode in Settings."
            case .wrongMode(let name):
                "“\(name)” is a test card, so it can't be imported for real. Turn on Test Mode in Settings to use it."
            #endif
            case .unreadable:
                "\(Device.system) can't read what's on it right now. Unplug the card reader, plug it back in, and choose the card again."
            }
        }
    }

    /// While a picked card is being opened, so the card remembered from last time isn't opened
    /// under it.
    private var isOpening = false

    /// Holds `url` open, letting go of the card before it.
    func use(_ url: URL) async throws(Refusal) {
        isOpening = true
        defer { isOpening = false }
        try await open(url)
        // The card before it is let go of by now, so opening nothing has to be said.
        guard card != nil || SampleShots.isOn else { throw .unreadable }
    }

    private func open(_ url: URL) async throws(Refusal) {
        release()
        guard !SampleShots.isOn else { return }
        guard url.startAccessingSecurityScopedResource() else {
            ActivityLog.problem("card", "\(public: Device.system) didn't let Takeup into \(url.lastPathComponent)")
            return
        }
        do {
            // A card whose connection had gone bad listed as empty in Files, and asking for its
            // folder's properties failed.
            _ = try url.resourceValues(forKeys: [.isDirectoryKey])
            _ = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        } catch {
            url.stopAccessingSecurityScopedResource()
            ActivityLog.problem("card", "Couldn't read the card at \(url.path(percentEncoded: false)): \(error)")
            throw .unreadable
        }
        let name = await Self.waitForName(of: url)
        #if TEST_MODE
        guard Sandbox.allowsPicked(url) else {
            url.stopAccessingSecurityScopedResource()
            ActivityLog.problem("card", Sandbox.isOn
                ? "Test Mode only opens cards named \(public: Sandbox.cardPrefix)…, so \(name) wasn't opened"
                : "\(name) is a test card, which only opens in Test Mode")
            throw .wrongMode(name: name)
        }
        #endif
        card = url
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            Sandbox.defaults.set(bookmark, forKey: Self.bookmarkKey)
            Sandbox.defaults.set(url.deletingLastPathComponent().path(percentEncoded: false), forKey: Self.pickedFromKey)
        } catch {
            ActivityLog.note("card", "Couldn't remember \(name) for next time: \(localized: error)")
        }
        ActivityLog.note("card", "Opened \(name) from the folder picker")
    }

    /// Just after a card was picked, iPadOS gave its folder's identifier as its name, and a test
    /// card was refused in Test Mode (iPadOS 27.2); it had the name a while later. The drive's
    /// own name doesn't stand in: it was the drive iPadOS keeps every card's folder on,
    /// `LiveFiles`.
    private static func waitForName(of url: URL) async -> String {
        guard UUID(uuidString: url.lastPathComponent) != nil else { return CardScanner.name(of: url) }
        let started = ContinuousClock.now
        while started.duration(to: .now) < .seconds(3) {
            let name = CardScanner.name(of: url)
            if name != url.lastPathComponent {
                let waited = started.duration(to: .now)
                if waited > .milliseconds(100) { ActivityLog.note("card", "\(public: Device.system) named \(name) after \(waited.formattedSeconds)") }
                return name
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let keys: [URLResourceKey] = [.localizedNameKey, .nameKey, .volumeNameKey, .volumeLocalizedNameKey, .isVolumeKey]
        let described: String
        do {
            let values = try url.resourceValues(forKeys: Set(keys)).allValues
            described = keys.map { "\($0.rawValue)=\(values[$0].map { String(describing: $0) } ?? "nil")" }.joined(separator: ", ")
        } catch {
            described = String(describing: error)
        }
        ActivityLog.problem("card", "\(public: Device.system) gave no name for \(url.path(percentEncoded: false)) within 3 sec: \(described); shown in Files as \(FileManager.default.displayName(atPath: url.path(percentEncoded: false)))")
        return url.lastPathComponent
    }

    /// The card picked last time, if it's in the reader. Asked again and again while no card is
    /// open, `quietly` logs only finding it.
    func restore(quietly: Bool = false) async -> URL? {
        guard !SampleShots.isOn, let bookmark = Sandbox.defaults.data(forKey: Self.bookmarkKey) else { return nil }
        guard let (url, stale) = await Self.resolve(bookmark) else {
            if !quietly { ActivityLog.note("card", "The card picked last time isn't in the reader") }
            return nil
        }
        // Picked or closed meanwhile.
        guard card == nil, !isOpening, Sandbox.defaults.data(forKey: Self.bookmarkKey) == bookmark else { return nil }
        guard url.startAccessingSecurityScopedResource() else {
            if !quietly { ActivityLog.note("card", "\(public: Device.system) didn't let Takeup back into \(url.lastPathComponent), the card picked last time") }
            return nil
        }
        guard Sandbox.allowsPicked(url), url.fileExists else {
            url.stopAccessingSecurityScopedResource()
            if quietly { return nil }
            ActivityLog.note("card", "Didn't reopen \(CardScanner.name(of: url)), the card picked last time: \(url.fileExists ? "it isn't allowed in this mode" : "it's no longer in the reader")")
            return nil
        }
        card = url
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            Sandbox.defaults.set(fresh, forKey: Self.bookmarkKey)
        }
        ActivityLog.note("card", "Opened \(CardScanner.name(of: url)) again from last time\(stale ? " (its bookmark was renewed)" : "")")
        return url
    }

    /// Off the main actor, as a drive that's gone can be slow to answer.
    @concurrent
    private static func resolve(_ bookmark: Data) async -> (url: URL, stale: Bool)? {
        Bookmark.resolve(bookmark).map { ($0.url, $0.isStale) }
    }

    func release() {
        card?.stopAccessingSecurityScopedResource()
        card = nil
    }

    /// Lets go of the card and forgets it, so it isn't opened again when it's next in.
    func close() {
        release()
        Sandbox.defaults.removeObject(forKey: Self.bookmarkKey)
    }
}
