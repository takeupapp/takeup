// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Synchronization

nonisolated enum Concurrently {
    /// The NAS answers several requests at once faster than one after another. Measured over SMB
    /// sampling files: 180 ms a file one at a time, 52 ms with 8 at once, 37 ms with 32, and
    /// slower again with 64.
    static let nasWidth = 32

    /// `transform` applied to each item, `width` at a time, in the original order.
    static func map<T: Sendable, R: Sendable>(_ items: [T], width: Int = nasWidth, _ transform: @escaping @Sendable (T) async -> R) async -> [R] {
        await withTaskGroup(of: (Int, R).self) { group in
            var results: [R?] = Array(repeating: nil, count: items.count)
            var next = 0
            func add() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                group.addTask { (index, await transform(item)) }
                next += 1
            }
            for _ in 0..<width { add() }
            for await (index, result) in group {
                results[index] = result
                add()
            }
            return results.compactMap { $0 }
        }
    }
}

nonisolated extension Concurrently {
    /// `task`'s value, or nil if it takes longer than `limit`. The task carries on either way:
    /// a file call stuck on an unresponsive network share can't be cancelled.
    static func value<T: Sendable>(of task: Task<T, Never>, within limit: Duration) async -> T? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { once.resume(returning: await task.value) }
            Task {
                try? await Task.sleep(for: limit)
                once.resume(returning: nil)
            }
        }
    }
}

nonisolated extension Concurrently {
    /// Thrown when `work` passed to `watching(stallLimit:_:)` went quiet for too long.
    struct Stalled: LocalizedError {
        let limit: Duration
        var errorDescription: String? { "Nothing moved for \(limit)" }
    }

    private struct Abandoned: Error {}

    /// Runs blocking `work` on its own thread, which calls `checkIn` whenever it makes progress,
    /// and throws `Stalled` once `stallLimit` passes without a check-in. A file call stuck on an
    /// unresponsive network share can't be interrupted, so the work is left behind; its next
    /// check-in, if it ever makes one, throws so it stops there.
    static func watching<T: Sendable>(
        stallLimit: Duration,
        qos: DispatchQoS = .utility,
        _ work: @escaping @Sendable (_ checkIn: @escaping @Sendable () throws -> Void) throws -> T
    ) async throws -> T {
        let watchdog = Watchdog()
        return try await withCheckedThrowingContinuation { continuation in
            let outcome = ResumeOnce(continuation)
            // A serial queue each rather than the cooperative pool or a global queue, as calls stuck
            // elsewhere in the app can hold every thread those have, and the watch has to fire
            // regardless. Measured: 100 stuck calls leave a global queue running nothing else.
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Concurrently.watch", qos: qos))
            let interval = DispatchTimeInterval.milliseconds(Int(stallLimit / 4 / .milliseconds(1)))
            timer.schedule(deadline: .now() + interval, repeating: interval)
            timer.setEventHandler {
                guard watchdog.abandon(ifQuietFor: stallLimit) else { return }
                outcome.resume(with: .failure(Stalled(limit: stallLimit)))
                timer.cancel()
            }
            timer.activate()
            DispatchQueue(label: "Concurrently.work", qos: qos).async {
                outcome.resume(with: Result { try work(watchdog.checkIn) })
                timer.cancel()
            }
        }
    }

    /// The same for a question put to a destination's files, which someone may be waiting on.
    static func asking<T: Sendable>(limit: Duration = NAS.stallLimit, _ work: @escaping @Sendable (_ checkIn: @escaping @Sendable () throws -> Void) throws -> T) async throws -> T {
        try await watching(stallLimit: limit, qos: .userInitiated, work)
    }

    private enum Probe: Equatable {
        case underWay
        case givenUpOn(ContinuousClock.Instant)
    }

    /// Connection checks that haven't returned, by place.
    private static let probes = Mutex<[String: [UUID: Probe]]>([:])

    /// The same for a connection check, which is made again and again for as long as a place is away.
    /// While one given up on hasn't returned, the place is most likely still stalled, and asking again would
    /// leave another thread behind. It's asked again every `interval` all the same: a call may never return,
    /// even once the place is back. One that does return says the place answers again.
    static func probing<T: Sendable>(_ place: String?, limit: Duration = NAS.stallLimit, again interval: Duration = .seconds(15 * 60), _ work: @escaping @Sendable () throws -> T) async throws -> T {
        guard let place else { return try await watching(stallLimit: limit, qos: .userInitiated) { _ in try work() } }
        let id = UUID()
        let isStuck = probes.withLock { probes in
            let known = probes[place, default: [:]].values
            let latest = known.compactMap { if case .givenUpOn(let time) = $0 { time } else { nil } }.max()
            if let latest, .now - latest < interval || known.contains(.underWay) { return true }
            probes[place, default: [:]][id] = .underWay
            return false
        }
        if isStuck { throw Stalled(limit: limit) }
        do {
            return try await watching(stallLimit: limit, qos: .userInitiated) { _ in
                defer {
                    probes.withLock { probes in
                        let others = probes[place]?.filter { $0.key != id && $0.value == .underWay } ?? [:]
                        probes[place] = others.isEmpty ? nil : others
                    }
                }
                return try work()
            }
        } catch let error as Stalled {
            probes.withLock { probes in
                // It may have returned just now.
                if probes[place]?[id] != nil { probes[place]?[id] = .givenUpOn(.now) }
            }
            throw error
        }
    }

    private final class Watchdog: Sendable {
        private struct State {
            var lastCheckIn = ContinuousClock.now
            var abandoned = false
        }

        private let state = Mutex(State())

        func checkIn() throws {
            try state.withLock { state in
                if state.abandoned { throw Abandoned() }
                state.lastCheckIn = .now
            }
        }

        func abandon(ifQuietFor limit: Duration) -> Bool {
            state.withLock { state in
                guard ContinuousClock.now - state.lastCheckIn >= limit else { return false }
                state.abandoned = true
                return true
            }
        }
    }
}

/// Lets `limit` callers through at a time, in order, without blocking a thread while they wait.
nonisolated final class AsyncSemaphore: Sendable {
    private struct State {
        var available: Int
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(limit: Int) {
        state = Mutex(State(available: limit))
    }

    func run<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async {
        await withCheckedContinuation { continuation in
            let proceed = state.withLock { state in
                guard state.available > 0 else {
                    state.waiters.append(continuation)
                    return false
                }
                state.available -= 1
                return true
            }
            if proceed { continuation.resume() }
        }
    }

    private func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiters.isEmpty else {
                state.available += 1
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume()
    }
}
