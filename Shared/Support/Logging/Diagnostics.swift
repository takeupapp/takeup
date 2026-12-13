// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import MetricKit
import Synchronization
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The app's health in the activity log, so an unexpected end, a freeze, a slow operation or
/// memory that keeps growing can be traced afterwards: lifecycle changes, a health line every
/// minute, the main thread going unresponsive, how the previous run ended, and what MetricKit
/// reports about earlier runs (crashes, hangs, and why iPadOS ended the app in the background).
final class Diagnostics: NSObject {
    static let shared = Diagnostics()

    private var observers: [NSObjectProtocol] = []
    private var memoryPressure: DispatchSourceMemoryPressure?

    /// Called once, at launch, after `ActivityLog.noteLaunch()`.
    func start() {
        RunState.checkPreviousRun()
        RunState.update(phase: "launching")
        observeLifecycle()
        memoryPressure = Self.memoryPressureSource()
        memoryPressure?.resume()
        MXMetricManager.shared.add(self)
        MainThreadWatch.start()
        Task.detached(priority: .utility) { await Health.heartbeat() }
        Task.detached(priority: .utility) {
            MetricKitFiles.clearOld()
            SharedActivityLog.clearOld()
        }
    }

    /// Records a clean quit, so the next launch doesn't report the run as having ended unexpectedly.
    func noteQuit() {
        RunState.update(phase: "quit", cleanQuit: true)
    }

    private func observeLifecycle() {
        #if os(iOS)
        let center = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (UIApplication.didBecomeActiveNotification, "active"),
            (UIApplication.willResignActiveNotification, "inactive"),
            (UIApplication.didEnterBackgroundNotification, "background"),
            (UIApplication.willEnterForegroundNotification, "returning to the foreground"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "locked"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "unlocked"),
        ]
        for (name, phase) in events {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Diagnostics.lifecycle(phase)
            })
        }
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            ActivityLog.note("app", "\(public: Device.system) is ending the app (\(public: Health.snapshot().summary))")
            RunState.update(phase: "ended by \(Device.system)", cleanQuit: true)
        })
        #else
        let center = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (NSApplication.didBecomeActiveNotification, "active"),
            (NSApplication.didResignActiveNotification, "inactive"),
            (NSApplication.didHideNotification, "hidden"),
            (NSApplication.didUnhideNotification, "shown"),
        ]
        for (name, phase) in events {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Diagnostics.lifecycle(phase)
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let sleeps: [(Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, "Mac going to sleep"),
            (NSWorkspace.didWakeNotification, "Mac awake"),
            (NSWorkspace.screensDidSleepNotification, "screens asleep"),
            (NSWorkspace.screensDidWakeNotification, "screens awake"),
            (NSWorkspace.sessionDidResignActiveNotification, "user switched away"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "user switched back"),
        ]
        for (name, phase) in sleeps {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                Diagnostics.lifecycle(phase)
            })
        }
        #endif
        let process = NotificationCenter.default
        observers.append(process.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            let state = Health.thermalName(ProcessInfo.processInfo.thermalState)
            let message: LogMessage = "Thermal state is now \(public: state)"
            if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                ActivityLog.problem("health", message)
            } else {
                ActivityLog.note("health", message)
            }
        })
        observers.append(process.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            ActivityLog.note("health", "Low Power Mode is \(public: ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")")
        })
    }

    private nonisolated static func lifecycle(_ phase: String) {
        ActivityLog.note("app", "Now \(public: phase) (\(public: Health.snapshot().summary))")
        RunState.update(phase: phase)
    }

    /// Nonisolated, as the handler runs off the main actor, and one isolated to it crashes there.
    private nonisolated static func memoryPressureSource() -> DispatchSourceMemoryPressure {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak source] in
            let level = source?.data.contains(.critical) == true ? "critical" : "warning"
            ActivityLog.problem("health", "The system reports \(public: level) memory pressure (\(public: Health.snapshot().summary))")
        }
        return source
    }
}

// MARK: MetricKit

extension Diagnostics: MXMetricManagerSubscriber {
    /// Daily usage, including how often and why the app was ended. Saved whole beside the log.
    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let file = MetricKitFiles.save(payload.jsonRepresentation(), kind: .metrics)
            var parts: [String] = []
            if let peak = payload.memoryMetrics?.peakMemoryUsage {
                parts.append("peak memory \(peak.formatted(.measurement(width: .abbreviated, usage: .asProvided)))")
            }
            #if os(iOS)
            if let exits = payload.applicationExitMetrics {
                parts.append("foreground exits: \(Self.describe(exits.foregroundExitData))")
                parts.append("background exits: \(Self.describe(exits.backgroundExitData))")
            }
            #endif
            let range = "\(payload.timeStampBegin.formatted(date: .abbreviated, time: .shortened)) to \(payload.timeStampEnd.formatted(date: .abbreviated, time: .shortened))"
            ActivityLog.note("metrickit", "Usage from \(public: range): \(public: parts.isEmpty ? "nothing notable" : parts.joined(separator: "; ")). Saved in \(public: file)")
        }
    }

    /// Crashes, hangs and resource overuse from earlier runs, with their call stacks saved beside the log.
    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let file = MetricKitFiles.save(payload.jsonRepresentation(), kind: .diagnostics)
            for crash in payload.crashDiagnostics ?? [] {
                ActivityLog.problem("metrickit", "An earlier run crashed: exception \(public: crash.exceptionType?.description ?? "?"), code \(public: crash.exceptionCode?.description ?? "?"), signal \(public: crash.signal?.description ?? "?"), \(public: crash.terminationReason ?? "no reason given"), in version \(public: crash.metaData.applicationBuildVersion). Call stack in \(public: file)")
            }
            for hang in payload.hangDiagnostics ?? [] {
                ActivityLog.problem("metrickit", "An earlier run froze for \(public: hang.hangDuration.formatted()). Call stack in \(public: file)")
            }
            for cpu in payload.cpuExceptionDiagnostics ?? [] {
                ActivityLog.problem("metrickit", "An earlier run used too much CPU: \(public: cpu.totalCPUTime.formatted()) in \(public: cpu.totalSampledTime.formatted()). Call stack in \(public: file)")
            }
            for writes in payload.diskWriteExceptionDiagnostics ?? [] {
                ActivityLog.problem("metrickit", "An earlier run wrote too much to disk: \(public: writes.totalWritesCaused.formatted()). Call stack in \(public: file)")
            }
            #if os(iOS)
            for launch in payload.appLaunchDiagnostics ?? [] {
                ActivityLog.problem("metrickit", "An earlier launch was slow: \(public: launch.launchDuration.formatted()). Call stack in \(public: file)")
            }
            #endif
        }
    }

    #if os(iOS)
    private nonisolated static func describe(_ data: MXForegroundExitData) -> String {
        counts([
            ("normal", data.cumulativeNormalAppExitCount),
            ("memory limit", data.cumulativeMemoryResourceLimitExitCount),
            ("watchdog", data.cumulativeAppWatchdogExitCount),
            ("bad access", data.cumulativeBadAccessExitCount),
            ("illegal instruction", data.cumulativeIllegalInstructionExitCount),
            ("abnormal", data.cumulativeAbnormalExitCount),
        ])
    }

    private nonisolated static func describe(_ data: MXBackgroundExitData) -> String {
        counts([
            ("normal", data.cumulativeNormalAppExitCount),
            ("memory pressure", data.cumulativeMemoryPressureExitCount),
            ("memory limit", data.cumulativeMemoryResourceLimitExitCount),
            ("CPU limit", data.cumulativeCPUResourceLimitExitCount),
            ("suspended holding a locked file", data.cumulativeSuspendedWithLockedFileExitCount),
            ("background task ran out of time", data.cumulativeBackgroundTaskAssertionTimeoutExitCount),
            ("watchdog", data.cumulativeAppWatchdogExitCount),
            ("bad access", data.cumulativeBadAccessExitCount),
            ("illegal instruction", data.cumulativeIllegalInstructionExitCount),
            ("abnormal", data.cumulativeAbnormalExitCount),
        ])
    }

    private nonisolated static func counts(_ counts: [(String, Int)]) -> String {
        let nonzero = counts.filter { $0.1 > 0 }.map { "\($0.1) \($0.0)" }
        return nonzero.isEmpty ? "none" : nonzero.joined(separator: ", ")
    }
    #endif
}

/// MetricKit's reports, kept whole beside the activity log.
nonisolated enum MetricKitFiles {
    static let folder = ActivityLog.folder.appending(path: "MetricKit", directoryHint: .isDirectory)

    enum Kind: String, CaseIterable {
        case metrics, diagnostics
    }

    private static let keptFor: TimeInterval = 30 * 24 * 60 * 60
    private static let keptOfEachKind = 30
    private static let sharedReports = 10
    /// Before zipping. With two full logs that's 30 MB, which zips to a fraction of what Mail can send.
    private static let sharedBytes = 10_000_000

    /// Saves `json`, clears old reports and returns its path relative to the log folder.
    @discardableResult
    static func save(_ json: Data, kind: Kind, in folder: URL = folder, now: Date = .now) -> String {
        let stamp = now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Several often arrive at once.
        var name = "\(stamp) \(kind.rawValue).json"
        var copy = 2
        while folder.appending(path: name).fileExists {
            name = "\(stamp) (\(copy)) \(kind.rawValue).json"
            copy += 1
        }
        try? json.write(to: folder.appending(path: name))
        clearOld(in: folder, now: now)
        return "MetricKit/\(name)"
    }

    static func clearOld(in folder: URL = folder, now: Date = .now) {
        for kind in Kind.allCases {
            for (index, report) in reports(kind, in: folder).enumerated()
            where index >= keptOfEachKind || now.timeIntervalSince(report.date) > keptFor {
                try? FileManager.default.removeItem(at: report.url)
            }
        }
    }

    /// The latest crashes, hangs and overuse, newest first. The daily usage is left out, as the
    /// log already has what's useful in it.
    static func toShare(in folder: URL = folder, now: Date = .now) -> [URL] {
        var bytes = 0
        return reports(.diagnostics, in: folder)
            .filter { now.timeIntervalSince($0.date) <= keptFor }
            .prefix(sharedReports)
            .filter {
                guard bytes + $0.size <= sharedBytes else { return false }
                bytes += $0.size
                return true
            }
            .map(\.url)
    }

    private static func reports(_ kind: Kind, in folder: URL) -> [(url: URL, date: Date, size: Int)] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return files
            .filter { $0.lastPathComponent.hasSuffix(" \(kind.rawValue).json") }
            .compactMap { url in
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let date = values.contentModificationDate, let size = values.fileSize else { return nil }
                return (url, date, size)
            }
            .sorted { $0.date > $1.date }
    }
}

// MARK: Health

/// Memory, CPU and open files, noted every minute and with every lifecycle change.
nonisolated enum Health {
    struct Snapshot {
        let footprint: UInt64
        #if os(iOS)
        /// How much more the app can use before iPadOS ends it; zero where there's no limit,
        /// as in the simulator.
        let available: UInt64
        #endif
        let cpuSeconds: Double
        let openFiles: Int
        let uptime: Duration

        var summary: String {
            var parts = ["memory \(Health.megabytes(footprint))"]
            #if os(iOS)
            if available > 0 { parts.append("\(Health.megabytes(available)) more allowed") }
            #endif
            parts.append("\(openFiles) open files")
            parts.append("up \(uptime.formattedSeconds)")
            return parts.joined(separator: ", ")
        }
    }

    private static let launched = ContinuousClock.now
    static let interval = Duration.seconds(60)
    /// Memory beyond which each further step up is reported, as it may be a leak.
    private static let growthStep: UInt64 = 150 * 1_048_576
    #if os(iOS)
    /// Room left below which iPadOS is close to ending the app.
    private static let lowAvailable: UInt64 = 300 * 1_048_576
    #endif

    static func snapshot() -> Snapshot {
        #if os(iOS)
        Snapshot(footprint: footprint(), available: UInt64(os_proc_available_memory()), cpuSeconds: cpuSeconds(),
                 openFiles: openFiles(), uptime: ContinuousClock.now - launched)
        #else
        Snapshot(footprint: footprint(), cpuSeconds: cpuSeconds(), openFiles: openFiles(), uptime: ContinuousClock.now - launched)
        #endif
    }

    /// A health line every minute, flagging memory that keeps climbing, little room left, and
    /// heavy CPU use. Growth counts from the first line, once a card has had time to open.
    static func heartbeat() async {
        var reportedAbove: UInt64?
        var lastCPU = snapshot().cpuSeconds
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            let now = snapshot()
            let cpu = now.cpuSeconds - lastCPU
            lastCPU = now.cpuSeconds
            ActivityLog.note("health", "\(public: now.summary), \(public: String(format: "%.1f", cpu)) sec of CPU in the last minute, thermal \(public: thermalName(ProcessInfo.processInfo.thermalState))")
            RunState.update(footprint: now.footprint)
            if let threshold = reportedAbove, now.footprint > threshold {
                ActivityLog.problem("health", "Memory has grown to \(public: megabytes(now.footprint)), past \(public: megabytes(threshold - growthStep)) earlier; it may be leaking")
                var next = threshold
                while next < now.footprint { next += growthStep }
                reportedAbove = next
            } else if reportedAbove == nil {
                reportedAbove = now.footprint + growthStep
            }
            #if os(iOS)
            if now.available > 0, now.available < lowAvailable {
                ActivityLog.problem("health", "Only \(public: megabytes(now.available)) left before \(public: Device.system) ends the app for using too much memory")
            }
            #endif
            if cpu > 45 {
                ActivityLog.problem("health", "Used \(public: String(format: "%.0f", cpu)) sec of CPU in the last minute")
            }
        }
    }

    static func megabytes(_ bytes: UInt64) -> String {
        "\(bytes / 1_048_576) MB"
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    /// What the system counts against the app: the same figure Xcode's memory gauge and
    /// iPadOS's memory limit use.
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// File descriptors in use, so files left open on the card or the NAS show up.
    private static func openFiles() -> Int {
        (0..<getdtablesize()).count { fcntl($0, F_GETFD) != -1 }
    }
}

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
