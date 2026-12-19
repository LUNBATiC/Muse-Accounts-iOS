import SwiftUI

/// The single glass treatment used by anything that should look like an account
/// card: clear glass over a deep tint, a lit top edge, a diagonal rim, a soft
/// glint that drifts across on its own timing, and a layered shadow that lets
/// the card float above the backdrop. Everything that tints the card sits behind
/// its content, so the avatar, name and text on top stay fully sharp.
struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var shadowOpacity: Double = 0.42
    var shadowRadius: CGFloat = 22
    var shadowOffsetY: CGFloat = 12
    var shimmerSeed: Int = 0
    var glow: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShimmering = false

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if #available(iOS 26.0, *) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(.clear)
                            .glassEffect(
                                .clear,
                                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(Color.black.opacity(0.32))
                    }

                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.18, blue: 0.27).opacity(0.46),
                                    Color.black.opacity(0.36)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(0.20),
                                    .white.opacity(0.04),
                                    .clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )

                    GeometryReader { geometry in
                        LinearGradient(
                            colors: [
                                .clear,
                                .white.opacity(0.16),
                                .clear
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: geometry.size.width * 0.7)
                        .offset(x: isShimmering ? geometry.size.width : -geometry.size.width * 0.7)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.80),
                                .white.opacity(0.16),
                                .black.opacity(0.24)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                if let glow {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(glow.opacity(0.80), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard !reduceMotion, !isShimmering else { return }
                // Each card gets its own phase and speed, so the glints never
                // sweep in perfect lockstep.
                let phase = Double(abs(shimmerSeed) % 100) / 100
                let duration = 4.4 + phase * 2.4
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
            .shadow(color: .black.opacity(0.22), radius: 4, x: 0, y: 2)
            .shadow(
                color: (glow ?? .white).opacity(glow == nil ? 0.10 : 0.42),
                radius: glow == nil ? 1 : 16,
                x: 0,
                y: glow == nil ? -1 : 3
            )
    }
}

private struct CardAppearModifier: ViewModifier {
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        content
            .opacity(hasAppeared ? 1 : 0)
            .scaleEffect(hasAppeared ? 1 : 0.94, anchor: .center)
            .offset(y: hasAppeared ? 0 : 10)
            .onAppear {
                guard !hasAppeared else { return }
                if reduceMotion {
                    hasAppeared = true
                } else {
                    withAnimation(.spring(response: 0.52, dampingFraction: 0.80).delay(delay)) {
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
        shadowOpacity: Double = 0.42,
        shadowRadius: CGFloat = 22,
        shadowOffsetY: CGFloat = 12,
        shimmerSeed: Int = 0,
        glow: Color? = nil
    ) -> some View {
        modifier(
            GlassSurfaceModifier(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity,
                shadowRadius: shadowRadius,
                shadowOffsetY: shadowOffsetY,
                shimmerSeed: shimmerSeed,
                glow: glow
            )
        )
    }
}
