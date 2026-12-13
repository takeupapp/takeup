import Foundation
import Synchronization

// MARK: How the previous run ended

/// The run's last known state, kept on disk so the next launch can say how it ended. iPadOS
/// ends suspended apps without telling them, so a run without a clean quit isn't necessarily
/// a crash; the last state says what it was doing.
nonisolated enum RunState {
    private struct State: Codable {
        var launched: Date
        var lastSeen: Date
        var phase: String
        var footprint: UInt64
        var cleanQuit: Bool
    }

    private static let file = ActivityLog.folder.appending(path: "run-state.json")
    private static let current = Mutex(State(launched: .now, lastSeen: .now, phase: "launching", footprint: 0, cleanQuit: false))

    static func checkPreviousRun() {
        guard let previous = JSONFile.read(State.self, from: file), !previous.cleanQuit else { return }
        let seen = previous.lastSeen.formatted(date: .abbreviated, time: .standard)
        ActivityLog.note("app", "The previous run (launched \(public: previous.launched.formatted(date: .abbreviated, time: .standard))) ended without quitting. Last heard from at \(public: seen), while \(public: previous.phase), using \(public: Health.megabytes(previous.footprint))")
    }

    static func update(phase: String? = nil, footprint: UInt64? = nil, cleanQuit: Bool = false) {
        let state = current.withLock { state in
            state.lastSeen = .now
            if let phase { state.phase = phase }
            if let footprint { state.footprint = footprint }
            state.cleanQuit = cleanQuit
            return state
        }
        try? FileManager.default.createDirectory(at: ActivityLog.folder, withIntermediateDirectories: true)
        try? JSONFile.write(state, to: file)
    }
}
