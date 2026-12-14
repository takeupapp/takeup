// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Tells people using VoiceOver what others see happen. Silent for everyone else.
enum Announcer {
    enum Priority {
        /// Waits for what's being read, for news that can wait.
        case whenQuiet
        /// Interrupts, and can be interrupted.
        case normal
        /// Heard to the end, even as focus moves on.
        case important
    }

    /// Replaced in tests.
    static var speak: @MainActor (_ message: String, _ priority: Priority) -> Void = post

    static func say(_ message: String, _ priority: Priority = .whenQuiet) {
        guard !message.isEmpty else { return }
        speak(message, priority)
    }

    private static func post(_ message: String, _ priority: Priority) {
        #if os(macOS)
        // AppKit's own, as SwiftUI's announcement takes its priority from an attribute AppKit doesn't have.
        guard NSApp.isActive, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let level: NSAccessibilityPriorityLevel = switch priority {
        case .whenQuiet: .low
        case .normal: .medium
        case .important: .high
        }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: level.rawValue])
        #else
        // Posting costs a few milliseconds even with no one to hear it, on every step through full screen.
        guard UIAccessibility.isVoiceOverRunning else { return }
        var text = AttributedString(message)
        text.accessibilitySpeechAnnouncementPriority = switch priority {
        case .whenQuiet: .low
        case .normal: .default
        case .important: .high
        }
        AccessibilityNotification.Announcement(text).post()
        #endif
    }
}

extension View {
    /// Announces a problem shown on screen, which VoiceOver would otherwise only find by looking.
    func announces(_ problem: String?) -> some View {
        onChange(of: problem) { _, problem in
            if let problem { Announcer.say(problem, .important) }
        }
    }
}

/// Which quarters of a long job to announce: none within ten seconds of the last, nor the end, which
/// is announced for what it is.
struct ProgressMilestones {
    private static let spacing: Duration = .seconds(10)

    private var quarter = 0
    private var last: ContinuousClock.Instant

    init(started: ContinuousClock.Instant = .now) { last = started }

    /// The percentage to announce, if any.
    mutating func reached(_ progress: Double, at now: ContinuousClock.Instant = .now) -> Int? {
        let current = Int(progress * 4)
        guard current > quarter else { return nil }
        quarter = current
        guard current < 4, now - last >= Self.spacing else { return nil }
        last = now
        return current * 25
    }
}
