// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import SentrySwift
import Testing
@testable import Takeup

struct ErrorReportingTests {
    private struct Refusal: Error, CustomStringConvertible {
        var description: String { "Refused /Volumes/EOS_DIGITAL/DCIM/100CANON/IMG_0001.CR3" }
    }

    @Test func valuesAreLeftOutOfReportsUnlessMarkedPublic() {
        let host = "annas-nas.local"
        let user = "anna"
        let message: LogMessage = "Couldn't sign in to \(host) as \(user) after \(public: 3) tries"
        #expect(message.full == "Couldn't sign in to annas-nas.local as anna after 3 tries")
        #expect(message.redacted == "Couldn't sign in to ‹…› as ‹…› after 3 tries")
        #expect(message.template == "Couldn't sign in to ‹…› as ‹…› after ‹…› tries")
    }

    /// A build of the source under another identifier is someone else's app.
    @Test func reportsOnlyComeFromTheOwnersBuild() {
        #expect(ErrorReporting.isOwnBuild("com.keeganjones.Takeup"))
        #expect(!ErrorReporting.isOwnBuild("com.example.Takeup"))
        #expect(!ErrorReporting.isOwnBuild(nil))
    }

    @Test func errorsAreReportedByTypeAndCode() {
        let underlying = NSError(domain: NSPOSIXErrorDomain, code: 60, userInfo: [NSFilePathErrorKey: "/Volumes/Photos/Camera"])
        let error = NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: underlying, NSFilePathErrorKey: "/Volumes/Photos/Camera"])
        let message: LogMessage = "Couldn't write: \(error)"
        #expect(message.full.contains("/Volumes/Photos/Camera"))
        #expect(message.redacted == "Couldn't write: NSError (NSCocoaErrorDomain 512), from NSError (NSPOSIXErrorDomain 60)")

        let swift: LogMessage = "Stopped: \(localized: Refusal())"
        #expect(!swift.redacted.contains("EOS_DIGITAL"))
        #expect(swift.redacted.hasPrefix("Stopped: Refusal ("))
        #expect(swift.redacted.hasSuffix(".ErrorReportingTests.Refusal 1)"))
    }

    @Test func aMessageInsideAnotherKeepsItsRedaction() {
        let path = "/Volumes/SD/DCIM/IMG_0001.JPG"
        let step: LogMessage = "Sending \(path)"
        let message: LogMessage = "\(step) failed"
        #expect(message.full == "Sending /Volumes/SD/DCIM/IMG_0001.JPG failed")
        #expect(message.redacted == "Sending ‹…› failed")
    }

    @Test func textFromElsewhereLosesPathsAddressesAndFileNames() {
        #expect(Redactor.scrub("Couldn't open /Volumes/EOS_DIGITAL/DCIM/100CANON") == "Couldn't open ‹path›")
        #expect(Redactor.scrub("Mounting smb://anna@nas.local/Photos failed") == "Mounting ‹url› failed")
        #expect(Redactor.scrub("Reached 192.168.1.20 and diskstation.local") == "Reached ‹ip› and ‹host›")
        #expect(Redactor.scrub("Sent by anna@example.com") == "Sent by ‹email›")
        #expect(Redactor.scrub("Couldn't decode DSCF0412.RAF or IMG_0001.heic") == "Couldn't decode ‹file› or ‹file›")
        #expect(Redactor.scrub("Skipped P1010001.ORI, IMG_0002.INSP and DJI_0003.LRF") == "Skipped ‹file›, ‹file› and ‹file›")
        #expect(Redactor.scrub("Index 3 beyond bounds [0 .. 2]") == "Index 3 beyond bounds [0 .. 2]")
        #expect(Redactor.scrubHome("/Users/anna/Downloads/Takeup.app/Contents/MacOS/Takeup") == "/Users/‹user›/Downloads/Takeup.app/Contents/MacOS/Takeup")
        #expect(Redactor.scrubHome("/Applications/Takeup.app/Contents/MacOS/Takeup") == "/Applications/Takeup.app/Contents/MacOS/Takeup")
    }

    @Test func eventsAreScrubbedBeforeSending() {
        let event = Event(level: .fatal)
        event.message = SentryMessage(formatted: "Lost /Users/anna/Pictures/Takeup")
        let exception = Exception(value: "*** -[NSFileManager copyItemAtPath:toPath:]: /Volumes/SD/DCIM/IMG_0001.HEIC", type: "NSInvalidArgumentException")
        event.exceptions = [exception]
        let crumb = Breadcrumb(level: .info, category: "import")
        crumb.message = "Copied to smb://nas.local/Photos"
        event.breadcrumbs = [crumb]
        let image = DebugMeta()
        image.codeFile = "/Users/anna/Desktop/Takeup.app/Contents/MacOS/Takeup"
        event.debugMeta = [image]
        event.context = ["app": ["device_app_hash": "6f1ed002ab5595859014ebf0951522d9", "app_version": "0.1"]]

        let scrubbed = ErrorReporting.scrub(event)
        #expect(scrubbed.message?.formatted == "Lost ‹path›")
        #expect(scrubbed.exceptions?.first?.value == "*** -[NSFileManager copyItemAtPath:toPath:]: ‹path›")
        #expect(scrubbed.breadcrumbs?.first?.message == "Copied to ‹url›")
        #expect(scrubbed.context?["app"]?["device_app_hash"] == nil)
        #expect(scrubbed.context?["app"]?["app_version"] as? String == "0.1")
        #expect(scrubbed.debugMeta?.first?.codeFile == "/Users/‹user›/Desktop/Takeup.app/Contents/MacOS/Takeup")
    }
}
