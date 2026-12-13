// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Names for a shot's files at the destination when their own are taken. A sidecar is only found by
/// its shot's name, so it takes whatever number the shot does.
nonisolated enum SidecarName {
    /// `name` for a shot called `stem` that's saved as `stem` with `suffix`: `DSCF0001_1.RAF`, and
    /// `DSCF0001_1.RAF.xmp` beside it. A name that doesn't start with `stem`, as a GoPro proxy's,
    /// gets it before its extension.
    static func adding(_ suffix: String, to name: String, shot stem: String) -> String {
        let (stem, rest) = split(name, shot: stem)
        return stem + suffix + rest
    }

    /// The suffix that makes `original` into `saved`; empty if it isn't one.
    static func suffix(from original: String, to saved: String, shot stem: String) -> String {
        let (stem, rest) = split(original, shot: stem)
        let saved = unnumbered(saved)
        guard saved.hasPrefix(stem), saved.hasSuffix(rest), saved.count >= stem.count + rest.count else { return "" }
        return String(saved.dropFirst(stem.count).dropLast(rest.count))
    }

    private static func split(_ name: String, shot stem: String) -> (stem: String, rest: String) {
        if name.hasPrefix("\(stem).") { return (stem, String(name.dropFirst(stem.count))) }
        let url = URL(filePath: name)
        return (url.deletingPathExtension().lastPathComponent, ".\(url.pathExtension)")
    }

    static func isSidecar(_ name: String) -> Bool {
        CardScanner.sidecarExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// `DSCF0001 (2).xmp`, for a sidecar whose shot already has a different one. Nothing takes it for
    /// a shot's own, as no camera puts spaces in a name and darktable numbers its versions `_01`.
    static func numbered(_ name: String, _ number: Int) -> String {
        let url = URL(filePath: name)
        return "\(url.deletingPathExtension().lastPathComponent) (\(number)).\(url.pathExtension)"
    }

    /// The name `numbered` was given; any other as it is.
    static func unnumbered(_ name: String) -> String {
        guard isSidecar(name), let match = name.firstMatch(of: /\ \(\d+\)(?=\.[^.]+$)/) else { return name }
        return name.replacingCharacters(in: match.range, with: "")
    }
}
