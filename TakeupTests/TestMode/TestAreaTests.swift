// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import Takeup

struct TestAreaTests {
    @Test func `paths never lead out of the test folder`() throws {
        let area = TestArea(Destination(kind: .folder), device: "Mac-1")
        #expect(area.root == ".takeup-test/Mac-1")
        #expect(try area.path(for: "") == ".takeup-test/Mac-1")
        #expect(try area.path(for: "2026/11/A.JPG") == ".takeup-test/Mac-1/2026/11/A.JPG")
        for path in ["..", "../\u{301}A.JPG", "2026\\..\\A.JPG", "../A.JPG", "2026/../../A.JPG", "/A.JPG", "2026//A.JPG", "./A.JPG", "2026/", "A\0.JPG"] {
            #expect(throws: TestArea.Outside.self) { try area.path(for: path) }
        }
        #expect(area.holds(".takeup-test") && area.holds(".takeup-test/Mac-1/A.JPG"))
        for path in ["", "A.JPG", ".takeup-test/../A.JPG", ".takeup-testing/A.JPG", "2026/.takeup-test/A.JPG"] { #expect(!area.holds(path)) }
    }

    @Test func `a NAS keeps to the test folder, on its test share if it has one`() throws {
        var settings = NASSettings()
        settings.homeAddress = "nas.invalid"
        settings.share = "Media"
        settings.importFolder = "Camera"
        var destination = Destination(smb: settings)
        let real = destination.key(testMode: false)
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/.takeup-test/Mac-1")
        #expect(throws: TestArea.Outside.self) { try TestArea(destination, device: "Mac-1").path(for: "Other/A.JPG") }
        #expect(throws: TestArea.Outside.self) { try TestArea(destination, device: "Mac-1").path(for: "Cameras/A.JPG") }
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(destination.key(testMode: true) != real)

        destination.smb.testShare = "Media Test"
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/Takeup Test/Mac-1")
        #expect(destination.smb.share(testMode: true) == "Media Test")
        #expect(destination.smb.share(testMode: false) == "Media")

        destination.smb.prefersTestFolder = true
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(TestArea(destination, device: "Mac-1").root == "Camera/.takeup-test/Mac-1")

        // The real share by another spelling isn't a test share.
        destination.smb.prefersTestFolder = false
        destination.smb.testShare = " media/ "
        #expect(destination.smb.share(testMode: true) == "Media")
        #expect(TestArea(destination, device: "Mac-1").own == "Camera/.takeup-test")
        #expect(destination.key(testMode: false) == real)
    }

    @Test func `folders are counted from the top of the test area`() {
        #expect(TestArea(Destination(kind: .folder), device: "M").folders(to: ".takeup-test/M/2026/11") == [".takeup-test", ".takeup-test/M", ".takeup-test/M/2026", ".takeup-test/M/2026/11"])
        var settings = NASSettings()
        settings.share = "Media"
        settings.importFolder = "Camera"
        #expect(TestArea(Destination(smb: settings), device: "M").folders(to: "Camera/.takeup-test/M") == ["Camera/.takeup-test", "Camera/.takeup-test/M"])
    }
}
