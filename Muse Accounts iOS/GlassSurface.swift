import SwiftUI

/// The single glass treatment used by anything that should look like an account
/// card: clear glass, a lit top edge, a diagonal rim, and a soft drop shadow.
struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var shadowOpacity: Double = 0.34
    var shadowRadius: CGFloat = 18
    var shadowOffsetY: CGFloat = 10
    var shimmerSeed: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShimmering = false

    func body(content: Content) -> some View {
        content
            .background {
                if #available(iOS 26.0, *) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.clear)
                        .glassEffect(
                            .clear,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        )
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.black.opacity(0.30))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.28))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.18),
                                .white.opacity(0.03),
                                .clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.75),
                                .white.opacity(0.16),
                                .black.opacity(0.20)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .overlay {
                GeometryReader { geometry in
                    LinearGradient(
                        colors: [
                            .clear,
                            .white.opacity(0.14),
                            .clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geometry.size.width * 0.7)
                    .offset(x: isShimmering ? geometry.size.width : -geometry.size.width * 0.7)
                    .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
            }
            .onAppear {
                guard !reduceMotion, !isShimmering else { return }
                // Each card gets its own phase and speed, so the glints never
                // sweep in perfect lockstep.
                let phase = Double(abs(shimmerSeed) % 100) / 100
                let duration = 4.2 + phase * 2.2
                withAnimation(
                    .easeInOut(duration: duration)
                    .repeatForever(autoreverses: false)
                    .delay(phase * duration)
                ) {
                    isShimmering = true
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, x: 0, y: shadowOffsetY)
            .shadow(color: .white.opacity(0.10), radius: 1, x: 0, y: -1)
    }
}

private struct CardAppearModifier: ViewModifier {
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        content
            .opacity(hasAppeared ? 1 : 0)
            .scaleEffect(hasAppeared ? 1 : 0.96, anchor: .center)
            .onAppear {
                guard !hasAppeared else { return }
                if reduceMotion {
                    hasAppeared = true
                } else {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.82).delay(delay)) {
                        hasAppeared = true
                    }
                }
            }
    }
}

extension View {
    func animatedCardAppear(delay: Double = 0) -> some View {
        modifier(CardAppearModifier(delay: delay))
    }

    func glassSurface(
        cornerRadius: CGFloat = 24,
        shadowOpacity: Double = 0.34,
        shadowRadius: CGFloat = 18,
        shadowOffsetY: CGFloat = 10,
        shimmerSeed: Int = 0
    ) -> some View {
        modifier(
            GlassSurfaceModifier(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity,
                shadowRadius: shadowRadius,
                shadowOffsetY: shadowOffsetY,
                shimmerSeed: shimmerSeed
            )
        )
    }
}
