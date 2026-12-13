// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A line for the activity log, written once and read two ways: `full` goes into the log on this
/// device, and `redacted` goes into error reports. Everything interpolated is left out of `redacted`
/// unless it's marked `public:`, so the names of files, folders, cards and NASes can't reach a report
/// by accident. Errors are reduced to their type, domain and code. `template` is the text with every
/// value left out, which groups reports of the same problem together.
nonisolated struct LogMessage: ExpressibleByStringInterpolation, Sendable, CustomStringConvertible {
    static let placeholder = "‹…›"

    private(set) var full = ""
    private(set) var redacted = ""
    private(set) var template = ""

    var description: String { full }

    init(stringLiteral value: String) {
        full = value
        redacted = value
        template = value
    }

    init(stringInterpolation: Interpolation) {
        full = stringInterpolation.full
        redacted = stringInterpolation.redacted
        template = stringInterpolation.template
    }

    struct Interpolation: StringInterpolationProtocol {
        fileprivate var full = ""
        fileprivate var redacted = ""
        fileprivate var template = ""

        init(literalCapacity: Int, interpolationCount: Int) {
            full.reserveCapacity(literalCapacity * 2)
            redacted.reserveCapacity(literalCapacity * 2)
            template.reserveCapacity(literalCapacity)
        }

        mutating func appendLiteral(_ literal: String) {
            full += literal
            redacted += literal
            template += literal
        }

        mutating func appendInterpolation<T>(_ value: T) {
            add(String(describing: value), reported: LogMessage.placeholder)
        }

        /// Safe to report: a count, a duration, a size, a status.
        mutating func appendInterpolation<T>(public value: T) {
            let text = String(describing: value)
            add(text, reported: text)
        }

        mutating func appendInterpolation(_ message: LogMessage) {
            full += message.full
            redacted += message.redacted
            template += message.template
        }

        /// Logged in full; reported as its type, domain and code, as its description can hold paths.
        mutating func appendInterpolation(_ error: any Error) {
            add(String(describing: error), reported: LogMessage.summary(of: error))
        }

        /// Logged as the system describes it to people; reported as with `appendInterpolation(_:)`.
        mutating func appendInterpolation(localized error: any Error) {
            add(error.localizedDescription, reported: LogMessage.summary(of: error))
        }

        private mutating func add(_ text: String, reported: String) {
            full += text
            redacted += reported
            template += LogMessage.placeholder
        }
    }

    /// e.g. `POSIXError (NSPOSIXErrorDomain 60)`, followed by the error underneath it, if any.
    static func summary(of error: any Error) -> String {
        let ns = error as NSError
        // A private type's domain names where it was loaded, which changes from build to build.
        let domain = ns.domain.replacing(#/\(unknown context at \$[0-9a-f]+\)\./#, with: "")
        var text = "\(type(of: error)) (\(domain) \(ns.code))"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? any Error {
            text += ", from \(summary(of: underlying))"
        }
        return text
    }
}
