// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Holds the model the windows work with, and swaps it for a new one when sample shots are entered
/// or left, or Takeup is reset. The views are rebuilt with it, as if the app had been relaunched.
@Observable
final class AppHost {
    private(set) var model: AppModel
    /// While what was working is stopped and the next model made.
    private(set) var isSwitching = false
    /// Why sample shots couldn't be opened.
    var problem: String?

    @ObservationIgnored private let configure: (AppModel) -> Void

    /// `configure` sets up each model for the platform before it's used.
    init(configure: @escaping (AppModel) -> Void = { _ in }) {
        SampleShots.removeLeftovers()
        self.configure = configure
        model = AppModel()
        configure(model)
    }

    /// Not while anything is being imported or uploaded, which would have to be broken off.
    var canTrySampleShots: Bool {
        !SampleShots.isOn && !model.importer.isBusy && model.importer.pendingJobs.isEmpty && !model.importer.waitsToErase
    }

    func trySampleShots() async {
        guard canTrySampleShots else { return }
        await switchTo { try await SampleShots.makeVisit() }
    }

    /// A fresh sample card, an empty history and the settings as they were at first.
    func startOver() async {
        guard SampleShots.isOn else { return }
        await switchTo { try await SampleShots.makeVisit() }
    }

    /// Back to the app proper, which shows setup again as it's still to be done.
    func leaveSampleShots() async {
        guard SampleShots.isOn else { return }
        await switchTo { nil }
    }

    /// Puts this device's settings back as they were at first, which shows setup again. Imports,
    /// rejects and what other devices share stay.
    func reset() async {
        guard !SampleShots.isOn, !isSwitching, model.resetBlockedReason == nil else { return }
        isSwitching = true
        defer { isSwitching = false }
        await model.retire()
        #if os(macOS)
        if CardWaiting.shared.isOn { CardWaiting.shared.set(false) }
        #endif
        // Without waiting for anything from here on, or the old model could save its settings again.
        model.destinations.passwords.removeAll()
        NAS.store.disconnect()
        Destination.reset()
        NASSync.reset()
        for key in Self.resetKeys { Sandbox.defaults.removeObject(forKey: key) }
        // Has the destination in use read again.
        SampleShots.set(nil)
        renewModel()
        ActivityLog.note("app", "Reset Takeup's settings")
    }

    private static let resetKeys: [String] = {
        var keys = [EraseMode.key, ImportsPanel.isShownKey]
        #if os(iOS)
        keys += [CardAccess.bookmarkKey, CardAccess.pickedFromKey]
        #else
        keys.append(SettingsView.paneKey)
        #endif
        return keys
    }()

    private func renewModel() {
        let model = AppModel()
        configure(model)
        self.model = model
        model.importer.startWorking()
    }

    private func switchTo(_ next: () async throws -> SampleShots.Visit?) async {
        guard !isSwitching else { return }
        isSwitching = true
        problem = nil
        defer { isSwitching = false }
        let visit: SampleShots.Visit?
        do {
            visit = try await next()
        } catch {
            ActivityLog.problem("app", "Couldn't make the sample card: \(error)")
            problem = "Takeup couldn't make the sample card. Check that this \(Device.name) has free space."
            return
        }
        await model.retire()
        let previous = SampleShots.visit
        if visit != nil { SampleShots.resetDefaults() }
        SampleShots.set(visit)
        renewModel()
        if let previous { SampleShots.remove(previous) }
        ActivityLog.note("app", visit == nil ? "Left sample shots" : "Opened sample shots: until they're left, everything here is about the sample card and a folder standing in for the NAS")
    }
}
