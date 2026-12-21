import SwiftUI

/// The single glass treatment used by anything that should look like an account
/// card: clear glass over a deep tint, a lit top edge, a diagonal rim and a layered
/// shadow that lets the card float above the backdrop. Everything that tints the card
/// sits behind its content, so the avatar, name and text on top stay fully sharp.
/// It has no moving parts, which keeps the cards cool and the battery quiet.
struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat = 24
    var shadowOpacity: Double = 0.42
    var shadowRadius: CGFloat = 22
    var shadowOffsetY: CGFloat = 12
    var glow: Color? = nil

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
                                    Color(red: 0.16, green: 0.18, blue: 0.27).opacity(0.74),
                                    Color.black.opacity(0.62)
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
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .compositingGroup()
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
    /// 扁平模块卡片：深黑色底加一条细描边，没有高光、反光和立体阴影。
    /// 账号页的卡片仍是玻璃立体卡片，其它版面统一用这一套。
    func flatCardBackground(cornerRadius: CGFloat = AppDesignTokens.cardCornerRadius) -> some View {
        self
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(red: 0.027, green: 0.027, blue: 0.035).opacity(0.86))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    func animatedCardAppear(delay: Double = 0) -> some View {
        modifier(CardAppearModifier(delay: delay))
    }

    func glassSurface(
        cornerRadius: CGFloat = 24,
        shadowOpacity: Double = 0.42,
        shadowRadius: CGFloat = 22,
        shadowOffsetY: CGFloat = 12,
        glow: Color? = nil
    ) -> some View {
        modifier(
            GlassSurfaceModifier(
                cornerRadius: cornerRadius,
                shadowOpacity: shadowOpacity,
                shadowRadius: shadowRadius,
                shadowOffsetY: shadowOffsetY,
                glow: glow
            )
        )
    }

    /// 消息、群聊、笔记本页面里的面板卡片，和「我的」页一样用扁平卡片。
    func glassPanelCard() -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flatCardBackground()
    }

    /// 同上，但作为 List 的一行，自带留白与隐藏的系统行背景。
    func glassPanelRow() -> some View {
        self
            .glassPanelCard()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
    }
}
