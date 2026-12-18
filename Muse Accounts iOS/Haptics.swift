import UIKit

/// Small, deliberate feedback for state changes the interface cannot show on its own.
enum Haptics {
    /// Opening an account: a light tap, the same weight as a native tab change.
    static func accountOpened() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Returning to the list from an account.
    static func accountClosed() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
    }
}
