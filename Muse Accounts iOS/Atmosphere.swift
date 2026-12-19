import SwiftUI

/// The calm, slowly drifting backdrop behind the account list when no custom
/// background image is set. It is purely visual: it never receives touches,
/// hides itself from accessibility and stays still with Reduce Motion on.
struct AmbientBackdrop: View {
    var intensity: Double = 1
    var drawsBase: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDrifting = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let span = max(size.width, size.height)

            ZStack {
                if drawsBase {
                    Color(red: 0.035, green: 0.035, blue: 0.048)
                }

                RadialGradient(
                    colors: [
                        Color(red: 0.26, green: 0.32, blue: 0.66).opacity(0.32 * intensity),
                        .clear
                    ],
                    center: .top,
                    startRadius: 0,
                    endRadius: size.height * 0.72
                )

                blob(
                    colors: [
                        Color(red: 0.40, green: 0.30, blue: 0.82),
                        Color(red: 0.18, green: 0.24, blue: 0.58)
                    ],
                    diameter: span * 0.78,
                    opacity: 0.26 * intensity
                )
                .offset(
                    x: isDrifting ? size.width * 0.32 : -size.width * 0.24,
                    y: isDrifting ? -size.height * 0.08 : size.height * 0.12
                )

                blob(
                    colors: [
                        Color(red: 0.10, green: 0.48, blue: 0.68),
                        Color(red: 0.08, green: 0.18, blue: 0.36)
                    ],
                    diameter: span * 0.68,
                    opacity: 0.22 * intensity
                )
                .offset(
                    x: isDrifting ? -size.width * 0.36 : size.width * 0.28,
                    y: isDrifting ? size.height * 0.30 : size.height * 0.04
                )

                RadialGradient(
                    colors: [.clear, Color.black.opacity(0.44)],
                    center: .center,
                    startRadius: size.width * 0.32,
                    endRadius: span * 0.86
                )
            }
            .frame(width: size.width, height: size.height)
            .onAppear {
                guard drawsBase || intensity > 0 else { return }
                guard !isDrifting else { return }
                guard !reduceMotion else { return }
                withAnimation(
                    .easeInOut(duration: 16)
                    .repeatForever(autoreverses: true)
                ) {
                    isDrifting = true
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func blob(colors: [Color], diameter: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: colors.map { $0.opacity(opacity) } + [.clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: diameter * 0.5
                )
            )
            .frame(width: diameter, height: diameter)
            .blur(radius: 32)
    }
}

/// A soft, springy press response for cards and tiles, so every surface feels
/// like a physical panel that dips under the finger and floats back up.
struct SoftPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .brightness(configuration.isPressed ? -0.035 : 0)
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
