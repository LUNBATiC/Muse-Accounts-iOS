import SwiftUI

/// The single glass treatment used by anything that should look like an account
/// card: clear glass, a lit top edge, a diagonal rim, and a soft drop shadow.
struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var shadowOpacity: Double = 0.34
    var shadowRadius: CGFloat = 18
    var shadowOffsetY: CGFloat = 10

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
                        .fill(.white.opacity(0.10))
                }
            }
            .overlay {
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
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.60),
                                .white.opacity(0.10),
                                .black.opacity(0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(shadowOpacity), radius: shadowRadius, x: 0, y: shadowOffsetY)
            .shadow(color: .white.opacity(0.10), radius: 1, x: 0, y: -1)
    }
}

/// Compact variant for bar buttons: shallower shadow so it reads as a control
/// rather than a floating card.
struct GlassToolbarButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .modifier(
                GlassSurfaceModifier(
                    cornerRadius: 12,
                    shadowOpacity: 0.22,
                    shadowRadius: 8,
                    shadowOffsetY: 3
                )
            )
    }
}

extension View {
    func glassSurface(
        cornerRadius: CGFloat = 24,
        shadowOpacity: Double = 0.34,
        shadowRadius: CGFloat = 18,
        shadowOffsetY: CGFloat = 10
    ) -> some View {
        modifier(
            GlassSurfaceModifier(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity,
                shadowRadius: shadowRadius,
                shadowOffsetY: shadowOffsetY
            )
        )
    }
}
