// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization
import Testing
@testable import Takeup

struct MatchingTests {
    @Test func theSampleChangesWithTheMiddleOfTheFile() throws {
        let root = URL.testFolder.appending(path: "sample-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var bytes = Data.counting(5_000_000)
        let a = root.appending(path: "a"), b = root.appending(path: "b"), c = root.appending(path: "c")
        try bytes.write(to: a)
        try bytes.write(to: b)
        bytes[2_500_000] ^= 0xFF
        try bytes.write(to: c)
        #expect(try FileTransfer.sample(of: a) == FileTransfer.sample(of: b))
        #expect(try FileTransfer.sample(of: a) != FileTransfer.sample(of: c))
    }

    @Test func aSmallFileIsSampledWhole() throws {
        let root = URL.testFolder.appending(path: "sample-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appending(path: "a"), b = root.appending(path: "b")
        try Data(repeating: 1, count: 1000).write(to: a)
        try Data(repeating: 2, count: 1000).write(to: b)
        #expect(try FileTransfer.sample(of: a) != FileTransfer.sample(of: b))
    }
}

struct UploadProblemTests {
    @Test func aLostConnectionIsWaitedOut() {
        let wrapped = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOTCONN) as NSError])
        #expect(UploadProblem.classify(wrapped, at: Destination()) == .waiting(for: Destination()))
        #expect(UploadProblem.classify(UploadProblem.NotConnected(), at: Destination()) == .waiting(for: Destination()))
    }

    /// The iPad's SMB library gives both as `EPERM`.
    @Test func aDroppedConnectionIsNotTakenForAMissingPermission() async throws {
        let destination = Destination()
        let dropped = NAS.Target(destination: destination, key: "dropped", store: UnsetNAS())
        #expect(await UploadProblem.classify(POSIXError(.EPERM), at: dropped) == .waiting(for: destination))
        let connected = NAS.Target(destination: destination, key: "connected", store: MountedNAS(root: URL.testFolder))
        #expect(await UploadProblem.classify(POSIXError(.EPERM), at: connected) == .needsAttention(destination.notAllowedMessage))
    }

    @Test func theWholeShareIsNotCalledAFolder() {
        var destination = Destination()
        destination.smb.importFolder = "Camera"
        #expect(destination.notAllowedMessage.contains("the Camera folder on the NAS"))
        destination.smb.importFolder = ""
        #expect(destination.notAllowedMessage.contains("write to the NAS."))
    }

    @Test func aFullNASNeedsTheUser() {
        guard case .needsAttention = UploadProblem.classify(POSIXError(.ENOSPC), at: Destination()) else {
            Issue.record("Expected needsAttention")
            return
        }
    }

    @Test func anythingElseIsReportedAsItCame() {
        let error = NSError(domain: "Test", code: 7, userInfo: [NSLocalizedDescriptionKey: "Odd"])
        #expect(UploadProblem.classify(error, at: Destination()) == .unexpected("Odd (Test 7)"))
    }
}

struct DeadlineTests {
    @Test func aSlowTaskIsGivenUpOnButAQuickOneIsNot() async {
        let slow = Task { () -> Int in
            try? await Task.sleep(for: .seconds(5))
            return 1
        }
        let quick = Task { 2 }
        #expect(await Concurrently.value(of: slow, within: .milliseconds(100)) == nil)
        #expect(await Concurrently.value(of: quick, within: .seconds(5)) == 2)
        slow.cancel()
    }

    @Test func workThatKeepsCheckingInRunsPastTheStallLimit() async throws {
        // Checking in every 50 ms against a 1 s limit leaves room for the test run's other work
        // to hold up a check-in, which a 200 ms limit didn't; 1.5 s in all still outlasts it.
        // On a queue of the default priority each 50 ms sleep is stretched to some 200 ms.
        let result = try await Concurrently.watching(stallLimit: .seconds(1), qos: .userInitiated) { checkIn in
            for _ in 0..<30 {
                Thread.sleep(forTimeInterval: 0.05)
                try checkIn()
            }
            return 7
        }
        #expect(result == 7)
    }

    @Test func workThatGoesQuietIsGivenUpOnAndStopsAtItsNextCheckIn() async throws {
        let stoppedAtCheckIn = Mutex(false)
        await #expect(throws: Concurrently.Stalled.self) {
            try await Concurrently.watching(stallLimit: .milliseconds(200)) { checkIn in
                Thread.sleep(forTimeInterval: 1)
                do { try checkIn() } catch { stoppedAtCheckIn.withLock { $0 = true }; throw error }
                return 0
            }
        }
        // Its check-in, a second in, finding the work abandoned shows the watch fired before then.
        // Under load the work's thread can start late, so its check-in is waited for.
        let checkedIn = try await comesTrue(within: .seconds(30), every: .milliseconds(20)) { stoppedAtCheckIn.withLock { $0 } }
        #expect(checkedIn)
    }
}
