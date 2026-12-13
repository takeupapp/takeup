// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct ActivityLogTests {
    private let folder = URL.testFolder.appending(path: "activity-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func text(_ name: String) -> String? {
        (try? Data(contentsOf: folder.appending(path: name))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func linesAreAddedToTheLogThatsThere() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("before\n".utf8).write(to: folder.appending(path: "Activity.log"))
        let log = RotatingLog(folder: folder, maxBytes: 1000, kept: 2)
        log.append(Data("one\n".utf8))
        log.append(Data("two\n".utf8))
        #expect(text("Activity.log") == "before\none\ntwo\n")
    }

    @Test func aFullLogMovesAsideAndTheOldestGoes() {
        let log = RotatingLog(folder: folder, maxBytes: 10, kept: 2)
        for line in ["first is long\n", "second is long\n", "third is long\n", "fourth\n", "fifth\n"] {
            log.append(Data(line.utf8))
        }
        #expect(text("Activity.log") == "fourth\nfifth\n")
        #expect(text("Activity.1.log") == "third is long\n")
        #expect(text("Activity.2.log") == "second is long\n")
        #expect(text("Activity.3.log") == nil)
    }

    /// The file is kept open, and what's written to one thrown away would never be seen.
    @Test func aLogThrownAwayOrMovedIsStartedAgain() throws {
        let log = RotatingLog(folder: folder, maxBytes: 1000, kept: 2)
        log.append(Data("one\n".utf8))
        try FileManager.default.removeItem(at: log.file)
        log.append(Data("two\n".utf8))
        #expect(text("Activity.log") == "two\n")
        try FileManager.default.moveItem(at: log.file, to: folder.appending(path: "Elsewhere.log"))
        log.append(Data("three\n".utf8))
        #expect(text("Activity.log") == "three\n")
        #expect(text("Elsewhere.log") == "two\n")
    }

}
