// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// Open-source software Takeup ships, with its licence and where its source is.
nonisolated struct Acknowledgement: Identifiable, Sendable {
    let name: String
    /// The release or commit in use, matching the version pinned in `project.yml`.
    let version: String
    let author: String
    let licence: String
    /// The source at exactly the version in use, as the LGPL asks of shipped libraries.
    let source: URL
    /// Text files bundled from `Shared/Licenses`, shown in order.
    let licenceFiles: [String]

    var id: String { name }

    static let amsmb2 = Acknowledgement(
        name: "AMSMB2",
        version: "8d8e19e",
        author: "Amir Abbas Mousavian",
        licence: "GNU Lesser General Public License v2.1",
        source: URL(string: "https://github.com/amosavian/AMSMB2/tree/8d8e19ebeaf71cca1f66b3689034b58ba333c44f")!,
        licenceFiles: ["AMSMB2-LICENSE"]
    )

    /// The commit AMSMB2 pins as a submodule, not a libsmb2 release.
    static let libsmb2 = Acknowledgement(
        name: "libsmb2",
        version: "aedafb2",
        author: "Ronnie Sahlberg",
        licence: "GNU Lesser General Public License v2.1 or later",
        source: URL(string: "https://github.com/sahlberg/libsmb2/tree/aedafb2c8742c83188e27841e270fdaad6035d41")!,
        licenceFiles: ["libsmb2-COPYING", "libsmb2-LICENCE-LGPL-2.1"]
    )

    static let sparkle = Acknowledgement(
        name: "Sparkle",
        version: "2.10.1",
        author: "Andy Matuschak and the Sparkle Project contributors",
        licence: "MIT License",
        source: URL(string: "https://github.com/sparkle-project/Sparkle/tree/2.10.1")!,
        licenceFiles: ["Sparkle-LICENSE"]
    )

    static let sentry = Acknowledgement(
        name: "Sentry",
        version: "9.36.1",
        author: "Sentry and the authors of the code it includes",
        licence: "MIT License, with notices for the code it includes",
        source: URL(string: "https://github.com/getsentry/sentry-cocoa/tree/9.36.1")!,
        licenceFiles: ["Sentry-LICENSE", "Sentry-THIRD_PARTY_NOTICES"]
    )

    /// What this platform's app ships: AMSMB2 is linked into the iPad app only, and Sparkle into
    /// the Mac app only.
    static var all: [Acknowledgement] {
        #if os(macOS)
        [sentry, sparkle]
        #else
        [amsmb2, libsmb2, sentry]
        #endif
    }

    var licenceText: String {
        licenceFiles
            .compactMap { name in
                Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            }
            .joined(separator: "\n\n")
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        BrandForm {
            Section {
                Text("Takeup is built with the following open-source software. Thank you to everyone who made it.")
            }
            ForEach(Acknowledgement.all) { item in
                Section {
                    LabeledContent("Version", value: item.version)
                    LabeledContent("License", value: item.licence)
                    Link("Source Code", destination: item.source).foregroundStyle(.tint)
                        .foregroundStyle(Color.accentColor)
                    DisclosureGroup("License Text") {
                        Text(item.licenceText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } header: {
                    Text(item.name)
                } footer: {
                    Text(item.author)
                }
            }
        }
        .navigationTitle("Acknowledgments")
    }
}
