import Foundation
import MetricKit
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
            ActivityLog.note("app", "iPadOS is ending the app (\(public: Health.snapshot().summary))")
            RunState.update(phase: "ended by iPadOS", cleanQuit: true)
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
