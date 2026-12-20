import SwiftUI
import UIKit

/// The calm, static backdrop behind the account list when no custom background
/// image is set. It is purely visual: it never receives touches and hides
/// itself from accessibility.
struct AmbientBackdrop: View {
    var intensity: Double = 1
    var drawsBase: Bool = true

    var body: some View {
        ZStack {
            if drawsBase {
                Color(red: 0.035, green: 0.035, blue: 0.048)
            }

            EllipticalGradient(
                colors: [
                    Color(red: 0.26, green: 0.32, blue: 0.66).opacity(0.34 * intensity),
                    .clear
                ],
                center: .top,
                startRadiusFraction: 0,
                endRadiusFraction: 0.95
            )

            EllipticalGradient(
                colors: [
                    Color(red: 0.36, green: 0.28, blue: 0.78).opacity(0.22 * intensity),
                    .clear
                ],
                center: .bottomLeading,
                startRadiusFraction: 0,
                endRadiusFraction: 0.85
            )

            EllipticalGradient(
                colors: [
                    Color(red: 0.10, green: 0.48, blue: 0.68).opacity(0.18 * intensity),
                    .clear
                ],
                center: .bottomTrailing,
                startRadiusFraction: 0,
                endRadiusFraction: 0.85
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 主页面统一背景：设置过背景图片时按背景强度显示这张图，否则显示环境光。
struct AppPageBackdrop: View {
    @ObservedObject private var backgroundStore = AccountListBackgroundStore.shared
    @AppStorage("muse-accounts:ios:background-intensity:v1") private var backgroundIntensity = 0.5

    var body: some View {
        if let data = backgroundStore.imageData, let image = UIImage(data: data) {
            GeometryReader { geometry in
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .blur(radius: backgroundIntensity * 20)

                    LinearGradient(
                        colors: [
                            Color.black.opacity(backgroundIntensity * 0.55),
                            Color.black.opacity(backgroundIntensity * 0.70)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    RadialGradient(
                        colors: [
                            Color(red: 0.26, green: 0.32, blue: 0.66).opacity(0.24 * backgroundIntensity),
                            Color(red: 0.10, green: 0.44, blue: 0.62).opacity(0.10 * backgroundIntensity),
                            .clear
                        ],
                        center: .top,
                        startRadius: 0,
                        endRadius: 480
                    )
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            AmbientBackdrop()
        }
    }
}

/// A soft press response for cards and tiles, so every surface dips under the
/// finger and floats back up.
struct SoftPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// The floating glass circle used by the small round controls on a tile.
private struct FloatingCircleModifier: ViewModifier {
    var tint: Color = .white

    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
            }
            .shadow(color: .black.opacity(0.30), radius: 6, x: 0, y: 3)
            .shadow(color: tint.opacity(0.16), radius: 6, x: 0, y: 0)
    }
}

/// The floating glass capsule used by the notices and controls that hover over
/// the list.
private struct FloatingCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.42), .white.opacity(0.06), .black.opacity(0.16)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(0.35), radius: 14, x: 0, y: 6)
            .shadow(color: .white.opacity(0.06), radius: 1, x: 0, y: -1)
    }
}

extension View {
    func floatingCircle(tint: Color = .white) -> some View {
        modifier(FloatingCircleModifier(tint: tint))
    }

    func floatingCapsule() -> some View {
        modifier(FloatingCapsuleModifier())
    }
}
