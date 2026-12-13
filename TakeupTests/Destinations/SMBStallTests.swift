// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#if os(iOS)
import Foundation
import Network
import Synchronization
import Testing
@testable import Takeup

/// A NAS that drops mid-use keeps its connection open and stops answering.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SMBStallTests {
    /// Accepts connections and never answers.
    final class SilentServer: Sendable {
        let listener: NWListener
        private let accepted = Mutex<[NWConnection]>([])

        init() async throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accepted.withLock { $0.append(connection) }
                connection.start(queue: .global())
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let once = ResumeOnce(continuation)
                listener.stateUpdateHandler = { if case .ready = $0 { once.resume(returning: ()) } }
                listener.start(queue: .global())
            }
        }

        deinit { listener.cancel() }

        var address: String { "127.0.0.1:\(listener.port!.rawValue)" }

        func nas() -> SMBNAS {
            SMBNAS(addresses: { [address] in [address] }, share: "Media", user: "test", password: "test", stallLimit: .seconds(3))
        }
    }

    /// The longest the main actor went without running anything while `work` ran.
    @MainActor
    private func longestHang(during work: () async -> Void) async -> Duration {
        var longest = Duration.zero
        var last = ContinuousClock.now
        func tick() {
            longest = max(longest, .now - last)
            last = .now
        }
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                tick()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        await work()
        // Letting go of the connection can come just after.
        try? await Task.sleep(for: .milliseconds(200))
        tick()
        ticker.cancel()
        return longest
    }

    @Test @MainActor func aStalledNASLeavesTheMainActorFree() async throws {
        let server = try await SilentServer()
        let nas = server.nas()
        let hang = await longestHang {
            await #expect(throws: (any Error).self) { try await nas.connect() }
        }
        #expect(hang < .seconds(1.5), "The main actor was stuck for \(hang)")
    }

    @Test @MainActor func requestsWaitingOnAStalledNASFailTogether() async throws {
        let server = try await SilentServer()
        let nas = server.nas()
        let started = ContinuousClock.now
        let found = await Concurrently.map(Array(0..<100)) { (try? await nas.item(at: "\($0)")) != nil }
        #expect(!found.contains(true))
        // One attempt, not a hundred one after another.
        #expect(.now - started < .seconds(10))
    }
}
#endif
