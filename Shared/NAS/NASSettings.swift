// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A NAS share and how to reach it, as set in Settings: an SMB `Destination`'s own settings.
nonisolated struct NASSettings: Codable, Equatable, Sendable {
    /// The Wi-Fi network at home, where `homeAddress` reaches the NAS. Empty until chosen.
    var homeNetwork = ""
    /// The NAS's address on the home network, e.g. `DiskStation.local`.
    var homeAddress = ""
    /// How the NAS is reached on any other network, e.g. its Tailscale name.
    var awayAddress = ""
    var share = ""
    /// Test Mode's stand-in for `share`.
    var testShare = ""
    #if TEST_MODE
    /// Has Test Mode keep to its folder in the import folder (`Destination.testFolder`) though there's a test share.
    var prefersTestFolder: Bool {
        get { skipsTestShare ?? false }
        set { skipsTestShare = newValue ? true : nil }
    }
    private var skipsTestShare: Bool?
    #endif
    var user = ""
    /// Where imported shots go, relative to the share; empty for the share itself.
    var importFolder = ""

    static let key = "nasSettings"

    init() {}

    /// The names `homeAddress` and `awayAddress` were saved under before 29 Nov 2026.
    private enum LegacyKeys: String, CodingKey {
        case host, tailscaleHost
    }

    /// Missing values keep their defaults, so settings saved before a value existed still load.
    /// The defaults are empty, so a value saved under an older name is read under that name.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let defaults = NASSettings()
        func value(_ key: CodingKeys, _ fallback: String) throws -> String {
            try container.decodeIfPresent(String.self, forKey: key) ?? fallback
        }
        homeNetwork = try value(.homeNetwork, defaults.homeNetwork)
        homeAddress = try value(.homeAddress, legacy.decodeIfPresent(String.self, forKey: .host) ?? defaults.homeAddress)
        awayAddress = try value(.awayAddress, legacy.decodeIfPresent(String.self, forKey: .tailscaleHost) ?? defaults.awayAddress)
        share = try value(.share, defaults.share)
        testShare = try value(.testShare, defaults.testShare)
        #if TEST_MODE
        skipsTestShare = try container.decodeIfPresent(Bool.self, forKey: .skipsTestShare)
        #endif
        user = try value(.user, defaults.user)
        importFolder = try value(.importFolder, defaults.importFolder)
    }

    /// As saved before `Destination` held them; see `Destination.saved(in:)`.
    static func saved(in defaults: UserDefaults = Sandbox.defaults) -> NASSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(NASSettings.self, from: $0) } ?? NASSettings()
    }

    /// Without stray spaces, and with folders given without leading or trailing slashes.
    var trimmed: NASSettings {
        func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func folder(_ text: String) -> String { clean(text).trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
        var copy = self
        copy.homeNetwork = clean(homeNetwork)
        copy.homeAddress = clean(homeAddress)
        copy.awayAddress = clean(awayAddress)
        copy.share = folder(share)
        copy.testShare = folder(testShare)
        copy.user = clean(user)
        copy.importFolder = folder(importFolder)
        return copy
    }

    /// The share imports go to. Where Test Mode has none of its own, it's the real one, in which it only ever
    /// uses its folder.
    func share(testMode: Bool) -> String {
        #if TEST_MODE
        if testMode, usesTestShare { return testShare }
        #endif
        return share
    }

    #if TEST_MODE
    /// The real share given as the test share is no test share. SMB ignores the case of names.
    var hasTestShare: Bool {
        let test = trimmed.testShare
        return !test.isEmpty && test.caseInsensitiveCompare(trimmed.share) != .orderedSame
    }
    var usesTestShare: Bool { hasTestShare && !prefersTestFolder }
    #endif

    /// The NAS's addresses to try, best first, on `network`: the home address on the home Wi-Fi,
    /// the away address anywhere else. Where the network can't be told, home comes first, as
    /// also before a home network is chosen.
    func addresses(on network: WiFi.Network) -> [String] {
        let away = switch network {
        case .named(let name): !homeNetwork.isEmpty && name != homeNetwork
        case .none: !homeNetwork.isEmpty && !Self.isHomeOffWiFi
        case .unknown: false
        }
        return (away ? [awayAddress, homeAddress] : [homeAddress, awayAddress]).filter { !$0.isEmpty }
    }

    /// A Mac off Wi-Fi is most likely on a cable at home, where an iPad is on mobile data.
    #if os(macOS)
    static let isHomeOffWiFi = true
    #else
    static let isHomeOffWiFi = false
    #endif

    /// The NAS itself, by its home address where it has one.
    var server: String { homeAddress.isEmpty ? awayAddress : homeAddress }

    /// The share to mount, e.g. `smb://anna@DiskStation.local/Photos`.
    func shareURL(address: String, testMode: Bool) -> String {
        smbURL(address: address, path: share(testMode: testMode))
    }

    /// The import folder, e.g. `smb://anna@DiskStation.local/Photos/Imports`.
    func url(address: String, testMode: Bool) -> String {
        smbURL(address: address, path: importFolder.isEmpty ? share(testMode: testMode) : "\(share(testMode: testMode))/\(importFolder)")
    }

    /// The server alone, e.g. `smb://anna@DiskStation.local`, which the Mac mounts to have Finder
    /// sign in and offer the shares.
    func serverURL(address: String) -> String {
        smbURL(address: address, path: "")
    }

    private func smbURL(address: String, path: String) -> String {
        let user = user.isEmpty ? "" : "\(user.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? user)@"
        let path = path.isEmpty ? "" : "/\(path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path)"
        return "smb://\(user)\(SMBMount.Server.inURL(address))\(path)"
    }
}
