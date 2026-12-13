import Foundation
import Testing
@testable import Takeup

struct EraseModeTests {
    @Test func erasingIsOffUntilTurnedOn() throws {
        let defaults = try UserDefaults.forTesting()
        #expect(EraseMode.saved(in: defaults) == .never)
        EraseMode.afterUpload.save(to: defaults)
        #expect(EraseMode.saved(in: defaults) == .afterUpload)
        defaults.set("something else", forKey: EraseMode.key)
        #expect(EraseMode.saved(in: defaults) == .never)
    }
}
