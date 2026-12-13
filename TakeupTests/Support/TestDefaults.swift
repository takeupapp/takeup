import Foundation
import Testing

extension UserDefaults {
    /// Empty defaults of their own. Named by a path, as a plain name leaves a file in the real
    /// `~/Library/Preferences` for every test.
    static func forTesting() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: URL.testFolder.appending(path: "defaults-\(UUID().uuidString)").path(percentEncoded: false)))
    }
}
