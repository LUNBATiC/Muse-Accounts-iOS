import SwiftUI

/// Shown while an account's page is loading, so opening an account never shows a blank
/// dark rectangle. It fades away the moment the page is ready.
struct MuseLoadingSplashView: View {
    let profile: MuseProfile

    private var tint: Color {
        ProfileTint.color(from: profile.avatarData, fallbackName: profile.name)
    }

    var body: some View {
        ZStack {
            Color(red: 0.055, green: 0.055, blue: 0.06)

            RadialGradient(
                colors: [tint.opacity(0.40), tint.opacity(0.10), .clear],
                center: .center,
                startRadius: 8,
                endRadius: 420
            )

            VStack(spacing: 18) {
                ProfileAvatarView(name: profile.name, imageData: profile.avatarData, size: 96)
                    .overlay {
                        RoundedRectangle(cornerRadius: 96 * 0.29, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 22, x: 0, y: 12)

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
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在打开 \(profile.name)")
    }
}
