import SwiftUI
import UIKit

/// 自定义调色板：系统取色器、红绿蓝滑杆、十六进制色值和常用色块，
/// 挑好后立即成为全 App 的主题色（按钮、图标、底部导航选中状态都跟着换）。
struct CustomTintPaletteView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppTint.appToneKey) private var appTintName = AppTint.purple.rawValue
    @AppStorage(AppTint.customToneKey) private var customToneHex = "#FF9F0A"

    @State private var red: Double = 1
    @State private var green: Double = 0.62
    @State private var blue: Double = 0.04
    @State private var hexDraft = "#FF9F0A"
    @State private var isShowingHexError = false
    @State private var didLoad = false

    private var currentColor: Color {
        Color(red: red, green: green, blue: blue)
    }

    private var currentHex: String {
        AppTint.hex(from: currentColor)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    previewCard
                    systemPickerCard
                    slidersCard
                    hexCard
                    swatchesCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .background(AmbientBackdrop())
            .navigationTitle("自定义调色板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                loadStoredColor()
            }
        }
        .presentationDetents([.large])
    }

    // MARK: 预览

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(currentColor)
                        .frame(width: 52, height: 52)
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前主题色")
                        .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(currentHex)
                        .font(.system(size: AppDesignTokens.cardTitleSize, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                previewDot(icon: "person.2.fill", title: "账号")
                previewDot(icon: "text.bubble.fill", title: "消息")
                previewDot(icon: "book.closed.fill", title: "笔记本")
                previewDot(icon: "paintpalette", title: "选中")
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppDesignTokens.cardCornerRadius, shadowOpacity: 0.18, shadowRadius: 10, shadowOffsetY: 4)
    }

    private func previewDot(icon: String, title: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(currentColor)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Capsule().fill(currentColor.opacity(0.14)))
        .overlay(Capsule().strokeBorder(currentColor.opacity(0.40), lineWidth: 0.5))
    }

    // MARK: 取色

    private var systemPickerCard: some View {
        ColorPicker(
            selection: Binding(
                get: { currentColor },
                set: { apply(color: $0) }
            ),
            supportsOpacity: false
        ) {
            Label("系统取色器（光谱、滑杆和色板）", systemImage: "eyedropper")
                .font(.system(size: AppDesignTokens.bodySize, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(14)
        .glassSurface(cornerRadius: AppDesignTokens.cardCornerRadius, shadowOpacity: 0.18, shadowRadius: 10, shadowOffsetY: 4)
    }

    private var slidersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("红绿蓝")
                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                .foregroundStyle(.secondary)

            channelSlider(title: "红", value: Binding(
                get: { red },
                set: { red = $0; applyCurrent() }
            ))
            channelSlider(title: "绿", value: Binding(
                get: { green },
                set: { green = $0; applyCurrent() }
            ))
            channelSlider(title: "蓝", value: Binding(
                get: { blue },
                set: { blue = $0; applyCurrent() }
            ))
        }
        .padding(14)
        .glassSurface(cornerRadius: AppDesignTokens.cardCornerRadius, shadowOpacity: 0.18, shadowRadius: 10, shadowOffsetY: 4)
    }

    private func channelSlider(title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                .frame(width: 18)
            Slider(value: value, in: 0...1)
                .tint(currentColor)
            Text("\(Int(round(value.wrappedValue * 255)))")
                .font(.system(size: AppDesignTokens.timestampSize).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .trailing)
        }
    }

    private var hexCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("色值")
                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                TextField("#RRGGBB", text: $hexDraft)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(size: AppDesignTokens.bodySize, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    }
                Button("套用") {
                    applyHexDraft()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppDesignTokens.cardCornerRadius, shadowOpacity: 0.18, shadowRadius: 10, shadowOffsetY: 4)
        .alert("色值格式不对", isPresented: $isShowingHexError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请填 6 位十六进制，例如 #FF9F0A。")
        }
    }

    private var swatchesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("常用色块")
                .font(.system(size: AppDesignTokens.captionSize, weight: .semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6),
                spacing: 10
            ) {
                ForEach(AppTint.allCases) { tint in
                    Button {
                        Haptics.selectionChanged()
                        apply(color: tint.color)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(tint.color)
                                .frame(width: 34, height: 34)
                            if currentHex == AppTint.hex(from: tint.color) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(tint == .white || tint == .silver || tint == .yellow ? Color.black : Color.white)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tint.title)
                }
            }
        }
        .padding(14)
        .glassSurface(cornerRadius: AppDesignTokens.cardCornerRadius, shadowOpacity: 0.18, shadowRadius: 10, shadowOffsetY: 4)
    }

    // MARK: 存取

    private func loadStoredColor() {
        let storedColor: Color
        if appTintName == AppTint.customName,
           let custom = AppTint.color(fromHex: customToneHex) {
            storedColor = custom
        } else {
            storedColor = AppTint.activeColor
        }
        apply(color: storedColor)
    }

    private func applyCurrent() {
        let hex = currentHex
        hexDraft = hex
        customToneHex = hex
        appTintName = AppTint.customName
    }

    private func apply(color: Color) {
        let hex = AppTint.hex(from: color)
        if let parts = AppTint.components(fromHex: hex) {
            red = parts.red
            green = parts.green
            blue = parts.blue
        }
        hexDraft = hex
        customToneHex = hex
        appTintName = AppTint.customName
    }

    private func applyHexDraft() {
        let trimmed = hexDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = AppTint.components(fromHex: trimmed) else {
            isShowingHexError = true
            return
        }
        red = parts.red
        green = parts.green
        blue = parts.blue
        let hex = currentHex
        hexDraft = hex
        customToneHex = hex
        appTintName = AppTint.customName
        Haptics.buttonTap()
    }
}
