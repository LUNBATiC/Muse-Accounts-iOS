import SwiftUI
import UIKit

/// Attaches the window-wide tap recognizer that gives every button in the app
/// the same tap feedback, including toolbar items and cards.
struct WindowTapFeedback: UIViewRepresentable {
    func makeUIView(context: Context) -> WindowTapFeedbackView {
        let view = WindowTapFeedbackView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: WindowTapFeedbackView, context: Context) {}
}
