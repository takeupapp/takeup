// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Network
import Synchronization
import Testing
@testable import Takeup

struct NASAddressTests {
    /// Accepts connections at `host` on this device and never answers.
    final class Listener: Sendable {
        let port: UInt16
        private let listener: NWListener
        private let connections = Mutex<[NWConnection]>([])

        init(at host: NWEndpoint.Host) async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            port = await withCheckedContinuation { (continuation: CheckedContinuation<UInt16, Never>) in
                let once = ResumeOnce(continuation)
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.resume(returning: listener.port?.rawValue ?? 0)
                    case .failed, .waiting: once.resume(returning: 0)
                    default: break
                    }
                }
                listener.newConnectionHandler = { _ in }
                listener.start(queue: .global())
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.connections.withLock { $0.append(connection) }
                connection.start(queue: .global())
            }
        }

        deinit { listener.cancel() }

        var accepted: Int { connections.withLock { $0.count } }
    }

    /// Each is what's there while an address is being typed.
    @Test(arguments: ["", ":", "::", ":445", "[", "[fe80", "nas:x", "nas:99999", "me@nas", "nas/Photos"])
    func anAddressHalfTypedReachesNothing(address: String) async {
        #expect(await !NAS.isReachable(address))
    }

    @Test func anIPv4AddressIsReached() async throws {
        let listener = try await Listener(at: "127.0.0.1")
        #expect(await NAS.isReachable("127.0.0.1:\(listener.port)"))
    }

    @Test func anIPv6AddressIsReached() async throws {
        let listener = try await Listener(at: "::1")
        #expect(await NAS.isReachable("[::1]:\(listener.port)"))
    }

    @Test func addressesAreReadAsHostAndPort() throws {
        func parts(_ address: String) -> [String]? {
            SMBMount.Server.url(address: address).map { [$0.host(percentEncoded: false) ?? "", $0.port.map(String.init) ?? ""] }
        }
        #expect(parts("nas.local") == ["nas.local", ""])
        #expect(parts("nas:4450") == ["nas", "4450"])
        #expect(parts("fd7a:115c:a1e0::1") == ["fd7a:115c:a1e0::1", ""])
        #expect(parts("[fe80::1]") == ["fe80::1", ""])
        #expect(parts("[fe80::1]:4450") == ["fe80::1", "4450"])
        #expect(parts("fe80::1%en0") == ["fe80::1%en0", ""])
        #expect(parts(":") == nil)
    }

    @Test func anIPv6AddressGoesInBracketsInAURL() {
        var settings = NASSettings()
        settings.user = "anna"
        settings.share = "Media"
        #expect(settings.shareURL(address: "fe80::1", testMode: false) == "smb://anna@[fe80::1]/Media")
        #expect(settings.shareURL(address: "[fe80::1]:4450", testMode: false) == "smb://anna@[fe80::1]:4450/Media")
    }

    #if os(iOS)
    @Test func theIPadSignsInAtAnIPv6Address() async throws {
        let listener = try await Listener(at: "::1")
        let address = "[::1]:\(listener.port)"
        let nas = SMBNAS(addresses: { [address] }, share: "Media", user: "test", password: "test", stallLimit: .seconds(2))
        await #expect(throws: (any Error).self) { try await nas.connect() }
        // One to see whether it answers, and one to sign in.
        #expect(listener.accepted == 2)
    }
    #endif
}
