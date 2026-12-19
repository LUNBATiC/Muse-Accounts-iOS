import SwiftUI

/// Shown while an account's page is loading, so opening an account never shows a blank
/// dark rectangle. It breathes in the account's own tint and fades away the moment
/// the page is ready.
struct MuseLoadingSplashView: View {
    let profile: MuseProfile

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    private var tint: Color {
        ProfileTint.color(from: profile.avatarData, fallbackName: profile.name)
    }

    var body: some View {
        ZStack {
            Color(red: 0.048, green: 0.048, blue: 0.058)

            RadialGradient(
                colors: [
                    tint.opacity(isPulsing ? 0.52 : 0.34),
                    tint.opacity(0.10),
                    .clear
                ],
                center: .center,
                startRadius: 8,
                endRadius: isPulsing ? 480 : 360
            )
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 2.8).repeatForever(autoreverses: true),
                value: isPulsing
            )

            Circle()
                .strokeBorder(tint.opacity(0.42), lineWidth: 1)
                .frame(width: 132, height: 132)
                .scaleEffect(isPulsing ? 1.28 : 0.90)
                .opacity(isPulsing ? 0.0 : 0.85)
                .animation(
                    reduceMotion ? nil : .easeOut(duration: 2.2).repeatForever(autoreverses: false),
                    value: isPulsing
                )

            VStack(spacing: 18) {
                ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 96)
                    .offset(y: (isPulsing && !reduceMotion) ? -4 : 0)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 3.2).repeatForever(autoreverses: true),
                        value: isPulsing
                    )
                    .shadow(color: tint.opacity(0.35), radius: 24, x: 0, y: 10)
                    .shadow(color: .black.opacity(0.40), radius: 22, x: 0, y: 12)

                VStack(spacing: 6) {
                    Text(profile.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                    if !profile.group.isEmpty {
                        Label(profile.group, systemImage: "folder")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                ProgressView()
                    .tint(.white.opacity(0.7))
                    .padding(.top, 4)
            }
            .padding(.horizontal, 32)
        }
        .onAppear {
            guard !reduceMotion else { return }
            isPulsing = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在打开 \(profile.name)")
    }
}
