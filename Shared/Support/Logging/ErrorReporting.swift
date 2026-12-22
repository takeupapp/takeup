// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SentrySwift
import Synchronization

/// Reports crashes and the problems the activity log records to Sentry, unless it's turned off in
/// Settings. A report never holds the names of files, folders, cards, NASes or people: log lines
/// arrive already redacted (`LogMessage`), and `scrub(_:)` takes paths, addresses and file names out
/// of everything else, such as a crash's reason. There's no IP address, no ID drawn from the device,
/// no screenshots, and no tracing of files or network requests.
nonisolated enum ErrorReporting {
    static let key = "sendsErrorReports"
    /// Public by design: it only lets an app send events to the project.
    private static let dsn = "https://192bf3d85ef415872ed77011505593c0@o4512557397180416.ingest.us.sentry.io/4512557409042432"
    /// A build under any other identifier is someone else's, whose problems aren't ours to see.
    static let ownBundleID = "com.keeganjones.Takeup"
    /// Problems that send themselves to Sentry by another way.
    private static let unreportedCategories: Set<String> = ["metrickit"]
    /// So a problem repeated in a loop can't use up the month's quota. Each kind is sent once a run.
    private static let maxReportsPerRun = 25

    /// Settings as they were at launch, before sample shots could swap them for their own.
    /// `UserDefaults` is documented as thread-safe.
    nonisolated(unsafe) static let defaults = Sandbox.defaults

    /// What the switch in Settings governs: crashes and problems, a count of launches, and the timing
    /// of one launch in five.
    static let note = "Crashes, errors, launches and how fast Takeup runs. Never the names of your files, cards or NAS, and never a photo."
    static let welcomeNote = "Takeup sends error reports, without names or photos. Turn them off in Settings → About."

    static var isEnabled: Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    private static let sent = Mutex<Set<String>>([])

    static func start() {
        // Debug builds are the ones people make from the source, so their problems aren't ours to see.
        #if DEBUG
        return
        #else
        guard isEnabled, !ProcessInfo.isRunningTests, isOwnBuild(Bundle.main.bundleIdentifier) else { return }
        SentrySDK.start { options in
            options.dsn = dsn
            options.environment = environment
            // The release has the build number, which builds with uncommitted changes share with their commit's.
            options.initialScope = { scope in
                scope.setTag(value: AppVersion.commit ?? "unknown", key: "commit")
                scope.setTag(value: AppVersion.isModified ? "yes" : "no", key: "modified")
                return scope
            }
            options.sendDefaultPii = false
            options.beforeSend = { scrub($0) }
            options.beforeBreadcrumb = { breadcrumb in
                breadcrumb.message = breadcrumb.message.map(Redactor.scrub)
                return breadcrumb
            }
            // Sentry's default on the Mac is ~/Library/Caches, shared with every other app that uses
            // it, so its install ID would outlive Takeup and its waiting reports be left behind.
            let root = Sandbox.launchRoot ?? URL.applicationSupportDirectory.appending(path: "Takeup", directoryHint: .isDirectory)
            options.cacheDirectoryPath = root.appending(path: "Sentry").path(percentEncoded: false)
            #if os(macOS)
            // Also sets NSApplicationCrashOnExceptions, so an uncaught exception ends the app
            // instead of leaving it running in a broken state.
            options.enableUncaughtNSExceptionReporting = true
            #endif

            // The activity log's own lines take the place of these, redacted.
            options.enableAutoBreadcrumbTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false

            // Timing of app starts and slow screens, but not of files or requests, whose spans hold paths and addresses.
            options.tracesSampleRate = 0.2
            options.enableNetworkTracking = false
            options.enableFileIOTracing = false
            options.enableDataSwizzling = false
            options.enableFileManagerSwizzling = false
            options.enableCoreDataTracing = false

            #if os(iOS)
            // These would show people's photos.
            options.attachScreenshot = false
            options.attachViewHierarchy = false
            #endif

            // Apple's reports of hangs and overuse, which have their call stacks. Sentry's own hang
            // tracking is deprecated in their favor.
            options.enableMetricKit = true
            options.enableAppHangTracking = false
        }
        #endif
    }

    static func isOwnBuild(_ bundleID: String?) -> Bool { bundleID == ownBundleID }

    /// Turning it off stops new reports at once. One already on its way may still finish sending.
    static func setEnabled(_ on: Bool) {
        if on {
            start()
        } else {
            SentrySDK.close()
        }
        ActivityLog.note("app", "Error reports turned \(public: on ? "on" : "off")")
    }

    static func breadcrumb(_ category: String, _ message: LogMessage, isProblem: Bool) {
        guard SentrySDK.isEnabled else { return }
        let crumb = Breadcrumb(level: isProblem ? .error : .info, category: category)
        crumb.message = message.redacted
        SentrySDK.addBreadcrumb(crumb)
    }

    static func report(_ category: String, _ message: LogMessage) {
        guard SentrySDK.isEnabled, !unreportedCategories.contains(category) else { return }
        let kind = "\(category): \(message.template)"
        let isNew = sent.withLock { sent in
            guard sent.count < maxReportsPerRun, !sent.contains(kind) else { return false }
            sent.insert(kind)
            return true
        }
        guard isNew else { return }
        let event = Event(level: .error)
        let text = SentryMessage(formatted: message.redacted)
        text.message = message.template
        event.message = text
        event.fingerprint = [category, message.template]
        event.tags = ["category": category]
        SentrySDK.capture(event: event)
    }

    private static var environment: String {
        if Sandbox.isOn { return "sandbox" }
        if Sandbox.launchedInTestMode { return "test-mode" }
        #if TEST_MODE
        return "internal"
        #else
        return "production"
        #endif
    }

    /// The last pass over every event before it's sent, crashes included.
    static func scrub(_ event: Event) -> Event {
        if let message = event.message {
            let scrubbed = SentryMessage(formatted: Redactor.scrub(message.formatted))
            scrubbed.message = message.message.map(Redactor.scrub)
            event.message = scrubbed
        }
        for exception in event.exceptions ?? [] {
            exception.value = exception.value.map(Redactor.scrub)
        }
        for breadcrumb in event.breadcrumbs ?? [] {
            breadcrumb.message = breadcrumb.message.map(Redactor.scrub)
        }
        // Derived from the Mac's network hardware address, or the iPad's vendor ID, so it would
        // outlive a reinstall.
        if var app = event.context?["app"] {
            app.removeValue(forKey: "device_app_hash")
            event.context?["app"] = app
        }
        for image in event.debugMeta ?? [] {
            image.codeFile = image.codeFile.map(Redactor.scrubHome)
        }
        for thread in event.threads ?? [] {
            for frame in thread.stacktrace?.frames ?? [] {
                frame.package = frame.package.map(Redactor.scrubHome)
            }
        }
        for exception in event.exceptions ?? [] {
            for frame in exception.stacktrace?.frames ?? [] {
                frame.package = frame.package.map(Redactor.scrubHome)
            }
        }
        return event
    }
}

/// Takes what could name a person's files, folders or network out of text from outside the
/// activity log, such as a crash's reason.
nonisolated enum Redactor {
    /// Never changed after they're made.
    nonisolated(unsafe) private static let patterns: [(Regex<AnyRegexOutput>, String)] = [
        (#"[A-Za-z][A-Za-z0-9+.\-]*://\S+"#, "‹url›"),
        (#"[^\s@<>()"']+@[^\s@<>()"']+\.[A-Za-z]{2,}"#, "‹email›"),
        (#"(?:~|/)(?:[^\s/:"'()<>,;]+/)*[^\s/:"'()<>,;]+"#, "‹path›"),
        (#"\b\d{1,3}(?:\.\d{1,3}){3}\b"#, "‹ip›"),
        (#"\b[\w\-]+\.local\b"#, "‹host›"),
        (#"[\w\-]+(?:\.[\w\-]+)*\.(?i:"# + fileExtensions + #")\b"#, "‹file›"),
    ].map { (try! Regex($0.0), $0.1) }

    private static var fileExtensions: String {
        CardScanner.mediaExtensions.union(["m2ts"]).sorted { $0.count > $1.count }.joined(separator: "|")
    }

    static func scrub(_ text: String) -> String {
        patterns.reduce(text) { text, pattern in
            text.replacing(pattern.0, with: pattern.1)
        }
    }

    /// For a binary's path, which is only personal inside a home folder.
    static func scrubHome(_ path: String) -> String {
        path.replacing(#/^\/Users\/[^\/]+\//#, with: "/Users/‹user›/")
    }
}
