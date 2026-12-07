import SwiftUI

extension Font {
    /// For explanations and details under or beside something else. `.caption` is only 10 pt on the Mac.
    #if os(macOS)
    static let detail = Font.subheadline
    #else
    static let detail = Font.footnote
    #endif
}
