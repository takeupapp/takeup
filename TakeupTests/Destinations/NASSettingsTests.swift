// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct NASSettingsTests {
    @Test func savesTidiedAndReadsBack() throws {
        let defaults = try UserDefaults.forTesting()
        var settings = NASSettings()
        settings.homeAddress = " nas.local "
        settings.share = "/Photos/"
        settings.importFolder = "Camera/"
        settings.testShare = "Test"
        Destination(smb: settings).save(to: defaults)

        let saved = Destination.saved(in: defaults).smb
        #expect(saved.homeAddress == "nas.local")
        #expect(saved.share == "Photos")
        #expect(saved.importFolder == "Camera")
        #expect(saved.share(testMode: true) == "Test")
    }

    @Test func defaultsWhenNothingSaved() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(NASSettings.saved(in: defaults) == NASSettings())
    }

    /// No one's own NAS stands in for a setting that was never made.
    @Test func theDefaultsAreUnset() {
        let settings = NASSettings()
        #expect([settings.homeAddress, settings.awayAddress, settings.share, settings.testShare, settings.user, settings.importFolder, settings.homeNetwork].allSatisfy { $0.isEmpty })
    }

    @Test func theHomeWiFiPicksTheHomeAddressAndAnyOtherTheAwayOne() {
        var settings = NASSettings()
        settings.homeAddress = "nas.local"
        settings.awayAddress = "nas"
        settings.homeNetwork = "Home"
        #expect(settings.addresses(on: .named("Home")) == ["nas.local", "nas"])
        #expect(settings.addresses(on: .named("Café")) == ["nas", "nas.local"])
        // Off Wi-Fi, a Mac is taken to be wired in at home and an iPad to be out on mobile data.
        #if os(macOS)
        #expect(settings.addresses(on: .none) == ["nas.local", "nas"])
        #else
        #expect(settings.addresses(on: .none) == ["nas", "nas.local"])
        #endif
        #expect(settings.addresses(on: .unknown) == ["nas.local", "nas"])
        settings.homeNetwork = ""
        #expect(settings.addresses(on: .named("Café")) == ["nas.local", "nas"])
    }

    /// Before 29 Nov 2026 the addresses were saved as `host` and `tailscaleHost`. With empty
    /// defaults, dropping them would leave such a setting with no address at all.
    @Test func addressesSavedUnderTheirOldNamesStillLoad() throws {
        let old = #"{"host":"nas.local","tailscaleHost":"100.1.2.3","share":"Photos","testShare":"Test","user":"me","importFolder":"Camera"}"#
        let settings = try JSONDecoder().decode(NASSettings.self, from: Data(old.utf8))
        #expect(settings.share == "Photos")
        #expect(settings.user == "me")
        #expect(settings.homeAddress == "nas.local")
        #expect(settings.awayAddress == "100.1.2.3")
        #expect(Destination(smb: settings).isConfigured)
    }

    @Test func theNewNamesWinOverTheOld() throws {
        let both = #"{"host":"old.local","homeAddress":"new.local","awayAddress":"","share":"Photos"}"#
        let settings = try JSONDecoder().decode(NASSettings.self, from: Data(both.utf8))
        #expect(settings.homeAddress == "new.local")
        #expect(settings.awayAddress == "")
    }

    @Test func showsTheFullAddress() {
        var settings = NASSettings()
        settings.share = "Media"
        settings.testShare = "Test"
        settings.user = "anna"
        settings.importFolder = "Camera"
        #expect(settings.url(address: "nas.local", testMode: false) == "smb://anna@nas.local/Media/Camera")
        #expect(settings.url(address: "nas", testMode: true) == "smb://anna@nas/Test/Camera")
        #expect(settings.serverURL(address: "nas.local") == "smb://anna@nas.local")
        settings.user = ""
        settings.importFolder = ""
        #expect(settings.url(address: "nas.local", testMode: false) == "smb://nas.local/Media")
    }
}
