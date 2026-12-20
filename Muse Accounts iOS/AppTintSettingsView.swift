import SwiftUI

/// Lets the user pick the colour of the app's controls and the colour of the
/// home-screen icon; both choices are remembered locally.
struct AppTintSettingsView: View {
    @AppStorage(AppTint.appToneKey) private var appTintName = AppTint.purple.rawValue
    @AppStorage(AppTint.iconToneKey) private var iconTintName = AppTint.purple.rawValue
    @AppStorage(AppTint.customToneKey) private var customToneHex = "#FF9F0A"
    @Environment(\.dismiss) private var dismiss
    @State private var isShowingPalette = false

    private var customTintBinding: Binding<Color> {
        Binding(
            get: { AppTint.color(fromHex: customToneHex) ?? .orange },
            set: { color in
                customToneHex = AppTint.hex(from: color)
                appTintName = AppTint.customName
            }
        )
    }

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
                    ColorPicker(selection: customTintBinding, supportsOpacity: false) {
                        HStack(spacing: 8) {
                            Text("自定义颜色")
                            if appTintName == AppTint.customName {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(AppTint.activeColor)
                            }
                        }
                    }
                    if appTintName == AppTint.customName {
                        Button {
                            appTintName = AppTint.purple.rawValue
                        } label: {
                            Label("恢复默认蓝紫色", systemImage: "arrow.counterclockwise")
                        }
                    }
                    Button {
                        isShowingPalette = true
                    } label: {
                        Label("打开自定义调色板", systemImage: "paintpalette")
                    }
                } header: {
                    Text("自定义")
                } footer: {
                    Text("点颜色可以挑任意颜色，也可以打开自定义调色板，用取色器、红绿蓝滑杆或色值挑任意颜色；按钮、图标和底部导航选中状态都会跟着换。")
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
            .sheet(isPresented: $isShowingPalette) {
                CustomTintPaletteView()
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
