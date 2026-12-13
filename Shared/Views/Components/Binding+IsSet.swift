import SwiftUI

extension Binding where Value == Bool {
    /// Whether `value` holds anything, for an alert or sheet that's up for as long as it does.
    /// Dismissing clears it.
    init<Wrapped>(isSet value: Binding<Wrapped?>) {
        self.init(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
