// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

@MainActor
final class SupportAskTests {
    private let suite = "SupportAskTests-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit { UserDefaults().removePersistentDomain(forName: suite) }

    private func ask(version: String = "1.0") -> SupportAsk {
        SupportAsk(defaults: { [defaults] in defaults }, version: version)
    }

    private func day(_ days: Int) -> Date { start.addingTimeInterval(Double(days) * 86400) }

    @Test func `the rating is asked for first, then the tip under the third import`() {
        let ask = ask()
        let imports = [UUID(), UUID(), UUID()]
        ask.importFinished(imports[0], now: start)
        #expect(!ask.state.wantsRating)
        ask.importFinished(imports[1], now: start)
        #expect(ask.state.wantsRating)
        #expect(!ask.asksUnder(imports, of: start, now: start))
        ask.ratingAsked()
        ask.importFinished(imports[2], now: start)
        #expect(!ask.state.wantsRating)
        #expect(ask.asksUnder(imports, of: start, now: start))
    }

    @Test func `the tip is asked for only on the day its import finished`() {
        let ask = ask()
        let imports = (0..<3).map { _ in UUID() }
        for id in imports { ask.importFinished(id, now: start) }
        #expect(ask.asksUnder(imports, of: start, now: start))
        #expect(!ask.asksUnder(imports, of: start, now: day(1)))
        #expect(!ask.asksUnder([UUID()], of: start, now: start))
    }

    @Test func `the tip is asked for once per version, and no sooner than a month apart`() {
        for _ in 0..<3 { ask().importFinished(UUID(), now: start) }
        let same = UUID()
        ask().importFinished(same, now: day(60))
        #expect(!ask().asksUnder([same], of: day(60), now: day(60)))

        let soon = UUID()
        ask(version: "1.1").importFinished(soon, now: day(10))
        #expect(!ask().asksUnder([soon], of: day(10), now: day(10)))
        // The rating took that import, so the next has neither.
        #expect(ask().state.wantsRating)

        let later = UUID()
        ask(version: "1.1").importFinished(later, now: day(40))
        #expect(ask().asksUnder([later], of: day(40), now: day(40)))
    }

    @Test func `a beta asks for nothing under an import`() {
        let beta = ask(version: "0.1.1")
        let imports = (0..<5).map { _ in UUID() }
        for id in imports { beta.importFinished(id, now: start) }
        #expect(!beta.state.wantsRating)
        #expect(beta.state.askedUnder == nil)
        #expect(!beta.asksUnder(imports, of: start, now: start))

        // Imports during the beta count, so 1.0 asks under its first.
        let first = UUID()
        ask().importFinished(first, now: day(1))
        #expect(ask().asksUnder([first], of: day(1), now: day(1)))
        // An ask a build from before made isn't shown by a beta.
        #expect(!ask(version: "0.2").asksUnder([first], of: day(1), now: day(1)))
    }

    @Test func `a tip stops the asking for a year`() {
        let first = ask()
        let imports = (0..<3).map { _ in UUID() }
        for id in imports { first.importFinished(id, now: start) }
        first.tipped(now: start)
        #expect(!first.asksUnder(imports, of: start, now: start))

        let within = UUID()
        ask(version: "2.0").importFinished(within, now: day(300))
        #expect(!ask().asksUnder([within], of: day(300), now: day(300)))

        let after = UUID()
        ask(version: "3.0").importFinished(after, now: day(400))
        #expect(ask().asksUnder([after], of: day(400), now: day(400)))
    }
}
