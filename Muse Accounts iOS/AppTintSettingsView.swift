import SwiftUI

/// Lets the user pick the colour of the app's controls and the colour of the
/// home-screen icon; both choices are remembered locally.
struct AppTintSettingsView: View {
    @AppStorage(AppTint.appToneKey) private var appTintName = AppTint.purple.rawValue
    @AppStorage(AppTint.iconToneKey) private var iconTintName = AppTint.purple.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(AppTint.allCases) { tint in
                        toneRow(tint: tint, isSelected: appTintName == tint.rawValue) {
                            appTintName = tint.rawValue
                        }
                    }
                } header: {
                    Text("软件内部色调")
                } footer: {
                    Text("按钮、开关、链接和选中状态都会换成这个颜色。")
                }

                Section {
                    ForEach(AppTint.iconChoices) { tint in
                        toneRow(tint: tint, isSelected: iconTintName == tint.rawValue) {
                            iconTintName = tint.rawValue
                            AppTint.applyIcon(for: tint.rawValue)
                        }
                    }
                } header: {
                    Text("图标色调")
                } footer: {
                    Text("会把主屏幕上的 App 图标换成这个色调，需要 iOS 18 以上的系统；蓝紫就是原来的默认图标。")
                }
            }
            .navigationTitle("色调")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func toneRow(tint: AppTint, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Circle()
                    .fill(tint.color)
                    .frame(width: 26, height: 26)

                Text(tint.title)
                    .foregroundStyle(.primary)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(tint.color)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tint.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
