// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// When Takeup asks for a tip, and on the iPhone and iPad for a rating: under an import that has just
/// finished, and seldom. The two are never asked for over the same import.
@Observable
final class SupportAsk {
    static let shared = SupportAsk()

    struct State: Codable, Equatable {
        var imports = 0
        /// The import the tip is asked for under, for the rest of the day it finished.
        var askedUnder: UUID?
        var asked: Date?
        var askedVersion: String?
        var tipped: Date?
        var ratingVersion: String?
        var wantsRating = false
    }

    /// The first import a tip is asked for under. The rating comes one sooner.
    nonisolated static let firstImport = 3
    /// The least between two asks for a tip, however often Takeup is updated.
    nonisolated static let daysBetweenAsks = 30
    nonisolated static let daysQuietAfterTip = 365

    static let key = "supportAsk"

    private(set) var state: State
    @ObservationIgnored private let defaults: () -> UserDefaults
    @ObservationIgnored private let version: String

    /// `defaults` is asked each time, as sample shots have their own.
    init(defaults: @escaping () -> UserDefaults = { Sandbox.defaults },
         version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") {
        self.defaults = defaults
        self.version = version
        state = Self.load(from: defaults())
    }

    /// Asks for a tip at most once per version of Takeup, or else for a rating, once per version too.
    /// A beta asks for neither, and only counts.
    func importFinished(_ id: UUID, now: Date = .now) {
        change { state in
            state.imports += 1
            guard !AppVersion.isBeta(version) else { return }
            if state.imports >= Self.firstImport, state.askedVersion != version,
               Self.days(since: state.asked, now) >= Self.daysBetweenAsks, !Self.hasTippedLately(state, now) {
                state.askedUnder = id
                state.asked = now
                state.askedVersion = version
            } else if state.imports >= Self.firstImport - 1, state.ratingVersion != version {
                state.ratingVersion = version
                state.wantsRating = true
            }
        }
    }

    /// On the Mac, following the link is all that can be known of a tip.
    func tipped(now: Date = .now) {
        change { $0.tipped = now }
    }

    func ratingAsked() {
        change { $0.wantsRating = false }
    }

    /// Whether the tip is asked for under the imports of `day`, which are `jobs`.
    func asksUnder(_ jobs: [UUID], of day: Date, now: Date = .now) -> Bool {
        guard !AppVersion.isBeta(version), let askedUnder = state.askedUnder, jobs.contains(askedUnder) else { return false }
        return Calendar.current.isDate(day, inSameDayAs: now) && !Self.hasTippedLately(state, now)
    }

    private func change(_ change: (inout State) -> Void) {
        var state = Self.load(from: defaults())
        change(&state)
        if let data = try? JSONEncoder().encode(state) { defaults().set(data, forKey: Self.key) }
        self.state = state
    }

    private static func load(from defaults: UserDefaults) -> State {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private static func hasTippedLately(_ state: State, _ now: Date) -> Bool {
        days(since: state.tipped, now) < daysQuietAfterTip
    }

    private static func days(since date: Date?, _ now: Date) -> Int {
        guard let date else { return .max }
        return Calendar.current.dateComponents([.day], from: date, to: now).day ?? .max
    }
}
