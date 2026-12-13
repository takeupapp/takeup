import Foundation
import Synchronization

// MARK: Main thread

/// Watches for the main thread going unresponsive, which freezes the window, from a thread
/// of its own that the freeze can't stop. Also notices the whole app being paused, as when
/// iPadOS suspends it, so that isn't mistaken for a freeze.
nonisolated enum MainThreadWatch {
    /// How long the main thread can take to answer before it counts as frozen.
    private static let frozenAfter = Duration.seconds(1)
    /// How often a freeze still going on is noted again.
    private static let repeatEvery = Duration.seconds(10)

    private static let pending = Mutex<ContinuousClock.Instant?>(nil)

    static func start() {
        let thread = Thread { watch() }
        thread.name = "Takeup main thread watch"
        thread.qualityOfService = .utility
        thread.start()
    }

    private static func watch() {
        var lastTick = ContinuousClock.now
        var reported: Duration = .zero
        while true {
            Thread.sleep(forTimeInterval: 0.25)
            let now = ContinuousClock.now
            let gap = now - lastTick
            lastTick = now
            // The whole app was paused, not just the main thread.
            if gap > .seconds(5) {
                ActivityLog.note("health", "The app wasn't running for \(public: gap.formattedSeconds) (suspended, asleep or napping)")
                pending.withLock { $0 = nil }
                reported = .zero
                continue
            }
            let sent = pending.withLock { sent -> ContinuousClock.Instant? in
                if sent == nil { sent = now }
                return sent
            }
            guard let sent else { continue }
            let waited = now - sent
            if waited == .zero {
                DispatchQueue.main.async { answered(sentAt: sent) }
                reported = .zero
            } else if waited >= frozenAfter * 3, waited - reported >= repeatEvery || reported == .zero {
                ActivityLog.problem("health", "The main thread has been unresponsive for \(public: waited.formattedSeconds) so far; the window is frozen")
                reported = waited
            }
        }
    }

    private static func answered(sentAt sent: ContinuousClock.Instant) {
        let waited = ContinuousClock.now - sent
        pending.withLock { if $0 == sent { $0 = nil } }
        if waited >= frozenAfter * 3 {
            ActivityLog.problem("health", "The main thread was unresponsive for \(public: waited.formattedSeconds)")
        } else if waited >= frozenAfter {
            ActivityLog.note("health", "The main thread was unresponsive for \(public: waited.formattedSeconds)")
        }
    }
}
