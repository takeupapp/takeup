import Foundation
@testable import Takeup

extension URL {
    /// For everything tests make. It's in the sandbox, which `Tools/test.sh` empties before each run: left in
    /// the temporary folder, a full run's made-up cards took 600 MB that nothing cleared.
    nonisolated static let testFolder: URL = {
        guard let sandbox = Sandbox.launchRoot else { preconditionFailure("Tests must run with TAKEUP_SANDBOX set") }
        let folder = sandbox.appending(path: "Fixtures", directoryHint: .isDirectory)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}
