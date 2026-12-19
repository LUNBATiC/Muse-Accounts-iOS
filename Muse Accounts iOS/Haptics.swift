import UIKit
import CoreHaptics

/// Small, deliberate feedback for taps, so the interface confirms a press even
/// where nothing on screen changes yet.
///
/// The generators are kept alive and prepared ahead of time: creating one and
/// firing it in the same run loop pass is often too late for the Taptic Engine,
/// and nothing is felt at all. Two sources call in — the window-wide tap
/// recognizer below, and menu items (which live in their own window, where the
/// recognizer cannot see them) — so a short gap stops one tap firing twice.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let selection = UISelectionFeedbackGenerator()

    private static var lastImpactAt = Date.distantPast
    /// Anything closer than this is treated as the same physical tap.
    private static let minimumGap: TimeInterval = 0.06

    /// False on devices without a Taptic Engine, where nothing can be felt.
    static var isSupported: Bool {
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    /// Warms the engine so the first tap is felt as promptly as the rest.
    static func prepare() {
        light.prepare()
        soft.prepare()
        selection.prepare()
    }

    /// The ordinary tap felt for a button anywhere in the app.
    static func tap() {
        impact(light)
    }

    /// Opening an account: a light tap, the same weight as a native tab change.
    static func accountOpened() {
        impact(light)
    }

    /// Returning to the list from an account.
    static func accountClosed() {
        impact(soft)
    }

    /// Explicit call for places the window's tap recognizer cannot see, such as
    /// menu items, which are drawn in their own window.
    static func buttonTap() {
        impact(light)
    }

    /// A lighter tick, for switching between choices such as filters and sort order.
    static func selectionChanged() {
        selection.selectionChanged()
        selection.prepare()
    }

    private static func impact(_ generator: UIImpactFeedbackGenerator, intensity: CGFloat = 1) {
        let now = Date()
        guard now.timeIntervalSince(lastImpactAt) >= minimumGap else { return }
        lastImpactAt = now
        generator.impactOccurred(intensity: intensity)
        // Preparing again keeps the next tap immediate instead of waking the engine.
        generator.prepare()
    }
}

/// Fires a tap haptic for any touch the window recognises, so every button,
/// toolbar item, menu and card feels the same without each one asking for it.
final class WindowTapFeedbackView: UIView, UIGestureRecognizerDelegate {
    private weak var observedWindow: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window = self.window, observedWindow !== window else { return }
        observedWindow = window
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        // The app's own gestures must keep working: this only listens in parallel.
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        Haptics.prepare()
    }

    @objc private func handleTap() {
        Haptics.tap()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}


