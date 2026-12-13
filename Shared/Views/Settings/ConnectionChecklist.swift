// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

/// The connection check's steps, each with a pass or fail mark and, for a failure, what to fix.
struct ConnectionChecklist: View {
    let check: ConnectionCheck
    /// Grows with the text, as the marks in it do.
    @ScaledMetric private var markSize: CGFloat = 20

    var body: some View {
        ForEach(check.steps) { step in
            let status = check.status(of: step)
            HStack(alignment: .top, spacing: 10) {
                mark(status)
                    .frame(width: markSize, height: markSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title)
                        .foregroundStyle(status == .skipped ? .secondary : .primary)
                    switch status {
                    case .passed(let found):
                        Text(found).font(.callout).foregroundStyle(.secondary)
                    case .failed(let fix):
                        Text(fix).font(.callout).foregroundStyle(.red)
                    default:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .onChange(of: status) { _, status in announce(status, of: step) }
        }
    }

    private func announce(_ status: ConnectionCheck.Status, of step: ConnectionCheck.Step) {
        switch status {
        case .failed(let fix): Announcer.say("\(step.title) failed. \(fix)", .important)
        case .passed where check.passed: Announcer.say("Every check passed", .important)
        default: break
        }
    }

    @ViewBuilder
    private func mark(_ status: ConnectionCheck.Status) -> some View {
        switch status {
        case .waiting:
            Image(systemName: "circle").foregroundStyle(.tertiary)
                .accessibilityLabel("Waiting")
        case .running:
            ProgressView().controlSize(.small)
                .accessibilityLabel("Checking")
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.fern)
                .accessibilityLabel("Passed")
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                .accessibilityLabel("Failed")
        case .skipped:
            Image(systemName: "minus.circle").foregroundStyle(.tertiary)
                .accessibilityLabel("Not tried")
        }
    }
}
