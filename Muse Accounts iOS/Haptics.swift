import UIKit

/// Small, deliberate feedback for state changes the interface cannot show on its own.
///
/// The generators are kept alive and prepared ahead of time: creating one and
/// firing it in the same run loop pass (as a fresh `UIImpactFeedbackGenerator`
/// did) is often too late for the Taptic Engine, and nothing is felt at all.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let selection = UISelectionFeedbackGenerator()

    /// Warms the engine so the next tap is felt immediately.
    static func prepare() {
        light.prepare()
        soft.prepare()
        selection.prepare()
    }

    /// Opening an account: a light tap, the same weight as a native tab change.
    static func accountOpened() {
        light.impactOccurred()
        light.prepare()
    }

    /// Returning to the list from an account.
    static func accountClosed() {
        soft.impactOccurred()
        soft.prepare()
    }

    /// Generic light tap for buttons and menu items.
    static func buttonTap() {
        light.impactOccurred()
        light.prepare()
    }

    /// A lighter tick, for switching between choices such as filters and sort order.
    static func selectionChanged() {
        selection.selectionChanged()
        selection.prepare()
    }
}

