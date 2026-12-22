// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct BetaTests {
    @Test func `Takeup is a beta until 1.0`() {
        #expect(AppVersion.isBeta("0.1.1"))
        #expect(AppVersion.isBeta("0.9"))
        #expect(!AppVersion.isBeta("1.0"))
        #expect(!AppVersion.isBeta("1.0.1"))
        #expect(!AppVersion.isBeta("2.3"))
        // A build that can't say what it is makes no claim to be finished.
        #expect(AppVersion.isBeta("?"))
    }

    @Test func `About says Beta beside a beta's version`() {
        #expect(AppVersion.label.contains(" Beta") == AppVersion.isBeta)
        #expect(AppVersion.label.hasPrefix(AppVersion.version))
    }

    @Test func `an email to support gives the version and the device, and nothing else`() throws {
        let url = SupportInfo.emailURL
        #expect(url.scheme == "mailto")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "support@takeupapp.com")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["subject"] == "Takeup \(AppVersion.version) (\(AppVersion.build))")
        let lines = try #require(items["body"]).split(separator: "\r\n").map(String.init)
        #expect(lines == ["--"] + SupportInfo.details)
        #expect(SupportInfo.details.map { String($0.prefix { $0 != ":" }) } == ["Version", "Build", "Commit", "Device", Device.system])
        #expect(!SupportInfo.details.joined().contains(NSUserName()))
        #expect(!SupportInfo.line.contains(NSUserName()))
    }

    /// The privacy policy says each report carries a random ID made for this install.
    @Test func `the privacy manifest declares the install's ID, not linked and not for tracking`() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try #require(NSDictionary(contentsOf: url) as? [String: Any])
        let types = try #require(manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        let id = try #require(types.first { $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataTypeDeviceID" })
        #expect(id["NSPrivacyCollectedDataTypeLinked"] as? Bool == false)
        #expect(id["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
    }

    @Test func `a NAS that can't be signed in to is told what Takeup needs`() {
        #expect(DestinationProbe.noSMB(at: "nas.local", to: "list its shares")
            == "nas.local answers, but Takeup couldn't list its shares. It needs SMB 2 or later turned on there, and a user with a password.")
        #expect(DestinationProbe.signInRefused(at: "nas.local", user: "anna").contains("SMB 2 or later"))
    }
}
