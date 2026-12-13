import Foundation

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
                ActivityLog.problem("health", "Only \(public: megabytes(now.available)) left before iPadOS ends the app for using too much memory")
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
