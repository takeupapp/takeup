// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

nonisolated extension Calendar {
    /// The calendar folders are named by, whichever the device shows dates in: cameras and other apps
    /// go by this one, and two devices would otherwise file a shot under different years.
    static var filing: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }
}

/// How imported shots are arranged inside the destination folder: one level of subfolders per
/// entry in `levels`, outermost first. Kept as data so the import summary can describe whatever
/// arrangement is chosen.
///
/// Changing it never uploads a shot again: the NAS index covers the whole import folder, so shots
/// filed under an earlier layout are still found by name and size.
nonisolated struct ImportLayout: Codable, Hashable, Sendable {
    enum Level: String, Codable, Sendable {
        case year
        case month
        case day
        /// The whole date in one folder, e.g. `2026-11-30`.
        case date

        /// As in "year and month folders".
        var noun: String {
            switch self {
            case .year: "year"
            case .month: "month"
            case .day: "day"
            case .date: "date"
            }
        }

        func folderName(_ parts: DateComponents) -> String {
            switch self {
            case .year: String(format: "%04d", parts.year ?? 0)
            case .month: String(format: "%02d", parts.month ?? 0)
            case .day: String(format: "%02d", parts.day ?? 0)
            case .date: String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
        }
    }

    let levels: [Level]

    /// Year then month folders, e.g. `2026/11`.
    static let standard = ImportLayout(levels: [.year, .month])

    /// The layouts Settings offer, flattest first.
    static let presets: [ImportLayout] = [
        ImportLayout(levels: []),
        ImportLayout(levels: [.year]),
        standard,
        ImportLayout(levels: [.year, .month, .day]),
        // Lightroom Classic's own default.
        ImportLayout(levels: [.year, .date]),
        ImportLayout(levels: [.date]),
    ]

    /// The layout's name in a picker, e.g. "Year › Month".
    var title: String {
        guard !levels.isEmpty else { return "All in one folder" }
        return levels.map { $0.noun.capitalized }.joined(separator: " › ")
    }

    /// The subfolders a shot taken at `date` goes into, e.g. `2026/11`; empty when there are none.
    func subfolder(for date: Date, calendar: Calendar = .filing) -> String {
        subfolder(for: Self.day(of: date, calendar: calendar))
    }

    func subfolder(for day: DateComponents) -> String {
        levels.map { $0.folderName(day) }.joined(separator: "/")
    }

    /// All that says where a shot is filed, whatever the layout.
    static func day(of date: Date, calendar: Calendar = .filing) -> DateComponents {
        calendar.dateComponents([.year, .month, .day], from: date)
    }

    /// Where a file would land, e.g. `Photos/Imports/2026/11/DSC_0412.NEF`, for showing the layout.
    func examplePath(folder: String, date: Date, file: String = "DSC_0412.NEF", calendar: Calendar = .filing) -> String {
        [folder, subfolder(for: date, calendar: calendar), file].filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// One line for the import summary, e.g. "Sorted into year and month folders, like 2026/11".
    func summary(example date: Date?, calendar: Calendar = .filing) -> String {
        guard !levels.isEmpty else { return "All in that one folder" }
        let sorted = "Sorted into \(levels.map(\.noun).formatted(.list(type: .and))) folders"
        guard let date else { return sorted }
        return "\(sorted), like \(subfolder(for: date, calendar: calendar))"
    }
}
