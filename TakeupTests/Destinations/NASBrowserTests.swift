import Foundation
import Synchronization
import Testing
@testable import Takeup

struct NASBrowserTests {
    /// Nothing else asks again until the servers found change, so one slow to answer once would stay unusable.
    @Test func aServerThatDoesntAnswerAtFirstIsAskedAgain() async {
        let asked = Mutex(0)
        let host = await NASBrowser.firstAnswer(tries: 4, pause: .milliseconds(1)) {
            let count = asked.withLock { count in
                count += 1
                return count
            }
            return count == 3 ? "nas.local" : nil
        }
        #expect(host == "nas.local")
        #expect(asked.withLock { $0 } == 3)
    }

    @Test func oneThatNeverAnswersIsGivenUpOn() async {
        let asked = Mutex(0)
        let host = await NASBrowser.firstAnswer(tries: 3, pause: .milliseconds(1)) {
            asked.withLock { $0 += 1 }
            return nil
        }
        #expect(host == nil)
        #expect(asked.withLock { $0 } == 3)
    }
}
