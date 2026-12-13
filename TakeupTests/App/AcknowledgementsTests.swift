// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct AcknowledgementsTests {
    private let everything = [Acknowledgement.amsmb2, .libsmb2, .sentry, .sparkle]

    @Test func everyLicenceIsBundled() {
        for item in everything {
            for file in item.licenceFiles {
                #expect(Bundle.main.url(forResource: file, withExtension: "txt") != nil, "\(file).txt isn't in the app")
            }
            #expect(item.licenceText.count > 1000, "\(item.name)'s licence text is missing")
        }
    }

    /// Bumping a package in project.yml means updating its acknowledgement and licence too.
    @Test func versionsMatchTheProject() throws {
        let project = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "project.yml"), encoding: .utf8)
        for item in [Acknowledgement.amsmb2, .sentry, .sparkle] {
            guard let range = project.range(of: "\n  \(item.name):\n") else { continue }
            let entry = project[range.upperBound...].split(separator: "\n").prefix(3)
            func value(_ key: String) -> String? {
                entry.first { $0.contains("\(key):") }?.split(separator: ":").last?.trimmingCharacters(in: .whitespaces)
            }
            let pinned = value("exactVersion") ?? value("revision")
            #expect(pinned == item.version || value("revision")?.hasPrefix(item.version) == true, "project.yml pins \(item.name) at \(pinned ?? "nothing exact")")
        }
    }
}
