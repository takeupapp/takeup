// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreLocation
#if os(macOS)
import CoreWLAN
#else
import NetworkExtension
#endif

/// The Wi-Fi network this device is on, which decides how the NAS is reached (see
/// `NASSettings.addresses(on:)`). It's only named to apps with location access, which on the iPad
/// must be precise.
nonisolated enum WiFi {
    enum Network: Equatable, Sendable {
        case named(String)
        /// Not on Wi-Fi.
        case none
        /// The network can't be told.
        case unknown
    }

    static func current() async -> Network {
        guard await LocationAccess.shared.isGranted else { return .unknown }
        #if os(macOS)
        return CWWiFiClient.shared().interface()?.ssid().map(Network.named) ?? .none
        #else
        // Also nil while Takeup is in the background, so it doesn't mean there's no Wi-Fi.
        return await NEHotspotNetwork.fetchCurrent().map { .named($0.ssid) } ?? .unknown
        #endif
    }
}

/// Location access, asked for only so the Wi-Fi network can be named.
final class LocationAccess: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAccess()

    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<Void, Never>] = []

    override private init() {
        super.init()
        manager.delegate = self
    }

    var isGranted: Bool {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            #if os(macOS)
            true
            #else
            manager.accuracyAuthorization == .fullAccuracy
            #endif
        default: false
        }
    }

    /// Asks, if the user hasn't been asked before, and waits for the answer.
    func request() async {
        guard manager.authorizationStatus == .notDetermined else { return }
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let answered = manager.authorizationStatus != .notDetermined
        MainActor.assumeIsolated {
            guard answered else { return }
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }
}
